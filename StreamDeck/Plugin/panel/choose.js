"use strict";
// Choosing from a long list, a device or an icon: the same page in the settings panel, which it then fills, and in the
// larger window. `list` is plain data, so that it can be handed to the other window:
//   { id, name, what, several, items: [{ id, name, folder }], chosen: [ids], top: [{ title, ids }], folder }
//   { id: "icon", name, what, icons: true, several: true, chosen: [name or "auto"], top: [{ title, ids }] }

function element(tag, attributes = {}, ...children) {
  const made = document.createElement(tag);
  for (const [name, value] of Object.entries(attributes)) {
    if (name.startsWith("on")) made.addEventListener(name.slice(2), value);
    else if (value === true) made.setAttribute(name, "");
    else if (value !== false && value != null) made.setAttribute(name, value);
  }
  // Always as text, never as HTML: names come from Indigo.
  made.append(...children.flat().filter(child => child != null && child !== false));
  return made;
}

// The app's own icon library, as a file made with the plugin, with one picture of them all.
const library = window.library ?? { groups: [] };
const icons = new Map(library.groups.flatMap(group => group.icons).map(icon => [icon.name, icon]));

function picture(at) {
  const { cell, columns, rows } = library;
  return element("span", { class: "picture", "aria-hidden": "true", style: `width:${cell}px;height:${cell}px;background-size:${columns * cell}px ${rows * cell}px;background-position:-${at % columns * cell}px -${Math.floor(at / columns) * cell}px` });
}

const pictures = icon => element("span", { class: "pictures" }, picture(icon.off), icon.on !== undefined && picture(icon.on));

const folderOf = item => item.folder || "No folder";

/// What is open at first: the folder of what is chosen, or else the one used last.
function startView(list) {
  const chosen = !list.icons && !list.several && list.items.find(item => list.chosen.includes(item.id));
  return { search: "", open: new Set([chosen ? folderOf(chosen) : list.folder]) };
}

/// `act`: pick(id), close(), redraw(focus), and larger() where there is a larger window to open.
function chooserPage(list, view, act) {
  const wanted = view.search.toLowerCase().split(/\s+/).filter(Boolean);
  const fits = text => wanted.every(word => text.toLowerCase().includes(word));
  const search = element("input", { id: list.id + "-search", type: "search", placeholder: "Search " + list.what, "aria-label": "Search " + list.what, value: view.search,
    oninput: () => { view.search = search.value; act.redraw(); } });
  const head = element("div", { class: "head" },
    element("button", { id: list.id + "-done", type: "button", onclick: () => act.close() }, list.several ? "Done" : "‹ Back"), search,
    act.larger && element("button", { id: "larger", type: "button", onclick: () => act.larger() }, "Larger Window…"));
  const choices = element("div", { class: list.icons ? "choices icons" : "choices", id: list.id + "-list" });
  const section = (title, rows, head) => element("section", { role: "group", "aria-label": title }, head ?? element("h2", { "aria-hidden": "true" }, title), element("div", { class: "rows" }, rows));
  const chosen = id => list.chosen.includes(id);
  (list.icons ? iconSections : itemSections)();

  // One stop for the Tab key; the arrow keys go from there. While searching, Return takes the first one found.
  const stops = [...choices.querySelectorAll("button")], first = choices.querySelector("[data-choice]");
  const stop = stops.find(one => one.getAttribute("aria-pressed") === "true") ?? stops[0];
  for (const one of stops) one.tabIndex = one === stop ? 0 : -1;
  if (wanted.length) first?.classList.add("first");
  if (!stops.length) choices.append(element("p", { class: "note", role: "status" }, wanted.length ? "Nothing by that name." : "Indigo has none."));
  const page = element("div", { class: "chooser", onkeydown: event => chooserKeys(event, search, choices, wanted.length ? first : null, act) }, head, choices);
  return page;

  function itemSections() {
    const row = (item, where) => element("button", { type: "button", "data-choice": true, id: list.id + where + item.id, "aria-pressed": String(chosen(item.id)), title: where === "-" ? null : folderOf(item), onclick: () => act.pick(item.id) },
      element("span", { class: "mark", "aria-hidden": "true" }, chosen(item.id) ? "✓" : ""), element("span", {}, item.name));
    const folders = new Map();
    for (const item of list.items) {
      if (!fits(item.name + " " + folderOf(item))) continue;
      if (!folders.has(folderOf(item))) folders.set(folderOf(item), []);
      folders.get(folderOf(item)).push(item);
    }
    if (!wanted.length) {
      for (const { title, ids } of list.top) {
        const items = ids.map(id => list.items.find(item => item.id === id)).filter(Boolean);
        if (items.length) choices.append(section(title, items.map(item => row(item, "-top-"))));
      }
    }
    // The folder used last comes first, so the next key starts where the last one ended.
    const names = [...folders.keys()];
    if (folders.has(list.folder)) names.unshift(...names.splice(names.indexOf(list.folder), 1));
    for (const name of names) {
      const items = folders.get(name), open = wanted.length || folders.size === 1 || view.open.has(name);
      const fold = !wanted.length && folders.size > 1 && element("button", { type: "button", class: "folder", id: list.id + "-folder-" + name, "aria-expanded": String(open), "aria-label": `${name}, ${items.length}`,
        onclick: () => { if (!view.open.delete(name)) view.open.add(name); act.redraw(list.id + "-folder-" + name); } },
        element("span", { class: "mark", "aria-hidden": "true" }, open ? "▾" : "▸"), element("span", {}, name), element("span", { class: "count" }, String(items.length)));
      choices.append(open ? section(name, items.map(item => row(item, "-")), fold || undefined) : fold);
    }
  }

  function iconSections() {
    const option = (name, words, inside, label, where = "-") => element("button", { type: "button", "data-choice": true, id: list.id + where + name, title: words, "aria-label": label, "aria-pressed": String(chosen(name)), onclick: () => act.pick(name) },
      inside, element("span", { "aria-hidden": "true" }, words));
    const one = (icon, where) => option(icon.name, icon.words, pictures(icon), icon.words + (icon.on !== undefined ? ", with an on shape" : ""), where);
    if (!wanted.length) {
      choices.append(section("Automatic", [option("auto", "Automatic", element("span", { class: "pictures" }, "A"), "Automatic: the picture that fits the key"),
        ...list.top.flatMap(({ ids }) => ids.map(name => icons.get(name)).filter(Boolean).map(icon => one(icon, "-top-")))], list.top.some(({ ids }) => ids.length) ? element("h2", { "aria-hidden": "true" }, "Automatic, and used last") : undefined));
    }
    for (const group of library.groups) {
      const found = fits(group.name) ? group.icons : group.icons.filter(icon => fits(icon.search));
      if (found.length) choices.append(section(group.name, found.map(icon => one(icon))));
    }
  }
}

/// Arrow keys move, Return chooses, Escape goes back.
function chooserKeys(event, search, choices, first, act) {
  const stops = [...choices.querySelectorAll("button")], at = stops.indexOf(document.activeElement), searching = document.activeElement === search;
  if (event.key === "Escape") {
    event.preventDefault();
    return act.close();
  }
  if (event.key === "Enter" && searching) {
    event.preventDefault();
    return first?.click();
  }
  if (at < 0 && !(searching && event.key === "ArrowDown")) return;
  const here = document.activeElement.getBoundingClientRect();
  // The nearest one in the next row up or down, also across headings.
  const row = (list, sign) => {
    let best, least = Infinity;
    for (const one of list) {
      const there = one.getBoundingClientRect(), away = sign * (there.top - here.top), distance = away * 1000 + Math.abs(there.left - here.left);
      if (away > 1 && distance < least) [best, least] = [one, distance];
    }
    return best;
  };
  let next;
  switch (event.key) {
    case "ArrowRight": next = stops[at + 1]; break;
    case "ArrowLeft": next = stops[at - 1]; break;
    case "ArrowDown": next = searching ? first ?? stops[0] : row(stops.slice(at + 1), 1); break;
    case "ArrowUp": next = row(stops.slice(0, at), -1) ?? search; break;
    case "Home": next = stops[0]; break;
    case "End": next = stops.at(-1); break;
    default: return;
  }
  event.preventDefault();
  if (!next) return;
  if (next !== search) for (const one of stops) one.tabIndex = one === next ? 0 : -1;
  next.focus({ preventScroll: true });
  next.scrollIntoView({ block: "nearest" });
}

/// Puts a page in place of the one before, and leaves the focus, the caret and the scrolling where they were. A number
/// field doesn't say what is marked in it: all of it, as the Tab key does.
function swap(panel, page, focus) {
  const field = document.activeElement, active = field?.id, from = field?.selectionStart, to = field?.selectionEnd, scrolled = window.scrollY;
  panel.replaceChildren(...page);
  window.scrollTo(0, scrolled);
  const back = document.getElementById(focus ?? active ?? "");
  if (!back) return;
  back.focus({ preventScroll: focus === undefined });
  if (back.id !== active) return;
  if (back.type === "number") back.select();
  else if (typeof from === "number" && ["text", "search", "password"].includes(back.type)) back.setSelectionRange(from, to);
}
