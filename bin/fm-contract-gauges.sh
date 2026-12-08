#!/usr/bin/env bash
# fm-contract-gauges.sh - nightly gauges of the life archive's module
# contract, read from its git history.
#
# Usage: fm-contract-gauges.sh [--now <epoch>] [--no-write]
#
# Resolves this home (FM_HOME, else the code root) and runs
# bin/fm-contract-gauges.mjs, whose header owns the whole contract: what it
# reads, how each of the four gauges is counted, and what it writes into
# data/contract-gauges/ and the morning briefing. No model is called. Runs
# once a night as a step of bin/fm-nightly-checks.sh.
#
# Requires node and git.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME

command -v node >/dev/null 2>&1 || { echo "fm-contract-gauges: node is required" >&2; exit 1; }
exec node "$SCRIPT_DIR/fm-contract-gauges.mjs" "$@"
