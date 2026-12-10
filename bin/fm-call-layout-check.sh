#!/usr/bin/env bash
# fm-call-layout-check.sh - refuse a report whose calls carry one of three
# layout slips the captain corrected and that still reached him.
#
# His layout for a call (preferences/firstmate.md "How calls are made") marks
# the recommended option in bold, gives a plain-question title, and letters
# the options a, b, c. Three slips kept coming back in the overnight reports
# after he corrected them ("We can remove the recommended wording from it",
# 17 Nov 2026), so this check catches exactly those three, and nothing else of
# the layout:
#   recommended   "recommend" in any form (a "(recommended)" label, "Recommend:",
#                 "as recommended") in place of the bold that marks the pick.
#   approve       a call's title starting "Approve" rather than a plain question.
#   unlettered    an option without a letter a, b, c.
#
# Where calls are. Only a "## Decisions ..." section (a level-1 or level-2
# heading whose text starts "Decisions") is read; the next level-1 or level-2
# heading ends it. Inside it:
#   - a title is a heading of level 3 or deeper, a top-level numbered item
#     ("4. ...", "4) ...", "(4) ..."), or a line opening with a bold number
#     ("**4. ...**"); after its hashes, number and bold markers, a title whose
#     first word is "Approve" is a slip.
#   - every line, the section's heading included, is read for "recommend",
#     after dropping what is not the writer's own wording: double-quoted spans
#     ("..." and the curly pair), which hold his words or a quote, inline code,
#     link targets and bare URLs.
#   - an option list is a run of bullet items ("-", "*" or "+") at one indent;
#     deeper lines belong to the item above, and a blank line does not end the
#     run when the next line is another item at that indent. The run is a call's
#     options when the last non-blank line before it is "Options:" or a
#     numbered title, or when any of its items is lettered; then every item that
#     is not lettered is a slip. A lettered item opens, after any bold or
#     italic markers, with one letter (either case) and "." or ")", or with
#     the letter in parentheses: "a. ", "**a. ", "A) ", "(a) ".
#   A bullet run after a plain paragraph with no lettered item is read as
#   information, not options, so it is never a slip.
#
# Usage:
#   fm-call-layout-check.sh <report.md>...
#   fm-call-layout-check.sh -h | --help
#
# Exit and output:
#   0  every report is clean; nothing is printed.
#   3  one line per slip on standard output, in file and line order:
#        <file>:<line>: <slip>: <what to do>: <the line, trimmed>
#      so the writer fixes each named line and runs the check again.
#   2  a usage error or an unreadable report, on standard error.
#
# Wiring. A home runs it from its turn-end check (config/turnend-check,
# docs/configuration.md "Turn-end home check") over the report it is about to
# present, such as today's overnight report, data/morning/<local date>.md, so
# the turn that writes or presents the report cannot end while a slip remains.
set -u

usage() {
  cat <<'EOF'
usage: fm-call-layout-check.sh <report.md>...

Refuses a report whose "## Decisions" calls carry a "recommend" label in place
of bold, a title starting "Approve", or an option without a letter a, b, c.
Exit 0 clean; exit 3 with one "<file>:<line>: <slip>: ..." line per slip.
See the script header for what counts as a call, a title and an option.
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") usage >&2; exit 2 ;;
esac

for report in "$@"; do
  if [ ! -f "$report" ] || [ ! -r "$report" ]; then
    echo "fm-call-layout-check: cannot read report: $report" >&2
    exit 2
  fi
done

slips=$(LC_ALL=C awk '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function shown(s) { s = trim(s); return length(s) > 160 ? substr(s, 1, 157) "..." : s }
# Slips are kept per line and printed in line order when the file ends,
# because an option slip is only known once its run closes.
function slip(line, kind, fix, text) {
  out[line] = out[line] sprintf("%s:%d: %s: %s: %s\n", cur, line, kind, fix, shown(text))
  if (line > out_max) out_max = line
}
function flush_file(   i) {
  close_run()
  for (i = 1; i <= out_max; i++) if (i in out) { printf "%s", out[i]; delete out[i] }
  out_max = 0
}
function indent_of(s) { match(s, /^ */); return RLENGTH }
# The writer'"'"'s own wording: drop quotes, inline code, link targets and URLs.
function own_words(s) {
  gsub(/"[^"]*"/, "", s)
  gsub(/\342\200\234([^\342]|\342[^\200]|\342\200[^\235])*\342\200\235/, "", s)
  gsub(/`[^`]*`/, "", s)
  gsub(/\]\([^)]*\)/, "]", s)
  gsub(/https?:\/\/[^ )>]*/, "", s)
  return s
}
function strip_marks(s) {
  s = trim(s)
  while (s ~ /^(\*\*|__|\*|_)/) sub(/^(\*\*|__|\*|_)/, "", s)
  return s
}
function title_text(s) {
  s = trim(s)
  sub(/^#+[ \t]*/, "", s)
  s = strip_marks(s)
  sub(/^(\([0-9]+\)|[0-9]+[.)])[ \t]*/, "", s)
  return strip_marks(s)
}
function check_title(line, s) {
  if (tolower(title_text(s)) ~ /^approve([^a-z]|$)/)
    slip(line, "approve", "make the title a plain question", s)
}
function lettered(item) {
  item = strip_marks(item)
  return item ~ /^([A-Za-z][.)]|\([A-Za-z]\))([ \t*_]|$)/
}
function close_run(   i, n_lettered) {
  if (!run_open) return
  n_lettered = 0
  for (i = 1; i <= run_n; i++) if (lettered(run_text[i])) n_lettered++
  if (run_trigger || n_lettered > 0)
    for (i = 1; i <= run_n; i++)
      if (!lettered(run_text[i]))
        slip(run_line[i], "unlettered", "letter each option a, b, c", run_raw[i])
  run_open = 0; run_n = 0; run_trigger = 0
}
FNR == 1 { flush_file(); cur = FILENAME; in_dec = 0; last_kind = "" }
{
  raw = $0
  sub(/\r$/, "", raw)
}
raw ~ /^##?[ \t]/ {
  close_run()
  head = raw; sub(/^##?[ \t]+/, "", head)
  in_dec = (tolower(strip_marks(head)) ~ /^decisions/)
  if (in_dec && tolower(own_words(raw)) ~ /recommend/)
    slip(FNR, "recommended", "mark the pick in bold, with no recommend wording", raw)
  last_kind = ""
  next
}
!in_dec { next }
{
  if (tolower(own_words(raw)) ~ /recommend/)
    slip(FNR, "recommended", "mark the pick in bold, with no recommend wording", raw)
}
raw ~ /^[ \t]*$/ { next }
{
  ind = indent_of(raw)
  is_bullet = (raw ~ /^ *[-*+][ \t]+/)
  if (run_open) {
    if (is_bullet && ind == run_indent) {
      item = raw; sub(/^ *[-*+][ \t]+/, "", item)
      run_n++; run_text[run_n] = item; run_raw[run_n] = raw; run_line[run_n] = FNR
      next
    }
    if (ind > run_indent) next
    close_run()
  }
}
raw ~ /^###+[ \t]/ {
  check_title(FNR, raw)
  last_kind = "title"
  next
}
raw ~ /^(   |  | )?(\([0-9]+\)|[0-9]+[.)])[ \t]/ || raw ~ /^\*\*[0-9]+[.)][ \t]/ {
  check_title(FNR, raw)
  last_kind = "subtitle"
  next
}
is_bullet {
  item = raw; sub(/^ *[-*+][ \t]+/, "", item)
  run_open = 1; run_indent = ind
  run_trigger = (last_kind == "options" || last_kind == "subtitle")
  last_kind = "list"
  run_n = 1; run_text[1] = item; run_raw[1] = raw; run_line[1] = FNR
  next
}
{
  last_kind = (tolower(strip_marks(trim(raw))) ~ /^options[*_]*:[*_]*$/) ? "options" : "text"
}
END { flush_file() }
' "$@") || {
  echo "fm-call-layout-check: the check could not run" >&2
  exit 2
}

[ -n "$slips" ] || exit 0
printf '%s\n' "$slips"
exit 3
