#!/usr/bin/env bash
# Behavior tests for chrome-extension/boards/background.js, run under Node
# against a fake Chrome and a fake feed socket (tests/fixtures/boards-extension/):
# it makes or adopts the "Boards" group, opens open boards as background tabs,
# closes only retired board pages inside that group, points a board's tab at
# the board's new address, and repeats nothing.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BG="$ROOT/chrome-extension/boards/background.js"
HARNESS="$ROOT/tests/fixtures/boards-extension/harness.mjs"
TMP_ROOT=$(fm_test_tmproot fm-boards-extension)
trap fm_test_cleanup EXIT

command -v node >/dev/null 2>&1 || { echo "skip: node not found"; exit 0; }

O=http://boards.test:4387
A=aaaaaaaaaaaaaaaa
B=bbbbbbbbbbbbbbbb
C=cccccccccccccccc

run_scenario() {  # <name> <json>
  printf '%s\n' "$2" > "$TMP_ROOT/$1.json"
  node "$HARNESS" "$BG" "$TMP_ROOT/$1.json" || fail "$1: harness failed"
}

test_makes_group_in_background() {
  local out
  out=$(run_scenario make "{\"tabs\":[{\"url\":\"https://mine.test/\",\"active\":true}],
    \"steps\":[{\"boards\":[\"$A\",\"$B\"],\"origin\":\"$O\"}]}")
  [ "$out" = "{\"tabs\":[\"*-:https://mine.test/\",\"Boards:$O/session/$A\",\"Boards:$O/session/$B\"],\"focused\":false,\"calls\":[\"create active=false\",\"create active=false\"]}" ] \
    || fail "unexpected result: $out"
  pass "with no Boards group it makes one and opens each board in the background"
}

test_adopts_his_group_and_closes_only_retired_boards() {
  local out expected
  out=$(run_scenario adopt "{\"tabs\":[
      {\"url\":\"https://mine.test/\",\"active\":true},
      {\"url\":\"https://his-own.test/\",\"group\":\"Boards\"},
      {\"url\":\"$O/session/$B\",\"group\":\"Boards\"},
      {\"url\":\"https://elsewhere.test/session/$B\",\"group\":\"Boards\"},
      {\"url\":\"$O/session/$B?view=1\",\"group\":\"Boards\"},
      {\"url\":\"$O/session/$B\",\"group\":\"Other\"},
      {\"url\":\"$O/session/$B\"}],
    \"steps\":[{\"boards\":[\"$A\"],\"origin\":\"$O\"},{\"boards\":[\"$A\"],\"origin\":\"$O\"}]}")
  expected="{\"tabs\":[\"*-:https://mine.test/\",\"Boards:https://his-own.test/\",\"Boards:$O/session/$B?view=1\",\"Boards:$O/session/$A\",\"Other:$O/session/$B\",\"-:$O/session/$B\"],\"focused\":false,\"calls\":[\"create active=false\"]}"
  [ "$(sed -n 1p <<<"$out")" = "$expected" ] || fail "first push: $(sed -n 1p <<<"$out")
expected: $expected"
  [ "$(sed -n 2p <<<"$out")" = "${expected%\"calls\"*}\"calls\":[]}" ] || fail "a repeated push changed something: $(sed -n 2p <<<"$out")"
  pass "it adopts his Boards group, closes only retired board pages in it (on any board server), and repeats nothing"
}

test_waits_for_a_board_then_adopts_a_group_he_titles() {
  local out
  out=$(run_scenario titled "{\"tabs\":[{\"url\":\"https://mine.test/\",\"active\":true},{\"url\":\"https://his-own.test/\"}],
    \"steps\":[{\"boards\":[],\"origin\":\"$O\"},{\"userGroup\":\"Boards\",\"url\":\"https://his-own.test/\"},{\"boards\":[\"$C\"],\"origin\":\"$O\"}]}")
  [ "$(sed -n 1p <<<"$out")" = '{"tabs":["*-:https://mine.test/","-:https://his-own.test/"],"focused":false,"calls":[]}' ] \
    || fail "an empty list made a group: $(sed -n 1p <<<"$out")"
  [ "$(sed -n 3p <<<"$out")" = "{\"tabs\":[\"*-:https://mine.test/\",\"Boards:https://his-own.test/\",\"Boards:$O/session/$C\"],\"focused\":false,\"calls\":[\"create active=false\"]}" ] \
    || fail "his titled group was not used: $out"
  pass "no board means no group, and a group he titles Boards is the one it fills"
}

test_points_a_board_tab_at_its_new_address_in_place() {
  local out expected
  out=$(run_scenario moved "{\"tabs\":[
      {\"url\":\"https://mine.test/\"},
      {\"url\":\"http://old.test:4387/session/$A\",\"group\":\"Boards\",\"active\":true}],
    \"steps\":[{\"boards\":[\"$A\"],\"origin\":\"$O\"},{\"boards\":[\"$A\"],\"origin\":\"$O\"}]}")
  expected="{\"tabs\":[\"-:https://mine.test/\",\"*Boards:$O/session/$A\"],\"focused\":false,\"calls\":[\"update active=undefined\"]}"
  [ "$(sed -n 1p <<<"$out")" = "$expected" ] || fail "moved board: $(sed -n 1p <<<"$out")
expected: $expected"
  [ "$(sed -n 2p <<<"$out")" = "${expected%\"calls\"*}\"calls\":[]}" ] || fail "a repeated push changed something: $(sed -n 2p <<<"$out")"
  pass "a board whose address changed keeps its one tab, which is pointed at the new address without a new tab or a focus change"
}

fm_test_run \
  test_makes_group_in_background \
  test_points_a_board_tab_at_its_new_address_in_place \
  test_adopts_his_group_and_closes_only_retired_boards \
  test_waits_for_a_board_then_adopts_a_group_he_titles
