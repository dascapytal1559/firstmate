# shellcheck shell=bash
# Shared quota-axi compatibility floor for the bootstrap diagnostic, the
# --json snapshot validator, and the provider-row join dispatch consumers use.
# Usage: . bin/fm-quota-axi-lib.sh
#
# FM_QUOTA_AXI_MIN follows the axi-family floor policy owned beside the floor
# constants in bin/fm-bootstrap.sh.
#
# This file is the single owner of that version number. bin/fm-bootstrap.sh
# turns an absent binary into the operator-facing MISSING diagnostic and an
# incompatible installed build into OUTDATED, which keeps an older build from
# reaching a dispatch intake at all.
#
# Snapshot schemas: fm_quota_json_valid accepts quota-axi schema 5 (one row per
# provider, no accountKey) and schema 6 (every row carries accountKey, unique on
# provider + accountKey; quota-axi emits it once any provider expands to more
# than one account). Schema 5 keeps its exact pre-schema-6 rules so an older
# quota-axi keeps working unchanged. FM_QUOTA_ROW_JQ is the one join used to
# bind a candidate to its row under either schema.

FM_QUOTA_AXI_MIN=0.1.51
FM_QUOTA_PROVIDER_ID_RE='^[a-z0-9]+(-[a-z0-9]+)*\z'

# The eligibility section of .agents/skills/quota-array-dispatch/SKILL.md
# owns the account-matching contract these jq definitions implement.
# Prepend them to a consumer's program:
#   quota_lane($harness; $model)   the candidate's account key, or "" when none
#                                  is identified by the contract.
#   quota_row($snapshot; $provider; $lane)
#                                  the one provider row the candidate binds to,
#                                  or null; schema 5 ignores $lane.
# shellcheck disable=SC2016,SC2034  # jq program text, not shell expansion; read by the sourcing consumers
FM_QUOTA_ROW_JQ='
  def quota_lane($harness; $model):
    if $harness == "codex" then "codex-home"
    elif ($harness == "pi" or $harness == "pi-signed") and (($model // "") | contains("/"))
    then ($model | split("/") | first | if . == "codex-native" then "codex-home" else . end)
    else "" end;
  def quota_row($snapshot; $provider; $lane):
    ([$snapshot.providers[]? | select(.provider == $provider)]) as $rows |
    if $snapshot.schemaVersion == 6 then
      (([$rows[] | select(.accountKey == $lane)] | first) //
       ([$rows[] | select(.accountKey == "default")] | first) // null)
    else ($rows | first) // null
    end;
'

# Freshness: how far a quota reading is trusted. bin/fm-quota.sh owns how a
# reading gets each level (it asks T3 to read again first); every picker
# reads the level from a row through quota_trust (FM_QUOTA_WEEKLY_JQ below).
#   measured    T3 took the reading at most FM_QUOTA_MAX_AGE seconds ago
#               (fm_quota_max_age, default 600).
#   last-known  older, up to FM_QUOTA_LAST_KNOWN_SECONDS (a week): T3 could
#               not read it again, so its figures, any window whose reset
#               passed at most FM_QUOTA_MAX_AGE seconds ago counted as a
#               fresh window, are still used for ranking and fit, ranked
#               below every measured account, and flagged in the decision's
#               record.
#   unknown     no reading or an older one: left out of the snapshot. A
#               window whose reset passed longer ago than FM_QUOTA_MAX_AGE
#               is unknown on its own: it keeps no figures, while the
#               reading's other windows keep their trust level.
FM_QUOTA_LAST_KNOWN_SECONDS=604800

# fm_quota_max_age: prints FM_QUOTA_MAX_AGE (default 600); 1 when it is not a
# whole number of seconds above 0.
fm_quota_max_age() {
  local age=${FM_QUOTA_MAX_AGE:-600}
  case "$age" in ''|*[!0-9]*) return 1 ;; esac
  [ "$age" -gt 0 ] && [ "$age" -le "$FM_QUOTA_LAST_KNOWN_SECONDS" ] || return 1
  printf '%s' "$age"
}

# The weekly score: the one quota number every spawn-time ranking in this fork
# compares (bin/fm-size.sh's account pick, bin/fm-dispatch-resolve.sh, the
# per-account readings of bin/fm-account-quota-lib.sh, and bin/fm-quota.sh
# weekly for the quota-array-dispatch skill). Prepend it to a consumer's
# program:
#   quota_weekly($row; $entry)  {value, windows, why, inflated} for one
#                               quotaSemantics.effectiveAvailability entry of
#                               provider row $row; value is a number or null.
#   quota_weekly($row; $entry; $mark)
#                               the same with a planned-reset mark (below), or
#                               null for none.
#   quota_planned_reset($marks; $row; $ids)
#                               the standing mark for row $row, or null.
#   quota_account_mark($marks; $ids)
#                               the mark naming an account that has no row to
#                               check it against (no current reading), or null.
#   quota_trust($row; $now; $maxAge)
#                               {trust, age}: trust "measured" or "last-known"
#                               (Freshness above) from the row's
#                               state.refreshedAt at epoch $now, $maxAge
#                               being fm_quota_max_age; age in whole seconds,
#                               null with trust "measured" when the row names
#                               no time.
#
# Per weekly window, read from a --full --json snapshot's pace figures:
#   d     = days to the window's reset (timeRemainingPercent of cycleSeconds)
#   w(d)  = 1 + (7 - d) / 6 for 1 <= d <= 7 (1 at a fresh week, 2 a day
#           out), 1 above 7, and 10 inside the last 24 hours
#   score = percentRemaining / timeRemainingPercent * w(d)
#   value = the lowest score of the scope's bounding weekly windows, rounded
#           to 4 places: a scope is only as usable as its tightest window, so
#           a Fable scope whose all-models week is empty scores 0 however
#           much Fable allowance is left.
# 1 means the allowance left matches the
# share of the week left; the weight pushes work toward an account whose
# allowance is about to be thrown away at its reset, and the cliff at one day
# makes an account's last day outrank everything else.
# This departs from upstream, which ranks by quota-axi's spendPriority
# ((percentRemaining - burnMultiple * timeRemainingPercent) /
# timeRemainingPercent, averaged over every bounding window), in four ways:
#   - A 5-hour (kind session) window is left out. It caps a short burst and
#     stays only a yes/no check on whether a job fits now (bin/fm-size.sh
#     sizes it); the week is the scarce allowance, so it alone ranks. On
#     7 Dec an untouched 5-hour window's perfect score routed a worker to an
#     account whose week went overdrawn minutes later.
#   - The past burn is not subtracted: what an account spent so far says
#     nothing about whether its remaining allowance will be used, which is
#     only up to how work is routed from now on. On 7 Dec the burn term ranked
#     a fresh week above two accounts holding 38% and 60% of their weeks with
#     two and three days to go.
#   - The reset weight w(d) above, so allowance that is about to expire
#     ranks first. A job is still started only where it fits on the REAL
#     figures (bin/fm-size.sh's fit check counts the job, what the account's
#     running workers still need, and a reserve), so the last-day cliff never
#     piles more work on an account than its last day holds.
#   - The tightest window, not the average: averaging let a Fable allowance
#     with an hour to go outscore an all-models week already at 0%.
# An untouched week (100% left, its reset set) is measured like any other,
# 100 / timeRemainingPercent x w: the nearer its reset, the higher it scores
# (about 6.42 with two days to go).
# A week that has not started (100% left and no pace, as T3 saves a window
# with no reset yet) is a full allowance for a full week: it bounds the score
# no lower than the scope's other weeks, and a scope whose every week has not
# started scores 1 (with a planned reset's extra week, 2). Any other window
# with under 0.01% of its cycle left (quota-axi's
# SELECTION_MIN_TIME_REMAINING_PERCENT, below which the score runs away), no
# cycle length or no remaining figure, and a disclosed boundConflict, make the
# scope unknown.
#
# Planned resets (docs/configuration.md "Planned resets"): when the captain
# plans to apply a banked weekly reset on an account, everything it has left
# this week would be thrown away, so while its mark stands every weekly window
# of that account counts a full extra week as remaining (percentRemaining +
# 100) in the score, and the result says inflated: true. Only the ranking
# changes: every fit check reads the real percentRemaining, never this score.
# $marks is bin/fm-planned-reset-lib.sh's fm_planned_resets_json array, and
# $ids every name the consumer knows the row's account by (the T3 instance
# whose reading answered the row, or `root:<login folder>`). A mark stands for a
# claude row when one of its ids is in $ids and the row's seven_day reset is
# within an hour of the reset the mark was set against; once that reset moves
# (the reset was applied or the week rolled over) the mark no longer matches,
# so it ends by itself with no timer. fm_planned_resets_json leaves out a
# mark past its banked reset's expiry, whose banked reset was applied, or
# whose week has rolled over, so quota_account_mark (the same match by name
# alone) still holds for an account no reading can be had for: a picker that
# falls back to unmeasured accounts takes a marked one first.
# shellcheck disable=SC2016,SC2034  # jq program text, not shell expansion; read by the sourcing consumers
FM_QUOTA_WEEKLY_JQ='
  def quota_epoch:
    if type != "string" then null else
      (capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:?[0-9]{2})$") // null) as $m |
      if $m == null then null else
        ($m.d + "Z" | fromdateiso8601) as $t |
        if $m.z == "Z" then $t else
          ($m.z | gsub(":"; "")) as $o |
          (($o[1:3] | tonumber) * 3600 + ($o[3:5] | tonumber) * 60) as $s |
          if $o[0:1] == "+" then $t - $s else $t + $s end
        end
      end
    end;
  def quota_marks_naming($marks; $ids):
    [($marks // [])[] | select(any(.ids[]?; . as $id | ($ids | index($id)) != null))];
  def quota_account_mark($marks; $ids): quota_marks_naming($marks; $ids) | first // null;
  def quota_planned_reset($marks; $row; $ids):
    if ($row.provider // "") != "claude" then null else
      (([$row.windows[]? | select(type == "object" and .id == "seven_day")] | first // {}) | .resetsAt | quota_epoch) as $reset |
      if $reset == null then null else
        ([quota_marks_naming($marks; $ids)[]
          | select((.reset | quota_epoch) as $at | $at != null and ($at - $reset | fabs) <= 3600)] | first) // null
      end
    end;
  def quota_weekly($row; $entry; $mark):
    (if $mark != null then 100 else 0 end) as $extra |
    def left:
      if (.percentRemaining | type) == "number" then .percentRemaining
      elif (.percentUsed | type) == "number" then 100 - .percentUsed
      else null end;
    def paced:
      (.pace.timeRemainingPercent | type) == "number" and .pace.timeRemainingPercent >= 0.01 and
      (.pace.cycleSeconds | type) == "number" and .pace.cycleSeconds > 0;
    def weight:
      (.pace.timeRemainingPercent * .pace.cycleSeconds / 100 / 86400) as $d |
      if $d < 1 then 10 elif $d >= 7 then 1 else 1 + (7 - $d) / 6 end;
    [($entry.boundedBy // [])[] as $id |
      (([$row.windows[]? | select(type == "object" and .id == $id)] | first) // {id: $id})
      | select(.kind != "session")] as $weekly |
    [$weekly[] | select(left != 100 or paced)] as $started |
    ([$started[] | select((left == null) or (paced | not))] | first) as $blocked |
    if $entry.boundConflict != null then {value: null, windows: [$weekly[].id], why: "bound conflict", inflated: false}
    elif ($weekly | length) == 0 then {value: null, windows: [], why: "no weekly bound", inflated: false}
    elif $blocked != null then {value: null, windows: [$weekly[].id], why: "\($blocked.id) unmeasurable", inflated: false}
    else
      (if ($started | length) == 0 then (100 + $extra) / 100
       else [$started[] | ((left + $extra) / .pace.timeRemainingPercent) * weight] | min end) as $v |
      {value: ($v * 10000 | round / 10000), windows: [$weekly[].id], why: null, inflated: ($mark != null)}
    end;
  def quota_weekly($row; $entry): quota_weekly($row; $entry; null);
  def quota_trust($row; $now; $maxAge):
    ($row.state.refreshedAt | quota_epoch) as $at |
    if $at == null then {trust: "measured", age: null}
    else ([$now - $at, 0] | max | floor) as $age |
      {trust: (if $age > $maxAge then "last-known" else "measured" end), age: $age} end;
'

# fm_quota_axi_version_compatible <version-output>
# True when the printed `quota-axi --version` text meets FM_QUOTA_AXI_MIN.
# Callers that already captured a bounded --version pass that text here so they
# do not launch a second, unbounded version probe.
fm_quota_axi_version_compatible() {
  local output=${1-} parts major minor patch extra
  local min_major min_minor min_patch min_extra
  parts=$(printf '%s\n' "$output" |
    sed -n 's/.*\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2 \3/p' |
    head -1)
  IFS=' ' read -r major minor patch extra <<< "$parts"
  # An unparseable version is incompatible, never assumed current, so a
  # development or vendored build cannot pass a floor it was never checked against.
  [ -n "$major" ] && [ -n "$minor" ] && [ -n "$patch" ] && [ -z "$extra" ] || return 1
  # The floor is compared from FM_QUOTA_AXI_MIN so bumping it needs one edit.
  IFS='.' read -r min_major min_minor min_patch min_extra <<< "$FM_QUOTA_AXI_MIN"
  [ -n "$min_major" ] && [ -n "$min_minor" ] && [ -n "$min_patch" ] && [ -z "$min_extra" ] || return 1
  [ "$major" -gt "$min_major" ] && return 0
  [ "$major" -eq "$min_major" ] || return 1
  [ "$minor" -gt "$min_minor" ] && return 0
  [ "$minor" -eq "$min_minor" ] || return 1
  [ "$patch" -ge "$min_patch" ]
}

fm_quota_axi_compatible() {
  local timeout=${1:-} output
  command -v quota-axi >/dev/null 2>&1 || return 1
  if [ -n "$timeout" ]; then
    case "$timeout" in
      ''|*[!0-9]*|0) return 1 ;;
    esac
    [ "$(type -t fm_run_timed)" = function ] || return 1
    output=$(fm_run_timed "$timeout" quota-axi --version 2>/dev/null </dev/null) || return 1
  else
    output=$(quota-axi --version 2>/dev/null </dev/null) || return 1
  fi
  fm_quota_axi_version_compatible "$output"
}

fm_quota_json_valid() {
  jq -se --arg provider_re "$FM_QUOTA_PROVIDER_ID_RE" '
    length == 1 and
    (.[0] | type) == "object" and
    (.[0] |
      (.providers | type) == "array" and
      (if .schemaVersion == 5 then
         (([.providers[].provider] | length) == ([.providers[].provider] | unique | length))
       elif .schemaVersion == 6 then
         all(.providers[];
           (.accountKey | type) == "string" and
           (.accountKey | length) > 0 and
           ((.accountKey | test("\\s")) | not)) and
         (([.providers[] | [.provider, .accountKey]] | length) ==
          ([.providers[] | [.provider, .accountKey]] | unique | length))
       else false
       end) and
      all(.providers[];
      (.provider | type) == "string" and
      (.provider | test($provider_re)) and
      (.quotaSemantics | type) == "object" and
      (.quotaSemantics.status as $semantics_status |
        (["known", "partial", "unknown"] | index($semantics_status)) != null and
        (.quotaSemantics.effectiveAvailability | type) == "array" and
        (if $semantics_status == "known" then
           ((.quotaSemantics.effectiveAvailability | length) > 0 and
            all(.quotaSemantics.effectiveAvailability[];
              .status == "known" or .status == "unknown"
            ))
         elif $semantics_status == "unknown" then
           all(.quotaSemantics.effectiveAvailability[]; .status == "unknown")
         else true
         end) and
        all(.quotaSemantics.effectiveAvailability[];
          type == "object" and
          (.scope | type) == "string" and
          (.scope | length) > 0 and
          ((.scope | test("^\\s|\\s$")) | not) and
          ((.status == "known" and
            (.runway.status as $runway_status |
            ((.effectivePercentRemaining | type) == "number" and
             .effectivePercentRemaining >= 0 and
             .effectivePercentRemaining <= 100 and
             (.runway | type) == "object" and
             ($runway_status | type) == "string" and
             (["through_reset", "projected_exhaustion", "exhausted_now", "unknown"] |
               index($runway_status)) != null))) or
           (.status == "unknown" and
            (has("effectivePercentRemaining") | not) and
            ((has("runway") | not) or
             ((.runway | type) == "object" and
              (.runway.status as $unknown_runway_status |
               (["unknown", "exhausted_now"] | index($unknown_runway_status)) != null)))))
        )
      )
    )
    )
  ' >/dev/null 2>&1
}

fm_quota_single_provider_table() {
  printf '%s\n' \
    'claude claude' \
    'codex codex' \
    'grok grok' \
    'kimi kimi' \
    'cursor cursor' \
    'agy agy' \
    'muse meta'
}

# Reads the whole table before answering: leaving the loop early closes the
# pipe mid-write, and where SIGPIPE is ignored the writer prints a broken-pipe
# error on stderr.
fm_quota_single_provider_for_harness() {
  local harness provider found=''
  while read -r harness provider; do
    [ -z "$found" ] && [ "$harness" = "$1" ] && found=$provider || :
  done < <(fm_quota_single_provider_table)
  [ -n "$found" ] || return 1
  printf '%s\n' "$found"
}

fm_quota_provider_for_harness() {
  case "$1" in
    omp)
      case "${2:-}" in
        openai-codex/*)  printf 'codex\n' ;;
        claude-bridge/*) printf 'claude\n' ;;
        *)               return 1 ;;
      esac
      ;;
    claude)       printf 'claude\n' ;;
    codex)        printf 'codex\n' ;;
    opencode)     printf 'codex\n' ;;
    pi|pi-signed) printf 'pi\n' ;;
    grok)         printf 'grok\n' ;;
    kimi)         printf 'kimi\n' ;;
    cursor)       printf 'cursor\n' ;;
    muse)         printf 'meta\n' ;;
    *)            return 1 ;;
  esac
}
