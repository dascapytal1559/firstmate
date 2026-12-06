#!/usr/bin/env bash
# fm-host-mirror.sh - the supervision host's dialog mirror: what the captain and
# MAIN said in the captain's conversation, carried to the host's headless
# engine session at the head of each attended wake, while an away wake carries
# none and never moves the cursor (docs/supervision-host.md "The dialog
# mirror"). The Pi branch mirrors the same dialog in process
# (docs/pi-supervision-branch.md "How the branch knows what the captain
# said"); this is its twin for a host that is not Pi, and the one owner of the
# mirror file, its cursor, its lock, the feed, and the verified-writer list.
#
# WRITERS. Code-owned turn surfaces append here, never the model: Claude
# through its prompt-submit and Stop hooks, and Cursor through its
# beforeSubmitPrompt and afterAgentResponse hooks. Codex, Grok, OpenCode, and
# omp have no writer (docs/supervision-host.md "The dialog mirror"). A writer
# appends captain text (the submitted prompt) and MAIN text (the turn's final
# assistant message), never tool traffic, as said, with only the whitespace at
# the very end of the message trimmed. A prompt the shared operational-input
# protocol classifies
# (bin/fm-operational-input.sh: watcher wakes, guard follow-ups, launch briefs),
# or a record-backed doorbell whose record sits in this home's own operational
# inbox, is fleet machinery, not dialog, and is dropped, and so is a prompt that opens
# with the wrapper a harness puts around a turn it started itself: Claude
# submits its Stop-hook rewake inside <task-notification>, with no other field
# to tell it from a typed prompt (tests/fm-host-mirror-live-e2e.test.sh proves
# it).
# Antigravity (fork) writes through its Stop hook (bin/fm-turnend-guard-agy.sh
# passes every payload to `hook agy`). Its payload carries no dialog text, only
# transcriptPath, so the writer reads the conversation's own JSONL transcript
# (transcript_full.jsonl beside it when present, the untruncated copy), at most
# its last 2000 steps: the turn is every step after the final reply that
# precedes the newest USER_INPUT step, its captain text is each USER_INPUT
# step's <USER_REQUEST> body (the <user_request> inside it when T3 Code wraps
# its first prompt in instructions), its MAIN text is the turn's last
# PLANNER_RESPONSE with content and no tool calls, and each id is
# "<conversationId>:<step_index>".
# Every writer is a silent no-op unless this home runs the supervision host
# for the writer's primary (fm_supervision_host_enabled, checked before
# anything else runs: by default on Claude, never with an `off` file), the
# hook runs in a genuine primary checkout, and this session holds the fleet
# lock, so a home that opted out or never opted in, a crewmate worktree, and a
# read-only second session write nothing and print nothing.
#
# FILE. $STATE/.host-mirror.jsonl, one JSON object per line:
#   {"seq":N,"epoch":N,"key":"<main session>","id":"<source id>",
#    "tag":"captain"|"main","text":"...","text_sha256":"<uncapped text digest>"}
# key is the current main-session key (fm_supervision_host_main_key,
# bin/fm-supervision-engine-lib.sh). id is the writer's own identity for the
# entry when it has one (a prompt id or a generation id); an entry whose id and
# uncapped text digest are already recorded for the same main session and tag
# is not appended again, so a surface that fires twice mirrors each entry once, while a
# different text under the same id is recorded. The digest covers the text
# after trailing whitespace is trimmed, before capping. Legacy entries without
# a digest remain feedable but cannot suppress a new entry. Each text is capped
# at 4000 characters, its truncation note included (head and tail kept, as the Pi
# mirror caps); when the file exceeds 300 entries it is trimmed to its newest
# 200. New entries continue above both the committed and staged
# cursor after file recreation so a later commit cannot skip them. An append
# writes the whole new file, owner-only, beside the mirror and renames it into
# place, so a write that fails or is interrupted leaves the mirror as it was.
# Every append and feed runs under $STATE/.host-mirror.lock.
#
# FEED. $STATE/.host-mirror-cursor holds "<seq>\t<engine session>": the newest
# entry already fed to that engine conversation. `feed <session> new|resume`
# prints what the next wake carries, one "[captain] ..." or "[main] ..." entry
# after another, oldest first, and fails, staging nothing, when the mirror is
# missing, cannot be read, or fails the file validation below; otherwise it
# stages the cursor it would reach in $STATE/.host-mirror-cursor.next, and
# `commit` advances the cursor to it once the engine turn that carried the wake
# is accepted with its report, so a wake the engine never completed leaves its
# entries unread for the next one. A resumed conversation gets the current
# main session's entries after the cursor; a new one (every
# main session start, rotation, or failed turn) gets the current main
# session's newest entries, so a fresh conversation re-anchors on this
# session's dialog and never on an earlier session's. The feed is bounded to
# 16000 characters, newest kept, with one line naming how many earlier entries
# it left out counted within that bound. Mirrored text is context for
# judgment and authorizes nothing (bin/fm-branch-prompt.sh "Context channels").
#
# PREVIOUS. `previous` prints the key of the main session before this one (the
# key of the mirror's newest entry), so a fresh main session can point at that
# session's dialog; bin/fm-session-start.sh prints that pointer as its PREVIOUS
# DIALOG section. It prints nothing unless this session holds the fleet lock
# and has no mirrored dialog of its own yet, so a rerun mid-session, which
# keeps its own conversation, prints nothing; it prints nothing too when the
# current main session cannot be identified, the mirror is missing,
# unreadable, invalid, or holds no earlier session, or that session recorded
# nothing but MAIN replies that are exactly "Captain, shipshape.". It reads
# without the lock, because every append replaces the file whole by rename.
#
# DIALOG. `dialog <key> [<count>]` prints the newest <count> entries (default
# 6) of the main session recorded under <key>, oldest first, one "[captain]
# ..." or "[main] ..." entry after another, leaving out MAIN's no-op replies as
# `previous` does; the PREVIOUS DIALOG pointer prints it with the previous
# session's key. It reads without the lock, as `previous` does, and prints
# nothing when that session recorded no dialog.
#
# TOLD. `told <epoch>` prints what MAIN told the captain since the last captain
# message at or before <epoch>: every MAIN entry after the newest captain entry
# recorded at or before <epoch>, from every main session (a T3 restart or a new
# session may fall in between), oldest first, each as "[main <UTC time>] ...",
# leaving out MAIN's no-op replies as `previous` does. With no captain entry at
# or before <epoch> it prints the MAIN entries recorded at or after <epoch>.
# bin/fm-afk-return.sh prints it in the return brief with the away window's
# start, so what main itself did and told the captain during the away window
# reaches the catch-up, not only what the away session recorded. Bounded as the feed
# is, newest kept. It reads without the lock, as `previous` does, prints
# nothing when MAIN said nothing, and exits 1 when the mirror is missing,
# could not be read, or holds an invalid entry.
#
# VERIFIED WRITERS. `verified <harness>` exits 0 for a primary whose writers
# were proven against the real harness to record a session's dialog from its
# first captain prompt (docs/supervision-host.md "The dialog mirror"): Claude
# and Cursor. The host runs the attended posture only on those
# (fm_supervision_host_attended_ready), and every other primary keeps the
# attended behavior it has without the host. The Antigravity writer is not on
# the list until a live session proves it.
#
# Usage:
#   fm-host-mirror.sh hook <harness>        a prompt-submit or turn-end hook payload on stdin
#   fm-host-mirror.sh feed <session> new|resume
#   fm-host-mirror.sh commit
#   fm-host-mirror.sh check
#   fm-host-mirror.sh previous
#   fm-host-mirror.sh dialog <key> [<count>]
#   fm-host-mirror.sh told <epoch>
#   fm-host-mirror.sh verified <harness>
# hook and commit always exit 0 and print nothing; previous always exits 0;
# dialog and told exit 1 when the mirror is missing, could not be read, or holds an
# invalid entry, and otherwise 0; feed exits 1 when
# the mirror is missing, could not be read, or holds an invalid entry, or the
# main session cannot be identified, and prints nothing when there is nothing
# to feed; check (bin/fm-afk-launch.sh quiet-check's mirror test) exits 1 when
# the mirror is missing, could not be read, or holds an invalid entry, and
# otherwise 0, printing nothing and staging no cursor; verified exits 0 or 1
# and prints nothing.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

FM_HOST_MIRROR_VERIFIED='claude cursor'
MIRROR_CAP=4000
MIRROR_KEEP=200
FEED_CAP=16000
DIALOG_ENTRIES=6
# MAIN's whole reply when there is nothing to say (AGENTS.md section 9).
NOOP_REPLY='Captain, shipshape.'

# shellcheck source=bin/fm-supervision-engine-lib.sh
. "$SCRIPT_DIR/fm-supervision-engine-lib.sh"

usage() {
  sed -n '/^# Usage:/,/^# hook and commit/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//' >&2
  exit 2
}

case "${1:-}" in
  verified)
    [ "$#" -eq 2 ] || usage
    case " $FM_HOST_MIRROR_VERIFIED " in *" $2 "*) exit 0 ;; esac
    exit 1
    ;;
  hook)
    # The home gate runs before anything else is sourced or created, so a
    # home that does not run the host stays inert.
    fm_supervision_host_enabled "$CONFIG" "${2:-}" || exit 0
    ;;
  feed|commit|check|previous|dialog|told) ;;
  -h|--help) sed -n '2,/^set -u/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) usage ;;
esac

if ! command -v jq >/dev/null 2>&1 || [ ! -d "$STATE" ]; then
  case "$1" in feed|check|dialog|told) exit 1 ;; esac
  exit 0
fi

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"

umask 077
MIRROR="$STATE/.host-mirror.jsonl"
CURSOR="$STATE/.host-mirror-cursor"
STAGED="$CURSOR.next"
LOCK="$STATE/.host-mirror.lock"
# Every entry must parse and carry its fields, with positive integral
# sequence numbers rising in file order, and the file must end with a newline
# (appends run under the lock, so a complete file always does): a feed that
# would skip one cannot vouch for the dialog it carries, so it fails and
# stages nothing. Read with jq -Rs.
ENTRIES='if . == "" or endswith("\n") then .[:-1] else error("unterminated mirror record") end
  | [split("\n")[] | fromjson]
  | if all(type == "object" and (.seq | type) == "number" and .seq >= 1 and .seq == (.seq | floor)
      and (.key | type) == "string" and (.tag == "captain" or .tag == "main") and (.text | type) == "string")
      and (map(.seq) | [.[:-1], .[1:]] | transpose | all(.[0] < .[1]))
    then . else error("invalid mirror entry") end'
# A session's dialog: its entries without MAIN's no-op replies. Needs --arg noop.
# shellcheck disable=SC2016  # $k and $noop are jq variables.
DIALOG='def dialog($k): map(select(.key == $k and ((.tag == "main" and .text == $noop) | not)));'

# A list of rendered entries bounded to $cap characters, newest kept, with one
# leading line naming how many earlier entries it left out, counted within the
# bound.
# shellcheck disable=SC2016  # $cap and $n are jq variables.
BOUNDED='def bounded($cap):
  reverse
  | def omitted($n): "(\($n) earlier mirrored entries are not shown)";
    reduce .[] as $entry ({kept: [], used: 0, left: 0};
      if .left == 0 and (.used + ($entry | length) + 1) <= $cap then
        .kept += [$entry] | .used += (($entry | length) + 1)
      else .left += 1 end)
  | until(.left == 0 or (.used + (omitted(.left) | length) + 1) <= $cap;
      .used -= ((.kept[-1] | length) + 1) | .kept |= .[:-1] | .left += 1)
  | (.kept | reverse) as $kept
  | (if .left > 0 then [omitted(.left)] else [] end) + $kept
  | .[];'

# A writer records only the lock-owning primary session's dialog.
writer_in_scope() {
  # shellcheck source=bin/fm-primary-scope-lib.sh
  . "$SCRIPT_DIR/fm-primary-scope-lib.sh"
  # shellcheck source=bin/fm-session-lock-lib.sh
  . "$SCRIPT_DIR/fm-session-lock-lib.sh"
  fm_primary_scope_matches "$FM_ROOT" "$STATE" && fm_session_lock_owned_by_self "$STATE"
}

operational() {  # <text>
  local kind
  # shellcheck source=bin/fm-operational-input.sh
  . "$SCRIPT_DIR/fm-operational-input.sh"
  fm_operational_input_classify "$1" kind || fm_operational_doorbell_kind "$1" "$STATE" kind
}

# Append one entry. The caller holds nothing; this takes the mirror lock.
# Returns 1 when the entry could not be recorded; an entry dropped by design
# (injected, operational, or already recorded) returns 0.
append_entry() {  # <captain|main> <text> [<id>]
  local tag=$1 text=$2 id=${3:-} key last seq tmp record digest lines=0 recorded=/dev/null
  if [ "$tag" = captain ]; then
    case "${text#"${text%%[![:space:]]*}"}" in
      '<task-notification>'*) return 0 ;;
    esac
    ! operational "$text" || return 0
  fi
  key=$(fm_supervision_host_main_key "$STATE") || return 1
  # Keep dialog off process argument lists and refuse an unavailable digest
  # rather than using a lossy presentation as reply identity.
  digest=$(
    set -o pipefail
    if command -v shasum >/dev/null 2>&1; then
      printf '%s' "$text" | shasum -a 256 | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
      printf '%s' "$text" | sha256sum | awk '{print $1}'
    else
      exit 1
    fi
  ) 2>/dev/null || return 1
  [[ "$digest" =~ ^[a-f0-9]{64}$ ]] || return 1
  fm_lock_acquire_wait "$LOCK" || return 1
  [ ! -f "$MIRROR" ] || recorded=$MIRROR
  last=$(jq -Rn '[inputs | fromjson? | select(type == "object") | .seq | numbers] | max // 0' "$MIRROR" 2>/dev/null)
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  # The file may have been removed while either cursor survived. Keep new
  # sequence numbers ahead of both so a later commit cannot skip new dialog.
  for tmp in "$CURSOR" "$STAGED"; do
    if [ -f "$tmp" ]; then
      IFS="$(printf '\t')" read -r seq _ < "$tmp" || true
      case "$seq" in ''|*[!0-9]*) seq=0 ;; esac
      [ "$seq" -le "$last" ] || last=$seq
    fi
  done
  seq=$((last + 1))
  record=$(printf '%s' "$text" | jq -cRs --argjson seq "$seq" --argjson epoch "$(date +%s)" --arg key "$key" \
    --arg id "$id" --arg tag "$tag" --arg digest "$digest" --argjson cap "$MIRROR_CAP" --rawfile recorded "$recorded" '
      . as $text
      | def note($n): "\n[mirror truncated: \($n) characters omitted]\n";
      def capped: if length <= $cap then .
        else length as $len
          | ($cap - (note($len - $cap + (note($len - $cap) | length)) | length)) as $keep
          | .[0:($keep / 2 | ceil)] + note($len - $keep) + .[$len - ($keep / 2 | floor):]
        end;
      {seq: $seq, epoch: $epoch, key: $key, id: $id, tag: $tag, text: ($text | capped), text_sha256: $digest} as $entry
      | if $id != "" and any($recorded | split("\n")[] | fromjson? | select(type == "object");
          .id == $id and .tag == $tag and .key == $key and .text_sha256 == $digest)
        then empty else $entry end' 2>/dev/null) \
    || { fm_lock_release "$LOCK"; return 1; }
  if [ -z "$record" ]; then
    fm_lock_release "$LOCK"
    return 0
  fi
  tmp=$(mktemp "$MIRROR.tmp.XXXXXX" 2>/dev/null) || { fm_lock_release "$LOCK"; return 1; }
  if [ -f "$MIRROR" ]; then
    lines=$(wc -l < "$MIRROR" 2>/dev/null | tr -d ' ')
    case "$lines" in ''|*[!0-9]*) lines=0 ;; esac
  fi
  if ! {
    if [ "$lines" -ge $((MIRROR_KEEP + 100)) ]; then tail -n $((MIRROR_KEEP - 1)) "$MIRROR"
    elif [ -f "$MIRROR" ]; then cat "$MIRROR"
    fi && printf '%s\n' "$record"
  } > "$tmp" 2>/dev/null || ! mv -f "$tmp" "$MIRROR" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    fm_lock_release "$LOCK"
    return 1
  fi
  fm_lock_release "$LOCK"
}

# The Antigravity writer's turn (WRITERS above): one compact JSON entry
# {tag, id, text} per line, oldest first. Needs --arg conv; reads steps with -Rn.
# The text after the first $o and before the last $c is cut with split, never
# with index offsets: jq 1.7 reports a string index in bytes but slices in
# characters, so any multi-byte character before the tag shifts the cut.
# shellcheck disable=SC2016  # $conv, $s, $u, $b, $o, $c, $r and $t are jq variables.
AGY_TURN='def between($o; $c): if contains($o) then (split($o)[1:] | join($o))
      | if contains($c) then split($c)[:-1] | join($c) else null end
    else null end;
  def request: (between("<USER_REQUEST>"; "</USER_REQUEST>") // .) as $r
    | ($r | between("<user_request>"; "</user_request>") // $r)
    | sub("\\A\\s+"; "") | sub("\\s+\\z"; "");
  def final: .type == "PLANNER_RESPONSE" and ((.content // "") | type == "string" and length > 0)
    and ((.tool_calls // []) | length == 0);
  [inputs | fromjson? | select(type == "object")] as $s
  | ([range(0; $s | length) | select($s[.].type == "USER_INPUT")] | last) as $u
  | if $u == null then empty else
      ([range(0; $u) | select($s[.] | final)] | last // -1) as $b
      | $s[$b + 1:]
      | (.[] | select(.type == "USER_INPUT" and (.content | type) == "string")
          | (.content | request) as $t | select($t != "")
          | {tag: "captain", id: "\($conv):\(.step_index)", text: $t}),
        ([.[] | select(final)] | last // empty
          | {tag: "main", id: "\($conv):\(.step_index)", text: (.content | sub("\\s+\\z"; ""))})
    end'

agy_turn_entries() {  # <payload>
  local transcript conv full
  transcript=$(printf '%s' "$1" | jq -r 'if type == "object" then (.transcriptPath // empty | strings) else empty end' 2>/dev/null)
  case "$transcript" in /*) ;; *) return 0 ;; esac
  conv=$(printf '%s' "$1" | jq -r '(.conversationId // "") | tostring' 2>/dev/null)
  full="${transcript%/*}/transcript_full.jsonl"
  [ -f "$full" ] && [ -r "$full" ] || full=$transcript
  [ -f "$full" ] && [ -r "$full" ] || return 0
  tail -n 2000 "$full" 2>/dev/null | jq -Rnc --arg conv "$conv" "$AGY_TURN" 2>/dev/null
}

case "$1" in
  hook)
    [ "$#" -eq 2 ] || exit 0
    PAYLOAD=$(cat 2>/dev/null || true)
    [ -n "$PAYLOAD" ] || exit 0
    if [ "$2" = agy ]; then
      writer_in_scope || exit 0
      agy_turn_entries "$PAYLOAD" | while IFS= read -r ENTRY; do
        append_entry "$(printf '%s' "$ENTRY" | jq -r .tag)" "$(printf '%s' "$ENTRY" | jq -r .text)" \
          "$(printf '%s' "$ENTRY" | jq -r .id)" || true
      done
      exit 0
    fi
    if [ "$2" = claude ]; then
      # shellcheck source=bin/fm-hook-host-lib.sh
      . "$SCRIPT_DIR/fm-hook-host-lib.sh"
      # Cursor loads the tracked Claude settings too; its own entries mirror it.
      fm_hook_payload_is_foreign_host "$PAYLOAD" && exit 0
    fi
    # One line per field: event, tag, id; the text follows as the remainder.
    PARSED=$(printf '%s' "$PAYLOAD" | jq -r '
      if type != "object" then empty else
        ((.hook_event_name // "") | tostring) as $event
        | if ($event == "UserPromptSubmit" or $event == "beforeSubmitPrompt") then
            ["captain", ((.prompt_id // .generation_id // "") | tostring), ((.prompt // "") | tostring)]
          elif $event == "Stop" then
            ["main", ((.prompt_id // .generation_id // "") | tostring),
             ((.last_assistant_message // "") | tostring)]
          elif $event == "afterAgentResponse" then
            ["main", ((.generation_id // "") | tostring), ((.text // "") | tostring)]
          else empty end
        | .[2] |= sub("\\s+\\z"; "")
        | select(.[2] != "")
        | "\(.[0])\n\(.[1])\n\(.[2])"
      end' 2>/dev/null) || exit 0
    [ -n "$PARSED" ] || exit 0
    TAG=$(printf '%s\n' "$PARSED" | sed -n '1p')
    ID=$(printf '%s\n' "$PARSED" | sed -n '2p')
    TEXT=$(printf '%s\n' "$PARSED" | sed '1,2d')
    writer_in_scope || exit 0
    append_entry "$TAG" "$TEXT" "$ID"
    exit 0
    ;;
  commit)
    [ "$#" -eq 1 ] || usage
    [ -f "$STAGED" ] || exit 0
    fm_lock_acquire_wait "$LOCK" || exit 0
    mv -f "$STAGED" "$CURSOR" 2>/dev/null || true
    fm_lock_release "$LOCK"
    exit 0
    ;;
  check)
    [ "$#" -eq 1 ] || usage
    [ -f "$MIRROR" ] && fm_lock_acquire_wait "$LOCK" || exit 1
    rc=0
    jq -Rs "$ENTRIES" "$MIRROR" >/dev/null 2>&1 || rc=1
    fm_lock_release "$LOCK"
    exit "$rc"
    ;;
  previous)
    [ "$#" -eq 1 ] || usage
    [ -f "$MIRROR" ] || exit 0
    # shellcheck source=bin/fm-session-lock-lib.sh
    . "$SCRIPT_DIR/fm-session-lock-lib.sh"
    fm_session_lock_owned_by_self "$STATE" || exit 0
    KEY=$(fm_supervision_host_main_key "$STATE") || exit 0
    jq -Rrs --arg key "$KEY" --arg noop "$NOOP_REPLY" "$DIALOG$ENTRIES"'
      | if length == 0 or any(.key == $key) then empty else . end
      | last.key as $prev
      | if (dialog($prev) | length) > 0 then $prev else empty end' \
      "$MIRROR" 2>/dev/null || true
    exit 0
    ;;
  dialog)
    { [ "$#" -eq 2 ] || [ "$#" -eq 3 ]; } && [ -n "$2" ] || usage
    COUNT=${3:-$DIALOG_ENTRIES}
    case "$COUNT" in ''|*[!0-9]*|0*) usage ;; esac
    [ -f "$MIRROR" ] || exit 1
    jq -Rrs --arg k "$2" --arg noop "$NOOP_REPLY" --argjson n "$COUNT" "$DIALOG$ENTRIES"'
      | dialog($k)[-$n:][] | "[\(.tag)] \(.text)"' "$MIRROR" 2>/dev/null || exit 1
    exit 0
    ;;
  told)
    [ "$#" -eq 2 ] || usage
    case "$2" in ''|*[!0-9]*) usage ;; esac
    [ -f "$MIRROR" ] || exit 1
    jq -Rrs --argjson since "$2" --arg noop "$NOOP_REPLY" --argjson cap "$FEED_CAP" "$BOUNDED$ENTRIES"'
      | (map(select(.tag == "captain" and (.epoch // 0) <= $since)) | last | .seq) as $from
      | map(select(.tag == "main" and .text != $noop
          and (if $from == null then (.epoch // 0) >= $since else .seq > $from end)))
      | map("[main \((.epoch // 0) | todate)] \(.text)")
      | bounded($cap)' "$MIRROR" 2>/dev/null || exit 1
    exit 0
    ;;
esac

# feed <session> new|resume
[ "$#" -eq 3 ] || usage
SESSION=$2
MODE=$3
case "$MODE" in new|resume) ;; *) usage ;; esac
rm -f "$STAGED"
[ -f "$MIRROR" ] || exit 1
KEY=$(fm_supervision_host_main_key "$STATE") || exit 1
fm_lock_acquire_wait "$LOCK" || exit 1
CURSOR_SEQ=0
CURSOR_SESSION=
if [ -f "$CURSOR" ]; then
  IFS="$(printf '\t')" read -r CURSOR_SEQ CURSOR_SESSION < "$CURSOR" || true
  case "$CURSOR_SEQ" in ''|*[!0-9]*) CURSOR_SEQ=0 ;; esac
fi
# A cursor that belongs to another conversation proves nothing about this one.
if [ "$MODE" = new ] || [ "$CURSOR_SESSION" != "$SESSION" ]; then
  CURSOR_SEQ=0
fi
if ! OUT=$(jq -Rrs --arg key "$KEY" --argjson after "$CURSOR_SEQ" --argjson cap "$FEED_CAP" "$BOUNDED$ENTRIES"'
    | map(select(.key == $key and .seq > $after))
    | map("[\(.tag)] \(.text)")
    | bounded($cap)' "$MIRROR" 2>/dev/null); then
  fm_lock_release "$LOCK"
  exit 1
fi
if ! LAST=$(jq -Rs "$ENTRIES"' | map(.seq) | max // 0' "$MIRROR" 2>/dev/null); then
  fm_lock_release "$LOCK"
  exit 1
fi
case "$LAST" in ''|*[!0-9]*) LAST=0 ;; esac
printf '%s\t%s\n' "$LAST" "$SESSION" > "$STAGED" 2>/dev/null || true
fm_lock_release "$LOCK"
[ -z "$OUT" ] || printf '%s\n' "$OUT"
exit 0
