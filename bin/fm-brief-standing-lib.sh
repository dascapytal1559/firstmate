# shellcheck shell=bash
# The standing text bin/fm-brief.sh adds to every ship and scout brief.
# Usage: . bin/fm-brief-standing-lib.sh
#
# This file is the single owner of that list and of how it renders:
# bin/fm-brief.sh appends fm_brief_standing_render to a brief,
# bin/fm-worker-rules.sh renders it again to tell which live workers carry an
# older copy, and bin/fm-startup-memory-budget.sh measures the files.

# The code root's shared preference files, in brief order, one per line.
fm_brief_preference_files() {  # <code root>
  printf '%s\n' "$1/preferences/crew.md" "$1/preferences/workers-howto.md"
}

# The home's own brief additions, the brief's last section.
fm_brief_include_file() {  # <config dir>
  printf '%s\n' "$1/brief-include.md"
}

# Read one optional standing file into FM_BRIEF_FILE_BODY. An absent file, or
# one holding only whitespace, reads empty; a present path that is not a
# readable regular file, or text carrying its own "Delivery contract: mode="
# line (which a later scout promotion could not outrank), is refused.
fm_brief_standing_read() {  # <path>
  local path=$1
  FM_BRIEF_FILE_BODY=
  { [ -e "$path" ] || [ -L "$path" ]; } || return 0
  { [ -f "$path" ] && FM_BRIEF_FILE_BODY=$(cat "$path" 2>/dev/null); } || {
    echo "error: $path must be a readable regular file" >&2
    return 1
  }
  if printf '%s\n' "$FM_BRIEF_FILE_BODY" | grep -q '^Delivery contract: mode='; then
    echo "error: $path must not carry a 'Delivery contract: mode=' line; the delivery mode is a per-task --mode decision" >&2
    return 1
  fi
  [ -n "$(printf '%s' "$FM_BRIEF_FILE_BODY" | tr -d '[:space:]')" ] || FM_BRIEF_FILE_BODY=
}

# Push every ATX heading outside a fenced block one level down, reading fences
# as bin/fm-brief-heading-lib.sh does, so a fenced '# comment' stays verbatim.
fm_brief_shift_headings() {
  awk '
    {
      scan = $0
      spaces = 0
      while (spaces < 3 && substr(scan, 1, 1) == " ") { scan = substr(scan, 2); spaces++ }
      marker = substr(scan, 1, 1)
      marker_len = 0
      if (marker == "`" || marker == "~") {
        while (substr(scan, marker_len + 1, 1) == marker) marker_len++
      }
      if (marker_len >= 3) {
        rest = substr(scan, marker_len + 1)
        if (!fenced) {
          fenced = 1
          fence_marker = marker
          fence_len = marker_len
        } else if (marker == fence_marker && marker_len >= fence_len && rest ~ /^[[:space:]]*$/) {
          fenced = 0
        }
        print
        next
      }
      if (!fenced && substr($0, 1, 1) == "#") $0 = "#" $0
      print
    }
  '
}

# Print the standing sections exactly as a brief carries them: "# Shared
# preferences" holding the code root's preference files with their own
# headings pushed one level down, so the brief's machine-read top-level
# headings stay its own, then "# Home brief additions" holding the home's
# include verbatim, which wins where the two conflict. A section whose files
# are all absent or blank is left out, and nothing is printed when both are.
# Every file is read before anything is printed, so a refused file (see
# fm_brief_standing_read) prints nothing and returns 1.
fm_brief_standing_render() {  # <code root> <config dir>
  local preference preferences='' include
  while IFS= read -r preference; do
    fm_brief_standing_read "$preference" || return 1
    [ -z "$FM_BRIEF_FILE_BODY" ] \
      || preferences="$preferences${preferences:+$'\n\n'}$(printf '%s\n' "$FM_BRIEF_FILE_BODY" | fm_brief_shift_headings)"
  done <<EOF
$(fm_brief_preference_files "$1")
EOF
  fm_brief_standing_read "$(fm_brief_include_file "$2")" || return 1
  include=$FM_BRIEF_FILE_BODY
  [ -z "$preferences" ] || printf '\n%s\n%s\n\n%s\n' \
    '# Shared preferences' \
    "These are the captain's standing preferences for every worker; every other section of this brief takes precedence over anything here that conflicts." \
    "$preferences"
  [ -n "$include" ] || return 0
  printf '\n%s\n%s\n%s\n' \
    '# Home brief additions' \
    "These are this home's standing additions; they win over Shared preferences, and every other section of this brief takes precedence over anything here that conflicts." \
    "$include"
}
