#!/usr/bin/env node
// fm-signed-in-browser.mjs - the client and session holder behind
// bin/fm-signed-in-browser.sh, whose header owns the contract. Run it only
// through that script, which pins and installs the server it names in
// FM_SIGNED_IN_BROWSER_SERVER.

import { spawn } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPT = fileURLToPath(import.meta.url);
const FM_HOME = process.env.FM_HOME;
const TOKEN_FILE = FM_HOME ? path.join(FM_HOME, "config", "playwright-extension-token") : "";
const TOKEN_ENV = "PLAYWRIGHT_MCP_EXTENSION_TOKEN";
const OPENS_FILE = FM_HOME ? path.join(FM_HOME, "config", "signed-in-browser-opens") : "";
const START_WAIT_MS = 120_000;
const CALL_TIMEOUT_MS = 300_000;

const EXIT = { ok: 0, usage: 1, toolError: 2, ended: 3, noSession: 4 };

function die(message, code = EXIT.usage) {
  process.stderr.write(`fm-signed-in-browser: ${message}\n`);
  process.exit(code);
}

// --- token -----------------------------------------------------------------

// Reads and checks the token. Every message names the file and the fault,
// never any part of its value.
export function readToken(file) {
  let st;
  try {
    st = fs.statSync(file);
  } catch {
    return { error: `no token file at ${file}` };
  }
  if (!st.isFile()) return { error: `${file} is not a regular file` };
  if ((st.mode & 0o077) !== 0) return { error: `${file} is readable or writable by others; chmod 600 it` };
  let raw = fs.readFileSync(file, "utf8");
  if (raw.endsWith("\r\n")) raw = raw.slice(0, -2);
  else if (raw.endsWith("\n")) raw = raw.slice(0, -1);
  if (raw.length === 0) return { error: `${file} is empty` };
  if (/[\r\n]/.test(raw)) return { error: `${file} holds more than one line; it must hold the token alone` };
  if (/\s/.test(raw)) return { error: `${file} contains white space; it must hold the token alone` };
  if (raw.includes("=")) return { error: `${file} contains "="; it must hold the token's value alone, not NAME=value` };
  if (!/^[\x21-\x7e]+$/.test(raw)) return { error: `${file} contains characters a token never has` };
  return { token: raw };
}

// The route can be held closed until a local date, one YYYY-MM-DD line in
// config/signed-in-browser-opens; no file means open. A file that does not
// read as a date keeps it closed.
export function closedUntil(file, now = new Date()) {
  let raw;
  try {
    raw = fs.readFileSync(file, "utf8").trim();
  } catch {
    return null;
  }
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(raw);
  if (!m) return `${file} does not hold a YYYY-MM-DD date`;
  const opens = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  return now < opens ? `the route opens on ${raw} (${file})` : null;
}

// --- session paths ---------------------------------------------------------

function checkTaskId(id) {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(id || "")) die(`task id must be 1-64 letters, digits, '.', '_' or '-' (got '${id ?? ""}')`);
  return id;
}

function sessionPaths(task) {
  const dir = path.join(FM_HOME, "data", task, "signed-in-browser");
  // Unix socket paths are short on macOS (104 bytes), so the socket lives in a
  // private folder under the temp dir, named by a hash of the session folder.
  const sockDir = path.join(os.tmpdir(), `fm-sib-${process.getuid()}`);
  const hash = crypto.createHash("sha256").update(dir).digest("hex").slice(0, 16);
  return {
    dir,
    out: path.join(dir, "out"),
    log: path.join(dir, "holder.log"),
    pid: path.join(dir, "holder.pid"),
    sockDir,
    sock: path.join(sockDir, `${hash}.sock`),
  };
}

function ensureSockDir(sockDir) {
  fs.mkdirSync(sockDir, { recursive: true, mode: 0o700 });
  const st = fs.lstatSync(sockDir);
  if (!st.isDirectory() || st.uid !== process.getuid() || (st.mode & 0o077) !== 0) {
    die(`${sockDir} must be a private folder owned by you`);
  }
}

function pidAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === "EPERM";
  }
}

// --- client ----------------------------------------------------------------

function request(sock, message, timeoutMs = CALL_TIMEOUT_MS + 30_000) {
  return new Promise((resolve) => {
    const conn = net.createConnection(sock);
    let buf = "";
    const timer = setTimeout(() => {
      conn.destroy();
      resolve({ code: EXIT.usage, text: "the session did not answer in time" });
    }, timeoutMs);
    conn.on("connect", () => conn.write(JSON.stringify(message) + "\n"));
    conn.on("data", (d) => (buf += d));
    conn.on("error", (e) => {
      clearTimeout(timer);
      resolve(e.code === "ENOENT" || e.code === "ECONNREFUSED" ? null : { code: EXIT.usage, text: `session socket: ${e.message}` });
    });
    conn.on("end", () => {
      clearTimeout(timer);
      try {
        resolve(JSON.parse(buf));
      } catch {
        resolve({ code: EXIT.ended, text: "the session ended without an answer" });
      }
    });
  });
}

function print(reply) {
  if (reply.text) process.stdout.write(reply.text.endsWith("\n") ? reply.text : reply.text + "\n");
  process.exit(reply.code);
}

async function startCommand(task) {
  if (!process.env.FM_SIGNED_IN_BROWSER_SERVER) die("no server program; run this through bin/fm-signed-in-browser.sh");
  const closed = closedUntil(OPENS_FILE);
  if (closed) die(`not started: ${closed}; report needs-decision for the page you need`);
  const tok = readToken(TOKEN_FILE);
  if (tok.error) die(`token refused, nothing started: ${tok.error}`);
  const p = sessionPaths(task);
  ensureSockDir(p.sockDir);
  const existing = await request(p.sock, { op: "status" }, 5_000);
  if (existing) die(`a session for ${task} is already running; use call, or stop it first`);
  try {
    const old = Number(fs.readFileSync(p.pid, "utf8"));
    if (old && pidAlive(old)) die(`a session holder for ${task} (pid ${old}) is still running but not answering; stop it before starting another`);
  } catch {}
  fs.rmSync(p.sock, { force: true });
  fs.rmSync(p.pid, { force: true });
  fs.mkdirSync(p.out, { recursive: true });
  const log = fs.openSync(p.log, "a");
  const holder = spawn(process.execPath, [SCRIPT, "__holder", task], {
    detached: true,
    stdio: ["ignore", log, log, "pipe"],
    env: process.env,
  });
  fs.closeSync(log);
  let buf = "";
  const done = new Promise((resolve) => {
    holder.stdio[3].on("data", (d) => (buf += d));
    holder.stdio[3].on("close", resolve);
  });
  const timer = setTimeout(() => {
    process.stderr.write(`fm-signed-in-browser: the session did not report its connect within ${START_WAIT_MS / 1000}s; see ${p.log}\n`);
    process.exit(EXIT.usage);
  }, START_WAIT_MS);
  await done;
  clearTimeout(timer);
  holder.unref();
  let reply;
  try {
    reply = JSON.parse(buf);
  } catch {
    reply = { code: EXIT.ended, text: `the session ended before it could connect; see ${p.log}` };
  }
  print(reply);
}

async function clientCommand(op, task, rest) {
  const p = sessionPaths(task);
  const message = { op };
  if (op === "call") {
    const [tool, json] = rest;
    if (!tool) die("call needs a tool name; `tools <task-id>` lists them");
    message.tool = tool;
    try {
      message.args = json === undefined ? {} : JSON.parse(json);
    } catch (e) {
      die(`tool arguments are not JSON: ${e.message}`);
    }
    if (message.args === null || typeof message.args !== "object" || Array.isArray(message.args)) die("tool arguments must be a JSON object");
  }
  const reply = await request(p.sock, message);
  if (!reply) {
    process.stderr.write(`fm-signed-in-browser: no session is running for ${task}\n`);
    process.exit(EXIT.noSession);
  }
  print(reply);
}

// --- holder ----------------------------------------------------------------

// Addresses, titles and page text that mark a sign-in, code or "was this you?"
// page. A match ends the session: a false stop costs a report, a missed one
// could put a worker's typing into a sign-in form.
const SIGN_IN_HOST = /^(login|signin|sso|auth|idp|idmsa|appleid|accounts)\./i;
const SIGN_IN_SEGMENT = /^(login|log-in|logon|signin|sign-in|sign_in|session|sessions|authenticate|authorize|auth|oauth|oauth2|sso|saml|2fa|two-factor|two_factor|mfa|otp|verify|verification|challenge|checkpoint|reauth|sudo)$/i;
const SIGN_IN_TITLE = /\b(sign[ -]?in|log[ -]?in|two-factor|2-step|verification|verify (it'?s )?you)\b/i;
const SIGN_IN_TEXT = /textbox "[^"\n]*(password|passcode|verification code|security code|one-time)[^"\n]*"|was this you\??|confirm (it'?s|that it'?s) you|verify (it'?s|that it'?s) you|enter the (verification |security )?code|verification code|one-time (pass)?code/i;

function bareUrl(u) {
  try {
    const url = new URL(u);
    return `${url.origin}${url.pathname}`;
  } catch {
    return u.split(/[?#]/)[0];
  }
}

export function stopPageReason(text, readFile) {
  const urls = [...text.matchAll(/^- Page URL: (\S+)/gm)].map((m) => m[1]);
  const titles = [...text.matchAll(/^- Page Title: (.*)$/gm)].map((m) => m[1]);
  const url = urls.at(-1);
  if (url) {
    try {
      const parsed = new URL(url);
      if (/^https?:$/.test(parsed.protocol)) {
        if (SIGN_IN_HOST.test(parsed.hostname)) return `sign-in page at ${bareUrl(url)}`;
        const segment = parsed.pathname.split("/").find((s) => SIGN_IN_SEGMENT.test(s));
        if (segment) return `sign-in page at ${bareUrl(url)}`;
      }
    } catch {}
  }
  const title = titles.at(-1);
  if (url && title && SIGN_IN_TITLE.test(title)) return `sign-in page ("${title}") at ${bareUrl(url)}`;
  let body = text;
  for (const m of text.matchAll(/\[Snapshot\]\(([^)]+)\)/g)) body += "\n" + (readFile(m[1]) ?? "");
  if (url && SIGN_IN_TEXT.test(body)) return `sign-in, code or "was this you?" page at ${bareUrl(url)}`;
  return null;
}

// Tab lines as the server renders them: "- 0: (current) [title](url)".
function parseTabs(text) {
  return [...text.matchAll(/^- (\d+):(?: \(current\))? \[(.*)\]\((.*)\)/gm)].map((m) => ({ index: Number(m[1]), title: m[2], url: m[3] }));
}

// A connect failure or a lost connection, as the server words them.
const CONNECTION_LOST = /extension did not connect|Extension not connected|Another extension connection|Target page, context or browser has been closed|Browser has been closed|browser has disconnected|Playwright Extension not found/i;

const REFUSED_TOOLS = {
  browser_close: "browser_close only detaches in this mode and leaves the tabs open; use `stop`, which closes them",
  browser_install: "the session drives the captain's own Chrome; there is nothing to install",
  browser_run_code_unsafe: "raw Playwright code would bypass the sign-in stop and the page tracking; use the other tools",
};

async function holderMain(task) {
  const p = sessionPaths(task);
  const report = fs.createWriteStream(null, { fd: 3 });
  let reported = false;
  // Resolves once the starter has the reply, so an exit right after it never
  // loses it.
  const reportStart = (reply) =>
    new Promise((resolve) => {
      if (reported) return resolve();
      reported = true;
      report.end(JSON.stringify(reply), resolve);
    });
  const note = (line) => process.stdout.write(`[${new Date().toISOString()}] ${line}\n`);

  const tok = readToken(TOKEN_FILE);
  if (tok.error) {
    await reportStart({ code: EXIT.usage, text: `token refused, nothing started: ${tok.error}` });
    process.exit(EXIT.usage);
  }
  const token = tok.token;
  const scrub = (s) => (s && s.includes(token) ? s.split(token).join("<token>") : s);
  const holderStartedAt = Date.now();

  const server = spawn(
    process.env.FM_SIGNED_IN_BROWSER_SERVER,
    ["--extension", "--background", "--session-name", task, "--output-dir", p.out, "--image-responses", "omit", "--redact-url-params", "token"],
    { cwd: p.dir, stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, [TOKEN_ENV]: token } },
  );
  note(`server started (pid ${server.pid}) for session ${task}`);
  fs.writeFileSync(p.pid, `${process.pid}\n`);

  let serverExited = false;
  let errBuf = "";
  server.stderr.setEncoding("utf8");
  server.stderr.on("data", (d) => {
    errBuf += d;
    let i;
    while ((i = errBuf.indexOf("\n")) >= 0) {
      process.stdout.write(`server: ${scrub(errBuf.slice(0, i))}\n`);
      errBuf = errBuf.slice(i + 1);
    }
  });

  // JSON-RPC over the server's stdio.
  let nextId = 0;
  const pending = new Map();
  let outBuf = "";
  server.stdout.setEncoding("utf8");
  server.stdout.on("data", (d) => {
    outBuf += d;
    let i;
    while ((i = outBuf.indexOf("\n")) >= 0) {
      const line = outBuf.slice(0, i);
      outBuf = outBuf.slice(i + 1);
      if (!line.trim()) continue;
      let m;
      try {
        m = JSON.parse(line);
      } catch {
        continue;
      }
      if (m.method && m.id !== undefined) {
        const result = m.method === "roots/list" ? { result: { roots: [] } } : { error: { code: -32601, message: "not supported" } };
        server.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: m.id, ...result }) + "\n");
      } else if (m.id !== undefined && pending.has(m.id)) {
        pending.get(m.id)(m);
        pending.delete(m.id);
      }
    }
  });
  const rpc = (method, params, timeoutMs = CALL_TIMEOUT_MS) =>
    new Promise((resolve) => {
      if (serverExited) return resolve({ error: { message: "the server has exited" } });
      const id = ++nextId;
      const timer = setTimeout(() => {
        pending.delete(id);
        resolve({ error: { message: `no answer within ${timeoutMs / 1000}s` } });
      }, timeoutMs);
      pending.set(id, (m) => {
        clearTimeout(timer);
        resolve(m);
      });
      server.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    });
  const callTool = async (name, args) => {
    const m = await rpc("tools/call", { name, arguments: args });
    if (m.error) return { error: true, text: scrub(m.error.message || JSON.stringify(m.error)) };
    const text = (m.result?.content || []).filter((c) => c.type === "text").map((c) => c.text).join("\n");
    return { error: Boolean(m.result?.isError), text: scrub(text) };
  };

  // Session state.
  let connected = false;
  let lost = false;
  let ending = null;
  let lastTabs = [];
  let tools = [];
  let listener = null;
  let idleTimer = null;
  const idleMs = Number(process.env.FM_SIGNED_IN_BROWSER_IDLE_SECS || 600) * 1000;

  server.on("exit", (code, signal) => {
    serverExited = true;
    note(`server exited (${signal || code})`);
    for (const resolve of pending.values()) resolve({ error: { message: "the server has exited" } });
    pending.clear();
    if (!ending) {
      lost = true;
      void finish("the server exited", EXIT.ended);
    }
  });

  // Closes every page this session opened, highest index first so the lower
  // indexes stay put, and checks that none is left. Makes no call when the
  // session never connected or lost its connection: a call then would open a
  // fresh connect page.
  async function closePages() {
    if (!connected || lost || serverExited) {
      if (connected && lastTabs.length) return `pages left open (connection lost): ${lastTabs.map((t) => bareUrl(t.url)).join(", ")}`;
      return connected ? "no pages to close (connection lost)" : "no pages were opened";
    }
    const listed = await callTool("browser_tabs", { action: "list" });
    if (listed.error) return `could not list pages to close: ${listed.text}`;
    let tabs = parseTabs(listed.text);
    const closed = [];
    const failed = [];
    for (let i = tabs.length - 1; i >= 0; i--) {
      const r = await callTool("browser_tabs", { action: "close", index: i });
      if (r.error) failed.push(`${bareUrl(tabs[i].url)} (${r.text.split("\n").find((l) => l && !l.startsWith("#")) || "error"})`);
      else closed.push(bareUrl(tabs[i].url));
      if (!r.error) lastTabs = parseTabs(r.text);
    }
    const left = failed.length ? failed : lastTabs.length ? lastTabs.map((t) => bareUrl(t.url)) : [];
    return `closed ${closed.length} page${closed.length === 1 ? "" : "s"}` + (left.length ? `; still open: ${left.join(", ")}` : "");
  }

  async function end(why) {
    if (ending) return ending;
    ending = (async () => {
      clearTimeout(idleTimer);
      note(`ending: ${why}`);
      let summary;
      try {
        summary = await closePages();
      } catch (e) {
        summary = `closing pages failed: ${e.message}`;
      }
      note(summary);
      listener?.close();
      fs.rmSync(p.sock, { force: true });
      fs.rmSync(p.pid, { force: true });
      if (!serverExited) {
        server.stdin.end();
        await new Promise((resolve) => {
          const t = setTimeout(() => {
            server.kill("SIGTERM");
            setTimeout(() => {
              if (!serverExited) server.kill("SIGKILL");
              resolve();
            }, 3_000);
          }, 5_000);
          server.once("exit", () => {
            clearTimeout(t);
            resolve();
          });
        });
      }
      note(`session ended after ${Math.round((Date.now() - holderStartedAt) / 1000)}s`);
      return summary;
    })();
    return ending;
  }

  const finish = async (why, code) => {
    await end(why);
    process.exit(code);
  };
  for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(sig, () => void finish(`received ${sig}`, EXIT.ended));
  process.on("uncaughtException", (e) => {
    note(`holder error: ${e.stack || e.message}`);
    void finish("holder error", EXIT.usage);
  });

  // Start: initialize, then the session's one connect attempt.
  const init = await rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "fm-signed-in-browser", version: "1" } }, 60_000);
  if (init.error) {
    const summary = await end("the server did not start");
    await reportStart({ code: EXIT.ended, text: `the server did not start: ${scrub(init.error.message)}\n${summary}` });
    return finish("start failed", EXIT.ended);
  }
  server.stdin.write(JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) + "\n");
  const listedTools = await rpc("tools/list", {}, 60_000);
  tools = listedTools.result?.tools || [];

  const first = await callTool("browser_tabs", { action: "list" });
  if (first.error) {
    lost = true;
    const summary = await end("the connect attempt failed");
    await reportStart({ code: EXIT.ended, text: `connect failed; the session ended without retrying:\n${first.text}\n${summary}` });
    return finish("connect failed", EXIT.ended);
  }
  connected = true;
  lastTabs = parseTabs(first.text);

  const readSnapshot = (rel) => {
    try {
      const file = path.resolve(p.dir, rel);
      if (!file.startsWith(p.dir + path.sep)) return null;
      return fs.readFileSync(file, "utf8");
    } catch {
      return null;
    }
  };

  const resetIdle = () => {
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => void finish(`idle for ${idleMs / 1000}s`, EXIT.ended), idleMs);
  };

  // Requests run one at a time, in arrival order.
  let queue = Promise.resolve();
  const handle = async (msg) => {
    if (ending) return { code: EXIT.ended, text: "the session is ending" };
    resetIdle();
    if (msg.op === "status") return { code: EXIT.ok, text: `session ${task}: connected, ${lastTabs.length} page${lastTabs.length === 1 ? "" : "s"} last seen; output in ${p.out}` };
    if (msg.op === "tools") {
      const lines = tools
        .filter((t) => !REFUSED_TOOLS[t.name])
        .map((t) => {
          const props = Object.entries(t.inputSchema?.properties || {}).map(([k, v]) => `${k}${(t.inputSchema.required || []).includes(k) ? "" : "?"}: ${v.enum ? v.enum.join("|") : v.type || "any"}`);
          return `${t.name}(${props.join(", ")}) - ${(t.description || "").split("\n")[0]}`;
        });
      return { code: EXIT.ok, text: lines.join("\n") };
    }
    if (msg.op === "stop") {
      const summary = await end("stop requested");
      return { code: EXIT.ok, text: `session ${task} stopped: ${summary}`, exitAfter: EXIT.ok };
    }
    if (msg.op !== "call") return { code: EXIT.usage, text: `unknown request ${msg.op}` };
    if (REFUSED_TOOLS[msg.tool]) return { code: EXIT.toolError, text: `refused: ${REFUSED_TOOLS[msg.tool]}` };
    const r = await callTool(msg.tool, msg.args || {});
    const tabs = parseTabs(r.text);
    if (tabs.length) lastTabs = tabs;
    if (r.error && CONNECTION_LOST.test(r.text)) {
      lost = true;
      const summary = await end("connection lost");
      return { code: EXIT.ended, text: `${r.text}\nSTOPPED: the connection to Chrome was lost; the session ended without reconnecting. ${summary}`, exitAfter: EXIT.ended };
    }
    const reason = stopPageReason(r.text, readSnapshot);
    if (reason) {
      const summary = await end(reason);
      return {
        code: EXIT.ended,
        text: `${r.text}\nSTOPPED: ${reason}. The session ended and typed nothing; ${summary}. Report the page; never sign in or enter a code yourself.`,
        exitAfter: EXIT.ended,
      };
    }
    return { code: r.error ? EXIT.toolError : EXIT.ok, text: r.text };
  };

  listener = net.createServer((conn) => {
    let buf = "";
    conn.setEncoding("utf8");
    conn.on("data", (d) => {
      buf += d;
      const i = buf.indexOf("\n");
      if (i < 0) return;
      let msg;
      try {
        msg = JSON.parse(buf.slice(0, i));
      } catch {
        conn.end(JSON.stringify({ code: EXIT.usage, text: "bad request" }));
        return;
      }
      queue = queue.then(async () => {
        let reply;
        try {
          reply = await handle(msg);
        } catch (e) {
          reply = { code: EXIT.usage, text: `holder error: ${e.message}` };
        }
        const { exitAfter, ...wire } = reply;
        // The holder exits only once the reply has reached the client.
        await new Promise((resolve) => conn.end(JSON.stringify(wire), resolve));
        if (exitAfter !== undefined) process.exit(exitAfter);
      });
    });
    conn.on("error", () => {});
  });
  await new Promise((resolve, reject) => {
    listener.once("error", reject);
    listener.listen(p.sock, resolve);
  });
  fs.chmodSync(p.sock, 0o600);
  resetIdle();
  note(`connected; ${lastTabs.length} page(s)`);
  await reportStart({ code: EXIT.ok, text: `session ${task} connected; output folder ${p.out}\n${first.text}` });
}

// --- entry -----------------------------------------------------------------

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(SCRIPT)) {
  const [op, task, ...rest] = process.argv.slice(2);
  if (!FM_HOME) die("FM_HOME is not set; run this through bin/fm-signed-in-browser.sh");
  if (op === "__holder") {
    await holderMain(checkTaskId(task));
  } else if (op === "start") {
    await startCommand(checkTaskId(task));
  } else if (["call", "tools", "status", "stop"].includes(op)) {
    await clientCommand(op, checkTaskId(task), rest);
  } else {
    die("usage: fm-signed-in-browser.sh start|call|tools|status|stop <task-id> ...; see --help");
  }
}
