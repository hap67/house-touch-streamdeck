#!/usr/bin/env python3
"""The real House Touch program for Stream Deck, started the way the Stream Deck app starts it, with a stand-in for that
app and for Indigo. Nothing leaves this Mac, and the real keychain is never opened.

    python3 StreamDeck/EndToEnd/test_end_to_end.py            builds the plugin first (about a minute)
    PACKAGE="…/House Touch.streamDeckPlugin" python3 …        uses one built with BUNDLE_ID=<plugin>.test
"""
import json
import os
import shutil
import signal
import ssl
import subprocess
import tempfile
import time
import unittest

from standins import Home, Indigo, PLUGIN, StreamDeck, TEST_ID

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
PACKAGE = os.environ.get("PACKAGE")
BUILT = None
TOOLS = None


def build(folder, version=None):
    environment = dict(os.environ, OUTPUT=folder, BUNDLE_ID=TEST_ID, ARCHS="arm64", **({"VERSION": version} if version else {}))
    subprocess.run([os.path.join(ROOT, "scripts/build-stream-deck.sh")], env=environment, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return os.path.join(folder, "House Touch.streamDeckPlugin")


def setUpModule():
    global PACKAGE, BUILT, TOOLS
    TOOLS = tempfile.mkdtemp(prefix="house-touch-tools-")
    subprocess.run(["swiftc", "-o", os.path.join(TOOLS, "seal"), os.path.join(HERE, "seal.swift")], check=True)
    if not PACKAGE:
        BUILT = tempfile.mkdtemp(prefix="house-touch-build-")
        PACKAGE = build(BUILT)


def tearDownModule():
    shutil.rmtree(TOOLS)
    if BUILT:
        shutil.rmtree(BUILT)


def sealed(deck, context, key):
    """The API key as the panel hands it over, or nothing for none."""
    if not key:
        return {}
    return {"sealed": json.loads(subprocess.run([os.path.join(TOOLS, "seal"), deck.panel(context)["sealKey"], key], check=True, capture_output=True, text=True).stdout)}


class EndToEnd(unittest.TestCase):
    def setUp(self):
        self.home = Home(PACKAGE)
        self.addCleanup(self.home.remove)
        self.indigo = Indigo()
        self.addCleanup(self.indigo.drop)
        self.deck = None
        self.addCleanup(lambda: self.deck and self.deck.quit())

    def start(self):
        self.deck = StreamDeck(self.home.plugin, self.home.folder)
        return self.deck

    def restart(self):
        self.assertTrue(self.deck.quit(), "the plugin must end when the app closes the line")
        return self.start()

    def connect(self, context="a", key=None, address=None):
        self.deck.open_panel(context)
        self.deck.wait(lambda: self.deck.panel(context), "the panel's first words")
        self.deck.say(context, {"do": "connect", "home": address or f"ws://127.0.0.1:{self.indigo.port}", "reflector": "", **sealed(self.deck, context, key or Indigo.KEY)})

    def ready(self, settings=None):
        """A connected plugin with one key."""
        deck = self.start()
        deck.key("a", settings or {"devices": [1]})
        self.connect()
        deck.wait(lambda: deck.panel("a", "lists"), "the lists")
        self.settle()
        return deck

    def settle(self, seconds=0.5):
        """Until no picture has come for a while."""
        while True:
            before = len(self.deck.heard_all)
            time.sleep(seconds)
            if len(self.deck.heard_all) == before:
                return

    # MARK: Setting up, as the owner does it

    def test_the_first_key_asks_for_the_connection_and_no_other_does(self):
        deck = self.start()
        deck.key("a")
        deck.open_panel("a")
        deck.wait(lambda: deck.panel("a"), "the panel")
        self.assertTrue(deck.panel("a")["first"])
        self.assertEqual(deck.panel("a")["state"], "setup")
        self.assertEqual(deck.panel("a", "lists"), {})

        # Mistakes are said in words, and nothing is tried.
        for home, key, word in (("", "x", "address"), ("ws://me@127.0.0.1", "x", "Remove"), (f"ws://127.0.0.1:{self.indigo.port}", "", "API key"), ("two words", "x", "spaces")):
            deck.panels["a"].pop("refused", None)
            deck.say("a", {"do": "connect", "home": home, "reflector": "", **sealed(deck, "a", key)})
            deck.wait(lambda: deck.panel("a", "refused"), f"a word about {home!r}")
            self.assertIn(word, deck.panel("a", "refused")["words"])
        self.assertEqual((self.indigo.refusals, self.indigo.lines), (0, []))

        # A wrong key: Indigo's answer, in words. The key itself is never said back.
        deck.say("a", {"do": "connect", "home": f"ws://127.0.0.1:{self.indigo.port}/", "reflector": "", **sealed(deck, "a", "wrong-key-123")})
        deck.wait(lambda: "refused the API key" in deck.panel("a").get("words", ""), "the refusal")
        self.assertTrue(deck.panel("a")["first"])

        # The right one: the same panel goes on to this key's own lists.
        deck.say("a", {"do": "connect", "home": f"ws://127.0.0.1:{self.indigo.port}/", "reflector": "", **sealed(deck, "a", Indigo.KEY)})
        deck.wait(lambda: deck.panel("a").get("first") is False and deck.panel("a", "lists"), "the key's own settings")
        self.assertIn("Desk Lamp", [item["name"] for item in deck.panel("a", "lists")["items"]])

        # A second key of another kind, on the virtual deck, and a dial: their own settings at once.
        deck.key("b", {"what": "group"}, device="virtual")
        deck.open_panel("b")
        deck.wait(lambda: deck.panel("b", "lists"), "the action groups")
        self.assertFalse(deck.panel("b")["first"])
        self.assertEqual(deck.panel("b", "lists")["what"], "group")
        deck.key("c", {"what": "variable"}, dial=True)
        deck.open_panel("c")
        deck.wait(lambda: deck.panel("c", "lists"), "the variables")
        self.assertFalse(deck.panel("c")["first"])
        self.assertEqual([item["name"] for item in deck.panel("c", "lists")["items"]], ["guestMode"])

        # Started again, as after a restart of the app or the Mac: connected by itself.
        deck = self.restart()
        deck.key("d")
        deck.open_panel("d")
        deck.wait(lambda: deck.panel("d", "lists"), "the devices after a restart")
        self.assertFalse(deck.panel("d")["first"])
        self.assertEqual(deck.panel("d")["state"], "connected")

        # The key is in the keychain only.
        written = self.home.settings() + json.dumps(deck.heard_all) + open(os.path.join(self.home.folder, "output.txt"), errors="replace").read()
        self.assertNotIn(Indigo.KEY, written)
        self.assertNotIn("wrong-key-123", written)
        self.assertIn("House Touch for Stream Deck", self.home.security("dump-keychain", self.home.keychain))

    def test_an_update_keeps_the_connection(self):
        deck = self.ready()
        self.assertTrue(deck.quit())
        shutil.rmtree(os.path.dirname(self.home.plugin))
        self.home.plugin = self.home.install(PACKAGE, "updated")
        deck = self.start()
        deck.key("a", {"devices": [1]})
        deck.open_panel("a")
        deck.wait(lambda: deck.panel("a").get("state") == "connected", "the connection after the update")
        self.assertFalse(deck.panel("a")["first"])

    def test_a_refused_key_later_is_said_on_every_keys_panel(self):
        deck = self.ready()
        self.indigo.KEY = "replaced"
        for line in list(self.indigo.lines):
            line.close()
        deck.key("b", {"what": "group"})
        deck.open_panel("b")
        deck.wait(lambda: deck.panel("b").get("person"), "the problem on another key")
        self.assertFalse(deck.panel("b")["first"])
        self.assertIn("refused the API key", deck.panel("b")["words"])

    def test_a_changed_certificate_stops_everything_until_it_is_trusted(self):
        def certificate(name):
            files = [os.path.join(self.home.folder, name + end) for end in (".key", ".pem")]
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "30", "-subj", "/CN=127.0.0.1", "-keyout", files[0], "-out", files[1]], check=True, capture_output=True)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(files[1], files[0])
            digest = subprocess.run(["openssl", "x509", "-in", files[1], "-noout", "-fingerprint", "-sha256"], capture_output=True, text=True).stdout
            return context, digest.split("=")[1].strip().replace(":", "").lower()
        (old, saved), (new, shown) = certificate("old"), certificate("new")
        server = Indigo(tls=old)
        self.addCleanup(server.drop)
        # This Mac itself doesn't count as "at home", so the first certificate is put in by hand.
        self.home.set("trustedCertificate.127.0.0.1", saved)
        deck = self.start()
        deck.key("a", {"devices": [1]})
        self.connect(address=f"https://127.0.0.1:{server.port}/")
        deck.wait(lambda: deck.panel("a", "lists"), "the lists over TLS")
        for line in list(server.lines):
            line.close()
        server.tls = new
        asked = len(server.web)
        deck.wait(lambda: deck.panel("a").get("certificate"), "the changed certificate")
        self.assertTrue(deck.panel("a")["person"])
        deck.press("a")
        deck.wait(lambda: deck.alerts, "the alert")
        self.assertEqual(server.commands, [])
        self.assertEqual(server.refusals, 0)
        self.assertEqual(len(server.web), asked)
        # Trusting another than the one that was shown does nothing.
        deck.say("a", {"do": "trust", "new": "AA"})
        time.sleep(0.5)
        self.assertTrue(deck.panel("a").get("certificate"))
        self.assertEqual(deck.panel("a")["certificate"]["new"].replace(":", "")[:8].lower(), shown[:8])
        deck.say("a", {"do": "trust", "new": deck.panel("a")["certificate"]["new"]})
        deck.wait(lambda: deck.panel("a").get("state") == "connected", "the connection after trusting")
        time.sleep(3.2)
        deck.press("a")
        deck.wait(lambda: server.commands, "the press")

    def test_forget_takes_the_key_away(self):
        deck = self.ready()
        deck.say("a", {"do": "forget"})
        deck.wait(lambda: deck.panel("a").get("first"), "the first page again")
        self.assertNotIn("Indigo API key", self.home.security("dump-keychain", self.home.keychain))
        self.assertNotIn("127.0.0.1", self.home.settings())
        self.settle()
        self.assertEqual(self.indigo.lines, [])

    # MARK: Presses

    def test_presses_reach_indigo_once(self):
        deck = self.ready()
        deck.press("a")
        deck.wait(lambda: self.indigo.sent() == [("indigo.device.turnOff", 1, None)], "the lamp going off")
        keys = [("fan", {"devices": [3], "press": "nextSpeed"}, "indigo.speedcontrol.setSpeedLevel"), ("group", {"what": "group", "group": 103}, "indigo.actionGroup.execute"),
                ("variable", {"what": "variable", "variable": 201, "value": "on"}, "indigo.variable.updateValue")]
        for number, (name, settings, command) in enumerate(keys):
            deck.key(name, settings)
            self.settle()
            deck.press(name)
            deck.wait(lambda: len(self.indigo.commands) == number + 2, name)
            self.assertEqual(self.indigo.sent()[-1][0], command)
        # A sensor is only looked at.
        deck.key("s", {"devices": [20]})
        self.settle()
        deck.press("s")
        self.settle()
        self.assertEqual(len(self.indigo.commands), 4)
        self.assertEqual(deck.alerts, [])

    def test_a_variable_changed_in_indigo_shows_on_its_key(self):
        deck = self.ready({"what": "variable", "variable": 201, "value": "on"})
        off = deck.images["a"]
        deck.open_panel("a")
        deck.wait(lambda: deck.panel("a", "chosen"), "what the variable can be set to")
        self.assertEqual((deck.panel("a", "chosen")["now"], deck.panel("a", "chosen")["values"]), ("off", ["on", "off"]))
        self.indigo.change(201, "indigo.Variable", value="on")
        deck.wait(lambda: deck.images["a"] != off, "the key lighting up")
        self.indigo.change(201, "indigo.Variable", value="off")
        deck.wait(lambda: deck.images["a"] == off, "the key as it was")

    def test_a_chosen_icon_is_only_a_picture(self):
        deck = self.ready({"devices": [5]})
        plain = deck.images["a"]
        # A lock with the icon of a lamp, and one with an icon from a newer version.
        deck.key("lamp", {"devices": [5], "icon": "ih.light.can"})
        deck.key("newer", {"devices": [5], "icon": "from.a.newer.version"})
        deck.wait(lambda: "lamp" in deck.images and "newer" in deck.images, "their pictures")
        self.settle()
        self.assertNotEqual(deck.images["lamp"], plain)
        self.assertEqual(deck.images["newer"], plain)
        deck.press("lamp")
        self.settle()
        self.assertEqual(self.indigo.commands, [])
        deck.press("lamp")
        deck.wait(lambda: self.indigo.sent() == [("indigo.device.unlock", 5, None)], "the second press")
        # The panel's pictures come with the plugin.
        for name in ("icons.png", "icons.js", "choose.html", "choose.js", "window.js"):
            self.assertGreater(os.path.getsize(os.path.join(self.home.plugin, "panel", name)), 0, name)

    def test_the_next_key_starts_in_the_folder_used_last(self):
        deck = self.ready()
        deck.open_panel("a")
        deck.say("a", {"do": "chose", "what": "device", "id": 5, "folder": "Hall"})
        deck.say("a", {"do": "chose", "icon": "star"})
        deck.wait(lambda: deck.panel("a", "lists").get("lastFolder") == "Hall" and deck.panel("a", "lists").get("recentIcons") == ["star"], "what was chosen last")
        deck = self.restart()
        deck.key("b")
        deck.open_panel("b")
        deck.wait(lambda: deck.panel("b", "lists"), "the lists after a restart")
        self.assertEqual((deck.panel("b", "lists")["lastFolder"], deck.panel("b", "lists")["recent"]), ("Hall", [5]))

    def test_a_lock_asks_for_a_second_press(self):
        deck = self.ready({"devices": [5]})
        deck.press("a")
        self.settle()
        self.assertEqual(self.indigo.commands, [])
        deck.press("a")
        deck.wait(lambda: self.indigo.sent() == [("indigo.device.unlock", 5, None)], "the second press")
        # Too late is the same as not at all.
        time.sleep(3.2)
        deck.press("a")
        time.sleep(4.5)
        deck.press("a")
        self.settle()
        self.assertEqual(len(self.indigo.commands), 1)

    def test_the_office_shades(self):
        """Three keys, each an action group: any of them acts at once, and the shades themselves settle which one is lit."""
        deck = self.ready({"what": "group", "group": 101})
        deck.wait(lambda: [one["id"] for one in deck.panel("a", "chosen").get("worked", [])] == [11, 12, 13], "the group's devices")
        # What the panel's button asks for: the shades as they are.
        self.indigo.change(11, onState=True, brightness=51)
        self.settle()
        deck.say("a", {"do": "litNow", "group": 104, "devices": []})
        deck.wait(lambda: deck.panel("a", "lit"), "the shades as they are")
        self.assertEqual(deck.panel("a", "lit")["lit"], [{"id": 11, "level": 50}, {"id": 12, "level": 0}, {"id": 13, "level": 0}])
        scenes = {"open": (101, (100, 100, 100)), "normal": (104, (51, 100, 100)), "closed": (102, (0, 0, 0))}
        for name, (group, heights) in scenes.items():
            deck.key(name, {"what": "group", "group": group, "lit": [{"id": 11 + i, "level": height} for i, height in enumerate(heights)]})
        self.settle()
        dark = {name: deck.images[name] for name in scenes}
        deck.press("open")
        # A fifth of a second later: two presses before the first is sent (a few thousandths) count as the last one.
        time.sleep(0.2)
        deck.press("closed")
        deck.wait(lambda: [one[1] for one in self.indigo.sent()] == [101, 102], "Open and then Closed, at once")
        for name, (group, _) in scenes.items():
            deck.press(name)
            self.settle(1)
            self.assertEqual(self.indigo.sent()[-1], ("indigo.actionGroup.execute", group, None))
            self.assertEqual([one for one in scenes if deck.images[one] != dark[one]], [name], "only this one is lit")
        self.assertEqual(deck.alerts, [])

    def test_an_action_group_with_a_lock_asks_for_a_second_press(self):
        deck = self.ready({"what": "group", "group": 105})
        deck.press("a")
        deck.press("a")
        self.settle()
        self.assertEqual(self.indigo.commands, [])
        deck.press("a")
        deck.wait(lambda: self.indigo.sent() == [("indigo.actionGroup.execute", 105, None)], "the second press")

    def test_what_indigo_turns_down_is_said_on_its_own_key(self):
        deck = self.ready()
        deck.key("b", {"devices": [2]})
        self.settle()
        self.indigo.refuses = {1}
        deck.press("a")
        deck.press("b")
        deck.wait(lambda: deck.alerts, "the alert")
        self.settle()
        self.assertEqual(deck.alerts, ["a"])
        self.assertEqual(self.indigo.sent(), [("indigo.device.turnOn", 2, None)])

    def test_a_locked_keychain_loses_nothing(self):
        deck = self.ready()
        self.assertTrue(deck.quit())
        self.home.security("lock-keychain", self.home.keychain)
        deck = self.start()
        deck.key("a", {"devices": [1]})
        deck.open_panel("a")
        deck.wait(lambda: "keychain is locked" in deck.panel("a").get("words", ""), "the word about the keychain")
        # Connect without typing the key doesn't replace it either.
        deck.say("a", {"do": "connect", "home": f"ws://127.0.0.1:{self.indigo.port}", "reflector": ""})
        deck.wait(lambda: deck.panel("a", "refused"), "the same word")
        self.home.security("unlock-keychain", "-p", "test", self.home.keychain)
        deck.wait(lambda: deck.panel("a").get("state") == "connected", "the connection by itself")

    def test_dials(self):
        deck = self.ready()
        deck.key("d", {"devices": [1]}, dial=True)
        self.settle()
        for _ in range(20):
            deck.tell("dialRotate", **dict(deck.payload("d"), payload=dict(deck.payload("d")["payload"], ticks=1, pressed=False)))
            time.sleep(0.02)
        self.settle()
        levels = [value for kind, _, value in self.indigo.sent() if kind == "indigo.dimmer.setBrightness"]
        self.assertEqual(levels[-1], 100)
        self.assertEqual(levels, sorted(levels))
        self.assertLess(len(levels), 8, "a few a second, not one for each tick")
        deck.press("d")
        deck.wait(lambda: self.indigo.sent()[-1][0] == "indigo.device.turnOff", "the dial's press")

    # MARK: Without a connection

    def test_a_press_waits_at_most_three_seconds_and_is_never_sent_later(self):
        deck = self.ready()
        self.indigo.drop()
        deck.press("a")
        pressed = time.monotonic()
        deck.wait(lambda: deck.alerts, "the alert")
        self.assertAlmostEqual(time.monotonic() - pressed, 3, delta=0.4)
        self.indigo.listen()
        deck.wait(lambda: self.indigo.lines and deck.panel("a").get("state") == "connected", "the connection coming back", 40)
        self.settle(1)
        self.assertEqual(self.indigo.commands, [])

    def test_two_presses_while_it_is_away_are_one(self):
        deck = self.ready()
        deck.key("b", {"devices": [1]}, device="virtual")
        self.settle()
        self.indigo.drop()
        time.sleep(0.2)
        deck.press("a")
        time.sleep(0.3)
        deck.press("b")
        # Switched by somebody else meanwhile: the press goes by how it is now.
        self.indigo.devices[1].update(onState=False, brightness=0)
        self.indigo.listen()
        deck.wait(lambda: self.indigo.commands, "the press")
        self.settle(1)
        self.assertEqual(self.indigo.sent(), [("indigo.device.turnOn", 1, None)])
        self.assertEqual(deck.alerts, [])

    def test_damaged_messages_are_left_alone(self):
        deck = self.ready()
        for text in (b"{", b"[]", b"null", b'{"event":7}', b'{"event":"keyDown"}', b'{"event":"willAppear","context":"x","action":"com.other.thing","payload":{}}',
                     b'{"event":"keyDown","context":"a","action":"' + PLUGIN.encode() + b'.control","payload":{"settings":{"devices":"x","level":1e99}}}'):
            deck.plugin.send(text)
        for line in list(self.indigo.lines):
            for text in (b"{", b"7", b'{"message":"patch","objectType":"indigo.Device","objectId":1,"patch":[["change","a.b.c",[1]]]}', b'{"message":"refresh"}'):
                line.send(text)
        self.settle()
        self.assertIsNone(deck.process.poll())
        deck.press("a")
        deck.wait(lambda: self.indigo.commands, "a press afterwards")

    # MARK: After sleep

    def wake(self, name, prepare, then=lambda: None, limit=1.0, after=0.0):
        """The seconds from waking to a press reaching Indigo, with the press made at once."""
        times = []
        for _ in range(3):
            prepare()
            time.sleep(0.3)
            done = len(self.indigo.commands)
            woke = time.monotonic()
            self.deck.tell("systemDidWakeUp")
            self.deck.press("a")
            then()
            self.deck.wait(lambda: len(self.indigo.commands) > done, f"a press after waking ({name})")
            times.append(self.indigo.commands[-1][0] - woke - after)
            self.settle(1)
            self.assertEqual(len(self.indigo.commands), done + 1, "once only")
            # Two words of waking within five seconds are one waking.
            time.sleep(4)
        print(f"\n  {name}: " + ", ".join(f"{one * 1000:.0f} ms" for one in times))
        self.assertLess(max(times), limit)
        self.assertEqual(self.deck.alerts, [])

    def test_from_waking_to_a_press_that_works(self):
        self.ready()
        self.wake("network there, old connection dead", self.indigo.sleep)

        def later(undo):
            def run():
                time.sleep(1.5)
                undo()
            return run
        self.wake("network back after 1.5 s (refused until then)", self.indigo.drop, later(self.indigo.listen), after=1.5)

        def stall():
            self.indigo.sleep()
            self.indigo.stalled = True

        def flow():
            self.indigo.stalled = False
        self.wake("network back after 1.5 s (silent until then)", stall, later(flow), limit=1.4, after=1.5)

    def test_a_program_that_was_only_paused_goes_on(self):
        """Stopped for 75 seconds, longer than the watchdog waits for an answer."""
        deck = self.ready()
        deck.process.send_signal(signal.SIGSTOP)
        time.sleep(75)
        deck.process.send_signal(signal.SIGCONT)
        self.settle(22)
        self.assertIsNone(deck.process.poll(), "it was healthy")
        deck.wait(lambda: deck.panel("a").get("state") == "connected", "the connection")
        deck.press("a")
        deck.wait(lambda: len(self.indigo.commands) == 1, "a press afterwards")

    def test_the_second_word_of_one_waking_keeps_the_new_connection(self):
        deck = self.ready()
        self.indigo.sleep()
        deck.tell("systemDidWakeUp")
        self.settle(1)
        made = self.indigo.made
        deck.tell("systemDidWakeUp")
        self.settle(1)
        self.assertEqual(self.indigo.made, made)

    def test_a_dead_connection_nobody_mentioned(self):
        """No word of waking: the press itself finds out that the line is dead, and is still sent once."""
        deck = self.ready()
        time.sleep(2.5)
        self.indigo.sleep()
        pressed = time.monotonic()
        deck.press("a")
        deck.wait(lambda: self.indigo.commands, "the press")
        print(f"\n  dead connection found by a press: {(self.indigo.commands[0][0] - pressed) * 1000:.0f} ms")
        self.settle(1)
        self.assertEqual(len(self.indigo.commands), 1)
        self.assertEqual(deck.alerts, [])


class FullPage(EndToEnd):
    """36 keys and 6 dials on one deck and 32 keys on another, all live, in a house of 400 devices."""

    def setUp(self):
        super().setUp()
        self.indigo.drop()
        self.indigo = Indigo(extra=400)
        self.addCleanup(self.indigo.drop)

    def test_a_full_page_while_much_changes(self):
        deck = self.ready()
        deck.say("a", {"do": "hello"})
        deck.tell("propertyInspectorDidDisappear", **{k: deck.payload("a")[k] for k in ("action", "context", "device")})
        for i in range(36):
            deck.key(f"k{i}", {"devices": [1000 + i]}, place=i)
        for i in range(6):
            deck.key(f"d{i}", {"devices": [1000 + i]}, dial=True, place=i)
        for i in range(32):
            deck.key(f"v{i}", {"devices": [1000 + i]}, device="virtual", place=i)
        self.settle()
        self.assertEqual(len([c for c in deck.images if c[0] in "kdv"]), 74)

        cpu = deck.cpu()
        heard = len(deck.heard_all)
        time.sleep(20)
        idle = deck.cpu() - cpu
        self.assertEqual(len(deck.heard_all), heard, "nothing is sent when nothing changes")

        cpu, heard, sent = deck.cpu(), len(deck.heard_all), deck.bytes
        start = time.monotonic()
        changes = 0
        while time.monotonic() - start < 20:
            device = 1000 + changes * 7 % 400
            level = changes * 13 % 101
            self.indigo.change(device, onState=level > 0, brightness=level)
            changes += 1
            time.sleep(max(0, start + changes / 50 - time.monotonic()))
        busy = deck.cpu() - cpu
        messages = len(deck.heard_all) - heard
        size = (deck.bytes - sent) / 1e6

        # And a room switched at once: how soon the last key shows it.
        for i in range(36):
            self.indigo.change(1000 + i, onState=True, brightness=50)
        self.settle()
        begun, heard = time.monotonic(), len(deck.heard_all)
        for i in range(36):
            self.indigo.change(1000 + i, onState=True, brightness=77)
        self.settle()
        last = deck.heard_all[-1][0] - begun
        shown = len(deck.heard_all) - heard

        memory = subprocess.run(["ps", "-o", "rss=", "-p", str(deck.process.pid)], capture_output=True, text=True).stdout.strip()
        print(f"\n  74 pictures live, 400 devices: idle {idle / 20 * 100:.1f}% of a core; {changes} changes in 20 s: {busy / 20 * 100:.1f}%,"
              f" {messages} pictures, {size:.1f} MB; a whole room at once: {shown} pictures in {last * 1000:.0f} ms; memory {int(memory) // 1024} MB")
        self.assertLess(idle / 20, 0.02)
        self.assertLess(busy / 20, 0.5)
        self.assertEqual(shown, 74)
        self.assertLess(last, 1)
        self.assertTrue(deck.quit())


def load_tests(loader, _, __):
    suite = loader.loadTestsFromTestCase(EndToEnd)
    suite.addTest(FullPage("test_a_full_page_while_much_changes"))
    return suite


if __name__ == "__main__":
    unittest.main(verbosity=2, warnings="ignore")
