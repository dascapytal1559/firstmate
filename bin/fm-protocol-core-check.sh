#!/usr/bin/env bash
# fm-protocol-core-check.sh - prove each always-loaded supervision core file
# still matches the upstream protocol file it was derived from.
#
# docs/supervision-protocols/core/*.md are fork text: the part of a harness
# protocol that a home's CLAUDE.local.md loads with every request, while the full
# protocol stays in docs/supervision-protocols/ and is no longer printed on that
# path. Each core file opens with one header line naming its source and that
# source's SHA-256 at the time the core was last reviewed:
#
#   <!-- derived-from: docs/supervision-protocols/<file>.md sha256=<64 hex> -->
#
# When upstream changes a source file, its core may be out of date. This check
# names every such core so the change is reviewed (and the core edited when the
# change matters to it) before the recorded hash is moved to the new source.
#
# Usage: fm-protocol-core-check.sh [--root <checkout>]
#   Silent with exit 0 when every core file's source matches its recorded hash.
#   Prints one PROTOCOL_CORE: line per stale, malformed, or source-less core file
#   and exits 1. --root defaults to this script's own checkout.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --root)
      [ "$#" -gt 1 ] || { echo "error: --root requires a directory" >&2; exit 2; }
      ROOT=$2
      shift 2
      ;;
    -h|--help)
      sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

sha256_of() {  # <file>
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" 2>/dev/null | awk '{ print $1 }'
  else
    sha256sum "$1" 2>/dev/null | awk '{ print $1 }'
  fi
}

CORE_DIR="$ROOT/docs/supervision-protocols/core"
rc=0
found=0
for core in "$CORE_DIR"/*.md; do
  [ -f "$core" ] || continue
  found=1
  rel=${core#"$ROOT"/}
  header=$(head -n 1 "$core")
  source=$(printf '%s\n' "$header" | sed -n 's/^<!-- derived-from: \([^ ]*\) sha256=\([0-9a-f]\{64\}\) -->$/\1/p')
  recorded=$(printf '%s\n' "$header" | sed -n 's/^<!-- derived-from: \([^ ]*\) sha256=\([0-9a-f]\{64\}\) -->$/\2/p')
  if [ -z "$source" ] || [ -z "$recorded" ]; then
    printf 'PROTOCOL_CORE: %s has no valid derived-from header on its first line\n' "$rel"
    rc=1
    continue
  fi
  case "$source" in
    /*|*..*)
      printf 'PROTOCOL_CORE: %s names a source outside the checkout (%s)\n' "$rel" "$source"
      rc=1
      continue
      ;;
  esac
  if [ ! -f "$ROOT/$source" ]; then
    printf 'PROTOCOL_CORE: %s is derived from %s, which no longer exists\n' "$rel" "$source"
    rc=1
    continue
  fi
  current=$(sha256_of "$ROOT/$source")
  if [ "$current" != "$recorded" ]; then
    printf 'PROTOCOL_CORE: %s is derived from %s, which changed (recorded %s, now %s): review the change against the core, edit the core if it matters there, then record the new hash in its first line\n' \
      "$rel" "$source" "${recorded:0:12}" "${current:0:12}"
    rc=1
  fi
done
if [ "$found" -eq 0 ]; then
  printf 'PROTOCOL_CORE: no core files found under %s\n' "${CORE_DIR#"$ROOT"/}"
  rc=1
fi
exit "$rc"
