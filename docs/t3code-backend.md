# T3 Code runtime backend

T3 Code is an experimental backend in which the T3 Code server owns the agent session while Treehouse keeps owning the task worktree.
Firstmate drives the server only through its Orchestrator V2 `/mcp` endpoint, signed in as an OAuth `mcp-client`, and nothing is typed into a terminal.
[`bin/fm-t3-mcp.mjs`](../bin/fm-t3-mcp.mjs) owns that transport, the credential, and the capability gate; [`bin/backends/t3code.sh`](../bin/backends/t3code.sh) owns the backend primitives built on it.
[`configuration.md`](configuration.md#runtime-backend-configbackend--fm_backend) owns shared selection and metadata semantics.

## Setup

Pick T3 Code when you already run the T3 Code app and want each task to be a visible T3 thread working in a Treehouse worktree, and each secondmate a visible T3 thread working in its own home.
T3 Code runs the harnesses that have a T3 driver: `claude`, `codex`, `pi`, `muse`, `opencode`, `agy`, and the ACP-registry `grok`, `cursor`, `gemini`, `kimi`, and `devin`; every other harness, and a raw launch command, is refused at spawn.
Every harness needs a T3 server whose provider instance advertises per-thread environment and instructions ([thread channels required](#thread-channels-required)).

Prerequisites:

- A running T3 Code server that passes the [capability gate](#capability-gate).
  T3 stable 0.0.45 lacks the Orchestrator V2 thread tools, so it is refused; the verified version is recorded in [`verification/runtime-backends.md`](verification/runtime-backends.md#t3-code).
- `node`, which the adapter uses to speak MCP, and `treehouse`.
- The universal harness and toolchain requirements in [`configuration.md`](configuration.md#toolchain).

Run the server that hosts Firstmate workers with T3's product telemetry off, so worker turns are not counted:

```sh
T3CODE_TELEMETRY_ENABLED=false t3 serve --host 127.0.0.1 --port <port> --no-browser
```

The T3 Code fork defaults telemetry off, so every spawn and control action warns only when the listening loopback server's own process explicitly enables it or its state cannot be read.

Select T3 Code with local `config/backend` containing `t3code`, `FM_BACKEND=t3code` for one launch, or `--backend t3code` for one task.
T3 Code is explicit-only for task dispatch; a configured server does not select this backend automatically.
An explicitly configured T3 home can identify its active supervisor by its home thread.
The shared selection rules and precedence are in [`configuration.md`](configuration.md#runtime-backend-configbackend--fm_backend).
The [capability gate](#capability-gate) applies before spawn, control, or teardown mutations.

### Sign-in

Issuing a full-access agent credential is the captain's decision, so the captain runs the sign-in and Firstmate never does:

```sh
bin/fm-t3-mcp.mjs login --access full-access
```

The server origin defaults to `FM_T3CODE_ORIGIN`, else the `origin` in `~/.t3/userdata/server-runtime.json`; `--url <origin>` names it explicitly.
Add `--t3 <path>` when `t3` is not on `PATH`, and `--base-dir <dir>` when the server runs with a non-default T3 base directory.
The sign-in mints a two-minute one-time pairing code with the operator's own `t3 auth pairing create`, scoped to `orchestration:read`, `orchestration:operate`, `settings:write`, and `source-control:write`, and spends it to approve Firstmate as an OAuth `mcp-client` at the full-access ceiling.
T3 0.1.0 grants a full-access `mcp-client` all four scopes and refuses a pairing code that lacks one.
No browser is involved, and the token and pairing code are never printed.

Full access is required because a worker writes its status lines outside its worktree.
Under T3's narrower modes Codex's sandbox blocks that write and Claude parks on an approval for every guarded action.
The credential is much narrower than T3's administrative bearer from `t3 auth session issue`, which this backend no longer uses; T3 accepts an `mcp-client` session only on `/mcp`.

The credential, the server's origin, its environment id, and its version are written to the local, gitignored `config/t3code-token`, mode 0600.
A missing credential refuses with an error that names the sign-in command; an expired, revoked, or incomplete one asks the captain to sign in again, an over-readable one asks for `chmod 600` or a fresh sign-in, and one that is not valid JSON names the parse error.
A secondmate spawned on this backend gets `config/t3code-token` as a symlink to the primary's credential file, so its own daemon and crew use the same credential without a copy of the secret, and a fresh sign-in reaches them.
Teardown removes that link, with the rest of the T3 environment the spawn wrote into the home, before a pooled home returns to the pool.

### Expiry and revocation

T3 issues the credential for 30 days with no refresh token.
Every call warns within five days of expiry and refuses once it has expired; the captain then signs in again.
The credential appears in `t3 auth session list` as subject `mcp-client` with label `firstmate`.
Revoke it with `t3 auth session revoke <id>` and delete `config/t3code-token` when retiring the backend.

### Provider instances and models

The `HARNESSES` table in `bin/fm-t3-mcp.mjs` is the one harness adapter table: for each harness it names the T3 driver, the model option that carries effort, and either the default provider instance or, for the ACP registry driver, the registry agent.

| Harness | T3 driver | Instance | Effort option |
|---|---|---|---|
| `claude` | `claudeAgent` | `claudeAgent` | `effort` |
| `codex` | `codex` | `codex` | `reasoningEffort` |
| `pi` | `pi` | `pi` | `thinking` |
| `muse` | `muse` | `muse` | `reasoningEffort` |
| `opencode` | `opencode` | `opencode` | `variant` |
| `agy` | `antigravity` | `antigravity` | the model's one effort option in the catalog |
| `grok` | `acpRegistry` | the one instance whose `agentId` is `grok-build` | the model's one effort option in the catalog (`reasoning_effort`) |
| `cursor`, `gemini`, `kimi`, `devin` | `acpRegistry` | the one instance whose `agentId` is the harness name | the model's one effort option in the catalog |

An ACP registry harness runs on whichever instance reports its registry agent, whatever T3 named it (T3 names a new one after the agent's label, such as `acpRegistry_gemini_cli`); spawn refuses when no instance runs that agent, and when several do.
`grok` runs as the registry's `grok-build` agent, xAI's Grok CLI (`grok agent stdio`), and `cursor` as its `cursor` agent (`cursor-agent acp`), each one process per thread.
T3's own `cursor` driver, labelled Grok Build since it replaced T3's Grok CLI driver, hosts Cursor's SDK inside the T3 server, which gives a thread no environment of its own; the retired `grok` instance cannot run threads in a T3 build without that driver.
The Grok CLI lists `grok-4.7`, `grok-4.7-build-fast`, `grok-4.6`, and `grok-4.5`, each with a `reasoning_effort` option of `xhigh`, `high`, `medium`, and `low`, and it searches X natively.
T3 hides both agents from its Add provider search because its Grok Build provider claims them, so their instances are added by hand under `providerInstances` in T3's `settings.json` (`~/.t3-fork/userdata/settings.json` for the T3 Code fork), which T3 reloads on change.
The `grok-build` instance, in the shape T3 itself writes for a registry agent:

```json
"acpRegistry_grok_build": {
  "driver": "acpRegistry",
  "displayName": "Grok Build",
  "enabled": true,
  "config": { "source": "registry", "agentId": "grok-build", "distribution": "auto", "commandPath": "~/.local/bin/grok" }
}
```

`commandPath` is T3's executable override for a registry agent: T3 runs the Grok CLI already installed and signed in on the machine with the registry's arguments, instead of installing the registry's pinned `@xai-official/grok` version with npm.
Leave it out to let T3 install the package; that install fails while npm's `min-release-age` holds back a version newer than its limit, and T3 then reports the npm error on the instance.
Keep the retired `grok` entry: T3 reads terminal Grok CLI usage into its Usage page only while that entry stays enabled with usage access allowed.
A `gemini` thread's environment also carries `GEMINI_CLI_TRUST_WORKSPACE=true`, as the pane launch does.
`config/t3code-instances` names the instance a harness runs on instead, one `harness=instanceId` line each, which also settles a registry agent with several instances.
Spawn resolves the selection against T3's own catalog (`orchestrator_capabilities`) before anything is leased: the instance must exist, be usable, run the harness's driver, report the expected registry `agentId` for an ACP registry harness, and list `full-access` among its `runtimeModes` when it lists any, so a mapping onto another driver's or agent's instance, or onto an instance T3 would silently run below full access, is refused.
The file is part of the primary's inherited local material, so every secondmate home receives the primary's mapping and its own T3 workers launch on the same provider instances; a home without the file falls back to the table, which need not name a configured account.
A task's `--model` must be a model that instance has in T3's catalog.
T3 lists a short set of models per instance and counts the rest as omitted, so a slug outside that set is looked up with the catalog's search and must match a model id exactly.
`--model default` uses the default model of the T3 project already rooted at the task's project, read without creating it, only when its instance matches the selected one; otherwise it refuses and asks for an explicit `--model`.
`--effort` rides as the row's effort option, and its word (`low`, `medium`, `high`, `xhigh`, `max`, or `ultra`) must be a value the catalog lists for that model under the same name: Firstmate never maps it onto a neighbouring level, so for example Codex refuses `max`.
A model that offers several candidate effort options is refused rather than guessed.
An effort replaces only that option: `--model default` keeps every other project default option, such as Codex's service tier or Claude's fast mode, while an explicit model sends only the effort.
Every selected option is checked against the model's catalog descriptors.

### Capability gate

Every call first runs `tools/list` and refuses unless T3 offers every tool in `REQUIRED_TOOLS` in `bin/fm-t3-mcp.mjs` (the thread, project, configuration, pending-request, and catalog tools) and `t3_environment_read`.
Those are T3 0.1.3's tool names, which the T3 Code fork serves: the binding read is `t3_thread_configure` with only `threadId`, and pending questions and approvals go through `t3_pending_request` with `action` `list`, `read`, or `respond`.
A T3 offering only the earlier `t3_thread_configuration` and `t3_pending_request_list`, `_read`, and `_respond` names is refused, naming the merged tools it lacks.
It then refuses unless `t3_environment_read` reports the environment id recorded at sign-in, so a different T3 server behind the same address is never driven with this credential.
A refusal names the missing tool or both environment ids, and spawn, control, and teardown stop before their first mutation.
This gate replaces the HTTP dispatch probe and version floor of the pre-V2 transport, which T3 0.0.46 removed.

## Task shape and metadata

Each ship or scout task has one Treehouse worktree, leased durably with `treehouse get --lease --lease-holder <id>`, and one T3 thread launched with the `existing_worktree` workspace strategy on that worktree.
A secondmate's T3 project is its home and its thread is launched with the `root` workspace strategy, so the agent runs in the home on whatever branch the home is on.
T3 assigns the thread id at launch (`mcp:<uuid>`), and the task records it as `t3_thread_id`.
The normal isolation and unlanded-work refusal rules still apply.

Each launched thread also names the T3 thread running the firstmate that spawned it as its parent, so T3 lists it as that thread's crew: a worker under the main or under the secondmate that spawned it, and a secondmate under the main.
The parent is an explicit `FM_SUPERVISOR_TARGET` that pairs with t3code, else the spawning home's FirstMate thread whether or not it is running a turn: the project's one pinned coordinator, else the one live worktree-less thread, the same cwd match away mode uses.
A spawn made between the FirstMate thread's turns, such as from a Stop-hook continuation, therefore still finds a pinned coordinator.
It is sent as `parentThreadId` only where the `t3_thread_launch` schema declares it, and the launch read-back must then show `relationshipToParent` `crew` under exactly that parent, or the thread is archived and refused like any other mis-binding.
A T3 without crew lineage, a firstmate not running in T3, or a home with no pinned coordinator and either no live thread or several launches the thread with no parent, which changes only how T3 groups it; the spawn prints a note saying why, lineage grants nothing on the parent, and stopping or archiving either thread stays independent of the other.

### Where work comes from

T3 Code's Usage page counts each piece of work to the device of the latest typed message on it, until the next typed message; clicks and automatic notifications move nothing.
Firstmate does not decide where work counts, except to say which work is its own upkeep, journal work, or incident response.
At each durable boundary it records an origin reference, the T3 thread the work comes from and when, `{"threadId", "at"?}`, which is exactly what T3's `fromThread` takes, and passes it through untouched; T3 turns it into a label when the work launches or the claim is made (the fork's `fork/README.md` "Phone vs computer split" owns the rule).
Writing a reference needs no T3 call: the thread is the one T3 names in each agent's environment as `T3CODE_THREAD_ID`, and the time is now.
[`bin/fm-t3-origin-lib.sh`](../bin/fm-t3-origin-lib.sh) is the one owner of the references:

- A spawn sends this thread, as of when the spawn began, as the worker launch's `fromThread`, so the thread is born where that turn's work counts; the task record and the brief carry nothing.
  A relaunch keeps its recorded backend, which never launches a T3 thread, so it sends nothing.
- A spawn with `--upkeep` sends T3's `upkeep` in place of that reference, so the thread is born counting to the computer as upkeep whichever turn launches it, and its review agents and the wakes about it follow it there.
  Upkeep is work Firstmate runs because of a process set up on the computer, such as the bedtime routine's tool updates and nightly reviews, launched from a goodnight typed on the phone; what the captain asks for in that message and filing a voice journal keep their device and launch without it.
  A T3 without `upkeep` is sent the reference as before, with a note, and a start deferred for capacity or sizing keeps `upkeep` as its item's queued origin, so the item's later start is upkeep too and a wake about it before then counts to the computer.
- A spawn with `--journal` sends T3's `journal` in place of that reference, so the thread is born counting to the phone as journal work whichever turn launches it; it mirrors `--upkeep` in every other way, including the note on a T3 without it and the queued origin of a deferred start, whose wake counts to the phone, and the two are never sent together.
  It is for a voice journal's items launched outside the journal's own filing turn, such as an item the captain approves later or a recovery start; an item launched in the filing turn needs neither, since that turn is already journal work and its reference keeps the device the journal came from.
- A spawn with `--incident` sends T3's `incident` in place of that reference, so the thread is born counting to the computer as incident work, the Usage page's Incidents band, whichever turn launches it; it mirrors `--upkeep` in every other way, and only one of the three labels is ever sent.
  It is for a fix Firstmate starts on its own from a production alert, with no captain approval, such as a fix dispatched after triage in a later turn.
  A fix proposed to the captain that he approves or does himself is direct work and launches without it.
- A backlog item added with `fm-tasks-axi.sh add` keeps the reference of the turn that queued it, and its first launch sends that one, whatever turn launches it, such as a recovery wake after a restart.
- A steer through `fm-send.sh` keeps the reference in the steer's inbox record, and every doorbell for that record sends it, so a re-ring binds to the turn that wrote the steer; T3 moves the worker only when that turn was typed.
- A note written with `fm-inbox.sh note` keeps the writer's own thread and time, and the wake about the note claims it.
- A note the captain types on a review board passes no T3 thread, so it carries the browser the captain typed it in instead, `{"userAgent": "<user agent>"}`, which T3's `typedIn` takes and reads the way it reads the browser of a message typed in T3, so the work after the note counts to that device.
  [`bin/fm-procevent-lavish.sh`](../bin/fm-procevent-lavish.sh) `typed-in` finds it, from the round's last typed note (a pick alone is a click and carries none); a worker's board round keeps it in the round's inbox record as `typed-in=`, which every doorbell for that record sends, and the wake about a round on one of Firstmate's own boards claims it.
  Upstream Lavish does not record a note's browser: a local change to its server keeps the request's user agent on each queued note as `user_agent`, which an upgrade overwrites.
  Once a home has seen a typed note carry one, a typed round without one is logged to `state/board-note-devices.log`, and the nightly check below raises it.
- A condition-then-action follow-up armed with `fm-procevent-when.sh arm` keeps the arming turn's reference in its spec as `from_thread=`, and the wake that reports its fired result claims it.
- A wake about a task claims with that task's own thread and no time, so the wake turn counts where the task counts now, re-roots included.
- A landing keeps the landed task's thread as the latest landed origin, and a [clean restart](#clean-restart) sends it where T3's restart request declares `fromThread`, since a restart installs landed work.

Because T3 copies a label onto work when it is launched, a turn must be named before anything is launched from it; the wake drain names its turn first.
A note, steer, follow-up, or queued item written before references existed still carries a cause, the prompt it named, and passes it on as `causedBy` unchanged when it fires.
Set `FM_T3_FROM_THREAD` to `off` for no reference, or to a reference JSON to name one explicitly, such as the reference a note recorded; anything else is refused before the boundary acts.

`fromThread` is sent only where T3's `tools/list` schema declares it, so a T3 without it, and a Firstmate that runs in no T3 thread, launch and send exactly as before, with no reference.
A launch whose reference T3 refuses fails with nothing created, while a message whose reference T3 refuses is reported and sent again without it, so a steer never waits on its accounting.

### Usage claims

Some work has no typed message behind it: FirstMate's own wake turns start from T3's notifications.
Firstmate tells T3 where they come from with the fork's `t3_usage_claim` (the fork's `fork/README.md` "Phone vs computer split" owns how Usage counts a claim), through [`bin/fm-t3-usage-claim.sh`](../bin/fm-t3-usage-claim.sh), which owns each claim's exact rule:

- **Wake turns.** The wake drain claims its turn, naming the thread alone so T3 picks the turn running now, for the presented wakes in order until T3 binds one: a task's own thread (a status line, a stale worker, an inactive outcome, a merge, an open decision, an arrived captain hold, a usage limit, a relayed supervision outcome, or a BRANCH OUTCOMES task), or the reference an inbox note or a captured condition-then-action follow-up recorded.
  A round on one of Firstmate's own review boards offers the browser its last typed note was typed in.
  T3 refuses a thread whose work counts to no device, and the next wake gets its turn.
  A claim naming a worker's thread also counts the turn with that worker's kind of work (the fork's `fork/README.md` "Coordinator claims"); a turn naming none stays shared.
- **Turns that file a voice journal.** The drain claims the wake turn of a voice journal's inbox note for the phone, and an agent filing a journal in any other turn runs `bin/fm-t3-usage-claim.sh turn --device phone`, so the journal and every worker launched from that turn count as journal work.
  T3 counts the claimed turn as journal work even when the captain typed it, keeping the device it was typed on.
- **Turns that handle a production alert.** The drain claims the wake turn of an inbox note from the incident intake (`request_id=incident-*`: an alert, its resolve, or the production host unreachable) as incident work, sending T3's `process: "incident"`, so acknowledging, triage, closing or escalating, and every worker launched from that turn count as incident work.
  A turn that handles an alert no drain in it presented, such as the one the intake's interrupt starts after an earlier turn drained the note, runs `bin/fm-t3-usage-claim.sh turn --process incident`.
  A drain that also presents other wakes counts, like every wake turn, as the first one T3 binds in presentation order, so the alert's note names the turn only when no earlier wake does.
  Unlike a phone claim, an incident claim leaves a typed prompt typed, so work the captain asks for in that turn stays direct.

Upkeep needs no claim: T3 files a FirstMate coordinator turn that no claim names and no person typed as computer upkeep by itself, so a wake about no task (watcher recovery, scheduled checks, a follow-up armed outside T3) and a turn no drain describes (such as one a background command's notification started) count to the computer with nothing sent.
The drain's claim passes `bin/fm-t3-mcp.mjs usage-claim --if-unclaimed`, which sends T3's `ifUnclaimed`, so a turn that already has a claim keeps it against later drains, while an explicit `turn` claim replaces it.
A typed prompt still beats a claim, so claiming a typed turn changes nothing, except that a phone claim still labels a typed turn as journal work.
A T3 whose claim takes no `process` skips the incident claim, and the drain tries its next wake.
Every claim is best effort: a claim that cannot be made is skipped, a failed call is logged once to `state/t3-usage-claims.log`, and none ever holds up a wake, launch, or restart.

Agent sessions T3 does not run are not claimed: each registers itself when it starts, through the T3 fork's session-register hook, installed in each tool's settings (the fork's `docs/user/usage.md` "Count agent sessions T3 does not run" owns the hook, the register, and how Usage counts a registration).
The hook records the `FM_TASK_ID` and `FM_HOME` the session inherited, so a worker's own probes, critics, and child agents register under its task by construction.
Two kinds of session cannot inherit them, and Firstmate supplies them:

- **Pipeline agents.** The no-mistakes daemon starts review and fix agents with its own environment, which names no task, so its Claude launcher runs the agent through [`bin/fm-nm-agent-env.sh`](../bin/fm-nm-agent-env.sh), which finds the task whose branch the run serves and starts the agent under it.
  A launcher without it registers every pipeline session as a terminal session, which Usage counts to the computer.
- **Engine sessions.** The supervision host's engine runs with every hook off, so the host runs the hook that `config/session-register` names ([configuration](configuration.md#session-register-configsession-register)) before each engine turn, under the woken task, or under nothing for a wake about no task, which Usage counts to the computer.
  Each turn registers again, so a resumed conversation splits across its turns' tasks.

A nightly check raises a backlog item for any of the previous day's usage still without device evidence, for any of that day's failed claims, since a wake that fails to name its turn reads as upkeep, and for any typed board round that carried no browser: [`bin/fm-usage-labels-check.sh`](../bin/fm-usage-labels-check.sh).

[`configuration.md`](configuration.md#task-metadata) owns the task metadata fields, and its [task-selector contract](configuration.md#task-selectors) owns routing to the recorded thread.

## Worker environment and channel statement

T3 starts the agent itself, so nothing can be typed into a pane before launch.
Every kind receives `GOTMPDIR`, `COMPACT_ADVISER_DISABLE=1`, and `FM_TASK_INBOX`, plus `LAVISH_AXI_HOST` when `config/lavish-axi-host` is set, and Firstmate's `core.hooksPath` Git hook entry when one is installed; ship and scout workers also receive `FM_TASK_ID`, `FM_HOME`, and a `PATH` and `ZDOTDIR` that put the [kill guard](kill-guard.md)'s stand-ins first; `TRACEPARENT` rides only when trace context is on, and is recorded as `traceparent=` in the task record before the thread runs.
A secondmate additionally receives the launch prefix every other backend types (`FM_ROOT_OVERRIDE`, `FM_STATE_OVERRIDE`, `FM_DATA_OVERRIDE`, `FM_PROJECTS_OVERRIDE`, and `FM_CONFIG_OVERRIDE` empty, `FM_PUBLIC_FOLLOWUP_PRIMARY_HOME`, `FM_HOME`, `FM_TRACE_CONTEXT`, `FM_SUPERVISION_MODEL`) plus `FM_SUPERVISOR_BACKEND=t3code`.
A ship or scout worker also receives the task-worker channel statement that a Claude pane launch appends to the system prompt, saying the launch brief and steering inbox are first-party; a secondmate does not, as on every backend.
Without it a Claude worker can refuse the launch brief as prompt injection, which happened live.

The environment rides `t3_thread_launch`'s `environment` and the channel statement its `instructions`, for every harness.
The launch reads both back through the configuration read and archives and refuses a thread that did not bind them exactly.
A secondmate carries no `FM_SUPERVISOR_TARGET`, because its own thread id is not known before launch; its away daemon finds its thread by home, which `FM_SUPERVISOR_BACKEND=t3code` enables.

The statement's pull-request-tool workaround for Claude follows the [verified version boundary](verification/runtime-backends.md#claude-pull-request-tools); an older or unreadable server keeps the clause, while a server at or past the verified build gets none.
Firstmate records the PR from a worker's ready `done:` report either way; [`config/pr-register-scan`](configuration.md#pr-registration-scan-configpr-register-scan) describes the scan's accepted forms.
The thread's `GIT_CONFIG_*` entries are Firstmate's own `core.hooksPath` hook entry only: inherited `GIT_CONFIG_*` values, or any other inherited environment value, are never forwarded, because they can carry credentials.
That entry sets `GIT_CONFIG_COUNT=1` and index 0, so numbered `GIT_CONFIG_KEY_<n>`/`GIT_CONFIG_VALUE_<n>` entries in the T3 server's environment do not apply in the thread; with `config/keep-ai-trailers` no hook entry is written and they apply unchanged, except on a `forge=external` ship, whose push guard always installs the hook entry.
A T3 server whose agents need extra Git config, such as a `credential.helper`, supplies it through Git config files, which the hook entry leaves alone: for example the service user's global config, or `GIT_CONFIG_GLOBAL` in its service environment.
T3 sets only the environment a launch names; it never unsets what the T3 server itself inherited, so keep harness markers such as `CLAUDECODE` out of the server's own environment.

### Thread channels required

Spawn refuses, before anything is leased and for every harness, a T3 provider instance that does not advertise both `threadEnvironment` and `threadInstructions`, so this Firstmate runs only on the [T3 Code fork](https://github.com/dascapytal1559/t3code), which has them.

## Current lifecycle and safety

Spawn resolves the selection and channels against T3's catalog, matches the project (the home, for a secondmate; a worker's project is its task's subject, `bin/fm-spawn.sh`'s header) by real path against T3's live projects, creating one with `t3_project_create`, titled with the directory name, when absent (an existing project keeps its own title), and leases the worktree for a worker.
It installs the Claude busy hooks and the Git hook entry, then launches an idle thread with `t3_thread_launch` (the title, the workspace strategy and branch, `full-access` runtime mode, the model selection, and the thread channels) and reads the thread and its configuration back through the [capability gate](#capability-gate)'s configuration tool; a thread T3 bound to another workspace, runtime mode, effective runtime mode, instance, model, option value, environment, or instructions is archived and the spawn refuses.
It records metadata and sends the encoded brief (the charter, for a secondmate) as the thread's first message with `t3_thread_send`.
A worker's thread title, the name on its crew card in T3, is its backlog item's title cut to 96 characters, so keep item titles short; it falls back to `fm-<id>`, which a secondmate always uses, and nothing keys on it.
Exact call payloads are owned by `bin/fm-t3-mcp.mjs` and `bin/backends/t3code.sh`.

`fm-peek.sh` renders the newest items of the thread's activity view as `[type/status] text` lines followed by a `t3code: status=<status> run=<active run>` line.
T3 pages that view oldest first, so the helper starts from the thread's visible item count to read the tail.
An ordinary metadata-routed `fm-send.sh` text steer becomes a durable steering-inbox record, and its doorbell is a `t3_thread_send` in `auto` mode, which starts an idle thread's next turn or steers the running one.
T3 derives the message id from the client request id within the auth session that sent it and commits a send before it replies, so retries must reuse that id, under the same sign-in, to reach the message T3 already committed.
For ordinary sends and doorbells, the adapter reuses the id stored in a record keyed by thread and text for up to 60 minutes from creation, ending that delivery earlier on confirmation or a typed send refusal.
After that window, identical text starts a new delivery, so verify an older unconfirmed send in T3 Code before resending it.
An accepted delivery's outcome (its request id, `messageId`, `runId`, and `delivery`) is kept for a day as `state/t3code-sends/<request-id>.accepted`, so it can be reconciled against T3's own message and run.
The submit primitive reports `empty` when T3 accepts the message, `unconfirmed` when its reply was lost or T3 answered with a JSON-RPC server error, its catch-all `orchestration_error`, or a tool error without a code, none of which proves the message was not taken, and `send-failed` only for proven non-delivery.
The direct-submit plane of `fm-send.sh` reports `unconfirmed` as exit 3 with any reply expectation kept armed; an inbox steer's exit status still follows the [durable-record contract](../bin/fm-send.sh).
After `unconfirmed`, an unmarked send can reuse its request id by resending identical text within that window; a marked secondmate request is not resent, because a rerun mints a new reply correlation and so a new message.
While the logical delivery still holds its id, a retry that fails for any reason other than T3 refusing the send, including an unreachable server, stays `unconfirmed` and keeps that id.
The away daemon mints a request id for each T3 digest.
It freezes an unconfirmed digest and retries its exact text under that id, with no expiry, until T3 accepts or refuses it, while events that arrive meanwhile wait for the next digest.
Task completion remains a separate worker status event.
Escape and Ctrl-C are both a `t3_thread_interrupt`; Enter is a no-op and Ctrl-U is unsupported.

The control plane ([`agent-control.md`](agent-control.md)) reads the same status table.
`interrupt` is a `t3_thread_interrupt` proven by the thread still reading alive afterwards.
T3 stops its latest active run asynchronously and names it, so the `cancel=` verdict waits on exactly that run: `confirmed` when it reached a terminal status, `not-running` when there was no active run, else `unconfirmed`, even when a later queued run is already terminal or has started meanwhile.
`exit` is refused before anything is sent: the V2 `/mcp` tools have no session stop, and an interrupt leaves the thread idle and alive, so no stop could be proven.
`relaunch` is refused before anything is stopped: a T3 thread keeps its conversation, so a new turn continues the same agent, and a provider or model change through `t3_thread_configure` is a context handoff on that same thread rather than the fresh agent a relaunch promises.

The watcher and `fm-crew-state.sh` use the adapter's [thread status table](#restart-and-liveness-behavior) ahead of harness gates and hook records (source `t3code-native`), so every T3 worker settles from T3's status whatever hooks its harness has.
Spawn therefore arms no pane-shaped busy or turn-end wiring on this backend, and installs no per-user hook file such as Grok's or Kimi's global hooks; only `claude`'s worktree hooks stay, because T3 launches Claude with the `user,project,local` setting sources and they fire as on every other backend.
Native uncertainty stays unknown instead of falling through to a hook record or rendered fallback.
Watcher re-rings for ordinary records treat that uncertainty like busy, so a due doorbell waits and spends the same busy-deferral budget [`bin/fm-task-inbox-lib.sh`](../bin/fm-task-inbox-lib.sh) owns before a stuck-busy escalation.
The initial `fm-send.sh` doorbell follows that library's best-effort ring contract instead.
A thread's capture stays byte-identical through a long tool call, so before reporting a possible wedge the watcher rechecks the [thread status table](#restart-and-liveness-behavior) and resets its stale timer only for the `running` word.
That deferral is itself bounded by `FM_BUSY_TURN_MAX_SECS`, measured from the thread's latest progress: the latest run boundary T3 records (completion, or start while the run is still active), or the agent's own latest item in the running turn (a reasoning step, a tool call, a message).
So a long turn that keeps working is never reported as stuck however long it runs, a turn whose agent has touched nothing for that long still reaches the possible-wedge alert, a prompt queued into the thread does not count as progress, and missing timestamps never defer.
`wedge_defer_t3code_running` in `bin/fm-watch.sh` owns that consult; all other classified words keep the ordinary escalation ladder, including its declared-wait, worktree-write, and dead-record checks.
T3 starts every agent with the T3 server's own environment, not a login shell's.
Codex runs each command through `/bin/zsh -lc` in that environment, so the Firstmate toolchain must survive the login shell's startup files, and a startup file that rebuilds `PATH` when a marker variable is missing hides it from every Codex worker; Claude's shell tool restores its own login-shell snapshot and is unaffected.
Remote secondmate backend support is defined in [`remote-secondmates.md`](remote-secondmates.md#refused-and-unsupported-launches); T3 Code remains unsupported there.

Cleanup keeps all shared Firstmate safety checks.
Before the slot returns to the pool, or before a secondmate home is removed, teardown stops any active run, archives the thread with `t3_thread_organize`, and requires T3 to read back `archived:true` with no active run and no active delegated thread below it, so no live thread can act in a slot another task may lease.
A worker can start delegated T3 tasks of its own, which neither a plain interrupt nor an archive stops, so teardown sends `t3_thread_interrupt` with `stop: true` (T3's Stop: the running turn, the queued messages, and every delegated task) whenever the server's tool schema declares `stop`; on an older server it interrupts the thread's own run, and a delegated thread that still runs leaves the close unproven, naming it, until it is stopped in T3 Code.
T3 detaches the provider session as a separate effect after that read-back, so its agent process can briefly outlive it: a worker's slot is cleared by teardown's worktree-process reaper, and a secondmate home, pooled or standalone, goes through the same reaper before it is returned or removed, keeping the home and its records when the process scan cannot complete.
Secondmate retirement requires `lsof` to prove the home is quiet; without it, teardown refuses before it archives anything, preserving the thread, home, and records for retry.
If spawn aborts after launching the thread and before T3 accepts its launch brief, including when T3 refuses the brief or a thread binding is refused, cleanup uses the same proven close and keeps the lease when it fails, then prints the manual archive, environment-removal, and `treehouse return --force` steps.
After a proven close it removes the environment files the spawn wrote into the slot or secondmate home, as teardown does, and keeps a worker's lease when that fails.
Spawn freshens a leased slot before launching its thread, so a slot it cannot bring current never gets a thread: a slot that is not clean (uncommitted work or a stale submodule checkout) keeps its lease, and spawn prints the manual `treehouse return --force` step; after any other refresh failure, including an uninspectable worktree or an unreachable origin, the slot is returned.
`t3_thread_launch` has no idempotency key, so a lost launch reply, T3's catch-all `orchestration_error` or a tool error without a code, or a failed binding read-back leaves ownership uncertain: spawn keeps the lease and never retries.
A gate failure before `t3_thread_launch` is requested launched nothing, so spawn returns the lease.
A leased path that fails the worktree isolation check may be the spawning checkout itself, so spawn neither cleans nor returns it and prints the manual `treehouse return --force` step to run once it is inspected.
When the thread id is known, the helper archives it and reports its id and whether it then read back archived with no active run, but the lease stays held either way until it is released by hand.
An unproven launch-brief outcome (a lost reply or a T3 error that can follow a commit) means the brief may already be running, so spawn keeps the task record, lease, and thread, never resends the brief itself, and exits nonzero with the thread to inspect.
An identical brief resend follows the [ordinary-send retention window above](#current-lifecycle-and-safety); verify delivery in T3 Code before resending after that window.
Before returning a retained slot by hand, prove both the archive with no active run and the end of its provider and worktree-owned processes, as teardown does above.
The kill is idempotent, so an already archived thread, or one the verified server no longer has, is the end state, and an unreachable or gate-refused server refuses the teardown rather than returning a slot a live thread still points at.
Archiving keeps the transcript visible in T3 Code; this backend never deletes a thread.
The T3 project of a torn-down secondmate home stays in T3 Code pointing at the removed directory until the operator deletes it there, because deleting a nonempty project takes the archived thread's transcript with it.

### Crew card status

A live worker's card carries T3's status label where Working, Done, or the age would be, and the thread title stays plain.
T3 still shows Approval, Input, Request, Limited, Failed, and Woke over it.

The label says whose move it is on a live T3 ship or scout between turns, first match winning:

| Label | Whose move | When |
| --- | --- | --- |
| `Waiting for captain` | the captain | A captain call that is due counts for the worker. Or, when the captain has not parked the worker or put it off: it holds an open Lavish board, no `future` hold counts, and it reads done, parked, paused, or working; or it is a finished ship that has not landed and whose recorded yolo is not `on`, so landing it needs the captain's word. |
| `Testing` | the worker | A ship's no-mistakes run is active: [`bin/fm-crew-state.sh`](../bin/fm-crew-state.sh) reads it working or parked at a gate. It also shows while the worker works. |
| `Failed` | firstmate | The worker or its run failed, whatever park or schedule counts for it, so a broken worker never looks calm. |
| `Waiting`, `Waiting · 2 Dec` | the worker | The worker is not blocked, holds no open `needs-decision`, and waits on something that ends by itself: T3 reads its thread `waiting` (its turn ended while a background job it started still runs, and T3 wakes it when that job ends), a detached job of its own ([`bin/fm-job.sh`](../bin/fm-job.sh)) is running, it is parked on review, or its current status line is a `paused [wait=job]` or a `paused:` whose `until` time is still ahead. The date is the local day that time falls on, shown when it is a later day than today. |
| `Parked` | nobody: the captain set it aside | A `parked` hold counts for a worker that is not blocked, whatever date is written on it; it comes back only on his word ([`bin/fm-parked-pile.sh`](../bin/fm-parked-pile.sh)). |
| `☾︎ Scheduled`, `Scheduled · 2 Dec`, `Scheduled` | nobody until then | A `future` hold counts for a worker that is not blocked, or else the captain put a call for it off to a date still ahead (a captain hold whose `--until` date has not yet arrived). The moon is a `future` hold whose reason starts `At bedtime`; otherwise the label carries the earliest date a `future` hold has that is not yet past, or no date, or for a call put off the date it runs to. |
| `Queued` | firstmate | Any other state `bin/fm-crew-state.sh` can read: the work is finished, the worker is blocked, it has an open question, its last word was `working` while its thread sits idle, or it declared a pause that names no end and has no job running. |
| none | the worker | While the worker works, so T3 shows its own Working, and when the worker's state reads unknown with no park or schedule counting. |

A date reads as the day and month, with the year when it is not this year.
The worker works while T3 reads its thread preparing, queued, starting, or running, or while its steering inbox holds an unhandled message, as when the captain's reply has just arrived.
A thread T3 reads `waiting` is between turns for the card, though supervision still counts it busy because nobody needs to act; its label follows `bin/fm-crew-state.sh`'s reading of the worker's status log without the live busy read (`FM_CREW_STATE_NO_BUSY=1`), so a `blocked:` or `needs-decision` line still reads `Queued`, a `done:` the completion check refuses reads blocked and so `Queued`, a `failed:` line reads `Failed`, and a claim made before a T3 restart the worker has not answered reads unknown and so `Waiting`, while an open board or a finished ship awaiting the captain's word still reads `Waiting for captain`.
`Waiting` is only ever a wait that ends by itself, so a worker that hands a step to firstmate writes `blocked:`, which reads `Queued` even while a job of its own still runs, and a `paused:` line with no `until` time, no `[wait=job]` mark, and no running job reads `Queued` too.
A worker's `needs-decision` line alone reads `Queued`, whatever its key and whether or not a job of its own runs, because firstmate settles most of those itself and puts the rest to the captain with a hold.
A worker holds an open board while its task-owned registration in [`bin/fm-procevent.sh`](../bin/fm-procevent.sh) exists and no captured round of that board is unacknowledged, so the card needs no status line for it.
A round the captain sent or a session the captain ended is the worker's to handle, a concluded or retired board has no registration, and a registry that cannot be read counts no board.
A call put off to a date reads `Waiting for captain` again on that date, with no other action, within a minute of the date arriving; a park never ends by a date.
A captain call with an unresolved blocker is not due until that work is done, and until then it does not make the card the captain's.
A hold on a task with no live T3 ship or scout has no card and changes nothing, and the hold itself stays open until firstmate records the captain's answer.
What counts for a worker, and as what, is [`bin/fm-hold-count-lib.sh`](../bin/fm-hold-count-lib.sh)'s one rule, which `bin/fm-wake-drain.sh` also uses, through [`bin/fm-hold-count.sh`](../bin/fm-hold-count.sh), to list what waits on the captain and to mark a parked or put-off task's open decisions, so firstmate and the cards agree on what is waiting.
A run left only watching a PR with green checks reads as done, so the card then reads `Queued`, or `Waiting for captain` when landing needs the captain's word.

The label is a projection with no record of its own: [`bin/fm-t3-crew-status.sh`](../bin/fm-t3-crew-status.sh) computes every live card's label afresh from the backlog's holds, each worker's current state, running jobs, open boards, recorded merge posture, and steering inbox, and its live thread, then changes only the cards whose live label differs, in one T3 session.
It runs after every hold, answer, reconcile close, and PR settlement, at once when a message is delivered to a T3 worker's steering inbox or a T3 run ends, and from the watcher about once a minute as the backstop, so a label that failed, a T3 that was down, or a label T3 lost is repaired by the next pass.
The watcher sees a run end from its own wait on T3, at once where that wait holds the watcher's cycle and within one poll interval in a home that also has a Herdr or Rex worker; a no-mistakes run starting or ending is seen by the minute pass.
A hold, run, status log, or turn that cannot be read leaves the card as it is.
Cleanup clears the label before archiving the thread, even while a hold stays open.
The label is display only, and T3's `crewOf` stays what makes a thread crew.

A T3 without the status label shows none of these, and holds and cleanup carry on as usual; the cards catch up on the first pass after T3 is updated.

What T3 can rely on, for any live ship or scout card in a home with the T3 credential:

- Working is T3's own fact: Firstmate clears its label while the worker works, except `Testing`, which stays.
- A card between turns with no Firstmate label is a worker that has declared nothing Firstmate can read, so an unlabelled finished turn may read as finished; every state Firstmate can read carries a label, and finished work carries `Queued`, `Waiting for captain`, a `Scheduled` label, or `Parked`.
- `Waiting` and `Testing` are the only labels that mean the work will move again with nobody acting, and a `Scheduled` label that carries a date names the day it comes back; `Parked` never carries one.
- A label changes only when its meaning does, so T3's `statusLabelSince` is the time that state began; a pass re-sends nothing.
- A label is current within seconds of a hold, answer, steer, or turn end, and within about a minute of a no-mistakes run starting or ending.
- A label T3 lost, as a restart could, is set again within about a minute, and cleanup clears the label before the thread is archived.

### Replies from a worker's thread

The T3 Code fork shows no message box that types into a worker; a box on a worker's thread forwards the captain's words to FirstMate's thread instead, as one user message, and the worker never sees them.
The message names its worker on its second line, in one of two forms:

- `kept-thread: <thread-id>` names the worker's T3 thread, after a first line `**Reply · <card title>**`; the task is the one whose record carries that `t3_thread_id`.
- `needs-me-task: <task-id>` names the task itself, after a first line `**Decision · <title>**` and before the question quoted with `> `.

A blank line and then his words follow either form.
[`bin/fm-t3-worker-reply.sh`](../bin/fm-t3-worker-reply.sh) reads the task from such a message and refuses one that names no worker or more than one.
FirstMate treats his words as captain input on that task: an answer to one of its open calls is recorded through the `captain-hold-lifecycle` skill, and anything else is acted on or passed to the worker with `bin/fm-send.sh`.

Snoozing or un-snoozing a worker's thread is the captain's own action in the fork, while archiving is FirstMate's, done when it cleans a worker up; the fork has no Settle.
Each of his two actions sends the same kind of message, headed `**Snoozed · <thread title>**` (or `Un-snoozed`), with `kept-thread: <thread-id>` and then a `thread-action:` line naming the action and, for a dated snooze, its time.
The reader prints that action after the task, and its header owns the line's exact form.
FirstMate then brings the backlog in line: a snooze with no time parks the item, one with a time schedules it to that date, and an un-snooze brings it back; the supervision instruction below owns the full rules.
A `thread-action:` line naming any other action, a settle included, is an unknown action: the reader refuses the message, exit 2, as it does a malformed one.
FirstMate's own snooze and archive calls on a thread send no message back.
The session-start supervision block of a session running as a T3 thread carries this instruction ([`supervision-protocols/t3-thread.md`](supervision-protocols/t3-thread.md)).

### Objectives

T3's Bridge tab shows the captain's high level objectives at its top.
Their source is the home's `data/high-level-objectives.md`: a heading, a short preamble, a `Last reviewed: YYYY-MM-DD` line, then one `- **Name:** text` bullet per objective.
Each [`bin/fm-t3-bridge.sh`](../bin/fm-t3-bridge.sh) `sync` pass, which the watcher runs about once a minute, builds the Bridge's list from that file, as `bin/fm-objectives.sh` reads it, and pushes it with `t3_objectives_set` only when it differs from the last list T3 accepted.
The list keeps only the bullets, each with its name in bold and its text, without the heading, the preamble, or the review line, which stays in the file and is not sent to T3.
A trailing sentence that only points at a local file, such as `Decisions so far: /path/to/decisions.md`, is left out to keep the Bridge compact.
A list past T3's 8192-character limit keeps every objective and cuts each long text instead, and the pass says so.
An absent file, or one with no bullets, clears the objectives once.
A failed push is reported and retried on the next pass, and a T3 without `t3_objectives_set` is skipped quietly.
`bin/fm-t3-mcp.mjs` (`objectives-payload` and `objectives`) owns the exact payload rules, and the T3 Code fork's `fork/README.md` owns the tool's contract; like `t3_environment_preferences_update`, it needs the full-access sign-in Firstmate already uses.

### Model routing

The Bridge also shows the home's model routing table, read-only, after the objectives.
Its source is the home's `config/crew-dispatch.json` ([Crew dispatch profiles](configuration.md#crew-dispatch-profiles-configcrew-dispatchjson)), which this feature only reads.
Each `bin/fm-t3-bridge.sh sync` pass renders it as Markdown grouped under a small heading per model family (such as Opus, Fable, Sol, or Grok), with no provider headings, the default's family first and the rest in order of first appearance.
The family is read from the model name for display only; it never affects which worker or credential is chosen.
Each entry is one distinct model, highlighted as inline code (harness · model · effort, leaving out a missing model or effort), and, on the line beneath it, the When of every route to it joined by " · ", a rule the captain approves marked so and the default reading "Default".
A rule's Why is not shown.
It pushes the table with `t3_routing_set` only when it differs from the last table T3 accepted.
A table past T3's 8192-character limit keeps every entry and cuts each long When to one shared length, and the pass says so.
A file that is absent or unreadable clears the table once, and only if one was sent before.
A file without the fields the table needs is reported on every pass and leaves the Bridge's table as it was; `bin/fm-bootstrap.sh` still owns validating the file for dispatch.
Failures, retries, and a T3 without `t3_routing_set` are handled exactly as for the objectives.
`bin/fm-t3-mcp.mjs` (`routing-payload` and `routing`) owns the exact table rules, and the T3 Code fork's `fork/README.md` owns the tool's contract.

## Restart and liveness behavior

The T3 thread id, transcript, provider binding, and Treehouse worktree outlive a server connection.
A server restart cancels in-flight runs even though the thread still exists, so a thread whose last run ended `cancelled` or `interrupted` and was not resumed reads cut, and its worker needs the steer that the [server restart](#server-restart) recovery sends.
Thread persistence alone does not prove a live agent.

`bin/backends/t3code.sh` owns one status table over the thread's V2 status, read with `t3_thread_read`:

- A thread with a pending runtime request (`pendingRequestCount`, a question or a permission approval) reads `blocked`, idle/alive, so a wait on a human is never taken for progress.
- `preparing`, `queued`, `starting`, `running`, and `waiting` (the run's post-turn drain) read busy/alive.
- `idle`, `completed`, `interrupted`, `cancelled`, and `rolled_back` read idle/alive.
- `failed` reads unknown/dead, yet it still takes a new message: the adapter alone answers `fm_backend_takes_turn_when_dead` (`bin/fm-backend.sh`) yes for it, so the steering doorbell rings a failed thread and the watcher rings its unread message instead of escalating it as an exited agent. A missing or archived thread still refuses, and no other backend takes a turn when dead.
- An archived thread with no active run, or one the verified server does not have, reads missing.
- An archived thread whose run is still draining is not proven closed, so it reads `unknown unreadable` until the run ends.
- An unreachable server, a refused gate, or a failed read reads `unknown unreadable`, which is never treated as proof that a replacement agent is safe.

<a id="server-restart"></a>

### Server restart

A T3 server restart ends every provider session it hosts at once, a Firstmate main's running as a T3 thread and every worker's, with their background commands and waits.
T3 owns the restart event, and the [T3 Code fork](https://github.com/dascapytal1559/t3code)'s `fork/README.md` owns what it promises:

- **Restart identity.** `t3_restart_status` reports `serverStartedAt`, an ISO time set once per server process, which `bin/fm-t3-mcp.mjs status` passes on.
  It works for a remote origin too; a T3 without the tool has no identity, so no restart is detected there.
- **The note.** After each start T3 sends every pinned coordinator one message opening with `The T3 server restarted at <serverStartedAt>.`, naming the crew whose runs were cut and asking it to run its session-start steps again, which for Firstmate is `bin/fm-session-start.sh`.
  It heads T3's resume when T3 resumes the coordinator's own cut turn, and otherwise comes on its own, queued behind a busy turn.
- **Continuation.** On by default (`continueThreadsAfterServerUpdate`), T3 resumes a run it cut mid-turn where it can, and wakes an idle worker whose background wait it was marked to wait on (`t3_background_wait`, or a subagent or background task); an unmarked shell wait wakes nobody.
  Turned off, T3 resumes nothing and sends nothing, but `serverStartedAt` still changes.

A worker's long command started with [`bin/fm-job.sh`](../bin/fm-job.sh), such as a broad test sweep, is outside all of this: it runs in its own session reparented to init, so a restart does not stop it.
Its result reaches the worker as a steering-inbox record that the watcher sends once the job ends, so a result that lands while T3 is down waits in the record and its doorbell starts the worker's next turn.
Generated briefs tell workers to run any command longer than a few minutes this way and then watch it with `fm-job.sh follow`, so T3 shows the command and its output and the worker reads as working for a short test.
A follow ends by itself after `FM_JOB_FOLLOW_MAX` seconds (default 540) when the job is still running: it says so and exits 75 without marking the result delivered, the worker declares the wait with a `paused:` line and ends its turn, and the watcher's result record starts its next turn when the job ends.
A restart cuts only a follow: the job keeps running and its result still reaches the worker, and a worker whose cut turn T3 did not resume gets the recovery steer below, which tells it to re-attach with `--from-end` while the job still runs.
Firstmate's own long command, such as a desktop or phone build, runs the same way with `fm-job.sh start --firstmate`, because a restart or a new session stops everything Firstmate's session started; its end, or its loss when its runner is gone, reaches Firstmate as a wake on the watcher's next cycle, and the session start lists it while it runs.
A follow is a running turn, so a restart staged to wait for an idle fleet, and T3's clean restart, wait for it to end, which the bound caps at about nine minutes; `bin/fm-fleet-idle.sh` leaves out only the job's own processes, so a worker waiting on a job with its turn ended reads idle at once.

What T3 cannot see is Firstmate's durable record: a worker's last `working:` or `paused:` line still reads as current after the session behind it ended.
[`bin/fm-t3-restart.sh`](../bin/fm-t3-restart.sh) `recover`, run by the locked session start in a home with `config/t3code-token`, reconciles exactly that.

- **Pinning.** Every `recover` pins the home's own thread (the one the away daemon would find) as its project's coordinator where the server advertises `coordinatorRestartNote`, so the note reaches it after every start, even one that cut no crew run.
  The note is an ordinary user turn, not Firstmate operational input, so a main follows it whatever agent runs it, and Firstmate adds no hook of its own on the main.
  On the fork a pinned coordinator's notification-started turns end without an alert; the [T3 thread protocol](supervision-protocols/t3-thread.md), rendered into the session-start block of a main running as a T3 thread, owns when such a turn asks to alert.
- **Recovery.** When `serverStartedAt` differs from the one the home last handled, `recover` reads the thread status of every ship or scout whose current claim is `working:`, `paused:`, or nothing yet, through the adapter's [status table](#restart-and-liveness-behavior).
  Only a worker whose turn T3 shows as cut off and not picked up again (the `interrupted` word: cancelled, interrupted, or rolled back) gets one recovery steer through `fm-send.sh`, whose doorbell reopens the idle session, and the digest lists it under `T3 RESTART`.
  Every other worker is left asleep with its last status line still trusted: a run T3 resumed or woke no longer reads cut, a failed run belongs to [usage-limit handling](#usage-limit-stops), and an idle worker that lost nothing, such as one waiting on the captain, on Firstmate, or on a detached job, has nothing to check.
  This is what T3 itself does after a restart, which leaves every thread asleep except the runs it cut and the workers whose marked wait it cut.
  An archived or missing thread is reported rather than rung, and a thread that cannot be read leaves the restart unrecorded, so the next session start retries.
  Workers with an open decision, a captain-held wait, or a terminal line are not looked at.
  A worker stopped by hand reads cut too, so one whose last line still says `working:` is steered at the next restart.
  Two cases are left for later, both a worker that ended its turn normally on a background wait the restart killed, so its thread reads idle rather than cut: one it never marked with `t3_background_wait`, which T3 records but wakes nobody for, and, with continuation off, a marked one too, since T3 then wakes nobody at all.
  Either worker is found by the watcher's recheck at its declared `until`, else within its four-hour wait cadence.
- **Untrusted claims.** Until a steered worker appends a new status line, its earlier pause is no longer a declared wait for the watcher or the away daemon, and `fm-crew-state.sh` reports its earlier `working:` or `paused:` claim as unknown, so the ordinary stale handling applies instead of the four-hour pause cadence.
  A worker whose steer was not recorded, and that a later `recover` leaves asleep because its thread no longer reads cut, has its claim trusted again.
- **Work held for the restart.** A step only a newly installed build can take, such as a setting the running build does not know, is a backlog item held for later with a reason starting `After the T3 restart` (a `future` hold, [`bin/fm-hold-count-lib.sh`](../bin/fm-hold-count-lib.sh)'s `t3-restart` count).
  The same `recover` names each such open item under `T3 RESTART`, so the session that starts after the install is the one told to check the running build and do it, with no session having to remember it.
- **Continuation off.** Nothing wakes the main until the captain next writes to it, when the harness's own [session-start path](sessionstart-nudge.md) applies; the session start it then runs still finds the restart from `serverStartedAt` and steers each worker whose run was cut, since T3 resumed none of them, and leaves the idle ones asleep, including a worker whose marked background wait the restart killed, which waits for its paused `until` or the four-hour wait cadence.

<a id="clean-restart"></a>

### Clean restart

A restart Firstmate causes itself, such as installing a new T3 build, waits until no turn anywhere would be cut, FirstMate's own included.
[`bin/fm-fleet-idle.sh`](../bin/fm-fleet-idle.sh) counts only this home's workers, so on its own it can restart T3 in the middle of the main's reply.
[`bin/fm-t3-restart-request.sh`](../bin/fm-t3-restart-request.sh) closes that gap through the T3 Code fork's restart registry:

1. Once no worker is busy, `drain` requests the restart with a reason naming the build, so T3 shows the captain a notice that it will restart, holds every new message, and lets running turns finish.
   The request names the latest landed task's thread as [where the work comes from](#where-work-comes-from), where T3's restart request declares `fromThread`, so the restart note's turn counts where that work counts.
2. It returns 0 only when T3 reports drained, every turn finished, and the caller then restarts T3; the server start releases the held messages in order.
3. When T3 has not drained within `--within` seconds, `drain` cancels the request, which releases the held messages, and reports it.
   A signal cancels it the same way, as when its watch is retired or replaced by a newer build, or its action times out.
4. A request the captain cancels from T3's notice, one replaced by another reason, or a T3 that restarted on its own means no restart.
   Another reason's pending request is never requested over or cancelled.

The usual shape is a [fleet-idle watch](configuration.md#process-to-event-sources-stateprocevent) whose action runs `drain` and then the restart, with the watch's `--action-timeout` above `--within`:

```sh
bin/fm-procevent-when.sh arm <name> --on-worker-event --interval 60 --stable 1 --action-timeout 2400 \
  --condition "$PWD/bin/fm-fleet-idle.sh" -q --action <script that runs drain, then restarts T3>...
```

Inside that script, run `bin/fm-t3-restart-request.sh drain --reason "<reason>" --within 1800` and restart T3 only on exit 0.
If the restart then cannot happen, the script runs `bin/fm-t3-restart-request.sh cancel --reason "<reason>"`, because a drained request keeps holding messages until a server start.
The script's header owns its exit codes and the reason and adoption rules; `bin/fm-t3-mcp.mjs` `restart-status`, `restart-request`, and `restart-cancel` own the registry calls.

### Fresh session with /clear

T3 Code's `/clear` keeps the Firstmate thread and starts the next message in a fresh agent session, so the captain sees one chat with a divider while the new session starts with no earlier context except a pointer, in its start digest, at the previous session's saved dialog in the [dialog mirror](supervision-host.md#the-dialog-mirror).
The thread id does not change, so records keyed by it stay valid.
Run `/stow` first when the session holds anything worth keeping; `/clear` itself saves nothing.

1. With the next message, T3 releases the old session and ends the agent's process: SIGTERM about 2 s later, SIGKILL 5 s after that.
   Nothing releases the session lock, and the Stop hook may fire once on the way out.
   A hook that fires once the process is gone arms nothing and moves no lock, whether that is before or after the new session starts.
2. The [T3 Code fork](https://github.com/dascapytal1559/t3code)'s Claude adapter waits for that exit before the new session opens.
   Upstream T3 Code does not wait, so there a new session can start beside the old process and come up read-only.
   Its read-only digest then says the previous session on this thread is still running and names the remedy: end that process, whose unacknowledged wakes stay queued, and run session start again.
3. The new process takes the helm through the ordinary session start.
   `bin/fm-lock.sh` reclaims the dead holder's lock, so the session does not come up read-only, and it writes the same thread id to `state/t3-main-thread`.
   The T3 server has not restarted, so `bin/fm-t3-restart.sh recover` steers no worker.
4. Wakes queued during the swap, and any the old session drained but had not acknowledged when it was stopped, stay durable and reach the new session in its digest.
   Claude ends a running Stop hook, its arm, and its watcher with the session ([dated evidence](verification/runtime-backends.md#fresh-session-swap-on-real-claude)), so the new session's first Stop starts the one cycle, and it attaches instead if a watcher did outlive the old session.
   A watcher that died leaves one recovery notice, in the digest or as a wake after that first Stop, which the new session acknowledges like any other.

A startup check from the old session that is still running can refuse the lock for up to its two-minute bound, which needs a `/clear` within two minutes of the previous session's start.

The main's credential guard in the same PreToolUse hook denies a Read or Grep of `config/t3code-token`, a Grep over `config/`, and a shell command that would print the file or a glob over `config/`, so the full-access credential stays out of the main thread's transcript; it guards against a mistake, not a determined reader.
A shell command that is one search listing file names or counting matches (`grep -l`, `-L`, `-c` or `-q`, `rg -l`, `--count` or `--files`) passes, since it cannot print the credential, when the search uses only options known to change nothing but which files match, sends output nowhere but `/dev/null` or another descriptor, and is at most piped to exactly `wc -l` or `head -<n>`; any other shape, such as a second command, a subshell or a longer pipe, keeps the refusal.
Any other option keeps the refusal, since some, such as `--json` or ugrep's `--format`, print matched lines even beside `-l`; [`bin/fm-t3-token-command-policy.mjs`](../bin/fm-t3-token-command-policy.mjs) owns that decision.
A glob character counts only inside the `config/` path word itself, so a bracket after a named file, such as a Python subscript, is not a glob.

Inspect a failed worker's thread error before sending a new turn through its normal steer path, which rings a failed thread like any other.
A new turn continues the same driver and transcript; `fm-control.sh relaunch` remains refused.
Automatic secondmate recovery treats a failed run the same way: the thread is still readable, so recovery resumes it in place with one recovery turn instead of archiving it and launching a second thread, and the relaunch ledger bounds repeats.
That turn tells the secondmate to re-read its `AGENTS.md` and config first, and startup still delivers its queued config re-read retries, because a resumed conversation does not re-read on its own the way a fresh launch does.
A secondmate thread that reads missing is closed again through the idempotent archive before a replacement thread is launched, and when that close cannot be proven the thread and its record stay as recorded and nothing is spawned; other backends keep their existing best-effort close ([`bin/fm-secondmate-liveness-lib.sh`](../bin/fm-secondmate-liveness-lib.sh)).
Teardown still requires a proven archive before returning the worktree.

<a id="usage-limit-stops"></a>

### Usage-limit stops

A worker whose run fails on a provider usage limit reads failed like any other failure, so the watcher classifies the run once, on the first sight of the stopped thread's quiet screen ([`bin/fm-t3-mcp.mjs`](../bin/fm-t3-mcp.mjs) `limit` owns the evidence order).
T3's typed failure fields decide when the thread read carries them; the MCP thread detail omits them today, so the run's error item titled "Usage limit reached" decides, and Claude's usage-limit notice id adds the limit window and reset time.
A usage-limit stop is written to the task's record `state/<task>.usage-limit` ([`bin/fm-usage-limit-lib.sh`](../bin/fm-usage-limit-lib.sh) owns its fields) and raised as one `check: usage-limit:` wake per failed run, naming the account, the window, and the reset time, in place of the stale wake; any other failure keeps the ordinary stale path.
A check wake is never the supervision session's while the captain is present, so it reaches firstmate.

[`bin/fm-usage-limit.sh`](../bin/fm-usage-limit.sh) acts on it, and its header owns the commands and exit codes:

- `move <task> [--instance <instance>]` rebinds the stopped thread to another provider instance at once, through `t3_thread_configure` with the thread's own model and options, refused unless T3's catalog shows the target runs the same driver and offers that model and every option value, effort included.
  It reads the binding back before it records the move in the task's record, then sends the continuation through the ordinary steer.
  With no `--instance` the instance comes from the captain's account order: when the worker is still on the account it stopped on and that account has a [reset carve-out](configuration.md#reset-carve-outs-configreset-carve-outs) that allows a reset, nothing moves, as that reset is applied instead; a task started for a [purpose](configuration.md#worker-sizing-configworker-sizingjson) never moves off its fixed account, so nothing moves and the purpose, its account and the soonest reset known for it are named for the captain; otherwise worker sizing picks among the other accounts as for a new start, and when none has room nothing moves and the soonest reset is named for the captain.
  `--instance` is firstmate's explicit choice, such as Codex where the work suits it; a moved worker stays on its new instance.
- `resume <instance>` rings every worker recorded as stopped on that instance and not moved since, for an account reset early, by the captain or by firstmate under a carve-out; no reset is detected automatically.

Configure first and message second matters: a message to the old binding restarts the run on the exhausted account.
Between Claude instances with separate logins, T3 starts a new provider session and hands the conversation over as a trimmed selection, without the old session's reasoning.
T3's own "Resume after usage limits" setting (Settings, Threads) resumes a stop at its recorded reset time and is the backstop when no instance has room; any new message cancels its pending continuation.

## Push events and polling fallback

T3 accepts an `mcp-client` session only on `/mcp`, so its WebSocket event stream is not available to this credential.
`t3_thread_wait` is itself event-driven on T3's stored run updates, so the watcher's push splice uses it instead: each cycle makes one bounded `fm-t3-mcp.mjs watch` call across the recorded T3 workers.
A new or changed set of pending requests is escalated at once, once per set, as a `blocked` wake that names the question ids and any permission approvals.
On the T3 Code fork, whose `t3_thread_wait` declares `settleOnPendingRequest`, each run wait also ends the moment a question or approval appears that the call has not already seen, and carries the thread's pending requests, so it raises the same wake within tens of milliseconds with no extra read and no server load while workers sit idle.
Firstmate requires the fork and keeps no polling substitute: on a T3 without that argument, and for a thread whose run starts after the call began, a new request is first seen by the next call's opening read, within the poll interval, and `fm-t3-mcp.mjs status` warns (`pendingRequestPush:false`).
On a T3 whose `orchestrator_capabilities` advertises the `approvalResponses` feature, the pending-request list names each approval by request id in its `approvals` array, and the wake carries its kind, command or file, the provider's reason, and its `override` (`provider_check` or `ask_rule`).
On an earlier T3 each approval is identified by its `approval_request` activity item, which T3 holds at status `waiting` until it is answered, among the thread's last 100 items, so an approval answered and replaced by another before the next cycle is a new set ([source evidence](verification/runtime-backends.md#permission-approvals-in-the-activity-view)).
Otherwise the call waits on each thread's exact active run and returns as soon as one turns terminal, so the poll loop reconciles that turn without waiting out its interval; with no active run it sleeps the interval instead of re-arming.
The poll loop, its wedge timer, and the `FM_BUSY_TURN_MAX_SECS` bound on a running thread remain the backstop, and a server the call cannot read drops the cycle to plain polling.
Secondmate threads stay off the splice, as on Herdr.
In a home that also records Herdr or Rex workers, that backend keeps the push wait, so adding a T3 task never slows Herdr or Rex escalation.
Each such cycle first reads the T3 workers' pending requests once without waiting (`watch --timeout-ms 0`), so a T3 question or approval still wakes firstmate within the poll interval with the same detail, escalated once per set; only a T3 run's end then waits for the poll loop.

Read and answer a worker's pending questions with [`bin/fm-t3-answer.sh`](../bin/fm-t3-answer.sh), which uses T3's pending-request tools (see the [capability gate](#capability-gate) for the two generations).
Its listing also shows each answerable approval, and [`bin/fm-t3-approve.sh`](../bin/fm-t3-approve.sh) allows or denies one through the same tool, as T3 Code's own buttons do, recording the decision in the task's durable record.
Firstmate decides every approval itself under the `stuck-crewmate-recovery` skill's T3 permission approvals policy, so the captain never answers one in a worker's thread.
A T3 without `approvalResponses` lists and answers questions only: the approval is surfaced as a count, the helper refuses, and firstmate interrupts and steers the worker instead.

<a id="away-mode"></a>

## Away-mode supervisor support

The away daemon can supervise a captain that runs inside a T3 thread.
[`configuration.md`](configuration.md#away-mode-supervisor-backend-fm_supervisor_backend--fm_supervisor_target) owns discovery precedence and the explicit-selection and credential prerequisites.
T3 puts the thread's id in the agent's environment as `T3CODE_THREAD_ID`, which session start records in `state/t3-main-thread`, but away-mode discovery does not read it: eligible discovery matches this home's real path to a live project's `workspaceRoot`, lists its threads with an active run through every `t3_thread_list` page, and selects the one unarchived thread with no worktree of its own.
A forked conversation counts; a delegated subagent does not.
Multiple matching threads print an ambiguity diagnostic naming their ids and fall through to the legacy tmux fallback, as do no matches or an unreachable server.
Resolve ambiguity by explicitly setting both `FM_SUPERVISOR_BACKEND=t3code` and `FM_SUPERVISOR_TARGET` to the intended thread id.
Injection is a `t3_thread_send` only into a settled supervisor thread, one the [thread status table](#restart-and-liveness-behavior) reads idle/alive with no pending request; any other row, including `blocked` and an unreadable thread, defers the digest exactly as a busy pane does on every other backend.
An unknown native busy verdict defers new-turn delivery but does not prove that work resumed.
Away housekeeping keeps an overdue stale alert pending and buffers one possible-wedge report while the verdict remains unknown, including a failed run or a transient thread-read failure.
Within the same away session, delivered warnings stay suppressed while the same unknown condition persists.
The [stale-artifact lifecycle](../.agents/skills/afk/SKILL.md#stale-artifact-lifecycle) owns session-boundary cleanup and recheck-window resets.
Refreshing a live daemon preserves the queue and episode markers; a failed start restores the previous queue and episode markers.
Confirmed busy activity, a missing thread, or an idle verdict after the unknown condition was reported clears the stale and reported markers without another report, so a later unknown condition can report again.
Declared external-wait rechecks also survive native uncertainty; the worker's declaration still controls their cadence.
`stale_window_is_busy` and `housekeeping` in `bin/fm-supervise-daemon.sh` own stale tracking; `fm_afk_clear_stale_artifacts` in `bin/fm-afk-start.sh` and the launcher in `bin/fm-afk-launch.sh` own queue discard and startup rollback.
`tests/fm-backend-t3code.test.sh` covers retention, deduplication, and re-arming across native restart.
Only `bin/fm-afk-launch.sh start-native` launches the daemon here, as the captain's own tracked background job; `start` refuses because T3 hosts no terminal to create.
A secondmate spawned on this backend carries its supervisor backend in its environment, and its own daemon finds its thread by home.

## Switching back to Herdr

Write `herdr` to `config/backend` and every new spawn uses the Herdr backend again.
In-flight tasks keep the backend recorded in their own `state/<id>.meta`, so they are supervised and torn down through T3 Code until they finish.

## Moving a task from the pre-V2 transport

A home that used the earlier HTTP dispatch transport needs the `/mcp` credential first: run the [sign-in](#sign-in), which replaces the old bearer in `config/t3code-token`.
Keep each task's recorded thread id and use normal steering and teardown after sign-in; [`verification/runtime-backends.md`](verification/runtime-backends.md#adapter-wiring-on-linux) records the pre-V2 thread-read evidence.
If a task's thread no longer reads back, release the task by hand:

1. Archive the task's thread in T3 Code and satisfy the [cleanup proof above](#current-lifecycle-and-safety) before releasing its worktree or home.
2. For a worker, remove `.claude/settings.local.json` from the worktree.
   For a secondmate, release its own tasks in this same order, then remove the `config/t3code-token` symlink before releasing the home.
3. For a worker, return its slot with `treehouse return --force <worktree>` from its project.
   A secondmate has no separate task worktree, but its home may itself be leased: preserve its durable records and unlanded work, then return a pooled home with `treehouse return --force <home>` from the Firstmate code root, or remove a standalone home by hand.
   Remove its line from the parent's `data/secondmates.md`.
4. Remove the task record, `state/<id>.meta`, and its other `state/<id>.*` files.

## Active limits

- T3 Code remains experimental; its harnesses are the [adapter table](#provider-instances-and-models), and every harness needs a T3 with per-thread environment and instructions ([thread channels required](#thread-channels-required)).
  `claude`, `codex`, and `pi` have dated live evidence of a FirstMate spawn on this backend, and `grok` of its catalog selection and one T3 thread on the `grok-build` instance ([`verification/runtime-backends.md`](verification/runtime-backends.md#t3-code)); the other rows are covered by the portable suites only.
- T3 starts every agent at `full-access` with its provider instance's account and environment, so a spawn refuses any posture setting that asks for less (`config/claude-permission-mode` other than `bypass`, `config/codex-approval-mode=approve-for-me`, or `config/codex-permission-mode=restricted`), `config/launch-env-allowlist`, `config/crew-exclude-tools`, a worker account pin, and a raw launch command; select the account through `config/t3code-instances` instead.
- T3 owns the Claude provider command, so Firstmate cannot add its command-line prompt-suggestion, feedback-draft, or attribution controls; configure equivalent provider-instance settings in T3 when those policies are required.
  Unless `config/keep-ai-trailers` is present, the thread's environment selects Firstmate's Git commit hook to strip known AI trailers, including on T3 workers.
- T3 also owns the Codex provider command, so Firstmate cannot apply the pane-backed worker's hook-disable or turn-end notify options.
  Firstmate's pane-backed hook-trust workaround therefore does not apply; supervision uses T3's [thread status table](#restart-and-liveness-behavior).
- `fm-control.sh exit` is refused because the V2 `/mcp` tools have no session stop, and `relaunch` is refused because a thread keeps its conversation, so no fresh agent can replace it.
- The WebSocket event stream is not available to an `mcp-client` credential; the [run wait](#push-events-and-polling-fallback) stands in for it.
- A permission approval can be answered through `/mcp` only on a T3 that advertises `approvalResponses`; elsewhere firstmate interrupts and steers the worker instead.
- Request-id deduplication holds within one T3 auth session only: every sign-in starts a new session, so resending an unconfirmed send, or retrying a frozen away-mode digest, after the captain signs in again can deliver it twice; verify such a message in T3 Code first.
- Shell typing and Ctrl-U are unsupported; runtime Escape and Ctrl-C still interrupt the turn.
- A Firstmate main session in a T3 thread is verified only for Claude; a Codex supervisor has no away mode on this backend because it has no tracked background tool for `start-native`, and T3 has no terminal for `start` to create.
- An [origin reference](#where-work-comes-from) is recorded only for a command an agent runs inside a T3 thread on the same machine; a remote secondmate's steer records none.
- T3 checkpoints each turn as hidden refs under `refs/t3/orchestration-v2/checkpoints/` in the project clone; they are never pushed and do not affect the landed-work test.

## Regression entry points

```sh
bin/fm-test-run.sh tests/fm-t3-mcp.test.sh tests/fm-backend-t3code.test.sh tests/fm-t3-crew-status.test.sh tests/fm-t3-bridge.test.sh tests/fm-t3-worker-reply.test.sh tests/fm-t3-restart-request.test.sh
bin/fm-test-run.sh tests/fm-backend.test.sh tests/fm-daemon.test.sh tests/fm-control.test.sh
bin/fm-test-run.sh tests/fm-t3-clear-session.test.sh
FM_CONFIG_OVERRIDE=<home>/config bin/fm-test-run.sh tests/fm-backend-t3code-live-e2e.test.sh
FM_T3CODE_PR_TOOLS_LIVE=1 FM_CONFIG_OVERRIDE=<home>/config bin/fm-test-run.sh tests/fm-backend-t3code-pr-tools-live-e2e.test.sh
```

The portable entry points cover the T3 adapter against a [fake `/mcp` server](../tests/t3-fake-server.mjs) and fake Treehouse, plus the shared backend, daemon, and control behavior.
`tests/fm-t3-clear-session.test.sh` runs the [`/clear`](#fresh-session-with-clear) swap with real processes: a real SIGTERM, the real session start, Stop hook, host or arm, and watcher.
The live guard spends no model tokens and changes nothing on the server: it checks the gate, the project catalog, and a typed missing-thread read against the server the configured credential names, and skips cleanly without one.
Set `FM_T3CODE_LIVE_E2E=0` to disable it or `FM_T3CODE_LIVE_E2E=1` to require it; the shared `FM_LIVE` override also applies.
The pull-request-tool guard is opt-in because it spends model tokens: it launches one scratch Claude thread that links, lists, and unlinks an old merged PR, and archives that thread afterwards.
[`verification/runtime-backends.md`](verification/runtime-backends.md#t3-code) records the dated live results.
