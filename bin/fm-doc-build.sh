#!/usr/bin/env bash
# fm-doc-build.sh - build the document co-working bundles from pinned sources.
#
# Usage:
#   fm-doc-build.sh            install the pinned packages and rebuild
#   fm-doc-build.sh --check    rebuild into a temporary folder and compare
#                              with the committed bundles; exit 1 on a mismatch
#   fm-doc-build.sh --verify   compare the committed bundles with SHA256SUMS,
#                              without installing or building anything
#
# The co-working editor (bin/doc-cowork) is FirstMate's one vendored
# JavaScript bundle. Its sources are bin/doc-cowork/src, its exact package
# versions are pinned in bin/doc-cowork/package.json and package-lock.json, and
# its two outputs are committed beside them:
#   core.mjs    the document model for the server and the tests (Node ESM)
#   editor.js   the page's editor, one classic script (IIFE): a Lavish page has
#               an opaque origin, so it cannot load a module script
# SHA256SUMS records both outputs' checksums; a rebuild rewrites it.
#
# Packages install with `npm ci --ignore-scripts` into bin/doc-cowork/
# node_modules (gitignored), honoring npm's own configuration, including any
# minimum release age. Before bumping a version, run bin/fm-pkg-check.sh npm
# <package> for it and record the output with the change.
set -euo pipefail

SCRIPT_DIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DIR="$SCRIPT_DIR/doc-cowork"
OUTPUTS=(core.mjs editor.js)

usage() {
  sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'
  exit 2
}

sums() { # <folder> - print "sha256  name" for each output in <folder>
  local f
  for f in "${OUTPUTS[@]}"; do
    printf '%s  %s\n' "$(shasum -a 256 "$1/$f" | cut -d' ' -f1)" "$f"
  done
}

install_packages() {
  (cd "$DIR" && npm ci --ignore-scripts --no-audit --no-fund --loglevel=error)
}

build_into() { # <folder>
  (cd "$DIR" && FM_DOC_BUILD_OUT="$1" ./node_modules/.bin/rolldown -c rolldown.config.mjs --logLevel warn)
}

mode=${1:-build}
case "$mode" in
  build)
    install_packages
    build_into "$DIR"
    sums "$DIR" >"$DIR/SHA256SUMS"
    cat "$DIR/SHA256SUMS"
    ;;
  --verify)
    if ! diff <(sums "$DIR") "$DIR/SHA256SUMS" >/dev/null; then
      echo "fm-doc-build: the committed bundles do not match bin/doc-cowork/SHA256SUMS; rebuild with bin/fm-doc-build.sh" >&2
      exit 1
    fi
    echo "verified: $(tr '\n' ' ' <"$DIR/SHA256SUMS" | sed 's/ *$//')"
    ;;
  --check)
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/fm-doc-build.XXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    [ -x "$DIR/node_modules/.bin/rolldown" ] || install_packages
    build_into "$tmp"
    if ! diff <(sums "$tmp") <(sums "$DIR") >/dev/null; then
      echo "fm-doc-build: a fresh build differs from the committed bundles:" >&2
      diff <(sums "$tmp") <(sums "$DIR") >&2 || true
      exit 1
    fi
    echo "checked: a fresh build matches the committed bundles"
    ;;
  -h | --help) usage ;;
  *)
    echo "fm-doc-build: unknown argument $mode" >&2
    usage
    ;;
esac
