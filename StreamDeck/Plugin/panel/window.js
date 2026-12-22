"use strict";
// The larger window. The settings panel that opened it hands it the list, and gets back what is chosen; this window knows
// nothing of the key or of Indigo.

let list = null, view = null;
const panel = window.opener;
const say = words => panel?.postMessage({ houseTouch: words }, "*");

function draw(focus) {
  const act = { pick: id => say({ pick: id }), close: () => { say({ close: true }); window.close(); }, redraw: draw };
  swap(document.getElementById("panel"), [chooserPage(list, view, act)], focus);
}

window.addEventListener("message", ({ source, data }) => {
  const told = data?.houseTouch;
  if (source !== panel || !told) return;
  if (told.close) return window.close();
  if (!told.list) return;
  const fresh = list?.id !== told.list.id || list?.what !== told.list.what;
  list = told.list;
  if (fresh) view = startView(list);
  document.title = list.name;
  draw(fresh ? list.id + "-search" : undefined);
});

say({ ready: true });
