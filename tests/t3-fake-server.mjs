#!/usr/bin/env node
// tests/t3-fake-server.mjs - a fake T3 Code server for the t3code backend
// suites (tests/fm-t3-mcp.test.sh, tests/fm-backend-t3code.test.sh).
//
// It serves T3's headless OAuth sign-in (/oauth/mcp/register, /decision,
// /token) and the Orchestrator V2 `/mcp` streamable-HTTP endpoint with the
// tool subset bin/fm-t3-mcp.mjs drives. Shapes follow T3 main 50647de0 and
// 0.0.46 nightly as recorded in docs/verification/runtime-backends.md,
// including the protocol facts a simpler fake would hide:
//   - t3_thread_list pages by cursor (default 50, at most 100) and reports
//     each thread's relationshipToParent (fork or subagent);
//   - t3_thread_read caps limit at 100;
//   - t3_thread_wait waits on the exact runId when given and on the latest
//     run by ordinal otherwise, blocking until that run is terminal or the
//     timeout passes;
//   - t3_thread_interrupt targets the latest active run and only requests
//     the stop: the run ends asynchronously, before the next call by default;
//   - archive is distinct from run end: the active run ends asynchronously;
//   - a send is committed before its reply, which dropReplyTools can lose;
//   - t3_thread_send mode restart, as on Claude, stops the running turn and
//     starts the message as the next run (delivery restarted); with no
//     running turn and no earlier delivery under that client request id it
//     is refused thread_not_sendable before anything is committed;
//   - pendingRequestCount counts every pending runtime request, while the
//     pending-request tools see only user-input questions;
//   - the fake serves T3 0.1.3's tool names: t3_thread_configure called
//     without modelSelection is the configuration read, and
//     t3_pending_request takes action list|read|respond; a tools/call for a
//     tool tools/list does not offer is refused, as T3 refuses it;
//   - tools/list declares t3_thread_interrupt's `stop` and t3_thread_list's
//     `allProjects` in their input schemas, and a peer from before `stop`
//     (world noStop) drops it and interrupts the run alone; with stop, the
//     latest active run and every active delegated (subagent) thread below
//     the thread are interrupted, as T3's Stop does;
//   - a fork's per-thread facts (world threadFacts): orchestrator_capabilities
//     reports threadEnvironment and threadInstructions per provider, a launch
//     binds its `environment` and `instructions`, and the configuration read
//     returns them with effectiveRuntimeMode; upstream T3 (no threadFacts)
//     drops both fields and reads back neither;
//   - a T3 with crew lineage (world crewLineage) declares t3_thread_launch's
//     `parentThreadId`, refuses a parent it cannot read, and records the
//     launched thread as relationshipToParent "crew" under it, which
//     t3_thread_read reports; without it the argument is dropped;
//   - orchestrator_capabilities lists a short set of models per provider and
//     counts the rest in omittedModels (a provider's `omitted` models), and
//     its declared `search` argument (absent under world noSearch) instead
//     lists every model whose id or label contains the text, with no count.
//   - a T3 with approval responses (world approvalResponses) advertises
//     features.approvalResponses in orchestrator_capabilities, and its
//     pending-request list also names each pending approval in `approvals`
//     beside the question `requestIds` ({requestId, type: "approval", kind,
//     detail, reason, override, supportsFeedback}, as the T3 Code fork's
//     handlers.ts builds it: detail is the approval item's prompt, here the
//     runtime request's command, and detail and reason are omitted when
//     absent), its read reads one in the same shape, and its respond answers
//     one with decision allow|deny and optional feedback; without it the
//     pending-request tools see only user-input questions.
//   - a T3 with coordinator pins (world coordinatorRestartNote, the T3 Code
//     fork) advertises features.coordinatorRestartNote, its
//     t3_thread_configure takes coordinator true|false (true unpins any other
//     thread in that project), and t3_thread_read and t3_thread_list report
//     every thread's coordinator boolean; without it the argument is ignored.
//   - a T3 with the restart registry (world restartStatus, the T3 Code fork)
//     offers t3_restart_status, whose serverStartedAt is the time this
//     process started (world serverStartedAt answers another value), so a
//     restart behind the same origin reads a new one. World restartRegistry
//     also offers t3_restart_request {reason} and t3_restart_cancel, which
//     set and clear world restartRequest {reason, requestedAt} (a request
//     while one is pending replaces only its reason) and answer the status,
//     or world restartAnswer instead; the status's activeTurns counts threads
//     with an active run unless world activeTurns says otherwise, and
//     drained is pending with none. A process restart does not clear the
//     request, so a test that restarts the fake clears it itself.
//   - a T3 with pending-request push (world pendingPush, the T3 Code fork)
//     declares t3_thread_wait's settleOnPendingRequest and knownRequestIds,
//     and such a wait also ends on a question or approval outside the known
//     ids, carrying settledBy and pendingRequests (see waitRun); without it
//     both arguments are dropped.
//   - t3_thread_update renames a thread, archived or not, and answers with its
//     title. A T3 with crew card status (world statusLabels, the T3 Code fork)
//     declares statusLabel and also sets and clears a thread's label, stored and
//     read back as statusLabel, answering with the label left (world
//     statusLabelAnswers answers another one), and stamps statusLabelSince
//     when a new label lands; without it those actions are unknown.
//   - a T3 with Bridge objectives (world objectivesTool, the T3 Code fork)
//     offers t3_objectives_set, which replaces world objectives with
//     {markdown} (markdown null clears) within the fork's bounds and answers
//     {objectives} (world objectivesAnswer answers another value instead).
//   - a T3 with the Bridge's model routing table (world routingTool, the T3
//     Code fork) offers t3_routing_set, which does the same with world
//     modelRouting and answers {modelRouting} (world routingAnswer instead).
//   - t3_thread_configure with modelSelection records it as the thread's
//     binding (provider instance, model, and options) and answers
//     {sequence}, as T3's model change does; world moveBinds overrides what
//     it records.
//   - t3_thread_organize serves archive alone, the one action the helper
//     sends, and refuses any other.
//   - every prompt a launch or send makes is a user_message item carrying
//     its messageId and runId, and t3_thread_read view "messages" keeps only
//     message items at their timeline positions, as T3 does.
//   - a T3 with work causes (world causedBy, the T3 Code fork) declares
//     causedBy {threadId, runId?, messageId} on t3_thread_launch and
//     t3_thread_send and checks it as the fork's verifyCause does (the thread
//     exists, the message is a user_message of it, runId matches) with the
//     fork's invalid_request messages before anything is created or sent; it
//     stores the cause on a launched thread (world bindCause overrides what
//     it stores) and on the prompt's item, and t3_thread_read reports both.
//     Without it the argument is dropped.
//   - every run names the message that started it as userMessageId, and a
//     prompt item carries updatedAt (when it arrived); a world thread may
//     hold a "notification" item, which T3 accepts as a cause like a prompt
//     (a wake turn's starting message).
//   - a T3 with usage claims (world usageClaims, the T3 Code fork) offers
//     t3_usage_claim, checked as the fork's handler does and stored in world
//     usageClaims (true or a map) keyed session:<id>, directory:<path>, or
//     run:<thread>:<run> (world usageClaimFrom adds a session claim's from,
//     keyed session:<id>@<from-epoch-ms>; ifUnclaimed keeps a stored claim
//     and answers it with kept:true, unless world noIfUnclaimed drops the
//     field); world restartCause declares t3_restart_request's
//     causedBy, checked like a launch's and stored on world restartRequest;
//     world usageReasons ({rows}) offers the fork's read-only t3_usage_reasons.
//   - a T3 with on-demand usage reads (world usageRefresh, the T3 Code fork)
//     offers t3_usage_limits_refresh {maxAgeSeconds, instanceIds?}. World
//     usageRefresh.instances maps an instance id to the row it answers
//     ({state, checkedAt, attemptedAt, error, retryAt}, as the fork's
//     on-demand reader answers); an instance not named answers state
//     unavailable, and no instanceIds answers every named one. A row with a
//     cacheFile and usageLimits also saves that reading there (instanceId,
//     driver, enabled, auth kept), as T3 saves a fresh read; world
//     usageRefreshAnswer answers another value.
//   - a T3 with origin binding (world fromThread, the T3 Code fork from
//     step 4) declares fromThread {threadId, at?} on t3_thread_launch,
//     t3_thread_send, and t3_usage_claim, and refuses one naming a thread it
//     does not have with the fork's "fromThread: ..." invalid_request before
//     anything is created, sent, or claimed; it stores the reference sent on
//     a launched thread and on the prompt's item (fromThread), and
//     t3_thread_read reports both. A claim with fromThread binds by value:
//     the device is world origins[threadId] (default computer; null is a
//     thread whose work counts to no device, refused as the fork refuses
//     it), stored as {device, bound: {reason}} with reason world
//     originReasons[threadId] (default inherited), and answered with that
//     device and reason. Its claims also take threadId alone, the thread's
//     active run, refused when it has none. World restartFromThread declares
//     t3_restart_request's fromThread, checked the same way and stored on
//     world restartRequest. Without them the argument is dropped.
//   - a T3 with typed-in origins (world typedIn, the fork's review-board
//     notes) declares typedIn {userAgent} on t3_thread_send and
//     t3_usage_claim. It reads the device from the browser as the fork's
//     inferDeviceType does (a bot, crawler, curl or wget is no device, which
//     it refuses with a "typedIn: ..." invalid_request; iPad, tablet, iPhone,
//     Android mobile or mobile is the phone; anything else the computer),
//     refuses typedIn beside fromThread or causedBy the same way, stores the
//     value sent on the prompt's item (typedIn), and stores a claim as
//     {device, bound: {reason: "inherited"}, typedIn}, answered with that
//     device and reason. Without it the argument is dropped.
//   - a T3 with upkeep launches (world upkeep, the T3 Code fork's
//     upkeep launch) declares upkeep on t3_thread_launch, refuses it beside
//     fromThread or causedBy with an "upkeep: ..." invalid_request before
//     anything is created, and stores upkeep:true on the launched thread.
//     Without it the argument is dropped.
//   - a T3 with journal launches (world journal) declares journal on
//     t3_thread_launch, refuses it beside fromThread, causedBy or upkeep with
//     a "journal: ..." invalid_request before anything is created, and
//     stores journal:true on the launched thread. Without it the argument is
//     dropped.
//   - a T3 with incident launches (world incident, the fork's Incidents
//     band) declares incident on t3_thread_launch, refuses it beside
//     fromThread, causedBy or another label with an "incident: ..."
//     invalid_request before anything is created, and stores incident:true
//     on the launched thread; world incidentClaims declares t3_usage_claim's
//     process, and a claim with process "incident" is stored as {device:
//     "computer", bound: {reason: "incident"}} and answered with that device
//     and reason. Without them the argument is dropped.
//
// Usage: t3-fake-server.mjs --case-file <file> --port-file <file> [--parent-pid <pid>] [--port <n>]
// --port listens on that port instead of a free one, so a test can restart the
// server behind the same origin.
// <case-file> holds the path of the current case directory. Every request
// re-reads <case-dir>/world.json, writes it back after a mutation, and appends
// one JSON line to <case-dir>/requests.jsonl, so a test can switch cases and
// edit the world between calls. World keys (all optional):
//   tokens (accepted bearers; sign-in appends), environmentId, serverVersion,
//   tools (array of names; default all), revoked (every /mcp call is 401),
//   delayMethods ({<JSON-RPC method>: ms}: every /mcp call of that method
//   is logged with delaying:true on arrival and answers that much later),
//   sse (SSE replies), expiresIn (seconds), bindWorktree, bindInstance,
//   bindRuntimeMode, bindModel, bindOptions, bindEnvironment,
//   bindInstructions, bindEffectiveRuntimeMode, bindParent, bindRelationship
//   (override what a launch binds), threadFacts, crewLineage,
//   coordinatorRestartNote, restartStatus, serverStartedAt, pendingPush, noStop,
//   archiveKeepsRun (archive never ends the run), interruptStuck or
//   waitTimesOut (an interrupt never ends the run), queueAfterInterrupt
//   (text a queued run starts with once an interrupt lands), failTools
//   ({name: {code, message}}), dropTools ({name: count}: close the connection
//   without a reply or effect that many times), dropReplyTools ({name:
//   count}: apply the call, then close without a reply), emptyReplyTools
//   ({name: count}: answer 200 with an empty event stream and no effect, as a
//   server that shuts down cleanly before replying), rpcErrorTools ({name:
//   code}: apply the call once, then answer with a JSON-RPC error of that
//   code, as a server that failed after committing), committedErrorTools
//   ({name: code}: apply the call once, then answer with a tool error of that
//   code, as T3's catch-all orchestration_error after a commit; a null code
//   answers with text content only, as a tool handler that throws), waitCapMs (one
//   t3_thread_wait times out after at most this long), probePath (each log
//   line records whether it exists), providers (the orchestrator_capabilities
//   catalog; default FAKE_PROVIDERS), projects ([{id, title, workspaceRoot,
//   defaultModelSelection, deletedAt}]), threads ({id: detail plus items,
//   runs, and runtimeRequests [{id, kind: user_input|approval, status,
//   questions, and for an approval requestKind, command, reason, override}]}). An approval's activity item is an items entry {itemId,
//   type: "approval_request", status} the world keeps beside its request.
// DELETE /mcp ends a session and is logged with the session id it names.

import { createHash, randomBytes, randomUUID } from "node:crypto";
import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import http from "node:http";
import path from "node:path";

const args = {};
for (let i = 2; i < process.argv.length; i += 2) args[process.argv[i].slice(2)] = process.argv[i + 1];

const ALL_TOOLS = [
  "t3_thread_launch", "t3_thread_send", "t3_thread_read", "t3_thread_wait", "t3_thread_interrupt",
  "t3_thread_organize", "t3_thread_update", "t3_thread_list", "t3_thread_configure", "t3_project_list", "t3_project_create",
  "t3_pending_request", "orchestrator_capabilities", "t3_environment_read",
];
const offeredTools = (w) => w.tools ?? ALL_TOOLS.concat(w.objectivesTool ? ["t3_objectives_set"] : [], w.routingTool ? ["t3_routing_set"] : [],
  w.restartStatus || w.restartRegistry ? ["t3_restart_status"] : [], w.restartRegistry ? ["t3_restart_request", "t3_restart_cancel"] : [],
  w.usageClaims ? ["t3_usage_claim"] : [], w.usageReasons ? ["t3_usage_reasons"] : [],
  w.usageRefresh ? ["t3_usage_limits_refresh"] : []);
const STARTED_AT = new Date().toISOString();
const ACTIVE = new Set(["preparing", "queued", "starting", "running", "waiting"]);
const TERMINAL = new Set(["completed", "failed", "cancelled", "interrupted", "rolled_back"]);
const select = (id, values) => ({ id, label: id, type: "select", options: values.map((v) => ({ id: v, label: v })) });
// Input schemas for the tools whose optional fields the helper gates on.
const TOOL_SCHEMAS = {
  t3_thread_launch: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "projectId", "title", "modelSelection", "runtimeMode", "interactionMode", "workspaceStrategy",
      "environment", "instructions", "message", "clientRequestId", ...(w.crewLineage ? ["parentThreadId"] : []),
      ...(w.causedBy ? ["causedBy"] : []), ...(w.fromThread ? ["fromThread"] : []), ...(w.upkeep ? ["upkeep"] : []),
      ...(w.journal ? ["journal"] : []), ...(w.incident ? ["incident"] : [])].map((k) => [k, {}])),
  }),
  t3_thread_send: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "threadId", "message", "mode", "freshContext", "clientRequestId",
      ...(w.causedBy ? ["causedBy"] : []), ...(w.fromThread ? ["fromThread"] : []), ...(w.typedIn ? ["typedIn"] : [])].map((k) => [k, {}])),
  }),
  t3_restart_request: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "reason", ...(w.restartCause ? ["causedBy"] : []),
      ...(w.restartFromThread ? ["fromThread"] : [])].map((k) => [k, {}])),
  }),
  t3_thread_interrupt: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "threadId", "runId", "reason", ...(w.noStop ? [] : ["stop"]), "clientRequestId"].map((k) => [k, {}])),
  }),
  orchestrator_capabilities: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", ...(w.noSearch ? [] : ["search"])].map((k) => [k, {}])),
  }),
  t3_thread_wait: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "threadId", "runId", "timeoutMs", "untilDelegatedWorkSettled",
      ...(w.pendingPush ? ["settleOnPendingRequest", "knownRequestIds"] : [])].map((k) => [k, {}])),
  }),
  t3_thread_update: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "threadId", "action", "title", ...(w.statusLabels ? ["statusLabel"] : []),
      "clientRequestId"].map((k) => [k, {}])),
  }),
  t3_usage_claim: (w) => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "sessionId", ...(w.usageClaimFrom ? ["from"] : []), "directory", "threadId", "runId",
      "causedBy", ...(w.fromThread ? ["fromThread"] : []), "device", ...(w.incidentClaims ? ["process"] : []), ...(w.typedIn ? ["typedIn"] : []),
      ...(w.noIfUnclaimed ? [] : ["ifUnclaimed"])].map((k) => [k, {}])),
  }),
  t3_thread_list: () => ({
    type: "object",
    properties: Object.fromEntries(["environmentId", "projectId", "allProjects", "statuses", "titleContains", "settled", "snoozed", "includeSubagents", "cursor", "limit"].map((k) => [k, {}])),
  }),
};
const FAKE_PROVIDERS = [
  {
    providerInstanceId: "claudeAgent", driverKind: "claudeAgent", displayName: "Claude", constraints: [],
    models: ["claude-sonnet-5", "claude-sonnet-5-5", "claude-fable-5-1", "claude-haiku-5-5"].map((id) => ({
      id, label: id, options: [select("effort", ["low", "medium", "high", "xhigh", "max"]), { id: "fastMode", label: "Fast Mode", type: "boolean" }],
    })),
  },
  {
    providerInstanceId: "codex", driverKind: "codex", displayName: "Codex", constraints: [],
    models: ["gpt-5.6-sol", "gpt-6-luna"].map((id) => ({
      id, label: id, options: [select("reasoningEffort", ["low", "medium", "high", "xhigh"]), select("serviceTier", ["default", "priority"])],
    })),
  },
  // T3 replaced its Grok CLI driver with Grok Build: the retired grok
  // instance stays listed for its usage history but cannot run threads, and
  // Grok runs on the ACP registry's grok-build agent (xAI's Grok CLI), whose
  // catalog is the live one in docs/verification/runtime-backends.md.
  {
    providerInstanceId: "grok", driverKind: "grok", displayName: "Grok Build (legacy ACP)",
    constraints: ["This provider is retired; use Grok Build."],
    models: [{ id: "grok-4.7", options: [{ id: "reasoningEffort", values: ["xhigh", "high", "medium", "low"], default: "high" }] }],
  },
  {
    providerInstanceId: "acpRegistry_grok_build", driverKind: "acpRegistry", agentId: "grok-build", displayName: "Grok Build", constraints: [],
    models: ["grok-4.7", "grok-4.7-build-fast"].map((id) => ({
      id, options: [{ id: "reasoning_effort", values: ["xhigh", "high", "medium", "low"], default: "high" }],
    })),
  },
];
// The catalog as served: with threadFacts every provider that does not say
// otherwise advertises both per-thread capabilities. A search lists every
// matching model, the omitted ones included; otherwise omitted models are
// only counted.
const servedProviders = (w, search) =>
  (w.providers ?? FAKE_PROVIDERS).map(({ omitted = [], ...p }) => {
    const all = [...(p.models ?? []), ...omitted];
    const needle = typeof search === "string" && !w.noSearch ? search.toLowerCase() : null;
    const served = needle !== null
      ? { ...p, models: all.filter((m) => `${m.id} ${m.label ?? ""}`.toLowerCase().includes(needle)) }
      : { ...p, ...(omitted.length ? { omittedModels: omitted.length } : {}) };
    return w.threadFacts ? { threadEnvironment: true, threadInstructions: true, ...served } : served;
  });

const caseDir = () => readFileSync(args["case-file"], "utf8").trim();
const worldFile = () => path.join(caseDir(), "world.json");
const loadWorld = () => {
  try {
    return JSON.parse(readFileSync(worldFile(), "utf8"));
  } catch {
    return {};
  }
};
const saveWorld = (w) => writeFileSync(worldFile(), JSON.stringify(w));
const log = (w, entry) => {
  if (w.probePath) entry.probe = existsSync(w.probePath);
  appendFileSync(path.join(caseDir(), "requests.jsonl"), `${JSON.stringify(entry)}\n`);
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const clients = new Map();
const codes = new Map();

function body(req) {
  return new Promise((resolve) => {
    let data = "";
    req.on("data", (c) => (data += c));
    req.on("end", () => resolve(data));
  });
}

function json(res, status, obj, headers = {}) {
  res.writeHead(status, { "content-type": "application/json", ...headers });
  res.end(JSON.stringify(obj));
}

const err = (code, message) => ({ isError: true, structuredContent: { error: { code, message } }, content: [{ type: "text", text: message }] });
const ok = (data) => ({ structuredContent: data, content: [{ type: "text", text: JSON.stringify(data) }] });
const now = () => new Date().toISOString();

const pendingRequests = (t) => (t.runtimeRequests ?? []).filter((r) => r.status === "pending");
// A pending approval as the approval-responses pending-request tools show it.
const approvalEntry = (r) => ({
  requestId: r.id, type: "approval", kind: r.requestKind ?? "command",
  ...(r.command == null ? {} : { detail: r.command }), ...(r.reason == null ? {} : { reason: r.reason }),
  override: r.override ?? null, supportsFeedback: true,
});
// What the pending-request list returns, and a push-settled wait carries.
const pendingList = (w, t) => {
  const requestIds = pendingRequests(t).filter((r) => r.kind === "user_input").map((r) => r.id);
  if (!w.approvalResponses) return { requestIds };
  return { requestIds, approvals: pendingRequests(t).filter((r) => r.kind === "approval").map(approvalEntry) };
};

function detail(t) {
  const { items, runs, runtimeRequests, modelSelection, environment, instructions, ...rest } = t;
  if (runtimeRequests) rest.pendingRequestCount = pendingRequests(t).length;
  return rest;
}

// Runs newest first; a run without an ordinal ranks by its array position.
const byOrdinal = (t) => (t.runs ?? []).map((r, i, all) => ({ r, o: r.ordinal ?? all.length - i })).sort((a, b) => b.o - a.o).map((x) => x.r);
const latestRun = (t) => byOrdinal(t)[0];
const latestActiveRun = (t) => byOrdinal(t).find((r) => ACTIVE.has(r.status));

function refreshThread(t) {
  const active = latestActiveRun(t);
  t.activeRunId = active?.runId ?? null;
  t.status = active?.status ?? latestRun(t)?.status ?? "idle";
}

// A prompt's timeline item: its message and run ids, and its cause or origin
// reference when it has one.
const promptItem = (text, runId, messageId, causedBy, fromThread, typedIn) =>
  ({ type: "user_message", status: "completed", text, runId, messageId, updatedAt: now(), ...(causedBy ? { causedBy } : {}), ...(fromThread ? { fromThread } : {}), ...(typedIn ? { typedIn } : {}) });

function startRun(t, text, messageId = `msg:${randomUUID()}`, causedBy = undefined, fromThread = undefined, typedIn = undefined) {
  const runId = `run:${randomUUID()}`;
  t.runs = t.runs ?? [];
  const ordinal = Math.max(0, ...byOrdinal(t).map((r, i, all) => r.ordinal ?? all.length - i)) + 1;
  t.runs.unshift({ runId, userMessageId: messageId, ordinal, status: "running", requestedAt: now(), startedAt: now(), completedAt: null });
  t.activeRunId = runId;
  t.status = "running";
  t.latestRunId = runId;
  t.items = t.items ?? [];
  t.items.push(promptItem(text, runId, messageId, causedBy, fromThread, typedIn));
  return runId;
}

// The fork's typedIn: the device <v>'s browser is on, as its inferDeviceType
// reads a user agent, or its refusal ({problem}) when that is no device.
function typedInDevice(v) {
  const ua = String(v?.userAgent ?? "").toLowerCase();
  if (!ua || /bot|crawler|spider|slurp|curl|wget/.test(ua)) return { problem: err("invalid_request", "typedIn: that browser is on no device T3 counts; nothing was taken.") };
  return { device: /ipad|tablet|iphone|android.+mobile|mobile/.test(ua) ? "phone" : "computer" };
}

// The fork's bindUsageOrigin for a caller outside threads: null when <f>
// names a thread T3 has, else its refusal.
function fromThreadProblem(threads, f) {
  const t = threads[f.threadId];
  if (!t || t.deleted) return err("invalid_request", `fromThread: thread ${f.threadId} was not found.`);
  return null;
}

// The fork's verifyCause: null when <c> names a prompt, else its refusal.
function causeProblem(threads, c) {
  const t = threads[c.threadId];
  if (!t || t.deleted) return err("invalid_request", `causedBy: thread ${c.threadId} was not found.`);
  const m = (t.items ?? []).find((it) => (it.type === "user_message" || it.type === "notification") && it.messageId === c.messageId);
  if (!m) return err("invalid_request", `causedBy: message ${c.messageId} is not a prompt in thread ${c.threadId}.`);
  if (c.runId !== undefined && m.runId !== c.runId) return err("invalid_request", `causedBy: message ${c.messageId} is not part of run ${c.runId}.`);
  return null;
}

function endRun(t, run, status) {
  run.status = status;
  run.completedAt = now();
  delete run.stopRequested;
  if ((t.runs ?? []).length > 0) refreshThread(t);
}

// The asynchronous provider effects of an earlier interrupt or archive land
// before the next call (or wait poll), unless the world holds them back.
function settle(w) {
  let changed = false;
  for (const t of Object.values(w.threads ?? {})) {
    for (const run of t.runs ?? []) {
      if (!run.stopRequested || !ACTIVE.has(run.status)) continue;
      if (run.stopRequested === "interrupt" && (w.interruptStuck || w.waitTimesOut)) continue;
      if (run.stopRequested === "archive" && w.archiveKeepsRun) continue;
      endRun(t, run, "interrupted");
      changed = true;
      if (run.queueAfterInterrupt) startRun(t, run.queueAfterInterrupt);
    }
  }
  return changed;
}

const notFound = (id) => err("thread_not_found", `Thread ${id} is no longer available.`);

function listItem(x) {
  return {
    threadId: x.threadId, title: x.title, status: x.status, latestRunId: x.latestRunId ?? null,
    parentThreadId: x.parentThreadId ?? null, relationshipToParent: x.relationshipToParent ?? null,
  };
}

// Every delegated (subagent) thread below <id>, at any depth.
function descendants(threads, id) {
  const out = [];
  const queue = [id];
  while (queue.length) {
    const parent = queue.shift();
    for (const x of Object.values(threads)) {
      if (x.parentThreadId === parent && x.relationshipToParent === "subagent") {
        out.push(x);
        queue.push(x.threadId);
      }
    }
  }
  return out;
}

// The fork's t3_restart_status answer. activeTurns counts the threads with an
// active run, or world activeTurns when a test sets it.
function restartStatus(w, threads) {
  const request = w.restartRequest ?? null;
  const activeTurns = w.activeTurns ?? Object.values(threads).filter((x) => ACTIVE.has(x.status)).length;
  return {
    pending: request !== null, reason: request?.reason ?? null, requestedAt: request?.requestedAt ?? null,
    activeTurns, drained: request !== null && activeTurns === 0,
    serverStartedAt: w.serverStartedAt ?? STARTED_AT,
  };
}

// Returns [result, changed].
async function callTool(w, name, a) {
  const fail = (w.failTools ?? {})[name];
  if (fail) return [err(fail.code, fail.message), false];
  const threads = (w.threads = w.threads ?? {});
  const projects = (w.projects = w.projects ?? []);
  const t = a.threadId !== undefined ? threads[a.threadId] : undefined;
  switch (name) {
    case "t3_objectives_set":
    case "t3_routing_set": {
      // The fork's bounds: markdown null, or trimmed non-empty text of at
      // most 8192 characters, and nothing else.
      const md = a.markdown;
      if (md !== null && (typeof md !== "string" || !md || md !== md.trim() || md.length > 8192)) return [err("invalid_params", "markdown out of bounds"), false];
      if (Object.keys(a).some((k) => k !== "markdown")) return [err("invalid_params", "unknown argument"), false];
      const [field, answer] = name === "t3_routing_set" ? ["modelRouting", "routingAnswer"] : ["objectives", "objectivesAnswer"];
      w[field] = md === null ? null : { markdown: md };
      return [ok({ [field]: w[answer] ?? w[field] }), true];
    }
    case "t3_environment_read":
      return [ok({ environmentId: w.environmentId ?? "env-fake-1", serverVersion: w.serverVersion ?? "0.0.46-nightly.fake" }), false];
    case "t3_restart_request": {
      const reason = typeof a.reason === "string" ? a.reason.trim() : "";
      if (!reason || reason.length > 500) return [err("invalid_params", "reason must be 1 to 500 characters"), false];
      const cause = w.restartCause ? a.causedBy : undefined;
      if (cause !== undefined) {
        const problem = causeProblem(threads, cause);
        if (problem) return [problem, false];
      }
      const from = w.restartFromThread ? a.fromThread : undefined;
      if (from !== undefined) {
        const problem = fromThreadProblem(threads, from);
        if (problem) return [problem, false];
      }
      w.restartRequest = w.restartRequest ? { ...w.restartRequest, reason } : { reason, requestedAt: new Date().toISOString() };
      if (cause !== undefined) w.restartRequest.causedBy = cause;
      if (from !== undefined) w.restartRequest.fromThread = from;
      return [ok(w.restartAnswer ?? restartStatus(w, threads)), true];
    }
    case "t3_usage_claim": {
      // The fork's handler: exactly one target, threadId only with runId, an
      // absolute directory, and exactly one of causedBy (null removes) or
      // device; claiming again replaces. Claims live in world usageClaims,
      // keyed by target, and world usageClaimAnswer answers another value.
      // With world usageClaimFrom, a session claim may take from (an ISO
      // time), kept one per session and start under session:<id>@<from-ms>;
      // without it, from is dropped like any argument the schema lacks.
      const from = w.usageClaimFrom ? a.from : undefined;
      if (from !== undefined && Number.isNaN(Date.parse(from))) return [err("invalid_request", "from must be an ISO 8601 time."), false];
      if (from !== undefined && a.sessionId === undefined) return [err("invalid_request", "from goes only with sessionId."), false];
      // With world fromThread, a thread alone names its active run.
      const fromThread = w.fromThread ? a.fromThread : undefined;
      let runId = a.runId;
      if (w.fromThread && a.threadId !== undefined && runId === undefined && a.sessionId === undefined && a.directory === undefined) {
        if (!t) return [err("invalid_request", `thread ${a.threadId} was not found.`), false];
        if (!t.activeRunId) return [err("invalid_request", `thread ${a.threadId} has no turn running now.`), false];
        runId = t.activeRunId;
      }
      const targets = [a.sessionId, a.directory, runId].filter((v) => v !== undefined);
      if (targets.length !== 1) return [err("invalid_request", "Give exactly one of sessionId, directory or runId."), false];
      if ((runId !== undefined) !== (a.threadId !== undefined)) return [err("invalid_request", "threadId goes with runId, and only with runId."), false];
      if (a.directory !== undefined && !a.directory.startsWith("/")) return [err("invalid_request", "directory must be an absolute path."), false];
      // With world incidentClaims, process declares incident response.
      const declared = w.incidentClaims ? a.process : undefined;
      const typedIn = w.typedIn ? a.typedIn : undefined;
      if ([a.causedBy, fromThread, a.device, declared, typedIn].filter((v) => v !== undefined).length !== 1 || (a.causedBy === null && a.device)) {
        return [err("invalid_request", w.incidentClaims ? "Give exactly one of causedBy, fromThread, device or process." : w.fromThread ? "Give exactly one of causedBy, fromThread or device." : "Give exactly one of causedBy or device."), false];
      }
      if (a.device !== undefined && !["phone", "computer"].includes(a.device)) return [err("invalid_params", "device"), false];
      if (declared !== undefined && declared !== "incident") return [err("invalid_params", "process"), false];
      if (runId !== undefined && !(t?.runs ?? []).some((r) => r.runId === runId)) return [err("invalid_request", `run ${runId} is not a run of thread ${a.threadId}.`), false];
      if (a.causedBy) {
        const problem = causeProblem(threads, a.causedBy);
        if (problem) return [problem, false];
      }
      let bound = declared !== undefined ? { device: "computer", bound: { reason: "incident" } } : undefined;
      if (fromThread !== undefined) {
        const problem = fromThreadProblem(threads, fromThread);
        if (problem) return [problem, false];
        const device = Object.hasOwn(w.origins ?? {}, fromThread.threadId) ? w.origins[fromThread.threadId] : "computer";
        if (device === null) return [err("invalid_request", `fromThread: thread ${fromThread.threadId}'s work counts to no device then; nothing was claimed.`), false];
        bound = { device, bound: { reason: (w.originReasons ?? {})[fromThread.threadId] ?? "inherited" }, fromThread };
      }
      if (typedIn !== undefined) {
        const read = typedInDevice(typedIn);
        if (read.problem) return [read.problem, false];
        bound = { device: read.device, bound: { reason: "inherited" }, typedIn };
      }
      const ifUnclaimed = !w.noIfUnclaimed && a.ifUnclaimed === true;
      if (ifUnclaimed && a.causedBy === null) return [err("invalid_request", "ifUnclaimed goes only with a claim, not a removal."), false];
      const key = a.sessionId !== undefined ? `session:${a.sessionId}${from === undefined ? "" : `@${Date.parse(from)}`}` : a.directory !== undefined ? `directory:${a.directory}` : `run:${a.threadId}:${runId}`;
      w.usageClaims = typeof w.usageClaims === "object" && w.usageClaims !== null ? w.usageClaims : {};
      const kept = ifUnclaimed && w.usageClaims[key] !== undefined;
      if (kept) { /* the earlier claim stands */ } else if (a.causedBy === null) delete w.usageClaims[key];
      else w.usageClaims[key] = a.device !== undefined ? { device: a.device } : bound ?? { causedBy: a.causedBy };
      const target = a.sessionId !== undefined ? { sessionId: a.sessionId, ...(from === undefined ? {} : { from: new Date(from).toISOString() }) } : a.directory !== undefined ? { directory: a.directory } : { threadId: a.threadId, runId };
      const stored = w.usageClaims[key];
      return [ok(w.usageClaimAnswer ?? { ...target, causedBy: stored?.causedBy ?? null, device: stored?.device ?? null, ...(stored?.bound ? { reason: stored.bound.reason } : {}), ...(kept ? { kept: true } : {}) }), !kept];
    }
    case "t3_usage_limits_refresh": {
      const rows = w.usageRefresh.instances ?? {};
      const ids = Array.isArray(a.instanceIds) ? a.instanceIds : Object.keys(rows);
      const answered = ids.map((id) => {
        if (!Object.hasOwn(rows, id)) return { instanceId: id, state: "unavailable", checkedAt: null, attemptedAt: null, error: "no such enabled instance" };
        const { cacheFile, usageLimits, ...row } = rows[id];
        if (cacheFile && usageLimits) {
          const saved = existsSync(cacheFile) ? JSON.parse(readFileSync(cacheFile, "utf8")) : { instanceId: id, enabled: true };
          writeFileSync(cacheFile, JSON.stringify({ ...saved, usageLimits }));
        }
        return { instanceId: id, state: "fresh", checkedAt: null, attemptedAt: null, ...row };
      });
      return [ok(w.usageRefreshAnswer ?? { instances: answered }), false];
    }
    case "t3_usage_reasons": {
      // The fork's read-only watchdog over world usageReasons.rows: the day
      // window ends untilDay (default today, UTC here) and the totals are
      // summed as the fork's handler sums them; world usageReasonsAnswer
      // answers another figure.
      const days = a.days ?? 7;
      const until = a.untilDay ?? new Date().toISOString().slice(0, 10);
      const since = new Date(Date.parse(`${until}T00:00:00Z`) - (days - 1) * 86400000).toISOString().slice(0, 10);
      const rows = w.usageReasons.rows ?? [];
      return [ok(w.usageReasonsAnswer ?? {
        sinceDay: since, untilDay: until, timeZone: a.timeZone ?? "Australia/Melbourne",
        tokens: rows.reduce((n, r) => n + r.tokens, 0), byDefaultTokens: rows.reduce((n, r) => n + (r.byDefault ? r.tokens : 0), 0), rows,
      }), false];
    }
    case "t3_restart_cancel":
      w.restartRequest = null;
      return [ok(w.restartAnswer ?? restartStatus(w, threads)), true];
    case "t3_restart_status":
      return [ok(restartStatus(w, threads)), false];
    case "orchestrator_capabilities":
      return [ok({
        parentThreadId: null, runtimeMode: "full-access", interactionMode: "default", providers: servedProviders(w, a.search),
        features: {
          appOwnedSubagents: true,
          ...(w.approvalResponses ? { approvalResponses: true } : {}),
          ...(w.coordinatorRestartNote ? { coordinatorRestartNote: true } : {}),
        },
      }), false];
    case "t3_project_list":
      return [ok({ projects, nextCursor: null }), false];
    case "t3_project_create": {
      if (projects.some((p) => !p.deletedAt && p.workspaceRoot === a.workspaceRoot)) return [err("invalid_request", "workspace already registered"), false];
      const p = { id: `mcp:proj-${randomUUID()}`, title: a.title, workspaceRoot: a.workspaceRoot, defaultModelSelection: null, deletedAt: null };
      projects.push(p);
      return [ok(p), true];
    }
    case "t3_thread_launch": {
      const parent = w.crewLineage ? a.parentThreadId : undefined;
      if (parent !== undefined && !threads[parent]) return [notFound(parent), false];
      const cause = w.causedBy ? a.causedBy : undefined;
      if (cause !== undefined) {
        const problem = causeProblem(threads, cause);
        if (problem) return [problem, false];
      }
      const fromThread = w.fromThread ? a.fromThread : undefined;
      if (fromThread !== undefined) {
        const problem = fromThreadProblem(threads, fromThread);
        if (problem) return [problem, false];
      }
      const upkeep = w.upkeep ? a.upkeep === true : false;
      if (upkeep && (fromThread !== undefined || cause !== undefined)) {
        return [err("invalid_request", "upkeep: a launch counted as upkeep names no origin; omit fromThread and causedBy."), false];
      }
      const journal = w.journal ? a.journal === true : false;
      if (journal && (fromThread !== undefined || cause !== undefined || upkeep)) {
        return [err("invalid_request", "journal: a launch counted as journal names no origin and is not upkeep; omit fromThread, causedBy and upkeep."), false];
      }
      const incident = w.incident ? a.incident === true : false;
      if (incident && (fromThread !== undefined || cause !== undefined || upkeep || journal)) {
        return [err("invalid_request", "incident: a launch counted as incident work names no origin and carries no other label; omit fromThread, causedBy, upkeep and journal."), false];
      }
      const ws = a.workspaceStrategy ?? {};
      const id = `mcp:${randomUUID()}`;
      const sel = a.modelSelection ?? {};
      const modelSelection = {
        instanceId: w.bindInstance ?? sel.instanceId,
        model: w.bindModel ?? sel.model,
        ...(w.bindOptions !== undefined ? { options: w.bindOptions } : sel.options !== undefined ? { options: sel.options } : {}),
      };
      const n = {
        threadId: id, projectId: a.projectId, title: a.title, status: "idle", latestRunId: null, activeRunId: null,
        providerInstanceId: modelSelection.instanceId, model: modelSelection.model, modelSelection,
        runtimeMode: w.bindRuntimeMode ?? a.runtimeMode, interactionMode: a.interactionMode,
        branch: ws.branch ?? null, worktreePath: w.bindWorktree ?? (ws.type === "existing_worktree" ? ws.worktreePath : null),
        parentThreadId: null, relationshipToParent: null, pendingRequestCount: 0, archived: false, items: [], runs: [],
      };
      if (parent !== undefined) {
        n.parentThreadId = w.bindParent ?? parent;
        n.relationshipToParent = w.bindRelationship ?? "crew";
      }
      if (w.threadFacts) {
        if (a.environment !== undefined || w.bindEnvironment !== undefined) n.environment = w.bindEnvironment ?? a.environment;
        if (a.instructions !== undefined || w.bindInstructions !== undefined) n.instructions = w.bindInstructions ?? a.instructions;
      }
      if (cause !== undefined || w.bindCause !== undefined) n.causedBy = w.bindCause ?? cause;
      if (fromThread !== undefined) n.fromThread = fromThread;
      if (upkeep) n.upkeep = true;
      if (journal) n.journal = true;
      if (incident) n.incident = true;
      threads[id] = n;
      if (a.message) startRun(n, a.message, undefined, cause, fromThread);
      return [ok({ threadId: id, projectId: n.projectId, runId: n.activeRunId, status: n.status }), true];
    }
    case "t3_thread_send": {
      if (!t) return [notFound(a.threadId), false];
      if (t.archived) return [err("thread_not_sendable", `Thread ${a.threadId} is archived and cannot receive messages.`), false];
      w.requestIds = w.requestIds ?? {};
      const key = `${a.threadId}|${a.clientRequestId}`;
      if (a.clientRequestId && w.requestIds[key]) return [ok(w.requestIds[key]), false];
      if (a.mode === "restart" && !t.activeRunId) {
        return [err("thread_not_sendable", `Thread ${a.threadId} has no running turn that can be restarted. Send with mode: "auto" or "queue" to start a new turn there.`), false];
      }
      const cause = w.causedBy ? a.causedBy : undefined;
      if (cause !== undefined) {
        const problem = causeProblem(threads, cause);
        if (problem) return [problem, false];
      }
      const fromThread = w.fromThread ? a.fromThread : undefined;
      if (fromThread !== undefined) {
        const problem = fromThreadProblem(threads, fromThread);
        if (problem) return [problem, false];
      }
      const typedIn = w.typedIn ? a.typedIn : undefined;
      if (typedIn !== undefined) {
        if (fromThread !== undefined || cause !== undefined) return [err("invalid_request", "typedIn: a note typed outside T3 names no other origin; omit fromThread and causedBy."), false];
        const read = typedInDevice(typedIn);
        if (read.problem) return [read.problem, false];
      }
      const messageId = `msg:${randomUUID()}`;
      let delivery = "steered";
      if (a.mode === "restart") {
        endRun(t, byOrdinal(t).find((r) => r.runId === t.activeRunId), "interrupted");
        startRun(t, a.message, messageId, cause, fromThread, typedIn);
        delivery = "restarted";
      } else if (t.activeRunId) t.items.push(promptItem(a.message, t.activeRunId, messageId, cause, fromThread, typedIn));
      else {
        startRun(t, a.message, messageId, cause, fromThread, typedIn);
        delivery = "started";
      }
      const out = { threadId: t.threadId, messageId, runId: t.activeRunId, status: "running", delivery };
      if (a.clientRequestId) w.requestIds[key] = out;
      return [ok(out), true];
    }
    case "t3_thread_read": {
      if (!t) return [notFound(a.threadId), false];
      if ((a.limit ?? 0) > 100) return [err("invalid_request", "limit must be <= 100"), false];
      // T3 pages forward from afterPosition (exclusive), oldest first.
      const shown = (it) => a.view !== "messages" || ["user_message", "assistant_message", "proposed_plan"].includes(it.type);
      const matching = (t.items ?? []).map((it, position) => ({ ...it, position })).filter((it) => it.position > (a.afterPosition ?? -1) && shown(it));
      const items = matching.slice(0, a.limit ?? 50);
      const thread = {
        ...detail(t), itemCount: (t.items ?? []).length, ...(w.coordinatorRestartNote ? { coordinator: t.coordinator === true } : {}),
      };
      return [ok({ thread, recentRuns: byOrdinal(t).slice(0, a.runLimit ?? 5), items, nextPosition: items.at(-1)?.position ?? null, hasMore: matching.length > items.length }), false];
    }
    case "t3_thread_list": {
      if ((a.limit ?? 0) > 100) return [err("invalid_request", "limit must be <= 100"), false];
      const wanted = a.statuses ? new Set(a.statuses) : null;
      const list = Object.values(threads)
        .filter((x) => (a.allProjects === true || x.projectId === a.projectId) && (!wanted || wanted.has(x.status)))
        .filter((x) => a.includeSubagents !== false || x.relationshipToParent !== "subagent");
      const cursor = a.cursor ?? 0;
      const page = list.slice(cursor, cursor + (a.limit ?? 50));
      const nextCursor = cursor + page.length < list.length ? cursor + page.length : null;
      return [ok({ projectId: a.projectId, currentThreadId: null, threads: page.map((x) => ({ ...listItem(x), ...(w.coordinatorRestartNote ? { coordinator: x.coordinator === true } : {}) })), nextCursor, total: list.length }), false];
    }
    case "t3_thread_configure": {
      if (w.coordinatorRestartNote && typeof a.coordinator === "boolean") {
        if (!t) return [notFound(a.threadId), false];
        if (a.coordinator) for (const x of Object.values(threads)) if (x.projectId === t.projectId) x.coordinator = false;
        t.coordinator = a.coordinator;
        return [ok({ threadId: t.threadId, coordinator: t.coordinator }), true];
      }
      if (!t) return [notFound(a.threadId), false];
      if (a.modelSelection !== undefined) {
        // T3's model change: the thread's next turn runs on this selection.
        // World moveBinds overrides what it records.
        const sel = { ...a.modelSelection, ...(w.moveBinds ?? {}) };
        t.modelSelection = sel;
        t.providerInstanceId = sel.instanceId;
        t.model = sel.model;
        return [ok({ sequence: 1 }), true];
      }
      const modelSelection = t.modelSelection ?? { instanceId: t.providerInstanceId, model: t.model };
      const facts = w.threadFacts
        ? { environment: t.environment ?? {}, instructions: t.instructions ?? null, effectiveRuntimeMode: w.bindEffectiveRuntimeMode ?? t.runtimeMode }
        : {};
      return [ok({ threadId: t.threadId, modelSelection, runtimeMode: t.runtimeMode, interactionMode: t.interactionMode ?? "default", ...facts }), false];
    }
    case "t3_thread_wait":
      return [await waitRun(a), false];
    case "t3_thread_interrupt": {
      if (!t) return [notFound(a.threadId), false];
      if (a.stop === true && !w.noStop) {
        // T3's Stop: the running turn, whichever run it is, and every active
        // delegated thread below this one.
        let changed = false;
        for (const child of descendants(threads, t.threadId)) {
          const childRun = latestActiveRun(child);
          if (childRun) {
            childRun.stopRequested = "interrupt";
            changed = true;
          }
        }
        const run = latestActiveRun(t);
        if (!run) return [ok({ threadId: t.threadId, runId: null, status: "no_active_run" }), changed];
        run.stopRequested = "interrupt";
        return [ok({ threadId: t.threadId, runId: run.runId, status: "interrupt_requested" }), true];
      }
      const explicit = a.runId === undefined ? undefined : (t.runs ?? []).find((r) => r.runId === a.runId);
      if (a.runId !== undefined && !explicit) return [err("run_not_found", `Run ${a.runId} is not in thread ${a.threadId}.`), false];
      if (explicit && TERMINAL.has(explicit.status)) return [ok({ threadId: t.threadId, runId: explicit.runId, status: explicit.status }), false];
      const run = latestActiveRun(t);
      if (!run) {
        if (a.runId === undefined) return [ok({ threadId: t.threadId, runId: null, status: "no_active_run" }), false];
        return [err("thread_not_interruptible", `Run ${a.runId} is not interruptible.`), false];
      }
      if (a.runId !== undefined && run.runId !== a.runId) return [err("thread_not_interruptible", `Run ${a.runId} is not interruptible.`), false];
      run.stopRequested = "interrupt";
      if (w.queueAfterInterrupt) run.queueAfterInterrupt = w.queueAfterInterrupt;
      return [ok({ threadId: t.threadId, runId: run.runId, status: "interrupt_requested" }), true];
    }
    case "t3_thread_organize": {
      if (!t) return [notFound(a.threadId), false];
      if (a.action !== "archive") return [err("invalid_action", `unknown action ${a.action}`), false];
      t.archived = true;
      const run = latestActiveRun(t);
      if (run) run.stopRequested = "archive";
      else if (t.activeRunId && !w.archiveKeepsRun) {
        // A hand-written thread whose run list does not name its active run.
        t.activeRunId = null;
        t.status = "interrupted";
      }
      return [ok({ threadId: t.threadId, action: a.action }), true];
    }
    case "t3_thread_update": {
      if (!t) return [notFound(a.threadId), false];
      if (w.statusLabels && (a.action === "set_status_label" || a.action === "clear_status_label")) {
        if (a.action === "set_status_label") {
          // As the fork's orchestrator: only a new label restarts its clock.
          if (a.statusLabel !== t.statusLabel || !t.statusLabelSince) t.statusLabelSince = now();
          t.statusLabel = a.statusLabel;
        } else {
          delete t.statusLabel;
          delete t.statusLabelSince;
        }
        const label = w.statusLabelAnswers ?? t.statusLabel;
        return [ok({ threadId: t.threadId, action: a.action, title: t.title, ...(label === undefined ? {} : { statusLabel: label }) }), true];
      }
      if (a.action !== "rename") return [err("invalid_action", `unknown action ${a.action}`), false];
      t.title = a.title;
      return [ok({ threadId: t.threadId, action: "rename", title: t.title }), true];
    }
    case "t3_pending_request": {
      if (!["list", "read", "respond"].includes(a.action)) return [err("invalid_action", `unknown action ${a.action}`), false];
      if (!t) return [notFound(a.threadId), false];
      if (a.action === "list") return [ok(pendingList(w, t)), false];
      const appr = w.approvalResponses && pendingRequests(t).find((r) => r.id === a.requestId && r.kind === "approval");
      if (appr) {
        if (a.action === "read") return [ok(approvalEntry(appr)), false];
        if (!["allow", "deny"].includes(a.decision)) return [err("invalid_request", "decision must be allow or deny"), false];
        appr.status = "resolved";
        appr.decision = a.decision;
        if (a.feedback !== undefined) appr.feedback = a.feedback;
        for (const it of t.items ?? []) if (it.type === "approval_request" && it.itemId === `turn-item:runtime-request:${appr.id}`) it.status = a.decision === "allow" ? "completed" : "cancelled";
        return [ok({ sequence: 1 }), true];
      }
      const q = pendingRequests(t).find((r) => r.id === a.requestId && r.kind === "user_input");
      if (!q) return [err("request_not_found", `Request ${a.requestId} is not a pending question in thread ${a.threadId}.`), false];
      if (a.action === "read") return [ok({ requestId: q.id, questions: q.questions ?? [] }), false];
      q.status = "resolved";
      q.answers = a.answers;
      return [ok({ sequence: 1 }), true];
    }
    default:
      return [err("unknown_tool", `no tool ${name}`), false];
  }
}

// t3_thread_wait: T3 selects the exact runId, else the latest run by ordinal,
// and resolves when that run is terminal or the timeout passes. With the
// T3 Code fork's push (world pendingPush) and settleOnPendingRequest, it also
// resolves the moment a question or approval is pending outside
// knownRequestIds (default: those pending at the start), with settledBy and
// pendingRequests in the list's shape; a terminal run wins over a pending
// request. Without pendingPush the flag is dropped, as T3 drops an argument
// its schema lacks.
async function waitRun(a) {
  const deadline = Date.now() + Math.max(1, Math.min(a.timeoutMs ?? 600_000, loadWorld().waitCapMs ?? Infinity));
  let known;
  for (;;) {
    const w = loadWorld();
    if (settle(w)) saveWorld(w);
    const t = (w.threads ?? {})[a.threadId];
    if (!t) return notFound(a.threadId);
    const push = w.pendingPush && a.settleOnPendingRequest === true;
    const answerable = pendingRequests(t).filter((r) => r.kind === "user_input" || r.kind === "approval");
    if (push && known === undefined) known = new Set(a.knownRequestIds ?? answerable.map((r) => r.id));
    const by = (settledBy) => (push ? { settledBy } : {});
    const run = a.runId === undefined ? latestRun(t) : (t.runs ?? []).find((r) => r.runId === a.runId);
    if (a.runId !== undefined && !run) return err("run_not_found", `Run ${a.runId} is not in thread ${a.threadId}.`);
    if (!run) return ok({ threadId: t.threadId, runId: null, status: "idle", timedOut: false, ...by("run_ended") });
    if (!ACTIVE.has(run.status)) return ok({ threadId: t.threadId, runId: run.runId, status: run.status, timedOut: false, ...by("run_ended") });
    if (push && answerable.some((r) => !known.has(r.id))) {
      return ok({ threadId: t.threadId, runId: run.runId, status: run.status, timedOut: false, settledBy: "pending_request", pendingRequests: pendingList(w, t) });
    }
    if (Date.now() >= deadline) return ok({ threadId: t.threadId, runId: run.runId, status: run.status, timedOut: true, ...by("timeout") });
    await sleep(25);
  }
}

async function mcp(req, res) {
  const w = loadWorld();
  const auth = (req.headers.authorization ?? "").replace(/^Bearer /, "");
  const msg = JSON.parse(await body(req));
  const entry = { path: "/mcp", method: msg.method, tool: msg.params?.name, arguments: msg.params?.arguments, auth, protocol: req.headers["mcp-protocol-version"] };
  if (w.revoked || !(w.tokens ?? []).includes(auth)) {
    log(w, { ...entry, status: 401 });
    return json(res, 401, { error: "invalid_token" });
  }
  if ((w.delayMethods ?? {})[msg.method] > 0) {
    log(w, { ...entry, delaying: true });
    await sleep(w.delayMethods[msg.method]);
  }
  if (msg.method === "tools/call" && (w.dropTools ?? {})[msg.params.name] > 0) {
    w.dropTools[msg.params.name]--;
    saveWorld(w);
    log(w, { ...entry, dropped: true });
    return req.socket.destroy();
  }
  if (msg.method === "tools/call" && (w.emptyReplyTools ?? {})[msg.params.name] > 0) {
    w.emptyReplyTools[msg.params.name]--;
    saveWorld(w);
    log(w, { ...entry, emptyReply: true });
    res.writeHead(200, { "content-type": "text/event-stream", "mcp-session-id": "sess-fake" });
    return res.end();
  }
  let result;
  if (msg.method === "initialize") {
    result = { protocolVersion: msg.params.protocolVersion, serverInfo: { name: "t3", version: w.serverVersion ?? "0.0.46-nightly.fake" }, capabilities: { tools: {} } };
  } else if (msg.method === "notifications/initialized") {
    log(w, entry);
    res.writeHead(202);
    return res.end();
  } else if (msg.method === "tools/list") {
    result = { tools: offeredTools(w).map((name) => ({ name, inputSchema: TOOL_SCHEMAS[name]?.(w) ?? { type: "object" } })) };
  } else if (msg.method === "tools/call" && !offeredTools(w).includes(msg.params.name)) {
    result = err("unknown_tool", `Tool ${msg.params.name} not found`);
  } else if (msg.method === "tools/call") {
    let changed = settle(w);
    let mutated;
    [result, mutated] = await callTool(w, msg.params.name, msg.params.arguments ?? {});
    changed = changed || mutated;
    // A wait re-reads the world while it blocks; never write back the stale copy.
    if (changed && msg.params.name !== "t3_thread_wait") saveWorld(w);
    if ((w.dropReplyTools ?? {})[msg.params.name] > 0) {
      const fresh = loadWorld();
      fresh.dropReplyTools[msg.params.name]--;
      saveWorld(fresh);
      log(fresh, { ...entry, replyDropped: true });
      return req.socket.destroy();
    }
    if ((w.rpcErrorTools ?? {})[msg.params.name] !== undefined) {
      const fresh = loadWorld();
      const code = fresh.rpcErrorTools[msg.params.name];
      delete fresh.rpcErrorTools[msg.params.name];
      saveWorld(fresh);
      log(fresh, { ...entry, rpcError: code });
      return json(res, 200, { jsonrpc: "2.0", id: msg.id, error: { code, message: "internal error" } }, { "mcp-session-id": "sess-fake" });
    }
    if ((w.committedErrorTools ?? {})[msg.params.name] !== undefined) {
      const fresh = loadWorld();
      const code = fresh.committedErrorTools[msg.params.name];
      delete fresh.committedErrorTools[msg.params.name];
      saveWorld(fresh);
      log(fresh, { ...entry, committedError: code });
      const result = code === null ? { isError: true, content: [{ type: "text", text: "The operation could not be completed." }] } : err(code, "The operation could not be completed.");
      return json(res, 200, { jsonrpc: "2.0", id: msg.id, result }, { "mcp-session-id": "sess-fake" });
    }
  } else {
    return json(res, 200, { jsonrpc: "2.0", id: msg.id, error: { code: -32601, message: "method not found" } });
  }
  log(w, entry);
  const reply = { jsonrpc: "2.0", id: msg.id, result };
  const headers = { "mcp-session-id": "sess-fake" };
  if (w.sse) {
    res.writeHead(200, { "content-type": "text/event-stream", ...headers });
    return res.end(`event: message\ndata: ${JSON.stringify(reply)}\n\n`);
  }
  return json(res, 200, reply, headers);
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, "http://127.0.0.1");
  try {
    if (req.method === "POST" && url.pathname === "/mcp") return await mcp(req, res);
    if (req.method === "DELETE" && url.pathname === "/mcp") {
      log(loadWorld(), { path: url.pathname, method: "DELETE", session: req.headers["mcp-session-id"] ?? null, protocol: req.headers["mcp-protocol-version"] });
      res.writeHead(200);
      return res.end();
    }
    if (req.method === "POST" && url.pathname === "/oauth/mcp/register") {
      const b = JSON.parse(await body(req));
      const id = `client-${randomBytes(4).toString("hex")}`;
      clients.set(id, b);
      log(loadWorld(), { path: url.pathname, client_name: b.client_name });
      return json(res, 201, { client_id: id });
    }
    if (req.method === "POST" && url.pathname === "/oauth/mcp/decision") {
      const b = JSON.parse(await body(req));
      log(loadWorld(), { path: url.pathname, tag: b.decision?._tag, access: b.decision?.access });
      if (b.decision?.code !== "PAIR-OK") return json(res, 400, { error: "invalid_pairing" });
      const code = randomBytes(8).toString("hex");
      codes.set(code, { challenge: b.authorization.code_challenge, access: b.decision.access });
      const to = new URL(b.authorization.redirect_uri);
      to.searchParams.set("code", code);
      to.searchParams.set("state", b.authorization.state);
      return json(res, 200, { redirectTo: to.href });
    }
    if (req.method === "POST" && url.pathname === "/oauth/mcp/token") {
      const b = new URLSearchParams(await body(req));
      const w = loadWorld();
      const entry = codes.get(b.get("code"));
      const challenge = createHash("sha256").update(b.get("code_verifier") ?? "").digest("base64url");
      log(w, { path: url.pathname, grant_type: b.get("grant_type"), pkce: Boolean(entry && entry.challenge === challenge) });
      if (!entry || entry.challenge !== challenge) return json(res, 400, { error: "invalid_grant" });
      const token = `tok-${randomBytes(12).toString("hex")}`;
      w.tokens = [...(w.tokens ?? []), token];
      saveWorld(w);
      return json(res, 200, { access_token: token, token_type: "Bearer", expires_in: w.expiresIn ?? 2592000, scope: "orchestration:read orchestration:operate" });
    }
    json(res, 404, { error: "not_found" });
  } catch (e) {
    json(res, 500, { error: String(e) });
  }
});

server.listen(Number(args.port ?? 0), "127.0.0.1", () => {
  writeFileSync(args["port-file"], String(server.address().port));
});

if (args["parent-pid"]) {
  setInterval(() => {
    try {
      process.kill(Number(args["parent-pid"]), 0);
    } catch {
      process.exit(0);
    }
  }, 500).unref();
}
