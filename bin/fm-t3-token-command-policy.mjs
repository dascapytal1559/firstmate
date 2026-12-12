#!/usr/bin/env node
// List-only exemption for the T3 credential guard (bin/fm-t3-main-pretool-check.sh):
// does a shell command the guard would refuse read this home's config folder
// only through searches that list file names or count matches?
//
// The guard asks this only when it is about to refuse. A search that lists or
// counts (grep, egrep or fgrep with -l, -L, -c or -q, or their long forms; rg
// with -l, -c, -q, --files-with-matches, --files-without-match, --count,
// --count-matches, --quiet or --files), and that carries only options known
// not to print a matching line, prints file names and numbers, never a line of
// config/t3code-token, so it may name the credential, exclude it, or search
// the config folder recursively or by glob. Such a search is set aside only
// when its output stays on screen:
//   - it has no redirection of its standard output, is not run in the
//     background, and pipes only into text filters (head, tail, sort, uniq, wc,
//     cut, tr, nl, column, or a grep that reads no file) that write nowhere
//     else, never into xargs, tee, a loop, a shell or an interpreter that could
//     open the names it lists;
//   - inside a command substitution, only when echo or printf prints that
//     substitution and the echo or printf output itself stays on screen;
//   - never inside a group or compound command, nor beside eval, source or a
//     bare exec, any of which could send the output elsewhere.
// The command is list-only when, after setting such searches aside, nothing
// else in it would be refused; everything else is checked as the guard checks
// it, but more strictly: the credential's name anywhere (save as the pattern
// of a grep that reads no file), a reader together with a glob in a config/
// path word, a recursive grep, rg or ag together with a word naming a config
// folder, or a here-document body mentioning config, makes the command not
// list-only.
// A command the shell tokenizer cannot read is never list-only.
//
// The shell tokenizer and command-position analysis are imported from
// bin/fm-arm-command-policy.mjs, the sole owner of firstmate's shell
// classification. This module never evaluates, expands, sources, or runs any
// byte of the command.
//
// Usage: fm-t3-token-command-policy.mjs --command '<cmd>'
// Prints `list-only`, or `reads<TAB><why>`; exit 2 on a usage error.

import { Lexer, splitProgram, commandPosition } from "./fm-arm-command-policy.mjs";
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

const TOKEN = "t3code-token";
// The guard's own reader list and its glob test on a config/ path word.
const READER = /(^|[\s;|&(`])(cat|head|tail|less|more|bat|tac|nl|strings|xxd|od|hexdump|base64|grep|egrep|fgrep|rg|ag|sed|awk|gawk|jq|cut|paste|column|diff|cmp|python3?|node|perl|ruby|tee)(\s|$)/;
const CONFIG_GLOB = /(^|[\s=(,])(\S*\/)?config\/[\]_A-Za-z0-9.~@%+:/{},*?[$-]*[\]*?[]/;
const CONFIG_DIR = /(^|[\s=/])config\/?(\s|$)/;
const RECURSIVE_SEARCH = /(^|[\s;|&(`])((grep|egrep|fgrep)(\s[^;|&]*)?\s(-[A-Za-z0-9]*[rR][A-Za-z0-9]*|--recursive|--dereference-recursive|--directories=recurse|-d\s*recurse)|rg|ag)(\s|$)/;
const PRINTERS = new Set(["echo", "printf"]);
const TEXT_FILTERS = new Set(["head", "tail", "sort", "uniq", "wc", "cut", "tr", "nl", "column"]);
const GREPS = new Set(["grep", "egrep", "fgrep"]);
const COMPOUND_WORDS = new Set(["if", "then", "else", "elif", "fi", "do", "done", "case", "esac", "while", "until", "for",
  "select", "function", "coproc"]);
const SHELL_STATE_COMMANDS = new Set(["eval", "source", "."]);

// Per tool, the only options a list-only search may carry: short options that
// list or count, other short options, short options that take an argument,
// and the same three sets of long options. Any other option, such as rg
// --json or ugrep --format, can print matching lines, so the search is not
// list-only.
const SEARCH_OPTIONS = {
  grep: {
    listShort: new Set([..."lLcq"]),
    flagShort: new Set([..."ivwxEFGPsrRIHhnZzab"]),
    argShort: new Set([..."efmdDABC"]),
    listLong: new Set(["files-with-matches", "files-without-match", "count", "quiet", "silent"]),
    flagLong: new Set(["recursive", "dereference-recursive", "ignore-case", "no-ignore-case", "invert-match", "word-regexp",
      "line-regexp", "extended-regexp", "fixed-strings", "basic-regexp", "perl-regexp", "no-messages", "with-filename",
      "no-filename", "line-number", "null", "null-data", "text", "color", "colour"]),
    argLong: new Set(["regexp", "file", "max-count", "context", "after-context", "before-context", "include", "exclude",
      "exclude-dir", "include-dir", "exclude-from", "devices", "directories", "binary-files", "label"]),
  },
  rg: {
    listShort: new Set([..."lcq"]),
    flagShort: new Set([..."isSvwxFPUuHInN0aL."]),
    argShort: new Set([..."efgtTmdjABCE"]),
    listLong: new Set(["files-with-matches", "files-without-match", "count", "count-matches", "quiet", "files"]),
    flagLong: new Set(["ignore-case", "smart-case", "case-sensitive", "invert-match", "word-regexp", "line-regexp",
      "fixed-strings", "pcre2", "multiline", "hidden", "no-ignore", "unrestricted", "follow", "with-filename", "no-filename",
      "line-number", "no-line-number", "null", "text", "no-messages"]),
    argLong: new Set(["regexp", "file", "max-count", "context", "after-context", "before-context", "glob", "iglob", "type",
      "type-not", "max-depth", "maxdepth", "threads", "encoding", "sort", "sortr", "max-filesize", "color"]),
  },
};

function basename(value) {
  return String(value || "").split("/").pop();
}

// Read a grep or rg invocation: whether it only lists or counts using known
// options alone, whether it recurses, which words are its pattern or an
// exclusion, and how many file operands it has.
function readSearch(tool, words, start) {
  const options = SEARCH_OPTIONS[tool];
  let listOnly = false;
  let known = true;
  let recursive = false;
  let explicitPattern = false;
  let filesMode = false;
  const patternWords = new Set();
  const positional = [];
  let index = start;
  let optionsDone = false;
  while (index < words.length) {
    const value = words[index].value;
    if (optionsDone || !value.startsWith("-") || value === "-") {
      positional.push(index);
      index += 1;
      continue;
    }
    if (value === "--") {
      optionsDone = true;
      index += 1;
      continue;
    }
    if (value.startsWith("--")) {
      const equals = value.indexOf("=");
      const name = value.slice(2, equals === -1 ? undefined : equals);
      const argument = equals === -1 ? words[index + 1]?.value : value.slice(equals + 1);
      if (options.listLong.has(name)) listOnly = true;
      else if (!options.flagLong.has(name) && !options.argLong.has(name)) known = false;
      if (name === "files") filesMode = true;
      if (name === "recursive" || name === "dereference-recursive" || (name === "directories" && argument === "recurse")) recursive = true;
      const isPattern = name === "regexp" || name === "file";
      if (isPattern) explicitPattern = true;
      if (options.argLong.has(name) && equals === -1) {
        if (isPattern || name.startsWith("exclude") || name.startsWith("include")) patternWords.add(index + 1);
        index += 2;
        continue;
      }
      if (isPattern || name.startsWith("exclude") || name.startsWith("include")) patternWords.add(index);
      index += 1;
      continue;
    }
    let takesNext = false;
    for (let offset = 1; offset < value.length; offset += 1) {
      const option = value[offset];
      if (options.listShort.has(option)) listOnly = true;
      else if (!options.flagShort.has(option) && !options.argShort.has(option)) known = false;
      if (tool === "grep" && (option === "r" || option === "R")) recursive = true;
      if (options.argShort.has(option)) {
        const isPattern = option === "e" || option === "f";
        if (isPattern) explicitPattern = true;
        if (offset + 1 === value.length) {
          takesNext = true;
          if (isPattern) patternWords.add(index + 1);
          if (tool === "grep" && option === "d" && words[index + 1]?.value === "recurse") recursive = true;
        } else {
          if (isPattern) patternWords.add(index);
          if (tool === "grep" && option === "d" && value.slice(offset + 1) === "recurse") recursive = true;
        }
        break;
      }
    }
    index += takesNext ? 2 : 1;
  }
  if (!explicitPattern && !filesMode && positional.length > 0) patternWords.add(positional.shift());
  return { listOnly: listOnly && known, known, recursive, patternWords, fileOperands: positional.length };
}

function searchTool(name) {
  if (GREPS.has(name)) return "grep";
  if (name === "rg") return "rg";
  return "";
}

// The node's command, its search reading (when it is grep or rg), and its words.
function describe(node) {
  const position = commandPosition(node);
  const name = basename(position.command?.value);
  const tool = position.unresolvedWrapperOption ? "" : searchTool(name);
  const search = tool ? readSearch(tool, position.words, position.index + 1) : null;
  return { position, name, search };
}

// A text filter that writes only to its standard output: sort without -o or
// --files0-from, uniq without an output file, or a grep with known options
// that reads standard input.
function stdinFilter(info) {
  const args = info.position.words.slice(info.position.index + 1).map((word) => word.value);
  if (info.name === "sort") return !args.some((value) => /^--[of]/.test(value) || /^-[^-]*o/.test(value));
  if (info.name === "uniq") return args.filter((value) => !value.startsWith("-") || value === "-").length < 2;
  if (TEXT_FILTERS.has(info.name)) return true;
  return Boolean(info.search && GREPS.has(info.name) && info.search.known && !info.search.recursive && info.search.fileOperands === 0);
}

function writesStandardOutput(node) {
  return node.some((token) => token.type === "redir" && token.fd === 1);
}

// Does node index's standard output reach only the terminal (or, inside a
// substitution, the program's own output), through text filters alone?
function outputStaysOnScreen(index, nodes, separators, infos) {
  let at = index;
  for (;;) {
    if (writesStandardOutput(nodes[at])) return false;
    const separator = separators[at];
    if (separator === "&") return false;
    if (separator !== "|" && separator !== "|&") return true;
    at += 1;
    if (at >= nodes.length || !stdinFilter(infos[at])) return false;
  }
}

// A flat program: no group, compound command, or command that changes the
// shell's own redirections or runs text as shell code, any of which could send
// a search's output somewhere its own node does not show.
function flatProgram(nodes, infos) {
  return nodes.every((node, index) => {
    const position = infos[index].position;
    if (node.some((token) => token.type === "group")) return false;
    if (COMPOUND_WORDS.has(position.words[0]?.value)) return false;
    if (SHELL_STATE_COMMANDS.has(infos[index].name)) return false;
    return !(position.wrappers.includes("exec") && !position.command);
  });
}

// Analyse one program (the command, or a substitution or group inside it),
// adding the words that are not set aside to state.pool. onScreen says whether
// the program's own output reaches only the terminal. Returns a reason when
// the command cannot be list-only.
function analyse(source, onScreen, state, depth) {
  if (depth > 8) return "nested too deeply";
  const lexer = new Lexer(source);
  lexer.tokenize();
  if (lexer.error) return `unreadable: ${lexer.error}`;
  const { nodes, separators } = splitProgram(lexer.tokens);
  const infos = nodes.map(describe);
  const flat = onScreen && flatProgram(nodes, infos);
  for (let index = 0; index < nodes.length; index += 1) {
    const info = infos[index];
    const shown = flat && outputStaysOnScreen(index, nodes, separators, infos);
    for (const token of nodes[index]) {
      if (typeof token.heredoc === "string" && /config|t3code-token/.test(token.heredoc)) {
        return "a here-document mentions config";
      }
      if (token.type === "group") {
        const reason = analyse(token.content, false, state, depth + 1);
        if (reason) return reason;
      }
      for (const sub of token.subs || []) {
        const printed = shown && sub.kind === "command" && PRINTERS.has(info.name);
        const reason = analyse(sub.content, printed, state, depth + 1);
        if (reason) return reason;
      }
    }
    if (shown && info.search?.listOnly) continue;
    const words = nodes[index].filter((token) => token.type === "word");
    const commandWords = info.position.words;
    const stdinGrep = Boolean(info.search && GREPS.has(info.name) && info.search.fileOperands === 0);
    for (const word of words) {
      const pattern = stdinGrep && info.search.patternWords.has(commandWords.indexOf(word));
      if (word.value.includes(TOKEN) && !pattern) return "names the credential";
      if (!pattern) state.pool.push(word.value);
    }
  }
  return "";
}

export function decide(command) {
  const state = { pool: [] };
  const reason = analyse(command, true, state, 0);
  if (reason) return { listOnly: false, reason };
  // Quote and escape bytes removed, as the guard reads the command, so a quoted
  // path inside a payload still reads as one word.
  const text = state.pool.join(" ").replace(/["'\\]/g, "");
  if (READER.test(text) && CONFIG_GLOB.test(text)) return { listOnly: false, reason: "reads a glob over config/" };
  if (RECURSIVE_SEARCH.test(text) && CONFIG_DIR.test(text)) return { listOnly: false, reason: "searches a config folder" };
  return { listOnly: true, reason: "" };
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
    process.stderr.write("usage: fm-t3-token-command-policy.mjs --command '<cmd>'\n");
    process.exit(2);
  }
  const result = decide(command);
  process.stdout.write(result.listOnly ? "list-only\n" : `reads\t${result.reason}\n`);
}
