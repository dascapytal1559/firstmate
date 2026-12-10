#!/usr/bin/env node
// fm-doc-server.mjs - the document server behind a document co-working page.
//
// Usage (bin/fm-doc.mjs starts it; nothing else should):
//   node bin/fm-doc-server.mjs --home <firstmate-home> [--port <port>]
//
// One server per FirstMate home serves every open document. It holds each
// document's live text, saves it to the Markdown file a moment after every
// change, notices saves made by any other app, takes the worker's proposals in
// as waiting changes, and streams every change to each open page. The merge
// rules live in bin/doc-cowork/src/model.js (bundled as doc-cowork/core.mjs).
//
// Reach: it listens where Lavish does - LAVISH_AXI_HOST when set, otherwise
// loopback plus this Mac's Tailscale IPv4 address - so a page served by Lavish
// reaches it at its own host name. FM_DOC_SERVER_HOSTS (comma-separated)
// replaces that list. The port is the one recorded in
// state/doc-cowork/port when free, otherwise the next free one from 4396.
// Every document route needs that document's key (?key=), kept in its record.
//
// Records (data/ and state/ honor FM_DATA_OVERRIDE and FM_STATE_OVERRIDE):
//   data/doc-cowork/<id>/record.json   {id, path, key, open}; written by
//                                       fm-doc.mjs, and by this server on close
//   data/doc-cowork/<id>/pending.json  {text, accepted} while worker changes
//                                       wait, so they survive a restart; a
//                                       close settles them (fm-doc.mjs)
//   data/doc-cowork/<id>/history/      copies taken before each worker
//                                       proposal and every ten minutes of typing
//   state/doc-cowork/server.json       {pid, port, hosts, run} while running
//   state/doc-cowork/server.lock       the single-server lock (holder's pid);
//                                       taken over only when its holder is
//                                       gone, or, past its 30 s start, when
//                                       server.json names another pid, its
//                                       port refuses, or something other than
//                                       the holder answers there
//   state/doc-cowork/port              the last port, reused on restart
//
// HTTP routes (JSON; document routes are /d/<id>/... with ?key=):
//   GET  /health                      {ok, pid, home} (home is a hash)
//   GET  snapshot                     {run, version, text, pending, state}
//   GET  events?run=&since=           server-sent events: update, state,
//                                     reset, closed
//   POST push {run, version, clientID, changes[]}   the page's typing
//   POST keep|undo {version, fromB, toB}, keep-all, undo-all
//   GET  history, history/<name>; POST restore {name}
//   POST read                         {readId, version, text, waiting} for
//                                     the worker; waiting counts the worker
//                                     changes the captain has not decided
//   POST propose {readId, text}       {applied, refused, version, readId, text,
//                                     waiting}
//   POST where {run, version, from, to}  a note's passage in the current
//                                     text: {version, from, to, line, text}
//   POST writing {where|null}         the "Worker is writing" line
//   POST close                        save, mark closed, unload: {text, waiting}
//
// It stops by itself after FM_DOC_SERVER_IDLE_MS (default 30 minutes) with no
// page connected and no request, and on SIGTERM, saving every document first.
// FM_DOC_SERVER_FLUSH_MS (default 250) is the wait between a change and its
// save.
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import * as model from "./doc-cowork/core.mjs";

const { ChangeSet } = model;
const HERE = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const argValue = (name) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : undefined;
};
const HOME = path.resolve(argValue("--home") || process.env.FM_HOME || path.join(HERE, ".."));
const DATA = path.resolve(process.env.FM_DATA_OVERRIDE || path.join(HOME, "data"));
const STATE = path.resolve(process.env.FM_STATE_OVERRIDE || path.join(HOME, "state"));
const STATE_DIR = path.join(STATE, "doc-cowork");
const DOCS_DIR = path.join(DATA, "doc-cowork");
const IDLE_MS = Number(process.env.FM_DOC_SERVER_IDLE_MS || 30 * 60 * 1000);
const FLUSH_MS = Number(process.env.FM_DOC_SERVER_FLUSH_MS || 250);
const LOG_MAX = 5000;
const HISTORY_MAX = 200;
const TYPING_SNAPSHOT_MS = 10 * 60 * 1000;
const WRITING_TTL_MS = 10 * 60 * 1000;
const MAX_TEXT = 5 * 1024 * 1024;
const MAX_BODY = 12 * 1024 * 1024;
const FIRST_PORT = 4396;
const LOCK_START_MS = 30 * 1000;
const RUN = crypto.randomBytes(6).toString("hex");
const HOME_HASH = crypto.createHash("sha256").update(HOME).digest("hex").slice(0, 16);

const log = (msg) => process.stdout.write(`${new Date().toISOString()} ${msg}\n`);

// ---------------------------------------------------------------- files

function writeAtomic(file, data, mode) {
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.fm-doc-${process.pid}.tmp`);
  fs.writeFileSync(tmp, data, mode === undefined ? undefined : { mode });
  if (mode !== undefined) fs.chmodSync(tmp, mode);
  fs.renameSync(tmp, file);
}

function writeJson(file, value, mode) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  writeAtomic(file, JSON.stringify(value, null, 2) + "\n", mode);
}

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    return null;
  }
}

class DocError extends Error {}

// Read a Markdown file as text with "\n" line breaks, remembering its own
// line-break style and byte-order mark so a save writes them back unchanged.
function readText(file) {
  const buf = fs.readFileSync(file);
  if (buf.includes(0)) throw new DocError("the file is not text");
  let s = buf.toString("utf8");
  if (!Buffer.from(s, "utf8").equals(buf)) throw new DocError("the file is not UTF-8 text");
  let bom = false;
  if (s.startsWith("﻿")) {
    bom = true;
    s = s.slice(1);
  }
  let sep = "\n";
  if (s.includes("\r")) {
    const crlf = (s.match(/\r\n/g) || []).length;
    const lf = (s.match(/\n/g) || []).length;
    const normalized = s.replace(/\r\n/g, "\n");
    if (normalized.includes("\r") || crlf !== lf) throw new DocError("the file mixes line-break styles");
    sep = "\r\n";
    s = normalized;
  }
  if (s.length > MAX_TEXT) throw new DocError("the file is too large for the editor");
  return { text: s, sep, bom };
}

function encodeText(text, sep, bom) {
  return (bom ? "﻿" : "") + (sep === "\r\n" ? text.replace(/\n/g, "\r\n") : text);
}

const recordFile = (id) => path.join(DOCS_DIR, id, "record.json");
const validId = (id) => typeof id === "string" && /^[a-z0-9][a-z0-9-]{0,95}$/.test(id);

// ---------------------------------------------------------------- documents

const docs = new Map();
let lastActivity = Date.now();

class Doc {
  constructor(record) {
    this.id = record.id;
    this.path = record.path;
    this.dir = path.join(DOCS_DIR, record.id);
    this.version = 0;
    this.log = [];
    this.logStart = 0;
    this.clients = new Set();
    this.reads = new Map();
    this.writing = null;
    this.closed = false;
    this.gone = false;
    this.flushTimer = null;
    this.checkTimer = null;
    this.watcher = null;
    this.lastSnapshotAt = 0;
    this.lastSnapshotText = null;
    this.savedAt = Date.now();
    this.pendingCache = { version: -1, items: [] };
  }

  load() {
    const file = readText(this.path);
    this.sep = file.sep;
    this.bom = file.bom;
    this.mode = fs.statSync(this.path).mode & 0o777;
    this.lastSaved = file.text;
    this.unsaved = null;
    this.text = model.textOf(file.text);
    this.accepted = null;
    const saved = readJson(path.join(this.dir, "pending.json"));
    if (saved && typeof saved.text === "string" && typeof saved.accepted === "string") {
      // The file may have been changed while no server ran: fold that change in
      // the way a live outside save would be.
      this.accepted = saved.text === file.text
        ? saved.accepted
        : model.ownEdit(saved.accepted, saved.text, model.changeSetFromDiff(saved.text, file.text));
      if (this.accepted === file.text) this.accepted = null;
    }
    this.persistPending();
    const history = this.historyList();
    if (!history.length) this.snapshot("opened", file.text);
    else {
      this.lastSnapshotAt = Date.parse(history[0].at) || 0;
    }
    this.watch();
  }

  get current() {
    return this.text.toString();
  }

  watch() {
    const dir = path.dirname(this.path);
    const base = path.basename(this.path);
    try {
      this.watcher = fs.watch(dir, (_event, name) => {
        if (name && name.toString() !== base) return;
        clearTimeout(this.checkTimer);
        this.checkTimer = setTimeout(() => this.checkDisk(0), 100);
      });
      this.watcher.on("error", () => {});
    } catch (err) {
      log(`watch failed for ${this.id}: ${err.message}`);
    }
  }

  // ---- disk

  readDisk() {
    try {
      return readText(this.path);
    } catch (err) {
      if (err.code === "ENOENT") return null;
      if (err instanceof DocError) return { error: err.message };
      throw err;
    }
  }

  checkDisk(attempt) {
    if (this.closed || this.gone) return;
    const disk = this.readDisk();
    if (disk === null || disk.error) {
      // An app saving by rename leaves the name missing for a moment.
      if (attempt < 3) {
        this.checkTimer = setTimeout(() => this.checkDisk(attempt + 1), 200);
        return;
      }
      this.markGone(disk === null ? "the file was moved or deleted" : disk.error);
      return;
    }
    if (disk.text === this.lastSaved) return;
    this.foldOutside(disk.text);
  }

  foldOutside(diskText) {
    const cur = this.current;
    const r = model.foldOutside(this.lastSaved, diskText, cur, this.unsaved);
    if (r.conflict) this.snapshot("before-outside-save", cur);
    this.lastSaved = diskText;
    this.unsaved = r.unsaved && !r.unsaved.empty ? r.unsaved : null;
    this.apply(r.changes, "outside", null, { keepUnsaved: true });
    this.persistPending();
    log(`outside save folded into ${this.id}${r.conflict ? " (it overrode unsaved typing; a history copy was kept)" : ""}`);
  }

  markGone(reason) {
    this.gone = reason;
    clearTimeout(this.flushTimer);
    this.broadcast({ type: "state", ...this.stateFields() });
    log(`${this.id}: ${reason}; editing stopped`);
  }

  scheduleFlush() {
    clearTimeout(this.flushTimer);
    this.flushTimer = setTimeout(() => this.flush(), FLUSH_MS);
  }

  flush() {
    clearTimeout(this.flushTimer);
    this.flushTimer = null;
    if (this.gone) return;
    const disk = this.readDisk();
    if (disk === null || disk.error) {
      this.markGone(disk === null ? "the file was moved or deleted" : disk.error);
      return;
    }
    // Never overwrite a save another app made since the last look.
    if (disk.text !== this.lastSaved) this.foldOutside(disk.text);
    const cur = this.current;
    if (cur !== this.lastSaved) {
      writeAtomic(this.path, encodeText(cur, this.sep, this.bom), this.mode);
      this.lastSaved = cur;
      this.savedAt = Date.now();
    }
    this.unsaved = null;
    this.persistPending();
    if (Date.now() - this.lastSnapshotAt >= TYPING_SNAPSHOT_MS && cur !== this.lastSnapshotText) this.snapshot("typing", cur);
    this.broadcast({ type: "state", ...this.stateFields() });
  }

  // pending.json pairs accepted with the text on disk, so it is written only
  // when nothing is unsaved; otherwise the coming save writes it.
  persistPending() {
    if (this.unsaved) {
      this.scheduleFlush();
      return;
    }
    const file = path.join(this.dir, "pending.json");
    if (this.accepted === null) fs.rmSync(file, { force: true });
    else writeJson(file, { text: this.lastSaved, accepted: this.accepted });
  }

  // ---- history

  historyDir() {
    return path.join(this.dir, "history");
  }

  snapshot(reason, text) {
    const dir = this.historyDir();
    fs.mkdirSync(dir, { recursive: true });
    const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z");
    let name = `${stamp}-${reason}.md`;
    for (let n = 2; fs.existsSync(path.join(dir, name)); n++) name = `${stamp}-${reason}-${n}.md`;
    fs.writeFileSync(path.join(dir, name), text);
    this.lastSnapshotAt = Date.now();
    this.lastSnapshotText = text;
    const all = fs.readdirSync(dir).filter((f) => f.endsWith(".md")).sort();
    for (const old of all.slice(0, Math.max(0, all.length - HISTORY_MAX))) fs.rmSync(path.join(dir, old), { force: true });
  }

  historyList() {
    let names;
    try {
      names = fs.readdirSync(this.historyDir()).filter((f) => /^\d{8}T\d{6}Z-[a-z-]+(?:-\d+)?\.md$/.test(f));
    } catch {
      return [];
    }
    return names.sort().reverse().map((name) => {
      const m = name.match(/^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z-([a-z-]+?)(?:-\d+)?\.md$/);
      return { name, at: `${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}Z`, reason: m[7] };
    });
  }

  // ---- changes

  apply(changes, author, clientID, opts = {}) {
    const before = this.current;
    let acc = this.accepted;
    if (author === "you" || author === "outside") acc = model.ownEdit(acc, before, changes);
    else if (author === "worker") acc = acc ?? before;
    else if (author === "restore") acc = null;
    this.text = changes.apply(this.text);
    const after = this.current;
    if (acc !== null && acc === after) acc = null;
    this.accepted = acc;
    this.version++;
    this.log.push({ version: this.version, changes, clientID, author });
    if (this.log.length > LOG_MAX) {
      this.log.shift();
      this.logStart++;
    }
    if (!opts.keepUnsaved) {
      this.unsaved = this.unsaved ? this.unsaved.compose(changes) : changes;
      this.scheduleFlush();
    }
    this.broadcast({
      type: "update",
      version: this.version,
      clientID,
      author,
      changes: changes.toJSON(),
      ...this.stateFields(),
    });
  }

  // The ChangeSet from version v to now; null when nothing changed; undefined
  // when the log no longer reaches back that far.
  since(v) {
    if (v < this.logStart || v > this.version) return undefined;
    let out = null;
    for (const e of this.log) if (e.version > v) out = out ? out.compose(e.changes) : e.changes;
    return out;
  }

  pending() {
    if (this.pendingCache.version === this.version && this.pendingCache.accepted === this.accepted) return this.pendingCache.items;
    const text = this.current;
    const acc = this.accepted;
    const items = model.pendingItems(acc, text).map((it) => ({ ...it, del: acc.slice(it.fromA, it.toA) }));
    this.pendingCache = { version: this.version, accepted: acc, items };
    return items;
  }

  stateFields() {
    const writing = this.writing && Date.now() - this.writing.at < WRITING_TTL_MS ? this.writing.where : null;
    return {
      version: this.version,
      pending: this.pending(),
      writing,
      savedAt: new Date(this.savedAt).toISOString(),
      unsaved: Boolean(this.unsaved),
      gone: this.gone || null,
    };
  }

  findItem(version, fromB, toB) {
    let from = fromB;
    let to = toB;
    if (version !== this.version) {
      const s = this.since(version);
      if (s === undefined) return null;
      if (s) {
        from = s.mapPos(fromB, -1);
        to = s.mapPos(toB, 1);
      }
    }
    return this.pending().find((it) => it.fromB === from && it.toB === to) || null;
  }

  broadcast(event) {
    const line = `data: ${JSON.stringify(event)}\n\n`;
    for (const c of this.clients) c.write(line);
  }

  // Save and unload. forGood tells open pages the document was closed; a
  // server stopping leaves that out, so its pages wait for the next one.
  close({ forGood = true } = {}) {
    if (this.flushTimer || this.unsaved) this.flush();
    this.closed = true;
    this.watcher?.close();
    clearTimeout(this.checkTimer);
    if (forGood) this.broadcast({ type: "closed" });
    for (const c of this.clients) c.end();
    this.clients.clear();
  }
}

function loadDoc(id) {
  if (docs.has(id)) return docs.get(id);
  const record = readJson(recordFile(id));
  if (!record || !record.open) return null;
  const doc = new Doc(record);
  doc.load();
  docs.set(id, doc);
  log(`opened ${id}`);
  return doc;
}

// ---------------------------------------------------------------- http

const CORS = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers": "content-type",
  "access-control-allow-methods": "GET, POST, OPTIONS",
  "access-control-allow-private-network": "true",
};

function send(res, status, body) {
  res.writeHead(status, { ...CORS, "content-type": "application/json", "cache-control": "no-store" });
  res.end(JSON.stringify(body));
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on("data", (d) => {
      size += d.length;
      if (size > MAX_BODY) {
        reject(new DocError("request too large"));
        req.destroy();
        return;
      }
      chunks.push(d);
    });
    req.on("end", () => {
      try {
        resolve(chunks.length ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : {});
      } catch {
        reject(new DocError("request body is not JSON"));
      }
    });
    req.on("error", reject);
  });
}

function keyMatches(given, wanted) {
  if (typeof given !== "string" || typeof wanted !== "string") return false;
  const a = Buffer.from(given);
  const b = Buffer.from(wanted);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function normalizeIncoming(text) {
  let s = String(text);
  if (s.startsWith("﻿")) s = s.slice(1);
  return s.replace(/\r\n?/g, "\n");
}

function openEvents(doc, req, res, url) {
  res.writeHead(200, { ...CORS, "content-type": "text/event-stream", "cache-control": "no-store", connection: "keep-alive" });
  res.write(": open\n\n");
  const since = Number(url.searchParams.get("since"));
  const run = url.searchParams.get("run");
  if (run !== RUN || !Number.isInteger(since) || since < doc.logStart || since > doc.version) {
    res.write(`data: ${JSON.stringify({ type: "reset", run: RUN })}\n\n`);
  } else {
    for (const e of doc.log) {
      if (e.version <= since) continue;
      res.write(`data: ${JSON.stringify({ type: "update", version: e.version, clientID: e.clientID, author: e.author, changes: e.changes.toJSON() })}\n\n`);
    }
    res.write(`data: ${JSON.stringify({ type: "state", ...doc.stateFields() })}\n\n`);
  }
  doc.clients.add(res);
  const beat = setInterval(() => res.write(": beat\n\n"), 25000);
  req.on("close", () => {
    clearInterval(beat);
    doc.clients.delete(res);
    lastActivity = Date.now();
  });
}

async function docRoute(req, res, url, id, action) {
  const record = readJson(recordFile(id));
  if (!record || !keyMatches(url.searchParams.get("key"), record.key)) return send(res, 403, { error: "wrong document key" });
  if (!record.open) return send(res, 410, { error: "the document is closed", closed: true });
  let doc;
  try {
    doc = loadDoc(id);
  } catch (err) {
    if (err instanceof DocError || err.code === "ENOENT") return send(res, 422, { error: err.code === "ENOENT" ? "the file does not exist" : err.message });
    throw err;
  }
  if (!doc) return send(res, 410, { error: "the document is closed", closed: true });
  const get = req.method === "GET";
  const post = req.method === "POST";
  const editing = () => {
    if (doc.gone) {
      send(res, 409, { error: `editing stopped: ${doc.gone}`, gone: doc.gone });
      return false;
    }
    return true;
  };

  if (get && action === "snapshot") return send(res, 200, { run: RUN, text: doc.current, ...doc.stateFields() });
  if (get && action === "events") return openEvents(doc, req, res, url);
  if (get && action === "history") return send(res, 200, { history: doc.historyList() });
  if (get && action.startsWith("history/")) {
    const name = action.slice("history/".length);
    const item = doc.historyList().find((h) => h.name === name);
    if (!item) return send(res, 404, { error: "no such history copy" });
    return send(res, 200, { ...item, text: fs.readFileSync(path.join(doc.historyDir(), name), "utf8") });
  }
  if (!post) return send(res, 404, { error: "no such route" });
  const body = await readBody(req);

  if (action === "push") {
    if (!editing()) return;
    if (body.run !== RUN) return send(res, 409, { error: "the server restarted", reset: true, run: RUN });
    if (body.version !== doc.version) return send(res, 200, { ok: false, version: doc.version });
    const sets = [];
    let length = doc.text.length;
    for (const json of Array.isArray(body.changes) ? body.changes : []) {
      let cs;
      try {
        cs = ChangeSet.fromJSON(json);
      } catch {
        return send(res, 400, { error: "malformed change" });
      }
      if (cs.length !== length) return send(res, 400, { error: "change does not fit the document" });
      length = cs.newLength;
      sets.push(cs);
    }
    if (length > MAX_TEXT) return send(res, 413, { error: "the document would be too large" });
    for (const cs of sets) doc.apply(cs, "you", String(body.clientID || ""));
    return send(res, 200, { ok: true, version: doc.version });
  }
  if (action === "keep" || action === "undo") {
    if (!editing()) return;
    const item = doc.findItem(body.version, body.fromB, body.toB);
    if (!item) return send(res, 409, { error: "that change moved; try again", stale: true });
    if (action === "keep") {
      doc.accepted = model.keepItem(doc.accepted, doc.current, item);
      doc.persistPending();
      doc.broadcast({ type: "state", ...doc.stateFields() });
    } else {
      doc.apply(model.undoChange(doc.accepted, doc.current, item), "undo", null);
    }
    return send(res, 200, { ok: true, version: doc.version });
  }
  if (action === "keep-all") {
    if (!editing()) return;
    doc.accepted = null;
    doc.persistPending();
    doc.broadcast({ type: "state", ...doc.stateFields() });
    return send(res, 200, { ok: true, version: doc.version });
  }
  if (action === "undo-all") {
    if (!editing()) return;
    if (doc.accepted !== null) {
      doc.snapshot("before-undo-all", doc.current);
      doc.apply(model.changeSetFromDiff(doc.current, doc.accepted), "undo", null);
    }
    return send(res, 200, { ok: true, version: doc.version });
  }
  if (action === "restore") {
    if (!editing()) return;
    const item = doc.historyList().find((h) => h.name === body.name);
    if (!item) return send(res, 404, { error: "no such history copy" });
    const old = fs.readFileSync(path.join(doc.historyDir(), item.name), "utf8");
    doc.snapshot("before-restore", doc.current);
    doc.apply(model.changeSetFromDiff(doc.current, old), "restore", null);
    return send(res, 200, { ok: true, version: doc.version });
  }
  if (action === "read") {
    const readId = crypto.randomBytes(9).toString("base64url");
    doc.reads.set(readId, { version: doc.version, text: doc.current, at: Date.now() });
    for (const [k, r] of doc.reads) if (Date.now() - r.at > 12 * 3600 * 1000 || doc.reads.size > 64) doc.reads.delete(k);
    return send(res, 200, { readId, version: doc.version, text: doc.current, waiting: doc.pending().length });
  }
  if (action === "propose") {
    if (!editing()) return;
    const read = doc.reads.get(body.readId);
    if (!read) return send(res, 409, { error: "unknown read; read the document again", reread: true });
    const since = doc.since(read.version);
    if (since === undefined) return send(res, 409, { error: "too much changed since that read; read the document again", reread: true });
    const proposed = normalizeIncoming(body.text ?? "");
    if (proposed.length > MAX_TEXT) return send(res, 413, { error: "the proposal is too large" });
    const r = model.rebaseProposal(read.text, since, proposed);
    if (r.changes && !r.changes.empty) {
      doc.snapshot("before-worker", doc.current);
      doc.apply(r.changes, "worker", null);
    }
    doc.reads.delete(body.readId);
    doc.writing = null;
    doc.broadcast({ type: "state", ...doc.stateFields() });
    const readId = crypto.randomBytes(9).toString("base64url");
    doc.reads.set(readId, { version: doc.version, text: doc.current, at: Date.now() });
    return send(res, 200, { applied: r.applied, refused: r.refused, version: doc.version, readId, text: doc.current, waiting: doc.pending().length });
  }
  if (action === "where") {
    if (body.run !== RUN) return send(res, 409, { error: "the server restarted since that note; find the passage by its words", stale: true });
    const s = doc.since(Number(body.version));
    const from0 = Number(body.from);
    const to0 = Number(body.to);
    if (s === undefined || !Number.isInteger(from0) || !Number.isInteger(to0) || from0 < 0 || to0 < from0) {
      return send(res, 409, { error: "that note is too old to place; find the passage by its words", stale: true });
    }
    const text = doc.current;
    const from = s ? s.mapPos(Math.min(from0, s.length), 1) : Math.min(from0, text.length);
    const to = Math.max(from, s ? s.mapPos(Math.min(to0, s.length), -1) : Math.min(to0, text.length));
    return send(res, 200, { version: doc.version, from, to, line: text.slice(0, from).split("\n").length, text: text.slice(from, to) });
  }
  if (action === "writing") {
    doc.writing = typeof body.where === "string" && body.where.trim() ? { where: body.where.trim().slice(0, 120), at: Date.now() } : null;
    doc.broadcast({ type: "state", ...doc.stateFields() });
    return send(res, 200, { ok: true });
  }
  if (action === "close") {
    const waiting = doc.pending().length;
    doc.close();
    docs.delete(id);
    writeJson(recordFile(id), { ...record, open: false }, 0o600);
    log(`closed ${id}`);
    return send(res, 200, { ok: true, text: doc.current, waiting });
  }
  return send(res, 404, { error: "no such route" });
}

async function handle(req, res) {
  lastActivity = Date.now();
  const url = new URL(req.url, "http://doc-server");
  if (req.method === "OPTIONS") {
    res.writeHead(204, CORS);
    res.end();
    return;
  }
  if (req.method === "GET" && url.pathname === "/health") return send(res, 200, { ok: true, pid: process.pid, home: HOME_HASH, run: RUN });
  const m = url.pathname.match(/^\/d\/([^/]+)\/(.+)$/);
  if (!m || !validId(m[1])) return send(res, 404, { error: "no such route" });
  try {
    await docRoute(req, res, url, m[1], m[2]);
  } catch (err) {
    if (err instanceof DocError) return send(res, 400, { error: err.message });
    log(`error on ${req.method} ${url.pathname}: ${err.stack || err}`);
    if (!res.headersSent) send(res, 500, { error: "internal error" });
  }
}

// ---------------------------------------------------------------- start and stop

function tailscaleCandidates() {
  const c = ["tailscale"];
  if (process.platform === "darwin") {
    c.push("/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale");
  } else {
    c.push("/usr/bin/tailscale", "/usr/local/bin/tailscale");
  }
  return c;
}

function tailscaleIPv4() {
  return new Promise((resolve) => {
    const tryNext = (list) => {
      if (!list.length) return resolve(null);
      execFile(list[0], ["status", "--json"], { timeout: 2000, maxBuffer: 2e6 }, (err, stdout) => {
        if (err) return tryNext(list.slice(1));
        try {
          const s = JSON.parse(stdout);
          if (s.BackendState !== "Running") return resolve(null);
          const ips = [...(s.Self?.TailscaleIPs || []), ...(s.TailscaleIPs || [])];
          return resolve(ips.find((ip) => /^\d+\.\d+\.\d+\.\d+$/.test(ip)) || null);
        } catch {
          return tryNext(list.slice(1));
        }
      });
    };
    tryNext(tailscaleCandidates());
  });
}

async function listenHosts() {
  if (process.env.FM_DOC_SERVER_HOSTS) return process.env.FM_DOC_SERVER_HOSTS.split(",").map((h) => h.trim()).filter(Boolean);
  const envHost = process.env.LAVISH_AXI_HOST?.trim();
  const hosts = [envHost && envHost !== "0.0.0.0" && envHost !== "::" ? envHost : "127.0.0.1", "127.0.0.1"];
  if (!envHost) {
    const ts = await tailscaleIPv4();
    if (ts) hosts.push(ts);
  }
  return [...new Set(hosts)];
}

function listenOn(host, port) {
  return new Promise((resolve, reject) => {
    const s = http.createServer((req, res) => {
      handle(req, res);
    });
    s.once("error", reject);
    s.listen(port, host, () => resolve(s));
  });
}

async function listenAll(hosts, port) {
  const servers = [];
  try {
    for (const h of hosts) {
      try {
        servers.push(await listenOn(h, port));
      } catch (err) {
        // A tailnet address that is down costs phone access, not the server.
        if (h !== "127.0.0.1" && err.code === "EADDRNOTAVAIL") {
          log(`could not listen on ${h}: ${err.code}`);
          continue;
        }
        throw err;
      }
    }
    return servers;
  } catch (err) {
    for (const s of servers) s.close();
    throw err;
  }
}

function lockHolder(lock) {
  try {
    return Number(fs.readFileSync(lock, "utf8")) || 0;
  } catch {
    return 0;
  }
}

async function lockHeld(lock, holder) {
  const taken = fs.statSync(lock, { throwIfNoEntry: false });
  if (!taken) return false;
  const starting = Date.now() - taken.mtimeMs < LOCK_START_MS;
  if (!holder) return starting;
  try {
    process.kill(holder, 0);
  } catch {
    return false;
  }
  if (starting) return true;
  const running = readJson(path.join(STATE_DIR, "server.json"));
  if (!running || running.pid !== holder) return false;
  let r;
  try {
    r = await fetch(`http://127.0.0.1:${running.port}/health`, { signal: AbortSignal.timeout(1500) });
  } catch (err) {
    return err?.cause?.code !== "ECONNREFUSED";
  }
  const j = await r.json().catch(() => null);
  return j?.ok === true && j.pid === holder && j.home === HOME_HASH;
}

function releaseLock(lock, holder) {
  if (lockHolder(lock) === holder) fs.rmSync(lock, { force: true });
}

async function takeLock() {
  fs.mkdirSync(STATE_DIR, { recursive: true });
  const lock = path.join(STATE_DIR, "server.lock");
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      fs.writeFileSync(lock, String(process.pid), { flag: "wx" });
      return lock;
    } catch (err) {
      if (err.code !== "EEXIST") throw err;
      const holder = lockHolder(lock);
      if (await lockHeld(lock, holder)) {
        log(`another document server (pid ${holder}) already serves this home`);
        process.exit(3);
      }
      releaseLock(lock, holder);
    }
  }
  throw new Error("could not take the server lock");
}

let servers = [];
let stopping = false;

function shutdown(reason) {
  if (stopping) return;
  stopping = true;
  log(`stopping: ${reason}`);
  for (const doc of docs.values()) {
    try {
      doc.close({ forGood: false });
    } catch (err) {
      log(`save failed for ${doc.id}: ${err.message}`);
    }
  }
  const serverFile = path.join(STATE_DIR, "server.json");
  if (readJson(serverFile)?.pid === process.pid) fs.rmSync(serverFile, { force: true });
  releaseLock(path.join(STATE_DIR, "server.lock"), process.pid);
  for (const s of servers) s.close();
  setTimeout(() => process.exit(0), 50).unref();
}

async function main() {
  await takeLock();
  const hosts = await listenHosts();
  const portFile = path.join(STATE_DIR, "port");
  const wanted = Number(argValue("--port")) || Number(readJson(portFile)) || FIRST_PORT;
  let port = wanted;
  for (let tries = 0; ; tries++) {
    try {
      servers = await listenAll(hosts, port);
      break;
    } catch (err) {
      if (err.code !== "EADDRINUSE" || tries >= 60) throw err;
      port = port === wanted && wanted !== FIRST_PORT ? FIRST_PORT : port + 1;
    }
  }
  const bound = servers.map((s) => s.address().address);
  writeJson(portFile, port);
  writeJson(path.join(STATE_DIR, "server.json"), { pid: process.pid, port, hosts: bound, run: RUN, started: new Date().toISOString() }, 0o600);
  log(`listening on ${bound.join(", ")} port ${port}`);
  const idle = setInterval(() => {
    let clients = 0;
    for (const d of docs.values()) clients += d.clients.size;
    if (clients === 0 && Date.now() - lastActivity > IDLE_MS) shutdown("idle");
  }, Math.min(60000, Math.max(200, IDLE_MS / 4)));
  idle.unref?.();
}

process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
main().catch((err) => {
  log(`failed to start: ${err.stack || err}`);
  releaseLock(path.join(STATE_DIR, "server.lock"), process.pid);
  process.exit(1);
});
