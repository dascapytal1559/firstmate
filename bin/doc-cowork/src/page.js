// The document co-working page: one Markdown document, edited live against the
// document server (bin/fm-doc-server.mjs) inside a Lavish page.
//
// It reads its settings from <script id="doc-config">, written by
// bin/fm-doc.mjs: the document id, the server port and key, the file's name,
// and the last copy, shown read-only whenever the server cannot be reached.
// The server is found at this page's own host name, so the page works the same
// on loopback and over the tailnet.
import { EditorState, EditorSelection, Compartment, StateEffect, StateField, ChangeSet, Transaction, Prec } from "@codemirror/state";
import { EditorView, Decoration, ViewPlugin, WidgetType, keymap, drawSelection, placeholder } from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { syntaxHighlighting, HighlightStyle, syntaxTree, LanguageSupport } from "@codemirror/language";
// The GitHub-flavored Markdown language on its own: markdown() would also
// bundle the HTML, CSS and JavaScript parsers for embedded tags and code.
import { markdownLanguage, markdownKeymap, pasteURLAsLink } from "@codemirror/lang-markdown";
import { search, searchKeymap } from "@codemirror/search";
import { tags as t } from "@lezer/highlight";
import { collab, receiveUpdates, sendableUpdates, getSyncedVersion } from "@codemirror/collab";

const cfg = JSON.parse(document.getElementById("doc-config").textContent);
const base = `${location.protocol === "https:" ? "https" : "http"}://${location.hostname}:${cfg.port}/d/${cfg.doc}`;
const keyQuery = `key=${encodeURIComponent(cfg.key)}`;
const clientID = Math.random().toString(36).slice(2, 10);
const $ = (id) => document.getElementById(id);

// ---------------------------------------------------------------- connection state

const conn = {
  run: null,
  live: false, // connected to the server and allowed to edit
  closed: cfg.closed,
  gone: null,
  inFlight: false,
  inFlightTimer: 0,
  source: null,
  retryTimer: 0,
  retryDelay: 1500,
  confirmed: null, // the text at the synced version
  writing: null,
  savedAt: null,
  unsaved: false,
};

// ---------------------------------------------------------------- waiting changes

const setPending = StateEffect.define();

// Each item: {from, to, del, server: {version, fromB, toB}} in this page's
// coordinates; server holds what the server called it, for keep and undo.
const pendingField = StateField.define({
  create: () => [],
  update(items, tr) {
    let out = items;
    if (tr.docChanged) {
      out = out.map((it) => ({ ...it, from: tr.changes.mapPos(it.from, 1), to: Math.max(tr.changes.mapPos(it.from, 1), tr.changes.mapPos(it.to, -1)) }));
    }
    for (const e of tr.effects) if (e.is(setPending)) out = e.value;
    return out;
  },
  provide: (f) => EditorView.decorations.from(f, (items) => pendingDecorations(items)),
});

class DeletedWidget extends WidgetType {
  constructor(text) {
    super();
    this.text = text;
  }
  eq(o) {
    return o.text === this.text;
  }
  toDOM() {
    const s = document.createElement("span");
    s.className = "cm-pending-del";
    s.textContent = this.text;
    return s;
  }
  ignoreEvent() {
    return false;
  }
}

class ChoiceWidget extends WidgetType {
  constructor(item) {
    super();
    this.item = item;
  }
  eq(o) {
    return o.item.server.version === this.item.server.version && o.item.server.fromB === this.item.server.fromB && o.item.server.toB === this.item.server.toB;
  }
  toDOM() {
    const wrap = document.createElement("span");
    wrap.className = "cm-pending-choice";
    for (const [label, action] of [["Keep", "keep"], ["Undo", "undo"]]) {
      const b = document.createElement("button");
      b.type = "button";
      b.textContent = label;
      b.className = action === "keep" ? "k" : "";
      b.addEventListener("mousedown", (e) => e.preventDefault());
      b.addEventListener("click", (e) => {
        e.preventDefault();
        decide(action, this.item.server);
      });
      wrap.appendChild(b);
    }
    return wrap;
  }
  ignoreEvent() {
    return true;
  }
}

function pendingDecorations(items) {
  const ranges = [];
  for (const it of items) {
    if (it.del) ranges.push(Decoration.widget({ widget: new DeletedWidget(it.del), side: -1 }).range(it.from));
    if (it.to > it.from) ranges.push(Decoration.mark({ class: "cm-pending-ins" }).range(it.from, it.to));
    ranges.push(Decoration.widget({ widget: new ChoiceWidget(it), side: 1 }).range(it.to));
  }
  return Decoration.set(ranges, true);
}

// The local typing the server has not confirmed, as one change from the synced
// text to what is on screen; null when there is none.
function unconfirmed(state) {
  let c = null;
  for (const u of sendableUpdates(state)) c = c ? c.compose(u.changes) : u.changes;
  return c;
}

function pendingFromServer(state, items, version) {
  const local = unconfirmed(state);
  return items.map((it) => {
    const from = local ? local.mapPos(it.fromB, 1) : it.fromB;
    const to = local ? Math.max(from, local.mapPos(it.toB, -1)) : it.toB;
    return { from, to, del: it.del, server: { version, fromB: it.fromB, toB: it.toB } };
  });
}

// ---------------------------------------------------------------- live preview

// Live mode hides Markdown's marks except where the cursor is, the way
// Obsidian's Live Preview does; Source mode shows every character. A mark is
// shown again while the selection touches what it belongs to: the line, for
// heading and quote marks; the element, for emphasis, inline code and links.
const hidden = Decoration.replace({});

class BulletWidget extends WidgetType {
  eq() {
    return true;
  }
  toDOM() {
    const s = document.createElement("span");
    s.className = "cm-bullet";
    s.textContent = "\u2022";
    return s;
  }
}
const bullet = Decoration.replace({ widget: new BulletWidget() });

// Marks show around the selection only while the editor has focus, so a page
// that has just opened reads clean.
function touchesSelection(view, from, to) {
  return view.hasFocus && view.state.selection.ranges.some((r) => r.from <= to && r.to >= from);
}

function previewDecorations(view) {
  const { state } = view;
  const out = [];
  const lineClass = (pos, cls) => out.push(Decoration.line({ class: cls }).range(state.doc.lineAt(pos).from));
  for (const { from, to } of view.visibleRanges) {
    syntaxTree(state).iterate({
      from,
      to,
      enter: (node) => {
        const name = node.name;
        const parent = node.node.parent;
        const heading = /^ATXHeading(\d)$/.exec(name);
        if (heading) return void lineClass(node.from, `cm-h cm-h${heading[1]}`);
        if (name === "Blockquote") {
          for (let pos = node.from; pos <= node.to; pos = state.doc.lineAt(pos).to + 1) lineClass(pos, "cm-quote");
          return;
        }
        const line = state.doc.lineAt(node.from);
        if (name === "HeaderMark" && /^ATXHeading/.test(parent?.name ?? "") || name === "QuoteMark") {
          if (touchesSelection(view, line.from, line.to)) return;
          const end = state.doc.sliceString(node.to, node.to + 1) === " " ? node.to + 1 : node.to;
          return void out.push(hidden.range(node.from, end));
        }
        if (name === "ListMark" && /^[-*+]$/.test(state.doc.sliceString(node.from, node.to)) && parent?.parent?.name === "BulletList") {
          if (!touchesSelection(view, line.from, line.to)) out.push(bullet.range(node.from, node.to));
          return;
        }
        const inline =
          name === "EmphasisMark" || name === "StrikethroughMark" || (name === "CodeMark" && parent?.name === "InlineCode") || (parent?.name === "Link" && (name === "LinkMark" || name === "URL"));
        if (!inline || touchesSelection(view, parent.from, parent.to)) return;
        if (node.to > node.from) out.push(hidden.range(node.from, node.to));
      },
    });
  }
  // Hidden ranges must not overlap; keep the first of any that do.
  out.sort((a, b) => a.from - b.from || a.value.startSide - b.value.startSide);
  let last = -1;
  return Decoration.set(
    out.filter((r) => {
      if (r.from === r.to) return true;
      if (r.from < last) return false;
      last = r.to;
      return true;
    }),
    true,
  );
}

const livePreview = ViewPlugin.fromClass(
  class {
    constructor(view) {
      this.decorations = previewDecorations(view);
    }
    update(u) {
      if (u.docChanged || u.selectionSet || u.focusChanged || u.viewportChanged || syntaxTree(u.startState) !== syntaxTree(u.state)) this.decorations = previewDecorations(u.view);
    }
  },
  { decorations: (v) => v.decorations },
);

const markdownStyle = HighlightStyle.define([
  { tag: t.heading, fontWeight: "700" },
  { tag: t.strong, fontWeight: "700" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: t.strikethrough, textDecoration: "line-through" },
  { tag: t.link, color: "var(--link)", textDecoration: "underline" },
  { tag: t.url, color: "var(--soft)" },
  { tag: t.monospace, fontFamily: "var(--mono)", background: "var(--code-bg)", borderRadius: "3px" },
  { tag: t.quote, color: "var(--soft)" },
  { tag: [t.processingInstruction, t.meta, t.contentSeparator], color: "var(--soft)" },
]);

// ---------------------------------------------------------------- editor

const modeSlot = new Compartment();
const editSlot = new Compartment();
const collabSlot = new Compartment();

function extensions(version) {
  return [
    collabSlot.of(collab({ startVersion: version, clientID })),
    pendingField,
    history(),
    drawSelection(),
    search({ top: true }),
    Prec.high(keymap.of(markdownKeymap)),
    keymap.of([...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab]),
    new LanguageSupport(markdownLanguage),
    pasteURLAsLink,
    syntaxHighlighting(markdownStyle),
    EditorView.lineWrapping,
    placeholder("Start writing..."),
    modeSlot.of(modeExtension()),
    editSlot.of(editable(false)),
    EditorView.updateListener.of((u) => {
      // What the server sent carries collab's remote mark and is not pushed back.
      if (u.docChanged && u.transactions.some((tr) => !tr.annotation(Transaction.remote))) schedulePush();
      if (u.selectionSet || u.docChanged || u.focusChanged) placeAskBar();
      if (u.docChanged) renderToolbar();
    }),
  ];
}

let mode = "live";
function modeExtension() {
  return mode === "live" ? [livePreview, EditorView.contentAttributes.of({ class: "is-live" })] : [];
}

function editable(on) {
  return [EditorState.readOnly.of(!on), EditorView.editable.of(on)];
}


const view = new EditorView({
  state: EditorState.create({ doc: cfg.lastCopy, extensions: extensions(0) }),
  parent: $("editor"),
});

function setEditable() {
  const on = conn.live && !conn.closed && !conn.gone;
  view.dispatch({ effects: editSlot.reconfigure(editable(on)) });
  renderToolbar();
}

// ---------------------------------------------------------------- server talk

async function api(action, body) {
  const r = await fetch(`${base}/${action}?${keyQuery}`, body === undefined ? {} : { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const j = await r.json().catch(() => ({}));
  if (r.status === 410) markClosed();
  if (!r.ok) {
    const err = new Error(j.error || `server answered ${r.status}`);
    err.status = r.status;
    err.body = j;
    throw err;
  }
  return j;
}

let pushTimer = 0;
function schedulePush() {
  clearTimeout(pushTimer);
  pushTimer = setTimeout(push, 30);
}

async function push() {
  if (!conn.live || conn.inFlight) return;
  const updates = sendableUpdates(view.state);
  if (!updates.length) return;
  conn.inFlight = true;
  renderToolbar();
  // The echo on the event stream confirms the push; give up waiting after a
  // while so a lost echo cannot stall typing (a repeat is refused by version).
  clearTimeout(conn.inFlightTimer);
  conn.inFlightTimer = setTimeout(() => {
    conn.inFlight = false;
    schedulePush();
  }, 5000);
  try {
    const r = await api("push", { run: conn.run, version: getSyncedVersion(view.state), clientID, changes: updates.map((u) => u.changes.toJSON()) });
    if (!r.ok) {
      // Behind the server: its updates are on the way; push again after them.
      conn.inFlight = false;
      clearTimeout(conn.inFlightTimer);
    }
  } catch (err) {
    conn.inFlight = false;
    clearTimeout(conn.inFlightTimer);
    if (err.body?.reset) return reload();
    if (err.status === 409 && err.body?.gone) return markGone(err.body.gone);
    if (err.status === undefined || err.status >= 500) return lost();
    notice(err.message);
  }
}

function receive(ev) {
  const synced = getSyncedVersion(view.state);
  if (ev.version <= synced) return true;
  if (ev.version !== synced + 1) return false;
  const changes = ChangeSet.fromJSON(ev.changes);
  conn.confirmed = changes.apply(conn.confirmed);
  view.dispatch(receiveUpdates(view.state, [{ changes, clientID: ev.clientID }]));
  if (ev.clientID === clientID) {
    conn.inFlight = false;
    clearTimeout(conn.inFlightTimer);
  }
  if (sendableUpdates(view.state).length) schedulePush();
  return true;
}

function applyState(ev) {
  if ("writing" in ev) conn.writing = ev.writing;
  if (ev.savedAt) conn.savedAt = Date.parse(ev.savedAt);
  if ("unsaved" in ev) conn.unsaved = ev.unsaved;
  if (ev.gone) markGone(ev.gone);
  if (ev.pending && ev.version === getSyncedVersion(view.state)) {
    view.dispatch({ effects: setPending.of(pendingFromServer(view.state, ev.pending, ev.version)) });
  }
  renderToolbar();
}

function listen() {
  conn.source?.close();
  const es = new EventSource(`${base}/events?${keyQuery}&run=${conn.run}&since=${getSyncedVersion(view.state)}`);
  conn.source = es;
  es.onmessage = (e) => {
    const ev = JSON.parse(e.data);
    if (ev.type === "update") {
      if (!receive(ev)) return listen();
      applyState(ev);
    } else if (ev.type === "state") applyState(ev);
    else if (ev.type === "reset") reload();
    else if (ev.type === "closed") markClosed();
  };
  es.onerror = () => {
    es.close();
    if (conn.source === es) lost();
  };
}

// The first connection, and every reconnection after the server was gone.
async function connect() {
  clearTimeout(conn.retryTimer);
  let snap;
  try {
    snap = await api("snapshot");
  } catch (err) {
    if (err.status === 410) return;
    if (err.status === 422 || err.status === 403) {
      conn.gone = err.message;
      return renderToolbar();
    }
    conn.retryTimer = setTimeout(connect, conn.retryDelay);
    conn.retryDelay = Math.min(conn.retryDelay * 1.6, 15000);
    return renderToolbar();
  }
  conn.retryDelay = 1500;
  adopt(snap);
}

// Take a snapshot from the server as the new base. Typing the server never
// confirmed is replayed on top when the server's text is the text it was typed
// on; otherwise it cannot be placed safely and is reported.
function adopt(snap) {
  const local = conn.confirmed !== null ? unconfirmed(view.state) : null;
  const sameBase = conn.confirmed !== null && conn.confirmed.toString() === snap.text;
  conn.run = snap.run;
  const state = EditorState.create({
    doc: snap.text,
    selection: view.state.selection.main.head <= snap.text.length ? EditorSelection.cursor(view.state.selection.main.head) : undefined,
    extensions: extensions(snap.version),
  });
  view.setState(state);
  conn.confirmed = state.doc;
  if (local && !local.empty) {
    if (sameBase) view.dispatch({ changes: local });
    else notice("The server restarted before your last few words were saved, and the text changed meanwhile, so they could not be placed.");
  }
  conn.live = true;
  conn.gone = snap.gone;
  setEditable();
  applyState(snap);
  listen();
  schedulePush();
}

async function reload() {
  conn.live = false;
  setEditable();
  try {
    adopt(await api("snapshot"));
  } catch {
    lost();
  }
}

function lost() {
  if (conn.closed) return;
  conn.live = false;
  conn.source?.close();
  conn.source = null;
  setEditable();
  clearTimeout(conn.retryTimer);
  conn.retryTimer = setTimeout(async () => {
    try {
      const snap = await api("snapshot");
      if (snap.run === conn.run) {
        conn.live = true;
        setEditable();
        applyState(snap);
        listen();
        schedulePush();
      } else adopt(snap);
    } catch (err) {
      if (err.status !== 410) lost();
    }
  }, conn.retryDelay);
  conn.retryDelay = Math.min(conn.retryDelay * 1.6, 15000);
}

function markClosed() {
  conn.closed = true;
  conn.live = false;
  conn.source?.close();
  setEditable();
}

function markGone(reason) {
  conn.gone = reason;
  setEditable();
}

async function decide(action, server) {
  try {
    await api(action, server);
  } catch (err) {
    notice(err.body?.stale ? "That change moved while you clicked; try again." : err.message);
  }
}

// ---------------------------------------------------------------- toolbar

function ago(ms) {
  const s = Math.round((Date.now() - ms) / 1000);
  if (s < 5) return "just now";
  if (s < 60) return `${s} s ago`;
  const m = Math.round(s / 60);
  return m < 60 ? `${m} min ago` : `${Math.round(m / 60)} h ago`;
}

function renderToolbar() {
  const status = $("status");
  let text;
  let kind = "";
  if (conn.closed) [text, kind] = ["Closed · last copy, read only", "off"];
  else if (conn.gone) [text, kind] = [`Stopped: ${conn.gone}`, "off"];
  else if (!conn.live) [text, kind] = [conn.run ? "Reconnecting · read only" : "Server not running · last copy, read only", "off"];
  else if (conn.inFlight || conn.unsaved || sendableUpdates(view.state).length) [text, kind] = ["Saving", ""];
  else [text, kind] = [`Saved · ${conn.savedAt ? ago(conn.savedAt) : "just now"}`, "ok"];
  status.textContent = text;
  status.className = `chip ${kind}`;
  const w = $("writing");
  w.hidden = !(conn.live && conn.writing);
  w.textContent = conn.writing ? `Worker is writing · ${conn.writing}` : "";
  const items = view.state.field(pendingField);
  const p = $("pending");
  p.hidden = !items.length || !conn.live;
  $("pending-n").textContent = String(items.length);
  $("pending-word").textContent = items.length === 1 ? " change" : " changes";
}
setInterval(renderToolbar, 15000);

$("keep-all").addEventListener("click", () => api("keep-all", {}).catch((e) => notice(e.message)));
$("undo-all").addEventListener("click", () => api("undo-all", {}).catch((e) => notice(e.message)));

for (const b of document.querySelectorAll("[data-mode]")) {
  b.addEventListener("click", () => {
    mode = b.getAttribute("data-mode");
    for (const o of document.querySelectorAll("[data-mode]")) o.setAttribute("aria-pressed", String(o === b));
    view.dispatch({ effects: modeSlot.reconfigure(modeExtension()) });
  });
}

let noticeTimer = 0;
function notice(msg) {
  const n = $("notice");
  n.textContent = msg;
  n.hidden = false;
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => (n.hidden = true), 8000);
}

// ---------------------------------------------------------------- notes and asks

const lavish = () => (typeof window.lavish === "object" && window.lavish && typeof window.lavish.queuePrompt === "function" ? window.lavish : null);
let askRange = null;

function placeAskBar() {
  const bar = $("askbar");
  const sel = view.state.selection.main;
  if (sel.empty || !view.hasFocus || !$("ask").hidden) {
    if (sel.empty && $("ask").hidden) bar.hidden = true;
    return;
  }
  const coords = view.coordsAtPos(sel.to);
  if (!coords) return;
  const box = $("paper").getBoundingClientRect();
  bar.hidden = false;
  bar.style.top = `${coords.bottom - box.top + 6}px`;
  bar.style.left = `${Math.max(8, Math.min(coords.left - box.left, box.width - bar.offsetWidth - 8))}px`;
  const ok = Boolean(lavish());
  for (const b of bar.querySelectorAll("button")) {
    b.disabled = !ok;
    b.title = ok ? "" : "Open this page in Lavish to send notes";
  }
}

// A note is about whole words: a selection that starts or ends inside a word
// takes the rest of it.
const WORD = /[\p{L}\p{N}_']/u;
function wholeWords(state, from, to) {
  const at = (i) => WORD.test(state.sliceDoc(i, i + 1));
  while (from > 0 && at(from - 1) && at(from)) from--;
  while (to < state.doc.length && at(to) && at(to - 1)) to++;
  return { from, to };
}

function openAsk(now) {
  const sel = view.state.selection.main;
  if (sel.empty) return;
  askRange = { ...wholeWords(view.state, sel.from, sel.to), now };
  $("ask-quote").textContent = view.state.sliceDoc(askRange.from, askRange.to).slice(0, 400);
  $("ask-send").textContent = now ? "Send now" : "Add note";
  $("ask").hidden = false;
  $("askbar").hidden = true;
  $("ask-text").value = "";
  $("ask-text").focus();
}

function submitAsk() {
  const words = $("ask-text").value.trim();
  const l = lavish();
  if (!words || !l || !askRange) return;
  const local = unconfirmed(view.state);
  const back = local ? local.invertedDesc : null;
  const from = back ? back.mapPos(askRange.from, 1) : askRange.from;
  const to = back ? back.mapPos(askRange.to, -1) : askRange.to;
  l.queuePrompt(words, {
    element: view.contentDOM,
    tag: "passage",
    text: view.state.sliceDoc(askRange.from, askRange.to).slice(0, 600),
    target: { type: "doc-passage", doc: cfg.doc, run: conn.run, version: getSyncedVersion(view.state), from, to },
  });
  if (askRange.now && typeof l.sendQueuedPrompts === "function") l.sendQueuedPrompts();
  closeAsk();
}

function closeAsk() {
  $("ask").hidden = true;
  askRange = null;
  view.focus();
}

$("ask-note").addEventListener("mousedown", (e) => e.preventDefault());
$("ask-now").addEventListener("mousedown", (e) => e.preventDefault());
$("ask-note").addEventListener("click", () => openAsk(false));
$("ask-now").addEventListener("click", () => openAsk(true));
$("ask-send").addEventListener("click", submitAsk);
$("ask-cancel").addEventListener("click", closeAsk);
$("ask-text").addEventListener("keydown", (e) => {
  if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) submitAsk();
  if (e.key === "Escape") closeAsk();
});

// ---------------------------------------------------------------- history

const REASONS = {
  opened: "When it was opened",
  typing: "While typing",
  "before-worker": "Before a worker change",
  "before-outside-save": "Before a save from another app",
  "before-restore": "Before a restore",
  "before-undo-all": "Before undo all",
};

async function openHistory() {
  const panel = $("history");
  panel.hidden = false;
  $("history-preview").hidden = true;
  const list = $("history-list");
  list.textContent = "Loading...";
  try {
    const { history: items } = await api("history");
    list.textContent = "";
    if (!items.length) list.textContent = "No copies yet.";
    for (const h of items) {
      const b = document.createElement("button");
      b.type = "button";
      b.className = "h-item";
      const when = new Date(h.at);
      b.innerHTML = `<span></span><small></small>`;
      b.firstChild.textContent = REASONS[h.reason] || h.reason;
      b.lastChild.textContent = `${when.toLocaleDateString(undefined, { day: "numeric", month: "short" })} ${when.toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" })}`;
      b.addEventListener("click", () => previewCopy(h));
      list.appendChild(b);
    }
  } catch (err) {
    list.textContent = conn.live ? err.message : "History needs the server.";
  }
}

async function previewCopy(h) {
  const { text } = await api(`history/${encodeURIComponent(h.name)}`);
  $("history-preview").hidden = false;
  $("history-text").textContent = text;
  $("history-restore").onclick = async () => {
    try {
      await api("restore", { name: h.name });
      $("history").hidden = true;
    } catch (err) {
      notice(err.message);
    }
  };
  $("history-restore").disabled = !conn.live;
}

$("history-open").addEventListener("click", openHistory);
$("history-close").addEventListener("click", () => ($("history").hidden = true));
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && !$("history").hidden) $("history").hidden = true;
});

// ---------------------------------------------------------------- start

$("doc-folder").textContent = cfg.folder;
$("doc-name").textContent = cfg.name;
renderToolbar();
if (!cfg.closed) connect();
