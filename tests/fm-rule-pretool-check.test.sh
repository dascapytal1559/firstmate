#!/usr/bin/env bash
# Behavioral coverage for bin/fm-rule-pretool-check.sh: the skill gate that
# refuses a step once until the skill holding its rules is loaded, the three
# command habits it refuses every time, its reset and self-test, and its scope
# to a primary home.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-rule-pretool-check)
CHECK="$ROOT/bin/fm-rule-pretool-check.sh"
export NODE_NO_WARNINGS=1

# One hook call against an explicit state directory. Sets RC and OUT (stderr)
# and STDOUT.
call() {  # <state> <payload> [extra args...]
  local state=$1 payload=$2 errfile="$TMP_ROOT/err.$$"
  shift 2
  RC=0
  STDOUT=$(printf '%s' "$payload" | env -u FM_TASK_ID "$CHECK" --state-dir "$state" "$@" 2>"$errfile") || RC=$?
  OUT=$(cat "$errfile")
  rm -f "$errfile"
}

bash_payload() {  # <session> <command>
  jq -cn --arg s "$1" --arg c "$2" '{session_id:$s,tool_name:"Bash",tool_input:{command:$c}}'
}

test_gated_step_is_refused_once_until_its_skill_loads() {
  local state="$TMP_ROOT/gate"
  mkdir -p "$state"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh fix-typo')" --claude
  expect_code 2 "$RC" "a spawn with task-dispatch unloaded must be refused"
  assert_contains "$OUT" 'Load the task-dispatch skill first' "the refusal must name the skill"
  assert_equals '' "$STDOUT" "Claude mode keeps stdout empty on a refusal"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh fix-typo')" --claude
  expect_code 0 "$RC" "a deliberate retry must pass: the gate refuses once per skill per session"

  call "$state" "$(bash_payload s2 'FM_HOME=/h bin/fm-merge-local.sh fix-typo --expected-head abc1234')"
  expect_code 2 "$RC" "a landing with ship-landing unloaded must be refused"
  assert_contains "$OUT" 'ship-landing' "the landing refusal must name ship-landing"
  assert_contains "$STDOUT" '"decision":"deny"' "without --claude a Grok-shaped object is printed on stdout"
  call "$state" '{"session_id":"s2","tool_name":"Skill","tool_input":{"skill":"ship-landing"}}'
  expect_code 0 "$RC" "loading a skill is never refused"
  call "$state" "$(bash_payload s2 'bin/fm-teardown.sh fix-typo')"
  expect_code 0 "$RC" "a cleanup after ship-landing loaded must pass"

  call "$state" '{"session_id":"s3","tool_name":"Read","tool_input":{"file_path":"/home/fm/.agents/skills/task-dispatch/SKILL.md"}}'
  call "$state" "$(bash_payload s3 'bin/fm-brief.sh fix-typo')"
  expect_code 0 "$RC" "a skill opened with the Read tool counts as loaded"

  call "$state" "$(bash_payload s4 'sed -n 1,200p .agents/skills/task-dispatch/SKILL.md')"
  call "$state" "$(bash_payload s4 'bin/fm-promote.sh scout-1')"
  expect_code 0 "$RC" "a skill printed by a shell reader counts as loaded"

  call "$state" "$(bash_payload s5 'grep -n spawn .agents/skills/task-dispatch/SKILL.md')"
  call "$state" "$(bash_payload s5 'bin/fm-spawn.sh fix-typo')"
  expect_code 2 "$RC" "grepping a skill for one line does not count as loading it"
  pass "a gated step is refused once until its skill is loaded by the Skill tool, the Read tool or a shell reader"
}

test_gate_matches_what_runs_not_what_is_named() {
  local state="$TMP_ROOT/shape" cmd
  mkdir -p "$state"
  for cmd in 'echo bin/fm-spawn.sh' 'grep -n fm-teardown.sh bin/*.sh' "git log --grep 'fm-pr-merge.sh'" \
    'bin/fm-spawn.sh --help' 'bin/fm-merge-local.sh -h'; do
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 0 "$RC" "a command that only names a gated script or asks for help must pass: $cmd"
  done
  # shellcheck disable=SC2016 # single quotes intentional: these are commands under test, never expanded here
  for cmd in 'bash bin/fm-teardown.sh x' 'env FM_HOME=/h timeout 9 /abs/bin/fm-pr-check.sh x https://example.invalid/pr/1' \
    'out=$(bin/fm-pr-merge.sh x)' 'if true; then ( bin/fm-review-check.sh x u ); fi' "bash -c 'bin/fm-teardown.sh y'"; do
    rm -rf "$state/.skill-gate"
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 2 "$RC" "a gated script run through a wrapper, subshell or substitution must be gated: $cmd"
  done
  rm -rf "$state/.skill-gate"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh mate --secondmate')"
  expect_code 2 "$RC" "a second-mate launch must be gated"
  assert_contains "$OUT" 'secondmate-provisioning' "a second-mate launch needs secondmate-provisioning"
  pass "the gate follows the command actually run, through wrappers and substitutions, and never a mention"
}

test_reset_clears_every_mark() {
  local state="$TMP_ROOT/reset"
  mkdir -p "$state"
  call "$state" '{"session_id":"s1","tool_name":"Skill","tool_input":{"skill":"firstmate:task-dispatch"}}'
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh x')"
  expect_code 0 "$RC" "a plugin-prefixed skill name must mark the bare skill"
  env -u FM_TASK_ID "$CHECK" --reset --state-dir "$state" || fail "--reset failed"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh x')"
  expect_code 2 "$RC" "after a reset (a compacted session) the gate must refuse again"
  pass "a reset clears the marks, so a compacted session is asked to load the skill again"
}

test_command_habits_are_refused_every_time() {
  local state="$TMP_ROOT/habits" cmd
  mkdir -p "$state"
  for cmd in 'bin/fm-wake-drain.sh | grep -v x' 'bin/fm-wake-drain.sh 2>&1 | head -50' 'bin/fm-wake-drain.sh | tail -1'; do
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 2 "$RC" "a filtered drain must be refused: $cmd"
    assert_contains "$OUT" 'drain-filter' "the drain refusal must carry its code"
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 2 "$RC" "a habit check refuses every time, not once: $cmd"
  done
  call "$state" "$(bash_payload s1 'bin/fm-wake-drain.sh --ack-through 9 --recovery-generation g | tail -1')"
  expect_code 0 "$RC" "the acknowledgement may be filtered"

  call "$state" '{"session_id":"s1","tool_name":"Skill","tool_input":{"skill":"ship-landing"}}'
  call "$state" "$(bash_payload s1 'bin/fm-merge-local.sh t | tail -1 && git branch -d fm/t')"
  expect_code 2 "$RC" "a guarded step piped before && must be refused"
  assert_contains "$OUT" 'guarded-pipe' "the pipe refusal must carry its code"
  for cmd in 'set -o pipefail; bin/fm-merge-local.sh t | tail -1 && git branch -d fm/t' \
    'bin/fm-merge-local.sh t && git branch -d fm/t' 'bin/fm-teardown.sh t | tail -3'; do
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 0 "$RC" "a guarded step run alone, under pipefail or with no chain after its pipe must pass: $cmd"
  done
  pass "a filtered drain and a guarded step piped into a chain are refused every time"
}

test_page_reader_on_x_names_the_fxtwitter_command() {
  local state="$TMP_ROOT/x"
  mkdir -p "$state"
  call "$state" '{"tool_name":"WebFetch","tool_input":{"url":"https://x.com/someone/status/1234567?s=20"}}'
  expect_code 2 "$RC" "the page reader on an x.com post must be refused"
  assert_contains "$OUT" 'curl -s https://api.fxtwitter.com/status/1234567' "the refusal must name the command with the post id"
  call "$state" '{"tool_name":"Agent","tool_input":{"subagent_type":"web-fetch","prompt":"Summarise https://twitter.com/a/article/42"}}'
  expect_code 2 "$RC" "the web-fetch helper on a twitter.com article must be refused"
  assert_contains "$OUT" 'fxtwitter.com/status/42' "the refusal must carry the article id"
  call "$state" '{"tool_name":"WebFetch","tool_input":{"url":"https://example.com/inbox.com"}}'
  expect_code 0 "$RC" "an address that only ends in x.com letters must pass"
  call "$state" '{"tool_name":"Agent","tool_input":{"subagent_type":"Explore","prompt":"look at https://x.com/a/status/1"}}'
  expect_code 0 "$RC" "other helper types are not this check's concern"
  pass "the page reader is refused on x.com and twitter.com with the fxtwitter command"
}

test_self_test_passes_and_reports_a_broken_check() {
  local out rc=0 tools tool
  out=$(env -u FM_TASK_ID "$CHECK" --self-test 2>&1) || rc=$?
  expect_code 0 "$rc" "the self-test must pass on a working check: $out"
  assert_equals '' "$out" "a passing self-test prints nothing"

  tools="$TMP_ROOT/no-node-bin"
  mkdir -p "$tools"
  for tool in bash sed tr mktemp rm mkdir jq grep head cat dirname env; do
    ln -sf "$(command -v "$tool")" "$tools/$tool"
  done
  rc=0
  out=$(env -u FM_TASK_ID PATH="$tools" "$CHECK" --self-test 2>&1) || rc=$?
  expect_code 1 "$rc" "a check that cannot run its policy must fail its self-test"
  assert_contains "$out" 'RULE_CHECK: self-test failed' "the failure must print one RULE_CHECK line"
  assert_contains "$out" 'load task-dispatch before a brief' "the failure must say which skills to load by hand"
  pass "the self-test is silent on a working check and loud when the check would let everything through"
}

test_acts_only_in_a_primary_home() {
  local home="$TMP_ROOT/primary" rc payload wt
  fm_git_init_commit "$home"
  mkdir -p "$home/bin" "$home/state"
  printf '# fixture\n' > "$home/AGENTS.md"
  payload=$(bash_payload s1 'bin/fm-spawn.sh x')
  rc=0
  printf '%s' "$payload" | env -u FM_TASK_ID FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "the check must act in a primary home"
  rm -rf "$home/state/.skill-gate"
  rc=0
  printf '%s' "$payload" | FM_TASK_ID=worker FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 0 "$rc" "a task worker's call must pass untouched"
  wt="$TMP_ROOT/linked"
  git -C "$home" worktree add -q "$wt" -b linked >/dev/null 2>&1 || fail "could not add a linked worktree"
  mkdir -p "$wt/bin" "$wt/state"
  rc=0
  printf '%s' "$payload" | env -u FM_TASK_ID FM_ROOT_OVERRIDE="$wt" FM_HOME="$wt" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 0 "$rc" "a linked task worktree must be inert"
  pass "the check acts in a primary home and is inert for a task worker and in a linked worktree"
}

fm_test_run \
  test_gated_step_is_refused_once_until_its_skill_loads \
  test_gate_matches_what_runs_not_what_is_named \
  test_reset_clears_every_mark \
  test_command_habits_are_refused_every_time \
  test_page_reader_on_x_names_the_fxtwitter_command \
  test_self_test_passes_and_reports_a_broken_check \
  test_acts_only_in_a_primary_home
