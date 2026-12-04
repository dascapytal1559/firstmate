#!/usr/bin/env bash
# fm-claude-local-lib.sh - read the imports of a home's CLAUDE.local.md.
#
# On a Claude primary, a home's CLAUDE.local.md loads its rule files and the
# supervision core with every request by importing them. This library is the
# one reader of those imports, for bin/fm-session-start.sh (which checks the
# file is complete before it prints the short summary) and
# bin/fm-startup-memory-budget.sh (which measures that always-loaded channel).
#
# An import is a line that starts with @ followed by a path; anything after the
# first blank on the line is ignored. The path is absolute, home-relative (~/),
# or relative to the folder holding CLAUDE.local.md, as Claude reads it. Claude
# also follows an @path inside a sentence; a home's CLAUDE.local.md never relies
# on that, so whole-line imports are the only ones counted here.
#
# Source it; it defines functions only. Bash 3.2 compatible.

# fm_claude_local_imports <file>: each import's path as written, one per line.
fm_claude_local_imports() {
  local line target
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in @?*) ;; *) continue ;; esac
    target=${line#@}
    target=${target%%[[:space:]]*}
    [ -z "$target" ] || printf '%s\n' "$target"
  done < "$1"
}

# fm_claude_local_import_path <import> <folder>: the import as a path, where
# <folder> is the one holding CLAUDE.local.md.
fm_claude_local_import_path() {
  # shellcheck disable=SC2088 # a literal ~/ prefix in the import, not a path to expand
  local home_prefix='~/'
  case "$1" in
    /*) printf '%s' "$1" ;;
    "$home_prefix"*) printf '%s/%s' "$HOME" "${1#"$home_prefix"}" ;;
    *) printf '%s/%s' "$2" "$1" ;;
  esac
}
