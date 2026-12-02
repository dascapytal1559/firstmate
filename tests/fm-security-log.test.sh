#!/usr/bin/env bash
# tests/fm-security-log.test.sh - bin/fm-security-log-lib.sh, the owner of the
# security log's place and row format, through its sourced functions, and
# bin/fm-security-log.sh, the command workers and firstmate append rows with.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-security-log-lib.sh
. "$ROOT/bin/fm-security-log-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-security-log-tests)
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
  fm_security_log_append first-look $'pkg\033[2K\tname\r\001x' "check" open || fail "a row with control characters is written"
  assert_equals "| $(date +%F) | first-look | pkg [2K name  x | check | open |" "$(tail -1 "$LOG")" "every control character in a cell is a space"
  pass "fm-security-log-lib: rows append under one heading, escaped"
}

# The morning briefing is a Markdown file several checks append to: a line
# goes under its heading with no blank line between lines, a file not ending
# in a newline gets one, another check's section gets a blank line before the
# new heading, and a line whose label is already there is skipped.
test_briefing_lines_append_without_blank_lines() {
  local briefing="$TMP_ROOT/briefing/today.md"
  rm -rf "$TMP_ROOT/briefing"
  fm_security_briefing_line "$briefing" '## Check' '- **Check:** one' || fail "the first line is written"
  fm_security_briefing_line "$briefing" '## Check' '- **Check failed for a:** two' || fail "the second line is written"
  fm_security_briefing_line "$briefing" '## Check' '- **Check:** again' || fail "a repeated label is not an error"
  assert_equals $'## Check\n\n- **Check:** one\n- **Check failed for a:** two' "$(cat "$briefing")" "two lines sit under one heading with no blank line"
  assert_equals 4 "$(wc -l < "$briefing" | tr -d ' ')" "the file is the heading, one blank line and two lines, nothing trailing"
  printf '## Other\n\n- other line' > "$briefing"
  fm_security_briefing_line "$briefing" '## Check' '- **Check:** one' || fail "a line is written after another section"
  assert_equals $'## Other\n\n- other line\n\n## Check\n\n- **Check:** one' "$(cat "$briefing")" "a new section follows a blank line and a missing newline is added"
  pass "fm-security-log-lib: briefing lines append under their heading without blank lines"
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

test_the_command_appends_a_dated_row() {
  rm -rf "$FM_HOME"
  "$ROOT/bin/fm-security-log.sh" --date 2026-11-03 injection "a fetched page (task t)" "the worker stopped" "source dropped"
  expect_code 0 "$?" "a row is written"
  assert_equals "| 2026-11-03 | injection | a fetched page (task t) | the worker stopped | source dropped |" "$(tail -1 "$LOG")" "the given date is used"
  "$ROOT/bin/fm-security-log.sh" --date 3-11-2026 injection a b c 2>/dev/null
  expect_code 2 "$?" "a malformed date"
  "$ROOT/bin/fm-security-log.sh" injection only-two 2>/dev/null
  expect_code 2 "$?" "too few cells"
  "$ROOT/bin/fm-security-log.sh" rumour a b c 2>/dev/null
  expect_code 2 "$?" "an unknown kind"
  assert_equals 1 "$(grep -c '^| 20' "$LOG")" "refused rows add nothing"
  pass "fm-security-log: the command appends a dated row and refuses bad ones"
}

fm_test_run \
  test_rows_append_under_one_heading \
  test_briefing_lines_append_without_blank_lines \
  test_bad_rows_are_refused \
  test_the_command_appends_a_dated_row
