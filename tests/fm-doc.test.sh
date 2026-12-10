#!/usr/bin/env bash
# tests/fm-doc.test.sh - bin/fm-doc.sh and bin/fm-doc-server.mjs, the document
# co-working tool and its server, driven through the command and the server's
# HTTP routes (tests/fm-doc-client.mjs plays the page): saving, the worker's
# waiting changes, keep and undo, rebasing and refusing a proposal, outside
# saves, restarts, line endings, closing, idling out, and two pages typing into
# one sentence at once.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v node >/dev/null 2>&1 || { echo "skip: node absent"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "skip: git absent"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-doc-tests)
DOC="$ROOT/bin/fm-doc.sh"
CLIENT="$ROOT/tests/fm-doc-client.mjs"
HOMES=()

stop_servers() {
  local h
  for h in "${HOMES[@]:-}"; do
    [ -n "$h" ] && FM_HOME="$h" "$DOC" stop >/dev/null 2>&1
  done
}
trap 'stop_servers; fm_test_cleanup' EXIT

free_port() {
  node -e 'const s=require("net").createServer();s.listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})'
}

# new_home <name>: a fresh FirstMate home with its own server port.
new_home() {
  H="$TMP_ROOT/$1"
  mkdir -p "$H/state/doc-cowork" "$H/data"
  free_port > "$H/state/doc-cowork/port"
  HOMES+=("$H")
}

fmdoc() {  # <args...> -> OUT, ERR, RC
  local errf="$TMP_ROOT/stderr"
  OUT=$(FM_HOME="$H" FM_DOC_SERVER_HOSTS=127.0.0.1 LAVISH_AXI='' "$DOC" "$@" 2>"$errf")
  RC=$?
  ERR=$(cat "$errf")
}

client() {  # <id> <command> [args...] -> CLIENT_OUT
  local id=$1
  shift
  CLIENT_OUT=$(node "$CLIENT" --home "$H" --doc "$id" "$@")
}

field() {  # <json> <dotted.key>
  node -e 'const d=JSON.parse(process.argv[1]); const v=process.argv[2].split(".").reduce((o,k)=>o==null?o:o[k], d); process.stdout.write(v==null?"":typeof v==="object"?JSON.stringify(v):String(v))' "$1" "$2"
}

line_value() {  # <text> <key> -> value of the first "key: value" line
  printf '%s\n' "$1" | sed -n "s/^$2: //p" | head -n 1
}

# wait_for <seconds> <command...>: retry until the command succeeds.
wait_for() {
  local limit=$1 i=0
  shift
  while ! "$@" >/dev/null 2>&1; do
    i=$((i + 1))
    [ "$i" -ge $((limit * 20)) ] && return 1
    sleep 0.05
  done
}

snapshot_has() {  # <text>: the current document's live text contains <text>
  node "$CLIENT" --home "$H" --doc "$ID" snapshot | grep -q -- "$1"
}

file_has() {  # <file> <text>
  grep -q -- "$2" "$1"
}

file_text_is() {  # <file> <text>, ignoring trailing line breaks on both
  [ "$(cat "$1")" = "$2" ]
}

file_is() {  # <file> <expected text>
  [ "$(cat "$1"; printf x)" = "$2x" ]
}

# open_doc <name> <text>: a new document holding <text>; sets ID and FILE.
open_doc() {
  local name=$1 text=$2
  mkdir -p "$H/data/docs"
  printf '%s' "$text" > "$H/data/docs/$name.md"
  fmdoc open "$H/data/docs/$name.md"
  expect_code 0 "$RC" "open should succeed: $ERR"
  ID=$(line_value "$OUT" doc)
  FILE="$H/data/docs/$name.md"
}

# worker_edit <perl substitution>: read, edit the copy, propose.
worker_edit() {
  fmdoc read "$ID" --to "$TMP_ROOT/copy-$ID.md"
  expect_code 0 "$RC" "read should succeed: $ERR"
  perl -0pi -e "$1" "$TMP_ROOT/copy-$ID.md"
  fmdoc propose "$ID" --from "$TMP_ROOT/copy-$ID.md"
}

test_open_new_document_records_page_and_saves_live() {
  new_home open-new
  fmdoc open --new "Vision draft"
  expect_code 0 "$RC" "open --new should succeed: $ERR"
  ID=$(line_value "$OUT" doc)
  FILE="$H/data/docs/Vision draft.md"
  file_is "$FILE" $'# Vision draft\n' || fail "a new document should start with its title"
  local page="$H/.lavish/docs/$ID/index.html" mode
  assert_present "$page"
  assert_present "$H/.lavish/docs/$ID/editor.js"
  assert_grep '"doc":"'"$ID"'"' "$page" "the page should carry its document id"
  assert_grep '"lastCopy":"# Vision draft\n"' "$page" "the page should carry the last copy for read-only use"
  mode=$(stat -f %Lp "$H/data/doc-cowork/$ID/record.json" 2>/dev/null || stat -c %a "$H/data/doc-cowork/$ID/record.json")
  assert_equals 600 "$mode" "the document record holds its key and must be private"
  client "$ID" edit 15 15 $'\nIt should feel calm.\n'
  assert_equals true "$(field "$CLIENT_OUT" ok)" "a push at the current version should be taken"
  wait_for 3 file_is "$FILE" $'# Vision draft\n\nIt should feel calm.\n' || fail "typing should reach the file within a second"
  client "$ID" stale-edit 0 0 "x"
  assert_equals false "$(field "$CLIENT_OUT" ok)" "a push behind the server's version must be turned away for a rebase"
  FM_DOC_TEST_KEY=wrong client "$ID" snapshot
  assert_equals 403 "$(field "$CLIENT_OUT" status)" "a wrong key must be refused"
  pass "open --new makes the document, a private record and the page, and typing saves live"
}

test_open_refuses_project_files_and_takes_ignored_and_worker_copies() {
  new_home refuse
  local repo="$TMP_ROOT/repo" wt="$TMP_ROOT/repo-wt"
  fm_git_init_commit "$repo"
  printf 'notes/\n' > "$repo/.gitignore"
  mkdir -p "$repo/notes" "$repo/docs"
  printf '# Plan\n' > "$repo/docs/plan.md"
  printf '# Scratch\n' > "$repo/notes/scratch.md"
  git -C "$repo" add .gitignore docs/plan.md
  git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m docs
  fmdoc open "$repo/docs/plan.md"
  expect_code 1 "$RC" "a project's own file must be refused"
  assert_contains "$ERR" "worker's own copy" "the refusal should say where to edit it instead"
  fmdoc open "$repo/notes/scratch.md"
  expect_code 0 "$RC" "a file the repository ignores is not a project file: $ERR"
  git -C "$repo" worktree add -q -b wt "$wt" >/dev/null 2>&1 || fail "could not make a linked worktree"
  fmdoc open "$wt/docs/plan.md"
  expect_code 0 "$RC" "the same file in a worker's own copy must open: $ERR"
  pass "open refuses a project's own files and takes ignored files and worker copies"
}

test_worker_changes_wait_until_kept_or_undone() {
  new_home pending
  open_doc vision $'It should feel calm to open.\nWho it serves.\n'
  worker_edit 's/calm/quiet and sure/'
  expect_code 0 "$RC" "a clean proposal should apply: $ERR"
  assert_equals 1 "$(line_value "$OUT" applied)" "one change should apply"
  wait_for 3 file_is "$FILE" $'It should feel quiet and sure to open.\nWho it serves.\n' || fail "the worker's change goes into the file as written"
  assert_equals 1 "$(line_value "$OUT" waiting)" "propose reports how many changes wait for him"
  client "$ID" snapshot
  assert_equals 1 "$(field "$CLIENT_OUT" pending.length)" "the worker's change should wait for a yes"
  assert_equals calm "$(field "$CLIENT_OUT" pending.0.del)" "the waiting change should carry the words it replaced"
  assert_present "$H/data/doc-cowork/$ID/pending.json"
  # His typing elsewhere lands unmarked and leaves the worker's change waiting.
  client "$ID" edit 38 38 " Soon."
  client "$ID" snapshot
  assert_equals 1 "$(field "$CLIENT_OUT" pending.length)" "his own typing must not show as waiting"
  client "$ID" item undo 0
  assert_equals true "$(field "$CLIENT_OUT" ok)" "undo should be taken"
  wait_for 3 file_is "$FILE" $'It should feel calm to open. Soon.\nWho it serves.\n' || fail "undo should restore the words and keep his typing"
  client "$ID" snapshot
  assert_equals 0 "$(field "$CLIENT_OUT" pending.length)" "nothing waits after undo"
  wait_for 3 test ! -e "$H/data/doc-cowork/$ID/pending.json" || fail "the waiting record goes once nothing waits"
  worker_edit 's/Who it serves/Who it serves: one person/'
  client "$ID" item keep 0
  client "$ID" snapshot
  assert_equals 0 "$(field "$CLIENT_OUT" pending.length)" "keep leaves nothing waiting"
  assert_contains "$(field "$CLIENT_OUT" text)" "one person" "keep keeps the words"
  worker_edit 's/open\./open, always./'
  fmdoc stop
  fmdoc close "$ID"
  expect_code 0 "$RC" "close with no server running should succeed: $ERR"
  assert_equals 1 "$(line_value "$OUT" waiting)" "close names the change still waiting, from the saved record"
  pass "the worker's changes go into the file and wait until he keeps or undoes them"
}

test_his_edit_touching_a_waiting_change_keeps_it() {
  new_home touch
  open_doc touch $'Alpha beta gamma.\n'
  worker_edit 's/beta/BETA BETA/'
  client "$ID" snapshot
  local from
  from=$(field "$CLIENT_OUT" pending.0.fromB)
  client "$ID" edit "$((from + 2))" "$((from + 3))" "t"
  client "$ID" snapshot
  assert_equals 0 "$(field "$CLIENT_OUT" pending.length)" "editing inside the worker's words keeps them as his"
  assert_contains "$(field "$CLIENT_OUT" text)" "BEtA BETA" "his edit lands"
  pass "his edit inside a waiting change keeps that change first"
}

test_keep_all_and_undo_all() {
  new_home all
  open_doc all $'One two three.\nFour five six.\n'
  worker_edit 's/two/TWO/; s/five/FIVE/'
  client "$ID" snapshot
  assert_equals 2 "$(field "$CLIENT_OUT" pending.length)" "two separate changes wait"
  client "$ID" post undo-all
  wait_for 3 file_is "$FILE" $'One two three.\nFour five six.\n' || fail "undo all restores every waiting change"
  worker_edit 's/two/TWO/; s/five/FIVE/'
  client "$ID" post keep-all
  client "$ID" snapshot
  assert_equals 0 "$(field "$CLIENT_OUT" pending.length)" "keep all leaves nothing waiting"
  wait_for 3 file_is "$FILE" $'One TWO three.\nFour FIVE six.\n' || fail "keep all keeps the file as written"
  pass "keep all and undo all act on every waiting change"
}

test_proposal_clashing_with_his_typing_is_refused_in_part() {
  new_home clash
  open_doc clash $'First line here.\nSecond line here.\n'
  fmdoc read "$ID" --to "$TMP_ROOT/clash-copy.md"
  # He changes the second line after the worker read it.
  client "$ID" edit 17 23 "Other"
  perl -0pi -e 's/First line/FIRST LINE/; s/Second line/SECOND LINE/' "$TMP_ROOT/clash-copy.md"
  fmdoc propose "$ID" --from "$TMP_ROOT/clash-copy.md"
  expect_code 2 "$RC" "a partly refused proposal exits 2: $ERR"
  assert_equals 1 "$(line_value "$OUT" applied)" "the untouched part applies"
  assert_equals 1 "$(line_value "$OUT" refused)" "the clashing part is refused"
  assert_contains "$OUT" "REFUSED 1 of 1 at line 2" "the refusal names its line"
  wait_for 3 file_is "$FILE" $'FIRST LINE here.\nOther line here.\n' || fail "his words win the clash and the rest lands"
  file_is "$TMP_ROOT/clash-copy.md" $'FIRST LINE here.\nOther line here.\n' || fail "the copy is rewritten with the current text"
  fmdoc propose "$ID" --from "$TMP_ROOT/clash-copy.md"
  expect_code 0 "$RC" "the rewritten copy is a fresh read: $ERR"
  assert_equals 0 "$(line_value "$OUT" applied)" "proposing the unchanged copy changes nothing"
  pass "a proposal touching words he changed since the read is refused in part and the rest rebased"
}

test_outside_saves_fold_in_unmarked() {
  new_home outside
  open_doc outside $'Top line.\nMiddle line.\nBottom line.\n'
  worker_edit 's/Top/TOP/'
  sleep 0.4
  perl -0pi -e 's/Bottom/Base/' "$FILE"
  wait_for 3 snapshot_has "Base line" ||
    fail "an outside save should reach the live text"
  client "$ID" snapshot
  assert_equals 1 "$(field "$CLIENT_OUT" pending.length)" "an outside save is his, so only the worker's change waits"
  # A rename-style save, as many editors make.
  printf 'TOP line.\nMiddle line, renamed save.\nBase line.\n' > "$FILE.new" && mv "$FILE.new" "$FILE"
  wait_for 3 snapshot_has "renamed save" ||
    fail "a rename-style outside save should reach the live text"
  pass "saves made by other apps fold in as his, by rewrite or by rename"
}

test_outside_save_wins_over_unsaved_typing_and_keeps_history() {
  new_home outside-wins
  export FM_DOC_SERVER_FLUSH_MS=3000
  open_doc race $'Shared words.\n'
  client "$ID" edit 0 6 "Typed"
  printf 'Outside words.\n' > "$FILE"
  wait_for 4 snapshot_has "Outside words" ||
    fail "the outside save should win over unsaved typing in the same words"
  compgen -G "$H/data/doc-cowork/$ID/history/*before-outside-save*" >/dev/null || fail "the overridden typing is kept in history first"
  fmdoc stop
  unset FM_DOC_SERVER_FLUSH_MS
  pass "an outside save over unsaved typing wins, with a history copy kept first"
}

test_waiting_changes_survive_a_restart_and_offline_edits() {
  new_home restart
  open_doc restart $'Keep me.\nChange me.\n'
  worker_edit 's/Change me/Changed by worker/'
  fmdoc stop
  expect_code 0 "$RC" "stop should succeed: $ERR"
  perl -0pi -e 's/Keep me/Kept by hand/' "$FILE"
  fmdoc read "$ID" --to "$TMP_ROOT/restart-copy.md"
  expect_code 0 "$RC" "read restarts the server: $ERR"
  client "$ID" snapshot
  assert_equals 1 "$(field "$CLIENT_OUT" pending.length)" "the worker's change still waits after a restart"
  assert_equals "Change me" "$(field "$CLIENT_OUT" pending.0.del)" "the waiting change still knows what it replaced"
  assert_contains "$(field "$CLIENT_OUT" text)" "Kept by hand" "an edit made while no server ran is folded in"
  pass "waiting changes survive a restart, with edits made meanwhile folded in"
}

test_line_endings_and_byte_order_mark_round_trip() {
  new_home endings
  mkdir -p "$H/data/docs"
  printf '\357\273\277One.\r\nTwo.\r\n' > "$H/data/docs/crlf.md"
  fmdoc open "$H/data/docs/crlf.md"
  expect_code 0 "$RC" "a CRLF file opens: $ERR"
  ID=$(line_value "$OUT" doc)
  client "$ID" snapshot
  assert_equals '"One.\nTwo.\n"' "$(node -e 'process.stdout.write(JSON.stringify(JSON.parse(process.argv[1]).text))' "$CLIENT_OUT")" "the page sees plain line breaks"
  client "$ID" edit 5 5 $'One and a half.\n'
  wait_for 3 file_has "$H/data/docs/crlf.md" half || fail "the edit should save"
  [ "$(od -An -tx1 "$H/data/docs/crlf.md" | tr -d ' \n')" = "efbbbf4f6e652e0d0a4f6e6520616e6420612068616c662e0d0a54776f2e0d0a" ] ||
    fail "the save must keep the byte-order mark and CRLF line breaks: $(od -c "$H/data/docs/crlf.md")"
  printf 'one\r\ntwo\nthree\n' > "$H/data/docs/mixed.md"
  fmdoc open "$H/data/docs/mixed.md"
  expect_code 1 "$RC" "mixed line breaks are refused rather than rewritten"
  assert_contains "$ERR" "mixes line-break styles" "the refusal names the reason"
  pass "line breaks and the byte-order mark survive a save; mixed line breaks are refused"
}

test_events_stream_updates_and_reset() {
  new_home events
  open_doc events $'Hello.\n'
  local evfile="$TMP_ROOT/events.out"
  node "$CLIENT" --home "$H" --doc "$ID" events 2 > "$evfile" &
  local pid=$!
  sleep 0.4
  client "$ID" edit 6 6 " World."
  wait "$pid"
  assert_grep '"type":"update"' "$evfile" "a change should stream as an update"
  assert_grep '"clientID":"test-client"' "$evfile" "an update names the page that typed it"
  client "$ID" events 1 0 not-this-run
  assert_equals reset "$(field "$CLIENT_OUT" type)" "a page from an earlier server run is told to reload"
  pass "changes stream to pages, and a page from an earlier run is reset"
}

test_committed_bundles_match_their_checksums() {
  "$ROOT/bin/fm-doc-build.sh" --verify >/dev/null 2>&1 || fail "the committed bundles must match bin/doc-cowork/SHA256SUMS"
  local copy="$TMP_ROOT/build-copy"
  mkdir -p "$copy/bin/doc-cowork"
  cp "$ROOT/bin/fm-doc-build.sh" "$copy/bin/"
  cp "$ROOT/bin/doc-cowork/core.mjs" "$ROOT/bin/doc-cowork/editor.js" "$ROOT/bin/doc-cowork/SHA256SUMS" "$copy/bin/doc-cowork/"
  printf '\n// edited by hand\n' >> "$copy/bin/doc-cowork/editor.js"
  "$copy/bin/fm-doc-build.sh" --verify >/dev/null 2>&1
  expect_code 1 "$?" "a bundle edited by hand must fail verification"
  pass "the committed bundles match their checksums, and a hand edit is caught"
}

test_where_places_a_note_and_writing_shows_on_the_page() {
  new_home where
  open_doc where $'Pick the late train home.\n'
  client "$ID" snapshot
  local run version
  run=$(field "$CLIENT_OUT" run)
  version=$(field "$CLIENT_OUT" version)
  # A note on "late train" (9-19), then he types a line above it.
  client "$ID" edit 0 0 $'Notes first.\n'
  fmdoc where "$ID" --run "$run" --version "$version" --from 9 --to 19
  expect_code 0 "$RC" "where should place a note made before later typing: $ERR"
  assert_contains "$OUT" $'line: 2\npassage:\n| late train' "where maps the note's passage onto the current text"
  fmdoc where "$ID" --run not-this-run --version "$version" --from 9 --to 19
  expect_code 3 "$RC" "a note from an earlier server run cannot be placed"
  assert_contains "$ERR" "find the passage by its words" "the refusal says what to do instead"
  fmdoc writing "$ID" the second line
  expect_code 0 "$RC" "writing should succeed: $ERR"
  client "$ID" snapshot
  assert_equals "the second line" "$(field "$CLIENT_OUT" writing)" "the page is told where the worker is writing"
  fmdoc writing "$ID" --done
  client "$ID" snapshot
  assert_equals "" "$(field "$CLIENT_OUT" writing)" "--done clears the writing line"
  pass "where places a note's passage in the current text, and writing shows on the page"
}

test_pages_wait_through_a_stop_but_not_a_close() {
  new_home stop-vs-close
  open_doc stopping $'Still here.\n'
  local evfile="$TMP_ROOT/stop-events.out" pid
  node "$CLIENT" --home "$H" --doc "$ID" events 5 > "$evfile" &
  pid=$!
  sleep 0.4
  fmdoc stop
  wait "$pid"
  assert_grep '"type":"state"' "$evfile" "the page was connected before the stop"
  assert_not_contains "$(cat "$evfile")" '"type":"closed"' "a stopping server must not tell its pages the document closed"
  fmdoc read "$ID"
  expect_code 0 "$RC" "read restarts the server: $ERR"
  node "$CLIENT" --home "$H" --doc "$ID" events 5 > "$evfile" &
  pid=$!
  sleep 0.4
  fmdoc close "$ID"
  wait "$pid"
  assert_grep '"type":"closed"' "$evfile" "closing tells open pages"
  pass "a server stop leaves pages waiting; only a close tells them the document closed"
}

test_close_and_gone_file_stop_editing() {
  new_home close
  open_doc close $'Last words.\n'
  fmdoc close "$ID"
  expect_code 0 "$RC" "close should succeed: $ERR"
  assert_grep '"closed":true' "$H/.lavish/docs/$ID/index.html" "the page becomes a read-only last copy"
  client "$ID" snapshot
  assert_equals 410 "$(field "$CLIENT_OUT" status)" "a closed document refuses the page"
  fmdoc read "$ID"
  expect_code 1 "$RC" "a closed document cannot be read for edits"
  open_doc gone $'Soon gone.\n'
  rm -f "$FILE"
  sleep 1.2
  client "$ID" edit 0 0 "x"
  assert_equals 409 "$(field "$CLIENT_OUT" status)" "editing stops when the file is deleted"
  pass "closing and a deleted file both stop editing"
}

test_a_close_settles_waiting_changes() {
  new_home close-settles
  open_doc settles $'Keep me.\nChange me.\n'
  worker_edit 's/Change me/Changed by worker/'
  fmdoc close "$ID"
  expect_code 0 "$RC" "close should succeed: $ERR"
  assert_equals 1 "$(line_value "$OUT" waiting)" "close counts the change still waiting"
  fmdoc open "$FILE"
  expect_code 0 "$RC" "the closed document opens again: $ERR"
  client "$ID" snapshot
  assert_equals 0 "$(field "$CLIENT_OUT" pending.length)" "a reopened document shows no waiting change from the last session"
  assert_contains "$(field "$CLIENT_OUT" text)" "Changed by worker" "the change stays in the file as it is"
  pass "a close settles waiting changes, so the next open starts with none"
}

test_a_lock_left_by_a_crash_is_taken_over() {
  new_home stale-lock
  # A server killed without cleanup left its pid in the lock and server.json;
  # that pid now belongs to an unrelated process that answers no /health.
  sleep 120 >/dev/null 2>&1 &
  local other=$!
  printf '%s' "$other" > "$H/state/doc-cowork/server.lock"
  touch -t 202001010000 "$H/state/doc-cowork/server.lock"
  printf '{"pid":%s,"port":%s}\n' "$other" "$(free_port)" > "$H/state/doc-cowork/server.json"
  open_doc stale $'Still opens.\n'
  kill "$other" 2>/dev/null
  wait "$other" 2>/dev/null
  assert_equals "$(field "$(cat "$H/state/doc-cowork/server.json")" pid)" "$(cat "$H/state/doc-cowork/server.lock")" "the new server holds the lock"
  pass "a lock whose pid now belongs to another process is taken over"
}

test_a_busy_live_holder_keeps_its_lock() {
  new_home busy-lock
  # A server up for a while whose event loop is busy: its port takes the
  # connection but /health does not answer in time.
  local port ready="$TMP_ROOT/busy-ready" holder rc
  port=$(free_port)
  node -e 'const s = require("net").createServer(() => {});
    s.listen(Number(process.argv[1]), "127.0.0.1", () => require("fs").writeFileSync(process.argv[2], ""));
    setTimeout(() => {}, 120000);' "$port" "$ready" >/dev/null 2>&1 &
  holder=$!
  wait_for 5 test -e "$ready" || fail "the busy holder did not start listening"
  printf '%s' "$holder" > "$H/state/doc-cowork/server.lock"
  touch -t 202001010000 "$H/state/doc-cowork/server.lock"
  printf '{"pid":%s,"port":%s}\n' "$holder" "$port" > "$H/state/doc-cowork/server.json"
  perl -e 'alarm 20; exec @ARGV or die "exec: $!\n"' -- \
    env FM_DOC_SERVER_HOSTS=127.0.0.1 node "$ROOT/bin/fm-doc-server.mjs" --home "$H" > "$TMP_ROOT/busy-server.log" 2>&1
  rc=$?
  kill "$holder" 2>/dev/null
  wait "$holder" 2>/dev/null
  expect_code 3 "$rc" "a new server must leave a busy live holder's lock alone: $(cat "$TMP_ROOT/busy-server.log")"
  assert_equals "$holder" "$(cat "$H/state/doc-cowork/server.lock")" "the busy holder still holds the lock"
  assert_equals "$holder" "$(field "$(cat "$H/state/doc-cowork/server.json")" pid)" "server.json still names the busy holder"
  pass "a live holder whose health check times out keeps its lock"
}

test_history_restore() {
  new_home history
  open_doc history $'Version one.\n'
  worker_edit 's/one/two/'
  client "$ID" get history
  local name
  name=$(node -e 'const h=JSON.parse(process.argv[1]).history; process.stdout.write(h.find(x=>x.reason==="opened").name)' "$CLIENT_OUT")
  client "$ID" post restore "{\"name\":\"$name\"}"
  assert_equals true "$(field "$CLIENT_OUT" ok)" "restore should be taken"
  wait_for 3 file_is "$FILE" $'Version one.\n' || fail "restore brings back the copy"
  client "$ID" snapshot
  assert_equals 0 "$(field "$CLIENT_OUT" pending.length)" "a restore is his, so nothing waits after it"
  pass "history keeps copies and restore brings one back as his edit"
}

test_two_pages_typing_in_one_sentence_converge() {
  new_home converge
  open_doc converge $'It should feel quiet and sure to open.\n'
  client "$ID" converge
  local a b s
  a=$(field "$CLIENT_OUT" a)
  b=$(field "$CLIENT_OUT" b)
  s=$(field "$CLIENT_OUT" server)
  assert_equals "$s" "$a" "page A ends on the server's text"
  assert_equals "$s" "$b" "page B ends on the server's text"
  assert_equals 6 "$(printf '%s' "$s" | tr -cd 'A' | wc -c | tr -d ' ')" "every letter page A typed survives"
  assert_equals 6 "$(printf '%s' "$s" | tr -cd 'b' | wc -c | tr -d ' ')" "every letter page B typed survives"
  # $s lost its final line break to command substitution, so compare likewise.
  wait_for 3 file_text_is "$FILE" "$s" || fail "the file ends on the same text"
  pass "two pages typing into one sentence at once converge with nothing lost"
}

test_server_stops_when_idle() {
  new_home idle
  export FM_DOC_SERVER_IDLE_MS=600
  open_doc idle $'Idle.\n'
  unset FM_DOC_SERVER_IDLE_MS
  wait_for 6 test ! -e "$H/state/doc-cowork/server.json" || fail "an idle server should stop by itself"
  pass "the server stops by itself when idle"
}

fm_test_run \
  test_committed_bundles_match_their_checksums \
  test_open_new_document_records_page_and_saves_live \
  test_open_refuses_project_files_and_takes_ignored_and_worker_copies \
  test_worker_changes_wait_until_kept_or_undone \
  test_his_edit_touching_a_waiting_change_keeps_it \
  test_keep_all_and_undo_all \
  test_proposal_clashing_with_his_typing_is_refused_in_part \
  test_outside_saves_fold_in_unmarked \
  test_outside_save_wins_over_unsaved_typing_and_keeps_history \
  test_waiting_changes_survive_a_restart_and_offline_edits \
  test_line_endings_and_byte_order_mark_round_trip \
  test_events_stream_updates_and_reset \
  test_where_places_a_note_and_writing_shows_on_the_page \
  test_pages_wait_through_a_stop_but_not_a_close \
  test_close_and_gone_file_stop_editing \
  test_a_close_settles_waiting_changes \
  test_a_lock_left_by_a_crash_is_taken_over \
  test_a_busy_live_holder_keeps_its_lock \
  test_history_restore \
  test_two_pages_typing_in_one_sentence_converge \
  test_server_stops_when_idle
