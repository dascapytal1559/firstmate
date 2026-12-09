#!/usr/bin/env bash
# fm-reset-carve-out.sh - record, from the captain's words, how an account he
# means to use banked resets on is treated until a stop point
# (docs/configuration.md "Reset carve-outs").
#
# Usage:
#   fm-reset-carve-out.sh add <account> --treat <treatment> --words <text> [--use <n>] [--stop <stop>] [--said <iso>] [--t3-home <dir>]
#   fm-reset-carve-out.sh change <account> --words <text> [--treat <treatment>] [--use <n>] [--stop <stop>] [--said <iso>] [--t3-home <dir>]
#   fm-reset-carve-out.sh end <account>
#   fm-reset-carve-out.sh list [--t3-home <dir>]
#   fm-reset-carve-out.sh digest [--t3-home <dir>]
#   fm-reset-carve-out.sh allows <account> [--t3-home <dir>]
#
# <account> is a T3 Claude or Codex provider instance id (any letter case, so
# quota-axi's lane key such as claudeagent works too), or `default` for the
# standing Claude instance (fm_claude_login_standing_instance).
# <treatment> is takes-every-job or first-in-line-must-fit; <stop> is
# banked:<n> or at:<iso time>; bin/fm-reset-carve-out-lib.sh owns what each
# means and the file format.
#
# add writes the account's entry in config/reset-carve-outs: --use resets
#   (default 1) out of the banked resets T3's saved reading shows it holding
#   now, the treatment, the stop point (default banked:<held - use>, the
#   count once those resets are used), when he said it (--said, default now)
#   and his words. It refuses when the account already has an entry (change
#   it), the instance is not a Claude or Codex instance in the signed-in T3's
#   settings, T3's reading says nothing about its banked resets, --use is more
#   than it holds, --use 0 comes with no --stop, or the entry would already
#   have ended.
# change rewrites the fields given, with his new words and their time; the
#   held count stays the one recorded. A new --use with no --stop moves a
#   stop that was the default for the old --use to the default for the new.
# end removes the entry, and the file with its last entry.
# list prints one line per entry:
#   <instance> state=<standing|ended|unread> treat=<treatment> use=<n>/<held> applied=<n|-> banked=<n|-> can-apply=<yes|no> stop=<stop> said=<iso> words=<text> [why=<why it ended>]
#   banked: what T3's saved reading shows now (- when T3 does not say, so the
#   entry is unread: a banked stop cannot be checked and the entry stands);
#   ended entries are ignored by every reader and may be ended here.
# digest prints the one session-start line naming every standing entry, how
#   its account is treated, when it stops and his words with their time, and
#   any ended entries to remove; nothing when no entry is recorded.
# allows prints the standing entry that lets a banked reset be applied on the
#   account now (can-apply above) and exits 0; otherwise prints why not and
#   exits 1. The reset watch and whatever applies a reset ask it first.
# list, digest and allows read T3's saved readings alone, so they never wait
# on T3. With no entry recorded, list and digest print nothing even without jq.
#
# Exit 0 success, 1 a refused add, change, end or allows (one `error:` line,
# or allows' reason), 2 a usage error or a malformed file. FM_CARVE_OUT_NOW
# pins the clock (epoch seconds).
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-$FM_ROOT}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-reset-carve-out-lib.sh
. "$SCRIPT_DIR/fm-reset-carve-out-lib.sh"

FILE="$CONFIG/$FM_CARVE_OUT_FILE"

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-2}"; }
usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "${BASH_SOURCE[0]}"
}
iso() { jq -rn --argjson t "$1" '$t | todate'; }

# The note every written file opens with.
header() {
  cat <<'EOF'
# Reset carve-outs - how each listed account is treated, by the captain's word,
# until its stop point. Sizing checks these first; an account with no entry is
# sized normally. A listed account's weekly score reads inflated ON PURPOSE (a
# full extra week counted as left), so a high weekly score here is not a bug.
# Each entry ends by itself at its stop point, read from T3's banked-reset count
# or the clock. Change entries with bin/fm-reset-carve-out.sh;
# docs/configuration.md "Reset carve-outs" explains them.
# <instance> use=<n>/<held> treat=<takes-every-job|first-in-line-must-fit> stop=<banked:<n>|at:<iso>> said=<iso> words=<the captain's words>
EOF
}

# The T3 Claude and Codex instance ids in T3's settings, one per line.
instances() {  # <t3-home>
  jq -r '.providerInstances // {} | to_entries[] | select(.value.driver == "claudeAgent" or .value.driver == "codex") | .key' \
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
  done < <(instances "$2")
}

# The account's banked count now, or nothing when T3 does not say.
banked_now() {  # <instance> <t3-home>
  local driver out
  driver=$(fm_carve_out_driver "$CONFIG" "$2" "$1") || return 0
  out=$(fm_carve_out_banked "$2" "$1" "$driver")
  printf '%s' "${out%%	*}"
}

# write_lines <lines>: the file with its note and these entry lines, or no file.
write_lines() {
  local tmp
  if [ -z "$1" ]; then
    rm -f -- "$FILE"
    return
  fi
  mkdir -p "$CONFIG" || die "cannot create $CONFIG" 1
  tmp=$(mktemp "$FILE.XXXXXX") || die "cannot write $FILE" 1
  if ! { header; printf '%s\n' "$1"; } > "$tmp" || ! mv -f -- "$tmp" "$FILE"; then
    rm -f -- "$tmp"
    die "cannot write $FILE" 1
  fi
}

# entry_line <instance> <use> <held> <treat> <stop> <said> <words>
entry_line() { printf '%s use=%s/%s treat=%s stop=%s said=%s words=%s' "$@"; }

# The entries as file lines, <instance>'s replaced by <line> (dropped when
# <line> is empty), in the file's order; a new instance goes last.
lines_with() {  # <instance> <line>
  local instance use held treat stop said words out='' seen=0
  while IFS='	' read -r instance use held treat stop said words; do
    [ -n "$instance" ] || continue
    if [ "$instance" = "$1" ]; then
      seen=1
      [ -z "$2" ] || out+="$2"$'\n'
    else
      out+="$(entry_line "$instance" "$use" "$held" "$treat" "$stop" "$said" "$words")"$'\n'
    fi
  done <<< "$(fm_carve_out_lines "$CONFIG")"
  [ "$seen" = 1 ] || [ -z "$2" ] || out+="$2"$'\n'
  printf '%s' "${out%$'\n'}"
}

# The recorded entry of <instance> as its tab-separated fields, or nothing.
entry_of() {  # <instance>
  fm_carve_out_lines "$CONFIG" | awk -F'\t' -v i="$1" '$1 == i { print; exit }'
}

# One JSON object per entry, in the file's order: the recorded fields, banked
# now (null when T3 does not say), applied, can_apply, state and why.
states() {  # <t3-home>
  local t3_home=$1 instance use held treat stop said words count why t
  t=$(fm_carve_out_now)
  fm_carve_out_lines "$CONFIG" | while IFS='	' read -r instance use held treat stop said words; do
    count=$(banked_now "$instance" "$t3_home")
    why=$(fm_carve_out_ended "$stop" "$count" "$t") || why=''
    jq -cn --arg i "$instance" --argjson u "$use" --argjson h "$held" --arg tr "$treat" --arg st "$stop" \
      --arg s "$said" --arg w "$words" --arg b "$count" --arg why "$why" '
      (if $b == "" then null else ($b | tonumber) end) as $banked |
      (if $banked == null then null else ([$h - $banked, 0] | max) end) as $applied |
      {instance: $i, use: $u, held: $h, treat: $tr, stop: $st, said: $s, words: $w, banked: $banked, applied: $applied,
       can_apply: ($why == "" and $banked != null and $banked >= 1 and $applied < $u),
       why: (if $why == "" then null else $why end),
       state: (if $why != "" then "ended" elif $banked == null then "unread" else "standing" end)}'
  done
}

# clean_words <text>: WORDS as the words on one line, or a usage error.
clean_words() {
  WORDS=$(printf '%s' "$1" | tr '\n\t' '  ' | sed 's/^ *//; s/ *$//')
  [ -n "$WORDS" ] || die "$MODE needs --words <the captain's words>"
  case "$WORDS" in *[[:cntrl:]]*) die "--words must be plain text" ;; esac
}

MODE=${1-}
[ "$#" -eq 0 ] || shift
case "$MODE" in -h|--help|help|'') usage; [ -n "$MODE" ]; exit $? ;; esac

ACCOUNT='' WORDS='' WORDS_SET=0 T3_SETTING='' TREAT='' USE='' STOP='' SAID=''
case "$MODE" in add|change|end|allows) [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ] || die "$MODE needs an account"; ACCOUNT=$1; shift ;; esac
while [ "$#" -gt 0 ]; do
  case "$1" in
    --words|--treat|--use|--stop|--said)
      case "$MODE" in add|change) ;; *) die "$1 goes with add or change" ;; esac
      [ "$#" -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --words) WORDS=$2; WORDS_SET=1 ;;
        --treat) TREAT=$2 ;;
        --use) USE=$2 ;;
        --stop) STOP=$2 ;;
        --said) SAID=$2 ;;
      esac
      shift 2 ;;
    --t3-home) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--t3-home needs a directory"; T3_SETTING=$2; shift 2 ;;
    *) die "unexpected argument: $1" ;;
  esac
done
fm_carve_out_lines "$CONFIG" >/dev/null || exit 2
case "$MODE" in list|digest) [ -n "$(fm_carve_out_lines "$CONFIG")" ] || exit 0 ;; esac
command -v jq >/dev/null 2>&1 || die "jq is required"
T3_HOME=$(fm_claude_login_default_t3_home "$T3_SETTING" "$CONFIG")

case "$TREAT" in ''|takes-every-job|first-in-line-must-fit) ;; *) die "--treat takes takes-every-job or first-in-line-must-fit" ;; esac
[ -z "$USE" ] || [[ $USE =~ ^[0-9]+$ ]] || die "--use takes a whole number of resets"
[ -z "$STOP" ] || fm_carve_out_stop_valid "$STOP" || die "--stop takes banked:<n> or at:<iso time> such as at:2026-12-10T22:00:00Z"
[ -z "$SAID" ] || [[ $SAID =~ $FM_CARVE_OUT_ISO ]] || die "--said takes an ISO time such as 2026-12-09T08:07:00Z"

# ENTRY as the recorded entry of the account <name> names, or a refusal.
find_entry() {  # <name>
  local instance
  instance=$(resolve "$1" "$T3_HOME")
  [ -n "$instance" ] || instance=$1
  ENTRY=$(entry_of "$instance")
  [ -n "$ENTRY" ] || die "$1 has no reset carve-out" 1
}

case "$MODE" in
  add|change)
    [ "$WORDS_SET" = 1 ] || die "$MODE needs --words <the captain's words>"
    clean_words "$WORDS"
    said=${SAID:-$(iso "$(fm_carve_out_now)")}
    if [ "$MODE" = add ]; then
      [ -n "$TREAT" ] || die "add needs --treat takes-every-job or --treat first-in-line-must-fit"
      instance=$(resolve "$ACCOUNT" "$T3_HOME")
      [ -n "$instance" ] || die "$ACCOUNT is not a Claude or Codex instance in T3's settings at $T3_HOME/userdata/settings.json" 1
      [ -z "$(entry_of "$instance")" ] || die "$instance already has a reset carve-out; change or end it" 1
      fm_carve_out_driver "$CONFIG" "$T3_HOME" "$instance" >/dev/null || die "$FM_CLAUDE_LOGIN_WHY" 1
      held=$(banked_now "$instance" "$T3_HOME")
      [ -n "$held" ] || die "T3's reading of $instance says nothing about its banked resets, and an entry is counted against them; try again once T3 has read it" 1
      use=${USE:-1}
      [ "$use" -le "$held" ] || die "$instance holds $held banked reset$( [ "$held" = 1 ] || printf s), fewer than --use $use" 1
      if [ -n "$STOP" ]; then
        stop=$STOP
      else
        [ "$use" -ge 1 ] || die "--use 0 needs a --stop: with no reset to use there is no banked count to stop at" 1
        stop=banked:$((held - use))
      fi
      treat=$TREAT
    else
      find_entry "$ACCOUNT"
      IFS='	' read -r instance use held treat stop _ _ <<< "$ENTRY"
      [ -n "$TREAT$USE$STOP" ] || die "change needs --treat, --use or --stop" 1
      old_default=banked:$((held - use))
      [ -z "$TREAT" ] || treat=$TREAT
      if [ -n "$USE" ]; then
        [ "$USE" -le "$held" ] || die "$instance held $held banked reset$( [ "$held" = 1 ] || printf s) when its entry was written, fewer than --use $USE" 1
        if [ -z "$STOP" ] && [ "$stop" = "$old_default" ]; then
          [ "$USE" -ge 1 ] || die "--use 0 needs a --stop: with no reset to use there is no banked count to stop at" 1
          stop=banked:$((held - USE))
        fi
        use=$USE
      fi
      [ -z "$STOP" ] || stop=$STOP
    fi
    if ended=$(fm_carve_out_ended "$stop" "$(banked_now "$instance" "$T3_HOME")" "$(fm_carve_out_now)"); then
      die "$instance: $ended, so the entry would already have ended" 1
    fi
    write_lines "$(lines_with "$instance" "$(entry_line "$instance" "$use" "$held" "$treat" "$stop" "$said" "$WORDS")")"
    printf 'reset carve-out: %s %s: %s, use %s of %s banked resets, stops at %s\n' \
      "$instance" "$( [ "$MODE" = add ] && printf added || printf changed)" "$treat" "$use" "$held" "$stop"
    ;;
  end)
    find_entry "$ACCOUNT"
    IFS='	' read -r instance _ <<< "$ENTRY"
    write_lines "$(lines_with "$instance" '')"
    printf 'reset carve-out: %s ended\n' "$instance"
    ;;
  list)
    states "$T3_HOME" | jq -r '"\(.instance) state=\(.state) treat=\(.treat) use=\(.use)/\(.held) applied=\(.applied // "-") banked=\(.banked // "-") can-apply=\(if .can_apply then "yes" else "no" end) stop=\(.stop) said=\(.said) words=\(.words)"
      + (if .why then " why=\(.why)" else "" end)'
    ;;
  digest)
    states "$T3_HOME" | jq -rs '
      def words: if (.words | length) > 200 then .words[0:197] + "..." else .words end;
      def stop: if (.stop | startswith("banked:")) then "until T3 shows \(.stop | ltrimstr("banked:")) banked" else "until \(.stop | ltrimstr("at:"))" end;
      def treat:
        if .treat == "takes-every-job" then
          (if .can_apply then "takes every job, fit or not"
           else "takes every job once a reset can be applied; none can now (\(if .banked == null then "T3 does not say what it holds" elif .banked == 0 then "none banked" else "its \(.use) used" end)), so first in line, must fit" end)
        else "first in line, must fit" end;
      [.[] | select(.state != "ended")] as $up | [.[] | select(.state == "ended")] as $ended |
      ([$ended[] | "\(.instance): \(.why)"] | join("; ")) as $gone |
      "RESET CARVE-OUTS (checked before sizing; an account with none is sized normally): "
      + (if ($up | length) == 0 then "none standing"
         else ([$up[] | "\(.instance) \(treat), "
             + (if .use == 0 then "no reset to use" else "use \(.use) of \(.held) resets (\(.applied // "?") used, \(.banked // "?") banked now)" end)
             + " \(stop); his words \(.said): \"\(words)\""] | join("; "))
           + ". Their weekly scores read inflated on purpose"
         end)
      + (if $gone == "" then "" else ". Ended, to remove: \($gone)" end)
      + ". bin/fm-reset-carve-out.sh list"'
    ;;
  allows)
    instance=$(resolve "$ACCOUNT" "$T3_HOME")
    [ -n "$instance" ] || instance=$ACCOUNT
    [ -n "$(entry_of "$instance")" ] || { printf 'no: %s has no reset carve-out, so no reset is to be applied on it\n' "$instance"; exit 1; }
    states "$T3_HOME" | jq -r --arg i "$instance" 'select(.instance == $i) |
      if .can_apply then "yes: \(.instance) \(.treat), use \(.use) of \(.held) resets (\(.applied) used, \(.banked) banked now), stop \(.stop); his words \(.said): \(.words)"
      elif .state == "ended" then "no: \(.instance)'"'"'s carve-out has ended: \(.why)"
      elif .banked == null then "no: T3 does not say what \(.instance) holds"
      elif .banked == 0 then "no: \(.instance) holds no banked reset"
      else "no: \(.instance) has used the \(.use) reset\(if .use == 1 then "" else "s" end) its carve-out allows" end' |
      { IFS= read -r line; printf '%s\n' "$line"; case "$line" in yes:*) exit 0 ;; *) exit 1 ;; esac; }
    ;;
  *) die "unknown command: $MODE (add, change, end, list, digest, allows)" ;;
esac
