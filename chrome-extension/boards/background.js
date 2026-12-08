// Firstmate Boards: keep one tab group titled "Boards" holding exactly the
// open review boards that firstmate's local feed (bin/fm-boards-feed.py)
// pushes over a WebSocket.
//
// What it touches, and nothing else:
// - It adopts the first open tab group titled exactly "Boards"; with none open
//   and at least one board to show, it makes one in the last focused normal
//   window (never a new window).
// - Inside that group it opens each open board as a background tab
//   (active: false) and closes a tab only when it is a board page - a
//   /session/<16 hex> page on a board server origin the feed names - whose
//   board is no longer open. Other tabs in the group, and every tab and group
//   outside it, are left alone.
// - It never focuses or raises a window and never changes the active tab.
//
// docs/configuration.md "Review boards in a Chrome tab group" owns the
// operator contract.

const FEED_URL = "ws://127.0.0.1:4391/boards";
const GROUP_TITLE = "Boards";
const BOARD_PATH = /^\/session\/([0-9a-f]{16})$/;

let socket = null;
let latest = null; // { boards: [{key, url}], origins: [string] }
let retryMs = 1000;
let syncing = Promise.resolve();

function connect() {
  if (socket && socket.readyState <= WebSocket.OPEN) return;
  try {
    socket = new WebSocket(FEED_URL);
  } catch (err) {
    socket = null;
    scheduleRetry();
    return;
  }
  socket.onopen = () => { retryMs = 1000; };
  socket.onmessage = (event) => {
    let msg;
    try { msg = JSON.parse(event.data); } catch { return; }
    if (msg.type !== "boards" || !Array.isArray(msg.boards) || !Array.isArray(msg.origins)) return;
    latest = { boards: msg.boards, origins: msg.origins };
    requestSync();
  };
  socket.onclose = () => { socket = null; scheduleRetry(); };
  socket.onerror = () => {};
}

// While the worker is alive it retries with backoff; once Chrome stops an idle
// worker, the next browser event below starts it and connects again.
function scheduleRetry() {
  setTimeout(connect, retryMs);
  retryMs = Math.min(retryMs * 2, 30000);
}

function requestSync() {
  syncing = syncing.then(sync).catch((err) => console.warn("Boards sync failed:", err));
}

function boardKey(url, origins) {
  try {
    const u = new URL(url);
    if (!origins.includes(u.origin) || u.search || u.hash) return null;
    const m = BOARD_PATH.exec(u.pathname);
    return m ? m[1] : null;
  } catch {
    return null;
  }
}

async function findOrMakeGroup(firstUrl) {
  const groups = await chrome.tabGroups.query({ title: GROUP_TITLE });
  if (groups.length > 0) return { group: groups[0], created: null };
  if (!firstUrl) return { group: null, created: null };
  let win;
  try {
    win = await chrome.windows.getLastFocused({ windowTypes: ["normal"] });
  } catch {
    return { group: null, created: null };
  }
  const tab = await chrome.tabs.create({ windowId: win.id, url: firstUrl, active: false });
  const groupId = await chrome.tabs.group({ tabIds: [tab.id], createProperties: { windowId: win.id } });
  const group = await chrome.tabGroups.update(groupId, { title: GROUP_TITLE });
  return { group, created: firstUrl };
}

async function sync() {
  if (!latest) return;
  const { boards, origins } = latest;
  const { group, created } = await findOrMakeGroup(boards[0] && boards[0].url);
  if (!group) return;
  const open = new Map(boards.map((b) => [b.key, b.url]));
  const tabs = await chrome.tabs.query({ groupId: group.id });
  const shown = new Set();
  const retired = [];
  for (const tab of tabs) {
    const key = boardKey(tab.pendingUrl || tab.url || "", origins);
    if (key === null) continue;
    if (open.has(key)) shown.add(key);
    else retired.push(tab.id);
  }
  // Open before closing, so the group never empties (Chrome deletes an empty group).
  let index = Math.max(...tabs.map((t) => t.index));
  for (const [key, url] of open) {
    if (shown.has(key) || url === created) continue;
    const tab = await chrome.tabs.create({ windowId: group.windowId, url, active: false, index: ++index });
    await chrome.tabs.group({ groupId: group.id, tabIds: [tab.id] });
  }
  if (retired.length > 0) await chrome.tabs.remove(retired);
}

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.tabs.onActivated.addListener(connect);
chrome.tabs.onCreated.addListener(connect);
// A group he has just titled "Boards" is adopted at once.
chrome.tabGroups.onUpdated.addListener((group) => {
  connect();
  if (group.title === GROUP_TITLE) requestSync();
});
connect();
