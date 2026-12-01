#!/usr/bin/env bash
# tests/fm-security-log-lib.test.sh - bin/fm-security-log-lib.sh, the owner of
# the security log's place and row format, through its sourced functions.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-security-log-lib.sh
. "$ROOT/bin/fm-security-log-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-security-log-lib-tests)
trap fm_test_cleanup EXIT
unset FM_DATA_OVERRIDE
export FM_HOME="$TMP_ROOT/home"
LOG="$FM_HOME/data/security/log.md"

test_rows_append_under_one_heading() {
  rm -rf "$FM_HOME"
  assert_equals "$LOG" "$(fm_security_log_path)" "the log lives under the home's data"
  assert_equals "" "$(fm_security_log_rows_containing anything)" "a missing log has no rows"
  fm_security_log_append review "skill x (project y)" "tool review" "pinned" || fail "the first row is written"
  fm_security_log_append injection $'a page | with a pipe\nand a newline' "worker stopped" open || fail "a second row is written"
  assert_equals 1 "$(grep -c '^# Security log' "$LOG")" "the heading is written once"
  assert_equals "| date | kind | what and where | caught by | done |" "$(grep -m1 '^| date' "$LOG")" "the table heading is there"
  assert_equals "| $(date +%F) | injection | a page \\| with a pipe and a newline | worker stopped | open |" "$(tail -1 "$LOG")" "a pipe is escaped and a newline is a space"
  assert_equals 1 "$(fm_security_log_rows_containing 'skill x' | wc -l | tr -d ' ')" "rows are found by their text"
  pass "fm-security-log-lib: rows append under one heading, escaped"
}

test_bad_rows_are_refused() {
  rm -rf "$FM_HOME"
  fm_security_log_append gossip  what caught 'done' 2>/dev/null
  expect_code 2 "$?" "an unknown kind"
  fm_security_log_append review  what "" 'done' 2>/dev/null
  expect_code 2 "$?" "an empty cell"
  assert_absent "$LOG" "a refused row creates nothing"
  FM_DATA_OVERRIDE="$TMP_ROOT/elsewhere" fm_security_log_append drill "quarterly drill" "tripwire" "logged" || fail "the override is honoured"
  assert_present "$TMP_ROOT/elsewhere/security/log.md" "FM_DATA_OVERRIDE moves the log"
  pass "fm-security-log-lib: unknown kinds and empty cells are refused"
}

fm_test_run \
  test_rows_append_under_one_heading \
  test_bad_rows_are_refused
