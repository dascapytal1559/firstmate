#!/usr/bin/env bash
# fm-signed-in-browser.sh - drive the captain's own signed-in Chrome for a
# one-off signed-in page, through the Playwright Extension, safely.
#
# Usage:
#   fm-signed-in-browser.sh start <task-id>
#   fm-signed-in-browser.sh call  <task-id> <tool> ['<json arguments>']
#   fm-signed-in-browser.sh tools <task-id>
#   fm-signed-in-browser.sh status <task-id>
#   fm-signed-in-browser.sh stop  <task-id>
#
# start   Checks the token, then starts this task's session: a small holder
#         process that runs the pinned Playwright MCP server with --extension
#         --background --session-name <task-id> and an output folder in the
#         task's scratch space ($FM_HOME/data/<task-id>/signed-in-browser/out),
#         and makes the session's one connect attempt, which has up to 110
#         seconds of the 120 start waits. It prints the session's first tab
#         list, or the connect error, and exits; a session whose start is gone
#         before that answer ends itself.
# call    Runs one Playwright MCP tool in the session (`tools` lists them, with
#         their arguments) and prints its text result. A snapshot is a file
#         in the output folder; the result names it.
# tools   Lists the session's tools and their arguments.
# status  Says whether the session is running and connected.
# stop    Closes every page the session opened, then ends it.
#
# config/signed-in-browser-opens, when present, holds one local date
# (YYYY-MM-DD) before which start refuses, so the route can wait for a date
# without a rule every worker has to remember; a file that is not such a date
# keeps start refused.
#
# What it guarantees, each from data/pw-extension-trial/report.md:
# - The token, config/playwright-extension-token (mode 600, one line, no `=`,
#   no white space), is checked before anything starts; a malformed or
#   readable-by-others token is refused before any connect. Its value reaches
#   only the server's environment (PLAYWRIGHT_MCP_EXTENSION_TOKEN), never a
#   command line this wrapper builds, a log, or output: every line the server
#   writes is scrubbed of it. The package itself still hands the token to
#   Chrome in its connect page's address, so Chrome's own launch command and
#   history carry it for a moment; only an upstream change can remove that.
# - One connect attempt per session. A connect error ends the session at once
#   with no further tool call, so a wrong token leaves at most one
#   "Invalid token" tab. A connection lost mid-session also ends it, with no
#   further call, because the server's next call would open a fresh connect
#   page.
# - Every page the session opened is closed before it ends: on stop, on an
#   idle session (no call running or made for FM_SIGNED_IN_BROWSER_IDLE_SECS, a whole number
#   of seconds from 1 to 2147483, default 600; any other value refuses start), on
#   SIGINT, SIGTERM or SIGHUP, and on an error inside the holder. Only a
#   connection already lost, or a SIGKILL, leaves them; the session then says
#   so.
# - browser_close is refused (in this mode it only detaches, leaving the tabs
#   open): use stop. browser_run_code_unsafe is refused too, because raw
#   Playwright code would bypass the page tracking that closes every page.
#
# Exit codes: 0 done; 1 usage or setup error; 2 the tool reported an error and
# the session goes on; 3 the session ended (connect failed or connection lost); 4 no session is running for that task.
#
# The package is @playwright/mcp, pinned in bin/signed-in-browser/package.json
# and package-lock.json and installed at first start with
# `npm ci --ignore-scripts` into bin/signed-in-browser/node_modules
# (gitignored), honoring npm's own configuration, including any minimum
# release age. Before bumping it, run bin/fm-pkg-check.sh npm @playwright/mcp.
#
# FM_HOME (default: this script's firstmate home) holds the token and the task
# scratch space. FM_SIGNED_IN_BROWSER_SERVER names another MCP server program
# in place of the package; the tests use it to run without Chrome.

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
FM_HOME=${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd -P)}
PKG_DIR="$SCRIPT_DIR/signed-in-browser"

usage() {
  sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "${BASH_SOURCE[0]}"
}

case "${1:-}" in
  -h|--help|help) usage; exit 0 ;;
  start|call|tools|status|stop) ;;
  *) usage >&2; exit 1 ;;
esac

if ! command -v node >/dev/null 2>&1; then
  echo "fm-signed-in-browser: node is not on PATH" >&2
  exit 1
fi

# The pinned server, installed once under a lock so two first starts cannot
# race the same node_modules.
ensure_package() {
  local want have bin lock waited=0
  bin="$PKG_DIR/node_modules/.bin/playwright-mcp"
  want=$(node -p 'require(process.argv[1]).dependencies["@playwright/mcp"]' "$PKG_DIR/package.json")
  have=$(node -p 'try { require(process.argv[1]).version } catch { "" }' "$PKG_DIR/node_modules/@playwright/mcp/package.json" 2>/dev/null || true)
  if [ "$have" != "$want" ] || [ ! -x "$bin" ]; then
    lock="$PKG_DIR/.install.lock"
    until mkdir "$lock" 2>/dev/null; do
      if [ "$waited" -ge 300 ]; then
        echo "fm-signed-in-browser: another install has held $lock for 5 minutes; remove it if no install is running" >&2
        exit 1
      fi
      sleep 1
      waited=$((waited + 1))
    done
    trap 'rmdir "$lock" 2>/dev/null || true' EXIT
    have=$(node -p 'try { require(process.argv[1]).version } catch { "" }' "$PKG_DIR/node_modules/@playwright/mcp/package.json" 2>/dev/null || true)
    if [ "$have" != "$want" ] || [ ! -x "$bin" ]; then
      echo "fm-signed-in-browser: installing @playwright/mcp $want" >&2
      if ! (cd "$PKG_DIR" && npm ci --ignore-scripts --no-audit --no-fund --loglevel=error) >&2; then
        echo "fm-signed-in-browser: npm ci could not install @playwright/mcp $want into $PKG_DIR; nothing started" >&2
        exit 1
      fi
      have=$(node -p 'try { require(process.argv[1]).version } catch { "" }' "$PKG_DIR/node_modules/@playwright/mcp/package.json" 2>/dev/null || true)
      if [ "$have" != "$want" ] || [ ! -x "$bin" ]; then
        echo "fm-signed-in-browser: after npm ci, @playwright/mcp is ${have:-missing} (want $want) and $bin is not a program; nothing started" >&2
        exit 1
      fi
    fi
    rmdir "$lock" 2>/dev/null || true
    trap - EXIT
  fi
  printf '%s\n' "$bin"
}

if [ "$1" = start ] && [ -z "${FM_SIGNED_IN_BROWSER_SERVER:-}" ]; then
  FM_SIGNED_IN_BROWSER_SERVER=$(ensure_package)
fi

export FM_HOME
export FM_SIGNED_IN_BROWSER_SERVER="${FM_SIGNED_IN_BROWSER_SERVER:-}"
exec node "$SCRIPT_DIR/fm-signed-in-browser.mjs" "$@"
