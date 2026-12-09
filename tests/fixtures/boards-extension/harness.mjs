// Run chrome-extension/boards/background.js against a fake Chrome and a fake
// feed socket, then print the resulting window as JSON lines, one per step.
// Usage: node harness.mjs <background.js> <scenario.json>
// A scenario is {"tabs": [...], "steps": [...]}: each tab is
// {"url", "group"?, "active"?}; each step is {"boards": [keys], "origin": "..."}
// pushed as one feed message, or {"userGroup": "<title>", "url": "..."}.
import fs from "node:fs";
import vm from "node:vm";

const [, , bgPath, scenarioPath] = process.argv;
const scenario = JSON.parse(fs.readFileSync(scenarioPath, "utf8"));
const log = [];
const ev = () => { const fns = []; return { addListener: (f) => fns.push(f), fire: (...a) => fns.forEach((f) => f(...a)) }; };
let nextTab = 100, nextGroup = 10;
const win = { id: 1, focused: false };
const tabs = []; // {id, url, groupId, active, index}
const groups = []; // {id, title, windowId}
const reindex = () => tabs.forEach((t, i) => { t.index = i; });
const events = { tabsCreated: ev(), tabsActivated: ev(), groupsUpdated: ev(), startup: ev(), installed: ev() };
const chrome = {
  runtime: { onStartup: events.startup, onInstalled: events.installed },
  windows: {
    getLastFocused: async () => ({ id: win.id, focused: win.focused }),
  },
  tabs: {
    onCreated: events.tabsCreated, onActivated: events.tabsActivated,
    create: async ({ url, active, index }) => {
      log.push(`create active=${active}`);
      if (active !== false) win.focused = true;
      const t = { id: nextTab++, url, groupId: -1, active: false };
      tabs.splice(index ?? tabs.length, 0, t); reindex();
      return { ...t };
    },
    group: async ({ tabIds, groupId, createProperties }) => {
      let g = groups.find((x) => x.id === groupId);
      if (!g) { g = { id: nextGroup++, title: "", windowId: createProperties?.windowId ?? win.id }; groups.push(g); }
      for (const id of [].concat(tabIds)) tabs.find((t) => t.id === id).groupId = g.id;
      return g.id;
    },
    update: async (id, props) => {
      log.push(`update active=${props.active}`);
      if (props.active) win.focused = true;
      const t = tabs.find((x) => x.id === id);
      if (props.url) t.url = props.url;
      if (props.active) { tabs.forEach((x) => { x.active = false; }); t.active = true; }
      return { ...t };
    },
    query: async ({ groupId }) => tabs.filter((t) => t.groupId === groupId).map((t) => ({ ...t })),
    remove: async (ids) => {
      for (const id of [].concat(ids)) { const i = tabs.findIndex((t) => t.id === id); if (i >= 0) tabs.splice(i, 1); }
      for (let i = groups.length - 1; i >= 0; i--) if (!tabs.some((t) => t.groupId === groups[i].id)) groups.splice(i, 1);
      reindex();
    },
  },
  tabGroups: {
    onUpdated: events.groupsUpdated,
    query: async ({ title }) => groups.filter((g) => g.title === title).map((g) => ({ ...g })),
    update: async (id, props) => { const g = groups.find((x) => x.id === id); Object.assign(g, props); events.groupsUpdated.fire({ ...g }); return { ...g }; },
  },
};
let socket = null;
class FakeSocket {
  constructor(url) { this.url = url; this.readyState = 1; socket = this; setTimeout(() => this.onopen && this.onopen(), 0); }
}
FakeSocket.OPEN = 1;

for (const t of scenario.tabs || []) {
  let gid = -1;
  if (t.group) {
    let g = groups.find((x) => x.title === t.group);
    if (!g) { g = { id: nextGroup++, title: t.group, windowId: win.id }; groups.push(g); }
    gid = g.id;
  }
  tabs.push({ id: nextTab++, url: t.url, groupId: gid, active: !!t.active });
}
reindex();

vm.runInNewContext(fs.readFileSync(bgPath, "utf8"), { chrome, WebSocket: FakeSocket, URL, console, setTimeout, Promise, Map, Set, Math, JSON });
const settle = () => new Promise((r) => setTimeout(r, 20));
const snapshot = () => tabs.map((t) => {
  const g = groups.find((x) => x.id === t.groupId);
  return `${t.active ? "*" : ""}${g ? g.title : "-"}:${t.url}`;
});
await settle();
for (const step of scenario.steps) {
  if (step.userGroup) {
    const t = tabs.find((x) => x.url === step.url);
    const g = { id: nextGroup++, title: "", windowId: win.id }; groups.push(g); t.groupId = g.id;
    await chrome.tabGroups.update(g.id, { title: step.userGroup });
  } else {
    const boards = step.boards.map((k) => ({ key: k, url: `${step.origin}/session/${k}` }));
    socket.onmessage({ data: JSON.stringify({ type: "boards", boards }) });
  }
  await settle();
  console.log(JSON.stringify({ tabs: snapshot(), focused: win.focused, calls: log.splice(0) }));
}
