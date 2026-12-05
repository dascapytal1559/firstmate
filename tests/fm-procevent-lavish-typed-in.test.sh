#!/usr/bin/env bash
# Behavior tests for the browser a review-board note was typed in
# (docs/t3code-backend.md "Where work comes from"): `fm-procevent-lavish.sh
# typed-in` finds the browser of a captured round's last typed note, a worker's
# board round keeps it in the round's inbox record, and a home whose Lavish
# stopped recording browsers logs the round for the nightly check.
#
# lavish-axi is a stub, as in fm-procevent-lavish-live-steer.test.sh: each poll
# blocks until its numbered trigger exists and then prints the numbered
# response. No live Lavish server is started.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP_ROOT=$(fm_test_tmproot fm-typed-in-tests)
export FM_PROCEVENT_CLAIM_ROOT="$TMP_ROOT/claims"
export LAVISH_AXI_STATE_DIR="$TMP_ROOT/lavish-state"
mkdir -p "$LAVISH_AXI_STATE_DIR"

IPHONE='Mozilla/5.0 (iPhone; CPU iPhone OS 19_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.1 Mobile/15E148 Safari/604.1'
MAC='Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36'
STATE="$TMP_ROOT/state"
mkdir -p "$STATE"

typed_in() {  # <result-file> -> stdout in OUT, exit in RC
  OUT=$(FM_STATE_OVERRIDE="$STATE" "$ROOT/bin/fm-procevent-lavish.sh" typed-in "$1")
  RC=$?
}

# capture <name> <row...>: a captured feedback round whose prompt rows are
# {uid,prompt,selector,tag,text,user_agent} table rows. Sets RESULT.
capture() {
  local name=$1 row
  shift
  RESULT="$TMP_ROOT/$name.1.result"
  {
    printf 'session:\n  file: /board.html\n  status: feedback\nprompts[%s]{uid,prompt,selector,tag,text,user_agent}:\n' "$#"
    for row in "$@"; do printf '  %s\n' "$row"; done
  } > "$RESULT"
}

ua_json() { printf '{"userAgent":"%s"}' "$1"; }

# --- which note's browser a round carries -----------------------------------
capture mixed \
  "\"\",\"typed on the phone, with a comma\",\"\",message,\"\",\"$IPHONE\"" \
  "\"3\",typed at the Mac,h1#t,h1,Scratch board,\"$MAC\""
typed_in "$RESULT"
expect_code 0 "$RC" "typed-in read a round with two typed notes"
assert_equals "$(ua_json "$MAC")" "$OUT" "the round carries the browser of its last typed note"
capture message-only "\"\",\"go with B\",\"\",message,\"\",\"$IPHONE\""
typed_in "$RESULT"
assert_equals "$(ua_json "$IPHONE")" "$OUT" "a board message is typed words"
capture after-click \
  "\"\",\"go with B\",\"\",message,\"\",\"$IPHONE\"" \
  "\"4\",\"\",div#a,div,Element text,\"$MAC\""
typed_in "$RESULT"
assert_equals "$(ua_json "$IPHONE")" "$OUT" "an annotation with no comment is a click and never takes the device"
pass "typed-in: a round carries the browser of its last typed note, and a later click never moves it"

capture pick-only "\"\",\"Context data: {\\\"schema\\\": \\\"fm-bearings-answer.v1\\\", \\\"question\\\": \\\"q\\\", \\\"selection\\\": \\\"b\\\", \\\"note\\\": \\\"\\\"}\",\"\",choice,\"\",\"$IPHONE\""
typed_in "$RESULT"
expect_code 0 "$RC" "typed-in read a round of picks"
assert_equals "" "$OUT" "a pick with no written note is a click"
capture pick-note "\"\",\"Context data: {\\\"schema\\\": \\\"fm-bearings-answer.v1\\\", \\\"question\\\": \\\"q\\\", \\\"selection\\\": \\\"b\\\", \\\"note\\\": \\\"but later\\\"}\",\"\",choice,\"\",\"$IPHONE\""
typed_in "$RESULT"
assert_equals "$(ua_json "$IPHONE")" "$OUT" "the note written beside a pick is typed words"
capture machine \
  "\"\",\"fix 2 layout issues\",\"\",layout-warnings,\"\",\"$IPHONE\"" \
  "\"\",\"edited the scene\",\"\",whiteboard,\"\",\"$IPHONE\""
typed_in "$RESULT"
assert_equals "" "$OUT" "a layout-fix queue and a whiteboard edit summary are not typed words"
printf 'session:\n  file: /board.html\n  status: ended\n  ended_by: user\n' > "$TMP_ROOT/ended.1.result"
typed_in "$TMP_ROOT/ended.1.result"
expect_code 0 "$RC" "typed-in read an ended session"
assert_equals "" "$OUT" "an ended session with nothing said carries no browser"
pass "typed-in: picks, layout fixes, and whiteboard summaries are clicks; a note beside a pick is typed"

# T3 takes a user agent of at most 512 UTF-16 code units (bin/fm-t3-mcp.mjs's
# typedIn), so a longer one is cut to that many, never through a character
# outside the basic plane (two units each).
WIDE_UA="M$(printf '\360\237\230\200%.0s' $(seq 1 300))"
capture wide "\"\",\"go with B\",\"\",message,\"\",\"$WIDE_UA\""
typed_in "$RESULT"
expect_code 0 "$RC" "typed-in read a round whose browser is past T3's length"
TYPED_IN="$OUT" T3_MCP="$ROOT/bin/fm-t3-mcp.mjs" node --input-type=module -e '
  const { parseTypedIn } = await import(process.env.T3_MCP);
  const want = "M" + "\u{1F600}".repeat(255);
  const got = parseTypedIn(process.env.TYPED_IN);
  if (!got || got.userAgent !== want) { console.error(process.env.TYPED_IN); process.exit(1); }
' || fail "a long user agent was not cut to the 512 UTF-16 code units T3 takes"
pass "typed-in: a user agent past T3's length is cut to the 512 UTF-16 code units T3 takes, whole characters only"

# --- a Lavish that records no browser ---------------------------------------
rm -f "$STATE/board-note-devices.seen" "$STATE/board-note-devices.log"
printf 'session:\n  file: /board.html\n  status: feedback\nprompts[1]{uid,prompt,selector,tag,text}:\n  "","go with B","",message,""\n' \
  > "$TMP_ROOT/stock.1.result"
typed_in "$TMP_ROOT/stock.1.result"
expect_code 0 "$RC" "typed-in read a round from a Lavish that records no browser"
assert_equals "" "$OUT" "a typed note with no browser carries none"
[ ! -e "$STATE/board-note-devices.log" ] || fail "a home that never saw a browser logged a stock Lavish round"
capture seen "\"\",\"go with B\",\"\",message,\"\",\"$IPHONE\""
typed_in "$RESULT"
[ -e "$STATE/board-note-devices.seen" ] || fail "a typed note that carried a browser was not remembered"
typed_in "$TMP_ROOT/stock.1.result"
assert_equals "" "$OUT" "a typed note with no browser still carries none"
assert_grep "	stock.1.result	" "$STATE/board-note-devices.log" "once browsers were seen, a typed round without one is logged"
typed_in "$TMP_ROOT/stock.1.result"
[ "$(grep -c 'stock.1.result' "$STATE/board-note-devices.log")" = 1 ] || fail "a round read twice was logged twice"
printf 'session:\n  file: /board.html\n  status: feedback\nprompts[1]{uid,prompt,selector,tag,text}:\n  "4","",div#a,div,Element text\n' \
  > "$TMP_ROOT/stock-click.1.result"
typed_in "$TMP_ROOT/stock-click.1.result"
assert_no_grep "stock-click" "$STATE/board-note-devices.log" "a round of clicks is never logged"
for n in $(seq 1 450); do printf '2026-01-01T00:00:00Z\told-%s.1.result\tlost\n' "$n"; done > "$STATE/board-note-devices.log"
cp "$TMP_ROOT/stock.1.result" "$TMP_ROOT/stock-late.1.result"
typed_in "$TMP_ROOT/stock-late.1.result"
[ "$(wc -l < "$STATE/board-note-devices.log")" -le 400 ] || fail "the board-note log grew past its bound"
assert_grep "	stock-late.1.result	" "$STATE/board-note-devices.log" "the newest round was trimmed away"
assert_no_grep "	old-1.1.result	" "$STATE/board-note-devices.log" "the oldest rounds were kept past the bound"
printf '2026-01-01T00:00:00Z\tcut.1.result\tlost' > "$STATE/board-note-devices.log"
cp "$TMP_ROOT/stock.1.result" "$TMP_ROOT/after-cut.1.result"
typed_in "$TMP_ROOT/after-cut.1.result"
assert_equals "2026-01-01T00:00:00Z	cut.1.result	lost" "$(sed -n 1p "$STATE/board-note-devices.log")" \
  "a log whose last line was cut short had the next entry glued onto it"
sed -n 2p "$STATE/board-note-devices.log" | grep -q "	after-cut.1.result	" \
  || fail "the entry after a cut-short line is not its own line: $(cat "$STATE/board-note-devices.log")"
for n in $(seq 1 450); do printf '2026-01-01T00:00:00Z\told-%s.1.result\tlost\n' "$n"; done > "$STATE/board-note-devices.log"
printf '2026-01-01T00:00:00Z\tcut-long.1.result\tlost' >> "$STATE/board-note-devices.log"
cp "$TMP_ROOT/stock.1.result" "$TMP_ROOT/after-cut-long.1.result"
typed_in "$TMP_ROOT/after-cut-long.1.result"
[ "$(tail -n 2 "$STATE/board-note-devices.log" | head -n 1)" = "2026-01-01T00:00:00Z	cut-long.1.result	lost" ] \
  || fail "a trimmed log glued the next entry onto a cut-short line: $(tail -n 2 "$STATE/board-note-devices.log")"
tail -n 1 "$STATE/board-note-devices.log" | grep -q "	after-cut-long.1.result	" \
  || fail "the entry after a cut-short line in a trimmed log is not its own line"
for n in $(seq 1 390); do printf '2026-01-01T00:00:00Z\told-%s.1.result\tlost\n' "$n"; done > "$STATE/board-note-devices.log"
for n in $(seq 1 30); do
  cp "$TMP_ROOT/stock.1.result" "$TMP_ROOT/race-$n.1.result"
  FM_STATE_OVERRIDE="$STATE" "$ROOT/bin/fm-procevent-lavish.sh" typed-in "$TMP_ROOT/race-$n.1.result" >/dev/null &
  FM_STATE_OVERRIDE="$STATE" "$ROOT/bin/fm-procevent-lavish.sh" typed-in "$TMP_ROOT/race-$n.1.result" >/dev/null &
done
wait
for n in $(seq 1 30); do
  [ "$(grep -c "	race-$n.1.result	" "$STATE/board-note-devices.log")" = 1 ] \
    || fail "concurrent readers did not log round race-$n exactly once: $(grep -c "	race-$n.1.result	" "$STATE/board-note-devices.log")"
done
[ "$(wc -l < "$STATE/board-note-devices.log")" -le 400 ] || fail "concurrent writers let the board-note log grow past its bound"
printf 'not a lavish result\nprompts: what\n' > "$TMP_ROOT/garbage.1.result"
typed_in "$TMP_ROOT/garbage.1.result"
expect_code 1 "$RC" "an unreadable result is an error"
pass "typed-in: a home that saw browsers logs a typed round without one once, even read at the same time, keeps that log bounded, and a stock Lavish home logs nothing"

# --- a worker's board round keeps the browser in its inbox record -----------
STUB_BIN=$(fm_fakebin "$TMP_ROOT/stub")
cat > "$STUB_BIN/lavish-axi" <<'SH'
#!/usr/bin/env bash
set -u
[ "${1-}" != --version ] || { cat "$LS_ROOT/version"; exit 0; }
case "${1-}" in
  reply) exit 0 ;;
  poll)
    n=$(cat "$LS_ROOT/count" 2>/dev/null || echo 0)
    n=$((n + 1))
    printf '%s\n' "$n" > "$LS_ROOT/count"
    while [ ! -e "$LS_ROOT/trigger$n" ]; do
      [ "$SECONDS" -lt 90 ] || exit 75
      sleep 0.02
    done
    cat "$LS_ROOT/response$n"
    ;;
  *) exit 2 ;;
esac
SH
chmod +x "$STUB_BIN/lavish-axi"

HOME_DIR="$TMP_ROOT/board/home"
LS_ROOT="$TMP_ROOT/board/lavish"
ART="$TMP_ROOT/board/board.html"
export LS_ROOT
mkdir -p "$HOME_DIR/state" "$LS_ROOT"
printf '0.1.100\n' > "$LS_ROOT/version"
printf '<h1>board</h1>\n' > "$ART"
printf 'window=fmtest:fm-worker-t\nworktree=%s/worktree-worker-t\nproject=fmtest\n' "$HOME_DIR" > "$HOME_DIR/state/worker-t.meta"
perl -MJSON::PP -MCwd=realpath -MDigest::SHA=sha256_hex -MEncode=decode -e '
  my ($path, $artifact) = @ARGV;
  my $real = realpath($artifact) // die "missing fixture artifact";
  my $key = substr(sha256_hex($real), 0, 16);
  my $state = { sessions => { $key => {
    key => $key, file => decode("UTF-8", $real), status => "open",
    url => "http://127.0.0.1:14387/session/0123456789abcdef",
  } } };
  open my $out, ">", $path or die $!;
  print $out encode_json($state);
' "$LAVISH_AXI_STATE_DIR/state.json" "$ART"
fm_test_track_procevent_home "$HOME_DIR"
lv() { PATH="$STUB_BIN:$PATH" FM_HOME="$HOME_DIR" "$ROOT/bin/fm-procevent-lavish.sh" "$@"; }
wait_file() {  # <path>
  local _
  for _ in $(seq 1 300); do [ -e "$1" ] && return 0; sleep 0.02; done
  return 1
}

arm_out=$(lv arm "$ART" --for worker-t) || fail "arming a worker-owned board failed: $arm_out"
printf 'session:\n  status: feedback\nprompts[1]{uid,prompt,selector,tag,text,user_agent}:\n  "","make it bolder","",message,"","%s"\n' "$IPHONE" \
  > "$LS_ROOT/response1"
touch "$LS_ROOT/trigger1"
INBOX="$HOME_DIR/state/worker-t.inbox"
wait_file "$INBOX/001.msg" || fail "the round did not reach the worker's steering inbox"
assert_grep "typed-in=$(ua_json "$IPHONE")" "$INBOX/001.msg" "the round's record keeps the browser its note was typed in"
assert_no_grep "from-thread=" "$INBOX/001.msg" "and names no thread"
[ "$(bash -c '. "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_origin "$2"' _ "$ROOT" "$INBOX/001.msg")" = "$(ua_json "$IPHONE")" ] \
  || fail "the record's origin, which every doorbell sends, is the browser"
printf 'session:\n  status: feedback\nprompts[1]{uid,prompt,selector,tag,text,user_agent}:\n  "4","",div#a,div,Element text,"%s"\n' "$IPHONE" \
  > "$LS_ROOT/response2"
touch "$LS_ROOT/trigger2"
wait_file "$INBOX/002.msg" || fail "the second round did not reach the worker's steering inbox"
assert_no_grep "typed-in=" "$INBOX/002.msg" "a round of clicks carries no browser"
lv retire "$ART" >/dev/null 2>&1 || true
pass "a worker's board round keeps the browser its last typed note was typed in, and a round of clicks keeps none"
