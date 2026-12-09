#!/usr/bin/env bash
# Behavior tests for the review board pictures check
# (.agents/skills/review-board-design/assets/board-pictures-check.js): on a
# board in a real headless Chrome, a picture shown whole passes, and a picture
# in a scrolling or clipping frame, one squeezed off its own shape, a page
# longer than one screen shown in one picture, a picture that did not load and
# a page wider than the window are each reported against the picture's figure.
# Pictures hidden behind a switch are counted, not checked.
#
# The check reads structure rather than pixels because a test browser draws
# no scrollbars, so these boards prove the verdicts a Mac set to always show
# scrollbars would make visible.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/.agents/skills/review-board-design/assets/board-pictures-check.js"
TMP_ROOT=$(fm_test_tmproot fm-review-board-pictures)

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "skip: node not found"; exit 0; }
if ! CHROME=$(fm_test_find_chrome); then
  echo "skip: no Chrome or Chromium found for the board pictures check (set FM_TEST_CHROME)"
  exit 0
fi

# A plain picture of the given size, standing in for a screenshot.
picture() {  # <file> <width> <height>
  printf '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s"><rect width="100%%" height="100%%" fill="#2f6f5e"/></svg>\n' "$2" "$3" > "$1"
}

# A board whose body is <body-html> and extra CSS <css>, with the pictures it
# names beside it. The check runs on load and prints its result into the page.
make_board() {  # <dir> <css> <body-html>
  local dir=$1
  mkdir -p "$dir"
  picture "$dir/phone.svg" 390 844
  picture "$dir/desktop.svg" 1440 900
  picture "$dir/desktop-full.svg" 1440 1480
  picture "$dir/phone-full.svg" 390 2400
  {
    printf '<!doctype html>\n<html><head><meta charset="utf-8"><title>pictures</title>\n<style>\n'
    printf 'body { margin: 0 } main { max-width: 1060px; margin: 0 auto; padding: 0 10px; display: grid; gap: 16px }\n'
    printf 'figure { margin: 0 } figure img { display: block; width: 100%%; height: auto } figure.phone img { max-width: 390px }\n'
    printf '%s\n</style></head><body><main>\n%s\n</main>\n<script>window.__check = (\n' "$2" "$3"
    cat "$CHECK"
    printf ');\nwindow.addEventListener("load", function () {\n'
    printf '  var p = document.createElement("pre"); p.id = "probe"; p.style.display = "none";\n'
    printf '  p.textContent = JSON.stringify(window.__check()); document.body.appendChild(p);\n'
    printf '});\n</script></body></html>\n'
  } > "$dir/board.html"
}

# Run the board in headless Chrome at a laptop board's width and print the
# check's JSON.
probe() {  # <dir>
  local dom
  dom=$(perl -e 'alarm 60; exec @ARGV or die "exec: $!\n"' -- \
    "$CHROME" --headless=new --no-sandbox --disable-gpu --hide-scrollbars \
    --window-size=1080,820 --virtual-time-budget=5000 \
    --dump-dom "file://$1/board.html" 2>/dev/null) \
    || fail "Chrome could not run the board in $1"
  printf '%s' "$dom" | node -e '
    let s = ""; process.stdin.on("data", (d) => (s += d)).on("end", () => {
      const m = s.match(/<pre id="probe"[^>]*>([\s\S]*?)<\/pre>/);
      const unescape = (t) => t.replace(/&quot;/g, "\"").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
      process.stdout.write(m ? unescape(m[1]) : "");
    });'
}

problems_of() {  # <json> <figure-id>
  printf '%s' "$1" | jq -r --arg id "$2" '[.problems[] | select(.picture == $id) | .problem] | join(" | ")'
}

WHOLE_DIR="$TMP_ROOT/whole"
make_board "$WHOLE_DIR" '.rounded { border-radius: 12px; overflow: hidden }' '
<figure class="phone" id="phone-top"><figcaption>Phone</figcaption><img src="phone.svg" alt="phone"></figure>
<figure class="rounded" id="desktop-top"><figcaption>Desktop, top</figcaption><img src="desktop.svg" alt="desktop top"></figure>
<figure id="desktop-week"><figcaption>Desktop, the rest</figcaption><img src="desktop.svg" alt="desktop rest"></figure>
<section hidden><figure class="phone" id="phone-night"><img src="phone.svg" alt="phone at night"></figure></section>'
WHOLE=$(probe "$WHOLE_DIR")
[ -n "$WHOLE" ] || fail "the check on the whole-picture board did not report"

FAULT_DIR="$TMP_ROOT/faults"
make_board "$FAULT_DIR" '
.frame { max-height: 760px; overflow: auto }
.always { overflow: scroll }
.squeezed img { max-height: 500px }
.cover img { height: 300px; object-fit: cover }' '
<figure class="phone" id="phone-framed"><div class="frame"><img src="phone.svg" alt="phone in a frame"></div></figure>
<figure class="phone" id="phone-always"><div class="always"><img src="phone.svg" alt="phone in a box that always scrolls"></div></figure>
<figure class="phone squeezed" id="phone-squeezed"><img src="phone.svg" alt="phone with a max height"></figure>
<figure class="cover" id="desktop-cover"><img src="desktop.svg" alt="desktop cropped by object-fit"></figure>
<figure class="phone" id="phone-full"><img src="phone-full.svg" alt="the whole phone page"></figure>
<figure id="desktop-full"><img src="desktop-full.svg" alt="the whole desktop page"></figure>
<figure id="missing"><img src="no-such-picture.png" alt="a picture that is not there"></figure>'
FAULTS=$(probe "$FAULT_DIR")
[ -n "$FAULTS" ] || fail "the check on the faulty board did not report"

test_pictures_shown_whole_pass() {
  printf '%s' "$WHOLE" | jq -e '.ok == true and .problems == [] and .checked == 3 and .width == 1080' >/dev/null \
    || fail "a board of whole pictures did not pass: $WHOLE"
  pass "whole pictures pass, a rounded box that cuts nothing included"
}

test_hidden_pictures_are_counted_not_checked() {
  printf '%s' "$WHOLE" | jq -e '.hidden == 1' >/dev/null \
    || fail "a picture behind a hidden panel was not counted as hidden: $WHOLE"
  pass "a picture behind a switch is counted as hidden, not checked"
}

test_a_scrolling_frame_is_reported() {
  local got
  got=$(problems_of "$FAULTS" phone-framed)
  assert_contains "$got" "which scrolls" "a phone picture in a 760 px scrolling frame was not reported: $FAULTS"
  got=$(problems_of "$FAULTS" phone-always)
  assert_contains "$got" "which always scrolls" "a picture in an always-scrolling box was not reported: $FAULTS"
  pass "a picture in a frame that scrolls is reported, even where the test browser draws no bar"
}

test_a_picture_off_its_own_shape_is_reported() {
  local got
  got=$(problems_of "$FAULTS" phone-squeezed)
  assert_contains "$got" "not shown at its own shape" "a picture squeezed by a max-height was not reported: $FAULTS"
  got=$(problems_of "$FAULTS" desktop-cover)
  assert_contains "$got" "not shown at its own shape" "a picture cut by object-fit was not reported: $FAULTS"
  pass "a picture squeezed or cut off its own shape is reported"
}

test_a_long_page_in_one_picture_is_reported() {
  local got
  got=$(problems_of "$FAULTS" phone-full)
  assert_contains "$got" "show it as crops" "a phone page longer than one screen was not reported: $FAULTS"
  got=$(problems_of "$FAULTS" desktop-full)
  assert_contains "$got" "show it as crops" "a desktop page drawn taller than one screen was not reported: $FAULTS"
  [ -z "$(problems_of "$WHOLE" phone-top)" ] || fail "a whole 390 x 844 phone screen was reported as too long: $WHOLE"
  pass "a page longer than one screen in one picture is reported, a whole phone screen is not"
}

test_a_missing_picture_is_reported() {
  assert_contains "$(problems_of "$FAULTS" missing)" "did not load" "a picture that did not load was not reported: $FAULTS"
  printf '%s' "$FAULTS" | jq -e '.ok == false' >/dev/null || fail "a faulty board was reported ok: $FAULTS"
  pass "a picture that did not load is reported and the board is not ok"
}

test_a_page_wider_than_the_window_is_reported() {
  local dir="$TMP_ROOT/wide" out
  make_board "$dir" '.wide { width: 1400px; height: 10px }' '
<figure class="phone" id="phone-top"><img src="phone.svg" alt="phone"></figure><div class="wide"></div>'
  out=$(probe "$dir")
  assert_contains "$(problems_of "$out" "the page")" "runs wider than the window" "a page wider than the window was not reported: $out"
  [ -z "$(problems_of "$out" phone-top)" ] || fail "a whole picture on a wide page was reported: $out"
  pass "a page wider than the window is reported"
}

fm_test_run \
  test_pictures_shown_whole_pass \
  test_hidden_pictures_are_counted_not_checked \
  test_a_scrolling_frame_is_reported \
  test_a_picture_off_its_own_shape_is_reported \
  test_a_long_page_in_one_picture_is_reported \
  test_a_missing_picture_is_reported \
  test_a_page_wider_than_the_window_is_reported
