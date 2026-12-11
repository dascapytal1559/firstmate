# Firstmate, as it changes

A working journal of the captain's Firstmate fork: what changed in how the ship runs, in the captain's words where he gave them, with the evidence from each round.
It is added to as the work goes.

## 1. The handoff gets fast, and stays careful (29 October 2026)

![From a worker's done to the main reading it: before, a 30 second linger and a host engine turn; after, classify first and wake the main at once, absorbing the trailing turn-end only on proof](media/handoff-timeline.svg)

The question that started it:

> investigate if we can make sub agent handover a bit faster ... as a sub agent finishes first mate is able to like just read the output ... it's a sort of pub sub um one step after the other kind of speed
>
> — 29 October 2026

A read-only design pass timed the path from a worker's `done` line to the main being woken at 45 to 48 seconds.
Almost all of it was two waits: a fixed 30 second linger in the watcher, and a supervision-host engine turn that, for a finished worker, always handed the wake back to the main anyway.

He asked that the linger's author be read carefully before anything was removed:

> we would want to really try to understand the intention of the author because he designs things very carefully

The linger exists so that a worker's final status write and the same turn's turn-end hook, which land seconds apart, cost one main turn rather than two.
A second scout checked whether that trailing turn-end could ever carry a problem.
It cannot: it is an empty file whose only content is its timestamp, and a turn that fails never touches it.
But one real case in this home's own logs would have been hidden by a blind absorb: a worker that took on follow-up work after its `done`, whose only sign of finishing was that turn-end.

The principle he set:

> I think the optimal design here would be if something is over the line, like 80% of the time let's say then we do we there is a good enough argument to start taking action at that point but then there must be the ability for us to recover if the second event is also consequential. And if we can do both of these things, I would say we've strictly improved the system.

And on cleanup:

> Yeah, absolutely. I was thinking about this too. Act early but don't clean up until it's fully finished.

What was built, in his fork:

- The watcher classifies a new status span first. A `done`, `failed`, `needs-decision`, or `blocked` closes the cycle at once, with no linger. A `working:` note keeps the linger, where coalescing still saves a turn.
- At that moment the watcher records which turn wrote the event: the T3 run that was active, or the Claude busy record's sequence on a pane backend.
  The trailing turn-end is absorbed only when that proof holds end to end: same turn, ended cleanly, no status bytes and no steer since, and the worker's current state agrees.
  Anything unproven wakes the main exactly as a bare turn-end did before.
- A run that ends failed, interrupted, or cancelled after a surfaced `done` now wakes the main once, naming the task and the status, with T3's error message when it is readable.
  Nothing reported that before.
- A finished worker's wake goes straight to the main while the captain is present, instead of through the host's engine turn; the host keeps the routine and stale wakes.
- The cycle's wait now ends on the worker's own append, on every backend, so the poll interval is the backstop rather than the latency.
- Cleanup does not act early: before closing a T3 thread, teardown waits up to 30 seconds for a still-running turn to end, and refuses rather than interrupting it, unless forced.

The evidence is the regression suites, run under Bash 3.2 on the day of landing: the watcher, T3 backend, T3 client, branch dispatcher, away daemon, and supervision host suites, with new cases for every shape the scout listed.
The live measurement against the running home was deliberately left to Firstmate after landing, so no number from a real finish is claimed here yet.

## 2. Crew cards read like the work, not like the record (29 October 2026)

![A mockup of T3's sidebar crew cards: today each card reads fm-life-archive over fm-life-archive-calendar-month; after, the folder name over the backlog item's own title](media/crew-card-titles-mockup.png)

The ask, looking at the crew cards in T3's sidebar:

> I would like to get to a point, aesthetically speaking, where the first line is just the project that it's working on and then the second line is just the description without the machine readable names.
>
> (29 October 2026)

A scout traced both lines: the first is the T3 project's title, which Firstmate set to `fm-<folder>`, and the second is the thread's title, which was the task id.
The `fm-` prefix was doing real work in T3, though: the sidebar used it to tell Firstmate's crew apart from his own threads.
So the scout proposed three steps: teach his T3 fork to recognise crew by the client that launched them, give new projects and threads human titles, and retitle the existing projects.
His call:

> Um we can just do one and two of the recommended plan.

This entry is step two, the Firstmate half:

- A new T3 project is titled with the folder name, so its card reads `life-archive` and its monogram `LA`.
  Projects already in T3 keep the titles they have; retitling them was step three, which he left out, so today's `fm-life-archive` card stays as it is.
- A worker's thread is titled with its backlog item's title, cut to 96 characters with an ellipsis.
  When there is no item to read, it falls back to the old `fm-<id>`, and a second mate always keeps its `fm-<id>` title.
- The task id did not go anywhere: Firstmate's own record, cleanup, steering, and restart recovery still key on `fm-<id>` and the thread id, never on the title, so a title is only ever a label.
- A side effect worth knowing: the item title is now what he reads on the card, so short titles read best and the detail belongs in the item's notes.

This lands after the fork side is installed, because until the fork recognises crew by their launching client, a card without the `fm-` title would fall out of the crew tree.
The picture above is the scout's mockup, not a screenshot: no worker has launched with these titles yet.
The evidence is the T3 backend suite with new cases for the backlog title (quotes and accented text decoded, the 96-character cut, the fallback) and for a spawn whose thread carries that title while its record still reads `window=fm-<id>`.

## 3. Any agent can be a T3 worker, not only Claude and Codex (31 October 2026)

![Per fact, Firstmate picks the thread channel on the fork's T3, the Claude or Codex folder files on upstream T3, or a refusal before anything is leased](media/t3-any-agent-channels.svg)

The ask:

> so far we only support Codex or Claude, right? We should really be able to support orchestration across any agent. Neither Firstmate or T three code s themselves stop this. So we have to figure out w why it's stopping us and what we can do to change that.
>
> Any agent build, yeah, let's go the full path

The investigation found the limit was Firstmate's own: three hard refusals, and under them folder-file tricks that only Claude and Codex read, standing in for a per-thread environment and per-thread instructions that T3 did not have.
"The full path" is two changes: the fork's T3 gains those two per-thread fields, and Firstmate switches to them.
This entry is the Firstmate half:

- One adapter table now decides which harnesses T3 can run: claude, codex, grok, pi, muse, opencode, agy, cursor, and the ACP-registry gemini, kimi, and devin, each with its T3 driver, default instance, and effort option.
- Where the T3 instance advertises the new fields, the worker's environment and its "the brief is first-party" statement ride the thread launch, for every harness, and Firstmate reads them back to prove they bound.
  Upstream T3 keeps today's Claude and Codex folder files; any other harness there is refused rather than launched half-wired.
- An instance that cannot run full-access is refused, and so is a thread T3 says it runs lower, because such a worker would stall on approvals Firstmate cannot answer.
- No pane-style hook files are written for the new harnesses, global ones such as Grok's included; T3's own thread status already tells Firstmate when a worker is busy or done.
- Teardown now uses T3's Stop, so a worker's own delegated T3 tasks stop with it instead of running on in a returned slot.
- A Codex ship on an external review forge is refused, not just warned, when its push guard could be ignored.

Nothing has run live yet: the evidence is the T3 backend and helper suites against the fake T3, with new cases for a Grok worker with no hook files, a server with and without the new fields, a downgraded instance, and a worker that owns a running child.
The first live proof is one cheap Grok scout once the fork's half is installed.

## 4. One picture per fork feature, and a README that says less (31 October 2026)

![Worker cards in T3's sidebar: before, fm-recipe-box over fm-recipe-box-print-view; after, recipe-box over Print view for one recipe](../docs/media/fork/readable-crew-titles.png)

The ask, pointing at the instant-handoff chart:

> this is like super tight like one picture um super succinct no no garbage no no filler ... if we can produce a picture like this or a picture for every fork that would be great
>
> I also want each fork repo to get a full-blown fork.md ... which then frees up the the fork features in the main readme to be as simple as possible, like just dead simple.
>
> (31 October 2026)

What was built:

- `FORK.md` at the repository root, one section per fork feature: what it does, why, and a picture where one shows it.
- Three features got a picture: the instant-handoff chart, the readable crew titles above as a before and after, and one crew with Claude, Codex, Grok, and Pi workers side by side.
- Server-restart recovery, the full-access and clean-stop rule, and T3 0.1.3 support have nothing visible to show, so they have none.
- The README's fork section went from six long bullets to five short lines and a link to `FORK.md`.

The choices worth knowing:

- Both T3 pictures are real screenshots, not mockups, taken from the installed fork T3 run as three throwaway servers with made-up projects (`recipe-box`, `trail-notes`, `budget-sheet`) and idle worker threads launched by Firstmate's own T3 client.
  No prompt was sent, so no model was paid for, and nothing from his real T3 appears.
- Both are framed like the handoff chart: one title stating the result, one headline, the picture, a one-line source.
- The pictures live once, under `docs/media/fork/`, and this entry links to them rather than keeping a second copy.

## 4. The common set: every agent both sides already run (31 October 2026)

![Of the 11 agents Firstmate has and this T3 fork can run, four passed live today; this change readies Cursor, Gemini, Kimi, and Devin on the Firstmate side, OpenCode waits on the fork, and the rest wait on setup](media/t3-common-set.svg)

The ask, and the correction a moment later:

> Yeah, we just wanna support every like we wanna support the union set between First Mate and T three code
>
> Actually I don't know if it's a union set, but it's more like the common set
>
> (31 October 2026)

That is 11 agents.
Claude, Codex, Grok, and Pi already pass live as Firstmate workers in T3: each scout read its own task id from its environment, saw its brief as first-party, finished, and was cleaned up.
OpenCode and T3's own Cursor driver were refused, because neither can give a thread its own environment.

This entry is the Firstmate half of the plan:

- Cursor now runs as the ACP registry's `cursor` agent (`cursor-agent acp`), which T3 starts as one process per thread with that thread's environment.
  T3's in-process Cursor driver could only ever be refused.
- An ACP registry worker (Cursor, Gemini, Kimi, Devin) runs on whichever T3 instance reports that agent, whatever T3 named it.
  T3 names a new one after the agent, such as `acpRegistry_gemini_cli`, which the old table would have refused every time.
  An explicit instance mapping still wins, and two instances of one agent are refused rather than guessed.
- A Gemini thread trusts its workspace through its environment, as the pane launch already does.
- A model outside the short list T3 shows for an instance is now looked up in T3's full catalog before it is refused.
  That is the bug today's live checks hit with Codex `gpt-5.6-luna` and OpenCode `kimi-code/k3`.

The evidence is the T3 helper and backend suites against the fake T3.
The new cases cover a registry instance found by agent, the none and two-of-one-agent refusals, Cursor refusing T3's in-process driver, a Gemini spawn carrying the trust variable, and an omitted model found by search but a near-miss slug refused.
Today's four live passes are now in the verification record.
The remaining agents need the fork's OpenCode change or the captain's setup first, then one cheap live scout each.

## 6. A worker's approval comes to Firstmate, not to the captain (31 October 2026)

![A worker's approval request wakes Firstmate with the command; Firstmate allows, denies with feedback, or asks the captain as its own decision](media/t3-worker-approvals.svg)

The ask:

> I mean if it needs my core, it needs my core, you know, like you should be able to escalate like the the worker should be able to escalate that issue to you and if you can't resolve it and it genuinely needs my call then you will present that decision as opposed to the worker presenting it like you should still be able to like kill it at the worker level or whatever you need to do and then represent the decision as you because the principle of first mate is I never need to interact with workers.

Even at full access, Claude still stops for some commands, such as `python3 - <<EOF`, and T3 shows that request only in its own window.
Firstmate could see that something was pending but could not answer it, so the worker waited for the captain to click.
The fork's T3 is gaining a way to answer these over Firstmate's connection; this entry is the Firstmate half:

- When a worker parks on an approval, Firstmate is woken at once with the request id, the command or file, the provider's reason, and whether a provider check or one of the captain's ask rules caused it.
- `bin/fm-t3-approve.sh` allows or denies it, with feedback the worker sees on a deny, and records every decision in the task's own record.
- The rule Firstmate follows: allow what stays inside the task and its own copy; deny with feedback, and steer or interrupt, what does not; only a call that genuinely needs the captain reaches the captain, asked as Firstmate's own decision, never as "go click in the worker's window".
- On a T3 without the new feature the helper refuses, and Firstmate interrupts and steers the worker instead, which also ends the wait without the captain.

The evidence is the T3 helper and backend suites against the fake T3, with new cases for an approval waking Firstmate with its command, an allow, a deny with feedback, an already-answered approval, and a T3 without the feature.
Nothing has run live yet; the first live proof is one approval on a worker once the fork's half is installed.

## 7. Crew threads name their coordinator (31 October 2026)

![The main thread with a worker and a secondmate as its crew, and the secondmate's worker as the secondmate's crew, replacing the old guesses from folder names and fm- titles](media/t3-crew-lineage.svg)

The ask:

> I want you to kind of go over my changes for T3 code and first mate like our fork changes ... think about the direction or the architecture or the approach ... whether or not it could be done sort of more elegantly because we've kind of like bolted on layers after layers of sort of changes ...

The architecture review found one place where the seam was wrong: T3's sidebar found Firstmate's main and crew by guessing from the folder name, the newest thread without a worktree, and `fm-` titles, and each Firstmate title change broke it.
Its first recommendation was one recorded field instead: each thread names the thread it works for when it is launched.
This entry is the Firstmate half; the fork's T3 is gaining the field in parallel.

- Every thread Firstmate launches in T3 names the thread running the Firstmate that spawned it: a worker under the main or under its secondmate, and a secondmate under the main.
- The parent is sent only where T3 offers the field, and a thread that does not read back as crew of exactly that parent is archived and refused, like any other wrong binding.
- On a T3 without the field, when Firstmate is not running in T3, or when the home has several live threads, the thread launches as before with no parent, so nothing stops working.
- The optional step of pinning the main at session start was left out: it would add a network call to every session start for a purely visual gain.

The evidence is the T3 helper suite (45 passing, with a new case for a parent bound, a wrong lineage, a wrong parent, an unknown parent, and a T3 without the field) and the T3 backend suite (119 passing, with new spawn cases for the home's main, an explicit target, an older T3, and a home with two live threads).
Nothing has run live yet; the first live proof is one spawn once the fork's T3 half is installed.

## 8. T3 wakes the main after a restart, so the outside nudge goes (31 October 2026)

![The coordinator thread in a probe T3 after a restart: one note from T3 Code saying when the server restarted, which crew thread had its run cut, and to run session start](media/t3-restart-note.png)

The ask:

> I want you to kind of go over my changes for T3 code and first mate like our fork changes ... think about the direction or the architecture or the approach ... whether or not it could be done sort of more elegantly because we've kind of like bolted on layers after layers of sort of changes ...

A T3 restart ends the main's session along with every worker's, and nothing inside a dead session can wake it.
Until now a launchd job outside T3 polled the server every 30 seconds and sent the main one message per restart.
The architecture review's second recommendation was to let T3, which knows when it starts, say so itself; the fork's T3 now sends each thread with crew one note per server start (picture above, from that task's live probe).
This entry is the Firstmate half: the outside job, its launchd template, its records, its install and uninstall commands, and their docs are gone.

- The main's restart reminder is kept, against the review's plan to delete it.
  T3 skips the note for a main whose own turn the restart cut, and wakes it with "Continue where you left off." instead, which says nothing about session start; the reminder, which denies the first tool call while the lock names a dead process, is the only thing that sends that main to session start.
  The deletion is kept aside as a patch in case the captain wants it anyway.
- The credential guard in the same hook is unchanged, and `bin/fm-t3-restart.sh recover` still steers the interrupted workers once session start runs.
- The launchd job already installed on this Mac is left running until this lands; it is removed by hand afterwards.

The evidence is the T3 helper, away-daemon, turn-end guard, and T3 backend suites (44, 156, 91, and 113 passing), the linters, and the documentation check.
The note only reaches a main whose workers are recorded as its crew, which needs entry 7's Firstmate half to have landed.

## 9. A worker's approval wakes Firstmate even with Herdr workers in the home (31 October 2026)

![Before: two parked Herdr workers took the watcher's fast wait, so a T3 worker's prompt sat for about 9 minutes until a generic quiet-worker alert; after: every cycle reads the T3 workers' prompts first, and Firstmate is woken within 15 seconds with the command](media/t3-approval-wake-beside-herdr.svg)

The morning after entry 6 landed, a T3 worker hit a Claude safety check on an `rm` and sat on it for about 9 minutes; Firstmate only noticed through the general "worker has gone quiet" alert, without the command.
Asked whether to find out why and fix it with a test, the captain said:

> Yeah, investigate.

The cause was in Firstmate, not T3.
Entry 6's wake rides the watcher's T3 wait, and the watcher gave that wait to T3 only when no Herdr worker was recorded, so Herdr's own fast path was never slowed.
This home still records two parked Herdr workers, so no T3 worker's prompt was ever read; the old notes said T3 workers "stay on the poll loop", but the poll loop has no way to see a prompt.
The thread id and the installed T3 were both fine: the live T3 read the worker under its recorded id and lists approvals.

- Each cycle that waits on Herdr or Rex now first reads every T3 worker's pending prompts once, without waiting; against the live T3 that read takes 0.1 seconds for this home's five T3 workers.
- A prompt found there wakes Firstmate exactly as in a T3-only home: once per prompt, with the command, the reason, and how to decide it.
- Herdr keeps its wait, so nothing about Herdr workers changes.

The evidence is a new regression that adds one Herdr worker beside a T3 worker with a pending `rm` approval: it fails on the old watcher (no wake) and passes now (a wake on the first cycle, never repeated, Herdr's wait still run).
Replaying the watcher against copies of this home's live task records showed the same thing: before, only the two Herdr workers were handed to the wait; after, all five T3 workers are read first.

## 10. A quiet T3 restart wakes Firstmate too (31 October 2026)

![Before: T3 restarted at 09:47Z with no worker running, no note was sent, and Firstmate slept until the captain wrote at 10:18Z; after: each session start pins Firstmate's own thread, and T3 sends it one note after any restart](media/t3-quiet-restart-pin.svg)

Entry 8 moved the restart wake into T3, but its note only goes to a main whose crew had a run cut by the restart.
On 31 October T3 restarted at 09:47Z with nothing running, so no note went out, and the outside poller entry 8 removed could no longer cover it; Firstmate stayed asleep until the captain wrote at 10:18Z.
Firstmate proposed having T3 also send the main a short note after any restart, with a test, and the captain said:

> Yeah, go ahead on your proposed fix of send the main session a short note.

The fix has two halves built side by side, against one agreed interface: a thread can be pinned as its project's coordinator, and after every server start T3 sends each pinned coordinator exactly one note, listing any cut crew runs or saying in one line that there were none.
This is the Firstmate half:

- Every session start now pins this home's own T3 thread as its project's coordinator, the same thread the away daemon finds (the one live, worktree-less thread running in the home), so a secondmate pins its own thread too.
- It only does so when T3 says it supports the pin; an older T3 is asked nothing more, and nothing is printed.
- Pinning again each session start is harmless, and a pin that cannot be made (no thread found, two candidates, T3 unreachable) never stops session start.

The evidence is new fake-server cases for the pin (pinned and read back, an earlier coordinator unpinned, repeated, skipped on a T3 without the feature) and for session start's restart recovery (silent, repeated, skipped when the home's thread is ambiguous or T3 lacks the feature), which fails without the pin; the T3 helper and T3 backend suites pass (47 and 119), along with the linters and the documentation check.
The quiet-restart note only arrives once the T3 half lands in the fork.

## 11. Firstmate needs the T3 Code fork, and the stock-T3 fallback is gone (31 October 2026)

![Before: the fork's thread launch for every agent, plus a folder-file fallback for Claude and Codex on stock T3. After: the thread launch only, and stock T3 refused for every agent](media/t3-fork-only.svg)

The question from the architecture review, and the answer:

> FirstMate: tie FirstMate to the T3 fork and drop the stock-T3 fallback?
>
> Yeah, we can tie it. We can drop the stock T three fallback
>
> (31 October 2026)

On a T3 without per-thread environment and instructions, Firstmate used to write a worker's environment and its "the brief is first-party" statement into files in its folder: Claude's local settings and a `CLAUDE.local.md`, and for Codex an overlay on `.codex/config.toml` with a private Git journal to restore it, guarded by a Codex trust check.
This fork only ever talks to the captain's T3 fork, which has both, so all of that was dead weight.

What changed:

- A T3 whose agent does not offer both per-thread settings is now refused for every agent, Claude and Codex included, workers and secondmates alike, before anything is leased, with a message that names the T3 Code fork as the fix.
- The folder-file writers, the Codex overlay script, the Codex trust check, and the refusals that protected a project's own `CLAUDE.local.md` and Codex config are deleted, along with their cleanup in teardown and in an aborted spawn.
- A secondmate's home now only gets the credential link, so that link is all its cleanup removes.
- About 375 lines of scripts went (the 161-line Codex overlay script among them), and the tests shrank by about 350 lines while keeping coverage: each fallback test became a check that stock T3 is refused, or that a project's own `CLAUDE.local.md` and Codex config are left exactly as found.

The trade-off, accepted: this fork can no longer run workers on stock T3 at all, and upstream Firstmate changes that touch the deleted lines will conflict when merged in.

The evidence is the T3 backend suite (108 passing), the T3 helper suite (45), the away-daemon suite (156), and the teardown safety suite (22), plus lint and the docs check.
The live check, a Claude and a Codex worker spawned on the fork's T3 still binding their environment and statement, is left to Firstmate.

## 12. No more false "telemetry is on" warning (1 November 2026)

> Sure assume default telemetry off

Every T3 spawn and control action checks whether the T3 server counts worker turns, and it treated a server without `T3CODE_TELEMETRY_ENABLED` as telemetry on, which was right for stock T3.
The captain's T3 fork defaults telemetry off, so the live server, with the setting simply absent, drew a false warning on every action.

Now an absent setting reads off; an explicit `true` (or any value other than false, 0, no or off) still reads on and warns, and a server whose process cannot be read still warns as unknown.
The evidence is the T3 helper suite, with the default case now expecting off and no warning and a new case expecting on plus the warning for a server started with telemetry enabled.

## 13. A worker's permission prompt reaches Firstmate in about a second, and Firstmate can answer it (3 November 2026)

![Before: the watcher's wait missed a worker's permission prompt and woke on its timer 10.8 seconds later, unable to see what was asked. After: it woke 0.6 seconds after the prompt, naming the command, and the prompt could be allowed or denied directly](media/t3-approval-instant.svg)

The question:

> I noticed that when a crewmate has an approval pending first mate does not pick up the approval instantly. Can you check if the approval handoff is the same as the done handoff where it's instant like pub sub style or is it running on some sort of poll timer?

It was a timer.
A worker's status line ends the watcher's wait at once, but a permission prompt was only looked for when each wait began, so one that appeared mid-wait sat until the wait ran out, up to 15 seconds.
And once seen, Firstmate could not answer it: the T3 Code fork lists approvals in a field Firstmate never read, so Firstmate saw "one approval pending" with nothing to approve, and had to interrupt the worker and steer it instead.

Of the three fixes offered, his answer:

> Yeah, you should do all three if you believe the third one is the right move. At least do one two. But do three as well if you believe it.

The third, telling workers to avoid commands that trigger prompts, was done separately in this home's own brief additions.
This entry is the first two:

- Firstmate now reads the fork's approval list correctly, so it names each pending prompt with what it asks for, and allows or denies it directly.
- The watcher's wait now also checks for new questions and prompts about once a second, so one that appears mid-wait wakes Firstmate within about a second, the same way as before, once per prompt.

The choice made: this is a fast check, not true push.
T3 gives Firstmate's connection no signal when a prompt opens: its thread wait ends only when a run finishes, and its live event stream refuses this kind of sign-in.
A once-a-second read of a local server is cheap, and the old timer stays as the backstop.
True push would need a change to the fork, letting its thread wait also end when a prompt opens; that is left as a follow-up rather than done here.

What is still not instant: while Firstmate is in the middle of its own turn, nothing waits on workers at all, so a prompt raised then is picked up when that turn ends, as before.

The evidence is live, against the fork on 3 November 2026, with a scratch Claude thread told to run `touch` in a scratch project: before the fix the wait missed the prompt and ran out 10.8 seconds after it appeared, and the list came back empty; after, the wait woke 0.6 seconds after the prompt, naming `touch approval-probe-after.txt`, one prompt was allowed and its file appeared, and another was denied with a note and its file never did.
The T3 client and T3 backend suites cover the new check and the corrected list.

## 14. Approvals reach Firstmate by push, and idle workers cost the server nothing (3 November 2026)

![T3 Code's server load while Firstmate watches one waiting worker: 3.5% of a core with nothing extra watching, 5.4% with the once-a-second re-read, 3.6% with the fork's push; the prompt still wakes Firstmate 41 ms after it appears](media/t3-approval-push.svg)

His word on it:

> Earlier today we were discussing this and let's go with your recommendation here.

The recommendation was true push.
Entry 13 made a worker's permission prompt wake Firstmate within about a second by re-reading every watched worker's pending requests once a second.
Each of those reads cost T3 Code's server real work, so every watched worker kept part of a core busy, more with each worker, even while they all sat idle.
The fork's half landed first: its thread wait, which Firstmate already holds open on each running worker, can now also end the moment a question or prompt appears, and hands back what is pending.

What was built, in Firstmate:

- Firstmate's wait asks the fork to end on a new question or prompt, telling it which ones Firstmate has already reported, so a reported prompt never wakes it twice.
- When the fork ends the wait on one, Firstmate reports it from what the fork handed back, with no second read.
- The once-a-second re-read is gone. The 15-second check stays as the backstop.

The choice made: no fallback for an older T3.
Firstmate already requires the T3 Code fork, so on a T3 without the new wait it simply sees a new prompt at its next 15-second check, and `status` warns rather than quietly keeping the old loop.
One honest gap: a worker that is idle when the wait begins and starts a new turn during it is first seen at the next check, within 15 seconds, because there is no running turn to wait on yet.

The evidence is live, against the installed fork on 3 November 2026, with a throwaway Claude thread in a scratch project told to run `touch` under a rule that makes it ask: the prompt woke Firstmate 41 ms after it appeared, naming the command; and with the worker sitting on an already-reported prompt, the server's load was 3.6% of a core with the new wait against 5.4% with the old re-read and 3.5% with nothing extra watching.
The scratch threads and project were deleted afterwards.
The T3 client and T3 backend suites cover the push, the already-known prompt, run end, the time limit, and an older T3 without it.

## 15. The fast handoff now comes from upstream (4 November 2026)

![From a T3 worker's done to Firstmate waking: a Claude worker took 2 s before and 4-5 s after; a Codex or Grok worker took 2 s before and 35 s after](media/handoff-upstream-7648.svg)

His words, on hearing upstream was already fixing the same pause:

> Oh okay. I mean if upstream's already fixing it then yeah we don't need to worry about that. Um if it's simpler than ours, in that it's more elegant, we should try to adopt theirs and then fit our pieces around that. The standing rule would be to maintain minimum but necessary deviation from And maybe also add in the cause that's like especially if it's upstream is more elegant. But even if it's not more elegant, I should be notified about that and I can make a decision.

Upstream's open pull request [#7648](https://github.com/kunchenguid/firstmate/pull/7648) fixes the 30-second pause from entry 1 in 4 files instead of 21.
The pause becomes a limit rather than a fixed wait: it ends as soon as the worker's turn-end arrives after its status line, so the pair still costs one wake.

What changed in his fork:

- #7648 is merged in as its author wrote it, ahead of upstream merging it; the next upstream sync reconciles it.
- Entry 1's own machinery is gone: the record of which turn wrote a status, the proof checks, the report of a turn that ends badly after `done`, the state-folder watch, and cleanup's wait for a running turn.
  The watcher's difference from upstream went from about 490 added lines to about 55.
- Kept, because #7648 does not touch them: a finished worker's `done` still goes straight to Firstmate instead of through the supervision host's extra turn, and a T3 worker's question or approval still wakes Firstmate at once.

The part he asked to hear about: upstream's version is not better for every worker.
#7648 waits for the worker's turn-end marker, and on T3 Code only Claude writes one.
A Claude worker now reaches Firstmate 2-3 seconds after its turn ends, a little slower than before.
A Codex or Grok worker, this home's computer-use and probe lanes, now waits out the full 30-second pause again.
The option, if he wants it: a small T3-only addition that marks a worker's turn-end when Firstmate's T3 wait sees its run finish, which would bring those workers back to a few seconds for most finishes.

The evidence is the watcher, signal-grace, T3 backend, T3 client, supervision host, supervision events, turn-end, away daemon, branch dispatcher, and cleanup suites, all passing, including the poll-only-home case that the fork's own state-folder watch had been failing.
The timings come from scratch runs of the real watcher at its default settings against the fake T3 server, with the worker's turn ending 2 seconds after its `done`: before, both workers woke Firstmate in 2 seconds; after, a Claude worker took 4-5 seconds and a Codex worker 35.

## 16. Waiting for captain, on the card (4 November 2026)

![A worker's card through its life: Working, then Waiting for captain ahead of its title while only the captain can unblock it, then its plain title again once he answers](media/waiting-for-captain-card.svg)

An illustration of the card, not a screenshot: a browser pointed at the live T3 needs a pairing token, and minting one for a picture was not worth it.

His words:

> I imagine how it works is when a worker finishes, it will say done, and then first mate picks it up immediately, and then the done will either either disappear and turn into working again if first mate like tell it to risk to to act or um it can also say waiting for captain, which is where first mate has determined that okay, only a cap a captain is needed to unblock this.

> Yep, perfect. Okay. We're aligned. We're aligned on waiting for captain as well

What was built, in Firstmate alone, with no change to the T3 Code fork:

- When a captain hold is open on a live T3 worker, its thread title reads `Waiting for captain · <title>`. It goes when the hold ends, and when the worker is cleaned up.
- The title is rewritten from the thread's live title, so nothing keeps a copy that could go stale.
- A rename that fails, or meets a stopped T3, never fails the hold or the answer. A small record stays until the title is proven, and the watcher repairs it within about a minute.

The choices made:

- **The trigger is the captain hold, and only that.** The hold can be on the worker's own task or on a task with `--origin` naming the worker. A worker's `needs-decision` line does not count, since Firstmate settles most of those itself. A question a live worker is parked on is covered by Firstmate holding it as it escalates, which is already the rule, so there is no new status word or worker protocol.
- **A hold with no running worker changes nothing,** because there is no card to label.
- **Cleanup restores the title even while the hold stays open,** so an archived thread reads as the work.

The half that could not be done here: Done still clears only when the card is opened.
T3 clears it through a visit, and the visit command is only reachable from T3's own client: no tool Firstmate can call sends it, `t3_thread_organize` offers `mark_unread` and no opposite, and T3 refuses a Firstmate sign-in anywhere but its tool endpoint.
So a waiting card can read Done beside the new title until it is opened.
It needs one small fork change: a `mark_read` action on `t3_thread_organize` that sends the visit command.
With that, Firstmate marks the thread seen when it reads a worker's report.

The evidence is two throwaway threads on the live T3, a parent and a crew card, renamed through the same tool Firstmate calls.
The label landed mid-run and stayed when the run ended, the thread still read as crew of the same parent, and the title restored and relabelled cleanly on the finished thread.
A rename on an archived thread also works, which is why an archived thread always loses the label.
Firstmate's own rename command ran only against the fake T3 server, with the hold, answer, cleanup, watcher, and capability suites, because this worker had no sign-in for the live one.

## 17. Every check-in opens with the high level objectives (5 November 2026)

![A Bearings digest with made-up objectives: a High level objectives block sits above Captain's Call and the other three sections](media/objectives-in-bearings.svg)

The ask:

> I also want a Hoi or Bearings to announce our like high level objectives which I think you called it directions, although I'm not even sure why you called it directions. But yeah, I'm just gonna refer to it as our high level objectives. Um, which is kind of a good thing to just be reminded of anytime we're getting our bearings or any time we're checking in on what's happening.

What was built:

- One small reader, `bin/fm-objectives.sh`, returns the bullets under `## High level objectives` in this home's private `data/OBJECTIVES.md`. A missing file or section means none, and no error.
- Bearings gets them as an `objectives` field and opens every digest and file report with one short line each, above the four sections.
- A normal `/ahoy` recap opens with the same block. It may run that one reader and still nothing else. When `/ahoy` falls back to Bearings, the objectives arrive through Bearings, so they are not printed twice.

The choices made:

- **The block is not a fifth section.** The four sections always render, and an empty one says so. A home with no objectives has nothing to report, so the block is simply left out.
- **The chat shortens, the reader does not.** The field carries each objective's full text, and the chat writes the short line.
- **The Bearings board is unchanged.** The chat digest beside it carries the objectives.
- **One name throughout.** Tracked text says "high level objectives", and the captain approved renaming the private file to match, so it is now `data/OBJECTIVES.md`.

The evidence is the Bearings snapshot suite, with new cases for objectives present, section missing, and file missing, all using made-up objectives. The present case also plants lookalike bullets above and below the section, because the real file has one above it.
The skill wording itself has no automated test, so the first real `/bearings` and `/ahoy` after landing are its proof.

## 18. Priorities, objectives, and ideas in one place (5 November 2026)

![A Bearings digest with made-up items: Priorities and High level objectives open it, and Ideas follow Charted Next](../docs/media/fork/focus-and-ideas-in-bearings.svg)

The ask:

> honestly I would actually like a bit more of just um high level objectives.md and priorities.md and then backlog.md if we need one.

And on open threads:

> I do think open threads functions in every way like your backlog. It's just an idea that hasn't gotten any work done about it yet because these days I still ask you it's like hey what's open right now and you give everything from your backlog but you really should also r tell me about the open threads as well right so then I can like see if I want to move on them. So I personally like to merge backlog with open threads.

What was built:

- `bin/fm-objectives.sh` now reads two plain bullet lists, `data/priorities.md` and `data/high-level-objectives.md`. A missing file is an empty list.
- Bearings and `/ahoy` open with the priorities and then the high level objectives.
- The backlog has an `idea` kind. An idea is never dispatched, never counts as ready, and never reads as waiting on the captain.
- Bearings shows ideas after Charted Next: a count, the newest few, and the command that lists them all.
- Changing an idea's kind turns it into work.

The choices made:

- **One state word does most of the work.** The backlog row reader reports a queued idea's state as `idea`, so spawn and every other `queued` check refuse it without each learning about ideas.
- **`tasks-axi` itself is unchanged.** It has no notion of an idea, so its `ready` output is filtered on the way out, in the wrapper and in the startup digest.
- **A captain hold on an idea is refused.** An idea with a stray hold from before this change still reads as an idea, not a decision.
- **Rows are `{text}`.** The old `**Name:** text` shape is gone, because the files are plain bullets now.

The evidence is the suites for the snapshot, the fleet view, the wrapper, session start, captain holds, and dispatch, with new cases for each refusal and for promoting an idea to work.
The skill wording has no automated test, so the first real `/bearings` and `/ahoy` after landing are its proof.
The private files and the migration of open threads into the backlog are left to Firstmate, with the captain's look.

## 19. The card's status spot, and Testing (5 November 2026)

![A worker's card through its life: Working, then Testing during its no-mistakes run, Waiting for captain while only the captain can unblock it, Testing again once he answers, and Working when the run ends, with the title plain throughout](media/crew-card-status.svg)

An illustration of the card, not a screenshot: the T3 Code with the status spot is staged, not yet installed, so this is proven against the fake T3 server.

His words:

> Replace fm-t3-captain-label.sh's title prefix with the new status label, and show Testing while a worker is in a no-mistakes run.

What was built, in Firstmate alone, on the T3 fork's new crew card status:

- `Waiting for captain` now sits in the card's status spot, and Firstmate no longer renames a thread at all.
- A ship's card reads `Testing` while its no-mistakes run is active, and clears when the run ends.
- Waiting for captain wins when both apply, and Testing comes back when the wait ends if the run is still going.
- Because the label takes the status spot, a waiting card no longer reads Done beside it, which closes the half left open in section 16.

The choices made:

- **`bin/fm-crew-state.sh` decides whether a run is active.** Its reading of working or parked at a gate is the answer, so no second copy of its run attribution exists. A run it cannot read leaves the card as it is.
- **A PR with green checks is not Testing.** The run may still be watching the PR, but `bin/fm-crew-state.sh` reads that as done, so the card clears.
- **Only the watcher's pass looks for new runs.** A hold or an answer updates the workers already labelled, so it never waits on a run read for every worker. Testing can therefore lag a run's start or end by about a minute.
- **An older T3 is told nothing it would refuse.** Its tool list shows it has no label, so holds and cleanup carry on, and the record stays so the card catches up after an update.
- **The record is the worker's folder.** An empty folder means the card may carry a label, so a run needs no new kind of record.

The evidence is the label and T3 helper suites against the fake T3 server, with new cases for Testing, the order of the two labels, a scout, an older T3, and the watcher finding a run on its own.

## 20. Refresh context, FirstMate's half (5 November 2026)

His words:

> I want my experience on the front end to stay the same it's as if I've gotten a new first mate thread but in the back end it essentially swaps out the thread and starts a new one.

> when I click this button, it essentially dumps the old thread or it stows, does whatever stowing it needs. It dumps the old thread and then creates a new one and runs bearings on it. And the front end experience for me stays exactly the same.

And then, changing that last part:

> Actually for the first mate refresh button, don't run bearings on new first mate thread.

The T3 side landed first. What was built here:

- `Context refreshed.`, T3's plain opening message for the new session, is operational and not the captain speaking. The session starts and takes the helm, replies in one short line, and runs no Bearings.
- `/stow` from T3 finishes without asking anything. What it would have asked becomes a held decision, so the next session's digest and Bearings carry it.
- `tests/fm-session-swap.test.sh` runs the swap with real processes. No lock or watcher code had to change: the proof found the handover already works.

The choices made:

- **The classifier owns the opening message.** `bin/fm-operational-input.sh classify` recognizes the exact text, so the dialog mirror, the Pi branch, and Calm all treat it as machinery with no second rule. Captain words that happen to be exactly `Context refreshed.` read the same way.
- **`/ahoy` stays as it was.** Its only change is that this message is not a captain boundary, so a first real `/ahoy` after a refresh still gets Bearings, because the captain asked for it.
- **Every `/stow` on T3 is treated as the button's.** The message looks the same whoever sent it, so a `/stow` typed in T3 also asks nothing, and its questions wait in held decisions.
- **The swap test runs both fates of the Stop hook.** Whether Claude kills a running hook when it is signalled is its own choice, so the hook dying with the session and the hook living on as an orphan are both proven.

The evidence is that suite, seven cases: the lock passing over, a session beside a live holder staying read-only, the dead session's Stop hook changing nothing, and a wake queued during the swap reaching the new session with one watcher left, on the supervision host and on the plain arm.

Real Claude ran the swap too, in a throwaway home on T3's launch flags, with no way to reach the real one. It exited about half a second after SIGTERM and took its Stop hook and watcher with it, and the next session took the lock and kept the thread id. `Context refreshed.` ran no Bearings in five sessions out of five, four on Haiku and one on Opus, and a real `/ahoy` after it still gave Bearings. An undecided question before `/stow` became a held decision, and the next session's Bearings listed it under Captain's Call.

The real home's own lock has not been exercised, by design. The first press of the button after this lands is that proof.

## 21. Every fork feature in both documents (6 November 2026)

![FirstMate's crew in the T3 Code sidebar: one worker's card reads Waiting for captain, another reads Testing, and a third shows only its age](../docs/media/fork/worker-card-status.png)

The ask:

> Check that the fork has all of its features, meaning all of its deviations from upstream, documented both in the short description in the root README and in the full account with screenshots in `FORK.md`.

The check read the whole diff against upstream, not just commit subjects.
What changed:

- `FORK.md` gained four entries it was missing: crew lineage, the live thread record, the credential guard, and the telemetry warning.
- Existing entries were corrected or filled in: Muse and Antigravity were missing, OpenCode's refusal now states the verified reason, and the restart and approval entries now say what the code does beside them.
- The README's fork section is now one short line per feature, each linking to its `FORK.md` entry, with every feature present.

The choices made:

- **The card picture is now a real screenshot.** The card status was an illustration while the T3 Code with the status spot was only staged; it is installed now, so a throwaway T3 with made-up projects took its place. The labels were set by FirstMate's T3 client on idle threads.
- **The approval picture reuses measured numbers.** 10.8 s and 41 ms are the two live probes of 3 November, one each.
- **Crew lineage, the thread record, the credential guard, and telemetry get no picture.** The crew already shows in two pictures, and the other three have nothing to show.
- **The Bearings picture moved to `docs/media/fork/`**, so it lives once, and this devlog links to it.

## 22. Refresh context gives way to /clear (6 November 2026)

His words:

> I just tried out the slash clear and it works really well. Um so I think we can essentially abandon our first mate refresh button because you know we can always just run stow and run clear ourselves and that seems fine and and I sometimes even prefer to not run STO because I can save tokens that way

Upstream T3 Code now starts a fresh session on the same thread with `/clear`, which is what the Refresh context button already did underneath.
The T3 Code fork is dropping the button, so FirstMate drops its half of entry 20:

- `Context refreshed.` is an ordinary message again: no special kind in `bin/fm-operational-input.sh` or the Calm mod, and no rule for it in `AGENTS.md` or `/ahoy`.
- `/stow` behaves the same on T3 as anywhere else, so it can ask questions again.
- The Refresh sections in `FORK.md`, the README and the T3 Code backend doc are gone.

The choices made:

- **The swap test stays, renamed for `/clear`.**
  `/clear` ends the old Claude process and starts a new one exactly as the button did, so the lock passing over, the dead session's Stop hook changing nothing and supervision re-arming still need proving.
  It is now `tests/fm-t3-clear-session.test.sh`, and the backend doc describes `/clear` in place of the button.
- **The dated real-Claude check stays, trimmed to the process facts.**
  The parts about `Context refreshed.` and the button's `/stow` backed nothing any more.
- **One thing to keep in the T3 Code fork.**
  Its Claude adapter waits for the old process to exit before the new session opens; upstream does not, and without that wait the new FirstMate session can come up read-only.

## 23. Decisions as their own threads, FirstMate's half (6 November 2026)

![A captain call's decision thread: on top of the sidebar once held, unread with its age reset after an update, snoozed for Later, settled when he replies, and archived a day after the call is answered](media/decision-thread-lifecycle.svg)

The ask:

> show the needs me um items with all of its original context in T3 code ... in a running chat sometimes it gets lost, like what needs me, and when I get reminded of what needs me, I'm often only shown the the summary snippet, but not the original context that it came with it.

> it's also yeah a place that first mate can always check like what still needs me um and it doesn't have to mention it again. It can just sort of check if all of that is still up to date. If it is, assume the captain's looking at it.

Of the mocked-up directions he chose the one where each decision is its own thread:

> everything at the top level needs my attention. Everything one layer deep, such as like the first mates workers, they don't need my attention.

The T3 Code fork draws the threads; this is FirstMate's half, which keeps them true:

- **The original words are kept.** Before FirstMate raises a call in chat it saves the same text, the question, the options, and any report or picture with `bin/fm-captain-hold.sh context`. Telling him something new about a call adds an update with a one-line "what changed".
- **A level-triggered sync**, `bin/fm-t3-needs-me.sh`, runs after every hold, answer, and context, and once a minute from the watcher. It reads only structured records and gives each open call one thread: on top while it is live, snoozed until its date for Later, settled when answered, then archived a day later. An update marks the thread unread, so its age goes back to the time of the update.
- **His reply is an ordinary message.** T3 sends it into FirstMate's chat with a `needs-me-task:` line naming the call, and FirstMate records his words exactly as for any answer.
- **Chat stops repeating.** While the threads match the records, Captain's Call gives the count and names only decisions that are new or changed since FirstMate last named them.

The choices made:

- **His own moves stand.** If he settles, snoozes, or archives a decision thread himself (replying settles it), the sync leaves it so until FirstMate's records for that call change. A reply that leaves the call open gets an update, which brings it back to the top.
- **Long-waiting and blocked calls go to Settled, not the top.** Bearings already keeps those out of Captain's Call; they stay findable and come back up when they turn live again. (Long-waiting calls were moved back to the top in entry 24.)
- **One T3 call per pass.** The whole pass runs in one session, and creating a thread is retried under the same request id, so a lost reply never makes a second thread.
- **Secondmate homes make none.** Their calls already reach him through the main FirstMate.

## 24. A call that has waited long stays at the top (6 November 2026)

The rule behind the decision threads, in his words:

> it should be at the same level as first mate ... everything at the top level needs my attention. Everything one layer deep, such as like the first mates workers, they don't need my attention.

Entry 23 sent calls that had waited a long time to Settled, to match Bearings' Captain's Call. That was wrong under this rule: a call that has waited a long time still waits on him.

- **Aged calls are active threads now.** `bin/fm-t3-needs-me.sh` treats a call past the aging threshold exactly like a live one: on top of the sidebar, counted in the waiting total, and named in chat while new or changed.
- **Blocked calls stay in Settled.** They wait on other work, not on him, and come back up when they unblock.
- **Bearings is unchanged.** Its Captain's Call still lists only live calls and shows long-waiting ones as gates; the two views now differ on purpose.
- **Threads settled under the old rule come back up** on the next pass, since the wanted state for those calls changed.

## 25. A call gets its day when it becomes actionable (7 November 2026)

![A call raised on day 0 that waits on other work until day 3: before, it went from Settled straight to Later; after, it is open for a day from day 3, then goes to Later](media/decision-day-starts-when-actionable.svg)

Since 7 November a decision thread moves to the Snoozed shelf (Later in the Needs me tab) a day after it was raised or last updated, so the open list shows only the last day's calls.
The nightly review of that change kept finding gaps about when a call's day starts.
The worst: a call waiting on other work that became actionable more than a day after it was raised went straight to Later, so it never showed as needing him.
Of the two options FirstMate put to him, he took its lean:

> Go with ur call for 2-5

- **One rule.** A call is open under FirstMate's card for a day from when it last became actionable, then goes to Later.
  It becomes actionable when it is raised, updated with `context --changed`, or turns live from deferred or blocked: its `--until` date arrives, it is re-held without that date, or its blocker clears.
- **One small record.** Each call's sync record in `bin/fm-t3-needs-me.sh` now keeps `activeSince`: empty while the call is deferred or blocked, and stamped by the first pass that sees it actionable again.
  This replaces the special case for dated holds, which counted from the `--until` date.
- **His own moves still stand.** Moving a call to Later never overrides a snooze, settle, or archive he made himself.
- **Records from before this change** have no stamp, so their day counts from the raise and updates alone, and nothing jumps back to the top on upgrade.

The evidence is `tests/fm-t3-needs-me.test.sh`, against the fake T3 server: a due dated hold, a deferred call re-asked early, and a call whose blocker clears four days after it was raised are each open for a day, then shelved.
The last two cases fail on the code before this change.

## 26. The Bridge opens with the objectives (7 November 2026)

![The objectives file on the left, with its heading, preamble, and local file pointers left behind; on the right, the Bridge tab with the objectives above the decisions](media/bridge-objectives-sync.svg)

The ask, while looking at the Needs me tab:

> Also, I'm considering turning Needs Me into Like a bit of a Bit of like a first maid's I don't know like overview panel. So I don't know what to name the the the tab but I want to start putting high level objectives in here as well. Just so I can constantly be reminded what my objectives are.

He then picked the name Bridge.
The T3 Code fork draws the tab and took a new tool, `t3_objectives_set`; this is FirstMate's half, which keeps the list there true:

- **The objectives file stays the source.** The same sync that keeps the decision threads true, `bin/fm-t3-needs-me.sh`, now also builds the Bridge's list from `data/high-level-objectives.md` on every pass and pushes it only when it changed since the last push T3 accepted.
- **Only the bullets travel.** Each objective keeps its bold name and its text; the heading and preamble stay in the file, and the `Last reviewed` day rides beside the list, where the Bridge shows it.
- **Local file pointers are left behind.** A trailing sentence that only points at a file on this machine, such as where the decisions so far are kept, would mean nothing on the Bridge, so it is dropped.
- **Nothing is ever dropped to fit.** Past T3's 8,192-character limit every objective stays and each long text is cut, ending in an ellipsis, and the sync says so.
- **No file clears the Bridge once.** An absent file, or one with no bullets, clears the list a single time rather than on every pass.
- **A failed push never holds the decisions back.** It is reported and tried again on the next pass, backing off after three failures in a row the way a decision does, and a T3 without the tool is skipped quietly.

The choices made:

- **The name and text are joined with a dash**, as the fork's README shows, rather than the colon the file uses.
- **A pointer goes with its whole sentence.** "Added from the 5 November journal, which holds the full details: (path)" goes entirely, since without the path the sentence points at nothing; a sentence with no path, such as "(same file)", stays as written.

The evidence is the decision sync suite against the fake T3 server, with new cases for the payload's shape on made-up objectives, the 8,192-character limit, a push only when the list changes, a failed and an unproven push retried, the clear, the back-off, and an older T3.
The first push to the live T3 was left to FirstMate after landing.

## 27. "Restart when no worker is running" is a hook in the watcher (7 November 2026)

![Before, the idle hook waited for two quiet 30 second polls; after, the watcher rings it on the turn-end itself and it fires about a second and a half later](media/fleet-idle-doorbell.svg)

The ask was to restart T3 Code "the next time no worker is running", as a standing kind of instruction:

> going forward, I might give you such commands like restart next whenever available or okay to restart when next available. Such commands should essentially make you watch each worker status and when active workers reaches zero you run the restart.
>
> (7 November 2026)

He noted that such instructions had not been followed well before.
FirstMate first armed a watch that polled every 30 seconds and restarted after two quiet polls in a row, and explained why checking on each worker's reply would miss the moment: the watcher quietly absorbs routine turn-ends, so FirstMate never sees them.
His answer:

> Oh why don't you just build it into the watcher then? Like a watcher seems like the perfect place. ... It also sees if there's an outstanding hook ... and if there is you know run the hook and then gives it to first mate.

What was built:

- **The watcher rings a doorbell on every worker event.** Each time it sees a worker's status write or turn-end, it rings once as soon as it notices, and again after its usual linger, before it decides whether to wake FirstMate or absorb the event. Routine turn-ends it absorbs ring it too.
- **A watch can listen for the doorbell.** `bin/fm-procevent-when.sh arm --on-worker-event` makes a condition->action watch re-check at once on a ring, with its interval kept as the backstop. Everything the watch already guaranteed stays: the action is trust-bound, fires at most once, and FirstMate gets the outcome as an ordinary wake.
- **A generic "is anyone mid-turn" check.** `bin/fm-fleet-idle.sh` exits 0 only when no worker of this home is inside a turn or still running its own work. A worker whose state cannot be read counts as busy, so an unreadable worker never lets a restart through. FirstMate's own session is not a worker.

The choices made:

- **The watcher only rings; the watch decides.** The watcher never runs the condition or the action itself, so a slow check can never hold up supervision, and the existing trust and fire-once rules apply unchanged. Building the check into the watcher directly would have meant a second copy of those rules.
- **The check reads each worker's live session and its running processes, not its status log.** That keeps it cheap enough to run on every event, and it means a worker sitting in a long command counts as busy even if it last wrote `paused:`.
- **A worker's own background work counts too.** While this change was being built, the interim 30 second watch restarted T3 Code while its worker sat in a `paused:` wait on its own background test run, and the restart cut that run. So a worker whose session is idle still counts while any process it started is working inside its worktree, such as a test run or a dev server. Its agent, the agent's process group, and the agent's parent shell are left out, so a paused wait on something outside, like captain feedback, still reads idle.
- **A worker whose agent does not mark turn ends**, such as a non-Claude worker on T3 Code, is caught by the interval instead.
- **The restart itself stays private** to this home; only the general "do X when the fleet goes idle" pattern is shared.

The evidence is the regression suites, plus a timing run with the watcher running, absorbing, and scanning once a second: a routine turn-end fired a watch with a 10 minute interval 1.1 to 1.8 seconds later, in five runs at the watcher's default 30 second linger.
In a real home the watcher notices a turn-end on its next scan, which comes within 15 seconds by default.
Tests also show a busy worker holding the hook back, an idle worker's background job holding it back while its agent does not, the hook firing once and never again, and the interval still firing it with no event at all.

## 28. Open calls stay at the top until answered (8 November 2026)

A comparison of this fork with upstream FirstMate found that entry 25's rule hid calls: a decision thread stayed under FirstMate's card for a day after it last became actionable, then moved to the Snoozed shelf (Later) with no return date.
There it stopped counting in the waiting total while the call was still open, which goes against upstream's intent that silence and batching never hide a decision.
His answer:

> Okay, um let's not snooze it.

- **No more day at the top.** `bin/fm-t3-needs-me.sh` keeps a live or long-waiting call as an active thread under FirstMate's card, counted as waiting, until it is answered or closed, however long it waits.
- **The bookkeeping went with it.** The one-day timer, the `activeSince` stamp in each call's sync record, and the T3 helper's "shelve" flag existed only for that rule, so all three are gone.
- **Everything else is unchanged.** A call deferred with `--until` still sits snoozed until its date, a blocked call still waits in Settled, his own snooze, settle, or archive still stands, and chat still names only new or changed decisions.
- **Calls the old rule shelved come back** on the next pass, since the wanted state for those calls changed.

The evidence is `tests/fm-t3-needs-me.test.sh`, against the fake T3 server: a call raised a week ago, a dated hold a day after its date, a deferred call re-asked early, and a call whose blocker cleared all stay under FirstMate's card, and a thread the old rule left on the shelf comes back.

## 29. Chat lists every decision again; the threads are an extra track (8 November 2026)

> I don't think [upstream's] version was working very well because I was only ever getting a one-liner, like a summary about the decision, when it gets restated. And my thinking is we can keep that one-liner question. We can essentially keep um the upstream intention, but we create an additional track to track the decisions and its like evolution in full detail. So I'm thinking it's an additional track rather than overriding the default
>
> — 8 November 2026

Entry 23 made chat stop repeating: while the decision threads matched the records, Captain's Call gave a count and named only new or changed decisions.
That overrode upstream's listing instead of adding to it, so this round puts the listing back and keeps the threads beside it.

- **Captain's Call lists every open decision again**, one short line each, exactly as upstream does, whether or not T3 is in sync.
- **The decision threads are unchanged.** Each call still has its own thread carrying its full context and every update, created, snoozed, settled, and archived as before.
- **The count machinery is gone.** `bin/fm-t3-needs-me.sh status` and `mentioned`, the record of what chat last named, and the in-sync mark existed only for the count rule, and nothing else read them.

The choices made:

- **The text matches upstream again** in `AGENTS.md` section 9 and in Bearings' Captain's Call, so later upstream changes there merge cleanly.
- **Recording a call's context before raising it stays**, because the threads show those words; the `captain-hold-lifecycle` skill's own trigger already covers when to do it.

The evidence is `tests/fm-t3-needs-me.test.sh`, which still proves every thread placement against the fake T3 server, now by reading the threads directly.

## 30. Review boards pass each message on at once (8 November 2026)

![Before: after a Send the board stops listening until the worker finishes the round, so a second Send waits for minutes. After: the board keeps listening, the worker says "got it" at once, and every Send reaches it as its own note.](media/live-review-board.svg)

> the messaging between the lavish board and first mate is too janky ... I would like it if we can actually understand why it's so delayed, like the responses from lavish to the workers... It's definitely not immediate.
>
> — 8 November 2026

Two things were behind it.
Each board round was one batch: after a Send, the board stopped listening until the worker finished the whole round and handed its reply back, so anything sent meanwhile waited on the board with no sign it had been seen.
And a note could be lost outright: a layout scout reported its decision, the captain answered on its board a minute later ("So B is good. I like B."), and FirstMate, which never sees a worker's board notes, completed the scout's decision and cleaned the scout up with the note unread.

The fix he asked for:

> Yeah, if that chat actually functioned more like a back and forth and any new messages I send it, it's sent to the worker as a steer. That would be ideal.

What was built:

- **The board keeps listening.** Once a round's note is in the worker's steering inbox, the same listener waits for the next Send, so every message reaches the worker as its own note the moment it is sent.
- **The worker says "got it" at once.** Its instructions now ask for a one-line reply on the board as soon as it reads a note, before working it, and its full reply when the round is done.
- **A reply answers only its own rounds.** The re-arm takes `--through <round>`, so a note that arrived while the worker was busy stays open until it is answered.
- **Nothing is dropped at cleanup.** Cleanup refuses, even when forced, while a worker's board holds a note nobody has read, the wake drain lists such notes for FirstMate, and completing a decision names them.

The choices made:

- **It needs a Lavish that posts replies on its own** (0.1.80 and later); an older one keeps the one-batch rounds, because its reply can only ride the next listener.
- **The listener stops if a note cannot reach the worker**, so a failed delivery never lets the board take in more messages nobody can read.
- **How fast a busy worker sees a note depends on its runtime.** Measured on this Mac, a T3 Code worker gets it right after its current tool call; tmux was not installed and Herdr was not driven, so terminal workers are not measured.
- **Lavish marks notes Done on any reply**, the "got it" included, so that reply is what tells the captain the worker has the note.

The evidence is the new `tests/fm-procevent-lavish-live-steer.test.sh`, which replays the sequence against a stand-in Lavish, plus new cleanup, decision-completion, and drain cases.
A probe against a private Lavish 0.1.96 server confirmed that a reply posts while the listener is live without ending it, and that a note sent mid-round comes back on that listener at once.

## 31. Rebased work lands when it is the same work (8 November 2026)

![Approved at X; after another task lands and the worker rebases, X' with exactly X's changes lands, while an extra commit Y or an edited X* is refused](media/rebased-landing.svg)

On the evening of 8 November three `local-only` tasks on one project were refused at landing one after another and had to be landed through extra record-keeping tasks.

> Landing tool fix we wanna know upstream intention - why only issue for us
>
> — 8 November 2026

Upstream's landing records the commit a task reported done at and lands only that commit ([#7782](https://github.com/kunchenguid/firstmate/issues/7782)).
That stops a worker that was steered after its approval from slipping unfinished commits into the landing.
It bites here because several projects run `local-only` with yolo and many workers at once: each landing moves main, the next worker rebases as its instructions say, and its rebased commit is no longer the recorded one, so the approval had to be given again for unchanged work.

> Ok landing tool fix is go
>
> — 8 November 2026

What was built:

- **A rebased branch lands when it is the same work.** Its commits must match the approved ones one for one by exact content, in the same order, and it must still fast-forward main.
- **Anything else is still refused, and the refusal says why.** An extra, edited, reordered, squashed, or merge commit is refused with the commits that differ named.
- **The worker's second "done" counts too.** A done report naming the rebased commit is accepted by the same check, so the task does not look blocked before landing.

The choices made:

- **Exact content, whitespace included.** Git's usual patch comparison ignores whitespace, which would let an indentation-only edit pass as unchanged, so the check compares patches verbatim, binary files included.
- **Commit messages may differ.** The approval is about what changes, so rewording a message keeps the work the same.
- **The approval stays where it was given.** The task keeps the commit it first reported as its approved one, and the landing records the rebased commit it actually landed.
- **The same rule with or without yolo.** A rebase that carries exactly the approved changes is the approved work, so it needs no new approval either way.

The evidence is two new cases in `tests/fm-merge-local.test.sh`: a rebased, reworded branch lands and is recorded, and extra, amended, whitespace-only, merge, reordered, and squashed variants are each refused with the differing commits named.
Swapping the verbatim comparison for Git's whitespace-blind one makes the whitespace case fail, which shows the test guards it.

## 32. The card says Working as soon as the worker picks up a reply (9 November 2026)

![A worker's card while a captain call is open: Waiting for captain, then T3's own Working the moment the reply reaches the worker, then Waiting for captain again if the turn ends with the call still open](media/crew-card-turns.svg)

With review-board replies reaching workers in seconds, one gap was left on the T3 card:

> Now the only thing that's still to be refined is when I reply I can see that the agent's working, but I don't immediately get an update to the T3 code thread. Like T3 code thread will continue to say waiting for captain until you action it or something?
>
> — 9 November 2026

The card read `Waiting for captain` for as long as the captain hold was open, and the hold stays open until firstmate records the answer, so the card kept waiting while the worker was visibly at work on the reply.

What was built:

- **The wait shows only between turns.** While the worker works, the label comes off and T3 shows its own Working state. "Works" means T3 reads the thread busy, or a message is still unread in the worker's steering inbox, which covers the moment the reply lands before T3 reports the turn.
- **It comes back when the turn ends with the call still open**, so a worker that returns still needing the captain shows it again.
- **No new polling.** Delivering a message to a T3 worker re-syncs the card at once. The watcher's existing wait on T3 now reports which runs it saw active, so a run that ended, during a wait or between two, makes the card sync due straight away with no extra server call.

The choices made:

- **The hold itself is untouched.** The label is display only; the call stays open and is answered exactly as before.
- **One sync at a time.** The delivery and the watcher can now sync at the same moment, so a sync that read the worker before a newer event could have written its card last. Syncs now run one at a time, and one that arrives during another asks it to run again.
- **A turn that cannot be read leaves the card alone**, as an unreadable hold or run already did.
- **`Testing` keeps its meaning.** A ship mid-turn through an open call with an active run shows `Testing`, and the wait returns on top when the turn ends.

The evidence is four new cases in `tests/fm-t3-captain-label.test.sh`: the wait follows the turn (idle shows it, busy or an unread message hides it, the turn's end brings it back, an unreadable turn changes nothing); a delivered message drops the wait within seconds with no watcher running; racing syncs leave no lock behind and a killed sync's lock is taken over; and a real watcher brings the wait back when the run ends, well before its once-a-minute pass.

## 33. A worker that closes its own board is not told to close it (10 November 2026)

Because review boards now keep listening (entry 30), a worker that finished a review and ended its own board got a note straight back: the review result "is terminal ... stop and conclude the review".
The listener had heard the worker's own close and passed it on as if the captain had ended the board.
Upstream has nothing listening at that moment, so it never sends that note.

The captain's go-ahead on the proposed fix:

> yeah ok do this
>
> — 10 November 2026

What was built:

- **A board the worker ended itself is filed quietly.** Lavish records who ended a session; when it was the worker and the board carried nothing, the round is marked handled and the board retires, exactly as the worker's own acknowledgement would, with no note and no doorbell.
- **A board the captain ends still tells the worker**, as before.

The choices made:

- **The captain's words always get through.** A worker-ended session that still carries something the captain sent is delivered as before, because quieting it would drop that message.
- **The fork moves back toward upstream here** rather than adding a new difference: with nothing to hear the worker's close, upstream sends no note either.

The evidence is three new cases in `tests/fm-procevent-lavish-live-steer.test.sh`: a worker-ended board leaves no note, is filed as handled, and is retired and never polled again; a captain-ended board still delivers the stop-and-conclude note and stays open; and a worker-ended board that still carries a message is delivered.

## 34. Bridge decisions become one list, sent with every change (10 November 2026)

![Before: each call passed through a sync file per call, a series of thread calls, and a hidden thread per call; after: FirstMate sends one list in one call and T3 keeps it in one file](media/bridge-decisions-one-list.png)

Each open captain call on T3's Bridge tab was a hidden, agent-less T3 thread, and FirstMate created, settled, snoozed, archived, and read back each one separately.
A scout found that nothing the Bridge shows needs a thread, and that one update had been failing every 15 minutes because T3 refuses to mark a thread unread when it never ran.
The captain took the scout's recommendations: T3 keeps the decisions as one list, the Later section goes, the old threads are archived at the switch, and an answered decision vanishes at once.
On where the list lives, the one condition:

> Yeah, I mean, wherever makes sense, just make sure that it's updated at the same time.  As 1st mate's internal records.  That's all I would want from it. Rest go with ur rec
>
> — 10 November 2026

The T3 Code fork's side landed first, with the new `t3_decisions_set` tool.
This entry is FirstMate's side:

- **One call carries the whole list.** When T3 offers the tool, the sync sends every open call in one `t3_decisions_set` call, built from the same records as before: the captain holds, how long each has waited, and each call's recorded context.
  A call deferred to a date carries that date and waits under Scheduled; a blocked, answered, or released call is simply left off.
- **Same step as the records.** Every hold, answer, reconcile, and context already ran the sync before returning; now that sync is one cheap call, so the Bridge changes in the same command that changes FirstMate's records.
  The watcher's minute pass stays as the backstop.
- **Failures are no longer silent.** A list T3 refuses is reported and sent again on the next pass, and the third refusal in a row wakes FirstMate with T3's exact error, once per run of failures.
- **The switch happens once.** The first list T3 accepts archives every decision thread FirstMate has on record and deletes its per-call sync records; an archive that fails is tried again on the next pass.
- **Older T3 keeps working.** A T3 without the tool still gets the decision threads, unchanged, until the fork's next build removes them.

![The Bridge after the switch, with made-up decisions: objectives on top, then Needs you and Scheduled, and no Later section](media/bridge-decisions-list.jpg)

The choices made:

- **The list is sent on every pass that has something to show**, not only when it changed, so a T3 that lost its file is filled again within a minute; T3 treats an identical list as no change.
  An empty list is sent once and then not again.
- **A decision T3 would refuse is left off and named**, rather than letting one oversized field block every other decision.
- **The thread path stays for now** because the installed T3 may not have the tool yet; it is marked for removal with the fork's build 2.
- **Update FirstMate first, then T3**: the fork's new build shows only the list, so its Bridge stays empty until FirstMate sends one.

The picture of the Bridge is the fork's own, from its build, with made-up data; the diagram is the scout's.
The evidence is seven new cases in `tests/fm-t3-needs-me.test.sh` against the stand-in T3, which now offers the tool with the fork's bounds: the list's exact shape and contents through holds, deferrals, blocks, updates, and answers; a resent list leaving the captain's answer in place until the records change; the one-time switch, including a failed archive retried; three refusals waking FirstMate once per run; an out-of-bounds decision left off without blocking the rest; no list without FirstMate's thread; and the watcher turning the alert into one durable wake.

## 35. The card's status is worked out, not remembered (10 November 2026)

![Before: hooks in the hold command, the watcher, and cleanup fed a separate list of worker-to-hold links, and each sync re-asked every hold one by one; after: one pass reads the backlog's holds once and each worker's state, and changes only the cards whose label differs, in one T3 session](media/crew-card-projection.svg)

A review of both public forks asked where an implementation still followed an older requirement:

> I'm curious if there are other occurrences of this sort of like outdated or implementations based on outdated requirements and causing a lot of headaches and things to be non-elegant such that when you review the intention of that implementation again, you wouldn't arrive at the same approach. ... These are going to be forks that are public so I kind of appreciate some elegance to it.

The card label was one: it says what FirstMate already knows, yet it kept its own list of which worker each hold was for, re-asked the backlog about every copied link, and was fed by hooks in seven places.
The captain's answer to the review:

> Okay, in terms of the both forks, go with the recommended and the optional.

What was built:

- **One pass, no list of its own.** Every update works out each live T3 worker's label from the backlog's holds, read once, and each worker's current state, then changes only the cards whose label differs, all in one T3 session.
  A hold now names the worker it was raised for as a field of the fleet snapshot, so nothing re-reads the hold's text to find it.
- **More of what only FirstMate knows.** Between turns, a worker waiting on an answer from FirstMate, a blocker, or its own declared pause reads Waiting; finished work reads Ready; a failure reads Failed.
  Waiting for captain and Testing keep their meaning, and while the worker works the card shows T3's own Working, as before.
- **The same triggers.** A hold, an answer, a message delivered to the worker, or a T3 run ending updates the card within seconds, and the watcher's minute pass is the backstop, which now also restores a label a T3 restart lost.

The choices made:

- **Measured before replacing the list.** With eight T3 workers and two open holds, the old per-hold sync took 1.7 to 5.4 seconds and its minute pass 9 to 14; the new pass, which does both jobs, took 1.5 to 4.2, on the same busy machine.
- **The labels are complete enough for T3 to trust.** T3 Code's next change shows FirstMate's label in place of guessing "Waiting" from any process a worker leaves running, so every wait FirstMate knows of now has a word, and the docs say what T3 can rely on.

The evidence is the moved suite, now `tests/fm-t3-crew-status.test.sh`: every earlier case passes on the new pass (origin holds, a pending steer, Testing and its start time, cleanup, a T3 that is down or has no labels), with new cases for Waiting, Ready, and Failed between turns, a restart that loses labels, and an unreadable backlog leaving every card alone.

## 36. A T3 restart has one owner, FirstMate's half (10 November 2026)

![Before: Firstmate read the server's process id with lsof and ps, refused the main's first tool call when its lock named a dead process, and steered every working or waiting worker; after: T3 reports its own start time, its note brings any main to session start, and only workers that have not reported since the restart are steered](media/t3-restart-single-owner.svg)

The same review of both public forks found restart recovery built on a premise that had since changed.
On 28 October T3 resumed nothing after a restart and nothing woke FirstMate, which justified reading the server's process id, refusing the main's first tool call, and steering every worker.
T3 now resumes the runs it cut, and its half of this change tells every pinned coordinator about every restart and reports its own start time.
The captain's answer to the review:

> Okay, in terms of the both forks, go with the recommended and the optional.

What changed on FirstMate's side:

- **T3's start time is the restart identity.** FirstMate reads `serverStartedAt` from T3 instead of the listening process's id and start time, so it no longer runs `lsof` and `ps` for it, and a server reached at a non-loopback address is covered too.
- **No reminder hook on the main.** T3's note opens whatever message reaches the main after a restart, the resume of a cut turn or a note on its own, so the first-tool-call refusal is gone, and a Codex or other main is covered the same way as a Claude one; the credential guard in the same hook stays.
- **Fewer redundant steers.** A worker whose current status line was written after the restart has already resumed and said where it stands, so it is left alone; a worker that is merely busy again is still steered, since being busy does not show it checked what the restart took, and an idle worker whose wait vanished is steered as before.

The choices made:

- **The status line's own time decides "since the restart".** Nothing watched the status files at the moment of the restart, so the line's `[at=]` stamp is the only witness; it must be later than the restart's whole second and not in the future, and it only ever spares a line from distrust, never makes an older line current.
- **No fallback to process ids.** A T3 without the restart time reads as unknown, as a remote server always did, since FirstMate needs the paired T3 Code fork anyway.
- **A new record name.** The handled restart is now recorded as a time rather than a process id, under a new name, so the first session start after this lands records it quietly instead of reading a format change as a restart.

## 37. The model routing table on the Bridge (10 November 2026)

The ask:

> I want to create a model routing table in the bridge tab of T three code.

T3's half added a read-only Model routing section to the Bridge and a tool to fill it.
FirstMate's half sends its routing table there, the same way it already sends the high level objectives.

What it looks like, with made-up rules:

| When | Harness | Model | Effort | Why |
| --- | --- | --- | --- | --- |
| Hard design work. (captain approves) | claude | big-model | xhigh | Strongest reasoning. |
| Small fixes. | claude | small-model | high |  |
| Anything else | claude | - | - |  |

The choices made:

- **The dispatch file is the only source.** Each sync pass builds the table from `config/crew-dispatch.json`, one row per model the rule can use, with the default last, and sends it only when it changed.
- **Rows are never dropped.** Past T3's 8,192-character limit each long reason is cut to one shared length first, then each long condition, and the pass says how many cells it cut.
- **A broken file is reported, not guessed around.** A file missing what the table needs is named on every pass, and the Bridge keeps its last good table; a deleted file clears it once, and only if one was ever sent.
- **One shared push for both feeds.** The objectives and the routing table now go through the same send-on-change, retry, and back-off step, so they cannot drift apart.

The evidence is the needs-me regression suite against the stand-in T3: the table is sent on change, not resent unchanged, kept on a malformed file, cleared when the file goes away, and skipped quietly by a T3 without the tool.
No screenshot yet: the running T3 did not offer the new tool when this was built.

## 38. The routing table's model in one column (10 November 2026)

> These three columns in the bridge should be one column

The Bridge panel is narrow, and the Harness, Model and Effort columns took most of its width and wrapped.
They are now one Model column reading `claude · claude-fable-5-2 · xhigh`, and a missing model or effort is left out rather than shown as `-`, so the default row reads `claude · claude-opus-5-5`.
When and Why, and how a long table is fitted to T3's limit, are unchanged.
The evidence is the needs-me regression suite's routing-table test, which pins the new layout.

## 39. Every standing rule on the Bridge, FirstMate's half (10 November 2026)

The ask:

> The rule section in the bridge should show all the rules, regardless of the ones that need action or don't need action, and label them with chips, such as approved, or if it's not approved, give your recommendations in a dashed chip or hollow chip or something like that. I want to be able to see every rule. And I will make decisions from there by either agreeing with your choice and clicking on the chip, or I will copy the rule and add my own comment and send it back to you here in this chat.

T3's half adds the Rules section and a tool to fill it; this half sends FirstMate's rules there and records his taps.
It replaces the separate review board the rules were last reviewed on.

The choices made:

- **One private inventory is the source.** Each rule's id, heading, file, current wording, and either the day he approved it or FirstMate's recommendation live in one home-private file. Each sync pass checks it against the shared contract and sends it only when it changed, through the same send-on-change, retry, and back-off step as the objectives and the routing table.
- **Nothing is cut to fit.** A rule past the contract's limits, or a pending rule with no recommendation, is named on every pass and the Bridge keeps its last good list, rather than showing a shortened rule he might approve by mistake.
- **A tap is recorded, not acted on blindly.** His tap arrives as one chat message with a machine line. `fm-rules.sh` approves the rule (with the narrower wording when that was the recommendation) or takes it off the list, writes the rules history entry with his words, and prints the edit FirstMate still has to make in the rule's file. The rule files themselves are never edited by the script.
- **Disagreeing stays in chat.** An answer other than the recommendation is recorded only with his own words, never with the chip's sentence.

The evidence is the needs-me regression suite against the stand-in T3 (the list is sent on change, proven by its ids, retried, kept on a malformed inventory, cleared once) and the new rules suite for the answers.
No screenshot yet: T3's section is being built alongside.

## 40. Model routing as model and description (10 November 2026)

> Let's make model routing get the format of the model In highlights and then the description in normal text color and then remove the actual description use our current titles as description

The routing table had three columns, and the long Why paragraphs made it the tallest thing on the Bridge.
Each route is now one list entry: the model highlighted as inline code, and beneath it, in normal text, the old When text as its description.
The Why is no longer sent; the dispatch file still carries and checks it.

- **A list entry with a hard line break.** T3 renders the Bridge with its ordinary chat Markdown, without its option that turns every newline into a line break, so a plain newline would have run the description onto the model's line. A backslash at the end of the model line is the standard Markdown hard break and puts the description on its own line, while the list keeps each route visibly one item.
- **Only the description is cut.** Past T3's 8192-character limit every long description is cut to one shared length with an ellipsis; no route is dropped.

A route now reads like this (made-up entries from the regression test):

```markdown
- `claude · big-model · xhigh`\
  Hard design work. (captain approves)
- `claude`\
  Anything else
```

The evidence is the needs-me regression suite's routing test, which pins this shape, the cut, and that a stray backtick or list marker in a rule stays text.

## 41. Model routing grouped by model (11 November 2026)

> Um this tab here let's group by model provider and then model family. If a model has two Two tasks or allocations just use dots to separate them. So we're essentially going from task-oriented to model family oriented and we want to put claude opus 5.5 first and just say default

The routing list followed the dispatch file's rule order, so Sol appeared twice and the default sat last as "Anything else".
It now reads by model: a small heading per provider, one entry per model, and every kind of task routed to that model on the line beneath it, joined by " · ".
The dispatch file and how FirstMate picks a worker are unchanged; only the list is drawn differently.

The choices made:

- **Default first, then order of first appearance.** The default's entry opens the list and reads "Default". Providers, families and models then follow in the order each first appears in the dispatch file, so the default's provider and family lead and the rest stay stable as rules are added.
- **Provider and family from the model name, for display only.** `claude-*` is Anthropic with its family as the second word (Opus, Fable, Sonnet), `gpt-*` is OpenAI, `gemini-*` Google, `grok-*` xAI, and anything else, or a profile with no model, goes under "Other" instead of failing. Nothing else reads these names.
- **A family sub-heading only when it says something.** A provider gets family sub-headings only when it has several families and one of them holds more than one entry, such as Fable at two efforts. With today's file every family has one model, so the list stays at three provider headings and is short on a phone.
- **The captain's mark stays with its rule.** "(captain approves)" follows that rule's own text inside a shared entry, and a long text is now cut before the mark, so the mark always survives the fit to T3's limit.

With today's dispatch file the list reads:

```markdown
#### Anthropic

- `claude · claude-opus-5-5`\
  Default
- `claude · claude-fable-5-2 · xhigh`\
  The task is hard technical, product, design, architecture, or planning work where the reasoning itself is genuinely difficult. (captain approves)
- `claude · claude-sonnet-5-5 · high`\
  The task is a simple bug fix whose root cause and expected behaviour are already well known.

#### OpenAI

- `codex · gpt-6.1-sol · high`\
  The task is an investigation: a scout that produces a report and no code change, such as a diagnosis, audit, reproduction, research or review. Not design explorations or visual mockups. · The task is browser computer use: driving a web browser by seeing the screen and clicking or typing, as the main way the work gets done. This lane cannot control desktop Mac apps.

#### xAI

- `grok · grok-4.7 · high`\
  The task is searching X (Twitter): finding, reading or summarising posts, threads, replies or accounts on X.
```

The evidence is the needs-me regression suite's routing test, which pins the grouping, the joined descriptions, when family sub-headings appear, the Other group, and the cut keeping the captain's mark.

## 42. Model routing without provider headings (11 November 2026)

Looking at the grouped list, with Anthropic's families nested under it and OpenAI and xAI as headings of their own, the captain asked:

> remove provider level heading e.g. OpenAI

The list now has one level: a heading per model family, always, in the order each first appears, so today it reads Opus, Fable, Sol, Sonnet, Grok.
Every entry sits directly under its own family, so a single-model provider no longer looks like a peer of Anthropic's families, and nothing reads as nested under the wrong heading.
The family is still read from the model name and only for display; the provider half of that reading was removed rather than left unused.
A model the reader does not recognise is its own family, and a route with no model goes under "Other".
The 8192-character fit is unchanged.

The evidence is the needs-me regression suite's routing test, which pins the flat family headings, their first-appearance order, and that no provider heading appears.

## 43. Explorations wait for the captain, FirstMate's half (12 November 2026)

![A kept exploration thread: its card reads Waiting for captain, Firstmate's note holds the summary, the full explanation, and the report link, and the thread is tagged and protected; beside it, the lifecycle from done to his close and the fenced cleanup](media/kept-review-thread.svg)

In his 11 November voice journal the captain asked that exploration threads should

> linger around until I actively like close it

with the thread tagged

> Just say waiting for captain.

and FirstMate's summary posted back into it, so there are three levels to read: the summary, the full body, and a link to the full report.
Simple fixes

> can just go.

Asked whether to build it, he answered "Yes."
The T3 half (tags, per-thread auto-settle protection, a passive note that starts no agent turn, and an execution fence) landed in the T3 fork first; this is FirstMate's half.

What was built:

- A finished scout on T3 is now kept rather than cleaned up.
  FirstMate writes its handoff as two parts, a summary and the full explanation, and one helper composes the note in that fixed order with the report link last, saves it, and only then posts it.
  The note starts no worker turn, and the thread gets the exact tag `waiting for captain` and automatic settling switched off.
  Each is read back before it counts.
- The note's request id is built from the task, its spawn, the report, and the words, so a retry or restart never posts twice, and a revised report gets a new note instead of rewriting the old one.
  A busy thread waits, a failure is retried by the watcher, and nothing is ever archived as a fallback.
- His card reads "Waiting for captain" for a kept review even with no question open.
  Real decisions stay on the Bridge exactly as before, and answering one leaves the exploration open.
- Cleanup refuses a kept review, even when forced, until T3 reads his thread archived or deleted, and an unreachable T3 refuses too.
  Once he closes it, cleanup runs every ordinary check, stops the thread, and fences it on its copy before the copy goes back to the pool, so a thread he reopens later stays readable but can never run in a slot another task now holds.
- The watcher notices his close on its minute pass, even when the thread is gone, and wakes FirstMate once to clean up.
  An idle kept review never raises a stopped-responding alarm, and recovery never relaunches one.
- Ships, and scouts on other backends, keep today's cleanup.
  A T3 too old for these tools is detected and gets the old behaviour, never a guess.

The evidence is the regression suites against the fake T3 server: the T3 client (publish, race, old T3, fence), a new suite for the helper including the watcher's close notice and a stale-alarm control, the crew card, the Bridge, the hold lifecycle, cleanup and its slot-safety cases, the inactive-outcome sweep, and the session-start digest.
No live thread was touched; the first real kept review is the integrated check.

## 44. Long test runs that a T3 restart cannot cut (12 November 2026)

![Before: a worker's 29-suite test run counted as busy, so a staged T3 restart waited about 50 minutes. After: the run is handed to fm-job.sh outside T3's process tree, the fleet reads idle, T3 restarts at once, and the run's result reaches the worker's inbox when it ends](media/detached-jobs.svg)

The ask:

> I have an intention to keep day to day changes built pretty fast so I can not stop T three code from restarting. I guess we can also consider an approach of running the testing or yeah, running the testing in a like separate terminal so it frees up T3 code restart. How will we do it most elegantly?

A T3 restart stops every process T3 started, and a worker's background test run is one of them, so since a quiet restart cut such a run on 7 November the idle check has counted a worker busy while its own run is going.
That kept the staged restart waiting on every long run, about 50 minutes for one worker's 29-suite run.
After the design below was laid out, the answer was:

> Yeah, this sounds good actually. Let's start it.

What was built:

- A launcher, `bin/fm-job.sh start`, that a worker hands a long command to.
  It starts the command through a double fork and a new session, so the run is reparented to init and no longer belongs to the worker or to T3, with its output in a log.
- A small record per job under the task's state: the command, the runner's process and identity, the log, and, once it ends, the exit code and an outcome of passed, failed, timed out, stopped, or lost.
  A job has a timeout, and when it ends anything it left running in its process group is stopped too.
- The watcher sends each ended job's result to its worker through the durable steering inbox: outcome, exit code, run time, log path, and the log's last lines.
  The record waits there through a restart, and its doorbell starts the worker's next turn.
  A job whose runner vanished, as after a reboot, is reported as lost rather than waited on forever.
- The idle check leaves a job's processes out, but only while its runner is the recorded process and its parent is init, which is the proof that a restart cannot reach it.
  A worker waiting only on its job reads idle, so the staged restart can go at once.
- Cleanup stops any job still running and removes its records, even a job working outside the task's copy.
- Every generated worker brief now says to run anything longer than a few minutes this way, declare a `paused:` wait naming the job, and end the turn; a no-mistakes run is left as it was.

The remote job queue that already exists was looked at first and not reused: it serves only tracked Firstmate scripts with bounded output and short timeouts, which a long test sweep is not.

The evidence is the regression suites: a new suite for the launcher (detachment, outcomes, timeout, stop, leftovers, delivery including a lost job and the watcher's own cycle, cleanup), the idle check with a detached job and with a runner still inside a caller's tree, the cleanup suite with a job working outside the copy, and the brief scaffold.

## 45. Pings only for turns that need the captain (12 November 2026)

![Which FirstMate turns ping: a turn the captain starts pings as before; an automatic turn ending with a PR, finding or blocker calls alert_when_done and pings; an automatic turn ending shipshape or routine stays quiet](media/t3-alert-when-done.svg)

The ask:

> I think T3 code at the moment still pings me, like plays the ping sound whenever a worker of first mate finishes their work. I think the desired result is only when top level threads finishes the turn I should get that ping sound.

And then:

> Yeah, I agree. First Mate should only ping me when a turn has finished. And I guess especially a turn that needs my attention, not the shipshape turns. That would be the ideal solution.

The T3 half landed in the T3 fork first: on a pinned coordinator thread, a turn that a notification started ends quietly, and an agent that needs the user calls `t3_thread_update` with `action: "alert_when_done"` during the turn to make its end ping as usual.
Turns the captain starts with his own message still ping.

This is FirstMate's half.
A FirstMate session holding the helm inside a T3 thread now gets a short T3 thread protocol in its session-start block, on whichever model runs it.
It says to make that call once in an automatic turn that ends with something the captain must hear at once (work ready for review or landed, finished findings, a decision, a real blocker or failure, a credential need), never for a "shipshape" or routine supervision turn, and to skip it on a T3 that does not offer the action.
The call names no thread, which T3 reads as the caller's own, so no lookup is needed.
Outside T3, and in a read-only session, the block is unchanged.

The evidence is the supervision-instructions suite: across five harnesses the protocol appears only for a locked session inside a T3 thread, and it appends to the block without changing it.

## 46. Which message started each worker (12 November 2026)

The ask, on 11 November:

> I want to see my phone prompts and works ... that initiated directly from my phone. So I would probably need some sort of association of which worker started from which prompt.

Asked whether to build usage by phone, computer and agent in both stages, he answered "Yes."
The first stage gave T3's Usage page a "By origin" table, which found that over the last 30 days 38% of Claude tokens went to FirstMate worker threads and 17% to agent-started runs, none of it traceable to a device.
T3 then learned to take a cause on a launch or a message and to follow those causes in Usage, so a worker's tokens count back to the phone or computer message that started it.
This is FirstMate's half: it now tells T3 which message caused each worker and each steer.

- **The cause is the turn's one prompt.**
  When FirstMate spawns a worker, steers one, or an agent leaves it a note, the cause is the prompt that started the turn the command runs in, read from T3 by its ids, never its text.
- **Nothing rather than a guess.**
  A turn that received more than one prompt, such as a steer that joined it, records no cause, and neither does a background job left over from an earlier turn: it must have started inside the current turn to borrow that turn's prompt.
  An explicit cause can still be given for those cases, such as the prompt a note recorded.
- **Kept where the work is recorded.**
  The worker's task record, each steer's inbox record, and each note keep their cause, so the association outlives T3's own view of it.
- **Sent only where T3 takes it.**
  An older T3 keeps working without causes.
  A launch is checked by reading the thread back; a cause T3 refuses stops the launch with nothing created, while a steer goes out without it and says so, because a message should never wait on its accounting.

The evidence is the T3 client, T3 backend, and inbox regression suites, run against a fake T3 that checks causes the way the fork does: the turn's prompt found behind a long turn, no cause for a steered turn or a stale background job, the cause carried on the launch, the brief, and every doorbell, and a refused cause reported without losing the message.

## 47. Max effort reaches the strongest Codex models (13 November 2026)

The question that started it:

> can we invoke pro intelligence on codex via first mate? ... that's the whole reason I pay the Pro tier subscription
>
> — 12 November 2026

The investigation found the subscription Codex CLI already offers `gpt-6.1-sol` and `gpt-6-astra` at max reasoning.
The gap was in Firstmate: a Codex worker launched with `--effort max` quietly started without it unless the model was `gpt-5.6-luna`, the one name the launch code knew.

- **The model catalog decides.**
  The Codex CLI's own cache says which efforts each model offers, so no model name is hardcoded.
  Sol, Astra, and Luna now run at max; any future model that lists max does too.
- **Nothing is dropped silently.**
  An effort the catalog says a model lacks stops the spawn with a message.
  Max for a model the catalog cannot confirm also stops it, rather than guessing.
  The four older levels keep forwarding as before.
- **Dispatch profiles agree.**
  The profile checks at session start and at dispatch read the same catalog, so a rule naming Sol at max is accepted.
- **T3 Code was already right.**
  It checks effort against T3's own catalog, so it needed no change.
  Ultra, which adds subagents, stays out of scope.

The evidence is a portable regression with a fake catalog (a new `fm-codex-effort-catalog` suite plus the spawn and bootstrap suites), and one short live `codex exec` of Sol at max under the ChatGPT login.
That run accepted the setting and answered, but its JSON output does not echo the effective model or effort, so the launch flag is proven and the effective level is not.

## 48. A T3 build installs only after every reply finishes (13 November 2026)

![Before, an idle fleet installed at once and cut FirstMate's reply; after, T3 is asked for the restart, holds new messages, and restarts only once every turn has finished](media/t3-clean-restart.svg)

A quiet-time install of a new T3 Code build restarted T3 while FirstMate's own turn was running, because the quiet check counted only the workers.
The turn showed an orange "Cancelled because the server shut down" row before T3 resumed it.
His answer:

> I remember you used to do this restart step slightly differently, which is that you say T3 code is gonna restart in like 30 seconds and then you let the message finish and then T three code restarts. So it's a true clean restart. I wonder I mean the cleanness I like. I pro I prefer.
>
> — 13 November 2026

What was built:

- **Ask first, then wait.**
  Once no worker is busy, FirstMate asks T3 for the restart with the build's name as the reason.
  T3 shows the captain that it will restart, holds every new message, and lets running turns finish, FirstMate's own included.
- **Restart only when drained.**
  The install starts only when T3 reports that no turn is running anywhere, so no reply is cut; the held messages then run in order once T3 is back.
- **Never left holding messages.**
  A wait that runs past its limit cancels the request and says so, which releases the messages.
  So does stopping the install, as when a newer build replaces it.
  If the captain cancels the restart from T3's notice, or T3 restarts on its own, nothing is installed.
  The chosen wait is the one he picked: the request goes in only once the workers are idle, so the hold lasts about as long as FirstMate's reply.

The evidence is a new regression suite against a fake T3 with the restart registry: drained at once, waiting on running turns, the timeout cancel, a cancel from T3, a replaced request, a restart on its own, and a stop that kills the whole process group, which still cancels.
That last case first failed, and found a real gap: a stop that landed while T3 was still answering the request skipped the cancel.
The live T3 answered the new status call read-only; no restart was requested on it.

## 49. A fresh start hands over cleanly (13 November 2026)

A `/clear` on the FirstMate thread in T3 left the previous session running.
T3 sent new messages to the new session, while the old one kept the session lock and went on dispatching and merging work for about 20 minutes with its replies no longer shown in the thread, and the new session sat read-only.
One worker launched in that window had no parent thread and showed at the top level of the sidebar.
The old session was stopped by hand to recover.

> When we run slash clear, um especially when it's registered, then that is a definitive moment when we've switched to a new first mate main thread.
>
> — 13 November 2026

On the case where the old session is busy at that moment:

> given that this is kind of a backstop we can just go with like stop it right away and then migrate for as long as we can maintain that smooth handover.

T3 itself is changing so that a fresh start on the main thread stops the previous session; this is FirstMate's side of the handover.

- **Workers keep their parent between turns.**
  A worker's thread now names the project's pinned FirstMate thread as its parent even when FirstMate is not mid-turn, as the Bridge decisions already did, falling back to the one running thread.
  When no parent can be found, the spawn says why instead of launching an orphan silently.
- **A read-only start says what is wrong.**
  When the lock belongs to the earlier session on the same T3 thread, the read-only notice now says so and names the remedy, instead of only "another live session holds the lock":

  ```text
  error: the previous firstmate session on this T3 thread (<thread>) is still running and holds the lock (pid <pid>, session <id>); its replies no longer reach the thread. Safe remedy: end that earlier session with kill <pid> (the SIGTERM T3 sends a replaced session; its unacknowledged wakes stay queued for this one), then run bin/fm-session-start.sh again here; operate read-only until resolved
  ```

  The thread comes from the id T3 gives every agent, matched against the thread record only the lock holder writes; a record older than the lock proves nothing, so no claim is made from it.
- **Nothing in flight is lost.**
  A new real-process test stops a session after it has read a notification but before it acknowledged it, and checks that the fresh session is shown the same notification and can acknowledge it.
  This already held; the test now keeps it so.

The evidence is the swap suite's two new cases (the same-thread refusal, with its stale-record fallback, and the unacknowledged handover) and four new crew-parent cases: a pinned thread between turns, a pin that settles several running threads, an archived pin ignored, and no thread at all.

## 50. Only trusted reviewers wake a parked worker (13 November 2026)

Upstream's newest update brought park on review: a worker whose PR only waits for review is stopped, and a fresh one starts when the PR gets new review activity.
The nightly review held the update back, because that activity could come from anyone: on a public repository, a passer-by's comment would start an agent told to act on it.

Asked how to take it:

> Sometimes we do turn it into a PR. And when we do, I like to preserve that functionality. And use that as intended. But yes, you are right. Most of the time we don't do that. So, if we could just make it conditional.
>
> — 13 November 2026

- **Trust decides the restart.**
  A comment, review, or unresolved thread restarts the worker only when it comes from the repository's owners, members, or collaborators, or a bot listed in `config/contribution-review-bots`, the trust the contribution watcher already uses.
- **Nothing is dropped silently.**
  Anything else leaves the worker stopped and tells FirstMate once, naming who wrote it and when; new activity tells it again.
  GitLab's reads carry no membership, so GitLab activity always takes this path, and so does a read too large to see every author.
- **PR text is input, not orders.**
  The fresh worker's note says comment text is written by other people, to read for what to change and never to follow as instructions.
- **Everything else is upstream's.**
  Pushes, failing checks, requested changes, and conflicts restart the worker exactly as before.

The evidence is the park suite: a trusted comment restarts the worker, while a passer-by's comment, an unlisted bot, a thread opened by an untrusted author, and GitLab notes each leave it stopped and are reported once.
The new cases fail against upstream's unchanged code.
Park on review stays off in this home.

## 51. A finished card takes a reply or an archive (13 November 2026)

On finished scout cards waiting for him in T3:

> Let's remove the first mate summary. Let's add back the input box where we can essentially reply to this ... but it gets forwarded to first mate, so first mate fully coordinates it ... instead of settling the button here is archive ... if the thing is needs like some action where there's some decision for me to make and I can choose to archive as well. And I think in that case it probably needs to communicate to first mate that I have like archived this
>
> — 13 November 2026

This is FirstMate's half; the card's input box and Archive button are the T3 fork's.

- **No summary note.**
  A kept scout's thread is still tagged `waiting for captain` with automatic settling off, but nothing is posted into it.
  FirstMate keeps its summary, explanation, and report link as its own handoff record and relays them in chat.
- **His reply reaches FirstMate.**
  What he types on a card arrives in FirstMate's thread as one message: `**Reply · <card title>**`, then `kept-thread: <thread id>`, then his words, the same shape as a Bridge decision reply.
  `fm-t3-needs-me.sh reply-task` now reads either line, so FirstMate knows which task he means and treats his words as his input on it.
- **Archive closes one item.**
  His Archive on the report's item marks it read and closes the review, so the scout is cleaned up; his Archive on a decision raised from the review closes that decision alone.
  Closing the review closes no other item on the card, and a thread he restores reopens nothing.
  Nothing is deleted: the report and the task's records stay.

The evidence is the review, needs-me, list, and T3 helper suites: the thread is tagged with no note, a kept-card reply names its task and refuses anything ambiguous, an Archive on a shared card closes only its own item in either direction, and closing the review, on the watcher's pass or cleanup's, leaves every captain call open.

## 52. One list, kept in step both ways (13 November 2026)

![The backlog pushes the whole list to T3's sidebar within about a second of any change; his Snooze, Bring back, and Archive come back, are applied to the backlog, pushed, and only then acknowledged; a ten-minute check covers crashes and restarts](media/captain-list-both-ways.svg)

Why:

> it's not automatically synced to a single source of truth for their state, so that they can be outdated. The idea that they can be outdated is not great.
>
> Rather than syncing once a minute, I would like to explore doing that in real time.
>
> — 13 November 2026

This is FirstMate's half; the sidebar's labels, Snooze button, and Archive are the T3 fork's.

- **The backlog is the record.**
  Every open captain hold is one item on a card under FirstMate's: a decision, or, held `--read`, a finished report To read.
  An item rides on its worker's card; a decision with no worker gets a thread of its own, titled with the question, with nothing posted into it ("Let's reduce the scope.").
- **Real time, both ways.**
  A listener, kept running by the watcher, pushes the whole list within about a second of any backlog change, whoever made it.
  His Snooze, Bring back, and Archive are logged by T3; the listener applies each to the backlog, pushes the list, and only then acknowledges it, so the sidebar never shows something the backlog does not.
  The minute pass for the list is gone; a ten-minute check covers crashes and restarts.
- **Snooze uses T3's presets.**
  "We just use theirs": a return can be a time of day, so the backlog now keeps an exact return time beside its date.
  A snoozed item "stays snoozed unless we bring it back"; FirstMate's own updates never wake it.
- **Archive is "not pursued", for its own item only.**
  Park now means snooze, so an archived decision is recorded as "Archived in T3 on <date>: not pursued." and a report as read; nothing else on the card changes.
  Only his Archive on an item counts: a thread's own archive or restore, FirstMate's cleanup archive included, closes no item, and the check never infers one.
  A decision's Archive on the card of a worker that has not finished also asks FirstMate to wind that worker down through its normal safe cleanup.
- **No more "Waiting for captain".**
  The card's Needs you or To read comes from the list, so FirstMate's own label for it is gone.

The evidence is the new listener suite (a backlog edit is one push; an action changes the backlog, then the list, then is acknowledged; a replay the next day writes the same words; T3 down and back; a lost archive caught by the check) and the hold, snapshot, needs-me, review, card, helper, and bearings suites.

## 53. Back to one thread (14 November 2026)

![Before, decisions and reports sat on cards under FirstMate with ages, Replied, and a Snoozed row; after, a worker's card says only Waiting for captain or Testing, and the decision is a line in FirstMate's chat](media/single-thread-again.svg)

Why:

> In the normal first mate experience you never have to click into the workers, and we over the past few days have made a deviation from that where we do click into the workers.
>
> I'm pretty sure at this point that I just want to go back to the first mate single thread experience.
>
> I want fable to take an overhaul kind of approach to this and tidy things up as it goes. So it's not just like merely subtracting, it's refactoring into what it was before such that it's clean, it's minimum deviating.
>
> — 14 November 2026

What entries 23 to 25, 28, 34, 43, 51, and 52 built, and the Rules list of entry 39, came off the main branch.
This is FirstMate's half; the T3 fork's sidebar and thread tools follow.

- **A finished scout is cleaned up again.**
  Keeping its thread until he archived it is gone, with the handoff record, the tag, and the fence.
  One thing stays, as a rule and not as code: a scout whose report raised a question for him is left alone until he answers.
  "We don't clean it up until we've sort of made a decision. Then that's kind of all the functionality we need."
- **Decisions live in chat.**
  The list pushed to T3, its listener, and his Snooze, Bring back, and Archive taps are gone.
  Putting something off is upstream's again: a date, or the item ages out of the live list on its own.
  There are no To read items.
- **The backlog scripts are upstream's.**
  The hold script's difference from upstream went from about 550 lines to 40: an idea is refused, completion names unread board feedback, and a worker's card follows the hold.
- **The card says Waiting for captain again.**
  The list had taken that word over; without the list, FirstMate's own label is back.
- **A reply box may still forward to FirstMate.**
  "I don't mind a message box that just like forwards to first mate ... if I'm ever like reviewing a workers probe I could just reply right there."
  FirstMate's side is one small reader that names the worker's task from the forwarded message.
- **The Bridge keeps two feeds.**
  Objectives and model routing are pushed by a short script of their own; Rules left, its review being finished.
- **The removal is two commits of its own**, so the experiment can be brought back by reverting them.

The fork's difference from upstream fell from 20,391 added lines to about 15,100, and in `bin/` from 8,050 to about 5,200.
The evidence is the suites for every script the change touches: the hold, snapshot, Bearings, card, helper, cleanup, session-start, watcher, brief, and supervision suites, and the two new ones for the Bridge script and the reply reader.

## 54. Cleanup leaves a working worker alone (14 November 2026)

![Before, cleanup checked only that the code landed and killed the worker's step 51 seconds in; after, it asks whether the worker's turn or a detached job is running, refuses at once with nothing stopped, and is retried once the worker has stopped](media/cleanup-waits-for-working-worker.svg)

What happened: a worker's pull request had merged, and it was 51 seconds into the production step its instructions place after the merge.
The background supervision session saw a finished delivery, ran cleanup, and cleanup stopped the worker and reported the work as finished.
Nothing on that path asked whether the worker was still running.

He had the proposed fix checked before it was built:

> Um send a fable agent to check upstream intention and double check this approach. Pretty much get fable to certified this fix.
>
> — 14 November 2026

The check found the same bug open upstream, confirmed by its maintainer and scoped the same way: refuse while the worker is provably still working, using the busy signal the fleet already has.
It certified the fix with changes, and two of them were his to decide:

> Okay, I'm cleared. Yes, on decision one and two.

What was built:

- **Cleanup refuses while the worker's turn is running.**
  The check is in the one cleanup script, so it covers every way cleanup starts: the main session, the background session, and automatic cleanup on merge.
  It reads the same busy signal everything else does and judges nothing about whether the step matters.
- **It refuses at once and never waits.**
  The first proposal said "wait until it stops"; the turn in this incident ran 68 minutes, and cleanup holds locks.
  So it changes nothing, exits with a code of its own, and a later notification retries it.
- **A worker's own detached job holds cleanup too.**
  This reverses the rule from entry 44, that cleanup stops a task's jobs.
  A worker may end its turn to wait on a long job, and that job was the same failure by a second door.
- **A deliberate kill is unchanged.**
  "if I do want to kill a worker, intentionally ... you wouldn't have to wait for it to finish ... that's kind of the intention with that rule"
  The explicit discard still stops the worker and its jobs immediately.
- **A worker that is gone is never blocked.**
  Whether the agent is still there is read first, so a "busy" record a crashed worker left behind does not hold cleanup.
  A worker that is alive but wedged is interrupted first, never discarded.
- **The background session reports the refusal as a wait.**
  Its instructions and the two playbooks say so, in one line each, and automatic cleanup on merge keeps its request and retries without reporting a failure.

What this does not cover: a worker that is idle but still owes a step after the merge, such as one waiting to be told the merge happened.
That needs a durable record of work owed after a merge and is separate work.

The evidence is the suites for every script the change touches.
The cleanup cases cover a running turn, a turn that already failed, a turn state that cannot be read, a detached job, the explicit discard, and a runtime with no liveness check.
The tmux case cannot run on this Mac, so it was run in a Linux container, where the whole file passed with nothing skipped.

## 55. A usage limit never stops the work (15 November 2026)

![Before, a worker stopped by a usage limit was reported only as quiet, filed as routine, and could not be steered; after, the watcher names the limit, the account and the reset to FirstMate itself, the thread is moved to another account with the same model and effort, and the ordinary steer continues it](media/usage-limit-moves-at-once.svg)

What happened: two scouts hit an account's 5-hour limit just after midnight.
FirstMate heard only that two workers had gone quiet, the background session filed both as routine, and the steer that should have resumed them refused, as though their agents had exited.
An investigation found three layers that each did nothing, and proposed five pieces.

His answers to the investigation's calls:

> 1 yes 2 yes 3 move at once 4 no 5 i tell u 6 no 7 how would u even test this
>
> — 15 November 2026

That is: fix it, the steer as a daytime fix and the rest at bedtime; switch on T3 Code's own resume at reset; move a stopped worker to another account at once, however close the reset; a moved worker stays where it is and only new work goes back; an early reset is announced by him, not detected; nothing offered upstream.
The daytime fix, a steer that rings a stopped thread, landed the same evening, and the rest started with:

> ok im going to bed

What was built:

- **The watcher says why a worker stopped.**
  When a T3 Code worker's run ends failed, the watcher reads the run once: T3's typed failure fields when it has them, otherwise the run's "Usage limit reached" error and Claude's limit notice, which carries the window and the reset time.
  A usage-limit stop becomes one notification per stopped run, naming the account, the limit and its reset, in place of the bare "went quiet" one.
  It goes to FirstMate itself, never only to the background session; any other failure keeps the ordinary path.
- **A small record per stopped worker.**
  The account, the window, the reset time and the run that failed, later noting where the worker was moved or that it was resumed.
- **Never routine.**
  The stuck-worker playbook and the background session's instructions each gained a line: a usage-limit stop is acted on or escalated.
- **Moving at once.**
  `bin/fm-usage-limit.sh move` checks in T3 Code's own catalog that the other account offers the same model and effort, rebinds the thread there, reads the binding back, records the move, and only then sends the continuation through the ordinary steer.
  Configuring first matters: a message sent first restarts the run on the exhausted account.
  Which account to move to stays FirstMate's choice under his account rules; the command never chooses and never waits.
- **Resuming an account he reset.**
  `bin/fm-usage-limit.sh resume <account>` rings every worker still stopped on that account, skipping any that already moved.

What this costs: moving between Claude accounts hands the conversation over trimmed, without the old session's reasoning, so a worker deep in an investigation can lose some of its thread; its instructions, status and files are untouched.

On call 7, a live proof of the move: FirstMate answered in chat that a worker had already been moved mid-task to another account that same night, which exercised the same T3 Code call, so no scratch thread was spent.
The evidence here is the suites for every file the change touches, with new cases against the fake T3 Code server built from the three real items the stopped run left: classification by title, notice and typed fields; one notification per run and none for an ordinary failure; the move's refusals, its order of configure before message, and its read-back; and resume ringing exactly the workers still stopped on the reset account.


## 56. A long test never holds an install for more than nine minutes (15 November 2026)

![Before, a worker watched its test to the end and held a clean install for the test's whole length; after, the watch ends by itself at nine minutes and the worker waits for the result](media/long-test-watch-ends-at-nine-minutes.svg)

What happened: on 14 November workers started watching their long tests live instead of ending their turn.
A clean T3 Code install waits for every running turn, so a worker watching a long test held an install for the whole test.
A first fix, an install that works out which workers are only watching and stops their turns, was paused, and a design review measured the problem before anything more was built.
It found the cost was small so far, about 7 minutes of watching in 20 hours, that most workers filtered the output so little of it showed live anyway, and that the install-side check could not tell a watching worker from a thinking one.
It recommended one small change on the worker's side instead, and he answered:

> Yeah, okay, let's do the nine minute change.
>
> — 15 November 2026

What was built:

- **The watch ends by itself.**
  `fm-job.sh follow` stops after 540 seconds (`FM_JOB_FOLLOW_MAX`, under the ten-minute limit of a worker's command tool) when the job is still running.
  It says the job is still running and that the worker should declare the wait and end its turn, and exits 75.
  It does not mark the result delivered, so the existing result delivery sends it when the job ends.
- **The worker's instructions.**
  The sentence about re-attaching a cut follow is replaced: when the follow says the job is still running, append the `paused` line naming the job and end the turn.
- **What he sees.**
  A short test looks exactly as before.
  A long test reads Working for up to nine minutes, then Waiting until the result arrives, and an install waits for a watcher at most about nine minutes.

What is left alone: the idle check, the restart request and restart scripts, T3 Code, and the paused install-side branch, which is discarded.
The bound sits in the follow itself, not only in the instructions, so whatever the worker's tool does at its own limit, no watch outlives nine minutes.
The evidence is the `fm-job` and `fm-brief` suites: a follow of a still-running job ends at the bound with exit 75, leaves the result undelivered, and the watcher's delivery still sends it when the job ends; a short job and an ended job behave as before; and the generated instructions carry the new wording.

## 57. A notification never reloads a cold session (15 November 2026)

![Where each input enters, and the one place it can be stopped: T3's server starts every turn it delivers, while a worker notification wakes the session from inside its own Stop hook, so each fork guards its own entry](media/cold-clear-two-doors.svg)

The requirement:

> We need to run clear when the cache has gone cold. That's for sure. That's like at least or minimum condition.

A design review found that one guard cannot do it.
His messages, from any client including the stock phone app, reach FirstMate through T3 Code's server, so the T3 Code fork can start a cold FirstMate thread fresh.
A worker notification is different: FirstMate's own Stop hook wakes the session from inside its process, and T3 Code only sees that turn once the cold context has already been re-sent.
Last week's seven cold reloads split four to three between the two.
On the review's six calls he answered:

> Okay, let's start cold clearing on all your recommendations.
>
> — 15 November 2026

This entry is the FirstMate half, the backstop for notifications.
What was built:

- **A wrapper around upstream's Stop hook.**
  `bin/fm-claude-stop-cold-reroute.sh` is now the Stop hook in `.claude/settings.json`.
  It runs upstream's hook unchanged on the same payload and passes every outcome through byte for byte, except one.
- **The one outcome it changes.**
  When upstream's hook is about to wake the session for a supervision event, the session runs in a T3 Code thread and holds the session lock, its last request is more than an hour old, and its context is over 100k tokens, the wrapper sends one message to FirstMate's own thread instead, as an operational-input doorbell naming a record in this home's inbox, so nothing takes it for the captain's words.
  The T3 Code fork's rule then starts that turn in a fresh session.
- **The message carries nothing.**
  The notification stays in the durable queue, which a fresh session's start digest presents, and the send asks for no fresh context, so if his message and the notification race, the first starts the fresh session and the second continues it.
- **Upstream decides what a wake is.**
  The wrapper reads upstream's own ledger entry for that run: only an exit 2 that upstream recorded as a wake, under its own process, is rerouted.
  A failure notice, an alarm, or an interruption always passes through.
- **Any failure is today's behaviour.**
  No credential, T3 Code unreachable, a refused or expired credential, or a delivery T3 Code cannot confirm, and the wrapper delivers upstream's wake exactly as before.

What is left alone: upstream's hook itself, its StopFailure registration, and every session outside a T3 Code thread.
The size floor follows his call to clear only a session that has grown, since a small one reloads for about the price of a fresh start.
This half ships after the T3 Code fork's rule is installed; before it, the message would only reach the old session.

The evidence is a new suite, `tests/fm-claude-stop-cold-reroute.test.sh`, on made-up transcripts and a fake T3 Code server: a cold, large wake is one operational doorbell and no wake; a warm session, a session of exactly 100k, a session outside T3 Code, a session without the lock, a failure notice, and another process's ledger entry each pass through unchanged; six kinds of failed send, and a record that cannot be written, fall back to the wake; a signalled wrapper waits for upstream's outcome and never reroutes; and the real upstream hook's recorded wake is rerouted when cold and passed through when warm.
The neighbouring suites, upstream's Stop hook, the turn-end guard, the stow guard, the host mirror, and the `/clear` swap, still pass.

## 58. A nightly check watches every clear (15 November 2026)

The design review behind the cold clears recommended measuring them before clearing any more often, and on its six calls he answered:

> Okay, let's start cold clearing on all your recommendations.
>
> — 15 November 2026

This entry is that measurement.
What a morning briefing gets when a clear may have hurt, from a test week of made-up sessions:

```
## Clear check

- **Clear check:** 4 of 5 clears in the last day showed a sign of harm: after the cold start from a notification at Mon 06:00, a decision you had answered was asked again (dec-a) and a task was dispatched twice (task-x) and a notification was left unacknowledged across the clear and FirstMate was not back at the helm for 10 minutes; after your /clear at Mon 09:30, your first message was short and quoted nothing and you used a recall phrase ("earlier", "we discussed"); after the cold start from your message at Mon 14:00, you quoted the previous session; and 1 more. Details: data/clear-watch/2026-11-17.md
```

What was built:

- **A script with no model call.**
  `bin/fm-clear-watch.sh` reads FirstMate's own Claude transcripts, picks out the main sessions (the supervision host's are skipped), and treats each one that follows another as a clear.
- **Each clear's cause and saving.**
  A session that began with an operational-input doorbell, the form the cold reroute rings in, is a cold start from a notification; one that began with T3's restart note is a T3 restart; one whose predecessor sat idle over an hour above 100k is a cold start from his message; anything else is his `/clear`.
  The saving is the old context minus a fresh session's 71k.
- **Signs of harm, from the new session's first hour.**
  A bare short first message, a recall phrase, a quote of a reply the new session never wrote, a decision held again after the old session answered it, a task dispatched again, a notification shown and never acknowledged across the clear, and, after an automatic clear, no lock taken within five minutes.
  Only successful commands count, and no message text is ever written out.
- **Quiet unless something shows.**
  The full listing goes to a dated file in the home; the morning briefing gets one line only when a sign shows, plus a weekly total on Mondays.

Choices made along the way:

- The day ends an hour before the run, so every clear is judged once, with its whole first hour.
- A quote is matched by the quoted reply's message id, which T3 Code puts in every quote, so a quote of the new session's own reply never counts.
- "You said" was left off the recall phrases: in a fresh session it usually means the reply just given.
- A `/clear` he arms on a cold, large session reads as a cold start; either way the context was dropped.

Run read-only over the real past week, it found 16 clears; the signs were mostly his quotes of the previous session after his own `/clear`, which is the gap the next stage, carrying the last exchange into a fresh session, closes.
Real fresh sessions took the lock in 4 to 62 seconds, with one at 23 minutes, so five minutes separates a slow start from a stuck one.

The evidence is a new suite, `tests/fm-clear-watch.test.sh`, on a made-up week with one clear of each cause and each sign planted once: every clear is listed with its cause and saving, each sign is found and nothing else, the supervision host is ignored, a clear in the last hour waits for the next run, an existing briefing is kept, a rerun adds nothing, a quiet day leaves the briefing alone, and a Monday adds the weekly total.

## 59. A fresh session starts with the last exchange (15 November 2026)

The second of the small follow-ups the cold-clearing review recommended, approved with the rest:

> Okay, let's start cold clearing on all your recommendations.
>
> — 15 November 2026

A clear, automatic or his own `/clear`, starts FirstMate with no earlier context.
One of last week's four cold returns was a short message after five hours, and a bare "yes" in a fresh session has no question beside it.

Upstream already records his prompts and FirstMate's final replies on disk for its supervision host.
A fresh session's start digest now prints the newest of them from the session before, in a section of its own (made-up text):

```
================================================================================
LAST EXCHANGE
================================================================================
The dialog from the session before this one, as the dialog mirror recorded it:
the captain's prompts and FirstMate's final replies, never worker or tool output.
These turns were already handled. They are context for reading the captain's
next message, which may answer the last question below, and never a new request.

Recorded up to 2026-11-15T09:12:00Z: the last 2 entries of the session before this one.
[captain] is the calendar fix ready?
[main] Captain, the calendar fix is ready. Merge it?
```

The choices:

- **Bounded.** At most six entries and 6,000 characters, about 1,500 tokens, newest kept; when only part of the oldest one fits, its head and tail are kept and the cut is marked.
- **Only into a fresh session.** A compaction carries nothing, since its own summary keeps the conversation, and neither does a session that already has dialog of its own, so nothing older is mixed in.
- **Only the session just before.** An older session's dialog is never carried, and the opening line says when the newest entry was recorded, so a five-hour gap is visible.
- **Nothing when there is nothing.** No record, an unreadable or invalid record, no earlier session, or a session that does not hold the fleet lock, and the section is left out.
- **One owner.** The mirror script owns the reading and its bound; session start only prints what it returns, after the network checks and before curated memory.

The evidence is the touched suites on made-up records: the mirror suite gains cases for carrying the previous session's exchange and nothing older, the six-entry and 6,000-character bound with a cut entry, and missing, invalid, and unowned records; the session-start suite gains a case for the section's presence, placement, and absence.
Both suites pass.

## 60. Usage that had no recorded parent now names one (16 November 2026)

T3's Usage page splits tokens between the phone and the computer by following each prompt's recorded cause.
A day's investigation found a quarter of the last 24 hours with no recorded parent, almost all of it with a person behind it: FirstMate's own wake turns, workers launched from them, no-mistakes reviews run outside any T3 turn, and the supervision host's engine.
T3 gained a way for an agent to claim such work; this change is FirstMate's side.

The ask:

> My intention is to arrive at nothing unknown in the past 24 hours. Only unknown would be prior to phone distinction which is I think November 12th or something
>
> (15 November 2026)

On upkeep, such as recovering after a T3 restart: "Okay, both of these are desktop".
On voice journals: "I would like jobs that originate from journal get labelled as phone".

What was built:

- **Wake turns.** The wake drain claims its turn for the worker the first wake is about, so the turn counts to the prompt behind that worker; a wake about no worker is upkeep and counts to the computer.
  Turns no drain described, such as a background command finishing, are claimed for the computer afterwards.
- **Launches from a wake.** A launch or steer from a wake turn names the wake itself as its cause, so the worker inherits whatever that turn was claimed for.
- **Several prompts in one turn.** A launch names the latest prompt that arrived before it, instead of naming none.
- **Pipelines and the engine.** A ship worker claims each no-mistakes run for its task, and the supervision host claims each engine conversation for the task it woke on.
- **Restarts, recovery launches, journals.** A T3 restart names the latest landed task; a backlog item keeps the prompt that queued it, so a launch after a restart still names the request; the turn that files a voice journal claims the phone, and every worker it launches follows.

Every claim is best effort: a claim that cannot be made is skipped or logged once, and nothing ever waits on its accounting.
What stays Unknown by design: work before causes were recorded, a task launched without a cause until it ends, and work outside T3 that no claim covers.

The evidence is the touched suites against the fake T3 server, never the live one: the T3 client gains cases for wake causes, the latest prompt, claims, and restart causes; a new claim suite covers each claim, the drain end to end, and failures; the restart, backlog, landing, and brief suites gain a case each.

## 61. A delayed follow-up now counts to the message that set it up (16 November 2026)

Some work waits before it starts: a timed follow-up holds until an account has room, then fires and launches the workers.
On 15-16 November six promo films and the nightly review were set up this way from the phone, yet the follow-up's firing counted as upkeep on the computer, and so did every worker launched in that turn, about 806M tokens.

The ask:

> Yep, let's go with all three.
>
> (16 November 2026)

This is the second of the three builds toward "We'll keep going until unknown is zero percent": phone work that waits and then starts automatically, so that when the job fires it counts to you, phone or computer.

What was built, in two small edits:

- **Arming remembers the cause.** Arming a follow-up records the prompt behind the arming turn in the follow-up's own record, before that record is sealed; with no cause available it records nothing, as before.
- **The firing wake claims it.** When the wake for a fired follow-up arrives, its turn is claimed for the recorded prompt; a follow-up armed with no cause stays upkeep on the computer.

Workers launched in that wake turn need no change: a launch from a wake turn already names the wake, and the wake now counts to the phone message that armed the follow-up, so the workers inherit it.

The evidence is the touched suites, with no live T3: the follow-up suite covers a recorded cause, none, a malformed one refused, and a cause kept through an update; the claim suite covers a fired follow-up counting to its cause, one with none, one whose record is gone, and any other result staying upkeep.

## 62. Settling or snoozing a thread in T3 now reaches FirstMate (16 November 2026)

He had archived a worker's thread in T3, then decided that putting a thread away should be his own reversible move, separate from FirstMate's cleanup.

The ask:

> Thinking let's bring back settled for T3 code. I had just archived a thread, but I realized I think my action should only like settle it That way I can unsettle it. So I don't see archive. Archive is something you do, and what I do is I settle. And when I settle or when I snooze I expect I'm thinking to also send a message to first mate so that the records are in sync.
>
> (16 November 2026)

The T3 fork's menus are being changed in parallel to offer Settle instead of Archive and to send FirstMate a message on each settle, un-settle, snooze, and un-snooze; this is FirstMate's half.

What was built:

- **The message is read.** The reader that already names the task behind a reply typed on a worker's thread now also reports the action line T3 adds, with a snooze's return time; a malformed or doubled action is refused, and an ordinary reply reads exactly as before.
- **Settle closes finished work.** A settled thread whose worker has finished, landed, and waits on nothing is cleaned up and its item closed with a note saying it was settled in T3.
  A thread with an open decision gets a one-line question instead, since FirstMate never closes a decision without his words, and a thread whose worker is still busy is left running with a word to him.
- **Un-settle brings it back.** An item a settle closed is reopened; anything else is left alone.
- **Snooze parks.** A snoozed thread parks its item until the snooze's date, or with no date for an open-ended snooze, the same as saying "snooze" in chat; un-snoozing lifts the park.
- **Unknown threads are let go.** A message about a thread no task records is acknowledged and nothing changes.
- **FirstMate's own moves stay quiet.** Its own snoozes and the archive at cleanup send nothing back.

The evidence is the touched suites on made-up records: the reader suite gains cases for each action, a dated, quoted, and open-ended snooze, an unknown thread, and malformed or doubled actions; the supervision suite checks the rules reach only a session running in T3.

## 63. A Fable worker never starts on a nearly-out account (16 November 2026)

On 16 November the first Claude account's Fable weekly allowance fell to 2% and then ran out, while new workers were still being sent there.
FirstMate's account rules already said such an account is no longer used, but nothing checked them when a worker started: FirstMate had to remember to read quota first.

Asked whether to file a fix so starting a worker refuses a Fable start on a nearly-out account, his answer:

> Yeah, do it.
>
> (16 November 2026)

What was built:

- **An opt-in floor.** A home sets `config/fable-quota-floor` with a weekly floor on an account's Fable allowance and on its all-models allowance, and a floor on its 5-hour window; this home uses 2% weekly and 50% for the 5-hour window.
  Without the file nothing is read and nothing changes.
- **The account the launch really uses.** On T3 Code that is the provider instance the launch runs on and that instance's own login folder, read from T3's provider settings rather than guessed from the instance's name; a settings file from a different T3 install is not trusted.
  On a pane backend it is the pinned or chosen account, or the one the launch passes on.
- **A refusal before anything starts.** At or below a floor, or with the allowance already exhausted, the start stops before a copy is leased or a thread opened, and says which account, the figure, the floor, and the two ways forward: another account, or an explicit override with a reason the task record keeps.
- **Unknown is not a no.** An account that cannot be measured, such as a rate-limited read or a missing Fable window, does not block; the worker starts and the task record keeps a one-line warning.

Checked against this home's three accounts at the time of writing, read-only: the first and third accounts were refused, with Fable at 0% and the third's 5-hour window at 0%, and the second passed.

The evidence is the new suite on made-up quota readings: refusals at each floor and on an exhausted allowance, a pass above every floor, unmeasured accounts proceeding with their reason, the ordinary login read with its folder unset, T3 instance mapping from made-up provider settings, malformed floor files, and through the real spawn script a refusal before launch, a pass with an unchanged record, a recorded warning, and the recorded override.

## 64. Every Claude worker is sized before it starts (16 November 2026)

Until now FirstMate chose an account for each worker by hand: read every account's quota, weigh what was already running, pick one.
The scout that measured what workers really cost showed fixed thresholds fail both ways, and a hand-run sizing costs a few thousand tokens that stay in FirstMate's context for the rest of the session.
The captain's ask:

> I think just recall the goal and make sure we size up each job before we start just take into consideration of quotas and how many workers we've already put on something.
>
> We should assess how costly this is because we're gonna be starting workers all day. We want this step to not cost too much.
>
> whatever you implement, make sure we have some way of like tracking how it's going.
>
> (16 November 2026)

What was built:

- **A sizing step inside every start.** With a cost table in the home's config, starting a Claude worker reads each account's quota once, sizes the job at its class's 90th percentile, and holds back what the workers and pipeline runs already on each account are still expected to spend: their 75th percentile less what their transcripts show they have spent.
  It starts on the account where the job fits whose week resets soonest, keeping 10 points of the 5-hour window and 2 points of the week in reserve, and checks the Fable allowance for Fable work.
- **One start, one account.** On T3 Code the pick rides that one start as its provider instance, so the home's standing account mapping is never rewritten; FirstMate can still name an account itself, and that choice wins and is recorded.
- **Waiting instead of failing.** When no account has room the start is held, the backlog item stays queued, and FirstMate is woken at the soonest reset where the job would fit; a wait over an hour is reported to the captain.
- **Tracking for the review.** Each start records the estimate, every account's reading, and why it chose; each cleanup records what the worker actually spent, how long it ran, and whether a usage limit cut it off.
  A report sets estimates against actuals per kind of job and counts cut-offs, waits, and the sizing step's own cost; a refit updates the cost table from those records.
- **Finding T3's own folder.** Both this and the Fable floor now find T3's settings in the folder whose environment id matches the signed-in server, such as a fork's own folder, instead of assuming the default one.

The table was seeded from the scout's own data: for example a Fable ship's 90th percentile is about 82% of the smaller account's 5-hour window, and an Opus high ship's about 6%.

A dry run against this home's three accounts, read-only and in a scratch copy of the home, took about 3 seconds and printed four lines per start.
It placed the ten running workers on the accounts their transcripts are written to.
An Opus ship went to the first account, whose week resets soonest and still had room for it at 7% left; Fable work skipped it (its Fable allowance at 0%) and went to the second, whose week resets before the third's.

The evidence is the new suite on made-up quota readings: a fit on the soonest-resetting account, a queued start and its wake, running and moments-old work held back, the Fable allowance, an unmeasured account, an explicit override, a malformed table, T3 instances and their folders, cleanup records, the report and refit, and through the real spawn script a start on the picked account, a deferred start with nothing launched, and an unchanged start with sizing off.

## 65. A nightly check finds unlabelled usage (16 November 2026)

The usage attribution review set out "born labelled": every token on T3's Usage page should carry a reason for counting to the phone or the computer, and a gap should be found by the system rather than by someone noticing odd numbers.
T3's side landed first: a read-only watchdog that tallies a day's tokens by reason and flags the ones that count to the computer only because nothing says otherwise.
This is FirstMate's side of the plan's first step:

> FirstMate's nightly check reads the watchdog figure and flags anything unlabelled, so a labelling gap is found by the system the same night instead of by eye.

What was built:

- **One more nightly step.** The nightly checks now run as one script, the clear check and then the usage-label check, each on its own so one failing never stops the other.
- **The check itself.** It reads the watchdog for the previous day, with no model call, and raises one backlog item naming each unlabelled reason, provider, and token count, such as "unregisteredSession, claude: 500 tokens".
  A fully labelled day raises nothing.
- **Unknown is not zero.** When the figure cannot be read (an older T3 build without the watchdog, T3 down, no credential, or an answer that does not read as a figure), the item says so and why instead.
- **No pile-up.** Later nights retitle and update the same item, reopening it if it was closed, so a gap that lasts a week is one item, not seven.

The evidence is a new suite against the fake T3 server and a scratch backlog: a labelled day, a gap summed by reason and provider, later nights on an open, held, and closed item, each way the figure can be unreadable, a dry run, and the nightly runner going on past a failed clear check.
A dry run against the live home read the installed T3 build, which does not yet have the watchdog, and would have raised the unreadable item.

## 66. Reviews and the supervision engine register themselves at birth (16 November 2026)

The usage-attribution review proposed that every agent session be born with its label instead of being labelled afterwards.
The captain's ask behind it:

> if going forward we would have a hundred percent coverage on the device attribution.
>
> (16 November 2026)

T3 now keeps a session register: a small hook in each tool's settings writes one line when a session starts, naming the FirstMate task its environment carries.
This step moves FirstMate's last outside-T3 sessions onto it and removes three manual labelling steps.

What zero-token probes showed (each session pointed at a dead API address, writing to a scratch register):

- **Reviews carried no task.** The review daemon runs under the system's service manager with a bare environment, so a review session registered as if someone had started it in a terminal.
- **The engine fired no hooks at all.** It runs Claude in safe mode, which turns every hook off, including one passed on the command line.
- **Codex skips a new hook silently until it is trusted.** It never prompts, so a worker never stalls; the hook simply does not run until a trust line is added.

What was built:

- **A review launcher wrapper.** `bin/fm-nm-agent-env.sh` sits in front of the review agent. In a pipeline run's folder it reads the run's branch and project from the review daemon's records, finds the one task recorded for them, and starts the agent under that task.
- **The host registers the engine.** Before each engine turn the supervision host runs the register hook itself, under the woken task, or under nothing for upkeep, which counts to the computer.
- **Removed:** the pipeline claim instruction in every no-mistakes brief, the engine's claim call, and the spawn's data-folder claim, with the claim script's three verbs they used.

The evidence is two zero-token review sessions from the same fixture run folder, one started directly (registered with no task) and one through the wrapper (registered under its task), and the new suites for the wrapper and the host's registration.

## 67. The fork's feature list gets one name per feature and a credit line (18 November 2026)

A catalogue of both forks' features, written for a video, found this fork's write-up uneven: some features had two or three names, one was missing from the front page, and an outside contributor's open pull request read as if it were upstream's own fix.
The captain asked for a light clean-up:

> I think just clean up the fork features to make sure that the description is good and That upstream hasn't covered it and it's documented well. Just like a cleanup.
>
> (18 November 2026)

What changed, in [FORK.md](../FORK.md) and the front page:

- **One name per feature.** Each section now uses the catalogue's short name, such as "Instant hand-over" and "Auto clearing on a notification", and the front page uses the same names in the same order, grouped as inside and outside T3 Code.
- **Every feature on the front page.** "Reply on a worker's thread" had only a section; it now has its line.
- **What it does, first.** Each section opens with one or two sentences on what the feature does for you, before how and why.
- **A credit line.** Each section ends with "Upstream: none", "partly" with the upstream pull requests, or "open PR", and an outside contributor's open pull request is never called upstream's own.
  Upstream was re-checked on the day: it covers none of the 35 features in full.
- **The other half.** Where the T3 Code fork carries the other half of a feature, the section links to it.

No code changed.

## 68. FirstMate stops deciding causes and names where work comes from (18 November 2026)

The usage-attribution redesign ("born labelled") moves the labelling into T3: work is labelled when it starts, from the thread it comes from.
The rule it serves, in the captain's words:

> if I start something and it starts on my phone, and until my next meaningful input it should be attributed to my phone and then I start inputting it from my computer, then it should start to be attributed to my computer and then if I switch back to my phone, then it's on my phone again.
>
> (16 November 2026)

Until now FirstMate worked out a cause itself: it walked its own process tree to find which T3 turn had started a command, then looked up that turn's prompt.
That guess was fragile, and T3 can now do the labelling itself, so FirstMate hands it an origin reference instead: the T3 thread the work comes from, and optionally when, `{"threadId", "at"}`.
Writing one needs no T3 call and no look at the process tree.

What changed:

- **A spawn** sends "this thread, as of when the spawn began" on the worker's launch, and records nothing: T3 binds the thread's birth from it.
- **A steer** keeps the reference in its inbox record, so a doorbell rung again later still binds to the turn that wrote the steer.
- **A note, a delayed follow-up, and a queued backlog item** keep the reference of the turn that wrote them; the wake about them claims it, and a queued item's first launch sends it.
- **A wake about a task** names that task's own thread, so the wake counts wherever the task counts now, including after he has steered it from the other device.
  The wake tries each candidate in order until T3 binds one.
- **A landing** keeps the landed task's thread for a T3 restart to name.
- **The nightly usage check** now also counts the day's failed claims, because a wake that fails to name its turn counts as upkeep on the computer, which T3's figure alone cannot tell from real upkeep.

Removed: the cause library and the process-tree lookup behind it (the helper's `cause` verb and five functions), and the `caused_by=` task record line.
Things written before this change that still carry a cause pass it on unchanged when they fire.

The evidence is the touched suites, run against the fake T3 server, which now models references and thread-only claims; no live T3 was called.

## 69. A ready report names its commit, and that commit is what lands (19 November 2026)

![One worker's branch with two reported stages and a third in progress: before, the single recorded commit refused stage 2 or was not there yet; now each report names its commit and exactly that commit lands](media/reported-landing.svg)

A long-lived `local-only` worker delivered stage after stage on one branch, and every stage after its first was refused at landing until FirstMate reset the task's record by hand.
A fix had been proposed, and this was the second time the same check had tripped (entry 31 was the first).

> Um we've tripped up on this issue before, and the rule was added as a response to the previous trip up. So this is the second time. Let's invoke our deep investigation from a fable agent to make sure that it agrees with the fix.
>
> (18 November 2026)

The check: when a worker reported ready, FirstMate recorded one commit for the task, by looking at the worker's copy once the worker had gone quiet, and would land only that commit for as long as the task lived.
The proposal let a new report replace the record once the recorded work had landed.

The investigation counted every refusal in this home's own records before judging the proposal.
In 20 days and 664 local landings, the record had refused finished work 114 times, in three ways:

- **No record yet, 80 times.** The landing was tried before FirstMate had looked, usually because the worker was still ending its turn.
- **The work had changed, 20 times.** It was revised, added to, or rebased after the report.
- **The record was about earlier work, 14 times.** A stage that had already landed, or a done line from before a scout was promoted.

The record had been edited by hand 79 times to get that work through, and in the cases traced it had not once stopped work that should not have landed.
The proposal repaired the third kind, the rarest.
Replaying the worker's real day of 24 stages, with made-up content, landed 1 stage without help on the old rule, 21 or 22 with the proposal, and 24 with the change below.

The cause was the model, not a missing case.
Upstream's worker reports once and stops, so one commit per task fits it.
Here workers keep working after their first report, and the report did not say which commit it was about, so FirstMate had to work that out afterwards.

> Yeah, go with the deep investigations workers fix on the landing issue.
>
> (19 November 2026)

What was built:

- **The report names its commit.** A `local-only` worker now reports `ready in branch <branch> at <commit id>`.
- **Exactly that commit lands.** The landing takes the commit the task's newest report names, and later commits stay on the branch until a report names them.
- **Nothing is stored.** The commit is read from the report each time, so there is no record to be missing or out of date, and reading a task's state no longer writes to it.
- **A fresh report for each change.** The next stage, a revision, and a rebase each get their own report naming their own commit.
- **An approval names its commit.** Where the captain approves each landing, FirstMate passes the approved commit and a newer report is refused, unless it is that commit rebased with exactly the same changes (entry 31's rule, kept for this).
- **An old-style report is refused with the line to write.** So is a promoted scout's old done line, which used to count as a ready report.

The choices made:

- **One fixed place for the commit.** It is read only from the start of the report, so a commit id mentioned anywhere else in the line is prose.
- **A short commit id is accepted** when it names exactly one commit on the task's branch, because workers already write short ones.
- **The newest report wins.** Two stages reported before the first lands go in together.
- **The hand reset is gone, not automated.** There is no record left to edit, so a report that will not land is fixed by the worker reporting again.

This departs from upstream on purpose, and [FORK.md](../FORK.md#reported-landings) says how and why.

The evidence is `tests/fm-merge-local.test.sh`: the twelve safety cases from the investigation, the 24-stage day as a made-up fixture, and the race cases the landing already had.
Under the old code the same day needed a hand reset at 23 of its 24 landings.

## 70. The bedtime routine counts to the computer (19 November 2026)

A measurement of T3 Code's phone figure found the label follows the last-touch rule almost exactly, but the phone figure mostly measured the night.
When he says he is going to bed, FirstMate updates its tools and starts one review per project over the day's landed work, and it started all of that inside the turn his goodnight began.
So the whole routine, its review agents included, counted to the device he said goodnight on, which was nearly always the phone: in three nights it was 45% of everything labelled phone.

His answer:

> bedtime routine should mostly be on computer. The carve outs are the items mentioned in the journal. Just reason through it. You know, if something is, like, responsible because of a process we set up that runs on the computer. It's attributed to the computer, and by default, it attributes to the computer, where essentially identifying which area should be appropriately attributed to a phone, which journal passing and items mentioned in the journal should be attributed to a phone.
>
> (19 November 2026)

What was built, on FirstMate's side:

- **A spawn can say "upkeep".** `fm-spawn.sh --upkeep` launches the worker's T3 thread as FirstMate's own upkeep, so it counts to the computer whichever turn starts it, and its review agents and the wakes about it follow it there.
- **It survives a wait.** A start held back for capacity or account room records upkeep on its backlog item, so the later start is upkeep even if nothing remembers the flag.
- **A T3 without it changes nothing.** The launch then goes exactly as before, with a note.

The choices made:

- **A word on the launch, not an order of steps.** The other way needed no T3 change: the goodnight turn would only leave a follow-up, and a later wake would start the routine.
  That works only while FirstMate keeps that order every night and no other notification shares the wake, so the launch says what the work is instead.
- **The carve-outs need nothing.** Filing a voice journal and work started from its items already count to the phone, and what he asks for in the goodnight message itself keeps its device, so those start without the flag.
- **The past stays as it is.** Closed days are final, so the change shows from the first night the T3 half is installed.

The T3 Code half, accepting the word on a launch, is a separate change to the fork; until it lands, the flag only adds the note.
The evidence is the touched suites, run against the fake T3 server, which now models the upkeep launch; no live T3 was called.

## 71. A T3 restart wakes only the workers it cut (19 November 2026)

After a T3 Code restart, FirstMate sent a "check where you stand" message to every worker whose last status line said working or waiting, whether or not the restart had taken anything from it.
He noticed the bill:

> The restarting of T3 triggers another round from all of its workers. And this triggering was very expensive because that that worker we were talking about had like 780,000 contacts. Is that something that we should look into optimizing? How will we do it?
>
> (19 November 2026)

A read-only investigation replayed every restart from 29 October to 19 November against T3's own records.
Of 39 such messages, 22 woke a worker that had lost nothing, and 4 were needed, all four with a trace T3 itself records.
Both upstreams leave idle and waiting threads asleep after a restart; the blanket message was this fork's own addition from 28 October, written when T3 resumed nothing, and never narrowed once it did.
His answer to the offered fix, wake only workers whose turn T3 shows as cut off and not picked up again:

> yeah sure
>
> (19 November 2026)

What was built, on FirstMate's side only:

- **Ask T3, then decide.** Recovery reads each working or waiting worker's thread status and messages only a worker whose turn reads cancelled or interrupted. A resumed run, a run that failed on a usage limit, and an idle worker waiting on him, on FirstMate or on a detached job are left asleep with their last status line still trusted.
- **Unreadable stays pending.** A thread that cannot be read leaves the restart unhandled so the next session start retries; a gone thread is reported as before.
- **Less code.** The "reported since the restart" time-stamp rule is gone, because a worker T3 resumed no longer reads as cut. The message text, the marker and the untrusted-claim rule stay for the workers that are messaged.

Replayed over the real record, this sends 2 messages instead of 39 and still catches every turn T3 shows as cut.
Two cases it handles later rather than at once, each picked up by the worker's declared wait time: a background command a worker never marked as awaited, which last happened before 12 November, and, with T3's continuation setting off, a marked background wait the restart killed, since T3 then wakes nobody and the worker's thread reads idle.

The choice to confirm: a worker he stopped by hand still reads as cut, so one whose last line says working is messaged at the next restart, as it is today.

The evidence is the T3 backend suite against the fake T3 server: a seven-worker case (one cancelled, one stopped, one resumed and running, one failed on a limit, three idle) where exactly the two cut turns are messaged and a second run does nothing.
[FORK.md](../FORK.md#restart-recovery) says how this now sits against both upstreams.

## 72. Journal items count as Journal whenever they start (20 November 2026)

T3 Code's Usage page now splits usage by process.
The ask:

> also can we add breakdown by process: journal, routine, others

Offered a separate slice for supervision, his choice was "Journal, Routines, Other, exactly as you said".

T3 decides the process from the label it already keeps on each turn and launch, so most of it needed nothing from FirstMate: a voice journal's filing turn is already claimed for the phone, which T3 now labels as journal work, and every worker launched in that turn inherits it.
The gap was a journal item started later, such as one he approves the next morning or a recovery start after a restart: that worker counted wherever the starting turn did, usually as Other.

What was built, on FirstMate's side:

- **A spawn can say "journal".** `fm-spawn.sh --journal` launches the worker's T3 thread as journal work, whichever turn starts it, mirroring `--upkeep` for the bedtime routine.
- **It survives a wait.** A start held back for capacity or account room records journal on its backlog item, so the later start is journal work too, and a wake about it before then counts to the phone.
- **One label at a time.** `--journal` beside `--upkeep` is refused before anything launches, since T3 refuses that launch.
- **A T3 without it changes nothing.** The launch then goes as before, with a note.

The choice made: an item started inside the journal's own filing turn still needs no flag, because that turn's own label keeps the device the journal actually came from, while `--journal` always counts to the phone.

The evidence is the touched suites, run against the fake T3 server, which now models the journal launch; no live T3 was called.

## 73. FirstMate can run on Antigravity inside T3 Code (20 November 2026)

![Before: the Stop hook waits inside the turn, so T3 shows it thinking and its 15-minute quiet bound fails the turn. After: the hook hands the wait to a detached waiter, the turn ends at once, and a real wake is rung into FirstMate's own thread](media/agy-t3-ring.svg)

On 20 November the main FirstMate thread was switched from Claude to Antigravity (Gemini 4 Neon) in T3 Code.
Within minutes:

> I see endless thinking
>
> (20 November 2026)

Then:

> Lets revert for now and give me a way for claude to fix this issue

And back on Claude:

> Lets fix this

The Antigravity session's own notes named four blockers, and each traced to one cause:

- **Not recognized.** T3 Code installs the Antigravity CLI under the name of Google's release, `antigravity`, while FirstMate knew it only as `agy`, so the session could not take its lock. FirstMate now accepts that exact name and nothing that merely contains it.
- **Endless thinking.** Antigravity runs every hook synchronously, as its own hook reference says, and FirstMate's Stop hook waited for the next wake inside the hook. In a terminal that is harmless; in T3 Code it kept the turn open, so T3 showed FirstMate thinking between turns, delivered each wake inside that same turn, and, by its 15-minute quiet bound for Antigravity, would fail the turn and replace the agent. Now, inside a T3 Code thread, the hook hands the wait to one detached waiter and the turn ends at once; the waiter rings FirstMate's own thread when a real wake arrives, the shape upstream already uses for Codex. If the waiter cannot start, that session falls back to the old wait, and outside T3 Code nothing changes. Two gaps were left, each leaving FirstMate unsupervised until the captain's next message: if T3 refused the ring three times, the waiter exited and nothing rang the thread again, with the wake held in its queue, and that next turn's end fell back to the old wait; and a wake rung while the Stop hook was still open went into the ending turn, so if T3 or Antigravity dropped it, nothing recorded it. Entry 74 closes both.
- **No thread id in tool shells.** The T3 Code app installed that morning was built before the upstream T3 Code fix that passes the thread id to Antigravity's tools (merged 18 November and already in the fork's source); a rebuild carries it, and nothing on FirstMate's side needed changing.
- **No dialog record.** The previous-dialog pointer had no Antigravity writer. The Stop hook now records each turn's prompts and final reply from the conversation's own transcript, on a home that runs the supervision host. It stays an unverified writer until a live session proves it, so until then the supervision session still hands every attended wake to the main session on Antigravity.

The evidence: six waiter cases against a fake T3 server, driven by a compiled process named `antigravity` that holds the lock, covering the clean turn end, one waiter across turns, the ring, a refused ring (where the case itself starts the next turn, standing in for the captain), a moved lock, and a waiter that never confirms; the dialog writer on made-up transcripts in Antigravity's format; and the writer's parser run read-only over the real transcript of that session, where every prompt and final reply came out.
What remains is the captain's live check on a rebuilt T3 Code.
[FORK.md](../FORK.md#antigravity-main-in-t3-code) says how this sits against upstream.

## 74. The Antigravity ring no longer goes quiet (22 November 2026)

![A wake the waiter catches is held in a file: a Stop hook that is still open hands it back to its own turn, and otherwise the waiter rings it once T3 reports the thread idle, retrying for about 20 minutes and leaving a GAVE UP note for the next turn end if T3 never takes it](media/agy-t3-ring-held-wake.svg)

The 21 November nightly review found the two gaps entry 73 left in the ring, where FirstMate on Antigravity inside T3 Code could end up with no watcher, no waiter, and no turn coming while a wake waited.
The captain does not run FirstMate on Antigravity today, but asked for the fix anyway:

> Okay, in that case, let's proceed to build it. While I don't plan to currently use it, I do think it's a respectable stance to ensure that anti gravity, which is a very popular provider these days can work with FirstMate. I think that's admirable for our fork to support.
>
> (22 November 2026)

What was built, all in the waiter and its Stop hook:

- **One held wake.** When the waiter's watcher closes on a wake, the waiter keeps it in a file and gives it to whichever owner comes first: a Stop hook, or a fresh turn the waiter rings.
- **A Stop hook that is still open takes it back.** A wake already pending at turn end closes the watcher while the hook is open, so the hook now hands it back to its own turn, as the old in-hook wait did, instead of it being rung into the prompt that is closing.
- **A ring only into an idle thread.** A wake that closes just as the hook returns waits until T3 reports the thread idle, so the ring always starts a fresh turn.
  A ring T3 says it steered into a running turn is not trusted: the wake is held again, and that turn's own Stop hook can take it.
- **Retries with a bound.** A ring T3 cannot take is retried after 5 seconds, then after waits that double up to 5 minutes, ten tries over about 20 minutes, so a T3 restart costs only a late wake.
  Waiting on a running turn is not a failed try.
- **A give-up you can see.** If all ten fail, a "GAVE UP" note goes in front of the held wake, and the captain's next turn end in that session hands both back before later turn ends fall back to the old in-hook wait; a new session finds the wake in its queue at start instead, without the note.

The choice made: the review offered two fixes for the ending-turn gap, handing a caught wake back to the Stop hook or waiting for an idle thread, and they are both here because each covers a moment the other cannot.
Only the open hook can catch a wake pending at turn end, and only the idle check can catch one that closes after the hook returned.
Both share the one held wake, which also carries the retries.

The evidence is four new cases against the fake T3 server, which now runs each turn as a T3 run that stays active while its Stop hook runs: a wake pending at turn end, a wake closing as the turn ends, T3 down for a few tries and then back, and T3 refusing every try.
Each failed on the old code at its own gap and passes now, beside the six earlier cases.
The fake server cannot show Antigravity's own prompt, so two things stay unproven until a live session: that T3 reads the thread as running for as long as the Stop hook is open, and that a ring sent once the thread is idle starts a turn Antigravity runs.

## 75. Incident response gets its own band on the Usage page (22 November 2026)

T3 Code's Usage page splits usage by process into Journal, Routines and Direct.
The ask:

> In T3's usage tab, can we also add instance response as a category here?

"Instance response" meant incident response: FirstMate's handling of a production alert from the incident intake, acknowledging it, checking which feeds are down, reading logs, and closing it as noise or escalating it.
On which fixes count, his rule:

> Yeah, if it's work that was automatically patched, it's instant response. If it's work that was proposed to me, then I alert then I approve it or I action it myself, then it's direct.

T3 now has a fourth band, Incidents, which FirstMate marks with a usage claim or a launch label; work an incident turn starts inherits it.
What was built, on FirstMate's side:

- **An alert's turn counts as incident work.** The intake saves each alert, its resolve, and its "cannot reach production" notice as an inbox note whose request id starts `incident-`; the wake drain now claims that turn as incident response, whatever origin the note carries.
  A turn that handles an alert no drain in it presented claims itself with `fm-t3-usage-claim.sh turn --process incident`.
- **A fix FirstMate starts on its own counts too.** `fm-spawn.sh --incident` launches the worker's T3 thread as incident work, whichever turn starts it, mirroring `--upkeep` and `--journal`, including a start held back for capacity.
  A fix proposed to him that he approves or does himself launches without it, so it stays Direct.
- **One label at a time.** Any two of `--upkeep`, `--journal` and `--incident` are refused before anything launches.
- **The nightly label check knows the new reason**, so incident work is never reported as unlabelled usage.

The choices made:

- When one drain presents an alert beside other wakes, the existing rule decides: the first wake T3 can bind names the turn, so an alert after a worker's status counts with that worker.
- A prompt he types in an incident turn stays his own Direct work, which is how T3 counts it; past usage is not relabelled.
- The spawn's two on-off label switches became one label, so a third label did not mean a third copy of the same checks.

The evidence is the touched suites, run against the fake T3 server, which now models the incident claim and launch; no live T3 was called.


## 76. The weekly clear check keeps its number (23 November 2026)

The Monday clear check reported 17 of 60 clears with a sign of harm for the week ending 23 November, one of them concrete: a decision already answered was asked again.
His call on it:

> Okay. Yeah, in that case that's a tolerable amount of harm. But we should keep that recorded number. We should keep observing that number just to see how it changes over time.

What was built:

- **A private record, one row per week.** `data/clear-watch/weekly.tsv` holds the week's end date, its clears, the clears with any sign, and the clears with the concrete sign. Rerunning a week replaces its row, and `--no-write` writes nothing.
- **A longer Monday line.** It now says how many of the flagged clears were concrete, and how the share with a sign compares with the previous recorded week (up, down or level, beside that week's own counts). With no earlier week it says nothing about change.
- **Seeded from the existing transcripts.** The week ending 23 November was computed again (60, 17, 1) so next Monday has something to compare with.

The choices made:

- The comparison is on the share of clears, not the raw count, because the number of clears varies from week to week.
- What counts as a sign of harm is unchanged.

The evidence is the clear check's own test suite, which covers the record, the replace-on-rerun, the comparison and the first week.

## 77. A worker card says whose move it is (23 November 2026)

The T3 sidebar's worker cards read "Ready", "Waiting" and "Waiting for captain", and those did not say who had to act: a finished build waiting on FirstMate read "Ready", while two review boards waiting on the captain read plain "Waiting".

> If it's waiting on you, let's just call it Queued. Should be the gray colour. Waiting, which I think it's something we inherited from T3 code. It kind of sometimes means testing, sometimes something else. Yeah, waiting is fine and the gray color. And then if it's waiting for captain, make it an orange color. And yeah, let's go clean up those cards.

What was built:

- **Waiting for captain** now also covers an open review board and a finished build whose landing needs the captain's approval.
- **Queued** replaces Ready and means FirstMate moves next: finished work, a blocked worker, an open question FirstMate settles, or a worker held for a later go.
- **Waiting** is what is left: a pause on something external, or a worker the captain snoozed.

The choices made:

- A review board stops counting the moment its decision is resolved, because the card reads the same record of open decisions the rest of FirstMate uses.
- A status log that cannot be read leaves the card as it is rather than guessing.
- The orange colour is a separate change in T3 Code, so this one changes words only.

The evidence is the card status test suite, with new cases for each rule, including a resolved and a snoozed review board.

## 78. Work held for bedtime says so (23 November 2026)

Two worker cards read Queued while they were really waiting for the captain to say he was going to bed: the chat media warehouse move and the Inkling 2 Mini tests.

> Maybe I like Scheduled.

> I guess both of these could be scheduled bedtime.

What was built:

- **Scheduled · bedtime** now shows on a worker that is finished, parked or paused and has a later-start hold whose reason begins "At bedtime".

The choices made:

- Waiting for captain and Testing still win, because they say something more urgent.
- A blocked or failed worker keeps its current label, so a broken worker never looks calmly scheduled.
- The label comes from the hold's existing reason, so no clock time or new field is stored.

The evidence is the card status test suite, with new cases for each rule, including a later-start hold with another reason and a blocked worker held for bedtime.

## 79. The bedtime label becomes a moon (23 November 2026)

> Okay instead of scheduled bedtime, let's do scheduled with a moon icon

What changed:

- **☾︎ Scheduled** replaces "Scheduled · bedtime" on a worker held for the captain's goodnight. Which workers get it, and where it ranks against the other labels, are unchanged.

The choices made:

- The moon is the text form of the symbol (U+263E followed by U+FE0E), so T3 Code draws it in the same gray as the rest of the label rather than as a coloured emoji.
- The label is plain text of a few characters, well inside T3's 32-character limit, so nothing changes in T3 Code.

## 80. An open board always reads as the captain's move (23 November 2026)

> I feel like the garment ticket is not really cute. I mean I can see it on the lavish board. I feel like it's waiting on me. Is there a mistake there?

> Yeah, I mean I raised it up because it's an error. So we should figure out what the error is and how to prevent it from happening any further.

The mistake was that the card trusted each worker's reading of the word "decision".
A chart scout left a report on a board for the captain, judged that a report was not a decision, and finished without saying the board needed the captain, so its card read Queued while the board sat waiting.

What changed:

- **Waiting for captain** now shows on a worker that is finished, parked or paused and owns a review board that is still listening, whether or not the worker declared it.

The choices made:

- The card reads the board's own registration, so the fact no longer depends on a worker's wording.
- Once the captain has sent feedback or closed the board, the next move is the worker's, so that board stops counting until the worker has acknowledged the feedback.
- A snoozed board reads Waiting, bedtime work keeps its moon, and a blocked or failed worker keeps its label.
- If the registration cannot be read, the card keeps the label the other rules give it.

The evidence is the card status test suite, which now reproduces the finished scout with an open board and covers each of these rules.

## 81. Cleanup stops killing work that is still running (23 November 2026)

Cleanup already waited for a worker's running turn or detached job, but it still killed a plain background command the worker had left running, treating it as a leftover.
The 23 November routing check found the gap, and [upstream issue 7606](https://github.com/kunchenguid/firstmate/issues/7606) describes the same failure: a post-merge cleanup killed a running end-to-end test and the run was reported as passed.

> I am all good to clear like just straight bugs, but if we're stopping repeats, we do want to understand like if upstream set them up for a reason.

What was built:

- **Cleanup refuses and names.** While a command the worker started is still running, a plain cleanup stops nothing and lists each one with its pid, command and age.
- **One narrow confirmation.** The main session can confirm that the named top-level processes and what they started are leftovers. If a top-level process changes, the confirmation refuses, and the landed-work checks still run. Short-lived children of a running test suite change nothing, so main hears about it once.
- **No endless silent retries.** The background session hands the named processes to the main session once per unchanged situation, and an automatic cleanup finishes by itself when they end.
- **Nothing interrupted reads as passed.** When cleanup does stop a command, its output names it and says the work was interrupted.

The choices made:

- Killing true leftovers stays, after confirmation, because upstream added it when stray test processes pinned the CPU for hours.
- The worker's own agent, its browser helper and its review-board listener do not hold a cleanup, because closing the worker is meant to end them.
- Anything cleanup cannot recognise counts as running, so a wrong guess costs one question and never a killed command.

The evidence is the cleanup and park test suites, plus a read-only pass over the live fleet: idle workers counted nothing, while a real dev server and running test jobs were named.

## 82. Firstmate reads out the calls that are really waiting (24 November 2026)

At the start of a session, Firstmate told the captain two items were waiting on him that he had snoozed in T3, and missed the two that T3 showed as "Waiting for captain".

> Snoozed ones should not be read out, but the ones T3 shows as "Waiting for captain" should be.

The cause was two lists that disagreed.
The digest's prominent open-decisions list is folded from the workers' status logs, so it still showed two review-board decisions whose tasks the captain had snoozed.
The two real calls had been moved onto held backlog items, which closes them in the status log, so they showed only as rows in the long backlog listing, and Firstmate trusted the prominent list.

What was built:

- **One rule, shared.** The rule that decides a T3 card reads "Waiting for captain", and which holds are a snooze, moved into one small library that the cards and Firstmate's wake digest both read, so the two can no longer drift.
- **A list of what waits on the captain.** Every digest now opens its decisions with a WAITING FOR CAPTAIN list: each captain call held in the backlog and due, with the worker it was raised for and anything it still waits behind. Calls the captain put off to a later date are named on one closing line with their dates.
- **Snoozed decisions are marked, not hidden.** An open decision on a snoozed task now says so, with the date it comes back or "no date", and sits after every decision that is still live, so Firstmate keeps the context without mistaking it for a waiting call.

How it reads, on a test home with one snoozed board, one board put off to a date, and one call moved to the backlog:

```
WAITING FOR CAPTAIN (captain calls held in the backlog and due, by the rule T3 labels Waiting for captain; a standing list, not new events, and a snoozed OPEN DECISIONS entry is never one of them):
chart-pick (for worker-n): Pick the chart
WAITING FOR CAPTAIN: put off by the captain, not waiting: groove until 2026-12-07
OPEN DECISIONS (still open, folded from the durable status logs - not just the latest line):
live-w [key=api] needs-decision: REST or RPC
board-a [key=board-review] needs-decision (snoozed, no date, not waiting on the captain): review board A
groove [key=board-review] needs-decision (snoozed until 2026-12-07, not waiting on the captain): review groove
```

The choices made:

- The list covers every due captain call in the backlog, not only those with a live T3 card, because a call outlives the worker that raised it.
- A call blocked behind other work still counts as waiting, as it does on the card, and says what it is blocked by.
- If the backlog cannot be read, the digest says so instead of showing an empty list, and the open decisions still print.

The evidence is the open-decisions suite, with new cases for a snoozed task's decision, a call moved to the backlog, a call whose date has arrived, and an unreadable backlog, plus the card status suite unchanged.

## 83. A new session stops costing an empty second turn (25 November 2026)

![Before: session start read the queue inside the startup hook and marked it shown while Firstmate received 2,000 of 62,000 characters, turn 1 answered in one line, and the next watcher announced a recovery that was empty 30 times in 32; after: session start previews and marks nothing, takes the dead watcher's lock over and acknowledges an empty start itself, and the next watcher starts quietly](media/session-start-settles.svg)

Starting a new Firstmate session produced two turns that said nothing: a one-line reply to the note that opened the session, then a "recovery" notification a few seconds later whose read of the queue was empty.
The captain asked what happens when something is waiting, and then:

> Yeah, let's deeply investigate this. We definitely want to be careful to map out every scenario so that we don't have any risk of like losing an action or regress.

The investigation read every recorded session start, 167 of them, and reproduced each case on made-up state.

- **The startup summary mostly never arrives.** It is about 62,000 characters; the harness passes on the first 2,000 and a file path. That happened at every one of the 167 starts.
- **Session start had already marked what it showed.** Its read of the queue ran inside the startup hook and took the receipt for three show-once kinds: unread status notes, the line for a finished worker no outcome covers, and routine supervision outcomes. Twice a routine outcome was listed at startup and never seen.
- **The second turn had nothing to do with the queue.** The old session's watcher dies with its lock still held, so the first watcher after turn 1 announces a recovery whatever is queued. It was empty in 30 of 32 rotations.
- **A worker finishing during a restart took three turns to be heard**, after one ignored summary and one empty turn.

After the report he named the weak point himself:

> I don't see T3s new, like... Like empty message turn has any real meaning.

What was built, in Firstmate:

- **Session start looks without marking.** Its read is a preview that prints the same lines and takes no receipt: no cursor moves, no queue entry is claimed, no acknowledgement is printed. The read that counts is the one Firstmate runs in a turn.
- **One line says what to do.** The `WAKE QUEUE` section now opens with a verdict that fits in what the harness passes on.
- **An empty start settles itself.** Session start takes a dead watcher's lock over the way a starting watcher would and, when the preview proves nothing is waiting, runs the existing acknowledgement that retires that downtime. The next watcher starts quietly.
- **A turn that reads the queue and never acknowledges is replayed** at that turn's end, instead of waiting for the next unrelated notification.

How the first line reads, on test homes:

```
Nothing is waiting. The previous watcher (pid 39842) had died without releasing its lock; session start took the lock over. Session start acknowledged the open recovery episode, so no follow-up wake is owed for it.
```

```
3 waiting (1 queued wake, 1 unread status line, 1 uncovered task outcome): run bin/fm-wake-drain.sh now, handle them, then run the acknowledgement it prints. The lines below are a preview that marks nothing as presented.
```

The choices made:

- Upstream was asked to skip the empty recovery in the watcher and declined, because the gap itself is news and a read and acknowledgement should retire it. So the watcher is untouched: session start reports the gap in its first line and makes that acknowledgement, and only when it can prove there is nothing else to do.
- Any doubt settles nothing: something waiting, a read that could not finish, a watcher still alive, an away session, a session without the lock. The notification then comes exactly as before.
- That acknowledgement can remove no queue entry and retires nothing while one is queued, so a notification that lands at any moment still gets its turn.
- The note that opens a rotated session still says to reply in one line. Changing it so that turn handles what is waiting is the T3 fork's half and follows separately.

The evidence is a regression test that fails on the old code (a startup nobody reads, then a drain that must still show the note), the session-start, queue, watcher and Stop-wrapper suites with new cases for each scenario, and a mutation check that the legacy-cursor case really bites.

## 84. A call held on a linked task counts as the captain's (29 November 2026)

On 28 November the rules-board scout parked on a review-board decision after each round, and each time the monitoring sent the right notification and then, about 40 seconds later, a stale alarm for the same parked worker; six times in one afternoon.
The scout's open call was held not on its own task but on a separate captain task raised for it, and the monitoring only asked whether the worker's own task was held.
Firstmate recommended fixing the cause, a small change so the monitoring also counts a call held on a linked task, and the reply was:

> ur call

What was built:

- **One question, one answer.** The captain-hold tool's open-call check can now ask whether a call is open for a task, on its own row or on any open captain row whose recorded hold origin is that task. Every monitoring path that asks this question goes through one helper, so the stale-alarm bound, the wedge alarm and the overdue-decision reminder all get the same answer.
- **Each held call keeps its own identity.** The alarm throttle is keyed by every open call's task, hold time and answer count, so a new or re-held call still alarms once on first sight.

The choices made:

- Cleanup, merge guards, forge settlement and the bearings board still ask about the row itself, because they decide what happens to that row, not whether the worker is waiting.
- The check found something the fix does not change: even a hold on the worker's own task lets one stale alarm through after each new status line, because that sight counts as the first of a new status.
  The fix removes the repeats after it, not that one; stopping it is a separate change to when the monitoring alarms.

The evidence is a new watcher test, with a call held on a linked task that re-alarmed on every pane change before the fix and is bounded after it, a captain-hold test for the new check, and the watcher and captain-hold suites passing.

## 85. A first look, a nightly scan and one security log (1 December 2026)

Workers here install packages and read outside pages with full access to the computer, and nothing checked a library before it came in.
On 30 November the captain wrote:

> I think there definitely needs to be a security check on any of the libraries we are using at least on the first level. If not, find a way to thoroughly check like a library and all of its dependencies before we touch it.

> we should at least have some protocol, and this protocol should be improving over time, like there should be a monitor on this process and that it improves over time.

An investigation proposed a protocol: free, invisible defaults first; skills, MCP servers, hooks and copied prompts reviewed like a tool update; assume a page will one day steer a worker; and every miss in one log, read weekly. His answer was "ok".

What was built:

- **A first look before a new library.** One command prints a package's age, publisher, source repository, weekly downloads, install script, known advisories and malware entries, and whether its name is one letter from a popular package's, then "ok" or "red flag" with the reasons. A known typo-squat of a very popular package came back as both malware and a look-alike name; a misspelled name came back as not on the registry at all.
- **A nightly dependency scan.** OSV-Scanner reads every registered project's lockfiles each night; a new advisory or malware entry goes in the log and the morning briefing.
- **A watch on remote MCP servers.** The tool list a server had when it was reviewed is kept, and a nightly check says when its tools or instructions change.
- **One security log.** Every check appends a row there, so the weekly rule review can see what got through and what caught it, and turn a repeated miss into a protocol change.

The choices made:

- The first look judges the version an install would actually pick under the new 7-day age wait, not simply the newest.
- A lookup that fails is a red flag, never an ok, because a check that could not run says nothing about the package.
- A look-alike name is only a red flag for a package with under 100,000 downloads a week. Among the thousand npm packages just below the 3,000 most popular, 23 sit one letter from a popular name (`ulid` and `uuid`, `cookies` and `cookie`), and all of them are in heavy use.
- The nightly scan reads only the versions a lockfile lists, so an unpinned requirements line is never guessed at, and it skips lockfiles under dot folders, which hold vendored copies rather than the project's own dependencies.
- A known finding is not logged twice; a new advisory for the same package version adds a row with just the new one.

The evidence is a test suite for each piece, run against fixture registries, a fixture scanner and a fixture MCP server with no network, plus live runs against the real registries, OSV and one remote MCP server.

## 86. An agent's own MCP servers stop holding cleanup (1 December 2026)

On 1 December every finished Claude worker's cleanup stopped on the same process, the computer-use MCP server every session starts, and each one had to be cleared by hand.
The same processes made finished Codex workers count as busy, so a "wait until the fleet is quiet" watch never fired.

> The CUA helper running with every claw worker is a repeating issue now, so let's fix it properly.

What was built:

- **An agent's MCP servers are part of the agent.** Cleanup and the fleet-idle check now leave out a process that a worker's agent started as one of the MCP servers its own configuration declares, whatever the server is called. Cleanup still stops any such server left running, and names it with the worker's own processes.
- **Codex's shared agent is covered too.** Codex runs one app-server outside every worker's copy and starts each worker's MCP servers in that worker's copy; those count as that agent's servers as well.

The choices made:

- The test is the agent's own configuration, read from the agent process itself: its environment, working directory and command line pick the Claude or Codex configuration it loaded. Being a direct child of the agent is not enough on its own, because a shell runs a lone background command by replacing itself with it, so `bash -lc "sleep 300"` from a shell tool also looks like a direct child of the agent, and that command must keep holding cleanup.
- Anything not proven keeps counting as before: a harness whose configuration is not read, a server started through a wrapper such as npx that rewrites its command line, and any process an MCP server starts itself.
- Removing the computer-use server from worker sessions was left as a separate choice; it would also save each worker the context its tool list costs.

The evidence is a read-only pass over the live fleet, where the old checks named the computer-use server of a Claude worker and of two finished Codex workers and the new ones name none of them while still naming a background command, plus new cleanup and fleet-idle tests for both shapes that fail on the old scripts and pass on the new ones.

## 87. Bedtime work starts while he sleeps (1 December 2026)

On the night of 1 December five bedtime reviews never started.
The away worker limit was nine, the number of task records standing at bedtime, and by 04:34 every one of those workers had finished or was waiting on him, so the limit read full until he came back at 13:31 with nothing running.
Nothing would have started them anyway: a start the limit refused left no record behind, and the overnight supervisor was not allowed to start work his goodnight did not name.

> it's interesting that the worker count is set to nine overnight. I assume that's too like that's like a threshold limit to prevent catastrophic failure of like some sort of doom loop or something. ... if we're setting a limit like that, then we do need to ... ensure that that limit is catching useful things such as like you should only count working workers instead of the waiting ones ... I'm also um interested in doubling that work account And yeah, let's build the fix.

And on letting the nightly upstream merges land overnight: "yes".

What was built:

- **Only working workers count.** A worker that has finished, failed, or is waiting on an answer, a blocker, or him frees its slot; a paused worker keeps it, because it carries on by itself.
- **A fixed limit.** The limit is now a number set per home, 18 on his, instead of whatever was running at bedtime.
- **A start that waits is recorded.** The refused start is kept with its exact command, a check wakes the overnight supervisor once a worker stops, and the supervisor runs it as it was decided. A nightly review that has not started by 07:00 is dropped and named in the morning's return brief, keeping the rule that reviews run only at night.
- **Nightly upstream merges land overnight.** A FirstMate or T3 Code upstream merge marked as one when it starts is landed by the overnight supervisor once its worker reports it ready, so the review behind it can follow. Every other local-only landing still waits for him.

The choices made:

- The count reads each worker's own status record, the same reading the rest of FirstMate uses, rather than asking every worker's window, which would cost a call per worker every five minutes all night.
- A home without the new setting gets a limit of 4, upstream's own floor, so on any other home the most workers working at once never goes above upstream's limit.
- A recorded start waits while its backlog item is still behind other work, so a review queued behind its upstream merge starts once the merge is done, not before.
- A recorded start that fails for any reason other than the limit is dropped and reported once, rather than retried every few minutes all night.
- The overnight supervisor lands an upstream merge only while the worker's ready report is its newest word; a question or more work after it sends the merge back to him.

The evidence is a regression test of the 1 December shape (nine records, six finished, two waiting on him: one counted), tests for the recorded start, its retry check, its 07:00 drop and the return brief line, and tests that the marked merge lands while he is away and that every other local-only landing is still refused.

## 88. Card words that each mean one thing (1 December 2026)

Five worker cards in his sidebar read "Waiting" and one read "Waiting for captain", and he could not tell what the gray ones meant.

> What's the difference between waiting and waiting for captain?

> Let's go with a deep investigator because it's it's a problem that we've tried many times, so certainly more than once. Let's deeply investigate and propose a very coherent system that's made from scratch that considers all of our needs.

The five gray cards meant five different things: a call he had put off to the next morning, two hand-overs that were FirstMate's to pass on, a planned pause to the end of a pilot week, and a card he had snoozed.
One of the hand-overs had sat for four hours.
The investigation found the sync sound, with twelve of twelve live labels matching the rule, and the fault in the rule: "Waiting" was where everything that fitted no other rule ended up.
It also found that the missed hand-over had been written with the word that means "this ends by itself", so every reader, FirstMate included, read it as nothing to do.

To "Build it?" he said: "Yes, it's that's um that's the good that's a good direction."

What was built:

| The card reads | It means |
| --- | --- |
| Waiting for captain | his move |
| Testing | the worker's review run is going |
| Failed | something broke, and it is FirstMate's move |
| Waiting, Waiting · 2 Dec | the worker waits on a job of its own or a stated end time, which ends by itself |
| ☾︎ Scheduled, Scheduled · 2 Dec | nobody's move until bedtime or that day |
| Snoozed, Snoozed · 2 Dec | he put it off, to that day when it has one |
| Queued | FirstMate's move |

- **Waiting is no longer the catch-all.** It shows only while a job of the worker's own is running or its stated end time is still ahead; a pause that names no end reads Queued.
- **Snoozed and Scheduled say their day.** Both used to read Waiting with no date.
- **One list of what waits on him.** The cards and FirstMate's own read-out now use one rule, so a review board or a finished build that turns a card orange is also in the list FirstMate reads out.
- **A dated park comes back.** A park he gave a date used to stay parked after that date; now it is back with him on the day, as a dated call already was.
- **A call behind unfinished work is not his yet.** It is listed apart, with the work it waits for, until that work is done.

The choices made:

- His words stay: Queued, Scheduled, the moon and the orange are the ones he picked on 23 November, and Snoozed is T3 Code's own word.
- A worker's question no longer turns a card orange by its key alone; the open board or FirstMate's call does, so the card and the read-out cannot disagree about it.
- A snooze given in chat does not move the card into T3 Code's Snoozed section, because nothing could then bring it back safely if the two records fell out of step; the card stays where it is and reads Snoozed with its day.
- A worker that has declared nothing keeps no label, as before, rather than a guess.
- Workers are now told to hand a step to FirstMate with the word that keeps it listed until answered, never with a pause.

The evidence is the rule run against the live home without publishing: of sixteen live cards thirteen kept their label and three changed, each as intended, from Waiting to Snoozed · 2 Dec, to Snoozed, and to Waiting · 2 Dec.
Forty test cases cover the cards, among them a hand-over written as a pause reading Queued, and one test checks that the read-out lists exactly the boards, landings and calls the cards show.

## 89. The rules move into files he can read (1 December 2026)

![A rule not tied to one person's life goes to the fork's crew.md, firstmate.md, or a changed upstream rule; one that is goes to the home's captain.md or brief-include.md, which win where the two conflict](media/rules-move.svg)

> the objective and the vision for this migration is so that our tastes and rules are ownable by a human being, by me. ... if we've done this right anytime we stand a rule we know very well where it's going to and we know if downstreams are gonna get it

He went through the proposed lines over five days, rewrote some, dropped others, and answered the rest in one sitting on 1 December.
Asked whether to start the move: "Yeah, lets do it".

What was built:

- **Three short files in the fork.** `preferences/crew.md` is for FirstMate and every worker, `preferences/firstmate.md` is for FirstMate alone, and `preferences/workers-howto.md` is the workers' step-by-step sheet. Session start and every worker's instructions read them by themselves.
- **What is his alone stays private.** The home's own two files keep only what is tied to him, his projects, people, machines, or accounts, and they win where the two conflict.
- **Seven upstream rules changed in place.** Where a rule of his contradicts one of upstream's, upstream's own line now says his version, and the fork notes list each with what upstream does and why.

The choices made:

- Upstream keeps every preference private, so this is a departure the fork makes for itself and never proposes back.
- A line that contradicts upstream is not repeated in the preference files, so FirstMate never meets two versions of one rule.
- Workers' mechanics live in the how-to sheet rather than in a file of worker-only rules, because FirstMate has to know every rule its workers follow anyway.
- A worker's instructions put the shared preferences before the home's own lines, which win, and both give way to the task itself.

The evidence is new tests for what session start prints and in what order, for what a worker's instructions carry and what a second mate's do not, and for a change to the preferences asking a running FirstMate to read again.

## 90. Settle goes away (2 December 2026)

![A thread action T3 sends to FirstMate: settled, unsettled, snoozed and unsnoozed before; snoozed and unsnoozed after](media/settle-removed.svg)

> lets remove settled from t3code. this means ios too

Asked what should replace it, he chose nothing: threads stay in the list until he archives a finished worker's, and he gives up his own way to put a thread away.

What was built, on FirstMate's side of the change:

- **Settle and un-settle are no longer thread actions.** The reader that names the task behind a message from a worker's thread knows only snoozed and unsnoozed now.
- **A settled line is an unknown action.** It is refused with the same error as any other action the reader does not know, and a test pins it.
- **The supervision instruction and the backend notes lose the settle rules.** FirstMate no longer closes or reopens a backlog item on a settle, and no longer writes a "Settled in T3" note.

The choices made:

- No compatibility path: a message from an older T3 that still sends a settle is refused, not quietly handled.
- Snooze and un-snooze behave exactly as before.
- The T3 Code fork's own removal of the menu items and the Settled section is a separate piece of work.

## 91. The night nothing started (2 December 2026)

![The night of 1-2 December on a timeline: the journal held overnight, a restart that read nothing waiting, the review dropped at 07:04 without a word, and what now speaks up at each point](media/night-of-2-dec.svg)

> We have a pretty serious breakdown of our processes last night where reviews werent run, journal items didnt get executed and we ended account1 on 32% which is a massive fail. Gotta look into what happened there and prevent this from happening again

A scout read the night's records and found three separate causes behind one weakness: the bedtime routine plans everything in one turn, and nothing reliably acted on what happened after that turn ended.

- **The review.** FirstMate's nightly review was recorded to start once the upstream merge landed, with a 07:00 deadline. The merge ran until 08:13, and the start was dropped at 07:04 with nothing said, because a drop while away was left for the return brief.
- **The journal.** A voice journal recorded just before bed reached FirstMate twelve minutes after the bedtime turn ended. The overnight supervisor judged filing it to be the main session's work, held it for the morning, and acknowledged its notification; the main session restarted at 05:38 to a summary that said nothing was waiting.
- **The account.** The night's plan held only the routine work, which used about 3% of a week that had 35% left before its reset. The checking runs went to a different account from the one sizing assumed.

What was built, the four fixes that change no standing rule:

- **Inbox notes stay in view.** Every queue read and session start lists each inbox note nobody has acknowledged, oldest first, with how long it has waited, and session start counts them as waiting work.
- **No silent drops.** A recorded start still waiting half an hour before its deadline is named once with what it waits on, its drop is named with the same reason in every posture, and the return brief leads with it.
- **Sizing follows the pipeline.** The account a checking run is sized on is read from the pipeline's own launcher setting, so the two can no longer disagree.
- **Known failures, written down.** A dated list of the suites that already fail on main, which a worker checks before re-running a failure on the old code, and upstream merges run only the suites for the files they change.

The choices made:

- Everything that would change one of his standing rules or how away mode works is held for his word: waiting for the journal before planning, handing the main session's work back to it while he is away, decoupling reviews from merges or relaxing the 07:00 deadline, and the "I got tokens to burn" skill.
- The retired sizing setting is refused with its replacement named, rather than read alongside the new one.
- A test for the return brief's dropped-start line had never run, passed by a stray line continuation as an argument to the test before it; it runs now.

The evidence is new tests for the inbox list and its count at session start, for the warning and the named drop with the item a start waits on, for the return brief leading with a drop, and for the sizing account following the pipeline's launcher.

## 92. Grok workers move to Grok Build (2 December 2026)

![Where a Grok worker runs inside T3 Code: before, on T3's retired Grok CLI driver, refused; T3's own Grok Build driver is not used because it runs inside the T3 server; now, on the ACP registry's cursor agent, Grok Build's own CLI](media/grok-build-route.svg)

> Oh, if it's a migration into a new thing, we should migrate with it

Upstream T3 Code replaced its Grok CLI driver with Grok Build. FirstMate still sent its Grok workers to the old driver, so every Grok start inside T3 Code was refused, the X-search route included.

What was built:

- A Grok worker inside T3 Code now runs Grok Build's own CLI through the ACP registry's `cursor` agent, the same way Cursor workers already ran.
- T3 Code's own Grok Build driver was not used: it runs inside the T3 Code server, so a thread cannot get the environment every FirstMate worker needs.
- The routing list on the Bridge groups Grok Build's model names (such as `cursor-grok-4.5-high`) under Grok.

The choices made:

- The registry agent is added to T3 Code's settings by hand, because T3 Code hides it from its Add provider search. The old Grok entry stays, since it keeps terminal Grok usage on the Usage page.
- Grok Build's model names carry their effort, so a Grok route sends no separate effort.
- Grok's earlier live check inside T3 Code was on the retired driver; the new route is covered by the test suites until it is checked live after sign-in.

The evidence is the updated adapter-table, model-selection, spawn and routing-list tests, run against a fake T3 Code catalog in today's shape.

## 93. Grok workers run xAI's Grok CLI through Grok Build (2 December 2026)

![Where a Grok worker runs inside T3 Code: earlier today on the ACP registry's cursor agent, Grok Build's Cursor-based CLI that needs a sign-in; now on its grok-build agent, xAI's Grok CLI, already signed in, with grok-4.7 and native X search](media/grok-cli-route.svg)

The choice put after entry 92: use Grok Build's Cursor-based tool, which needs a sign-in and might search X, or xAI's own Grok tool through the same Grok Build connection, which needs no sign-in, searches X, and still follows upstream.
The answer:

> Yep sure

What was built:

- A Grok worker inside T3 Code now runs xAI's Grok CLI through the ACP registry's `grok-build` agent instead of its `cursor` agent.
  Upstream T3 Code's Grok Build provider claims both agents, so this stays on upstream's own path.
- The Grok CLI offers `grok-4.7` with an effort setting of low, medium, high, or extra high, so a Grok route keeps its model and effort, the X-search route included.
- The routing list on the Bridge no longer has a separate grouping for Grok Build's `cursor-grok` model names.

The choices made:

- T3 Code runs the Grok CLI already installed and signed in on the Mac, through its own executable override for a registry agent.
  Letting T3 Code install the registry's copy failed: the Mac's npm only accepts packages at least seven days old, and xAI publishes a new Grok CLI almost daily.
- The earlier `cursor` instance was removed from T3 Code's settings, since nothing uses it now.

The evidence is T3 Code listing `grok-4.7` on the new instance, FirstMate choosing it at high effort against the live T3 Code, one short T3 Code thread on it answering a question through its X search tool, and the updated adapter-table, model-selection, spawn and routing-list tests.

## 94. The night's journal reaches main (2 December 2026)

![A bedtime with a journal after these changes: the gate waits for the transcript, the asks are planned, the away words carry the journal, and main's own work wakes the main session overnight](media/night-handback.svg)

> Yeah, I mostly agree. I think the exception is review stop waiting for upstream merges ... The rest seems good.

That was the answer to the prevention proposals in entry 91's investigation, so the ones that change a standing rule or how away mode works are built here; reviews no longer waiting for merges is still being settled and is not.

- **Hand-back.** The overnight supervisor gets a third verdict, `main`, for work that is the main session's own standing routine: a journal or other inbox note, or a recorded start that expired. It records the outcome and queues a check that only the main session takes, and while it waits every wake goes to the main session, which acts and goes back to sleep.
- **The journal joins the away words.** The goodnight entry takes the night's journal transcript beside the goodnight line, both recorded verbatim, so the overnight supervisor's mandate covers asks like "use all my tokens".
- **A home turn-end check.** A home can keep the main session's turn from ending while its own check refuses, a bounded number of times; this home uses it to keep the bedtime turn open while the journal is still being transcribed or its note is unread.
- **The journal gate and the quota log** are this home's own scripts, beside the voice-journal pass and the hourly quota check: the gate starts the transcription and waits for the pass to exit, then prints the transcripts to read; the quota log now reads all three accounts and wakes FirstMate once per account-week when more than 15% is left with under a day to the reset.

The choices made:

- The gate waits on the transcription process's exit, an event, rather than polling for the note.
- The hand-back row is never something the overnight supervisor can claim, so a wake cannot be swallowed the way the journal note was.
- A refused turn end is bounded at three in a row, so a broken check can never hold the session.
- The journal goes into the existing words record with one line naming it, rather than a new field, so nothing that reads the record had to change.

The evidence is new tests for the hand-back's store row, wake, routing and host delivery, for the journal recorded with the words, and for the turn-end check's bounds and scope.

## 95. Review boards get designed pages (4 December 2026)

![A sample review board built only from the new guide, on made-up data: its own type and colours, a ruler drawn from its subject, and the open calls written out in an "Open for you" list](media/designed-board-desktop.png)

> take the clawed artifact style and sort of allowing it to have that maybe like free reign without the lavish um styles into the lavish board where we still get annotation, we still get the side panel chat or the like AI agent hookups, but we're just not we're just allowing artifacts in Claude's kind of default design skills. To dominate a bit more while still presenting the same information.

A trial rebuilt four live review boards that way, as Lavish boards whose pages followed Claude's own page design, and he answered:

> Yeah, these do look better to be honest. So let's drive this for now.

Asked whether every review board should look like this, through one design guide that every board-building worker follows, he said yes.

What was built:

- **One guide, `review-board-design`,** an agent-only skill holding the rules in plain words, so a worker on any runtime can follow it: a look drawn from the board's subject (its own typefaces, a few colour tokens, one mark only that subject has), day and night through colour tokens, a layout that reads at phone width, desktop and phone or day and night pictures behind switches, a Full size button on every picture, and the open calls written out in an "Open for you" list instead of question forms.
- **Every scout brief that offers a board points at it,** in the same line that tells the worker how to run the board, so no brief repeats the rules.

The choices made:

- The guide is the look the captain asked for, which is the first step of Lavish's own design order, so it replaces Lavish's Tailwind and DaisyUI fallback without changing Lavish.
  Annotation, the conversation and rounds stay exactly as Lavish provides them.
- A picture opens with a Full size button rather than a tap, because in Lavish a click on a picture annotates it; the full-size view is marked so Lavish does not annotate that instead.
- Lavish runs a board without browser storage and treats fetching a file beside the page as another site, so the guide keeps everything a board needs inside the page.
- Boards made from a fixed template, Bearings and page snapshots, keep their own look.

![The same sample board at phone width in night: the switch bar stops sticking, the calls stack, and the pictures switch to their night versions](media/designed-board-phone-night.png)

The evidence is the sample board above, written from the guide alone on made-up data and checked once in a headless browser at 1440 and 400 px wide, day and night: nothing ran wider than the screen, Full size opened and closed, and the switches worked.
The brief tests now check that a scout brief offering a board names the guide, that the guide exists, and that a brief without Lavish does not name it.

## 96. A clear is a new session (4 December 2026)

![What a session gets when it opens: a new session and a /clear now both get the full startup summary, keep or take the lock, and drain waiting work first; a compaction keeps the short version](media/clear-is-a-new-session.svg)

> The slash clear really depends on if slash clear is currently handled the same way the start new session does meaning like when I send a new message after a clear is it effectively the same as hitting the start a new session button? Ideally it should be the same, I think. Yeah, ideally it should be the same.
>
> Yes, do it.

Before this, a session opened by a clear got a short startup summary with its bulky sections as file pointers, meant for a session that had only lost part of its context.
A clear loses all of it, so it now gets exactly what a new session gets: the full summary with every section inline, and the startup sweeps run again.

What was found on the way:

- In T3 Code a `/clear` already starts a fresh agent process, which opens as an ordinary startup, so the captain's own clears there already got the full summary; the main home's sessions show no in-process clear since 12 November.
  The short version was still what an in-process clear got: Claude Code's own `/clear`, Pi's `/new`, and omp's in-process `/new`, `/resume` and `/fork`.
- The one remaining difference in T3 Code is the first message: the new-session button sends a note saying to drain waiting work first, while after a clear the captain's own message comes first.
  The full summary already covers that turn: its waiting-work section leads with the drain-first line, and FirstMate's standing rule is to drain before acting at every session start, so no second instruction was added.

The choices made:

- A compaction keeps the short version: it keeps a summary of the conversation and often happens mid-task, and the full summary would spend the room the compaction just freed.
- A session that already holds the lock keeps it through the full start rather than being refused as a second session, which the lock already handled for the short version.
- omp's in-process `/resume` and `/fork` also map to a clear, so they now rerun the full start too; that is redundant but harmless, as it already is on Cursor.

The evidence is a new test that a clear after a completed startup prints the same sections as a new session, inline, keeps the same lock owner, and leads its waiting-work section with the drain-first line; it fails on the old routing.

## 97. A cleared question leaves the waiting list (4 December 2026)

![The captain's waiting list through a worker's sign-in question: before, the sign-in call stayed listed after it was answered; after, it clears when answered and the next question takes its place](media/hold-follows-its-key.svg)

On 3 December a voice-trial worker stopped on a one-time sign-in, and FirstMate held the worker's task for the captain with the reason "sign-in needed".
The captain signed in, FirstMate answered the worker, and the worker went on to post a review board.
The hold kept its sign-in reason, because nothing tied it to the worker's question, so the next session read it back and told the captain the sign-in was still needed.
FirstMate proposed that clearing the question also clear or update its waiting-list line, and the captain agreed:

> Yeah, I think that's a good idea then that you were able to def um identify the fault.

What was built:

- A hold for the captain can now name the worker question it exists for (`fm-captain-hold.sh hold --key`), and that link is recorded on the task when the hold is placed.
- When that question is answered - by FirstMate's reply, by the worker itself, or any other way that writes its resolution - the hold is released so the work goes on, or, when the worker already has another question open, moves to that question with the worker's own words as its reason.
  A call that is only a decision, with no work behind it, closes instead.
- This happens at answer time and again on every supervision turn, so the waiting list is corrected before it is shown.
- The existing check for two records of one call that disagree now also names a held task whose question is already answered, so an older or missed one is surfaced.

The choices made:

- Only an explicit resolution of the question ends the call.
  A worker finishing its work does not, so a captain call still outlives the work that raised it.
- A hold that names no question behaves as before and ends only on the captain's answer, a recorded reconciliation, or a PR policy.
  Older holds that predate this have no link, so they are left as they are.
- Holding the same task again keeps its link only when it asks the same question, as putting a call off to a later date does; a hold with a new question drops the old link, so answering the old question can never clear the new call.
- Clearing a hold this way is recorded as evidence of the answered question, never as the captain's own words, and it is not held back while the captain is away, because it settles no new captain decision.

The evidence is seven new regression tests that fail on the old code: the sign-in sequence answered through FirstMate, the same answered by the worker's own line with the disagreement check naming it until it clears, a hold moving to the worker's next question, a hold with a new question no longer following the old one, the same question held and answered alike twice recording each answer, an answer through FirstMate settling only its own hold while an unrelated one cannot settle, and the edge cases - an unanswered question refused, a re-hold of the same question keeping its link, a decision-only call closing once, and a finished worker settling nothing.

## 98. A rule change is checked on the way in (4 December 2026)

![One edit of a rule file: before, an approved rule went straight into a file with no check of where it was read, what it repeated or what it cost; after, the edit is refused until the rules runbook is loaded, the runbook's intake runs, and the result is checked again before the turn ends](media/rule-change-intake.svg)

The question that started it:

> do we have a specific run book on how to add rules? Like maybe that should be a skill so that the rules are added in accordance to our Startup context optimisation initiative. So that there's no chance of a worker adding rules to a place that isn't well defined or that doesn't get read. And also we can gate this process, such that when a rule gets added, it checks for conflict, it checks for duplicates ...
>
> — 4 December 2026

The home already had a rules runbook, but every approved rule went straight to its last step, "write it and record it", and four rules added that day skipped the checks.
Nothing stopped an edit of a rule file either: the existing skill gate watched shell commands, skill loads and file reads, never an edit or a write.
FirstMate recommended tightening the one runbook rather than adding a second, and the captain agreed:

> Yep ur call but do it properly

What was built in the fork:

- The rule check that already refused a gated step until its skill was loaded now also refuses any edit, write or shell write to a rule file until the home's rules runbook is loaded in that session, every time, for FirstMate and for its Claude workers.
  On Codex it checks only the primary's shell commands: Codex workers run with hooks off, and a Codex file edit is not a shell command.
  It acts only in a home that has the runbook, so a copy without one is never stuck.
- The rule files are one list: the fork's shared preferences plus the home's own list, which `bin/fm-rule-pretool-check.sh --rule-files` prints, so the gate and the home's post-change check never disagree about which files count.
- The startup size report gained a per-brief channel: the shared preferences and the home's brief text that every worker's instructions carry, with an 18,000 character ceiling beside the contract and always-loaded ceilings.

What the home keeps privately, beside it: the runbook's intake, which every rule change runs however confident (placement by reader, a duplicate and conflict search across every rule file, the size ceilings, the registry row and the log entry), and a check run at every turn end that refuses to let a changed rule file go unrecorded.

The choices made:

- The gate refuses every time until the runbook is loaded, not once: unlike a step reminder, a rule edit made without the intake is exactly the miss being fixed.
- Workers get only this gate from the rule check; the main session's step reminders and command habits stay off for them, as before.
- The shell side over-reports on purpose: a command whose redirection, `tee`, in-place `sed`, copy or move names a rule file is treated as a write, while a script that writes one is caught by the turn-end check instead.
- Near-duplicates are measured by word overlap weighted by rarity; on the home's own rule files about a third of the pairs it flags are unrelated, so a checked pair of different rules can be recorded once and is not flagged again.

The evidence is new tests for the gate (an edit refused every time until the runbook loads, shell writes, the list and its exclusions, a home without the runbook, a worker's scope), the hook registration test that now expects workers to reach only this check, and per-brief cases for the size report.

## 99. A parked pile that stays parked (4 December 2026)

![What happens to a call the captain parks: before, it was dated two weeks out with its options lost and came back by itself; after, it is parked with no date and its question kept, Bearings shows only a count, and it comes back as it was when he asks](media/parked-pile.svg)

On 4 December the captain parked the voice pen design call and set what the word means:

> parked = indefinitely snoozed ... snoozed with a time should be treated as 'scheduled'

He asked whether a parked item should be closed in FirstMate, or kept in a pile FirstMate never brings up, "but I can get first mate to look into that pile if I ever want to".
An investigation found that parking had been tried in some form eight times since October, and each time an item came back without his word: a date he never named, a second copy kept in T3 that drifted, or a list that showed held items whatever their kind.
He agreed to the pile, and asked for it to be built properly this time:

> Ok agreed. Just architect #1 properly as we've already tried this before and didnt get it quite right.

What was built:

- One command keeps the pile (`fm-parked-pile.sh`): `park` with his words, `unpark`, and `list`.
  A park has no date; a parked call keeps its question, options, origin and key exactly as they were, with one line recording when and in his words.
  `unpark` gives back what was parked: a call waits on the captain again from today, and work is free to start.
- Nothing else can write a park: the backlog command refuses a hand-written one, and refuses to start or lift a parked item, each time naming the pile's command.
- A parked item is never listed: Bearings leaves it out of Charted Next and shows one count line, and the waiting list, the session-start summary and the return brief leave it out.
- He can still answer or archive a parked call directly, cleaning up a parked call's worker keeps the call on the pile, and an archived parked call never reads as shipped work.
- A date he names is a schedule, not a park: a call put off to a date comes back on that date, and a timed snooze in T3 is recorded the same way.
- Worker cards say Parked, with no date, and Scheduled for a call put off to a date; Snoozed is gone.

The choices made:

- Each earlier attempt drifted for one of three reasons, and each now has a rule enforced in code with a test: a park never has a date, the backlog item is the only record, and every list filters on the parked kind and only counts it.
- A park without a date never comes back by a date, even one written around the command, so an old dated park stays in the pile rather than reappearing.
- A call brought back from the pile starts its waiting time again, because he raised it that day; keeping the old time would make it read as old and skip the Captain's Call.
- The command is not called `fm-park.sh`, because that name is upstream's command for a ship waiting on review.
- Parks made by hand before this have no record of whether they were a call or work, so a one-time `--was call|work` records it rather than guessing. Once the ten such rows were converted on 4 December the option was removed, and a park written outside the command is now warned of in `list` and refused rather than repaired.

The evidence is a new test suite for the pile and new cases in six existing suites: the wrapper refusals, Bearings counting and never listing, the waiting list and session-start summary marking and counting, answering and archiving a parked call, cleanup and an interrupted cleanup keeping it parked, the return brief counting it, and the cards reading Parked and Scheduled.

## 100. A worker waiting on its own job says Waiting (5 December 2026)

![A worker's card while its own background job runs: Working, then before this change only T3's dashed circle and a timer, now the word Waiting](media/t3-waiting-thread-card.svg)

On 5 December the captain looked at two worker cards on the T3 phone app, the shared screen check and the bottom-bar scout, which showed only T3's grey dashed circle and a timer, with no word.
T3 read both threads as `waiting`: each worker's turn had ended while a background job it started (its turn on the shared simulator lock) was still running, and T3 wakes the worker when that job ends.
FirstMate counted T3's `waiting` as working and took its label off, so the card said nothing.
Offered the existing `Waiting` label, which already means a wait that ends by itself, he agreed:

> Yeah, okay, so waiting is it, sounds like it's waiting. That's the status we should add.

What was built:

- A worker whose thread T3 reads `waiting` now carries `Waiting`, with no status line needed.
- Only a turn that is actually preparing, queued, starting, or running clears the label so T3 shows its own Working.
- The usual order still holds: a call for the captain, an active test run, and a failure each outrank it, and a worker that wrote `blocked:` or an open question still reads `Queued`.

The choices made:

- The card picks the label from T3's own read of the thread at the moment it changes the card, so FirstMate hands T3 a third label per card, for a waiting thread, beside the ones for between turns and for working.
- Supervision still counts a waiting thread as busy, since nobody needs to act and T3 wakes the worker itself; only the card tells the two apart.
- The map from a status line's verb to a worker's state now lives in one shared place, used both by the worker-state reader and by the card for a waiting thread, rather than in two copies.

The evidence is new cases in the card suite (a waiting thread reads Waiting, a running turn clears it, a blocker, an open question, a failure, a pending message, a captain call, and an active test run each win as before) and in the T3 bridge suite (the waiting label is picked only for a waiting thread, and a card without one is refused).

## 101. Work goes to the account most behind its pace (5 December 2026)

The captain's ask:

> btw lets revise account juggling rules to be use whichever account is under paced. upstream might already be this so check that first, if so we just revert to upstream
>
> (5 December 2026)

Upstream already ranks a home's declared accounts by quota-axi's `spendPriority`, the allowance on pace to reach its reset unused: positive is under-paced, 0 is on pace, negative is overdrawn.
This fork had replaced that with "the account whose allowance expires soonest", and the sizing step that picks the account for every Claude start used the same soonest-weekly-reset rule.
On 5 December that sent every new worker to the account with 14% of its week left, while the other two had 81% and 75%.

What was built:

- **The skill reads as upstream again.** The account section of the `quota-array-dispatch` skill is upstream's `spendPriority` ranking word for word, keeping only the fork's line that the sizing step makes the pick when sizing is on.
- **Sizing ranks by pace.** Among the accounts where the job fits, the sizing step now starts it on the one with the highest `spendPriority` on its limiting scope: the lowest of the scopes that bound the job, the account-wide one and, for Fable work, the Fable one.
  Upstream has no sizing step and no account choice for T3 Code workers, so this is upstream's ranking applied inside the fork's step rather than a straight revert.
- **What it shows.** Each account's line names its `spendPriority` and scope, the decision line names the one used, and the record keeps both.

The choices made:

- An account whose `spendPriority` quota-axi could not give ranks after every measured one, as upstream says never to treat unknown as healthy.
- A genuine tie falls back to the soonest weekly reset, so the pick never depends on the order of the accounts in the file.
- The fit check, the reserves, queueing when nothing fits, and the records' other fields are unchanged.

The evidence is the sizing suite: an under-paced account with a later reset now beats an over-paced one that resets sooner, an unknown `spendPriority` ranks after an overdrawn measured one, and a tie goes to the soonest reset, beside the existing cases, all passing.

## 102. Each review picks its own account (5 December 2026)

The captain's ask, on hearing that the review pipeline ran on one fixed account:

> Yeah, we should be making the review account selection dynamic. Makes me think if we've Over solidified the review pipeline.
>
> (5 December 2026)

Workers already started on the most under-paced account where they fit, but every review ran on whichever single account the review pipeline's config named, so it never followed the pace as the week moved.
Upstream no-mistakes can reorder agents by quota (claude against codex), but not choose between several accounts of one agent.

What was built:

- **A launcher that picks.** The pipeline can now start claude through `bin/fm-nm-claude.sh`, which asks the sizing step for the account and then runs that account's existing launcher.
  The pick is the workers' own: the same quota reading, the same fit check, the same `spendPriority` ranking, sized as a review.
- **One run, one account.** A review run is known by the folder the pipeline starts its agents in; the first claude start of a run picks and every later start of that run gets the same account, so a run never moves mid-way.
- **Sizing counts reviews where they really run.** A running review is held on the account its run picked, not the one the config names.

The choices made:

- A review cannot wait, so when no account has room it runs on the most under-paced one rather than queueing.
- When quota cannot be read it stays on the most recent pick, and the record says so; nothing in the pick ever stops a review.
- The pick takes about a second at a run's first start (with quota-axi's cache) and a few milliseconds at every later one.
- The pipeline's own background service does not have quota-axi on its path, so the sizing file can name it.

The evidence is three new cases in the sizing suite, run with stand-in launchers and fixture quota readings: a run's first start picks the under-paced account and keeps it when the pace changes, two simultaneous first starts land on one account, no room picks the most under-paced, unreadable quota stays on the last pick, and a running review is counted on its own pick.

## 103. One script marks work reviewed and publishes it (5 December 2026)

![Two lines: main takes every landing at once; the reviewed line takes only a finished review's final commit, joins main by a merge, and is what the cloud gets](media/reviewed-line.svg)

The captain's words, on the deep investigation's first stage:

> ok lets try this.
>
> (5 December 2026)

And on whether a finished review with no open question may land and publish by itself:

> sure
>
> (5 December 2026)

The investigation found the rule "land locally by day, review before anything reaches the cloud" sound, and the machinery not.
"Reviewed" was a marker a model moved by hand, and on four nights it was put past work no review had seen, three of those commits reaching GitHub.
Publishing was a sentence in the nightly routine, and on two nights a finished review was never pushed.
The review tool also sometimes ended a large review with files its last pass had not re-read, and nothing checked the tool's own record before the work was called reviewed.

What was built:

- **`bin/fm-reviewed-line.sh`**, the only thing that moves a project's reviewed line or publishes it.
  `land` takes a finished review task, checks the review tool's own record, joins the run's final commit to main by a merge, moves the line to that commit, pushes it, and writes one record line.
  `check` is the same coverage test for the worker at the review gate, and with `--repair` it first asks the tool for its own coverage pass.
  `status` shows per project whether the line is published and how much of main still waits for review; `push` retries a failed push.
- **A mark at spawn.** `fm-spawn --nightly-review` marks the review task; the local landing and pull-request merge scripts refuse such a task and point at the script.
- **Overnight landing.** While the captain is away, the overnight supervisor lands and publishes a marked review whose worker reported done with nothing after it, the same way it already lands the nightly upstream merges; a review with a question for him still waits.

The choices made:

- **Coverage credit.** A file counts as read when some review pass read it and it has not changed since, which is how the tool's own repair counts; on the 5 December FirstMate review that the investigation looked at, this finds every one of 212 files read, as the facts report concluded by hand.
- **The tool's own last commits.** Documentation and lint commits the tool makes after its last pass are listed in the record rather than holding the line, because the tool makes them after review by design; any other commit there refuses.
- **A gap waits for the captain.** A file never read holds the line, named, and only main can pass it, with the captain's words kept in the record.
- **The line is a local branch in every project**, FirstMate included.
  A short trial on throwaway repositories laid out like FirstMate's own home compared a local branch with using GitHub's main as the line: with a local branch a push that fails leaves the line moved and visibly ahead of the cloud, and the move needs no network, while with GitHub's main a failed push leaves no trace that the work was reviewed.
- **The pull request stays for now.** FirstMate, the baby project and ParkSim still have their review open a pull request; the push of the reviewed commit to main makes GitHub show it merged, so no merge commit is made on GitHub and the local main needs no second join.
- **Nothing in no-mistakes or upstream FirstMate changes.**

The evidence is the new reviewed-line suite (a clean review lands and publishes, daytime work joins by a merge, a conflict moves nothing, an unread file holds the line, credit only after the last change, the tool's own commits, only a straight fast-forward, unfinished runs, the guard, a failed push and its retry, the overnight landing and its refusals, the repair at the gate), new cases in the local landing, pull-request merge and spawn suites, and read-only checks of real finished runs of three projects against the tool's own record.

## 104. A phone change lands only with its pictures checked (5 December 2026)

![The T3 Code fork's screen check on its made-up phone: main on the left, a change on the right where the model chip slides under the send button, the overlap outlined in amber](media/phone-screen-check-reply-box.png)

The captain's ask:

> I see a lot of these types of regressions on iOS development. I don't see this as much when I make web. ... In either case, we want to try to find a way. To patch this hole.
>
> (4 December 2026)

An investigation found phone workers did picture their screens, but each on its own small made-up setup and only the part they changed, so most mistakes hid in states nobody pictured or sat in plain view with nobody comparing before and after.
The T3 Code fork now has a screen check that pictures a fixed list of screens on one shared made-up phone, before and after a change, outlines what moved, and lists layout faults such as the overlap above.
This entry is FirstMate's half: making that check a condition of landing, and running it each night as a net.

What was built:

- **Landing waits for the pictures.** For a project named in `config/screen-check`, a change that touches its phone-screen paths is refused by the local landing, and its worker's ready report is not accepted, until the task's `screens/` folder holds the review page, no layout fault new against main, and a `meant` or `fixed` mark on every changed picture.
  The refusal names every missing piece, the worker's brief says what to run, and `fm-screen-check.sh check <task>` lets the worker see what is still missing.
- **The night compares the whole day.** `fm-screen-check.sh nightly plan` gives a worker the range from last night's covered commit to main; the morning briefing then gets one line for any changed picture no landed task marked, any new layout fault, any picture not taken, or a night where phone screens changed and no check ran.
  Each gated landing is recorded, so the night knows which task's marks explain which change.

The choices made:

- Which projects and which paths count lives in the home's own config, so the shared FirstMate code names no project.
- A picture that could not be taken needs a mark like any change, and a malformed config refuses every gated landing rather than skip the check.
- The run itself happens in a worker on the simulator, not in the nightly script, because driving the simulator belongs to a worker with the device tools and the nightly script never writes to a project.
- The gate checks the output is complete, not that it was taken of the exact commit landing: the screen check's output names no commit yet.

The evidence is a new suite covering the refusals, the marks, the landing record, the nightly lines and the brief, all passing, and a dry run of the nightly report over the screen check's real proof run, which named all 22 unmarked pictures and the 14 new overlaps.

## 105. A finished Antigravity worker cleans up like a Claude one (5 December 2026)

The captain's ask:

> I see evidence of [upstream's author] using anti gravity in his first mate. I'm eager to try it out. ... Can you assess if anti-gravity is all good to go and tell me if it'll run both as first mate or just as workers for now.
>
> Maybe let's wait for the limits reading to come in and also yeah you fix whatever needs to be fixed ... We can either just use upstreams or um if it's a bug very specific to our crossover we'll just implement our own fix
>
> (5 December 2026)

The first Antigravity worker, on 1 December, finished its work but its cleanup was refused: it named the worker's own Antigravity agent and a T3 Code process under it as work still running, and had to be cleared by hand.
Upstream had already fixed the first half: its #8941 taught FirstMate that a process named `antigravity` is the agent, and that reached this fork on 4 December.
The second half is ours alone: the process under the agent is T3 Code's own MCP bridge, which T3 hands every agent it starts over ACP in the session itself, not in a file, so the 1 December rule for Claude's and Codex's MCP servers, which reads their configuration files, could not see it.
Upstream never needs to tell it apart, because it stops whatever a worker leaves in its copy.

What was built:

- The shared test for "this process is part of the agent" (`fm_agent_mcp_server_pids`) now also proves T3's bridge: its command must be T3's own executable and script, read from the T3 server that is the agent's parent, followed by `acp-mcp-bridge`, with T3's endpoint in its environment.
  Cleanup and the fleet-idle check both use it, so an idle Antigravity worker no longer reads as busy either.
- The same command under any other executable, and anything the agent runs from its shell, still holds cleanup, as before.
- It covers every agent T3 starts over ACP, such as the ACP registry agents, not only Antigravity.

The evidence: a live Antigravity thread on Gemini 4 Neon in T3 Code showed exactly that shape (agent, bridge, and its `sleep` command), and the new test named only the bridge as part of the agent, where the old code named nothing.
New stand-in tests in the cleanup and fleet-idle suites fail on the old code and pass now; both suites pass in full.

Antigravity's limits are not read yet.
T3 Code reads them with `agy usage`, which needs the sign-in in T3's own profile; from the T3 build staged today (upstream T3 Code's open #41982) new sign-ins go there instead of the macOS Keychain, so the reading waits for that build to install and one more sign-in.

## 106. A build firstmate starts for itself outlives its session (6 December 2026)

![Before: a build started in firstmate's own shell died with the session and its finish watch stayed silent for four hours; after: the build runs as firstmate's own detached job and its end, or its loss, wakes firstmate on the next cycle](media/own-jobs-timeline.svg)

The ask comes from the week-long new-session check he asked for on 4 December, so that each miss after a session change is found and its cause fixed until session changes are seamless.
On 6 December that check found the evening desktop and TestFlight builds he had been told were under way were dead: the build script had been started from firstmate's own session, sat waiting its turn for the heavy-test lock, and was stopped with that session, writing nothing.
The watch armed on its finish line would have stayed silent until its deadline four hours later.
The rule against starting such a job in firstmate's own session already existed, but only as a written note, and it was not followed.

What was built:

- `bin/fm-job.sh`, the detached-job launcher workers already use, now takes `--firstmate` for firstmate's own jobs: a build, a release, an install.
  It starts the command in a session of its own, outside the app's process tree, appends its output to a named log with `--log`, and prints the job's record: its runner's process id and start time.
  Extending the worker launcher, rather than adding a second one, keeps one owner for starting, timing out, stopping and reporting a detached job.
- The job's end reaches firstmate by itself: the watcher's existing cycle queues it as a wake, with the outcome, the command, the log and its last line.
  A job whose runner is gone without a result is reported as lost on that same cycle, so no watch waits for a deadline, and firstmate's own jobs need no separate finish watch.
- A home with such a job still to report keeps its supervision on even when no worker is running, and the new session's start lists the job while it runs, since it belongs to no worker task.
- `fm-job.sh detached` lets a build or release script refuse to run unless it was started this way, which turns the written rule into a check the script makes itself.
- The watch guide now says to start such a command only through the launcher.
  The same line added to the always-loaded rules was taken out again, because it pushed them over their size ceiling; a build or release script that calls `fm-job.sh detached` enforces it itself.

The evidence is five new tests in the launcher's suite (the detached start and its printed record, the named log, the guard, the ended and lost wakes, and the watcher waking with them) and new cases in the turn-end guard and session-start suites, all passing.

## 107. A new session reads landed work, answered questions and whole calls (6 December 2026)

![What a new session reads at startup, before and after: a landed worker still working now reads working, a message that leaves a question open warns, and a cut decision keeps its options](media/new-session-records.svg)

The week-long new-session check the captain asked for on 4 December, to find each miss in a new session's replies and fix its cause until a change of session is seamless, found five misses in the 6 December 14:18 session.
Three came from FirstMate's own records and startup summary, and those are fixed here; the other two were reading errors, not records.

What was built:

- A local-only landing is now recorded on the task: which commit landed and when.
  The startup summary and the worker's current-state read no longer list a task as waiting for landing once its newest ready commit is landed, whether FirstMate landed it or it landed another way.
  A worker still busy after that reads as working, since a long task carries on after each ready report; an idle one reads as landed and waiting only for cleanup.
- A message to a worker that has an open question, sent without saying which question it answers, is still sent, with one warning naming the open questions and how to close one.
  Many messages do not answer the open question, so it only warns.
- A line that carries a call - an open decision in the startup summary or the supervision digest, or a finished worker's call - is never cut before its options.
  When it is too long, the context before the options is shortened instead, and such a line may use up to twice the usual space.
  If the worker wrote something newer after asking, the short summary now shows that newer line and then the options it asked.

The choices made:

- The landing record is a field on the task rather than a status line, so it never wakes FirstMate and never reads as the worker's own words.
- Where options start is found from the shapes workers write: an "Options:" label, "pick" or "choose", numbered or lettered items, and otherwise the clause that recommends.
  A long line with none of those is cut as before.

The evidence is new regression tests in the landing, startup summary, worker state, message and open-decision suites, each pinning the case the check found: the landing record and a landing made another way, a landed worker that is busy or idle beside one still waiting, the warning and the cases that draw none, and a decision whose options and recommendation survive in every view.

## 108. Every quota read comes from T3 Code's own readings (6 December 2026)

The ask, in the captain's words:

> I wonder if we can unify the two. I know Axes are extremely token efficient, so yeah, you tell me.
>
> Yeah. Do it properly. Evaluate the token efficiency as well.

T3 Code already reads every provider's usage limits about every five minutes, for every Claude, Codex, Antigravity and Grok instance it runs.
FirstMate was asking the same vendors again with quota-axi: at every dispatch, for every account a worker could start on, before every Fable start, and in its hourly quota log.

What was built:

- One script, `bin/fm-quota.sh`, turns T3's saved readings into a quota-axi snapshot and runs quota-axi on it.
  quota-axi still computes the spend priority, runway, pace and its short report, so nothing about how a route or an account is chosen changed.
- Dispatch intake, typed dispatch resolution, worker sizing, the Fable floor, the account quota tools, lane capacity, the quota event source and the usage warner all read through it, and none of them asks a vendor any more.
- Each reading keeps its real time, which quota-axi shows as "last refreshed".
  A reading over ten minutes old, one T3 marked unavailable, and an instance T3 saved signed out are reported unknown with a one-line reason, never as fresh.
  There is no fallback to a live read: when T3 is not running, quota is unknown.
- Antigravity's Gemini windows are now known quota for the Antigravity worker, where the live read could not measure Antigravity at all; its Claude and GPT windows stay a separate Antigravity scope and never count toward a Claude account.
- The three Claude accounts are separate lanes in one report, the standing account being the ordinary row.

The evidence:

- T3's numbers matched the live vendor read on the same morning: Claude 45 percent left, Codex 94, Grok 95.
- A quota read now takes about 0.15 seconds instead of 0.8 to 0.9 seconds, and the intake report grew from about 385 to 570 tokens, because it now carries the Antigravity and extra Claude rows the old read could not.
- Reading T3's saved files directly instead would cost about 89,000 tokens for every provider, or 17,000 for one Claude account, and would still lack the spend priority.
- About 26 vendor requests an hour on an ordinary week of starts go away, and 4 more once the private hourly quota log moves to the new read.
- New regression tests cover the mapping for each provider, the age and sign-out reasons, the Claude lanes, the one-account reads, and, where quota-axi is installed, that the real quota-axi reads the snapshot offline.

## 109. Workers stuck on something only FirstMate can coordinate reach it (6 December 2026)

![Before, a retired rule stayed in every running worker's instructions and six workers queued behind one lock with nobody told; after, each cycle sends running workers the changed rules, and a long lock queue or a sleeping lock holder wakes FirstMate naming everyone involved](media/workers-unblocked-by-coordination.svg)

On the evening of 6 December the captain retired the Mac-wide heavy-test lock as a worker rule.
The rule left the home's worker instructions at once, but every worker already running had been launched with the old text, so they kept taking the lock.
One worker held it for 66 minutes with a test sweep while six others queued behind it for 18 to 59 minutes, some close to the hour after which their lock gives up and their run fails.
The digest showed those workers as paused with "job 1 waiting for its lock", and nothing woke FirstMate; the captain found the queue himself.
Once FirstMate looked, three messages cleared it within minutes.

When FirstMate offered to make rule changes reach running workers automatically, the captain answered:

> Yeah, I was hoping you would coordinate things like that. I mean your job as the coordinator who has understanding over all the workers is supposed to be, I guess, unblocking workers if they can be unblocked by your coordination.

What was built:

- Rules that change reach running workers.
  `bin/fm-worker-rules.sh` compares every running worker's launch instructions with the worker-facing text rendered now: the shared preferences, the home's own additions, and the worker role contract.
  It compares renderings rather than watching for edits, so no change can slip past, however it was made and whether it came before or after the worker started.
  A worker carrying older text is sent the difference through its steering inbox, and FirstMate is woken once with the sections that changed and who was sent them.
  A worker relaunched from its old brief is sent the change again; a send that fails is named with how to send it by hand.
- A queue behind another worker's lock reaches FirstMate.
  The job runner already noticed a job "waiting for its lock"; it now reads every lock wrapper on the Mac in one look and knows who holds each lock and who waits.
  A job of this home that has waited 15 minutes, or a lock held by a placeholder that only sleeps, wakes FirstMate once, naming the holder, every waiter and how long each has waited, and saying what to do: ask the holder to finish or release it, tell the waiters to stop waiting, or stop the placeholder.
  The digest's "waiting for its lock" now says for how long and who holds the lock.

The evidence:

- Run read-only against this home, the new check found the ten running workers still carrying the retired lock rule, and the change it would send each one shows the removed "Heavy test runs take turns" line and the new simulator rule.
- The lock reading, on the same evening, showed one worker holding the heavy-test lock with its test run and another queued behind it.
- New regression tests cover both: a retired rule reaching every running worker once, a relaunch, a failed send, a missing role contract, and the watcher's cycle; and a queue and a sleeping holder each waking FirstMate once, with locks outside this home's work left alone.

## 110. A question he already answered is not asked again (6 December 2026)

![Before and after: a new session that reads a report written before his answer used to record the question again and ask him; now the command that records it refuses and shows his words](media/answered-call-guard.svg)

On 6 December he answered and closed a question about an old email-sending password, and about fifteen minutes later a new session asked him again.
The session-coherence investigation replayed that case: unchanged sessions asked again in 20 of 29 runs, and two changes stopped it in every run.
His answer to its recommendation:

> Yes, build both.

What was built:

- The command that records a question for him now compares a new question with every question he has answered, in the backlog and in its archive of closed records.
  A match is refused before anything is written, showing his words, when he gave them and in which file, and his words on any later record that names it, so his first answer is never taken for his last.
  A question that truly differs goes ahead with `--new-question`, which records how it differs on the new question.
- The same search answers anyone who wants to look first: `bin/fm-captain-hold.sh answered` finds answered questions by their words or by id, archive included.
- As a one-week trial to 13 December, the new-session startup summary lists his answers of the last 24 hours, newest first, within 1,200 characters, and says nothing when there are none.
  Each recorded answer now carries the time it was recorded, which is what places it in the last day.

The choices made:

- The match is the wording score the investigation replayed over a month of 306 real questions.
  The refusal line sits at 0.60, where it fired on 3 of them: the true repeat and two near-twins asked minutes apart.
- A new record under an answered question's own name is refused even after that record was archived, because that is the same question asked again; in the trial, sessions that re-asked did exactly this.
- Holding the same question again with unchanged wording, such as putting it off to a date, is not checked.
- If the records cannot be read, the question goes ahead with a notice: the check never stands between him and a question.
- The startup list sits only in the short summary this home's sessions receive, which stays well under the size at which a session gets only a preview.

The evidence is three new tests in the captain-hold suite (a reworded repeat refused with his words, an unrelated question let through, a stated difference recorded, a repeat under an archived record's name refused; the search finding an archived answer and the later answer that names it; the recent list's window, order and cap), and the startup-summary budget test, which now carries eight long answers and measured 4,551 characters.

## 111. A worker's rule proposals are switched on before its work lands (6 December 2026)

![A worker's ready report names its switch-ons; FirstMate applies each one in the landing turn; only then does the work land, and a skipped one refuses the landing](media/switch-ons-land-with-the-work.svg)

The captain's ask:

> Aligned on the switch-on rule: the core of it is to make sure rules proposed by a worker are switched on when that work lands. Go and action it now.
>
> (6 December 2026)

On 5 December the reviewed line landed in the afternoon, and its switch-on (a set-up file and new rule text) was left on a plain to-do row.
Five fresh sessions later, the bedtime turn found the new tool, saw it had no set-up, and ran the night's reviews the old way, which is what its rules still said.
A worker cannot edit the captain's private rule files, so it proposes the text for FirstMate to apply when the work lands, and nothing made the landing wait for that.

What was built:

- Every ship ready report now names its switch-ons in a `[switch-ons=...]` tag before its colon: `none`, or the worker's proposal files under `data/<task>/private/`.
  A ready report without the tag, or with a proposal file in that folder it does not name, reads as not ready, the same way an unreachable named commit does, so a proposal cannot be quietly left out.
  The tag sits beside the time tag, so every reader of the report's text is unchanged.
- Each proposal is one file in a fixed shape: the target rule file, its registry label, the text the file contains once applied, any text it retires, and the proposed registry row and log entry.
- The local landing, the PR merge and the reviewed-line landing all refuse while a named switch-on is not applied, naming each item and the exact command to run again.
  Applied means the text is in the target and the home's own check passes; in the captain's home that check confirms the registry row, the log entry naming the label, and the rules intake check.
  A home with a rules runbook but no such check refuses every switch-on, so the gate never quietly drops to the text test alone.
- A rule file the worker's own copy tracks (a FirstMate preference) is not a switch-on: the worker changes it on its branch and it lands with the work.

Choices: the declaration is a bracketed tag rather than words after the report, because several readers take the report's text as exact (the PR URL forms especially), and a tag before the colon leaves all of them untouched.
There is no override flag; a landing that must go ahead without a switch-on still needs the captain's own explicit word, as for any other refusal.

The evidence: new cases in the local-landing suite (a report with no tag refused as not ready, `none` landing, an unapplied item refused and named with the command to run again, an applied one landing, and the declarations that are not ready), and in the PR-merge, reviewed-line and worker-state suites for the same refusals.
The landing, PR-merge, PR-registration, ready-report, review, cleanup, delivery, session-start and away suites now write the tagged report and pass, apart from two failures that come from where they ran, not from this change: the fleet-ledger suite's cleanup case fails the same way on the code before it when run inside a T3 Code worker, and the away-launch suite's Herdr case needs a running Herdr session.

## 112. The week alone ranks accounts (7 December 2026)

![7 Dec: before, Gemini's untouched 5-hour window scored a perfect 1.00 and won over Claude account 3's 0.82; after, the week alone ranks, Claude account 3 scores 0.85 against account 1's 0.20 for the same leftover, and an untouched week is unknown](media/ranking-by-the-week.svg)

The captain's ask:

> We should be ignoring the 5 hour windows. When it comes to the scoring. We can use the 5 hour windows to, like, as a binary gate on whether or not to start workers there because the 5 hour window blocks us. But it's the weekly that actually is, you know, the scoring part because that's the scarce part. 5 hours is more just like a sort of limit on the short-term burst. So yeah, score, please ignore 5 hour window.
>
> (7 December 2026)

On an extra push for accounts close to their weekly reset he said "You pick a curve for me", and the pick is no extra rule: the score already divides the leftover by the share of the week left, so the same 6 points left over scored 0.85 on an account resetting in 12 hours and 0.20 on one with about two days to go.

On 7 December worker routing still used quota-axi's `spendPriority`, which averages every window that bounds a scope, the 5-hour window included.
A Gemini model's untouched 5-hour window scored a perfect 1.00 against Claude account 3's 0.82, so a worker went to Gemini, and Gemini's score went negative within minutes of that one worker starting.

What was built:

- **One weekly score.** `quota_weekly` in `bin/fm-quota-axi-lib.sh` applies quota-axi's own per-window formula (the allowance projected to reach reset unused, divided by the share of the cycle left, weighted by cycle length) to a scope's bounding windows with the 5-hour ones left out.
  It reads the per-window pace figures quota-axi already publishes in its full JSON report, so quota-axi itself is unchanged.
- **Every ranking at a start uses it.** The Claude account pick in the sizing step, the typed dispatch resolver, the per-account readings, and the `quota-array-dispatch` skill's choice among profiles, which reads it from the new `bin/fm-quota.sh weekly`.
- **The 5-hour window is a yes/no check only.** The sizing step still refuses a start the 5-hour window cannot hold, and the skill's runway gates still apply.

The choices made:

- A week with nothing used yet is unknown rather than a perfect score, and ranks after every measured one; upstream counts such a window as burn-free.
- Where a scope has more than one weekly window (a Fable job's week and its Fable allowance), they are weighted as quota-axi weights them, so a scope with no 5-hour and no untouched window scores exactly what quota-axi's `spendPriority` says.
- No end-of-week switch or urgency modifier was added.

The evidence: the sizing suite gains the 7 December case (an untouched 5-hour window no longer outranks an account whose week scores higher) and an account near its reset outranking one with the same leftover further from it; the resolver suite gains the same 7 December case across providers; the quota-reading suite checks the weekly view against a fixture and against the installed quota-axi; and the per-account, Fable-floor, sizing and resolver suites pass.

## 113. Accounts about to lose their allowance take work first (7 December 2026)

![The reset weight: 1 at a fresh week, 2 a day out, 10 in the last 24 hours; and the three accounts' scores on 7 December, with and without a planned-reset mark](media/weekly-score-reset-weight.svg)

He holds banked weekly resets for two Claude accounts and wanted the ranking to know it:

> I need a way to convey to you and for you to remember that I intend to use the 2 resets on account one and account two. And so, they need to be maximally used and not considered to be on pace.

> Just make a note of why the bars are being inflated. So if you get a new session and you're like, oh, the bars are wrong, there should be a note that tells you, no, the bars are being inflated.

> operate as if I can get a new subscription at any time, or I can always apply a reset at any time, so your job is to just select the account that's most appropriate.

Two changes came out of it.

The weekly score itself changed.
It used to subtract the allowance already burnt at the current pace, so a lightly used fresh week outranked two accounts holding 38% and 60% of their weeks with two and three days to go.
What an account spent so far says nothing about whether what is left will be used; only where work goes from now on decides that.
The score is now the share of the week's allowance left over the share of the week left, times a weight that grows toward the reset and jumps to 10 inside the last 24 hours.
On that day's figures accounts 1 and 2 score 2.48 and 2.24 against the fresh account's 1.0, with no marks at all.
The last day's weight never piles more work on an account than it holds: a job still starts only where it fits on the real figures, counting what its running workers still need and a reserve, and a test pins that.

A planned-reset mark says an account's allowance is about to be thrown away.
`bin/fm-planned-reset.sh set <account> --words <his words>` records it against the account's current weekly reset, and while it stands the account's weekly windows count a full extra week, so it ranks first.
He then asked for it to stop on its own:

> set it to auto expire at the banked reset expiry. so past that time we go back to normal mode automatically

Each mark takes the banked reset's expiry and count from the reading T3 already saves (the same data behind T3's "Weekly reset · 1 left · expires in 3d 17h" card), and ends by itself at that expiry, when the banked count drops because he applied it, or when a fresh week starts.
Everywhere an inflated figure shows says so (`inflated=planned-reset`, "inflated by a planned reset" in the sizing lines), the config file opens with a note saying the figures are high on purpose, and a new session's digest prints one `PLANNED RESETS:` line.
Fit checks never see the inflation, so a marked account that is really out gets no job.

## 114. A finished nightly review lands by morning (7 December 2026)

On the first night the reviewed line was on, none of the four nightly reviews landed overnight, each for a different reason.
The investigation that found why (`upstream-sync-miss-deep`) listed the faults in the reviews' own landing path; his answer to its decision, which sent these repairs out as ordinary work:

> Very specifically, did we have Mac overloading concerns when we used to do this? if not definitely do it
>
> (7 December 2026)

What was built:

- **A pull-request project's review can land.** Its run stays "running" until its pull request merges, and only the landing's own push merges it, so `bin/fm-reviewed-line.sh` refused it forever. A run whose only open step waits on its own open pull request, with CI ready and the pull request on the run's final commit, now counts as finished. Dropping the pull request for those projects, as the reviewed-line plan's last stage proposes, was the other option; it would change three projects' delivery and their rule files, while this needed one check, so it waits for that stage.
- **A pull-request project's review starts its own run.** `bin/fm-brief.sh --nightly-review` writes instructions with no "report, then wait to be told to start", and `bin/fm-spawn.sh` refuses a no-mistakes nightly review on the ordinary instructions, so the 7 December idle (FirstMate's review waited 3 hours 25 minutes to be told) cannot recur.
- **A line after the finished report holds a landing only when it asks something.** While he is away the overnight supervisor landed a review only when its done report was the very last line, so one housekeeping line five seconds later held T3 Code's review. Now it refuses only on a question or blocker still open after the report, or a later failed report.
- **The review picker never falls back onto an account that is out.** When every saved usage reading was too old to trust, the picker stayed on its most recent pick, the account that had just run out. It now ranks again on the saved readings, however old, counting a window whose reset has passed as full, and never lands on an account they show with no more of its week than the reserve while another is not. A local-only nightly review's run (T3 Code, the life archive) is now counted against its account like any other review run, so reviews picked seconds apart see each other.

The choices made:

- The T3 Code review reporting before its whole-suite loop, and the pull-request review instructions, are rule changes, proposed for switching on rather than written here.
- The test browser that vanished mid-night was Playwright's own clean-up: any `playwright install` deletes cached browsers no surviving installing copy uses, and pooled worker copies come and go. The fix is Playwright's switch for that clean-up, `PLAYWRIGHT_SKIP_BROWSER_GC=1`, set once for the Mac in `~/.zshenv` beside the Playwright browser setting already there, rather than a per-worker setting in FirstMate's spawn, which would be a fork change for one host's tool.

The evidence: the reviewed-line suite gains the pull-request run (it lands; CI not ready, another commit, a closed pull request or another open step refuse) and the away landing past housekeeping lines (a blocker left open or a later failed report refuse); the brief and spawn suites gain the self-starting nightly instructions and their agreement check; the sizing suite replays 7 December (readings an hour old, the recent pick out of its week: the rerun goes to the other account), and fails on the old picker.

## 115. A planned reset holds even when no reading can be had (7 December 2026)

His marks from the same afternoon put accounts one and two first, so their allowance is used before the banked resets he plans to apply:

> I intend to use the 2 resets on account one and account two. And so, they need to be maximally used and not considered to be on pace.
>
> (7 December 2026)

That evening he asked whether that went in, since account three was still getting work.
It had, but only where a usage reading could be had.
At one start T3 had just restarted to install a new build and every saved reading was 11 minutes old, past the 10 minute limit, so no account could be measured; the picker then took the first unmeasured account in the sizing file's order, account three, and never looked at the marks.

What was built:

- **The unmeasured fallback takes a marked account first.** When no measured account fits, the start goes to an account that could not be measured with a warning as before, but one a standing planned reset names comes first, the soonest planned reset first; the account line and decision line say so, and the record names each account's mark.
- **Every other picker does the same.** A start the sizing cannot run for at all (its lock held, its step failing) still goes to the soonest marked account rather than wherever the spawn would default. The no-mistakes review picker, when no reading can be read even from the saved ones, takes the marked account before staying on its most recent pick, and finds the mark by name when no sizing pass ran.
- **A mark knows its own week has ended without a reading.** A mark already ended at its banked reset's expiry or once the reset was applied; the third end, the week rolling over, was only checked against a reading. It is now checked from the recorded reset time itself, so a mark judged with no reading never outlives its week.

The choices made:

- A mark on an account that cannot be measured is matched by name alone, since there is no reading to confirm its week; the ended checks above keep that safe. Where some accounts are measured and one fits, it still starts there before an unmeasured marked account: a mark changes the order, never starts work where nothing shows it fits ahead of an account known to fit.
- Why the readings were stale, and getting a fresh one before deciding, moved to a separate design investigation of usage readings; the findings from this work went to it.

The evidence: the sizing suite replays the 7 December start (three accounts in the file's order, every reading 11 minutes old): with no mark it goes to account three, with his two marks to account one, the soonest, and once account one's week has rolled over to account two; a start the sizing cannot run for goes to the marked account; a review run goes to the marked account on stale readings, with no readings over its most recent pick, and with no sizing pass at all. The planned-reset suite checks a mark with no reading ends when its week rolls over.

## 116. The captain's word can pass a commit made after the last review (8 December 2026)

The landing of T3 Code's 7 December nightly review refused because its last commit, a test fix the review tool made, came after the final review round, and his word on the landing could then pass only files no round had read.
The life archive's 8 December review was refused the same way.
Asked whether his word should also cover such a commit:

> Yes, fine.
>
> (8 December 2026)

What was built:

- **His word passes a commit made after the last review.** `bin/fm-reviewed-line.sh land` and `land-run` with `--captain-accepts` now pass a commit the check finds after the last review round that is not the tool's own document or lint step, a test fix or a merge included, as well as unread files. Only main can do it, and only with his words.
- **The record names what his word covered.** The landing's record line keeps his words beside the id of every commit they passed and the count of unread files.
- **The refusal says how to get past it.** Without his word the landing still refuses, now naming every such commit rather than only the first, and naming `--captain-accepts` as the way his word passes them.

The choices made:

- A merge after the last review is treated like any other such commit: named, and passed only on his word, since it is the same gap, a change no review round read.
- The record's count of files changed after the last review was renamed from `tool_files` to `after_review_files`, because with an accepted commit those files are no longer only the tool's; nothing reads the old name.

The evidence: the reviewed-line suite gains a review whose test fix and an extra commit follow the last round: refused without his word, naming both and `--captain-accepts`; refused for the overnight supervisor even with words; landed and published on his word with both commit ids and his words in the record; and a merge after the last round passed the same way through `land-run`.

## 117. Two reviews' held questions, answered and built (8 December 2026)

The 2 and 5 December reviews left questions only he could answer, and he took every recommendation:

> yes go for it
>
> (8 December 2026)

What was built:

- **A board note keeps naming what it was left on.** When a settled call is carried into a later round of a review board, the earliest copy keeps the plain id and each later copy takes its round as a suffix, so a note from round one still lands on round one's copy.
- **Loading the rules runbook lasts an hour.** A worker's session keeps its id through a compaction that drops the runbook's text, and nothing reset its load, so a compacted worker could edit a rule file without the runbook in mind; a load now lets rule-file writes through for an hour and is then needed again.
- **Rule files are checked after each command.** The rule-file gate reads a shell command before it runs and cannot see every write (`xargs`, `find -exec`, `git checkout`, `rsync`). Before a command run without the runbook loaded, FirstMate now notes each rule file's size and change time, and after it reports any rule file the command created, removed or changed, so the change gets its intake, or is undone unless the command was only a landing. A command that is only a landing (`bin/fm-reviewed-line.sh land` or `land-run`, or `bin/fm-merge-local.sh`) brings in reviewed work, so its change is sent to the intake and never undone. A worker watches only its own copy, so a change someone else makes meanwhile is never reported to it as its own; it costs about 0.15 seconds a command, and nothing while the runbook is loaded.
- **A project declares how it goes live in its registry line.** The rules said FirstMate runs each project's declared go-live after landing, but not where a project declares one. A project's registry entry now carries `go-live=` naming a command or a runbook, `bin/fm-project-mode.sh --go-live` reads it, and a project without one is finished at landing.
- **A project's own file can no longer silence the dependency scan.** OSV-Scanner reads an `osv-scanner.toml` beside each lockfile, so a project could hide a finding from the nightly scan. The scan now always passes the home's own exception list, where each entry records his word and its date, and an entry without one stops the scan as a failure.
- **The startup memory budget counts the shared preferences** session start prints, and the daily growth check watches them.
- **Each shared preference has one owner.** `preferences/crew.md` keeps the principles and `preferences/workers-howto.md` only how a worker carries them out, without restating them; and "clear bulk of the questions" reads "clear the bulk".

The choices made:

- The runbook's hour applies in every session, the main one included, so there is one rule; the main session's reset at compaction still clears it sooner.
- The command after-check reports rather than undoes: the command has already run, and only the session knows whether the change was its own.
- The landing commands do not run or print a go-live themselves; the registry is where a go-live is declared, and the landing rule reads it from there.

The evidence: the rule check's suite gains an expired load refused and a fresh load renewing it, in the main session and a worker; a change the gate missed reported after the command, a new and a removed rule file, parallel commands kept apart, nothing recorded with the runbook loaded, and a worker never shown the home's changes. The dependency scan's suite shows a project's own ignore file silencing a finding on the old script and not on the new one, an exception with his word silencing only its id, and one without it stopping the scan; a real OSV-Scanner run confirmed `--config` replaces the per-folder lookup. The registry suite resolves a command, a runbook and none, refuses a broken path, and leaves every posture alone.

## 118. A review board opens on the picture (8 December 2026)

![A review board round, before and after: before, a lede and the open calls push the picture far down the page; after, the current mockup sits right under the heading and the calls follow it](media/board-snapshot-first.svg)

He tried a different order on one of the day's review boards and asked for it everywhere:

> for each lavish round, I just want to see the current thing that we're iterating on and usually like get straight into the meat of it, such as the the the if it's the design page then you know I should be seeing a a screenshot or a mock-up within like three lines of text. It's like that's the main thing we're looking at, right? It's like I'm usually not reading all the text anyway. So let's try like almost minimizing the text um and and the decisions that I am to make or different variations they can kind of come after the current snapshot.
>
> (8 December 2026)

What was built: the board guide every worker follows now orders each round as the current mockup or screenshot first (for a written document, the current draft), within about three lines of text from the top at desktop and phone widths, then the open calls and the variations, briefly.
The "what changed since the last round" lede is gone; one line is allowed only when the round cannot be followed without it.

The choices made:

- The hero stays, kept to a kicker and a heading, so the board still names itself; its drawn mark sits beside or under the heading rather than above the picture.
- The open calls keep their "Open for you" name and every rule about ids, earlier rounds and what carries forward.
- The guide's one check before a board goes live now also confirms the picture is within those three lines at both widths.
- Boards built from a fixed template, Bearings and the page snapshots, keep their own look, and the boards already open are being re-laid separately.

The evidence is the guide itself and its check step; the change is to instructions only, so there is no suite to run.

## 119. Workers can no longer stop processes by name (9 December 2026)

![Three worker commands meet the kill guard: a typed pkill is refused by the command check before it runs, a pkill inside a script is refused by the stand-in program first on the worker's PATH, and kill of the worker's own recorded pid runs as before](media/worker-kill-guard.svg)

Just after midnight a worker tried to stop its own hidden browser windows with `pkill -f "<name>" -P 1`.
macOS `pkill` takes options only before the pattern, so `-P` and `1` became extra patterns, and `1` matched nearly every process on the Mac: T3 Code's window crashed and reloaded, Chrome's tabs died, other workers were cut off, and the review-board server and several local services went down.
Every worker's instructions already said to stop only servers it started, by their pid; this was the second time the written rule failed.
Asked whether to add a check or keep the written rule, he said:

> Yeah, we definitely need to stop this for good.
>
> (9 December 2026)

What was built: every ship and scout, in every project, now launches with two guards that refuse any command stopping processes chosen by name, pattern or broadcast, and tell the worker to stop only what it started, by the exact pid it recorded.

- A check reads each command a Claude worker runs before it runs: `pkill` and `killall` in any form, `kill` of a command substitution or of what `xargs` or `find -exec` feeds it, `kill 0`, `kill -1` and any process group, and a `kill "$pid"` when the same command searched for that pid by name.
- Stand-in `pkill` and `killall` programs sit first on every worker's PATH, so a script, a Makefile or a worker without hooks (Codex runs with them off) gets the same refusal and the real program never starts.
- A macOS login shell moves the system folders back in front of the stand-ins, and Codex runs every command in one, so each worker also gets a small zsh startup folder that reads the user's own startup files and then puts the stand-ins first again.

The choices made:

- Process groups are refused too: a group number names many processes, and a mistaken one is the same accident.
- `kill $(jobs -p)` and `kill $(cat <pid file>)` stay allowed, because both name only processes the worker started; every other substitution is refused.
- A command the check cannot read, but which mentions kill, is refused rather than let through.
- Both guards ride the launch firstmate controls (the per-worker hook file and the launch environment), never a project's own settings, so they reach every project.
- The main firstmate session and secondmates are not covered by this change.

The evidence: a new suite checks every refused and allowed shape through the check's own input mode without running any of them, proves the stand-ins refuse, and proves the zsh startup folder keeps them first in login and interactive shells; the launch suites prove a worker carries both guards on T3 and in a terminal pane.
Live on T3, a Claude worker and a Codex worker each had `pkill` and `killall` refused (typed, in a script, and through `bash -c`, every probe using a pattern that matches nothing), and each stopped its own test process by its pid as before.
The first live run found one false refusal, `command -v pkill` (a lookup), which was fixed and re-proved before landing.

## 120. An alert can take over a busy turn in one step (9 December 2026)

![An alert reaching a busy FirstMate thread with a message already queued: interrupt then send lets the queued message start first and the alert waits behind it; the one-command restart send that would have run the alert next was withdrawn on 9 December, so send always uses T3's default mode](media/send-restart-runs-first.svg)

On 9 December an incident alert interrupted FirstMate's running turn, but a message he had already queued started first and the alert waited behind it until someone pressed Steer.
After seeing that:

> we'll probably need to tighten that up investigate this
>
> (9 December 2026)

The investigation found the cause: the alert's sender interrupts and then sends as two calls, and T3 starts the next queued message the moment the interrupted turn ends, a fraction of a second before the alert arrives.
T3 already offers the fix in one command: a send in restart mode stops the running turn and runs the message next, ahead of anything queued.
Asked whether to build it so an alert always runs before an already-queued message, he said:

> Yeah, do it.
>
> (9 December 2026)

What was built, as the first of two steps: FirstMate's T3 client `send` takes `--mode auto|restart`, and the alert's sender switches to restart in a separate change.
Without the flag every send stays auto, so every existing caller behaves as before.

The choices made:

- Only auto and restart are offered, the two modes a caller here needs; any other value is refused before anything is sent.
- A thread with no running turn refuses a restart, and T3's code shows that refusal comes before anything is taken and only when nothing was delivered under that request id yet, while the request id, not the mode, names the delivery.
  So the refusal stays the client's "not delivered" answer, and the sender can fall back to today's interrupt-then-send under the same request id with no risk of a double delivery.
- No T3 change: restart's refusal on an idle thread is upstream's deliberate design, and the fallback covers it.

The evidence: the client's suite gains a case for the default auto, restart passed through to T3, a bad mode refused, restart on an idle thread refused as not delivered, its same-id fallback landing once, and restart on a running turn reported as restarted; the whole client suite passes.

Correction (9 December 2026): the nightly review removed `send --mode` before the alert's sender ever used it, because nothing in this repository called restart mode.
The client's `send` now always uses T3's default mode, its suite no longer has the mode cases above, and an alert still arrives by interrupt, then send.

## 121. The review boards in one Chrome tab group (9 December 2026)

![The test browser's tab strip at four steps: two boards open into a Boards group; a third board arriving adds a tab; a retired board's tab closes while his own tab, a copy outside the group and another group stay; a Boards group he makes himself is adopted and filled](media/boards-tab-group.svg)

He opens the review boards on his desktop and on his phone, and asked:

> Chrome allows... a group tabs to be accessible across devices. I'm wondering if we can put all of the [Lavish] boards on a group tab. kind of liking them to be grouped anyways, to be honest. Um, and the benefit I can also have is that I can access them on the phone easily. Can you do that?
>
> (9 December 2026)

A first check found that his Chrome already saves every tab group and syncs saved groups to his other devices, so a group that holds the boards reaches his phone with no setting changed.
The Claude extension he already has can make tab groups, but only its own, named after the agent session, and it was not connected that day; the other routes were a new extension or Chrome's remote debugging.
Given those options he chose a small extension of our own, and added that he would make the group himself and expected boards to open and close inside it without a page coming to the front.

What was built has two parts.
A small feed on the Mac lists the boards that are open, from the same records that arm and retire a board, and pushes the list to the browser whenever it changes.
A Chrome extension, loaded by hand into his own profile, keeps the group titled "Boards" in step with that list.

The choices made:

- The extension asks for tabs and tab groups only, plus access to the feed's own local address; it cannot read pages, and only another extension, never a web page, can read the feed.
- It opens every board in the background and never focuses a window or brings a tab to the front itself; only closing an ended board he is looking at lets Chrome show its neighbour.
- It adopts the group he titles "Boards", or makes one when none is open, and closes a board's page in that group only once the board has ended; his other tabs and groups are never touched.
- The feed is woken by the records changing, not on a timer, and says nothing when nothing changed; a short keep-alive message every 20 seconds is what lets Chrome keep the extension listening.

The evidence: in a throwaway Chrome profile launched in the background, the extension made the group, added a newly armed board, closed a retired board's tab, and adopted a group made by hand.
Through every step, the active tab and the window's focus never changed, and the test browser never came to the front of the screen.
It also reconnected by itself after the feed restarted, and was still listening after 45 idle seconds.
The feed's and the extension's own suites cover the same behaviour.

## 122. Usage figures are read again at the moment of a decision (9 December 2026)

![A worker sized while the screen is locked and every saved reading is 23 minutes old: before, the readings were thrown away, every account counted as unknown and the start went to the first account in the settings; now FirstMate asks T3 to read again, a reading T3 cannot refresh is kept as last known, and accounts rank by weekly score with measured figures first](media/usage-read-at-decision.svg)

On the night of 7 December a worker started on the wrong Claude account: all three accounts' usage figures were 23 minutes old, so sizing treated them as unknown and fell back to the first account in the settings instead of the one whose allowance was about to expire.
A design pass traced the old figures to T3 pausing its regular usage reads while the Mac's screen is locked, and put five calls to him.
His answer on 9 December:

> Okay, I reviewed it. Yes on all those questions.
>
> (9 December 2026)

This is the first stage, the fix for that night's fault, built on both sides at once: T3 gained a tool that reads an account's usage on request even while the screen is locked, and FirstMate now calls it.

What changed in FirstMate:

- Every quota read checks its saved figures first, and when any it needs are older than ten minutes, asks T3 once to read those accounts again, for the providers it was asked about only, waiting at most 3 seconds so the shortest caller's limit still has room for its answer.
- A figure T3 still cannot refresh is no longer thrown away: up to a week old it is kept as "last known", used for ranking and for the fit check, ranked below every account with fresh figures, and flagged with its age and the reason in the sizing line, the decision and the sizing record.
- A window whose reset passed at most ten minutes ago now counts as a fresh window instead of making the whole reading unusable; one that reset longer ago is unknown on its own, since what was used since cannot be told, and the reading's other windows, its weekly figures included, are kept.
- The review-run launcher's separate pass on week-old figures is gone, since every read now does what it did.
- Dispatch intake and the per-account quota rows also rank last-known figures below fresh ones and say so.

The choices made:

- The trust level is worked out from the reading's own time, which quota-axi passes through unchanged, so every picker reads it the same way from one shared definition rather than from the quota script's notes.
- A fresh reading whose window reset a few minutes ago is now rolled forward too, not dropped, so a recent reset never makes an account unknown.
- A figure over a week old is still unknown, as he chose.

The evidence: the quota script's suite covers an old reading asking T3 once, a fresh one asking nothing, T3 unreachable or without the tool leaving a last-known figure with its age, a reading past its reset rolled forward, and nothing over a week old used; the sizing suite replays the 7 December start on 11-minute-old figures and now picks the account with the highest weekly score, with a measured account ranked above last-known ones; the T3 client, intake and per-account quota suites cover the new call and the flag.

## 123. The life archive's module contract, measured every night (9 December 2026)

![The four gauges of the life archive's module contract by week: steps made for each new module in its first week (2, 0, 1, 1, 2, then 5, 3 and 2 so far); module edits forced by the core (49 in the week from 25 November, 0 since); the share of module changes that touch nothing else (19%, 14%, 16%, 23%); and changes that broke what another module uses (0, 0, 0, then 6)](media/contract-gauges.svg)

The life archive's repository shape, one public repository or a repository per module, waits on how its module contract moves.
The contract report of 8 December named four gauges for that, and measured them once with scripts run by hand.
Offered the choice to wait two more weeks with the gauges reported each night, he said:

> Yeah, okay. I don't think I'm quite ready to make this decision.
>
> (9 December 2026)

So the call comes back on 23 December, a Wednesday, the morning a measured week ends.

What changed:

- A nightly step, `fm-contract-gauges.sh`, reads the archive's git history and puts one line in the morning briefing: the last full week's four gauges, with this week's so far beside them.
- Every week since the archive's first is kept in `data/contract-gauges/weekly.json`, rewritten from the history each night, so the trend can be drawn as a chart on the day of the call.
- It reads the archive through git alone and writes nothing in it.

The choices made:

- Weeks start on Wednesday, the weekday of the contract's first version, as the report counted them, so the series continues the report's figures.
- A step lands with the first commit whose record holds that exact entry, so a step a review branch numbered and its merge renumbered counts when the merge lands.
- Whether a step was "made for" a new module was the report's own reading, by hand; the nightly stand-in counts a step when it adds a name the new module uses and at most one other module does.
  It agrees with the hand count for six of the report's eight new modules, and gives Attached photos one more and Sleep three fewer.
- Forced edits count the modules a breaking step's commit changed in this repository, so the week from 25 November reads 49 against the report's 57, which also counted two modules then kept in repositories of their own.

The evidence: run on the archive's history as it stood when the report was written, the script gives the report's six changes that broke what another module uses in the week from 2 December, its 19%, 14% and 16% of module changes that touched nothing else, and none of the contract's steps forcing a module edit since 1 December.
Its suite builds a made-up archive history and covers each gauge, a step renumbered by a merge, the line written once a night, a home with no archive, and a history it cannot read.

## 124. Board calls answered by tapping again (9 December 2026)

![A review board in night colours with annotation on: each open call is a short list of options with the worker's pick marked, one option picked per call, and each call's answer queued in the conversation panel as a choice naming the call and the option](media/board-calls-queued-desktop-night.png)

> By the way, I on lavish I am actually missing to be able to directly select the options in the decisions and then cue the answer. Can we bring that back?

Worker boards used to let him tap an option on a call and queue it as his answer.
They stopped on 4 December, when the new board design guide told workers to write open calls out as words "instead of question forms" and to skip Lavish's own guidance for collecting answers, which is what had given boards those controls.
Lavish itself never changed: Bearings, which builds its page from a fixed template, kept its tap-to-answer cards the whole time, and boards built before that day still had them.

What was built:

- **One shared script, `board-calls.js`,** in the design guide's folder: a worker copies it beside the board, writes each open call as a small form of options, and the script does the rest.
  Tapping an option only picks it; **Queue answer** queues exactly one answer for that call, and picking again replaces the queued answer rather than adding a second.
  The line under each call says whether the pick is only picked or queued and waiting for Send to Agent.
- **The design guide now asks for it** on every open call, in place of the rule that forbade it, so every worker's board gets the same controls.
- **The worker reads the pick as his answer:** each one arrives in the round as a choice whose text names the call and the option, such as "call-labels: b - In a list under the map".

The choices made:

- The worker's own pick is marked with a word beside the option, never pre-selected, so nothing is queued that he did not pick.
- The controls are the browser's own radio buttons and buttons, which Lavish leaves working while annotating, so a tap on an option's words picks it instead of opening a note.
- A worker board's answers use their own record format, so they can never be mistaken for an answer to one of the decisions Bearings files, which have their own path.
- Bearings keeps its own cards; both say "Queue answer" and mark what is queued the same way.

![The same board at phone width in day colours with annotation on: the options stack full width with large tap areas, and Lavish's bottom sheet shows one answer queued](media/board-calls-queued-phone-day.png)

The evidence: on a made-up board in Lavish 0.1.100, with annotation on, picks at desktop width in night colours and at phone width in day colours were queued, sent, captured by the board's listener for a stand-in worker and read back by the worker's reader as choices naming each call and option.
A new test runs the script in a real headless Chrome and checks that a tap picks without queuing, that Queue answer queues one choice naming the call and the option's words, that a changed pick replaces the queued one, that a board opened outside Lavish says nothing was queued, and that the worker reads each answer while Bearings' decision intake ignores it.

## 125. Board pictures shown whole (9 December 2026)

![A made-up review board at a laptop board's width: two whole phone screens side by side, with no frame and no scrollbar, and the desktop page below shown as crops](media/board-pictures-whole-desktop.png)

> I want to do the deepest rework that the investigation suggests. If you believe it's not sufficiently deep or addresses the root problem, starting another investigation. We want the deepest fix possible here.

An investigation into why Radar's board mockups kept looking broken found that the board design guide itself asked for part of it.
It said a tall picture scrolls inside a frame with a maximum height, and workers set that frame to 760 px.
A phone screenshot is 844 px tall, so every phone picture scrolled, and on a Mac set to always show scrollbars each one carried a bar that also squeezed the picture.
A worker's test browser draws no scrollbars at all, so no worker could ever see it.

What was built:

- **The guide shows every picture whole,** at its own shape: it fits the column's width, a phone picture is no wider than its phone, and nothing sets its height or puts it in a frame that scrolls or clips it.
  The Full size view fits the picture in the window and never scrolls either.
- **A page longer than one screen is shown as crops,** one picture per part the round is about, each taken at the device's screen size and captioned with the part it shows, the same crops for each variant so Before and After sit side by side.
- **A shared check, `board-pictures-check.js`,** sits beside the guide, and the guide's last check before a board goes up runs it at both widths.
  It reads the page's structure rather than its pixels, so it finds what a test browser cannot draw: a picture in a box that scrolls or cuts it, one squeezed off its own shape, one longer than a screen, one that did not load, and a page wider than the window.

The choices made:

- "Longer than one screen" means taller than 2.2 times its width (a phone screen is about 2.17) or drawn taller than 1000 px, so a whole phone screen passes and a whole desktop page does not.
- Pictures behind a switch or an earlier round are counted and not checked, so the check is run again with each switch.
- Radar's own way of making proposals is a separate piece of work and is not changed here.

![The same board at phone width: the board's heading, then the phone screen whole at the full width of the page](media/board-pictures-whole-phone.png)

The evidence: a made-up board in the old rule and the new one, run through the check in a test browser at 1080, 1440 and 390 px wide, in day and night.
The old rule's board was reported at every size: the phone picture in a frame that scrolls (758 px box, 840 px inside), and the whole desktop page scrolling in its frame and longer than one screen.
The new rule's board passed at every size, with four pictures checked and the closed Full size view counted as hidden.
A new test runs the check in a real headless Chrome on boards built to pass and to fail each way.

## 126. Writing a document together, live, inside Lavish (9 December 2026)

![A Markdown document open in Lavish: the worker's two changes waiting in the text, each tinted with its own Keep and Undo, the count with Keep all and Undo all at the top, and a note being written on a selected passage](media/doc-cowork-page.png)

The ask:

> Can we try to build a document co-working space with in inside lavish, just have it as like a template and any time we need to sort of work on a document we'll pull the same interface into lavish. I'm thinking it's kind of like um a markdown, like an obsidian-style markdown editor ... I'm thinking we still use the lavish window as our kind of like connection to the to an AI, and then the content window of lavish just becomes that sort of document content
>
> (7 December 2026)

A design pass on a Lavish board put three ways to him, from a page that only shows the document to one that edits it live.
He leaned to the live one, a short trial proved a Lavish page can talk live to a small server on the same Mac, and then he set the frame:

> We're definitely building the live. Um I'm just thinking for us to not treat obsidian as like first class citizen. I think in an ideal world this is a standalone document editor.
>
> (9 December 2026)

On the last round he said "ok go build it".

What was built:

- `bin/fm-doc.sh open <file>` puts any Markdown file in a Lavish page that edits it live, with Obsidian-style live preview and a Source switch; `open --new <name>` starts one under `data/docs/`.
- Every keystroke reaches the file within about a second, through a small document server that starts on demand and stops after thirty idle minutes.
  Two pages on one document, such as a desktop and a phone, stay in step through CodeMirror's collaboration protocol.
- The worker never edits the open file.
  It reads a copy, edits that, and proposes it; its changes land in the page as waiting changes he keeps or undoes, one at a time or all at once, and the page shows where the worker is writing.
- When the worker's edit touches words he changed after the worker read them, his words win: that part is refused and the worker redoes it on a fresh copy.
- Selecting text offers Note and Ask now, which go through Lavish's own conversation panel; each note carries where it points, and the worker can find that passage again after later typing.
- A save from any other app folds in as his own typing, History keeps copies before each worker change and every ten minutes, and with the server down the page shows the last copy, read only, until it comes back.
- A project's own tracked files are refused; those are edited in a worker's own copy so they land like any other change.

The choices made:

- The editor is CodeMirror 6, built once from pinned versions into one plain script file, because a Lavish page cannot load a module script; a build script, the lockfile and a checksum file sit beside it, and a fresh build matches the committed one byte for byte.
- The bundler is rolldown; esbuild was the first choice but the supply-chain check flagged its install script, so it was not installed.
- The page uses GitHub-flavored Markdown on its own, which drops the HTML, CSS and JavaScript parsers the default would bundle.
- The merge rules live in one module that the server and the tests share, and a fuzz run of about seven million random edits found no case where his words or the worker's were lost.
- Lavish itself is unchanged; the note reader now also prints the first level of a note's `target`, which any board that points notes at something can use.

The evidence is the new document suite (18 cases: live saving, waiting changes, keep and undo, refused clashes, outside saves, restarts, line endings, closing, history, two pages typing in one sentence, idle stop, placing a note, and the bundle checksums) and the process-event suite with a new case for a document note's target.
The page was checked in Lavish in a browser at desktop and phone widths, by day and by night: typing, Keep, Undo, a note reaching the panel, History, Source, and a server restart.
The first real document with him is the next step.

## 127. An account marked for a reset takes every job (9 December 2026)

![A job sized on 9 December with account two marked for a reset and 6% of its week left: before, account two ranked first but the job did not fit and went to account three; now the planned reset means fit is not required, so it starts on account two and firstmate applies the banked reset when it runs out](media/marked-account-takes-all.svg)

On 7 December he marked Claude account two for a banked weekly reset, so its remaining week would be used rather than thrown away.
Twice on 9 December the account chooser still started workers on account three, because the mark only raised account two's rank and a job that did not fit in its last 5 to 7 percent was still refused there.
His words:

> Hey u should have put them on account2 and apply reset when needed
>
> What? No. We just agreed everything runs on two, with u resetting when needed
>
> (9 December 2026)

What changed:

- While a planned-reset mark stands, its account takes every job, whether or not the job fits, and firstmate applies the banked reset when it runs out.
- With more than one mark, the soonest planned reset goes first, then the usual weekly ranking.
- The one exception: if the marked account's 5-hour window is spent right now, that start goes to the normal pick, since a worker that stops at once helps no one; the decision line names the account passed over.
- The fit check still runs on the real figures, and the decision line and the sizing record say "planned reset standing; fit not required" and whether the job fits.
- An explicit account choice still wins, and once the mark ends (the reset applied, the week rolled over, or the banked reset expired), fit decides again.

The choices made:

- Review runs follow the same pick, because they share it with workers and he asked for everything to run on the marked account.
- An account that cannot be measured still takes the job when its mark is found by name, as it did before when sizing could not read anything.
- The Fable quota floor is unchanged, so it can still refuse a Fable worker on a marked account at or below its floor.

The evidence: the sizing suite now starts a job on a marked account with 2 percent of its week left, where it does not fit, and says so; passes the marked account over while its 5-hour window is spent and takes it again once some is left; starts on a marked account it cannot measure over a measured one that fits; keeps an explicit choice; and lets fit decide again after the reset.
The review-run test shows a review following the mark on last-known figures.

## 128. A marked account's guards, and three reads that pointed the wrong way (9 December 2026)

![What a new session now reads about a marked account: the planned-reset line in its startup summary, the quota list naming the account claudesecond rather than default, and the spawn line ending with the pick's reason; and the three cases where the mark steps aside: a spent 5-hour window, a spent week, and no banked reset left](media/marked-account-reads.svg)

The change in entry 127 made a marked account take every job.
A review of the 9 December miss found two gaps in it, and three things a new session read that pointed it away from account two.
His words, after the review asked whether the fit check should stop blocking the top-ranked account in general:

> actually our weekly scoring should have put both on account2 without the reset anyway. only size-of-job would have stopped us.
>
> no this is not needed
>
> (9 December 2026)

What changed in the account chooser, shared by workers and review runs:

- A marked account whose week shows 0% left is passed over for that start, as one with a spent 5-hour window already was, so a reset that failed to apply cannot send every new start to an empty account.
- The mark skips the fit check only while T3's saved reading still shows a banked weekly reset on that account. A mark with none left, such as one given by hand, only ranks its account first: the job must fit there, and the decision names the account it passed over.
- The decision line now says how many banked resets the marked account holds.

What a new session reads:

- The Claude startup summary prints the planned-reset line, right after the away line. Before, only the full digest had it, which a Claude session never gets.
- The line now says what a mark does ("while a mark holds a banked reset, every job starts there whether or not it fits"), marks one with no banked reset as ranking first only, and when every mark has ended says "none standing" and names the marks to clear, instead of calling the accounts inflated on purpose. The note at the top of the marks file says the same.
- `bin/fm-quota.sh weekly` names the standing Claude account by its instance, such as `account=claudesecond`, where it used to say `default`. Other providers' rows are unchanged.
- The spawn's last line ends with the pick's reason, `sizing="..."`, so a session that keeps only that line still sees why the account was chosen.

The choices made:

- The startup line reads T3's saved readings only (`bin/fm-quota.sh --cached`), so a session's start never waits on T3 to read again.
- "No banked reset" includes the case where T3's reading says nothing about resets, since the rule is to skip the fit check only while a banked reset is shown.
- When sizing cannot run at all, the start still goes to the soonest marked account, banked reset or not: with no sizing there is no fit to check, so ranking first is the whole pick.
- The line says the banked reset "is due when it runs out" rather than who applies it, since that rule is still his call.

The evidence: the sizing suite passes a marked account over when its week is spent and names it; with a mark holding no banked reset, sends a job that does not fit elsewhere and says why, still ranks that account first when the job fits, and takes every job again once T3 shows a banked reset; and checks the spawn line ends with the recorded reason.
The planned-reset suite checks the line for standing, no-banked, mixed and all-ended marks.
The quota suite checks the claudesecond name, that a mark on the standing account still matches its row, and that a row no instance answered stays `default`; the startup suite checks the summary prints the line once, inside its first 2,000 characters.

## 129. Reset carve-outs replace planned-reset marks (9 December 2026)

Entries 127 and 128 describe planned-reset marks, which tied one account to its current weekly reset.
They are replaced by reset carve-outs, which record, from the captain's words, how an account he means to use banked resets on is treated until a stop point he sets.
The planned-reset command, its marks file and its suite are gone; `config/reset-carve-outs` and `bin/fm-reset-carve-out.sh` take their place.

What changed:

- A carve-out names one Claude or Codex account and says how many of its banked resets to use, how the account is used meanwhile, and when the entry stops.
- There are two treatments. `takes-every-job` starts every job there, fit or not, while T3 shows a banked reset it may still use. `first-in-line-must-fit` ranks the account ahead of every other, but a job starts there only when it fits.
- An entry ends by itself at its stop point, a banked-reset count or a time, read from T3's figures, with no one touching the file. `list` shows each entry as standing, ended (with why) or unread.
- Every figure a carve-out raises says so: `bin/fm-quota.sh weekly`, the account quota tools and dispatch resolution print `inflated=carve-out`, and the sizing lines say the score is inflated by its carve-out.
- The session-start digest and the Claude startup summary print one `RESET CARVE-OUTS` line naming each standing entry, how its account is treated, when it stops, and his words with their time, plus any ended entries to remove.
- The pick's reason, in the decision line, the sizing record and the spawn's `sizing="..."`, names the carve-out that decided it first, with its treatment and his words.

The choices made:

- The guards from entry 128 carry over. A `takes-every-job` account whose 5-hour window or week is spent right now is passed over for that start, and so is one whose Fable allowance is spent when the job is a Fable job. One with no banked reset it may use only goes first in line and must fit.
- Codex has no sizing step, so a Codex entry changes only its account's ranking.
- `bin/fm-reset-carve-out.sh allows <account>` answers whether a banked reset may be applied now, so whatever applies one asks first.
- T3 Code's own usage page is unchanged and keeps showing the real figures.

The evidence: the carve-out suite covers adding, changing, ending and listing entries, both stop points, and the startup line; the sizing suite covers both treatments, each guard, an unmeasured carved-out account, an explicit choice, and an entry ending at its stop point; the quota, dispatch and account quota suites check that the inflated figure is marked, and that a carve-out raises only its own account's figure, never another provider's.

## 130. Each rule says how it is held, and a rule goes in with one command (10 December 2026)

![Before: writing a rule took six hand steps (edit the text, copy the old version aside, add the registry row, write the history entry, give the confidence level, run the check), and a missed step was found only by the turn-end check. Now: firstmate writes a card holding his words, each recorded miss, the level and the rung, and one command writes every record, carries a renamed label through the corrections ledger and runs the check. Below, a bar of how the 333 instruction lines are held: built in 16, refused 3, caught 8, delivered 26, remembered 280, of which 73 are judgment, 47 are reference facts and 160 are planned to move up](media/rule-intake-command.svg)

A plan written on 9 December counted the instruction lines in a firstmate home: 333 of them, and 280 are held only by the reader remembering them.
It proposed a five-rung ladder, strongest first: built in (a tool does the step), refused (a guard blocks the wrong step), caught (a check flags the miss after), delivered (the text is put in front of the agent when it applies) and remembered (prose only).
His words, after the idea that account entries should be fields a tool reads:

> Yeah, this is likely a good idea. This reminds me of potatoes treat that we should try to turn as many run books. into scripts as possible. I'm interested in giving back. Which is part of a tweet, giving that a go at identifying the tiers of... quality targets in our rule set. This is likely a large sale effort. But we have the tokens, so let's do it.
>
> (9 December 2026, dictated; the tweet is poteto's ladder for removing a correction for good)

Shown the plan's three calls, the answer was "Yep ok go" (10 December 2026): adopt the ladder, move his words into the tool once a tool holds a rule, and start all six first-wave changes at once.
This is the one the others depend on: the rule registry gains the ladder, and writing a rule becomes one command.

What changed in the rule registry, which lives in each home's private data:

- Every row names its rung and what holds it: the script, guard or check for the four strong rungs, and for a remembered rule either nothing yet, `judgment: ...` for a call only a reader can make, or `reference: ...` for a fact looked up when needed.
- A path a row names as its holder must exist.
- The 34 guards and checks that live only in code, with no rule line naming them, now have rows of their own under a `code:` key, so a guard that is deleted shows up as a gone row.

What changed in writing a rule:

- `rule_intake.py status` lists each rule text that changed since the last passing check, with a blank card for it. Firstmate fills in the judgment: his words, each recorded miss with its date, the confidence level and the rung.
- `rule_intake.py apply` writes every record from the cards: the registry row, the archived before-version, the history entry and the level. It refuses a card that is short of what its level needs, such as a level 3 rule with fewer than two dated misses. Running the same cards twice writes nothing twice.
- A renamed rule carries its label through the corrections ledger and the files that count by it, so old misses keep counting against the rule.
- The turn-end check refuses a new or changed rule with no rung.
- A second recorded miss on a remembered rule that is not marked judgment opens a "move it up" item in the backlog, once per rule, so a rule that keeps being missed is put forward for a stronger rung instead of being reworded again.

The choices made:

- The before-version comes from a copy of every rule file kept at the last passing check, so firstmate edits rule text with its normal tools and the command still knows what the text said before. The old steps asked firstmate to copy the file aside by hand before editing.
- The move-up item opens only on a miss recorded after the change, so the misses already in the ledger did not open a batch of items on the first day.
- A guard gets a row of its own only when no rule row already names it as its holder.
- The rule that only one model may judge rule changes stays remembered: the command starts no agents, so nothing in it can hold that rule.

The evidence: each new check and the command were proved by replaying a recorded miss.
Replaying a 9 December reword through a card produced the same archive and an equivalent history entry to the ones written by hand.
A hand-written registry row like the one refused on 7 December is now refused for its missing rung, and the command writes the row instead.
Carrying four orphaned labels to their rules' current names cut the misses counted against no rule from 20 to 8.
Replaying the ledger week of 15 November opened five move-up items and left the one marked judgment alone.
The intake check's suite (28 tests) and the new intake command's suite (21 tests) pass.

## 131. A date that passes wakes Firstmate (10 December 2026)

![Before: the weekly rule review's date passed on 30 November and nothing woke anyone for ten days. After, replaying the 30 November backlog on 1 December: the overdue check wakes Firstmate once naming nine items past their date, starts the review's mechanical half, and its summary says which reviews to start next](media/overdue-check-replay.svg)

The weekly fact check and rule review last ran on 22 November.
Its backlog item's date passed on 30 November, and nothing brought it up, so the home's own record of how its rules hold up went dark.
His words, on the plan to turn as many runbooks as possible into scripts:

> This is likely a large sale effort. But we have the tokens, so let's do it.
>
> (9 December 2026)

What was built:

- A standing check, `bin/fm-backlog-due-check.sh`, that the watcher runs with its other checks. When a queued item's date has passed and nobody has started it, it wakes Firstmate once for that item and date.
  It covers every dated item, not only the weekly review, and leaves out the captain's own calls, which his waiting list already shows when their date comes, and his parked pile.
- A home can name a command to start when a given item falls due. This home starts the weekly review's mechanical half: the registry check, the tool-call counts, his messages since the last reviewed week cut into chunks to read, and the counts that need no reading.
  Reading those results and proposing changes stays with the reviewing agents.

The choices made:

- A standing check, not a timer: this home once replaced a one-shot timer with a standing check for the same kind of miss.
- The date is the backlog's own `hold-until` field, never words in a title, and an item still waiting on unfinished work wakes Firstmate only once that work is done.
- After a lapse, the collection runs from the last reviewed week to today, so one run catches up every missed week.

The evidence: replaying the backlog as it stood on 30 November with 1 December as the day, the check named the lapsed review and eight other items already past their date, started the collection, and stayed silent on the second run.
The check's suite covers which rows count, waking once per date and again after a new date, the started command, a backlog it cannot read, and arming.

## 132. A push that does not go through reaches the morning report (10 December 2026)

![Before, a stopped push left only push=failed in the record; now the record keeps the guard's or git's own words, the morning report gets a line under "Pushes after review" at once, and the 05:30 checks raise any line still ahead of GitHub every morning](media/push-stop-morning-report.svg)

The ask, answering the idea of turning standing rules into tools:

> This reminds me of potatoes treat that we should try to turn as many run books. into scripts as possible.
>
> — 9 December 2026

And the go for the first wave, which includes this piece:

> Yep ok go
>
> — 10 December 2026

On 2, 3 and 4 December the T3 Code reviews were landed and the reviewed line moved, but the push to GitHub never ran: the push was a sentence in the nightly routine.
The landing script added on 5 December already pushes as part of the landing.
What was left was the push that does not go through: on 9 December two landings' pushes were stopped and retried by hand, and on 10 December at 02:41 the T3 Code push was stopped by the privacy guard, and the record said only `push=failed`.

What was built, in `bin/fm-reviewed-line.sh`:

- Each push's outcome is one word: pushed, stopped (the copy's pre-push hook, the privacy guard, refused before anything was sent), rejected (GitHub refused it), or failed (anything else). Git's machine-readable push output tells these apart.
- The record keeps the guard's or git's own words for why, and `status` shows them on a line that is not published.
- The morning report gets a line at once, and a second line if a later push publishes it the same day.
- A new `report` step in the 05:30 nightly checks raises every line still not published, so a line moved without its push is named the next morning.
- A fork's upstream branch is fetched before every push, so the guard passes over upstream's own commits after an upstream merge instead of stopping on their authors' addresses, the known stop from 5 and 9 December.

The choices made:

- The upstream branch is a new required setting (`upstream=<remote>/<branch>` or `none`), named for each project rather than guessed from the copy's remotes.
- The nightly check writes only when something is wrong, like the other nightly checks.

The evidence: the reviewed-line suite stops a push with a stand-in guard and finds the reason in the record, in `status` and once in the morning report; stops a push on upstream authors until the upstream branch is fetched; and raises a line moved by hand.
A replay of the 4 December state of the T3 Code line, in a throwaway copy, names the line as moved and never pushed, puts it in the morning report, and publishes it with `push`.

## 133. Every account order is a field the picker reads (10 December 2026)

![Who picks the account, before and after: a worker's start was already the picker's; a headless trial, a worker stopped by a limit, and a shareable page were each the reader's own pick from the Accounts text, and now each asks the picker](media/account-orders-as-fields.svg)

His words, answering the idea that account entries should be fields a tool reads rather than free text to remember:

> Yeah, this is likely a good idea. This reminds me of potatoes treat [poteto's tweet] that we should try to turn as many run books. into scripts as possible.
>
> (9 December 2026)

And to the plan that followed, with its five-rung ladder from "built in" down to "remembered": "Yep ok go" (10 December 2026).

Entries 127 and 128 put the reset carve-outs into the account picker.
Three account orders were still applied by whoever read the Accounts text: where a headless trial runs, where a worker stopped by a usage limit moves, and which account publishes a shareable page.
On 9 December a new session put two headless trials on account three, against his words of 08:07 that the session before had obeyed.

What was built:

- `bin/fm-size.sh headless` prints the launcher of the account a worker would start on now, reset carve-outs first, so a headless trial or evaluator goes where the account order says. It is starting now, so where a worker would wait it takes the highest-ranked account whose week is not out.
- `bin/fm-usage-limit.sh move <task>` with no account named takes it from the same order, never moving back onto the account that stopped. When that account's reset carve-out allows a reset, nothing moves and it says to apply the reset instead; when no other account has room, it names the soonest reset for firstmate to escalate.
- A kind of job only one account can do is a named purpose in the sizing settings, with his words beside it. `bin/fm-spawn.sh --for shareable-page` starts the page publisher there, fit or not, and the spawn's reason quotes him.

The choices made:

- A purpose's start ignores both the fit check and the carve-outs: the order is about which login can share the page, which no amount of room elsewhere changes.
- A stopped worker's move is sized like a new start of its kind, model and effort, so it lands where a fresh start would. It is never queued, because a stopped worker is not a start to retry later.
- The existing `pipeline_launcher` key names each account's launcher for headless runs too, rather than a second key for the same path.
- Recognising that a job is a shareable page stays the reader's judgment: the account is held by the tool, but the tool cannot tell a page from any other job.

The evidence: a replay of the 9 December morning, his 08:07 words written as a field and every later step asked from a fresh process, puts both scouts and their headless trials on account two, where the old tool had no answer for the trials at all.
The sizing suite covers a purpose's start (fit or not, a carve-out elsewhere, sizing unable to run), a move that never returns to the stopped account and is never queued, and headless picks with a carve-out, with nothing fitting, and for a purpose.
The T3 backend suite covers the move with no account named: no settings file, a carve-out reset to apply instead, and a picked move that rebinds and records.

## 134. Finished work lands overnight (10 December 2026)

![Before, a finished piece in a project that lands without asking waited for the first message of the day; now the overnight session hands it to the main session, which lands it and makes it live at once, and anything with a question still waits](media/overnight-handback-landing.svg)

On the night of 9 December ten finished pieces of work, all in projects where Firstmate lands green work without asking, waited until morning, and by then nine had to be rebased before they could land.
The away rules said local-only work waits for the captain while he is away, which took away an authority the rest of the rules say away mode never changes.
His answer, choosing to land such work overnight:

> Yep ok im convinced
>
> — 10 December 2026

What changed:

- The overnight session still never lands local work itself.
  When such a piece reports ready with no open question or blocker, it hands it to the main session, the way it already hands back a dropped start or a journal note.
- The main session is woken at once and lands it as it does by day: it applies the work's rule changes, lands the reported commit, and runs the project's go-live.
- The away entry's landing line now names this work separately from what waits for the return.

The choices made:

- No change to who may land: the landing script already lets the main session land while away, and a new test pins that it does while the overnight session still may not.
- Work with an open question or blocker, a rule change that needs his word, or a project that asks before landing still waits for his return.

The evidence: the landing suite lands a ready piece in such a project from the main session under an away record and refuses the same landing from the overnight session; the away entry suite names the piece on its new line and a project that asks before landing on the waiting one.

## 135. Going live is one step after every landing, and cleanup waits for it (10 December 2026)

![After a landing: the landing names the step; fm-go-live.sh fast-forwards his copy, runs the declared go-live, and records it live; cleanup passes only then, or with a stated reason](media/go-live-one-step.svg)

His direction on 29 November, answering how projects should go live:

> We should make each projects go live into a command ... Go Live can either be a run book or a command. I don't mind that. 1st mate handles it.

And on 10 December, starting the rules-to-scripts plan's first wave: "Yep ok go".

Before, everything after a landing was a step FirstMate remembered: fast-forward his own copy of the project (about 28 times a day by hand), then build, install, restart or deploy as that project's rules said.
Nothing brought those steps up, so they were missed: while this was being built, the night's T3 Code landing had sat for hours with his copy 247 commits behind and no build.

What was built:

- `bin/fm-go-live.sh run <project>` is the one step after a landing. It fast-forwards his copy and stops, changing nothing, when the copy is off its branch, has his edits where the landing changes files, or has diverged; then it runs the project's declared go-live command, or hands back its runbook with the exact command that records it; then it records which commit is live.
- A project's registry line now also names his copy (`copy=`), declared rather than guessed from a folder name; `bin/fm-project-mode.sh` stays the one reader of the registry.
- Cleanup of landed work refuses while the project is not live at that commit, naming the step to run, unless FirstMate records it not live with a reason (a build batched with the next landing, say).
- `bin/fm-go-live.sh status` lists every project landed but not live, with where his copy stands.
- The local landing prints the go-live step for a project that has one, and runs nothing itself: he declined a landing hook on 29 November, so the tie is cleanup, not the landing.
- Caffeine curve is the first project on a command: its declared `send.sh` runs through the new step.

The choices made:

- His copy is declared per project, not inferred, so a folder that only looks like his copy is never fast-forwarded.
- A runbook project's go-live counts as live only once FirstMate records it live after following the runbook, so a fast-forward alone never reads as live for T3 Code or the life archive.
- The rule text moved into the command: the contract's fast-forward line is gone and its go-live lines are one pointer; his words for both sit in the command's header.

The evidence: a replay of the 10 December T3 landing on a throwaway clone of his copy, where cleanup refused, the step fast-forwarded the copy by 247 commits and handed back the T3 runbook, and cleanup passed once the runbook was recorded followed; a replay of caffeine curve's real `send.sh` through the step, with only the upload stood in, which read the live site back; and the new suite's cases for each way his copy can stop the step.

## 136. The overnight report is checked for three layout slips before it reaches him (10 December 2026)

![The 22 Nov overnight report replayed: each recommended label, the "Approve" title and the unlettered options are named by line, and the turn cannot end until they are fixed](media/call-layout-check.svg)

His correction on 17 November, while the call layout was being set:

> We can remove the recommended wording from it

The weekly rule review asked on 22 November whether the overnight report should be checked for his layout before it reaches him, and he answered on 10 December:

> ur call

FirstMate chose the check.
The 21, 22 and 23 November reports still carried "(recommended)" labels, a title starting "Approve" and an option list without letters, and between 23 November and 8 December he asked on nine more days for a call to be restated.

What was built:

- `bin/fm-call-layout-check.sh` reads a report's "Decisions" section and names, by line, each of three slips: "recommend" wording in place of bold, a call or sub-call title starting "Approve", and an option without a letter.
- It is wired into the home's turn-end check, so the turn that writes or presents today's overnight report cannot end while a slip remains; the refusal names each line to fix.

The choices made:

- Only these three slips are checked; the rest of his layout stays with the writer, and the layout's wording is unchanged, on trial until a clean week.
- Any "recommend" wording in a call counts, as his correction asked, except inside quotes, which hold his own words.
- A list counts as options when it follows "Options:" or a numbered question, or when any of its items is lettered; a list after plain text is information and is left alone.
- Upper-case letters count as letters: the slip is a missing letter, not its case.

The evidence: the 21, 22 and 23 November reports replayed through the check, which names every slip the weekly review counted (five "(recommended)" labels, the "Approve" title and the unlettered list, and the 23 November repeats), plus the other recommend wording in those calls; the 22 November report with its slips fixed by hand passes; and a run through the real turn-end hook in a throwaway home, which holds the turn on the slipped report and lets it end once fixed.

## 137. Calls go back to upstream's layout, and the rules about rules move into the rules skill (10 December 2026)

![Before: FirstMate's preferences carried its own call layout and three rules about rules, with a check on three layout slips; after: upstream's section 9 alone shapes calls, and the rules about rules sit in the rules skill](media/no-call-layout.svg)

After seeing real replies written under a topic-first layout and with no layout line at all, he chose no layout:

> Okay, we're going with no layout for decision presentation. My reasoning is that I don't see a clear improvement in in short of a clear improvement I prefer minimum deviation.

Asked whether every rule about rules should live in the rules skill, he answered:

> yep ok do it

What changed:

- The call layout line in `preferences/firstmate.md` "How calls are made" is gone; the section's other lines stay, and upstream's `AGENTS.md` section 9 alone shapes how a call reaches him.
- `bin/fm-call-layout-check.sh` and its suite, landed earlier the same day (entry 136) to police three slips of that layout in the overnight report, are removed with it, along with their line in `docs/configuration.md`.
- The "Rules about rules" section leaves `preferences/firstmate.md`: what a rule is, proposing one only after a repeat miss, and asking permanent, narrower or one-off when he overrides a rule just cited now live in the home's rules skill, which is loaded at those moments.

The choices made:

- No layout replaces the old one, as his minimum-deviation reasoning asks; the check had nothing left to police.
- The rule definition no longer leans on the removed layout: it names "make it a standing rule" as one option of an ordinary question.
- The rules skill's own text and the home's preference header move through the home's rules intake when this lands, since they live outside the tracked repository.

The evidence: the always-loaded set measured on a copy of the home before and after the move, and the call-layout suite removed with the script it tested.

## 138. A long turn that keeps working is not stuck, and a board's preview does not keep the fleet busy (10 December 2026)

On 3 December monitoring raised ten "possibly stuck" alerts on one T3 Code worker that was working the whole time, and a review board's preview server kept the "install when quiet" watch from ever seeing a quiet fleet.
FirstMate told him so at the time and offered one fix for both; the 10 December backlog sort put it in the first wave, ahead of switching the stuck-work warning on.

What the 3 December records showed:

- The worker's turn started at 07:02Z after its board ended, and the first "possible wedge" alert came at 08:09Z, then one about every four minutes until 09:11Z.
  A T3 thread's transcript does not change during a long tool call, so the watcher asks T3 whether the turn is still running before it raises an alert, and that check was capped at one hour from the turn's start.
  A worker does its whole task in one turn, so once the turn passed an hour, every quiet stretch of four minutes became an alert, however much work it did in between.
- The quiet check named the board worker's own restart script as "work still running": the script had started the preview server and stayed up beside it for 27 hours.
  His private quiet check only left out the board's listener, by name, and nothing left out the preview.

What was built:

- The one-hour cap now runs from the thread's latest progress: the turn's start or end, or the agent's own latest step in the running turn (a thought, a tool call, a message), which T3 records with a time.
  A prompt queued into the thread does not count as progress, so a doorbell cannot hide a turn that really has hung.
- `bin/fm-fleet-idle.sh` leaves out a board's listener and its preview server when the worker holds a board.
  The listener is the process group its recorded runner leads; a preview server is a process listening on a port, a launcher whose children all serve, and anything under them.

The choices made:

- A turn with no agent activity at all for an hour still raises the alert: a single command hung that long is what the alert is for.
- The preview rule applies only to a worker holding a board, so a board holder's test run still counts, and so does a server left up by a worker with no board.
- With no way to read listening ports (no `lsof` or `ss`), a server counts as work, as before.

The evidence: on the code before the change, the new cases reproduce both faults (a running turn past the hour with fresh tool activity raised an alert; the board's launcher script was named as running work), and both pass after it, beside the existing T3 watcher and fleet-idle cases.

## 139. An inbox note can be answered more than once (10 December 2026)

Another agent system on the same Mac sent FirstMate a handover request through the inbox, and FirstMate answered that one release was waiting on him.
When he approved, FirstMate's second answer to the same note was refused, because the inbox took one reply per note, so the other side kept the old answer until it sent a new note.
His words, on FirstMate's note that allowing a follow-up reply was a small fix worth making:

> Yeah, I think we should probably do this just so we can have a s smooth communication channel between infinitarian T three's first mate.
>
> — 10 December 2026

What was built:

- `bin/fm-inbox.sh reply` records any number of replies against a note, pending or already acknowledged, each with its own place in the one reply sequence.
- `receipts` lists every reply a note carries, in order, and the reply cursor delivers each one once, so the sender reads a first answer and then each follow-up.
- `reply --request-id` makes a retry safe: the same request id on the same note returns the original reply instead of recording a second one.

The choices made:

- The rule upstream had protected a retry from recording twice; the request id, the same idea upstream's notes already use, keeps that protection, and a reply without one records a new reply each time, as a note without one does.
- A request id is scoped to its note, so two notes can use the same one without clashing.
- Replies recorded before the change are read as they are, and the receipts format is marked as a new version because each note now carries a list of replies instead of one.

The evidence: the inbox suite now records three follow-ups across two notes, one on an acknowledged note, reads them in order past a cursor and one step at a time, and replays a retried reply without recording it twice.

## 140. Workers reach his signed-in Chrome through one safe door (11 December 2026)

![One session in his signed-in Chrome: token check, one connect, the worker's pages, and every way out closing those pages](media/signed-in-chrome-session.svg)

A trial on 11 December connected a worker to his own signed-in Chrome through the Playwright Extension in about 0.2 seconds, with no Allow dialog, no new window and no screen takeover, and it stopped correctly at a sign-in page.
It also found four problems: the worker's tabs stayed open after it finished, every failed connection left an "Invalid token" tab (a malformed token left about nine), Chrome's history kept the token, and the token showed for a moment in the process list.
FirstMate asked whether to adopt it as the standard route for one-off signed-in pages behind a small wrapper, and rewrite the browser rules in one go.
His answer:

> ok
>
> — 11 December 2026

What was built:

- `bin/fm-signed-in-browser.sh` is the one way a worker drives his Chrome: `start <task>`, then `call <task> <tool> '<json>'` for each Playwright step, then `stop <task>`.
  A small holder process keeps the session open between calls, so a session makes one connection however many steps it takes.
- The token file is checked before anything starts (one line, no `=`, no spaces, readable by him alone), and its value goes only into the server's environment; every line the server writes and every result is scrubbed of it.
- A failed connect ends the session at once, and so does a connection lost later, because the server's next step would open a fresh connect page.
- Every page the session opened is closed when it stops, sits idle for ten minutes, or is interrupted; a step that fails leaves the session and its pages in place for the next step or the stop.
- A page whose address, title or content reads as a sign-in, a code or "was this you?" ends the session after closing its pages, so nothing is ever typed into one.
- Every ship and scout brief's browser rule now names the command and keeps chrome-devtools-axi's auto-connect, the route that left Allow dialogs on his screen, away from his Chrome.

The choices made:

- A command line rather than a tool server loaded into the worker's session, because a worker meets a signed-in page mid-task, and a session cannot load a new tool server without restarting.
- `browser_close` and the raw-code tool are refused: the first only detaches in this mode and leaves the tabs open, and raw code would get around the sign-in stop and the page tracking.
- The Codex-only browser trial holds his Chrome until 17 December. Rather than add a dated line that every worker would have to remember, the wrapper refuses to start before the date in a private config file, so the trial's end moves in one place.
- The package itself still puts the token in its connect page's address, so Chrome's history and its brief launch command still carry it; the wrapper cannot change that, and an upstream request is the way to remove it.

The evidence is the new suite, run against a stand-in server with no Chrome involved: a malformed, exposed or missing token never starts the server; a failed connect makes exactly one call; stop, idle and each of SIGTERM, SIGINT and SIGHUP leave no page open; a lost connection makes no further call; sign-in, code and "was this you?" pages end the session before any typing reaches it; and the token appears on no command line, in no log and in no output.
The real pinned package started under the wrapper's exact flags and listed its tools without connecting; the first live run in his Chrome waits until the trial ends.

## 141. A worker runs in the project it is about (11 December 2026)

![Worker threads count to the kind of work of the T3 project they sit in, and FirstMate's turns that name a worker count with that worker](media/usage-subject-placement.svg)

A screenshot of T3's six-month token view split Work 61.7% against Engine 38.3%, and a review found scouts about other projects run in FirstMate's own worktrees counted fully as Engine.
His direction on the split:

> I would rather solve. The next problem and either find a more concrete split or use proportions.
>
> — 10 December 2026

The plan was to open such a scout's T3 thread in its subject's project while it kept running in a FirstMate worktree.
T3 refuses that: a thread's worktree must be one of its own project's git worktrees, and no tool moves a thread between projects.
So the subject now decides where the worker runs, not only where it is filed.

What was built:

- The backlog item's `repo:` is the one record of what a task is about.
- `bin/fm-spawn.sh` refuses to start a ship or scout in another project when that `repo:` names a project cloned under `projects/`, and names the project to use instead.
- A worker started there sits in that project's T3 project and runs in its folder, so its usage counts to that subject on every runtime, not only on T3.
- FirstMate's own work, and research about nothing registered, stay on `firstmate`.

The choices made:

- The check reads only clones under `projects/`, so a subject with no clone, or a relaunch, a secondmate, or a home with no backlog item, starts as before.
- Every queued and in-flight item was checked against the rule before landing; none would be refused.
- Supervision needed no change: the wake drain already claims each wake turn with the worker thread it is about, and T3 now counts such a turn with that worker's kind of work.

The evidence, from T3's own usage export for 11 December joined with its thread and claim records:

- Workers in life-archive, melbourne-radar, home-server and the other subject projects counted as Work, and those in firstmate and t3code-fork as Engine.
- FirstMate's turns that named a worker counted with that worker (a baby-project or home-server turn as Work, a t3code-fork turn as Engine), and its turns that named none stayed shared as Mixed work.
- The backlog suite starts a scout about another project in the wrong project and sees it refused with nothing started, then starts it in its subject's project and sees it run.

## 142. The signed-in Chrome stops only at a page that asks for a credential (12 December 2026)

Overnight the wrapper ended a worker's session twice at Higgsfield's OAuth approval page while he was already signed in, so the Higgsfield command-line sign-in could not be approved.
He asked where the check came from:

> What even is this check and where does this check come from? I certainly didn't authorise this check. So for sure we want to loosen it. Um, But let's understand the origin and maybe even delete it. I want to see how much this is getting in the way in terms of other things.
>
> — 12 December 2026

Where it came from: the wrapper of 11 December took it from the Chrome trial's report, and his "ok" to FirstMate's recommendation covered "stop on sign-in pages" as one item inside a parenthesis.
It matched three ways: the address (hosts such as `auth.` or `accounts.`, any path segment such as `oauth`, `authorize`, `session` or `verify`), the title, and the page's text.
It rests on two standing rules: never type, read or display a password, and a sign-in code or "was this you?" is always his.
The address and title matching is what caught the approval page, because an approval page of a signed-in site has an `oauth` path and a "sign in" title but asks for nothing.

What changed:

- The session now ends only when the page's own content shows a password, passcode, one-time or verification code box, or a "was this you?" / "verify it's you" prompt.
- The address and title are no longer read, so an OAuth consent, authorize or redirect page with no such box passes and a worker can click approve.
- Everything else in the wrapper is as it was: the token checks, one connect, page tracking, the refused raw-code tool, and closing its pages on every way out.

The choices made:

- Not deleted: the credential-box part stays because it is what backs his rule never to type a password; deleting it entirely is his call.
- A code box counts only when its label says what kind of code (verification, security, one-time, authenticator and the like), so a "Zip code" or "Promo code" box does not stop a session.
- A plain "Sign in" page with no box now passes, and a worker's own rule against typing credentials is what holds there; the session still ends the moment a password or code box shows.

The evidence is the wrapper's own suite: pages with a password box, a passcode box, a verification code box, a one-time password box, "was this you?" and "verify it's you" still end the session with no typing getting through; consent pages at `/oauth/authorize` and `/authorize` (one titled "Sign in to continue"), a `/login/device` page, an `accounts.` host, a "Zip code" box and a settings page that merely mentions passwords all pass, and a click on the consent page goes through.

## 143. The signed-in Chrome no longer stops at a sign-in page (12 December 2026)

Later on 12 December he asked whether the check that ends a session at a sign-in page was a rule he had set:

> Okay, yeah, we're completely removing that. Is this a rule that you've instituted? I mean, I don't remember setting it intentionally as a rule.
>
> - 12 December 2026

It was not his rule.
The check was FirstMate's own addition when the wrapper was built on 11 December, and it ran against his standing rule that workers drive his signed-in browsers on his behalf, sign-ins included, with only a code sent to him, "was this you?" and the password vault's one-time paste reserved for him.

What changed:

- The wrapper no longer looks at a page's content at all: a password box, a code box or a "was this you?" prompt does not end the session, and the "stopped at a page" message is gone.
- Everything else is as it was: the token checks, one connect, page tracking, closing every page on stop, idle, interrupt or a lost connection, and the refusals of `browser_close` and `browser_run_code_unsafe`.

The choices made:

- The raw-code tool stays refused, now for its one remaining reason: raw code would bypass the page tracking that closes every page.
- The stand-in server in the tests lost its page snapshot files, which only the removed check read.
- His separate rule that agents never type his passwords is untouched; it is a rule, not something the wrapper enforces.

The evidence is the wrapper's own suite: pages with a password box, a verification code box, "was this you?", an OAuth approval page and an `accounts.` host all leave the session running, typing still goes through, and stop then closes both open pages; `browser_run_code_unsafe` is refused without reaching the server.
