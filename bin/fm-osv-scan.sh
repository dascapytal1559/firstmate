#!/usr/bin/env bash
# fm-osv-scan.sh - nightly OSV-Scanner pass over every registered project's
# lockfiles. One step of bin/fm-nightly-checks.sh.
#
# Usage: fm-osv-scan.sh [--no-write]
#
# Projects are the entries of <data>/projects.md (the registry format
# bin/fm-project-mode.sh documents), each scanned in its clone under
# <FM_HOME>/projects/<name> (FM_PROJECTS_OVERRIDE moves that folder; <data> is
# FM_DATA_OVERRIDE, else <FM_HOME>/data); an entry named like the home's own
# folder, with no clone there, is the home's own repository. An entry whose
# description starts with "RETIRED" is skipped. A registered project with no
# clone is reported.
#
# What is scanned: the lockfiles the clone tracks in git - package-lock.json,
# pnpm-lock.yaml, yarn.lock, bun.lock, uv.lock, poetry.lock, Pipfile.lock,
# requirements*.txt, Cargo.lock, go.mod, Gemfile.lock, composer.lock and
# Package.resolved - leaving out any under a folder whose name starts with a
# dot, which holds vendored copies and tooling rather than the project's own
# dependencies. Only the versions a file lists are checked (osv-scanner
# --no-resolve), so an unpinned requirements line is never guessed at: a
# PyPI package from a requirements file counts only when that file, or a file
# it includes with -r or -c, pins it exactly. osv-scanner reads the packages of
# a file included with -r but not those of a -c or --constraint file, so a
# package pinned only in a constraints file is not scanned.
# osv-scanner sends package names and versions to api.osv.dev, whose database
# includes the OpenSSF malicious-packages list.
#
# Exceptions: a project's own osv-scanner.toml never silences a finding.
# osv-scanner reads that file beside each lockfile by default, so a project
# could hide a finding from this scan; every run therefore passes --config,
# which replaces the per-folder lookup, naming the home's own exception list,
# <config>/osv-scanner.toml (<config> is FM_CONFIG_OVERRIDE, else
# <FM_HOME>/config), or an empty file when the home has none. That list is
# osv-scanner's own format ([[IgnoredVulns]] with id and optional ignoreUntil,
# or [[PackageOverrides]]), applies to every project, and records the captain's
# word in each entry's reason: his words and the date he gave them, for
# example reason = "8 Dec 2026, captain: 'ignore it until the fix ships'". An
# entry with no reason, or an empty one, is not his word: the whole scan stops
# and is reported as failed rather than run with an unapproved exception. So
# does the inline form (IgnoredVulns = [...] or PackageOverrides = [...]),
# which osv-scanner reads the same way but which carries no entry of its own
# to hold the reason: every exception is its own [[...]] entry.
#
# What it writes, for each package version with findings not logged before:
#   - one security-log row (bin/fm-security-log-lib.sh), kind "malware" when
#     any finding is a MAL- entry and "advisory" otherwise, naming
#     "<project>: <ecosystem> <name>@<version>" and the new ids. Ids already in
#     a row for that same project and package version are not logged again, so
#     a later advisory for it adds a row with just the new ids, and a logged
#     advisory OSV later marks with a MAL- id is logged again as malware;
#   - <data>/morning/<local date>.md, the morning briefing, under a
#     "## Dependency scan" heading: one line counting the night's new rows
#     (malware first, by project), and one line per project that could not be
#     scanned, each written once per date.
# A night with nothing new and nothing failed writes nothing and prints one
# summary line. --no-write prints the rows and lines it would write instead.
#
# Requires osv-scanner (Homebrew), git and jq. No model is called.
#
# Exit status: 0 when every project was scanned, 1 when any could not be
# (or osv-scanner is missing), 2 on a usage error.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
PROJECTS="${FM_PROJECTS_OVERRIDE:-$FM_HOME/projects}"
# shellcheck source=bin/fm-security-log-lib.sh
. "$SCRIPT_DIR/fm-security-log-lib.sh"

write=1
case "${1:-}" in
  '') ;;
  --no-write) write=0; [ $# -eq 1 ] || { echo "fm-osv-scan: takes at most --no-write" >&2; exit 2; } ;;
  -h|--help) sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"; exit 0 ;;
  *) echo "fm-osv-scan: unknown argument '$1'" >&2; exit 2 ;;
esac

today=$(date +%F)
BRIEFING="$DATA/morning/$today.md"
DOT_PATH='(^|/)\.'
LOCKFILES='(^|/)(package-lock\.json|pnpm-lock\.yaml|yarn\.lock|bun\.lock|uv\.lock|poetry\.lock|Pipfile\.lock|requirements[^/]*\.txt|Cargo\.lock|go\.mod|Gemfile\.lock|composer\.lock|Package\.resolved)$'

failures=()
new_rows=()   # "<kind>\t<project>\t<what>\t<ids>"

fail() { failures+=("$1: $2"); echo "fm-osv-scan: $1: $2" >&2; }

briefing_line() { fm_security_briefing_line "$BRIEFING" '## Dependency scan' "$1"; }

# requirement_pins <repo path> <file>: each exact "name==version" line of
# <file> and of every file it includes (-r, --requirement, -c, --constraint,
# relative to the including file), as "<repo path>\t<name>\t<version>";
# osv-scanner reports an included file's packages under the top file.
requirement_pins() {
  local top=$1 file=$2 inc
  case "$PIN_VISITED" in *$'\n'"$file"$'\n'*) return 0 ;; esac
  PIN_VISITED="$PIN_VISITED$file"$'\n'
  [ -f "$file" ] || return 0
  awk -v path="$top" '{
      line = $0; sub(/#.*/, "", line); sub(/[ \t]+--.*/, "", line); sub(/\\[ \t\r]*$/, "", line); gsub(/[ \t\r]/, "", line); sub(/;.*/, "", line); sub(/\[.*\]/, "", line)
      if (line !~ /^[A-Za-z0-9][A-Za-z0-9._-]*===?[^=<>!~,*]+$/) next
      name = line; sub(/=.*/, "", name); name = tolower(name); gsub(/[-_.]+/, "-", name)
      ver = line; sub(/^[^=]*===?/, "", ver)
      print path "\t" name "\t" ver
    }' "$file"
  while IFS= read -r inc; do
    [ -n "$inc" ] || continue
    case "$inc" in /*) ;; *) inc="${file%/*}/$inc" ;; esac
    inc="$(cd "${inc%/*}" 2>/dev/null && pwd -P)/${inc##*/}" || continue
    requirement_pins "$top" "$inc"
  done < <(awk '{
      line = $0; sub(/(^|[ \t])#.*/, "", line); sub(/^[ \t]+/, "", line); sub(/[ \t\r]+$/, "", line)
      if (match(line, /^--(requirement|constraint)[ \t=]+/) || match(line, /^-[rc][ \t]*/)) {
        f = substr(line, RLENGTH + 1); sub(/[ \t].*/, "", f); if (f != "") print f
      }
    }' "$file")
}

if [ ! -f "$DATA/projects.md" ]; then
  echo "fm-osv-scan: no project registry at $DATA/projects.md; nothing to scan"
  exit 0
fi
if ! command -v osv-scanner >/dev/null 2>&1; then
  fail all "osv-scanner is not on PATH"
fi
command -v jq >/dev/null 2>&1 || fail all "jq is not on PATH"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-osv-scan.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

# The exception list every project is scanned with (header, "Exceptions").
EXCEPTIONS="$CONFIG/osv-scanner.toml"
if [ -f "$EXCEPTIONS" ]; then
  unapproved=$(awk '
    function close_entry() { if (open && !reason) print header; open = 0 }
    tolower($0) ~ /^[ \t]*["\047]?(ignoredvulns|packageoverrides)["\047]?[ \t]*=/ { line = $0; sub(/^[ \t]+/, "", line); print line; exit }
    /^[ \t]*\[/ {
      name = tolower($0); gsub(/[][ \t"\047]/, "", name); sub(/#.*/, "", name)
      if (open && $0 ~ /^[ \t]*\[[^[]/ && index(name, kind ".") == 1) { nested = 1; next }
      close_entry(); header = $0; sub(/^[ \t]+/, "", header); kind = name; open = 1; reason = 0; nested = 0; next
    }
    !nested && (/^[ \t]*reason[ \t]*=[ \t]*"[^"]*[^" \t][^"]*"/ || /^[ \t]*reason[ \t]*=[ \t]*\047[^\047]*[^\047 \t][^\047]*\047/) { reason = 1 }
    END { close_entry() }' "$EXCEPTIONS" | head -n 1)
  [ -z "$unapproved" ] || fail all "$EXCEPTIONS has an exception ($unapproved) with no reason recording the captain's word in its own [[IgnoredVulns]] or [[PackageOverrides]] entry"
else
  EXCEPTIONS="$WORK/no-exceptions.toml"
  : > "$EXCEPTIONS"
fi

# Registry entries: "<name>\t<description>", names as fm-project-mode.sh reads them.
awk '
  /^- / {
    rest = substr($0, 3)
    b = index(rest, " ["); d = index(rest, " - ")
    cut = (b && (!d || b < d)) ? b : d
    if (!cut) next
    name = substr(rest, 1, cut - 1)
    desc = rest
    if (cut == b) { e = index(rest, "] - "); desc = e ? substr(rest, e + 4) : "" }
    else desc = substr(rest, d + 3)
    print name "\t" desc
  }' "$DATA/projects.md" > "$WORK/registry.tsv"

scanned=0
if [ ${#failures[@]} -eq 0 ]; then
  while IFS=$'\t' read -r project desc; do
    case "$desc" in RETIRED*) continue ;; esac
    clone="$PROJECTS/$project"
    if [ ! -d "$clone" ] && [ "$project" = "${FM_HOME##*/}" ] && [ -e "$FM_HOME/.git" ]; then
      clone=$FM_HOME   # this home's own repository is registered under its folder name
    fi
    if [ ! -d "$clone" ]; then
      fail "$project" "registered, but there is no clone at $clone"
      continue
    fi
    if ! git -C "$clone" ls-files -z > "$WORK/$project.files" 2>/dev/null; then
      fail "$project" "the clone is not a git repository"
      continue
    fi
    args=()
    : > "$WORK/$project.pins"
    while IFS= read -r -d '' f; do
      [[ "$f" =~ $LOCKFILES ]] || continue
      [[ "$f" =~ $DOT_PATH ]] && continue
      args+=(-L "$clone/$f")
      case "${f##*/}" in
        requirements*.txt)
          PIN_VISITED=$'\n'
          requirement_pins "$f" "$(cd "$(dirname "$clone/$f")" && pwd -P)/${f##*/}" >> "$WORK/$project.pins"
          ;;
      esac
    done < "$WORK/$project.files"
    [ ${#args[@]} -gt 0 ] || continue
    out="$WORK/$project.json"
    osv-scanner scan source --no-resolve --format json --config "$EXCEPTIONS" "${args[@]}" > "$out" 2> "$WORK/$project.err"
    status=$?
    case "$status" in
      0|1) ;;
      128) continue ;;   # the lockfiles list no packages
      *)
        fail "$project" "osv-scanner exited $status: $(grep -v -E '^(Starting|End status|Scanned)' "$WORK/$project.err" | tail -1)"
        continue
        ;;
    esac
    if ! jq -e '.results' "$out" >/dev/null 2>&1; then
      fail "$project" "osv-scanner gave no readable report"
      continue
    fi
    scanned=$((scanned + 1))
    # One line per package version: ecosystem, name, version, findings. A
    # finding is one group of aliases for the same issue, written "id/alias".
    # A PyPI package read from a requirements file counts only when that file
    # pins it exactly, since osv-scanner reads a ranged line as its bound.
    # shellcheck disable=SC2016  # jq program.
    jq -r --rawfile pins "$WORK/$project.pins" '
           def norm: ascii_downcase | gsub("[-_.]+"; "-");
           ($pins | split("\n") | map(select(. != "") | split("\t"))) as $exact
           | [.results[]? | (.source.path // "") as $src | .packages[]? | select((.groups // []) | length > 0)
            | select(($src | test("(^|/)requirements[^/]*\\.txt$") | not) or .package.ecosystem != "PyPI"
                     or ((.package.name | norm) as $n | .package.version as $v
                         | any($exact[]; . as $p | ($src | endswith("/" + $p[0])) and $p[1] == $n and $p[2] == $v)))
            | {e: .package.ecosystem, n: .package.name, v: .package.version,
               ids: [.groups[].ids | sort | join("/")]}]
           | group_by([.e, .n, .v])[]
           | "\(.[0].e)\t\(.[0].n)\t\(.[0].v)\t\([.[].ids[]] | unique | join(" "))"' "$out" \
      > "$WORK/$project.hits"
    while IFS=$'\t' read -r eco pkg ver ids; do
      [ -n "$pkg" ] || continue
      what="$project: $eco $pkg@$ver"
      # Ids end at "/", "," or " |" in a logged row; a finding is old when any
      # of its aliases is already logged for this package version, or, when it
      # carries a MAL- id, any of its MAL- ids, so an advisory OSV later marks
      # as malware is logged again as malware.
      seen=$(fm_security_log_rows_containing "| $what |" | tr '/,|' '   ')
      fresh=()
      for finding in $ids; do
        old=0 check=
        for id in ${finding//\// }; do
          case "$id" in MAL-*) check="$check $id" ;; esac
        done
        [ -n "$check" ] || check=${finding//\// }
        for id in $check; do
          case " $seen " in *" $id "*) old=1 ;; esac
        done
        [ "$old" = 1 ] || fresh+=("$finding")
      done
      [ ${#fresh[@]} -gt 0 ] || continue
      kind=advisory
      case " ${fresh[*]}" in *" MAL-"*|*"/MAL-"*) kind=malware ;; esac
      new_rows+=("$kind"$'\t'"$project"$'\t'"$what"$'\t'"${fresh[*]}")
    done < "$WORK/$project.hits"
  done < "$WORK/registry.tsv"
fi

status=0
[ ${#failures[@]} -eq 0 ] || status=1

if [ ${#new_rows[@]} -eq 0 ] && [ ${#failures[@]} -eq 0 ]; then
  echo "fm-osv-scan: $scanned projects scanned, nothing new"
  exit 0
fi

summary=
if [ ${#new_rows[@]} -gt 0 ]; then
  summary=$(printf '%s\n' "${new_rows[@]}" | awk -F'\t' '
    { n[$1]++; p[$1 "\t" $2]++; if (!(($1 "\t" $2) in seen)) { seen[$1 "\t" $2] = 1; order[$1] = order[$1] (order[$1] == "" ? "" : ", ") $2 } }
    END {
      out = ""
      if (n["malware"]) out = "MALWARE in " n["malware"] " package versions (" order["malware"] ")"
      if (n["advisory"]) out = out (out == "" ? "" : "; ") n["advisory"] " package versions with new advisories (" order["advisory"] ")"
      print out
    }')
  summary="- **Dependency scan:** $summary; rows in data/security/log.md."
fi

if [ "$write" = 0 ]; then
  for row in ${new_rows[@]+"${new_rows[@]}"}; do
    IFS=$'\t' read -r kind _ what ids <<<"$row"
    echo "would log: $kind | $what | nightly OSV scan: $ids"
  done
  [ -z "$summary" ] || echo "would brief: $summary"
  for f in ${failures[@]+"${failures[@]}"}; do echo "would brief: - **Dependency scan failed for ${f%%:*}:** ${f#*: }"; done
  exit "$status"
fi

for row in ${new_rows[@]+"${new_rows[@]}"}; do
  IFS=$'\t' read -r kind _ what ids <<<"$row"
  if ! fm_security_log_append "$kind" "$what" "nightly OSV scan: ${ids// /, }" open; then
    fail log "could not write the security log ($(fm_security_log_path))"
    status=1
    break
  fi
done
[ -z "$summary" ] || briefing_line "$summary" || status=1
for f in ${failures[@]+"${failures[@]}"}; do
  briefing_line "- **Dependency scan failed for ${f%%:*}:** ${f#*: }" || status=1
done
echo "fm-osv-scan: $scanned projects scanned, ${#new_rows[@]} new rows, ${#failures[@]} failures"
exit "$status"
