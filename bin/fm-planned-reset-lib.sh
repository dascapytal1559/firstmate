# shellcheck shell=bash
# fm-planned-reset-lib.sh - the single owner of reading config/claude-planned-resets,
# the Claude accounts whose weekly score reads inflated on purpose because the
# captain plans to apply a banked weekly reset on them (docs/configuration.md
# "Planned resets"), and of when such a mark has ended. bin/fm-planned-reset.sh
# owns writing the file; quota_weekly and quota_planned_reset in
# bin/fm-quota-axi-lib.sh own what a standing mark does to the score.
# Usage: . bin/fm-planned-reset-lib.sh (sources bin/fm-claude-login-lib.sh and
# bin/fm-quota-axi-lib.sh, whose quota_epoch reads every time)
#
# File format: `#` lines are the file's note and are ignored; every other line
# is one mark,
#   <instance> reset=<iso> expires=<iso> credits=<n|-> set=<iso> words=<text>
# where <instance> is the T3 provider instance id of a Claude account, reset=
# the account's weekly (seven_day) reset time the mark was set against,
# expires= when the banked weekly reset it plans to use expires, credits= how
# many banked weekly resets the account held then (- when T3 did not say),
# set= when it was set, and words= the captain's words, to the end of the line.
#
# A mark has ended, with no one touching it, once any of these holds:
#   - now is at or past expires= (the banked reset can no longer be applied,
#     so the allowance is no longer going to be thrown away);
#   - T3's reading shows fewer banked weekly resets than credits= (one was
#     applied);
#   - now is at or past reset= (the week rolled over);
#   - the account's weekly reset no longer matches reset= (a fresh week
#     started early: the reset was applied). quota_planned_reset checks this
#     one against each quota row; the first three are checked here, so they
#     hold for an account with no current reading too.
#
# fm_planned_reset_lines <config-dir>
#   Prints each mark as `<instance>\t<reset>\t<expires>\t<credits>\t<set>\t<words>`.
#   Prints nothing and returns 0 when the file is absent. A malformed file
#   prints one `<file>: line <n>: <why>` line on stderr and returns 1,
#   printing nothing.
#
# fm_planned_reset_banked <t3-home> <instance>
#   The account's banked weekly resets from T3's saved reading
#   (<t3-home>/caches/<instance>.json usageLimits.resetCredits, the data T3's
#   usage card shows): `<soonest expiresAt>\t<total available>` over the
#   options of kind weekly that are still available, else nothing. The caller
#   has already checked <t3-home> is the signed-in server's
#   (fm_claude_login_t3_root does).
#
# fm_planned_reset_ended <reset> <expires> <credits> <banked-count|''> <now>
#   Prints why the mark has ended (one phrase) and returns 0, or returns 1
#   while it still stands on these three checks.
#
# fm_planned_resets_json <config-dir> [t3-home-setting]
#   The marks that have not ended as the JSON array quota_planned_reset reads:
#     [{instance, reset, expires, set, words, ids: [...]}]
#   ids are every name a quota reader may know that account by: the instance
#   id; quota-axi's account key for it (the id in lower case, as
#   bin/fm-quota.sh keys a lane); `default` when it is the standing Claude
#   instance (fm_claude_login_standing_instance), whose row is the ordinary
#   one; and `root:<login folder>` (fm_claude_login_t3_root, normalized, so
#   the ordinary login is `root:`) when T3's settings name it. Prints `[]`
#   with no file. A malformed file prints `[]`, warns once on stderr, and
#   returns 1, so a ranking that ignores the return still ranks on real
#   figures. FM_PLANNED_RESET_NOW pins the clock (epoch seconds).

FM_PLANNED_RESET_FILE=claude-planned-resets

# shellcheck source=bin/fm-claude-login-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-claude-login-lib.sh"
# shellcheck source=bin/fm-quota-axi-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-quota-axi-lib.sh"

fm_planned_reset_now() { printf '%s' "${FM_PLANNED_RESET_NOW:-$(date +%s)}"; }

# fm_planned_reset_epoch <iso>: epoch seconds, or nothing.
fm_planned_reset_epoch() {
  jq -rn --arg t "$1" "$FM_QUOTA_WEEKLY_JQ"'$t | quota_epoch // empty' 2>/dev/null
}

fm_planned_reset_lines() {  # <config-dir>
  local file="$1/$FM_PLANNED_RESET_FILE" line n=0 instance rest out='' key value
  local reset expires credits set words
  local iso='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})$'
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *[[:cntrl:]]*) printf '%s: line %s: a control character\n' "$file" "$n" >&2; return 1 ;; esac
    instance=${line%% *}
    rest=${line#"$instance"}
    rest=${rest# }
    if ! [[ $instance =~ ^[A-Za-z0-9_-]+$ ]]; then
      printf '%s: line %s: expected <instance> reset= expires= credits= set= words=\n' "$file" "$n" >&2
      return 1
    fi
    reset='' expires='' credits='' set='' words=''
    for key in reset expires credits set; do
      value=${rest%% *}
      if [ "${value%%=*}" != "$key" ] || [ "$value" = "$key" ]; then
        printf '%s: line %s: expected %s= next (<instance> reset= expires= credits= set= words=)\n' "$file" "$n" "$key" >&2
        return 1
      fi
      printf -v "$key" '%s' "${value#*=}"
      if [ "$value" = "$rest" ]; then rest=''; else rest=${rest#"$value" }; fi
    done
    case "$rest" in words=?*) words=${rest#words=} ;; *)
      printf '%s: line %s: no words= (the captain'"'"'s words)\n' "$file" "$n" >&2; return 1 ;; esac
    if ! [[ $reset =~ $iso ]] || ! [[ $expires =~ $iso ]] || ! [[ $set =~ $iso ]]; then
      printf '%s: line %s: reset=, expires= and set= must be ISO times\n' "$file" "$n" >&2
      return 1
    fi
    if ! [[ $credits =~ ^([0-9]+|-)$ ]]; then
      printf '%s: line %s: credits= must be a count or -\n' "$file" "$n" >&2
      return 1
    fi
    case "$out" in "$instance	"*|*"
$instance	"*) printf '%s: line %s: %s is marked twice\n' "$file" "$n" "$instance" >&2; return 1 ;; esac
    out+="$instance	$reset	$expires	$credits	$set	$words
"
  done < "$file"
  printf '%s' "$out"
}

fm_planned_reset_banked() {  # <t3-home> <instance>
  jq -r '[.usageLimits.resetCredits.options[]? | select(.kind == "weekly" and (.availableCount // 0) > 0)] as $w |
    if ($w | length) == 0 then empty
    else "\([$w[].expiresAt | select(type == "string")] | sort | first // "")\t\([$w[].availableCount] | add)" end' \
    "$1/caches/$2.json" 2>/dev/null
}

fm_planned_reset_ended() {  # <reset> <expires> <credits> <banked-count|''> <now>
  local at
  at=$(fm_planned_reset_epoch "$2")
  if [ -n "$at" ] && [ "$5" -ge "$at" ]; then
    printf 'its banked reset expired at %s' "$2"
    return 0
  fi
  if [ "$3" != - ] && [ -n "$4" ] && [ "$4" -lt "$3" ]; then
    printf 'a banked reset was applied (%s left of %s)' "$4" "$3"
    return 0
  fi
  at=$(fm_planned_reset_epoch "$1")
  if [ -n "$at" ] && [ "$5" -ge "$at" ]; then
    printf 'its week rolled over'
    return 0
  fi
  return 1
}

fm_planned_resets_json() {  # <config-dir> [t3-home-setting]
  local config=$1 lines standing t3_home instance reset expires credits set words root json='[]' why
  local now banked count trusted
  if ! lines=$(fm_planned_reset_lines "$config" 2>/dev/null); then
    why=$(fm_planned_reset_lines "$config" 2>&1 >/dev/null | head -1)
    printf 'warning: planned resets ignored, ranking on real figures: %s\n' "$why" >&2
    printf '[]\n'
    return 1
  fi
  [ -n "$lines" ] || { printf '[]\n'; return 0; }
  now=$(fm_planned_reset_now)
  standing=$(fm_claude_login_standing_instance "$config" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-t3-mcp.mjs")
  t3_home=$(fm_claude_login_default_t3_home "${2:-}" "$config")
  while IFS='	' read -r instance reset expires credits set words; do
    root=null
    count=''
    trusted=0
    if fm_claude_login_t3_root "$config" "$t3_home" "$instance"; then
      root="\"root:$FM_CLAUDE_LOGIN_ROOT\""
      trusted=1
    fi
    if [ "$trusted" = 1 ]; then
      banked=$(fm_planned_reset_banked "$t3_home" "$instance")
      if [ -n "$banked" ]; then
        count=${banked#*	}
      elif jq -e '.usageLimits.resetCredits.availableCount | type == "number"' "$t3_home/caches/$instance.json" >/dev/null 2>&1; then
        count=0
      fi
    fi
    ! fm_planned_reset_ended "$reset" "$expires" "$credits" "$count" "$now" >/dev/null || continue
    json=$(jq -c --arg i "$instance" --arg r "$reset" --arg e "$expires" --arg s "$set" --arg w "$words" \
      --arg standing "$standing" --argjson root "$root" '
      . + [{instance: $i, reset: $r, expires: $e, set: $s, words: $w,
            ids: ([$i, ($i | ascii_downcase | gsub("[^a-z0-9:_-]"; "-") | .[0:96])]
                  + (if $i == $standing then ["default"] else [] end)
                  + (if $root != null then [$root] else [] end) | unique)}]' <<< "$json") || {
      printf '[]\n'
      return 1
    }
  done <<< "$lines"
  printf '%s\n' "$json"
}
