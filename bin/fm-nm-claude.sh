#!/usr/bin/env bash
# fm-nm-claude.sh - the claude launcher for no-mistakes review runs: each run
# runs claude on the most under-paced Claude account where a review fits.
#
# Usage, as no-mistakes' agent_path_override.claude:
#   fm-nm-claude.sh [claude args...]
#
# It asks `bin/fm-size.sh pipeline` which account's launcher to run, then execs
# that launcher (the account's pipeline_launcher in config/worker-sizing.json)
# with its arguments untouched, so its exit status is the agent's own.
# fm-size.sh owns the pick: the run is read from the folder the daemon starts
# the agent in, the run's first claude start sizes the job and records the
# pick, and every later start of that run gets the same account, so a run
# never splits across accounts mid-way; it also owns every fallback.
#
# It never stops an agent and prints nothing of its own: when no launcher can
# be named at all (no sizing file, no account naming a pipeline_launcher and
# no earlier pick), or the named one is not executable or is this script, it
# runs `claude` from PATH through bin/fm-nm-agent-env.sh, as a launcher would.
# The pick is made in this script's own home, whatever FM_HOME the daemon
# passed down.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
launcher=$(FM_HOME="$(cd "$SCRIPT_DIR/.." && pwd)" "$SCRIPT_DIR/fm-size.sh" pipeline 2>/dev/null </dev/null) || launcher=
# A pipeline_launcher naming this script would start it again, without end.
if [ -n "$launcher" ] && [ -x "$launcher" ] && [ "$(basename "$launcher")" != fm-nm-claude.sh ]; then
  exec "$launcher" "$@"
fi
exec "$SCRIPT_DIR/fm-nm-agent-env.sh" claude "$@"
