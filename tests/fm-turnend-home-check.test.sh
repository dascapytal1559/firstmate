#!/usr/bin/env bash
# Behavior tests for the opt-in Claude Stop hook that runs a home's own
# turn-end check (bin/fm-turnend-home-check.sh, fork).
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

HOOK="$ROOT/bin/fm-turnend-home-check.sh"
TMP_ROOT=$(fm_test_tmproot fm-turnend-home-check)
PRIMARY="$TMP_ROOT/primary"
OUT="$TMP_ROOT/out"
ERR="$TMP_ROOT/err"

mkdir -p "$PRIMARY/bin" "$PRIMARY/state"
printf '# fixture\n' > "$PRIMARY/AGENTS.md"
git -C "$PRIMARY" init -q
git -C "$PRIMARY" config user.name fixture
git -C "$PRIMARY" config user.email fixture@example.test
git -C "$PRIMARY" config commit.gpgsign false

# invoke_hook <root> <state> <config> [env assignments...]; the payload is on stdin.
invoke_hook() {
  local root=$1 state=$2 config=$3
  shift 3
  : > "$OUT"
  : > "$ERR"
  env -u GROK_AGENT -u GROK_HOOK_EVENT -u FM_SUPERVISION_ACTOR \
    FM_ROOT_OVERRIDE="$root" FM_HOME="$root" \
    FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$config" \
    "$@" \
    "$HOOK" >"$OUT" 2>"$ERR"
}

prepare_case() {  # <name> [check body]
  CASE_STATE="$TMP_ROOT/cases/$1/state"
  CASE_CONFIG="$TMP_ROOT/cases/$1/config"
  mkdir -p "$CASE_STATE" "$CASE_CONFIG"
  if [ -n "${2:-}" ]; then
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$CASE_CONFIG/turnend-check"
    chmod +x "$CASE_CONFIG/turnend-check"
  fi
}

payload() { printf '{"session_id":"%s","stop_hook_active":true}\n' "${1:-s1}"; }

stop() {  # [session]
  payload "${1:-s1}" | invoke_hook "$PRIMARY" "$CASE_STATE" "$CASE_CONFIG"
}

assert_silent() {
  [ ! -s "$OUT" ] || fail "$1 wrote stdout: $(cat "$OUT")"
  [ ! -s "$ERR" ] || fail "$1 wrote stderr: $(cat "$ERR")"
}

assert_block() {  # <label> <needle>
  jq -e --arg needle "$2" '.decision == "block" and (.reason | startswith("fm-turnend-home-check: ")) and (.reason | contains($needle))' \
    "$OUT" >/dev/null 2>&1 || fail "$1 did not block with '$2': $(cat "$OUT") $(cat "$ERR")"
}

test_absent_or_allowing_check_is_silent() {
  prepare_case absent
  stop || fail "an absent check must exit 0"
  assert_silent "absent check"
  prepare_case allow 'exit 0'
  stop || fail "an allowing check must exit 0"
  assert_silent "allowing check"
  prepare_case not-executable
  printf 'echo no; exit 3\n' > "$CASE_CONFIG/turnend-check"
  stop || fail "a non-executable check must exit 0"
  assert_silent "non-executable check"
  pass "no check, an allowing check, or a check that is not executable leaves the stop unchanged"
}

test_refusing_check_blocks_within_its_budget() {
  prepare_case refuse 'printf "the journal note waits\n"; exit 3'
  stop; assert_block "first refusal" "the journal note waits"
  stop; assert_block "second refusal" "the journal note waits"
  stop; assert_block "third refusal" "the journal note waits"
  stop; assert_silent "a refusal past the budget"
  stop other; assert_block "another session's refusal" "the journal note waits"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$CASE_CONFIG/turnend-check"
  stop; assert_silent "an allowing stop"
  printf '#!/usr/bin/env bash\necho again; exit 3\n' > "$CASE_CONFIG/turnend-check"
  stop; assert_block "a refusal after the check allowed" "again"
  pass "a refusing check blocks at most three stops in a row per session, and an allowed stop restarts the count"
}

test_check_reads_this_home() {
  # shellcheck disable=SC2016 # the check script expands these itself
  prepare_case env 'printf "%s|%s" "$FM_STATE_OVERRIDE" "$FM_CONFIG_OVERRIDE"; exit 3'
  stop; assert_block "the check's environment" "$CASE_STATE|$CASE_CONFIG"
  pass "the check runs with this home's state and config"
}

test_broken_check_never_blocks() {
  prepare_case silent-refusal 'exit 3'
  stop; assert_silent "a refusal with no reason"
  prepare_case crash 'echo boom; exit 5'
  stop; assert_silent "a crashing check"
  prepare_case slow 'sleep 5; echo late; exit 3'
  payload | invoke_hook "$PRIMARY" "$CASE_STATE" "$CASE_CONFIG" FM_TURNEND_HOME_CHECK_TIMEOUT=1
  assert_silent "a check past its bound"
  pass "a refusal without a reason, a crash, or a check past its bound lets the turn end"
}

test_out_of_scope_sessions_are_silent() {
  local second="$TMP_ROOT/second"
  prepare_case scope 'echo no; exit 3'
  payload | invoke_hook "$PRIMARY" "$CASE_STATE" "$CASE_CONFIG" FM_SUPERVISION_ACTOR=branch
  assert_silent "the supervision branch"
  printf '{"session_id":"s1","cursor_version":"1"}\n' | invoke_hook "$PRIMARY" "$CASE_STATE" "$CASE_CONFIG"
  assert_silent "a Cursor payload"
  printf 'not json' | invoke_hook "$PRIMARY" "$CASE_STATE" "$CASE_CONFIG"
  assert_silent "an unreadable payload"
  git -C "$PRIMARY" add AGENTS.md
  git -C "$PRIMARY" commit -qm fixture
  git -C "$PRIMARY" worktree add -q -b fixture-second "$second"
  mkdir -p "$second/bin" "$second/state"
  printf 'sm-fixture\n' > "$second/.fm-secondmate-home"
  payload | invoke_hook "$second" "$second/state" "$CASE_CONFIG"
  assert_silent "a secondmate home"
  rm -f "$second/.fm-secondmate-home"
  payload | invoke_hook "$second" "$second/state" "$CASE_CONFIG"
  assert_silent "a crew worktree"
  pass "the branch, a Cursor payload, a bad payload, a secondmate home, and a crew worktree stay silent"
}

test_tracked_stop_hook_is_registered_once() {
  local matches
  matches=$(jq -e '
    [.hooks.Stop[0].hooks[]
      | select(.command | contains("/bin/fm-turnend-home-check.sh"))
      | select(.asyncRewake | not)
      | select(.command | contains("${GROK_AGENT:-}${GROK_HOOK_EVENT:-}"))]
    | length' "$ROOT/.claude/settings.json") || fail "tracked Stop hooks could not be read"
  [ "$matches" -eq 1 ] || fail "expected one synchronous grok-inert Stop hook for fm-turnend-home-check.sh, saw $matches"
  pass "tracked Claude Stop settings run fm-turnend-home-check.sh once, synchronously, and inert under grok"
}

fm_test_run \
  test_absent_or_allowing_check_is_silent \
  test_refusing_check_blocks_within_its_budget \
  test_check_reads_this_home \
  test_broken_check_never_blocks \
  test_out_of_scope_sessions_are_silent \
  test_tracked_stop_hook_is_registered_once
