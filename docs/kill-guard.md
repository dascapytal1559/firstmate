# Worker kill guard

This document is the authoritative human-readable contract for the worker kill guard.
[`bin/fm-kill-command-policy.mjs`](../bin/fm-kill-command-policy.mjs) is the single owner of the refuse/allow decision.
[`bin/fm-kill-pretool-check.sh`](../bin/fm-kill-pretool-check.sh) carries a harness payload to it and owns the refusal message.
[`bin/fm-kill-guard/`](../bin/fm-kill-guard) holds the `pkill` and `killall` stand-ins, and [`bin/fm-kill-guard-lib.sh`](../bin/fm-kill-guard-lib.sh) writes the launch wiring that puts them first on a worker's PATH.
[`bin/fm-spawn.sh`](../bin/fm-spawn.sh) installs both layers for every ship and scout.

## Purpose and boundary

A worker on the captain's Mac shares it with the captain, T3 Code, Chrome, other workers and local services.
A command that stops processes chosen by name, pattern or broadcast can reach all of them.
That happened: macOS `pkill` takes options only before the pattern, so `pkill -f <name> -P 1` read `-P` and `1` as extra patterns, and `1` matched nearly every process on the Mac.
A written rule against it had already failed twice, so the guard refuses the whole class before it runs.

The rule it enforces: a worker stops only processes it started, by the exact process number it recorded when it started them.
The guard covers ship and scout workers in every project.
It does not cover the main firstmate session, secondmates, or the no-mistakes pipeline's own agents.

## What is refused

Each refusal says what was refused, why, and what to do instead.
The policy reads every place a command runs: the top level, subshells, brace groups, function bodies, command substitutions (including those in an unquoted here-document body, which run before the command does), `bash -c` / `sh -c` / `zsh -c` payloads (past any shell options, such as `bash -euo pipefail -c`), a here-document or here-string a shell reads as its program, `eval` and `trap` actions, a command given to `ssh`, `flock`, `script` or `watch`, and commands behind `env`, `exec`, `command`, `builtin`, `sudo`, `nohup`, `timeout`, `nice`, `caffeinate`, `time`, `stdbuf`, `setsid`, `coproc`, `arch`, `ionice`, `taskpolicy`, `xargs`, `parallel` and `find -exec`.
A wrapper's options are skipped with their values, long options included, such as `nice --adjustment 5` or `flock --timeout 5`.

- **By name.** `pkill` and `killall` in any form, by full path included.
- **From a pipe or search.** `kill` run by `xargs`, `parallel` or `find -exec`, whose targets come from their input.
- **From a command substitution.** `kill $(pgrep ...)`, backticks, arithmetic such as `$((pid + 1))`, or a pid file read through a pipe or a glob (`$(cat p | tr -cd 0-9)`, `$(cat /tmp/*.pid)`).
- **Broadcast and groups.** A target of `0`, `1`, or any negative number, and a lone `kill -N`.
- **Found by a search.** A target held in a variable or read by `$(cat <file>)` when the same command also runs `pgrep`, `pidof`, `fuser`, or `ps` or `lsof` without `-p` as an option of its own, which is how a pid found by name reaches a variable or a file (`pid=$(pgrep x); kill "$pid"`, a `for` loop over `$(pgrep x)`, `pgrep x | while read p`, `pgrep -f vite > v.pid; kill $(cat v.pid)`).
- **Unreadable.** A target that is neither a number, a job spec, nor one plain variable: another expansion such as `${pid:-0}`, a positional parameter such as the `$1` of `bash -c 'kill "$1"' _ 1234`, or a word such as the `{}` that `xargs` fills in; and a command name whose last part is an expansion, such as `$K -1` or `$(which kill) -1`, which may be kill, pkill or killall.
- **A shell program it cannot see.** A shell that reads its program from a pipe, a file or the terminal (`echo 'kill -1' | sh`, `bash < script.sh`) in a command that mentions kill.

## What is allowed

- `kill [-SIGNAL | -s SIGNAL | -n NUMBER] <pid>...` with literal process numbers of 2 or more, and `kill -- <pid>`.
- Job specs of the worker's own shell, such as `kill %1`.
- One plain variable per target: `$pid`, `"${pid}"`, `$!`, `$$`, or an array such as `"${pids[@]}"`.
- `$(jobs -p)`, the shell's own background jobs, and `$(cat <file>)`, a pid file the worker wrote, named by one word of literal text and plain variables with no glob (`kill "$(cat "$PIDFILE")"`, `kill $(cat $DIR/server.pid)`), in a command that does not also search for processes.
- A probe written exactly `kill -0`, `kill -s 0` or `kill -n 0` and followed only by targets: literal pids, process groups or job specs, and plain variables, with a variable first only when it is the one target, since it may expand to options. Signal 0 is never delivered and only asks whether the process exists. Any other spelling, such as `kill -TERM -s 0 -1`, `kill -0 -s 9 -1` or `kill -0 -- -1`, is judged as an ordinary kill, because bash and zsh read a later signal option differently.
- `kill -l` alone or with one signal name or number, and `ps -p "$pid"` to check a recorded pid.
- Any command that only mentions these names, such as `grep pkill notes.txt` or `man pkill`.
- A command the shell tokenizer cannot read in which kill, pkill and killall never appear as a whole word, once the body of each quoted here-document whose opening line names no shell is dropped and quoting is removed: `kill` only as data, such as a file name `fm-kill-guard.sh`, `process.kill(` in a script given to `python3` as a here-document, or the prose in one.

## Where the edges sit, and why

- **Process groups are refused.** `kill -- -<pgid>` stops every process in a group, and a mistaken group (the worker's own, the agent's, or `-1`) is the incident again; stop each recorded pid instead.
- **`kill 1` is refused.** Process 1 is launchd and is never a worker's own process.
- **A lone `kill -N` is refused.** Shells read `-N` as a signal, but `-1` is also the every-process target, so the shape is too close to the incident to allow.
- **`$(jobs -p)` and `$(cat <file>)` are allowed.** Both name only processes the worker started and recorded; every other substitution is refused because the policy cannot tell what it selects.
A glob in the pid file's name is refused because it can select pid files the worker never wrote; a variable in it is trusted for the reason below.
- **A plain signal-0 probe is allowed with any target.** It delivers nothing, so `kill -0 -1` or a probe of a pid `pgrep` found stops no process. A substitution is still refused as a probe's target, since its output may put a signal option back in place, as `kill -0 $(echo -s 9 -1)` would.
- **A variable or a pid file is trusted unless the same command searches for processes.** A tool call cannot see a variable set or a file written by an earlier call, so either is taken to hold a recorded pid.
- **`ps -eopid,comm` is a search.** Only `-p` as an option of its own selects a pid; the `p` there is part of the `-o` column list.
- **`ssh` payloads are read.** The captain's other machines are shared too.
Options and a `--` placed after the host are skipped, as OpenSSH does, so `ssh nas -- kill -1` is read as `kill -1`.

## The two layers

**The command check** reads the command text before it runs.
`bin/fm-spawn.sh` registers `bin/fm-kill-pretool-check.sh` as a Claude `PreToolUse` hook on the `Bash` and `Monitor` tools in the firstmate-written, git-excluded `.claude/settings.local.json` of each ship and scout worktree, beside the busy-state hooks.
That file is launch wiring firstmate writes into every task worktree in every project, never a project's own tracked settings.
A command that does not mention `kill` once quotes and backslashes are removed passes without starting Node; the check decodes the payload with `jq` before that test, so a JSON escape cannot hide the word.
A command that does mention it is refused when the payload, Node or the policy cannot read it, or when the shell tokenizer cannot read it and kill, pkill or killall still appears in it as a whole word, because this check stands between an agent mistake and every process on the Mac.

**The stand-in programs** catch what the command check cannot see: a script, a Makefile, a tool that runs `pkill` itself, and every runtime without hooks.
Every ship and scout launches with `bin/fm-kill-guard/` first on its PATH, so `pkill` and `killall` resolve to stand-ins that print the same refusal and exit 2 without running the real program.
A macOS login shell runs `path_helper` from `/etc/zprofile`, which moves `/usr/bin` ahead of every inherited folder, so the launch also sets `ZDOTDIR` to a per-launch zsh startup folder under the task's temp root.
Each file there reads the user's own file of the same name, from their own `ZDOTDIR` or home folder, and then puts the stand-ins first again.
Both values ride the launch's environment channel: the T3 thread environment, or the pane exports and the launch command itself on a terminal backend.
The launch command sets them after every value the launch-environment allowlist or an Orca launch-environment source supplies, so an allowlisted `PATH` or `ZDOTDIR` cannot displace them.

## Which worker runtimes carry which layer

| Runtime | Command check | Stand-ins |
| --- | --- | --- |
| Claude, T3 or terminal pane | Yes | Yes |
| Codex, T3 or terminal pane | No: worker launches run with hooks off | Yes, including its `zsh -l` command shell |
| Grok, Antigravity and other harnesses on T3 | No: T3 installs no per-harness hook for them | Yes, through the same thread environment |
| Other harnesses on a terminal backend | No | Yes, through the pane exports |

## Limits

- A script that calls `/usr/bin/pkill` or `/usr/bin/killall` by full path bypasses the stand-ins; the command check still refuses that path when it is typed into a Claude command.
- `kill` is a shell builtin, so a script's own `kill 0` or `kill -- -<pgid>` is outside both layers; only a Claude command that contains it is refused.
- A `bash -l` login shell runs `path_helper` from `/etc/profile` and has no startup file the environment can point at, so the stand-ins come after `/usr/bin` there; zsh login shells, which Codex uses, are covered.
- The shell tokenizer cannot read a `case ... esac` statement or a here-document inside a parenthesized group, so such a command that holds kill, pkill or killall as a whole word is refused as unreadable; run the case or the group outside the command that kills.
- Port and name killers other than `pkill` and `killall`, such as `npx kill-port` and `npx fkill-cli`, are outside both layers.
- `sudo pkill` runs with sudo's own reset PATH, so the stand-ins do not catch it there; the command check still refuses it when it is typed into a Claude command.
- macOS paths are case-insensitive, so a case variant such as `/usr/bin/PKILL` reaches the real program past both layers.
- Widening the guard to these is separate follow-up work.
- The guard reads command text; it is a guard against agent mistakes, not a sandbox against a deliberate bypass.

## Verification

- [`tests/fm-kill-pretool-check.test.sh`](../tests/fm-kill-pretool-check.test.sh) proves the decision for every shape above through the check's command-input mode, never by running one, and proves the stand-ins refuse and the zsh startup folder keeps them first in login and interactive shells.
- [`tests/fm-backend-t3code.test.sh`](../tests/fm-backend-t3code.test.sh) and [`tests/fm-busy-adapter-wiring.test.sh`](../tests/fm-busy-adapter-wiring.test.sh) prove a ship's launch carries both layers on T3 and on a terminal pane.
- [Runtime backends verification](verification/runtime-backends.md#worker-kill-guard) records the live T3 proof for Claude and Codex workers.
