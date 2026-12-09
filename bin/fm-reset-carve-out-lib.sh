# shellcheck shell=bash
# fm-reset-carve-out-lib.sh - the single owner of the reset carve-out file,
# config/reset-carve-outs: one entry per account (a T3 Claude or Codex
# provider instance) that the captain has told firstmate to treat specially
# because he means to use banked resets on it (docs/configuration.md "Reset
# carve-outs"), and of when an entry has ended. bin/fm-reset-carve-out.sh owns
# writing the file; quota_weekly and quota_carve_out in bin/fm-quota-axi-lib.sh
# own what a standing entry does to the weekly score, and bin/fm-size.sh pick
# owns what its treatment does to a start.
# Usage: . bin/fm-reset-carve-out-lib.sh (sources bin/fm-claude-login-lib.sh and
# bin/fm-quota-axi-lib.sh, whose quota_epoch reads every time)
#
# File format: `#` lines are the file's note and are ignored; every other line
# is one entry,
#   <instance> use=<n>/<held> treat=<treatment> stop=<stop> said=<iso> words=<text>
# where
#   <instance>  the T3 provider instance id (driver claudeAgent or codex);
#   use=        how many banked resets the captain said to use, out of how
#               many the account held when the entry was written;
#   treat=      how the account is used meanwhile:
#                 takes-every-job        every job starts there, fit or not,
#                                        while it can still apply a reset;
#                 first-in-line-must-fit it is first in line, but a job starts
#                                        there only when it fits;
#   stop=       when the entry ends: banked:<n> (T3 shows the account holding
#               <n> banked resets or fewer) or at:<iso> (that time);
#   said=       when the captain said it;
#   words=      the captain's words, to the end of the line.
# An account has at most one entry.
#
# Banked resets are the ones that refill the account's week, from T3's saved
# reading <t3-home>/caches/<instance>.json usageLimits.resetCredits, the data
# T3's usage card shows: for Claude the options of kind weekly or full (a
# Fable reset refills only the Fable allowance and never counts), for Codex
# the reading's availableCount.
#
# An entry ends by itself at its stop point, with no one touching it; nothing
# else ends it. A standing entry can apply a reset while T3 shows the account
# holding at least one banked reset and fewer of the ones it was told to use
# are spent than use= allows (applied = held - banked now, never below 0).
#
# fm_carve_out_lines <config-dir>
#   Prints each entry as `<instance>\t<use>\t<held>\t<treat>\t<stop>\t<said>\t<words>`.
#   Prints nothing and returns 0 when the file is absent. A malformed file
#   prints one `<file>: line <n>: <why>` line on stderr and returns 1,
#   printing nothing.
#
# fm_carve_out_driver <config-dir> <t3-home> <instance>
#   Prints the instance's driver (claudeAgent or codex) and returns 0 when
#   T3's settings at <t3-home> are the signed-in server's
#   (fm_claude_login_t3_settings) and name that instance with one of those
#   drivers; else returns 1 with FM_CLAUDE_LOGIN_WHY saying why.
#
# fm_carve_out_banked <t3-home> <instance> <driver>
#   `<count>\t<soonest expiry or empty>` of the banked resets above, from T3's
#   saved reading; `0\t` when the reading reports reset credits but none of
#   these; nothing when it says nothing about resets. The caller has already
#   checked <t3-home> is the signed-in server's (fm_carve_out_driver).
#
# fm_carve_out_ended <stop> <banked-count|''> <now>
#   Prints why the entry has ended (one phrase) and returns 0, or returns 1
#   while it stands. A banked stop with no banked count known stands.
#
# fm_carve_outs_json <config-dir> [t3-home-setting]
#   The entries that have not ended, in the file's order, as the JSON array
#   quota_carve_out reads:
#     [{instance, driver, use, held, treat, stop, said, words, banked,
#       applied, can_apply, ids: [...]}]
#   banked is the count above now, or null when T3's settings for the
#   instance are not the signed-in server's or its reading says nothing about
#   resets; applied and can_apply follow from it (null and false when banked
#   is null). ids are every name a quota reader may know the account by: the
#   instance id (a quota row names it among its t3Instances, bin/fm-quota.sh)
#   and, for Claude, `root:<login folder>` (fm_claude_login_t3_root,
#   normalized, so the ordinary login is `root:`). Prints `[]` with no file.
#   A malformed file prints `[]`, warns once on stderr, and returns 1, so a
#   ranking that ignores the return still ranks on real figures.
#   FM_CARVE_OUT_NOW pins the clock (epoch seconds).

FM_CARVE_OUT_FILE=reset-carve-outs

# shellcheck source=bin/fm-claude-login-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-claude-login-lib.sh"
# shellcheck source=bin/fm-quota-axi-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-quota-axi-lib.sh"

fm_carve_out_now() { printf '%s' "${FM_CARVE_OUT_NOW:-$(date +%s)}"; }

# fm_carve_out_epoch <iso>: epoch seconds, or nothing.
fm_carve_out_epoch() {
  jq -rn --arg t "$1" "$FM_QUOTA_WEEKLY_JQ"'$t | quota_epoch // empty' 2>/dev/null
}

FM_CARVE_OUT_ISO='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})$'

# fm_carve_out_stop_valid <stop>: returns 0 for banked:<n> or at:<iso>.
fm_carve_out_stop_valid() {
  case "$1" in
    banked:*) [[ ${1#banked:} =~ ^[0-9]+$ ]] ;;
    at:*) [[ ${1#at:} =~ $FM_CARVE_OUT_ISO ]] ;;
    *) return 1 ;;
  esac
}

fm_carve_out_lines() {  # <config-dir>
  local file="$1/$FM_CARVE_OUT_FILE" line n=0 instance rest out='' key value
  local use treat stop said words
  local form='<instance> use=<n>/<held> treat= stop= said= words='
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *[[:cntrl:]]*) printf '%s: line %s: a control character\n' "$file" "$n" >&2; return 1 ;; esac
    instance=${line%% *}
    rest=${line#"$instance"}
    rest=${rest# }
    if ! [[ $instance =~ ^[A-Za-z0-9_-]+$ ]]; then
      printf '%s: line %s: expected %s\n' "$file" "$n" "$form" >&2
      return 1
    fi
    use='' treat='' stop='' said='' words=''
    for key in use treat stop said; do
      value=${rest%% *}
      if [ "${value%%=*}" != "$key" ] || [ "$value" = "$key" ]; then
        printf '%s: line %s: expected %s= next (%s)\n' "$file" "$n" "$key" "$form" >&2
        return 1
      fi
      printf -v "$key" '%s' "${value#*=}"
      if [ "$value" = "$rest" ]; then rest=''; else rest=${rest#"$value" }; fi
    done
    case "$rest" in words=?*) words=${rest#words=} ;; *)
      printf '%s: line %s: no words= (the captain'"'"'s words)\n' "$file" "$n" >&2; return 1 ;; esac
    if ! [[ $use =~ ^[0-9]+/[0-9]+$ ]] || [ "${use%/*}" -gt "${use#*/}" ]; then
      printf '%s: line %s: use= must be <n>/<held> with n no more than held\n' "$file" "$n" >&2
      return 1
    fi
    case "$treat" in takes-every-job|first-in-line-must-fit) ;; *)
      printf '%s: line %s: treat= must be takes-every-job or first-in-line-must-fit\n' "$file" "$n" >&2; return 1 ;; esac
    if ! fm_carve_out_stop_valid "$stop"; then
      printf '%s: line %s: stop= must be banked:<n> or at:<iso time>\n' "$file" "$n" >&2
      return 1
    fi
    if ! [[ $said =~ $FM_CARVE_OUT_ISO ]]; then
      printf '%s: line %s: said= must be an ISO time\n' "$file" "$n" >&2
      return 1
    fi
    case "$out" in "$instance	"*|*"
$instance	"*) printf '%s: line %s: %s has two entries\n' "$file" "$n" "$instance" >&2; return 1 ;; esac
    out+="$instance	${use%/*}	${use#*/}	$treat	$stop	$said	$words
"
  done < "$file"
  printf '%s' "$out"
}

# shellcheck disable=SC2034  # FM_CLAUDE_LOGIN_WHY is the caller's output.
fm_carve_out_driver() {  # <config-dir> <t3-home> <instance>
  local driver
  fm_claude_login_t3_settings "$1" "$2" || return 1
  driver=$(jq -r --arg id "$3" '.providerInstances[$id].driver // empty' "$2/userdata/settings.json" 2>/dev/null) || driver=
  case "$driver" in
    claudeAgent|codex) printf '%s' "$driver" ;;
    '') FM_CLAUDE_LOGIN_WHY="T3 provider settings at $2/userdata/settings.json have no instance '$3'"; return 1 ;;
    *) FM_CLAUDE_LOGIN_WHY="T3 instance '$3' runs driver '$driver', which has no banked resets"; return 1 ;;
  esac
}

fm_carve_out_banked() {  # <t3-home> <instance> <driver>
  jq -r --arg d "$3" '.usageLimits.resetCredits // null |
    if . == null or (.availableCount | type) != "number" then empty
    elif $d == "codex" then "\(.availableCount)\t\(.nextExpiresAt // "")"
    else [.options[]? | select((.kind == "weekly" or .kind == "full") and (.availableCount // 0) > 0)] as $w |
      "\([$w[].availableCount] | add // 0)\t\([$w[].expiresAt | select(type == "string")] | sort | first // "")" end' \
    "$1/caches/$2.json" 2>/dev/null
}

fm_carve_out_ended() {  # <stop> <banked-count|''> <now>
  local at
  case "$1" in
    banked:*)
      if [ -n "$2" ] && [ "$2" -le "${1#banked:}" ]; then
        printf 'T3 shows %s banked reset%s, its stop point' "$2" "$( [ "$2" = 1 ] || printf s)"
        return 0
      fi
      ;;
    at:*)
      at=$(fm_carve_out_epoch "${1#at:}")
      if [ -n "$at" ] && [ "$3" -ge "$at" ]; then
        printf 'its stop time %s has passed' "${1#at:}"
        return 0
      fi
      ;;
  esac
  return 1
}

fm_carve_outs_json() {  # <config-dir> [t3-home-setting]
  local config=$1 lines t3_home instance use held treat stop said words root json='[]' why
  local now driver banked count
  if ! lines=$(fm_carve_out_lines "$config" 2>/dev/null); then
    why=$(fm_carve_out_lines "$config" 2>&1 >/dev/null | head -1)
    printf 'warning: reset carve-outs ignored, ranking on real figures: %s\n' "$why" >&2
    printf '[]\n'
    return 1
  fi
  [ -n "$lines" ] || { printf '[]\n'; return 0; }
  now=$(fm_carve_out_now)
  t3_home=$(fm_claude_login_default_t3_home "${2:-}" "$config")
  while IFS='	' read -r instance use held treat stop said words; do
    root=''
    count=''
    if driver=$(fm_carve_out_driver "$config" "$t3_home" "$instance"); then
      banked=$(fm_carve_out_banked "$t3_home" "$instance" "$driver")
      count=${banked%%	*}
      if [ "$driver" = claudeAgent ] && fm_claude_login_t3_root "$config" "$t3_home" "$instance"; then
        root="root:$FM_CLAUDE_LOGIN_ROOT"
      fi
    else
      driver=''
    fi
    ! fm_carve_out_ended "$stop" "$count" "$now" >/dev/null || continue
    json=$(jq -c --arg i "$instance" --arg d "$driver" --argjson u "$use" --argjson h "$held" --arg t "$treat" \
      --arg st "$stop" --arg s "$said" --arg w "$words" --arg root "$root" --arg b "$count" '
      (if $b == "" then null else ($b | tonumber) end) as $banked |
      (if $banked == null then null else ([$h - $banked, 0] | max) end) as $applied |
      . + [{instance: $i, driver: (if $d == "" then null else $d end), use: $u, held: $h, treat: $t, stop: $st,
            said: $s, words: $w, banked: $banked, applied: $applied,
            can_apply: ($banked != null and $banked >= 1 and $applied < $u),
            ids: ([$i] + (if $root != "" then [$root] else [] end))}]' <<< "$json") || {
      printf '[]\n'
      return 1
    }
  done <<< "$lines"
  printf '%s\n' "$json"
}
