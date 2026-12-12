#!/usr/bin/env node
// List-only exemption for the T3 credential guard (bin/fm-t3-main-pretool-check.sh):
// does a shell command the guard would refuse read this home's config folder
// only through searches that list file names or count matches?
//
// The guard asks this only when it is about to refuse. A search that lists or
// counts (grep, egrep or fgrep with -l, -L, -c or -q, or their long forms; rg
// with -l, -c, -q, --files-with-matches, --files-without-match, --count,
// --count-matches, --quiet or --files), with no option outside SEARCH_OPTIONS
// below, prints file names and numbers, never a line of config/t3code-token, so it may name the credential, exclude it, or
// search the config folder recursively or by glob. The command is list-only
// when, after setting such searches aside, nothing else in it would be refused:
//   - the search is the node's first word (no assignment or wrapper before
//     it), and its output reaches only the terminal: through text filters
//     (head, tail, sort, uniq, wc, cut, tr, nl, column, or a grep that reads no
//     file) that write no file, never to xargs, a loop, a shell or an
//     interpreter that could open the names it lists;
//   - a search inside a group counts only when the group's output reaches
//     only the terminal, and one inside a command substitution only when echo
//     or printf prints that substitution and its output does too;
//   - no node writes a file by redirection (only /dev/null and copies or
//     closes of a file descriptor), since a later command could read the
//     names from it;
//   - everything else is checked as the guard checks it, but more strictly:
//     the credential's name anywhere (save as the pattern of a grep that reads
//     no file), a reader together with a glob in a config/ path word, a
//     recursive grep, rg or ag together with a word naming a config folder, or a
//     here-document body mentioning config, makes the command not list-only.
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
const CONFIG_GLOB = /(^|[\s=(,])(\S*\/)?config\/[\]_$A-Za-z0-9.~@%+:/{},*?[-]*[\]*?[]/;
const CONFIG_DIR = /(^|[\s=/])config\/?(\s|$)/;
const RECURSIVE_SEARCH = /(^|[\s;|&(`])((grep|egrep|fgrep)(\s[^;|&]*)?\s(-[A-Za-z0-9]*[rR][A-Za-z0-9]*|--recursive|--dereference-recursive|--directories=recurse|-d\s*recurse)|rg|ag)(\s|$)/;
const PRINTERS = new Set(["echo", "printf"]);
const TEXT_FILTERS = new Set(["head", "tail", "sort", "uniq", "wc", "cut", "tr", "nl", "column"]);
const GREPS = new Set(["grep", "egrep", "fgrep"]);

// Per tool, the only options a list-only search may use: short options that
// list or count, short options that change only which files or lines match,
// short options that take an argument, and the long forms of each. Any other
// option makes the search not list-only, since some print matched lines even
// beside -l or -c (rg --json, and ugrep's --format, --json, --xml, --csv,
// --cpp and --replace, which a Claude session's grep runs).
const SEARCH_OPTIONS = {
  grep: {
    listShort: new Set(["l", "L", "c", "q"]),
    plainShort: new Set(["E", "F", "G", "P", "H", "h", "I", "i", "n", "R", "r", "s", "v", "w", "x"]),
    argShort: new Set(["D", "d", "e", "f", "m"]),
    listLong: new Set(["files-with-matches", "files-without-match", "count", "quiet", "silent"]),
    plainLong: new Set(["extended-regexp", "fixed-strings", "basic-regexp", "perl-regexp", "with-filename", "no-filename",
      "ignore-case", "line-number", "recursive", "dereference-recursive", "no-messages", "invert-match", "word-regexp",
      "line-regexp"]),
    argLong: new Set(["regexp", "file", "max-count", "include", "exclude", "exclude-dir", "include-dir", "exclude-from",
      "devices", "directories", "binary-files"]),
  },
  rg: {
    listShort: new Set(["l", "c", "q"]),
    plainShort: new Set(["F", "i", "S", "s", "v", "w", "x", "u", "."]),
    argShort: new Set(["e", "f", "g", "m", "t", "T", "d", "j"]),
    listLong: new Set(["files-with-matches", "files-without-match", "count", "count-matches", "quiet", "files"]),
    plainLong: new Set(["fixed-strings", "ignore-case", "smart-case", "case-sensitive", "invert-match", "word-regexp",
      "line-regexp", "unrestricted", "hidden", "no-ignore", "follow", "no-messages"]),
    argLong: new Set(["regexp", "file", "max-count", "glob", "iglob", "type", "type-not", "max-depth", "maxdepth",
      "threads"]),
  },
};

function basename(value) {
  return String(value || "").split("/").pop();
}

// Read a grep or rg invocation: whether it only lists or counts, which words
// are its pattern or an exclusion, and how many file operands it has.
function readSearch(tool, words, start) {
  const options = SEARCH_OPTIONS[tool === "rg" ? "rg" : "grep"];
  let listOnly = false;
  let refused = false;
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
      if (options.listLong.has(name)) listOnly = true;
      else if (!(options.plainLong.has(name) && equals === -1) && !options.argLong.has(name)) refused = true;
      if (name === "files") filesMode = true;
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
      else if (!options.plainShort.has(option) && !options.argShort.has(option)) refused = true;
      if (options.argShort.has(option)) {
        const isPattern = option === "e" || option === "f";
        if (isPattern) explicitPattern = true;
        if (offset + 1 === value.length) {
          takesNext = true;
          if (isPattern) patternWords.add(index + 1);
        } else if (isPattern) {
          patternWords.add(index);
        }
        break;
      }
    }
    index += takesNext ? 2 : 1;
  }
  if (!explicitPattern && !filesMode && positional.length > 0) patternWords.add(positional.shift());
  return { listOnly: listOnly && !refused, patternWords, fileOperands: positional.length };
}

function searchTool(name) {
  if (GREPS.has(name)) return "grep";
  if (name === "rg") return "rg";
  return "";
}

// The node's command, its search reading (when it is grep or rg, run as the
// node's first word: no assignment or wrapper before it), and its words.
function describe(node) {
  const position = commandPosition(node);
  const name = basename(position.command?.value);
  const tool = position.unresolvedWrapperOption || position.index !== 0 ? "" : searchTool(name);
  const search = tool ? readSearch(tool, position.words, position.index + 1) : null;
  return { position, name, search };
}

// A text filter that writes only to its standard output: never sort -o or
// --output, and never uniq's output-file operand.
function stdinFilter(info) {
  const args = info.position.words.slice(info.position.index + 1).map((word) => word.value);
  if (info.name === "sort") return !args.some((value) => /^-[^-]*o/.test(value) || value.startsWith("--output"));
  if (info.name === "uniq") return args.filter((value) => !value.startsWith("-") || value === "-").length < 2;
  if (TEXT_FILTERS.has(info.name)) return true;
  return Boolean(info.search && GREPS.has(info.name) && info.search.fileOperands === 0);
}

// Whether a node's redirections write a file: any output redirection other
// than to /dev/null or a copy or close of a file descriptor.
function writesFile(node) {
  return node.some((token, at) => {
    if (token.type !== "redir" || !(token.value.startsWith(">") || token.value === "<>")) return false;
    const next = node[at + 1];
    if (token.value === ">&") return !token.inlineTarget && !(next?.type === "word" && /^(?:[0-9]+|-)$/.test(next.value));
    return !((token.value === ">" || token.value === ">>") && next?.type === "word" && next.value === "/dev/null");
  });
}

// Analyse one program (the command, a group, or a substitution inside it),
// adding the words that are not set aside to state.pool. <toTerminal> says
// whether the program's output reaches only the terminal: true for the
// command itself, and for a group or a substitution only when the node that
// carries it does (a substitution only when echo or printf prints it). A
// list-only search is set aside only when its own output reaches only the
// terminal, through text filters. Returns a reason when the command cannot be
// list-only.
function analyse(source, toTerminal, state, depth) {
  if (depth > 8) return "nested too deeply";
  const lexer = new Lexer(source);
  lexer.tokenize();
  if (lexer.error) return `unreadable: ${lexer.error}`;
  const { nodes, separators } = splitProgram(lexer.tokens);
  const infos = nodes.map(describe);
  for (let index = 0; index < nodes.length; index += 1) {
    const info = infos[index];
    if (writesFile(nodes[index])) return "writes a file";
    let terminal = toTerminal;
    for (let next = index + 1; terminal && next < nodes.length && (separators[next - 1] === "|" || separators[next - 1] === "|&"); next += 1) {
      if (!stdinFilter(infos[next])) terminal = false;
    }
    const tokens = nodes[index];
    for (const [at, token] of tokens.entries()) {
      if (typeof token.heredoc === "string" && /config|t3code-token/.test(token.heredoc)) {
        return "a here-document mentions config";
      }
      if (token.type === "group") {
        const reason = analyse(token.content, terminal && tokens[at - 1]?.type !== "redir", state, depth + 1);
        if (reason) return reason;
      }
      for (const sub of token.subs || []) {
        const reason = analyse(sub.content, terminal && sub.kind === "command" && PRINTERS.has(info.name), state, depth + 1);
        if (reason) return reason;
      }
    }
    if (info.search?.listOnly && terminal) continue;
    const words = tokens.filter((token) => token.type === "word");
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
