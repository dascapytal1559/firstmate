#!/usr/bin/env node
// List-only exemption for the T3 credential guard (bin/fm-t3-main-pretool-check.sh):
// is a shell command the guard would refuse exactly one search that lists file
// names or counts matches?
//
// The guard asks this only when it is about to refuse. The command is
// list-only when it is, in full:
//   - one grep, egrep, fgrep or rg, named as a bare word in command position
//     (no path, assignment or wrapper before it), with a list or count option
//     (grep -l, -L, -c or -q, or their long forms; rg -l, -c, -q,
//     --files-with-matches, --files-without-match, --count, --count-matches,
//     --quiet or --files) and no option outside SEARCH_OPTIONS below;
//   - optionally followed by one pipe to exactly `wc -l` or `head -<n>`;
//   - every word literal text (no expansion of any kind, and no glob or brace
//     that could expand to an option), no group, substitution or
//     here-document, and no redirection but output to /dev/null and copies or
//     closes of a file descriptor.
// Such a search prints file names and numbers, never a line of
// config/t3code-token. Anything else is not list-only, and the guard's
// ordinary refusal stands.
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

const SEARCHES = new Set(["grep", "egrep", "fgrep", "rg"]);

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

// Whether a search's options list or count and every one is allowlisted.
function listsOnly(tool, words) {
  const options = SEARCH_OPTIONS[tool === "rg" ? "rg" : "grep"];
  let lists = false;
  for (let index = 1; index < words.length; index += 1) {
    const value = words[index];
    if (value === "--") break;
    if (!value.startsWith("-") || value === "-") continue;
    if (value.startsWith("--")) {
      const equals = value.indexOf("=");
      const name = value.slice(2, equals === -1 ? undefined : equals);
      if (options.listLong.has(name) && equals === -1) lists = true;
      else if (options.argLong.has(name)) index += equals === -1 ? 1 : 0;
      else if (!(options.plainLong.has(name) && equals === -1)) return false;
      continue;
    }
    for (let offset = 1; offset < value.length; offset += 1) {
      const option = value[offset];
      if (options.listShort.has(option)) lists = true;
      else if (options.argShort.has(option)) {
        if (offset + 1 === value.length) index += 1;
        break;
      } else if (!options.plainShort.has(option)) return false;
    }
  }
  return lists;
}

// The node's words when it holds only literal words and harmless
// redirections, else null.
function plainWords(node) {
  const words = [];
  for (let at = 0; at < node.length; at += 1) {
    const token = node[at];
    if (token.type === "redir") {
      const next = node[at + 1];
      if (token.value === ">&" && (token.inlineTarget || (next?.type === "word" && /^(?:[0-9]+|-)$/.test(next.value)))) {
        if (!token.inlineTarget) at += 1;
        continue;
      }
      if ((token.value === ">" || token.value === ">>") && next?.type === "word" && next.value === "/dev/null") {
        at += 1;
        continue;
      }
      return null;
    }
    if (token.type !== "word" || !token.literal || token.subs?.length || typeof token.heredoc === "string") return null;
    if (token.unquotedExpansion && /^[-*?[{]/.test(token.value)) return null;
    words.push(token.value);
  }
  return words;
}

export function decide(command) {
  const lexer = new Lexer(command);
  lexer.tokenize();
  if (lexer.error) return { listOnly: false, reason: `unreadable: ${lexer.error}` };
  const { nodes, separators } = splitProgram(lexer.tokens);
  if (nodes.length < 1 || nodes.length > 2) return { listOnly: false, reason: "not one search" };
  if (nodes.length === 2 && separators[0] !== "|") return { listOnly: false, reason: "not one search" };
  const position = commandPosition(nodes[0]);
  const words = plainWords(nodes[0]);
  if (!words || position.index !== 0 || position.unresolvedWrapperOption || !SEARCHES.has(words[0])) {
    return { listOnly: false, reason: "not one plain search" };
  }
  if (!listsOnly(words[0], words)) return { listOnly: false, reason: "the search can print lines" };
  if (nodes.length === 2) {
    const after = plainWords(nodes[1]);
    const exact = after && after.length === 2 && nodes[1].length === 2
      && ((after[0] === "wc" && after[1] === "-l") || (after[0] === "head" && /^-[0-9]+$/.test(after[1])));
    if (!exact) return { listOnly: false, reason: "its output goes on to more than wc -l or head -<n>" };
  }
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
