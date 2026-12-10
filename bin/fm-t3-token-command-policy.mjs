#!/usr/bin/env node
// List-only exemption for the T3 credential guard (bin/fm-t3-main-pretool-check.sh):
// does a shell command the guard would refuse read this home's config folder
// only through searches that list file names or count matches?
//
// The guard asks this only when it is about to refuse. A search that lists or
// counts (grep, egrep or fgrep with -l, -L, -c or -q, or their long forms; rg
// with -l, -c, -q, --files-with-matches, --files-without-match, --count,
// --count-matches, --quiet or --files) prints file names and numbers, never a
// line of config/t3code-token, so it may name the credential, exclude it, or
// search the config folder recursively or by glob. The command is list-only
// when, after setting such searches aside, nothing else in it would be refused:
//   - the search's output goes only to a text filter (head, tail, sort, uniq,
//     wc, cut, tr, nl, column, or a grep that reads no file), never to xargs, a
//     loop, a shell or an interpreter that could open the names it lists;
//   - a search inside a command substitution counts only when echo or printf
//     prints that substitution;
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
const CONFIG_GLOB = /(^|[\s=(,])(\S*\/)?config\/[\]_A-Za-z0-9.~@%+:/{},*?[-]*[\]*?[]/;
const CONFIG_DIR = /(^|[\s=/])config\/?(\s|$)/;
const RECURSIVE_SEARCH = /(^|[\s;|&(`])((grep|egrep|fgrep)(\s[^;|&]*)?\s(-[A-Za-z0-9]*[rR][A-Za-z0-9]*|--recursive|--dereference-recursive|--directories=recurse|-d\s*recurse)|rg|ag)(\s|$)/;
const PRINTERS = new Set(["echo", "printf"]);
const TEXT_FILTERS = new Set(["head", "tail", "sort", "uniq", "wc", "cut", "tr", "nl", "column"]);
const GREPS = new Set(["grep", "egrep", "fgrep"]);

// Per tool: short options that list or count, short options that take an
// argument, long options that list or count, long options that take one, and
// long options never allowed in a list-only search.
const SEARCH_OPTIONS = {
  grep: {
    listShort: new Set(["l", "L", "c", "q"]),
    argShort: new Set(["A", "B", "C", "D", "d", "e", "f", "m"]),
    listLong: new Set(["files-with-matches", "files-without-match", "count", "quiet", "silent"]),
    argLong: new Set(["regexp", "file", "max-count", "context", "after-context", "before-context", "include", "exclude",
      "exclude-dir", "include-dir", "exclude-from", "devices", "directories", "binary-files", "label"]),
    refused: new Set(),
  },
  rg: {
    listShort: new Set(["l", "c", "q"]),
    argShort: new Set(["A", "B", "C", "E", "e", "f", "g", "j", "M", "m", "r", "t", "T", "d"]),
    listLong: new Set(["files-with-matches", "files-without-match", "count", "count-matches", "quiet", "files"]),
    argLong: new Set(["regexp", "file", "max-count", "context", "after-context", "before-context", "glob", "iglob", "type",
      "type-not", "type-add", "type-clear", "max-depth", "maxdepth", "threads", "encoding", "engine", "sort", "sortr",
      "replace", "path-separator", "field-match-separator", "field-context-separator", "max-filesize", "pre-glob",
      "ignore-file", "context-separator", "dfa-size-limit", "regex-size-limit", "max-columns", "colors",
      "hostname-bin", "hyperlink-format", "generate"]),
    refused: new Set(["pre"]),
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
      if (options.refused.has(name)) refused = true;
      if (options.listLong.has(name)) listOnly = true;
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

// The node's command, its search reading (when it is grep or rg), and its words.
function describe(node) {
  const position = commandPosition(node);
  const name = basename(position.command?.value);
  const tool = position.unresolvedWrapperOption ? "" : searchTool(name);
  const search = tool ? readSearch(tool, position.words, position.index + 1) : null;
  return { position, name, search };
}

function stdinFilter(info) {
  if (TEXT_FILTERS.has(info.name)) return true;
  return Boolean(info.search && GREPS.has(info.name) && info.search.fileOperands === 0);
}

// Analyse one program (the command, or a substitution inside it), adding the
// words that are not set aside to state.pool. Returns a reason when the
// command cannot be list-only.
function analyse(source, enclosing, state, depth) {
  if (depth > 8) return "nested too deeply";
  const lexer = new Lexer(source);
  lexer.tokenize();
  if (lexer.error) return `unreadable: ${lexer.error}`;
  const { nodes, separators } = splitProgram(lexer.tokens);
  const infos = nodes.map(describe);
  for (let index = 0; index < nodes.length; index += 1) {
    const info = infos[index];
    for (const token of nodes[index]) {
      if (typeof token.heredoc === "string" && /config|t3code-token/.test(token.heredoc)) {
        return "a here-document mentions config";
      }
      for (const sub of token.subs || []) {
        const reason = analyse(sub.content, sub.kind === "command" ? info.name : "", state, depth + 1);
        if (reason) return reason;
      }
    }
    let setAside = false;
    if (info.search?.listOnly && (enclosing === null || PRINTERS.has(enclosing))) {
      setAside = true;
      for (let next = index + 1; next < nodes.length && (separators[next - 1] === "|" || separators[next - 1] === "|&"); next += 1) {
        if (!stdinFilter(infos[next])) {
          setAside = false;
          break;
        }
      }
    }
    if (setAside) continue;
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
  const reason = analyse(command, null, state, 0);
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
