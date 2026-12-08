#!/usr/bin/env bash
# fm-doc.sh - write one Markdown document together in a Lavish page: open,
# read, propose, writing, close, list, stop. bin/fm-doc.mjs's header owns the
# command contract; this wrapper only finds node and that file.
set -euo pipefail
self=${BASH_SOURCE[0]}
self=$(readlink -f "$self" 2>/dev/null || printf '%s' "$self")
SCRIPT_DIR=$(cd -P "$(dirname "$self")" && pwd)
command -v node >/dev/null 2>&1 || { echo "fm-doc: node is required" >&2; exit 1; }
exec node "$SCRIPT_DIR/fm-doc.mjs" "$@"
