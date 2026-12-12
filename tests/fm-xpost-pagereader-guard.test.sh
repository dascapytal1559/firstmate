#!/usr/bin/env bash
# Behavioral coverage for bin/fm-xpost-pagereader-guard.sh: which page-reader calls
# on X post links it refuses, what it lets through, its refusal shape and its
# log.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-xpost-pagereader-guard)
GUARD="$ROOT/bin/fm-xpost-pagereader-guard.sh"
HOME_DIR="$TMP_ROOT/home"
LOG="$HOME_DIR/data/xpost-pagereader-guard.log"

# One hook call. Sets RC, OUT (stdout) and ERR (stderr).
call() {  # <payload>
  local errfile="$TMP_ROOT/err"
  RC=0
  OUT=$(printf '%s' "$1" | FM_HOME="$HOME_DIR" "$GUARD" 2>"$errfile") || RC=$?
  ERR=$(cat "$errfile")
}

fetch() {  # <url>
  jq -cn --arg u "$1" '{session_id:"s",cwd:"/work/here",tool_name:"WebFetch",tool_input:{url:$u,prompt:"What does it say?"}}'
}

helper() {  # <subagent_type> <prompt> [tool name]
  jq -cn --arg k "$1" --arg p "$2" --arg t "${3:-Agent}" '{session_id:"s",cwd:"/work/here",tool_name:$t,tool_input:{subagent_type:$k,description:"read",prompt:$p}}'
}

expect_denied() {  # <id> <label>
  expect_code 0 "$RC" "$2: the hook exits 0"
  assert_equals 'deny' "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)" "$2: must be refused"
  assert_equals 'PreToolUse' "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.hookEventName' 2>/dev/null)" "$2: the decision names its event"
  assert_equals "X post pages refuse automated readers (HTTP 402). Read it with: curl -s https://api.fxtwitter.com/status/$1" \
    "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason' 2>/dev/null)" "$2: the reason names the fxtwitter command with the post id"
  assert_equals '' "$ERR" "$2: nothing on stderr"
}

expect_allowed() {  # <label>
  expect_code 0 "$RC" "$1: the hook exits 0"
  assert_equals '' "$OUT" "$1: must pass with no output"
  assert_equals '' "$ERR" "$1: nothing on stderr"
}

test_webfetch_on_each_x_host_is_refused() {
  local host n=100
  for host in x.com www.x.com mobile.x.com twitter.com www.twitter.com mobile.twitter.com; do
    n=$((n + 1))
    call "$(fetch "https://$host/someone/status/$n?s=20")"
    expect_denied "$n" "WebFetch on $host"
  done
  call "$(fetch "http://WWW.X.COM:443/i/web/status/7#reply")"
  expect_denied 7 "an upper-case host with a port and plain http"
  pass "WebFetch on a post link of each of the six X hosts is refused with the fxtwitter command"
}

test_other_webfetch_calls_pass() {
  local url
  for url in https://x.com/someone https://x.com/someone/likes https://twitter.com/i/article/42 \
    https://notx.com/a/status/1 https://x.com.evil.example/a/status/1 https://api.x.com/a/status/1 \
    https://news.x.company/a/status/1 https://example.com/x.com/a/status/1 \
    https://api.fxtwitter.com/status/1 https://github.com/a/b/status/1 https://example.com/; do
    call "$(fetch "$url")"
    expect_allowed "WebFetch on $url"
  done
  pass "WebFetch on a non-post X page, a lookalike host or any other site passes untouched"
}

test_web_fetch_helper_with_an_x_post_link_is_refused() {
  call "$(helper web-fetch 'Fetch https://x.com/someone/status/2100619607648121199 first, then summarise the thread.')"
  expect_denied 2100619607648121199 "the web-fetch helper given an https post link"
  call "$(helper web-fetch 'Read (twitter.com/a/status/55) and tell me what it says')"
  expect_denied 55 "the web-fetch helper given a post link without its scheme"
  call "$(helper web-fetch $'Two pages:\nhttps://example.com/a\nhttps://mobile.twitter.com/b/status/66')"
  expect_denied 66 "a post link on a later line of the prompt"
  call "$(helper web-fetch 'https://x.com/a/status/77' Task)"
  expect_denied 77 "the older Task tool name"
  pass "the web-fetch helper given a prompt holding an X post link is refused"
}

test_other_helper_calls_pass() {
  call "$(helper web-fetch 'Summarise https://example.com/blog and https://x.com/someone (profile only).')"
  expect_allowed "a web-fetch prompt with no post link"
  call "$(helper web-fetch 'Read https://notx.com/a/status/1')"
  expect_allowed "a web-fetch prompt with a lookalike host"
  call "$(helper Explore 'Look at https://x.com/a/status/1 in the logs')"
  expect_allowed "another helper type given a post link"
  call '{"tool_name":"Bash","tool_input":{"command":"curl -s https://x.com/a/status/1"}}'
  expect_allowed "a tool this guard does not watch"
  pass "a web-fetch prompt without an X post link, and every other helper or tool, passes untouched"
}

test_each_refusal_is_logged() {
  local before after line
  before=$(wc -l < "$LOG" 2>/dev/null || echo 0)
  call "$(fetch 'https://x.com/a/status/9')"
  call "$(helper web-fetch 'Read https://twitter.com/b/status/10 now')"
  call "$(fetch 'https://x.com/a')"
  after=$(( $(wc -l < "$LOG") ))
  assert_equals $((before + 2)) "$after" "each refusal adds one log line and a pass adds none"
  line=$(tail -n 2 "$LOG" | head -n 1)
  assert_equals 'WebFetch|https://x.com/a/status/9|/work/here' "$(printf '%s' "$line" | cut -f 2- | tr '\t' '|')" "the line holds the tool, the link and the session cwd"
  printf '%s' "$line" | cut -f 1 | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' \
    || fail "the line starts with a UTC time: $line"
  assert_equals 'Agent|https://twitter.com/b/status/10|/work/here' "$(tail -n 1 "$LOG" | cut -f 2- | tr '\t' '|')" "a helper refusal logs the link found in its prompt"

  local blocked="$TMP_ROOT/blocked"
  mkdir -p "$blocked"
  : > "$blocked/data"
  RC=0
  OUT=$(fetch 'https://x.com/a/status/11' | FM_HOME="$blocked" "$GUARD" 2>/dev/null) || RC=$?
  ERR=
  expect_denied 11 "a log that cannot be written"
  pass "each refusal appends time, tool, link and cwd to the home's log, and an unwritable log never stops one"
}

test_a_logged_link_is_one_short_line_of_plain_text() {
  local before line long
  before=$(wc -l < "$LOG" 2>/dev/null || echo 0)
  call "$(fetch "$(printf 'https://x.com/a/status/12?q=\033[2J\033]0;owned\007\nforged\tline\r')")"
  expect_denied 12 "a link carrying control bytes"
  assert_equals $((before + 1)) "$(( $(wc -l < "$LOG") ))" "a link with line breaks adds exactly one log line"
  line=$(tail -n 1 "$LOG")
  assert_equals 4 "$(printf '%s' "$line" | awk -F '\t' '{print NF}')" "the line keeps its four fields"
  printf '%s' "$line" | tr '\t' ' ' | LC_ALL=C grep -q '[[:cntrl:]]' &&
    fail "the logged line still holds control bytes: $(printf '%s' "$line" | od -c | head -3)"
  assert_equals 'https://x.com/a/status/12?q= [2J ]0;owned  forged line ' "$(printf '%s' "$line" | cut -f 3)" "each control byte became a space"

  long="https://x.com/a/status/13?q=$(printf 'a%.0s' $(seq 1 5000))"
  call "$(fetch "$long")"
  expect_denied 13 "a very long link"
  line=$(tail -n 1 "$LOG")
  assert_equals 512 "$(printf '%s' "$line" | cut -f 3 | awk '{print length}')" "a long link is cut to 512 characters"
  assert_equals "${long:0:512}" "$(printf '%s' "$line" | cut -f 3)" "the cut keeps the link's start"
  pass "a logged link has its control bytes turned to spaces and is cut to 512 characters"
}

test_bad_input_fails_open() {
  call ''
  expect_allowed "empty stdin"
  call 'not json but x.com/a/status/1'
  expect_allowed "malformed stdin"
  pass "empty or malformed input passes"
}

fm_test_run \
  test_webfetch_on_each_x_host_is_refused \
  test_other_webfetch_calls_pass \
  test_web_fetch_helper_with_an_x_post_link_is_refused \
  test_other_helper_calls_pass \
  test_each_refusal_is_logged \
  test_a_logged_link_is_one_short_line_of_plain_text \
  test_bad_input_fails_open
