"""Stand-ins for the two programs the plugin talks to: the Stream Deck app, which starts it, and an Indigo server.

Only on this Mac (127.0.0.1), only the Python that comes with Xcode's tools, and a made-up house.
"""
import base64
import hashlib
import json
import os
import shutil
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time
import zipfile

PLUGIN = "com.5th-imperium.indigohome.streamdeck"
#: The tests' copy of the plugin has settings of its own (its bundle ID), never an installed plugin's.
TEST_ID = PLUGIN + ".test"


class Line:
    """One WebSocket connection, from the server's side."""

    def __init__(self, sock):
        self.sock = sock
        self.lock = threading.Lock()
        #: A connection that still looks open but that nobody answers, as after sleep.
        self.dead = False

    def read(self, count):
        data = b""
        while len(data) < count:
            part = self.sock.recv(count - len(data))
            if not part:
                raise ConnectionError("closed")
            data += part
        return data

    def frame(self):
        """(opcode, payload) of the next message."""
        whole = b""
        first = None
        while True:
            a, b = self.read(2)
            size = b & 127
            if size == 126:
                size = struct.unpack("!H", self.read(2))[0]
            elif size == 127:
                size = struct.unpack("!Q", self.read(8))[0]
            mask = self.read(4) if b & 128 else None
            data = self.read(size)
            if mask:
                key = (mask * (size // 4 + 1))[:size]
                data = (int.from_bytes(data, "big") ^ int.from_bytes(key, "big")).to_bytes(size, "big") if size else b""
            if a & 8 and a & 15 >= 8:
                return a & 15, data
            first = first or a & 15
            whole += data
            if a & 128:
                return first, whole

    def send(self, data, opcode=1):
        head = bytes([128 | opcode])
        size = len(data)
        head += bytes([size]) if size < 126 else b"\x7e" + struct.pack("!H", size) if size < 65536 else b"\x7f" + struct.pack("!Q", size)
        with self.lock:
            self.sock.sendall(head + data)

    def say(self, message):
        self.send(json.dumps(message).encode())

    def close(self):
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.sock.close()


class Server:
    """Accepts connections on a port of this Mac; `upgrade(path, headers)` says what to do with each."""

    def __init__(self, port=0, tls=None):
        self.tls = tls
        self.listener = None
        self.lines = []
        #: Takes connections and answers nothing, as a network that isn't quite back.
        self.stalled = False
        self.port = port
        self.listen()

    def listen(self):
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(("127.0.0.1", self.port))
        self.port = self.listener.getsockname()[1]
        self.listener.listen(32)
        threading.Thread(target=self.accept, args=(self.listener,), daemon=True).start()

    def accept(self, listener):
        while True:
            try:
                sock, _ = listener.accept()
            except OSError:
                return
            threading.Thread(target=self.meet, args=(sock,), daemon=True).start()

    def meet(self, sock):
        try:
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            if self.tls:
                sock = self.tls.wrap_socket(sock, server_side=True)
            text = b""
            while b"\r\n\r\n" not in text:
                part = sock.recv(4096)
                if not part:
                    return sock.close()
                text += part
            head, *rest = text.decode("latin-1").split("\r\n\r\n")[0].split("\r\n")
            headers = {k.strip().lower(): v.strip() for k, v in (line.split(":", 1) for line in rest)}
            path = head.split(" ")[1]
            if self.stalled:
                time.sleep(20)
                return sock.close()
            status, body = self.answer(path, headers)
            if status != 101:
                sock.sendall(f"HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n".encode() + body)
                return sock.close()
            accept = base64.b64encode(hashlib.sha1((headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
            sock.sendall(f"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n".encode())
            line = Line(sock)
            line.path = path
            self.lines.append(line)
            while True:
                opcode, data = line.frame()
                if opcode == 8:
                    break
                if opcode == 9:
                    self.ping(line, data)
                elif opcode == 1:
                    self.heard(line, json.loads(data))
        except (ConnectionError, OSError, ValueError, ssl.SSLError):
            pass
        finally:
            self.lines = [one for one in self.lines if one.sock is not sock]
            try:
                sock.close()
            except OSError:
                pass

    def answer(self, path, headers):
        return 101, b""

    def ping(self, line, data):
        line.send(data, 10)

    def heard(self, line, message):
        raise NotImplementedError

    def drop(self):
        """Closes the listener and every connection, as a server that is stopped."""
        self.listener.close()
        for line in list(self.lines):
            line.close()


class Indigo(Server):
    """Speaks Indigo's WebSocket feeds (docs.indigodomo.com/2025.2/api/websocket and /messages) for a made-up house."""

    KEY = "made-up-key-4711"

    def __init__(self, extra=0, port=0, tls=None, plugin=True):
        self.commands = []
        #: What it turns down, with the number the command came with (docs.indigodomo.com/2025.2/api/messages).
        self.refuses = set()
        self.made = 0
        self.refusals = 0
        self.web = []
        self.devices, self.variables, self.groups = {}, {}, {}
        self.folders = {7: "Office", 8: "Hall"}
        relay = lambda i, name, **more: self.devices.__setitem__(i, dict({"id": i, "name": name, "class": "indigo.RelayDevice", "folderId": 7,
                                        "supportsOnState": True, "onState": False, "displayStateValUi": "off", "enabled": True, "errorState": "", "model": "", "states": {}}, **more))
        relay(1, "Desk Lamp", **{"class": "indigo.DimmerDevice", "brightness": 60, "onState": True})
        relay(2, "Printer Outlet")
        relay(3, "Office Fan", **{"class": "indigo.SpeedControlDevice", "speedLevel": 33, "onState": True, "speedIndexCount": 4})
        relay(5, "Front Door Lock", onState=True, subType="Lock", folderId=8)
        for i, name in ((11, "Office East Shade"), (12, "Office West Shade"), (13, "Office North Shade")):
            relay(i, name, **{"class": "indigo.DimmerDevice", "brightness": 0, "model": "Motor, Class C"})
        relay(20, "Hall Motion", **{"class": "indigo.SensorDevice", "batteryLevel": 80, "folderId": 8})
        relay(21, "Outside Temperature", **{"class": "indigo.SensorDevice", "supportsOnState": False, "onState": None, "sensorValue": 72.5, "displayStateValUi": "72.5 °F"})
        for i in range(extra):
            relay(1000 + i, f"Extra Light {i}", **{"class": "indigo.DimmerDevice", "brightness": 0, "folderId": 8, "states": {"brightnessLevel": 0}})
        for i, name in ((101, "Office Shades Open"), (102, "Office Shades Closed"), (104, "Office Shades Normal"), (103, "Good Night"), (105, "Leave Home")):
            self.groups[i] = {"id": i, "name": name, "folderId": 0, "description": ""}
        changes = {"plugin": "0.21.0", "versions": {"doc.names.all": 1}} if plugin else None
        for i, name, value in ((201, "guestMode", "off"), (202, "indigo_home_changes", json.dumps(changes) if changes else "")):
            self.variables[i] = {"id": i, "name": name, "value": value, "folderId": 0, "readOnly": False}
        super().__init__(port, tls)

    def answer(self, path, headers):
        if headers.get("authorization") != "Bearer " + self.KEY:
            self.refusals += 1
            return 401, b"{}"
        if path.startswith("/v2/api/ws/"):
            self.made += 1
            return 101, b""
        action = path.split("com.5th-imperium.indigohome.server/")[-1].split("/")[0].split("?")[0]
        self.web.append(action)
        answers = {"action_group_devices": {"groups": {"101": [11, 12, 13], "102": [11, 12, 13], "104": [11, 12, 13], "105": [1, 5]}},
                   "shade_variables": {"variables": {}, "rooms": {}},
                   "doc": {"version": 1, "json": json.dumps({"aliases": {"2": "Printer"}, "kinds": {}})}}
        return (200, json.dumps(answers[action]).encode()) if action in answers else (404, b"{}")

    def sent(self):
        """The commands so far, without their times."""
        return [command[1:] for command in list(self.commands)]

    def ping(self, line, data):
        if not line.dead:
            super().ping(line, data)

    def heard(self, line, message):
        if line.dead:
            return
        kind, name = message["message"], message.get("objectType", "")
        store = {"indigo.Device": self.devices, "indigo.Variable": self.variables, "indigo.ActionGroup": self.groups}
        if kind == "refresh":
            if name.endswith(".Folder"):
                folders = self.folders if name == "indigo.Device.Folder" else {}
                return line.say({"message": "refresh", "objectType": name, "list": [{"id": i, "name": n} for i, n in folders.items()]})
            if "objectId" in message:
                return line.say({"message": "refresh", "objectType": name, "objectId": message["objectId"], "objectDict": store[name][message["objectId"]]})
            return line.say({"message": "refresh", "objectType": name, "list": list(store.get(name, {}).values())})
        if message["objectId"] in self.refuses:
            return line.say({"error": "device refused", "id": message.get("id"), "validationErrors": {}})
        self.commands.append((time.monotonic(), kind, message["objectId"], message.get("parameters", {}).get("value")))
        device, value = message["objectId"], message.get("parameters", {}).get("value")
        if kind in ("indigo.device.turnOn", "indigo.device.lock"):
            self.change(device, onState=True, **({"brightness": 100} if "brightness" in self.devices[device] else {}))
        elif kind in ("indigo.device.turnOff", "indigo.device.unlock"):
            self.change(device, onState=False, **({"brightness": 0} if "brightness" in self.devices[device] else {}))
        elif kind == "indigo.dimmer.setBrightness":
            self.change(device, onState=value > 0, brightness=value)
        elif kind == "indigo.speedcontrol.setSpeedLevel":
            self.change(device, onState=value > 0, speedLevel=value)
        elif kind == "indigo.variable.updateValue":
            self.change(device, "indigo.Variable", value=value)
        elif kind == "indigo.actionGroup.execute":
            # The office: Normal leaves East half way up, so the sun isn't in anybody's eyes.
            for shade, height in {101: ((11, 100), (12, 100), (13, 100)), 104: ((11, 51), (12, 100), (13, 100)), 102: ((11, 0), (12, 0), (13, 0))}.get(device, ()):
                self.change(shade, onState=height > 0, brightness=height)

    def change(self, one, kind="indigo.Device", **values):
        feed, store = ("variable-feed", self.variables) if kind == "indigo.Variable" else ("device-feed", self.devices)
        patch = [["change", key, [store[one].get(key), value]] for key, value in values.items()]
        store[one].update(values)
        for line in list(self.lines):
            if line.path.endswith(feed) and not line.dead:
                try:
                    line.say({"message": "patch", "objectType": kind, "objectId": one, "patch": patch})
                except OSError:
                    pass

    def sleep(self):
        """As when the Mac slept: the connections look open, and nothing comes back on them any more."""
        for line in self.lines:
            line.dead = True


class StreamDeck(Server):
    """The Stream Deck app: starts the real plugin with the real arguments, plays keys and dials, and keeps what it is told."""

    DECKS = [{"id": "xl", "name": "Deck", "type": 13, "size": {"columns": 9, "rows": 4}},
             {"id": "virtual", "name": "Virtual", "type": 11, "size": {"columns": 8, "rows": 4}}]

    def __init__(self, folder, home):
        self.folder, self.home = folder, home
        self.heard_all = []
        self.images = {}
        self.bytes = 0
        self.panels = {}
        self.alerts = []
        self.settings = {}
        self.logs = ""
        self.changed = threading.Condition()
        self.plugin = None
        super().__init__()
        self.start()

    def start(self):
        manifest = json.load(open(os.path.join(self.folder, "manifest.json")))
        info = {"application": {"font": "", "language": "en", "platform": "mac", "platformVersion": "27.2", "version": "7.6.1"},
                "colors": {}, "devicePixelRatio": 2, "devices": self.DECKS, "plugin": {"uuid": PLUGIN, "version": manifest["Version"]}}
        self.output = open(os.path.join(self.home, "output.txt"), "ab")
        environment = {"HOME": self.home, "CFFIXED_USER_HOME": self.home, "PATH": "/usr/bin:/bin", "TMPDIR": self.home}
        self.process = subprocess.Popen([os.path.join(self.folder, manifest["CodePath"]), "-port", str(self.port), "-pluginUUID", "RUN-UUID",
                                         "-registerEvent", "registerPlugin", "-info", json.dumps(info)],
                                        env=environment, stdout=self.output, stderr=self.output, cwd=self.folder)
        self.wait(lambda: self.plugin, "the plugin to register")

    def heard(self, line, message):
        with self.changed:
            if message["event"] == "registerPlugin":
                assert message["uuid"] == "RUN-UUID"
                self.plugin = line
            else:
                self.heard_all.append((time.monotonic(), message))
                event, context = message["event"], message.get("context")
                if event == "setImage":
                    self.images[context] = message["payload"]["image"]
                    self.bytes += len(message["payload"]["image"])
                elif event == "setFeedback":
                    self.images[context] = message["payload"]["strip"]
                    self.bytes += len(message["payload"]["strip"])
                elif event == "sendToPropertyInspector":
                    self.panels.setdefault(context, {})[message["payload"]["show"]] = message["payload"]
                elif event == "showAlert":
                    self.alerts.append(context)
                elif event == "setSettings":
                    self.settings[context] = message["payload"]
            self.changed.notify_all()

    def wait(self, true, what, seconds=10):
        end = time.monotonic() + seconds
        with self.changed:
            while not true():
                left = end - time.monotonic()
                if left <= 0 or self.process.poll() is not None:
                    raise AssertionError(f"waited {seconds} s for {what}; running: {self.process.poll() is None}")
                self.changed.wait(min(left, 0.05))

    def tell(self, event, **more):
        self.plugin.say(dict({"event": event}, **more))

    def payload(self, context):
        device, settings, dial, place = self.keys[context]
        return {"action": f"{PLUGIN}.control", "context": context, "device": device,
                "payload": {"settings": settings, "controller": "Encoder" if dial else "Keypad", "coordinates": {"column": place % 9, "row": place // 9}, "isInMultiAction": False}}

    keys = {}

    def key(self, context, settings=None, device="xl", dial=False, place=0):
        self.keys = dict(self.keys, **{context: (device, settings or {}, dial, place)})
        self.tell("willAppear", **self.payload(context))

    def press(self, context):
        down, up = ("dialDown", "dialUp") if self.keys[context][2] else ("keyDown", "keyUp")
        self.tell(down, **self.payload(context))
        self.tell(up, **self.payload(context))

    def open_panel(self, context):
        self.panels.pop(context, None)
        more = {key: self.payload(context)[key] for key in ("action", "context", "device")}
        self.tell("propertyInspectorDidAppear", **more)
        self.say(context, {"do": "hello"})

    def say(self, context, payload):
        self.tell("sendToPlugin", action=self.payload(context)["action"], context=context, payload=payload)

    def panel(self, context, name="connection"):
        return self.panels.get(context, {}).get(name, {})

    def cpu(self):
        """Seconds of processor time the plugin has used."""
        out = subprocess.run(["ps", "-o", "time=", "-p", str(self.process.pid)], capture_output=True, text=True).stdout.strip()
        minutes, seconds = out.rsplit(":", 1)
        return int(minutes.split(":")[-1]) * 60 + float(seconds)

    def quit(self):
        """The app closes the line, as when it quits or replaces the plugin. Returns whether the plugin ended by itself."""
        if self.plugin:
            self.plugin.close()
        self.plugin = None
        try:
            self.process.wait(5)
            ended = True
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
            ended = False
        self.output.close()
        return ended


class Home:
    """A home folder for one test, with a keychain of its own: the real one is never opened."""

    def __init__(self, package):
        self.folder = os.path.realpath(tempfile.mkdtemp(prefix="house-touch-"))
        os.makedirs(os.path.join(self.folder, "Library/Keychains"))
        os.makedirs(os.path.join(self.folder, "Library/Preferences"))
        self.keychain = os.path.join(self.folder, "Library/Keychains/house-touch-test.keychain-db")  # macOS won't unlock another one called login
        for command in (["create-keychain", "-p", "test", self.keychain], ["default-keychain", "-s", self.keychain],
                        ["list-keychains", "-s", self.keychain], ["unlock-keychain", "-p", "test", self.keychain], ["set-keychain-settings", self.keychain]):
            self.security(*command)
        listed = self.security("list-keychains") + self.security("default-keychain")
        assert "house-touch-test.keychain-db" in listed and os.path.expanduser("~") + "/Library" not in listed, listed
        self.plugin = self.install(package, "installed")
        self.forget_settings()

    def security(self, *arguments):
        return subprocess.run(["security", *arguments], env={"HOME": self.folder, "PATH": "/usr/bin:/bin"}, capture_output=True, text=True, check=True).stdout

    def install(self, package, name):
        """Unpacks the file as Stream Deck does; returns the .sdPlugin folder."""
        place = os.path.join(self.folder, name)
        with zipfile.ZipFile(package) as archive:
            archive.extractall(place)
        folder = os.path.join(place, PLUGIN + ".sdPlugin")
        os.chmod(os.path.join(folder, json.load(open(os.path.join(folder, "manifest.json")))["CodePath"]), 0o755)
        return folder

    def settings(self):
        return subprocess.run(["defaults", "read", TEST_ID], capture_output=True, text=True).stdout

    def set(self, name, *value):
        subprocess.run(["defaults", "write", TEST_ID, name, *value], check=True)

    def forget_settings(self):
        subprocess.run(["defaults", "delete", TEST_ID], capture_output=True)

    def remove(self):
        self.forget_settings()
        kept = os.path.expanduser(f"~/Library/Preferences/{TEST_ID}.plist")
        if os.path.exists(kept):
            os.remove(kept)
        self.security("delete-keychain", self.keychain)
        shutil.rmtree(self.folder, ignore_errors=True)
