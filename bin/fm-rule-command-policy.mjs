#!/usr/bin/env node
// Shell-shape facts for the main session's rule check
// (bin/fm-rule-pretool-check.sh).
//
// Given one shell command, this reports what it would actually RUN, not what it
// merely mentions: a script named inside an echo, a grep pattern or a quoted
// string is never reported, while one run through a prefix assignment, env,
// exec, timeout, nohup, command, a `bash <script>` or `bash -c '...'` call, a
// subshell, a brace group or a command substitution is. The shell tokenizer and
// command-position analysis are imported from bin/fm-arm-command-policy.mjs,
// the sole owner of firstmate's shell classification. This module never
// evaluates, expands, sources, or runs any byte of the command.
//
// Usage: node fm-rule-command-policy.mjs --command '<cmd>'
// Prints one TAB-separated fact per line, and nothing when there is none:
//   invoked<TAB><fm-*.sh basename><TAB><flags>   a firstmate script run here;
//                     flags is a comma list of help (a -h/--help argument),
//                     secondmate (a --secondmate argument), ack (an
//                     --ack-through or --preview argument) and land (a
//                     landing: fm-merge-local.sh, or fm-reviewed-line.sh land
//                     or land-run, without help, that is the whole command:
//                     no other command, substitution, group or redirection
//                     beside it), or -
//   drain-filtered<TAB><filter>   bin/fm-wake-drain.sh piped into a filter
//                     (grep, egrep, fgrep, rg, head, tail, cut, sed, awk)
//   guarded-pipe<TAB><script>    a guarded step (fm-merge-local.sh,
//                     fm-teardown.sh, fm-pr-merge.sh) piped onward inside a
//                     pipeline whose status then decides a && or || chain,
//                     with no `set -o pipefail` earlier in the command
//   skill-read<TAB><skill>      a file reader (cat, sed, head, tail, nl, less,
//                     more, bat, awk) given a skill's SKILL.md under
//                     .agents/skills/, .claude/skills/ or .codex/skills/, which
//                     is how a harness without a skill tool loads one
//   writes<TAB><path>           a path the command may write, as written (not
//                     expanded or resolved): the target of a >, >>, <> or >&
//                     redirection; every operand of tee, rm, unlink, truncate,
//                     shred, patch and mv (mv also empties its sources); every
//                     operand of sed or gsed run with -i or --in-place and of
//                     perl run with -i; the destination of cp, install, ln and
//                     rsync (the last operand or a -t/--target-directory
//                     directory), plus <destination>/<basename of each source>
//                     in case the destination is a directory; and dd's of=.
//                     A >| redirection counts as >. A brace form such as
//                     a/{b,c}.md is reported once per expansion; a glob is
//                     reported as written for the caller to match. A relative
//                     path after a literal `cd <dir>` or `pushd <dir>` earlier
//                     in the same command (or the same subshell) is reported
//                     joined onto that directory; after any other cd, pushd
//                     or popd it is reported under an unresolvable `$PWD/`.
//                     It over-reports on purpose (a sed script, an option's
//                     value): the caller keeps only paths that name a file it
//                     guards. A script that writes a file itself is not seen.
//   unparsed<TAB><reason>        the command could not be tokenized; callers
//                     treat it as no fact (the checks are mistake guards and
//                     never block what they cannot read)

import { Lexer, splitProgram, commandPosition } from "./fm-arm-command-policy.mjs";
import { fileURLToPath } from "node:url";

const FILTERS = new Set(["grep", "egrep", "fgrep", "rg", "head", "tail", "cut", "sed", "awk"]);
const GUARDED = new Set(["fm-merge-local.sh", "fm-teardown.sh", "fm-pr-merge.sh"]);
const SHELLS = new Set(["bash", "sh", "zsh"]);
const KEYWORDS = new Set(["if", "then", "else", "elif", "while", "until", "do", "!", "time"]);
const READERS = new Set(["cat", "sed", "head", "tail", "nl", "less", "more", "bat", "awk"]);
const SCRIPT_RE = /^fm-[A-Za-z0-9_.-]+\.sh$/;
const SKILL_FILE_RE = /(?:^|\/)\.(?:agents|claude|codex)\/skills\/([A-Za-z0-9._-]+)\/SKILL\.md$/;
const WRITE_REDIRECTIONS = new Set([">", ">>", "<>", ">&"]);
// Writers whose every operand may be written (or removed).
const WRITE_ALL = new Set(["tee", "rm", "unlink", "truncate", "shred", "patch", "mv"]);
// Writers that change their file operands only when run in place.
const IN_PLACE = new Set(["sed", "gsed", "perl"]);
// Writers whose last operand (or -t directory) is the destination.
const WRITE_DESTINATION = new Set(["cp", "install", "ln", "rsync"]);
const CD_BUILTINS = new Set(["cd", "pushd", "popd"]);
// The directory after an unreadable cd: the caller cannot resolve a path
// holding `$`, so it leaves such a path alone rather than guess.
const UNKNOWN_DIRECTORY = "$PWD";
const MAX_BRACE_EXPANSIONS = 64;
// The home variables the caller resolves at the start of a path.
const HOME_PREFIX_RE = /^\$(?:HOME|\{HOME\}|FM_HOME|\{FM_HOME\})(?=\/|$)/;

function basename(value) {
  const parts = String(value).split("/");
  return parts[parts.length - 1];
}

function stripKeywords(tokens) {
  let index = 0;
  while (index < tokens.length && tokens[index].type === "word" && KEYWORDS.has(tokens[index].value)) index += 1;
  return tokens.slice(index);
}

function flagsFor(name, args, whole = false) {
  const flags = [];
  if (args.some((word) => word === "-h" || word === "--help")) flags.push("help");
  else if (whole && (name === "fm-merge-local.sh" || (name === "fm-reviewed-line.sh" && (args[0] === "land" || args[0] === "land-run")))) flags.push("land");
  if (args.includes("--secondmate")) flags.push("secondmate");
  if (args.some((word) => word === "--ack-through" || word.startsWith("--ack-through=") || word === "--preview" || word.startsWith("--preview="))) flags.push("ack");
  return flags;
}

// The script a node runs, with its arguments, and any `-c` payloads to analyze.
function runOf(tokens) {
  const position = commandPosition(stripKeywords(tokens));
  const payloads = [...position.wrapperPayloads];
  if (!position.command) return { name: "", args: [], payloads };
  let name = basename(position.command.value);
  let args = position.words.slice(position.index + 1).map((word) => word.value);
  if (SHELLS.has(name)) {
    let index = 0;
    while (index < args.length && args[index].startsWith("-")) {
      if (args[index] === "-c" || /^-[a-z]*c[a-z]*$/.test(args[index])) {
        if (args[index + 1] !== undefined) payloads.push(args[index + 1]);
        return { name: "", args: [], payloads };
      }
      index += 1;
    }
    if (index < args.length) {
      name = basename(args[index]);
      args = args.slice(index + 1);
    }
  }
  return { name, args, payloads };
}

// Targets of the node's own output redirections (not a >&2-style fd copy).
function redirectionTargets(tokens) {
  const targets = [];
  for (let index = 0; index < tokens.length; index += 1) {
    const token = tokens[index];
    if (token.type !== "redir" || token.inlineTarget || !WRITE_REDIRECTIONS.has(token.value)) continue;
    const following = tokens[index + 1];
    if (following && following.type === "word" && !/^[0-9-]+$/.test(following.value)) targets.push(following.value);
  }
  return targets;
}

// The shared tokenizer reads `>|` as `>` then a pipe. A node ending in a bare
// output redirection before a `|` is joined with the next node, whose first
// word is that redirection's target, so neither half reads as a pipeline.
function joinNoclobber({ nodes, separators }) {
  const joinedNodes = [];
  const joinedSeparators = [];
  for (let index = 0; index < nodes.length; index += 1) {
    let tokens = nodes[index];
    while (separators[index] === "|" && index + 1 < nodes.length && endsInBareWrite(tokens)) {
      index += 1;
      tokens = [...tokens, ...nodes[index]];
    }
    joinedNodes.push(tokens);
    if (separators[index] !== undefined) joinedSeparators.push(separators[index]);
  }
  return { nodes: joinedNodes, separators: joinedSeparators };
}

function endsInBareWrite(tokens) {
  const last = tokens[tokens.length - 1];
  return Boolean(last) && last.type === "redir" && !last.inlineTarget && WRITE_REDIRECTIONS.has(last.value);
}

// Every word a shell brace expansion makes of <word> (a{b,c} -> ab ac), or the
// word itself. `${` opens a parameter expansion, never a brace expansion.
function expandBraces(word, budget = { left: MAX_BRACE_EXPANSIONS }) {
  for (let open = 0; open < word.length; open += 1) {
    if (word[open] !== "{" || (open > 0 && word[open - 1] === "$")) continue;
    let depth = 0;
    const commas = [];
    let close = -1;
    for (let index = open; index < word.length; index += 1) {
      if (word[index] === "{") depth += 1;
      else if (word[index] === "}") {
        depth -= 1;
        if (depth === 0) {
          close = index;
          break;
        }
      } else if (word[index] === "," && depth === 1) commas.push(index);
    }
    if (close === -1) return [word];
    if (commas.length === 0) continue;
    const head = word.slice(0, open);
    const tail = word.slice(close + 1);
    const bounds = [open, ...commas, close];
    const words = [];
    for (let part = 0; part + 1 < bounds.length; part += 1) {
      for (const expanded of expandBraces(head + word.slice(bounds[part] + 1, bounds[part + 1]) + tail, budget)) {
        if (budget.left <= 0) return words;
        budget.left -= 1;
        words.push(expanded);
      }
    }
    return words;
  }
  return [word];
}

// <target> as the command would reach it from <directory>, the directory a
// cd earlier in the command left it in ("" for the command's own).
function fromDirectory(target, directory) {
  if (directory === "" || target.startsWith("/") || target.startsWith("~") || target.startsWith("$")) return target;
  return `${directory.replace(/\/+$/, "")}/${target}`;
}

// The directory a cd, pushd or popd leaves the shell in, given <directory>
// before it. A leading home variable is kept as written for the caller to
// resolve; any other expansion makes the directory unknown.
function nextDirectory(run, directory) {
  if (run.name === "popd") return UNKNOWN_DIRECTORY;
  const operands = operandsOf(run.args);
  if (operands.length === 0) return run.name === "cd" ? "~" : UNKNOWN_DIRECTORY;
  const target = operands[0];
  if (operands.length > 1 || target === "-" || /^[+-][0-9]/.test(target)
    || /[$`*?[{]/.test(target.replace(HOME_PREFIX_RE, ""))) return UNKNOWN_DIRECTORY;
  return fromDirectory(target, directory);
}

function operandsOf(args) {
  const operands = [];
  let ended = false;
  for (const word of args) {
    if (!ended && word === "--") {
      ended = true;
      continue;
    }
    if (!ended && word.startsWith("-") && word !== "-") continue;
    operands.push(word);
  }
  return operands;
}

function runsInPlace(name, args) {
  if (name === "perl") return args.some((word) => /^-(?!I)[A-Za-z0-9]*i/.test(word));
  return args.some((word) => word === "--in-place" || word.startsWith("--in-place=") || /^-[A-Za-z]*i/.test(word));
}

// The destination of a copy-like command, and each source's name inside it.
function destinationTargets(args) {
  const operands = [];
  let directory = null;
  let ended = false;
  for (let index = 0; index < args.length; index += 1) {
    const word = args[index];
    if (!ended && word === "--") {
      ended = true;
      continue;
    }
    if (!ended && (word === "-t" || word === "--target-directory")) {
      directory = args[index + 1] ?? null;
      index += 1;
      continue;
    }
    if (!ended && word.startsWith("--target-directory=")) {
      directory = word.slice("--target-directory=".length);
      continue;
    }
    if (!ended && word.startsWith("-") && word !== "-") continue;
    operands.push(word);
  }
  const destination = directory ?? operands.pop();
  if (destination === undefined || destination === null) return [];
  const inside = destination.replace(/\/+$/, "");
  return [destination, ...operands.map((source) => `${inside}/${basename(source.replace(/\/+$/, ""))}`)];
}

function writeTargets(run) {
  if (WRITE_ALL.has(run.name)) {
    const targets = operandsOf(run.args);
    return run.name === "mv" ? [...targets, ...destinationTargets(run.args)] : targets;
  }
  if (IN_PLACE.has(run.name)) return runsInPlace(run.name, run.args) ? operandsOf(run.args) : [];
  if (WRITE_DESTINATION.has(run.name)) return destinationTargets(run.args);
  if (run.name === "dd") return run.args.filter((word) => word.startsWith("of=")).map((word) => word.slice(3));
  return [];
}

function setsPipefail(tokens) {
  const words = tokens.filter((token) => token.type === "word").map((token) => token.value);
  if (words[0] !== "set") return false;
  for (let index = 1; index < words.length; index += 1) {
    if (words[index] === "pipefail" && /^-[a-z]*o$/.test(words[index - 1] || "")) return true;
  }
  return false;
}

export function analyze(command, facts = [], depth = 0, directory = "") {
  if (depth > 12) return facts;
  const lexed = new Lexer(command).tokenize();
  if (lexed.error) {
    if (depth === 0) facts.push(["unparsed", lexed.error]);
    return facts;
  }
  const { nodes, separators } = joinNoclobber(splitProgram(lexed.tokens));
  const runs = nodes.map(runOf);
  let pipefail = false;
  for (let index = 0; index < nodes.length; index += 1) {
    const tokens = nodes[index];
    const run = runs[index];
    const piped = separators[index] === "|" || separators[index] === "|&";
    if (CD_BUILTINS.has(run.name)) directory = nextDirectory(run, directory);
    if (setsPipefail(stripKeywords(tokens))) pipefail = true;
    if (SCRIPT_RE.test(run.name)) {
      const whole = depth === 0 && nodes.length === 1 && run.payloads.length === 0
        && redirectionTargets(tokens).length === 0
        && !tokens.some((token) => token.type === "group" || (token.type === "word" && token.subs.length > 0) || (token.heredocSubs || []).length > 0);
      const flags = flagsFor(run.name, run.args, whole);
      facts.push(["invoked", run.name, flags.length ? flags.join(",") : "-"]);
    }
    // An in-place edit of a SKILL.md is a write, never a load of that skill.
    if (READERS.has(run.name) && !(IN_PLACE.has(run.name) && runsInPlace(run.name, run.args))) {
      for (const word of run.args) {
        const match = SKILL_FILE_RE.exec(word);
        if (match) facts.push(["skill-read", match[1]]);
      }
    }
    for (const written of [...redirectionTargets(tokens), ...writeTargets(run)]) {
      for (const target of expandBraces(written)) {
        if (target !== "") facts.push(["writes", fromDirectory(target, directory)]);
      }
    }
    for (const payload of run.payloads) analyze(payload, facts, depth + 1, directory);
    for (const token of tokens) {
      if (token.type === "group") analyze(token.content, facts, depth + 1, directory);
      if (token.type === "word") for (const substitution of token.subs) analyze(substitution.content, facts, depth + 1, directory);
      for (const substitution of token.heredocSubs || []) analyze(substitution.content, facts, depth + 1, directory);
    }
    if (piped && run.name === "fm-wake-drain.sh" && !flagsFor(run.name, run.args).includes("ack")) {
      const next = runs[index + 1];
      if (next && FILTERS.has(next.name)) facts.push(["drain-filtered", next.name]);
    }
    if (piped && GUARDED.has(run.name) && !pipefail) {
      let end = index + 1;
      while (end < nodes.length && (separators[end] === "|" || separators[end] === "|&")) end += 1;
      if (separators[end] === "&&" || separators[end] === "||") facts.push(["guarded-pipe", run.name]);
    }
  }
  return facts;
}

function invokedDirectly() {
  return process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1];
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
    process.stderr.write("usage: fm-rule-command-policy.mjs --command '<cmd>'\n");
    process.exit(2);
  }
  const seen = new Set();
  for (const fact of analyze(command)) {
    const line = fact.join("\t");
    if (seen.has(line)) continue;
    seen.add(line);
    process.stdout.write(`${line}\n`);
  }
}
