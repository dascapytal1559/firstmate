#!/usr/bin/env bash
# fm-size.sh - size a Claude ship or scout against each account's quota before
# it starts, pick the account it fits on, and record how the estimate held up.
#
# Usage:
#   fm-size.sh pick --task <id> --kind <ship|scout> --model <model> --effort <effort> --backend <backend> [--account <id> | --for <purpose> | --moving-from <id>]
#   fm-size.sh pipeline [--run <no-mistakes run id>]
#   fm-size.sh headless [--model <model>] [--effort <effort>] [--for <purpose>]
#   fm-size.sh finish --task <id>
#   fm-size.sh due
#   fm-size.sh report [--since <YYYY-MM-DD[THH:MMZ]>]
#   fm-size.sh refit [--min <n>] [--write]
#
# docs/configuration.md "Worker sizing" owns config/worker-sizing.json and the
# operator contract; this header owns the mechanics. Opt-in: without that file
# `pick` prints nothing and exits 0 having read nothing, so bin/fm-spawn.sh
# behaves exactly as before.
#
# pick (bin/fm-spawn.sh runs it for a fresh Claude ship or scout, before
# anything is leased or launched):
#   1. Each account in the file is one Claude login: on backend t3code a T3
#      provider instance, whose login folder comes from fm_claude_login_t3_root;
#      on any other backend a config/claude-accounts entry (`ordinary` or a
#      Claude config directory). All accounts are read at once with
#      fm_claude_login_read: T3's saved reading of each login, through
#      bin/fm-quota.sh, so sizing never asks the vendor itself; fm-quota.sh
#      asks T3 to read an old one again first. A reading T3 could not read
#      again, up to a week old, is last known (bin/fm-quota-axi-lib.sh
#      "Freshness"): sized and ranked like a measured one, but after every
#      measured one, and its line, the decision and the record say so
#      (reading.trust, reading.age, and last_known on the record). A login
#      with no usable reading is unmeasured, with fm-quota.sh's reason.
#   2. The new job is sized at its class's p90 (class = kind, model family,
#      effort; else the same model family and effort; else the file's
#      fallback class), in the class's weight unit (list-price dollars of
#      everything but cache reads), and converted to each limit's percent with
#      the account plan's rate. The 5-hour size is scaled by the minutes left
#      to that window's reset over the class's busy_p90, capped at 1.
#   3. What is already running on the account is held back: every live Claude
#      ship or scout of this home (a task record whose latest status is not
#      done or failed) at its class's p75 minus what its transcripts show it
#      has spent since it started, never below zero; every no-mistakes run
#      executing for one of them, on the pipeline's account, at the pipeline
#      class's p75; and every start this script picked within pending_minutes whose
#      task record is not written yet. The account a task runs on is its
#      usage-limit record's moved_to, else that record's instance (the account
#      its latest run stopped on; "-" or empty counts as none), else the
#      account it started on. That start account is its t3_instance= (or
#      account=) record, else the account its start record names, else the
#      account whose login folder holds its newest transcript, else the
#      standing mapping.
#      A pipeline run's account is the one it picked (see pipeline below),
#      found by the run id `no-mistakes axi status` reports for the task's
#      branch. A run with no pick is counted on the account whose
#      pipeline_launcher is the claude launcher
#      ${NM_HOME:-$HOME/.no-mistakes}/config.yaml names as
#      agent_path_override.claude (~ expanded on both sides), which is how a
#      pipeline pinned to one account's launcher is placed. With no account
#      naming a launcher, pipeline runs are not counted; a run that cannot be
#      placed (the config names no launcher, one no account names, or
#      bin/fm-nm-claude.sh before the run's first claude start) is not
#      counted either, and one `sizing: no-mistakes run ... not counted: <why>`
#      line says so.
#   4. It fits when, on every limit the account reports, left - held - reserve
#      >= size: the 5-hour window (reserve.five_hour), the week
#      (reserve.weekly), and for a Fable job the Fable allowance
#      (reserve.weekly, at the plan's fable_weekly rate, else its weekly rate).
#      A plan without a 5-hour rate leaves that window unsized, and a reading
#      with no 5-hour window leaves it unchecked; the sizing line says which.
#      Every check reads the real figures, a carve-out's included.
#   5. Reset carve-outs decide first (bin/fm-reset-carve-out.sh;
#      bin/fm-reset-carve-out-lib.sh owns the entries and when one ends). An
#      account with a standing carve-out, measured or not
#      (quota_account_carve_out, by name, when no reading can confirm it),
#      that takes every job and can still apply a reset (T3's saved reading
#      shows a banked reset it may use) takes the job whether or not it fits,
#      as a reset is due when it runs out, in the ranking order below. A
#      measured one whose 5-hour window, week, or (for a Fable job) Fable
#      allowance is spent right now (left at or below 0 before its reset) is
#      passed over for this start, as a stopped worker helps no one and a
#      reset that failed to apply must not send every start to an empty
#      account. Every other carved-out account
#      (first in line but must fit, or takes every job with no reset it can
#      apply now) is first in line: it ranks ahead of every account without
#      one, and its fit is checked as for any account. The decision names the
#      carve-out that decided it first, with its treatment and the captain's
#      words, then whether it fits and any carved-out account passed over.
#      With no carve-out deciding, the pick is the account that
#      fits, a measured one before any last-known one, with the highest weekly score
#      on its limiting scope: the share of the week's allowance left over the
#      share of the week left, weighted toward the reset (heavily in its last
#      day), over the scope's weekly windows only, so the 5-hour window is
#      only step 4's yes/no check (quota_weekly in bin/fm-quota-axi-lib.sh
#      owns the score and why it departs from upstream's spendPriority),
#      taking the lowest of the scopes that bound the job (all_models or
#      all_products, and model: or product:<family>). A carve-out also
#      inflates its account's score, and its lines say so. An account with no
#      known weekly score (an unmeasurable week) ranks after every known one,
#      and a tie goes to the soonest weekly reset. Else an account that could
#      not be measured (with a warning), a carved-out one first, then in the
#      file's order; else the start is
#      queued: exit 76, naming the soonest time an account's 5-hour (or weekly)
#      reset would let it fit, a state/worker-sizing/queue/<task> entry, and
#      state/worker-sizing-retry.check.sh, registered with the watcher while
#      any start is queued, so it wakes firstmate then.
#      A wait over queue_notice_minutes says to tell the captain.
#   --account <id> is firstmate's explicit choice: that account is sized and
#   started on whether or not it fits, and the record says so.
#   --for <purpose> names a job the file's `purposes` give a fixed account
#   (docs/configuration.md "Worker sizing"), such as a shareable page only one
#   login can share: that account is sized and started on whether or not it
#   fits, and the decision, the record and the spawn's reason name the
#   purpose and the captain's words for it. A purpose the file does not name
#   is an error.
#   --moving-from <id> sizes a stopped worker's move off account <id>
#   (bin/fm-usage-limit.sh move): <id> is not a candidate, the record's event
#   is move, and where a start would queue nothing is queued: it exits 76
#   naming the soonest reset that would let it fit, so firstmate escalates.
#   When sizing cannot run (the lock is held 120 s, or the sizing step
#   fails) a purpose's start still goes to its account, and a start with no
#   explicit choice goes to the first candidate in
#   the file that a standing carve-out names, with a warning
#   line and a start record marked skipped; with none it prints a warning and
#   no account.
#   stderr: one line per account (with its weekly score and limiting scope)
#   and one decision line, each `sizing: ...`.
#   stdout: the picked account id, nothing else.
#   Exit 0 start, 76 queued, 2 a usage error or malformed file (reported,
#   never sized around). A missing jq prints one warning and exits 0 empty.
#
# pipeline (bin/fm-nm-claude.sh runs it at every claude start of a no-mistakes
# run): prints the pipeline_launcher to run claude through, nothing else.
#   The run is --run, else the one whose folder this is started in
#   (bin/fm-nm-run-lib.sh). A run that has picked gets its pick back, with no
#   reading, so every claude start of a run lands on one account. The first
#   start sizes a review as pick's steps 1-3 do for a worker - the pipeline class
#   of opus high, against only the accounts that name a pipeline_launcher,
#   with the account ids of FM_BACKEND, else config/backend, else tmux - and
#   picks as step 5 does. A review cannot wait, so where a worker would be
#   queued it runs on the first account of that same ranking, the highest
#   weekly score. When no account's quota could be read (no reading up to a
#   week old, last-known ones included) or the sizing step fails, it takes
#   the first account naming a launcher that a standing carve-out names (as
#   the pass read it, else by name when no pass ran), else stays on
#   the most recent pick of any run, else takes that ranking's first
#   account, else the first account naming a launcher. None of these
#   fallbacks lands on an account whose reading shows no more of its week
#   than the weekly reserve (out until its reset) while another account's
#   does not. The record says which.
#   The pick is state/worker-sizing/pipeline/<run> (account=, launcher=, ts=,
#   fallback=, why=), written by atomic link so the first start of a run
#   wins, and .last there names the most recent; picks older than a week are
#   pruned. The writer also appends one
#   `pipeline` record (below). Outside a run folder, or with no usable file
#   or jq, it prints the most recent pick's launcher and records nothing.
#   Exit 0 with a launcher, 1 with none to name (no file, no account naming
#   a launcher, no earlier pick), 2 a malformed --run.
#   quota_axi_path in the file puts that quota-axi first on PATH for every
#   read, for a caller such as the no-mistakes daemon whose PATH lacks it.
#
# headless (firstmate runs it before any claude run outside a worker or a
# review, such as a headless trial or evaluator): prints the pipeline_launcher
# to run that claude through, so the run goes where a worker would start now.
#   The run is sized as a scout of --model and --effort (default the file's
#   default_model and default_effort) against the accounts that name a
#   pipeline_launcher, and picks as pick's step 5 does, reset carve-outs
#   first. It is starting now, so where a worker would be queued it takes the
#   highest-ranked account whose week is not out (no more left than the
#   weekly reserve); when sizing cannot run, the first such account a
#   standing carve-out names, else the first account naming a launcher.
#   --for <purpose> takes that purpose's account with no reading, and is an
#   error when that account names no launcher.
#   stderr: the sizing lines and one `sizing: headless <account> - <why>`
#   line; stdout: the launcher, ~ expanded. Each pick appends one headless
#   record (below). Exit 0 with a launcher, 1 with none to name (no file, no
#   jq, no account naming a launcher), 2 a usage error or malformed file.
#
# Records: every pick appends one JSON line to data/worker-sizing/records.jsonl
# (event start or queue: task, kind, model, effort, the class used, account,
# why, the weekly score and scope the pick used, the estimate, every account's
# reading, weekly score, standing reset carve-out (carve_out, with its banked
# count and whether it can apply a reset) and held amount, the purpose a
# --for start named, skipped true for a start sizing could not run for, last_known true
# when the account picked was sized on last-known figures, the running work
# counted, and the sizing step's own time and printed lines; event pipeline:
# the run, account, launcher, why, fallback true when quota could not be
# read, last_known as for a start, and the same sizing fields when a pass
# ran; event move: as start, with moving_from, for the sizing of a stopped
# worker's move (the task's usage-limit record's moved_to, not this record,
# says the move happened);
# event headless: account, launcher, why, purpose, and the same sizing fields
# when a pass ran). finish, which
# bin/fm-teardown.sh runs at cleanup for a task this script sized, appends the
# actual: duration since the start, the transcripts' tokens, weight and busy
# minutes and the reading then of the account it runs on (step 3's rule, the
# start account being the one its start record names), and whether a usage
# limit cut the task off
# (state/<id>.usage-limit). due prints one `check:` line per queued start
# whose time has come and retires its entry, and the retry check once no
# entry is left. report summarises estimate against actual per class,
# cut-offs, queued starts and their waits, review runs per picked account and
# how many fell back, and the sizing step's cost. refit recomputes each
# class's p75, p90 and busy_p90 from finished records, and the pipeline
# class's from every review run whose pick is over a day old, read from that
# run's transcripts on the account it picked (classes with fewer than --min,
# default 5, keep theirs), prints the changes, and with --write saves them,
# keeping a backup.
#
# Transcripts are <login>/projects/<worktree path, each non-alphanumeric
# character as ->/**/*.jsonl, assistant records de-duplicated by request id;
# cache writes weigh 1.25x (5-minute) and 2x (1-hour) input, as the sizing
# report measured. Nothing here launches Claude, reads message text, or
# changes any account or home file other than its own records.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-$FM_ROOT}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG_FILE="$CONFIG/worker-sizing.json"
RECORDS="$DATA/worker-sizing/records.jsonl"
QUEUE_DIR="$STATE/worker-sizing/queue"
LOCK="$STATE/worker-sizing/lock"
CHECK_ID=worker-sizing-retry
CHECK_SCRIPT="$STATE/$CHECK_ID.check.sh"
QUEUED_EXIT=76
# One file per no-mistakes run naming the account it picked (cmd_pipeline).
PIPELINE_DIR="$STATE/worker-sizing/pipeline"
# How a review run is sized: the pipeline class of this model family and effort.
PIPELINE_FAMILY=opus
PIPELINE_EFFORT=high
# How long a review start waits for another sizing pass before falling back.
PIPELINE_LOCK_SECONDS=30
# How old a review run's pick must be before refit counts the run as finished:
# a day, against runs that have lasted at most about ten hours.
PIPELINE_DONE_SECONDS=86400
SIZE_MS=0

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
# shellcheck source=bin/fm-quota-axi-lib.sh
. "$SCRIPT_DIR/fm-quota-axi-lib.sh"
# The age past which a reading is last known (bin/fm-quota-axi-lib.sh
# "Freshness"); a malformed FM_QUOTA_MAX_AGE makes bin/fm-quota.sh refuse
# every read, so no reading is ever weighed against this fallback.
QUOTA_MAX_AGE=$(fm_quota_max_age) || QUOTA_MAX_AGE=600
# shellcheck source=bin/fm-claude-login-lib.sh
. "$SCRIPT_DIR/fm-claude-login-lib.sh"
# shellcheck source=bin/fm-reset-carve-out-lib.sh
. "$SCRIPT_DIR/fm-reset-carve-out-lib.sh"
# shellcheck source=bin/fm-timing-lib.sh
. "$SCRIPT_DIR/fm-timing-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 2; }
usage() {
  awk '
    NR == 1 { next }
    /^#/ { sub(/^# ?/, ""); print; next }
    { exit }
  ' "${BASH_SOURCE[0]}"
}
now() { printf '%s' "${FM_SIZE_NOW:-$(date +%s)}"; }
# with_note <reading-json> <note-file>: an unmeasured reading takes
# bin/fm-quota.sh's own reason (its `; reported unknown` line) and a
# last-known one its `; used as last known` line, when it gave one.
with_note() {
  local unknown='' last=''
  if [ -s "$2" ]; then
    unknown=$(sed -n 's/^fm-quota: \(.*reported unknown\)$/\1/p' "$2" | head -1)
    last=$(sed -n 's/^fm-quota: \(.*used as last known\)$/\1/p' "$2" | head -1)
  fi
  printf '%s' "$1" | jq -c --arg u "$unknown" --arg l "$last" '
    if .measured == false and $u != "" then .why = $u
    elif .trust == "last-known" and $l != "" then .why = $l
    else . end'
}
meta_get() {  # <file> <key>: the last <key>= value, or nothing
  [ -f "$1" ] || return 0
  awk -v k="$2=" 'index($0, k) == 1 { v = substr($0, length(k) + 1) } END { printf "%s", v }' "$1"
}

# Shared jq definitions: ISO time to epoch, model family.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_DEFS='
  def ep: if . == null then null else
    (capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?)(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:?[0-9]{2})?$") // null) as $m |
    if $m == null then null else
      ($m.d | if length == 16 then . + ":00" else . end | . + "Z" | fromdateiso8601) as $t |
      ($m.z // "Z") as $z |
      if $z == "Z" then $t else
        ($z | gsub(":"; "")) as $o |
        (($o[1:3] | tonumber) * 3600 + ($o[3:5] | tonumber) * 60) as $s |
        if $o[0:1] == "+" then $t - $s else $t + $s end
      end
    end end;
  def fam: ascii_downcase | if test("fable") then "fable" elif test("opus") then "opus"
    elif test("sonnet") then "sonnet" elif test("haiku") then "haiku" else "other" end;
  def r1: (. * 10 | round) / 10;
  def pct($q): sort as $v | if ($v | length) == 0 then null else
    ((($v | length) - 1) * $q) as $k | ($k | floor) as $i |
    $v[$i] + ($v[[$i + 1, ($v | length) - 1] | min] - $v[$i]) * ($k - $i) end;
  def iso: todate | sub(":[0-9]{2}Z$"; "Z");
'

# The configuration with defaults filled in, or `error: <why>`.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_CONFIG="$JQ_DEFS"'
  def num: type == "number";
  def rates_ok: type == "object" and (to_entries | all(.value | num and . > 0));
  . as $c |
  if type != "object" then "error: not a JSON object"
  elif ($c.accounts | type) != "array" or ($c.accounts | length) == 0 then "error: accounts must list at least one account"
  elif ($c.accounts | any(type != "object" or (.id | type) != "string" or .id == "" or (.plan | type) != "string")) then "error: each account needs a string id and plan"
  elif ([$c.accounts[].id] | unique | length) != ($c.accounts | length) then "error: an account id is listed twice"
  elif ($c.plans | type) != "object" then "error: plans must be an object"
  elif ($c.accounts | any(.plan as $p | $c.plans[$p] == null)) then "error: account \([$c.accounts[] | select(.plan as $p | $c.plans[$p] == null) | .id] | first) names an undefined plan"
  elif ($c.plans | to_entries | any((.value.weekly | rates_ok | not) or (.value.weekly.other | num | not))) then "error: every plan needs weekly rates (percent per weight unit) with at least an other rate"
  elif ($c.plans | to_entries | any((.value.five_hour // {} | rates_ok | not) or (.value.fable_weekly // {} | rates_ok | not))) then "error: five_hour and fable_weekly rates must be positive numbers"
  elif ($c.classes | type) != "array" or ($c.classes | length) == 0 then "error: classes must list at least one class"
  elif ($c.classes | any(type != "object" or (.kind | type) != "string" or (.model | type) != "string" or (.effort | type) != "string"
        or (.p75 | num | not) or (.p90 | num | not) or (.busy_p90 | num | not) or .p75 < 0 or .p90 < 0 or .busy_p90 < 0)) then "error: each class needs kind, model, effort, p75, p90 and busy_p90"
  elif ([$c.reserve.five_hour?, $c.reserve.weekly?, $c.read_seconds, $c.queue_notice_minutes, $c.pending_minutes] | any(. != null and (num | not))) then "error: reserve, read_seconds, queue_notice_minutes and pending_minutes must be numbers"
  elif $c.pipeline_account != null then "error: pipeline_account is retired: give each account the no-mistakes launcher that runs on it as its pipeline_launcher, and the pipeline account is read from the agent_path_override in the no-mistakes config"
  elif ($c.accounts | any(has("pipeline_launcher") and ((.pipeline_launcher | type) != "string" or .pipeline_launcher == ""))) then "error: a pipeline_launcher must be a non-empty path"
  elif ([$c.accounts[] | .pipeline_launcher // empty] | (unique | length) != length) then "error: two accounts name the same pipeline_launcher"
  elif $c.quota_axi_path != null and (($c.quota_axi_path | type) != "string" or $c.quota_axi_path == "") then "error: quota_axi_path must be a non-empty path"
  elif $c.purposes != null and ($c.purposes | type) != "object" then "error: purposes must be an object"
  elif ($c.purposes // {} | to_entries | any((.key | test("^[a-z0-9][a-z0-9-]*$") | not) or (.value | type) != "object"
        or (.value.account | type) != "string" or (.value.said | type) != "string" or (.value.said | ep) == null
        or (.value.words | type) != "string" or .value.words == "")) then "error: each purpose needs a lowercase name, an account, said (an ISO time) and words (his words)"
  elif ($c.purposes // {} | to_entries | any(.value.account as $a | [$c.accounts[].id] | index($a) == null)) then "error: purpose \([$c.purposes | to_entries[] | select(.value.account as $a | [$c.accounts[].id] | index($a) == null) | .key] | first) names an account the file does not list"
  else
    ($c.fallback // {kind: "ship", model: "opus", effort: "high"}) as $fb |
    if ([$c.classes[] | select(.kind == $fb.kind and .model == $fb.model and .effort == $fb.effort)] | length) == 0
    then "error: no class matches the fallback \($fb.kind) \($fb.model) \($fb.effort)"
    else {
      accounts: $c.accounts, plans: $c.plans, classes: $c.classes, fallback: $fb,
      reserve: {five_hour: ($c.reserve.five_hour // 10), weekly: ($c.reserve.weekly // 2)},
      read_seconds: ($c.read_seconds // 20),
      queue_notice_minutes: ($c.queue_notice_minutes // 60), pending_minutes: ($c.pending_minutes // 15),
      t3_home: ($c.t3_home // ""), quota_axi_path: ($c.quota_axi_path // ""), purposes: ($c.purposes // {}),
      default_model: ($c.default_model // "opus"), default_effort: ($c.default_effort // "high"),
      prices: ({fable: [8, 40], opus: [4, 20], sonnet: [2, 10]} + ($c.prices // {}))
    } end
  end'

# A reset carve-out as sizing records it (carve_record), and the standing
# carve-out naming an account by name alone (carve), for an account with no
# reading; quota_account_carve_out in bin/fm-quota-axi-lib.sh owns the match.
# Prepend FM_QUOTA_WEEKLY_JQ.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_CARVE='
  def carve_record: if . == null then null else {instance, treat, use, held, applied, banked, can_apply, stop, said, words} end;
  def carve($carves; $ids): quota_account_carve_out($carves; $ids) | carve_record;'

# A quota-axi snapshot reduced to what sizing reads. $carves is
# fm_carve_outs_json and $ids the names this account is known by (its id
# and `root:<login folder>`): a standing carve-out inflates the
# weekly scores (quota_weekly owns how) and is kept as carve_out, while
# five, week and fable stay the real figures every fit check reads. trust and
# age are quota_trust's at $now against $maxAge (fm_quota_max_age): a
# last-known reading is measured, ranked below every measured one. $now is
# the wall clock as the read began, the one bin/fm-quota.sh aged the reading
# by, never FM_SIZE_NOW.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_READING="$JQ_DEFS$FM_QUOTA_ROW_JQ$FM_QUOTA_WEEKLY_JQ$JQ_CARVE"'
  def left($w):
    if ($w.percentRemaining | type) == "number" then $w.percentRemaining
    elif ($w.percentUsed | type) == "number" then 100 - $w.percentUsed
    else null end;
  def win($row; $id; $gone): ([$row.windows[]? | select(type == "object" and .id == $id)] | first) as $w |
    if $w == null or left($w) == null then null
    else {left: (if $gone then 0 else left($w) end), reset: ($w.resetsAt | ep)} end;
  quota_row(.; "claude"; "") as $row |
  if $row == null then {measured: false, why: "no claude quota row"}
  elif $row.quotaSemantics.status == "unknown" then
    {measured: false, why: "quota unknown\(if $row.state.status then " (\($row.state.status): \($row.state.error // "no reason given"))" else "" end)"}
  else
    [$row.quotaSemantics.effectiveAvailability[]? | select(.runway.status == "exhausted_now") | .scope] as $gone |
    quota_carve_out($carves; $row; $ids) as $carve |
    quota_trust($row; $now; $maxAge) as $t |
    {measured: true, trust: $t.trust, age: $t.age, five: win($row; "five_hour"; false),
     week: win($row; "seven_day"; ($gone | index("all_models")) != null),
     fable: win($row; "model:fable"; ($gone | index("model:fable")) != null),
     weekly: ([$row.quotaSemantics.effectiveAvailability[]? | select(type == "object" and (.scope | type) == "string")
       | {key: .scope, value: quota_weekly($row; .; $carve).value}] | from_entries),
     carve_out: ($carve | carve_record)} |
    if .week == null then {measured: false, why: "no weekly window reported"} else . end
  end'

# Transcript records (one compact object per line) to a usage summary.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_SCAN="$JQ_DEFS"'
  [inputs | select(.ts != null) | .t = (.ts | ep) | select(.t != null and .t >= $start and ($end == null or .t <= $end))]
  | unique_by(.rid) | sort_by(.t)
  | map(. as $r | ($r.m | fam) as $f | ($prices[$f] // $prices.opus) as $p | ($r.u // {}) as $u |
      ($u.cache_creation.ephemeral_1h_input_tokens // 0) as $c1 |
      ([($u.cache_creation.ephemeral_5m_input_tokens // (($u.cache_creation_input_tokens // 0) - $c1)), 0] | max) as $c5 |
      {t: $r.t, f: $f, in: ($u.input_tokens // 0), out: ($u.output_tokens // 0), c5: $c5, c1: $c1, cr: ($u.cache_read_input_tokens // 0),
       w: (((($u.input_tokens // 0) + $c5 * 1.25 + $c1 * 2) * $p[0] + ($u.output_tokens // 0) * $p[1]) / 1000000)})
  | . as $c
  | {calls: ($c | length), weight: ([$c[].w] | add // 0),
     by_family: (reduce $c[] as $x ({}; .[$x.f] += $x.w)),
     tokens: {input: ([$c[].in] | add // 0), output: ([$c[].out] | add // 0), cache_write_5m: ([$c[].c5] | add // 0),
              cache_write_1h: ([$c[].c1] | add // 0), cache_read: ([$c[].cr] | add // 0)},
     busy_minutes: ([$c[].t] as $ts | [range(1; $ts | length) | ($ts[.] - $ts[. - 1]) | if . > 600 then 600 else . end] | add // 0 | . / 60),
     first: ($c[0].t // null), last: ($c[-1].t // null)}'

# Pick (or queue) a start from the gathered inputs.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_DECIDE="$JQ_DEFS"'
  def cls($kind; $fam; $eff):
    ([$cfg.classes[] | select(.kind == $kind and .model == $fam and .effort == $eff) | . + {match: "exact"}] | first) //
    ([$cfg.classes[] | select(.model == $fam and .effort == $eff) | . + {match: "same model and effort"}] | first) //
    ([$cfg.classes[] | select(.kind == $cfg.fallback.kind and .model == $cfg.fallback.model and .effort == $cfg.fallback.effort) | . + {match: "fallback"}] | first);
  def rate($plan; $limit; $fam): ($cfg.plans[$plan][$limit]) as $r | if $r == null then null else ($r[$fam] // $r.other // null) end;
  def frate($plan): rate($plan; "fable_weekly"; "fable") // rate($plan; "weekly"; "fable");
  cls($req.kind; $req.family; $req.effort) as $c |
  # held: what running work on account $a still holds, by limit.
  def held($a):
    [$run[] | select(.account == $a.id) | . as $it | cls($it.kind; $it.family; $it.effort) as $ic |
      {task: $it.task, kind: $it.kind, family: $it.family, source: $it.source, assumed: ($it.assumed // false),
       rem: ([$ic.p75 - ($it.spent // 0), 0] | max)}];
  def check($a; $r; $t):
    held($a) as $h |
    (if $r.five != null and rate($a.plan; "five_hour"; $req.family) != null then
       ((if $r.five.reset == null then 300 else ($r.five.reset - $t) / 60 end) as $mins |
        (if $c.busy_p90 <= 0 then 1 else ([$mins / $c.busy_p90, 1] | min) end) as $scale |
        ($c.p90 * rate($a.plan; "five_hour"; $req.family) * ([$scale, 0] | max)) as $need |
        ([$h[] | .rem * (rate($a.plan; "five_hour"; .family) // 0)] | add // 0) as $held |
        {limit: "5h", left: $r.five.left, held: $held, reserve: $cfg.reserve.five_hour, need: $need,
         ok: ($r.five.left - $held - $cfg.reserve.five_hour >= $need)})
     elif $r.five != null then {limit: "5h", unsized: true, left: $r.five.left, ok: true}
     else {limit: "5h", unreported: true, ok: true} end),
    (($c.p90 * rate($a.plan; "weekly"; $req.family)) as $need |
     ([$h[] | .rem * rate($a.plan; "weekly"; .family)] | add // 0) as $held |
     {limit: "week", left: $r.week.left, held: $held, reserve: $cfg.reserve.weekly, need: $need,
      ok: ($r.week.left - $held - $cfg.reserve.weekly >= $need)}),
    (if $req.family == "fable" and $r.fable != null then
       (($c.p90 * frate($a.plan)) as $need |
        ([$h[] | select(.family == "fable") | .rem * frate($a.plan)] | add // 0) as $held |
        {limit: "fable", left: $r.fable.left, held: $held, reserve: $cfg.reserve.weekly, need: $need,
         rate: (if rate($a.plan; "fable_weekly"; "fable") == null then "weekly" else "fable_weekly" end),
         ok: ($r.fable.left - $held - $cfg.reserve.weekly >= $need)})
     else empty end);
  # weekly($r): the limiting scope of those that bound this job (all_models or
  # all_products, and model: or product: of its family) - the one with the
  # lowest known weekly score - as {scope, value}; value null when none is known.
  def weekly($r):
    [($r.weekly // {}) | to_entries[] | select(.key == "all_models" or .key == "all_products"
       or .key == "model:\($req.family)" or .key == "product:\($req.family)")] as $s |
    ([$s[] | select(.value != null)] | min_by(.value)) as $m |
    ($r.carve_out != null) as $inflated |
    if $m != null then {scope: $m.key, value: $m.value, inflated: $inflated}
    else {scope: (if ($s | length) > 0 then ([$s[].key] | join(",")) else null end), value: null, inflated: false} end;
  # carve_out: the standing reset carve-out of the account - for a measured
  # account the one its reading matched (quota_carve_out), for one that
  # could not be measured the one naming it (quota_account_carve_out, size_job).
  def evaluate($a):
    if ($a.reading.measured | not) then $a + {measured: false, fits: null, running: (held($a) | length), carve_out: $a.carve}
    else [check($a; $a.reading; $now)] as $ch |
      $a + {measured: true, checks: $ch, fits: ($ch | all(.ok)), running: (held($a) | length), held_work: held($a),
            weekly: weekly($a.reading), carve_out: $a.reading.carve_out} end;
  # The carve-out an account has, as a decision names it: the account, its
  # treatment, and his words with their time.
  def words($c): if ($c.words | length) > 120 then $c.words[0:117] + "..." else $c.words end;
  def takes_all($e): $e.carve_out != null and $e.carve_out.treat == "takes-every-job" and $e.carve_out.can_apply;
  def treatment($e):
    if takes_all($e) then "takes every job, fit or not"
    elif $e.carve_out.treat == "takes-every-job" then "takes every job, but no reset it can apply now, so first in line, must fit"
    else "first in line, must fit" end;
  def carve_named($e):
    "carve-out \($e.id): \(treatment($e)) (use \($e.carve_out.use) of \($e.carve_out.held) resets, \($e.carve_out.applied // "?") used,"
    + " \($e.carve_out.banked // "?") banked; his words \($e.carve_out.said): \"\(words($e.carve_out))\")";
  def sp: if .value == null then "unknown" else "\(.value)" end;
  # The reading a reset at $t would leave.
  def after($r; $t):
    $r | (if .five != null and .five.reset != null and .five.reset <= $t then .five = {left: 100, reset: ($t + 18000)} else . end)
       | (if .week.reset != null and .week.reset <= $t then .week = {left: 100, reset: ($t + 604800)} else . end)
       | (if .fable != null and .fable.reset != null and .fable.reset <= $t then .fable = {left: 100, reset: ($t + 604800)} else . end);
  def fits_at($a; $t): [check($a; after($a.reading; $t); $t)] | all(.ok);
  def line($e):
    "sizing: \($e.id) (\($e.plan))" +
    (if $e.measured | not then " | not measured: \($e.reading.why)" +
       (if $e.carve_out then " | carve-out: \(treatment($e))" else "" end)
     else ([$e.checks[] |
        if .unreported then " | \(.limit) not reported, unchecked"
        elif .unsized then " | \(.limit) \(.left | r1)% left, unsized"
        else " | \(.limit) \(.left | r1)-\(.held | r1) held-\(.reserve) reserve, needs \(.need | r1)\(if .rate == "weekly" then " (weekly rate)" else "" end): \(if .ok then "ok" else "short" end)" end] | join("")) +
       (if $e.reading.trust == "last-known" then " | last known, \((($e.reading.age // 0) / 60) | floor) min old" else "" end) +
       " | \($e.running) running | weekly score \($e.weekly | sp)\(if $e.weekly.scope then " (\($e.weekly.scope))" else "" end)"
       + (if $e.weekly.inflated then ", inflated by its carve-out | carve-out: \(treatment($e))" else "" end) end);
  [$acc[] | evaluate(.)] as $ev |
  # A carved-out account first in line; then measured figures before
  # last-known ones; within each, highest known weekly score first, unknown
  # after every known one, a tie by soonest weekly reset.
  ($ev | map(select(.measured))
       | sort_by([(if .carve_out == null then 1 else 0 end), (if .reading.trust == "last-known" then 1 else 0 end),
                  (if .weekly.value == null then 1 else 0 end), -(.weekly.value // 0), (.reading.week.reset // 9999999999)])) as $measured |
  # Accounts that could not be measured: a carved-out one first, then the
  # rest in the order of the file.
  ($ev | map(select(.measured | not))
       | sort_by(if .carve_out == null then 1 else 0 end)) as $unmeasured |
  ($measured + $unmeasured) as $ordered |
  # A carve-out that takes every job and can still apply a reset takes the
  # job without the fit check, in the order above. One whose 5-hour window,
  # week, or (for a Fable job) Fable allowance is spent right now is passed over, as a stopped worker helps no one
  # (and a reset that failed to apply must not send every start to an empty
  # account). Every other carve-out is only first in line: its fit decides as
  # for any other account.
  def spent($e; $w): $e.measured and $w != null and $w.left <= 0 and ($w.reset == null or $w.reset > $now);
  def spent_why($e):
    if spent($e; $e.reading.five) then "its 5-hour window spent until \($e.reading.five.reset | if . == null then "its reset" else iso end)"
    elif spent($e; $e.reading.week) then "its week spent until \($e.reading.week.reset | if . == null then "its reset" else iso end)"
    elif $req.family == "fable" and spent($e; $e.reading.fable) then "its Fable allowance spent until \($e.reading.fable.reset | if . == null then "its reset" else iso end)"
    else null end;
  ([$ordered[] | select(takes_all(.))]) as $marked |
  ([$marked[] | select(spent_why(.) == null)]) as $open |
  ([($marked[] | select(spent_why(.) != null) | "\(.id), \(spent_why(.))"),
    ($ordered[] | select(.carve_out != null and (takes_all(.) | not) and .fits == false)
      | "\(.id), first in line but the job does not fit")]
     | join("; ")) as $passed |
  (if $purpose != null then
     (([$ordered[] | select(.id == $purpose.account)] | first) // null) as $e |
     {decision: "purpose", account: $purpose.account, purpose: $purpose.name, weekly: ($e.weekly // null),
      why: ("for \($purpose.name): \($purpose.account) (his words \($purpose.said): \"\(words($purpose))\"); " +
        (if $e == null then "not one of the sized accounts"
         elif $e.fits == true then "it fits"
         elif $e.fits == false then "it does not fit, starting there anyway"
         else "not measured" end))}
   elif $explicit != "" then
     (([$ordered[] | select(.id == $explicit)] | first) // null) as $e |
     {decision: "explicit", account: $explicit,
      why: (if $e == null then "chosen by firstmate; not one of the sized accounts"
            elif $e.fits == true then "chosen by firstmate; fits"
            elif $e.fits == false then "chosen by firstmate; does not fit, starting anyway as chosen"
            else "chosen by firstmate; not measured" end)}
   elif ($open | length) > 0 then
     $open[0] as $m |
     {decision: "start", account: $m.id, weekly: ($m.weekly // null), carve_out: $m.id, warning: ($m.measured | not),
      why: (carve_named($m) +
        (if ($m.measured | not) then "; could not be measured, starting there with a warning"
         elif $m.fits then "; it fits"
         else "; it does not fit on its real figures, so a reset is due when it runs out" end) +
        (if $m.reading.trust == "last-known" then "; on last-known figures \((($m.reading.age // 0) / 60) | floor) min old" else "" end))}
   elif ([$measured[] | select(.fits)] | length) > 0 then
     ([$measured[] | select(.fits)]) as $fit |
     {decision: "start", account: $fit[0].id, weekly: $fit[0].weekly}
     + (if $fit[0].carve_out != null then {carve_out: $fit[0].id} else {} end)
     + {why: ((if $fit[0].carve_out != null then carve_named($fit[0]) + "; it fits, weekly score \($fit[0].weekly | sp)"
         elif $fit[0].weekly.value == null then "fits; weekly score unknown, no account that fits has a known one"
         else "fits; highest weekly score of the accounts that fit, \($fit[0].weekly.value) on \($fit[0].weekly.scope)" end) +
        (if $fit[0].weekly.value != null and ($fit | length) > 1 and $fit[1].weekly.value == $fit[0].weekly.value
            and $fit[1].reading.trust == $fit[0].reading.trust then "; tied, soonest weekly reset" else "" end) +
        (if $fit[0].reading.trust == "last-known" then
           "; on last-known figures \(($fit[0].reading.age / 60) | floor) min old, as no account that fits has measured ones (\($fit[0].reading.why // "T3 did not read it again"))"
         else "" end))}
   elif ($unmeasured | length) > 0 then
     {decision: "start", account: $unmeasured[0].id, warning: true}
     + (if $unmeasured[0].carve_out != null then {carve_out: $unmeasured[0].id} else {} end)
     + {why: ((if $unmeasured[0].carve_out != null then carve_named($unmeasured[0]) + "; " else "" end)
         + "no measured account fits; \($unmeasured[0].id) could not be measured, starting there with a warning")}
   else
     ([$measured[] | . as $a |
        ([$a.reading.five.reset, $a.reading.week.reset, $a.reading.fable.reset] | map(select(. != null and . > $now)) | unique) as $ts |
        ([$ts[] | select(fits_at($a; .))] | first) as $t | select($t != null) | {id: $a.id, at: $t}] | sort_by(.at) | first) as $soon |
     if $soon != null then
       {decision: "queue", account: $soon.id, at: $soon.at, why: "no account fits now; soonest fit after a reset"}
     else
       (([$measured[] | .reading.five.reset // empty | select(. > $now)] | min) // ($now + 1800)) as $t |
       {decision: "queue", account: null, at: $t, why: "no account fits now or after its next reset; retry then (it may still not fit)"}
     end
   end
   | if $passed != "" and .decision != "explicit" and .decision != "purpose"
     then .why += "; carve-out passed over for this start: \($passed)" else . end) as $d |
  ($ev | map(select(.id == $d.account)) | first) as $chosen |
  {class: $c, decision: $d,
   estimate: (if $chosen.measured then [$chosen.checks[] | {key: .limit, value: (.need // null)}] | from_entries else null end),
   lines: ([$ordered[] | line(.)] +
     [if $d.decision == "queue" and $moving != "" then
        "sizing: not moved off \($moving) - \($d.why); \(if $d.account then "\($d.account) " else "" end)at \($d.at | iso) (in \((($d.at - $now) / 60) | ceil) min) at the soonest"
      elif $d.decision == "queue" then
        "sizing: queued - \($d.why); \(if $d.account then "\($d.account) " else "" end)at \($d.at | iso) (in \((($d.at - $now) / 60) | ceil) min); the start is retried then"
      else "sizing: \(if $d.decision == "explicit" then "explicit" elif $moving != "" then "move" else "start" end) \($d.account) - \($d.why) (\($req.kind) \($req.family) \($req.effort) sized as \($c.kind) \($c.model) \($c.effort), \($c.match))" end] +
     [if $d.decision == "queue" and $moving == "" and (($d.at - $now) / 60) > $cfg.queue_notice_minutes then
        "sizing: the wait passes \($cfg.queue_notice_minutes) minutes - tell the captain" else empty end]),
   accounts: [$ev[] | {id, plan, measured, fits, running, weekly: (.weekly // null), reading, checks: (.checks // null), carve_out}],
   ranked: [$ordered[].id],
   running: $run}'

# --- shared helpers -------------------------------------------------------------

load_config() {
  [ -f "$CONFIG_FILE" ] || return 1
  CFG_JSON=$(jq -c "$JQ_CONFIG" "$CONFIG_FILE" 2>/dev/null) ||
    die "$CONFIG_FILE is not valid JSON (docs/configuration.md \"Worker sizing\")"
  case "$CFG_JSON" in
    '"error: '*) die "$CONFIG_FILE: $(printf '%s' "$CFG_JSON" | jq -r '.' | sed 's/^error: //') (docs/configuration.md \"Worker sizing\")" ;;
  esac
  # A quota-axi the caller's PATH may lack, such as the no-mistakes daemon's.
  local qa
  qa=$(cfg '.quota_axi_path')
  [ -z "$qa" ] || PATH="$(dirname "$(fm_claude_login_expand_home "$qa")"):$PATH"
  return 0
}
cfg() { printf '%s' "$CFG_JSON" | jq -r "$1"; }

# The login folder of account <id> on <backend>, in ACCT_ROOT, or ACCT_WHY.
account_root() {  # <backend> <id>
  ACCT_ROOT=
  ACCT_WHY=
  if [ "$1" = t3code ]; then
    if fm_claude_login_t3_root "$CONFIG" "$(fm_claude_login_default_t3_home "$(cfg '.t3_home // ""')" "$CONFIG")" "$2"; then
      ACCT_ROOT=$FM_CLAUDE_LOGIN_ROOT
    else
      ACCT_WHY=$FM_CLAUDE_LOGIN_WHY
      return 1
    fi
  elif [ "$2" = ordinary ]; then
    ACCT_ROOT=
  else
    ACCT_ROOT=$(fm_claude_login_normalize "$(fm_claude_login_expand_home "$2")")
  fi
  return 0
}

# Usage of the Claude transcripts for <worktree> under <root> between
# <start> and <end|null>, as JSON.
scan_usage() {  # <root> <worktree> <start> <end|null>
  local root=${1:-$HOME/.claude} wt=$2
  if [ -z "$wt" ]; then
    printf '{"found":false,"calls":0,"weight":0,"busy_minutes":0}'
    return 0
  fi
  scan_dir "$root/projects/$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')" "$3" "$4"
}

# Usage of the Claude transcripts in one project folder <dir>, as scan_usage.
scan_dir() {  # <dir> <start> <end|null>
  local dir=$1 start=$2 end=$3 mins
  if [ ! -d "$dir" ]; then
    printf '{"found":false,"calls":0,"weight":0,"busy_minutes":0}'
    return 0
  fi
  mins=$(( ($(now) - start) / 60 + 2 ))
  [ "$mins" -gt 0 ] || mins=2
  find "$dir" -name '*.jsonl' -type f -mmin "-$mins" -print 2>/dev/null |
    while IFS= read -r f; do grep -F '"usage"' "$f" 2>/dev/null; done |
    jq -R -c 'fromjson? // empty | select(.type == "assistant" and (.message.usage | type) == "object")
      | {rid: (.requestId // .message.id // .uuid), ts: .timestamp, m: (.message.model // ""), u: .message.usage}' 2>/dev/null |
    jq -n -c --argjson start "$start" --argjson end "$end" --argjson prices "$(cfg '.prices | tojson')" "$JQ_SCAN" 2>/dev/null |
    jq -c '. + {found: true}' 2>/dev/null || printf '{"found":false,"calls":0,"weight":0,"busy_minutes":0}'
}

# The last start record for <task>, or nothing.
last_start() {  # <task>
  [ -f "$RECORDS" ] || return 0
  jq -c --arg t "$1" 'select(.event == "start" and .task == $t)' "$RECORDS" 2>/dev/null | tail -1
}

family_of() {  # <model>
  local m
  m=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$m" in
    ''|default) cfg '.default_model' ;;
    *fable*) printf fable ;;
    *opus*) printf opus ;;
    *sonnet*) printf sonnet ;;
    *haiku*) printf haiku ;;
    *) printf other ;;
  esac
}
effort_of() {  # <effort>
  case "$1" in ''|default) cfg '.default_effort' ;; *) printf '%s' "$1" ;; esac
}

# carve_names <id> [login-folder]: every name a reset carve-out may know
# account <id> by, as a JSON array: its id, and `root:<login folder>` when the
# folder is known.
carve_names() {
  if [ "$#" -ge 2 ]; then
    jq -cn --arg id "$1" --arg root "$2" '[$id, "root:" + $root]'
  else
    jq -cn --arg id "$1" '[$id]'
  fi
}

# carved_accounts <backend> <accounts-filter>: the accounts the jq filter keeps
# that a standing carve-out names, in the file's order, one per line: the
# order a pick made with no sizing pass to rank by takes.
carved_accounts() {
  local carves id ids rows=''
  carves=$(fm_carve_outs_json "$CONFIG" "$(cfg '.t3_home')") || :
  [ -n "$carves" ] && [ "$carves" != '[]' ] || return 0
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    if account_root "$1" "$id"; then ids=$(carve_names "$id" "$ACCT_ROOT"); else ids=$(carve_names "$id"); fi
    rows+=$(jq -rn --arg id "$id" --argjson carves "$carves" --argjson ids "$ids" \
      "$FM_QUOTA_WEEKLY_JQ$JQ_CARVE"'carve($carves; $ids) | select(. != null) | $id')$'\n'
  done <<EOF
$(cfg ".accounts[] | select($2) | .id")
EOF
  printf '%s' "$rows" | sed '/^$/d'
}

# purpose_of <name>: the file's purpose <name> as {name, account, said, words};
# an error naming the purposes the file has when it has no such purpose.
purpose_of() {
  local p
  p=$(printf '%s' "$CFG_JSON" | jq -c --arg n "$1" '.purposes[$n] // null | if . == null then null else {name: $n, account, said, words} end')
  [ "$p" != null ] ||
    die "no purpose '$1' in $CONFIG_FILE (it names: $(printf '%s' "$CFG_JSON" | jq -r '.purposes | keys | if length == 0 then "none" else join(", ") end'))"
  printf '%s' "$p"
}

append_record() {  # <json>
  mkdir -p "$(dirname "$RECORDS")" || return 1
  printf '%s\n' "$1" >> "$RECORDS"
}

# --- pick -----------------------------------------------------------------------

# The account a task runs on, given the one it started on (step 3 of the
# header's fit states the rule).
current_account() {  # <task> <start-account>
  local acct
  acct=$(meta_get "$STATE/$1.usage-limit" moved_to)
  [ -n "$acct" ] || acct=$(meta_get "$STATE/$1.usage-limit" instance)
  case "$acct" in ''|-) acct=$2 ;; esac
  printf '%s' "$acct"
}

# The account a live task runs on, and whether that was assumed.
task_account() {  # <backend> <id> <meta> <accounts-json>
  local acct
  if [ "$1" = t3code ]; then
    acct=$(meta_get "$3" t3_instance)
  else
    acct=$(meta_get "$3" account)
  fi
  acct=$(current_account "$2" "$acct")
  if [ -z "$acct" ]; then
    acct=$(last_start "$2" | jq -r '.account // empty' 2>/dev/null)
  fi
  # A task recorded before any of that: the account whose login folder holds
  # its most recently written transcript.
  [ -n "$acct" ] || acct=$(transcript_account "$(meta_get "$3" worktree)" "$4")
  if [ -n "$acct" ]; then
    printf '%s\tfalse' "$acct"
  elif [ "$1" = t3code ]; then
    printf '%s\ttrue' "$(fm_claude_login_standing_instance "$CONFIG" "$SCRIPT_DIR/fm-t3-mcp.mjs")"
  else
    printf 'ordinary\ttrue'
  fi
}

# The account whose login folder has the newest transcript for <worktree>.
transcript_account() {  # <worktree> <accounts-json>
  local wt=$1 enc id root newest best='' best_t=0
  [ -n "$wt" ] || return 0
  enc=$(printf '%s' "$wt" | sed 's/[^A-Za-z0-9]/-/g')
  while IFS=$'\t' read -r id root; do
    [ -n "$id" ] || continue
    root=${root:-$HOME/.claude}
    [ -d "$root/projects/$enc" ] || continue
    newest=$(find "$root/projects/$enc" -name '*.jsonl' -type f -print0 2>/dev/null |
      xargs -0 stat -f %m 2>/dev/null | sort -n | tail -1)
    [ -n "$newest" ] || newest=$(find "$root/projects/$enc" -name '*.jsonl' -type f -print0 2>/dev/null |
      xargs -0 stat -c %Y 2>/dev/null | sort -n | tail -1)
    case "$newest" in ''|*[!0-9]*) continue ;; esac
    [ "$newest" -gt "$best_t" ] || continue
    best=$id
    best_t=$newest
  done <<EOF
$(printf '%s' "$2" | jq -r '.[] | [.id, .root] | @tsv' 2>/dev/null)
EOF
  printf '%s' "$best"
}

# The id of the no-mistakes run for <branch> in <worktree> while it is
# executing; nothing, and false, otherwise.
pipeline_executing() {  # <worktree> <branch>
  local out
  command -v no-mistakes >/dev/null 2>&1 || return 1
  [ -d "$1" ] || return 1
  out=$( cd "$1" 2>/dev/null && fm_run_timed 5 no-mistakes axi status 2>/dev/null </dev/null ) || return 1
  printf '%s\n' "$out" | awk -F, -v b="$2" '
    $2 == b {
      id = $1; st = $3
      gsub(/["[:space:]]/, "", id); gsub(/"/, "", st)
      if (st ~ /^(pending|running|fixing|ci)$/ && id != "") { print id; found = 1 }
      exit
    }
    END { exit !found }'
}

# The claude launcher a no-mistakes config names (agent_path_override.claude),
# or nothing. The block is a top-level `agent_path_override:` key with an
# indented `claude:` entry, as no-mistakes writes it; quotes and a trailing
# comment are dropped.
nm_claude_launcher() {  # <config.yaml>
  [ -f "$1" ] || return 0
  awk '
    /^[^[:space:]#]/ { block = ($0 ~ /^agent_path_override:[[:space:]]*(#.*)?$/); next }
    block && /^[[:space:]]+claude:/ {
      v = $0
      sub(/^[[:space:]]+claude:[[:space:]]*/, "", v)
      sub(/[[:space:]]+#.*$/, "", v)
      sub(/[[:space:]]+$/, "", v)
      if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
      print v
      exit
    }
  ' "$1"
}

# The account a run with no pick of its own runs claude on, in PIPELINE_ACCT:
# the account whose pipeline_launcher is the launcher no-mistakes' config
# names. Else why such a run cannot be placed, in PIPELINE_WHY; with
# bin/fm-nm-claude.sh named every run picks its own account, so one without a
# pick has not started claude yet. Both stay empty when no account names a
# pipeline_launcher, which leaves pipeline runs uncounted.
pipeline_account() {
  PIPELINE_ACCT=
  PIPELINE_WHY=
  [ "$(cfg '[.accounts[] | select(.pipeline_launcher)] | length')" -gt 0 ] || return 0
  local file="${NM_HOME:-${HOME:-}/.no-mistakes}/config.yaml" launcher
  launcher=$(nm_claude_launcher "$file")
  if [ -z "$launcher" ]; then
    PIPELINE_WHY="$file names no claude launcher (agent_path_override.claude)"
    return 0
  fi
  launcher=$(fm_claude_login_expand_home "$launcher")
  if [ "$(basename "$launcher")" = fm-nm-claude.sh ]; then
    PIPELINE_WHY="it has not picked its account yet"
    return 0
  fi
  PIPELINE_ACCT=$(printf '%s' "$CFG_JSON" | jq -r --arg l "$launcher" --arg h "${HOME:-}" '
    [.accounts[] | select(.pipeline_launcher and
      ((.pipeline_launcher | if . == "~" then $h elif startswith("~/") then $h + .[1:] else . end) == $l)) | .id] | first // empty')
  [ -n "$PIPELINE_ACCT" ] ||
    PIPELINE_WHY="no-mistakes runs claude through $launcher, which no account names as its pipeline_launcher"
}

gather_running() {  # <backend> <task> <accounts-json> -> JSON array on stdout
  local backend=$1 task=$2 accounts=$3 meta id kind harness last state acct assumed start root wt spent fam eff mode run
  local items='[]'
  pipeline_account
  for meta in "$STATE"/*.meta; do
    [ -f "$meta" ] || continue
    id=$(basename "$meta" .meta)
    [ "$id" != "$task" ] || continue
    kind=$(meta_get "$meta" kind)
    case "$kind" in ship|scout) ;; *) continue ;; esac
    harness=$(meta_get "$meta" harness)
    [ "$harness" = claude ] || continue
    [ -z "$(meta_get "$meta" remote_host)" ] || continue
    last=$(awk 'NF { l = $0 } END { print l }' "$STATE/$id.status" 2>/dev/null)
    state=${last%%[ :]*}
    case "$state" in done|failed) continue ;; esac
    IFS=$'\t' read -r acct assumed <<EOF
$(task_account "$backend" "$id" "$meta" "$accounts")
EOF
    root=$(printf '%s' "$accounts" | jq -r --arg a "$acct" '.[] | select(.id == $a) | .root' 2>/dev/null)
    start=$(meta_get "$meta" spawn_gen)
    start=${start#s}
    start=${start%%.*}
    case "$start" in ''|*[!0-9]*) start=$(stat -f %m "$meta" 2>/dev/null || stat -c %Y "$meta" 2>/dev/null || now) ;; esac
    wt=$(meta_get "$meta" worktree)
    fam=$(family_of "$(meta_get "$meta" model)")
    eff=$(effort_of "$(meta_get "$meta" effort)")
    spent=0
    if printf '%s' "$accounts" | jq -e --arg a "$acct" 'any(.[]; .id == $a)' >/dev/null 2>&1; then
      spent=$(scan_usage "$root" "$wt" "$start" null | jq '.weight // 0' 2>/dev/null) || spent=0
    fi
    items=$(printf '%s' "$items" | jq -c --arg t "$id" --arg a "$acct" --arg k "$kind" --arg f "$fam" --arg e "$eff" \
      --argjson s "${spent:-0}" --argjson as "$assumed" --argjson st "$start" \
      '. + [{task: $t, account: $a, kind: $k, family: $f, effort: $e, spent: $s, assumed: $as, started: $st, source: "worker"}]')
    mode=$(meta_get "$meta" mode)
    # A nightly review drives its own run whatever its delivery mode
    # (bin/fm-spawn.sh --nightly-review), so its run is counted too.
    if { [ -n "$PIPELINE_ACCT" ] || [ -n "$PIPELINE_WHY" ]; } &&
      { [ "$mode" = no-mistakes ] || [ "$(meta_get "$meta" nightly_review)" = 1 ]; } &&
      run=$(pipeline_executing "$wt" "$(meta_get "$meta" branch)"); then
      # The account the run picked (bin/fm-nm-claude.sh), else the fixed one.
      acct=$(meta_get "$PIPELINE_DIR/$run" account)
      acct=${acct:-$PIPELINE_ACCT}
      if [ -n "$acct" ]; then
        items=$(printf '%s' "$items" | jq -c --arg t "$id" --arg r "$run" --arg a "$acct" --arg f "$PIPELINE_FAMILY" --arg e "$PIPELINE_EFFORT" \
          '. + [{task: ($t + " pipeline"), run: $r, account: $a, kind: "pipeline", family: $f, effort: $e, spent: 0, source: "pipeline"}]')
      else
        printf 'sizing: no-mistakes run of %s not counted: %s\n' "$id" "$PIPELINE_WHY" >&2
      fi
    fi
  done
  # Starts picked moments ago whose task record is not written yet; once the
  # record exists the task is counted from it above.
  if [ -f "$RECORDS" ]; then
    local row tid
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      tid=$(printf '%s' "$row" | jq -r '.task')
      [ ! -f "$STATE/$tid.meta" ] || continue
      items=$(printf '%s' "$items" | jq -c --argjson r "$row" 'if any(.[]; .task == $r.task) then . else . + [$r] end')
    done <<EOF
$(tail -n 400 "$RECORDS" | jq -c --arg t "$task" --argjson since "$(( $(now) - $(cfg '.pending_minutes') * 60 ))" \
  'select(.event == "start" and .ts >= $since and .task != $t) | {task, account, kind, family, effort, spent: 0, source: "pending"}' 2>/dev/null)
EOF
  fi
  printf '%s' "$items"
}

ensure_check_script() {
  local tmp
  mkdir -p "$STATE" || return 1
  tmp=$(umask 077; mktemp "$STATE/.fm-size-check.XXXXXX") || return 1
  if ! {
    printf '#!/usr/bin/env bash\n'
    printf '# Written by bin/fm-size.sh: wakes firstmate when a queued worker start is due.\n'
    printf 'FM_HOME=%q FM_STATE_OVERRIDE=%q FM_DATA_OVERRIDE=%q FM_CONFIG_OVERRIDE=%q exec %q due\n' \
      "$FM_HOME" "$STATE" "$DATA" "$CONFIG" "$SCRIPT_DIR/fm-size.sh"
  } > "$tmp" || ! chmod 0700 "$tmp" || ! mv -f -- "$tmp" "$CHECK_SCRIPT"; then
    rm -f -- "$tmp"
    return 1
  fi
  FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-register.sh" "$CHECK_ID" >/dev/null
}

# size_job <backend> <task> <kind> <model> <family> <effort> <explicit> <accounts-filter> [purpose-json] [moving-from]
# One sizing pass under the sizing lock the caller holds: every account the
# jq filter keeps (`true` for all) is read at once, the running work is
# gathered, and the decision made: for <purpose-json> (purpose_of) its
# account, and for a move off <moving-from> the move's lines. On success SIZE_OUT is the decision's JSON
# and SIZE_MS its time; else SIZE_WHY is one line and it returns 1.
size_job() {
  local backend=$1 task=$2 kind=$3 model=$4 family=$5 eff=$6 explicit=$7 filter=$8 purpose=${9:-null} moving=${10:-}
  local t0 started read_at work sel n i id plan root reading accounts out rc carves ids
  SIZE_OUT=
  SIZE_WHY=
  SIZE_MS=0
  t0=$(fm_timing_now_ms)
  started=$(now)
  read_at=$(date +%s)
  work=$(mktemp -d "${TMPDIR:-/tmp}/fm-size.XXXXXX") || { SIZE_WHY="no scratch directory"; return 1; }
  sel=$(cfg "[.accounts[] | select($filter)]")
  carves=$(fm_carve_outs_json "$CONFIG" "$(cfg '.t3_home')") || :
  # Resolve every account's login, then read them all at once.
  n=$(printf '%s' "$sel" | jq 'length')
  i=0
  : > "$work/accounts.jsonl"
  while [ "$i" -lt "$n" ]; do
    id=$(printf '%s' "$sel" | jq -r ".[$i].id")
    if account_root "$backend" "$id"; then
      printf '%s\n' "$ACCT_ROOT" > "$work/root.$i"
      fm_claude_login_read "$(cfg '.t3_home')" "$ACCT_ROOT" "$(cfg '.read_seconds')" "$work/q.$i.json" &
    else
      printf '%s\n' "$ACCT_WHY" > "$work/why.$i"
    fi
    i=$((i + 1))
  done
  wait
  i=0
  while [ "$i" -lt "$n" ]; do
    id=$(printf '%s' "$sel" | jq -r ".[$i].id")
    plan=$(printf '%s' "$sel" | jq -r ".[$i].plan")
    root=''
    if [ -f "$work/why.$i" ]; then
      ids=$(carve_names "$id")
      reading=$(jq -c -n --arg w "$(cat "$work/why.$i")" '{measured: false, why: $w}')
    else
      root=$(cat "$work/root.$i")
      ids=$(carve_names "$id" "$root")
      if [ -s "$work/q.$i.json" ] && fm_quota_json_valid < "$work/q.$i.json" 2>/dev/null; then
        reading=$(jq -c --argjson carves "${carves:-[]}" --argjson ids "$ids" \
          --argjson now "$read_at" --argjson maxAge "$QUOTA_MAX_AGE" "$JQ_READING" "$work/q.$i.json" 2>/dev/null) ||
          reading='{"measured":false,"why":"cannot read the quota-axi snapshot"}'
      elif command -v quota-axi >/dev/null 2>&1; then
        reading='{"measured":false,"why":"quota-axi could not measure it"}'
      else
        reading='{"measured":false,"why":"quota-axi is not installed"}'
      fi
      reading=$(with_note "$reading" "$work/q.$i.json.note")
    fi
    jq -c -n --arg id "$id" --arg plan "$plan" --arg root "$root" --argjson r "$reading" \
      --argjson carves "${carves:-[]}" --argjson ids "$ids" "$FM_QUOTA_WEEKLY_JQ$JQ_CARVE"'
      {id: $id, plan: $plan, root: $root, reading: $r, carve: carve($carves; $ids)}' >> "$work/accounts.jsonl"
    i=$((i + 1))
  done
  accounts=$(jq -c -s '.' "$work/accounts.jsonl")
  gather_running "$backend" "$task" "$accounts" > "$work/running.json"

  out=$(jq -c -n --argjson cfg "$CFG_JSON" --argjson acc "$accounts" --argjson run "$(cat "$work/running.json")" \
    --argjson now "$started" --arg explicit "$explicit" --argjson purpose "$purpose" --arg moving "$moving" \
    --argjson req "$(jq -c -n --arg k "$kind" --arg f "$family" --arg e "$eff" --arg m "$model" '{kind: $k, family: $f, effort: $e, model: $m}')" \
    "$JQ_DECIDE" 2>&1)
  rc=$?
  rm -rf -- "${work:?}"
  if [ "$rc" -ne 0 ]; then
    SIZE_WHY="the sizing step failed: $(printf '%s' "$out" | head -1)"
    return 1
  fi
  SIZE_OUT=$out
  SIZE_MS=$(( $(fm_timing_now_ms) - t0 ))
  return 0
}

# The record fields every sizing pass shares, read from SIZE_OUT with $ms.
# shellcheck disable=SC2016  # jq program text: its $names are jq variables.
JQ_SIZED='
  class: (.class | {kind, model, effort, match, p75, p90, busy_p90}),
  accounts: [.accounts[] | {id, plan, measured, fits, running, weekly, reading, checks, carve_out}],
  running: [.running[] | {task, run, account, kind, family, effort, spent, source, assumed} | with_entries(select(.value != null))],
  sizing_ms: $ms'

# A start sizing could not run for: with no ranking to go by, a purpose's
# start still goes to its account, and otherwise the first candidate
# (<accounts-filter>) a standing carve-out names still gets it, with a
# warning and a record; else nothing is printed and the start goes where it
# would without the file.
pick_unsized() {  # <why> <task> <kind> <model> <family> <effort> <backend> <explicit> <accounts-filter> <purpose-json> <moving-from>
  local account='' why decision=start purpose=''
  if [ "${10}" != null ]; then
    account=$(printf '%s' "${10}" | jq -r '.account')
    purpose=$(printf '%s' "${10}" | jq -r '.name')
    decision=purpose
    why="$(printf '%s' "${10}" | jq -r '"for \(.name): \(.account) (his words \(.said): \"\(.words)\")"'); sizing skipped ($1), so starting there with a warning"
  elif [ -z "$8" ]; then
    account=$(carved_accounts "$7" "$9" | head -1)
    why="carve-out $account puts it first (bin/fm-reset-carve-out.sh list); sizing skipped ($1), so starting there with a warning"
  fi
  if [ -z "$account" ]; then
    printf 'warning: worker sizing skipped: %s\n' "$1" >&2
    return 0
  fi
  printf 'sizing: %s %s - %s\n' "$([ -n "${11}" ] && echo move || echo start)" "$account" "$why" >&2
  append_record "$(jq -cn --argjson ts "$(now)" --arg task "$2" --arg kind "$3" --arg model "$4" --arg family "$5" \
    --arg effort "$6" --arg backend "$7" --arg account "$account" --arg why "$why" --arg moving "${11}" \
    --arg decision "$decision" --arg purpose "$purpose" '
    {event: (if $moving == "" then "start" else "move" end), ts: $ts, task: $task, kind: $kind, model: $model, family: $family,
     effort: $effort, backend: $backend, decision: $decision, account: $account, why: $why,
     purpose: (if $purpose == "" then null else $purpose end), moving_from: (if $moving == "" then null else $moving end),
     weekly: null, warning: true, skipped: true, at: null, estimate: null, lines: 1}')" ||
    echo "warning: could not append the worker sizing record to $RECORDS" >&2
  printf '%s\n' "$account"
}

cmd_pick() {
  local task='' kind='' model='' effort='' backend='' explicit='' purpose_name='' moving=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --task|--kind|--model|--effort|--backend|--account|--for|--moving-from)
        [ "$#" -ge 2 ] || die "$1 needs a value"
        case "$1" in
          --task) task=$2 ;; --kind) kind=$2 ;; --model) model=$2 ;;
          --effort) effort=$2 ;; --backend) backend=$2 ;; --account) explicit=$2 ;;
          --for) purpose_name=$2 ;; --moving-from) moving=$2 ;;
        esac
        shift 2 ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  [ -n "$task" ] && [ -n "$backend" ] || die "pick needs --task and --backend"
  case "$kind" in ship|scout) ;; *) die "--kind must be ship or scout" ;; esac
  [ "$(printf '%s' "${explicit:+a}${purpose_name:+f}${moving:+m}" | wc -c | tr -d ' ')" -le 1 ] ||
    die "--account, --for and --moving-from are separate choices; give at most one"
  if [ ! -f "$CONFIG_FILE" ]; then
    [ -z "$purpose_name" ] || die "--for needs $CONFIG_FILE, whose purposes name each one's account"
    [ -z "$moving" ] || die "--moving-from needs $CONFIG_FILE to pick the account to move to"
    return 0
  fi
  command -v jq >/dev/null 2>&1 || { echo "warning: worker sizing skipped: jq is not installed" >&2; return 0; }
  local family eff ts decision account lines rc=0 purpose=null filter=true
  load_config
  [ -z "$purpose_name" ] || purpose=$(purpose_of "$purpose_name") || exit 2
  [ -z "$moving" ] || filter=".id != $(jq -cn --arg m "$moving" '$m')"
  family=$(family_of "$model")
  eff=$(effort_of "$effort")
  mkdir -p "$(dirname "$LOCK")"
  # shellcheck source=bin/fm-wake-lib.sh
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  local skipped=''
  if ! fm_lock_acquire_wait_max "$LOCK" 120; then
    skipped="another start held the sizing lock for 120 s"
  elif ! size_job "$backend" "$task" "$kind" "$model" "$family" "$eff" "$explicit" "$filter" "$purpose" "$moving"; then
    fm_lock_release "$LOCK"
    skipped=$SIZE_WHY
  fi
  if [ -n "$skipped" ]; then
    pick_unsized "$skipped" "$task" "$kind" "$model" "$family" "$eff" "$backend" "$explicit" "$filter" "$purpose" "$moving"
    return 0
  fi
  lines=$(printf '%s' "$SIZE_OUT" | jq -r '.lines[]')
  printf '%s\n' "$lines" >&2
  decision=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.decision')
  account=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.account // empty')
  ts=$(now)
  local event=start at=''
  [ -z "$moving" ] || event=move
  if [ "$decision" = queue ]; then
    [ -n "$moving" ] || event=queue
    at=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.at')
  fi
  append_record "$(printf '%s' "$SIZE_OUT" | jq -c --arg event "$event" --argjson ts "$ts" --arg task "$task" --arg kind "$kind" \
    --arg model "$model" --arg family "$family" --arg effort "$eff" --arg backend "$backend" --arg moving "$moving" \
    --argjson ms "$SIZE_MS" --argjson nlines "$(printf '%s\n' "$lines" | wc -l | tr -d ' ')" '
    {event: $event, ts: $ts, task: $task, kind: $kind, model: $model, family: $family, effort: $effort, backend: $backend,
     decision: .decision.decision, account: .decision.account, why: .decision.why, weekly: (.decision.weekly // null),
     purpose: (.decision.purpose // null), moving_from: (if $moving == "" then null else $moving end),
     warning: (.decision.warning // false),
     last_known: (.decision.account as $a | any(.accounts[]; .id == $a and .reading.trust == "last-known")),
     at: (.decision.at // null), estimate: .estimate,
     '"$JQ_SIZED"', lines: $nlines}')" ||
    echo "warning: could not append the worker sizing record to $RECORDS" >&2
  if [ "$decision" = queue ] && [ -n "$moving" ]; then
    # A move is not a start to retry: nothing is queued, and the caller escalates.
    rc=$QUEUED_EXIT
  elif [ "$decision" = queue ]; then
    mkdir -p "$QUEUE_DIR"
    printf 'at=%s\naccount=%s\nqueued=%s\nkind=%s\nmodel=%s\neffort=%s\n' "$at" "$account" "$ts" "$kind" "$model" "$eff" > "$QUEUE_DIR/$task"
    ensure_check_script || echo "warning: could not write or register $CHECK_SCRIPT; retry the start by hand" >&2
    rc=$QUEUED_EXIT
  elif [ -n "$moving" ]; then
    printf '%s\n' "$account"
  else
    rm -f -- "${QUEUE_DIR:?}/${task:?}"
    printf '%s\n' "$account"
  fi
  fm_lock_release "$LOCK"
  return "$rc"
}

# --- pipeline -----------------------------------------------------------------------

# The backend whose account ids the file uses: FM_BACKEND, else
# config/backend, else tmux. Runtime detection does not apply: a review agent
# runs under the no-mistakes daemon, not under firstmate's runtime.
pipeline_backend() {
  (
    # shellcheck source=bin/fm-backend.sh
    . "$SCRIPT_DIR/fm-backend.sh" >/dev/null 2>&1
    FM_BACKEND_CONFIG_DIR=$CONFIG
    fm_backend_explicit_name 2>/dev/null || printf tmux
  )
}

# The pipeline_launcher of account <id>, ~ expanded, or nothing.
launcher_of() {  # <id>
  local l
  l=$(printf '%s' "$CFG_JSON" | jq -r --arg id "$1" '.accounts[] | select(.id == $id) | .pipeline_launcher // empty' 2>/dev/null)
  [ -z "$l" ] || fm_claude_login_expand_home "$l"
}

# The most recent run pick, named by .last, as RECENT_RUN, RECENT_ACCOUNT and
# RECENT_LAUNCHER; returns 1 when there is none.
recent_pick() {
  local f
  RECENT_RUN=
  RECENT_ACCOUNT=
  RECENT_LAUNCHER=
  f=$(cat "$PIPELINE_DIR/.last" 2>/dev/null) || return 1
  case "$f" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
  RECENT_LAUNCHER=$(meta_get "$PIPELINE_DIR/$f" launcher)
  [ -n "$RECENT_LAUNCHER" ] || return 1
  RECENT_RUN=$f
  RECENT_ACCOUNT=$(meta_get "$PIPELINE_DIR/$f" account)
  return 0
}

# Write <run>'s pick unless another start of the run wrote one first, by an
# atomic hard link, so the first writer wins. Returns 0 when this call wrote it.
claim_pick() {  # <run> <account> <launcher> <why> <fallback>
  local tmp won=1
  mkdir -p "$PIPELINE_DIR" || return 1
  tmp=$(mktemp "$PIPELINE_DIR/.claim.XXXXXX") || return 1
  printf 'account=%s\nlauncher=%s\nts=%s\nfallback=%s\nwhy=%s\n' "$2" "$3" "$(now)" "$5" "$4" > "$tmp" &&
    ln "$tmp" "$PIPELINE_DIR/$1" 2>/dev/null && won=0
  rm -f -- "${tmp:?}"
  if [ "$won" = 0 ]; then
    printf '%s\n' "$1" > "$PIPELINE_DIR/.last.$$" && mv -f -- "$PIPELINE_DIR/.last.$$" "$PIPELINE_DIR/.last"
  fi
  return "$won"
}

# Run picks older than a week: no review runs that long.
prune_picks() {
  find "$PIPELINE_DIR" -type f -mtime +7 -name '[A-Za-z0-9_-]*' -exec rm -f -- {} + 2>/dev/null || true
}

# The accounts the last sizing pass (SIZE_OUT) read with no more of their week
# than the weekly reserve, one per line: out until their reset, so a review
# never falls back onto one while another account is not.
sized_out_accounts() {
  printf '%s' "$SIZE_OUT" | jq -r --argjson reserve "$(cfg '.reserve.weekly // 0')" \
    '.accounts[] | select(.measured and .reading.week.left <= $reserve) | .id'
}

# The first of the last sizing pass's ranking, then of the accounts naming a
# launcher, that sized_out_accounts does not list; nothing when all are out.
first_not_out() {
  local out candidate
  out=$(sized_out_accounts)
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    ! printf '%s\n' "$out" | grep -Fqx -- "$candidate" || continue
    printf '%s\n' "$candidate"
    return 0
  done <<EOF
$(printf '%s' "$SIZE_OUT" | jq -r '.ranked[]?' 2>/dev/null)
$(cfg '.accounts[] | select(.pipeline_launcher) | .id')
EOF
  return 0
}

# The first account naming a launcher that a standing carve-out names and
# that sized_out_accounts does not list: from the last sizing pass when one
# ran (<sized> 1), in its ranking, else by name in the file's order.
first_carved() {  # <sized>
  local out candidate
  out=$(sized_out_accounts)
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    ! printf '%s\n' "$out" | grep -Fqx -- "$candidate" || continue
    printf '%s\n' "$candidate"
    return 0
  done <<EOF
$(if [ "$1" = 1 ]; then
    printf '%s' "$SIZE_OUT" | jq -r '[.accounts[] | select(.carve_out != null) | .id] as $c | .ranked[] | select(($c | index(.)) != null)' 2>/dev/null
  else
    carved_accounts "$(pipeline_backend)" '.pipeline_launcher != null'
  fi)
EOF
  return 0
}

# Print <run>'s launcher.
run_launcher() {  # <run>
  printf '%s\n' "$(meta_get "$PIPELINE_DIR/$1" launcher)"
}

cmd_pipeline() {
  local run=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --run) [ "$#" -ge 2 ] || die "--run needs a value"; run=$2; shift 2 ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  if [ -z "$run" ]; then
    # shellcheck source=bin/fm-nm-run-lib.sh
    . "$SCRIPT_DIR/fm-nm-run-lib.sh"
    if fm_nm_run_of_folder; then run=$FM_NM_RUN; fi
  fi
  case "$run" in *[!A-Za-z0-9_-]*) die "--run must be a no-mistakes run id" ;; esac
  # A run that has picked keeps its account.
  if [ -n "$run" ] && [ -f "$PIPELINE_DIR/$run" ]; then
    run_launcher "$run"
    return 0
  fi
  local no_recent=''
  recent_pick || no_recent=1
  # Outside a run, or with nothing to size by: the most recent pick, unrecorded.
  if [ -z "$run" ] || [ ! -f "$CONFIG_FILE" ] || ! command -v jq >/dev/null 2>&1 || ! (load_config) >/dev/null 2>&1; then
    [ -n "$RECENT_LAUNCHER" ] || return 1
    printf '%s\n' "$RECENT_LAUNCHER"
    return 0
  fi
  load_config
  [ "$(cfg '[.accounts[] | select(.pipeline_launcher)] | length')" -gt 0 ] || return 1
  local account='' why='' fallback=false sized=0 locked=0 ranked='' measured decision='' launcher candidate=''
  mkdir -p "$(dirname "$LOCK")"
  # shellcheck source=bin/fm-wake-lib.sh
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  if fm_lock_acquire_wait_max "$LOCK" "$PIPELINE_LOCK_SECONDS"; then
    locked=1
    # Another start of this run may have picked while this one waited.
    if [ -f "$PIPELINE_DIR/$run" ]; then
      fm_lock_release "$LOCK"
      run_launcher "$run"
      return 0
    fi
    if size_job "$(pipeline_backend)" "$run" pipeline "$PIPELINE_FAMILY" "$PIPELINE_FAMILY" "$PIPELINE_EFFORT" '' '.pipeline_launcher != null'; then
      sized=1
    else
      why=$SIZE_WHY
    fi
  else
    why="another start held the sizing lock for $PIPELINE_LOCK_SECONDS s"
  fi
  if [ "$sized" = 1 ]; then
    decision=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.decision')
    measured=$(printf '%s' "$SIZE_OUT" | jq '[.accounts[] | select(.measured)] | length')
    ranked=$(printf '%s' "$SIZE_OUT" | jq -r '.ranked[0] // empty')
    if [ "$measured" -eq 0 ]; then
      why="quota could not be read ($(printf '%s' "$SIZE_OUT" | jq -r '[.accounts[] | "\(.id): \(.reading.why)"] | join("; ")'))"
    elif [ "$decision" = queue ]; then
      # A review cannot wait for a reset: the highest-ranked account.
      account=$ranked
      why="no account fits now and a review cannot wait, so the highest-ranked account, $(printf '%s' "$SIZE_OUT" | jq -r '.ranked[0] as $r | .accounts[] | select(.id == $r) | .weekly | if .value == null then "weekly score unknown" else "weekly score \(.value) on \(.scope)" end')"
    else
      account=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.account')
      why=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.why')
    fi
  fi
  # A review that cannot wait still never starts on an account its reading
  # shows out of its week while another account is not.
  if [ "$sized" = 1 ] && [ "$decision" = queue ] && [ -n "$account" ] && sized_out_accounts | grep -Fqx -- "$account"; then
    candidate=$(first_not_out)
    if [ -n "$candidate" ]; then
      why="$why; but $account has no more of its week than the reserve, so $candidate"
      account=$candidate
    fi
  fi
  if [ -z "$account" ]; then
    fallback=true
    if candidate=$(first_carved "$sized") && [ -n "$candidate" ]; then
      account=$candidate
      why="carve-out $account puts it first (bin/fm-reset-carve-out.sh list); $why"
    elif [ -z "$no_recent" ] && [ -n "$(launcher_of "$RECENT_ACCOUNT")" ]; then
      account=$RECENT_ACCOUNT
      why="$why; staying on the most recent pick, $RECENT_ACCOUNT, from run $RECENT_RUN"
    else
      account=${ranked:-$(cfg '[.accounts[] | select(.pipeline_launcher) | .id] | first')}
      why="$why; no earlier pick to stay on, so $account"
    fi
  fi
  launcher=$(launcher_of "$account")
  if claim_pick "$run" "$account" "$launcher" "$why" "$fallback"; then
    { if [ "$sized" = 1 ]; then printf '%s' "$SIZE_OUT"; else printf '{}'; fi; } |
      jq -c --argjson ts "$(now)" --arg run "$run" --arg account "$account" --arg launcher "$launcher" --arg why "$why" \
        --argjson fallback "$fallback" --arg family "$PIPELINE_FAMILY" --arg effort "$PIPELINE_EFFORT" --argjson ms "$SIZE_MS" '
        {event: "pipeline", ts: $ts, run: $run, kind: "pipeline", family: $family, effort: $effort,
         decision: (.decision.decision // null), account: $account, launcher: $launcher, why: $why, fallback: $fallback,
         weekly: (.decision.weekly // null), warning: (.decision.warning // false), estimate: (.estimate // null),
         last_known: any(.accounts[]?; .id == $account and .reading.trust == "last-known")}
        + (if .class then {'"$JQ_SIZED"'} else {} end)' > "$PIPELINE_DIR/.record.$$" 2>/dev/null &&
      append_record "$(cat "$PIPELINE_DIR/.record.$$")"
    rm -f -- "${PIPELINE_DIR:?}/.record.$$"
    prune_picks
  fi
  [ "$locked" = 0 ] || fm_lock_release "$LOCK"
  run_launcher "$run"
  return 0
}

# --- headless -----------------------------------------------------------------------

cmd_headless() {
  local model='' effort='' purpose_name=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --model|--effort|--for)
        [ "$#" -ge 2 ] || die "$1 needs a value"
        case "$1" in --model) model=$2 ;; --effort) effort=$2 ;; --for) purpose_name=$2 ;; esac
        shift 2 ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  [ -f "$CONFIG_FILE" ] || { echo "error: no $CONFIG_FILE, so no account names a launcher" >&2; return 1; }
  command -v jq >/dev/null 2>&1 || { echo "error: jq is not installed, so no launcher can be picked" >&2; return 1; }
  load_config
  [ "$(cfg '[.accounts[] | select(.pipeline_launcher)] | length')" -gt 0 ] ||
    { echo "error: no account in $CONFIG_FILE names a pipeline_launcher" >&2; return 1; }
  local family eff account='' why='' launcher sized=0 locked=0 purpose=null decision
  family=$(family_of "$model")
  eff=$(effort_of "$effort")
  if [ -n "$purpose_name" ]; then
    purpose=$(purpose_of "$purpose_name") || exit 2
    account=$(printf '%s' "$purpose" | jq -r '.account')
    why=$(printf '%s' "$purpose" | jq -r '"for \(.name): \(.account) (his words \(.said): \"\(.words)\")"')
    [ -n "$(launcher_of "$account")" ] ||
      { echo "error: purpose $purpose_name's account $account names no pipeline_launcher in $CONFIG_FILE" >&2; return 1; }
  else
    mkdir -p "$(dirname "$LOCK")"
    # shellcheck source=bin/fm-wake-lib.sh
    . "$SCRIPT_DIR/fm-wake-lib.sh"
    if fm_lock_acquire_wait_max "$LOCK" "$PIPELINE_LOCK_SECONDS"; then
      locked=1
      if size_job "$(pipeline_backend)" headless scout "${model:-default}" "$family" "$eff" '' '.pipeline_launcher != null'; then
        sized=1
      else
        why=$SIZE_WHY
      fi
    else
      why="another start held the sizing lock for $PIPELINE_LOCK_SECONDS s"
    fi
    if [ "$sized" = 1 ]; then
      # One line per account; the headless decision line below replaces pick's.
      printf '%s' "$SIZE_OUT" | jq -r '.lines[0:(.ranked | length)][]' >&2
      decision=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.decision')
      if [ "$decision" = queue ]; then
        # A headless run is starting now: the highest-ranked account not out.
        account=$(first_not_out)
        why="no account fits now and the run is starting now, so the highest-ranked account whose week is not out"
      else
        account=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.account')
        why=$(printf '%s' "$SIZE_OUT" | jq -r '.decision.why')
      fi
    fi
    if [ -z "$account" ]; then
      if account=$(first_carved "$sized") && [ -n "$account" ]; then
        why="carve-out $account puts it first (bin/fm-reset-carve-out.sh list); $why"
      else
        account=$(cfg '[.accounts[] | select(.pipeline_launcher) | .id] | first')
        why="$why; so the first account naming a launcher, $account"
      fi
    fi
  fi
  launcher=$(launcher_of "$account")
  printf 'sizing: headless %s - %s\n' "$account" "$why" >&2
  mkdir -p "$STATE/worker-sizing"
  { if [ "$sized" = 1 ]; then printf '%s' "$SIZE_OUT"; else printf '{}'; fi; } |
    jq -c --argjson ts "$(now)" --arg account "$account" --arg launcher "$launcher" --arg why "$why" \
      --arg model "${model:-default}" --arg family "$family" --arg effort "$eff" --argjson purpose "$purpose" --argjson ms "$SIZE_MS" '
      {event: "headless", ts: $ts, kind: "scout", model: $model, family: $family, effort: $effort,
       decision: (.decision.decision // (if $purpose != null then "purpose" else null end)), account: $account,
       launcher: $launcher, why: $why, purpose: ($purpose.name // null), weekly: (.decision.weekly // null),
       warning: (.decision.warning // false), estimate: (.estimate // null),
       last_known: any(.accounts[]?; .id == $account and .reading.trust == "last-known")}
      + (if .class then {'"$JQ_SIZED"'} else {} end)' > "$STATE/worker-sizing/.headless.$$" 2>/dev/null &&
    append_record "$(cat "$STATE/worker-sizing/.headless.$$")" ||
    echo "warning: could not append the worker sizing record to $RECORDS" >&2
  rm -f -- "${STATE:?}/worker-sizing/.headless.$$"
  [ "$locked" = 0 ] || fm_lock_release "$LOCK"
  printf '%s\n' "$launcher"
}

# --- finish -----------------------------------------------------------------------

cmd_finish() {
  local task=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --task) [ "$#" -ge 2 ] || die "--task needs a value"; task=$2; shift 2 ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  [ -n "$task" ] || die "finish needs --task"
  command -v jq >/dev/null 2>&1 || return 0
  local start_rec
  start_rec=$(last_start "$task")
  [ -n "$start_rec" ] || return 0
  [ -f "$CONFIG_FILE" ] && load_config || CFG_JSON='{"prices":{"fable":[8,40],"opus":[4,20],"sonnet":[2,10]},"read_seconds":20,"t3_home":""}'
  local meta="$STATE/$task.meta" started read_at backend account root wt usage reading limited window ended work moved
  started=$(printf '%s' "$start_rec" | jq -r '.ts')
  backend=$(printf '%s' "$start_rec" | jq -r '.backend')
  moved=$(meta_get "$STATE/$task.usage-limit" moved_to)
  account=$(current_account "$task" "$(printf '%s' "$start_rec" | jq -r '.account // empty')")
  wt=$(meta_get "$meta" worktree)
  ended=$(now)
  root=
  reading='{"measured":false,"why":"account not known"}'
  if [ -n "$account" ] && account_root "$backend" "$account"; then
    root=$ACCT_ROOT
    work=$(mktemp -d "${TMPDIR:-/tmp}/fm-size.XXXXXX") || work=
    if [ -n "$work" ]; then
      read_at=$(date +%s)
      if fm_claude_login_read "$(cfg '.t3_home // ""')" "$root" 15 "$work/q.json"; then
        reading=$(jq -c --argjson carves "$(fm_carve_outs_json "$CONFIG" "$(cfg '.t3_home // ""')" 2>/dev/null)" \
          --argjson ids "$(carve_names "$account" "$root")" --argjson now "$read_at" --argjson maxAge "$QUOTA_MAX_AGE" \
          "$JQ_READING" "$work/q.json" 2>/dev/null) || reading='{"measured":false,"why":"cannot read the snapshot"}'
      else
        reading='{"measured":false,"why":"quota-axi could not measure it"}'
      fi
      reading=$(with_note "$reading" "$work/q.json.note")
      rm -rf "$work"
    fi
  fi
  usage=$(scan_usage "$root" "$wt" "$started" "$ended")
  limited=false
  window=
  if [ -f "$STATE/$task.usage-limit" ]; then
    limited=true
    window=$(meta_get "$STATE/$task.usage-limit" window)
  fi
  append_record "$(jq -c -n --argjson ts "$ended" --arg task "$task" --arg account "$account" --argjson started "$started" \
    --argjson usage "$usage" --argjson reading "$reading" --argjson limited "$limited" --arg window "$window" \
    --arg moved "$moved" '
    {event: "finish", ts: $ts, task: $task, account: $account, duration_minutes: ((($ts - $started) / 60) | floor),
     usage: $usage, reading: $reading, cut_off: $limited,
     cut_off_window: (if $window == "" or $window == "-" then null else $window end),
     moved_to: (if $moved == "" then null else $moved end)}')" 2>/dev/null || true
  return 0
}

# --- due ----------------------------------------------------------------------------

cmd_due() {
  local f task at queued account t
  t=$(now)
  for f in "$QUEUE_DIR"/*; do
    [ -f "$f" ] || continue
    task=$(basename "$f")
    at=$(meta_get "$f" at)
    case "$at" in ''|*[!0-9]*) continue ;; esac
    [ "$at" -le "$t" ] || continue
    queued=$(meta_get "$f" queued)
    account=$(meta_get "$f" account)
    rm -f "$f"
    echo "check: worker sizing: queued start of $task is due${account:+ (expected to fit on $account)} after $(( (t - ${queued:-$t}) / 60 )) min; dispatch it again"
  done
  retire_check_script_if_idle
  return 0
}

retire_check_script_if_idle() {
  [ -e "$CHECK_SCRIPT" ] || return 0
  # shellcheck source=bin/fm-wake-lib.sh
  . "$SCRIPT_DIR/fm-wake-lib.sh"
  mkdir -p "$(dirname "$LOCK")" || return 0
  fm_lock_try_acquire "$LOCK" || return 0
  if [ -z "$(ls -A "$QUEUE_DIR" 2>/dev/null)" ]; then
    FM_HOME="$FM_HOME" FM_STATE_OVERRIDE="$STATE" "$SCRIPT_DIR/fm-check-unregister.sh" "$CHECK_ID" >/dev/null ||
      echo "warning: could not retire $CHECK_SCRIPT" >&2
  fi
  fm_lock_release "$LOCK"
}

# --- report -------------------------------------------------------------------------

cmd_report() {
  local since=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --since)
        [ "$#" -ge 2 ] || die "--since needs a value"
        since=$(jq -n -r --arg s "$2" "$JQ_DEFS"'$s | if test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") then . + "T00:00Z" else . end | ep // empty')
        [ -n "$since" ] || die "--since must be YYYY-MM-DD or YYYY-MM-DDTHH:MMZ"
        shift 2 ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  [ -f "$RECORDS" ] || { echo "worker sizing: no records yet ($RECORDS)"; return 0; }
  [ -f "$CONFIG_FILE" ] && load_config || CFG_JSON='{"plans":{}}'
  jq -r -n --argjson since "$since" --argjson cfg "$CFG_JSON" "$JQ_DEFS"'
    [inputs | select(.ts >= $since)] as $r |
    ($r | map(select(.event == "start"))) as $starts |
    ($r | map(select(.event == "queue"))) as $queues |
    ($r | map(select(.event == "finish")) | map({key: .task, value: .}) | from_entries) as $fin |
    ($starts | map(select($fin[.task] != null) | . as $s | $fin[$s.task] as $f |
      {cls: "\($s.kind) \($s.family) \($s.effort)", est: $s.class.p90, p75: $s.class.p75, act: ($f.usage.weight // 0),
       found: ($f.usage.found // false), cut: $f.cut_off, minutes: $f.duration_minutes})) as $pairs |
    "worker sizing since \(if $since == 0 then "the first record" else ($since | iso) end):",
    "  starts \($starts | length) (\($starts | map(select(.decision == "explicit")) | length) explicit, \($starts | map(select(.decision == "purpose")) | length) for a purpose, \($starts | map(select(.warning)) | length) on an unmeasured account), queued \($queues | length), finished \($fin | length)",
    ($r | map(select(.event == "move"))) as $moves |
    "  moves of a stopped worker sized \($moves | length) (\($moves | map(select(.decision == "queue")) | length) found no account with room); headless runs \($r | map(select(.event == "headless")) | length)",
    ($r | map(select(.event == "pipeline"))) as $runs |
    "  review runs \($runs | length) picked (\($runs | map(select(.fallback)) | length) fell back, quota unread now)\(if ($runs | length) > 0 then ": " + ($runs | group_by(.account) | map("\(.[0].account) \(length)") | join(", ")) else "" end)",
    ($r | map(select(.sizing_ms != null))) as $sized |
    "  sizing step: median \(($sized | map(.sizing_ms) | pct(0.5) // 0) | round) ms, max \($sized | map(.sizing_ms) | max // 0) ms, median \(($sized | map(.lines) | pct(0.5) // 0) | round) lines printed",
    "  cut off by a usage limit: \($pairs | map(select(.cut)) | length) of \($pairs | length) finished\(if ($pairs | map(select(.cut)) | length) > 0 then " (" + ($pairs | map(select(.cut)) | map(.cls) | join(", ")) + ")" else "" end)",
    "  per class: n, estimate p90 / p75 weight, actual median / max weight, finished above the p90",
    ($pairs | group_by(.cls)[] | . as $g |
      "    \($g[0].cls): \($g | length), \($g[0].est | r1) / \($g[0].p75 | r1), \($g | map(.act) | pct(0.5) | r1) / \($g | map(.act) | max | r1), \($g | map(select(.act > .est)) | length) above\(if ($g | map(select(.found | not)) | length) > 0 then " (\($g | map(select(.found | not)) | length) without transcripts)" else "" end)"),
    ($queues | map(. as $q | ($starts | map(select(.task == $q.task and .ts >= $q.ts)) | first) as $s |
       {task, wait: (if $s then (($s.ts - $q.ts) / 60 | round) else null end), planned: ((($q.at - $q.ts) / 60) | round)}) as $w |
     "  queued starts: \($w | map(select(.wait != null)) | length) started later, waits median \($w | map(.wait // empty) | pct(0.5) // "-") min, max \($w | map(.wait // empty) | max // "-") min (planned median \($w | map(.planned) | pct(0.5) // "-") min); \($w | map(select(.wait == null)) | length) not started yet")
  ' "$RECORDS"
}

# --- refit --------------------------------------------------------------------------

# Every review run picked at least PIPELINE_DONE_SECONDS ago, as refit samples
# of the pipeline class: its transcripts' weight and busy minutes on the
# account it picked (a run never moves), read from the project folder of the
# run's folder (<root>/projects/<...>-<run>). A run with no calls there is
# left out.
pipeline_samples() {
  local backend run acct ts root dir usage out='[]'
  backend=$(pipeline_backend)
  while IFS=$'\t' read -r run acct ts; do
    case "$run" in ''|*[!A-Za-z0-9_-]*) continue ;; esac
    account_root "$backend" "$acct" || continue
    root=${ACCT_ROOT:-$HOME/.claude}
    for dir in "$root/projects/"*"-$run"; do
      [ -d "$dir" ] || continue
      usage=$(scan_dir "$dir" "$ts" null)
      [ "$(printf '%s' "$usage" | jq -r '.calls // 0' 2>/dev/null)" != 0 ] || continue
      out=$(printf '%s' "$out" | jq -c --argjson u "$usage" --arg f "$PIPELINE_FAMILY" --arg e "$PIPELINE_EFFORT" \
        '. + [{kind: "pipeline", model: $f, effort: $e, w: $u.weight, busy: $u.busy_minutes}]')
    done
  done <<EOF
$(jq -r --argjson cut "$(( $(now) - PIPELINE_DONE_SECONDS ))" \
    'select(.event == "pipeline" and .ts <= $cut and (.account // "") != "") | [.run, .account, .ts] | @tsv' "$RECORDS" 2>/dev/null |
  awk -F'\t' '!seen[$1]++')
EOF
  printf '%s' "$out"
}

cmd_refit() {
  local min=5 write=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --min) [ "$#" -ge 2 ] || die "--min needs a value"; min=$2; shift 2 ;;
      --write) write=1; shift ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  case "$min" in ''|*[!0-9]*) die "--min must be a whole number" ;; esac
  load_config || die "no $CONFIG_FILE to refit"
  [ -f "$RECORDS" ] || { echo "worker sizing refit: no records yet"; return 0; }
  local result
  result=$(jq -c -n --argjson min "$min" --slurpfile c "$CONFIG_FILE" --argjson pipe "$(pipeline_samples)" "$JQ_DEFS"'
    [inputs] as $r |
    ($r | map(select(.event == "finish")) | map({key: .task, value: .}) | from_entries) as $fin |
    ($r | map(select(.event == "start" and $fin[.task] != null and ($fin[.task].usage.found // false))) | unique_by(.task)
      | map(. as $s | {kind: $s.kind, model: $s.family, effort: $s.effort, w: $fin[$s.task].usage.weight, busy: $fin[$s.task].usage.busy_minutes})
      | . + $pipe
      | group_by([.kind, .model, .effort]) | map({kind: .[0].kind, model: .[0].model, effort: .[0].effort, n: length,
          p75: (map(.w) | pct(0.75) | . * 100 | round / 100), p90: (map(.w) | pct(0.9) | . * 100 | round / 100),
          busy_p90: (map(.busy) | pct(0.9) | round)})) as $fit |
    $c[0] as $cfg |
    ($cfg.classes | map(. as $old | ([$fit[] | select(.kind == $old.kind and .model == $old.model and .effort == $old.effort)] | first) as $f |
       if $f != null and $f.n >= $min then $old + {p75: $f.p75, p90: $f.p90, busy_p90: $f.busy_p90, n: $f.n, refit: true} else $old end)) as $kept |
    ($fit | map(select(.n >= $min) | . as $f | select(($cfg.classes | any(.kind == $f.kind and .model == $f.model and .effort == $f.effort)) | not) | $f + {refit: true})) as $new |
    {config: ($cfg + {classes: (($kept + $new) | map(del(.refit)))}),
     changes: ([$kept[] | select(.refit)] + $new | map("\(.kind) \(.model) \(.effort): n \(.n), p75 \(.p75), p90 \(.p90), busy_p90 \(.busy_p90)")),
     thin: ($fit | map(select(.n < $min) | "\(.kind) \(.model) \(.effort): \(.n) finished"))}' "$RECORDS") ||
    die "cannot refit from $RECORDS"
  printf '%s' "$result" | jq -r '
    if (.changes | length) == 0 then "worker sizing refit: no class has enough finished records yet"
    else "worker sizing refit:", (.changes[] | "  " + .) end,
    (if (.thin | length) > 0 then "  kept (too few records): " + (.thin | join("; ")) else empty end)'
  if [ "$write" = 1 ] && [ "$(printf '%s' "$result" | jq '.changes | length')" -gt 0 ]; then
    cp "$CONFIG_FILE" "$CONFIG_FILE.bak-$(now)" || die "cannot back up $CONFIG_FILE"
    printf '%s' "$result" | jq '.config' > "$CONFIG_FILE.tmp.$$" || die "cannot write $CONFIG_FILE"
    mv "$CONFIG_FILE.tmp.$$" "$CONFIG_FILE" || die "cannot write $CONFIG_FILE"
    echo "  written to $CONFIG_FILE (backup beside it)"
  fi
}

case "${1-}" in
  pick) shift; cmd_pick "$@" ;;
  pipeline) shift; cmd_pipeline "$@" ;;
  headless) shift; cmd_headless "$@" ;;
  finish) shift; cmd_finish "$@" ;;
  due) shift; cmd_due "$@" ;;
  report) shift; cmd_report "$@" ;;
  refit) shift; cmd_refit "$@" ;;
  -h|--help|help) usage ;;
  *) die "usage: fm-size.sh pick|pipeline|headless|finish|due|report|refit (see --help)" ;;
esac
