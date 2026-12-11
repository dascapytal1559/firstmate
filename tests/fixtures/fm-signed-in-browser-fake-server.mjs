#!/usr/bin/env node
// A stand-in for `playwright-mcp --extension` for tests/fm-signed-in-browser.test.sh:
// a stdio MCP server whose tabs live in memory, worded as @playwright/mcp
// 0.0.86 words them. It never touches a browser.
//
// FAKE_LOG      JSON lines: {"event":"argv",...} once, then one
//               {"event":"call","name":...,"args":...} per tool call.
// FAKE_STATE    the open tabs as JSON, rewritten after every change.
// The argv record says whether PLAYWRIGHT_MCP_EXTENSION_TOKEN carried exactly
// the token in $FM_HOME/config/playwright-extension-token, and whether any
// argument contained it.
// FAKE_CONNECT  "fail": the first tool call fails as a wrong token does.
// FAKE_LOSE     a file; once it exists, every tool call fails as a lost
//               connection does.
// Pages: a URL holds its own title and snapshot text in its query,
// ?title=...&text=..., so a test can build any page it needs.
import fs from "node:fs";
import path from "node:path";

const argv = process.argv.slice(2);
const outDir = argv[argv.indexOf("--output-dir") + 1];
const token = fs.readFileSync(path.join(process.env.FM_HOME, "config", "playwright-extension-token"), "utf8").trim();
const log = (o) => fs.appendFileSync(process.env.FAKE_LOG, JSON.stringify(o) + "\n");
log({
  event: "argv",
  argv,
  tokenEnvMatches: process.env.PLAYWRIGHT_MCP_EXTENSION_TOKEN === token,
  tokenInArgv: token !== "" && argv.some((a) => a.includes(token)),
});
// A server's own debug output can carry the token; the holder must scrub it.
process.stderr.write(`fake server up; connect page would carry token=${process.env.PLAYWRIGHT_MCP_EXTENSION_TOKEN}\n`);

let tabs = [];
let current = -1;
let calls = 0;
let snapshots = 0;
const save = () => fs.writeFileSync(process.env.FAKE_STATE, JSON.stringify(tabs));
save();

const tabLines = () =>
  tabs.length ? tabs.map((t, i) => `- ${i}:${i === current ? " (current)" : ""} [${t.title}](${t.url})`).join("\n") : "No open tabs. Navigate to a URL to create one.";

function navigate(url) {
  const q = new URL(url).searchParams;
  tabs[current] = { url, title: q.get("title") ?? "Page" };
  save();
  const file = path.join(outDir, `page-${++snapshots}.yml`);
  fs.writeFileSync(file, `- heading "${q.get("title") ?? "Page"}"\n${q.get("text") ?? ""}\n`);
  return [
    "### Ran Playwright code",
    "```js",
    `await page.goto('${url}');`,
    "```",
    "### Page",
    `- Page URL: ${url}`,
    `- Page Title: ${tabs[current].title}`,
    "### Snapshot",
    `- [Snapshot](${path.relative(process.cwd(), file)})`,
  ].join("\n");
}

const err = (text) => ({ content: [{ type: "text", text: `### Error\n${text}` }], isError: true });
const ok = (text) => ({ content: [{ type: "text", text }] });

function call(name, args) {
  calls++;
  log({ event: "call", name, args });
  if (process.env.FAKE_CONNECT === "fail" && calls === 1) {
    return err("Error: Playwright extension did not connect within 30s after opening the connect page. Make sure the extension is installed in the Chrome profile and PLAYWRIGHT_MCP_EXTENSION_TOKEN matches its token.");
  }
  if (process.env.FAKE_LOSE && fs.existsSync(process.env.FAKE_LOSE)) return err("Error: Target page, context or browser has been closed");
  if (name === "browser_tabs") {
    if (args.action === "list") {
      if (!tabs.length) {
        tabs.push({ url: "about:blank", title: "" });
        current = 0;
        save();
      }
    } else if (args.action === "new") {
      tabs.push({ url: "about:blank", title: "" });
      current = tabs.length - 1;
      save();
      if (args.url) navigate(args.url);
    } else if (args.action === "close") {
      const i = args.index ?? current;
      if (!tabs[i]) return err(`Error: Tab ${i} not found`);
      tabs.splice(i, 1);
      current = tabs.length ? Math.min(current, tabs.length - 1) : -1;
      save();
    }
    return ok(`### Result\n${tabLines()}`);
  }
  if (name === "browser_navigate") {
    if (current < 0) {
      tabs.push({ url: "about:blank", title: "" });
      current = 0;
    }
    return ok(navigate(args.url));
  }
  if (name === "browser_evaluate") return err("Error: page.evaluate: ReferenceError: nope is not defined");
  if (name === "browser_echo_token") return ok(`### Result\nthe page saw ${process.env.PLAYWRIGHT_MCP_EXTENSION_TOKEN}`);
  return ok(`### Result\n${name} done`);
}

const TOOLS = ["browser_tabs", "browser_navigate", "browser_type", "browser_evaluate", "browser_close", "browser_echo_token"].map((name) => ({
  name,
  description: `${name} (fake)`,
  inputSchema: { type: "object", properties: { url: { type: "string" } }, required: [] },
}));

let buf = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (d) => {
  buf += d;
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const m = JSON.parse(buf.slice(0, i));
    buf = buf.slice(i + 1);
    if (m.id === undefined) continue;
    let result;
    if (m.method === "initialize") result = { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "fake", version: "0" } };
    else if (m.method === "tools/list") result = { tools: TOOLS };
    else if (m.method === "tools/call") result = call(m.params.name, m.params.arguments || {});
    else result = {};
    process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id: m.id, result }) + "\n");
  }
});
process.stdin.on("end", () => process.exit(0));
