"use strict";
// The settings panel of every House Touch key and dial. The first one asks for the connection and nothing else; once that
// has worked, every key shows its own settings. What the person is doing is kept in `ui` and the page is built from it,
// so news from the plugin never takes away what is being typed.

const ui = { page: null, draft: {}, open: null, view: null, start: null, testing: false, refused: null, fillOpen: false, sure: false, several: false, silent: [], typed: {}, shown: "", late: false, own: false, window: "", ready: false };
let building = false, pressing = false, quiet = false, larger = null, handed = "";
let socket, uuid, action = "", context = "", settings = {}, connection = null, lists = null, chosen = null;

// Stream Deck calls this when the panel opens.
function connectElgatoStreamDeckSocket(port, panelUUID, registerEvent, info, actionInfo) {
  const about = JSON.parse(actionInfo);
  uuid = panelUUID;
  action = about.action;
  context = about.context;
  settings = about.payload?.settings ?? {};
  socket = new WebSocket("ws://127.0.0.1:" + port);
  socket.onopen = () => {
    socket.send(JSON.stringify({ event: registerEvent, uuid: panelUUID }));
    tell({ do: "hello" });
  };
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.event === "didReceiveSettings") settings = message.payload?.settings ?? {};
    else if (message.event === "sendToPropertyInspector") heard(message.payload ?? {});
    else return;
    render(null, true);
  };
  render();
}
window.connectElgatoStreamDeckSocket = connectElgatoStreamDeckSocket;

function tell(payload) { socket.send(JSON.stringify({ event: "sendToPlugin", action, context: uuid, payload })); }

function heard(message) {
  if (message.show === "lists") {
    lists = message;
    return;
  }
  if (message.show === "chosen") { chosen = message; return; }
  if (message.show === "lit") {
    const now = new Map((settings.lit ?? []).map(one => [one.id, one]));
    for (const one of message.lit) now.set(one.id, one);
    ui.silent = message.silent;
    quietly(() => save({ lit: now.size ? [...now.values()] : null }));
    return;
  }
  if (message.show === "refused") { ui.testing = false; ui.refused = message.words; return; }
  if (message.show !== "connection") return;
  connection = message;
  if (ui.testing && message.state !== "trying" && !ui.refused) {
    // Worked: this same panel goes on to the key's own settings.
    if (message.state === "connected") { ui.page = null; ui.draft = {}; ui.testing = false; }
    if (message.state === "problem") ui.testing = false;
  }
}

function save(changes) {
  settings = { ...settings, ...changes };
  for (const name of Object.keys(settings)) if (settings[name] === null || settings[name] === "") delete settings[name];
  socket.send(JSON.stringify({ event: "setSettings", action, context: uuid, payload: settings }));
  if (quiet) { ui.late = ui.own = true; later(); } else render();
}

/// Saves without building the page anew at once: what is saved when a field is left must not take the next field, or the
/// button being clicked, away. The page follows a moment later (`later`).
function quietly(change) {
  quiet = true;
  try { change(); } finally { quiet = false; }
}

// MARK: Building the page

const note = words => element("p", { class: "note" }, words);
const status = (state, words) => element("p", { class: "status " + state, role: "status" }, words);
const field = (name, control) => element("label", {}, element("span", {}, name), control);

function choice(id, name, options, value, changed) {
  const select = element("select", { id, onchange: () => changed(select.value) },
    options.map(([key, words]) => element("option", { value: key, selected: String(key) === String(value) }, words)));
  return field(name, select);
}

/// A field that keeps what is being typed: in `ui.typed` from the first letter, saved when the person goes on, and not
/// before. The browser may also say "change" or "blur" because the page was built anew; that means nothing.
/// `soon`: saved after a pause as well, because picking another key may take the panel away without a word. Not for what
/// would be wrong by halves.
const unsaved = new Map();
function typing(id, name, type, value, more, changed, soon = false) {
  let pause, saved = String(value);
  const keep = text => {
    if (text === saved) return;
    saved = text;
    quietly(() => changed(text));
  };
  const done = () => {
    if (building || ui.typed[id] === undefined) return;
    const text = ui.typed[id];
    delete ui.typed[id];
    unsaved.delete(id);
    clearTimeout(pause);
    keep(text);
  };
  const input = element("input", { id, type, value: ui.typed[id] ?? value, ...more, oninput: () => {
    ui.typed[id] = input.value;
    unsaved.set(id, done);
    clearTimeout(pause);
    if (soon) pause = setTimeout(() => { if (ui.typed[id] !== undefined && input.isConnected) keep(input.value); }, window.typingPause ?? 1500);
  }, onchange: done, onblur: done });
  return field(name, input);
}

const words = (id, name, value, changed, placeholder = "") =>
  typing(id, name, "text", value ?? "", { placeholder }, text => changed(text.trim()));

const number = (id, name, value, least, most, changed) =>
  typing(id, name, "number", value, { min: least, max: most }, text => changed(Math.min(most, Math.max(least, Math.round(Number(text)) || least))));

/// What is chosen from a list, and the button that opens it.
function chooser(id, name, items, chosen, { several = false, empty = "Choose…" }) {
  const names = chosen.map(one => items.find(item => item.id === one)?.name ?? "Not in Indigo");
  const shown = names.length === 0 ? empty : names.length <= 3 ? names.join(", ") : names.length + " chosen";
  return chosenRow(id, name, shown, shown);
}

const chosenRow = (id, name, shown, inside) => element("div", { class: "label" }, element("span", {}, name),
  element("button", { id, type: "button", class: "chosen", "aria-label": `${name}: ${shown}. Change`, onclick: () => openList(id) }, element("span", { class: "name" }, inside), element("span", {}, "Change")));

// MARK: Choosing: the list takes the whole panel

/// The lists a key chooses from: what is in them, what is chosen, and what choosing does.
const choosers = {
  thing: () => {
    const ids = settings.devices ?? [], several = what() === "device" && (ui.several || ids.length > 1);
    const common = { name: several ? "Devices" : kinds[what()], several, items: several ? lists.items.filter(item => !item.alone) : lists.items, recent: lists.recent };
    if (what() === "group") return { ...common, what: "action groups", chosen: settings.group ? [settings.group] : [], pick: id => {
      Object.assign(ui, { silent: [], typed: {} });
      save({ group: id, lit: null, askFirst: null, lastName: nameOf(lists.items, id) });
    } };
    if (what() === "variable") return { ...common, what: "variables", chosen: settings.variable ? [settings.variable] : [], pick: id => {
      ui.typed = {};
      save({ variable: id, value: null, otherValue: null, lit: null, lastName: nameOf(lists.items, id) });
    } };
    return { ...common, what: "devices", chosen: ids, pick: id => {
      const devices = several ? toggled(ids, id) : [id];
      const kept = several && ["toggle", "on", "off"].includes(settings.press ?? "toggle") ? {} : fresh;
      save({ ...kept, devices: devices.length ? devices : null, lastName: nameOf(lists.items, devices[0]) });
    } };
  },
  lit: () => {
    const lit = settings.lit ?? [];
    return { name: "Lit when", what: "devices", several: true, items: lists.devices ?? [], chosen: lit.map(one => one.id), pick: id => {
      // A device comes in as it is now.
      if (lit.some(one => one.id === id)) setLit(lit.filter(one => one.id !== id)); else askLit([id]);
    } };
  },
  icon: () => ({ name: "Icon", what: "icons", several: true, icons: true, chosen: [icons.has(settings.icon) ? settings.icon : "auto"], recent: lists.recentIcons,
    pick: name => save({ icon: name === "auto" ? null : name }) }),
};
const kinds = { device: "Device", group: "Action Group", variable: "Variable" };

/// As plain data, for the larger window too. What comes first, and which folder, stays as it was when the list was opened.
function listNow() {
  const { recent, pick, ...list } = choosers[ui.open]();
  ui.start ??= { folder: lists.lastFolder, top: list.several && !list.icons ? [{ title: "Chosen", ids: list.chosen }] : [{ title: "Recent", ids: recent ?? [] }] };
  return { id: ui.open, ...list, ...ui.start };
}

function openList(id) {
  Object.assign(ui, { open: id, start: null, view: null, window: "", ready: false });
  render(id + "-search");
  // A list opens at its top, with what was chosen last first: the key's page may have been scrolled to the short
  // list of icons, and the list kept that, so its first rows were hidden above the search field.
  window.scrollTo(0, 0);
}

function closeList() {
  const was = ui.open;
  Object.assign(ui, { open: null, start: null, view: null, window: "", several: false });
  render(was);
}

function pickFrom(id) {
  const { several, icons: grid, items, chosen, pick } = choosers[ui.open]();
  // What is chosen already stays as it is, with all that was set for it.
  if (!several && chosen.includes(id)) return closeList();
  tell(grid ? { do: "chose", icon: id } : { do: "chose", what: ui.open === "lit" ? "device" : what(), id, folder: folderOf(items.find(item => item.id === id) ?? {}) });
  const was = ui.open;
  if (!several) Object.assign(ui, { open: null, start: null, view: null });
  pick(id);
  if (!several) document.getElementById(was)?.focus();
}

function listPage() {
  const list = listNow();
  if (!ui.view) [ui.view, ui.first] = [startView(list), true];
  const act = { pick: pickFrom, close: closeList, redraw: focus => render(focus), larger: ui.window ? null : openLarger };
  return [ui.window === "failed" && note("No window opened. Choose here."), chooserPage(list, ui.view, act)];
}

/// Elgato lets a panel open a window of its own. Where none comes, the list here goes on as it is.
function openLarger() {
  ui.window = "opening";
  handed = "";
  try { larger = window.open("choose.html", "house-touch-choose"); } catch { larger = null; }
  setTimeout(() => { if (ui.window === "opening") { ui.window = "failed"; render(); } }, larger ? 2000 : 0);
  clearInterval(watching);
  if (larger) watching = setInterval(watch, 500);
  render();
}

/// Its own red button closes it without a word.
let watching;
function watch() {
  if (larger && !larger.closed) return;
  clearInterval(watching);
  if (!larger) return;
  larger = null;
  ui.window = "";
  ui.own = true;
  render();
}

window.addEventListener("message", ({ source, data }) => {
  const said = data?.houseTouch;
  if (!said) return;
  // One that came up after the choosing was over.
  if (said.ready && source !== larger) return source.postMessage({ houseTouch: { close: true } }, "*");
  if (!larger || source !== larger) return;
  if (said.ready) { ui.window = "open"; handed = ""; render(); }
  if (!ui.open) return;
  if (said.pick !== undefined) pickFrom(said.pick);
  if (said.close) closeList();
});

/// The larger window shows the same list, and goes when the choosing is over or this panel goes away.
function handOver() {
  if (!larger) return;
  if (!ui.open) { larger.postMessage({ houseTouch: { close: true } }, "*"); larger = null; return; }
  if (ui.window !== "open") return;
  const list = listNow(), text = JSON.stringify(list);
  if (text !== handed) { handed = text; larger.postMessage({ houseTouch: { list } }, "*"); }
}

const toggled = (list, one) => (list ?? []).includes(one) ? list.filter(other => other !== one) : [...(list ?? []), one];
const setLit = lit => save({ lit: lit.length ? lit : null });
const askLit = devices => tell({ do: "litNow", group: settings.group, variable: settings.variable, devices });
const nameOf = (list, id) => list?.find(item => item.id === id)?.name ?? "";

// MARK: The connection

function connectionPage() {
  const first = connection.first;
  const draft = ui.draft;
  const typed = (id, name, type, start, placeholder) => {
    draft[id] ??= start;
    const input = element("input", { id, type, value: draft[id], placeholder, autocomplete: "off", spellcheck: "false", oninput: () => { draft[id] = input.value; },
      onkeydown: event => { if (event.key === "Enter") connect(); } });
    return field(name, input);
  };
  const out = [
    element("h1", {}, first ? "Connect to Indigo" : "Connection"),
    first && note("Once for all keys and dials."),
    typed("home", "Address", "text", connection.home, "indigo-mac.local or 192.168.1.20"),
    typed("key", "API key", "password", "", connection.hasKey ? "Saved. Leave empty to keep it." : "From your Indigo account"),
    typed("reflector", "Reflector", "text", connection.reflector, "Optional, for away from home"),
    element("div", { class: "row" },
      element("button", { id: "connect", type: "button", class: "main", disabled: ui.testing, onclick: connect }, ui.testing ? "Connecting…" : first ? "Connect" : "Connect and Test"),
      !first && element("button", { id: "back", type: "button", onclick: () => { ui.page = null; ui.draft = {}; ui.refused = null; render(); } }, "Back to This Key")),
  ];
  if (ui.refused) out.push(status("problem", ui.refused));
  else if (connection.state !== "setup" || !first) out.push(status(connection.state, connection.words));
  if (connection.certificate) {
    const { host, saved, new: presented } = connection.certificate;
    out.push(note(`Saved for ${host}:`), element("code", {}, saved), note("Shown now:"), element("code", {}, presented),
      element("button", { id: "trust", type: "button", onclick: () => { ui.testing = true; tell({ do: "trust", new: presented }); render(); } }, "Trust the New Certificate"));
  }
  if (!first || connection.hasKey) {
    out.push(element("hr"), ui.sure
      ? element("div", { class: "row" }, note("Erases the address and the API key here. Your keys stay."),
          element("button", { id: "forget-yes", type: "button", onclick: () => { Object.assign(ui, { sure: false, draft: {}, refused: null, page: null }); tell({ do: "forget" }); } }, "Forget"),
          element("button", { id: "forget-no", type: "button", onclick: () => { ui.sure = false; render(); } }, "Cancel"))
      : element("button", { id: "forget", type: "button", class: "link", onclick: () => { ui.sure = true; render(); } }, "Forget This Connection…"));
  }
  return out;
}

async function connect() {
  if (ui.testing) return;
  ui.testing = true;
  ui.refused = null;
  // Out of the field, so that the answer may change the page.
  document.activeElement?.blur();
  const message = { do: "connect", home: ui.draft.home ?? "", reflector: ui.draft.reflector ?? "" };
  render();
  const key = (ui.draft.key ?? "").trim();
  if (key) {
    try { message.sealed = await seal(key); } catch {
      // Never in plain text: the Stream Deck app writes what passes through it into its logs.
      Object.assign(ui, { testing: false, refused: "The API key couldn’t be encrypted here, so nothing was sent. Quit and reopen the Stream Deck app, then try again." });
      return render();
    }
  }
  tell(message);
}

/// The key goes through Stream Deck to the plugin, so it is sealed for the plugin first.
async function seal(key) {
  const bytes = text => Uint8Array.from(atob(text), character => character.charCodeAt(0));
  const text = data => btoa(String.fromCharCode(...new Uint8Array(data)));
  const curve = { name: "ECDH", namedCurve: "P-256" };
  const theirs = await crypto.subtle.importKey("raw", bytes(connection.sealKey), curve, false, []);
  const own = await crypto.subtle.generateKey(curve, false, ["deriveBits"]);
  const shared = await crypto.subtle.deriveBits({ name: "ECDH", public: theirs }, own.privateKey, 256);
  const base = await crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveKey"]);
  const encode = words => new TextEncoder().encode(words);
  const secret = await crypto.subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(), info: encode("House Touch API key") },
    base, { name: "AES-GCM", length: 256 }, false, ["encrypt"]);
  const nonce = crypto.getRandomValues(new Uint8Array(12));
  const box = await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, secret, encode(key));
  return { from: text(await crypto.subtle.exportKey("raw", own.publicKey)), nonce: text(nonce), box: text(box) };
}

// MARK: The key's own settings

const what = () => settings.what ?? "device";
const isSet = () => Boolean(settings.devices?.length || settings.group || settings.variable);
const fresh = { press: null, level: null, step: null, speed: null, reading: null };

const forms = {
  device() {
    const ids = settings.devices ?? [], several = ui.several || ids.length > 1;
    const out = [chooser("thing", several ? "Devices" : "Device", lists.items, ids, { several })];
    if (!ids.length || chosen?.what !== "device") return out;
    const presses = chosen.presses ?? [];
    if (presses.length) {
      const press = settings.press === "speed" ? "speed:" + (settings.speed ?? 1) : settings.press ?? "toggle";
      const options = presses.map(one => [one.key, one.name]);
      if (!presses.some(one => one.key === press)) options.unshift([press, "Not possible here"]);
      out.push(choice("press", "When pressed", options, press, value => {
        const [name, speed] = value.split(":");
        save({ ...fresh, press: name, speed: speed ? Number(speed) : null });
      }));
      if (press === "level") out.push(number("level", "Brightness %", settings.level ?? 50, 1, 100, value => save({ level: value })));
      if (press === "brighter" || press === "dimmer") out.push(number("step", "Steps of %", settings.step ?? 10, 1, 50, value => save({ step: value })), note("Hold the key to go on."));
    }
    if (chosen.readings?.length > 1) out.push(choice("reading", "Shows", chosen.readings.map(one => [one.key, one.name]), chosen.reading, value => save({ reading: value })));
    if (presses.length && chosen.asks) out.push(note("Asks for a second press within 4 seconds."));
    if (presses.length && chosen.through) out.push(note("Goes through the room’s shade variable, so a press waits until the shades have stopped."));
    if (chosen.turns) {
      out.push(choice("dialChooses", "On a dial", [["no", "Turning changes it at once"], ["yes", "Turn to choose, press to set"]],
        settings.dialChooses ? "yes" : "no", value => save({ dialChooses: value === "yes" ? true : null })));
    }
    if (chosen.aims) out.push(note("On a dial, turn to choose a height, then press the dial to set it. Nothing moves while you turn, and the choice is forgotten after 10 seconds."));
    if (presses.length && !several && !lists.items.find(item => item.id === ids[0])?.alone) {
      out.push(element("button", { id: "several", type: "button", class: "link", onclick: () => { ui.several = true; openList("thing"); } }, "More Devices on This Key…"));
    }
    return out;
  },
  group() {
    const out = [chooser("thing", "Action group", lists.items, settings.group ? [settings.group] : [], {})];
    if (!settings.group) return out;
    if (chosen?.what === "group") {
      if (chosen.mustAsk) out.push(note("This group may work a lock or a garage door, so it asks for a second press within 4 seconds."));
      else {
        const auto = chosen.asksAutomatically ? "Automatic: asks first" : "Automatic: runs at once";
        const now = settings.askFirst === true ? "yes" : settings.askFirst === false ? "no" : "auto";
        out.push(choice("askFirst", "Before running", [["auto", auto], ["yes", "Ask for a second press"], ["no", "Run on one press"]], now,
          value => save({ askFirst: value === "auto" ? null : value === "yes" })));
        if (!chosen.contentsKnown) out.push(note("Without the House Touch plugin in Indigo, this key can’t see what the group does. If it unlocks or opens anything, choose Ask for a second press."));
      }
    }
    if (chosen?.through) out.push(note("This group moves shades that a shade variable moves too, so a press waits until they have stopped."));
    return [...out, ...litSection()];
  },
  variable() {
    const out = [chooser("thing", "Variable", lists.items, settings.variable ? [settings.variable] : [], {})];
    if (!settings.variable) return out;
    if (chosen?.readOnly) return [...out, note("Indigo doesn’t let this one be changed, so the key only shows it.")];
    // Another value leaves the devices another way.
    const set = value => { if (value !== (settings.value ?? "")) save({ value: value || null, lit: null }); };
    out.push(words("value", "Set to", settings.value, set, "Click one below, or type it"));
    if (chosen?.values?.length) out.push(element("div", { class: "label" }, element("span", {}), element("div", { class: "values", role: "group", "aria-label": "Set to" },
      chosen.values.map(value => element("button", { type: "button", id: "set-" + value, "aria-label": "Set to " + value, "aria-pressed": String(value === settings.value), onclick: () => { delete ui.typed.value; set(value); render(); } }, value)))));
    if (!settings.value) out.push(status("problem", "No value yet: this key only shows the variable. A press does nothing, and it never lights up. Click or type the value it should set."));
    else {
      out.push(words("otherValue", "Switch with", settings.otherValue, value => save({ otherValue: value || null }), "Optional second value"));
      if (chosen?.through) out.push(note("This variable moves shades, so a press waits until they have stopped."));
      out.push(...litSection());
    }
    return out;
  },
};

/// The devices that say whether a key is lit: of an action group always, of a variable instead of its value. Those that
/// the group or variable works are there from the start, to be filled in without moving anything.
function litSection() {
  const group = what() === "group", lit = settings.lit ?? [], worked = chosen?.worked ?? [], list = lists.devices ?? [];
  const out = [element("hr"), chooser("lit", "Lit when", list, lit.map(one => one.id), { several: true, empty: group ? "Never" : `It is “${settings.value}”` })];
  if (group && !lit.length) {
    out.push(status("problem", "This key can’t show yet whether things are as the group makes them. " + (worked.length
      ? "Type below how the group leaves each device (a shade: 0 is closed, 100 is open). Or, once the group has run and everything has stopped, click Use How They Are Now."
      : "Once the group has run and everything has stopped, choose its devices under Lit when: each is taken as it is then, and can be corrected.")));
  }
  const place = id => { const at = list.findIndex(item => item.id === id); return at < 0 ? list.length : at; };
  const rows = [...lit.map(one => ({ id: one.id, dims: one.level !== undefined })), ...worked.filter(one => !lit.some(other => other.id === one.id))].sort((a, b) => place(a.id) - place(b.id));
  // Into what is set by then, which may be more than when this was drawn.
  const set = (id, value) => {
    const lit = settings.lit ?? [];
    setLit(value === null ? lit.filter(one => one.id !== id) : lit.some(one => one.id === id) ? lit.map(one => one.id === id ? { id, ...value } : one) : [...lit, { id, ...value }]);
  };
  if (rows.length) out.push(element("div", { class: "fields" }, rows.map(({ id, dims }) => {
    const name = nameOf(list, id) || "Not in Indigo", at = "lit-at-" + id, one = lit.find(one => one.id === id), now = worked.find(one => one.id === id)?.now;
    return dims ? typing(at, name + " %", "number", one?.level ?? "", { min: 0, max: 100, placeholder: now === undefined ? "" : "now " + now },
      text => set(id, text.trim() === "" ? null : { level: Math.min(100, Math.max(0, Math.round(Number(text)) || 0)) }), true)
      : choice(at, name, [["", "Doesn’t count"], ["true", "On"], ["false", "Off"]], one ? one.on : "", value => set(id, value === "" ? null : { on: value === "true" }));
  })));
  if (lit.length || worked.length) out.push(element("div", { class: "row" },
    element("button", { id: "now", type: "button", onclick: () => askLit((settings.lit ?? []).map(one => one.id)) }, "Use How They Are Now"), note("Only reads them. Nothing moves.")));
  const silent = ui.silent.filter(name => lit.some(one => nameOf(list, one.id) === name));
  if (silent.length) out.push(status("problem", `${silent.join(", ")}: no answer, so check the number.`));
  if (lit.length) out.push(note("The key is blue with a white border while all of them are so, within 5%." + (lit.length < rows.length ? " Empty ones don’t count." : "")));
  else if (!group) out.push(note(`The key is blue with a white border while the variable is “${settings.value}”. To go by the devices instead, say here how this value leaves them.`));
  return out;
}

/// "Icon: Automatic", with a short list under it of pictures that fit this key, in plain words, and the whole library
/// behind "More Icons…". Not a browser's own drop-down: that can't show pictures.
function iconSection() {
  if (!icons.size) return [];
  const ready = (chosen?.what === what() ? chosen.icons ?? [] : []).filter(one => icons.has(one.name));
  const icon = icons.get(settings.icon), shown = icon ? ready.find(one => one.name === icon.name)?.words ?? icon.plain ?? icon.words : "Automatic";
  const inside = [element("span", { class: "name" }, [icon && pictures(icon), shown]), element("span", { "aria-hidden": "true" }, ui.ready ? "▲" : "▼")];
  const out = [element("div", { class: "label" }, element("span", {}, "Icon"),
    element("button", { id: "icon", type: "button", class: "chosen", "aria-label": `Icon: ${shown}. Change`, "aria-expanded": String(ui.ready), "aria-controls": "ready", onclick: () => showReady(!ui.ready) }, inside))];
  if (ui.ready) {
    const take = name => {
      if (name) tell({ do: "chose", icon: name });
      ui.ready = false;
      save({ icon: name });
      document.getElementById("icon")?.focus();
    };
    const row = (id, words, pressed, inside, pick) => element("button", { id: "ready-" + id, type: "button", "aria-pressed": String(pressed), onclick: pick }, inside, element("span", {}, words));
    const more = icon && !ready.some(one => one.name === icon.name);
    const list = element("div", { id: "ready", class: "ready", role: "group", "aria-label": "Icon" },
      row("auto", "Automatic", !icon, element("span", { class: "pictures", "aria-hidden": "true" }, "A"), () => take(null)),
      ready.map(one => row(one.name, one.words, one.name === icon?.name, pictures(icons.get(one.name)), () => take(one.name))),
      row("more", "More Icons…", more, element("span", { class: "pictures", "aria-hidden": "true" }, "…"), () => { ui.ready = false; openList("icon"); }));
    // One stop for the Tab key, then the arrow keys, as in the long lists.
    const stops = [...list.children], stop = stops.find(one => one.getAttribute("aria-pressed") === "true") ?? stops[0];
    for (const one of stops) one.tabIndex = one === stop ? 0 : -1;
    list.addEventListener("keydown", event => chooserKeys(event, null, list, null, { close: () => showReady(false) }));
    out.push(list);
  }
  if (chosen?.guessed && !icon) out.push(note("Guessed. “What is this?” in House Touch sets every key."));
  return out;
}

function showReady(open) {
  ui.ready = open;
  render(open ? undefined : "icon");
  if (!open) return;
  const list = document.getElementById("ready");
  list?.querySelector("[tabindex='0']")?.focus({ preventScroll: true });
  list?.scrollIntoView({ block: "nearest" });
}

function keyPage() {
  const out = [];
  if (ui.open && lists && !connection.person) return lists.what === what() ? listPage() : [note("Loading…")];
  if (connection.person) {
    out.push(status("problem", connection.words), element("button", { id: "fix", type: "button", class: "main", onclick: openConnection }, "Look at the Connection"));
  } else if (connection.state !== "connected") {
    out.push(status(connection.state === "trying" ? "trying" : "problem", connection.words));
  }
  if (lists) {
    const turn = value => {
      Object.assign(ui, { silent: [], several: false, typed: {}, ready: false });
      settings = {};
      save({ what: value });
      openList("thing");
    };
    // A new key: one click for the kind, and one in its list.
    if (!isSet()) out.push(element("div", { class: "label" }, element("span", {}, "This key is a"), element("div", { class: "values", role: "group", "aria-label": "This key is a" },
      Object.entries(kinds).map(([kind, name]) => element("button", { type: "button", id: "what-" + kind, onclick: () => turn(kind) }, name + "…")))));
    else out.push(choice("what", "This key", Object.entries(kinds), what(), turn));
    if (lists.what === what()) {
      if (isSet()) out.push(...forms[what()](), words("name", "Name", settings.name, value => save({ name: value || null }), "Its own name"), ...iconSection());
      if (what() !== "variable") out.push(fillSection());
    }
  } else if (!connection.person) {
    out.push(note("The lists come from Indigo as soon as it answers."));
  }
  out.push(element("hr"), element("button", { id: "connection", type: "button", class: "link", onclick: openConnection }, "Connection…"));
  return out;
}

function openConnection() {
  Object.assign(ui, { ready: false, page: "connection", draft: {}, refused: null, sure: false });
  render();
}

function fillSection() {
  const on = connection.fill && connection.fillWhat === what();
  const box = element("details", { id: "fill", open: ui.fillOpen || on, ontoggle: event => { ui.fillOpen = event.target.open; } },
    element("summary", { id: "fill-head" }, "Add Many Keys Quickly…"),
    choice("fill-folder", "From folder", [[0, "Off"], ...lists.folders.map(one => [one.id, one.name])], on ? connection.fillFolder : 0, value => tell({ do: "fill", what: what(), folder: Number(value) })),
    note(on ? "On. Every new key you drag onto a deck takes the next one from this folder by itself. Off again after 15 minutes."
      : "Choose a folder, then drag this action onto as many keys as you like: each takes the next one from it."));
  return box;
}

// MARK: Drawing it

/// `news`: something came from the plugin, rather than from the person. It waits while a field is being typed in. What the
/// person did in the field before (`ui.own`) shows at once, unless typing has gone on in this one.
function render(focus, news = false) {
  if (!connection) return;
  const panel = document.getElementById("panel"), field = document.activeElement;
  // Nor is a button taken away between the mouse going down on it and up again: the click would be lost.
  if (pressing || news && field?.matches?.("input") && panel.contains(field) && !(ui.own && ui.typed[field.id] === undefined)) { ui.late = true; return; }
  ui.late = ui.own = false;
  const page = (connection.first || ui.page === "connection" ? connectionPage() : keyPage()).filter(Boolean);
  // News that changes nothing here leaves the page alone.
  if (ui.first) [focus, ui.first] = [focus ?? ui.open + "-search", false];
  handOver();
  const shown = JSON.stringify(settings) + page.map(one => one.outerHTML).join("");
  if (news && shown === ui.shown) return;
  ui.shown = shown;
  building = true;
  swap(panel, page, focus ?? undefined);
  building = false;
}

// The panel goes away when another key is clicked: what was typed last is saved.
window.addEventListener("pagehide", () => {
  for (const done of [...unsaved.values()]) done();
  larger?.postMessage({ houseTouch: { close: true } }, "*");
});

// What waited while somebody typed or held the mouse down. Always a moment later, when the browser is done with leaving
// one field, entering the next and the click, in whichever order it does that.
function later() { setTimeout(() => { if (ui.late) render(null, true); }, 0); }
document.addEventListener("focusout", () => { if (!building) later(); });
let letGo;
document.addEventListener("pointerdown", () => { clearTimeout(letGo); pressing = true; }, true);
const released = () => { clearTimeout(letGo); if (pressing) { pressing = false; later(); } };
// The click comes after the mouse going up, and what it does comes first.
window.addEventListener("pointerup", () => { clearTimeout(letGo); letGo = setTimeout(released, 50); }, true);
for (const event of ["pointercancel", "click"]) window.addEventListener(event, released, true);
window.addEventListener("blur", ({ target }) => { if (target === window) released(); }, true);
// A list's own window can swallow the mouse going up. A field says "change" too, when it is left with the mouse still down.
window.addEventListener("change", ({ target }) => { if (target.matches?.("select")) released(); }, true);
window.addEventListener("pointermove", ({ buttons }) => { if (!buttons) released(); }, true);
