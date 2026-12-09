#!/usr/bin/env bash
# fm-planned-reset.sh - mark a Claude account whose weekly allowance the
# captain plans to throw away by applying a banked weekly reset, so sizing
# sends every job there, fit or not, while it holds that reset, and ranks it
# first once it holds none (docs/configuration.md "Planned resets").
#
# Usage:
#   fm-planned-reset.sh set <account> --words <text> [--expires <iso>] [--t3-home <dir>]
#   fm-planned-reset.sh list [--t3-home <dir>]
#   fm-planned-reset.sh clear <account>
#   fm-planned-reset.sh digest [--t3-home <dir>]
#
# <account> is a T3 Claude provider instance id (any letter case, so
# quota-axi's lane key such as claudeagent works too), or `default` for the
# standing Claude instance (fm_claude_login_standing_instance).
#
# set records the mark in config/claude-planned-resets, replacing one the
#   account already has: the instance id; the account's current weekly
#   (seven_day) reset time from T3's reading (bin/fm-quota.sh snapshot
#   --instance); when its banked weekly reset expires and how many it holds,
#   from the same T3 reading (fm_planned_reset_banked); the time now; and the
#   captain's words. --expires is used only when T3's reading names no banked
#   weekly reset, and set then says the expiry was given by hand. It refuses
#   when the instance is not a Claude instance in T3's settings, T3 has no
#   current weekly reset for it, or no expiry is known either way.
#   The file opens with a note saying why the listed accounts read inflated
#   and until when each one does.
# list prints one line per mark with its state:
#   <instance> state=<standing|ended|unread> reset=<recorded> now=<current reset or -> expires=<time> banked=<n|-> set=<time> words=<text> [why=<why it ended>]
#   banked: the banked weekly resets T3's saved reading shows it holding now
#   (- when T3 does not say); standing: inflated now; ended: the banked
#   reset expired or was applied,
#   or the week moved on (bin/fm-planned-reset-lib.sh says when a mark ends),
#   so the mark is ignored and may be cleared; unread: T3 has no current
#   reading, so nothing is inflated until one matches, though a pick that
#   falls back to accounts it cannot measure still takes the marked one first
#   (bin/fm-size.sh). quota_planned_reset in bin/fm-quota-axi-lib.sh owns the
#   weekly reset match.
# clear removes the account's mark, and the file with its last mark.
# digest prints the one session-start line naming the standing marks, until
#   when each stands and whether it still holds a banked reset (one with none
#   only ranks first), what a mark does to sizing, and any ended marks to
#   clear; when every mark has ended it says none stands and names those to
#   clear; nothing when no mark is recorded. It reads T3's saved readings alone (bin/fm-quota.sh --cached), so it
#   never waits on T3; list asks T3 to read an old reading again first.
#   With no mark recorded, list and digest print nothing even without jq.
#
# Exit 0 success, 1 a refused set or clear (one `error:` line), 2 a usage
# error or a malformed file. FM_PLANNED_RESET_NOW pins the clock (epoch
# seconds). bin/fm-planned-reset-lib.sh owns the file format.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-$FM_ROOT}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-quota-axi-lib.sh
. "$SCRIPT_DIR/fm-quota-axi-lib.sh"
# shellcheck source=bin/fm-planned-reset-lib.sh
. "$SCRIPT_DIR/fm-planned-reset-lib.sh"

FILE="$CONFIG/$FM_PLANNED_RESET_FILE"

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-2}"; }
usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "${BASH_SOURCE[0]}"
}
iso() { jq -rn --argjson t "$1" '$t | todate'; }

# header <mark-lines>: the note every written file opens with, naming each
# marked account and until when it reads inflated.
header() {
  local instance rest expires
  cat <<'EOF'
# Planned resets - the Claude accounts listed below read inflated ON PURPOSE.
# The captain plans to apply a banked weekly reset on each of them, so whatever
# allowance it has left this week will be thrown away; while a mark stands, its
# weekly score counts a full extra week as remaining (percent left + 100), so
# work goes there first. High weekly scores for these accounts are not a bug.
# While a mark stands and T3 shows its account holding a banked reset, every
# job starts there whether or not it fits, and the reset is due when the
# account runs out; a mark with no banked reset left only ranks it first.
# Each mark ends by itself, with no one touching anything: at expires= (when
# the banked reset expires), or once the reset is applied (T3 shows fewer
# banked resets, or a fresh week starts). Change marks with
# bin/fm-planned-reset.sh; docs/configuration.md "Planned resets" explains them.
EOF
  while read -r instance rest; do
    expires=${rest#*expires=}
    expires=${expires%% *}
    printf '# %s reads inflated until %s, or until its banked reset is applied.\n' "$instance" "$expires"
  done <<< "$1"
  printf '# <instance> reset=<weekly reset it was set against> expires=<banked reset expiry> credits=<banked weekly resets then> set=<when> words=<the captain'"'"'s words>\n'
}

# The Claude instance ids in T3's settings, one per line.
claude_instances() {  # <t3-home>
  jq -r '.providerInstances // {} | to_entries[] | select(.value.driver == "claudeAgent") | .key' \
    "$1/userdata/settings.json" 2>/dev/null
}

# resolve <name> <t3-home>: the instance id it names, or nothing.
resolve() {
  local name=$1 want id
  if [ "$name" = default ]; then
    name=$(fm_claude_login_standing_instance "$CONFIG" "$SCRIPT_DIR/fm-t3-mcp.mjs")
    [ -n "$name" ] || return 0
  fi
  want=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
  while IFS= read -r id; do
    [ "$(printf '%s' "$id" | tr '[:upper:]' '[:lower:]')" != "$want" ] || { printf '%s' "$id"; return 0; }
  done < <(claude_instances "$2")
}

# The instance's current weekly reset time from T3's reading, or nothing;
# --cached reads T3's saved reading alone, never asking T3 to read again.
current_reset() {  # <instance> <t3-home> [--cached]
  "$SCRIPT_DIR/fm-quota.sh" snapshot --t3-home "$2" ${3:+"$3"} --instance "$1" 2>/dev/null |
    jq -r '[.providers[]? | select(.provider == "claude") | .windows[]? | select(.id == "seven_day") | .resetsAt // empty] | first // empty' 2>/dev/null
}

# The instance's banked weekly resets (expiry<TAB>count) when its T3 settings
# are the signed-in server's, else nothing; `<TAB>0` when T3 reports none.
banked() {  # <instance> <t3-home>
  local out
  fm_claude_login_t3_root "$CONFIG" "$2" "$1" || return 0
  out=$(fm_planned_reset_banked "$2" "$1")
  if [ -n "$out" ]; then
    printf '%s' "$out"
  elif jq -e '.usageLimits.resetCredits.availableCount | type == "number"' "$2/caches/$1.json" >/dev/null 2>&1; then
    printf '\t0'
  fi
}

# write_lines <lines>: the file with its note and these mark lines, or no file.
write_lines() {
  local tmp
  if [ -z "$1" ]; then
    rm -f -- "$FILE"
    return
  fi
  mkdir -p "$CONFIG" || die "cannot create $CONFIG" 1
  tmp=$(mktemp "$FILE.XXXXXX") || die "cannot write $FILE" 1
  if ! { header "$1"; printf '%s\n' "$1"; } > "$tmp" || ! mv -f -- "$tmp" "$FILE"; then
    rm -f -- "$tmp"
    die "cannot write $FILE" 1
  fi
}

# The current marks as mark lines, without the one for <instance>.
lines_without() {  # <instance>
  local instance reset expires credits set words
  fm_planned_reset_lines "$CONFIG" | while IFS='	' read -r instance reset expires credits set words; do
    [ "$instance" = "$1" ] ||
      printf '%s reset=%s expires=%s credits=%s set=%s words=%s\n' "$instance" "$reset" "$expires" "$credits" "$set" "$words"
  done
}

# One JSON object per mark: {instance, reset, expires, banked, set, words,
# state, now, why}; banked is null when T3 does not say.
states() {  # <t3-home> [--cached]
  local t3_home=$1 cached=${2-} instance reset expires credits set words current t count why
  t=$(fm_planned_reset_now)
  fm_planned_reset_lines "$CONFIG" | while IFS='	' read -r instance reset expires credits set words; do
    current=$(current_reset "$instance" "$t3_home" "$cached")
    count=$(banked "$instance" "$t3_home")
    count=${count#*	}
    why=$(fm_planned_reset_ended "$reset" "$expires" "$credits" "$count" "$t") || why=''
    jq -cn --argjson t "$t" --arg i "$instance" --arg r "$reset" --arg e "$expires" --arg s "$set" --arg w "$words" \
      --arg c "$current" --arg why "$why" --arg b "$count" "$FM_QUOTA_WEEKLY_JQ"'
      {instance: $i, reset: $r, expires: $e, banked: (if $b == "" then null else ($b | tonumber) end),
       set: $s, words: $w, now: (if $c == "" then null else $c end),
       why: (if $why == "" then null else $why end)} |
      if .why != null then .state = "ended"
      elif .now == null then .state = "unread"
      elif quota_planned_reset([{ids: [$i], reset: $r}]; {provider: "claude", windows: [{id: "seven_day", resetsAt: .now}]}; [$i]) != null
      then .state = "standing"
      else .state = "ended" | .why = "a fresh week started" end'
  done
}

MODE=${1-}
[ "$#" -eq 0 ] || shift
case "$MODE" in -h|--help|help|'') usage; [ -n "$MODE" ]; exit $? ;; esac

ACCOUNT='' WORDS='' WORDS_SET=0 T3_SETTING='' EXPIRES=''
case "$MODE" in set|clear) [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ] || die "$MODE needs an account"; ACCOUNT=$1; shift ;; esac
while [ "$#" -gt 0 ]; do
  case "$1" in
    --words) [ "$MODE" = set ] && [ "$#" -ge 2 ] || die "--words <text> goes with set"; WORDS=$2; WORDS_SET=1; shift 2 ;;
    --expires) [ "$MODE" = set ] && [ "$#" -ge 2 ] || die "--expires <iso time> goes with set"; EXPIRES=$2; shift 2 ;;
    --t3-home) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--t3-home needs a directory"; T3_SETTING=$2; shift 2 ;;
    *) die "unexpected argument: $1" ;;
  esac
done
fm_planned_reset_lines "$CONFIG" >/dev/null || exit 2
case "$MODE" in list|digest) [ -n "$(fm_planned_reset_lines "$CONFIG")" ] || exit 0 ;; esac
command -v jq >/dev/null 2>&1 || die "jq is required"
T3_HOME=$(fm_claude_login_default_t3_home "$T3_SETTING" "$CONFIG")

case "$MODE" in
  set)
    [ "$WORDS_SET" = 1 ] || die "set needs --words <the captain's words>"
    WORDS=$(printf '%s' "$WORDS" | tr '\n\t' '  ' | sed 's/^ *//; s/ *$//')
    [ -n "$WORDS" ] || die "set needs --words <the captain's words>"
    case "$WORDS" in *[[:cntrl:]]*) die "--words must be plain text" ;; esac
    if [ -n "$EXPIRES" ] && [ -z "$(fm_planned_reset_epoch "$EXPIRES")" ]; then
      die "--expires takes an ISO time such as 2026-12-10T22:00:00Z"
    fi
    instance=$(resolve "$ACCOUNT" "$T3_HOME")
    [ -n "$instance" ] || die "$ACCOUNT is not a Claude instance in T3's settings at $T3_HOME/userdata/settings.json" 1
    reset=$(current_reset "$instance" "$T3_HOME")
    [ -n "$reset" ] || die "T3 has no current weekly reset for $instance, and a mark is only valid against a known reset; try again once T3 has read it (bin/fm-quota.sh snapshot --instance $instance)" 1
    held=$(banked "$instance" "$T3_HOME")
    expires=${held%%	*}
    credits=-
    [ -z "$held" ] || credits=${held#*	}
    source="from T3's reading of its banked weekly reset"
    if [ -z "$expires" ]; then
      [ -n "$EXPIRES" ] || die "T3's reading names no banked weekly reset for $instance, so its expiry is unknown; give it with --expires <iso time>" 1
      expires=$EXPIRES
      source="given by hand: T3's reading names no banked weekly reset"
    fi
    if ended=$(fm_planned_reset_ended "$reset" "$expires" "$credits" "$credits" "$(fm_planned_reset_now)"); then
      die "$instance: $ended; nothing to mark" 1
    fi
    rest=$(lines_without "$instance")
    write_lines "${rest:+$rest
}$instance reset=$reset expires=$expires credits=$credits set=$(iso "$(fm_planned_reset_now)") words=$WORDS"
    printf 'planned reset: %s marked against its weekly reset %s; it reads inflated until %s (%s), or until the reset is applied\n' \
      "$instance" "$reset" "$expires" "$source"
    ;;
  clear)
    instance=$(resolve "$ACCOUNT" "$T3_HOME")
    if [ -z "$instance" ] || ! fm_planned_reset_lines "$CONFIG" | cut -f1 | grep -qxF "$instance"; then
      # A mark for an instance T3 no longer lists is still clearable by its exact id.
      fm_planned_reset_lines "$CONFIG" | cut -f1 | grep -qxF "$ACCOUNT" || die "$ACCOUNT has no planned-reset mark" 1
      instance=$ACCOUNT
    fi
    write_lines "$(lines_without "$instance")"
    printf 'planned reset: %s cleared\n' "$instance"
    ;;
  list)
    states "$T3_HOME" | jq -r '"\(.instance) state=\(.state) reset=\(.reset) now=\(.now // "-") expires=\(.expires) banked=\(.banked // "-") set=\(.set) words=\(.words)"
      + (if .why then " why=\(.why)" else "" end)'
    ;;
  digest)
    states "$T3_HOME" --cached | jq -rs '
      [.[] | select(.state != "ended")] as $up | [.[] | select(.state == "ended")] as $ended |
      ([$ended[] | "\(.instance): \(.why)"] | join("; ")) as $clear |
      if ($up | length) == 0 then
        "PLANNED RESETS: none standing; ended marks to clear: \($clear) (bin/fm-planned-reset.sh clear <account>)"
      else
        "PLANNED RESETS: " + ([$up[] | "\(.instance) (" + (if .state == "standing" then "standing until \(.expires)"
            else "no current reading; marked until \(.expires)" end)
          + (if (.banked // 0) >= 1 then "" else ", no banked reset: ranks first only" end) + ")"] | join(", "))
        + " - the captain plans to apply each one'"'"'s banked weekly reset, so its allowance left this week is to be used up:"
        + " while a mark holds a banked reset, every job starts there whether or not it fits, and the reset is due when it runs out."
        + " Their weekly scores read inflated on purpose; not a bug."
        + (if $clear == "" then "" else " Ended marks to clear: \($clear)." end)
        + " bin/fm-planned-reset.sh list"
      end'
    ;;
  *) die "unknown command: $MODE (set, list, clear, digest)" ;;
esac
