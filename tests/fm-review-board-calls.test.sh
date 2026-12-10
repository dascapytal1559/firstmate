#!/usr/bin/env bash
# Behavior tests for the review board's pick-and-queue calls
# (.agents/skills/review-board-design/assets/board-calls.js): on a board
# written the way the review-board-design guide says, a picked option queues
# exactly one `choice` answer per call to Lavish, naming the call and the
# option's words, and that answer reaches the worker's reading of the round.
#
# The page runs in a real headless Chrome with the script copied beside it, as
# the guide tells a worker to do, and a stand-in window.lavish that records each
# queuePrompt call and holds the queued answers as Lavish does, an answer
# queued under a queueKey already held replacing that one. Taps are label and
# button clicks, so radio activation, the change event and form submission are
# the browser's own. The worker half feeds the answers still held, in the
# result shape lavish-axi 0.1.100 captured on a live board, through
# bin/fm-procevent-lavish.sh.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/.agents/skills/review-board-design/assets/board-calls.js"
ADAPTER="$ROOT/bin/fm-procevent-lavish.sh"
TMP_ROOT=$(fm_test_tmproot fm-review-board-calls)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "skip: node not found"; exit 0; }
if ! CHROME=$(fm_test_find_chrome); then
  echo "skip: no Chrome or Chromium found for the board calls check (set FM_TEST_CHROME)"
  exit 0
fi

# A board with two open calls, the second carrying a pick the page already
# showed checked when the script ran (as a reload restores one), and a form
# that is not a call. <lavish> is `yes` for a stand-in Lavish or `no` for none.
# Each step runs after load; the probe prints what each step queued and
# showed, and the answers Lavish holds at the end.
make_board() {  # <dir> <lavish> <steps-js>
  local dir=$1 stand_in=''
  mkdir -p "$dir"
  cp "$SCRIPT" "$dir/board-calls.js"
  [ "$2" = no ] || stand_in='<script>window.__queued = []; window.__held = []; window.lavish = { queuePrompt: function (prompt, o) { var q = { prompt: prompt, tag: o.tag, text: o.text, queueKey: o.queueKey, element: o.element && o.element.id, data: o.data }, i; window.__queued.push(q); for (i = 0; i < window.__held.length && window.__held[i].queueKey !== q.queueKey; i++); window.__held[i] = q; } };</script>'
  cat > "$dir/board.html" <<HTML
<!doctype html>
<html><head><meta charset="utf-8"><title>calls</title>$stand_in</head>
<body>
<form id="call-direction" data-board-call="call-direction">
  <h3>Which way should the map go?</h3>
  <label id="d-a"><input type="radio" name="pick" value="a"> <span data-words>Paper map</span></label>
  <label id="d-b"><input type="radio" name="pick" value="b"> <span data-words>Night   city</span></label>
  <label id="d-c"><input type="radio" name="pick" value="c"> Plain grid <em data-pick>my pick</em></label>
  <button type="submit">Queue answer</button>
</form>
<form id="call-labels" data-board-call="call-labels">
  <h3>Where do the place names sit?</h3>
  <label><input type="radio" name="pick" value="a"> Beside each dot</label>
  <label><input type="radio" name="pick" value="b" checked> In a list</label>
  <button type="submit">Queue answer</button>
</form>
<form id="not-a-call"><label><input type="radio" name="x" value="x"> Unrelated</label></form>
<script src="board-calls.js"></script>
<script>
window.addEventListener("load", function () {
  var steps = [];
  function view(id) {
    var f = document.getElementById(id), s = f.querySelector("[data-call-status]");
    return { state: f.getAttribute("data-state"), status: s ? s.textContent : null };
  }
  function step(name, id, act) {
    var before = (window.__queued || []).length;
    act();
    var v = view(id);
    steps.push({ name: name, queued: (window.__queued || []).slice(before), state: v.state, status: v.status });
  }
  function tap(sel) { document.querySelector(sel).click(); }
  var loaded = view("call-labels");
  $3
  var p = document.createElement("pre");
  p.id = "probe";
  p.textContent = JSON.stringify({
    question: document.getElementById("call-direction").getAttribute("data-lavish-question"),
    unrelated_wired: document.getElementById("not-a-call").hasAttribute("data-lavish-question"),
    loaded: loaded, steps: steps, held: window.__held || [], still_here: true
  });
  document.body.appendChild(p);
});
</script>
</body></html>
HTML
}

# Run the board in headless Chrome and print the probe's JSON. A page that
# navigates away on submit can leave Chrome waiting, so the run is bounded.
probe() {  # <dir>
  local dom
  dom=$(perl -e 'alarm 60; exec @ARGV or die "exec: $!\n"' -- \
    "$CHROME" --headless=new --no-sandbox --disable-gpu \
    --virtual-time-budget=5000 --dump-dom "file://$1/board.html" 2>/dev/null) \
    || fail "Chrome could not run the board in $1"
  printf '%s' "$dom" | node -e '
    let s = ""; process.stdin.on("data", (d) => (s += d)).on("end", () => {
      const m = s.match(/<pre id="probe">([\s\S]*?)<\/pre>/);
      const unescape = (t) => t.replace(/&quot;/g, "\"").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
      process.stdout.write(m ? unescape(m[1]) : "");
    });'
}

LIVE_STEPS='
  step("queue-without-pick", "call-direction", function () { tap("#call-direction button"); });
  step("pick-b", "call-direction", function () { tap("#d-b span"); });
  step("queue-b", "call-direction", function () { tap("#call-direction button"); });
  step("change-to-c", "call-direction", function () { tap("#d-c"); });
  step("queue-c", "call-direction", function () { tap("#call-direction button"); });
  step("change-to-a", "call-direction", function () { tap("#d-a"); });
  step("change-again-to-b", "call-direction", function () { tap("#d-b"); });
  step("queue-restored-pick", "call-labels", function () { tap("#call-labels button"); });
'
LIVE_DIR="$TMP_ROOT/live"
make_board "$LIVE_DIR" yes "$LIVE_STEPS"
LIVE=$(probe "$LIVE_DIR")
[ -n "$LIVE" ] || fail "the board probe did not report; the page may have navigated away on submit"

step_json() {  # <name>
  printf '%s' "$LIVE" | jq -c --arg n "$1" '.steps[] | select(.name == $n)'
}

test_a_tapped_option_is_picked_but_not_queued() {
  step_json pick-b | jq -e '.queued == [] and .state == "picked" and .status == "Picked, not queued yet."' >/dev/null \
    || fail "tapping an option's words did not just pick it: $(step_json pick-b)"
  step_json queue-without-pick | jq -e '.queued == [] and .state == null and .status == "Pick an option first."' >/dev/null \
    || fail "Queue answer with nothing picked did something: $(step_json queue-without-pick)"
  pass "tapping an option picks it without queuing, and Queue answer needs a pick"
}

test_queue_answer_queues_one_choice_naming_the_call_and_the_words() {
  step_json queue-b | jq -e '
    .state == "queued" and .status == "Queued. Press Send to Agent to send it."
      and (.queued | length) == 1
      and (.queued[0] | .tag == "choice" and .text == "call-direction: b - Night city"
        and .queueKey == "call-direction" and .element == "call-direction"
        and .prompt == "Answer to call-direction (\"Which way should the map go?\"): b - Night city."
        and .data == {schema: "fm-board-call.v1", call: "call-direction", option: "b", words: "Night city"})
  ' >/dev/null || fail "Queue answer did not queue the picked answer: $(step_json queue-b)"
  printf '%s' "$LIVE" | jq -e '.question == "call-direction" and .unrelated_wired == false and .still_here' >/dev/null \
    || fail "the calls were not wired as Lavish questions, or another form was: $LIVE"
  pass "Queue answer queues one choice naming the call id and the option's words"
}

test_a_changed_pick_replaces_the_queued_answer() {
  step_json change-to-c | jq -e '.queued == [] and .state == "picked" and (.status | test("replace"))' >/dev/null \
    || fail "changing a queued pick did not show it as not yet sent: $(step_json change-to-c)"
  step_json queue-c | jq -e '
    (.queued | length) == 1 and .queued[0].queueKey == "call-direction"
      and .queued[0].text == "call-direction: c - Plain grid" and .state == "queued"
  ' >/dev/null || fail "re-queuing did not replace the call's answer: $(step_json queue-c)"
  pass "a changed pick shows as unsent and re-queues under the same call"
}

test_every_change_after_queuing_says_an_answer_is_still_queued() {
  local name
  for name in change-to-a change-again-to-b; do
    step_json "$name" | jq -e '.queued == [] and .state == "picked"
        and .status == "Changed. Queue it again to replace the queued answer."' >/dev/null \
      || fail "a change after queuing hid the answer still queued: $(step_json "$name")"
  done
  printf '%s' "$LIVE" | jq -e '[.held[] | select(.queueKey == "call-direction") | .text] == ["call-direction: c - Plain grid"]' >/dev/null \
    || fail "Lavish should still hold the call's queued answer: $(printf '%s' "$LIVE" | jq -c .held)"
  pass "every change after queuing says the queued answer still waits to be replaced"
}

test_the_workers_pick_marker_stays_out_of_the_answer() {
  step_json queue-c | jq -e '(.queued | length) == 1 and .queued[0].text == "call-direction: c - Plain grid"
      and .queued[0].data.words == "Plain grid"' >/dev/null \
    || fail "the worker's pick marker reached the queued answer: $(step_json queue-c)"
  pass "an option with no data-words answers with its label's words, less the worker's pick marker"
}

test_a_pick_already_shown_at_load_reads_as_picked() {
  printf '%s' "$LIVE" | jq -e '.loaded == {state: "picked", status: "Picked, not queued yet."}' >/dev/null \
    || fail "a pick checked at load did not read as picked: $LIVE"
  step_json queue-restored-pick | jq -e '(.queued | length) == 1 and .queued[0].text == "call-labels: b - In a list"' >/dev/null \
    || fail "a pick checked at load could not be queued: $(step_json queue-restored-pick)"
  pass "a pick the page shows at load reads as picked and queues"
}

test_without_lavish_nothing_is_queued_and_the_page_says_so() {
  local dir="$TMP_ROOT/offline" out
  make_board "$dir" no '
  step("pick-a", "call-direction", function () { tap("#d-a"); });
  step("queue", "call-direction", function () { tap("#call-direction button"); });
'
  out=$(probe "$dir")
  printf '%s' "$out" | jq -e '
    .still_here and (.steps[1] | .queued == [] and .state == "picked"
      and .status == "This page is not open in Lavish, so nothing was queued.")
  ' >/dev/null || fail "a board opened outside Lavish did not say its pick went nowhere: $out"
  pass "outside Lavish a pick queues nothing and the page says so"
}

# The captured round for the queued answers, in the shape lavish-axi 0.1.100
# wrote on a live board: the prompt with its Context data block (compact here,
# indented there; the reader takes either), the form as the
# selector, and the queued text.
capture() {  # <result-file>
  printf '%s' "$LIVE" | jq -r '
    .held as $q
    | "session:\n  file: /board.html\n  status: feedback\nprompts[\($q | length)]{uid,prompt,selector,tag,text}:",
      ($q | to_entries[] | .value as $v
        | "  \"\(.key + 1)\",\(($v.prompt + "\n\nContext data:\n" + ($v.data | tostring)) | tojson),form#\($v.element),\($v.tag),\($v.text | tojson)")
  ' > "$1"
}

test_the_worker_reads_each_queued_answer_as_a_choice() {
  local result="$TMP_ROOT/round.result" out
  capture "$result"
  out=$("$ADAPTER" read "$result") || fail "the worker could not read the round: $out"
  assert_contains "$out" "complete: yes" "the worker's reading of the round was incomplete"
  assert_contains "$out" "annotation_count: 2" "the worker did not see one answer per call"
  assert_contains "$out" $'element_selector: form#call-direction\ntag: choice\ntext:\n| call-direction: c - Plain grid' \
    "the worker did not see the call's replacing answer as a choice naming its call"
  assert_not_contains "$out" "call-direction: b - Night city" "the worker saw the answer its replacement took the place of"
  assert_contains "$out" "| call-labels: b - In a list" "the worker did not see the second call's answer"
  pass "the worker reads each call's queued answer as a choice naming its call and words"
}

test_a_board_answer_stays_out_of_the_keyed_answer_intake() {
  local result="$TMP_ROOT/round.result" out
  [ -f "$result" ] || capture "$result"
  out=$("$ADAPTER" answers "$result") || fail "the keyed-answer reader failed on a board round"
  [ -z "$out" ] || fail "a worker board's answer reached the Bearings keyed-answer intake: $out"
  pass "a worker board's answer stays out of the Bearings keyed-answer intake"
}

fm_test_run \
  test_a_tapped_option_is_picked_but_not_queued \
  test_queue_answer_queues_one_choice_naming_the_call_and_the_words \
  test_a_changed_pick_replaces_the_queued_answer \
  test_the_workers_pick_marker_stays_out_of_the_answer \
  test_every_change_after_queuing_says_an_answer_is_still_queued \
  test_a_pick_already_shown_at_load_reads_as_picked \
  test_without_lavish_nothing_is_queued_and_the_page_says_so \
  test_the_worker_reads_each_queued_answer_as_a_choice \
  test_a_board_answer_stays_out_of_the_keyed_answer_intake
