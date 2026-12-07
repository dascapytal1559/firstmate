#!/usr/bin/env bash
# fm-switch-on-lib.sh - single owner of a ship's switch-ons: the rule-file
# changes its work needs switched on, which the worker cannot make itself
# because those files are not in its copy. It owns the ready report's
# declaration, the proposal file format, what "applied" means, the landing
# gate, and the worker's instructions.
#
# Why: a worker proposes such a change as text under data/<task>/private/ and
# firstmate applies it when the work lands. Nothing made the landing wait for
# that, so approved work landed with its proposals still unapplied, and later
# turns kept following the old rule text. Every ship ready report therefore
# names its switch-ons, `none` included, so an unwritten one cannot slip past,
# and every landing path refuses while one it names is unapplied, so nothing
# lands half done.
#
# Declaration: one `[switch-ons=<value>]` tag before the ready line's first
# colon, beside its time tag, so the note every other reader parses is
# unchanged:
#   done [at=<epoch>] [switch-ons=none]: ready in branch <branch> at <commit>
#   done [at=<epoch>] [switch-ons=captain-rules.md,crew.md]: PR <url> checks green
# <value> is `none`, or a comma-separated list of distinct file names in
# data/<task-id>/private/, each `[A-Za-z0-9][A-Za-z0-9._-]*`. A ready report
# with no tag, a repeated or malformed tag, a named file that is missing or
# malformed, a target the task's own project tracks (that change belongs on
# the worker's branch, where it lands with the work), or a proposal file in
# that folder that the tag does not name is not ready.
#
# Proposal file, one per switch-on:
#   target: <rule file: relative to the firstmate home, absolute, or ~/...>
#   label: <its registry label>
#   --- present
#   <the exact text the target contains once applied>
#   --- absent
#   <the exact text the target no longer contains once applied>
#   --- registry
#   <the proposed registry row, for firstmate to apply>
#   --- log
#   <the proposed log entry, for firstmate to apply>
# The two fields come first, each once; blank lines between them are ignored.
# Each block runs to the next block line or the end, appears at most once, and
# is non-empty; at least one of present and absent is given (a retirement has
# only absent), and the absent text is never part of the present text. The registry and log blocks are carried for firstmate and not
# read by the gate. Text is compared with every run of whitespace read as one
# space, so line wrapping does not matter. A file whose first non-blank line is
# a `target:` or `label:` field is a proposal file; anything else in the folder
# is ignored.
#
# Applied: the target exists, contains the present text and not the absent
# text, and the home's switch-on check, when the home has one, passes.
# The home check is the optional local, gitignored executable
# config/switch-on-check: it gets one `<label>\t<target path>\t<present|retired>`
# line per switch-on on standard input, with FM_HOME set and the home as its
# working directory, and confirms what only the home can (in the captain's
# home: the registry row, the log entry naming the label, and the rule intake
# check). Exit 0 passes; exit 3 with one line per unapplied item on standard
# output refuses; anything else is a check that could not run, which refuses
# too. A home that keeps a rules runbook (.agents/skills/captain-rules/SKILL.md)
# but has no executable check refuses every switch-on, so the gate never quietly
# drops to the text test alone. A ready report of `none` needs no check.
#
# Functions:
#   fm_switch_on_tag <line> <out-var>
#       0 and the tag's value; 1 when the line has no tag; 2 when it is
#       repeated or unterminated.
#   fm_switch_on_items <line> <task-id> [<project>]
#       0 printing each declared file name, one per line (nothing for none);
#       1 printing why the declaration is not ready.
#   fm_switch_on_unapplied <task-id> <name>...
#       0 when every named switch-on is applied; else 1 printing one line per
#       unapplied item.
#   fm_switch_on_landing_gate <task-id> <ready-line> <project> <retry-command>
#       the landing gate: 0 when the ready report declares its switch-ons and
#       each is applied; else 1 printing the refusal, which names every
#       unapplied item and the command to run again.
#   fm_switch_on_newest_tag <status-file>
#       print ` [switch-ons=<value>]` from the task's newest done line, or
#       nothing; a reader that asks the gate about a ready line it composes
#       carries the worker's declaration this way.
#   fm_switch_on_dod_block <task-id>
#       the worker's instructions, closing every ship Definition of done.
# Callers: bin/fm-dod-lib.sh (ready acceptance, the brief), bin/fm-merge-local.sh,
# bin/fm-pr-merge.sh and bin/fm-reviewed-line.sh (landing), bin/fm-pr-check.sh
# and bin/fm-review-check.sh (the ready line they compose).
# Sourced only through bin/fm-dod-lib.sh, whose status-line readers it uses.
# Requires awk and git. Safe under Bash 3.2.

_FM_SWITCH_ON_LIB_DIR="$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "${d:-/}" && pwd)"

fm_switch_on_dir() {  # <task-id>
  printf '%s/%s/private\n' "${FM_DATA_OVERRIDE:-${FM_HOME:-}/data}" "$1"
}

fm_switch_on_home_check() {
  printf '%s/switch-on-check\n' "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}"
}

# Internals carry a reserved prefix: bash locals are dynamically scoped, so a
# plain name here would shadow the caller's out-var of the same name.
fm_switch_on_tag() {  # <line> <out-var>
  local __fm_so_head __fm_so_rest
  printf -v "$2" '%s' ''
  _fm_status_unstamped "$1" __fm_so_head
  case "$__fm_so_head" in *:*) __fm_so_head=${__fm_so_head%%:*} ;; *) return 1 ;; esac
  case "$__fm_so_head" in *'[switch-ons='*) ;; *) return 1 ;; esac
  __fm_so_rest=${__fm_so_head#*\[switch-ons=}
  case "$__fm_so_rest" in *\]*) ;; *) return 2 ;; esac
  case "${__fm_so_rest#*\]}" in *'[switch-ons='*) return 2 ;; esac
  printf -v "$2" '%s' "${__fm_so_rest%%\]*}"
}

# Parse one proposal file into FM_SWITCH_ON_TARGET, FM_SWITCH_ON_LABEL,
# FM_SWITCH_ON_PRESENT and FM_SWITCH_ON_ABSENT (whitespace-normalized), or
# return 1 with the problem in FM_SWITCH_ON_ERROR. It runs in the caller's
# shell, so call it outside a command substitution.
fm_switch_on_parse() {  # <file>
  local out key value
  FM_SWITCH_ON_TARGET='' FM_SWITCH_ON_LABEL='' FM_SWITCH_ON_PRESENT='' FM_SWITCH_ON_ABSENT='' FM_SWITCH_ON_ERROR=''
  if [ ! -f "$1" ] || [ -L "$1" ] || [ ! -r "$1" ]; then
    FM_SWITCH_ON_ERROR="it is missing, unreadable, or not a plain file"
    return 1
  fi
  out=$(awk '
    function norm(s) { gsub(/[[:space:]]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
    function fail(m) { err = m; exit }
    { sub(/\r$/, "") }
    /^--- / {
      name = substr($0, 5)
      if (name != "present" && name != "absent" && name != "registry" && name != "log") fail("line " NR " starts an unknown block \"" $0 "\"")
      if (seen[name]++) fail("the " name " block appears twice")
      blk = name; has[name] = 1; next
    }
    blk == "" {
      if ($0 ~ /^[[:space:]]*$/) next
      if (match($0, /^[a-z]+:/)) {
        k = substr($0, 1, RLENGTH - 1); v = norm(substr($0, RLENGTH + 1))
        if (k != "target" && k != "label") fail("line " NR " has the unknown field " k)
        if (field[k]++) fail("the " k " field appears twice")
        val[k] = v; next
      }
      fail("line " NR " is neither a field nor a block")
    }
    { text[blk] = text[blk] " " $0 }
    END {
      if (err != "") { print "error\t" err; exit }
      print "target\t" val["target"]; print "label\t" val["label"]
      for (b in has) { t = norm(text[b]); if (t == "") { print "error\tthe " b " block is empty"; exit } }
      if (!has["present"] && !has["absent"]) { print "error\tit has neither a present nor an absent block"; exit }
      print "present\t" norm(text["present"]); print "absent\t" norm(text["absent"])
    }' "$1") || { FM_SWITCH_ON_ERROR="it could not be read"; return 1; }
  while IFS=$'\t' read -r key value; do
    case "$key" in
      error) FM_SWITCH_ON_ERROR="$value"; return 1 ;;
      target) FM_SWITCH_ON_TARGET=$value ;;
      label) FM_SWITCH_ON_LABEL=$value ;;
      present) FM_SWITCH_ON_PRESENT=$value ;;
      absent) FM_SWITCH_ON_ABSENT=$value ;;
    esac
  done <<EOF
$out
EOF
  [ -n "$FM_SWITCH_ON_TARGET" ] || { FM_SWITCH_ON_ERROR="it names no target"; return 1; }
  case "$FM_SWITCH_ON_LABEL" in
    '') FM_SWITCH_ON_ERROR="it names no label"; return 1 ;;
    *[!A-Za-z0-9._:-]*) FM_SWITCH_ON_ERROR="its label '$FM_SWITCH_ON_LABEL' is not one registry label"; return 1 ;;
  esac
  case "/$FM_SWITCH_ON_TARGET/" in
    */../*) FM_SWITCH_ON_ERROR="its target '$FM_SWITCH_ON_TARGET' climbs out with .."; return 1 ;;
  esac
  case "$FM_SWITCH_ON_PRESENT" in
    *"$FM_SWITCH_ON_ABSENT"*)
      [ -z "$FM_SWITCH_ON_ABSENT" ] || {
        FM_SWITCH_ON_ERROR="its absent text is part of its present text, so it could never be applied; quote only the words that go"
        return 1
      }
      ;;
  esac
}

# The target as a path: absolute, under the user's home for ~/, else under the
# firstmate home.
fm_switch_on_target_path() {  # <target>
  case "$1" in
    /*) printf '%s\n' "$1" ;;
    \~/*) printf '%s/%s\n' "$HOME" "${1#\~/}" ;;
    *) printf '%s/%s\n' "${FM_HOME:-.}" "$1" ;;
  esac
}

# 0 when <path> lies in <project>'s working tree and that project tracks it.
_fm_switch_on_tracked_by() {  # <project> <path>
  local project dir rel
  [ -n "$1" ] && [ -d "$1" ] || return 1
  project=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  dir=$(cd "$(dirname "$2")" 2>/dev/null && pwd -P) || return 1
  case "$dir/" in "$project/"*) ;; *) return 1 ;; esac
  rel=${dir#"$project"}
  rel=${rel#/}
  rel=${rel:+$rel/}$(basename "$2")
  git -C "$project" ls-files --error-unmatch -- "$rel" >/dev/null 2>&1
}

fm_switch_on_items() {  # <line> <task-id> [<project>]
  local line=$1 id=$2 project=${3:-} value rc=0 dir name rest seen=',' file first
  local -a names=()
  fm_switch_on_tag "$line" value || rc=$?
  dir=$(fm_switch_on_dir "$id")
  case "$rc" in
    0) ;;
    1)
      printf '%s\n' "the ready report does not declare its switch-ons; append it again with \`[switch-ons=none]\` before its colon when the work proposes no rule-file change outside its copy, or \`[switch-ons=<file>,...]\` naming each proposal file in $dir"
      return 1
      ;;
    *)
      printf '%s\n' "the ready report's switch-ons tag is repeated or unterminated; append it again with one \`[switch-ons=...]\` tag before its colon"
      return 1
      ;;
  esac
  if [ "$value" != none ]; then
    rest=$value
    while :; do
      name=${rest%%,*}
      case "$name" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*|none)
          printf '%s\n' "the ready report's switch-ons tag '$value' is not none or a comma-separated list of file names in $dir"
          return 1
          ;;
      esac
      case "$seen" in
        *",$name,"*)
          printf '%s\n' "the ready report's switch-ons tag names $name twice"
          return 1
          ;;
      esac
      seen="$seen$name,"
      names+=("$name")
      [ "$rest" != "$name" ] || break
      rest=${rest#*,}
    done
  fi
  for name in ${names[@]+"${names[@]}"}; do
    if ! fm_switch_on_parse "$dir/$name"; then
      printf '%s\n' "switch-on $dir/$name is not a proposal file: $FM_SWITCH_ON_ERROR"
      return 1
    fi
    if _fm_switch_on_tracked_by "$project" "$(fm_switch_on_target_path "$FM_SWITCH_ON_TARGET")"; then
      printf '%s\n' "switch-on $name targets $FM_SWITCH_ON_TARGET, which this task's project tracks; change it on the task's branch, where it lands with the work, and drop it from the tag"
      return 1
    fi
  done
  if [ -d "$dir" ]; then
    for file in "$dir"/*; do
      [ -f "$file" ] && [ ! -L "$file" ] || continue
      first=$(awk '{ sub(/\r$/, "") } /^[[:space:]]*$/ { next } { print; exit }' "$file" 2>/dev/null) || continue
      case "$first" in target:*|label:*) ;; *) continue ;; esac
      case "$seen" in
        *",$(basename "$file"),"*) ;;
        *)
          printf '%s\n' "proposal file $file is not named in the ready report's switch-ons tag; add it, or remove the file if the work no longer proposes it"
          return 1
          ;;
      esac
    done
  fi
  for name in ${names[@]+"${names[@]}"}; do printf '%s\n' "$name"; done
}

# 0 when <haystack-file>, whitespace-normalized, contains <needle>.
_fm_switch_on_contains() {  # <file> <normalized-needle>
  FM_SWITCH_ON_NEEDLE=$2 awk '
    BEGIN { needle = ENVIRON["FM_SWITCH_ON_NEEDLE"] }
    { gsub(/[[:space:]]+/, " "); doc = doc " " $0 }
    END { gsub(/[[:space:]]+/, " ", doc); exit (index(doc, needle) ? 0 : 1) }' "$1"
}

fm_switch_on_unapplied() {  # <task-id> <name>...
  local id=$1 dir name path check rc out lines='' tsv='' kind
  shift
  [ "$#" -gt 0 ] || return 0
  dir=$(fm_switch_on_dir "$id")
  for name in "$@"; do
    if ! fm_switch_on_parse "$dir/$name"; then
      lines="$lines$name: $FM_SWITCH_ON_ERROR
"
      continue
    fi
    path=$(fm_switch_on_target_path "$FM_SWITCH_ON_TARGET")
    kind=retired
    [ -z "$FM_SWITCH_ON_PRESENT" ] || kind=present
    tsv="$tsv$FM_SWITCH_ON_LABEL	$path	$kind
"
    if [ ! -f "$path" ] || [ ! -r "$path" ]; then
      lines="$lines$name: its target $FM_SWITCH_ON_TARGET does not exist
"
      continue
    fi
    if [ -n "$FM_SWITCH_ON_PRESENT" ] && ! _fm_switch_on_contains "$path" "$FM_SWITCH_ON_PRESENT"; then
      lines="$lines$name: $FM_SWITCH_ON_TARGET does not contain its present text yet (if the intake reworded it, put the applied wording in the proposal)
"
    fi
    if [ -n "$FM_SWITCH_ON_ABSENT" ] && _fm_switch_on_contains "$path" "$FM_SWITCH_ON_ABSENT"; then
      lines="$lines$name: $FM_SWITCH_ON_TARGET still contains its absent text
"
    fi
  done
  check=$(fm_switch_on_home_check)
  if [ -n "$tsv" ]; then
    if [ -f "$check" ] && [ -x "$check" ]; then
      rc=0
      out=$(cd "${FM_HOME:-.}" && printf '%s' "$tsv" | FM_HOME=${FM_HOME:-} "$check" 2>&1) || rc=$?
      case "$rc" in
        0) ;;
        3)
          [ -n "$out" ] || out="the home switch-on check $check refused without naming an item"
          lines="$lines$out
"
          ;;
        *) lines="${lines}the home's switch-on check $check could not run (exit $rc): $(printf '%s' "$out" | head -n 1)
" ;;
      esac
    elif [ -f "${FM_HOME:-.}/.agents/skills/captain-rules/SKILL.md" ]; then
      lines="${lines}this home keeps a rules runbook but no executable $check to confirm each switch-on's registry row, log entry and intake check
"
    fi
  fi
  [ -n "$lines" ] || return 0
  printf '%s' "$lines"
  return 1
}

fm_switch_on_landing_gate() {  # <task-id> <ready-line> <project> <retry-command>
  local id=$1 line=$2 project=$3 retry=$4 items why
  local -a names=()
  if ! items=$(fm_switch_on_items "$line" "$id" "$project"); then
    printf '%s\n' "task $id is not ready: $items"
    return 1
  fi
  [ -n "$items" ] || return 0
  while IFS= read -r why; do
    [ -z "$why" ] || names+=("$why")
  done <<EOF
$items
EOF
  why=$(fm_switch_on_unapplied "$id" "${names[@]}") && return 0
  printf '%s\n' "task $id names switch-ons that are not applied; apply each through the rules intake in this turn, then run again: $retry"
  printf '%s\n' "$why" | sed 's/^/  - /'
  return 1
}

fm_switch_on_newest_tag() {  # <status-file>
  local line value
  line=$(fm_dod_local_newest_ready "$1") || return 0
  fm_switch_on_tag "$line" value || return 0
  printf ' [switch-ons=%s]' "$value"
}

fm_switch_on_dod_block() {  # <task-id>
  local dir
  dir=$(fm_switch_on_dir "$1")
  cat <<EOF

## Switch-ons
Every ready report in this Definition of done carries its switch-ons tag before the colon, and a ready report without it is not accepted: \`[switch-ons=none]\` when the work proposes no change to a rule file outside your copy (\`$_FM_SWITCH_ON_LIB_DIR/fm-rule-pretool-check.sh --rule-files\` lists the rule files).
Such a file is not in your copy, so propose each change as one file in \`$dir/\` and list the file names, comma-separated: \`[switch-ons=captain-rules.md,captain-t3code.md]\`.
Each file opens with \`target: <the rule file, relative to the firstmate home or from ~/>\` and \`label: <its registry label>\`, then a \`--- present\` block holding the exact text the file contains once applied and, for a rewording or a removal, an \`--- absent\` block holding the text it no longer contains; optional \`--- registry\` and \`--- log\` blocks carry the registry row and log entry you propose.
A rule file your own copy tracks is changed on your branch instead, and is not a switch-on.
Firstmate applies every switch-on before it lands the work, and the landing is refused until each one is in place.
EOF
}
