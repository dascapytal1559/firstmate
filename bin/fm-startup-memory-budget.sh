#!/usr/bin/env bash
# Read and account for the local startup-memory budget.
# Usage:
#   fm-startup-memory-budget.sh read
#   fm-startup-memory-budget.sh report
#   fm-startup-memory-budget.sh channels [--summary FILE]
#
# `read` prints the one validated effective budget from
# config/startup-memory-budget.  `report` prints the stable local estimate for
# data/captain.md, data/captain-shared.md, data/learnings.md, and the code
# root's shared preferences/crew.md and preferences/firstmate.md
# (FM_STARTUP_MEMORY_PREFERENCES), which every session start prints too,
# together; a preference file is labelled preferences/<name>.md. In a
# secondmate home, where data/captain-shared.md and those preference files are
# primary-owned and read-only, it adds
# exception=primary-owned-shared-files-alone-exceed-budget when they alone
# exceed the budget.
# Bootstrap owns default materialization; this command never creates or repairs
# configuration, so an absent, malformed, symlinked, hardlinked, or otherwise
# unsafe value is a concrete error rather than an inferred default.
#
# `channels` measures what each startup channel delivers against its ceiling:
#   channel=contract file=AGENTS.md bytes=N ceiling_bytes=32000 status=S
#     the code root's AGENTS.md, loaded by every harness. Codex cuts project
#     instructions at project_doc_max_bytes (32,768 bytes by default), so the
#     contract stays under 32,000 bytes.
#   channel=always-loaded file=CLAUDE.local.md chars=N ceiling_chars=22000 status=S
#     the code root's CLAUDE.local.md and every file it imports
#     (bin/fm-claude-local-lib.sh reads them), loaded with every Claude request;
#     one "import=<path> chars=N" line follows per import ("missing" for one
#     that does not exist). status=absent when the home has no CLAUDE.local.md,
#     so its rules ride the full session-start digest instead.
#   channel=per-brief chars=N ceiling_chars=18000 status=S
#     the standing text bin/fm-brief.sh adds to every ship and scout brief, as
#     bin/fm-brief-standing-lib.sh lists it: the code root's shared preferences
#     and the home's config/brief-include.md; one "part=<path> chars=N" line
#     follows per file that exists. 18,000 is a budget (about one more section above the
#     16,356 characters of 4 Dec 2026), not a harness limit.
#   channel=startup-summary chars=N target_chars=6000 ceiling_chars=9000 status=S
#     a saved copy of the session-start summary given with --summary FILE (- for
#     stdin); without it, status=not-measured, since only a session start
#     prints one (tests/fm-session-start.test.sh measures it at a realistic
#     fleet). status=over-target is above 6,000 but within the 9,000 ceiling.
# S is within, over, or as above. Characters are counted as UTF-8 characters
# when a UTF-8 locale exists, else as bytes, which never counts fewer.
# Exits 0 when every measured channel is within its ceiling, 1 when one is
# over (or an import is missing), 2 on a usage error or an unreadable file.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"

# shellcheck source=bin/fm-startup-memory-budget-lib.sh
. "$SCRIPT_DIR/fm-startup-memory-budget-lib.sh"
# shellcheck source=bin/fm-claude-local-lib.sh
. "$SCRIPT_DIR/fm-claude-local-lib.sh"
# shellcheck source=bin/fm-brief-standing-lib.sh
. "$SCRIPT_DIR/fm-brief-standing-lib.sh"

CONTRACT_CEILING_BYTES=32000
ALWAYS_LOADED_CEILING_CHARS=22000
PER_BRIEF_CEILING_CHARS=18000
SUMMARY_TARGET_CHARS=6000
SUMMARY_CEILING_CHARS=9000

usage() {
  sed -n '2,/^set -eu$/{/^set -eu$/d;s/^# \{0,1\}//;p;}' "$0"
}

print_error() {
  printf 'startup-memory-budget: %s\n' "$1" >&2
}

read_budget() {
  if ! fm_startup_memory_budget_read "$CONFIG" >/dev/null; then
    print_error "invalid config/$FM_STARTUP_MEMORY_BUDGET_FILE - $FM_STARTUP_MEMORY_BUDGET_ERROR"
    return 1
  fi
  printf '%s\n' "$FM_STARTUP_MEMORY_BUDGET_VALUE"
}

report() {
  local budget bytes tokens presence total=0 shared_tokens=0 role=primary
  if ! budget=$(read_budget); then
    return 2
  fi

  if [ -e "$FM_HOME/.fm-secondmate-home" ] || [ -L "$FM_HOME/.fm-secondmate-home" ]; then
    role=secondmate
  fi

  printf 'estimator=ceil(UTF-8 bytes / 3) conservative-local-estimate\n'
  printf 'role=%s\n' "$role"
  printf 'effective_budget_tokens=%s\n' "$budget"
  for file in captain.md captain-shared.md learnings.md; do
    if ! fm_startup_memory_measure_file "$DATA/$file" >/dev/null; then
      print_error "$FM_STARTUP_MEMORY_BUDGET_ERROR"
      return 2
    fi
    bytes=$FM_STARTUP_MEMORY_MEASURE_BYTES
    tokens=$FM_STARTUP_MEMORY_MEASURE_TOKENS
    presence=$FM_STARTUP_MEMORY_MEASURE_PRESENCE
    total=$((total + tokens))
    [ "$file" != captain-shared.md ] || shared_tokens=$((shared_tokens + tokens))
    printf 'file=data/%s bytes=%s estimated_tokens=%s status=%s\n' \
      "$file" "$bytes" "$tokens" "$presence"
  done
  for file in $FM_STARTUP_MEMORY_PREFERENCES; do
    if ! fm_startup_memory_measure_file "$FM_ROOT/preferences/$file.md" >/dev/null; then
      print_error "$FM_STARTUP_MEMORY_BUDGET_ERROR"
      return 2
    fi
    total=$((total + FM_STARTUP_MEMORY_MEASURE_TOKENS))
    shared_tokens=$((shared_tokens + FM_STARTUP_MEMORY_MEASURE_TOKENS))
    printf 'file=preferences/%s.md bytes=%s estimated_tokens=%s status=%s\n' \
      "$file" "$FM_STARTUP_MEMORY_MEASURE_BYTES" "$FM_STARTUP_MEMORY_MEASURE_TOKENS" "$FM_STARTUP_MEMORY_MEASURE_PRESENCE"
  done
  printf 'total_estimated_tokens=%s\n' "$total"
  if fm_startup_memory_decimal_le "$total" "$budget"; then
    printf 'budget_status=within-budget\n'
  else
    printf 'budget_status=over-budget\n'
  fi
  if [ "$role" = secondmate ] \
    && ! fm_startup_memory_decimal_le "$shared_tokens" "$budget"; then
    printf 'exception=primary-owned-shared-files-alone-exceed-budget\n'
  fi
}

# The UTF-8 locale this host has, or empty.
utf8_locale() {
  local name
  for name in C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
    if [ "$(LC_ALL=$name printf '%s' 'é' 2>/dev/null | LC_ALL=$name wc -m 2>/dev/null | tr -d ' ')" = 1 ]; then
      printf '%s' "$name"
      return 0
    fi
  done
}

# Characters in <file> (- for stdin), or bytes without a UTF-8 locale.
count_chars() {  # <file>
  local n flag=-c
  [ -z "$CHAR_LOCALE" ] || flag=-m
  if [ "$1" = - ]; then
    n=$(LC_ALL=${CHAR_LOCALE:-C} wc "$flag") || return 1
  else
    n=$(LC_ALL=${CHAR_LOCALE:-C} wc "$flag" < "$1") || return 1
  fi
  printf '%s' "$n" | tr -d ' '
}

within() {  # <n> <ceiling>
  if [ "$1" -le "$2" ]; then printf within; else printf over; fi
}

channels() {
  local summary='' contract="$FM_ROOT/AGENTS.md" local_file="$FM_ROOT/CLAUDE.local.md"
  local n status total target path imports parts label over=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --summary)
        [ "$#" -ge 2 ] && [ -n "$2" ] || { usage >&2; return 2; }
        summary=$2
        shift 2
        ;;
      *) usage >&2; return 2 ;;
    esac
  done
  CHAR_LOCALE=$(utf8_locale)

  [ -f "$contract" ] || { print_error "no AGENTS.md in $FM_ROOT"; return 2; }
  n=$(wc -c < "$contract" | tr -d ' ')
  status=$(within "$n" "$CONTRACT_CEILING_BYTES")
  [ "$status" = within ] || over=1
  printf 'channel=contract file=AGENTS.md bytes=%s ceiling_bytes=%s status=%s\n' "$n" "$CONTRACT_CEILING_BYTES" "$status"

  if [ -f "$local_file" ]; then
    total=$(count_chars "$local_file") || { print_error "could not read CLAUDE.local.md"; return 2; }
    imports=''
    while IFS= read -r target; do
      [ -n "$target" ] || continue
      path=$(fm_claude_local_import_path "$target" "$FM_ROOT")
      if [ -f "$path" ]; then
        n=$(count_chars "$path") || { print_error "could not read $target"; return 2; }
        total=$((total + n))
        imports="${imports}import=$target chars=$n
"
      else
        over=1
        imports="${imports}import=$target missing
"
      fi
    done <<EOF
$(fm_claude_local_imports "$local_file")
EOF
    status=$(within "$total" "$ALWAYS_LOADED_CEILING_CHARS")
    [ "$status" = within ] || over=1
    printf 'channel=always-loaded file=CLAUDE.local.md chars=%s ceiling_chars=%s status=%s\n' \
      "$total" "$ALWAYS_LOADED_CEILING_CHARS" "$status"
    printf '%s' "$imports"
  else
    printf 'channel=always-loaded file=CLAUDE.local.md chars=0 ceiling_chars=%s status=absent\n' "$ALWAYS_LOADED_CEILING_CHARS"
  fi

  total=0
  parts=''
  while IFS= read -r path; do
    [ -f "$path" ] || continue
    case "$path" in
      "$CONFIG"/*) label="config/${path#"$CONFIG"/}" ;;
      *) label=${path#"$FM_ROOT"/} ;;
    esac
    n=$(count_chars "$path") || { print_error "could not read $label"; return 2; }
    total=$((total + n))
    parts="${parts}part=$label chars=$n
"
  done <<EOF
$(fm_brief_preference_files "$FM_ROOT")
$(fm_brief_include_file "$CONFIG")
EOF
  status=$(within "$total" "$PER_BRIEF_CEILING_CHARS")
  [ "$status" = within ] || over=1
  printf 'channel=per-brief chars=%s ceiling_chars=%s status=%s\n' "$total" "$PER_BRIEF_CEILING_CHARS" "$status"
  printf '%s' "$parts"

  if [ -z "$summary" ]; then
    printf 'channel=startup-summary target_chars=%s ceiling_chars=%s status=not-measured\n' \
      "$SUMMARY_TARGET_CHARS" "$SUMMARY_CEILING_CHARS"
  else
    [ "$summary" = - ] || [ -f "$summary" ] || { print_error "no summary file at $summary"; return 2; }
    n=$(count_chars "$summary") || { print_error "could not read the summary"; return 2; }
    if [ "$n" -gt "$SUMMARY_CEILING_CHARS" ]; then
      status=over
      over=1
    elif [ "$n" -gt "$SUMMARY_TARGET_CHARS" ]; then
      status='over-target'
    else
      status=within
    fi
    printf 'channel=startup-summary chars=%s target_chars=%s ceiling_chars=%s status=%s\n' \
      "$n" "$SUMMARY_TARGET_CHARS" "$SUMMARY_CEILING_CHARS" "$status"
  fi
  return "$over"
}

case "${1:-}" in
  channels)
    shift
    channels "$@"
    ;;
  read)
    [ "$#" -eq 1 ] || { usage >&2; exit 2; }
    read_budget
    ;;
  report)
    [ "$#" -eq 1 ] || { usage >&2; exit 2; }
    report
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
