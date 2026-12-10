#!/usr/bin/env bash
# tests/fm-call-layout-check.test.sh - bin/fm-call-layout-check.sh, the check
# that refuses an overnight report whose calls carry a "recommend" label in
# place of bold, a title starting "Approve", or an option without a letter.
# Driven through its CLI against made-up reports: one in the shapes the 21, 22
# and 23 Nov 2026 overnight reports carried, and one in the layout as written.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-call-layout-check-tests)
trap fm_test_cleanup EXIT
CHECK="$ROOT/bin/fm-call-layout-check.sh"

# run <file>...: the check's output, then its exit code on the last line.
run() {
  local out rc=0
  out=$("$CHECK" "$@" 2>&1) || rc=$?
  [ -z "$out" ] || printf '%s\n' "$out"
  printf 'exit %s\n' "$rc"
}

# The shapes of the slips the weekly rule review counted, as the November
# reports carried them, with information around them that is not a slip.
write_slipped() {
  cat > "$1" <<'EOF'
# Morning, Sun 22 Nov 2026

The overnight report. Nothing here is a call, so "recommended" may appear.

## Decisions for you

Answer any of them in one line, by number and letter.

### 1. Take the upstream update?

Three reviewers looked at what it widens:
- Port forwarding, started only by your click.
- A peer link stays valid for 30 days after each use.

Options:
- **a. Accept all three, and add a small fork guard** (recommended): nothing else changes.
- b. Teach the other side to skip the note.

### 2. Build the warehouse?

1. Build it as designed? **Yes, recommended.**
2. Once the NAS holds an export, what leaves the Mac?
   - **a. The whole export.** The NAS holds the only copy.
   - b. Only the files the warehouse holds.
3. How do later exports leave the Mac?
   - **By themselves, once every check passes.**
   - Only on your word, each time.
4. Approve the new rule text? It replaces the old one.

### 3. Speed up your sends?

Options:
- **a. Use the existing index:** sends drop to 7 s. Recommended as the first step.
- b. Also count a fresh session as a starting point.

### 4. Remove a lost backup's entry?

The backup is gone and was due to go anyway. **Recommend: yes, remove the entry.**

### Approve the new storage layout

### 5. Keep workers off the screen, as recommended?

## Anything else worth knowing

- **Kit:** the assistant reads it before any recommendation.
EOF
}

# The layout as written: his words, where it came from, lettered options with
# the pick in bold, a plain-question title, and the things the check must not
# mistake for a slip.
write_clean() {
  cat > "$1" <<'EOF'
# Morning, Thu 10 Dec 2026

## Decisions for you

### 1. Design skill: adopt it, and where does the library live?

Your words (2 Dec): "what would you recommend for a design skill?"
And on 3 Dec: “the one you recommend is fine, I don’t mind”.
Where it came from: the design skill investigation ([report](../design/recommend-notes.md), `bin/recommend-tool`, https://example.com/recommendations).
The draft has three parts:
- Your ten dated calls.
- The ten taste rules still pending.

(1) Adopt it?
- **a. Yes. Install it now as the one design skill.** Every design worker starts from the same standard.
- b. No. Design work stays without a shared standard.

(2) Where the reference library lives:
- **A. A folder in the home.** Every worker can read it.
- B. A tagged collection in the archive.

**Options:**
- (a) Keep the current check.
- **(b) List them for a look.**

### 2. Sign in again before Saturday?

If it lapses, the workers stop until you sign in.

After you say done: I check the new expiry.

## Albert review

- **Kit:** the assistant reads it before any recommendation; recommended items are listed.
EOF
}

test_the_november_slips_are_each_named() {
  local file="$TMP_ROOT/slipped.md" out
  write_slipped "$file"
  out=$(run "$file")
  assert_equals "$file:16: recommended: mark the pick in bold, with no recommend wording: - **a. Accept all three, and add a small fork guard** (recommended): nothing else changes.
$file:21: recommended: mark the pick in bold, with no recommend wording: 1. Build it as designed? **Yes, recommended.**
$file:26: unlettered: letter each option a, b, c: - **By themselves, once every check passes.**
$file:27: unlettered: letter each option a, b, c: - Only on your word, each time.
$file:28: approve: make the title a plain question: 4. Approve the new rule text? It replaces the old one.
$file:33: recommended: mark the pick in bold, with no recommend wording: - **a. Use the existing index:** sends drop to 7 s. Recommended as the first step.
$file:38: recommended: mark the pick in bold, with no recommend wording: The backup is gone and was due to go anyway. **Recommend: yes, remove the entry.**
$file:40: approve: make the title a plain question: ### Approve the new storage layout
$file:42: recommended: mark the pick in bold, with no recommend wording: ### 5. Keep workers off the screen, as recommended?
exit 3" "$out" \
    "each slip is named once with its line, in line order, and the information list and the text outside the decisions are left alone"
  pass "fm-call-layout-check: the November reports' slips are each named on their line"
}

test_the_layout_as_written_passes() {
  local file="$TMP_ROOT/clean.md"
  write_clean "$file"
  assert_equals "exit 0" "$(run "$file")" \
    "quoted words, links, code, bare URLs, upper-case and bracketed letters, an information list and text outside the decisions are not slips"
  pass "fm-call-layout-check: a report in the layout as written passes silently"
}

test_an_information_list_run_into_options() {
  local file="$TMP_ROOT/merged.md"
  cat > "$file" <<'EOF'
## Decisions for you

### 4. Land the finished work?

Five are built and tested:
- **Review boards:** open calls become tap-to-pick.
- **Radar photo fix:** the before and after pictures are in its notes.
- **a. Land all five today.**
- b. Land some (name them).
EOF
  assert_equals "$file:6: unlettered: letter each option a, b, c: - **Review boards:** open calls become tap-to-pick.
$file:7: unlettered: letter each option a, b, c: - **Radar photo fix:** the before and after pictures are in its notes.
exit 3" "$(run "$file")" \
    "a list with lettered items is an option list, so its items without a letter are named"
  pass "fm-call-layout-check: information run straight into the options is named"
}

test_several_reports_and_bad_input() {
  local slipped="$TMP_ROOT/a.md" clean="$TMP_ROOT/b.md" none="$TMP_ROOT/none.md" out
  write_slipped "$slipped"
  write_clean "$clean"
  printf '# Morning\n\n## Anything else\n\n- Approve nothing; recommended reading.\n' > "$none"
  out=$(run "$clean" "$slipped" "$none")
  assert_contains "$out" "$slipped:26: unlettered:" "a slip is named against its own file when several are read"
  assert_not_contains "$out" "$clean:" "the clean report gets no line"
  assert_not_contains "$out" "$none:" "a report with no decisions section has nothing to check"
  assert_equals "exit 3" "$(printf '%s\n' "$out" | tail -n 1)" "one slipped report refuses the run"
  assert_equals "exit 0" "$(run "$none")" "a report with no decisions section passes"
  printf '## Decisions (recommended answers in bold)\n' > "$TMP_ROOT/heading.md"
  assert_equals "$TMP_ROOT/heading.md:1: recommended: mark the pick in bold, with no recommend wording: ## Decisions (recommended answers in bold)
exit 3" "$(run "$TMP_ROOT/heading.md")" "the decisions heading itself is read for recommend wording"
  out=$(run)
  assert_contains "$out" "usage: fm-call-layout-check.sh" "no report is a usage error"
  assert_equals "exit 2" "$(printf '%s\n' "$out" | tail -n 1)" "a usage error exits 2"
  out=$(run "$clean" "$TMP_ROOT/missing.md")
  assert_equals "fm-call-layout-check: cannot read report: $TMP_ROOT/missing.md
exit 2" "$out" "a missing report is named and exits 2, checking nothing"
  pass "fm-call-layout-check: several reports, no decisions, and bad input"
}

fm_test_run \
  test_the_november_slips_are_each_named \
  test_the_layout_as_written_passes \
  test_an_information_list_run_into_options \
  test_several_reports_and_bad_input
