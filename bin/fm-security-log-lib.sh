#!/usr/bin/env bash
# fm-security-log-lib.sh - the single owner of the security log's place and row
# format. Source it; it defines functions only and changes no shell options.
#
# The log is <data>/security/log.md (<data> is FM_DATA_OVERRIDE, else
# <FM_HOME>/data): one Markdown table row per security event, appended at the
# end so the table stays the last thing in the file. A row has five cells:
#
#   | date | kind | what and where | caught by | done |
#
#   date            the local date of the event, YYYY-MM-DD; a script writes
#                   the day it found it.
#   kind            one of the kinds below.
#   what and where  the package, skill, server, page or credential, and the
#                   project, task or session it touched.
#   caught by       the check that caught it, or "missed" and how it was found.
#   done            what was done about it; "open" until someone acts.
#
# No cell ever holds a secret: name a credential by where it lives or what it
# opens, never its value, and a url by its scheme and host, never a path or
# query that could carry a key.
#
# Kinds:
#   advisory      a known vulnerability in a dependency (nightly scan).
#   malware       a known-malicious package version (nightly scan, first look).
#   first-look    a red flag from the first look before a new library.
#   install-block an install the age wait or the script block stopped.
#   review        a skill, MCP server, hook or prompt reviewed before use.
#   mcp-change    a remote MCP server's tools or instructions changed.
#   tripwire      a decoy credential was used.
#   injection     outside text tried to steer a worker.
#   credential    a credential found unused, exposed or over-broad.
#   incident      an outside incident, and whether it would have hit us.
#   drill         a planted-injection drill and its result.
#
# Writers append through fm_security_log_append (from a script) or
# bin/fm-security-log.sh (from a worker or firstmate), which create the file
# with its heading when it does not exist yet. People may edit a row's "done"
# cell by hand; writers only ever append.
#
# Functions:
#   fm_security_log_path
#       print the log's path.
#   fm_security_log_append <kind> <what> <caught> <done> [<date>]
#       append one row, dated <date> (YYYY-MM-DD) or today; a "|" in a cell is
#       escaped and a newline or other control character becomes a space. Returns 2 for an unknown kind,
#       an empty cell or a malformed date, 1 when the file cannot be written.
#   fm_security_log_rows_containing <text>
#       print every row whose text contains <text> (a fixed string), nothing
#       when the log does not exist.
#   fm_security_briefing_line <briefing> <heading> <line>
#       append <line> to the morning briefing file under <heading> (written
#       first when the file lacks it), unless the line's label, its text up to
#       and including the first ":**", is already in the file.
#   fm_security_briefing_append <briefing> <heading> <line>
#       the same, whatever the file already holds.

fm_security_log_path() {
  local data
  data=${FM_DATA_OVERRIDE:-${FM_HOME:?FM_HOME is not set}/data}
  printf '%s/security/log.md\n' "$data"
}

fm_security_log_cell() {
  local text=$1
  text=${text//[[:cntrl:]]/ }
  text=${text//|/\\|}
  printf '%s' "$text"
}

fm_security_log_append() {
  local kind=$1 what=${2:-} caught=${3:-} done=${4:-} day=${5:-} log dir tmp
  case "$kind" in
    advisory|malware|first-look|install-block|review|mcp-change|tripwire|injection|credential|incident|drill) ;;
    *) echo "fm-security-log: unknown kind '$kind'" >&2; return 2 ;;
  esac
  if [ -z "$what" ] || [ -z "$caught" ] || [ -z "$done" ]; then
    echo "fm-security-log: every cell needs text" >&2
    return 2
  fi
  if [ -z "$day" ]; then
    day=$(date +%F)
  elif ! [[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "fm-security-log: the date must be YYYY-MM-DD, not '$day'" >&2
    return 2
  fi
  log=$(fm_security_log_path) || return 1
  dir=${log%/*}
  mkdir -p "$dir" || return 1
  if [ ! -e "$log" ]; then
    # Write the heading to a private file, then link it into place: the link
    # either creates the whole file at once or fails because another writer
    # got there first, so no row can land above a half-written heading.
    tmp=$(mktemp "$dir/.log.XXXXXX") || return 1
    cat > "$tmp" <<'HEAD'
# Security log

One row per security event, newest last; the weekly rule review reads it, and a kind of miss seen twice becomes a proposed protocol change.
Columns, kinds and who writes rows: `bin/fm-security-log-lib.sh` in the FirstMate repository.
Edit only a row's "done" cell by hand.

| date | kind | what and where | caught by | done |
| --- | --- | --- | --- | --- |
HEAD
    ln "$tmp" "$log" 2>/dev/null || true
    rm -f "$tmp"
  fi
  printf '| %s | %s | %s | %s | %s |\n' "$day" "$kind" \
    "$(fm_security_log_cell "$what")" "$(fm_security_log_cell "$caught")" \
    "$(fm_security_log_cell "$done")" >> "$log" || return 1
}

fm_security_briefing_line() {
  local label
  label="${3%%:\*\**}:**"
  if [ -f "$1" ] && grep -qF -- "$label" "$1"; then return 0; fi
  fm_security_briefing_append "$@"
}

# fm_security_briefing_append <file> <heading> <text>: add <text> under
# <heading>, written once at the top of an empty file, whatever is there.
fm_security_briefing_append() {
  local file=$1 heading=$2 text=$3 lead=
  mkdir -p "${file%/*}" || return 1
  if [ ! -s "$file" ]; then
    lead="$heading"$'\n\n'
  else
    [ -z "$(tail -c1 "$file")" ] || lead=$'\n'
    grep -qF -- "$heading" "$file" || lead="$lead"$'\n'"$heading"$'\n\n'
  fi
  printf '%s%s\n' "$lead" "$text" >> "$file"
}

fm_security_log_rows_containing() {
  local log
  log=$(fm_security_log_path) || return 1
  [ -f "$log" ] || return 0
  grep -F -- "$1" "$log" | grep '^| ' || true
}
