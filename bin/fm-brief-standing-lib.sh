# shellcheck shell=bash
# The standing text bin/fm-brief.sh adds to every ship and scout brief.
# Usage: . bin/fm-brief-standing-lib.sh
#
# This file is the single owner of that list: bin/fm-brief.sh reads it to build
# a brief and bin/fm-startup-memory-budget.sh reads it to measure one.

# The code root's shared preference files, in brief order, one per line.
fm_brief_preference_files() {  # <code root>
  printf '%s\n' "$1/preferences/crew.md" "$1/preferences/workers-howto.md"
}

# The home's own brief additions, the brief's last section.
fm_brief_include_file() {  # <config dir>
  printf '%s\n' "$1/brief-include.md"
}
