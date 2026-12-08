#!/usr/bin/env node
// tests/fm-doc-client.mjs - a scripted stand-in for the co-working page, for
// tests/fm-doc.test.sh. It talks to the document server exactly as the page
// does (same routes, same change format, the real @codemirror/collab logic
// from bin/doc-cowork/core.mjs) and prints JSON.
//
// Usage: node tests/fm-doc-client.mjs --home <home> --doc <id> <command> [args]
//   snapshot
//   edit <from> <to> <insert>      one push at the current version
//   stale-edit <from> <to> <insert> one push at version - 1
//   item <keep|undo> <index>       keep or undo the index-th waiting change
//   post <action> [json]           any POST route
//   get <action>                   any GET route
//   events <count> [since] [run]   the first <count> server-sent events
//   converge                       two pages typing into one sentence at once
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const core = await import(path.join(HERE, "..", "bin", "doc-cowork", "core.mjs"));
const { ChangeSet, EditorState, collab, receiveUpdates, sendableUpdates, getSyncedVersion } = core;

const argv = process.argv.slice(2);
const opt = (name) => {
  const i = argv.indexOf(name);
  if (i < 0) return undefined;
  const v = argv[i + 1];
  argv.splice(i, 2);
  return v;
};
const home = opt("--home");
const id = opt("--doc");
const [cmd, ...rest] = argv;
const stateDir = path.join(process.env.FM_STATE_OVERRIDE || path.join(home, "state"), "doc-cowork");
const dataDir = path.join(process.env.FM_DATA_OVERRIDE || path.join(home, "data"), "doc-cowork");
const server = JSON.parse(fs.readFileSync(path.join(stateDir, "server.json"), "utf8"));
const record = JSON.parse(fs.readFileSync(path.join(dataDir, id, "record.json"), "utf8"));
const url = (action, extra = "") => `http://127.0.0.1:${server.port}/d/${id}/${action}?key=${encodeURIComponent(process.env.FM_DOC_TEST_KEY ?? record.key)}${extra}`;

async function call(action, body) {
  const r = await fetch(url(action), body === undefined ? {} : { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  return { status: r.status, ...(await r.json().catch(() => ({}))) };
}

const print = (v) => process.stdout.write(JSON.stringify(v) + "\n");

async function pushOne(versionShift, from, to, insert) {
  const snap = await call("snapshot");
  const cs = ChangeSet.of([{ from: Number(from), to: Number(to), insert }], snap.text.length);
  return call("push", { run: snap.run, version: snap.version + versionShift, clientID: "test-client", changes: [cs.toJSON()] });
}

// Read server-sent events until <count> arrive or the timeout passes.
async function events(count, query, timeoutMs = 4000) {
  const ctl = new AbortController();
  const timer = setTimeout(() => ctl.abort(), timeoutMs);
  const got = [];
  try {
    const r = await fetch(url("events", query), { signal: ctl.signal });
    const reader = r.body.getReader();
    let buf = "";
    while (got.length < count) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += Buffer.from(value).toString("utf8");
      let i;
      while ((i = buf.indexOf("\n\n")) >= 0 && got.length < count) {
        const block = buf.slice(0, i);
        buf = buf.slice(i + 2);
        const data = block.split("\n").filter((l) => l.startsWith("data: ")).map((l) => l.slice(6)).join("\n");
        if (data) got.push(JSON.parse(data));
      }
    }
  } catch (err) {
    if (err.name !== "AbortError") throw err;
  } finally {
    clearTimeout(timer);
    ctl.abort();
  }
  return got;
}

// One simulated page: a collab EditorState fed by the event stream and pushing
// its own typing, as the real page does.
class Page {
  constructor(name, snap) {
    this.name = name;
    this.run = snap.run;
    this.state = EditorState.create({ doc: snap.text, extensions: [collab({ startVersion: snap.version, clientID: name })] });
    this.ctl = new AbortController();
  }
  type(pos, insert) {
    this.state = this.state.update({ changes: { from: pos, insert } }).state;
  }
  async push() {
    const updates = sendableUpdates(this.state);
    if (!updates.length) return;
    await call("push", { run: this.run, version: getSyncedVersion(this.state), clientID: this.name, changes: updates.map((u) => u.changes.toJSON()) });
  }
  listen() {
    const reader = (async () => {
      const r = await fetch(url("events", `&run=${this.run}&since=${getSyncedVersion(this.state)}`), { signal: this.ctl.signal });
      const rd = r.body.getReader();
      let buf = "";
      for (;;) {
        const { value, done } = await rd.read();
        if (done) return;
        buf += Buffer.from(value).toString("utf8");
        let i;
        while ((i = buf.indexOf("\n\n")) >= 0) {
          const block = buf.slice(0, i);
          buf = buf.slice(i + 2);
          const data = block.split("\n").filter((l) => l.startsWith("data: ")).map((l) => l.slice(6)).join("\n");
          if (!data) continue;
          const ev = JSON.parse(data);
          if (ev.type !== "update" || ev.version !== getSyncedVersion(this.state) + 1) continue;
          this.state = this.state.update(receiveUpdates(this.state, [{ changes: ChangeSet.fromJSON(ev.changes), clientID: ev.clientID }])).state;
        }
      }
    })().catch((err) => {
      if (err.name !== "AbortError") throw err;
    });
    this.done = reader;
  }
  stop() {
    this.ctl.abort();
    return this.done;
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function converge() {
  const snap = await call("snapshot");
  const sentence = snap.text.indexOf("sure");
  const a = new Page("page-a", snap);
  const b = new Page("page-b", snap);
  a.listen();
  b.listen();
  await sleep(150);
  // Both type into the same sentence before either sees the other.
  for (let round = 0; round < 6; round++) {
    a.type(sentence + round, "A");
    b.type(sentence + round * 2, "b");
    await Promise.all([a.push(), b.push()]);
    await sleep(60);
  }
  for (let i = 0; i < 40 && (sendableUpdates(a.state).length || sendableUpdates(b.state).length); i++) {
    await Promise.all([a.push(), b.push()]);
    await sleep(60);
  }
  await sleep(200);
  const final = await call("snapshot");
  await Promise.all([a.stop(), b.stop()]);
  return { a: a.state.doc.toString(), b: b.state.doc.toString(), server: final.text, pendingA: sendableUpdates(a.state).length, pendingB: sendableUpdates(b.state).length };
}

if (cmd === "snapshot") print(await call("snapshot"));
else if (cmd === "edit") print(await pushOne(0, ...rest));
else if (cmd === "stale-edit") print(await pushOne(-1, ...rest));
else if (cmd === "item") {
  const snap = await call("snapshot");
  const it = snap.pending[Number(rest[1])];
  print(await call(rest[0], { version: snap.version, fromB: it.fromB, toB: it.toB }));
} else if (cmd === "post") print(await call(rest[0], rest[1] ? JSON.parse(rest[1]) : {}));
else if (cmd === "get") print(await call(rest[0]));
else if (cmd === "events") {
  const [count, since, run] = rest;
  const snap = await call("snapshot");
  const q = `&since=${since ?? snap.version}&run=${run ?? snap.run}`;
  for (const ev of await events(Number(count), q)) print(ev);
} else if (cmd === "converge") print(await converge());
else {
  process.stderr.write(`unknown command ${cmd}\n`);
  process.exit(64);
}
