#!/usr/bin/env node
// fm-doc.mjs - open a Markdown document in a Lavish co-working page, and let
// the worker read it and hand its edits over. bin/fm-doc.sh is the entry point.
//
// Usage:
//   fm-doc.sh open <file> | --new <name>
//   fm-doc.sh read <doc> [--to <copy>]
//   fm-doc.sh propose <doc> [--from <copy>]
//   fm-doc.sh where <doc> --run <run> --version <n> --from <n> --to <n>
//   fm-doc.sh writing <doc> <where...> | --done
//   fm-doc.sh close <doc>
//   fm-doc.sh list
//   fm-doc.sh stop
//
// <doc> is the id `open` printed or the file's path.
//
// open     Register the file (or create data/docs/<name>.md for --new), start
//          the document server if it is not running (bin/fm-doc-server.mjs),
//          write the page into <home>/.lavish/docs/<id>/ and open it in Lavish
//          without a browser. Prints doc, file, page and url lines. A file in
//          a git repository's main checkout that git does not ignore - a
//          project's own files - is refused: edit it in a worker's own copy of
//          that repository so it lands like any other change.
// read     Write the current text to a copy for the worker (default
//          $TMPDIR/fm-doc/<id>/<file name>) beside a <copy>.fm-doc.json note
//          of what was read. Prints copy, version, and waiting: how many of
//          the worker's changes still wait for the captain to keep or undo.
// propose  Hand the edited copy over. Its changes are rebased onto everything
//          typed since the read and arrive in the page as waiting changes; a
//          part that touches words changed since the read is refused and
//          printed. The copy is then rewritten with the current text, ready
//          for the next edit. Exit 2 when any part was refused, 3 when the
//          read is too old (read again).
// where    Find a note's passage in the current text, from the run, version,
//          from and to of the note's target. Prints version, line and the
//          passage. Exit 3 when it cannot be placed (the server restarted or
//          too much changed): find the passage by its words instead.
// writing  Show "Worker is writing · <where>" on the page until the next
//          proposal, --done, or ten minutes.
// close    Save, stop editing, and rewrite the page as a read-only last copy.
//          Prints waiting; a change still waiting stays in the file as it is,
//          settled, so a later open shows nothing waiting.
// list     Every registered document: id, open or closed, file.
// stop     Stop this home's document server (it also stops by itself when
//          idle).
//
// Environment: FM_HOME selects the home (default: this checkout);
// FM_DATA_OVERRIDE and FM_STATE_OVERRIDE move data/ and state/; LAVISH_AXI
// names the lavish-axi command (default lavish-axi; an empty value skips
// opening the page in Lavish).
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const HOME = path.resolve(process.env.FM_HOME || path.join(HERE, ".."));
const DATA = path.resolve(process.env.FM_DATA_OVERRIDE || path.join(HOME, "data"));
const STATE = path.resolve(process.env.FM_STATE_OVERRIDE || path.join(HOME, "state"));
const STATE_DIR = path.join(STATE, "doc-cowork");
const DOCS_DIR = path.join(DATA, "doc-cowork");
const NEW_DOCS_DIR = path.join(DATA, "docs");
const PAGES_DIR = path.join(HOME, ".lavish", "docs");
const SERVER = path.join(HERE, "fm-doc-server.mjs");
const TEMPLATE = path.join(HERE, "doc-cowork", "page.html");
const EDITOR = path.join(HERE, "doc-cowork", "editor.js");
const HOME_HASH = crypto.createHash("sha256").update(HOME).digest("hex").slice(0, 16);

class Refusal extends Error {
  constructor(message, code = 1) {
    super(message);
    this.code = code;
  }
}

const out = (k, v) => process.stdout.write(`${k}: ${v}\n`);

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    return null;
  }
}

function writeJson(file, value, mode = 0o600) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = `${file}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2) + "\n", { mode });
  fs.renameSync(tmp, file);
}

// ---------------------------------------------------------------- documents

function docIdFor(realPath) {
  const base = path.basename(realPath).replace(/\.(md|markdown|txt)$/i, "");
  const slug = base.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 40) || "doc";
  return `${slug}-${crypto.createHash("sha256").update(realPath).digest("hex").slice(0, 8)}`;
}

const recordFile = (id) => path.join(DOCS_DIR, id, "record.json");

function resolveDoc(arg) {
  if (!arg) throw new Refusal("name a document: its id or its file");
  if (/^[a-z0-9][a-z0-9-]*$/.test(arg) && fs.existsSync(recordFile(arg))) return readJson(recordFile(arg));
  let real;
  try {
    real = fs.realpathSync(arg);
  } catch {
    throw new Refusal(`no such document: ${arg}`);
  }
  const record = readJson(recordFile(docIdFor(real)));
  if (!record) throw new Refusal(`not opened yet: ${arg} (run open first)`);
  return record;
}

function git(dir, gitArgs) {
  const r = spawnSync("git", ["-C", dir, ...gitArgs], { encoding: "utf8" });
  return r.status === 0 ? r.stdout.trim() : null;
}

// A file a repository tracks or would track, in that repository's main
// checkout, is a project file: FirstMate never writes into those directly.
function projectRefusal(real) {
  const projects = path.join(HOME, "projects") + path.sep;
  if (real.startsWith(projects)) return `${real} is inside FirstMate's project clones`;
  const dir = path.dirname(real);
  const info = git(dir, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"]);
  if (!info) return null;
  const [top, gitDir, commonDir] = info.split("\n");
  if (path.resolve(gitDir) !== path.resolve(commonDir)) return null;
  const ignored = spawnSync("git", ["-C", dir, "check-ignore", "-q", real]).status === 0;
  if (ignored) return null;
  return `${real} belongs to the repository at ${top}; open it in a worker's own copy of that repository so it lands like any other change`;
}

function newDocPath(name) {
  if (typeof name !== "string" || !/^[\p{L}\p{N}][\p{L}\p{N} ._'-]{0,79}$/u.test(name)) {
    throw new Refusal("a new document's name uses letters, numbers, spaces, dots, dashes and underscores");
  }
  const file = /\.md$/i.test(name) ? name : `${name}.md`;
  const full = path.join(NEW_DOCS_DIR, file);
  if (!fs.existsSync(full)) {
    fs.mkdirSync(NEW_DOCS_DIR, { recursive: true });
    fs.writeFileSync(full, `# ${file.replace(/\.md$/i, "")}\n`, { flag: "wx" });
  }
  return full;
}

// ---------------------------------------------------------------- server

function pidAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

async function health(port) {
  try {
    const r = await fetch(`http://127.0.0.1:${port}/health`, { signal: AbortSignal.timeout(1500) });
    const j = await r.json();
    return j.ok && j.home === HOME_HASH ? j : null;
  } catch {
    return null;
  }
}

async function runningServer() {
  const s = readJson(path.join(STATE_DIR, "server.json"));
  if (!s || !pidAlive(s.pid)) return null;
  const h = await health(s.port);
  return h && h.pid === s.pid ? s : null;
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function ensureServer() {
  const running = await runningServer();
  if (running) return running;
  fs.mkdirSync(STATE_DIR, { recursive: true });
  const logFd = fs.openSync(path.join(STATE_DIR, "server.log"), "a");
  const child = spawn(process.execPath, [SERVER, "--home", HOME], { detached: true, stdio: ["ignore", logFd, logFd], env: process.env });
  child.unref();
  fs.closeSync(logFd);
  // The server writes server.json once it listens; a second CLI racing this
  // one loses the server lock and waits for the same file.
  for (let i = 0; i < 300; i++) {
    await sleep(50);
    const s = await runningServer();
    if (s) return s;
  }
  throw new Refusal(`the document server did not start; see ${path.join(STATE_DIR, "server.log")}`);
}

async function api(server, record, action, body) {
  const url = `http://127.0.0.1:${server.port}/d/${record.id}/${action}?key=${encodeURIComponent(record.key)}`;
  const r = await fetch(url, body === undefined ? {} : { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) {
    const err = new Refusal(j.error || `the document server answered ${r.status}`, j.reread ? 3 : 1);
    err.status = r.status;
    throw err;
  }
  return j;
}

// ---------------------------------------------------------------- page

function jsonForScript(value) {
  return JSON.stringify(value)
    .replace(/</g, "\\u003c")
    .replace(/[\u2028\u2029]/g, (c) => (c === "\u2028" ? "\\u2028" : "\\u2029"));
}

const escapeHtml = (s) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

// Which editor and template a page was written from, so an update to either
// reaches pages already written.
function pageBuild() {
  return crypto.createHash("sha256").update(fs.readFileSync(TEMPLATE)).update(fs.readFileSync(EDITOR)).digest("hex").slice(0, 16);
}

function writePage(record, { port, text, closed }) {
  const dir = path.join(PAGES_DIR, record.id);
  fs.mkdirSync(dir, { recursive: true });
  const editor = fs.readFileSync(EDITOR);
  const editorCopy = path.join(dir, "editor.js");
  if (!fs.existsSync(editorCopy) || !fs.readFileSync(editorCopy).equals(editor)) fs.writeFileSync(editorCopy, editor);
  const config = {
    doc: record.id,
    port,
    key: record.key,
    name: path.basename(record.path),
    folder: path.basename(path.dirname(record.path)),
    lastCopy: text,
    closed: Boolean(closed),
    written: new Date().toISOString(),
  };
  const html = fs.readFileSync(TEMPLATE, "utf8")
    .replace("{{TITLE}}", () => escapeHtml(path.basename(record.path)))
    .replace("{{CONFIG}}", () => jsonForScript(config));
  const page = path.join(dir, "index.html");
  const tmp = `${page}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, html, { mode: 0o600 });
  fs.renameSync(tmp, page);
  writeJson(path.join(dir, "page.json"), { port, closed: Boolean(closed), build: pageBuild() });
  return page;
}

// Rewrite the page only when the server moved to another port, the page was
// closed, or the editor or template changed: a rewrite reloads it in Lavish.
async function ensurePage(record, server) {
  const meta = readJson(path.join(PAGES_DIR, record.id, "page.json"));
  if (meta && meta.port === server.port && !meta.closed && meta.build === pageBuild()) return;
  const snap = await api(server, record, "snapshot");
  writePage(record, { port: server.port, text: snap.text });
}

function lavishOpen(page) {
  const cmd = process.env.LAVISH_AXI === undefined ? "lavish-axi" : process.env.LAVISH_AXI;
  if (!cmd) return null;
  const r = spawnSync(cmd, [page, "--no-open", "--reopen"], { cwd: path.dirname(page), encoding: "utf8" });
  const m = `${r.stdout}\n${r.stderr}`.match(/url:\s*"?(\S+?)"?\s*$/m);
  if (r.status !== 0 || !m) {
    process.stderr.write(`warning: Lavish did not open the page:\n${r.stdout}${r.stderr}`);
    return null;
  }
  return m[1];
}

// ---------------------------------------------------------------- commands

async function cmdOpen(argv) {
  let file;
  if (argv[0] === "--new") file = newDocPath(argv.slice(1).join(" "));
  else file = argv[0];
  if (!file) throw new Refusal("usage: fm-doc.sh open <file> | --new <name>");
  let real;
  try {
    real = fs.realpathSync(file);
  } catch {
    throw new Refusal(`no such file: ${file}`);
  }
  if (!fs.statSync(real).isFile()) throw new Refusal(`not a file: ${file}`);
  const refusal = projectRefusal(real);
  if (refusal) throw new Refusal(refusal);
  const id = docIdFor(real);
  const old = readJson(recordFile(id));
  const record = { id, path: real, key: old?.key || crypto.randomBytes(24).toString("base64url"), open: true, created: old?.created || new Date().toISOString() };
  writeJson(recordFile(id), record);
  const server = await ensureServer();
  let snap;
  try {
    snap = await api(server, record, "snapshot");
  } catch (err) {
    writeJson(recordFile(id), { ...record, open: false });
    throw err;
  }
  const page = writePage(record, { port: server.port, text: snap.text });
  out("doc", id);
  out("file", real);
  out("page", page);
  const url = lavishOpen(page);
  if (url) out("url", url);
}

function copyPaths(record, given) {
  const copy = path.resolve(given || path.join(os.tmpdir(), "fm-doc", record.id, path.basename(record.path)));
  return { copy, note: `${copy}.fm-doc.json` };
}

async function cmdRead(argv) {
  const record = resolveDoc(argv[0]);
  const to = argv.indexOf("--to") >= 0 ? argv[argv.indexOf("--to") + 1] : undefined;
  const server = await ensureServer();
  await ensurePage(record, server);
  const r = await api(server, record, "read", {});
  const { copy, note } = copyPaths(record, to);
  fs.mkdirSync(path.dirname(copy), { recursive: true });
  fs.writeFileSync(copy, r.text);
  writeJson(note, { doc: record.id, readId: r.readId, version: r.version });
  out("copy", copy);
  out("version", r.version);
  out("waiting", r.waiting);
}

async function cmdPropose(argv) {
  const record = resolveDoc(argv[0]);
  const from = argv.indexOf("--from") >= 0 ? argv[argv.indexOf("--from") + 1] : undefined;
  const { copy, note } = copyPaths(record, from);
  const read = readJson(note);
  if (!read || read.doc !== record.id) throw new Refusal(`no read of ${record.id} beside ${copy}; run read first`, 3);
  const text = fs.readFileSync(copy, "utf8");
  const server = await ensureServer();
  await ensurePage(record, server);
  const r = await api(server, record, "propose", { readId: read.readId, text });
  fs.writeFileSync(copy, r.text);
  writeJson(note, { doc: record.id, readId: r.readId, version: r.version });
  out("applied", r.applied);
  out("refused", r.refused.length);
  out("version", r.version);
  out("waiting", r.waiting);
  out("copy", `${copy} (rewritten with the current text)`);
  r.refused.forEach((p, i) => {
    process.stdout.write(`REFUSED ${i + 1} of ${r.refused.length} at line ${p.line}\nwas:\n`);
    for (const l of p.was.split("\n")) process.stdout.write(`| ${l}\n`);
    process.stdout.write("proposed:\n");
    for (const l of p.proposed.split("\n")) process.stdout.write(`| ${l}\n`);
  });
  if (r.refused.length) throw new Refusal("some parts touched words the captain changed since the read; redo them on the rewritten copy", 2);
}

async function cmdWhere(argv) {
  const record = resolveDoc(argv[0]);
  const flag = (name) => {
    const i = argv.indexOf(`--${name}`);
    return i >= 0 ? argv[i + 1] : undefined;
  };
  const run = flag("run");
  const [version, from, to] = ["version", "from", "to"].map((n) => Number(flag(n)));
  if (!run || ![version, from, to].every(Number.isInteger)) throw new Refusal("usage: fm-doc.sh where <doc> --run <run> --version <n> --from <n> --to <n>", 64);
  const server = await runningServer();
  if (!server) throw new Refusal("the document server is not running, so that note cannot be placed; find the passage by its words", 3);
  let r;
  try {
    r = await api(server, record, "where", { run, version, from, to });
  } catch (err) {
    if (err.status === 409) throw new Refusal(err.message, 3);
    throw err;
  }
  out("version", r.version);
  out("line", r.line);
  process.stdout.write("passage:\n");
  for (const l of r.text.split("\n")) process.stdout.write(`| ${l}\n`);
}

async function cmdWriting(argv) {
  const record = resolveDoc(argv[0]);
  const where = argv[1] === "--done" ? null : argv.slice(1).join(" ");
  if (where !== null && !where.trim()) throw new Refusal("usage: fm-doc.sh writing <doc> <where...> | --done");
  const server = await ensureServer();
  await ensurePage(record, server);
  await api(server, record, "writing", { where });
  out("writing", where ?? "(done)");
}

async function cmdClose(argv) {
  const record = resolveDoc(argv[0]);
  const server = await runningServer();
  let text;
  let waiting;
  if (server && record.open) {
    try {
      ({ text, waiting } = await api(server, record, "close", {}));
    } catch (err) {
      if (err.status !== 410) throw err;
    }
  }
  const latest = readJson(recordFile(record.id));
  writeJson(recordFile(record.id), { ...latest, open: false });
  if (text === undefined) text = fs.readFileSync(record.path, "utf8").replace(/^﻿/, "").replace(/\r\n/g, "\n");
  const meta = readJson(path.join(PAGES_DIR, record.id, "page.json"));
  writePage(record, { port: meta?.port ?? server?.port ?? 0, text, closed: true });
  out("closed", record.id);
  // With no server running, the count comes from what the last one saved.
  if (waiting === undefined) waiting = await pendingCount(record);
  fs.rmSync(path.join(DOCS_DIR, record.id, "pending.json"), { force: true });
  out("waiting", waiting);
}

// The worker changes still waiting in the last saved record, for when no
// server is running to ask.
async function pendingCount(record) {
  const saved = readJson(path.join(DOCS_DIR, record.id, "pending.json"));
  if (!saved || typeof saved.text !== "string" || typeof saved.accepted !== "string") return 0;
  const { pendingItems } = await import("./doc-cowork/core.mjs");
  return pendingItems(saved.accepted, saved.text).length;
}

function cmdList() {
  let ids = [];
  try {
    ids = fs.readdirSync(DOCS_DIR);
  } catch {}
  for (const id of ids.sort()) {
    const r = readJson(recordFile(id));
    if (r) process.stdout.write(`${r.id}\t${r.open ? "open" : "closed"}\t${r.path}\n`);
  }
}

async function cmdStop() {
  const s = await runningServer();
  if (!s) {
    out("server", "not running");
    return;
  }
  process.kill(s.pid, "SIGTERM");
  for (let i = 0; i < 100 && pidAlive(s.pid); i++) await sleep(50);
  if (pidAlive(s.pid)) throw new Refusal(`the document server (pid ${s.pid}) did not stop`);
  out("server", "stopped");
}

const commands = { open: cmdOpen, read: cmdRead, propose: cmdPropose, where: cmdWhere, writing: cmdWriting, close: cmdClose, list: cmdList, stop: cmdStop };

async function main() {
  const [cmd, ...rest] = process.argv.slice(2);
  if (!commands[cmd]) {
    process.stderr.write("usage: fm-doc.sh open|read|propose|where|writing|close|list|stop ... (see bin/fm-doc.mjs)\n");
    process.exit(64);
  }
  await commands[cmd](rest);
}

main().catch((err) => {
  if (err instanceof Refusal) {
    process.stderr.write(`fm-doc: ${err.message}\n`);
    process.exit(err.code);
  }
  process.stderr.write(`fm-doc: ${err.stack || err}\n`);
  process.exit(1);
});
