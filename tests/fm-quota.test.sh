#!/usr/bin/env bash
# Behavior tests for bin/fm-quota.sh: T3 Code's saved usage readings become
# one quota-axi snapshot, with each reading's real age, no stale or
# unavailable reading passed off as fresh, Antigravity's Gemini and
# Claude/GPT groups kept apart, and several accounts of one provider kept as
# lanes.
#
# Each case writes a fake T3 data folder (userdata/settings.json and
# caches/<instance>.json, the shapes T3 saves). The snapshot subcommand shows
# the mapping without quota-axi; a fake quota-axi shows how the snapshot is
# handed over. When a real quota-axi is installed, the last case proves it
# reads the snapshot and computes spendPriority and the weekly score from it -
# offline, since the snapshot alone answers.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-quota)
TOOL="$ROOT/bin/fm-quota.sh"
NOW=2026-12-06T10:00:00Z
NOW_EPOCH=$(jq -rn --arg t "$NOW" '$t | fromdateiso8601')

# new_case <name> -> sets CASE T3 HOME_DIR FAKEBIN
new_case() {
  CASE="$TMP_ROOT/$1"
  T3="$CASE/t3"
  HOME_DIR="$CASE/home"
  FAKEBIN="$CASE/fakebin"
  mkdir -p "$T3/userdata" "$T3/caches" "$HOME_DIR/config" "$FAKEBIN" "$CASE/user-home"
  printf '{"providerInstances":{}}\n' > "$T3/userdata/settings.json"
  cat > "$FAKEBIN/quota-axi" <<SH
#!/usr/bin/env bash
{ printf 'args=%s\n' "\$*"
  printf 'env=%s|%s|%s\n' "\${CLAUDE_CONFIG_DIR-unset}" "\${CODEX_HOME-unset}" "\${QUOTA_AXI_CLAUDE_PROFILES-unset}"
} >> '$CASE/calls'
cp "\$QUOTA_AXI_SNAPSHOT" '$CASE/handed.json'
printf 'quota-axi answer\n'
exit "\$(cat '$CASE/exit' 2>/dev/null || echo 0)"
SH
  chmod +x "$FAKEBIN/quota-axi"
}

# instance <id> <driver> [homePath] [extra-config-json]: register it in settings.json.
instance() {
  local s="$T3/userdata/settings.json"
  jq --arg i "$1" --arg d "$2" --arg h "${3-}" --argjson x "${4:-{\}}" \
    '.providerInstances[$i] = ({driver: $d, enabled: true, config: {homePath: $h}} + $x)' "$s" > "$s.tmp" && mv "$s.tmp" "$s"
}

# reading <id> <driver> <email> <checkedAt> <windows-json> [usageDriver] [extra-usageLimits-json]
reading() {
  jq -n --arg i "$1" --arg d "$2" --arg e "$3" --arg at "$4" --argjson w "$5" --arg u "${6-}" --argjson x "${7:-{\}}" '
    {instanceId: $i, driver: $d, enabled: true, auth: {email: $e},
     usageLimits: ({checkedAt: $at, windows: $w} + $x)}
    + (if $u == "" then {} else {usageDriver: $u} end)' > "$T3/caches/$1.json"
}

# ago <seconds>: the ISO time that many seconds before NOW.
ago() { jq -rn --argjson s "$((NOW_EPOCH - $1))" '$s | todate'; }

# run_tool [snapshot] [args...]: the tool on this case's T3 folder and clock.
run_tool() {
  local sub=
  case "${1-}" in snapshot|weekly) sub=$1; shift ;; esac
  env -i HOME="$CASE/user-home" PATH="$FAKEBIN:$PATH" FM_HOME="$HOME_DIR" FM_QUOTA_NOW="$NOW_EPOCH" \
    ${FM_QUOTA_MAX_AGE+FM_QUOTA_MAX_AGE="$FM_QUOTA_MAX_AGE"} \
    CLAUDE_CONFIG_DIR="$CASE/ambient-claude" CODEX_HOME="$CASE/ambient-codex" \
    QUOTA_AXI_CLAUDE_PROFILES="$CASE/ambient-profiles" "$TOOL" ${sub:+"$sub"} --t3-home "$T3" "$@"
}

CLAUDE_W='[{"id":"five_hour","kind":"session","label":"5-hour","usedPercent":12.4,"windowDurationMins":300,"resetsAt":"2026-12-06T12:00:00Z"},
  {"id":"seven_day","kind":"weekly","label":"Weekly","usedPercent":54,"windowDurationMins":10080},
  {"id":"seven_day_fable","kind":"weekly","label":"Weekly · Fable","usedPercent":23.6,"windowDurationMins":10080},
  {"id":"monthly_spend","kind":"monthly","label":"Monthly spend","usedPercent":3}]'
AGY_W='[{"id":"3p-5h","kind":"session","label":"Claude and GPT models · 5-hour","usedPercent":40,"windowDurationMins":300},
  {"id":"gemini-5h","kind":"session","label":"Gemini Models · 5-hour","usedPercent":10,"windowDurationMins":300},
  {"id":"3p-weekly","kind":"weekly","label":"Claude and GPT models · Weekly","usedPercent":70,"windowDurationMins":10080},
  {"id":"gemini-weekly","kind":"weekly","label":"Gemini Models · Weekly","usedPercent":20,"windowDurationMins":10080}]'

test_each_provider_maps_to_quota_axi_windows() {
  local out
  new_case map
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  reading codex codex c@example.test "$(ago 60)" '[{"id":"primary","label":"5-hour","usedPercent":30,"windowDurationMins":300},
    {"id":"secondary","label":"Weekly","usedPercent":6,"windowDurationMins":10080},
    {"id":"tertiary","label":"Other","usedPercent":1,"windowDurationMins":90}]'
  reading antigravity antigravity g@example.test "$(ago 60)" "$AGY_W"
  reading acpRegistry_grok_build acpRegistry x@example.test "$(ago 60)" \
    '[{"id":"subscription","kind":"weekly","label":"Weekly","usedPercent":5,"windowDurationMins":10080}]' grok
  reading opencode opencode o@example.test "$(ago 60)" '[]'
  out=$(run_tool snapshot 2>"$CASE/err")
  assert_equals '["agy","claude","codex","grok"]' "$(jq -c '[.providers[].provider]' <<< "$out")" "only the four providers T3 reads become rows"
  assert_equals '[["five_hour",12,88,18000],["seven_day",54,46,604800],["model:fable",24,76,604800],["extra_usage",3,97,null]]' \
    "$(jq -c '[.providers[] | select(.provider == "claude") | .windows[] | [.id, .percentUsed, .percentRemaining, .windowSeconds]]' <<< "$out")" \
    "claude windows keep quota-axi's names, whole percentages, and lengths"
  assert_equals '["five_hour","weekly","window:1.5h"]' \
    "$(jq -c '[.providers[] | select(.provider == "codex") | .windows[].id]' <<< "$out")" "codex windows are named by their length"
  assert_equals '["claude_gpt_5h","gemini_5h","claude_gpt_weekly","gemini_weekly"]' \
    "$(jq -c '[.providers[] | select(.provider == "agy") | .windows[].id]' <<< "$out")" \
    "Antigravity's Gemini and Claude/GPT groups stay separate agy windows"
  assert_equals '[["credits","weekly",5]]' \
    "$(jq -c '[.providers[] | select(.provider == "grok") | .windows[] | [.id, .kind, .percentUsed]]' <<< "$out")" "grok's subscription is its credits bound"
  assert_equals '["cache"]' "$(jq -c '[.providers[].source] | unique' <<< "$out")" "every row is a cached reading"
  assert_equals "$(ago 60)" "$(jq -r '.providers[] | select(.provider == "claude") | .state.refreshedAt' <<< "$out")" \
    "each row keeps T3's own reading time"
  assert_equals '3' "$(jq '.schemaVersion' <<< "$out")" "the snapshot is quota-axi's cache format"
  assert_not_contains "$(cat "$CASE/err")" "fm-quota:" "fresh readings print no notes"
  pass "each provider's T3 windows map to the windows quota-axi's own reader names"
}

test_old_unavailable_and_unmappable_readings_are_unknown() {
  local out err
  new_case stale
  reading claudeAgent claudeAgent a@example.test "$(ago 900)" "$CLAUDE_W"
  reading codex codex c@example.test "$(ago 30)" '[{"id":"individual","label":"Monthly","usedPercent":10}]'
  reading antigravity antigravity g@example.test "$(ago 30)" '[]' "" '{"unavailable":"auth","message":"sign in again"}'
  reading grok grok x@example.test "2026-12-06T11:00:00Z" '[{"id":"subscription","kind":"weekly","usedPercent":5}]'
  jq -n '{instanceId: "claudeBare", driver: "claudeAgent", enabled: true, auth: {email: "d@example.test", status: "unauthenticated"}}' > "$T3/caches/claudeBare.json"
  out=$(run_tool snapshot 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_equals '[]' "$(jq -c '.providers' <<< "$out")" "no unusable reading reaches the snapshot"
  assert_contains "$err" "fm-quota: claude on T3 instance claudeBare: T3 has no usage reading (T3 reports it signed out); reported unknown" "a signed-out instance saved without a reading is named"
  assert_contains "$err" "fm-quota: claude on T3 instance claudeAgent: T3 reading is 15m old, over the 10m limit; reported unknown" "an old reading is named with its age"
  assert_contains "$err" "fm-quota: codex on T3 instance codex: T3 reading has a codex window quota-axi has no name for; reported unknown" "an unmappable Codex window is named"
  assert_contains "$err" "fm-quota: agy on T3 instance antigravity: T3 could not read it (sign in again); reported unknown" "T3's own failure is named"
  assert_contains "$err" "fm-quota: grok on T3 instance grok: T3 reading is dated in the future" "a future reading is refused"
  out=$(FM_QUOTA_MAX_AGE=1200 run_tool snapshot 2>/dev/null)
  assert_equals '["claude"]' "$(jq -c '[.providers[].provider]' <<< "$out")" "FM_QUOTA_MAX_AGE moves the age limit"
  out=$(FM_QUOTA_MAX_AGE=soon run_tool snapshot 2>&1); expect_code 2 "$?" "a malformed age limit is a usage error"
  pass "old, unavailable, future, and unmappable readings are reported unknown with their reason"
}

test_a_reading_past_its_reset_is_left_out_alone() {
  local out err
  new_case reset
  printf 'claude=claudeAgent\n' > "$HOME_DIR/config/t3code-instances"
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  reading claudeSecond claudeAgent b@example.test "$(ago 240)" "$(jq -c --arg r "$(ago 120)" '.[0].resetsAt = $r' <<< "$CLAUDE_W")"
  reading claudeThird claudeAgent c@example.test "$(ago 60)" "$(jq -c '.[0].resetsAt = "soon"' <<< "$CLAUDE_W")"
  out=$(run_tool snapshot 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_equals '["t3:claudeAgent"]' "$(jq -c '[.providers[].state.sourcesTried[0]]' <<< "$out")" \
    "only the account whose windows have not reset reaches the snapshot"
  assert_contains "$err" "fm-quota: claude on T3 instance claudeSecond: T3 reading predates its five_hour reset at $(ago 120); reported unknown" \
    "a reading taken before its window reset is named"
  assert_contains "$err" "fm-quota: claude on T3 instance claudeThird: T3 reading has an unreadable five_hour reset time (soon); reported unknown" \
    "a reading whose reset time cannot be read is named"
  pass "a reading past its window's reset is left out on its own, with its reason"
}

test_claude_accounts_are_lanes_with_the_standing_one_default() {
  local out err
  new_case lanes
  instance claudeAgent claudeAgent ""
  instance claudeSecond claudeAgent "$CASE/second"
  # shellcheck disable=SC2088  # T3 keeps a homePath exactly as written, ~ included.
  instance claudeThird claudeAgent "~/third"
  instance claudeOld claudeAgent "$CASE/second-again"
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  reading claudeSecond claudeAgent b@example.test "$(ago 30)" "$CLAUDE_W"
  reading claudeOld claudeAgent b@example.test "$(ago 3000)" "$CLAUDE_W"
  reading claudeThird claudeAgent c@example.test "$(ago 90)" "$CLAUDE_W"
  printf 'claude=claudeSecond\n' > "$HOME_DIR/config/t3code-instances"
  out=$(run_tool snapshot 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_equals '[[null,"t3:claudeSecond"],["claudeagent","t3:claudeAgent"],["claudethird","t3:claudeThird"]]' \
    "$(jq -c '[.providers[] | [.accountKey, .state.sourcesTried[0]]] | sort_by(.[0] // "")' <<< "$out")" \
    "the standing account is the default row and every other account its own lane"
  assert_not_contains "$err" "claudeOld" "an old duplicate of an answered account is not noise"
  printf 'claude=claudeGone\n' > "$HOME_DIR/config/t3code-instances"
  out=$(run_tool snapshot 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_contains "$err" "claude: T3 reads 3 accounts and none is the standing one, so every one is its own lane" "no standing account is named"
  pass "several Claude accounts become lanes, the standing instance's account the default"
}

test_one_account_is_selected_by_instance_or_login() {
  local out err
  new_case select
  instance claudeAgent claudeAgent ""
  instance claudeThird claudeAgent " ~/third/ "
  instance codexWork codex "$CASE/codex-work"
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  reading claudeThird claudeAgent c@example.test "$(ago 60)" "$CLAUDE_W"
  reading codexWork codex w@example.test "$(ago 60)" '[{"id":"primary","usedPercent":6,"windowDurationMins":10080}]'
  out=$(run_tool snapshot --login "claude:$CASE/user-home/third" 2>/dev/null)
  assert_equals '[["claude",null,"t3:claudeThird"]]' "$(jq -c '[.providers[] | [.provider, .accountKey, .state.sourcesTried[0]]]' <<< "$out")" \
    "a login folder selects its instance's reading as the ordinary row"
  out=$(run_tool snapshot --login claude:ordinary 2>/dev/null)
  assert_equals '["t3:claudeAgent"]' "$(jq -c '[.providers[].state.sourcesTried[0]]' <<< "$out")" "ordinary is the instance with no homePath"
  out=$(run_tool snapshot --login "claude:$CASE/user-home/.claude" 2>/dev/null)
  assert_equals '["t3:claudeAgent"]' "$(jq -c '[.providers[].state.sourcesTried[0]]' <<< "$out")" "the home .claude folder is the ordinary login"
  out=$(run_tool snapshot --login "codex:$CASE/codex-work" 2>/dev/null)
  assert_equals '["codex"]' "$(jq -c '[.providers[].provider]' <<< "$out")" "a Codex login is selected the same way"
  out=$(run_tool snapshot --instance codexWork 2>/dev/null)
  assert_equals '["t3:codexWork"]' "$(jq -c '[.providers[].state.sourcesTried[0]]' <<< "$out")" "an instance id selects its reading"
  out=$(run_tool snapshot --login "claude:$CASE/nowhere" 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_equals '[]' "$(jq -c '.providers' <<< "$out")" "a login no instance reads has no row"
  assert_contains "$err" "fm-quota: no T3 instance answers claude login $CASE/nowhere; reported unknown" "the missing login is named"
  out=$(run_tool --instance a --login claude:x 2>&1); expect_code 2 "$?" "--instance and --login together are refused"
  out=$(run_tool --login grok:x 2>&1); expect_code 2 "$?" "only claude and codex logins are selectable"
  pass "--instance and --login select one account's reading"
}

test_quota_axi_answers_from_the_snapshot_alone() {
  local out rc
  new_case run
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  reading antigravity antigravity g@example.test "$(ago 60)" "$AGY_W"
  out=$(run_tool --json 2>/dev/null); rc=$?
  expect_code 0 "$rc" "a run passes quota-axi's exit status"
  assert_equals 'quota-axi answer' "$out" "quota-axi's own output is printed"
  assert_grep 'args=--json --provider agy,claude' "$CASE/calls" "with no --provider, the providers T3 reads are named"
  assert_grep 'env=unset|unset|unset' "$CASE/calls" "no ambient login or profile list reaches quota-axi"
  assert_equals '["agy","claude"]' "$(jq -c '[.providers[].provider]' "$CASE/handed.json")" "quota-axi gets the snapshot"
  : > "$CASE/calls"
  run_tool --provider codex >/dev/null 2>&1
  assert_equals 'args=--provider codex' "$(sed -n 's/^args=/&/p' "$CASE/calls")" "an explicit --provider passes through unchanged"
  printf '1\n' > "$CASE/exit"
  run_tool >/dev/null 2>&1; expect_code 1 "$?" "quota-axi's failure is the script's"
  rm -f "$CASE/calls"
  out=$(run_tool auth 2>&1); expect_code 2 "$?" "auth is refused"
  out=$(run_tool --provider claude --profile-only 2>&1); expect_code 2 "$?" "--profile-only is refused"
  assert_absent "$CASE/calls" "a refused read never runs quota-axi"
  pass "quota-axi answers from the snapshot alone, with no live login in reach"
}

test_weekly_prints_the_weeks_score_of_every_scope() {
  local out rc
  new_case weekly
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  # quota-axi's --full --json report: claude's all_models scope is bounded by a
  # 5-hour window burning fast and a week with half its allowance left and
  # 40% of it (2.8 days) to go; agy's Gemini week is untouched.
  cat > "$CASE/report.json" <<'JSON'
{"schemaVersion": 5, "providers": [
  {"provider": "claude", "windows": [
     {"id": "five_hour", "kind": "session", "percentRemaining": 10,
      "pace": {"status": "ahead", "burnMultiple": 3, "timeRemainingPercent": 80, "cycleSeconds": 18000}},
     {"id": "seven_day", "kind": "weekly", "percentRemaining": 50,
      "pace": {"status": "behind", "burnMultiple": 1, "timeRemainingPercent": 40, "cycleSeconds": 604800}}],
   "quotaSemantics": {"status": "known", "effectiveAvailability": [
     {"scope": "all_models", "status": "known", "boundedBy": ["five_hour", "seven_day"], "selection": {"status": "known", "spendPriority": -0.5}}]}},
  {"provider": "agy", "accountKey": "default", "windows": [
     {"id": "gemini_5h", "kind": "session", "percentRemaining": 100},
     {"id": "gemini_weekly", "kind": "weekly", "percentRemaining": 100,
      "pace": {"status": "behind", "timeRemainingPercent": 100, "cycleSeconds": 604800}}],
   "quotaSemantics": {"status": "known", "effectiveAvailability": [
     {"scope": "gemini", "status": "known", "boundedBy": ["gemini_5h", "gemini_weekly"], "selection": {"status": "known", "spendPriority": 1}}]}},
  {"provider": "codex", "windows": [
     {"id": "weekly", "kind": "weekly", "percentRemaining": 40,
      "pace": {"status": "behind", "burnMultiple": 1, "timeRemainingPercent": 0.005, "cycleSeconds": 604800}}],
   "quotaSemantics": {"status": "known", "effectiveAvailability": [
     {"scope": "all_models", "status": "known", "boundedBy": ["weekly"], "selection": {"status": "unknown"}}]}}]}
JSON
  cat > "$FAKEBIN/quota-axi" <<SH
#!/usr/bin/env bash
printf 'args=%s\n' "\$*" >> '$CASE/calls'
cat '$CASE/report.json'
SH
  out=$(run_tool weekly 2>/dev/null); rc=$?
  expect_code 0 "$rc" "weekly passes quota-axi's exit status"
  assert_grep 'args=--full --json --provider claude' "$CASE/calls" "weekly reads quota-axi's full report once, for the providers T3 reads"
  assert_equals "weekly:
  provider=claude scope=all_models weeklyScore=2.125 windows=seven_day
  provider=agy account=default scope=gemini weeklyScore=1 windows=gemini_weekly
  provider=codex scope=all_models weeklyScore=unknown windows=weekly why=weekly_unmeasurable" "$out" \
    "each scope's score is its week's alone (50 / 40 x a weight of 1.7 at 2.8 days), an untouched week is measured, and a week under quota-axi's 0.01% time floor is unknown"
  out=$(run_tool weekly --provider claude 2>&1); expect_code 2 "$?" "weekly takes no quota-axi arguments"
  pass "weekly prints each scope's weekly score, leaving out the 5-hour window"
}

test_weekly_marks_a_planned_reset() {
  local out
  new_case weekly-planned
  instance claudeAgent claudeAgent
  instance claudeSecond claudeAgent
  printf 'claude=claudeSecond\n' > "$HOME_DIR/config/t3code-instances"
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  # Two Claude lanes, each with half its week left and the whole week to go
  # (score 0.5): claudeagent and the standing account (default).
  cat > "$CASE/report.json" <<'JSON'
{"schemaVersion": 6, "providers": [
  {"provider": "claude", "accountKey": "claudeagent", "windows": [
     {"id": "seven_day", "kind": "weekly", "percentRemaining": 50, "resetsAt": "2026-12-09T01:59:59.771Z",
      "pace": {"status": "behind", "timeRemainingPercent": 100, "cycleSeconds": 604800}}],
   "quotaSemantics": {"status": "known", "effectiveAvailability": [
     {"scope": "all_models", "status": "known", "boundedBy": ["seven_day"], "selection": {"status": "known", "spendPriority": 0}}]}},
  {"provider": "claude", "accountKey": "default", "windows": [
     {"id": "seven_day", "kind": "weekly", "percentRemaining": 50, "resetsAt": "2026-12-10T06:00:00.080Z",
      "pace": {"status": "behind", "timeRemainingPercent": 100, "cycleSeconds": 604800}}],
   "quotaSemantics": {"status": "known", "effectiveAvailability": [
     {"scope": "all_models", "status": "known", "boundedBy": ["seven_day"], "selection": {"status": "known", "spendPriority": 0}}]}}]}
JSON
  cat > "$FAKEBIN/quota-axi" <<SH
#!/usr/bin/env bash
cat '$CASE/report.json'
SH
  printf '%s\n%s\n' \
    'claudeAgent reset=2026-12-09T02:00:00Z expires=2099-01-01T00:00:00Z credits=- set=2026-12-07T04:00:00Z words=use account 1 first' \
    'claudeSecond reset=2026-12-03T06:00:00Z expires=2099-01-01T00:00:00Z credits=- set=2026-11-28T04:00:00Z words=an old week' > "$HOME_DIR/config/claude-planned-resets"
  out=$(run_tool weekly 2>/dev/null)
  assert_equals "weekly:
  provider=claude account=claudeagent scope=all_models weeklyScore=1.5 windows=seven_day inflated=planned-reset
  provider=claude account=default scope=all_models weeklyScore=0.5 windows=seven_day" "$out" \
    "the marked lane counts an extra week and says so; a mark set against an older reset counts nothing"
  pass "weekly marks a planned-reset account's inflated score"
}

test_another_t3_environment_is_never_read() {
  local out err
  new_case env
  reading claudeAgent claudeAgent a@example.test "$(ago 60)" "$CLAUDE_W"
  printf 'env-other\n' > "$T3/userdata/environment-id"
  printf '{"environment_id":"env-1"}\n' > "$HOME_DIR/config/t3code-token"
  out=$(run_tool snapshot 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_equals '[]' "$(jq -c '.providers' <<< "$out")" "another server's readings are not used"
  assert_contains "$err" "belongs to env-other T3 environment, not the signed-in server env-1" "the mismatch is named"
  printf 'env-1\n' > "$T3/userdata/environment-id"
  out=$(run_tool snapshot 2>/dev/null)
  assert_equals '["claude"]' "$(jq -c '[.providers[].provider]' <<< "$out")" "the signed-in server's readings are used"
  rm -rf "$T3/caches"
  out=$(run_tool snapshot 2>"$CASE/err"); err=$(cat "$CASE/err")
  assert_contains "$err" "fm-quota: no T3 readings at $T3/caches; every provider reported unknown" "a T3 with no readings is named"
  pass "only the signed-in T3 server's readings are used"
}

test_real_quota_axi_reads_the_snapshot() {
  local real out at now resets
  real=$(command -v quota-axi 2>/dev/null) || { printf 'skip - quota-axi is not installed; the real snapshot contract was not checked\n'; return 0; }
  new_case real
  rm "$FAKEBIN/quota-axi"
  # Real readings carry reset times, which pace and spendPriority need.
  now=$(date +%s)
  at=$(jq -rn --argjson s "$((now - 60))" '$s | todate')
  resets="map(.resetsAt = (if .windowDurationMins == 300 then $now + 7200 else $now + 259200 end | todate))"
  reading antigravity antigravity g@example.test "$at" "$(jq -c --argjson now "$now" "$resets" <<< "$AGY_W")"
  reading claudeAgent claudeAgent a@example.test "$at" "$(jq -c --argjson now "$now" "$resets" <<< "$CLAUDE_W")"
  # A second account whose 5-hour window reset after T3 read it: quota-axi
  # would refuse every Claude row if that reading reached the snapshot.
  printf 'claude=claudeAgent\n' > "$HOME_DIR/config/t3code-instances"
  reading claudeSecond claudeAgent b@example.test "$at" \
    "$(jq -c --argjson now "$now" "$resets"' | .[0].resetsAt = ($now - 30 | todate)' <<< "$CLAUDE_W")"
  out=$(env -i HOME="$CASE/user-home" PATH="$(dirname "$real"):$PATH" FM_HOME="$HOME_DIR" \
    "$TOOL" --t3-home "$T3" --json 2>/dev/null)
  assert_equals 'fresh' "$(jq -r '.providers[] | select(.provider == "claude") | .state.status' <<< "$out")" \
    "a kept reading answers, though another account's reading predates its reset"
  assert_equals 'known' "$(jq -r '.providers[] | select(.provider == "agy") | .quotaSemantics.effectiveAvailability[]
    | select(.scope | test("gemini")) | .status' <<< "$out" | sort -u)" "the agy Gemini scope is known"
  assert_contains "$(jq -c '[.providers[] | select(.provider == "agy") | .quotaSemantics.effectiveAvailability[].scope]' <<< "$out")" \
    "claude_gpt" "the Claude/GPT group stays an agy scope"
  assert_equals 'number' "$(jq -r '[.providers[] | select(.provider == "claude") | .quotaSemantics.effectiveAvailability[]
    | select(.scope == "all_models") | .selection.spendPriority | type] | first' <<< "$out")" "spendPriority is computed from T3's numbers"
  out=$(env -i HOME="$CASE/user-home" PATH="$(dirname "$real"):$PATH" FM_HOME="$HOME_DIR" \
    "$TOOL" --t3-home "$T3" 2>/dev/null)
  assert_contains "$out" ",reused,\"last refreshed " "the TOON names the reading's real age"
  out=$(env -i HOME="$CASE/user-home" PATH="$(dirname "$real"):$PATH" FM_HOME="$HOME_DIR" \
    "$TOOL" weekly --t3-home "$T3" 2>/dev/null)
  printf '%s\n' "$out" | grep -Eq '^  provider=claude scope=all_models weeklyScore=-?[0-9.]+ windows=seven_day$' ||
    fail "the weekly score is computed from the real full report's week alone: $out"
  pass "the installed quota-axi ($("$real" --version 2>/dev/null | head -1)) reads the snapshot offline"
}

test_each_provider_maps_to_quota_axi_windows
test_old_unavailable_and_unmappable_readings_are_unknown
test_a_reading_past_its_reset_is_left_out_alone
test_claude_accounts_are_lanes_with_the_standing_one_default
test_one_account_is_selected_by_instance_or_login
test_quota_axi_answers_from_the_snapshot_alone
test_weekly_prints_the_weeks_score_of_every_scope
test_weekly_marks_a_planned_reset
test_another_t3_environment_is_never_read
test_real_quota_axi_reads_the_snapshot

echo "# all fm-quota tests passed"
