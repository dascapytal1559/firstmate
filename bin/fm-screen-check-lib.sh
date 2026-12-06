#!/usr/bin/env bash
# fm-screen-check-lib.sh - single owner of the phone screen-check gate: which
# projects have one, when a change needs it, what complete output is, and the
# record of which task landed which commit for the nightly comparison.
#
# Why: phone mistakes reached the captain because workers pictured only the
# part they changed, on a test setup unlike his phone, with nobody comparing
# before and after. A project's own screen check pictures a fixed list of
# screens for the default branch and the change and outlines what moved; this
# gate makes landing wait until that output exists, shows no new layout fault,
# and says of every changed picture that it was meant.
#
# Declaration: config/screen-check in the active home (FM_CONFIG_OVERRIDE),
# gitignored. One line per project:
#   <project-name> <pathspec> [<pathspec>...]
# <project-name> is the registered name, the basename of the project's
# directory. Each pathspec is a git pathspec without spaces, magic included,
# for example `:(exclude,glob)**/*.test.tsx`; a change touches the phone
# screens when `git diff` between its base and head lists a file under them.
# Blank lines and lines starting with `#` are ignored. A project named twice,
# or a line with no pathspec, is malformed: every gate that reads the file
# then refuses, naming the line, rather than skip the check. An absent file
# means no project has the gate.
#
# Output contract the gate reads, in data/<task-id>/screens/ (the project's
# screen check writes it; for the T3 Code fork, fork/README.md "Phone screen
# check" owns the writer's side):
#   review.html  non-empty.
#   changes.tsv  header `screen state theme changed_pixels before_png
#                after_png` (tab-separated) and at least one row; a row whose
#                changed_pixels is not 0 is a changed picture (-1 means a side
#                could not be pictured, which counts as changed).
#   audit.json   a JSON array of layout findings; none may carry
#                `"new_vs_main": true`.
#   marks.tsv    header `screen state theme verdict note`; every changed
#                picture needs a row with its screen, state and theme and the
#                verdict `meant` or `fixed`.
# The gate does not prove the output was taken of the reported commit: the
# contract carries no commit, so a stale run of an earlier revision passes.
#
# Landing record: data/screen-check/<project-name>/landed.tsv, one
# `<commit>\t<task-id>\t<YYYY-MM-DD>` row per gated landing, appended by
# bin/fm-merge-local.sh after the fast-forward. bin/fm-screen-check.sh's
# nightly report reads it to find which tasks' marks explain a night's
# changes.
#
# Functions:
#   fm_screen_check_pathspecs <project-name>
#       print the project's pathspecs, one per line. Returns 0 when declared,
#       1 when not (or no config), 2 with the reason on stdout when the file
#       is malformed or unreadable.
#   fm_screen_check_folder_verdict <folder>
#       0 when the folder holds complete output; else 1 and prints every
#       missing piece on one line.
#   fm_screen_check_touches <project-name> <repo> <base> <head>
#       0 printing the first touched file when the change from <base> to
#       <head>, read in the git copy <repo>, touches the project's declared
#       pathspecs; 1 when it does not
#       or the project declares none; 2 with the reason on stdout when the
#       config or git cannot answer.
#   fm_screen_check_gate <project-name> <repo> <base> <head> <task-id>
#       the landing gate. 0 when the change does not touch declared phone
#       screens, or when data/<task-id>/screens/ passes; else 1 and prints
#       the refusal naming every missing piece.
#   fm_screen_check_record_landing <project-name> <task-id> <commit>
#       append one landing record row.
#   fm_screen_check_brief_block <project-name> <task-id>
#       print the worker instructions for a declared project, nothing
#       otherwise; bin/fm-brief.sh and bin/fm-promote.sh place it after the
#       Definition of done.
# Requires git, awk and jq. Safe under Bash 3.2.

FM_SCREEN_CHECK_CHANGES_HEADER=$'screen\tstate\ttheme\tchanged_pixels\tbefore_png\tafter_png'
FM_SCREEN_CHECK_MARKS_HEADER=$'screen\tstate\ttheme\tverdict\tnote'

fm_screen_check_config() {
  printf '%s/screen-check\n' "${FM_CONFIG_OVERRIDE:-${FM_HOME:-}/config}"
}

fm_screen_check_data() {
  printf '%s\n' "${FM_DATA_OVERRIDE:-${FM_HOME:-}/data}"
}

fm_screen_check_pathspecs() {  # <project-name>
  local name=$1 file out rc=0
  file=$(fm_screen_check_config)
  [ -e "$file" ] || return 1
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    printf '%s is not a readable file\n' "$file"
    return 2
  fi
  out=$(awk -v want="$name" '
    /^[ \t]*$/ || /^[ \t]*#/ { next }
    {
      if (NF < 2) { printf "line %d names no pathspec\n", NR; bad = 1; exit }
      if ($1 in seen) { printf "line %d names %s a second time\n", NR, $1; bad = 1; exit }
      seen[$1] = 1
      if ($1 == want) { for (i = 2; i <= NF; i++) specs = specs $i "\n"; found = 1 }
    }
    END {
      if (bad) exit 2
      if (!found) exit 1
      printf "%s", specs
    }' "$file") || rc=$?
  case "$rc" in
    0) printf '%s' "$out" ;;
    1) return 1 ;;
    *)
      printf '%s is malformed: %s\n' "$file" "${out:-unreadable}"
      return 2
      ;;
  esac
}

fm_screen_check_folder_verdict() {  # <folder>
  local dir=$1 screen_gaps=() unmarked new_findings changed
  if [ ! -d "$dir" ]; then
    printf 'the folder is missing\n'
    return 1
  fi
  [ -s "$dir/review.html" ] || screen_gaps+=("review.html is missing or empty")
  if [ ! -f "$dir/changes.tsv" ]; then
    screen_gaps+=("changes.tsv is missing")
  elif [ "$(head -n 1 "$dir/changes.tsv")" != "$FM_SCREEN_CHECK_CHANGES_HEADER" ]; then
    screen_gaps+=("changes.tsv does not start with the header screen, state, theme, changed_pixels, before_png, after_png")
  elif [ "$(awk 'NR > 1 && NF' "$dir/changes.tsv" | wc -l | tr -d ' ')" = 0 ]; then
    screen_gaps+=("changes.tsv has no rows, so nothing was pictured")
  fi
  if [ ! -f "$dir/audit.json" ]; then
    screen_gaps+=("audit.json is missing")
  elif ! command -v jq >/dev/null 2>&1; then
    screen_gaps+=("audit.json cannot be read: jq is not installed")
  elif ! jq -e 'type == "array"' "$dir/audit.json" >/dev/null 2>&1; then
    screen_gaps+=("audit.json is not a JSON list of findings")
  else
    new_findings=$(jq -r '[.[] | select(.new_vs_main == true)] | (length | tostring) + "\t" + ([.[:5][] | "\(.kind) on \(.screen)/\(.state) \(.theme)"] | join(", "))' "$dir/audit.json")
    if [ "${new_findings%%$'\t'*}" != 0 ]; then
      screen_gaps+=("audit.json has ${new_findings%%$'\t'*} new layout finding(s) the default branch does not have (${new_findings#*$'\t'}); fix them and run the check again")
    fi
  fi
  if [ ! -f "$dir/marks.tsv" ]; then
    screen_gaps+=("marks.tsv is missing")
  elif [ "$(head -n 1 "$dir/marks.tsv")" != "$FM_SCREEN_CHECK_MARKS_HEADER" ]; then
    screen_gaps+=("marks.tsv does not start with the header screen, state, theme, verdict, note")
  elif [ -f "$dir/changes.tsv" ] && [ "$(head -n 1 "$dir/changes.tsv")" = "$FM_SCREEN_CHECK_CHANGES_HEADER" ]; then
    changed=$(awk -F'\t' 'NR > 1 && NF && $4 != "0"' "$dir/changes.tsv" | wc -l | tr -d ' ')
    unmarked=$(awk -F'\t' '
      FNR == 1 { next }
      FILENAME == ARGV[1] { if ($4 == "meant" || $4 == "fixed") ok[$1 "\t" $2 "\t" $3] = 1; next }
      NF && $4 != "0" && !(($1 "\t" $2 "\t" $3) in ok) {
        n++
        if (n <= 5) list = list (n > 1 ? ", " : "") $1 "/" $2 " " $3
      }
      END { if (n) printf "%d\t%s", n, list }' "$dir/marks.tsv" "$dir/changes.tsv")
    if [ -n "$unmarked" ]; then
      screen_gaps+=("marks.tsv leaves ${unmarked%%$'\t'*} of $changed changed picture(s) unmarked (${unmarked#*$'\t'}); mark each meant or fixed")
    fi
  fi
  [ "${#screen_gaps[@]}" -eq 0 ] && return 0
  local i
  for ((i = 0; i < ${#screen_gaps[@]}; i++)); do
    [ "$i" -eq 0 ] || printf ' | '
    printf '%s' "${screen_gaps[$i]}"
  done
  printf '\n'
  return 1
}

fm_screen_check_touches() {  # <project-name> <repo> <base> <head>
  local name=$1 repo=$2 base=$3 head=$4 specs rc=0 changed line spec_args=()
  specs=$(fm_screen_check_pathspecs "$name") || rc=$?
  case "$rc" in
    0) ;;
    1) return 1 ;;
    *)
      printf 'cannot tell whether %s needs a phone screen check: %s\n' "$name" "$specs"
      return 2
      ;;
  esac
  while IFS= read -r line; do
    [ -z "$line" ] || spec_args+=("$line")
  done <<SPECS
$specs
SPECS
  if ! changed=$(git -C "$repo" diff --name-only "$base" "$head" -- "${spec_args[@]}" 2>/dev/null); then
    printf 'cannot tell whether the change touches %s phone screens: git could not compare %s with %s\n' "$name" "$base" "$head"
    return 2
  fi
  [ -n "$changed" ] || return 1
  printf '%s\n' "${changed%%$'\n'*}"
}

fm_screen_check_gate() {  # <project-name> <repo> <base> <head> <task-id>
  local name=$1 id=$5 first rc=0 dir verdict
  first=$(fm_screen_check_touches "$1" "$2" "$3" "$4") || rc=$?
  case "$rc" in
    0) ;;
    1) return 0 ;;
    *)
      printf '%s\n' "$first"
      return 1
      ;;
  esac
  dir="$(fm_screen_check_data)/$id/screens"
  verdict=$(fm_screen_check_folder_verdict "$dir") && return 0
  printf 'the change touches the phone screens of %s (%s), but its screen check in %s is incomplete: %s\n' \
    "$name" "$first" "$dir" "$verdict"
  return 1
}

fm_screen_check_record_landing() {  # <project-name> <task-id> <commit>
  local dir
  dir="$(fm_screen_check_data)/screen-check/$1"
  mkdir -p "$dir" || return 1
  printf '%s\t%s\t%s\n' "$3" "$2" "$(date +%F)" >> "$dir/landed.tsv"
}

fm_screen_check_brief_block() {  # <project-name> <task-id>
  local name=$1 id=$2 specs dir fm_root
  specs=$(fm_screen_check_pathspecs "$name" 2>/dev/null) || return 0
  dir="$(fm_screen_check_data)/$id/screens"
  fm_root=$(d=${BASH_SOURCE[0]%/*}; [ "$d" != "${BASH_SOURCE[0]}" ] || d=.; cd "$d/.." && pwd)
  cat <<EOF

# Phone screen check
Landing refuses a change that touches this project's phone screens ($(printf '%s' "$specs" | tr '\n' ' ' | sed 's/ $//')) until its screen check is complete in \`$dir\`.
If your change touches them, before you report done:
1. Run the project's phone screen check of the default branch against your change with its output folder set to \`$dir\`, so it writes review.html, changes.tsv, audit.json and an empty marks.tsv there.
2. Look at review.html. Every layout finding in audit.json marked new_vs_main true is a fault your change added: fix it and run the check again.
3. For every row of changes.tsv whose changed_pixels is not 0 (-1, a picture that could not be taken, included), add a row to marks.tsv with its screen, state and theme, the verdict \`meant\` (your change intended it) or \`fixed\` (it showed a mistake you then fixed), and a short note.
4. Run \`$fm_root/bin/fm-screen-check.sh check $id\`; it prints what is still missing, or that the check is complete.
EOF
}
