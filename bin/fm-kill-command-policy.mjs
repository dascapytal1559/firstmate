#!/usr/bin/env node
// Semantic policy for the worker kill guard (bin/fm-kill-pretool-check.sh):
// does a shell command stop processes chosen by name, pattern or broadcast
// rather than by an exact process number?
//
// docs/kill-guard.md owns the contract and the reasons for each edge. This
// module is the single owner of the refuse/allow decision. The shell tokenizer
// and command-position analysis are imported from
// bin/fm-arm-command-policy.mjs, the sole owner of firstmate's shell
// classification. This module never evaluates, expands, sources, or runs any
// byte of the command.
//
// Refused, wherever the command runs it (top level, a subshell, a brace group,
// a command substitution, including one in an unquoted here-document body, a
// `bash -c` / `sh -c` / `zsh -c` payload, a shell's
// here-document or here-string, an eval or trap action, a command given to
// ssh, flock, script or watch, or behind env, exec, command, builtin, sudo,
// nohup, timeout, nice, caffeinate, time, stdbuf, setsid, coproc, arch,
// ionice, taskpolicy, xargs, or find -exec):
//   by-name       pkill or killall in any form, path-qualified included
//   piped         kill run by xargs, parallel or find -exec: its targets come
//                 from a pipe or a search
//   substitution  a kill target that is a command substitution, other than
//                 $(jobs -p...) (the shell's own children) and $(cat <file>)
//                 (a pid file the worker wrote: one word of literal text and
//                 plain variables, such as $DIR/name.pid, with no glob)
//   broadcast     a kill target of 0, 1, or any negative number (-1 is every
//                 process, 0 and -N whole process groups, 1 launchd), and a
//                 lone `kill -N`, whose -N reads either as a signal or as -1
//   found         a kill target held in a variable or read by $(cat <file>)
//                 while the same command runs a process finder (pgrep, pidof,
//                 lsof or ps without -p, fuser), which is how a pid found by
//                 name reaches a variable or a file
//   unreadable    a kill target that is neither a number, a job spec, nor one
//                 plain variable ($pid, "${pid}", $!, $$, ${pids[@]}): another
//                 expansion, or a word such as the `{}` xargs fills in; and a
//                 command name whose last part is an expansion ($K, $(which
//                 kill)), in a command that mentions kill
//   stdin         a shell that reads its program from a pipe, a file or the
//                 terminal, which this check cannot see, in a command that
//                 mentions kill
// Allowed: kill [-SIGNAL | -s SIGNAL | -n NUMBER] <pid>... with literal pids
// of 2 or more, job specs (%1), plain variables, $(jobs -p) and
// $(cat <file>); a probe written kill -0, kill -s 0 or kill -n 0 followed only
// by literal pids, process groups, job specs or plain variables, even ones a
// process finder filled, since signal 0 only asks whether a process exists;
// kill -l alone or with one signal name or number; kill with no target (a
// usage error). A command the
// tokenizer cannot read is allowed only when no word of it, quotes and
// backslashes removed, is kill, pkill or killall (the word kill only as data:
// a file name, process.kill(, a here-document line).
//
// Usage: node fm-kill-command-policy.mjs --command '<cmd>'
// Prints `allow`, or `deny<TAB><code><TAB><what>` for the first refusal, where
// <what> names the refused shape in a few words, or `unparsed<TAB><reason>`
// when the tokenizer cannot read the command (the transport decides).

import { Lexer, splitProgram, commandPosition } from "./fm-arm-command-policy.mjs";
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

const NAME_KILLERS = new Set(["pkill", "killall"]);
const SHELLS = new Set(["bash", "sh", "zsh", "dash", "ksh"]);
const KEYWORDS = new Set(["if", "then", "else", "elif", "while", "until", "do", "!"]);
// Runners that run their first operand as a command. Each lists the short
// option letters and the whole options that take a separate argument, so
// `nice -n 5 kill` and `nice --adjustment 5 kill` find kill.
const RUNNERS = {
  nice: new Set(["n", "--adjustment"]),
  caffeinate: new Set(["t", "w"]),
  time: new Set(["f", "o", "--format", "--output"]),
  stdbuf: new Set(["i", "o", "e", "--input", "--output", "--error"]),
  setsid: new Set([]),
  doas: new Set(["u", "C"]),
  builtin: new Set([]),
  coproc: new Set([]),
  arch: new Set(["e", "d", "-arch"]),
  ionice: new Set(["c", "n", "p", "P", "u", "--class", "--classdata", "--pid", "--pgid", "--uid"]),
  taskpolicy: new Set(["c", "d", "g", "t", "l", "p"]),
};
// Runners that run a command after one operand of their own (flock's lock
// file, script's typescript file), or run the string given to their -c.
const OPERAND_RUNNERS = {
  flock: new Set(["w", "E", "--timeout", "--wait", "--conflict-exit-code"]),
  script: new Set(["F", "t", "T", "I", "O", "B", "E", "m", "--log-in", "--log-out", "--log-io", "--log-timing", "--logging-format", "--output-limit", "--echo"]),
};
const WATCH_ARGUMENT_OPTIONS = new Set(["n", "q", "--interval", "--equexit"]);
// Shell options that take a separate argument: every o or O in a cluster
// (-euo pipefail, +O extglob) and these long ones.
const SHELL_ARGUMENT_OPTIONS = new Set(["--rcfile", "--init-file"]);
// Runners whose command receives operands from a pipe or a search.
const FEEDERS = {
  xargs: new Set(["E", "I", "J", "L", "n", "P", "R", "S", "s", "a", "d", "e", "i", "l",
    "--max-args", "--max-procs", "--max-chars", "--arg-file", "--delimiter", "--process-slot-var"]),
  parallel: new Set(["j", "S", "a", "--jobs", "--sshlogin", "--arg-file", "--delimiter", "--colsep", "--timeout",
    "--retries", "--joblog", "--results", "--tagstring", "--load", "--memfree", "--delay", "--workdir"]),
};
const FIND_EXEC = new Set(["-exec", "-execdir", "-ok", "-okdir"]);
// ssh options that take a separate argument; its first operand is the host
// and the rest is the command the remote shell runs.
const SSH_ARGUMENT_OPTIONS = new Set(["B", "b", "c", "D", "E", "e", "F", "I", "i", "J", "L", "l", "m", "O", "o", "p", "Q", "R", "S", "W", "w"]);
const PLAIN_VARIABLE = /^\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\}|!|\$)$/;
const NUMBER = /^[0-9]+$/;
const NEGATIVE = /^-[0-9]+$/;
// A pid file's name: literal text and plain variables ($DIR, ${DIR}, $$), with
// no other expansion and no glob, which could select pid files the worker
// never wrote.
const PID_FILE = /^(?:[^$*?[\]`\\]|\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\}|\$))+$/;
// kill, pkill or killall as a whole shell word: a command name, a path's last
// part, a brace-expansion item, or a word after an operator or next to an
// expansion, never part of a longer word or a file extension.
const KILL_WORD = /(?:^|[^A-Za-z0-9_.])(?:kill|pkill|killall)(?=$|[\s;&|(){}`<>$",])/;
// A parameter expansion's name or opening, which may expand to nothing beside
// a word; the text inside braces stays, since a default such as ${X:-kill}
// is what runs.
const PARAMETER = /\$(?:\{|[A-Za-z_][A-Za-z0-9_]*|[0-9@*#?$!-])/g;

const DESCRIPTIONS = {
  "by-name": (name) => `${name} picks processes by name or pattern`,
  piped: (runner) => `kill run by ${runner} takes its targets from a pipe or a search`,
  substitution: () => "kill takes its targets from a command substitution",
  broadcast: (target) => `kill ${target} signals a whole process group, every process, or launchd, not one process`,
  found: (finder) => `this command searches for processes (${finder}) and kills a pid held in a variable or a file`,
  unreadable: (target) => `kill's target ${target} is not a pid, a job, or one variable holding a recorded pid`,
  command: (name) => `the command name ${name || "(a substitution)"} is an expansion this check cannot read, so it may be kill, pkill or killall`,
  stdin: (shell) => `${shell} reads its commands from a pipe, a file or the terminal, which this check cannot read`,
};

function basename(value) {
  const parts = String(value).split("/");
  return parts[parts.length - 1];
}

function stripKeywords(tokens) {
  let index = 0;
  while (index < tokens.length && tokens[index].type === "word" && KEYWORDS.has(tokens[index].value)) index += 1;
  return tokens.slice(index);
}

// Whether an option word consumes the next word: a listed whole option, or a
// single short letter listed in <takesArgument>.
function takesNext(value, takesArgument) {
  return takesArgument.has(value) || (value.length === 2 && value[0] === "-" && takesArgument.has(value[1]));
}

// Index of the first operand after a runner's options, skipping the argument
// of each option in <takesArgument>, or -1 when there is none.
function afterOptions(words, start, takesArgument) {
  let index = start;
  while (index < words.length) {
    const value = words[index].value;
    if (value === "--") return index + 1 < words.length ? index + 1 : -1;
    if (!value.startsWith("-") || value === "-") return index;
    index += takesNext(value, takesArgument) ? 2 : 1;
  }
  return -1;
}

// `command -v NAME` and `command -V NAME` look NAME up and run nothing.
function queriesCommand(words, from, to) {
  let afterCommand = false;
  let query = false;
  for (const word of words.slice(from, to)) {
    if (basename(word.value) === "command") {
      afterCommand = true;
      query = false;
      continue;
    }
    if (afterCommand && /^-[^-]*[vV]/.test(word.value)) query = true;
    else if (!word.value.startsWith("-")) afterCommand = false;
  }
  return query;
}

// How a shell gets its program: the word after -c ({ payload }), or standard
// input ({ stdin: true }) when -s is given or no script operand follows its
// options; otherwise it runs a script file ({}).
function shellProgram(args) {
  let command = false;
  let stdin = false;
  let at = 0;
  for (; at < args.length; at += 1) {
    const value = args[at].value;
    if (value === "--" || value === "-") {
      at += 1;
      break;
    }
    if (SHELL_ARGUMENT_OPTIONS.has(value)) {
      at += 1;
      continue;
    }
    if (value.startsWith("--")) continue;
    if (!/^[-+]./.test(value)) break;
    const letters = value.slice(1);
    if (value[0] === "-" && letters.includes("c")) command = true;
    if (value[0] === "-" && letters.includes("s")) stdin = true;
    at += [...letters].filter((letter) => letter === "o" || letter === "O").length;
  }
  if (command) return at < args.length ? { payload: args[at].value } : {};
  return stdin || at >= args.length ? { stdin: true } : {};
}

// The program a node's standard input carries when the command text holds it
// (the last input redirection is a here-document or a literal here-string), or
// null when it comes from a pipe, a file or the terminal.
function stdinProgram(tokens) {
  let program = null;
  tokens.forEach((token, at) => {
    if (token.type !== "redir" || token.fd !== 0) return;
    if (typeof token.heredoc === "string") program = token.heredoc;
    else if (token.value === "<<<") {
      const word = tokens[at + 1];
      program = word?.type === "word" && word.literal && word.subs.length === 0 ? word.value : null;
    } else program = null;
  });
  return program;
}

// The command a node finally runs: its name, its argument words, the feeders
// (xargs, parallel, find -exec) on the way, and any code payloads to analyze.
function resolveRun(tokens) {
  // The shared tokenizer reads any `{` as a brace group, but a shell opens a
  // group only at `{` followed by a blank: `{}` (xargs -I {}, find -exec) is
  // an ordinary word, and must count as one for option arguments to line up.
  const normalized = tokens.map((token) => (token.type === "group" && token.kind === "brace" && !/^\s/.test(token.content)
    ? { type: "word", value: `{${token.content}}`, literal: true, subs: [], quoted: false, unquotedExpansion: true }
    : token));
  const position = commandPosition(stripKeywords(normalized));
  const payloads = [...position.wrapperPayloads];
  const feeders = [];
  let words = position.words;
  let index = position.index;
  if (queriesCommand(words, position.prefixAssignments, index)) return { name: "", args: [], feeders, payloads };
  for (let hops = 0; hops < 16 && index >= 0 && index < words.length; hops += 1) {
    const name = basename(words[index].value);
    if (Object.hasOwn(RUNNERS, name)) {
      index = afterOptions(words, index + 1, RUNNERS[name]);
      continue;
    }
    if (Object.hasOwn(OPERAND_RUNNERS, name)) {
      const isCommandOption = (word) => Boolean(word) && (/^-[A-Za-z]*c$/.test(word.value) || word.value === "--command");
      let at = index + 1;
      while (at < words.length && words[at].value.startsWith("-") && words[at].value !== "-" && !isCommandOption(words[at])) {
        if (words[at].value === "--") {
          at += 1;
          break;
        }
        at += takesNext(words[at].value, OPERAND_RUNNERS[name]) ? 2 : 1;
      }
      const option = isCommandOption(words[at]) ? at : isCommandOption(words[at + 1]) ? at + 1 : -1;
      if (option !== -1) {
        if (words[option + 1]) payloads.push(words[option + 1].value);
        index = -1;
        break;
      }
      index = at + 1;
      continue;
    }
    if (name === "watch") {
      // watch hands its operands, joined, to sh -c.
      const at = afterOptions(words, index + 1, WATCH_ARGUMENT_OPTIONS);
      if (at !== -1) payloads.push(words.slice(at).map((word) => word.value).join(" "));
      index = -1;
      break;
    }
    if (Object.hasOwn(FEEDERS, name)) {
      feeders.push(name);
      index = afterOptions(words, index + 1, FEEDERS[name]);
      continue;
    }
    if (["env", "exec", "command", "sudo", "nohup", "timeout", "gtimeout"].includes(name)) {
      // A wrapper behind a runner (xargs sudo kill): let the shared analysis
      // skip it from here.
      const inner = commandPosition(words.slice(index));
      if (inner.index === 0) break;
      if (queriesCommand(inner.words, 0, inner.index)) return { name: "", args: [], feeders, payloads };
      payloads.push(...inner.wrapperPayloads);
      words = inner.words;
      index = inner.index;
      continue;
    }
    if (name === "find") {
      const exec = words.findIndex((word, at) => at > index && FIND_EXEC.has(word.value));
      if (exec === -1 || exec + 1 >= words.length) break;
      feeders.push("find -exec");
      index = exec + 1;
      continue;
    }
    break;
  }
  if (index < 0 || index >= words.length) return { name: "", args: [], feeders, payloads };
  const name = basename(words[index].value);
  const unreadableName = !words[index].literal && (name === "" || /[$`]/.test(name));
  const args = words.slice(index + 1);
  let stdin = false;
  if (SHELLS.has(name)) {
    const program = shellProgram(args);
    if (program.payload !== undefined) payloads.push(program.payload);
    else if (program.stdin) {
      const source = stdinProgram(tokens);
      if (source === null) stdin = true;
      else payloads.push(source);
    }
  }
  if (name === "ssh") {
    // OpenSSH reads options, and a `--`, after the host too.
    const host = afterOptions(args, 0, SSH_ARGUMENT_OPTIONS);
    const remote = host === -1 ? -1 : afterOptions(args, host + 1, SSH_ARGUMENT_OPTIONS);
    if (remote !== -1) payloads.push(args.slice(remote).map((word) => word.value).join(" "));
  }
  if ((name === "eval" || name === "trap") && args.length > 0) {
    // eval runs its words joined; trap runs its first operand as the action.
    const operands = name === "trap" ? args.slice(args[0].value === "--" ? 1 : 0, (args[0].value === "--" ? 1 : 0) + 1) : args;
    payloads.push(operands.map((word) => word.value).join(" "));
  }
  return { name, args, feeders, payloads, stdin, unreadableName };
}

// The option letters of ps and lsof after which the rest of the word is that
// option's argument, so the p in `ps -eopid` names a column, not a pid.
const ARGUMENT_LETTERS = { ps: "CGgOopqstUu", lsof: "ADFKLSTZcdegikmoprsuxz" };

function selectsPid(name, value) {
  if (value === "--pid" || value.startsWith("--pid=")) return true;
  if (!/^-[A-Za-z]/.test(value)) return false;
  for (const letter of value.slice(1)) {
    if (letter === "p") return true;
    if (ARGUMENT_LETTERS[name].includes(letter)) return false;
  }
  return false;
}

function finderIn(run) {
  if (["pgrep", "pidof", "fuser"].includes(run.name)) return run.name;
  if (run.name === "ps" || run.name === "lsof") {
    return run.args.some((word) => selectsPid(run.name, word.value)) ? "" : run.name;
  }
  return "";
}

// A substitution that names only processes the worker recorded: "jobs" for
// the shell's own background jobs, "file" for one pid file it wrote, and ""
// for anything else.
function recordedSubstitution(content) {
  const trimmed = content.trim();
  if (/^jobs\s+-[A-Za-z]*p[A-Za-z]*(?:\s+%?[A-Za-z0-9+-]+)*$/.test(trimmed)) return "jobs";
  const lexed = new Lexer(trimmed).tokenize();
  if (lexed.error) return "";
  const { nodes } = splitProgram(lexed.tokens);
  if (nodes.length !== 1) return "";
  const words = nodes[0];
  const [program, file] = words;
  const pidFile = words.length === 2 && words.every((token) => token.type === "word" && token.subs.length === 0)
    && program.literal && basename(program.value) === "cat"
    && !file.value.startsWith("-") && PID_FILE.test(file.value);
  return pidFile ? "file" : "";
}

// The kill targets. A probe (signal 0 asks only whether a process exists)
// and a signal list are read only in their plainest spellings, where bash and
// zsh agree: -0, -s 0 or -n 0 first and then only targets (a literal pid,
// process group or job spec, or a plain variable, which comes first only when
// it is the one target, since it may expand to options); -l alone or with one
// signal name or number. Any other spelling is read as kill always was: the
// first -SIGNAL, -s or -n sets the signal, `--` ends the options, and every
// later word is a target.
function probeTarget(word) {
  if (word.literal) return NUMBER.test(word.value) || NEGATIVE.test(word.value) || word.value.startsWith("%");
  return word.subs.length === 0 && PLAIN_VARIABLE.test(word.value);
}

function killTargets(args) {
  const literal = (index, value) => args[index]?.literal && args[index].value === value;
  if (literal(0, "-l") && args.length <= 2 && (args.length === 1 || (args[1].literal && /^(?:[0-9]+|[A-Za-z][A-Za-z0-9+]*)$/.test(args[1].value)))) {
    return { list: true, targets: [] };
  }
  const probeStart = literal(0, "-0") ? 1 : (literal(0, "-s") || literal(0, "-n")) && literal(1, "0") ? 2 : 0;
  const probed = args.slice(probeStart);
  if (probeStart > 0 && probed.length > 0 && probed.every(probeTarget) && (probed.length === 1 || probed[0].literal)) {
    return { list: false, probe: true, targets: [] };
  }
  let index = 0;
  let signal = false;
  while (index < args.length) {
    const value = args[index].value;
    if (value === "--") {
      index += 1;
      break;
    }
    if (!signal && (value === "-s" || value === "-n")) {
      index += 2;
      signal = true;
      continue;
    }
    if (!signal && index === 0 && value.startsWith("-") && value.length > 1) {
      // A lone -N is read as a target below, never as a signal.
      if (NEGATIVE.test(value) && args.length === 1) break;
      index += 1;
      signal = true;
      continue;
    }
    break;
  }
  return { list: false, probe: false, targets: args.slice(index) };
}

function judgeKill(run, context) {
  if (run.feeders.length > 0) return ["piped", DESCRIPTIONS.piped(run.feeders[0])];
  const { list, probe, targets } = killTargets(run.args);
  if (list || probe) return null;
  for (const target of targets) {
    const value = target.value;
    if (target.subs.length > 0) {
      // The value holds only the word's text outside its substitutions, so an
      // empty value is a word that is nothing but substitutions.
      const kinds = value === "" ? target.subs.map((sub) => (sub.kind === "command" ? recordedSubstitution(sub.content) : "")) : [""];
      if (kinds.includes("")) return ["substitution", DESCRIPTIONS.substitution()];
      if (context.finder && kinds.includes("file")) return ["found", DESCRIPTIONS.found(context.finder)];
      continue;
    }
    if (target.literal) {
      if (NEGATIVE.test(value) || (NUMBER.test(value) && Number(value) <= 1)) return ["broadcast", DESCRIPTIONS.broadcast(value)];
      // A pid or a job spec (%1) of this shell; anything else (`{}` filled
      // in by xargs, a name) is not one recorded pid.
      if (NUMBER.test(value) || value.startsWith("%")) continue;
      return ["unreadable", DESCRIPTIONS.unreadable(value)];
    }
    if (value.startsWith("-")) return ["broadcast", DESCRIPTIONS.broadcast(value)];
    if (!PLAIN_VARIABLE.test(value)) return ["unreadable", DESCRIPTIONS.unreadable(value)];
    if (context.finder) return ["found", DESCRIPTIONS.found(context.finder)];
  }
  return null;
}

// A payload inherits the feeders of the run that carries it, so the kill in
// `xargs sh -c 'kill "$1"'` still reads as fed by xargs.
function collect(command, runs, depth = 0, feeders = []) {
  if (depth > 12) return { error: "" };
  const lexed = new Lexer(command).tokenize();
  if (lexed.error) return { error: lexed.error };
  const { nodes } = splitProgram(lexed.tokens);
  for (const tokens of nodes) {
    const run = resolveRun(tokens);
    run.feeders.unshift(...feeders);
    runs.push(run);
    for (const payload of run.payloads) {
      const nested = collect(payload, runs, depth + 1, run.feeders);
      if (nested.error) return nested;
    }
    for (const token of tokens) {
      const nestedSources = token.type === "group" ? [token.content]
        : token.type === "word" ? token.subs.map((sub) => sub.content)
          : (token.heredocSubs || []).map((sub) => sub.content);
      for (const source of nestedSources) {
        const nested = collect(source, runs, depth + 1);
        if (nested.error) return nested;
      }
    }
  }
  return { error: "" };
}

// A here-document opener read at a `<<` the shell sees: <<, <<- and the
// delimiter, quoted ('EOF', "EOF", \EOF: the body is text) or not.
const HEREDOC_OPENER = /<<(-?)[ \t]*(?:'([^'\n]*)'|"([^"\n]*)"|\\([A-Za-z0-9_]+)|([A-Za-z0-9_]+))/y;
// A word on a here-document's opening line that may run its body as shell code.
const SHELL_WORD = /(?:^|[\s;&|(`/])(?:bash|sh|zsh|dash|ksh|eval|source|sudo|su|ssh|\.)(?=$|[\s;&|)])/;
// The characters after which a # starts a comment: the shell's blanks and
// operators, where a new word begins.
const WORD_BREAK = /[\s;&|()<>]/;
const ESCAPES = { n: "\n", t: "\t", r: "\r", a: "\x07", b: "\b", e: "\x1b", E: "\x1b", f: "\f", v: "\v" };

// The command with the body of every quoted here-document whose opening line
// names no shell removed: that body is text the receiving program reads as
// data, such as a script given to python3 or cat. The command is read once
// as the shell reads it, so a << inside quotes, after a backslash or in a
// comment opens nothing, and every body starts at the first newline outside
// quotes. Unchanged when a body has no closing line.
function withoutDataHeredocs(command) {
  const pending = [];
  const dropped = [];
  let quote = "";
  let at = 0;
  while (at < command.length) {
    const char = command[at];
    if (quote === "'") {
      if (char === "'") quote = "";
      at += 1;
    } else if (quote !== "" && char === "\\") {
      at += 2;
    } else if (quote !== "") {
      if (char === quote.slice(-1)) quote = "";
      at += 1;
    } else if (char === "\\") {
      at += 2;
    } else if (char === "'" || char === '"') {
      quote = char;
      at += 1;
    } else if (command.startsWith("$'", at)) {
      quote = "$'";
      at += 2;
    } else if (char === "#" && (at === 0 || WORD_BREAK.test(command[at - 1]))) {
      const newline = command.indexOf("\n", at);
      at = newline === -1 ? command.length : newline;
    } else if (command.startsWith("<<<", at)) {
      at += 3;
    } else if (command.startsWith("<<", at)) {
      HEREDOC_OPENER.lastIndex = at;
      const match = HEREDOC_OPENER.exec(command);
      if (!match) {
        at += 2;
        continue;
      }
      const lineStart = command.lastIndexOf("\n", at) + 1;
      const lineEnd = command.indexOf("\n", at);
      const line = command.slice(lineStart, lineEnd === -1 ? command.length : lineEnd);
      pending.push({ delimiter: match[2] ?? match[3] ?? match[4] ?? match[5], stripTabs: match[1] === "-", data: match[5] === undefined && !SHELL_WORD.test(line) });
      at = HEREDOC_OPENER.lastIndex;
    } else if (char === "\n" && pending.length > 0) {
      at += 1;
      for (const body of pending.splice(0)) {
        for (;;) {
          if (at >= command.length) return command;
          const lineEnd = command.indexOf("\n", at);
          const end = lineEnd === -1 ? command.length : lineEnd;
          const line = command.slice(at, end);
          if ((body.stripTabs ? line.replace(/^\t+/, "") : line) === body.delimiter) {
            at = end + 1;
            break;
          }
          if (body.data) dropped.push([at, end + 1]);
          at = end + 1;
        }
      }
    } else {
      at += 1;
    }
  }
  if (pending.length > 0) return command;
  let kept = "";
  let from = 0;
  for (const [begin, finish] of dropped) {
    kept += command.slice(from, begin);
    from = finish;
  }
  return kept + command.slice(from);
}

// The command with each ANSI-C quote ($'...') replaced by the text it
// decodes to, or null when one is not closed.
function decodeAnsiC(command) {
  let out = "";
  let at = 0;
  while (at < command.length) {
    if (!command.startsWith("$'", at)) {
      out += command[at];
      at += 1;
      continue;
    }
    at += 2;
    for (;;) {
      if (at >= command.length) return null;
      const char = command[at];
      if (char === "'") {
        at += 1;
        break;
      }
      if (char !== "\\" || at + 1 >= command.length) {
        out += char;
        at += 1;
        continue;
      }
      const rest = command.slice(at + 1);
      const code = rest.match(/^x([0-9A-Fa-f]{1,2})|^u([0-9A-Fa-f]{1,4})|^U([0-9A-Fa-f]{1,8})|^([0-7]{1,3})/);
      if (code) {
        const value = code[4] !== undefined ? parseInt(code[4], 8) : parseInt(code[1] ?? code[2] ?? code[3], 16);
        out += value <= 0x10ffff ? String.fromCodePoint(value) : "";
        at += 1 + code[0].length;
      } else if (rest[0] === "c" && rest.length > 1) {
        out += String.fromCharCode(rest.charCodeAt(1) & 31);
        at += 3;
      } else {
        out += ESCAPES[rest[0]] ?? rest[0];
        at += 2;
      }
    }
  }
  return out;
}

// Whether a command the tokenizer cannot read may still run kill, pkill or
// killall: one of them as a whole word once data here-document bodies are
// dropped, ANSI-C quotes decoded, parameter expansions read as blanks, and
// quotes, backslashes and line continuations removed. An ANSI-C quote that is
// not closed counts as one.
function mayRunKill(command) {
  const decoded = decodeAnsiC(withoutDataHeredocs(command));
  if (decoded === null) return true;
  return KILL_WORD.test(decoded.replace(/\\\n/g, "").replace(PARAMETER, " ").replace(/[\\'"]/g, ""));
}

export function decide(command) {
  const runs = [];
  const { error } = collect(command, runs);
  if (error) return mayRunKill(command) ? { decision: "unparsed", reason: error } : { decision: "allow" };
  const context = { finder: runs.map(finderIn).find(Boolean) || "" };
  for (const run of runs) {
    if (NAME_KILLERS.has(run.name)) return { decision: "deny", code: "by-name", what: DESCRIPTIONS["by-name"](run.name) };
    if (run.unreadableName) return { decision: "deny", code: "unreadable", what: DESCRIPTIONS.command(run.name) };
    if (run.stdin) return { decision: "deny", code: "stdin", what: DESCRIPTIONS.stdin(run.name) };
    if (run.name === "kill") {
      const verdict = judgeKill(run, context);
      if (verdict) return { decision: "deny", code: verdict[0], what: verdict[1] };
    }
  }
  return { decision: "allow" };
}

function invokedDirectly() {
  const entry = process.argv[1];
  if (!entry) return false;
  try {
    return realpathSync(entry) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}

if (invokedDirectly()) {
  const args = process.argv.slice(2);
  let command = null;
  for (let index = 0; index < args.length; index += 1) {
    if (args[index] === "--command" && index + 1 < args.length) {
      command = args[index + 1];
      index += 1;
    } else if (args[index].startsWith("--command=")) {
      command = args[index].slice("--command=".length);
    }
  }
  if (command === null) {
    process.stderr.write("usage: fm-kill-command-policy.mjs --command '<cmd>'\n");
    process.exit(2);
  }
  const result = decide(command);
  if (result.decision === "deny") process.stdout.write(`deny\t${result.code}\t${result.what}\n`);
  else if (result.decision === "unparsed") process.stdout.write(`unparsed\t${result.reason}\n`);
  else process.stdout.write("allow\n");
}
