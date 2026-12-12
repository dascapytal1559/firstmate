#!/usr/bin/env bash
# tests/fm-signed-in-browser.test.sh - bin/fm-signed-in-browser.sh, the way a
# worker drives the captain's signed-in Chrome, driven through its CLI against
# a stand-in MCP server (tests/fixtures/fm-signed-in-browser-fake-server.mjs),
# so no case touches Chrome: the token check refuses before any connect, one
# connect attempt per session, every opened page closed on stop, idle, error
# and interrupt, a page asking for a password, code or "was this you?" leaves
# the session as it was, and the token never reaches a command line, a log or
# output.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v node >/dev/null 2>&1 || { echo "skip: node absent"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "skip: jq absent"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-signed-in-browser-tests)
trap 'sib_reap; fm_test_cleanup' EXIT
SIB="$ROOT/bin/fm-signed-in-browser.sh"
export FM_HOME="$TMP_ROOT/home"
export FM_SIGNED_IN_BROWSER_SERVER="$ROOT/tests/fixtures/fm-signed-in-browser-fake-server.mjs"
export FAKE_LOG="$TMP_ROOT/fake.log"
export FAKE_STATE="$TMP_ROOT/fake-tabs.json"
export FAKE_LOSE="$TMP_ROOT/fake-lose"
TOKEN="tok_$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"
TOKEN_FILE="$FM_HOME/config/playwright-extension-token"
mkdir -p "$FM_HOME/config"
OUT="$TMP_ROOT/out"
TASK=sib-test
SESSION_DIR="$FM_HOME/data/$TASK/signed-in-browser"

write_token() {  # <content printf format>
  rm -f "$TOKEN_FILE"
  # shellcheck disable=SC2059
  printf "$1" > "$TOKEN_FILE"
  chmod 600 "$TOKEN_FILE"
}

holder_pid() {
  cat "$SESSION_DIR/holder.pid" 2>/dev/null || true
}

# Stops any session a failed case left running, by its recorded pid.
sib_reap() {
  local pid
  pid=$(holder_pid)
  [ -n "$pid" ] && kill -TERM "$pid" 2>/dev/null
  return 0
}

wait_gone() {  # <pid>
  local i=0
  while kill -0 "$1" 2>/dev/null; do
    i=$((i + 1))
    [ "$i" -lt 100 ] || return 1
    sleep 0.1
  done
}

fresh() {
  sib_reap
  rm -rf "$FM_HOME/data" "$FAKE_LOG" "$FAKE_STATE" "$FAKE_LOSE" "$OUT"
  mkdir -p "$OUT"
  unset FAKE_CONNECT FM_SIGNED_IN_BROWSER_IDLE_SECS
  write_token "$TOKEN"
}

sib() {  # <name> <args...>: runs the CLI, keeping output in $OUT/<name> and the exit code in $OUT/<name>.rc
  local name=$1 rc=0
  shift
  "$SIB" "$@" > "$OUT/$name" 2>&1 || rc=$?
  printf '%s\n' "$rc" > "$OUT/$name.rc"
}

rc_of() { cat "$OUT/$1.rc"; }

expect() {  # <name> <exit code> <fixed text> <failure message>: the run exited so and printed the text
  if [ "$(rc_of "$1")" != "$2" ] || ! grep -qF -- "$3" "$OUT/$1"; then
    fail "$4 (exit $(rc_of "$1")): $(cat "$OUT/$1")"
  fi
}

calls() {  # [<tool>]: the number of tool calls the server received
  if [ -f "$FAKE_LOG" ]; then
    jq -r --arg n "${1:-}" 'select(.event == "call" and ($n == "" or .name == $n)) | .name' "$FAKE_LOG" | wc -l | tr -d ' '
  else
    echo 0
  fi
}

open_tabs() { jq 'length' "$FAKE_STATE"; }

page() {  # <path> [title]: a fake page URL carrying its title
  node -e 'const u = new URL("https://example.test" + process.argv[1]); if (process.argv[2]) u.searchParams.set("title", process.argv[2]); console.log(u.href)' "$@"
}

nav() {  # <name> <url>
  sib "$1" call "$TASK" browser_navigate "{\"url\":\"$2\"}"
}

start_with_two_pages() {
  sib start start "$TASK"
  [ "$(rc_of start)" = 0 ] || fail "start failed: $(cat "$OUT/start")"
  nav nav1 "$(page /settings/profile Profile)"
  [ "$(rc_of nav1)" = 0 ] || fail "navigate failed: $(cat "$OUT/nav1")"
  sib new call "$TASK" browser_tabs "{\"action\":\"new\",\"url\":\"$(page /settings/keys Keys)\"}"
  [ "$(rc_of new)" = 0 ] || fail "new tab failed: $(cat "$OUT/new")"
  [ "$(open_tabs)" = 2 ] || fail "expected two open pages, got $(open_tabs)"
}

test_malformed_token_refused_before_connect() {
  local shape
  for shape in "PLAYWRIGHT_MCP_EXTENSION_TOKEN=$TOKEN" "$TOKEN\\n$TOKEN\\n" "$TOKEN extra" "" "\\n"; do
    fresh
    write_token "$shape"
    sib start start "$TASK"
    [ "$(rc_of start)" = 1 ] || fail "token '$shape' was not refused (exit $(rc_of start))"
    grep -q 'token refused, nothing started' "$OUT/start" || fail "refusal did not say why: $(cat "$OUT/start")"
    [ ! -e "$FAKE_LOG" ] || fail "the server started for a malformed token"
    ! grep -qF "$TOKEN" "$OUT/start" || fail "the refusal printed the token"
  done
  fresh
  chmod 644 "$TOKEN_FILE"
  sib start start "$TASK"
  expect start 1 'chmod 600' "a token readable by others was not refused"
  [ ! -e "$FAKE_LOG" ] || fail "the server started for an exposed token file"
  fresh
  rm -f "$TOKEN_FILE"
  sib start start "$TASK"
  expect start 1 'no token file' "a missing token file was not refused"
  fresh
  write_token "$TOKEN\\n"
  sib start start "$TASK"
  [ "$(rc_of start)" = 0 ] || fail "a token with one trailing newline was refused: $(cat "$OUT/start")"
  sib stop stop "$TASK"
  pass "a malformed, exposed or missing token is refused before the server or any connect starts"
}

test_opening_date_holds_the_route_closed() {
  local opens="$FM_HOME/config/signed-in-browser-opens"
  fresh
  date -v+1d +%Y-%m-%d > "$opens" 2>/dev/null || date -d tomorrow +%Y-%m-%d > "$opens"
  sib start start "$TASK"
  expect start 1 "the route opens on $(cat "$opens")" "a future opening date did not hold the route closed"
  [ ! -e "$FAKE_LOG" ] || fail "the server started before the opening date"
  printf 'next week\n' > "$opens"
  sib start start "$TASK"
  expect start 1 'does not hold a YYYY-MM-DD date' "an unreadable opening date did not keep the route closed"
  date +%Y-%m-%d > "$opens"
  sib start start "$TASK"
  [ "$(rc_of start)" = 0 ] || fail "the route stayed closed on its opening day: $(cat "$OUT/start")"
  sib stop stop "$TASK"
  rm -f "$opens"
  pass "a future or unreadable opening date refuses start before any connect; the day itself opens it"
}

test_single_connect_attempt() {
  fresh
  export FAKE_CONNECT=fail
  sib start start "$TASK"
  [ "$(rc_of start)" = 3 ] || fail "a failed connect did not end the session (exit $(rc_of start)): $(cat "$OUT/start")"
  grep -q 'connect failed; the session ended without retrying' "$OUT/start" || fail "the connect failure was not reported: $(cat "$OUT/start")"
  [ "$(calls)" = 1 ] || fail "expected exactly one tool call after a failed connect, got $(calls)"
  sib status status "$TASK"
  [ "$(rc_of status)" = 4 ] || fail "a session survived its failed connect"
  sib after call "$TASK" browser_navigate '{"url":"https://example.test/"}'
  [ "$(rc_of after)" = 4 ] || fail "a call after a failed connect reached a session"
  [ "$(calls)" = 1 ] || fail "a later call made another connect attempt"
  pass "a failed connect ends the session after its one attempt, and nothing retries it"
}

test_stop_closes_every_page() {
  fresh
  start_with_two_pages
  sib refused call "$TASK" browser_close
  expect refused 2 'refused: browser_close only detaches' "browser_close was not refused"
  [ "$(calls browser_close)" = 0 ] || fail "browser_close reached the server"
  sib raw call "$TASK" browser_run_code_unsafe '{"code":"async (page) => 1"}'
  expect raw 2 'refused: raw Playwright code would bypass the page tracking' "browser_run_code_unsafe was not refused"
  [ "$(calls browser_run_code_unsafe)" = 0 ] || fail "browser_run_code_unsafe reached the server"
  local pid
  pid=$(holder_pid)
  sib stop stop "$TASK"
  [ "$(rc_of stop)" = 0 ] || fail "stop failed: $(cat "$OUT/stop")"
  grep -q 'closed 2 pages' "$OUT/stop" || fail "stop did not report closing both pages: $(cat "$OUT/stop")"
  [ "$(open_tabs)" = 0 ] || fail "pages left open after stop: $(cat "$FAKE_STATE")"
  wait_gone "$pid" || fail "the session holder outlived stop"
  [ ! -e "$SESSION_DIR/holder.pid" ] || fail "stop left the pid file"
  pass "stop closes every page the session opened and ends it; browser_close is refused"
}

test_tool_error_keeps_session_then_idle_closes() {
  fresh
  export FM_SIGNED_IN_BROWSER_IDLE_SECS=2
  start_with_two_pages
  sib bad call "$TASK" browser_evaluate '{"function":"() => nope"}'
  [ "$(rc_of bad)" = 2 ] || fail "a tool error was not exit 2: $(cat "$OUT/bad")"
  sib status status "$TASK"
  [ "$(rc_of status)" = 0 ] || fail "a tool error ended the session"
  local pid
  pid=$(holder_pid)
  wait_gone "$pid" || fail "an idle session did not end"
  [ "$(open_tabs)" = 0 ] || fail "an idle session left pages open: $(cat "$FAKE_STATE")"
  grep -q 'idle for 2s' "$SESSION_DIR/holder.log" || fail "the log does not say the session ended idle"
  pass "a tool error keeps the session; an abandoned session closes every page when idle"
}

# The idle limit counts only time with no request running: a call longer than
# the limit gets its answer, and the session ends idle only after it.
test_idle_limit_waits_for_a_running_call() {
  fresh
  export FM_SIGNED_IN_BROWSER_IDLE_SECS=1
  sib start start "$TASK"
  [ "$(rc_of start)" = 0 ] || fail "start failed: $(cat "$OUT/start")"
  local pid
  pid=$(holder_pid)
  sib wait call "$TASK" browser_wait_for '{"time":3}'
  expect wait 0 'browser_wait_for done' "a call longer than the idle limit lost its answer"
  wait_gone "$pid" || fail "the session did not end idle after the call"
  grep -q 'idle for 1s' "$SESSION_DIR/holder.log" || fail "the log does not say the session ended idle"
  pass "the idle limit waits for a running call"
}

# A pid file left by a holder that is gone, whose number now names another
# process, does not hold start closed.
test_stale_pid_file_does_not_block_start() {
  fresh
  local other
  sleep 30 &
  other=$!
  mkdir -p "$SESSION_DIR"
  printf '%s\n' "$other" > "$SESSION_DIR/holder.pid"
  sib start start "$TASK"
  kill "$other" 2>/dev/null || true
  expect start 0 "session $TASK connected" "a pid file naming another process blocked start"
  [ "$(holder_pid)" != "$other" ] || fail "start kept the stale pid file"
  sib stop stop "$TASK"
  pass "a stale pid file naming another process does not block start"
}

test_interrupt_closes_every_page() {
  local sig pid
  for sig in TERM INT HUP; do
    fresh
    start_with_two_pages
    pid=$(holder_pid)
    kill -"$sig" "$pid"
    wait_gone "$pid" || fail "SIG$sig did not end the session"
    [ "$(open_tabs)" = 0 ] || fail "SIG$sig left pages open: $(cat "$FAKE_STATE")"
  done
  pass "SIGTERM, SIGINT and SIGHUP close every page before the session ends"
}

test_lost_connection_never_reconnects() {
  fresh
  start_with_two_pages
  local before
  : > "$FAKE_LOSE"
  nav lost "$(page /settings/emails Emails)"
  expect lost 3 'without reconnecting' "a lost connection did not end the session"
  grep -q 'pages left open (connection lost)' "$OUT/lost" || fail "the lost pages were not named: $(cat "$OUT/lost")"
  before=$(calls)
  sib after call "$TASK" browser_tabs '{"action":"list"}'
  [ "$(rc_of after)" = 4 ] || fail "a call after a lost connection reached a session"
  [ "$(calls)" = "$before" ] || fail "the session called the server again after losing the connection"
  pass "a lost connection ends the session with no further call, naming the pages it could not close"
}

test_sign_in_pages_do_not_end_the_session() {
  local url name
  fresh
  start_with_two_pages
  for url in \
    "$(page /home 'Sign in')" \
    "$(page /signin 'Password')" \
    "$(page /account/check 'Enter verification code')" \
    "$(page /notice 'Was this you?')" \
    "$(page /oauth/authorize 'Authorize the app')" \
    "https://accounts.example.test/oauth2/approve"; do
    name=page-$RANDOM
    nav "$name" "$url"
    [ "$(rc_of "$name")" = 0 ] || fail "the session ended or failed at $url: $(cat "$OUT/$name")"
    ! grep -q '^STOPPED' "$OUT/$name" || fail "a page ended the session at $url: $(cat "$OUT/$name")"
  done
  [ "$(open_tabs)" = 2 ] || fail "the session lost pages on sign-in pages: $(cat "$FAKE_STATE")"
  sib type call "$TASK" browser_type '{"ref":"e1","text":"x"}'
  [ "$(rc_of type)" = 0 ] || fail "typing did not reach the session after a sign-in page: $(cat "$OUT/type")"
  [ "$(calls browser_type)" = 1 ] || fail "the server did not receive the typing"
  sib stop stop "$TASK"
  expect stop 0 'closed 2 pages' "stop did not close the pages after sign-in pages"
  pass "a sign-in, code or was-this-you page leaves the session running; only stop, idle, an interrupt or a lost connection end it"
}

test_token_never_in_argv_or_output() {
  fresh
  start_with_two_pages
  local pid server_pid
  pid=$(holder_pid)
  server_pid=$(pgrep -P "$pid" | head -1)
  [ -n "$server_pid" ] || fail "no server process under the holder"
  ! ps -ww -o command= -p "$pid" | grep -qF "$TOKEN" || fail "the token is on the holder's command line"
  ! ps -ww -o command= -p "$server_pid" | grep -qF "$TOKEN" || fail "the token is on the server's command line"
  ! ps -E -ww -o command= -p "$pid" | grep -qF "$TOKEN" || fail "the token is in the holder's environment"
  jq -e 'select(.event == "argv") | .tokenEnvMatches == true and .tokenInArgv == false' "$FAKE_LOG" >/dev/null ||
    fail "the server did not get the token through its environment alone: $(head -1 "$FAKE_LOG")"
  jq -e 'select(.event == "argv") | .argv | (index("--background") != null) and (index("--extension") != null) and (.[index("--session-name") + 1] == "sib-test") and (.[index("--output-dir") + 1] | endswith("/data/sib-test/signed-in-browser/out"))' "$FAKE_LOG" >/dev/null ||
    fail "the server was not started in background extension mode with the task's session name and output folder: $(head -1 "$FAKE_LOG")"
  sib echo call "$TASK" browser_echo_token
  expect echo 0 'the page saw <token>' "a tool result carrying the token was not scrubbed"
  sib stop stop "$TASK"
  grep -qF 'token=<token>' "$SESSION_DIR/holder.log" || fail "the server's own output was not logged scrubbed"
  if grep -rlF "$TOKEN" "$OUT" "$FM_HOME/data" >/dev/null 2>&1; then
    fail "the token reached a file: $(grep -rlF "$TOKEN" "$OUT" "$FM_HOME/data")"
  fi
  pass "the token reaches only the server's environment, never a command line, log or output"
}

test_no_session() {
  fresh
  sib none call "$TASK" browser_tabs '{"action":"list"}'
  [ "$(rc_of none)" = 4 ] || fail "a call with no session was not exit 4"
  sib badid start '../escape'
  [ "$(rc_of badid)" = 1 ] || fail "a task id with a path was accepted"
  sib start start "$TASK"
  sib again start "$TASK"
  expect again 1 'already running' "a second start for a running session was not refused"
  [ "$(calls)" = 1 ] || fail "a refused second start made a connect attempt"
  sib stop stop "$TASK"
  pass "no session, a bad task id and a second start are refused without a connect"
}

# An idle limit a Node timer cannot hold as whole seconds (10m reads as NaN,
# and anything past 2147483 s overflows to a 1 ms timer) refuses start.
test_bad_idle_limit_refused_before_connect() {
  local value
  for value in 10m 0 -5 1.5 2147484; do
    fresh
    export FM_SIGNED_IN_BROWSER_IDLE_SECS=$value
    sib start start "$TASK"
    expect start 1 'FM_SIGNED_IN_BROWSER_IDLE_SECS must be a whole number of seconds' "idle limit '$value' was not refused"
    [ ! -e "$FAKE_LOG" ] || fail "the server started for idle limit '$value'"
  done
  fresh
  export FM_SIGNED_IN_BROWSER_IDLE_SECS=2147483
  sib start start "$TASK"
  [ "$(rc_of start)" = 0 ] || fail "the largest idle limit was refused: $(cat "$OUT/start")"
  sib stop stop "$TASK"
  pass "an idle limit that is not a whole number of seconds a timer can hold refuses start"
}

# A first start whose npm ci fails, or leaves the pinned server missing, stops
# there with the reason instead of starting a missing program.
test_failed_install_stops_start() {
  local copy fakebin outcome
  copy="$TMP_ROOT/install-copy"
  fakebin="$TMP_ROOT/install-fakebin"
  for outcome in fails installs-nothing; do
    rm -rf "$copy" "$fakebin"
    mkdir -p "$copy/bin/signed-in-browser" "$fakebin"
    cp "$SIB" "$copy/bin/"
    cp "$ROOT/bin/signed-in-browser/package.json" "$copy/bin/signed-in-browser/"
    if [ "$outcome" = fails ]; then
      printf '#!/bin/sh
echo "npm ERR! network" >&2
exit 1
' > "$fakebin/npm"
    else
      printf '#!/bin/sh
exit 0
' > "$fakebin/npm"
    fi
    chmod +x "$fakebin/npm"
    fresh
    PATH="$fakebin:$PATH" FM_SIGNED_IN_BROWSER_SERVER='' "$copy/bin/fm-signed-in-browser.sh" start "$TASK" > "$OUT/install" 2>&1
    printf '%s\n' "$?" > "$OUT/install.rc"
    expect install 1 'nothing started' "an install that $outcome did not stop start"
    [ ! -e "$FAKE_LOG" ] || fail "a server started after an install that $outcome"
    [ ! -e "$copy/bin/signed-in-browser/.install.lock" ] || fail "an install that $outcome left its lock"
  done
  pass "a failed or empty install stops start with the reason"
}

fm_test_run \
  test_bad_idle_limit_refused_before_connect \
  test_failed_install_stops_start \
  test_malformed_token_refused_before_connect \
  test_opening_date_holds_the_route_closed \
  test_single_connect_attempt \
  test_stop_closes_every_page \
  test_tool_error_keeps_session_then_idle_closes \
  test_idle_limit_waits_for_a_running_call \
  test_stale_pid_file_does_not_block_start \
  test_interrupt_closes_every_page \
  test_lost_connection_never_reconnects \
  test_sign_in_pages_do_not_end_the_session \
  test_token_never_in_argv_or_output \
  test_no_session
