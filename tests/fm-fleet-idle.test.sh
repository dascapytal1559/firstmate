#!/usr/bin/env bash
# Behavior tests for bin/fm-fleet-idle.sh, the "is any direct report mid-turn"
# condition. Each case builds a hermetic home with task records and drives the
# check through its executable, with tmux and ps faked on PATH so the endpoint
# probe and the busy contract run their real code against a known pane.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP_ROOT=$(fm_test_tmproot fm-fleet-idle-tests)
IDLE="$ROOT/bin/fm-fleet-idle.sh"
EV="$ROOT/bin/fm-busy-event.sh"

# A fake tmux whose session "fmidle" holds the windows named in
# FAKE_TMUX_WINDOWS (space-separated), each with one foreground process,
# FAKE_PANE_PID (4242 unless a case says otherwise) named FAKE_PANE_COMM
# (claude unless a case says otherwise), which is also the pane's root.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/tmux" <<'SH'
#!/usr/bin/env bash
case "${1-}" in
  list-windows)
    for w in ${FAKE_TMUX_WINDOWS-}; do printf '%s\n' "$w"; done
    exit 0 ;;
  display-message)
    case "$*" in
      *pane_tty*) printf '%s\n' /dev/ttysfake; exit 0 ;;
      *pane_pid*) printf '%s\n' "${FAKE_PANE_PID:-4242}"; exit 0 ;;
    esac
    exit 0 ;;
  capture-pane) exit 0 ;;
esac
exit 1
SH
cat > "$FAKEBIN/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"-t ttysfake"*) p=${FAKE_PANE_PID:-4242}; printf '%s %s %s %s\n' "$p" "$p" "$p" "${FAKE_PANE_COMM:-claude}"; exit 0 ;;
  *"args="*) printf '%s\n' "${FAKE_PANE_COMM:-claude}"; exit 0 ;;
esac
PATH=/usr/bin:/bin exec ps "$@"
SH
chmod +x "$FAKEBIN/tmux" "$FAKEBIN/ps"

new_home() {  # <name>
  local h="$TMP_ROOT/$1"
  mkdir -p "$h/state"
  printf '%s\n' "$h"
}

add_task() {  # <home> <id> <kind> [extra meta line]
  local h=$1 id=$2 kind=$3
  {
    printf 'backend=tmux\nwindow=fmidle:fm-%s\nharness=claude\nkind=%s\n' "$id" "$kind"
    [ -z "${4-}" ] || printf '%s\n' "$4"
  } > "$h/state/$id.meta"
}

busy() {  # <home> <id> <busy|idle>
  local gen
  gen=$("$EV" arm "$1/state" "$2") || fail "cannot arm the busy record for $2"
  [ "$3" = busy ] && return 0
  "$EV" apply "$1/state" "$2" "$3" --gen "$gen" --source claude-hook --event Stop >/dev/null \
    || fail "cannot apply $3 for $2"
}

export FAKE_TMUX_WINDOWS='fm-w1 fm-w2 fm-s1 fm-sm1 fm-sm2 fm-sm3 fm-sm4'

idle_rc() {  # <home> -> exit code of the check, output in $OUT
  OUT=$(PATH="$FAKEBIN:$PATH" FM_HOME="$1" bash "$IDLE" 2>&1)
}

assert_rc() {  # <actual> <expected> <message>
  [ "$1" = "$2" ] || fail "$3 (exit $1, expected $2): ${OUT-}"
}

H=$(new_home empty)
idle_rc "$H"; rc=$?
assert_rc "$rc" 0 "a home with no direct reports is idle"
assert_contains "$OUT" "idle:" "the idle verdict is reported"
pass "an empty fleet is idle"

H=$(new_home one-busy)
add_task "$H" w1 ship; busy "$H" w1 busy
add_task "$H" w2 ship; busy "$H" w2 idle
idle_rc "$H"; rc=$?
assert_rc "$rc" 1 "one busy worker keeps the fleet active"
assert_contains "$OUT" "active: w1" "the busy worker is named"
case "$OUT" in *"active: w2"*) fail "an idle worker must not be named active: $OUT" ;; esac
pass "a busy worker keeps the fleet active and an idle one does not"

H=$(new_home all-idle)
add_task "$H" w1 ship; busy "$H" w1 idle
add_task "$H" s1 scout; busy "$H" s1 idle
idle_rc "$H"; rc=$?
assert_rc "$rc" 0 "idle workers and scouts leave the fleet idle"
pass "a fleet of idle workers is idle"

H=$(new_home unreadable)
add_task "$H" w1 ship
idle_rc "$H"; rc=$?
assert_rc "$rc" 1 "a worker with no readable busy state counts as active"
assert_contains "$OUT" "state unreadable" "the unreadable state is named"
pass "an unreadable worker counts as active"

H=$(new_home no-endpoint)
printf 'backend=tmux\nharness=claude\nkind=ship\n' > "$H/state/w1.meta"
idle_rc "$H"; rc=$?
assert_rc "$rc" 1 "a worker with no recorded endpoint counts as active"
pass "a worker with no endpoint counts as active"

H=$(new_home gone)
add_task "$H" w1 ship; busy "$H" w1 busy
OUT=$(PATH="$FAKEBIN:$PATH" FAKE_TMUX_WINDOWS='' FM_HOME="$H" bash "$IDLE" 2>&1); rc=$?
assert_rc "$rc" 0 "a worker whose endpoint is gone has no session and does not count"
pass "a gone endpoint does not block idle, even with a stale busy record"

H=$(new_home secondmates)
add_task "$H" sm1 secondmate
add_task "$H" sm2 secondmate; busy "$H" sm2 idle
add_task "$H" sm3 secondmate "remote_host=example-host"
idle_rc "$H"; rc=$?
assert_rc "$rc" 0 "idle, unreadable, and remote secondmates do not count"
add_task "$H" sm4 secondmate; busy "$H" sm4 busy
idle_rc "$H"; rc=$?
assert_rc "$rc" 1 "a secondmate inside a turn counts as active"
assert_contains "$OUT" "active: sm4" "the busy secondmate is named"
pass "secondmates count only on an exact busy verdict"

# A worker whose session is idle but whose own work still runs in its
# worktree counts as active; its agent and the agent's parent shell do not.
# Each process gets its own process group, as a real background job and a
# real agent session would.
in_group() {  # <dir> <argv>...: start argv in <dir> as a new process group, print its pid
  local dir=$1
  shift
  ( cd "$dir" && exec perl -e 'setpgrp(0, 0); exec @ARGV or die' "$@" ) >/dev/null 2>&1 &
  printf '%s\n' "$!"
}
wait_cwd() {  # <pid> <dir>: wait until the process has started in <dir>
  for _ in $(seq 1 50); do
    lsof -a -p "$1" -d cwd -Fn 2>/dev/null | grep -qx "n$2" && return 0
    [ -d "/proc/$1" ] && [ "$(readlink "/proc/$1/cwd")" = "$2" ] && return 0
    sleep 0.1
  done
  return 1
}
H=$(new_home running-work)
WT=$(mkdir -p "$TMP_ROOT/wt1/sub" && cd -P "$TMP_ROOT/wt1" && pwd)
add_task "$H" w1 ship "worktree=$WT"; busy "$H" w1 idle
mkdir -p "$TMP_ROOT/agentbin"
# A symlink, not a copy: macOS kills a copied system binary, and both macOS
# and Linux name the process after the path it was started by.
ln -s "$(command -v sleep)" "$TMP_ROOT/agentbin/claude"
AGENT_PID=$(in_group "$WT" bash -c "\"$TMP_ROOT/agentbin/claude\" 60; true")
wait_cwd "$AGENT_PID" "$WT" || fail "the agent fixture never started"
sleep 0.3
idle_rc "$H"; rc=$?
assert_rc "$rc" 0 "an idle worker's own agent and its parent shell are not running work"
JOB_PID=$(in_group "$WT/sub" sleep 60)
wait_cwd "$JOB_PID" "$WT/sub" || fail "the background job fixture never started"
idle_rc "$H"; rc=$?
assert_rc "$rc" 1 "an idle worker with its own background job still running is active"
assert_contains "$OUT" "active: w1 - its own work is still running" "the running work is named"
kill "$JOB_PID" 2>/dev/null; wait "$JOB_PID" 2>/dev/null
idle_rc "$H"; rc=$?
assert_rc "$rc" 0 "once the background job ends the worker is idle again"
fm_test_kill_children "$AGENT_PID"; kill "$AGENT_PID" 2>/dev/null; wait "$AGENT_PID" 2>/dev/null
pass "an idle worker counts while its own work runs in its worktree, never for its agent"

# A harness starts each stdio MCP server its configuration declares as its own
# direct child, working in the worker's worktree; Codex starts them from one
# app-server outside every worktree. Each runs here in its own process group,
# as Codex's do, so the agent's group does not cover it. Such a server is part
# of the agent and does not keep an idle worker active; a background command
# the agent started the same way - a direct child, as a shell's exec of a lone
# command leaves it - still does, and so does the same server once no
# configuration the agent loaded declares it.
child_with_args() {  # <parent-pid> <args>: wait for that parent's child running exactly <args>, print its pid
  local pid
  for _ in $(seq 1 50); do
    pid=$(ps -axo pid=,ppid=,args= | awk -v p="$1" -v a="$2" '
      { pid = $1; ppid = $2; sub(/^[ ]*[0-9]+[ ]+[0-9]+[ ]+/, "") }
      ppid == p && $0 == a { print pid; exit }')
    [ -z "$pid" ] || { printf '%s\n' "$pid"; return 0; }
    sleep 0.1
  done
  return 1
}
if ! command -v python3 >/dev/null 2>&1; then
  pass "an agent's own MCP servers do not hold an idle worker active (skipped: no python3)"
else
  mkdir -p "$TMP_ROOT/shellbin" "$TMP_ROOT/mcp-claude"
  # The agents are shells under a harness name, so they can start children.
  ln -s "$(command -v bash)" "$TMP_ROOT/shellbin/claude"
  ln -s "$(command -v bash)" "$TMP_ROOT/shellbin/codex"
  MCP=$(fm_agent_standin "$TMP_ROOT/mcpbin") || fail "no long-running stand-in survives a foreign name here"
  H=$(new_home mcp-claude)
  WT4=$(mkdir -p "$TMP_ROOT/wt4" && cd -P "$TMP_ROOT/wt4" && pwd)
  add_task "$H" w1 ship "worktree=$WT4"; busy "$H" w1 idle
  printf '{"mcpServers":{"fixture":{"command":"%s","args":["60"]}}}\n' "$MCP" > "$TMP_ROOT/mcp-claude/.claude.json"
  mkfifo "$TMP_ROOT/mcp-go"
  # shellcheck disable=SC2016 # the agent's shell expands its own parameters
  AGENT_PID=$(in_group "$WT4" env CLAUDE_CONFIG_DIR="$TMP_ROOT/mcp-claude" "$TMP_ROOT/shellbin/claude" -c '
    perl -e "setpgrp(0, 0); exec @ARGV or die" "$1" 60 &
    read -r _ < "$2"
    perl -e "setpgrp(0, 0); exec @ARGV or die" sleep 61 &
    wait' _ "$MCP" "$TMP_ROOT/mcp-go")
  SERVER_PID=$(child_with_args "$AGENT_PID" "$MCP 60") || fail "the Claude MCP server fixture never started"
  wait_cwd "$SERVER_PID" "$WT4" || fail "the Claude MCP server fixture never reached the worktree"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "an idle Claude worker's configured MCP server is not running work"
  mv "$TMP_ROOT/mcp-claude/.claude.json" "$TMP_ROOT/mcp-claude/.claude.json.off"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "a server no loaded configuration declares still counts"
  assert_contains "$OUT" "(pid $SERVER_PID " "the undeclared server is named"
  # A project .mcp.json server counts as the agent's own only when Claude
  # would start it: approved, and disabled nowhere.
  printf '{"mcpServers":{"fixture":{"command":"%s","args":["60"]}}}\n' "$MCP" > "$WT4/.mcp.json"
  printf '{}\n' > "$TMP_ROOT/mcp-claude/.claude.json"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "a project .mcp.json server nothing approved still counts"
  jq -n --arg wt "$WT4" '{projects: {($wt): {enabledMcpjsonServers: ["fixture"]}}}' > "$TMP_ROOT/mcp-claude/.claude.json"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "an approved project .mcp.json server is the agent's own"
  jq -n --arg wt "$WT4" '{projects: {($wt): {enabledMcpjsonServers: ["fixture"], disabledMcpServers: ["fixture"]}}}' > "$TMP_ROOT/mcp-claude/.claude.json"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "a disabled project .mcp.json server still counts"
  rm -f "$WT4/.mcp.json"
  mv "$TMP_ROOT/mcp-claude/.claude.json.off" "$TMP_ROOT/mcp-claude/.claude.json"
  printf 'go\n' > "$TMP_ROOT/mcp-go"
  WORK_PID=$(child_with_args "$AGENT_PID" "sleep 61") || fail "the background command fixture never started"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "an idle Claude worker's background command still counts"
  assert_contains "$OUT" "active: w1 - its own work is still running (pid $WORK_PID " "the command, not the server, is named"
  kill "$SERVER_PID" "$WORK_PID" "$AGENT_PID" 2>/dev/null; wait "$AGENT_PID" 2>/dev/null
  pass "an idle Claude worker's configured MCP server does not hold it active, its background command does"

  if ! python3 -c 'import tomllib' 2>/dev/null; then
    pass "a Codex agent's MCP servers do not hold its idle workers active (skipped: python3 has no tomllib)"
  else
    mkdir -p "$TMP_ROOT/mcp-codex"
    H=$(new_home mcp-codex)
    WT5=$(mkdir -p "$TMP_ROOT/wt5" && cd -P "$TMP_ROOT/wt5" && pwd)
    add_task "$H" w1 ship "worktree=$WT5"; busy "$H" w1 idle
    printf '[mcp_servers.fixture]\ncommand = "%s"\nargs = ["60"]\n' "$MCP" > "$TMP_ROOT/mcp-codex/config.toml"
    # The agent works outside the worktree, as Codex's shared app-server does;
    # the second server comes from -c overrides on its command line.
    # shellcheck disable=SC2016 # the agent's shell expands its own parameters
    AGENT_PID=$(in_group "$TMP_ROOT/mcp-codex" env CODEX_HOME="$TMP_ROOT/mcp-codex" "$TMP_ROOT/shellbin/codex" -c '
      for a in 60 62; do (cd "$1" && exec perl -e "setpgrp(0, 0); exec @ARGV or die" "$2" "$a") & done
      wait' _ "$WT5" "$MCP" -c "mcp_servers.extra.command=\"$MCP\"" -c 'mcp_servers.extra.args=["62"]')
    SERVER_PID=$(child_with_args "$AGENT_PID" "$MCP 60") || fail "the Codex MCP server fixture never started"
    EXTRA_PID=$(child_with_args "$AGENT_PID" "$MCP 62") || fail "the Codex override server fixture never started"
    wait_cwd "$SERVER_PID" "$WT5" || fail "the Codex MCP server fixture never reached the worktree"
    wait_cwd "$EXTRA_PID" "$WT5" || fail "the Codex override server fixture never reached the worktree"
    idle_rc "$H"; rc=$?
    assert_rc "$rc" 0 "an idle Codex worker's configured MCP servers are not running work"
    mv "$TMP_ROOT/mcp-codex/config.toml" "$TMP_ROOT/mcp-codex/config.toml.off"
    idle_rc "$H"; rc=$?
    assert_rc "$rc" 1 "a server no loaded configuration declares still counts"
    assert_contains "$OUT" "(pid $SERVER_PID " "the undeclared server is named"
    kill "$SERVER_PID" "$EXTRA_PID" "$AGENT_PID" 2>/dev/null; wait "$AGENT_PID" 2>/dev/null
    pass "an idle Codex worker's MCP servers, started from outside its worktree, do not hold it active"
  fi

  # T3 Code declares its own MCP bridge to an ACP agent such as Antigravity in
  # the session it opens: T3's executable, its script, then acp-mcp-bridge.
  # The same command under another executable is not T3's bridge.
  if [ -L "$MCP" ]; then
    pass "T3's ACP bridge does not hold an idle Antigravity worker active (skipped: no C compiler for an argument-blind stand-in)"
  else
    ln -s "$(command -v bash)" "$TMP_ROOT/shellbin/antigravity"
    mkdir -p "$TMP_ROOT/t3app"
    APP=$(cd -P "$TMP_ROOT/t3app" && pwd)
    : > "$APP/bin.mjs"
    OTHER=$(fm_agent_standin "$TMP_ROOT/otherbin") || fail "no long-running stand-in survives a foreign name here"
    H=$(new_home mcp-t3)
    WT6=$(mkdir -p "$TMP_ROOT/wt6" && cd -P "$TMP_ROOT/wt6" && pwd)
    add_task "$H" w1 ship "worktree=$WT6"; busy "$H" w1 idle
    mkfifo "$TMP_ROOT/t3-go"
    # T3 runs from its app folder with its script as a relative argument and
    # starts the agent in the worktree.
    # shellcheck disable=SC2016 # the shells expand their own parameters
    printf '%s\n' '(cd "$2" && exec "$3" "$4" "$5" "$6" "$7" "$8") &' 'wait' > "$APP/t3.sh"
    # shellcheck disable=SC2016 # the agent's shell expands its own parameters
    printf '%s\n' \
      'export T3_ACP_MCP_ENDPOINT=http://127.0.0.1:9/mcp' \
      'perl -e "setpgrp(0, 0); exec @ARGV or die" "$1" "$2" acp-mcp-bridge &' \
      'read -r _ < "$4"' \
      'perl -e "setpgrp(0, 0); exec @ARGV or die" "$3" "$2" acp-mcp-bridge &' \
      'wait' > "$APP/agent.sh"
    ( cd "$APP" && exec perl -e 'setpgrp(0, 0); exec { "bash" } @ARGV or die' \
      "$MCP" "$APP/t3.sh" bin.mjs "$WT6" "$TMP_ROOT/shellbin/antigravity" "$APP/agent.sh" \
      "$MCP" "$APP/bin.mjs" "$OTHER" "$TMP_ROOT/t3-go" ) >/dev/null 2>&1 &
    T3_PID=$!
    for _ in $(seq 1 50); do
      AGENT_PID=$(pgrep -P "$T3_PID" | head -1)
      [ -z "$AGENT_PID" ] || break
      sleep 0.1
    done
    [ -n "$AGENT_PID" ] || fail "the Antigravity agent fixture never started"
    SERVER_PID=$(child_with_args "$AGENT_PID" "$MCP $APP/bin.mjs acp-mcp-bridge") || fail "the T3 bridge fixture never started"
    wait_cwd "$SERVER_PID" "$WT6" || fail "the T3 bridge fixture never reached the worktree"
    idle_rc "$H"; rc=$?
    assert_rc "$rc" 0 "an idle Antigravity worker's T3 bridge is not running work"
    printf 'go\n' > "$TMP_ROOT/t3-go"
    FAKE_PID=$(child_with_args "$AGENT_PID" "$OTHER $APP/bin.mjs acp-mcp-bridge") || fail "the lookalike bridge fixture never started"
    idle_rc "$H"; rc=$?
    assert_rc "$rc" 1 "a bridge command under another executable still counts"
    assert_contains "$OUT" "(pid $FAKE_PID " "the lookalike, not T3's bridge, is named"
    kill "$SERVER_PID" "$FAKE_PID" "$AGENT_PID" "$T3_PID" 2>/dev/null; wait "$T3_PID" 2>/dev/null
    pass "an idle Antigravity worker's T3 bridge does not hold it active, a lookalike does"
  fi
fi

# A worker whose agent has exited leaves its pane's shell sitting at a prompt
# in the worktree. That shell, the pane's root as tmux reports it, is not the
# worker's running work; a background job beside it, or a shell script run in
# the foreground of another terminal in the worktree, still is.
in_pty() {  # <name> <dir> <argv>...: run argv on a new pty in <dir>, print its pid; it ends with argv
  local name=$1 dir=$2
  shift 2
  python3 - "$dir" "$TMP_ROOT/$name.pid" "$@" <<'PY' >/dev/null 2>&1 &
import os, pty, sys
wt, pidfile, argv = sys.argv[1], sys.argv[2], sys.argv[3:]
pid, master = pty.fork()
if pid == 0:
    os.chdir(wt)
    os.execvp(argv[0], argv)
with open(pidfile + ".tmp", "w") as f:
    f.write(str(pid))
os.rename(pidfile + ".tmp", pidfile)
while True:
    try:
        if not os.read(master, 4096):
            break
    except OSError:
        break
PY
  for _ in $(seq 1 50); do [ -s "$TMP_ROOT/$name.pid" ] && break; sleep 0.1; done
  cat "$TMP_ROOT/$name.pid" 2>/dev/null
}
H=$(new_home dead-pane-shell)
WT2=$(mkdir -p "$TMP_ROOT/wt2" && cd -P "$TMP_ROOT/wt2" && pwd)
add_task "$H" w2 ship "worktree=$WT2"
SHELL_PID=$(in_pty pane-shell "$WT2" bash --noprofile --norc -i) || fail "the pane shell fixture never started"
wait_cwd "$SHELL_PID" "$WT2" || fail "the pane shell fixture never reached the worktree"
dead_pane_rc() { OUT=$(PATH="$FAKEBIN:$PATH" FAKE_PANE_COMM=zsh FAKE_PANE_PID="$SHELL_PID" FM_HOME="$H" bash "$IDLE" 2>&1); }
dead_pane_rc; rc=$?
assert_rc "$rc" 0 "a dead endpoint's pane shell at its prompt is not running work"
assert_contains "$OUT" "idle:" "the idle verdict is reported"
JOB_PID=$(in_group "$WT2" sleep 60)
wait_cwd "$JOB_PID" "$WT2" || fail "the background job fixture never started"
dead_pane_rc; rc=$?
assert_rc "$rc" 1 "a dead endpoint's own background job still counts"
assert_contains "$OUT" "active: w2 - its own work is still running (pid $JOB_PID" "the job, not the shell, is named"
kill "$JOB_PID" 2>/dev/null; wait "$JOB_PID" 2>/dev/null
printf 'read -r -t 60 _ || true\n' > "$TMP_ROOT/wt2-script.sh"
SCRIPT_PID=$(in_pty fg-script "$WT2" bash "$TMP_ROOT/wt2-script.sh") || fail "the foreground script fixture never started"
wait_cwd "$SCRIPT_PID" "$WT2" || fail "the foreground script fixture never reached the worktree"
dead_pane_rc; rc=$?
assert_rc "$rc" 1 "a shell script in another terminal's foreground in the worktree still counts"
assert_contains "$OUT" "active: w2 - its own work is still running (pid $SCRIPT_PID" "the script, not the pane shell, is named"
kill -9 "$SHELL_PID" "$SCRIPT_PID" 2>/dev/null
pass "a dead endpoint's own pane shell does not hold the fleet active, other foreground shell work does"

# A worker waiting only on a detached job (bin/fm-job.sh) is idle: the job's
# runner is reparented to init, so restarting the app that hosts the worker
# cannot stop it. A recorded runner still inside a caller's process tree is
# not proven detached and keeps counting.
H=$(new_home detached-job)
WT3=$(mkdir -p "$TMP_ROOT/wt3" && cd -P "$TMP_ROOT/wt3" && pwd)
add_task "$H" w1 ship "worktree=$WT3"; busy "$H" w1 idle
job_field() { awk -v k="$2=" 'index($0, k) == 1 { v = substr($0, length(k) + 1) } END { print v }' "$1"; }
FM_HOME="$H" bash "$ROOT/bin/fm-job.sh" start w1 --cwd "$WT3" -- sleep 60 >/dev/null \
  || fail "the detached job fixture never started"
REC="$H/state/w1.jobs/1/record"
for _ in $(seq 1 50); do [ -n "$(job_field "$REC" command_pgid)" ] && break; sleep 0.1; done
CMD_PID=$(job_field "$REC" command_pgid)
wait_cwd "$CMD_PID" "$WT3" || fail "the detached job's command never reached the worktree"
idle_rc "$H"; rc=$?
assert_rc "$rc" 0 "a worker waiting only on its detached job is idle"
# Started directly, not through $(...), so its parent stays this test shell.
( cd "$WT3" && exec perl -e 'setpgrp(0, 0); exec @ARGV or die' sleep 60 ) >/dev/null 2>&1 &
OWN_PID=$!
wait_cwd "$OWN_PID" "$WT3" || fail "the undetached runner fixture never started"
mkdir -p "$H/state/w1.jobs/2"
printf 'task=w1\njob=2\nrunner_identity=%s\nrunner_pid=%s\n' \
  "$(bash -c '. "$1"; fm_pid_identity "$2"' _ "$ROOT/bin/fm-wake-lib.sh" "$OWN_PID")" "$OWN_PID" \
  > "$H/state/w1.jobs/2/record"
idle_rc "$H"; rc=$?
assert_rc "$rc" 1 "a recorded runner that is not reparented to init still counts"
assert_contains "$OUT" "active: w1 - its own work is still running (pid $OWN_PID" "the undetached runner is named"
kill "$OWN_PID" 2>/dev/null; wait "$OWN_PID" 2>/dev/null
FM_HOME="$H" bash "$ROOT/bin/fm-job.sh" reap w1 || fail "the detached job fixture could not be reaped"
pass "a detached job does not hold its worker active, a runner still in a caller's tree does"

# A worker that holds a board waits on the captain: neither the board's
# listener (the process group its recorded runner leads) nor the board's
# preview server (whatever listens on the port the board recorded, with the
# script that started it) is running work. 3 Dec: a held board's preview
# server, started by a restart script that stayed up beside it, kept the fleet
# busy for 27 hours. A board holder's other work, a test run that listens on a
# port included, and a server of a worker that holds no board, still count.
listening() {  # <pid>: the process listens on a TCP port, as fm-fleet-idle reads it
  if command -v lsof >/dev/null 2>&1; then
    lsof -nP -w -a -p "$1" -iTCP -sTCP:LISTEN -Fp 2>/dev/null | grep -qx "p$1"
  else
    ss -Hltnp 2>/dev/null | grep -q "pid=$1,"
  fi
}
# Start a launcher script that stays up beside the server it started. Sets
# LAUNCHER_PID, SERVER_PID and SERVER_PORT.
start_server() {  # <dir> <port, 0 for any>
  rm -f "$TMP_ROOT/server-port"
  # shellcheck disable=SC2016 # The inner bash expands $1 and $2, its own arguments.
  LAUNCHER_PID=$(in_group "$1" bash -c 'python3 -c "import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((\"127.0.0.1\", int(sys.argv[1]))); s.listen()
open(sys.argv[2], \"w\").write(str(s.getsockname()[1])); time.sleep(300)" "$1" "$2" & wait' _ "$2" "$TMP_ROOT/server-port")
  SERVER_PID=''
  for _ in $(seq 1 100); do
    SERVER_PID=$(pgrep -P "$LAUNCHER_PID" | head -1)
    [ -s "$TMP_ROOT/server-port" ] && [ -n "$SERVER_PID" ] && listening "$SERVER_PID" && break
    sleep 0.1
  done
  listening "$SERVER_PID" || fail "the server fixture never listened"
  listening "$LAUNCHER_PID" && fail "the launcher fixture must not listen itself, or the launcher case is vacuous"
  SERVER_PORT=$(cat "$TMP_ROOT/server-port")
}
stop_tree() {  # <pid>: in_group processes are not this shell's children, so poll
  fm_test_kill_children "$1"; kill "$1" 2>/dev/null
  for _ in $(seq 1 50); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done
}
if ! command -v python3 >/dev/null 2>&1 || { ! command -v lsof >/dev/null 2>&1 && ! command -v ss >/dev/null 2>&1; }; then
  pass "a board's listener and preview server do not hold its worker active (skipped: needs python3 and lsof or ss)"
else
  H=$(new_home board)
  WT7=$(mkdir -p "$TMP_ROOT/wt7/sub" && cd -P "$TMP_ROOT/wt7" && pwd)
  add_task "$H" w1 ship "worktree=$WT7"; busy "$H" w1 idle
  # The board's listener: a runner leading its own group, with a child in it.
  RUNNER_PID=$(in_group "$WT7" bash -c 'sleep 300 & wait')
  wait_cwd "$RUNNER_PID" "$WT7" || fail "the board listener fixture never started"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "with no board registered, a listener-shaped group is running work"
  BOARD="$H/state/procevent/lavish-fixture"
  mkdir -p "$H/state/procevent"
  printf 'adapter=lavish\nkind=task-owned\nowner_task=w1\nargc=1\nargv:\n/bin/true\n' > "$BOARD.source"
  printf '%s\n' "$RUNNER_PID" > "$BOARD.runner"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "a board with no recorded preview server does not hold its worker active"

  start_server "$WT7" 0
  PREVIEW_LAUNCHER=$LAUNCHER_PID PREVIEW_SERVER=$SERVER_PID PREVIEW_PORT=$SERVER_PORT
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "a listener the board never recorded is the worker's own work"
  printf '%s\n' "$PREVIEW_PORT" > "$BOARD.preview"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "a board holder's listener group and recorded preview server are not running work"

  # A feedback round restarts the server; the live-steer runner survives it
  # and nothing has re-armed the board yet.
  stop_tree "$PREVIEW_LAUNCHER"
  start_server "$WT7" "$PREVIEW_PORT"
  PREVIEW_LAUNCHER=$LAUNCHER_PID
  [ "$SERVER_PID" != "$PREVIEW_SERVER" ] || fail "the restarted server must have a new pid, or the restart case is vacuous"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "a preview server restarted on its port stays not-work while the board's listener lives on"

  JOB_PID=$(in_group "$WT7/sub" sleep 300)
  wait_cwd "$JOB_PID" "$WT7/sub" || fail "the board holder's background job fixture never started"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "a board holder's own background job still counts"
  assert_contains "$OUT" "active: w1 - its own work is still running (pid $JOB_PID " "the job, not the board, is named"
  stop_tree "$JOB_PID"

  # A test run whose test opens a socket (a go test with httptest, a node test
  # calling listen(0)).
  start_server "$WT7/sub" 0
  TEST_LAUNCHER=$LAUNCHER_PID
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "a board holder's test run that listens on a port still counts"
  assert_contains "$OUT" "active: w1 - its own work is still running" "the test run holds the worker active"
  stop_tree "$TEST_LAUNCHER"

  stop_tree "$RUNNER_PID"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "a board whose recorded runner has gone does not hold its worker active"
  rm -f "$BOARD.runner"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 0 "a board with no runner recorded does not hold its worker active"
  rm -f "$BOARD.source" "$BOARD.preview"
  idle_rc "$H"; rc=$?
  assert_rc "$rc" 1 "once the board is gone, its leftover server counts again"
  stop_tree "$PREVIEW_LAUNCHER"
  pass "a board's listener and recorded preview server, restarted or not, do not hold its worker active; its other work, a listening test run and a boardless server do"
fi

OUT=$(FM_HOME="$TMP_ROOT/missing-home" bash "$IDLE" 2>&1); rc=$?
assert_rc "$rc" 2 "an unavailable state directory is an error, not idle"
pass "an unavailable state directory exits 2"

H=$(new_home quiet)
OUT=$(FM_HOME="$H" bash "$IDLE" -q); rc=$?
[ -z "$OUT" ] || fail "-q must print nothing: $OUT"
assert_rc "$rc" 0 "-q keeps the exit code"
pass "-q is silent"
