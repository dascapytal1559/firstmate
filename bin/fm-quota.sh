#!/usr/bin/env bash
# fm-quota.sh - every FirstMate quota read, answered from the usage readings
# T3 Code already keeps, so no vendor's limits are fetched twice.
#
# Usage:
#   fm-quota.sh [--t3-home <dir>] [--cached] [--instance <id> | --login <provider>:<dir>] [--] [quota-axi arguments]
#   fm-quota.sh snapshot [--t3-home <dir>] [--cached] [--instance <id> | --login <provider>:<dir>]
#   fm-quota.sh weekly [--t3-home <dir>] [--cached] [--instance <id> | --login <provider>:<dir>]
#
# T3 Code reads every account's usage limits (about every five minutes
# while the Mac is in use, and when asked) and saves each provider
# instance's latest reading in <t3-home>/caches/<instance>.json under
# usageLimits. This script turns those
# saved readings into a quota-axi cache-format snapshot and runs
#   QUOTA_AXI_SNAPSHOT=<snapshot> quota-axi <arguments>
# so quota-axi computes spendPriority, runway, confidence, pace, and its
# compact TOON from T3's numbers exactly as from a live read, and never asks a
# vendor itself. docs/configuration.md "Quota readings from T3" owns the
# operator contract; this header owns the mechanics.
#
# Where the readings come from:
#   <t3-home> is --t3-home, else fm_claude_login_default_t3_home (the signed-in
#   T3 server's own data folder; bin/fm-claude-login-lib.sh owns it). When
#   config/t3code-token names an environment id, <t3-home>/userdata/
#   environment-id must match it, so another T3 install is never read.
#   Every caches/*.json carrying instanceId is one instance's reading; one
#   with no usageLimits (T3 sometimes saves an instance without it), and an
#   instance <t3-home>/userdata/settings.json lists (providerInstances) with
#   no saved file at all, is an instance with no usable reading. Its provider
#   comes from its usageDriver, else its driver:
#   claudeAgent -> claude, codex -> codex, antigravity -> agy, grok -> grok.
#   Any other driver, and an instance T3 has disabled, is not read.
#
# Honest age, never a relabelled old number:
#   Each reading keeps T3's own checkedAt as its refreshedAt, which quota-axi
#   prints as `reused, last refreshed <time>`; bin/fm-quota-axi-lib.sh
#   "Freshness" owns the trust levels this gives, and quota_trust there reads
#   them back from any row.
#   Asking T3 to read again: when a chosen reading is missing or older than
#   FM_QUOTA_MAX_AGE seconds (default 600, two missed T3 refreshes), one
#   `bin/fm-t3-mcp.mjs usage-refresh --max-age <that> --instance <id>...`
#   (the T3 fork's t3_usage_limits_refresh, which reads even while the Mac
#   is locked) names every such instance of the providers asked about (a
#   run's --provider, else every provider), bounded by REFRESH_SECONDS (3,
#   so the shortest caller's whole read, lane capacity's 5 s, still has room
#   for its answer; a slower read T3 saves for the next call), and the
#   readings are then read again. A fresh reading asks nothing, and nor does
#   --cached, which answers from the saved readings alone (no network call).
#   Last known: a reading still older than that limit after the ask, up to
#   a week old, stays in the snapshot with its real refreshedAt (state
#   fresh, as quota-axi would otherwise call every figure unknown), and one
#   `fm-quota: ... used as last known` line on stderr gives its age and why
#   T3 did not read it again (no config/t3code-token, no node, the client's
#   error or timeout, or T3's state and error for that instance: failed,
#   waiting with its next try, or unavailable). A failed T3
#   read keeps its last figures (unavailable probeFailed with windows), so
#   it is aged like any reading.
#   Rolled forward: a window whose reset passed at most FM_QUOTA_MAX_AGE
#   seconds ago counts as a fresh window (0% used, its reset moved on by
#   whole window lengths), with one `fm-quota: ... counted as a fresh window`
#   line; what was used since is then no more unknown than in a measured
#   reading.
#   Window unknown: a window whose reset passed longer ago than
#   FM_QUOTA_MAX_AGE (what was used since is unknown), whose reset passed
#   with no length to roll it by, or whose reset cannot be read keeps no
#   figures in the snapshot, so quota-axi reports that window unknown (it
#   refuses a provider's whole snapshot over a window whose reset has
#   passed). The reading's other windows still answer, so a last-known
#   reading keeps its weekly figures after a 5-hour reset passes; one
#   `fm-quota: ... that window counted as unknown` line per window says why.
#   Left out of the snapshot: a reading over a week old, one T3 marks
#   unavailable for any other reason or with no windows, one with no
#   windows, one from the future, one whose windows this script cannot map,
#   and one whose every window is unknown. Leaving out that reading alone
#   keeps the provider's other accounts answering.
#   An account with no other usable reading is then reported by quota-axi as
#   `unavailable` with `not_in_snapshot` (an unknown, never a fresh figure),
#   and one `fm-quota: <why>; reported unknown` line per reading on stderr
#   says why. A note ends in `; reported unknown` (as do the notes that T3's
#   data belongs to another server and that no instance answers a selected
#   account), `; used as last known`, `; counted as a fresh window` or
#   `; that window counted as unknown`, so a reader takes the one it needs by
#   that ending. Two notes end otherwise: no T3 readings at all
#   (`; every provider reported unknown`, which a reader of `reported
#   unknown` takes too) and several accounts with none the standing one
#   (`so every one is its own lane`).
#   There is no fallback to a live vendor read: T3 is the only
#   reader. quota-axi computes pace at its own clock, so a kept reading's
#   figures are as far behind as its age; the attention line shows how far.
#
# Window mapping (T3 window -> quota-axi window, both as each provider's own
# quota-axi reader names them):
#   claude  five_hour -> five_hour, seven_day -> seven_day, seven_day_<model>
#           -> model:<model>, monthly_spend -> extra_usage; any other id stays
#           an unfamiliar window, which quota-axi reports as partial.
#   codex   a 300-minute window -> five_hour, 10080 -> weekly, another length
#           -> window:<hours>h; a window with no length (T3's monthly
#           `individual` credit limit) cannot be named the way quota-axi's
#           Codex reader names it, so that reading is left out as unknown.
#   agy     Antigravity's buckets keep quota-axi's groups: Gemini (`gemini`,
#           or `gemini_argon`), Claude/GPT (`claude_gpt`), else the group's
#           own name; 300 minutes -> _5h, 10080 -> _weekly. The Claude/GPT
#           group stays an agy scope and is never a Claude account.
#   grok    subscription -> credits (the all_products bound).
#   Percentages are whole numbers, as quota-axi rounds them.
#
# Lanes: T3 instances reading the same account (same provider and sign-in
# email) are one account, answered by its freshest reading. A provider with
# one account is its ordinary row. A provider with several (Claude's
# claudeAgent, claudeSecond, claudeThird) keeps its standing instance's
# account as the ordinary row (accountKey default) - for claude
# fm_claude_login_standing_instance, for another provider its
# config/t3code-instances line - and every other account as its own lane,
# accountKey the answering instance id in lowercase.
# With --json, every provider row of quota-axi's report also carries
# t3Instance, the T3 instance whose reading answered it (the reading's
# sourcesTried, which quota-axi does not keep), and t3Instances, every T3
# instance signed in to that account, so a reader knows exactly which
# account a row is, an unkeyed one included.
#
# Selecting one account:
#   --instance <id>          only that T3 instance's reading, as its
#                            provider's ordinary row.
#   --login <provider>:<dir> only the reading of the T3 instance of that
#                            provider (claude or codex) whose homePath in
#                            <t3-home>/userdata/settings.json is <dir>; an
#                            empty <dir> or `ordinary` is the ordinary login
#                            (~/.claude or ~/.codex, homePath empty).
#   With neither, every account T3 reads.
#
# Running quota-axi: the arguments pass through unchanged, except that with
# no --provider the providers T3 reads are named, so the many providers T3
# does not read are not each reported as missing. With --provider (as
# `--provider <p>[,<p>...]` or `--provider=<p>`), only those providers' readings
# are read, noted, and asked for again. `auth` (credential state,
# not limits) and --profile-only are refused: run quota-axi itself for those.
# QUOTA_AXI_CLAUDE_PROFILES, QUOTA_AXI_CODEX_HOMES, QUOTA_AXI_CLAUDE_SWAP,
# CLAUDE_CONFIG_DIR and CODEX_HOME are removed from quota-axi's environment,
# since the snapshot alone answers. The exit status is quota-axi's (1 when no
# provider it was asked for could be answered); 2 is a usage error, and 127
# a missing quota-axi or jq.
#
# snapshot prints the snapshot JSON itself, with the same stderr notes.
#
# weekly prints the weekly score of every scope of every account, the number
# the quota-array-dispatch skill ranks candidates by, from one
# `quota-axi --full --json` run on the same snapshot:
#   weekly:
#     provider=<p> [account=<key>] scope=<scope> weeklyScore=<n|unknown> windows=<ids> [inflated=planned-reset] [trust=last-known age=<n>s] [why=<reason>]
# account= is the row's accountKey when the snapshot names one; the standing
# Claude account's row, which quota-axi keys `default`, is printed by the T3
# instance that answered it (t3Instance) in lowercase, as the other lanes
# are (claudesecond), else `default` when no instance is known. quota_weekly
# in bin/fm-quota-axi-lib.sh owns the score; inflated=planned-reset marks a
# score counting an extra week for a standing planned-reset mark
# (bin/fm-planned-reset.sh) on any of the row's t3Instances; trust=last-known marks a
# row answered by a last-known reading, which ranks below every measured one.
# A provider quota-axi could not answer prints no line, and the exit status is
# quota-axi's.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-$FM_ROOT}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"

# shellcheck source=bin/fm-claude-login-lib.sh
. "$SCRIPT_DIR/fm-claude-login-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-quota-axi-lib.sh
. "$SCRIPT_DIR/fm-quota-axi-lib.sh"
# shellcheck source=bin/fm-planned-reset-lib.sh
. "$SCRIPT_DIR/fm-planned-reset-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 2; }
usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "${BASH_SOURCE[0]}"
}

MAX_AGE=$(fm_quota_max_age) || die "FM_QUOTA_MAX_AGE must be a whole number of seconds above 0, up to a week"
REFRESH_SECONDS=3
NOW=${FM_QUOTA_NOW:-$(date +%s)}

# The snapshot builder. Input: one object per reading, {instanceId, driver,
# usageDriver, enabled, email, authStatus, usageLimits}, then one per
# instance T3's settings list, {instanceId, driver, usageDriver, enabled,
# configured: true}, which stands for a reading only when no saved one has
# its instanceId. Arguments: $now, $maxAge,
# $standing ({provider: instance}), $select (null, {instance}, or
# {provider, instances}), $only (null, or the providers asked about). Output:
# {snapshot, notes, refresh, providers}. Prepend FM_QUOTA_WEEKLY_JQ, whose
# quota_epoch reads every time.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_BUILD='
  def age($s): if $s < 120 then "\($s)s" elif $s < 7200 then "\($s / 60 | floor)m"
    elif $s < 172800 then "\($s / 3600 | floor)h" else "\($s / 86400 | floor)d" end;
  def providerOf: {claudeAgent: "claude", codex: "codex", antigravity: "agy", grok: "grok"}[.usageDriver // .driver // ""];
  def labelOf: {claude: "Claude", codex: "Codex", agy: "Antigravity", grok: "Grok"}[.];
  def slug: ascii_downcase | gsub("[^a-z0-9]+"; "_") | gsub("^_+|_+$"; "");
  def pct: (if . < 0 then 0 elif . > 100 then 100 else . end) | round;
  def hours($m): ($m / 60) as $h | if ($h | floor) == $h then "\($h)" else "\($h * 100 | round / 100)" end;
  def numbers($w): ($w.usedPercent | pct) as $u |
    {percentUsed: $u, percentRemaining: (100 - $u)} + (if $w.resetsAt then {resetsAt: $w.resetsAt} else {} end);
  def claudeWindow:
    if .id == "five_hour" then {id: "five_hour", label: "session", kind: "session", windowSeconds: 18000}
    elif .id == "seven_day" then {id: "seven_day", label: "week", kind: "weekly", windowSeconds: 604800}
    elif .id == "monthly_spend" then {id: "extra_usage", label: "extra usage", kind: "credits"}
    elif (.id | startswith("seven_day_")) then
      {id: "model:\(.id | ltrimstr("seven_day_") | slug)",
       label: "\(.label | split(" · ") | last) week", kind: "model", windowSeconds: 604800}
    else {id: .id, label: .label, kind: "unknown"} end;
  def codexWindow:
    if .windowDurationMins == 300 then {id: "five_hour", label: "session", kind: "session", windowSeconds: 18000}
    elif .windowDurationMins == 10080 then {id: "weekly", label: "week", kind: "weekly", windowSeconds: 604800}
    elif (.windowDurationMins | type) == "number" and .windowDurationMins > 0 then
      hours(.windowDurationMins) as $h |
      {id: "window:\($h)h", label: "\($h)h window", kind: "unknown", windowSeconds: (.windowDurationMins * 60)}
    else null end;
  def agyWindow:
    ("\(.label | split(" · ") | first) \(.id)" | ascii_downcase) as $n |
    (if ($n | test("gemini")) and ($n | test("argon")) then {id: "gemini_argon", label: "Gemini Argon"}
     elif ($n | test("gemini")) then {id: "gemini", label: "Gemini"}
     elif ($n | test("claude|gpt|3p")) then {id: "claude_gpt", label: "Claude/GPT"}
     else (.label | split(" · ") | first) as $g | {id: ($g | slug | if . == "" then "quota" else . end), label: $g} end) as $g |
    (if .windowDurationMins == 300 then {id: "5h", label: "5-hour", kind: "session", windowSeconds: 18000}
     elif .windowDurationMins == 10080 then {id: "weekly", label: "weekly", kind: "weekly", windowSeconds: 604800}
     else {id: "unknown", label: "quota", kind: "unknown"} end) as $k |
    {id: "\($g.id)_\($k.id)", label: "\($g.label) \($k.label)", kind: $k.kind}
      + (if $k.windowSeconds then {windowSeconds: $k.windowSeconds} else {} end);
  def grokWindow:
    if .id == "subscription" then
      {id: "credits", label: (if .kind == "monthly" then "month" else "week" end),
       kind: (if .kind == "weekly" or .kind == "monthly" then .kind else "unknown" end)}
      + (if (.windowDurationMins | type) == "number" and .windowDurationMins > 0 then {windowSeconds: (.windowDurationMins * 60)} else {} end)
    else null end;
  def mapWindows($p):
    [.[] | . as $w |
      (if $p == "claude" then claudeWindow elif $p == "codex" then codexWindow
       elif $p == "agy" then agyWindow else grokWindow end) as $m |
      if $m == null then null else $m + numbers($w) end];
  # Codex ids repeat as id, id_2, id_3 when one length appears twice.
  def numberRepeats:
    reduce .[] as $w ({seen: {}, out: []};
      (.seen[$w.id] // 0) as $n |
      .seen[$w.id] = ($n + 1) |
      .out += [if $n == 0 then $w else $w + {id: "\($w.id)_\($n + 1)"} end]) | .out;

  # A window whose reset has passed has refilled since T3 read it: counted as
  # a fresh window (none used, its reset rolled on by whole lengths) when the
  # reset is at most $maxAge ago, else marked stale (what was used since is
  # unknown), or, with no length to roll by, marked passed; an unreadable
  # reset is marked too. A marked window keeps no figures, so quota-axi
  # reports it unknown while the other windows of the reading still answer.
  def roll:
    if .resetsAt == null then . else (.resetsAt | quota_epoch) as $t |
      if $t == null then . + {unreadable: true}
      elif $t > $now then .
      elif $now - $t > $maxAge then . + {stale: ($now - $t)}
      elif (.windowSeconds | type) == "number" and .windowSeconds > 0 then
        (((($now - $t) / .windowSeconds) | floor) + 1) as $k |
        . + {percentUsed: 0, percentRemaining: 100, resetsAt: ($t + $k * .windowSeconds | todate), rolled: true}
      else . + {passed: true} end end;
  def unknownWindow: .unreadable or .stale or .passed;
  def unknownWhy:
    if .unreadable then "has an unreadable \(.id) reset time (\(.resetsAt))"
    elif .stale then "predates its \(.id) reset at \(.resetsAt), \(age(.stale)) ago, over the \(age($maxAge)) limit, so what was used since is unknown"
    else "predates its \(.id) reset at \(.resetsAt), and that window has no length to count a fresh one by" end;
  def figuresDropped: if unknownWindow then {id, label, kind} + (if .windowSeconds then {windowSeconds} else {} end) else . end;
  # Why T3 was not able to read an old reading again, from the refresh answer.
  def refreshWhy($i):
    if $refresh == null then ""
    elif $refresh.why != null then "; T3 was not asked to read it again: \($refresh.why)"
    elif ($refresh.rows[$i] // null) == null then "; T3 did not answer for it"
    else $refresh.rows[$i] as $row |
      if $row.state == "fresh" or $row.state == "read" then "; T3 answered \($row.state) but saved no newer reading"
      else "; T3 could not read it again (\($row.state)\(if $row.retryAt then ", next try after \($row.retryAt)" else "" end)): \($row.error // "no reason given")" end
    end;

  [ (map(select(.configured | not)) as $saved
     | $saved + [.[] | select(.configured and (.instanceId as $i | all($saved[]; .instanceId != $i))) | del(.configured)])[]
    | . as $r | ($r | providerOf) as $p | select($p != null and $r.enabled != false)
    | ($r.usageLimits.checkedAt | quota_epoch) as $at
    | ($r.usageLimits.windows // []) as $raw
    | ($r.usageLimits.unavailable // null) as $gone
    | (if $p == "codex" then ($raw | mapWindows($p) | if any(. == null) then null else numberRepeats end)
       else ($raw | mapWindows($p) | map(select(. != null))) end | if . == null then null else map(roll) end) as $windows
    | [($windows // [])[] | select(unknownWindow)] as $unknown
    | {instance: $r.instanceId, provider: $p, account: "\($p)\t\($r.email // ("instance:" + $r.instanceId))",
       at: $at, checkedAt: $r.usageLimits.checkedAt,
       windows: (if $windows == null then null else [$windows[] | figuresDropped | del(.rolled)] end),
       rolled: [($windows // [])[] | select(.rolled) | .id],
       unknown: [$unknown[] | unknownWhy],
       lastKnown: ($at != null and $now - $at > $maxAge),
       age: (if $at == null then null else $now - $at end),
       # T3 is asked to read again only a reading that is missing or too old.
       old: ($r.usageLimits == null or $at == null or $now - $at > $maxAge),
       failed: (if $gone == null then null elif ($gone | type) == "object" then ($gone.message // $gone.reason // "unavailable" | tostring)
                else ($gone | tostring) end),
       why: (if $r.usageLimits == null then
               "T3 has no usage reading\(if $r.authStatus == "unauthenticated" then " (T3 reports it signed out)" else "" end)"
             # A failed read keeps its last figures (unavailable probeFailed
             # with windows), which age like any reading; anything else
             # unavailable has no figures to use.
             elif $gone != null and (($gone | type) != "object" or $gone.reason != "probeFailed" or ($raw | length) == 0) then
               "T3 could not read it (\($r.usageLimits.message // $r.usageLimits.reason // ($gone | if type == "object" then .message // .reason else . end) | tostring))"
             elif $at == null then "T3 reading has no readable time"
             elif $at > $now + 60 then "T3 reading is dated in the future (\($r.usageLimits.checkedAt))"
             elif $now - $at > $lastKnownMax then "T3 reading is \(age($now - $at)) old, over the \(age($lastKnownMax)) last-known limit"
             elif ($raw | length) == 0 then "T3 reading has no windows"
             elif $windows == null then "T3 reading has a \($p) window quota-axi has no name for"
             elif ($windows | length) == 0 then "T3 reading has no \($p) window quota-axi reads"
             elif ($unknown | length) == ($windows | length) then "T3 reading \($unknown[0] | unknownWhy)"
             else null end)} ] as $all |

  ( if $select == null then $all
    elif $select.instance then [$all[] | select(.instance == $select.instance)]
    else [$all[] | select(.provider == $select.provider and (.instance | IN($select.instances[])))] end
    | if $only == null then . else map(select(.provider | IN($only[]))) end ) as $chosen |

  # The freshest usable reading answers an account, so a measured one always
  # wins over a last-known one.
  ( [$chosen | group_by(.account)[] |
      { account: .[0].account, provider: .[0].provider, instances: [.[].instance], readings: .,
        answer: ([.[] | select(.why == null)] | sort_by(.at) | last) } ] ) as $accounts |

  ( [ $accounts | group_by(.provider)[] | . as $group |
        ($group[0].provider) as $p |
        ([$group[] | select(($standing[$p] // null) as $s | $s != null and (.instances | index($s)))] | first) as $ordinary |
        $group[] | select(.answer != null) |
        { provider: $p }
        + (if ($group | length) > 1 and ($select == null) and (. != $ordinary)
           then {accountKey: (.answer.instance | ascii_downcase | gsub("[^a-z0-9:_-]"; "-") | .[0:96])} else {} end)
        + { label: ($p | labelOf), source: "cache", windows: .answer.windows,
            state: {status: "fresh", stale: false, refreshedAt: .answer.checkedAt, sourcesTried: ["t3:\(.answer.instance)"]},
            t3Instances: .instances } ] ) as $rows |

  { snapshot: {generatedAt: ($now | todate), schemaVersion: 3, providers: [$rows[] | del(.t3Instances)]},
    lanes: [$rows[] | {provider, accountKey, t3Instance: (.state.sourcesTried[0] | ltrimstr("t3:")), t3Instances}],
    notes: (
      [ $accounts[] | select(.answer == null) | .readings[] |
        "\(.provider) on T3 instance \(.instance): \(.why)\(if .old then refreshWhy(.instance) else "" end); reported unknown" ]
      + [ $accounts[] | .answer | select(. != null and .lastKnown) |
          "\(.provider) on T3 instance \(.instance): T3 reading is \(age(.age)) old, over the \(age($maxAge)) limit\(if .failed then " (its last read failed: \(.failed))" else "" end)\(refreshWhy(.instance)); used as last known" ]
      + [ $accounts[] | .answer | select(. != null and (.rolled | length) > 0) |
          "\(.provider) on T3 instance \(.instance): \(.rolled | join(", ")) reset since T3 read it; counted as a fresh window" ]
      + [ $accounts[] | .answer | select(. != null) | . as $a | .unknown[] |
          "\($a.provider) on T3 instance \($a.instance): T3 reading \(.); that window counted as unknown" ]
      + [ $accounts | group_by(.provider)[] | select(length > 1 and $select == null) | .[0].provider as $p |
          select(($standing[$p] // null) == null or (map(.instances | index($standing[$p])) | all(. == null))) |
          "\($p): T3 reads \(length) accounts and none is the standing one, so every one is its own lane" ]
      + (if $select != null and ($chosen | length) == 0 then
           ["no T3 instance answers \(if $select.instance then "instance \($select.instance)" else "\($select.provider) login \($select.login)" end); reported unknown"]
         else [] end) ),
    # The instances to ask T3 to read again (bin/fm-t3-mcp.mjs usage-refresh):
    # each chosen one whose reading is missing or too old, of an account no
    # measured reading answers.
    refresh: ([$accounts[] | select(.answer == null or .answer.lastKnown) | .readings[] | select(.old) | .instance] | unique),
    providers: ([(if $select == null then $all else $chosen end)[] | .provider] | unique) }
'

# t3_home_checked <t3-home>: 0 when its readings may be used; else one note.
t3_home_checked() {
  local token_env home_env
  token_env=
  [ ! -f "$CONFIG/t3code-token" ] || token_env=$(jq -r '.environment_id // empty' "$CONFIG/t3code-token" 2>/dev/null) || token_env=
  [ -n "$token_env" ] || return 0
  home_env=$(tr -d '[:space:]' < "$1/userdata/environment-id" 2>/dev/null) || home_env=
  [ "$home_env" = "$token_env" ] && return 0
  printf 'fm-quota: T3 data at %s belongs to %s T3 environment, not the signed-in server %s, so no reading is used; reported unknown\n' \
    "$1" "${home_env:-an unknown}" "$token_env" >&2
  return 1
}

# The instance ids of <provider> whose login folder is <root>, one per line.
login_instances() {  # <t3-home> <provider> <root>
  local driver ordinary root
  case "$2" in
    claude) driver=claudeAgent; ordinary="${HOME:-}/.claude" ;;
    codex) driver=codex; ordinary="${HOME:-}/.codex" ;;
    *) return 0 ;;
  esac
  root=${3%/}
  [ "$root" != ordinary ] && [ "$root" != "$ordinary" ] || root=
  jq -r --arg driver "$driver" --arg root "$root" --arg home "${HOME:-}" --arg ordinary "$ordinary" '
    .providerInstances // {} | to_entries[]
    | select(.value.driver == $driver)
    | (.value.config.homePath // "" | sub("^\\s+"; "") | sub("\\s+$"; "")
       | if . == "~" then $home elif startswith("~/") then $home + .[1:] else . end
       | sub("/+$"; "") | if . == $ordinary then "" else . end) as $path
    | select($path == $root) | .key
  ' "$1/userdata/settings.json" 2>/dev/null
}

# build <t3-home> <select-json> <refresh-json>: prints the builder result
# JSON; <refresh-json> is refresh_readings' answer, or null before any ask.
# ONLY is the providers asked about, or null.
build() {
  local t3_home=$1 select=$2 refresh=$3 standing p line harness instance files=() settings=0
  standing='{}'
  [ -d "$t3_home/caches" ] || [ "$refresh" != null ] ||
    printf 'fm-quota: no T3 readings at %s/caches; every provider reported unknown\n' "$t3_home" >&2
  if { [ -d "$t3_home/caches" ] || [ -f "$t3_home/userdata/settings.json" ]; } && t3_home_checked "$t3_home"; then
    # Every saved instance file and every instance T3's settings list, so an
    # instance T3 saved without a usage reading, or never saved, is reported
    # unknown and asked for rather than silently missing.
    for line in "$t3_home"/caches/*.json; do [ ! -f "$line" ] || files+=("$line"); done
    settings=1
  fi
  # The standing instance of each provider: its harness's config/t3code-instances
  # line, and for claude the full fm_claude_login_standing_instance resolution.
  # Only the full snapshot has lanes to name, so one account's read skips it.
  [ "$select" != null ] ||
  for p in claude codex agy grok; do
    harness=$p
    if [ "$p" = claude ]; then
      instance=$(fm_claude_login_standing_instance "$CONFIG" "$SCRIPT_DIR/fm-t3-mcp.mjs")
    else
      instance=
      [ ! -f "$CONFIG/t3code-instances" ] ||
        instance=$(sed -n "s/^$harness=//p" "$CONFIG/t3code-instances" | tail -1)
    fi
    [ -z "$instance" ] || standing=$(jq -c --arg p "$p" --arg i "$instance" '. + {($p): $i}' <<< "$standing")
  done
  {
    [ "${#files[@]}" -eq 0 ] || jq -c '{instanceId, driver, usageDriver, enabled, email: .auth.email, authStatus: .auth.status, usageLimits}
      | select(.instanceId | type == "string")' "${files[@]}" 2>/dev/null
    [ "$settings" = 0 ] || jq -c '.providerInstances // {} | to_entries[]
      | {instanceId: .key, driver: .value.driver, usageDriver: .value.usageDriver, enabled: .value.enabled, configured: true}' \
      "$t3_home/userdata/settings.json" 2>/dev/null
  } | jq -cs --argjson now "$NOW" --argjson maxAge "$MAX_AGE" --argjson lastKnownMax "$FM_QUOTA_LAST_KNOWN_SECONDS" \
      --argjson standing "$standing" --argjson select "$select" --argjson refresh "$refresh" --argjson only "$ONLY" \
      "$FM_QUOTA_WEEKLY_JQ$JQ_BUILD"
}

# refresh_readings <instance>...: asks T3 once, bounded by REFRESH_SECONDS,
# to read again each instance whose reading is older than MAX_AGE, and prints
# {why, rows}: why null when T3 answered (rows then maps each instance it
# answered for to its {state, error, retryAt}), else why it could not be
# asked.
refresh_readings() {
  local out rc why id
  local -a args=(usage-refresh --max-age "$MAX_AGE" --token-file "$CONFIG/t3code-token")
  for id in "$@"; do args+=(--instance "$id"); done
  if [ ! -f "$CONFIG/t3code-token" ]; then
    why="FirstMate is not signed in to T3 (no config/t3code-token)"
  elif ! command -v node >/dev/null 2>&1; then
    why="node is not installed"
  else
    rc=0
    out=$(fm_run_timed "$REFRESH_SECONDS" node "$SCRIPT_DIR/fm-t3-mcp.mjs" "${args[@]}" 2>/dev/null </dev/null) || rc=$?
    if [ "$rc" = 0 ] && jq -ce '{why: null, rows: ([.instances[] | {key: .instanceId, value: {state, error, retryAt}}] | from_entries)}' <<< "$out" 2>/dev/null; then
      return 0
    elif [ "$rc" = 124 ]; then
      why="T3 did not answer within ${REFRESH_SECONDS}s"
    else
      why=$(jq -r '.error.message // empty' <<< "$out" 2>/dev/null) || why=
      why=${why:-"the T3 client failed (exit $rc)"}
    fi
  fi
  jq -cn --arg why "$why" '{why: $why, rows: {}}'
}

command -v jq >/dev/null 2>&1 || { printf 'error: jq is required\n' >&2; exit 127; }

MODE=run
case "${1-}" in
  snapshot) MODE=snapshot; shift ;;
  weekly) MODE=weekly; shift ;;
  -h|--help|help) usage; exit 0 ;;
esac

T3_HOME_SETTING=
INSTANCE=
LOGIN=
CACHED=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --t3-home) [ -n "${2-}" ] || die "--t3-home needs a directory"; T3_HOME_SETTING=$2; shift 2 ;;
    --cached) CACHED=1; shift ;;
    --instance) [ -n "${2-}" ] || die "--instance needs an id"; INSTANCE=$2; shift 2 ;;
    --login) [ -n "${2-}" ] || die "--login needs <provider>:<dir>"; LOGIN=$2; shift 2 ;;
    --) shift; break ;;
    *) [ "$MODE" = run ] || die "unexpected argument: $1"; break ;;
  esac
done
[ -z "$INSTANCE" ] || [ -z "$LOGIN" ] || die "--instance and --login select one account each; give one"
case "$INSTANCE" in *[!A-Za-z0-9_-]*) die "--instance takes a T3 instance id" ;; esac

ONLY=null
if [ "$MODE" = run ]; then
  only='' prev=''
  for arg in "$@"; do
    [ "$prev" != --provider ] || only="$only,$arg"
    case "$arg" in --provider=*) only="$only,${arg#--provider=}" ;; esac
    prev=$arg
  done
  [ -z "$only" ] || ONLY=$(jq -cn --arg p "$only" '$p | split(",") | map(select(. != ""))')
fi

T3_HOME=$(fm_claude_login_default_t3_home "$T3_HOME_SETTING" "$CONFIG")
SELECT=null
if [ -n "$INSTANCE" ]; then
  SELECT=$(jq -cn --arg i "$INSTANCE" '{instance: $i}')
elif [ -n "$LOGIN" ]; then
  provider=${LOGIN%%:*}
  [ "$provider" != "$LOGIN" ] || die "--login takes <provider>:<dir>"
  case "$provider" in claude|codex) ;; *) die "--login reads a claude or codex login, not $provider" ;; esac
  root=$(fm_claude_login_expand_home "${LOGIN#*:}")
  SELECT=$(login_instances "$T3_HOME" "$provider" "$root" |
    jq -Rcs --arg p "$provider" --arg login "${LOGIN#*:}" '{provider: $p, login: $login, instances: (split("\n") | map(select(. != "")))}')
fi

RESULT=$(build "$T3_HOME" "$SELECT" null) || { printf 'error: cannot read the T3 readings at %s\n' "$T3_HOME" >&2; exit 2; }
# Any reading too old: ask T3 to read those again now, then read them again.
OLD=()
while IFS= read -r line; do [ -z "$line" ] || OLD+=("$line"); done < <(jq -r '.refresh[]' <<< "$RESULT")
if [ "$CACHED" = 0 ] && [ "${#OLD[@]}" -gt 0 ]; then
  REFRESH=$(refresh_readings "${OLD[@]}")
  RESULT=$(build "$T3_HOME" "$SELECT" "$REFRESH") || { printf 'error: cannot read the T3 readings at %s\n' "$T3_HOME" >&2; exit 2; }
fi
jq -r '.notes[] | "fm-quota: \(.)"' <<< "$RESULT" >&2

if [ "$MODE" = snapshot ]; then
  jq '.snapshot' <<< "$RESULT"
  exit 0
fi

command -v quota-axi >/dev/null 2>&1 || { printf 'error: quota-axi is not installed\n' >&2; exit 127; }
[ "$MODE" = run ] || set -- --full --json
case "${1-}" in auth) die "auth reads credentials, not limits: run quota-axi auth itself" ;; esac
has_provider=0 json=0
for arg in "$@"; do
  case "$arg" in
    --profile-only) die "--profile-only reads a vendor directly; fm-quota.sh answers from T3's readings (use --login)" ;;
    --provider|--provider=*) has_provider=1 ;;
    --json) json=1 ;;
  esac
done
if [ "$has_provider" = 0 ]; then
  providers=$(jq -r '.providers | join(",")' <<< "$RESULT")
  [ -n "$providers" ] || [ "$SELECT" = null ] || providers=$(jq -r '.provider // empty' <<< "$SELECT")
  [ -z "$providers" ] || set -- "$@" --provider "$providers"
fi

SNAPSHOT=$(mktemp "${TMPDIR:-/tmp}/fm-quota.XXXXXX") || { printf 'error: cannot create a snapshot file\n' >&2; exit 2; }
trap 'rm -f "$SNAPSHOT"' EXIT
jq '.snapshot' <<< "$RESULT" > "$SNAPSHOT"
rc=0
if [ "$MODE" = run ] && [ "$json" = 0 ]; then
  env -u QUOTA_AXI_CLAUDE_PROFILES -u QUOTA_AXI_CODEX_HOMES -u QUOTA_AXI_CLAUDE_SWAP \
    -u CLAUDE_CONFIG_DIR -u CODEX_HOME QUOTA_AXI_SNAPSHOT="$SNAPSHOT" quota-axi "$@" || rc=$?
  exit "$rc"
fi
REPORT=$(env -u QUOTA_AXI_CLAUDE_PROFILES -u QUOTA_AXI_CODEX_HOMES -u QUOTA_AXI_CLAUDE_SWAP \
  -u CLAUDE_CONFIG_DIR -u CODEX_HOME QUOTA_AXI_SNAPSHOT="$SNAPSHOT" quota-axi "$@") || rc=$?
# Each row's t3Instance and t3Instances, from the snapshot row of the same
# provider and account key (quota-axi keys an unkeyed row default).
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
[ -z "$REPORT" ] || REPORT=$(jq --argjson lanes "$(jq -c '.lanes' <<< "$RESULT")" '
  if (.providers | type) != "array" then . else
    .providers |= map(. as $row |
      ([$lanes[] | select(.provider == $row.provider and (.accountKey // "default") == ($row.accountKey // "default"))] | first) as $lane |
      if $lane == null then . else . + {t3Instance: $lane.t3Instance, t3Instances: $lane.t3Instances} end)
  end' <<< "$REPORT" 2>/dev/null || printf '%s' "$REPORT")
if [ "$MODE" = run ]; then
  [ -z "$REPORT" ] || printf '%s\n' "$REPORT"
  exit "$rc"
fi
MARKS=$(fm_planned_resets_json "$CONFIG" "$T3_HOME_SETTING") || :
printf '%s\n' "$REPORT" | jq -r --argjson marks "${MARKS:-[]}" \
  --argjson now "$NOW" --argjson maxAge "$MAX_AGE" "$FM_QUOTA_WEEKLY_JQ"'
  def flat: tostring | gsub("[\t\r\n ]"; "_");
  # The name printed for the row: the standing Claude account by its instance.
  def shown($row): if $row.provider == "claude" and $row.accountKey == "default" and ($row.t3Instance | type) == "string"
    then $row.t3Instance | ascii_downcase | gsub("[^a-z0-9:_-]"; "-") | .[0:96] else $row.accountKey end;
  "weekly:",
  (.providers[]? as $row | quota_planned_reset($marks; $row; $row.t3Instances // []) as $mark | quota_trust($row; $now; $maxAge) as $t |
    $row.quotaSemantics.effectiveAvailability[]? | quota_weekly($row; .; $mark) as $w |
    "  provider=\($row.provider | flat)\(if $row.accountKey then " account=\(shown($row) | flat)" else "" end)"
    + " scope=\(.scope | flat) weeklyScore=\($w.value // "unknown")"
    + " windows=\(if ($w.windows | length) > 0 then ($w.windows | map(flat) | join(",")) else "-" end)"
    + (if $w.inflated then " inflated=planned-reset" else "" end)
    + (if $t.trust == "last-known" then " trust=last-known age=\($t.age)s" else "" end)
    + (if $w.why then " why=\($w.why | flat)" else "" end))' ||
  { printf 'error: cannot read quota-axi'"'"'s report\n' >&2; exit 2; }
exit "$rc"
