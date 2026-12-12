## About this fork

This fork and [the T3 Code fork](https://github.com/dascapytal1559/t3code) ship together as one bundle: use both.

A fork of [kunchenguid/firstmate](https://github.com/kunchenguid/firstmate) that regularly merges upstream's `main`.
Upstream can run workers in T3 Code as an experimental backend; with the T3 Code fork, this fork makes T3 Code FirstMate's home:

- [Instant hand-over](FORK.md#instant-hand-over): a worker's finish reaches FirstMate in seconds, not about 38 s.
- [Any agent as a worker](FORK.md#any-agent-as-a-worker): any T3 Code agent can be a worker, not only Claude and Codex; stock T3 Code is no longer supported.
- [Workers listed as crew](FORK.md#workers-listed-as-crew): T3 Code lists each worker under the FirstMate that started it.
- [Readable titles](FORK.md#readable-titles): worker cards name the project and the task, not `fm-` ids.
- [Full access and a clean stop](FORK.md#full-access-and-a-clean-stop): workers run at full access (upstream's), and cleanup stops what they started, except a command still running, which it names and holds.
- [Approvals at once](FORK.md#approvals-at-once): a question or approval reaches FirstMate at once, and FirstMate can answer the approval itself.
- [Routing table on the Bridge](FORK.md#routing-table-on-the-bridge): T3's Bridge tab shows which model FirstMate picks for each kind of task.
- [Card status](FORK.md#card-status): a worker's card says who moves next.
- [Reply on a worker's thread](FORK.md#reply-on-a-workers-thread): a reply or snooze on a worker's thread reaches FirstMate as the captain's input on that task.
- [Restart recovery](FORK.md#restart-recovery): FirstMate's own session runs in T3 Code, and it and its workers recover after a T3 restart.
- [A usage limit never stops the work](FORK.md#a-usage-limit-never-stops-the-work): a worker stopped by an account's usage limit moves to another account at once, same conversation.
- [Clean T3 restarts](FORK.md#clean-t3-restarts): a new T3 build installs only once every running turn has finished.
- [Long commands survive restarts](FORK.md#long-commands-survive-restarts): a worker's long test run or build survives a T3 restart.
- [Fresh sessions take over](FORK.md#fresh-sessions-take-over): after `/clear`, the new FirstMate session takes over the same thread.
- [Auto clearing on a notification](FORK.md#auto-clearing-on-a-notification): a worker's notification starts FirstMate fresh instead of reloading a cold, expensive session.
- [Quiet session starts](FORK.md#quiet-session-starts): a new FirstMate session costs no empty follow-up turn, and nothing shown at startup counts as seen until FirstMate reads the queue itself.
- [Nightly clear check](FORK.md#nightly-clear-check): a nightly check lists every clear of FirstMate's session and flags one that may have lost the thread.
- [Nightly usage-labels check](FORK.md#nightly-usage-labels-check): a nightly check raises one backlog item when any of the day's T3 Code usage has no phone or computer label.
- [Pointer to the previous dialog](FORK.md#pointer-to-the-previous-dialog): a fresh FirstMate session is told where the previous conversation is saved.
- [Antigravity main in T3 Code](FORK.md#antigravity-main-in-t3-code): FirstMate's own session can run on Antigravity in a T3 Code thread, with turns that end and supervision between them.
- [Alerts only when needed](FORK.md#alerts-only-when-needed): a turn nobody typed into sounds only when it needs the captain.
- [Work records its cause](FORK.md#work-records-its-cause): each worker, steer, note, and wake names the T3 thread it comes from, for T3's phone and computer split.
- [Live thread on record](FORK.md#live-thread-on-record): anything that must reach FirstMate can find its live T3 thread.
- [Credential guard](FORK.md#credential-guard): FirstMate's own session cannot read the T3 password file.
- [Current T3 releases](FORK.md#current-t3-releases): uses T3 Code 0.1.3's tool names, which the T3 Code fork serves, and nothing older.
- [Telemetry warning](FORK.md#telemetry-warning): warns only when T3 telemetry is on or unreadable.

Outside T3 Code:

- [Priorities and objectives](FORK.md#priorities-and-objectives): every check-in opens with this home's priorities and high level objectives.
- [Ideas in the backlog](FORK.md#ideas-in-the-backlog): the backlog keeps ideas the captain may pick up apart from work, never dispatched.
- [Parked pile](FORK.md#parked-pile): what the captain parks has no date, is never started or brought up, and comes back exactly as it was when he asks.
- ["When no worker is running"](FORK.md#when-no-worker-is-running): "do X when the fleet goes idle" fires the moment the last worker's turn ends.
- [Overdue items wake FirstMate](FORK.md#overdue-items-wake-firstmate): a queued item whose date passes with nobody starting it wakes FirstMate once.
- [No CI by default](FORK.md#no-ci-by-default): no-mistakes runs here do not wait for CI, and clones inherit that.
- [Live review boards](FORK.md#live-review-boards): a worker's review board passes on each message the captain sends at once, and the worker says "got it" right away.
- [Designed review boards](FORK.md#designed-review-boards): a worker's review board is designed for its own subject, in day and night and at phone width, from one short guide.
- [Documents written together](FORK.md#documents-written-together): the captain and a worker write one Markdown document live in a Lavish page, and the worker's edits wait there for him to keep or undo.
- [Review boards in one tab group](FORK.md#review-boards-in-one-tab-group): the captain's open review boards stay in one Chrome tab group that syncs to his phone, opened in the background and closed once they end.
- [Local midnight](FORK.md#local-midnight): a decision put off to a date returns at the start of that day where the captain is.
- [Quick report list](FORK.md#quick-report-list): Bearings lists past reports in one pass, a fraction of a second instead of seconds on a home with a thousand reports.
- [Reported landings](FORK.md#reported-landings): a `local-only` ready report names its commit and exactly that commit lands, stage after stage, with no stored record to go stale.
- [Going live is one step](FORK.md#going-live-is-one-step): one command after every landing updates the captain's own copy and makes the work live, and cleanup waits for it.
- [Phone screen check](FORK.md#phone-screen-check): a phone-screen change lands only once its before-and-after pictures are taken and every change in them is marked meant, and each night names what changed that no task marked.
- [Module contract gauges](FORK.md#module-contract-gauges): each night the morning briefing carries the life archive's four module-contract gauges, and every week is kept for a chart of the trend.
- [Trusted review wakes](FORK.md#trusted-review-wakes): a worker parked on review restarts only for review activity from trusted people.
- [Codex efforts](FORK.md#codex-efforts): a Codex model's efforts come from Codex's own catalog, not a model name.
- [Fable quota floor](FORK.md#fable-quota-floor): a Fable worker never starts on a Claude account nearly out of its allowance.
- [Sized worker starts](FORK.md#sized-worker-starts): each Claude worker is sized against every account's quota and starts where it fits, or waits for the soonest reset.
- [Ranking by the week](FORK.md#ranking-by-the-week): accounts and models are ranked by the weekly allowance most at risk of being thrown away at its reset, weighted toward the reset and taken at each scope's tightest week, never by an untouched 5-hour window, with figures T3 could not read again ranked last.
- [Supply-chain checks](FORK.md#supply-chain-checks): a new library gets a first look, dependencies are scanned nightly for advisories and malware, remote MCP servers are watched for changes, and every finding goes in one security log.
- [Worker kill guard](FORK.md#worker-kill-guard): a worker stops only the processes it started, by their recorded pid, never by name, pattern or broadcast.
- [X posts without page readers](FORK.md#x-posts-without-page-readers): a page reader sent to an X post, which always refuses it, is stopped and told what to use instead.
- [Shared preferences](FORK.md#shared-preferences): the captain's way of working travels with the fork, read by FirstMate and every worker.
- [Rules changed from upstream](FORK.md#rules-changed-from-upstream): seven of upstream's standing rules read differently here.
- [Overnight starts](FORK.md#overnight-starts): the away worker limit counts only working workers and is a fixed number per home, a start it refuses runs by itself once a worker stops, and nightly upstream merges land overnight; a start dropped at its deadline is named, with why.
- [The night starts in one call](FORK.md#the-night-starts-in-one-call): one command at bedtime starts every planned review, upstream sync and scout, and says what it could not start.
- [Inbox notes stay in view](FORK.md#inbox-notes-stay-in-view): an inbox note nobody has acknowledged is listed with its age at every queue read and session start.
- [Follow-up replies to an inbox note](FORK.md#follow-up-replies-to-an-inbox-note): FirstMate can answer an inbox note more than once, so whoever sent it reads each update in order.
- [The night's journal reaches main](FORK.md#the-nights-journal-reaches-main): the overnight supervisor hands the main session's own work back to it at once, finished work to land in a project that lands without asking included, the night's journal joins the away words, and a home can keep a turn from ending until its own check passes.
- [A lean contract](FORK.md#a-lean-contract): each session starts with less to read, a rule that binds at one moment loads at that moment, and a Claude home's session start is a short summary.
- [Rule changes checked on the way in](FORK.md#rule-changes-checked-on-the-way-in): a change to one of the captain's rule files is refused until the rules runbook is loaded, for FirstMate and its Claude workers alike.
- [Switch-ons land with the work](FORK.md#switch-ons-land-with-the-work): every ready report names the rule-file changes its worker proposed, and the work lands only once each one is applied.
- [The reviewed line](FORK.md#the-reviewed-line): work lands at once and reaches the cloud only through a reviewed line that one script moves to the exact commit a review read in full, joins to main by a merge, and publishes.

Details and pictures: [FORK.md](FORK.md). The rest of this README is upstream's.

<h1 align="center">firstmate</h1>
<p align="center">
  <a
    href="https://img.shields.io/badge/platform-macOS%20%7C%20Linux-blue?style=flat-square"
    ><img
      alt="Platform"
      src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux-blue?style=flat-square"
  /></a>
  <a href="https://x.com/kunchenguid"
    ><img
      alt="X"
      src="https://img.shields.io/badge/X-@kunchenguid-black?style=flat-square"
  /></a>
  <a href="https://discord.gg/Wsy2NpnZDu"
    ><img
      alt="Discord"
      src="https://img.shields.io/discord/1439901831038763092?style=flat-square&label=discord"
  /></a>
</p>

<h3 align="center">Talk to one agent. Ship with a crew.</h3>

<p align="center">
  <img alt="firstmate - talk to one agent, ship with a crew" src="assets/banner.png" width="100%" />
</p>

## What it is

You can run one coding agent easily.
But the moment you want three project tasks done in parallel - fixes, investigations, plans, audits - you become a tab-juggler: babysitting sessions, copy-pasting context between repos, forgetting which terminal had the failing test.

firstmate flips the model.
You talk to a single agent - the first mate - and it runs the crew for you: spawning autonomous agents in a visible session backend, giving each a clean git worktree, supervising them to completion, and handing you finished PRs, approved local merges, or standalone investigation reports.
For larger fleets, you can opt in to persistent secondmates: second mates that are still ordinary direct reports, but run from their own isolated firstmate homes on this machine or another SSH-reachable host.

firstmate is not a model, not a harness, not a skill, not an MCP server, and not a CLI.
firstmate is an agent distro for running a crew of agents.
An agent distro is a portable directory of instructions, skills, tooling, policies, and state conventions that turns a general-purpose agent into a specialized one.
There is no app to install: the cloned repo is the distro - `AGENTS.md`, bundled firstmate skills, and helper scripts that any terminal coding agent can follow.
Launching a supported harness inside it for your primary session instantiates your first mate - and makes you the captain.

## Features

- **One liaison** - you talk only to the first mate; it dispatches, supervises, escalates only real decisions, and reports plain outcomes.
- **A visible crew** - every crewmate works in its own tmux window or Herdr tab, or in an experimental Zellij tab, experimental cmux workspace, experimental Tern block, experimental Orca terminal, or experimental T3 Code thread you can watch or interact with; the first mate reconciles.
- **Disposable worktrees** - each task runs in a clean [treehouse](https://github.com/kunchenguid/treehouse) git worktree, or an Orca-managed worktree when `backend=orca`, so parallel work on one repo never collides.
- **Two task shapes** - ship tasks deliver authorized changes; scout tasks leave standalone investigation reports when the intake contract warrants separate research.
- **Explicit project modes** - each project ships via `no-mistakes`, `direct-PR`, or `local-only`, with an optional `+yolo` merge-autonomy flag, an optional `branch=<prefix>` override for the default `fm/` ship-branch prefix, and an optional `forge=gerrit` binding under which the worker publishes a Gerrit change instead of opening a pull request, plus an optional `pr=manual` token under which the worker writes the PR title and body instead of the pipeline.
- **Self-repo boundary** - a home runs as firstmate user/operator by default, so a firstmate bug is diagnosed and patched locally but never pushed, PRed, issued, commented, or forked upstream on its own; publishing to firstmate's own repository needs the `config/firstmate-role` maintainer opt-in or a per-task captain consent ([schema](docs/configuration.md#firstmate-role-configfirstmate-role)).
- **Optional secondmates** - opt in to persistent second mates that run from isolated firstmate homes with their own `FM_HOME`, state, projects, and session lock, either locally or as a whole home on an SSH-reachable host, with guarded updates and recovery that never turns an unavailable remote route into a local replacement.
- **Event-driven, zero-token supervision** - a bash watcher sleeps on the fleet and wakes the first mate only when something needs you; verified primary harnesses also get a turn-end backstop that blocks or follows up on a blind stop when work is under way and supervision is not live.
- **Optional Relay** - opt in with one local `.env` pairing token so firstmate can answer your public mentions on X and Discord alike, act on normal reversible mention requests through the same lifecycle as chat requests, acknowledge spawned work, and post up to three public-safe completion follow-ups within seven days for genuine milestones and the final outcome without changing non-Relay behavior; a final reply promised in a thread becomes durable state that is reconciled from disk, so a restart or a compacted conversation cannot lose it; dry-run preview records would-be replies and dismissals locally before go-live.
- **Strict project boundary** - the first mate is read-only over your projects except for the narrow guarded and captain-approved operations authorized by [hard rule 1](AGENTS.md#1-identity-and-prime-directives), including fleet sync's guarded safe branch pruning; crewmates make every other project change behind the configured merge authority.
- **Restart-proof** - all state lives on disk and in the active session backend (see [backend selection](docs/configuration.md#backend-selection-order)); the next session reconciles after a restart, while ordinary supervision recovers confirmed-dead secondmate agents without waiting for one.

Full detail on every feature lives in [docs/architecture.md](docs/architecture.md).

## Quick Start

### Requirements

- A verified primary agent harness: Claude Code, Grok, Pi, `pi-signed`, Oh My Pi (`omp`), Codex, OpenCode, Cursor Agent CLI, or Antigravity CLI (`agy`).
- Git and the GitHub CLI, authenticated through `gh auth login`.
- The CLI and dependencies for your selected runtime backend; tmux is the reference default.

The first mate detects supported missing or outdated tools and offers their install or upgrade after you approve.
Backend-specific setup is linked in [Documentation](#documentation).

### Recommended harnesses

**Claude Code, Grok, and Pi are equal co-primary recommendations** for running the primary firstmate session, with `pi-signed` supported as Pi's distinct signed-wrapper identity.
Claude Code uses tracked Stop and StopFailure hooks for [tokenless watcher re-arm and rewake](docs/watcher-continuity.md#claude-stop-hook), including API-error turn ends, Grok uses background-notify wake cycles, and Pi uses its tracked primary watcher extension.
All three have verified turn-end guard paths when launched with their documented setup.
Pick whichever one matches your subscription and workflow.

Oh My Pi (`omp`), a Pi fork, is verified as a primary with the same extension-owned watcher model as Pi and a stronger turn-end guard: its blocking `session_stop` hook compels a continuation instead of requesting one.
Codex and OpenCode are also verified and supported as primary harnesses.
Codex uses bounded foreground checkpoints by default and offers a [model-free native Stop park](docs/configuration.md#codex-native-stop-park-configcodex-stop-park).
OpenCode uses a TUI plugin.
Cursor Agent CLI is verified as a primary too, using a tracked project-scope `.cursor/hooks.json` whose `stop` hook parks on the watcher between turns, closest in shape to Claude Code's.
Launch it with `--trust`, or none of its project hooks load; it also has no turn-end hook in headless `cursor-agent -p`, so run the primary session interactively.
Antigravity CLI (`agy`) is verified as a primary too, using a tracked project-local `.agents/hooks.json` whose Stop hook parks on the watcher between turns like Cursor's by default and offers an opt-in background rewaker (`config/agy-async`) so the session idles between turns like Claude Code's; see [its supervision protocol](docs/supervision-protocols/agy.md).

### Install and launch

```sh
gh auth login
git clone https://github.com/kunchenguid/firstmate
cd firstmate
```

Then launch one of the co-primary harnesses; AGENTS.md takes over from there:

**Claude Code**

```sh
claude
```

**Grok**

```sh
grok --trust
```

**Pi**

```sh
pi
# or, when the signed wrapper is installed
FM_PI_HARNESS=pi-signed pi-signed
```

**Oh My Pi**

```sh
omp
# or, when starting from inside a Claude Code pane
FM_OMP_HARNESS=omp omp
```

Start `omp` with this checkout as its working directory: it auto-discovers the tracked `.omp/extensions/*.ts` files with no trust dialog, and naming them with `-e` as well would load each twice.

For Grok, `--trust` is needed once per clone so project hooks and the turn-end guard load; `/hooks-trust` inside Grok works too.
For Pi, approve the project trust prompt once per clone on first launch so the tracked `.pi/extensions/*.ts` files auto-load.
The `/calm` toggle on Pi, and on Claude Code behind its default-off early-access function-hooks flag, hides supported transcript chrome, including canonically classified Firstmate operational user rows, and uses a Calm-only animated working presentation, a boat during active runs by default or, on Pi, the ambient spaceship that `config/calm-ship` selects, while preserving all model context and session data.
Calm changes only presentation, not the user-role delivery, ordering, authority, persistence, or exports of the operational inputs it hides.
The preference persists for the effective Firstmate home, and toggling it off restores ordinary rendering.
[Calm's current behavior and supported limits](docs/calm.md) are separate from its [version-scoped maintainer evidence](docs/calm-mode-feasibility.md).
Pi's `/supervision-model` command pins a cheaper model and a shallower reasoning effort for the supervision branch alone, from the eligible models and thinking levels Pi itself reports, and with no pin the branch normally follows your own conversation's model and effort; see the [configuration schema](docs/configuration.md#pi-supervision-branch-model-and-effort-configsupervision-branch-model-configsupervision-branch-effort).

### Talk to it

```sh
> ahoy! look at my github project xyz, then fix the flaky login test and add dark mode

# firstmate checks its toolchain (installing what it needs, and asking your consent before upgrading anything),
# clones the project under projects/ and spawns two isolated workers in the active backend.
# Minutes later:

  PR ready for review, captain: https://github.com/you/xyz/pull/42
  (fix flaky login test - risk: low - CI green)

> alright merge it
```

### More backends

Setup guides for tmux (the default) and every other supported backend (herdr, zellij, Orca, cmux, Paseo, Rex, T3 Code, tern, hc) are linked in [Documentation](#documentation) below.

## How It Works

```
            you (the captain)
                  │  chat: requests, decisions, "merge it"
                  ▼
 ┌─────────────────────────────────────┐
 │ firstmate            (this repo)    │
 │ reads projects/ + firstmate routes  │
 │ writes guarded backlog/briefs/state │
 └──┬──────────────┬───────────────┬───┘
    │ backend sends / status files │
    ▼              ▼               ▼
 ┌────────┐   ┌────────┐      ┌────────┐
 │fm-task1│   │fm-task2│  ... │fm-taskN│   one visible task endpoint each
 │crewmate│   │crewmate│      │crewmate│   one autonomous agent each
 └───┬────┘   └───┬────┘      └───┬────┘
     ▼            ▼               ▼
  treehouse worktree, Orca worktree, or isolated secondmate home
     │
     ├─ ship: project mode ► PR/local merge ► teardown
     │
     └─ scout: report at data/<id>/report.md ► decision inventory ► relay findings ► teardown
```

You chat with the first mate.
It routes each request to a crewmate in its own session endpoint and git worktree, supervises the fleet with a zero-token event-driven watcher, and brings you finished PRs, approved local merges, or investigation reports.
Optional secondmates extend this to persistent local or whole-home remote second mates, dispatch profiles let you steer which harness handles which task, and opt-in Relay lets the same fleet answer public mentions.
`codex-app` is not a runtime backend yet; [docs/codex-app-backend.md](docs/codex-app-backend.md) owns the Codex App boundary.

Full architecture - the supervision engine, worktree isolation, secondmates, dispatch profiles, project modes, optional Relay, fleet sync, and self-update - is in [docs/architecture.md](docs/architecture.md).

## Built-in skills

Firstmate ships these user-invocable built-in skills.
Claude and grok use the slash form shown here; codex uses the same names with `$`, such as `$afk`.

| Skill              | What it does                                                                                                                                  |
| ------------------ | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `/afk`             | Enter away-mode supervision: Pi's in-process branch, a [supervision host](docs/configuration.md#supervision-host-configsupervision-host) beside the other primaries (on by default for Claude), or the daemon handles wakes while you step away; see the [away procedure](.agents/skills/afk/SKILL.md) for the posture and return contract |
| `/quiet`           | Keep routine wakes off main while staying and chatting; requested actions proceed now rather than waiting for your return. Where Pi's branch or an [attended supervision host](docs/supervision-host.md#quiet-mode) already does this, it only says so; otherwise it starts the quiet daemon, which stays active through ordinary chat until `/quiet off` |
| `/ahoy`            | Recap visible session events since the prior real captain message plus visibly unanswered captain decisions, then guide the captain through any open decisions one at a time in agent-judged impact order; fall back to Bearings when invoked as the session's first real captain message |
| `/bearings`        | Generate a concise four-section chat digest from bounded fleet state, including registered remote-home ledgers and measured follow-up for owned contributions; use `/bearings file` to also replace today's dated report in `data/`, and add `include PRs` for live GitHub enrichment |
| `/lavish-url <url> [--mobile]` | Capture an http or https page without URL credentials, public or local, into an annotatable Lavish review snapshot with `[Fix Layout]`, `[Update Text]`, and `[Mobile Bug]` chips and project-aware element labels; add `--mobile` for mobile emulation. Feedback returns as a notification and is filed to the backlog of the registered project that owns the site, or surfaced for a decision when the site's project is not certain |
| `/updatefirstmate` | Guardedly update the running firstmate and its secondmates - fast-forward, or reconcile a redundant post-squash-merge divergence - then persist and restart every live mate successfully left on the target commit - including already-current homes - with an honest re-read nudge only when restart cannot be proven |
| `/stow`            | Sweep the session for uncaptured durable knowledge, persist the open work records this session knows are unfiled or now wrong, curate tiered startup memory with decay and cold archival, enforce each home's budget or surface the required decision, cascade to registered second mates, and report what is safe to reset |

Bearings invocation examples:

- `/bearings` returns the fresh four-section digest in chat only.
- Owned-contribution follow-up comes from the cached coverage projection; `include PRs` remains the opt-in for repository-wide live PR enrichment.
- `/bearings include PRs` keeps chat-only mode and opts into live PR enrichment.
- `/bearings file` replaces today's `data/status-report-<YYYY-MM-DD>.md` from scratch and links it from the four-section chat digest.
- `/bearings file include PRs` combines the dated report with live PR enrichment.

Agent-only reference skills live under `.agents/skills/` and are loaded by firstmate at the trigger points named in [`AGENTS.md`](AGENTS.md).

### Two-tier skill layout

Firstmate's skills live in two separate places with different audiences:

- `.agents/skills/` - agent-loaded skills (this section's table, plus firstmate's agent-only reference skills). Every one of these assumes a live firstmate home and is meaningless, or actively misleading, installed anywhere else, so each carries `metadata.internal: true` in its frontmatter. That flag hides them from installer discovery (tools like the [skills.sh](https://skills.sh) `npx skills add` installer) without affecting how firstmate itself loads them - frontmatter metadata is inert to the agent's own skill loader.
- `skills/` - public, installer-facing skills meant to be installed standalone into any project, independent of firstmate.
  Each one is a self-contained skill with no dependency on firstmate's paths, tools, or vocabulary.
  Today that is `skills/stow`, a generic session-knowledge-sweep skill that routes findings by explicit instruction first, then existing local conventions, then a private `.stow-notes.md` fallback, and curates tiered entries through decay, local archival, and user-approved on-demand offload proposals.
  It intentionally shares no code with the firstmate-internal `.agents/skills/stow` it is named after, so the two can evolve independently.

## Documentation

- [docs/architecture.md](docs/architecture.md) - maintainer architecture for the crew, supervision, worktrees, secondmates, and project modes.
- [docs/configuration.md](docs/configuration.md) - environment variables, `FM_HOME`, runtime backend selection, optional Relay and its X and Discord setup steps, trusted external process-event adapter setup, the files you set, and harness support.
- [docs/extension-bindings.md](docs/extension-bindings.md) - maintainer architecture for the narrow trusted external `process-event-adapter/1` package, binding, handshake, and evidence boundary.
- [docs/remote-secondmates.md](docs/remote-secondmates.md) - current setup, routing, transfer, recovery, and safety behavior for whole-home remote second mates.
- [docs/calm.md](docs/calm.md) - current `/calm` behavior on Pi and Claude Code and its supported presentation limits.
- [docs/voice-relay.md](docs/voice-relay.md) - the optional spoken interface: setup on both machines, measured round-trip cost, what a spoken answer may read, and what this build does not do yet.
- [docs/fleet-ledger.md](docs/fleet-ledger.md) - the opt-in activity ledger outside tools can read to follow a home's tasks, and its record contract.
- [docs/wedge-alarm.md](docs/wedge-alarm.md) - configure the active alert for an away-mode escalation delivery that gets stuck.
- [docs/usage-warner.md](docs/usage-warner.md) - configure the opt-in local threshold warner for Claude usage windows.
- [docs/tmux-backend.md](docs/tmux-backend.md) - current setup and limits for the tmux reference backend.
- [docs/herdr-backend.md](docs/herdr-backend.md) - current setup, CI coverage, safety boundaries, and limits for the Herdr backend.
- [docs/zellij-backend.md](docs/zellij-backend.md) - current setup and limits for the experimental Zellij backend.
- [docs/orca-backend.md](docs/orca-backend.md) - current setup and limits for the experimental Orca backend.
- [docs/cmux-backend.md](docs/cmux-backend.md) - current setup, socket security, and limits for the experimental cmux backend.
- [docs/paseo-backend.md](docs/paseo-backend.md) - current setup, terminal-name routing, and limits for the experimental Paseo backend.
- [docs/rex-backend.md](docs/rex-backend.md) - current setup, auto-detection, block-id routing, the absence proof, and limits for the experimental Rex backend.
- [docs/t3code-backend.md](docs/t3code-backend.md) - current setup, sign-in, and limits for the experimental T3 Code backend.
- [docs/tern-backend.md](docs/tern-backend.md) - current setup, surfaces capture, native-state degradation, and limits for the experimental tern backend.
- [docs/hc-backend.md](docs/hc-backend.md) - current setup, task labels, and limits for the experimental hc (herdr-core) backend.
- [docs/codex-app-backend.md](docs/codex-app-backend.md) - the current blocked Codex App backend boundary and rollout contract.
- [docs/verification/runtime-backends.md](docs/verification/runtime-backends.md) - active maintainer verification for runtime backend guarantees.
- [docs/gerrit-forge-integration.md](docs/gerrit-forge-integration.md) - maintainer architecture for the forge axis: why change-shaped review is not a forge variant, the mode/forge/shape composition test, and where responsibility for forge mechanics sits.
- [docs/external-review-forge.md](docs/external-review-forge.md) - maintainer architecture for `forge=external`, where a review tool uploads its own snapshot: the no-push invariant and its three layers, the personal backup remote, and the accepted residual.
- [docs/gitlab-merge-watch.md](docs/gitlab-merge-watch.md) - maintainer verification for watching and merging GitLab merge requests on arbitrary instances.
- [docs/gerrit-change-watch.md](docs/gerrit-change-watch.md) - maintainer verification for watching Gerrit changes read-only, and why the merge path refuses one.
- [docs/forgejo-tea-integration.md](docs/forgejo-tea-integration.md) - maintainer verification for watching and merging Forgejo/Gitea pull requests via `tea`.
- [docs/turnend-guard.md](docs/turnend-guard.md) - the primary session's current "no turn ends blind" backstop, scope, loop safety, and compatibility limits.
- [docs/verification/supervision.md](docs/verification/supervision.md) - active maintainer verification for session-start, guard, continuity, and wedge integrations.
- [docs/supervision-protocols/](docs/supervision-protocols/) - rendered primary-harness watcher protocols for Claude, Codex, OpenCode, Pi and `pi-signed`, omp, Grok, Cursor, and unknown harness fallback.
- [docs/scripts.md](docs/scripts.md) - the `bin/` toolbelt reference.
- [docs/documentation-audiences.md](docs/documentation-audiences.md) - documentation audiences and the machine-checked placement boundary.
- [`AGENTS.md`](AGENTS.md) - the supervisor contract, role boundary, and routing index for conditional procedures.
- [CONTRIBUTING.md](CONTRIBUTING.md) - how to contribute, including the dev/test commands.

## Contributing

Contributions are welcome - see [CONTRIBUTING.md](CONTRIBUTING.md) for the workflow, repo conventions, and how to run the tests.

## License

MIT - see [LICENSE](LICENSE).

## Star History

<a href="https://www.star-history.com/?repos=kunchenguid%2Ffirstmate&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=kunchenguid/firstmate&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=kunchenguid/firstmate&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=kunchenguid/firstmate&type=date&legend=top-left" />
 </picture>
</a>
