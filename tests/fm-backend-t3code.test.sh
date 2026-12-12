#!/usr/bin/env bash
# tests/fm-backend-t3code.test.sh - fake-T3-server unit tests for the T3 Code
# adapter primitives in bin/backends/t3code.sh and their dispatcher routing.
# The fake is tests/t3-fake-server.mjs, an Orchestrator V2 `/mcp` server on
# 127.0.0.1:0 answering from a per-case world.json and logging every request;
# each case's config/t3code-token is a credential for it, so no test ever
# reads ~/.t3 or reaches a live server.
# shellcheck disable=SC2016  # $1/$2 inside single quotes belong to the bash -c snippet t3_run forwards.
set -u

# A fleet pane already carries GIT_CONFIG core.hooksPath. These cases set the
# Git config they assert on themselves, so drop the inherited one before any git command.
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_PARAMETERS

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=tests/t3-fake-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/t3-fake-lib.sh"
. "$ROOT/bin/fm-watch-key-lib.sh"

command -v node >/dev/null 2>&1 || { echo "skip: node absent"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-backend-t3code-tests)
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
# Lifecycle cases install their own recording stub before this dependency stub.
fm_fake_exit0 "$FAKEBIN" treehouse
export PATH="$FAKEBIN:$PATH"
t3_fake_start "$TMP_ROOT/server"
WATCH_PID=
PROVIDER_PID=
# fm-spawn.sh creates each task's /tmp/fm-<id> outside TMP_ROOT, so every id a
# case spawns is recorded (t3_task_id) and its directory removed on exit.
T3_TASK_IDS="$TMP_ROOT/task-ids"
cleanup() {
  local pid id
  for pid in "$WATCH_PID" "$PROVIDER_PID"; do
    [ -n "$pid" ] || continue
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  if [ -f "$T3_TASK_IDS" ]; then
    while IFS= read -r id; do
      [ -z "$id" ] || rm -rf "/tmp/fm-$id"
    done < "$T3_TASK_IDS"
  fi
  t3_fake_stop
  fm_test_cleanup
}
trap cleanup EXIT
t3_task_id() {  # <id>
  printf '%s\n' "$1" >> "$T3_TASK_IDS"
}
# Concurrent runs of this suite share /tmp, so every case id carries this
# run's tag; the EXIT cleanup then removes only directories this run created.
T3_RUN=$(printf '%05x%04x' "$(( $$ % 1048576 ))" "$RANDOM")
t3_uid() {  # <base> -> <base><run-tag>, recorded for cleanup
  t3_task_id "$1$T3_RUN"
  printf '%s' "$1$T3_RUN"
}
# A claude spawn writes workspace trust into the launching user's own store
# (${CLAUDE_CONFIG_DIR:-$HOME}), so both are pinned to a throwaway home.
SPAWN_HOME="$TMP_ROOT/user-home"
mkdir -p "$SPAWN_HOME"

# t3_case <name> [thread-status] -> sets CASE_DIR, CONFIG, LOG, REPO
# The default world is the T3 Code fork's: every provider advertises
# threadEnvironment and threadInstructions (threadFacts), t3_thread_wait
# ends on a new question or approval (pendingPush), with one project
# rooted at $REPO with a Claude default model, one thread `thread-live` in
# the given V2 status, and a credential.
t3_case() {
  local name=$1 status=${2:-completed}
  CASE_DIR="$TMP_ROOT/$name"
  CONFIG="$CASE_DIR/config"
  REPO="$CASE_DIR/repo"
  mkdir -p "$CONFIG" "$REPO"
  t3_fake_case "$CASE_DIR"
  LOG=$T3_FAKE_LOG
  t3_world "$(t3_thread_json thread-live "$status" false)"
  t3_fake_credential "$CONFIG/t3code-token"
}

t3_thread_json() {  # <id> <status> <archived true|false>
  local id=$1 status=$2 archived=$3 run=null
  case "$status" in
    idle) ;;
    preparing|queued|starting|running|waiting) run='"run-1"' ;;
  esac
  printf '{"threadId":"%s","projectId":"proj-1","status":"%s","activeRunId":%s,"archived":%s,"worktreePath":null,"pendingRequestCount":0,"providerInstanceId":"claudeAgent","runtimeMode":"full-access","parentThreadId":null,"items":[{"type":"user_message","status":"completed","text":"do the thing"},{"type":"assistant_message","status":"completed","text":"done"}],"runs":[{"runId":"run-1","status":"%s","requestedAt":"2026-09-14T00:00:00.000Z","startedAt":"2026-09-14T00:00:00.000Z","completedAt":null}]}' \
    "$id" "$status" "$run" "$archived" "$status"
}

# t3_world <thread-json...>: a fresh world (each thread keyed by its id) that
# keeps the case's accepted credentials.
t3_world() {
  FM_T3_THREADS="[$(IFS=,; printf '%s' "$*")]" FM_T3_REPO="$REPO" t3_fake_set '
w = { tokens: w.tokens || [], threadFacts: true, pendingPush: true,
  projects: [{ id: "proj-1", title: "repo", workspaceRoot: process.env.FM_T3_REPO, deletedAt: null,
    defaultModelSelection: { instanceId: "claudeAgent", model: "claude-sonnet-5" } }],
  threads: Object.fromEntries(JSON.parse(process.env.FM_T3_THREADS).map((t) => [t.threadId, t])) };'
}

t3_world_set() {  # <js-mutation over `w`>
  t3_fake_set "$1"
}

# t3_down_config: a config dir whose credential names an unreachable server.
t3_down_config() {
  local dir="$CASE_DIR/config-down"
  t3_fake_credential "$dir/t3code-token" env-fake-1 "" 600 http://127.0.0.1:9
  printf '%s' "$dir"
}

# t3_unknown <status>: leave the busy state unknown for a thread in <status>:
# a failed run reads unknown on its own; any other thread's read fails.
t3_unknown() {
  if [ "$1" = failed ]; then
    t3_world_set 'w.failTools = {}'
  else
    t3_world_set 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }'
  fi
}

make_treehouse_fakebin() {  # <dir> -> echoes fakebin dir
  local fb="$1/fakebin"
  mkdir -p "$fb"
  cat > "$fb/treehouse" <<'SH'
#!/usr/bin/env bash
set -u
printf '{"tool":"treehouse","args":"%s","cwd":"%s"}\n' "$*" "$PWD" >> "${FM_T3_TREEHOUSE_LOG:?}"
case "${1:-}" in
  get)
    # FM_T3_TREEHOUSE_GET_WORLD changes the fake T3 world while the slot is
    # leased, the moment a real T3 could restart.
    if [ -n "${FM_T3_TREEHOUSE_GET_WORLD:-}" ]; then
      node -e 'const fs = require("fs"); let w = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); eval(process.argv[2]); fs.writeFileSync(process.argv[1], JSON.stringify(w))' \
        "${T3_FAKE_WORLD:?}" "$FM_T3_TREEHOUSE_GET_WORLD"
    fi
    printf '%s\n' "${FM_T3_TREEHOUSE_WT:?}"
    ;;
esac
exit 0
SH
  chmod +x "$fb/treehouse"
  printf '%s\n' "$fb"
}

neutral_fm_root() {  # <dir> -> echoes a minimal root with a quiet guard
  local root="$1/root"
  mkdir -p "$root/bin"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$root/bin/fm-guard.sh"
  chmod +x "$root/bin/fm-guard.sh"
  printf '%s\n' "$root"
}

write_spawn_brief() {  # <data-dir> <id>
  cat > "$1/$2/brief.md" <<'EOF'
# Task
## Captain's intent
Exercise T3 dispatch.

## Firstmate spec
Verify the T3 lifecycle behavior under test.
EOF
}

t3_log_line_of() {  # <js predicate over r> -> 1-based line number of the first match
  node -e '
const lines = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
const i = lines.findIndex((r) => eval(process.argv[2]));
process.stdout.write(String(i + 1));
' "$LOG" "$1"
}


t3_run() {  # <bash snippet run after sourcing fm-backend.sh with t3code loaded> [positional args...]
  local snippet=$1
  shift
  FM_CONFIG_OVERRIDE="$CONFIG" FM_STATE_OVERRIDE="${FM_STATE_OVERRIDE:-$CASE_DIR/state}" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source t3code || exit 1; '"$snippet" "$ROOT" "$@"
}

t3_request() {  # <line-number> <js expression over `r`>
  sed -n "${1}p" "$LOG" | node -e '
const r = JSON.parse(require("fs").readFileSync(0, "utf8"));
const v = eval(process.argv[1]);
process.stdout.write(typeof v === "string" ? v : String(JSON.stringify(v)));
' "$2"
}

# t3_dispatch_types: the mutating T3 tool calls in order (a dropped call ends
# in `!`).
t3_dispatch_types() {
  t3_fake_mutations
}

# t3_excluded <dir> <relative path>: the path is in <dir>'s git info/exclude.
t3_excluded() {
  local excl
  excl=$(git -C "$1" rev-parse --git-path info/exclude)
  case "$excl" in /*) ;; *) excl="$1/$excl" ;; esac
  grep -qxF "$2" "$excl"
}

t3_json_field() {  # <file> <js expression over the parsed document d>
  node -e '
const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const v = eval(process.argv[2]);
process.stdout.write(v === undefined ? "undefined" : typeof v === "string" ? v : JSON.stringify(v));
' "$1" "$2"
}

test_missing_credential_names_signin() {
  local out status
  t3_case missing-token
  rm -f "$CONFIG/t3code-token"
  out=$(t3_run 'fm_backend_t3code_runtime_check' 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "runtime_check must fail without a credential"
  assert_contains "$out" "fm-t3-mcp.mjs login --access full-access" "a missing credential must name the captain's sign-in"
  assert_contains "$out" "$CONFIG/t3code-token" "a missing credential must name the token file"
  [ ! -s "$LOG" ] || fail "a missing credential must not reach the server"
  pass "fm_backend_t3code_runtime_check: a missing credential names the sign-in"
}

test_revoked_credential_names_signin() {
  local out status
  t3_case revoked-token
  t3_world_set 'w.revoked = true'
  out=$(t3_run 'fm_backend_t3code_runtime_check' 2>&1)
  status=$?
  [ "$status" -ne 0 ] || fail "runtime_check must fail on 401"
  assert_contains "$out" "rejected the credential (HTTP 401)" "a revoked credential must surface the 401"
  assert_contains "$out" "signs in again" "a revoked credential must name the fresh sign-in"
  pass "fm_backend_t3code_runtime_check: a 401 names the fresh sign-in"
}

test_capability_gate_refuses_control() {
  local out
  t3_case gate running
  t3_run 'fm_backend_t3code_runtime_check' || fail "runtime_check must pass the full V2 tool set"
  assert_grep '"method":"tools/list"' "$LOG" "runtime_check must list the server's tools"
  assert_grep '"tool":"t3_environment_read"' "$LOG" "runtime_check must read the environment identity"
  t3_world_set 'w.tools = ["t3_thread_send","t3_thread_read","t3_thread_wait","t3_thread_interrupt","t3_thread_organize","t3_project_list","t3_project_create","t3_environment_read"]'
  out=$(t3_run 'fm_backend_t3code_runtime_check' 2>&1) && fail "a server without t3_thread_launch must be refused"
  assert_contains "$out" "lacks t3_thread_launch" "the gate refusal must name the missing tool"
  out=$(t3_run 'fm_backend_t3code_kill thread-live' 2>&1) && fail "teardown must refuse a server the gate refuses"
  t3_world_set 'delete w.tools; w.environmentId = "env-other"'
  out=$(t3_run 'fm_backend_t3code_runtime_check' 2>&1) && fail "another environment behind the origin must be refused"
  assert_contains "$out" "not the env-fake-1 this credential was issued by" "the identity refusal must name both environments"
  out=$(t3_run 'fm_backend_t3code_kill thread-live' 2>&1) && fail "teardown must refuse another environment"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused gate must not mutate anything, got '$(t3_dispatch_types)'"
  pass "fm_backend_t3code_runtime_check: the tools/list gate and environment pin refuse control and teardown without a mutation"
}

test_project_ensure_matches_realpath_or_creates() {
  local out id create
  t3_case project-ensure
  mkdir -p "$CASE_DIR/link-parent"
  ln -s "$REPO" "$CASE_DIR/link-parent/repo-link"
  out=$(t3_run 'fm_backend_t3code_project_ensure "$1"' "$CASE_DIR/link-parent/repo-link") || fail "project_ensure failed: $out"
  [ "$out" = proj-1 ] || fail "project_ensure should match the existing project through the symlink, got '$out'"
  [ -z "$(t3_dispatch_types)" ] || fail "a matched project must not call t3_project_create"
  mkdir -p "$CASE_DIR/other"
  id=$(t3_run 'fm_backend_t3code_project_ensure "$1"' "$CASE_DIR/other") || fail "project_ensure create failed"
  case "$id" in mcp:proj-*) ;; *) fail "project_ensure should print T3's id for a new project, got '$id'" ;; esac
  [ "$(t3_dispatch_types)" = t3_project_create ] || fail "an unmatched project must call t3_project_create"
  create=$(t3_log_line_of 'r.tool === "t3_project_create"')
  [ "$(t3_request "$create" 'r.arguments.workspaceRoot')" = "$(cd "$CASE_DIR/other" && pwd -P)" ] || fail "t3_project_create must carry the realpath workspaceRoot"
  [ "$(t3_request "$create" 'r.arguments.title')" = other ] || fail "the project title should be the bare directory name, got '$(t3_request "$create" 'r.arguments.title')'"
  pass "fm_backend_t3code_project_ensure: matches by realpath, otherwise creates titled with the directory name"
}

# t3_selection <harness> <model> <effort>: the selection JSON
# fm_backend_t3code_resolve prints for the case's project, without its channels.
t3_selection() {
  local out
  out=$(t3_run 'fm_backend_t3code_resolve "$1" "$2" "$3" "$4"' "$1" "$2" "$3" "$REPO") || return 1
  printf '%s' "${out%%$'\t'*}"
}

test_model_selection_table() {
  local out
  t3_case model-selection
  out=$(t3_selection claude claude-fable-5-1 high)
  [ "$out" = '{"instanceId":"claudeAgent","model":"claude-fable-5-1","options":[{"id":"effort","value":"high"}]}' ] \
    || fail "claude effort should ride options id effort, got '$out'"
  out=$(t3_selection codex gpt-5.6-sol xhigh)
  [ "$out" = '{"instanceId":"codex","model":"gpt-5.6-sol","options":[{"id":"reasoningEffort","value":"xhigh"}]}' ] \
    || fail "codex effort should ride options id reasoningEffort, got '$out'"
  out=$(t3_selection grok grok-4.7-build-fast low)
  [ "$out" = '{"instanceId":"acpRegistry_grok_build","model":"grok-4.7-build-fast","options":[{"id":"reasoning_effort","value":"low"}]}' ] \
    || fail "grok should run xAI's Grok CLI on the registry's grok-build agent, its effort on reasoning_effort, never the retired grok instance, got '$out'"
  out=$(t3_selection claude claude-sonnet-5 default)
  [ "$out" = '{"instanceId":"claudeAgent","model":"claude-sonnet-5"}' ] || fail "effort default must omit options, got '$out'"
  out=$(t3_selection claude default max)
  [ "$out" = '{"instanceId":"claudeAgent","model":"claude-sonnet-5","options":[{"id":"effort","value":"max"}]}' ] \
    || fail "model default should take the project default and still apply effort, got '$out'"
  out=$(t3_selection codex gpt-5.6-sol max 2>&1) && fail "codex max must be refused"
  assert_contains "$out" "cannot pass effort 'max' to harness 'codex'" "the codex max refusal must name the harness and value"
  out=$(t3_selection grok grok-4.7 max 2>&1) && fail "grok max must be refused: its catalog lists no max"
  assert_contains "$out" "xhigh, high, medium, low" "the grok max refusal must list the catalog's values"
  out=$(t3_run 'fm_backend_t3code_resolve claude claude-sonnet-5 default "$1"' "$REPO")
  [ "$out" = '{"instanceId":"claudeAgent","model":"claude-sonnet-5"}'$'\t''thread'$'\t''thread' ] \
    || fail "an instance that advertises threadEnvironment and threadInstructions resolves to thread/thread, got '$out'"
  t3_world_set 'delete w.threadFacts'
  out=$(t3_run 'fm_backend_t3code_resolve claude claude-sonnet-5 default "$1"' "$REPO")
  [ "$out" = '{"instanceId":"claudeAgent","model":"claude-sonnet-5"}'$'\t''none'$'\t''none' ] \
    || fail "an instance that advertises no per-thread facts resolves to channels none/none, got '$out'"
  t3_world_set 'w.projects[0].defaultModelSelection = { instanceId: "codex", model: "gpt-5.6-sol", options: [{ id: "reasoningEffort", value: "low" }, { id: "serviceTier", value: "priority" }] }'
  printf 'codex=codex\n' > "$CONFIG/t3code-instances"
  out=$(t3_selection codex default high)
  [ "$out" = '{"instanceId":"codex","model":"gpt-5.6-sol","options":[{"id":"reasoningEffort","value":"high"},{"id":"serviceTier","value":"priority"}]}' ] \
    || fail "an effort override must keep the project's other default options, got '$out'"
  printf 'claude=codex\n' > "$CONFIG/t3code-instances"
  out=$(t3_selection claude gpt-5.6-sol high 2>&1) && fail "a claude harness mapped onto a codex instance must be refused"
  assert_contains "$out" "runs the codex driver, not claudeAgent" "the refusal names the driver T3's catalog reports"
  rm -f "$CONFIG/t3code-instances"
  t3_world_set 'w.projects[0].defaultModelSelection = { instanceId: "claudeAgent", model: "claude-sonnet-5" }'
  out=$(t3_selection rovo x high 2>&1) && fail "a harness without a T3 driver must be refused"
  assert_contains "$out" "not 'rovo'" "the harness refusal must name the harness"
  assert_contains "$out" "claude, codex, grok" "the harness refusal must name the supported set"
  t3_world_set 'w.projects[0].defaultModelSelection = null'
  out=$(t3_selection claude default default 2>&1) && fail "model default with no project default must be refused"
  assert_contains "$out" "has no default model; pass --model" "the default-model refusal must name the fix"
  printf 'claude=claude-pool\n' > "$CONFIG/t3code-instances"
  t3_world_set 'w.providers = [{ providerInstanceId: "claude-pool", driverKind: "claudeAgent", constraints: [], models: ["claude-sonnet-5", "claude-fable-5-1"].map((id) => ({ id, options: [{ id: "effort", type: "select", options: ["low", "high", "max"].map((v) => ({ id: v })) }] })) }]'
  t3_world_set 'w.projects[0].defaultModelSelection = { instanceId: "claudeAgent", model: "claude-sonnet-5" }'
  out=$(t3_selection claude default default 2>&1) && fail "default model on another instance must refuse"
  assert_contains "$out" "pass --model explicitly" "mismatched default must name the remedy"
  out=$(t3_selection claude claude-fable-5-1 default)
  [ "$out" = '{"instanceId":"claude-pool","model":"claude-fable-5-1"}' ] || fail "config/t3code-instances must override the instance id, got '$out'"
  t3_world_set 'w.projects[0].defaultModelSelection.instanceId = "claude-pool"'
  out=$(t3_selection claude default default)
  [ "$out" = '{"instanceId":"claude-pool","model":"claude-sonnet-5"}' ] || fail "matching default must use the configured instance, got '$out'"
  pass "fm_backend_t3code_resolve: T3's catalog decides driver, model, effort, and per-thread channels; overrides keep other options; default handling, instances file"
}

test_thread_create_and_turn_start_payloads() {
  local id selection launch send
  t3_case thread-lifecycle
  selection='{"instanceId":"claudeAgent","model":"claude-sonnet-5"}'
  id=$(t3_run 'fm_backend_t3code_thread_create proj-1 fm-task1 fm/task1 "$1" "$2"' "$REPO" "$selection") || fail "thread_create failed"
  case "$id" in mcp:*) ;; *) fail "thread_create must print the thread id T3 assigned, got '$id'" ;; esac
  launch=$(t3_log_line_of 'r.tool === "t3_thread_launch"')
  [ "$(t3_request "$launch" 'r.arguments.projectId')" = proj-1 ] || fail "the launch must target the project"
  [ "$(t3_request "$launch" 'r.arguments.title')" = fm-task1 ] || fail "the launch must carry the title"
  [ "$(t3_request "$launch" 'r.arguments.workspaceStrategy')" = "{\"type\":\"existing_worktree\",\"worktreePath\":\"$REPO\",\"branch\":\"fm/task1\"}" ] \
    || fail "the launch must bind the existing worktree and branch, got '$(t3_request "$launch" 'r.arguments.workspaceStrategy')'"
  [ "$(t3_request "$launch" 'r.arguments.runtimeMode')" = full-access ] || fail "the launch must run full-access"
  [ "$(t3_request "$launch" 'r.arguments.interactionMode')" = default ] || fail "the launch must use the default interaction mode"
  [ "$(t3_request "$launch" 'r.arguments.modelSelection')" = "$selection" ] || fail "the launch must carry the model selection verbatim"
  [ "$(t3_request "$launch" 'r.arguments.message')" = undefined ] || fail "the launch creates an idle thread"
  [ -n "$(t3_request "$launch" 'r.auth')" ] || fail "the launch must carry the credential"
  t3_run 'fm_backend_t3code_turn_start "$1" "$(printf "line one\nline two")" "$2"' "$id" "$selection" || fail "turn_start failed"
  send=$(t3_log_line_of 'r.tool === "t3_thread_send"')
  [ "$(t3_request "$send" 'r.arguments.threadId')" = "$id" ] || fail "turn_start must target the thread"
  [ "$(t3_request "$send" 'r.arguments.message')" = $'line one\nline two' ] || fail "turn_start must carry the text verbatim"
  [ "$(t3_request "$send" 'r.arguments.mode')" = auto ] || fail "turn_start must start or steer (mode auto)"
  case "$(t3_request "$send" 'r.arguments.clientRequestId')" in fm-*) ;; *) fail "turn_start must send an idempotency key" ;; esac
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_send" ] || fail "unexpected mutations '$(t3_dispatch_types)'"
  id=$(t3_run 'fm_backend_t3code_thread_create proj-1 fm-home "" "" "$1"' "$selection") || fail "thread_create without a worktree failed"
  launch=$(t3_log_line_of 'r.tool === "t3_thread_launch" && r.arguments.title === "fm-home"')
  [ "$(t3_request "$launch" 'r.arguments.workspaceStrategy')" = '{"type":"root"}' ] || fail "an empty worktree must launch at the project root, got '$(t3_request "$launch" 'r.arguments.workspaceStrategy')'"
  pass "fm_backend_t3code_thread_create/turn_start: verified t3_thread_launch and t3_thread_send payloads"
}

test_thread_create_uncertain_and_refused_outcomes() {
  local out rc selection='{"instanceId":"claudeAgent","model":"claude-sonnet-5"}'
  t3_case create-outcomes
  t3_world_set 'w.dropTools = { t3_thread_launch: 1 }'
  out=$(t3_run 'fm_backend_t3code_thread_create proj-1 fm-lost "" "$1" "$2"' "$REPO" "$selection" 2>&1); rc=$?
  expect_code 1 "$rc" "a launch whose reply was lost is uncertain (exit 1)"
  [ "$(t3_dispatch_types)" = 't3_thread_launch!' ] || fail "a lost launch must not be retried without an idempotency key, got '$(t3_dispatch_types)'"
  : > "$LOG"
  t3_world_set 'w.bindWorktree = "/somewhere/else"'
  out=$(t3_run 'fm_backend_t3code_thread_create proj-1 fm-bound "" "$1" "$2"' "$REPO" "$selection" 2>&1); rc=$?
  expect_code 4 "$rc" "a thread T3 bound elsewhere is archived and refused (exit 4)"
  assert_contains "$out" "archived it" "the binding refusal must say the thread was archived"
  [ "$(t3_dispatch_types)" = 't3_thread_launch t3_thread_organize' ] || fail "the mis-bound thread must be archived, got '$(t3_dispatch_types)'"
  pass "fm_backend_t3code_thread_create: a lost reply is uncertain and never retried; a mis-bound thread is archived and refused"
}

test_thread_for_home_zero_one_and_ambiguous() {
  local out status home down
  t3_case thread-for-home
  home="$CASE_DIR/link-parent/home-link"
  mkdir -p "$CASE_DIR/link-parent"
  ln -s "$REPO" "$home"
  FM_T3_REPO="$REPO" t3_world_set '
const base = w.threads["thread-live"];
const mk = (id, extra) => ({ ...base, threadId: id, ...extra });
w.projects.push({ id: "proj-2", title: "fm-elsewhere", workspaceRoot: "/nowhere", deletedAt: null, defaultModelSelection: null });
w.threads = {
  "t-worker": mk("t-worker", { status: "running", activeRunId: "r", worktreePath: process.env.FM_T3_REPO + "/wt" }),
  "t-archived": mk("t-archived", { status: "running", activeRunId: "r", archived: true }),
  "t-ready": mk("t-ready", { status: "completed" }),
  "t-other": mk("t-other", { status: "running", activeRunId: "r", projectId: "proj-2" }),
};'
  out=$(t3_run 'fm_backend_t3code_thread_for_home "$1"' "$home" 2>&1)
  status=$?
  [ "$status" -eq 1 ] && [ -z "$out" ] || fail "no live thread on the home must print nothing and return 1 (worktree threads, archived, finished, and other projects excluded), got status $status '$out'"
  t3_world_set 'w.threads["t-captain"] = { ...w.threads["t-ready"], threadId: "t-captain", status: "running", activeRunId: "r" }'
  out=$(t3_run 'fm_backend_t3code_thread_for_home "$1"' "$home" 2>&1) || fail "one live thread must resolve: $out"
  [ "$out" = t-captain ] || fail "the one live worktree-less thread on the home should resolve through the symlinked path, got '$out'"
  t3_world_set 'w.threads["t-second"] = { ...w.threads["t-captain"], threadId: "t-second", status: "starting" }'
  out=$(t3_run 'fm_backend_t3code_thread_for_home "$1"' "$home" 2>&1)
  status=$?
  [ "$status" -eq 2 ] || fail "two live threads must return 2, got $status"
  assert_contains "$out" "t-captain, t-second" "the ambiguity error must name the thread ids"
  assert_contains "$out" "FM_SUPERVISOR_TARGET" "the ambiguity error must tell the operator how to pin the target"
  down=$(t3_down_config)
  out=$(FM_CONFIG_OVERRIDE="$down" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source t3code; fm_backend_t3code_thread_for_home "$1"' "$ROOT" "$home" 2>&1)
  status=$?
  [ "$status" -eq 1 ] && [ -z "$out" ] || fail "an unreachable server must be silent and return 1, got status $status '$out'"
  pass "fm_backend_t3code_thread_for_home: zero, one, ambiguous, and unreachable"
}

test_explicit_t3_selection_and_precedence() {
  local out
  t3_case autodetect running
  # Disable host cmux ancestry while retaining all explicit marker precedence.
  detect() {
    t3_run 'FM_HOME="$1"; unset TMUX HERDR_ENV CMUX_WORKSPACE_ID FM_BACKEND; fm_backend_detect_cmux_fallback() { return 1; }; eval "$2"; fm_backend_name' "$REPO" "$1"
  }
  out=$(detect '' 2>"$CASE_DIR/notice")
  [ "$out" = tmux ] || fail "T3 must require explicit selection, got $out"
  [ ! -s "$LOG" ] || fail "implicit backend detection must make no T3 request"
  for pair in 'TMUX=socket:tmux' 'HERDR_ENV=1:herdr' 'CMUX_WORKSPACE_ID=workspace:cmux' 'FM_BACKEND=tmux:tmux'; do
    out=$(detect "${pair%:*}" 2>/dev/null)
    [ "$out" = "${pair##*:}" ] || fail "${pair%:*} must select ${pair##*:} over T3 discovery, got '$out'"
  done
  printf 'zellij\n' > "$CONFIG/backend"
  [ "$(detect '' 2>/dev/null)" = zellij ] || fail 'explicit config/backend must win'
  rm "$CONFIG/backend"
  rm "$CONFIG/t3code-token"
  : > "$LOG"
  [ "$(detect '')" = tmux ] || fail 'a missing credential must not auto-detect T3'
  [ ! -s "$LOG" ] || fail 'unconfigured T3 discovery must make no request'
  pass 'T3 requires explicit selection and does not query the server during runtime detection'
}

test_capture_renders_activity_and_status() {
  local out read
  t3_case capture running
  out=$(t3_run 'fm_backend_t3code_capture thread-live 40')
  [ "$out" = $'[user_message/completed] do the thing\n[assistant_message/completed] done\nt3code: status=running run=run-1' ] \
    || fail "capture should render [type/status] text then the status line, got '$out'"
  out=$(t3_run 'fm_backend_t3code_capture thread-live 1')
  [ "$out" = 't3code: status=running run=run-1' ] || fail "capture must honour the line bound, got '$out'"
  read=$(t3_log_line_of 'r.tool === "t3_thread_read" && r.arguments.view === "activity"')
  [ -n "$read" ] || fail "capture must read the activity view"
  # T3 pages oldest-first, so a thread longer than one page must still show its newest items.
  t3_fake_set 'w.threads["thread-live"].items = Array.from({ length: 250 }, (_, i) => ({ type: "assistant_message", status: "completed", text: `item ${i}` }));'
  out=$(t3_run 'fm_backend_t3code_capture thread-live 3')
  [ "$out" = $'[assistant_message/completed] item 248\n[assistant_message/completed] item 249\nt3code: status=running run=run-1' ] \
    || fail "capture must show the newest items of a long thread, got '$out'"
  t3_run 'fm_backend_t3code_capture thread-gone 40' >/dev/null 2>&1 && fail "capture of a missing thread must fail"
  pass "fm_backend_t3code_capture: renders the activity tail and the thread's status line"
}

test_send_key_mapping() {
  local out interrupt
  t3_case send-key running
  t3_run 'fm_backend_t3code_send_key thread-live Escape; fm_backend_t3code_send_key thread-live C-c' || fail "Escape and C-c should succeed"
  [ "$(t3_dispatch_types)" = "t3_thread_interrupt t3_thread_interrupt" ] || fail "Escape and C-c must each call t3_thread_interrupt, got '$(t3_dispatch_types)'"
  interrupt=$(t3_log_line_of 'r.tool === "t3_thread_interrupt"')
  [ "$(t3_request "$interrupt" 'r.arguments.threadId')" = thread-live ] || fail "interrupt must name the thread"
  [ "$(t3_log_line_of 'r.tool === "t3_thread_wait"')" -gt "$interrupt" ] || fail "interrupt must be confirmed by T3's run wait"
  t3_run 'fm_backend_t3code_send_key thread-live Enter' || fail "Enter must be a no-op success"
  [ "$(t3_dispatch_types)" = "t3_thread_interrupt t3_thread_interrupt" ] || fail "Enter must call nothing"
  out=$(t3_run 'fm_backend_t3code_send_key thread-live C-u' 2>&1) && fail "C-u must be refused"
  assert_contains "$out" "unsupported T3 key 'C-u'" "the refusal must name the key"
  pass "fm_backend_t3code_send_key: Escape and C-c interrupt, Enter no-ops, others refuse"
}

test_send_text_submit_verdicts() {
  local out
  t3_case send-text
  out=$(t3_run 'fm_backend_t3code_send_text_submit thread-live "hello" 3 0.01 0.01')
  [ "$out" = empty ] || fail "an accepted message must report empty, got '$out'"
  t3_world_set 'w.failTools = { t3_thread_send: { code: "thread_busy", message: "turn already queued" } }'
  out=$(t3_run 'fm_backend_t3code_send_text_submit thread-live "hello" 3 0.01 0.01' 2>/dev/null)
  [ "$out" = send-failed ] || fail "a rejected message must report send-failed, got '$out'"
  pass "fm_backend_t3code_send_text_submit: empty on accept, send-failed on rejection"
}

test_status_table() {
  local status expect got down
  t3_case status-table
  for status in preparing:busy:alive queued:busy:alive starting:busy:alive running:busy:alive waiting:busy:alive \
      idle:idle:alive completed:idle:alive interrupted:idle:alive cancelled:idle:alive rolled_back:idle:alive \
      failed:unknown:dead; do
    t3_world "$(t3_thread_json thread-live "${status%%:*}" false)"
    expect=${status#*:}
    got="$(t3_run 'fm_backend_t3code_busy_state thread-live'):$(t3_run 'fm_backend_t3code_agent_state thread-live')"
    [ "$got" = "$expect" ] || fail "thread status ${status%%:*} should classify $expect, got $got"
  done
  t3_world "$(t3_thread_json thread-live running false)"
  t3_world_set 'w.threads["thread-live"].runtimeRequests = [{ id: "req-q", kind: "user_input", status: "pending", questions: [] }]'
  [ "$(t3_run 'fm_backend_t3code_probe thread-live')" = blocked ] || fail "a running thread with a pending request must probe blocked"
  got="$(t3_run 'fm_backend_t3code_busy_state thread-live'):$(t3_run 'fm_backend_t3code_agent_state thread-live')"
  [ "$got" = idle:alive ] || fail "a thread waiting on a pending request is not busy progress, got $got"
  t3_world "$(t3_thread_json thread-live running false)"
  t3_world_set 'w.failActivityRead = { code: "unavailable", message: "activity unavailable" }'
  [ "$(t3_run 'fm_backend_t3code_probe thread-live')" = running ] || fail "a running thread whose activity read fails must still probe running"
  t3_world_set 'delete w.failActivityRead'
  t3_world "$(t3_thread_json thread-live completed true)"
  got="$(t3_run 'fm_backend_t3code_busy_state thread-live'):$(t3_run 'fm_backend_t3code_agent_state thread-live')"
  [ "$got" = unknown:missing ] || fail "an archived thread should classify unknown:missing, got $got"
  t3_run 'fm_backend_t3code_target_exists thread-live' && fail "an archived thread must not exist"
  [ "$(t3_run 'fm_backend_t3code_composer_state thread-live')" = unknown ] || fail "an archived thread's composer is unknown"
  t3_world "$(t3_thread_json thread-live running true)"
  got="$(t3_run 'fm_backend_t3code_busy_state thread-live'):$(t3_run 'fm_backend_t3code_agent_state thread-live')"
  [ "$got" = unknown:unreadable ] || fail "an archived thread whose run still drains is not proven closed and must classify unknown:unreadable, got $got"
  [ "$(t3_run 'fm_backend_t3code_composer_state thread-live')" = unknown ] || fail "an archived thread whose run still drains has an unknown composer"
  got="$(t3_run 'fm_backend_t3code_busy_state thread-gone'):$(t3_run 'fm_backend_t3code_agent_state thread-gone')"
  [ "$got" = unknown:missing ] || fail "a thread the verified server lacks should classify unknown:missing, got $got"
  down=$(t3_down_config)
  got="$(FM_CONFIG_OVERRIDE="$down" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source t3code; printf "%s:%s" "$(fm_backend_t3code_busy_state thread-live)" "$(fm_backend_t3code_agent_state thread-live)"' "$ROOT")"
  [ "$got" = unknown:unreadable ] || fail "an unreachable server should classify unknown:unreadable, got $got"
  t3_world "$(t3_thread_json thread-live completed false)"
  t3_world_set 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }'
  got="$(t3_run 'fm_backend_t3code_busy_state thread-live'):$(t3_run 'fm_backend_t3code_agent_state thread-live')"
  [ "$got" = unknown:unreadable ] || fail "a failed thread read should classify unknown:unreadable, got $got"
  t3_world_set 'w.failTools = {}'
  t3_run 'fm_backend_t3code_target_exists thread-live' || fail "a live thread must exist"
  [ "$(t3_run 'fm_backend_t3code_composer_state thread-live')" = empty ] || fail "a live thread's composer is always empty"
  pass "t3code status table: every V2 thread status, a pending request, a failed activity read, archived, archived-but-draining, missing, unreachable, and unreadable rows"
}

test_unreadable_thread_defers_like_busy() {
  local got state harness
  t3_case read-failure completed
  t3_world_set 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }'
  [ "$(t3_run 'fm_backend_t3code_busy_state thread-live')" = unknown ] || fail "a failed thread read must leave busy state unknown"
  state="$CASE_DIR/state"
  mkdir -p "$state"
  # A previously idle hook record must not override native uncertainty.
  "$ROOT/bin/fm-busy-event.sh" arm "$state" worker --state idle --source claude-hook --event stop >/dev/null
  fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" "t3_thread_id=thread-live" "harness=claude"
  for harness in claude codex; do
    got=$(t3_run '. "$0/bin/fm-busy-lib.sh"; fm_busy_classify t3code thread-live "$1" worker "$2"' "$harness" "$state")
    [ "$got" = 'unknown t3code-native' ] || fail "$harness must preserve native uncertainty, got $got"
    got=$(t3_run '. "$0/bin/fm-pending-reply-lib.sh"; fm_pending_reply_backend_observation t3code thread-live fm-worker "$1"' "$harness")
    [ "$got" = unknown ] || fail "$harness reply tracking must preserve native uncertainty, got $got"
  done
  got=$(t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    FM_SUPERVISOR_TARGET=thread-live FM_SUPERVISOR_BACKEND=t3code FM_DAEMON_PRIMARY_HARNESS=claude
    afk_enter "$1"
    inject_msg "worker needs attention" "$1"; rc=$?
    printf "%s:%s:%s" "$rc" "$INJECT_SUBMIT_ATTEMPTED" "$INJECT_LAST_FAILURE"
  ' "$state")
  case "$got" in 1:0:*) ;; *) fail "an unreadable thread must refuse away-mode injection before submitting, got $got" ;; esac
  got=$(t3_run '. "$0/bin/fm-supervise-daemon.sh"; stale_window_is_busy thread-live "$1"; printf "%s" "$?"' "$state")
  [ "$got" = 3 ] || fail "the stale recheck must preserve uncertainty, got $got"
  [ -z "$(t3_dispatch_types)" ] || fail "an unreadable thread must not be sent a message"
  pass "t3code: a failed thread read reports unknown busy state, submits no away-mode injection, and keeps stale rechecks uncertain"
}

# A digest whose T3 reply was lost may already be delivered. Its generation is
# frozen and retried verbatim under its own request id, even after an outage
# longer than an hour, and an event arriving meanwhile goes out in the next
# digest, so every event lands exactly once.
test_daemon_unconfirmed_digest_is_frozen_and_retried_verbatim() {
  local state got
  t3_case daemon-digest-freeze completed
  state="$CASE_DIR/state"
  mkdir -p "$state"
  fm_touch_epoch "$(( $(date +%s) - 7200 ))" "$CASE_DIR/two-hours-ago"
  t3_world_set 'w.dropReplyTools = { t3_thread_send: 1 }'
  got=$(t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    FM_SUPERVISOR_TARGET=thread-live FM_SUPERVISOR_BACKEND=t3code FM_DAEMON_PRIMARY_HARNESS=codex
    afk_enter "$1"
    escalate_add "$1" "event-one"
    escalate_add "$1" "event-two"
    escalate_flush "$1"; printf "first=%s\n" "$?"
    find "$1" -type f -exec touch -r "$3" {} +
    escalate_add "$1" "event-three"
    node -e "
const fs = require(\"fs\"), f = process.argv[1], w = JSON.parse(fs.readFileSync(f, \"utf8\"));
const t = w.threads[\"thread-live\"]; t.status = \"completed\"; t.activeRunId = null;
fs.writeFileSync(f, JSON.stringify(w));
" "$2"
    escalate_flush "$1"; printf "second=%s\n" "$?"
  ' "$state" "$T3_FAKE_WORLD" "$CASE_DIR/two-hours-ago" 2>&1)
  assert_contains "$got" "first=1" "an unconfirmed digest is not reported delivered: $got"
  assert_contains "$got" "second=0" "the frozen digest and the next generation are delivered: $got"
  [ ! -s "$state/.subsuper-escalations" ] || fail "every event was delivered, buffer still holds '$(cat "$state/.subsuper-escalations")'"
  [ ! -e "$state/.subsuper-escalations.frozen" ] || fail "a confirmed frozen generation must be cleared"
  [ "$(t3_fake_calls t3_thread_send | node -e '
const ids = require("fs").readFileSync(0, "utf8").trim().split("\n").map((l) => JSON.parse(l).clientRequestId);
process.stdout.write(ids.length === 3 && ids[0] === ids[1] && ids[1] !== ids[2] ? "ok" : ids.join(","));
')" = ok ] || fail "the frozen digest must be retried with its request id, then the new event sent once, got '$(t3_fake_calls t3_thread_send)'"
  node -e '
const w = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const texts = w.threads["thread-live"].items.filter((i) => i.type === "user_message").map((i) => i.text);
const count = (s) => texts.filter((t) => t.includes(s)).length;
if (count("event-one") !== 1 || count("event-two") !== 1 || count("event-three") !== 1) {
  console.error(JSON.stringify(texts)); process.exit(1);
}
' "$T3_FAKE_WORLD" || fail "each event must reach the supervisor thread exactly once"
  pass "away daemon on T3: an unconfirmed digest is frozen and retried verbatim; a later event goes in the next digest, each event once"
}

# Items buffered behind a frozen digest keep their own undelivered age once
# the frozen digest is delivered after a long outage: the age of the first of
# them, not the outage's age, and not a fresh window that would hide how long
# they have already waited.
test_frozen_flush_keeps_the_next_generation_arrival() {
  local state got age
  t3_case daemon-digest-restamp completed
  state="$CASE_DIR/state"
  mkdir -p "$state"
  t3_world_set 'w.dropTools = { t3_thread_send: 1 }'
  got=$(t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    FM_SUPERVISOR_TARGET=thread-live FM_SUPERVISOR_BACKEND=t3code FM_DAEMON_PRIMARY_HARNESS=codex
    afk_enter "$1"
    escalate_add "$1" "event-one"
    escalate_flush "$1"; printf "first=%s\n" "$?"
    old=$(( $(_now) - 7200 ))
    printf "%s\n" "$old" > "$1/.subsuper-escalations.since"
    { printf "since=%s\n" "$old"; tail -n +2 "$1/.subsuper-escalations.frozen"; } > "$1/frozen.tmp"
    mv "$1/frozen.tmp" "$1/.subsuper-escalations.frozen"
    real_now=$(declare -f _now)
    _now() { echo $(( $(date +%s) - 1740 )); }
    escalate_add "$1" "event-two"
    eval "$real_now"
    escalate_add "$1" "event-three"
    escalate_flush "$1"; printf "second=%s\n" "$?"
    printf "age=%s\n" "$(_oldest_line_age "$1/.subsuper-escalations")"
  ' "$state" 2>&1)
  assert_contains "$got" "first=1" "the lost digest is frozen, not delivered: $got"
  assert_contains "$got" "second=1" "the next generation defers on the supervisor turn the frozen digest started: $got"
  [ "$(cat "$state/.subsuper-escalations")" = "event-two
event-three" ] || fail "only the next generation stays buffered, got '$(cat "$state/.subsuper-escalations")'"
  age=$(printf '%s\n' "$got" | sed -n 's/^age=//p')
  [ "$age" -ge 1740 ] && [ "$age" -lt 1800 ] \
    || fail "items left behind a delivered frozen digest must keep the first one's arrival, not the outage's or a fresh window: $got"
  assert_absent "$state/.subsuper-escalations.next-since" "the next generation's arrival moves into its since-stamp"
  pass "away daemon on T3: a delivered frozen digest leaves the items behind it with the first one's undelivered age"
}

# A supervisor thread waiting on a pending request is not free to take a
# digest: the message would steer the turn that waits on the human, so the
# digest stays buffered until the request is answered.
test_daemon_defers_digest_while_supervisor_waits_on_request() {
  local state got
  t3_case daemon-supervisor-blocked completed
  state="$CASE_DIR/state"
  mkdir -p "$state"
  t3_world_set 'w.threads["thread-live"].runtimeRequests = [{ id: "req-1", kind: "user_input", status: "pending", questions: [] }]'
  got=$(t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    FM_SUPERVISOR_TARGET=thread-live FM_SUPERVISOR_BACKEND=t3code FM_DAEMON_PRIMARY_HARNESS=claude
    afk_enter "$1"
    inject_msg "worker needs attention" "$1"; rc=$?
    printf "%s:%s:%s" "$rc" "$INJECT_SUBMIT_ATTEMPTED" "$INJECT_LAST_FAILURE"
  ' "$state")
  case "$got" in 1:0:deferred*) ;; *) fail "a supervisor thread waiting on a pending request must defer the digest, got $got" ;; esac
  [ -z "$(t3_dispatch_types)" ] || fail "no digest may be sent while the supervisor waits on a request, got '$(t3_dispatch_types)'"
  t3_world_set 'w.threads["thread-live"].runtimeRequests[0].status = "resolved"'
  got=$(t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    FM_SUPERVISOR_TARGET=thread-live FM_SUPERVISOR_BACKEND=t3code FM_DAEMON_PRIMARY_HARNESS=claude
    inject_msg "worker needs attention" "$1"; printf "%s" "$?"
  ' "$state")
  [ "$got" = 0 ] || fail "once the request is answered the digest is delivered, got $got"
  [ "$(t3_dispatch_types)" = t3_thread_send ] || fail "the answered supervisor receives the digest once, got '$(t3_dispatch_types)'"
  pass "away daemon on T3: a supervisor thread waiting on a pending request defers digests until it is answered"
}

# The helper's own entry check resolves symlinks, so a Firstmate root reached
# through a symlinked path still drives T3; a kill that cannot read the
# thread's state fails closed instead of reporting it gone.
test_helper_through_symlinked_root_reaches_t3_and_kill_fails_closed() {
  local link out
  t3_case symlinked-root
  t3_world "$(t3_thread_json thread-live running false)"
  link="$CASE_DIR/root-link"
  ln -s "$ROOT" "$link"
  FM_CONFIG_OVERRIDE="$CONFIG" FM_STATE_OVERRIDE="$CASE_DIR/state" \
    bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source t3code || exit 1; fm_backend_t3code_kill thread-live' "$link" \
    || fail "a kill through a symlinked Firstmate root must close the thread"
  [ "$(t3_dispatch_types)" = "t3_thread_interrupt t3_thread_organize" ] \
    || fail "a kill through a symlinked root must interrupt, then archive, got '$(t3_dispatch_types)'"
  t3_world "$(t3_thread_json thread-live running false)"
  t3_world_set 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }'
  out=$(t3_run 'fm_backend_t3code_kill thread-live 2>/dev/null && echo closed || echo refused')
  [ "$out" = refused ] || fail "a kill that cannot read the thread must fail closed, got '$out'"
  pass "t3code helper: runs through a symlinked Firstmate root, and a kill that cannot read the thread fails closed"
}

# A stall reported while T3's verdict was unknown is the same stall once T3
# reads idle, so it is settled without a second possible-wedge report.
test_reported_unknown_stall_is_not_escalated_again_when_idle() {
  local state marker
  t3_case housekeeping-unknown-then-idle completed
  t3_unknown completed
  state="$CASE_DIR/state"; mkdir -p "$state"
  marker="$state/.subsuper-stale-worker"
  fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" \
    "t3_thread_id=thread-live" "harness=claude"
  printf 'working: waiting for results\n' > "$state/worker.status"
  t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    _now() { printf 1000; }
    LOG="$1/daemon.log"
    FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
    afk_enter "$1"
    handle_wake "stale: thread-live" "$1"
    printf 1 > "$1/.subsuper-stale-worker"
    housekeeping "$1"
  ' "$state" || fail "unknown housekeeping failed"
  assert_contains "$(cat "$state/.subsuper-escalations")" 'stale persisted 999s (possible wedge): thread-live' \
    "the stall is reported once while T3's verdict is unknown"
  : > "$state/.subsuper-escalations"
  t3_world_set 'w.failTools = {}'
  t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    _now() { printf 1000; }
    LOG="$1/daemon.log"
    FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
    housekeeping "$1"
  ' "$state" || fail "idle housekeeping failed"
  [ ! -s "$state/.subsuper-escalations" ] \
    || fail "a stall already reported while unknown must not be reported again once T3 reads idle, got '$(cat "$state/.subsuper-escalations")'"
  assert_absent "$marker" "the idle read settles the already-reported stall"
  pass "away daemon on T3: a stall reported while unknown is not reported again once T3 reads idle"
}

test_kill_interrupts_then_archives_and_tolerates_gone() {
  local archive down
  t3_case kill
  t3_run 'fm_backend_t3code_kill thread-live' || fail "kill of an idle thread should succeed"
  [ "$(t3_dispatch_types)" = t3_thread_organize ] || fail "kill of an idle thread must only archive, got '$(t3_dispatch_types)'"
  archive=$(t3_log_line_of 'r.tool === "t3_thread_organize"')
  [ "$(t3_request "$archive" 'r.arguments.action')" = archive ] || fail "kill must archive, never delete"
  [ "$(t3_log_line_of 'r.tool === "t3_thread_read" && r.arguments.threadId === "thread-live"')" -gt 0 ] || fail "kill must read the close back"
  t3_world "$(t3_thread_json thread-live running false)"
  : > "$LOG"
  t3_run 'fm_backend_t3code_kill thread-live' || fail "kill of a running thread should succeed"
  [ "$(t3_dispatch_types)" = "t3_thread_interrupt t3_thread_organize" ] || fail "kill must interrupt a running turn, then archive, got '$(t3_dispatch_types)'"
  : > "$LOG"
  t3_run 'fm_backend_t3code_kill thread-gone' || fail "kill of a thread the server lacks is success"
  [ -z "$(t3_dispatch_types)" ] || fail "a missing thread must call nothing"
  t3_world "$(t3_thread_json thread-live completed true)"
  : > "$LOG"
  t3_run 'fm_backend_t3code_kill thread-live' || fail "kill of an archived thread is success"
  [ -z "$(t3_dispatch_types)" ] || fail "an archived thread must call nothing"
  t3_world "$(t3_thread_json thread-live running false)"
  t3_world_set 'w.archiveKeepsRun = true; w.waitTimesOut = true'
  FM_T3CODE_ARCHIVE_TIMEOUT_MS=300 t3_run 'fm_backend_t3code_kill thread-live' >/dev/null 2>&1 && fail "an archive that leaves a run active must fail the kill"
  t3_world "$(t3_thread_json thread-live completed false)"
  t3_world_set 'w.failTools = { t3_thread_organize: { code: "boom", message: "archive failed" } }'
  t3_run 'fm_backend_t3code_kill thread-live' 2>/dev/null && fail "a failed archive must fail the kill"
  down=$(t3_down_config)
  FM_CONFIG_OVERRIDE="$down" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source t3code; fm_backend_t3code_kill thread-live' "$ROOT" 2>/dev/null \
    && fail "an unreachable server must fail the kill"
  pass "fm_backend_t3code_kill: interrupt then archive with a proven close, idempotent on archived and missing, loud on failure"
}

test_dispatcher_routes_and_validates_t3code_meta() {
  local state id out thread=mcp:1b6d0a1e-1e5a-4c2a-9c3b-0123456789ab
  t3_case dispatcher
  t3_world "$(t3_thread_json "$thread" completed false)"
  id=$(t3_uid t3taskz1)
  state="$CASE_DIR/state"; mkdir -p "$state"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$REPO" "project=$REPO" "harness=claude" "kind=scout" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-1"
  out=$(t3_run 'fm_backend_capture t3code "$1" 1' "$thread") || fail "dispatcher capture failed"
  [ "$out" = 't3code: status=completed run=none' ] || fail "dispatcher must route capture to the adapter, got '$out'"
  t3_run 'fm_backend_target_exists t3code "$1"' "$thread" || fail "dispatcher target_exists must route to the adapter"
  [ "$(t3_run 'fm_backend_busy_state t3code "$1"' "$thread")" = idle ] || fail "dispatcher busy_state must route to the adapter"
  [ "$(t3_run 'fm_backend_agent_state t3code "$1"' "$thread")" = alive ] || fail "dispatcher agent_state must route to the adapter"
  [ "$(t3_run 'fm_backend_composer_state t3code "$1" fm-x' "$thread")" = empty ] || fail "dispatcher composer_state must route to the adapter"
  [ "$(t3_run 'fm_backend_send_text_submit t3code "$1" hi 1 0 0 fm-x' "$thread")" = empty ] || fail "dispatcher send_text_submit must route to the adapter"
  out=$(t3_run 'fm_backend_validate_task_endpoint "$1" "$2" && printf "%s %s" "$FM_BACKEND_VALIDATED_BACKEND" "$FM_BACKEND_VALIDATED_TARGET"' "$state/$id.meta" "$id") \
    || fail "a well-formed t3code record must validate: $out"
  [ "$out" = "t3code $thread" ] || fail "validation must bind the thread id as the target, got '$out'"
  [ "$(t3_run 'fm_backend_resolve_selector "$1" "$2"' "fm-$id" "$state")" = "$thread" ] || fail "fm-<id> must resolve to t3_thread_id"
  [ "$(t3_run 'fm_backend_of_selector "$1" "$1" "$2"' "$thread" "$state")" = t3code ] || fail "a raw thread id selector must inherit backend=t3code"
  fm_write_meta "$state/$id.meta" "window=fm-$id" "endpoint_task_id=$id" "worktree=$REPO" "project=$REPO" "backend=t3code"
  out=$(t3_run 'fm_backend_validate_task_endpoint "$1" "$2"' "$state/$id.meta" "$id" 2>&1) && fail "a record without t3_thread_id must refuse"
  assert_contains "$out" "missing t3_thread_id" "the refusal must name the missing field"
  fm_write_meta "$state/$id.meta" "window=fm-$id" "endpoint_task_id=$id" "worktree=$REPO" "project=$REPO" "backend=t3code" "t3_thread_id=thread;rm"
  t3_run 'fm_backend_validate_task_endpoint "$1" "$2"' "$state/$id.meta" "$id" 2>/dev/null && fail "a thread id outside the id charset must refuse"
  [ "$(t3_run 'fm_backend_required_tools t3code')" = 'node treehouse' ] || fail "t3code requires node and treehouse"
  t3_run 'fm_backend_has_push t3code' || fail "t3code pushes through its bounded t3_thread_wait event wait"
  [ "$(t3_run 'fm_backend_event_session t3code "$1"' "$thread")" = t3code ] || fail "every T3 thread shares the home's one event session"
  [ "$(t3_run 'fm_backend_transition_target t3code t3code "$1"' "$thread")" = "$thread" ] || fail "a T3 transition names the thread id itself"
  pass "fm-backend dispatcher: routes every t3code primitive, validates and resolves t3_thread_id records, and joins the push wait"
}

test_harness_admission_and_typing_refusals() {
  local op out
  t3_case shared-spawn
  : > "$LOG"
  if out=$(t3_run 'fm_backend_t3code_send_literal thread-live text' 2>&1); then
    fail 'launch-time typing must refuse on T3'
  fi
  [ "$out" = 'error: backend=t3code has no pane to type into' ] || fail "the typing refusal changed: $out"
  [ ! -s "$LOG" ] || fail 'refused typing must not dispatch or read a thread'
  t3_run 'fm_backend_send_key t3code thread-live Enter' || fail 'runtime Enter remains a no-op'
  for op in claude codex grok pi muse opencode agy cursor gemini kimi devin; do
    t3_run 'fm_backend_validate_harness t3code "$1"' "$op" || fail "T3 must admit harness $op, which has a T3 driver"
  done
  for op in pi-signed rovo omp polytoken commandcode cortex; do
    if out=$(t3_run 'fm_backend_validate_harness t3code "$1"' "$op" 2>&1); then fail "T3 must refuse harness $op"; fi
    assert_contains "$out" "not '$op'" 'harness refusal must name the unsupported adapter'
  done
  pass 'T3 harness admission follows the adapter table and launch-time typing refuses without a thread read'
}

test_busy_classify_trusts_native_idle_and_busy() {
  local state id out
  t3_case busy-classify running
  id=$(t3_uid t3busyz1)
  state="$CASE_DIR/state"; mkdir -p "$state"
  out=$(t3_run '. "$0/bin/fm-busy-lib.sh"; fm_busy_classify t3code thread-live claude "$1" "$2"' "$id" "$state")
  [ "$out" = "busy t3code-native" ] || fail "a running t3code thread with no record must classify busy t3code-native, got '$out'"
  t3_world "$(t3_thread_json thread-live completed false)"
  out=$(t3_run '. "$0/bin/fm-busy-lib.sh"; fm_busy_classify t3code thread-live claude "$1" "$2"' "$id" "$state")
  [ "$out" = "idle t3code-native" ] || fail "a finished t3code thread with no record must classify idle t3code-native, got '$out'"
  t3_world "$(t3_thread_json thread-live failed false)"
  out=$(t3_run '. "$0/bin/fm-busy-lib.sh"; fm_busy_classify t3code thread-live claude "$1" "$2"' "$id" "$state")
  [ "$out" = "unknown t3code-native" ] || fail "a failed run must preserve native uncertainty, got '$out'"
  pass "fm_busy_classify: t3code native busy, idle, and unknown are trusted without a record"
}

test_stale_classifier_resolves_t3_thread() {
  local state out declaration
  t3_case stale-task-mapping
  state="$CASE_DIR/state"; mkdir -p "$state"
  fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" "t3_thread_id=thread-live"
  for declaration in 'paused: waiting for upstream release' 'captain-held: awaiting captain review'; do
    printf '%s\n' "$declaration" > "$state/worker.status"
    out=$(t3_run '. "$0/bin/fm-supervise-daemon.sh"; classify_stale thread-live "$1"' "$state")
    assert_contains "$out" "pause|" "a T3 thread must resolve its task's declared wait"
    assert_contains "$out" "$declaration" "stale classification must read the task status"
  done
  pass "T3 stale lookup honors paused and captain-held declarations"
}

test_native_restart_rearms_undelivered_stale_warning() {
  local session state home marker first out
  for session in completed failed; do
    t3_case "restart-unknown-$session" "$session"
    t3_unknown "$session"
    home="$CASE_DIR/home"; state="$home/state"
    mkdir -p "$state"
    marker="$state/.subsuper-stale-worker"
    fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" \
      "t3_thread_id=thread-live" "harness=claude"
    printf 'working: waiting for results\n' > "$state/worker.status"
    (
      export FM_HOME="$home" FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$CONFIG"
      export FM_TEST_HARNESS=grok
      export FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5 FM_MAX_DEFER_SECS=0
      "$ROOT/bin/fm-afk-launch.sh" enter --words 'supervise pending work' >/dev/null \
        && "$ROOT/bin/fm-afk-launch.sh" start-native || exit 1
      t3_run '
        . "$0/bin/fm-supervise-daemon.sh"
        _now() { printf 1000; }
        LOG="$1/daemon.log"
        handle_wake "stale: thread-live" "$1"
        printf 1 > "$1/.subsuper-stale-worker"
        housekeeping "$1"
      ' "$state" || exit 1
      [ -s "$state/.subsuper-escalations" ] || exit 1
      # The native daemon has stopped without delivering its buffer. Stop keeps
      # the delivery buffer for the return/catch-up path but ends the session's
      # per-task episode state: the stale clock and its report marker are gone.
      "$ROOT/bin/fm-afk-launch.sh" stop || exit 1
      [ -s "$state/.subsuper-escalations" ] || exit 1
      [ ! -e "$state/.subsuper-reported-stale-worker" ] || exit 1
      [ ! -e "$marker" ] || exit 1
      # A warning already delivered for another condition is the same
      # session-scoped episode state; the next entry clears it too.
      printf 900 > "$state/.subsuper-reported-stale-delivered"
      "$ROOT/bin/fm-afk-launch.sh" enter --words 'supervise pending work' >/dev/null || exit 1
      first=$(cat "$state/.subsuper-escalations")
      # Failed startup must restore both the queue and the markers it captured.
      bash -c '
        . "$0/bin/fm-afk-launch.sh"
        fm_afk_launch_record_write() { return 1; }
        ! fm_afk_launch_main start-native
      ' "$ROOT" || exit 1
      [ "$(cat "$state/.subsuper-escalations")" = "$first" ] || exit 1
      [ -f "$state/.subsuper-reported-stale-delivered" ] || exit 1
      "$ROOT/bin/fm-afk-launch.sh" start-native || exit 1
      assert_absent "$state/.subsuper-escalations" "fresh startup must discard the old queue"
      assert_absent "$state/.subsuper-reported-stale-worker" "discarding an undelivered warning must re-arm reporting"
      assert_absent "$state/.subsuper-reported-stale-delivered" "startup must drop the prior session's suppression markers"
      [ ! -e "$marker" ] || fail "restart must drop the prior session's stale clock"
      out=$(t3_run 'fm_backend_t3code_busy_state thread-live')
      [ "$out" = unknown ] || fail "the restarted thread must remain unknown"
      # The still-unknown thread is re-derived on THIS session's fresh clock: a
      # new stale wake opens a new episode at 1000, so the recheck reports its
      # own 100s, never the prior session's 999s.
      t3_run '
        . "$0/bin/fm-supervise-daemon.sh"
        _now() { printf 1000; }
        LOG="$1/daemon.log"
        handle_wake "stale: thread-live" "$1"
        housekeeping "$1"
        _now() { printf 1100; }
        housekeeping "$1"
        housekeeping "$1"
      ' "$state" || exit 1
      [ "$(cat "$marker")" = 1000 ] || fail "the new session must restart the stale clock"
      [ "$(wc -l < "$state/.subsuper-escalations" | tr -d "[:space:]")" = 1 ] \
        || fail "persistent uncertainty must queue exactly one replacement warning"
      assert_contains "$(cat "$state/.subsuper-escalations")" \
        'stale persisted 100s (possible wedge): thread-live' "restart must re-derive the stale condition on a fresh clock"
      # Once that replacement is delivered, uncertainty must not report again.
      t3_run '
        . "$0/bin/fm-supervise-daemon.sh"
        _now() { printf 1200; }
        LOG="$1/daemon.log"
        inject_msg() { printf "%s\n" "$1" >> "$2/delivered.log"; }
        escalate_flush "$1" || exit 1
        housekeeping "$1"
        housekeeping "$1"
      ' "$state" || exit 1
      [ ! -s "$state/.subsuper-escalations" ] || fail "a delivered warning must stay suppressed"
      [ "$(wc -l < "$state/delivered.log" | tr -d "[:space:]")" = 1 ] || exit 1
    ) || fail "$session restart lost or duplicated the stale warning"
  done
  pass "native restart clears session episode state and re-derives T3 stale warnings once on a fresh clock"
}

test_housekeeping_preserves_unknown_stale_recheck() {
  local session state marker out first
  for session in completed failed; do
    t3_case "housekeeping-unknown-$session" "$session"
    t3_unknown "$session"
    state="$CASE_DIR/state"; mkdir -p "$state"
    marker="$state/.subsuper-stale-worker"
    fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" \
      "t3_thread_id=thread-live" "harness=claude"
    printf 'working: waiting for results\n' > "$state/worker.status"
    out=$(t3_run 'fm_backend_t3code_busy_state thread-live')
    [ "$out" = unknown ] || fail "$session fixture must have unknown busy state, got $out"
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      afk_enter "$1"
      handle_wake "stale: thread-live" "$1"
      printf 1 > "$1/.subsuper-stale-worker"
      housekeeping "$1"
    ' "$state" || fail "$session housekeeping failed"
    assert_present "$marker" "$session uncertainty must preserve the pending stale recheck"
    [ "$(cat "$marker")" = 1 ] || fail "$session uncertainty must not reset stale aging"
    assert_contains "$(cat "$state/.subsuper-escalations")" \
      'stale persisted 999s (possible wedge): thread-live' \
      "$session uncertainty must report the overdue possible wedge"
    first=$(cat "$state/.subsuper-escalations")
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
      housekeeping "$1"
    ' "$state" || fail "repeated $session housekeeping failed"
    [ "$(cat "$state/.subsuper-escalations")" = "$first" ] \
      || fail "$session uncertainty must not grow the escalation buffer on repeated passes"
    : > "$state/.subsuper-escalations"
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "post-delivery $session housekeeping failed"
    [ ! -s "$state/.subsuper-escalations" ] \
      || fail "$session uncertainty must not repeat the alert after the buffer is delivered"
    assert_present "$marker" "$session recheck must remain pending after reporting"

    # A transient read failure is uncertainty, not thread removal.
    t3_world_set 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }'
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
      handle_wake "stale: thread-live" "$1"
    ' "$state" || fail "read-failure $session housekeeping failed"
    t3_unknown "$session"
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "post-read-failure $session housekeeping failed"
    assert_present "$marker" "a transient $session read failure must keep the stale recheck pending"
    assert_present "$state/.subsuper-reported-stale-worker" "a transient $session read failure must keep the report marker"
    [ ! -s "$state/.subsuper-escalations" ] \
      || fail "a transient $session read failure must not report the same wedge again"

    # Only positive resumed-work proof can clear the retained marker.
    t3_world_set 'w.failTools = {}; w.threads["thread-live"].status = "running"; w.threads["thread-live"].activeRunId = "run-1"'
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "resumed $session housekeeping failed"
    assert_absent "$marker" "a confirmed running thread must clear stale tracking"
    # A subsequent unknown condition must report again after resumed work.
    FM_T3_STATUS="$session" t3_world_set 'w.threads["thread-live"].status = process.env.FM_T3_STATUS; w.threads["thread-live"].activeRunId = null'
    t3_unknown "$session"
    printf 1 > "$marker"
    : > "$state/.subsuper-escalations"
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "rearmed $session housekeeping failed"
    assert_contains "$(cat "$state/.subsuper-escalations")" 'possible wedge' \
      "$session uncertainty after resumed work must re-arm reporting"
    t3_world_set 'w.failTools = {}; delete w.threads["thread-live"]'
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "gone $session housekeeping failed"
    assert_absent "$marker" "a gone thread must clear stale tracking"
    assert_absent "$state/.subsuper-reported-stale-worker" "a gone thread must re-arm reporting"
    t3_world "$(t3_thread_json thread-live "$session" true)"
    printf 1 > "$marker"
    : > "$state/.subsuper-escalations"
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "archived $session housekeeping failed"
    assert_absent "$marker" "an archived thread must clear stale tracking"
    [ ! -s "$state/.subsuper-escalations" ] || fail "an archived $session thread must not report a possible wedge"
    t3_world "$(t3_thread_json thread-live "$session" false)"
    t3_unknown "$session"
    printf 1 > "$marker"
    : > "$state/.subsuper-escalations"
    t3_run '
      . "$0/bin/fm-supervise-daemon.sh"
      _now() { printf 1000; }
      LOG="$1/daemon.log"
      FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
      housekeeping "$1"
    ' "$state" || fail "recreated $session housekeeping failed"
    assert_contains "$(cat "$state/.subsuper-escalations")" 'possible wedge' \
      "$session uncertainty after a dead thread must re-arm reporting"
  done
  pass "away housekeeping preserves unknown stale rechecks and reports possible wedges until work resumes"
}

# Drive the real watcher with an unchanged transcript and an expired wedge
# timer. The pipeline fixture binds to a real repository's branch and HEAD,
# so fm-crew-state.sh performs its ordinary run attribution.
# [turn] is `hung` to age the latest turn boundary past the busy-turn bound;
# `hung-working` also gives that old turn an agent tool call touched just now
# (3 Dec: a worker whose one turn outlived the bound while it kept working was
# reported stuck every few minutes), and `hung-prompted` gives it only a
# prompt queued just now, which is not the agent's own progress.
test_t3_stale_watcher() {  # <thread-status> <absorb|surface|dead> [harness] [fresh] [turn]
  local session=$1 expected=$2 harness=${3:-codex} state fb hash out _
  local fresh=${4:-} turn=${5:-} busy_bound=3600 turn_at
  local thread=mcp:6a0e1f2b-3c4d-4a5b-8c6d-0123456789ab key
  key=$(window_key "$thread")
  t3_case "watch-$session-$harness-$fresh-$turn" "$session"
  t3_world "$(t3_thread_json "$thread" "$session" false)"
  # The spawn record below is aged past the bound, so only T3's own run
  # boundary can keep a running thread under it.
  turn_at=$(node -e 'process.stdout.write(new Date().toISOString())')
  case "$turn" in hung*) turn_at=2000-01-01T00:00:00.000Z ;; esac
  FM_T3_TURN_AT="$turn_at" t3_world_set 'const run = Object.values(w.threads)[0].runs[0]; run.startedAt = process.env.FM_T3_TURN_AT; run.completedAt = Object.values(w.threads)[0].activeRunId ? null : process.env.FM_T3_TURN_AT'
  case "$turn" in
    hung-working) t3_world_set 'const t = Object.values(w.threads)[0]; for (const it of t.items) { it.runId = "run-1"; it.updatedAt = "2000-01-01T00:00:00.000Z"; } t.items.push({ type: "dynamic_tool", status: "running", text: "long check", runId: "run-1", updatedAt: new Date().toISOString() })' ;;
    hung-prompted) t3_world_set 'const t = Object.values(w.threads)[0]; for (const it of t.items) { it.runId = "run-1"; it.updatedAt = "2000-01-01T00:00:00.000Z"; } t.items.push({ type: "user_message", status: "pending", text: "Firstmate instruction waiting", runId: "run-1", updatedAt: new Date().toISOString() })' ;;
  esac

  state="$CASE_DIR/state"; fb="$CASE_DIR/fakebin"; out="$CASE_DIR/watch.out"
  mkdir -p "$state" "$fb" "$CASE_DIR/data"
  fm_git_init_commit "$REPO"
  git -C "$REPO" checkout -qb fm/worker
  fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" \
    "t3_thread_id=$thread" "worktree=$REPO" "project=$REPO" "harness=$harness" "kind=ship"
  if [ "$fresh" = fresh ]; then
    busy_bound=999999
  else
    touch -t 200001010000 "$state/worker.meta"
  fi
  # No validation run is attributed: the deferral reads the T3 thread alone.
  : > "$CASE_DIR/run.toon"
  cat > "$fb/no-mistakes" <<'SH'
#!/usr/bin/env bash
case "$*" in
  'axi status'*) cat "$FM_T3_TEST_RUN" ;;
  'daemon status') printf 'daemon running (pid 4242)\n' ;;
esac
SH
  chmod +x "$fb/no-mistakes"
  hash=$(t3_run 'fm_backend_capture t3code "$1" 40' "$thread")
  hash=$(printf '%s' "$hash" | { if command -v md5 >/dev/null 2>&1; then md5 -q; else md5sum | cut -d' ' -f1; fi; })
  printf '%s' "$hash" > "$state/.hash-$key"
  printf '%s' "$hash" > "$state/.stale-$key"
  printf '3\n' > "$state/.count-$key"
  printf '1\n' > "$state/.stale-since-$key"
  printf '3\n' > "$state/.wedge-escalations-$key"
  PATH="$fb:$PATH" FM_T3_TEST_RUN="$CASE_DIR/run.toon" \
    FM_CONFIG_OVERRIDE="$CONFIG" FM_HOME="$CASE_DIR" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$CASE_DIR/data" \
    FM_POLL=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 FM_BUSY_TURN_MAX_SECS="$busy_bound" \
    FM_STALE_ESCALATE_SECS=1 FM_WEDGE_DEMAND_INSPECT_COUNT=3 \
    "$ROOT/bin/fm-watch.sh" > "$out" 2>&1 &
  WATCH_PID=$!
  for _ in $(seq 1 600); do
    kill -0 "$WATCH_PID" 2>/dev/null || break
    if [ "$fresh" = fresh ] && [ ! -e "$state/.stale-since-$key" ]; then
      fail "an unknown busy verdict erased the errored thread's pending recheck"
    fi
    if [ "$expected" = absorb ] && [ "$(cat "$state/.stale-since-$key" 2>/dev/null)" != 1 ] \
        && [ -s "$state/.stale-since-$key" ]; then break; fi
    sleep 0.1
  done
  if [ "$expected" = absorb ]; then
    kill -0 "$WATCH_PID" 2>/dev/null || fail "a running T3 session woke firstmate: $(cat "$out")"
    [ "$(cat "$state/.stale-since-$key" 2>/dev/null)" != 1 ] || fail "watcher never reset the expired timer"
    # Like the other deferrals, the consult resets the idle timer and leaves
    # the escalation count to the next transcript change.
    assert_absent "$state/.wake-queue" "a running T3 session must not queue a wake"
    kill "$WATCH_PID" 2>/dev/null || true
  elif [ "$expected" = dead ]; then
    # A stopped or failed session is a dead agent: the shared dead-record probe
    # reports it once instead of aging it on the wedge ladder.
    assert_contains "$(cat "$out")" 'agent dead' "a stopped or failed T3 session must be reported as a dead agent"
  else
    assert_contains "$(cat "$out")" 'demand-deep-inspection' "a T3 thread that is not running must still escalate"
  fi
  wait "$WATCH_PID" 2>/dev/null || true
  WATCH_PID=
  pass "T3 stale watcher: harness=$harness status=$session turn=${turn:-fresh} -> $expected"
}

test_control_lib_tables() {
  bash -c '. "$0/bin/fm-control-lib.sh"; fm_control_backend_supports_key t3code Escape && fm_control_backend_supports_key t3code Enter && fm_control_backend_supports_key t3code C-c && ! fm_control_backend_supports_key t3code C-u && fm_control_backend_state_verified t3code' "$ROOT" \
    || fail "control-lib must accept Enter/Escape/C-c, refuse C-u, and treat t3code as state-verified"
  bash -c '. "$0/bin/fm-control-lib.sh"; ! fm_control_backend_exit_supported t3code && fm_control_backend_exit_supported tmux && fm_control_backend_exit_supported herdr' "$ROOT" \
    || fail "control-lib must refuse exit on t3code, and only on t3code"
  bash -c '. "$0/bin/fm-control-lib.sh"; fm_control_backend_relaunch_supported tmux && fm_control_backend_relaunch_supported herdr && ! fm_control_backend_relaunch_supported t3code' "$ROOT" \
    || fail "control-lib must keep replacement launches on tmux and herdr and refuse them on t3code"
  pass "fm-control-lib: t3code key set, state-verified, no-exit, and no-replacement membership"
}

# A recorded t3code scout for the control plane: the fake thread in the given
# V2 status, the ordinary meta lines, and a brief so relaunch's own checks are
# the ones that decide.
make_t3_control_task() {  # <case-name> <id> <thread-id> <thread-status>
  t3_case "$1" "$4"
  t3_world "$(t3_thread_json "$3" "$4" false)"
  CTRL_PROJ="$CASE_DIR/project"; CTRL_WT="$CASE_DIR/wt"; CTRL_DATA="$CASE_DIR/data"; CTRL_STATE="$CASE_DIR/state"
  fm_git_worktree "$CTRL_PROJ" "$CTRL_WT" "fm/$2"
  mkdir -p "$CTRL_DATA/$2" "$CTRL_STATE" "$CASE_DIR/home/state"
  write_spawn_brief "$CTRL_DATA" "$2"
  touch "$CTRL_STATE/.last-watcher-beat"
  fm_write_meta "$CTRL_STATE/$2.meta" \
    "window=fm-$2" "endpoint_task_id=$2" "worktree=$CTRL_WT" "project=$CTRL_PROJ" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=t3code" "t3_thread_id=$3" "t3_project_id=proj-1" \
    "decisions_reviewed=1" "decision_keys="
}

run_t3_control() {  # <id> <verb> [args...]
  FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_CONTROL_POLL=0.05 FM_CONTROL_EXIT_WAIT=3 FM_CONTROL_LAUNCH_WAIT=1 \
    "$ROOT/bin/fm-control.sh" "$@" 2>&1
}

test_control_exit_refused_before_any_call() {
  local id out rc thread=mcp:7a1b2c3d-4e5f-4a6b-8c7d-0123456789ab
  id=$(t3_uid t3exitz1)
  make_t3_control_task control-exit "$id" "$thread" running
  out=$(run_t3_control "$id" exit); rc=$?
  expect_code 1 "$rc" "exit on a t3code task must refuse"$'\n'"$out"
  assert_contains "$out" "no session stop" "the refusal must name the missing session stop"
  assert_contains "$out" "'interrupt' ends the running turn" "the refusal must name the verb that works"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused exit must send nothing to T3, not even an interrupt, got '$(t3_dispatch_types)'"
  assert_present "$CTRL_STATE/$id.meta" "a refused exit preserves the task record"
  [ "$(t3_run 'fm_backend_busy_state t3code "$1"' "$thread")" = busy ] || fail "the running turn must be untouched"
  out=$(run_t3_control "$id" interrupt); rc=$?
  expect_code 0 "$rc" "interrupt on a t3code task should succeed"$'\n'"$out"
  case "$(t3_dispatch_types)" in t3_thread_interrupt*) ;; *) fail "interrupt must call t3_thread_interrupt, got '$(t3_dispatch_types)'" ;; esac
  assert_contains "$out" "cancel=confirmed" "T3's own confirmation of the run's end must reach the interrupt verdict"
  [ "$(t3_run 'fm_backend_busy_state t3code "$1"' "$thread"):$(t3_run 'fm_backend_agent_state t3code "$1"' "$thread")" = idle:alive ] \
    || fail "an interrupted thread is idle and alive"
  pass "fm-control.sh backend=t3code: exit refuses before any call (V2 has no session stop); interrupt ends the turn natively"
}

test_control_relaunch_refused_before_any_dispatch() {
  local id out rc thread=mcp:8b2c3d4e-5f6a-4b7c-9d8e-123456789abc fb
  id=$(t3_uid t3relaunchz1)
  make_t3_control_task control-relaunch "$id" "$thread" running
  out=$(run_t3_control "$id" relaunch --note "why"); rc=$?
  expect_code 1 "$rc" "relaunch on a t3code task must refuse"$'\n'"$out"
  assert_contains "$out" "keeps its conversation" "the refusal must name why no fresh agent can replace it"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused relaunch must send nothing to T3, got '$(t3_dispatch_types)'"
  assert_present "$CTRL_STATE/$id.meta" "a refused relaunch preserves the task record"
  assert_absent "$CTRL_STATE/$id.control-relaunch" "a refused relaunch opens no transaction journal"
  [ "$(t3_run 'fm_backend_agent_state t3code "$1"' "$thread")" = alive ] || fail "the running agent must be untouched"
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  out=$( HOME="$SPAWN_HOME" PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$CTRL_WT" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_PROJECTS_OVERRIDE="$CASE_DIR/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" --relaunch 2>&1 ); rc=$?
  expect_code 1 "$rc" "fm-spawn --relaunch on a t3code task must refuse on its own"$'\n'"$out"
  assert_contains "$out" "cannot launch a replacement agent" "the launch owner's refusal must name the missing replacement"
  [ -z "$(t3_dispatch_types)" ] || fail "the launch owner's refusal must send nothing to T3, got '$(t3_dispatch_types)'"
  pass "fm-control.sh relaunch backend=t3code: refused before anything is stopped, by the control plane and by the launch owner"
}

# Without per-thread environment and instructions (upstream T3) every harness
# is refused before anything is leased, claude and codex included, a
# secondmate as much as a worker, and the project's own Claude and Codex
# files stay exactly as found.
test_spawn_refuses_t3_without_thread_channels() {
  local harness model id out rc home
  for harness in claude codex; do
    case "$harness" in claude) model=claude-sonnet-5 ;; codex) model=gpt-5.6-sol ;; esac
    id=$(t3_uid "t3nochanz$harness")
    t3_case "spawn-no-channels-$harness"
    t3_world_set 'delete w.threadFacts'
    t3_worker_setup "$id"
    mkdir -p "$WORKER_PROJ/.codex"
    printf 'model = "project-model"\n' > "$WORKER_PROJ/.codex/config.toml"
    printf 'project instructions\n' > "$WORKER_PROJ/CLAUDE.local.md"
    git -C "$WORKER_PROJ" add .codex/config.toml CLAUDE.local.md
    git -C "$WORKER_PROJ" -c user.name=t -c user.email=t@example.invalid commit -qm "project agent files"
    out=$(t3_worker_spawn "$id" "$harness" --model "$model"); rc=$?
    expect_code 1 "$rc" "a $harness worker on a T3 without per-thread channels must refuse"$'\n'"$out"
    assert_contains "$out" "does not advertise threadEnvironment and threadInstructions" "the $harness refusal names both missing capabilities"
    assert_contains "$out" "use the T3 Code fork" "the $harness refusal names the fix"
    [ -z "$(t3_dispatch_types)" ] || fail "the $harness refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
    [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "the $harness refusal must come before the slot is leased"
    assert_absent "$CASE_DIR/state/$id.meta" "a refused $harness spawn records nothing"
    [ "$(cat "$WORKER_PROJ/.codex/config.toml")" = 'model = "project-model"' ] || fail "a refused $harness spawn changed the project's Codex config"
    [ "$(cat "$WORKER_PROJ/CLAUDE.local.md")" = 'project instructions' ] || fail "a refused $harness spawn changed the project's CLAUDE.local.md"
    [ -z "$(git -C "$WORKER_PROJ" status --porcelain)" ] || fail "a refused $harness spawn left the project dirty: $(git -C "$WORKER_PROJ" status --porcelain)"
    id=$(t3_uid "t3nochansmz$harness")
    home="$CASE_DIR/sm-home"
    make_t3_secondmate_home "$home" "$id"
    : > "$LOG"
    out=$(spawn_t3_secondmate "$id" "$home" "$harness" "$model"); rc=$?
    expect_code 1 "$rc" "a $harness secondmate on a T3 without per-thread channels must refuse"$'\n'"$out"
    assert_contains "$out" "use the T3 Code fork" "the $harness secondmate refusal names the fix"
    [ -z "$(t3_dispatch_types)" ] || fail "the $harness secondmate refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
    [ ! -e "$home/config/t3code-token" ] || fail "a refused $harness secondmate spawn must not link the credential into the home"
    assert_absent "$CASE_DIR/home/state/$id.meta" "a refused $harness secondmate spawn records nothing"
  done
  pass "fm-spawn.sh --backend t3code: a T3 without per-thread environment and instructions is refused for claude and codex workers and secondmates before any mutation"
}
# The channel statement rides the thread, so a claude worker never writes
# CLAUDE.local.md: one the project tracks, or a symlink in the leased
# worktree, stays exactly as found.
test_spawn_claude_leaves_project_claude_local_md_alone() {
  local id out rc target
  id=$(t3_uid t3claudetrk1)
  t3_case spawn-claude-tracked
  t3_worker_setup "$id"
  # Spawn freshens the slot onto origin's branch, which tracks the file.
  printf 'project instructions\n' > "$WORKER_PROJ/CLAUDE.local.md"
  git -C "$WORKER_PROJ" add CLAUDE.local.md
  git -C "$WORKER_PROJ" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null commit -qm "track local instructions"
  git -C "$WORKER_PROJ" push -q origin HEAD
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a claude t3code spawn must launch in a slot whose project tracks CLAUDE.local.md"$'\n'"$out"
  [ "$(cat "$WORKER_WT/CLAUDE.local.md")" = 'project instructions' ] || fail "the project's tracked CLAUDE.local.md must stay as found"
  [ -z "$(git -C "$WORKER_WT" status --porcelain -- CLAUDE.local.md)" ] || fail "the tracked CLAUDE.local.md must stay unmodified"
  assert_contains "$(t3_launch_field 'a.instructions')" "task worker launched by Firstmate" "the channel statement rides the launch instructions"
  id=$(t3_uid t3claudelink)
  t3_case spawn-claude-symlink
  t3_worker_setup "$id"
  target="$CASE_DIR/project-instructions"
  printf 'keep these instructions\n' > "$target"
  ln -s "$target" "$WORKER_WT/CLAUDE.local.md"
  printf 'CLAUDE.local.md\n' >> "$(git -C "$WORKER_WT" rev-parse --git-path info/exclude)"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a claude t3code spawn must launch beside a symlinked CLAUDE.local.md"$'\n'"$out"
  [ "$(cat "$target")" = 'keep these instructions' ] || fail "the symlink's target must be left untouched"
  [ -L "$WORKER_WT/CLAUDE.local.md" ] || fail "the symlink must remain"
  pass "fm-spawn.sh --backend t3code claude: a tracked or symlinked CLAUDE.local.md stays as found while the statement rides the thread"
}
# The environment rides the thread, so a codex worker never writes Codex
# config: one the project tracks stays exactly as found.
test_codex_worker_leaves_project_codex_config_alone() {
  local id out rc
  id=$(t3_uid t3codexmainz)
  t3_case codex-tracked-config
  t3_worker_setup "$id"
  # Spawn freshens the slot onto origin's branch, which tracks the file.
  mkdir -p "$WORKER_PROJ/.codex"
  printf 'model = "project-model"\n' > "$WORKER_PROJ/.codex/config.toml"
  git -C "$WORKER_PROJ" add .codex/config.toml
  git -C "$WORKER_PROJ" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null commit -qm codex
  git -C "$WORKER_PROJ" push -q origin HEAD
  out=$(t3_worker_spawn "$id" codex --model gpt-5.6-sol); rc=$?
  expect_code 0 "$rc" "a codex worker must launch beside the project's own Codex config"$'\n'"$out"
  [ "$(cat "$WORKER_PROJ/.codex/config.toml")" = 'model = "project-model"' ] || fail "the main checkout's Codex config must be untouched"
  [ "$(cat "$WORKER_WT/.codex/config.toml")" = 'model = "project-model"' ] || fail "the slot's tracked Codex config must be untouched"
  [ -z "$(git -C "$WORKER_WT" status --porcelain -- .codex)" ] || fail "the slot's tracked Codex config must stay unmodified"
  [ "$(git -C "$WORKER_WT" ls-files -v -- .codex/config.toml)" = "H .codex/config.toml" ] || fail "the tracked Codex config must keep ordinary Git tracking"
  [ "$(t3_launch_field 'a.environment.FM_TASK_ID')" = "$id" ] || fail "the environment rides the thread"
  pass "fm-spawn.sh --backend t3code codex: the project's tracked Codex config stays as found while the environment rides the thread"
}
test_spawn_leases_slot_creates_thread_and_starts_launch_turn() {
  local proj wt data state id out fb thread
  id=$(t3_uid t3spawnz1)
  t3_task_id "$id"
  t3_case spawn
  proj="$CASE_DIR/spawn-project"
  wt="$CASE_DIR/spawn-wt"
  data="$CASE_DIR/data"
  state="$CASE_DIR/state"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$CASE_DIR/home/state"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  FM_T3_PROJ="$proj" t3_world_set 'w.projects[0].workspaceRoot = process.env.FM_T3_PROJ'
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$wt" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_PROJECTS_OVERRIDE="$CASE_DIR/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --model claude-sonnet-5 --effort high --backend t3code 2>&1 )
  expect_code 0 $? "fm-spawn.sh --backend t3code should succeed against the fake T3 server"$'\n'"$out"
  assert_contains "$out" "spawned $id harness=claude kind=ship mode=no-mistakes yolo=off window=fm-$id worktree=$wt" \
    "spawn output missing the T3 window alias and worktree summary"
  assert_grep "backend=t3code" "$state/$id.meta" "meta missing backend=t3code"
  assert_grep "window=fm-$id" "$state/$id.meta" "meta missing the stable window alias"
  assert_grep "t3_project_id=proj-1" "$state/$id.meta" "meta missing the matched T3 project id"
  assert_grep "worktree=$wt" "$state/$id.meta" "meta missing the leased worktree"
  thread=$(bash -c '. "$1"; fm_meta_get "$2" t3_thread_id' _ "$ROOT/bin/fm-backend.sh" "$state/$id.meta")
  case "$thread" in mcp:*) ;; *) fail "meta t3_thread_id should be the id T3 assigned, got '$thread'" ;; esac
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_send" ] || fail "spawn must launch an idle thread, then send the brief, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args === "get --lease --lease-holder '"$id"'" && r.cwd === "'"$proj"'"')" -gt 0 ] \
    || fail "spawn must lease the slot with treehouse get --lease --lease-holder <id> from the project"
  local create turn
  create=$(t3_log_line_of 'r.tool === "t3_thread_launch"')
  turn=$(t3_log_line_of 'r.tool === "t3_thread_send"')
  [ "$(t3_request "$create" 'r.arguments.workspaceStrategy.type')" = existing_worktree ] || fail "the launch must bind an existing worktree"
  [ "$(t3_request "$create" 'r.arguments.workspaceStrategy.worktreePath')" = "$wt" ] || fail "the launch must point at the leased worktree"
  [ "$(t3_request "$create" 'r.arguments.workspaceStrategy.branch')" = "fm/$id" ] || fail "the launch must carry the slot's branch"
  [ "$(t3_request "$create" 'r.arguments.title')" = "fm-$id" ] || fail "with no backlog item to read, the launch title falls back to the window alias"
  [ "$(t3_request "$create" 'r.arguments.runtimeMode')" = full-access ] || fail "the launch must run full-access"
  [ "$(t3_request "$create" 'r.arguments.modelSelection')" = '{"instanceId":"claudeAgent","model":"claude-sonnet-5","options":[{"id":"effort","value":"high"}]}' ] \
    || fail "the launch must carry --model/--effort as the model selection"
  [ "$(t3_request "$turn" 'r.arguments.threadId')" = "$thread" ] || fail "the brief must go to the launched thread"
  assert_contains "$(t3_request "$turn" 'r.arguments.message')" "FIRSTMATE_OP: v1 launch-brief:" "the first message must carry the encoded launch brief"
  assert_contains "$(t3_request "$turn" 'r.arguments.message')" "Verify the T3 lifecycle behavior under test." "the first message must carry the brief body"
  assert_present "$wt/.claude/settings.local.json" "spawn must still arm the Claude busy hooks in the worktree before the launch turn"
  local settings="$wt/.claude/settings.local.json"
  [ "$(t3_json_field "$settings" 'Object.keys(d.hooks).sort().join(" ")')" = "PreToolUse SessionEnd Stop StopFailure UserPromptSubmit" ] \
    || fail "the worktree settings must carry the busy hooks and the kill guard, got hooks '$(t3_json_field "$settings" 'Object.keys(d.hooks || {})')'"
  [ "$(t3_json_field "$settings" 'd.hooks.PreToolUse[0].matcher')" = "Bash|Monitor" ] || fail "the kill guard must check every shell command tool"
  local refusal refusal_status
  refusal=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"pkill -f fm-kill-guard-probe"}}' \
    | sh -c "$(t3_json_field "$settings" 'd.hooks.PreToolUse[0].hooks[0].command')" 2>&1 >/dev/null)
  refusal_status=$?
  expect_code 2 "$refusal_status" "the worker's kill guard hook must block pkill with Claude's blocking exit code: $refusal"
  assert_contains "$refusal" "Refused before it ran: pkill picks processes by name or pattern." "the kill guard hook must name why pkill was refused"
  [ "$(t3_json_field "$settings" 'd.env')" = undefined ] || fail "the environment rides the thread, not the settings file"
  t3_excluded "$wt" .claude/settings.local.json || fail "the settings file must be git-excluded"
  [ "$(t3_request "$create" 'r.arguments.environment.GOTMPDIR')" = "/tmp/fm-$id/gotmp" ] || fail "the thread environment must carry GOTMPDIR"
  [ "$(t3_request "$create" 'r.arguments.environment.FM_TASK_ID')" = "$id" ] || fail "a ship worker's thread environment must carry FM_TASK_ID"
  [ "$(t3_request "$create" 'r.arguments.environment.FM_TASK_INBOX')" = "$state/$id.inbox" ] || fail "a ship worker's thread environment must carry its steering inbox"
  [ "$(t3_request "$create" 'r.arguments.environment.FM_HOME')" = "$CASE_DIR/home" ] || fail "a ship worker's thread environment must carry the active home"
  [ "$(t3_request "$create" 'r.arguments.environment.GIT_CONFIG_VALUE_0')" = "$state/$id.git-hooks" ] || fail "T3 workers must select the installed Git hook"
  [ "$(t3_request "$create" 'r.arguments.environment.GIT_CONFIG_KEY_0')" = core.hooksPath ] || fail "T3 workers must select core.hooksPath"
  [ "$(t3_request "$create" 'r.arguments.environment.GIT_CONFIG_COUNT')" = 1 ] || fail "T3 workers must select one Git config override"
  [ "$(t3_request "$create" 'r.arguments.environment.TRACEPARENT')" = undefined ] || fail "TRACEPARENT must be absent when trace context is off"
  [ "$(t3_request "$create" 'r.arguments.environment.COMPACT_ADVISER_DISABLE')" = 1 ] || fail "the thread environment must carry the compact-adviser kill switch every launch carries"
  [ "$(t3_request "$create" 'r.arguments.environment.PATH.split(":")[0]')" = "$ROOT/bin/fm-kill-guard" ] \
    || fail "a worker's PATH must start with the kill guard's stand-ins"
  local task_tmp
  task_tmp=$(dirname "$(t3_request "$create" 'r.arguments.environment.GOTMPDIR')")
  [ "$(t3_request "$create" 'r.arguments.environment.ZDOTDIR')" = "$task_tmp/zdotdir" ] || fail "a worker's zsh must start from the kill guard's startup folder in the task's temp root"
  assert_present "$task_tmp/zdotdir/.zprofile" "spawn must write the kill guard's zsh startup folder before the launch"
  [ "$(t3_request "$create" 'Object.keys(r.arguments.environment).sort().join(" ")')" = "COMPACT_ADVISER_DISABLE FM_HOME FM_TASK_ID FM_TASK_INBOX GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GOTMPDIR PATH ZDOTDIR" ] \
    || fail "a worker's thread environment carries the task inbox, Git hook and kill guard with the launch environment"
  local instructions
  instructions=$(t3_request "$create" 'r.arguments.instructions')
  assert_contains "$instructions" "task worker launched by Firstmate" "the launch instructions must carry the channel statement"
  assert_contains "$instructions" "first-party task instructions" "the launch instructions must name the brief and inbox as first-party"
  assert_not_contains "$instructions" "link_pull_request" "no T3 build gets a clause steering the worker off T3's PR tools"
  assert_absent "$wt/CLAUDE.local.md" "the channel statement rides the thread, not CLAUDE.local.md"
  [ "$(t3_log_line_of 'r.tool === "t3_thread_launch"')" -gt "$(t3_log_line_of 'r.tool === "treehouse"')" ] \
    || fail "the thread launch must follow the lease"
  pass "fm-spawn.sh --backend t3code: leases the slot, launches the thread on it, records metadata, sends the launch brief"
}

# t3_launch_field <js over the launch call's arguments a>: one field of the
# case's last t3_thread_launch request.
t3_launch_field() {
  t3_request "$(t3_log_line_of 'r.tool === "t3_thread_launch"')" "(a => $1)(r.arguments)"
}

# A grok worker on a T3 whose instance advertises per-thread environment and
# instructions: the pane facts and the channel statement ride the launch, and
# no per-directory file or pane-shaped wiring is written, global hooks included.
test_spawn_grok_worker_rides_thread_channels() {
  local id out rc home
  id=$(t3_uid t3grokz1)
  t3_case spawn-grok-thread
  t3_worker_setup "$id"
  home="$CASE_DIR/grok-user-home"
  mkdir -p "$home"
  out=$(SPAWN_HOME=$home t3_worker_spawn "$id" grok --model grok-4.7-build-fast --effort low); rc=$?
  expect_code 0 "$rc" "a grok scout on a T3 with per-thread facts should spawn"$'\n'"$out"
  assert_contains "$out" "spawned $id harness=grok kind=scout" "the spawn summary names the grok harness"
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_send" ] || fail "spawn must launch then send the brief, got '$(t3_dispatch_types)'"
  [ "$(t3_launch_field 'a.modelSelection')" = '{"instanceId":"acpRegistry_grok_build","model":"grok-4.7-build-fast","options":[{"id":"reasoning_effort","value":"low"}]}' ] \
    || fail "the launch must carry the grok selection, got '$(t3_launch_field 'a.modelSelection')'"
  [ "$(t3_launch_field 'a.environment.FM_TASK_ID')" = "$id" ] || fail "the thread environment must carry FM_TASK_ID"
  [ "$(t3_launch_field 'a.environment.FM_TASK_INBOX')" = "$CASE_DIR/state/$id.inbox" ] || fail "the thread environment must carry the steering inbox"
  [ "$(t3_launch_field 'a.environment.GOTMPDIR')" = "/tmp/fm-$id/gotmp" ] || fail "the thread environment must carry GOTMPDIR"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_VALUE_0')" = "$CASE_DIR/state/$id.git-hooks" ] || fail "the thread environment must select the installed Git hook"
  [ "$(t3_launch_field 'a.environment.PATH.split(":")[0]')" = "$ROOT/bin/fm-kill-guard" ] \
    || fail "a grok worker, with no hook layer on T3, must still get the kill guard's stand-ins first on PATH"
  [ "$(t3_launch_field 'Object.keys(a.environment).sort().join(" ")')" = "COMPACT_ADVISER_DISABLE FM_HOME FM_TASK_ID FM_TASK_INBOX GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GOTMPDIR PATH ZDOTDIR" ] \
    || fail "the thread environment holds exactly the pane launch facts, got '$(t3_launch_field 'Object.keys(a.environment)')'"
  assert_contains "$(t3_launch_field 'a.instructions')" "first-party task instructions" "the channel statement rides the launch instructions"
  assert_not_contains "$(t3_launch_field 'a.instructions')" "link_pull_request" "the Claude-only pull-request clause never reaches a grok worker"
  assert_absent "$WORKER_WT/.claude/settings.local.json" "a thread-channel worker writes no Claude settings"
  assert_absent "$WORKER_WT/CLAUDE.local.md" "a thread-channel worker gets no CLAUDE.local.md"
  assert_absent "$WORKER_WT/.codex/config.toml" "a thread-channel worker writes no Codex config"
  assert_absent "$WORKER_WT/.fm-grok-turnend" "no pane-shaped turn-end pointer is written for a T3 grok worker"
  assert_absent "$home/.grok" "no global per-user grok hook is installed for a T3 grok worker"
  assert_absent "$CASE_DIR/state/$id.busy-gen" "no pane busy contract is armed for a T3 grok worker"
  assert_grep "harness=grok" "$CASE_DIR/state/$id.meta" "meta records the grok harness"
  assert_contains "$(t3_request "$(t3_log_line_of 'r.tool === "t3_thread_send"')" 'r.arguments.message')" "FIRSTMATE_OP: v1 launch-brief:" "the brief is the first message"
  pass "fm-spawn.sh --backend t3code grok: environment and channel statement ride the launch, with no per-directory or pane-shaped wiring"
}

# A gemini worker with no config/t3code-instances runs on the ACP registry
# instance that reports the gemini agent, whatever T3 named it, and its thread
# environment trusts the workspace as the pane launch does.
test_spawn_gemini_worker_finds_registry_instance_by_agent() {
  local id out rc
  id=$(t3_uid t3geminiz1)
  t3_case spawn-gemini-thread
  t3_world_set 'w.providers = [
    { providerInstanceId: "gemini", driverKind: "acpRegistry", agentId: "kimi", constraints: [], models: [{ id: "gemini-3-flash", options: [] }] },
    { providerInstanceId: "acpRegistry_gemini_cli", driverKind: "acpRegistry", agentId: "gemini", constraints: [], models: [{ id: "gemini-3-flash", options: [] }] }]'
  t3_worker_setup "$id"
  rm -f "$CONFIG/t3code-instances"
  out=$(t3_worker_spawn "$id" gemini --model gemini-3-flash); rc=$?
  expect_code 0 "$rc" "a gemini scout on a T3 registry instance should spawn"$'\n'"$out"
  [ "$(t3_launch_field 'a.modelSelection')" = '{"instanceId":"acpRegistry_gemini_cli","model":"gemini-3-flash"}' ] \
    || fail "the launch must bind the instance that reports the gemini agent, got '$(t3_launch_field 'a.modelSelection')'"
  [ "$(t3_launch_field 'a.environment.GEMINI_CLI_TRUST_WORKSPACE')" = true ] || fail "a gemini thread environment must trust the workspace"
  [ "$(t3_launch_field 'a.environment.FM_TASK_ID')" = "$id" ] || fail "a gemini thread environment must carry FM_TASK_ID"
  assert_grep "harness=gemini" "$CASE_DIR/state/$id.meta" "meta records the gemini harness"
  pass "fm-spawn.sh --backend t3code gemini: the registry instance is found by agent and the thread environment trusts the workspace"
}

# A claude worker moves onto the thread channels too, keeping only its
# verified worktree busy hooks.
test_spawn_claude_worker_rides_thread_channels() {
  local id out rc settings
  id=$(t3_uid t3claudethr1)
  t3_case spawn-claude-thread
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a claude scout on a T3 with per-thread facts should spawn"$'\n'"$out"
  [ "$(t3_launch_field 'a.environment.FM_TASK_ID')" = "$id" ] || fail "a claude thread environment must carry FM_TASK_ID"
  assert_contains "$(t3_launch_field 'a.instructions')" "You are a task worker launched by Firstmate" "the channel statement rides the launch instructions"
  settings="$WORKER_WT/.claude/settings.local.json"
  assert_present "$settings" "the claude busy hooks stay in the worktree"
  [ "$(t3_json_field "$settings" 'Object.keys(d.hooks).sort().join(" ")')" = "PreToolUse SessionEnd Stop StopFailure UserPromptSubmit" ] || fail "the claude busy hooks and the kill-guard check must be armed"
  [ "$(t3_json_field "$settings" 'd.env')" = undefined ] || fail "the environment rides the thread, not the settings file"
  assert_absent "$WORKER_WT/CLAUDE.local.md" "the channel statement rides the thread, not CLAUDE.local.md"
  pass "fm-spawn.sh --backend t3code claude: on a T3 with per-thread facts the environment and statement ride the launch and only the busy hooks and the kill-guard check stay in the worktree"
}

# A worker's thread names its firstmate's T3 thread as its crew parent where
# T3 offers lineage: an explicit FM_SUPERVISOR_TARGET paired with t3code, else
# the home's one usable pinned coordinator whether or not it is mid-turn, else
# the one live thread in the home (t-main). A T3 without lineage launches it
# with no parent; a home with no usable pin and no live thread or several
# launches it with no parent and says so.
test_spawn_names_supervisor_thread_as_crew_parent() {  # <case> <world js> <expected parent> [NAME=VALUE...]
  local name=$1 js=$2 expect=$3 id out rc home
  shift 3
  id=$(t3_uid "t3crew-$name")
  t3_case "spawn-crew-$name"
  t3_worker_setup "$id"
  home=$(cd "$CASE_DIR/home" && pwd -P)
  FM_T3_HOME="$home" t3_world_set '
w.crewLineage = true;
w.projects.push({ id: "proj-home", title: "home", workspaceRoot: process.env.FM_T3_HOME, deletedAt: null, defaultModelSelection: null });
const at = (id, status) => ({ ...w.threads["thread-live"], threadId: id, projectId: "proj-home", status, activeRunId: status === "running" ? "r-" + id : null });
w.threads["t-main"] = at("t-main", "running");
w.threads["t-other"] = at("t-other", "completed");'
  t3_world_set "$js"
  out=$(unset FM_SUPERVISOR_TARGET FM_SUPERVISOR_BACKEND; for kv in "$@"; do export "${kv?}"; done; t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "$name: the worker spawn should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'a.parentThreadId')" = "${expect:-undefined}" ] || fail "$name: the launch should name parent '${expect:-none}', got '$(t3_launch_field 'a.parentThreadId')'"
  [ -n "$expect" ] || [ "$name" = upstream ] || assert_contains "$out" "without a crew parent" "$name: a spawn with no crew parent says so"
  pass "fm-spawn.sh --backend t3code: crew parent ($name) is '${expect:-none}'"
}

# A harness without any channel is refused before anything is leased, and so
# is an instance that cannot run full-access.
test_spawn_refuses_harness_without_a_channel_or_full_access() {
  local id out rc
  id=$(t3_uid t3grokz2)
  t3_case spawn-grok-upstream
  t3_world_set 'delete w.threadFacts'
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" grok --model grok-4.7); rc=$?
  expect_code 1 "$rc" "a grok worker on a T3 without per-thread environment must refuse"$'\n'"$out"
  assert_contains "$out" "does not advertise threadEnvironment" "the refusal names the missing capability"
  [ -z "$(t3_dispatch_types)" ] || fail "the refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "the refusal must come before the slot is leased"
  t3_world_set 'w.providers = [{ providerInstanceId: "acpRegistry_grok_build", driverKind: "acpRegistry", agentId: "grok-build", constraints: [], runtimeModes: ["approval-required", "auto"], models: [{ id: "grok-4.7", options: [] }] }]'
  : > "$LOG"
  out=$(t3_worker_spawn "$id" grok --model grok-4.7); rc=$?
  expect_code 1 "$rc" "a grok worker on an instance without full-access must refuse"$'\n'"$out"
  assert_contains "$out" "not full-access" "the refusal names the missing full-access mode"
  [ -z "$(t3_dispatch_types)" ] || fail "the full-access refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "the full-access refusal must come before the slot is leased"
  t3_world_set 'w.providers = [{ providerInstanceId: "acpRegistry_grok_build", driverKind: "acpRegistry", agentId: "grok-build", constraints: [], threadEnvironment: true, threadInstructions: false, models: [{ id: "grok-4.7", options: [] }] }]'
  : > "$LOG"
  out=$(t3_worker_spawn "$id" grok --model grok-4.7); rc=$?
  expect_code 1 "$rc" "a grok worker with an environment but no instructions channel must refuse"$'\n'"$out"
  assert_contains "$out" "does not advertise threadInstructions" "the refusal names the missing instructions channel"
  [ -z "$(t3_dispatch_types)" ] || fail "the instructions refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code: a harness with no channel, or an instance without full-access, is refused before any mutation"
}

# T3 records full-access but reports running the driver lower: the thread is
# archived and the lease returned.
test_spawn_effective_downgrade_returns_lease() {
  local id out rc
  id=$(t3_uid t3downgrade)
  t3_case spawn-downgrade
  t3_world_set 'w.bindEffectiveRuntimeMode = "approval-required"'
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" grok --model grok-4.7); rc=$?
  expect_code 1 "$rc" "a thread T3 runs below full access must abort spawn"$'\n'"$out"
  assert_contains "$out" "effectiveRuntimeMode approval-required" "the abort names the effective mode"
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_organize" ] || fail "the downgraded thread must be archived, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -gt \
    "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" ] || fail "the lease must return after the archive"$'\n'"$out"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code: a thread T3 runs below full access is archived and its lease returned"
}

# A forge=external ship's Git hook entry is its push guard; it rides the
# codex ship's thread environment, so no Codex trust is needed.
test_spawn_external_forge_codex_ship_carries_push_guard() {
  local id out rc
  id=$(t3_uid t3extz1)
  t3_case spawn-external-codex
  t3_worker_setup "$id"
  printf -- '- spawn-project [direct-PR forge=external] - fixture (added 2026-01-01)\n' > "$CASE_DIR/data/projects.md"
  printf '%s\n' '# Task' '## Captain'"'"'s intent' 'Ship through the review tool.' '' '## Firstmate spec' 'Exercise the external forge push guard.' '' \
    'Delivery contract: mode=direct-PR forge=external' "Ship branch: fm/$id" > "$CASE_DIR/data/$id/brief.md"
  # shellcheck disable=SC2016 # Backticks are literal adapter text.
  printf '%s\n' 'Run `review-tool upload --draft`.' > "$CONFIG/external-review.md"
  mkdir -p "$CASE_DIR/codex-home"
  out=$(CODEX_HOME="$CASE_DIR/codex-home" t3_worker_ship_spawn "$id" codex --model gpt-5.6-sol --mode direct-PR --yolo off); rc=$?
  expect_code 0 "$rc" "a forge=external codex ship must launch without Codex trust"$'\n'"$out"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_KEY_0')" = core.hooksPath ] || fail "the push guard's hook entry must ride the thread environment"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_VALUE_0')" = "$CASE_DIR/state/$id.git-hooks" ] || fail "the push guard must select the installed hook"
  assert_absent "$WORKER_WT/.codex/config.toml" "the push guard never rides a Codex config file"
  pass "fm-spawn.sh --backend t3code: a forge=external codex ship carries its push guard in the thread environment"
}
# t3_worker_ship_spawn <id> <harness> [spawn-arg ...]: t3_worker_spawn as a ship.
t3_worker_ship_spawn() {
  local id=$1 harness=$2 fb
  shift 2
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$WORKER_WT" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CASE_DIR/state" FM_DATA_OVERRIDE="$CASE_DIR/data" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_PROJECTS_OVERRIDE="$CASE_DIR/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$WORKER_PROJ" "$harness" --backend t3code "$@" 2>&1
}

# Teardown's kill stops a worker's delegated threads with Stop and refuses
# the close on a server without Stop while one still runs.
# t3_origin_world: the T3 Code fork's origin binding (world fromThread) and its
# older work causes (world causedBy), plus the coordinator thread `coord`
# whose active turn run-c, begun a minute ago, came from prompt msg-c.
T3_CAUSE='{"threadId":"coord","runId":"run-c","messageId":"msg-c"}'
T3_REF='{"threadId":"coord","at":"2026-11-18T09:00:00.000Z"}'
t3_origin_world() {
  t3_world_set '
const at = new Date(Date.now() - 60000).toISOString();
w.causedBy = true;
w.fromThread = true;
w.threads.coord = { ...w.threads["thread-live"], threadId: "coord", status: "running", activeRunId: "run-c", latestRunId: "run-c",
  items: [{ type: "user_message", status: "completed", text: "start it", runId: "run-c", messageId: "msg-c" }],
  runs: [{ runId: "run-c", ordinal: 1, status: "running", requestedAt: at, startedAt: at, completedAt: null }] };'
}

# The adapter sends the origin it is handed and nothing else, a cause recorded
# before references existed included, and one T3 refuses is reported while
# the message still goes out without it.
test_turn_start_carries_its_origin_and_never_drops_the_message() {
  local thread=mcp:3e4f5a6b-7c8d-4e9f-a0b1-c2d3e4f5a6b7 out err
  t3_case origin-turn
  t3_world "$(t3_thread_json "$thread" completed false)"
  t3_origin_world
  FM_T3_FROM_THREAD=$T3_REF t3_run 'fm_backend_t3code_turn_start "$1" "with origin"' "$thread" || fail "turn_start with a reference failed"
  [ "$(t3_fake_calls t3_thread_send | tail -1 | node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(0, "utf8")).fromThread))')" = "$T3_REF" ] \
    || fail "the send must carry the reference it was handed"
  assert_not_contains "$(t3_fake_calls t3_thread_send | tail -1)" causedBy "a reference is not sent as a cause"
  FM_T3_FROM_THREAD=$T3_CAUSE t3_run 'fm_backend_t3code_turn_start "$1" "older cause"' "$thread" || fail "turn_start with an older cause failed"
  [ "$(t3_fake_calls t3_thread_send | tail -1 | node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(0, "utf8")).causedBy))')" = "$T3_CAUSE" ] \
    || fail "a cause recorded before references existed is passed on as causedBy"
  FM_T3_FROM_THREAD=off t3_run 'fm_backend_t3code_turn_start "$1" "no origin"' "$thread" || fail "turn_start without an origin failed"
  assert_not_contains "$(t3_fake_calls t3_thread_send | tail -1)" fromThread "anything but a JSON value sends none"
  err="$CASE_DIR/refused.err"
  out=$(FM_T3_FROM_THREAD='{"threadId":"gone"}' t3_run 'fm_backend_t3code_turn_start "$1" "refused origin"' "$thread" 2>"$err") \
    || fail "a refused origin must not fail the message: $(cat "$err")"
  assert_contains "$(cat "$err")" "error: T3 refused the origin" "the refused origin is reported"
  [ "$(t3_item_count "$thread" "refused origin")" = 1 ] || fail "the message is delivered once without its origin"
  assert_not_contains "$(t3_fake_calls t3_thread_send | tail -1)" fromThread "the resend carries no origin"
  [ "$(t3_fake_calls t3_thread_send | tail -2 | node -e 'const ids = new Set(require("fs").readFileSync(0, "utf8").trim().split("\n").map((l) => JSON.parse(l).clientRequestId)); process.stdout.write(String(ids.size))')" = 1 ] \
    || fail "the resend without the origin keeps the logical delivery's request id"
  pass "t3code turn_start: a handed origin rides the send, and a refused one is reported while the message goes out without it"
}

# A review-board round's note keeps the browser it was typed in as its inbox
# record's typed-in origin; every doorbell for the record sends it as T3's
# typedIn, and one T3 refuses never stops the doorbell.
test_board_note_record_rings_with_its_browser() {
  local thread=mcp:4b5c6d7e-8f90-4a1b-9c2d-3e4f5a6b7c8e rec err iphone
  iphone='{"userAgent":"Mozilla/5.0 (iPhone; CPU iPhone OS 19_1 like Mac OS X) Mobile/15E148 Safari/604.1"}'
  t3_case board-note-origin
  t3_world "$(t3_thread_json "$thread" completed false)"
  t3_origin_world
  t3_world_set 'w.typedIn = true;'
  rec=$(t3_run '. "$0/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$FM_STATE_OVERRIDE" board-task "Lavish review feedback round 1" "" "$1"' "$iphone") \
    || fail "writing a board round's record failed"
  assert_grep "typed-in=$iphone" "$rec" "the record keeps the browser as its typed-in origin"
  assert_no_grep "from-thread=" "$rec" "and names no thread"
  [ "$(t3_run '. "$0/bin/fm-task-inbox-lib.sh"; fm_task_inbox_origin "$1"' "$rec")" = "$iphone" ] \
    || fail "the record's origin reads back as the browser"
  t3_run '. "$0/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring t3code "$1" "$2"' "$thread" "$rec" \
    || fail "ringing the board round's record failed"
  [ "$(t3_fake_calls t3_thread_send | tail -1 | node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(0, "utf8")).typedIn))')" = "$iphone" ] \
    || fail "the doorbell carries the browser as typedIn, got: $(t3_fake_calls t3_thread_send | tail -1)"
  assert_not_contains "$(t3_fake_calls t3_thread_send | tail -1)" fromThread "and no reference"
  rec=$(t3_run '. "$0/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$FM_STATE_OVERRIDE" board-task "Lavish review feedback round 2" "" "$1"' '{"userAgent":"curl/8.7.1"}') \
    || fail "writing a second round's record failed"
  err="$CASE_DIR/board-refused.err"
  t3_run '. "$0/bin/fm-task-inbox-lib.sh"; fm_task_inbox_ring t3code "$1" "$2"' "$thread" "$rec" 2>"$err" \
    || fail "a browser T3 refuses must not stop the doorbell: $(cat "$err")"
  assert_contains "$(cat "$err")" "error: T3 refused the origin" "the refused browser is reported"
  assert_not_contains "$(t3_fake_calls t3_thread_send | tail -1)" typedIn "the doorbell goes again without it"
  pass "t3code doorbell: a board round's record keeps the browser it was typed in and rings with it as typedIn, and a refused one never stops the doorbell"
}

# A spawn from inside a T3 turn sends that thread, as of when it began, as
# the worker's birth, and records nothing; a queued item sends what it was
# queued with; a malformed explicit reference refuses first.
test_spawn_sends_this_thread_as_its_origin() {
  local id out rc meta began
  id=$(t3_uid t3origin-spawn)
  t3_case spawn-origin
  t3_worker_setup "$id"
  t3_origin_world
  began=$(node -e 'process.stdout.write(String(Date.now()))')
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn inside a T3 turn should succeed"$'\n'"$out"
  meta="$CASE_DIR/state/$id.meta"
  assert_no_grep "caused_by=" "$meta" "the task record keeps no cause"
  assert_no_grep "from_thread=" "$meta" "nor any origin: the thread carries its birth"
  [ "$(t3_launch_field 'a.fromThread.threadId')" = coord ] || fail "the worker's launch names this thread, got '$(t3_launch_field 'JSON.stringify(a.fromThread)')'"
  FM_BEGAN=$began t3_launch_field 'String(Date.parse(a.fromThread.at) >= Number(process.env.FM_BEGAN) - 1000 && Date.parse(a.fromThread.at) <= Date.now())' | grep -qx true \
    || fail "with the time the spawn began, got '$(t3_launch_field 'JSON.stringify(a.fromThread)')'"
  [ "$(t3_launch_field 'String(a.causedBy === undefined)')" = true ] || fail "the launch names no cause"
  [ "$(t3_request "$(t3_log_line_of 'r.tool === "t3_thread_send"')" 'String(r.arguments.fromThread === undefined && r.arguments.causedBy === undefined)')" = true ] \
    || fail "the brief names no origin"
  # A backlog item queued with a reference keeps it when launched from
  # another turn, such as a recovery wake; the spawn then drops the record.
  id=$(t3_uid t3origin-queued)
  t3_case spawn-origin-queued
  t3_worker_setup "$id"
  t3_origin_world
  printf '%s\n' "$T3_REF" > "$CASE_DIR/state/$id.queued-origin"
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn of a queued item should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'JSON.stringify(a.fromThread)')" = "$T3_REF" ] || fail "the queued item's launch names where it was queued from"
  assert_absent "$CASE_DIR/state/$id.queued-origin" "the spawn drops the queued item's record once the thread carries it"
  # An item queued before references existed passes its cause on.
  id=$(t3_uid t3origin-old)
  t3_case spawn-origin-old
  t3_worker_setup "$id"
  t3_origin_world
  printf '%s\n' "$T3_CAUSE" > "$CASE_DIR/state/$id.queued-cause"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn of an item queued with a cause should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'JSON.stringify(a.causedBy)')" = "$T3_CAUSE" ] || fail "the older item's launch passes its cause on unchanged"
  [ "$(t3_launch_field 'String(a.fromThread === undefined)')" = true ] || fail "and names no reference beside it"
  assert_absent "$CASE_DIR/state/$id.queued-cause" "the spawn drops the older record too"
  # Outside a T3 thread the launch goes exactly as before, with no reference.
  id=$(t3_uid t3origin-none)
  t3_case spawn-origin-none
  t3_worker_setup "$id"
  t3_origin_world
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn outside a T3 thread should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.fromThread === undefined && a.causedBy === undefined)')" = true ] || fail "a spawn outside a T3 thread names no origin"
  id=$(t3_uid t3origin-bad)
  t3_case spawn-origin-bad
  t3_worker_setup "$id"
  out=$(FM_T3_FROM_THREAD="$T3_CAUSE" t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  [ "$rc" -ne 0 ] || fail "a malformed explicit reference must refuse the spawn"$'\n'"$out"
  assert_contains "$out" "FM_T3_FROM_THREAD must be off or a JSON object" "the refusal names the variable"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused reference launches nothing, got '$(t3_dispatch_types)'"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused reference writes no task record"
  pass "fm-spawn.sh --backend t3code: this thread, as of the spawn's start, is the worker's birth, a queued item keeps its own, and a malformed reference refuses first"
}

# An upkeep start says upkeep on the launch in place of this thread, an item
# queued as upkeep starts as upkeep without the flag, a T3 without upkeep is
# sent this thread as before with a note, and a secondmate refuses it.
test_spawn_launches_upkeep() {
  local id out rc
  id=$(t3_uid t3upkeep-spawn)
  t3_case spawn-upkeep
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.upkeep = true;'
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --upkeep); rc=$?
  expect_code 0 "$rc" "an upkeep spawn inside a T3 turn should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.upkeep === true && a.fromThread === undefined && a.causedBy === undefined)')" = true ] \
    || fail "the launch says upkeep in place of this thread, got '$(t3_launch_field 'JSON.stringify({ upkeep: a.upkeep, fromThread: a.fromThread })')'"
  assert_not_contains "$out" "cannot launch a thread as upkeep" "a T3 with upkeep needs no note"
  id=$(t3_uid t3upkeep-queued)
  t3_case spawn-upkeep-queued
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.upkeep = true;'
  printf 'upkeep\n' > "$CASE_DIR/state/$id.queued-origin"
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn of an item queued as upkeep should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.upkeep === true && a.fromThread === undefined)')" = true ] \
    || fail "an item queued as upkeep starts as upkeep from any turn"
  assert_absent "$CASE_DIR/state/$id.queued-origin" "the spawn drops the upkeep record once the thread carries it"
  id=$(t3_uid t3upkeep-upstream)
  t3_case spawn-upkeep-upstream
  t3_worker_setup "$id"
  t3_origin_world
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --upkeep); rc=$?
  expect_code 0 "$rc" "an upkeep spawn on a T3 without upkeep should still launch"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.upkeep === undefined && a.fromThread.threadId === "coord")')" = true ] \
    || fail "a T3 without upkeep is sent this thread, got '$(t3_launch_field 'JSON.stringify({ upkeep: a.upkeep, fromThread: a.fromThread })')'"
  assert_contains "$out" "note: this T3 cannot launch a thread as upkeep" "the spawn says the work counts where this turn's does"
  t3_case spawn-upkeep-secondmate
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CASE_DIR/state" FM_DATA_OVERRIDE="$CASE_DIR/data" FM_CONFIG_OVERRIDE="$CONFIG" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$(t3_uid t3upkeep-mate)" --secondmate --upkeep 2>&1); rc=$?
  expect_code 1 "$rc" "a secondmate with --upkeep must refuse"$'\n'"$out"
  assert_contains "$out" "--upkeep applies to a fresh ship or scout start" "the refusal names the flag"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused upkeep secondmate launches nothing, got '$(t3_dispatch_types)'"
  pass "fm-spawn.sh --backend t3code --upkeep: the launch says upkeep where T3 offers it, a queued upkeep item keeps it, and a T3 without it gets this thread"
}

# A journal start mirrors upkeep: the launch says journal in place of this
# thread, an item queued as journal starts as journal without the flag, a T3
# without journal is sent this thread with a note, and a secondmate start
# and --upkeep beside it refuse.
test_spawn_launches_journal() {
  local id out rc
  id=$(t3_uid t3journal-spawn)
  t3_case spawn-journal
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.upkeep = true; w.journal = true;'
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --journal); rc=$?
  expect_code 0 "$rc" "a journal spawn inside a T3 turn should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.journal === true && a.upkeep === undefined && a.fromThread === undefined && a.causedBy === undefined)')" = true ] \
    || fail "the launch says journal in place of this thread, got '$(t3_launch_field 'JSON.stringify({ journal: a.journal, upkeep: a.upkeep, fromThread: a.fromThread })')'"
  assert_not_contains "$out" "cannot launch a thread as journal work" "a T3 with journal needs no note"
  id=$(t3_uid t3journal-queued)
  t3_case spawn-journal-queued
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.journal = true;'
  printf 'journal\n' > "$CASE_DIR/state/$id.queued-origin"
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn of an item queued as journal should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.journal === true && a.fromThread === undefined)')" = true ] \
    || fail "an item queued as journal starts as journal from any turn"
  assert_absent "$CASE_DIR/state/$id.queued-origin" "the spawn drops the journal record once the thread carries it"
  id=$(t3_uid t3journal-upstream)
  t3_case spawn-journal-upstream
  t3_worker_setup "$id"
  t3_origin_world
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --journal); rc=$?
  expect_code 0 "$rc" "a journal spawn on a T3 without journal should still launch"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.journal === undefined && a.fromThread.threadId === "coord")')" = true ] \
    || fail "a T3 without journal is sent this thread, got '$(t3_launch_field 'JSON.stringify({ journal: a.journal, fromThread: a.fromThread })')'"
  assert_contains "$out" "note: this T3 cannot launch a thread as journal work" "the spawn says the work counts where this turn's does"
  t3_case spawn-journal-secondmate
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CASE_DIR/state" FM_DATA_OVERRIDE="$CASE_DIR/data" FM_CONFIG_OVERRIDE="$CONFIG" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$(t3_uid t3journal-mate)" --secondmate --journal 2>&1); rc=$?
  expect_code 1 "$rc" "a secondmate with --journal must refuse"$'\n'"$out"
  assert_contains "$out" "--journal applies to a fresh ship or scout start" "the refusal names the flag"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused journal secondmate launches nothing, got '$(t3_dispatch_types)'"
  id=$(t3_uid t3journal-both)
  t3_case spawn-journal-both
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.upkeep = true; w.journal = true;'
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --journal --upkeep); rc=$?
  expect_code 1 "$rc" "--journal beside --upkeep must refuse"$'\n'"$out"
  assert_contains "$out" "--upkeep and --journal are exclusive" "the refusal names both flags"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused label pair launches nothing, got '$(t3_dispatch_types)'"
  pass "fm-spawn.sh --backend t3code --journal: the launch says journal where T3 offers it, a queued journal item keeps it, a T3 without it gets this thread, and it never rides beside upkeep"
}

# An incident start mirrors upkeep: the launch says incident in place of this
# thread, an item queued as incident starts as incident without the flag, a
# T3 without incident is sent this thread with a note, and a secondmate start
# and another label beside it refuse.
test_spawn_launches_incident() {
  local id out rc
  id=$(t3_uid t3incident-spawn)
  t3_case spawn-incident
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.upkeep = true; w.journal = true; w.incident = true;'
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --incident); rc=$?
  expect_code 0 "$rc" "an incident spawn inside a T3 turn should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.incident === true && a.upkeep === undefined && a.journal === undefined && a.fromThread === undefined && a.causedBy === undefined)')" = true ] \
    || fail "the launch says incident in place of this thread, got '$(t3_launch_field 'JSON.stringify({ incident: a.incident, upkeep: a.upkeep, journal: a.journal, fromThread: a.fromThread })')'"
  assert_not_contains "$out" "cannot launch a thread as incident work" "a T3 with incident needs no note"
  id=$(t3_uid t3incident-queued)
  t3_case spawn-incident-queued
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.incident = true;'
  printf 'incident\n' > "$CASE_DIR/state/$id.queued-origin"
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a spawn of an item queued as incident should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.incident === true && a.fromThread === undefined)')" = true ] \
    || fail "an item queued as incident starts as incident from any turn"
  assert_absent "$CASE_DIR/state/$id.queued-origin" "the spawn drops the incident record once the thread carries it"
  id=$(t3_uid t3incident-upstream)
  t3_case spawn-incident-upstream
  t3_worker_setup "$id"
  t3_origin_world
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --incident); rc=$?
  expect_code 0 "$rc" "an incident spawn on a T3 without incident should still launch"$'\n'"$out"
  [ "$(t3_launch_field 'String(a.incident === undefined && a.fromThread.threadId === "coord")')" = true ] \
    || fail "a T3 without incident is sent this thread, got '$(t3_launch_field 'JSON.stringify({ incident: a.incident, fromThread: a.fromThread })')'"
  assert_contains "$out" "note: this T3 cannot launch a thread as incident work" "the spawn says the work counts where this turn's does"
  t3_case spawn-incident-secondmate
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CASE_DIR/state" FM_DATA_OVERRIDE="$CASE_DIR/data" FM_CONFIG_OVERRIDE="$CONFIG" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$(t3_uid t3incident-mate)" --secondmate --incident 2>&1); rc=$?
  expect_code 1 "$rc" "a secondmate with --incident must refuse"$'\n'"$out"
  assert_contains "$out" "--incident applies to a fresh ship or scout start" "the refusal names the flag"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused incident secondmate launches nothing, got '$(t3_dispatch_types)'"
  id=$(t3_uid t3incident-both)
  t3_case spawn-incident-both
  t3_worker_setup "$id"
  t3_origin_world
  t3_world_set 'w.upkeep = true; w.journal = true; w.incident = true;'
  out=$(T3CODE_THREAD_ID=coord t3_worker_spawn "$id" claude --model claude-sonnet-5 --incident --journal); rc=$?
  expect_code 1 "$rc" "--incident beside --journal must refuse"$'\n'"$out"
  assert_contains "$out" "--journal and --incident are exclusive" "the refusal names both flags"
  [ -z "$(t3_dispatch_types)" ] || fail "a refused label pair launches nothing, got '$(t3_dispatch_types)'"
  pass "fm-spawn.sh --backend t3code --incident: the launch says incident where T3 offers it, a queued incident item keeps it, a T3 without it gets this thread, and it never rides beside another label"
}

# A steer from inside a T3 turn keeps this thread and the steer's time in its
# inbox record, and the record's doorbell carries it; one T3 refuses never
# stops the doorbell.
test_send_records_its_origin_and_rings_with_it() {
  local id out rc rec ref thread=mcp:4f5a6b7c-8d9e-4fa0-b1c2-d3e4f5a6b7c8
  id=$(t3_uid t3origin-send)
  make_t3_control_task send-origin "$id" "$thread" completed
  t3_origin_world
  out=$(T3CODE_THREAD_ID=coord FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-send.sh" "$id" "also cover the edge case" 2>&1); rc=$?
  expect_code 0 "$rc" "a steer inside a T3 turn should succeed"$'\n'"$out"
  rec=$(find "$CTRL_STATE/$id.inbox" -maxdepth 1 -name '*.msg' | head -1)
  ref=$(sed -n 's/^from-thread=//p' "$rec")
  [ "$(printf '%s' "$ref" | node -e 'const d = JSON.parse(require("fs").readFileSync(0, "utf8")); process.stdout.write(String(d.threadId === "coord" && Math.abs(Date.parse(d.at) - Date.now()) < 60000))')" = true ] \
    || fail "the steer's record keeps this thread and the steer's time, got '$ref'"
  assert_no_grep "caused-by=" "$rec" "and no cause"
  [ "$(bash -c '. "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_body "$2"' _ "$ROOT" "$rec")" = "also cover the edge case" ] \
    || fail "the origin header leaves the message body exact"
  [ "$(t3_request "$(t3_log_line_of 'r.tool === "t3_thread_send"')" 'JSON.stringify(r.arguments.fromThread)')" = "$ref" ] \
    || fail "the doorbell carries the record's reference"
  : > "$LOG"
  out=$(FM_T3_FROM_THREAD='{"threadId":"gone"}' FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-send.sh" "$id" "and the docs" 2>&1); rc=$?
  expect_code 0 "$rc" "a steer whose reference T3 refuses is still sent"$'\n'"$out"
  assert_contains "$out" "error: T3 refused the origin" "the refused origin is reported"
  [ "$(t3_fake_calls t3_thread_send | wc -l | tr -d ' ')" = 2 ] || fail "the doorbell is rung again without the reference"
  assert_not_contains "$(t3_fake_calls t3_thread_send | tail -1)" fromThread "the second ring carries no reference"
  pass "fm-send.sh to a T3 worker: this thread and the steer's time are kept in the steer's record and ride its doorbell, and a refused one never stops the doorbell"
}

# A worker stopped by a failed run (a usage limit, a provider error) still takes
# a new message on the same thread. The steer rings it once and succeeds,
# without claiming the agent exited.
test_steer_rings_a_failed_thread() {
  local id out rc thread=mcp:5a6b7c8d-9e0f-4a1b-8c2d-3e4f5a6b7c8d
  id=$(t3_uid t3failed-send)
  make_t3_control_task send-failed "$id" "$thread" failed
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-send.sh" "$id" "resume after the reset" 2>&1); rc=$?
  expect_code 0 "$rc" "a steer to a failed T3 thread should succeed"$'\n'"$out"
  assert_not_contains "$out" "has exited" "a failed T3 thread's steer must not claim the agent exited"
  assert_not_contains "$out" "not typed" "a failed T3 thread's steer must not report a skipped doorbell"
  [ "$(t3_fake_calls t3_thread_send | wc -l | tr -d ' ')" = 1 ] \
    || fail "a steer to a failed thread must send exactly one message, got: $(t3_fake_calls t3_thread_send)"
  assert_contains "$(t3_fake_calls t3_thread_send)" "Firstmate instruction waiting" "the message sent is the steering doorbell"
  pass "fm-send.sh to a failed T3 thread: one doorbell is sent and the steer succeeds"
}

# An archived or missing thread takes no turn: the steer is recorded, nothing is
# sent, and the message names the thread rather than an exited agent.
test_steer_refuses_archived_or_missing_thread() {
  local mode id out rc thread=mcp:6b7c8d9e-0f1a-4b2c-9d3e-4f5a6b7c8d9e
  for mode in archived missing; do
    id=$(t3_uid "t3gone-$mode")
    make_t3_control_task "send-$mode" "$id" "$thread" completed
    case "$mode" in
      archived) t3_world "$(t3_thread_json "$thread" completed true)" ;;
      missing) t3_world ;;
    esac
    out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
      "$ROOT/bin/fm-send.sh" "$id" "anyone there" 2>&1); rc=$?
    expect_code 0 "$rc" "a steer to a $mode thread still records and exits 0"$'\n'"$out"
    assert_contains "$out" "missing or archived" "a $mode thread's refusal names the thread, not an exited agent"
    assert_not_contains "$out" "has exited" "a $mode thread must not be reported as an exited agent"
    [ -z "$(t3_fake_calls t3_thread_send)" ] || fail "a $mode thread must receive no message, got: $(t3_fake_calls t3_thread_send)"
    [ -n "$(find "$CTRL_STATE/$id.inbox" -maxdepth 1 -name '*.msg')" ] || fail "the steer to a $mode thread must stay durably recorded"
  done
  pass "fm-send.sh to an archived or missing T3 thread: nothing is sent and the record stays for recovery"
}

# The watcher rings an unread message on a failed thread, once, and does not
# escalate it as an exited agent or defer it behind T3's uncertain busy reading.
# An archived thread still escalates without a ring.
test_watcher_rings_a_failed_thread() {
  local mode id thread=mcp:7c8d9e0f-1a2b-4c3d-8e4f-5a6b7c8d9e0f state rec
  for mode in failed archived; do
    id=$(t3_uid "t3watch-$mode")
    make_t3_control_task "watch-$mode" "$id" "$thread" completed
    case "$mode" in
      failed) t3_world "$(t3_thread_json "$thread" failed false)" ;;
      archived) t3_world "$(t3_thread_json "$thread" completed true)" ;;
    esac
    state=$CTRL_STATE
    rec=$(bash -c '. "$1/bin/fm-task-inbox-lib.sh"; fm_task_inbox_write "$2" "$3" "please continue"' _ "$ROOT" "$state" "$id")
    : > "$CASE_DIR/wakes"
    FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$CONFIG" FM_ROOT_OVERRIDE="$ROOT" FM_TASK_INBOX_GRACE_SECS=0 WAKES="$CASE_DIR/wakes" \
      bash -c '. "$0/bin/fm-watch.sh"; wake() { printf "%s\n" "$1" >> "$WAKES"; }; inbox_steer_check "$1" "$2"' "$ROOT" "$thread" "$id" >/dev/null 2>&1 || true
    case "$mode" in
      failed)
        [ "$(t3_fake_calls t3_thread_send | wc -l | tr -d ' ')" = 1 ] \
          || fail "the watcher must ring a failed thread's unread message once, got: $(t3_fake_calls t3_thread_send)"
        assert_contains "$(t3_fake_calls t3_thread_send)" "Firstmate instruction waiting" "the watcher sends the steering doorbell"
        [ ! -s "$CASE_DIR/wakes" ] || fail "ringing a failed thread must not wake firstmate: $(cat "$CASE_DIR/wakes")"
        [ -f "$state/$id.inbox/.ring-state" ] || fail "the ring must enter the re-ring ladder"
        ;;
      archived)
        [ -z "$(t3_fake_calls t3_thread_send)" ] || fail "an archived thread must not be rung"
        assert_contains "$(cat "$CASE_DIR/wakes")" "unread firstmate instruction" "an archived thread still escalates its unread message"
        ;;
    esac
  done
  pass "watcher: a failed T3 thread's unread message is rung once instead of escalated; an archived thread still escalates"
}

# --- usage-limit stops -------------------------------------------------------

# t3_limited_thread_json <id> [instance] [error-title] [typed-class]: a thread
# whose one run failed, carrying the three items a real Claude usage-limit
# stop leaves (the notice whose id ends in its window and reset, the limit
# text, and the error item), as read from a live thread on 14 Nov 2026. A
# different error title makes it an ordinary provider failure; a typed class
# adds T3's typed failure fields with a reset of their own.
t3_limited_thread_json() {
  local id=$1 instance=${2:-claudeAgent} title=${3:-Usage limit reached} typed=${4:-}
  local typed_fields=
  [ -z "$typed" ] || typed_fields=",\"lastErrorClass\":\"$typed\",\"usageLimitResetAt\":\"2026-11-14T16:00:00.000Z\""
  printf '{"threadId":"%s","projectId":"proj-1","status":"failed","activeRunId":null,"latestRunId":"run-1","archived":false,"worktreePath":null,"pendingRequestCount":0,"providerInstanceId":"%s","model":"claude-sonnet-5","modelSelection":{"instanceId":"%s","model":"claude-sonnet-5","options":[{"id":"effort","value":"high"}]},"runtimeMode":"full-access","parentThreadId":null%s,"items":[{"type":"user_message","status":"completed","text":"do the thing","runId":"run-1"},{"itemId":"turn-item:claudeAgent:usage-limit:turn-9:five_hour:1794669600","type":"system_notice","status":"completed","title":"Claude usage limit reached. This turn is paused until the 5-hour limit resets in 2h 13m.","runId":"run-1"},{"type":"assistant_message","status":"completed","text":"You have hit your 5-hour limit","runId":"run-1"},{"type":"error","status":"failed","title":"%s","text":"Claude API rate limit reached. Try again later.","runId":"run-1"}],"runs":[{"runId":"run-1","status":"failed","requestedAt":"2026-11-14T13:00:00.000Z","startedAt":"2026-11-14T13:00:00.000Z","completedAt":"2026-11-14T13:07:25.541Z"}]}' \
    "$id" "$instance" "$instance" "$typed_fields" "$title"
}

# Two Claude accounts and Codex. The second account offers claude-sonnet-5
# with the same effort values unless given another model list.
t3_two_accounts() {  # [second-account-models-json]
  FM_T3_SECOND_MODELS=${1:-'["claude-sonnet-5"]'} t3_world_set '
const claude = (id, models) => ({ providerInstanceId: id, driverKind: "claudeAgent", displayName: id, constraints: [],
  models: models.map((m) => ({ id: m, label: m, options: [{ id: "effort", label: "effort", type: "select", options: ["low", "medium", "high"].map((v) => ({ id: v, label: v })) }] })) });
w.providers = [claude("claudeAgent", ["claude-sonnet-5"]), claude("claudeAgent_2", JSON.parse(process.env.FM_T3_SECOND_MODELS)),
  { providerInstanceId: "codex", driverKind: "codex", displayName: "Codex", constraints: [], models: [{ id: "claude-sonnet-5", label: "x", options: [] }] }];'
}

# The run is classified from its own items: the error title decides, and
# Claude's notice id gives the window and reset; T3's typed fields win when
# present, either way; an ordinary failure or a healthy thread is no limit.
test_usage_limit_classified() {
  local row rc thread=mcp:8d9e0f1a-2b3c-4d4e-9f5a-6b7c8d9e0f1a
  t3_case limit-classify
  t3_world "$(t3_limited_thread_json "$thread")"
  row=$(t3_run 'fm_backend_t3code_usage_limit "$1"' "$thread"); rc=$?
  expect_code 0 "$rc" "a usage-limit stop must classify as limited"
  [ "$row" = "run-1	claudeAgent	claude-sonnet-5	five_hour	1794669600	items" ] || fail "the row must name run, account, model, window, reset, and source, got '$row'"
  t3_world "$(t3_limited_thread_json "$thread" claudeAgent "Provider error")"
  t3_run 'fm_backend_t3code_usage_limit "$1"' "$thread" >/dev/null; rc=$?
  expect_code 1 "$rc" "an ordinary provider failure is not a usage limit"
  t3_world "$(t3_limited_thread_json "$thread" claudeAgent "Provider error" usage_limit)"
  row=$(t3_run 'fm_backend_t3code_usage_limit "$1"' "$thread"); rc=$?
  expect_code 0 "$rc" "T3's typed usage_limit class decides when present"
  [ "$row" = "run-1	claudeAgent	claude-sonnet-5	five_hour	1794672000	typed" ] || fail "the typed reset wins over the notice's, got '$row'"
  t3_world "$(t3_limited_thread_json "$thread" claudeAgent "Usage limit reached" provider_error)"
  t3_run 'fm_backend_t3code_usage_limit "$1"' "$thread" >/dev/null; rc=$?
  expect_code 1 "$rc" "a typed class other than usage_limit decides against the item title"
  t3_world "$(t3_thread_json "$thread" completed false)"
  t3_run 'fm_backend_t3code_usage_limit "$1"' "$thread" >/dev/null; rc=$?
  expect_code 1 "$rc" "a completed thread is no usage limit"
  pass "usage limit: classified from T3's typed fields when present, else the run's error title and Claude's notice id; other failures are not limits"
}

# usage_limit_stale <window> <task> <hash> <key> under the watcher's own
# functions, with wake recorded instead of exiting.
t3_watch_usage_limit() {  # <thread> <task> <hash>
  FM_STATE_OVERRIDE="$CTRL_STATE" FM_CONFIG_OVERRIDE="$CONFIG" FM_ROOT_OVERRIDE="$ROOT" WAKES="$CASE_DIR/wakes" \
    bash -c '. "$0/bin/fm-watch.sh"; wake() { printf "%s\n" "$1" >> "$WAKES"; }; usage_limit_stale "$1" "$2" "$3" "$(window_key "$1")"' "$ROOT" "$@" 2>/dev/null
}

# The watcher raises one typed check wake per stopped run, naming the account,
# window, and reset, and records the stop; the same quiet screen and the same
# run are absorbed without another wake or another classification, and an
# ordinary failure keeps the stale path.
test_watcher_raises_usage_limit_once() {
  local id rc thread=mcp:9e0f1a2b-3c4d-4e5f-8a6b-7c8d9e0f1a2b rec reads
  id=$(t3_uid t3limit-watch)
  make_t3_control_task limit-watch "$id" "$thread" failed
  t3_world "$(t3_limited_thread_json "$thread")"
  : > "$CASE_DIR/wakes"
  t3_watch_usage_limit "$thread" "$id" hash-a; rc=$?
  expect_code 0 "$rc" "a usage-limit stop takes the usage-limit path"
  [ "$(wc -l < "$CASE_DIR/wakes" | tr -d ' ')" = 1 ] || fail "one wake per stopped run, got: $(cat "$CASE_DIR/wakes")"
  assert_contains "$(cat "$CASE_DIR/wakes")" "check: usage-limit: $id stopped on account claudeAgent (five_hour limit, resets 2026-11-14T15:20Z)" "the wake names cause, account, window, and reset"
  assert_contains "$(cat "$CTRL_STATE/.wake-queue")" "usage-limit:$id:run-1" "the wake is durably queued as a check row keyed by the run"
  rec="$CTRL_STATE/$id.usage-limit"
  assert_contains "$(cat "$rec")" "run=run-1" "the record names the failed run"
  assert_contains "$(cat "$rec")" "instance=claudeAgent" "the record names the account"
  assert_contains "$(cat "$rec")" "reset=1794669600" "the record keeps the reset time"
  reads=$(t3_fake_calls t3_thread_read | wc -l | tr -d ' ')
  t3_watch_usage_limit "$thread" "$id" hash-a; rc=$?
  expect_code 0 "$rc" "the same quiet screen stays on the usage-limit path"
  [ "$(t3_fake_calls t3_thread_read | wc -l | tr -d ' ')" = "$reads" ] || fail "the same quiet screen must not be classified again"
  t3_watch_usage_limit "$thread" "$id" hash-b; rc=$?
  expect_code 0 "$rc" "a new screen of the same stopped run is absorbed"
  [ "$(wc -l < "$CASE_DIR/wakes" | tr -d ' ')" = 1 ] || fail "the same run must not wake twice, got: $(cat "$CASE_DIR/wakes")"
  t3_world "$(t3_limited_thread_json "$thread" claudeAgent "Provider error")"
  rm -f "$rec"
  t3_watch_usage_limit "$thread" "$id" hash-c; rc=$?
  expect_code 1 "$rc" "an ordinary failure keeps the stale path"
  [ "$(wc -l < "$CASE_DIR/wakes" | tr -d ' ')" = 1 ] || fail "an ordinary failure raises no usage-limit wake"
  [ ! -e "$rec" ] || fail "an ordinary failure writes no usage-limit record"
  pass "watcher: a usage-limit stop raises one check wake per run naming account and reset, and is recorded; other failures keep the stale path"
}

run_usage_limit() {  # <args...>
  FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-usage-limit.sh" "$@" 2>&1
}

# The move checks the target against the catalog, configures first, reads the
# binding back, records the move, and only then steers; every refusal leaves
# the thread unmoved and sends nothing.
test_usage_limit_move() {
  local id out rc thread=mcp:0f1a2b3c-4d5e-4f6a-9b7c-8d9e0f1a2b3c configure send
  id=$(t3_uid t3limit-move)
  make_t3_control_task limit-move "$id" "$thread" failed
  t3_world "$(t3_limited_thread_json "$thread")"
  t3_two_accounts
  for target in codex claudeAgent nowhere; do
    out=$(run_usage_limit move "$id" --instance "$target"); rc=$?
    expect_code 4 "$rc" "a move to $target must be refused"$'\n'"$out"
  done
  t3_two_accounts '["claude-haiku-5-5"]'
  out=$(run_usage_limit move "$id" --instance claudeAgent_2); rc=$?
  expect_code 4 "$rc" "a target without the thread's model must be refused"$'\n'"$out"
  assert_contains "$out" "model_unknown" "the refusal names the missing model"
  assert_not_contains "$(t3_fake_calls t3_thread_configure)" modelSelection "a refused move must not change the binding"
  [ -z "$(t3_fake_calls t3_thread_send)" ] || fail "a refused move must send nothing"
  t3_two_accounts
  t3_world_set 'w.moveBinds = { model: "claude-haiku-5-5" }'
  out=$(run_usage_limit move "$id" --instance claudeAgent_2); rc=$?
  expect_code 1 "$rc" "a binding that reads back wrong must fail"$'\n'"$out"
  assert_contains "$out" "move_unproven" "the failure names the unproven binding"
  [ -z "$(t3_fake_calls t3_thread_send)" ] || fail "an unproven move must send nothing"
  t3_world "$(t3_limited_thread_json "$thread")"
  t3_two_accounts
  : > "$LOG"
  out=$(run_usage_limit move "$id" --instance claudeAgent_2); rc=$?
  expect_code 0 "$rc" "a move to a second Claude account with the model should succeed"$'\n'"$out"
  [ "$(t3_fake_calls t3_thread_configure | grep modelSelection)" = '{"threadId":"'"$thread"'","modelSelection":{"instanceId":"claudeAgent_2","model":"claude-sonnet-5","options":[{"id":"effort","value":"high"}]}}' ] \
    || fail "the move must keep the model and effort, got: $(t3_fake_calls t3_thread_configure)"
  configure=$(t3_log_line_of 'r.tool === "t3_thread_configure" && r.arguments && r.arguments.modelSelection')
  send=$(t3_log_line_of 'r.tool === "t3_thread_send"')
  [ "$configure" -gt 0 ] && [ "$send" -gt "$configure" ] || fail "configure must come before the message (configure line $configure, send line $send)"
  assert_contains "$(t3_fake_calls t3_thread_send)" "Firstmate instruction waiting" "the continuation goes through the ordinary steer"
  assert_contains "$(cat "$CTRL_STATE/$id.usage-limit")" "moved_to=claudeAgent_2" "the move is recorded"
  pass "fm-usage-limit.sh move: catalog-checked, configured before the message, read back, recorded, then steered; refusals move and send nothing"
}

# With no --instance the account comes from the captain's account order: a
# stopped account whose reset carve-out allows a reset is reset instead of
# left, and otherwise worker sizing picks among the other accounts; nothing
# moves when no account can be picked.
test_usage_limit_move_picks_by_the_account_order() {
  local id out rc thread=mcp:5e6f7a8b-9c0d-4e1f-8a2b-3c4d5e6f7a8b t3h
  id=$(t3_uid t3limit-pick)
  make_t3_control_task limit-pick "$id" "$thread" failed
  t3_world "$(t3_limited_thread_json "$thread")"
  t3_two_accounts
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent\nmodel=claude-sonnet-5\n' "$thread" > "$CTRL_STATE/$id.usage-limit"
  : > "$LOG"
  out=$(run_usage_limit move "$id"); rc=$?
  expect_code 1 "$rc" "with no sizing file there is no account order to pick by"$'\n'"$out"
  assert_contains "$out" "pass --instance" "the refusal says how to choose by hand"
  # The stopped account's carve-out allows a reset: that reset is applied instead.
  t3h="$CASE_DIR/t3h"
  mkdir -p "$t3h/userdata" "$t3h/caches"
  printf 'env-fake-1\n' > "$t3h/userdata/environment-id"
  printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"homePath":""}}}}\n' > "$t3h/userdata/settings.json"
  printf '{"usageLimits":{"resetCredits":{"availableCount":1,"options":[{"kind":"weekly","availableCount":1,"expiresAt":"2099-01-01T00:00:00Z"}]}}}\n' > "$t3h/caches/claudeAgent.json"
  printf 'claudeAgent use=1/1 treat=takes-every-job stop=banked:0 said=2026-12-09T08:07:00Z words=apply reset when needed\n' > "$CONFIG/reset-carve-outs"
  out=$(T3CODE_HOME="$t3h" run_usage_limit move "$id"); rc=$?
  expect_code 5 "$rc" "a stopped account that can apply its reset is not left"$'\n'"$out"
  assert_contains "$out" "not moved: claudeAgent can apply a banked reset now (yes: claudeAgent takes-every-job" "the refusal names the carve-out"
  assert_contains "$out" "bin/fm-usage-limit.sh resume claudeAgent" "the refusal names the resume"
  # With no T3CODE_HOME, the carve-out reads the T3 home worker sizing names.
  printf '{"accounts":[{"id":"claudeAgent","plan":"p"},{"id":"claudeAgent_2","plan":"p"}],"plans":{"p":{"weekly":{"other":0.1}}},"classes":[{"kind":"ship","model":"opus","effort":"high","p75":1,"p90":2,"busy_p90":10}],"t3_home":"%s"}\n' \
    "$t3h" > "$CONFIG/worker-sizing.json"
  out=$(env -u T3CODE_HOME FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-usage-limit.sh" move "$id" 2>&1); rc=$?
  expect_code 5 "$rc" "the carve-out is read in worker sizing's T3 home"$'\n'"$out"
  rm -f "$CONFIG/reset-carve-outs" "$CONFIG/worker-sizing.json"
  [ -z "$(t3_fake_calls t3_thread_send)" ] || fail "a refused move must send nothing"
  assert_not_contains "$(t3_fake_calls t3_thread_configure)" modelSelection "a refused move must not change the binding"
  # Worker sizing picks among the other accounts (here neither can be
  # measured, so the first other one, with a warning).
  printf '{"accounts":[{"id":"claudeAgent","plan":"p"},{"id":"claudeAgent_2","plan":"p"}],"plans":{"p":{"weekly":{"other":0.1}}},"classes":[{"kind":"ship","model":"opus","effort":"high","p75":1,"p90":2,"busy_p90":10}],"t3_home":"%s"}\n' \
    "$CASE_DIR/no-t3" > "$CONFIG/worker-sizing.json"
  out=$(run_usage_limit move "$id"); rc=$?
  expect_code 0 "$rc" "a picked move should succeed"$'\n'"$out"
  assert_contains "$out" "sizing: move claudeAgent_2" "the sizing line names the move"
  assert_contains "$(cat "$CTRL_STATE/$id.usage-limit")" "moved_to=claudeAgent_2" "the move is recorded"
  [ "$(tail -1 "$CTRL_DATA/worker-sizing/records.jsonl" | jq -r '[.event, .account, .moving_from] | join(" ")')" = "move claudeAgent_2 claudeAgent" ] ||
    fail "the sizing record names the move: $(tail -1 "$CTRL_DATA/worker-sizing/records.jsonl")"
  # A second move is sized off the account the worker is on now.
  out=$(run_usage_limit move "$id")
  assert_contains "$out" "sizing: move claudeAgent " "a second move leaves the account the worker moved to"$'\n'"$out"
  [ "$(tail -1 "$CTRL_DATA/worker-sizing/records.jsonl" | jq -r '.moving_from')" = claudeAgent_2 ] ||
    fail "the second move is sized off claudeAgent_2: $(tail -1 "$CTRL_DATA/worker-sizing/records.jsonl")"
  pass "fm-usage-limit.sh move with no --instance: a carve-out reset is applied instead, else the account order picks the account"
}

# A task started for a purpose never leaves its fixed account by the account
# order: its stopped account's reset is applied when a carve-out allows one,
# and otherwise the move is refused naming the purpose, its account and the
# soonest reset; --instance still moves it. A worker already moved off the
# account it stopped on is never told to apply a reset and resume there.
test_usage_limit_move_keeps_a_purpose_on_its_account() {
  local id out rc thread=mcp:6f7a8b9c-0d1e-4f2a-8b3c-4d5e6f7a8b9c t3h credits
  id=$(t3_uid t3limit-purpose)
  make_t3_control_task limit-purpose "$id" "$thread" failed
  t3_world "$(t3_limited_thread_json "$thread")"
  t3_two_accounts
  printf 'purpose=shareable-page\n' >> "$CTRL_STATE/$id.meta"
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent\nmodel=claude-sonnet-5\nreset=1794669600\n' "$thread" > "$CTRL_STATE/$id.usage-limit"
  t3h="$CASE_DIR/t3h"
  mkdir -p "$t3h/userdata" "$t3h/caches"
  printf 'env-fake-1\n' > "$t3h/userdata/environment-id"
  printf '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true,"config":{"homePath":""}},"claudeAgent_2":{"driver":"claudeAgent","enabled":true,"config":{"homePath":""}}}}\n' > "$t3h/userdata/settings.json"
  printf '{"accounts":[{"id":"claudeAgent","plan":"p"},{"id":"claudeAgent_2","plan":"p"}],"plans":{"p":{"weekly":{"other":0.1}}},"classes":[{"kind":"scout","model":"opus","effort":"high","p75":1,"p90":2,"busy_p90":10}],"t3_home":"%s","purposes":{"shareable-page":{"account":"claudeAgent","said":"2026-12-05T09:00:00Z","words":"shareable pages run on account one"}}}\n' \
    "$t3h" > "$CONFIG/worker-sizing.json"
  : > "$LOG"
  out=$(run_usage_limit move "$id"); rc=$?
  expect_code 6 "$rc" "a purpose's worker is not moved by the account order"$'\n'"$out"
  assert_contains "$out" "not moved: $id is a shareable-page job, which runs only on its fixed account claudeAgent (soonest reset: 2026-11-14T15:20Z)" "the refusal names the purpose, its account and its reset"
  assert_not_contains "$out" "sizing: move" "a purpose's worker is not sized onto another account"
  credits='{"usageLimits":{"resetCredits":{"availableCount":1,"options":[{"kind":"weekly","availableCount":1,"expiresAt":"2099-01-01T00:00:00Z"}]}}}'
  printf '%s\n' "$credits" > "$t3h/caches/claudeAgent.json"
  printf '%s\n' "$credits" > "$t3h/caches/claudeAgent_2.json"
  printf '%s\n' 'claudeAgent use=1/1 treat=takes-every-job stop=banked:0 said=2026-12-09T08:07:00Z words=apply reset when needed' \
    'claudeAgent_2 use=1/1 treat=takes-every-job stop=banked:0 said=2026-12-09T08:07:00Z words=apply reset when needed' > "$CONFIG/reset-carve-outs"
  out=$(env -u T3CODE_HOME FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-usage-limit.sh" move "$id" 2>&1); rc=$?
  expect_code 5 "$rc" "a purpose's stopped account that can apply its reset applies it"$'\n'"$out"
  assert_contains "$out" "bin/fm-usage-limit.sh resume claudeAgent" "the refusal names the resume"
  [ -z "$(t3_fake_calls t3_thread_send)" ] || fail "a refused move must send nothing"
  out=$(run_usage_limit move "$id" --instance claudeAgent_2); rc=$?
  expect_code 0 "$rc" "--instance moves a purpose's worker anyway"$'\n'"$out"
  assert_contains "$(cat "$CTRL_STATE/$id.usage-limit")" "moved_to=claudeAgent_2" "the move is recorded"
  out=$(env -u T3CODE_HOME FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-usage-limit.sh" move "$id" 2>&1); rc=$?
  expect_code 6 "$rc" "a moved purpose worker is still not moved by the account order"$'\n'"$out"
  assert_not_contains "$out" "resume claudeAgent" "a moved worker is never told to apply a reset and resume"
  assert_contains "$out" "its fixed account claudeAgent (soonest reset: unknown)" "a worker off its fixed account knows no reset for it"
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent_2\nmodel=claude-sonnet-5\nreset=1794669600\nmoved_to=claudeAgent\n' "$thread" > "$CTRL_STATE/$id.usage-limit"
  out=$(run_usage_limit move "$id"); rc=$?
  expect_code 6 "$rc" "a purpose worker moved back to its fixed account is still not moved"$'\n'"$out"
  assert_contains "$out" "its fixed account claudeAgent (soonest reset: unknown)" "the reset of the account it stopped on is not reported as its fixed account's"
  pass "fm-usage-limit.sh move: a purpose stays on its account, its reset applied or the move refused, and a moved worker never gets a dead-end resume"
}

# A reset account rings every worker still stopped on it, and no other.
test_usage_limit_resume() {
  local a b c d rc out t1=mcp:1a2b3c4d-5e6f-4a7b-8c8d-9e0f1a2b3c4d t2=mcp:2b3c4d5e-6f7a-4b8c-9d9e-0f1a2b3c4d5e
  local t3=mcp:3c4d5e6f-7a8b-4c9d-8e0f-1a2b3c4d5e6f t4=mcp:4d5e6f7a-8b9c-4d0e-9f1a-2b3c4d5e6f7a sends
  a=$(t3_uid t3limit-ra); b=$(t3_uid t3limit-rb); c=$(t3_uid t3limit-rc); d=$(t3_uid t3limit-rd)
  make_t3_control_task limit-resume "$a" "$t1" failed
  t3_world "$(t3_limited_thread_json "$t1")" "$(t3_limited_thread_json "$t2")" "$(t3_limited_thread_json "$t3" claudeAgent_2)" "$(t3_limited_thread_json "$t4")"
  for pair in "$b:$t2" "$c:$t3" "$d:$t4"; do
    mkdir -p "$CTRL_DATA/${pair%%:*}"
    write_spawn_brief "$CTRL_DATA" "${pair%%:*}"
    fm_write_meta "$CTRL_STATE/${pair%%:*}.meta" "window=fm-${pair%%:*}" "endpoint_task_id=${pair%%:*}" "worktree=$CTRL_WT" \
      "project=$CTRL_PROJ" "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" "backend=t3code" \
      "t3_thread_id=${pair#*:}" "t3_project_id=proj-1"
  done
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent\n' "$t1" > "$CTRL_STATE/$a.usage-limit"
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent\n' "$t2" > "$CTRL_STATE/$b.usage-limit"
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent_2\n' "$t3" > "$CTRL_STATE/$c.usage-limit"
  printf 'thread=%s\nrun=run-1\ninstance=claudeAgent\nmoved_to=claudeAgent_2\n' "$t4" > "$CTRL_STATE/$d.usage-limit"
  : > "$LOG"
  out=$(run_usage_limit resume claudeAgent); rc=$?
  expect_code 0 "$rc" "resume should succeed"$'\n'"$out"
  sends=$(t3_fake_calls t3_thread_send)
  [ "$(printf '%s\n' "$sends" | grep -c threadId)" = 2 ] || fail "exactly the two workers stopped on the account are rung, got: $sends"
  assert_contains "$sends" "$t1" "the first stopped worker is rung"
  assert_contains "$sends" "$t2" "the second stopped worker is rung"
  assert_contains "$(cat "$CTRL_STATE/$a.usage-limit")" "resumed_at=" "a rung worker's record notes the resume"
  [ -z "$(fm_usage_limit_get_test "$CTRL_STATE/$c.usage-limit" resumed_at)" ] || fail "a worker on another account is not rung"
  [ -z "$(fm_usage_limit_get_test "$CTRL_STATE/$d.usage-limit" resumed_at)" ] || fail "a moved worker stays on its new account"
  out=$(run_usage_limit resume nobody); rc=$?
  expect_code 0 "$rc" "resume of an account with no stopped worker is not an error"
  assert_contains "$out" "no worker is recorded as stopped on account nobody" "it says nothing was stopped there"
  pass "fm-usage-limit.sh resume: rings every worker still stopped on the reset account, not a moved one or another account's"
}

fm_usage_limit_get_test() {  # <record> <key>
  bash -c '. "$1/bin/fm-usage-limit-lib.sh"; fm_usage_limit_get "$2" "$3"' _ "$ROOT" "$1" "$2"
}

test_kill_stops_delegated_threads() {
  local call
  t3_case kill-children
  t3_world "$(t3_thread_json thread-live running false)"
  t3_world_set 'w.threads.child = { ...w.threads["thread-live"], threadId: "child", parentThreadId: "thread-live", relationshipToParent: "subagent", activeRunId: "run-c",
    runs: [{ runId: "run-c", status: "running", requestedAt: "2026-10-31T00:00:00Z", startedAt: "2026-10-31T00:00:00Z", completedAt: null }] }'
  t3_run 'fm_backend_t3code_kill thread-live' || fail "kill of a worker with a running child should succeed with Stop"
  [ "$(t3_dispatch_types)" = "t3_thread_interrupt t3_thread_organize" ] || fail "kill must Stop, then archive, got '$(t3_dispatch_types)'"
  call=$(t3_log_line_of 'r.tool === "t3_thread_interrupt"')
  [ "$(t3_request "$call" 'r.arguments.stop')" = true ] || fail "kill must send stop:true where the schema declares it"
  [ "$(t3_json_field "$T3_FAKE_WORLD" 'd.threads.child.activeRunId')" = null ] || fail "Stop must end the delegated thread's run"
  t3_world "$(t3_thread_json thread-live completed false)"
  t3_world_set 'w.noStop = true; w.threads.child = { ...w.threads["thread-live"], threadId: "child", parentThreadId: "thread-live", relationshipToParent: "subagent", status: "running", activeRunId: "run-c",
    runs: [{ runId: "run-c", status: "running", requestedAt: "2026-10-31T00:00:00Z", startedAt: "2026-10-31T00:00:00Z", completedAt: null }] }'
  : > "$LOG"
  FM_T3CODE_ARCHIVE_TIMEOUT_MS=300 t3_run 'fm_backend_t3code_kill thread-live' 2>"$CASE_DIR/kill.err" && fail "a kill on a server without Stop must fail while a delegated thread runs"
  assert_contains "$(cat "$CASE_DIR/kill.err")" "delegated thread(s) child still run" "the failure names the running child"
  pass "fm_backend_t3code_kill: Stop ends a worker's delegated threads, and without Stop a running child leaves the close unproven"
}

# t3_markdown_backlog <data-dir> [id title]...: a pinned markdown backlog in
# <data-dir>, addressed from its parent as fm-spawn.sh addresses a home's.
t3_markdown_backlog() {
  local data=$1
  shift
  mkdir -p "$data"
  printf '%s\n' 'backend = "markdown"' '' '[markdown]' "path = \"${data##*/}/backlog.md\"" > "${data%/*}/.tasks.toml"
  printf '%s\n' '# Backlog' '' '## In flight' '' '## Queued' '' '## Done' > "$data/backlog.md"
  while [ "$#" -ge 2 ]; do
    tasks-axi add "$1" "$2" --kind ship --file "$data/backlog.md" >/dev/null || return 1
    shift 2
  done
}

test_backlog_row_title_reader() {
  local data out rc
  command -v tasks-axi >/dev/null 2>&1 || { pass "skipped backlog title reader case (tasks-axi is not installed)"; return 0; }
  t3_case backlog-title
  data="$CASE_DIR/data"
  t3_markdown_backlog "$data" quoted 'Fix the "quoted" café:  card labels' || fail "could not seed the backlog"
  title_of() { HOME="$SPAWN_HOME" bash -c '. "$1/bin/fm-tasks-axi-lib.sh"; . "$1/bin/fm-backlog-transition-lib.sh"; shift; fm_backlog_row_title "$@"' _ "$ROOT" "$@"; }
  out=$(title_of "$data" quoted); rc=$?
  expect_code 0 "$rc" "a row's title should read back"
  [ "$out" = 'Fix the "quoted" café: card labels' ] || fail "the title should decode quotes and keep multibyte text, on one line, got '$out'"
  out=$(title_of "$data" quoted 12)
  [ "$out" = 'Fix the "qu…' ] || fail "a title longer than the cap should end in an ellipsis at the cap, got '$out'"
  out=$(title_of "$data" quoted 200)
  [ "$out" = 'Fix the "quoted" café: card labels' ] || fail "a title within the cap should be untouched, got '$out'"
  out=$(title_of "$data" absent 2>&1); rc=$?
  expect_code 1 "$rc" "a missing row has no title"
  [ -z "$out" ] || fail "a missing row should print nothing, got '$out'"
  out=$(title_of "$CASE_DIR/no-data" quoted 2>&1); rc=$?
  expect_code 1 "$rc" "a missing backlog has no title"
  [ -z "$out" ] || fail "a missing backlog should print nothing, got '$out'"
  pass "fm_backlog_row_title: decodes one line, caps with an ellipsis, and prints nothing when the row or backlog is absent"
}

test_spawn_titles_thread_from_backlog_item() {
  local proj wt data state id out fb create title expected
  command -v tasks-axi >/dev/null 2>&1 || { pass "skipped backlog-titled spawn case (tasks-axi is not installed)"; return 0; }
  id=$(t3_uid t3titled1)
  t3_case spawn-titled
  proj="$CASE_DIR/spawn-project"
  wt="$CASE_DIR/spawn-wt"
  data="$CASE_DIR/data"
  state="$CASE_DIR/state"
  title='Show the backlog item'"'"'s own words on the T3 crew card instead of the machine-readable "fm-" task id everywhere'
  expected='Show the backlog item'"'"'s own words on the T3 crew card instead of the machine-readable "fm-" tas…'
  fm_git_worktree "$proj" "$wt" "fm/$id"
  t3_markdown_backlog "$data" "$id" "$title" || fail "could not seed the backlog"
  mkdir -p "$data/$id" "$state" "$CASE_DIR/home/state"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  FM_T3_PROJ="$proj" t3_world_set 'w.projects[0].workspaceRoot = process.env.FM_T3_PROJ'
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$wt" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_PROJECTS_OVERRIDE="$CASE_DIR/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode local-only --yolo off --model claude-sonnet-5 --backend t3code 2>&1 )
  expect_code 0 $? "fm-spawn.sh --backend t3code should succeed with a backlog item"$'\n'"$out"
  create=$(t3_log_line_of 'r.tool === "t3_thread_launch"')
  [ "$(t3_request "$create" 'r.arguments.title')" = "$expected" ] \
    || fail "the launch title should be the backlog item's title capped at 96 characters, got '$(t3_request "$create" 'r.arguments.title')'"
  assert_contains "$out" "window=fm-$id" "the spawn summary keeps the window alias"
  assert_grep "window=fm-$id" "$state/$id.meta" "the record keeps the window alias, not the display title"
  assert_no_grep "$expected" "$state/$id.meta" "the display title must not enter the task record"
  [ "$(cd "$CASE_DIR" && tasks-axi show "$id" --file "$data/backlog.md" | sed -n 's/^  state: //p')" = in_flight ] \
    || fail "the spawn should still move the item In flight"
  pass "fm-spawn.sh --backend t3code: the thread is titled with the backlog item's title, and the record keeps window=fm-<id>"
}

# A codex scout's environment rides the thread like every harness's, with the
# TRACEPARENT the task record holds, and Codex's own trust configuration is
# never consulted.
test_spawn_codex_scout_thread_environment_carries_traceparent() {
  local id out rc tp
  id=$(t3_uid t3codexz1)
  t3_case spawn-codex
  t3_worker_setup "$id"
  # A worker's trace context is this home's frozen session decision
  # (bin/fm-trace-context-lib.sh): the session lock pid plus an `on` record.
  printf '%s\n' "$$" > "$CASE_DIR/state/.lock"
  printf '%s on\n' "$$" > "$CASE_DIR/state/.trace-context-effective"
  mkdir -p "$CASE_DIR/codex-home"
  out=$(CODEX_HOME="$CASE_DIR/codex-home" t3_worker_spawn "$id" codex --model gpt-5.6-sol); rc=$?
  expect_code 0 "$rc" "a codex scout on t3code should spawn against the fake T3 server"$'\n'"$out"
  assert_not_contains "$out" "could not confirm" "a codex spawn no longer checks Codex trust"
  [ "$(t3_launch_field 'a.environment.GOTMPDIR')" = "/tmp/fm-$id/gotmp" ] || fail "the thread environment must carry GOTMPDIR"
  [ "$(t3_launch_field 'a.environment.FM_TASK_ID')" = "$id" ] || fail "a scout's thread environment must carry FM_TASK_ID"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_VALUE_0')" = "$CASE_DIR/state/$id.git-hooks" ] || fail "a scout's thread environment must select the installed Git hook"
  tp=$(t3_launch_field 'a.environment.TRACEPARENT')
  case "$tp" in 00-????????????????????????????????-????????????????-??) ;; *) fail "the thread environment must carry a W3C TRACEPARENT when trace context is on, got '$tp'" ;; esac
  grep -qxF "traceparent=$tp" "$CASE_DIR/state/$id.meta" || fail "the delivered TRACEPARENT must be the one recorded in the meta, got '$(grep '^traceparent=' "$CASE_DIR/state/$id.meta")'"
  assert_contains "$(t3_launch_field 'a.instructions')" "first-party task instructions" "a codex worker receives the channel statement too"
  assert_absent "$WORKER_WT/.codex/config.toml" "a codex worker writes no Codex config"
  assert_absent "$WORKER_WT/.claude/settings.local.json" "a codex worker writes no Claude settings"
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_send" ] || fail "spawn must launch then send the brief, got '$(t3_dispatch_types)'"
  pass "fm-spawn.sh --backend t3code codex: the thread environment carries GOTMPDIR, FM_TASK_ID, and the recorded TRACEPARENT"
}
# A seeded secondmate home on its own git branch, with the charter the launch
# turn must carry (validate_firstmate_home_for_spawn needs the marker,
# AGENTS.md, and bin/). The primary home is $CASE_DIR/home with the case's
# config dir, so the bearer is read from there.
make_t3_secondmate_home() {  # <home> <id>
  local home=$1 id=$2
  t3_task_id "$id"
  mkdir -p "$home/bin" "$home/data"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf '# Charter\nRun the fleet for the T3 secondmate test.\n' > "$home/data/charter.md"
  git -C "$home" init -q -b sm/home
  git -C "$home" add -A
  git -C "$home" -c user.name=t -c user.email=t@example.invalid commit -qm seed
}

# spawn_t3_secondmate <id> <home> <harness> <model> -> spawn output; status in $?
spawn_t3_secondmate() {
  local id=$1 home=$2 harness=$3 model=$4
  mkdir -p "$CASE_DIR/home/state" "$CASE_DIR/home/data"
  touch "$CASE_DIR/home/state/.last-watcher-beat"
  HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CASE_DIR/home/state" FM_DATA_OVERRIDE="$CASE_DIR/home/data" \
    FM_CONFIG_OVERRIDE="$CONFIG" FM_PROJECTS_OVERRIDE="$CASE_DIR/home/projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$home" "$harness" --model "$model" --backend t3code --secondmate 2>&1
}

# A t3code secondmate receives the pane launch facts plus its supervisor
# backend, steering inbox, and Git hook identity through the thread
# environment, without its own not-yet-assigned thread id: its daemon finds
# its thread by home.
assert_t3_secondmate_env() {  # <reader "<name>"> <label> <home> <supervision-model> <id>
  local read=$1 label=$2 home=$3 model=$4 id=$5 name expect
  while IFS='=' read -r name expect; do
    [ "$($read "$name")" = "$expect" ] || fail "$label: $name should be '$expect', got '$($read "$name")'"
  done <<EOF
FM_ROOT_OVERRIDE=
FM_STATE_OVERRIDE=
FM_DATA_OVERRIDE=
FM_PROJECTS_OVERRIDE=
FM_CONFIG_OVERRIDE=
COMPACT_ADVISER_DISABLE=1
FM_PUBLIC_FOLLOWUP_PRIMARY_HOME=$CASE_DIR/home
FM_HOME=$home
FM_TRACE_CONTEXT=off
FM_SUPERVISION_MODEL=$model
FM_SUPERVISOR_BACKEND=t3code
FM_TASK_INBOX=$CASE_DIR/home/state/$id.inbox
GIT_CONFIG_COUNT=1
GIT_CONFIG_KEY_0=core.hooksPath
GIT_CONFIG_VALUE_0=$CASE_DIR/home/state/$id.git-hooks
EOF
  [ "$($read FM_SUPERVISOR_TARGET)" = undefined ] || fail "$label: a secondmate cannot carry its own not-yet-assigned thread id"
  [ "$($read FM_TASK_ID)" = undefined ] || fail "$label: a secondmate is not a task worker and must not carry FM_TASK_ID"
  [ "$($read TRACEPARENT)" = undefined ] || fail "$label: TRACEPARENT must be absent when trace context is off"
}

test_spawn_secondmate_runs_thread_in_home_with_env() {
  local id home out thread project create turn
  id=$(t3_uid t3smz1)
  t3_case spawn-secondmate
  home="$CASE_DIR/sm-home"
  make_t3_secondmate_home "$home" "$id"
  # The home's own settings, which the spawn must leave untouched.
  mkdir -p "$home/.claude"
  printf '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"CAPTAIN_VAR":"keep"}}\n' > "$home/.claude/settings.local.json"
  out=$(spawn_t3_secondmate "$id" "$home" claude claude-sonnet-5)
  expect_code 0 $? "fm-spawn.sh --backend t3code --secondmate should succeed against the fake T3 server"$'\n'"$out"
  [ "$(t3_dispatch_types)" = "t3_project_create t3_thread_launch t3_thread_send" ] \
    || fail "a secondmate spawn must create the home's project, then launch the thread, then send the charter, got '$(t3_dispatch_types)'"
  create=$(t3_log_line_of 'r.tool === "t3_project_create"')
  [ "$(t3_request "$create" 'r.arguments.title')" = sm-home ] || fail "the home's T3 project must carry its directory name as the title, got '$(t3_request "$create" 'r.arguments.title')'"
  [ "$(t3_request "$create" 'r.arguments.workspaceRoot')" = "$(cd "$home" && pwd -P)" ] || fail "the home's T3 project workspaceRoot must be the home"
  project=$(bash -c '. "$1"; fm_meta_get "$2" t3_project_id' _ "$ROOT/bin/fm-backend.sh" "$CASE_DIR/home/state/$id.meta")
  thread=$(bash -c '. "$1"; fm_meta_get "$2" t3_thread_id' _ "$ROOT/bin/fm-backend.sh" "$CASE_DIR/home/state/$id.meta")
  create=$(t3_log_line_of 'r.tool === "t3_thread_launch"')
  [ "$(t3_request "$create" 'r.arguments.projectId')" = "$project" ] || fail "the thread must be launched on the home's project"
  [ "$(t3_request "$create" 'r.arguments.workspaceStrategy')" = '{"type":"root","branch":"sm/home"}' ] || fail "a secondmate thread runs at the home's root on its current branch, got '$(t3_request "$create" 'r.arguments.workspaceStrategy')'"
  [ "$(t3_request "$create" 'r.arguments.title')" = "fm-$id" ] || fail "the launch title should be the window alias"
  [ "$(t3_request "$create" 'r.arguments.modelSelection')" = '{"instanceId":"claudeAgent","model":"claude-sonnet-5"}' ] || fail "the launch must carry the secondmate's model selection"
  turn=$(t3_log_line_of 'r.tool === "t3_thread_send"')
  [ "$(t3_request "$turn" 'r.arguments.threadId')" = "$thread" ] || fail "the charter must go to the launched thread"
  assert_contains "$(t3_request "$turn" 'r.arguments.message')" "FIRSTMATE_OP: v1 launch-brief:" "the first message must carry the encoded brief"
  assert_contains "$(t3_request "$turn" 'r.arguments.message')" "Run the fleet for the T3 secondmate test." "the first message must carry the charter body"
  assert_grep "backend=t3code" "$CASE_DIR/home/state/$id.meta" "meta missing backend=t3code"
  assert_grep "kind=secondmate" "$CASE_DIR/home/state/$id.meta" "meta missing kind=secondmate"
  assert_grep "home=$home" "$CASE_DIR/home/state/$id.meta" "meta missing home="
  assert_absent "$home/CLAUDE.local.md" "a secondmate runs under its own supervisor contract and gets no task-worker statement"
  assert_grep "t3_thread_id=$thread" "$CASE_DIR/home/state/$id.meta" "meta missing the created thread id"
  assert_grep "t3_project_id=$project" "$CASE_DIR/home/state/$id.meta" "meta missing the created project id"
  [ "$(t3_json_field "$home/.claude/settings.local.json" 'JSON.stringify(d)')" = '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"CAPTAIN_VAR":"keep"}}' ] \
    || fail "the home's own settings must stay untouched, got '$(cat "$home/.claude/settings.local.json")'"
  [ "$(t3_launch_field 'a.environment.GOTMPDIR')" = "/tmp/fm-$id/gotmp" ] || fail "the thread environment must carry GOTMPDIR"
  [ "$(t3_launch_field 'Object.keys(a.environment).length')" = 16 ] || fail "the thread environment should carry GOTMPDIR plus the secondmate environment, got $(t3_launch_field 'Object.keys(a.environment)')"
  read_claude_env() { t3_launch_field "a.environment[\"$1\"]"; }
  assert_t3_secondmate_env read_claude_env "claude secondmate thread environment" "$home" autoarm "$id"
  [ "$(t3_launch_field 'a.instructions')" = undefined ] || fail "a secondmate never receives the task-worker statement"
  assert_absent "$home/.codex/config.toml" "a claude secondmate writes no codex config"
  [ -L "$home/config/t3code-token" ] || fail "the secondmate home must link the primary's credential, not copy it"
  cmp -s "$home/config/t3code-token" "$CONFIG/t3code-token" || fail "the home's credential link must resolve to the primary's credential"
  printf 'rotated\n' > "$CONFIG/t3code-token"
  [ "$(cat "$home/config/t3code-token")" = rotated ] || fail "a fresh primary sign-in must reach the secondmate home"
  pass "fm-spawn.sh --backend t3code --secondmate: project on the home, root-strategy thread, charter message, launch prefix in the thread environment"
}

test_spawn_codex_secondmate_rides_thread_environment() {
  local id home out
  id=$(t3_uid t3smz2)
  t3_case spawn-secondmate-codex
  home="$CASE_DIR/sm-home-codex"
  make_t3_secondmate_home "$home" "$id"
  out=$(spawn_t3_secondmate "$id" "$home" codex gpt-5.6-sol)
  expect_code 0 $? "a codex secondmate on t3code should spawn against the fake T3 server"$'\n'"$out"
  [ "$(t3_dispatch_types)" = "t3_project_create t3_thread_launch t3_thread_send" ] || fail "unexpected mutations '$(t3_dispatch_types)'"
  [ "$(t3_launch_field 'a.environment.GOTMPDIR')" = "/tmp/fm-$id/gotmp" ] || fail "the thread environment must carry GOTMPDIR"
  read_codex_env() { t3_launch_field "a.environment[\"$1\"]"; }
  assert_t3_secondmate_env read_codex_env "codex secondmate thread environment" "$home" persistent "$id"
  assert_absent "$home/.codex/config.toml" "a codex secondmate writes no Codex config"
  assert_absent "$home/.claude/settings.local.json" "a codex secondmate writes no Claude settings"
  pass "fm-spawn.sh --backend t3code --secondmate codex: the launch prefix rides the thread environment"
}
test_spawn_refuses_t3code_when_token_rejected() {
  local proj data state id out status fb
  id=$(t3_uid t3authz1)
  t3_case spawn-bad-token
  t3_world_set 'w.revoked = true'
  proj="$CASE_DIR/project"; data="$CASE_DIR/data"; state="$CASE_DIR/state"
  fm_git_init_commit "$proj"
  mkdir -p "$data/$id" "$state" "$CASE_DIR/home/state"
  write_spawn_brief "$data" "$id"
  touch "$state/.last-watcher-beat"
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  out=$( HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$proj" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_PROJECTS_OVERRIDE="$CASE_DIR/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" claude --mode no-mistakes --yolo off --backend t3code 2>&1 )
  status=$?
  [ "$status" -ne 0 ] || fail "fm-spawn.sh --backend t3code should refuse when the T3 server rejects the credential"
  assert_contains "$out" "signs in again" "the refusal must name the fresh sign-in"
  assert_absent "$state/$id.meta" "a runtime refusal must not record metadata"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "spawn must refuse before leasing a slot"
  [ -z "$(t3_dispatch_types)" ] || fail "spawn must refuse before dispatching anything"
  pass "fm-spawn.sh --backend t3code: refuses before mutation when the credential is rejected"
}

# t3_worker_setup <id> -> sets WORKER_PROJ and WORKER_WT: a project and the
# worktree the fake treehouse leases for it, in the current case.
t3_worker_setup() {
  local id=$1
  t3_task_id "$id"
  WORKER_PROJ="$CASE_DIR/spawn-project"; WORKER_WT="$CASE_DIR/spawn-wt"
  fm_git_worktree "$WORKER_PROJ" "$WORKER_WT" "fm/$id"
  mkdir -p "$CASE_DIR/data/$id" "$CASE_DIR/state" "$CASE_DIR/home/state"
  write_spawn_brief "$CASE_DIR/data" "$id"
  touch "$CASE_DIR/state/.last-watcher-beat"
  FM_T3_PROJ="$WORKER_PROJ" t3_world_set 'w.projects[0].workspaceRoot = process.env.FM_T3_PROJ'
}

# t3_worker_spawn <id> <harness> [spawn-arg ...] -> output; status in $?.
t3_worker_spawn() {
  local id=$1 harness=$2 fb
  shift 2
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  HOME="$SPAWN_HOME" CLAUDE_CONFIG_DIR='' PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$WORKER_WT" \
    FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CASE_DIR/state" FM_DATA_OVERRIDE="$CASE_DIR/data" FM_CONFIG_OVERRIDE="$CONFIG" \
    FM_PROJECTS_OVERRIDE="$CASE_DIR/unused-projects" FM_SPAWN_NO_GUARD=1 \
    "$ROOT/bin/fm-spawn.sh" "$id" "$WORKER_PROJ" "$harness" --scout --backend t3code "$@" 2>&1
}

test_spawn_refuses_launch_settings_t3_cannot_honor() {  # <config-file> <content> <expected-error> [harness]
  local file=$1 content=$2 expect=$3 harness=${4:-claude} model id out rc
  case "$harness" in claude) model=claude-sonnet-5 ;; codex) model=gpt-5.6-sol ;; esac
  id=$(t3_uid "t3cfgz-$file")
  t3_case "spawn-refuse-$file"
  printf '%s\n' "$content" > "$CONFIG/$file"
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" "$harness" --model "$model"); rc=$?
  expect_code 1 "$rc" "a t3code $harness spawn must refuse config/$file=$content"$'\n'"$out"
  assert_contains "$out" "$expect" "the refusal must name config/$file"
  [ -z "$(t3_dispatch_types)" ] || fail "the refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "the refusal must come before the slot is leased"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code $harness: refuses config/$file=$content it cannot honor before any mutation"
}

# The default posture is T3's own full-access mode, so an explicit bypass file
# changes nothing and the codex worker still launches.
test_spawn_codex_accepts_bypass_approval_mode() {
  local id out rc mode
  id=$(t3_uid t3cfgzcodexbypass)
  t3_case spawn-codex-approval-bypass
  printf 'bypass\n' > "$CONFIG/codex-approval-mode"
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" codex --model gpt-5.6-sol); rc=$?
  expect_code 0 "$rc" "a t3code codex spawn with config/codex-approval-mode=bypass should launch"$'\n'"$out"
  mode=$(sed -n 's/^approval_mode=//p' "$CASE_DIR/state/$id.meta")
  [ "$mode" = bypass ] || fail "the launched codex worker records approval_mode=bypass, got '$mode'"
  pass "fm-spawn.sh --backend t3code codex: config/codex-approval-mode=bypass still launches"
}

test_spawn_refuses_raw_launch_command() {
  local id out rc
  id=$(t3_uid t3rawz)
  t3_case spawn-refuse-raw-launch
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" 'claude --dangerously-skip-permissions --verbose'); rc=$?
  expect_code 1 "$rc" "a t3code spawn must refuse a raw launch command"$'\n'"$out"
  assert_contains "$out" "backend=t3code cannot run a raw launch command" "the refusal must name the raw launch command"
  [ -z "$(t3_dispatch_types)" ] || fail "the refusal must come before any T3 mutation, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "the refusal must come before the slot is leased"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code: refuses a raw launch command before any mutation"
}

test_spawn_abort_returns_lease_only_after_archive() {  # <ok|fail>
  local archive=$1 id out rc return_line
  id=$(t3_uid "t3abortz$archive")
  t3_case "spawn-abort-$archive"
  # A refused launch turn aborts the spawn after the thread exists and before
  # T3 accepts its launch brief.
  if [ "$archive" = ok ]; then
    t3_world_set 'w.failTools = { t3_thread_send: { code: "turn_refused", message: "launch turn refused" } }'
  else
    t3_world_set 'w.failTools = { t3_thread_send: { code: "turn_refused", message: "launch turn refused" }, t3_thread_organize: { code: "boom", message: "archive failed" } }'
  fi
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  [ "$rc" -ne 0 ] || fail "the blocked spawn should abort"$'\n'"$out"
  return_line=$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')
  if [ "$archive" = ok ]; then
    [ "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" -gt "$(t3_log_line_of 'r.tool === "t3_thread_launch"')" ] \
      || fail "an abort must archive the idle thread, got '$(t3_dispatch_types)'"
    [ "$return_line" -gt "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" ] || fail "an abort must return the lease after the archive"$'\n'"$out"
    pass "fm-spawn.sh --backend t3code: an abort archives the thread, then returns the lease"
  else
    [ "$return_line" -eq 0 ] || fail "an abort whose archive failed must keep the lease a live thread still points at"
    assert_contains "$out" "stays leased" "the warning must say the lease was kept"
    assert_contains "$out" "treehouse return --force" "the warning must name the manual return"
    pass "fm-spawn.sh --backend t3code: an abort that cannot archive the thread keeps the lease"
  fi
}

test_uncertain_thread_launch_keeps_lease() {
  local id out rc
  id=$(t3_uid t3uncertain)
  t3_case spawn-uncertain
  t3_world_set 'w.dropTools = { t3_thread_launch: 1 }'
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 1 "$rc" "a lost launch response must abort spawn"
  [ "$(t3_dispatch_types)" = 't3_thread_launch!' ] || fail "a launch without an idempotency key must not be retried, got '$(t3_dispatch_types)'"
  assert_contains "$out" "did not report an outcome" "an uncertain launch must say so"
  assert_contains "$out" "stays leased until any thread T3 bound to it is found" "an uncertain launch must retain the slot"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -eq 0 ] || fail "an uncertain launch returned the lease"
  assert_absent "$CASE_DIR/state/$id.meta" "an uncertain launch must not publish metadata"
  pass "fm-spawn.sh --backend t3code: a launch whose response was lost keeps the lease"
}

# Inherited Git config can carry credentials (an extraheader bearer token, a
# url.insteadOf with an embedded token), so the thread environment carries
# only Firstmate's own hook entry, for every harness.
test_spawn_never_writes_inherited_git_config() {
  local harness model id out rc secret=fm-inherited-secret-7f3a
  for harness in claude codex; do
    case "$harness" in claude) model=claude-sonnet-5 ;; codex) model=gpt-5.6-sol ;; esac
    id=$(t3_uid "t3gitcfgz$harness")
    t3_case "spawn-git-config-$harness"
    t3_worker_setup "$id"
    out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.https://example.invalid/.extraheader \
      GIT_CONFIG_VALUE_0="AUTHORIZATION: bearer $secret" \
      t3_worker_spawn "$id" "$harness" --model "$model"); rc=$?
    expect_code 0 "$rc" "a $harness spawn with inherited Git config entries should succeed"$'\n'"$out"
    if grep -rqF "$secret" "$WORKER_WT" "$CASE_DIR/state"; then
      fail "an inherited GIT_CONFIG_VALUE must never be written to disk by a $harness spawn: $(grep -rlF "$secret" "$WORKER_WT" "$CASE_DIR/state")"
    fi
    assert_not_contains "$(t3_launch_field 'JSON.stringify(a.environment)')" "$secret" "an inherited GIT_CONFIG_VALUE must never reach a $harness thread environment"
  done
  t3_case spawn-git-config-entries
  id=$(t3_uid t3gitcfgzentries)
  t3_worker_setup "$id"
  out=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=fm-inherited-helper \
    t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a claude spawn with an inherited credential helper should succeed"$'\n'"$out"
  [ "$(t3_launch_field 'Object.keys(a.environment).filter((k) => k.startsWith("GIT_CONFIG_")).sort().join(" ")')" = \
    "GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0" ] || fail "the thread environment carries exactly one Git config entry, got $(t3_launch_field 'JSON.stringify(a.environment)')"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_COUNT')" = 1 ] || fail "the thread environment's Git config count is Firstmate's one hook entry"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_KEY_0')" = core.hooksPath ] || fail "the thread environment's one Git config entry is core.hooksPath"
  [ "$(t3_launch_field 'a.environment.GIT_CONFIG_VALUE_0')" = "$CASE_DIR/state/$id.git-hooks" ] \
    || fail "the thread environment's hook entry selects the installed hook"
  pass "fm-spawn.sh --backend t3code: inherited Git config values never reach the thread environment, which carries only Firstmate's hook entry"
}

# A secondmate's environment rides the thread, so its home's settings file is
# never written: a symlinked one launches and its target stays untouched.
test_spawn_secondmate_leaves_symlinked_claude_settings_alone() {
  local id home out rc target
  id=$(t3_uid t3smlinkz)
  t3_case spawn-secondmate-settings-link
  home="$CASE_DIR/sm-home"
  make_t3_secondmate_home "$home" "$id"
  target="$CASE_DIR/outside-settings.json"
  printf '{"env":{"OUTSIDE":"1"}}\n' > "$target"
  mkdir -p "$home/.claude"
  ln -s "$target" "$home/.claude/settings.local.json"
  out=$(spawn_t3_secondmate "$id" "$home" claude claude-sonnet-5); rc=$?
  expect_code 0 "$rc" "a claude secondmate must launch beside a symlinked Claude settings file"$'\n'"$out"
  [ "$(cat "$target")" = '{"env":{"OUTSIDE":"1"}}' ] || fail "the symlink's target must be left untouched, got '$(cat "$target")'"
  [ -L "$home/.claude/settings.local.json" ] || fail "the symlink must remain"
  pass "fm-spawn.sh --backend t3code --secondmate: a symlinked .claude/settings.local.json is never written through"
}
test_launch_gate_failure_returns_lease() {
  local id out rc
  id=$(t3_uid t3gatez)
  t3_case spawn-launch-gate-down
  t3_worker_setup "$id"
  # codex: a claude spawn's pull-request-tool version read would spend the
  # dropped call before the launch request.
  out=$(T3_FAKE_WORLD="$T3_FAKE_WORLD" FM_T3_TREEHOUSE_GET_WORLD='w.dropTools = { t3_environment_read: 1 }' \
    t3_worker_spawn "$id" codex --model gpt-5.6-sol); rc=$?
  expect_code 1 "$rc" "a launch whose gate failed must abort spawn"$'\n'"$out"
  [ -z "$(t3_dispatch_types)" ] || fail "no launch may be requested after the gate failed, got '$(t3_dispatch_types)'"
  assert_not_contains "$out" "did not report an outcome" "a launch that was never requested is not an uncertain launch"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -gt 0 ] \
    || fail "a launch that was never requested must return the lease"$'\n'"$out"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code: a gate failure before the launch request returns the lease"
}

test_refused_launch_turn_archives_thread_and_returns_lease() {
  local harness model id out rc
  for harness in claude codex; do
    case "$harness" in claude) model=claude-sonnet-5 ;; codex) model=gpt-5.6-sol ;; esac
    id=$(t3_uid "t3turnz$harness")
    t3_case "spawn-launch-turn-refused-$harness"
    t3_world_set 'w.failTools = { t3_thread_send: { code: "turn_refused", message: "launch turn refused" } }'
    t3_worker_setup "$id"
    out=$(t3_worker_spawn "$id" "$harness" --model "$model"); rc=$?
    expect_code 1 "$rc" "a refused $harness launch turn must abort spawn"$'\n'"$out"
    assert_contains "$out" "T3 refused the launch turn" "the refusal is reported"
    [ "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" -gt "$(t3_log_line_of 'r.tool === "t3_thread_send"')" ] \
      || fail "the idle thread of a rolled-back $harness dispatch must be archived"$'\n'"$out"
    [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -gt \
      "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" ] || fail "the lease must return after the archive"$'\n'"$out"
    assert_absent "$CASE_DIR/state/$id.meta" "the rolled-back dispatch leaves no record"
    assert_absent "$WORKER_WT/.claude/settings.local.json" "a returned $harness slot must not keep the aborted spawn's Claude settings"
  done
  pass "fm-spawn.sh --backend t3code: a refused launch turn archives the thread, removes its hook files, then returns the lease"
}

test_misbound_thread_launch_returns_lease() {
  local id out rc
  id=$(t3_uid t3misbound)
  t3_case spawn-misbound
  t3_world_set 'w.bindWorktree = "/somewhere/else"'
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 1 "$rc" "a thread T3 bound to another worktree must abort spawn"$'\n'"$out"
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_organize" ] || fail "the mis-bound thread must be archived, got '$(t3_dispatch_types)'"
  assert_not_contains "$out" "did not report an outcome" "an archived mis-bound thread is not an uncertain launch"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -gt \
    "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" ] || fail "the lease must return after the archive"$'\n'"$out"
  pass "fm-spawn.sh --backend t3code: a thread T3 bound elsewhere is archived and the lease returned"
}

# The lease is returned with --force, which discards what the slot holds, so a
# slot holding uncommitted work gets no thread and is never returned.
test_dirty_leased_slot_is_kept_without_a_thread() {
  local id out rc
  id=$(t3_uid t3dirtyz)
  t3_case spawn-dirty-slot
  t3_worker_setup "$id"
  printf 'uncommitted\n' > "$WORKER_WT/work-in-progress.txt"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 1 "$rc" "a leased slot holding uncommitted work must refuse the spawn"$'\n'"$out"
  assert_contains "$out" "refusing to discard uncommitted work" "the refusal names the uncommitted work"
  assert_contains "$out" "treehouse return --force $WORKER_WT" "the refusal must name the manual return"
  [ -z "$(t3_dispatch_types)" ] || fail "no thread may be launched on a slot holding uncommitted work, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -eq 0 ] \
    || fail "a slot holding uncommitted work must never be force-returned"$'\n'"$out"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code: a leased slot holding uncommitted work gets no thread and keeps its lease"
}

# A clean slot whose refresh fails holds nothing to lose, so it gets no thread
# and goes back to the pool.
test_clean_slot_refresh_failure_returns_lease() {
  local id out rc
  id=$(t3_uid t3fetchz)
  t3_case spawn-fetch-failure
  t3_worker_setup "$id"
  git -C "$WORKER_PROJ" remote set-url origin "$CASE_DIR/missing-origin.git"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 1 "$rc" "a leased slot whose origin cannot be fetched must refuse the spawn"$'\n'"$out"
  assert_contains "$out" "could not fetch origin" "the refusal names the failed fetch"
  assert_not_contains "$out" "stays leased" "a clean slot must not be kept leased"
  [ -z "$(t3_dispatch_types)" ] || fail "no thread may be launched on a slot that could not be brought current, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -gt 0 ] \
    || fail "a clean slot whose refresh failed must be returned"$'\n'"$out"
  assert_absent "$CASE_DIR/state/$id.meta" "a refused spawn records nothing"
  pass "fm-spawn.sh --backend t3code: a clean leased slot whose refresh fails gets no thread and is returned"
}

# A secondmate home outlives an aborted spawn, so once the thread's archive is
# proven the credential link the spawn wrote there leaves with it, and the
# home's own settings stay.
test_aborted_t3_secondmate_spawn_removes_credential_link() {
  local harness model id home out rc settings
  for harness in claude codex; do
    case "$harness" in claude) model=claude-sonnet-5 ;; codex) model=gpt-5.6-sol ;; esac
    id=$(t3_uid "t3smabortz$harness")
    t3_case "spawn-secondmate-abort-$harness"
    t3_world_set 'w.failTools = { t3_thread_send: { code: "turn_refused", message: "launch turn refused" } }'
    home="$CASE_DIR/sm-home"
    make_t3_secondmate_home "$home" "$id"
    settings="$home/.claude/settings.local.json"
    mkdir -p "$home/.claude"
    printf '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"CAPTAIN_VAR":"keep"}}\n' > "$settings"
    out=$(spawn_t3_secondmate "$id" "$home" "$harness" "$model"); rc=$?
    expect_code 1 "$rc" "a refused $harness secondmate launch turn must abort spawn"$'\n'"$out"
    [ "$(t3_log_line_of 'r.tool === "t3_thread_organize"')" -gt "$(t3_log_line_of 'r.tool === "t3_thread_send"')" ] \
      || fail "the aborted $harness secondmate's thread must be archived"$'\n'"$out"
    [ "$(t3_json_field "$settings" 'JSON.stringify(d)')" = '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"CAPTAIN_VAR":"keep"}}' ] \
      || fail "an aborted $harness secondmate spawn must leave the home's own settings untouched, got '$(cat "$settings")'"
    [ ! -L "$home/config/t3code-token" ] || fail "an aborted $harness secondmate spawn must not leave the credential link"
    [ -e "$CONFIG/t3code-token" ] || fail "removing the home's credential link must leave the primary's credential"
    assert_absent "$CASE_DIR/home/state/$id.meta" "the rolled-back secondmate leaves no record"
  done
  pass "fm-spawn.sh --backend t3code --secondmate: an aborted spawn archives its thread, then removes the credential link it wrote into the home"
}

test_uncertain_launch_message_keeps_task_record() {
  local id out rc thread
  id=$(t3_uid t3uncertainturn)
  t3_case spawn-uncertain-turn
  t3_world_set 'w.dropReplyTools = { t3_thread_send: 1 }'
  t3_worker_setup "$id"
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 1 "$rc" "a launch brief whose reply was lost must still fail the spawn"$'\n'"$out"
  assert_not_contains "$out" "T3 refused the launch turn" "a possibly delivered brief must never be reported as refused"
  assert_contains "$out" "may already have been delivered" "a lost launch reply must say the brief may have landed"
  assert_contains "$out" "resend only the identical brief text, which reuses its request id" "the error must name the only safe resend"
  assert_present "$CASE_DIR/state/$id.meta" "a possibly delivered launch must keep its task record"
  thread=$(bash -c '. "$1"; fm_meta_get "$2" t3_thread_id' _ "$ROOT/bin/fm-backend.sh" "$CASE_DIR/state/$id.meta")
  assert_contains "$out" "T3 thread $thread" "the error must name the thread to inspect"
  [ "$(t3_fake_calls t3_thread_send | grep -c .)" = 1 ] || fail "the launch brief must never be retried automatically"
  [ "$(t3_dispatch_types)" = "t3_thread_launch t3_thread_send" ] || fail "the thread must be neither archived nor relaunched, got '$(t3_dispatch_types)'"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -eq 0 ] || fail "a possibly running worker must keep its lease"
  [ -d "$CASE_DIR/state/$id.git-hooks" ] || fail "an uncertain accepted launch must keep the Git hook directory its thread uses"$'\n'"$out"
  pass "fm-spawn.sh --backend t3code: a launch brief whose reply is lost is reported unconfirmed and keeps its task record"
}

test_scout_teardown_archives_before_slot_return() {
  local proj wt data state id out rc neutral fb thread=mcp:2c8f0d4e-7b1a-4f3c-9e2d-abcdef012345
  id=$(t3_uid t3teardownz1)
  t3_case teardown completed
  # A finished scout: a plain cleanup refuses while the worker's turn runs.
  t3_world "$(t3_thread_json "$thread" completed false)"
  proj="$CASE_DIR/project"; wt="$CASE_DIR/wt"; data="$CASE_DIR/data"; state="$CASE_DIR/state"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$CASE_DIR/home/state"
  printf 'report\n' > "$data/$id/report.md"
  printf 'thread=%s\ninstance=claudeAgent\n' "$thread" > "$state/$id.usage-limit"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$wt" "project=$proj" \
    "harness=codex" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-1" \
    "decisions_reviewed=1" "decision_keys="
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  out=$( PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$wt" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  expect_code 0 "$rc" "t3code scout teardown should succeed once the report exists"$'\n'"$out"
  assert_absent "$state/$id.usage-limit" "teardown should remove the task's usage-limit record"
  [ "$(t3_dispatch_types)" = "t3_thread_organize" ] || fail "teardown of a finished scout must archive exactly once with no interrupt, got '$(t3_dispatch_types)'"
  local archive_line return_line
  archive_line=$(t3_log_line_of 'r.tool === "t3_thread_organize"')
  return_line=$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')
  [ "$return_line" -gt 0 ] || fail "teardown must return the slot through treehouse"
  [ "$archive_line" -lt "$return_line" ] || fail "the thread must be archived before the slot is returned (archive line $archive_line, return line $return_line)"
  assert_absent "$state/$id.meta" "teardown should remove task metadata"
  pass "fm-teardown.sh backend=t3code: archives a finished scout's thread with a proven close, then returns the slot"
}

test_secondmate_teardown_archives_thread_before_home_removal_without_project_delete() {
  local home data state config id out rc thread=mcp:4e0f2a6b-9d3c-4b5e-af4f-0123456789cd archive_line harness=claude nolsof watcher watcher_alive=0
  command -v lsof >/dev/null 2>&1 || { printf 'note: %s skipped: lsof is required to prove a process left the home\n' "${FUNCNAME[0]}"; return 0; }
  id=$(t3_uid "t3smtdz1-$harness")
  t3_case "teardown-secondmate-$harness" running
  t3_world "$(t3_thread_json "$thread" running false)"
  home="$CASE_DIR/sm-home"; data="$CASE_DIR/data"; state="$CASE_DIR/state"; config="$CONFIG"
  mkdir -p "$data" "$state" "$home/state" "$home/data" "$home/config" "$home/projects" "$home/bin" "$home/.claude"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  printf '{"env":{"FM_HOME":"%s"}}\n' "$home" > "$home/.claude/settings.local.json"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$home" "project=$home" \
    "harness=$harness" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-sm" "home=$home"
  FM_T3_HOME="$home" t3_world_set 'w.probePath = process.env.FM_T3_HOME'
  # T3 detaches the provider asynchronously after the archive reads back, so a
  # process rooted in the home can outlive the proven archive.
  (cd "$home/state" && exec sleep 300) &
  PROVIDER_PID=$!
  out=$( PATH="$(fm_test_base_path_sans "$PATH" lsof)" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" \
    FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  [ "$rc" -ne 0 ] || fail "teardown must refuse a T3 secondmate when lsof is unavailable"$'\n'"$out"
  assert_contains "$out" "lsof is unavailable" "the refusal names the missing lsof"
  [ -z "$(t3_dispatch_types)" ] || fail "a missing lsof must refuse before the thread is interrupted or archived, got '$(t3_dispatch_types)'"
  assert_present "$state/$id.meta" "a missing lsof keeps the endpoint record"
  nolsof="$CASE_DIR/nolsof"
  mkdir -p "$nolsof"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$nolsof/lsof"
  chmod +x "$nolsof/lsof"
  out=$( PATH="$nolsof:$PATH" FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" \
    FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  [ "$rc" -ne 0 ] || fail "teardown must refuse when it cannot prove the home's processes ended"$'\n'"$out"
  assert_contains "$out" "cannot determine leaked processes" "the refusal names the unproven process scan"
  assert_present "$home/AGENTS.md" "an unproven shutdown keeps the secondmate home"
  assert_present "$state/$id.meta" "an unproven shutdown keeps the endpoint record"
  kill -0 "$PROVIDER_PID" 2>/dev/null || fail "the refused teardown must not have touched the provider"
  # The home's watcher survives its harness in its own session, parented to init.
  printf 'sleep 300\n' > "$home/bin/fm-watch.sh"
  perl -e 'use POSIX; my ($dir, $file, $script) = @ARGV; my $pid = fork() // die; exit 0 if $pid; POSIX::setsid(); chdir $dir or die;
    open STDIN, "<", "/dev/null"; open STDOUT, ">", "/dev/null"; open STDERR, ">", "/dev/null";
    open my $fh, ">", "$file.tmp" or die; print {$fh} "$$\n"; close $fh; rename "$file.tmp", $file or die; exec "bash", $script' \
    "$home" "$CASE_DIR/watcher.pid" "$home/bin/fm-watch.sh"
  for _ in $(seq 1 100); do [ -s "$CASE_DIR/watcher.pid" ] && break; sleep 0.02; done
  watcher=$(cat "$CASE_DIR/watcher.pid")
  sleep 0.2
  kill -0 "$watcher" 2>/dev/null || fail "fixture: the home's watcher did not start"
  out=$( FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" \
    FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$config" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  kill -0 "$watcher" 2>/dev/null && watcher_alive=1
  kill -KILL "$watcher" 2>/dev/null || true
  expect_code 0 "$rc" "t3code secondmate teardown should succeed"$'\n'"$out"
  ! kill -0 "$PROVIDER_PID" 2>/dev/null || fail "a provider process rooted in the home must be ended before the home is removed"
  wait "$PROVIDER_PID" 2>/dev/null || true
  [ "$watcher_alive" = 0 ] || fail "the home's surviving watcher must be ended before the home is removed"
  assert_not_contains "$out" "must not be reported as passed" "a secondmate's own runtime must not be reported as interrupted work"
  printf '%s\n' "$out" | grep -Eq "stopping the worker's own processes:.* $watcher \\(" \
    || fail "the home's watcher must be named as the secondmate's own process"$'\n'"$out"
  printf '%s\n' "$out" | grep -Eq "stopping the worker's own processes:.* $PROVIDER_PID \\(" \
    || fail "the home's provider must be named as the secondmate's own process"$'\n'"$out"
  PROVIDER_PID=
  [ "$(t3_dispatch_types)" = "t3_thread_interrupt t3_thread_organize" ] \
    || fail "secondmate teardown must interrupt then archive exactly once and never delete the project, got '$(t3_dispatch_types)'"
  archive_line=$(t3_log_line_of 'r.tool === "t3_thread_organize"')
  [ "$(t3_request "$archive_line" 'r.probe')" = true ] || fail "the thread must be archived while the home still exists"
  assert_absent "$home" "teardown should remove the secondmate home"
  assert_absent "$state/$id.meta" "teardown should remove task metadata"
  pass "fm-teardown.sh backend=t3code secondmate: interrupts and archives, then ends the home's lingering provider process before the home is removed; an unprovable scan keeps the home"
}

test_teardown_refuses_when_t3_is_unreachable() {
  local proj wt data state id out rc neutral fb down thread=mcp:3d9e1f5a-8c2b-4a4d-8f3e-fedcba543210
  id=$(t3_uid t3teardownz2)
  t3_case teardown-unreachable running
  proj="$CASE_DIR/project"; wt="$CASE_DIR/wt"; data="$CASE_DIR/data"; state="$CASE_DIR/state"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  mkdir -p "$data/$id" "$state" "$CASE_DIR/home/state"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$wt" "project=$proj" \
    "harness=claude" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-1" \
    "decisions_reviewed=1" "decision_keys="
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  down=$(t3_down_config)
  out=$( PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$wt" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$down" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  [ "$rc" -ne 0 ] || fail "teardown must refuse when the T3 server cannot be reached"
  assert_contains "$out" "is unreachable" "the early runtime gate must explain the refusal"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "a refused teardown must not return the slot"
  assert_present "$state/$id.meta" "a refused teardown must preserve metadata"
  t3_world_set 'w.tools = ["t3_thread_send","t3_thread_read","t3_thread_wait","t3_thread_interrupt","t3_thread_organize","t3_project_list","t3_project_create","t3_environment_read"]'
  out=$( PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$wt" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 ); rc=$?
  expect_code 1 "$rc" "a server the capability gate refuses must stop teardown before cleanup"
  assert_contains "$out" "lacks t3_thread_launch" "the gate refusal must name the missing tool"
  [ -z "$(t3_dispatch_types)" ] || fail "a gate-refused teardown must not mutate"
  [ "$(t3_log_line_of 'r.tool === "treehouse"')" -eq 0 ] || fail "a gate-refused teardown must not return the slot"
  assert_present "$state/$id.meta" "a gate-refused teardown must preserve metadata"
  pass "fm-teardown.sh backend=t3code: an unreachable or gate-refused server keeps the slot a live thread still points at"
}

# t3_item_count <thread-id> <text>: how many items of the fake thread carry <text>.
t3_item_count() {
  node -e 'const w = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.stdout.write(String((w.threads[process.argv[2]].items || []).filter((i) => i.text === process.argv[3]).length))' "$T3_FAKE_WORLD" "$1" "$2"
}

# A request id that may already be in flight stays unproven when the next
# attempt fails locally before its request goes out, so the logical delivery
# is retried under the same id instead of being rebuilt under a new one.
test_held_send_local_failure_stays_unconfirmed() {
  local thread=mcp:7e8f9a0b-2c3d-4e5f-9a0b-456789abcdef rc out
  t3_case send-held-local-failure
  t3_world "$(t3_thread_json "$thread" completed false)"
  t3_run 'FM_T3CODE_CLIENT_REQUEST_ID=req-held TMPDIR="$2/no-such-dir" fm_backend_t3code_turn_start "$1" "frozen digest"' \
    "$thread" "$CASE_DIR" 2>/dev/null; rc=$?
  expect_code 7 "$rc" "a caller-held request id must stay unconfirmed when the attempt fails before its request goes out"
  t3_run 'TMPDIR="$2/no-such-dir" fm_backend_t3code_turn_start "$1" "fresh text"' "$thread" "$CASE_DIR" 2>/dev/null; rc=$?
  expect_code 1 "$rc" "a fresh delivery that fails before its request goes out is proven non-delivery"
  [ -z "$(t3_dispatch_types)" ] || fail "no send may go out when the attempt fails locally, got '$(t3_dispatch_types)'"
  t3_world_set 'w.dropReplyTools = { t3_thread_send: 1 }'
  out=$(t3_run 'fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" 2>/dev/null)
  [ "$out" = unconfirmed ] || fail "a reply lost after commit must read unconfirmed, got '$out'"
  out=$(t3_run 'TMPDIR="$2/no-such-dir" fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" "$CASE_DIR" 2>/dev/null)
  [ "$out" = unconfirmed ] || fail "a retry of a recorded request id that fails locally must stay unconfirmed, got '$out'"
  out=$(t3_run 'fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" 2>/dev/null)
  [ "$out" = empty ] || fail "the next retry under the recorded id must be accepted, got '$out'"
  [ "$(t3_item_count "$thread" "deliver once")" = 1 ] || fail "the retried logical delivery must land once"
  pass "t3code send: a held request id stays unconfirmed when the next attempt fails locally, and the retry lands once"
}

# T3 commits a send before replying. A reply lost after the request went out
# must read unconfirmed, through the adapter and through fm-send, and a resend
# must reuse the request id so the message lands once.
test_lost_send_reply_is_unconfirmed_and_resend_is_idempotent() {
  local id out rc sends accepted down thread=mcp:5c6d7e8f-0a1b-4c2d-9e3f-23456789abcd
  t3_case send-lost-reply
  t3_world "$(t3_thread_json "$thread" completed false)"
  t3_world_set 'w.dropReplyTools = { t3_thread_send: 1 }'
  out=$(t3_run 'fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" 2>/dev/null)
  [ "$out" = unconfirmed ] || fail "a reply lost after commit must read unconfirmed, not a proven failure, got '$out'"
  # A retry that fails before its request goes out proves nothing about the
  # committed attempt: it stays unconfirmed and keeps the request id.
  down=$(t3_down_config)
  out=$(FM_CONFIG_OVERRIDE="$down" FM_STATE_OVERRIDE="$CASE_DIR/state" bash -c '. "$0/bin/fm-backend.sh"; fm_backend_source t3code; fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$ROOT" "$thread" 2>/dev/null)
  [ "$out" = unconfirmed ] || fail "a retry against an unreachable server must stay unconfirmed, got '$out'"
  t3_world_set 'w.failTools = { t3_environment_read: { code: "unavailable", message: "starting up" } }'
  out=$(t3_run 'fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" 2>/dev/null)
  [ "$out" = unconfirmed ] || fail "a retry whose gate read fails must stay unconfirmed, got '$out'"
  t3_world_set 'w.failTools = {}'
  out=$(t3_run 'fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" 2>/dev/null)
  [ "$out" = empty ] || fail "the resend must succeed, got '$out'"
  [ "$(t3_item_count "$thread" "deliver once")" = 1 ] || fail "the committed send and its resend must be one delivery"
  [ "$(t3_fake_calls t3_thread_send | node -e 'const ids=new Set(require("fs").readFileSync(0,"utf8").trim().split("\n").map((l)=>JSON.parse(l).clientRequestId)); process.stdout.write(String(ids.size))')" = 1 ] \
    || fail "the resend must reuse the logical delivery's request id"
  sends="$CASE_DIR/state/t3code-sends"
  accepted=$(find "$sends" -name '*.accepted')
  [ "$(printf '%s\n' "$accepted" | grep -c .)" = 1 ] || fail "the accepted delivery's outcome must be retained, got '$accepted'"
  node -e '
const o = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const id = require("path").basename(process.argv[1], ".accepted");
if (o.clientRequestId !== id || !/^msg:/.test(o.messageId || "") || !o.runId || o.delivery !== "started") process.exit(1);
' "$accepted" || fail "the retained outcome must carry the request id, messageId, runId, and delivery, got '$(cat "$accepted")'"
  out=$(t3_run 'fm_backend_t3code_send_text_submit "$1" "deliver once" 3 0.01 0.01' "$thread" 2>/dev/null)
  [ "$(t3_item_count "$thread" "deliver once")" = 2 ] || fail "after a proven delivery the same text later is a new delivery"
  [ "$(find "$sends" -name '*.accepted' | grep -c .)" = 2 ] || fail "each accepted delivery keeps its own outcome"
  [ -z "$(find "$sends" -type f ! -name '*.accepted')" ] || fail "a proven delivery leaves no in-flight record behind"
  fm_touch_epoch "$(( $(date +%s) - 172800 ))" "$accepted"
  t3_run 'fm_backend_t3code_send_text_submit "$1" "another" 3 0.01 0.01' "$thread" >/dev/null 2>&1
  [ ! -e "$accepted" ] || fail "an accepted outcome older than a day is pruned"

  id=$(t3_uid t3sendlost1)
  make_t3_control_task send-lost-fm-send "$id" "$thread" completed
  t3_world_set 'w.dropReplyTools = { t3_thread_send: 1 }'
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-send.sh" "$id" "/compact now" 2>&1); rc=$?
  expect_code 3 "$rc" "fm-send must report a lost T3 reply as delivered-unconfirmed (exit 3), never as not sent"$'\n'"$out"
  assert_contains "$out" "verdict=unconfirmed" "fm-send names the unconfirmed verdict"
  assert_not_contains "$out" "text not sent" "a possibly delivered message must never be reported as not sent"
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-send.sh" "$id" "/compact now" 2>&1); rc=$?
  expect_code 0 "$rc" "the identical resend through fm-send succeeds"$'\n'"$out"
  [ "$(t3_item_count "$thread" "/compact now")" = 1 ] || fail "fm-send's resend after a lost reply must land as one delivery"
  pass "t3code send: a reply lost after commit is unconfirmed through the adapter and fm-send, and the resend lands once"
}

# A marked secondmate request on the typed plane (a slash command) carries a
# fresh correlation on every plain rerun, so a lost reply must never be
# answered with advice to resend the same text.
test_lost_send_reply_to_secondmate_names_armed_correlation() {
  local id out rc thread=mcp:1c2d3e4f-6a7b-4c8d-9e0f-89abcdef0123
  id=$(t3_uid t3smlost1)
  make_t3_control_task send-lost-secondmate "$id" "$thread" completed
  fm_write_meta "$CTRL_STATE/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "home=$CASE_DIR/sm-home" "project=$CTRL_PROJ" \
    "harness=claude" "kind=secondmate" "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-1"
  t3_world_set 'w.dropReplyTools = { t3_thread_send: 1 }'
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-send.sh" "$id" "/status" 2>&1); rc=$?
  expect_code 3 "$rc" "a lost reply to a typed secondmate request is delivered-unconfirmed (exit 3)"$'\n'"$out"
  assert_contains "$out" "verdict=unconfirmed" "fm-send names the unconfirmed verdict"
  assert_not_contains "$out" "resend only the identical text" "a marked request must not be told to resend: a rerun mints a new correlation"
  assert_contains "$out" "do not resend" "a marked request is told not to resend"
  assert_contains "$out" "stays armed" "the armed correlation is named"
  pass "t3code send: a lost reply to a secondmate names its armed correlation instead of advising a resend"
}

# t3_watch_cycles <state-dir> <n>: source the real watcher (its guard returns
# before the lock and loop) and run <n> of its event-wait cycles at a one-second
# interval, recording each wake reason in $CASE_DIR/wakes.
t3_watch_cycles() {
  FM_STATE_OVERRIDE="$1" FM_CONFIG_OVERRIDE="$CONFIG" FM_ROOT_OVERRIDE="$ROOT" WAKES="$CASE_DIR/wakes" \
    bash -c '. "$0/bin/fm-watch.sh"; POLL=1; wake() { printf "%s\n" "$1" >> "$WAKES"; }; for _ in $(seq "$1"); do event_wait_or_sleep; done' "$ROOT" "$2"
}

# A pending question surfaces through the watcher's push splice at once, once
# per request, with the way to answer it; a run's end wakes the wait early.
test_push_wait_escalates_pending_question_once() {
  local thread=mcp:6d7e8f9a-1b2c-4d3e-8f4a-3456789abcde state
  t3_case push-pending running
  t3_world "$(t3_thread_json "$thread" running false)"
  FM_T3_T="$thread" t3_world_set 'w.threads[process.env.FM_T3_T].runtimeRequests = [{ id: "req-q1", kind: "user_input", status: "pending", questions: [{ id: "q1", header: "h", question: "Which?", options: [] }] }, { id: "req-perm", kind: "approval", status: "pending" }]'
  state="$CASE_DIR/state"
  mkdir -p "$state"
  fm_write_meta "$state/t3push1.meta" "window=fm-t3push1" "backend=t3code" "t3_thread_id=$thread" "kind=ship" "harness=claude"
  t3_watch_cycles "$state" 2 || fail "the watcher's event wait failed"
  [ "$(wc -l < "$CASE_DIR/wakes")" -eq 1 ] || fail "one pending request set must wake exactly once, got: $(cat "$CASE_DIR/wakes")"
  assert_grep "$thread (t3code: agent blocked - waiting on human" "$CASE_DIR/wakes" "the wake names the T3 worker and the blocked cause"
  assert_grep "T3 question req-q1 pending - read and answer with bin/fm-t3-answer.sh" "$CASE_DIR/wakes" "the wake names the question and how to answer it"
  assert_grep "1 T3 permission approval(s) pending that this T3 cannot answer over /mcp - interrupt and steer the worker" "$CASE_DIR/wakes" \
    "on a T3 without approval responses the wake names the approval apart, with the interrupt-and-steer fallback"
  assert_grep "$thread" "$state/.wake-queue" "the escalation is durably queued"
  assert_present "$state/.t3code-escalated-mcp_6d7e8f9a-1b2c-4d3e-8f4a-3456789abcde" "the escalated request set must be recorded"
  [ "$(t3_fake_calls t3_thread_wait | tail -1 | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0,"utf8")).runId||"")')" = run-1 ] \
    || fail "the event wait must wait on the exact active run"
  # Answering clears the escalation; the next distinct request escalates again.
  FM_T3_T="$thread" t3_world_set 'w.threads[process.env.FM_T3_T].runtimeRequests = []'
  t3_watch_cycles "$state" 1 || fail "the watcher's event wait failed after the answer"
  [ ! -e "$state/.t3code-escalated-mcp_6d7e8f9a-1b2c-4d3e-8f4a-3456789abcde" ] || fail "an answered request must clear its escalation marker"
  [ "$(wc -l < "$CASE_DIR/wakes")" -eq 1 ] || fail "with nothing pending there is no new wake"
  pass "t3code push wait: a pending question wakes the supervisor once with how to answer it, approvals are named apart, and answering clears it"
}

# On a T3 with approval responses a pending permission approval wakes the
# supervisor at once with what it asks for and how to decide it.
test_push_wait_escalates_pending_approval_with_detail() {
  local thread=mcp:5c6d7e8f-0a1b-4c2d-8e3f-23456789abcd state
  t3_case push-approval running
  t3_world "$(t3_thread_json "$thread" running false)"
  FM_T3_T="$thread" t3_world_set 'w.approvalResponses = true; w.threads[process.env.FM_T3_T].runtimeRequests = [{ id: "req-perm", kind: "approval", status: "pending", requestKind: "command", command: "python3 - <<EOF\nprint(1)\nEOF", reason: "heredoc into an interpreter", override: "provider_check" }]'
  state="$CASE_DIR/state"
  mkdir -p "$state"
  fm_write_meta "$state/t3appr1.meta" "window=fm-t3appr1" "backend=t3code" "t3_thread_id=$thread" "kind=ship" "harness=claude"
  t3_watch_cycles "$state" 2 || fail "the watcher's event wait failed"
  [ "$(wc -l < "$CASE_DIR/wakes")" -eq 1 ] || fail "one pending approval must wake exactly once, got: $(cat "$CASE_DIR/wakes")"
  assert_grep "approval req-perm command: python3 - <<EOF print(1) EOF - reason: heredoc into an interpreter - override: provider_check" "$CASE_DIR/wakes" \
    "the wake carries the approval's command, reason, and override on one line"
  assert_grep "T3 permission approval req-perm pending - decide it with bin/fm-t3-approve.sh" "$CASE_DIR/wakes" "the wake names how to decide the approval"
  assert_grep "escalated immediately" "$CASE_DIR/wakes" "the approval is escalated at once, not by the wedge timer"
  assert_grep "$thread" "$state/.wake-queue" "the escalation is durably queued"
  pass "t3code push wait: a pending approval on a T3 with approval responses wakes the supervisor once with its detail"
}

# A home that also records a Herdr worker gives Herdr the cycle's push wait;
# a T3 worker's pending approval must still wake the supervisor on the first
# cycle with its detail, once, while Herdr's own wait keeps running.
test_push_wait_escalates_t3_approval_beside_herdr_worker() {
  local thread=mcp:7d8e9fa0-2b3c-4d4e-9f5a-456789abcdef state bin
  t3_case push-approval-mixed running
  t3_world "$(t3_thread_json "$thread" running false)"
  FM_T3_T="$thread" t3_world_set 'w.approvalResponses = true; w.threads[process.env.FM_T3_T].runtimeRequests = [{ id: "req-rm", kind: "approval", status: "pending", requestKind: "command", command: "rm -rf \"$OUT\"/frames", reason: "Dangerous rm operation on possibly-empty variable path", override: "provider_check" }]'
  state="$CASE_DIR/state"
  bin="$CASE_DIR/bin"
  mkdir -p "$state" "$bin"
  # A herdr that records each call and names no session, so Herdr's wait runs
  # and returns without a socket; the recorded call proves it still ran.
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$CASE_DIR/herdr-calls" > "$bin/herdr"
  chmod +x "$bin/herdr"
  fm_write_meta "$state/herdr1.meta" "window=default:w1:p2" "backend=herdr" "herdr_session=default" "herdr_pane_id=w1:p2" "kind=ship" "harness=claude"
  fm_write_meta "$state/t3mixed1.meta" "window=fm-t3mixed1" "backend=t3code" "t3_thread_id=$thread" "kind=ship" "harness=claude"
  PATH="$bin:$PATH" FM_BACKEND_HERDR_EVENTS_FORCE=1 t3_watch_cycles "$state" 1 || fail "the watcher's event wait failed"
  [ -s "$CASE_DIR/wakes" ] || fail "a T3 approval beside a Herdr worker must wake the supervisor on the first cycle"
  [ "$(wc -l < "$CASE_DIR/wakes")" -eq 1 ] || fail "one pending approval must wake exactly once, got: $(cat "$CASE_DIR/wakes")"
  assert_grep "$thread (t3code: agent blocked" "$CASE_DIR/wakes" "the wake names the T3 worker and the blocked cause"
  assert_grep 'approval req-rm command: rm -rf "$OUT"/frames - reason: Dangerous rm operation on possibly-empty variable path - override: provider_check' "$CASE_DIR/wakes" \
    "the wake carries the approval's command, reason, and override"
  assert_grep "T3 permission approval req-rm pending - decide it with bin/fm-t3-approve.sh" "$CASE_DIR/wakes" "the wake names how to decide the approval"
  assert_grep "$thread" "$state/.wake-queue" "the escalation is durably queued"
  PATH="$bin:$PATH" FM_BACKEND_HERDR_EVENTS_FORCE=1 t3_watch_cycles "$state" 2 || fail "the watcher's event wait failed on later cycles"
  [ "$(wc -l < "$CASE_DIR/wakes")" -eq 1 ] || fail "the same pending approval must not wake again, got: $(cat "$CASE_DIR/wakes")"
  assert_grep "session list" "$CASE_DIR/herdr-calls" "Herdr keeps the cycle's push wait beside the T3 read"
  [ "$(t3_fake_calls t3_thread_wait | wc -l)" -eq 0 ] || fail "the T3 read beside Herdr's wait must not wait on the T3 run"
  pass "t3code push wait: a T3 approval beside a Herdr worker wakes the supervisor on the first cycle with its detail, and Herdr keeps its wait"
}

# fm-t3-approve.sh answers an approval as the supervisor and records the
# decision; a T3 without approval responses refuses with the fallback.
test_approve_script_answers_and_records_approvals() {
  local id thread=mcp:4b5c6d7e-9f0a-4b1c-8d2e-123456789abc out rc record
  id=$(t3_uid t3approve1)
  make_t3_control_task approve "$id" "$thread" running
  FM_T3_T="$thread" t3_world_set 'w.threads[process.env.FM_T3_T].runtimeRequests = [
    { id: "req-a", kind: "approval", status: "pending", requestKind: "command", command: "python3 - <<EOF", reason: "heredoc", override: "provider_check" },
    { id: "req-b", kind: "approval", status: "pending", requestKind: "command", command: "rm -rf ~/elsewhere", reason: "ask rule", override: "ask_rule" }]'
  run_approve() { FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_DATA_OVERRIDE="$CTRL_DATA" FM_CONFIG_OVERRIDE="$CONFIG" "$ROOT/bin/fm-t3-approve.sh" "$@" 2>&1; }
  record="$CTRL_DATA/$id/t3-approvals.jsonl"
  out=$(run_approve "$id" req-a allow); rc=$?
  expect_code 4 "$rc" "a T3 without approval responses refuses: $out"
  assert_contains "$out" approval_responses_unsupported "the refusal names the missing feature"
  assert_contains "$out" "bin/fm-control.sh $id interrupt" "the refusal points at the interrupt-and-steer fallback"
  assert_absent "$record" "a refused answer records no decision"

  t3_world_set 'w.approvalResponses = true'
  out=$(FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_CONFIG_OVERRIDE="$CONFIG" "$ROOT/bin/fm-t3-answer.sh" "$id" 2>&1); rc=$?
  expect_code 0 "$rc" "listing pending requests: $out"
  assert_contains "$out" '"approvalRequests":[{"requestId":"req-a","kind":"command","detail":"python3 - <<EOF"' "fm-t3-answer.sh lists the approval with its command"
  out=$(run_approve "$id" req-a allow --feedback "why"); rc=$?
  expect_code 2 "$rc" "feedback with an allow is refused: $out"
  out=$(run_approve "$id" req-a allow); rc=$?
  expect_code 0 "$rc" "allowing: $out"
  assert_contains "$out" "answered $id approval req-a on T3 thread $thread: allow" "the answer is reported"
  out=$(run_approve "$id" req-b deny --feedback "Outside your task; stay in your own copy."); rc=$?
  expect_code 0 "$rc" "denying: $out"
  assert_contains "$(t3_fake_calls t3_pending_request | grep '"action":"respond"' | tail -1)" '"feedback":"Outside your task; stay in your own copy."' "the deny carries its feedback to T3"
  [ "$(wc -l < "$record")" -eq 2 ] || fail "each decision is one line in the task's durable record, got: $(cat "$record")"
  node -e '
const [a, b] = require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
const ok = a.requestId === "req-a" && a.decision === "allow" && a.feedback === null && a.approval.detail === "python3 - <<EOF" && a.approval.override === "provider_check"
  && b.requestId === "req-b" && b.decision === "deny" && b.feedback === "Outside your task; stay in your own copy." && b.taskId === process.argv[2] && /^\d{4}-/.test(b.at);
process.exit(ok ? 0 : 1);' "$record" "$id" || fail "the record names each request, decision, feedback, and the approval as read: $(cat "$record")"
  out=$(run_approve "$id" req-a allow); rc=$?
  [ "$rc" -ne 0 ] || fail "an already-answered approval cannot be answered again: $out"
  [ "$(wc -l < "$record")" -eq 2 ] || fail "a failed answer records nothing"
  fm_write_meta "$CTRL_STATE/tmuxtask.meta" "window=s:w" "kind=ship"
  out=$(run_approve tmuxtask req-a allow); rc=$?
  expect_code 1 "$rc" "a non-T3 task has no approvals to answer"
  pass "fm-t3-approve.sh: allows and denies with feedback by request id, records each decision, and refuses on a T3 without approval responses"
}

test_answer_script_reads_and_answers_questions() {
  local id thread=mcp:7e8f9a0b-2c3d-4e4f-9a5b-456789abcdef out rc
  id=$(t3_uid t3answer1)
  make_t3_control_task answer "$id" "$thread" running
  FM_T3_T="$thread" t3_world_set 'w.threads[process.env.FM_T3_T].runtimeRequests = [{ id: "req-q1", kind: "user_input", status: "pending", questions: [{ id: "q1", header: "h", question: "Ship it?", options: [{ label: "yes", description: "y" }] }] }]'
  run_answer() { FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$CTRL_STATE" FM_CONFIG_OVERRIDE="$CONFIG" "$ROOT/bin/fm-t3-answer.sh" "$@" 2>&1; }
  out=$(run_answer "$id"); rc=$?
  expect_code 0 "$rc" "listing pending questions: $out"
  assert_contains "$out" '"requestId":"req-q1"' "the question id is listed"
  assert_contains "$out" "Ship it?" "the question's content is listed"
  out=$(run_answer "$id" req-q1 '{"q1":"yes"}'); rc=$?
  expect_code 0 "$rc" "answering: $out"
  [ "$(t3_fake_calls t3_pending_request | tail -1)" = "{\"action\":\"respond\",\"threadId\":\"$thread\",\"requestId\":\"req-q1\",\"answers\":{\"q1\":\"yes\"}}" ] \
    || fail "the answer must reach t3_pending_request action respond, got '$(t3_fake_calls t3_pending_request)'"
  fm_write_meta "$CTRL_STATE/tmuxtask.meta" "window=s:w" "kind=ship"
  out=$(run_answer tmuxtask); rc=$?
  expect_code 1 "$rc" "a non-T3 task has no pending requests to answer"
  pass "fm-t3-answer.sh: lists a T3 worker's pending questions and answers one by request id"
}

# A secondmate whose last T3 run failed still has a readable thread; recovery
# continues it there instead of archiving it and launching a second thread.
test_failed_t3_secondmate_is_resumed_in_place() {
  local thread=mcp:8f9a0b1c-3d4e-4f5a-8b6c-56789abcdef0 state out
  t3_case secondmate-failed failed
  t3_world "$(t3_thread_json "$thread" failed false)"
  state="$CASE_DIR/state"
  mkdir -p "$state"
  fm_write_meta "$state/smfail.meta" "window=fm-smfail" "kind=secondmate" "harness=claude" "backend=t3code" "t3_thread_id=$thread" "home=$CASE_DIR/sm-home"
  out=$(STATE="$state" FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$CONFIG" FM_HOME="$CASE_DIR/home" bash -c '
. "$0/bin/fm-secondmate-liveness-lib.sh"
fm_secondmate_liveness_probe "$1" smfail poll
printf "probe=%s resume=%s kill=%s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_RESUME" "$FM_SM_LIVE_KILL"
fm_secondmate_liveness_relaunch "$1" smfail && echo relaunched=yes || echo relaunched=no
' "$ROOT" "$state/smfail.meta" 2>&1)
  assert_contains "$out" "probe=relaunchable resume=1 kill=0" "a failed T3 run is resumed in place, never killed: $out"
  assert_contains "$out" "relaunched=yes" "the resume succeeds: $out"
  [ "$(t3_dispatch_types)" = t3_thread_send ] || fail "recovery must only send a resume turn to the existing thread (no archive, no launch), got '$(t3_dispatch_types)'"
  [ "$(t3_request "$(t3_log_line_of 'r.tool === "t3_thread_send"')" 'r.arguments.threadId')" = "$thread" ] || fail "the resume turn goes to the recorded thread"
  assert_contains "$(t3_request "$(t3_log_line_of 'r.tool === "t3_thread_send"')" 'r.arguments.message')" \
    "Re-read your AGENTS.md and your home's config first" "the resumed conversation is told to re-read, as a fresh launch would"
  assert_grep "t3_thread_id=$thread" "$state/smfail.meta" "the endpoint record is unchanged"
  assert_grep relaunched "$state/.secondmate-relaunch-smfail" "the resume is recorded in the relaunch ledger"
  pass "secondmate liveness backend=t3code: a failed run is resumed on its own thread, never archived and replaced"
}

# A secondmate whose thread was archived while its run still drains is not
# proven closed: recovery leaves it in place instead of launching a second
# supervisor beside the draining one.
test_draining_archived_t3_secondmate_is_not_relaunched() {
  local thread=mcp:0b1c2d3e-5f6a-4b7c-8d9e-789abcdef012 state out
  t3_case secondmate-draining running
  t3_world "$(t3_thread_json "$thread" running true)"
  state="$CASE_DIR/state"
  mkdir -p "$state"
  fm_write_meta "$state/smdrain.meta" "window=fm-smdrain" "kind=secondmate" "harness=claude" "backend=t3code" "t3_thread_id=$thread" "home=$CASE_DIR/sm-home"
  out=$(STATE="$state" FM_STATE_OVERRIDE="$state" FM_CONFIG_OVERRIDE="$CONFIG" FM_HOME="$CASE_DIR/home" bash -c '
. "$0/bin/fm-secondmate-liveness-lib.sh"
fm_secondmate_liveness_probe "$1" smdrain poll
printf "probe=%s state=%s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_STATE"
' "$ROOT" "$state/smdrain.meta" 2>&1)
  assert_not_contains "$out" "probe=relaunchable" "an archived thread with an active run must not be relaunchable: $out"
  assert_contains "$out" "state=unreadable" "an archived thread with an active run reads unreadable: $out"
  [ -z "$(t3_dispatch_types)" ] || fail "probing a draining thread must dispatch nothing, got '$(t3_dispatch_types)'"
  pass "secondmate liveness backend=t3code: an archived thread whose run still drains is left in place, not replaced"
}

# A pooled secondmate home (a Treehouse slot of the Firstmate root) is
# returned only after the provider process T3 detaches asynchronously has
# ended, so the next holder never shares the slot with it.
test_pooled_t3_secondmate_home_returned_only_after_provider_exits() {
  local id thread=mcp:9a0b1c2d-4e5f-4a6b-9c7d-6789abcdef01 root home state data fb out rc provider
  id=$(t3_uid t3smpool1)
  command -v lsof >/dev/null 2>&1 || { printf 'note: %s skipped: lsof is required to prove a process left the home\n' "${FUNCNAME[0]}"; return 0; }
  t3_case teardown-secondmate-pooled running
  t3_world "$(t3_thread_json "$thread" running false)"
  root="$CASE_DIR/fm-root"; home="$CASE_DIR/pool-slot"; state="$CASE_DIR/state"; data="$CASE_DIR/data"
  fm_git_worktree "$root" "$home" "fm/$id"
  mkdir -p "$data" "$state" "$home/state" "$home/data" "$home/config" "$home/projects" "$home/bin"
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$home" "project=$home" \
    "harness=claude" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-sm" "home=$home"
  # What the T3 spawn wrote into the home, the credential link, beside the
  # home's own settings.
  mkdir -p "$home/.claude"
  printf '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"CAPTAIN_VAR":"keep"}}\n' > "$home/.claude/settings.local.json"
  ln -s "$CONFIG/t3code-token" "$home/config/t3code-token"
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  (cd "$home/state" && exec sleep 300) &
  provider=$!
  cat > "$fb/treehouse" <<TH
#!/usr/bin/env bash
if kill -0 $provider 2>/dev/null; then printf 'provider-alive\n'; else printf 'provider-gone\n'; fi >> '$CASE_DIR/return.log'
if [ -L '$home/config/t3code-token' ]; then
  printf 't3-credential-link-present\n' >> '$CASE_DIR/return.log'
fi
exit 0
TH
  chmod +x "$fb/treehouse"
  out=$( PATH="$fb:$PATH" FM_ROOT_OVERRIDE="$root" FM_HOME="$CASE_DIR/home" \
    FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  kill "$provider" 2>/dev/null || true
  wait "$provider" 2>/dev/null || true
  expect_code 0 "$rc" "pooled t3code secondmate teardown should succeed"$'\n'"$out"
  [ "$(cat "$CASE_DIR/return.log" 2>/dev/null)" = provider-gone ] \
    || fail "the slot must be returned exactly once, after the provider process ended and without the credential link, got '$(cat "$CASE_DIR/return.log" 2>/dev/null)'"$'\n'"$out"
  [ "$(t3_json_field "$home/.claude/settings.local.json" 'JSON.stringify(d)')" = '{"permissions":{"allow":["Bash(ls:*)"]},"env":{"CAPTAIN_VAR":"keep"}}' ] \
    || fail "the home's own settings must stay untouched, got '$(cat "$home/.claude/settings.local.json")'"
  [ -e "$CONFIG/t3code-token" ] || fail "removing the home's credential link must leave the primary's credential"
  pass "fm-teardown.sh backend=t3code pooled secondmate: the slot returns only after the provider ended, without the credential link the spawn wrote"
}

# A T3 secondmate torn down as the child of another secondmate goes through
# the same shutdown barrier before its own home is removed.
test_nested_t3_secondmate_home_reaped_before_removal() {
  local id child=t3smnestzchild thread=mcp:1f2e3d4c-5b6a-4978-8a9b-0c1d2e3f4a5b child_thread=mcp:6a7b8c9d-0e1f-4a2b-9c3d-4e5f6a7b8c9d
  id=$(t3_uid t3smnestz)
  local home child_home data state out rc h
  command -v lsof >/dev/null 2>&1 || { printf 'note: %s skipped: lsof is required to prove a process left the home\n' "${FUNCNAME[0]}"; return 0; }
  t3_case teardown-secondmate-nested running
  t3_world "$(t3_thread_json "$thread" running false)" "$(t3_thread_json "$child_thread" running false)"
  home="$CASE_DIR/sm-home"; child_home="$CASE_DIR/child-home"; data="$CASE_DIR/data"; state="$CASE_DIR/state"
  for h in "$home" "$child_home"; do
    mkdir -p "$h/state" "$h/data" "$h/config" "$h/projects" "$h/bin"
    printf '# Firstmate\n' > "$h/AGENTS.md"
  done
  printf '%s\n' "$id" > "$home/.fm-secondmate-home"
  printf '%s\n' "$child" > "$child_home/.fm-secondmate-home"
  mkdir -p "$data" "$state"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$home" "project=$home" \
    "harness=claude" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-sm" "home=$home"
  fm_write_meta "$home/state/$child.meta" \
    "window=fm-$child" "endpoint_task_id=$child" "worktree=$child_home" "project=$child_home" \
    "harness=claude" "kind=secondmate" "mode=secondmate" "yolo=off" \
    "backend=t3code" "t3_thread_id=$child_thread" "t3_project_id=proj-sm" "home=$child_home"
  (cd "$child_home/state" && exec sleep 300) &
  PROVIDER_PID=$!
  out=$( FM_ROOT_OVERRIDE="$ROOT" FM_HOME="$CASE_DIR/home" \
    FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-teardown.sh" "$id" --force 2>&1 )
  rc=$?
  expect_code 0 "$rc" "forced teardown of a T3 secondmate with a nested T3 secondmate should succeed"$'\n'"$out"
  ! kill -0 "$PROVIDER_PID" 2>/dev/null || fail "a provider process rooted in the nested secondmate's home must be ended before that home is removed"$'\n'"$out"
  wait "$PROVIDER_PID" 2>/dev/null || true
  PROVIDER_PID=
  [ "$(t3_fake_calls t3_thread_organize | grep -c "$child_thread")" = 1 ] || fail "the nested secondmate's thread must be archived"
  assert_absent "$child_home" "teardown should remove the nested secondmate home"
  assert_absent "$home" "teardown should remove the secondmate home"
  pass "fm-teardown.sh backend=t3code: a nested T3 secondmate's home is reaped before it is removed"
}

# The Claude PR-tool clause is scoped to servers older than the first build
# on which T3's pull-request tools were verified safe in a Claude session.
test_claude_pr_tool_clause_version_boundary() {
  local version
  t3_case pr-tool-boundary
  for version in 0.0.46-nightly.20261010.2935:yes 0.0.46-nightly.20261011.1:yes 0.0.46:yes 0.0.47-nightly.20261001.1:yes \
      0.0.46-nightly.20261010.2934:no 0.0.46-nightly.20261008.2833:no 0.0.45:no 0.0.46-nightly.fake:no; do
    FM_T3_V="${version%%:*}" t3_world_set 'w.serverVersion = process.env.FM_T3_V'
    if t3_run 'fm_backend_t3code_claude_pr_tools_verified'; then
      [ "${version#*:}" = yes ] || fail "T3 ${version%%:*} predates the verified build, so its Claude workers keep the PR-tool clause"
    else
      [ "${version#*:}" = no ] || fail "T3 ${version%%:*} is at or past the verified build, so its Claude workers need no PR-tool clause"
    fi
  done
  t3_world_set 'w.serverVersion = "0.0.46-nightly.20261010.2935"; w.revoked = true'
  t3_run 'fm_backend_t3code_claude_pr_tools_verified' && fail "an unreadable server must keep the safer clause"
  pass "t3code Claude PR-tool clause: dropped only at or past the verified T3 build, kept for older or unreadable servers"
}

# A T3 secondmate whose thread reads missing (archived) re-proves the close
# through the idempotent kill before any replacement thread is launched; when
# that proof fails, the thread and its record stay and nothing is spawned.
test_t3_secondmate_missing_thread_reproves_close_before_replacement() {
  local thread=mcp:0b1c2d3e-5f6a-4b7c-8d9e-789abcdef012 root state out
  t3_case secondmate-missing completed
  t3_world "$(t3_thread_json "$thread" completed true)"
  root="$CASE_DIR/fake-root"
  mkdir -p "$root/bin"
  printf '#!/usr/bin/env bash\nprintf "SPAWN %%s\\n" "$*" >> "%s"\n' "$CASE_DIR/spawns" > "$root/bin/fm-spawn.sh"
  chmod +x "$root/bin/fm-spawn.sh"
  run_relaunch() {  # <state-dir> <js run between probe and relaunch>
    mkdir -p "$1"
    fm_write_meta "$1/smgone.meta" "window=fm-smgone" "kind=secondmate" "harness=claude" "backend=t3code" "t3_thread_id=$thread" "home=$CASE_DIR/sm-home"
    STATE="$1" FM_STATE_OVERRIDE="$1" FM_CONFIG_OVERRIDE="$CONFIG" FM_HOME="$CASE_DIR/home" FM_ROOT_OVERRIDE="$root" \
      WORLD="$T3_FAKE_WORLD" BETWEEN="$2" bash -c '
. "$0/bin/fm-secondmate-liveness-lib.sh"
fm_secondmate_liveness_probe "$1" smgone poll
printf "probe=%s kill=%s\n" "$FM_SM_LIVE_STATUS" "$FM_SM_LIVE_KILL"
node -e "const fs=require(\"fs\"); let w=JSON.parse(fs.readFileSync(process.env.WORLD,\"utf8\")); eval(process.env.BETWEEN); fs.writeFileSync(process.env.WORLD, JSON.stringify(w))"
fm_secondmate_liveness_relaunch "$1" smgone && echo relaunched=yes || echo "relaunched=no status=$FM_SM_LIVE_STATUS reason=$FM_SM_LIVE_REASON"
' "$ROOT" "$1/smgone.meta" 2>&1
  }
  out=$(run_relaunch "$CASE_DIR/state-ok" '')
  assert_contains "$out" "probe=relaunchable kill=1" "a missing T3 thread must re-prove its close before replacement: $out"
  assert_contains "$out" "relaunched=yes" "a proven archive lets the replacement launch: $out"
  assert_grep "SPAWN smgone --secondmate" "$CASE_DIR/spawns" "the guarded secondmate spawn runs after the proven close"
  : > "$CASE_DIR/spawns"
  out=$(run_relaunch "$CASE_DIR/state-fail" 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }')
  assert_contains "$out" "relaunched=no status=skipped reason=could not prove the old t3code endpoint $thread closed" "an unproved close must stop recovery: $out"
  [ ! -s "$CASE_DIR/spawns" ] || fail "no replacement may be spawned after an unproved close, got $(cat "$CASE_DIR/spawns")"
  assert_grep "t3_thread_id=$thread" "$CASE_DIR/state-fail/smgone.meta" "the endpoint record is kept"
  assert_grep failed "$CASE_DIR/state-fail/.secondmate-relaunch-smgone" "the refused attempt is recorded in the relaunch ledger"
  pass "secondmate liveness backend=t3code: a missing thread re-proves its archive before replacement, and an unproved close spawns nothing"
}

# Treehouse handing back the spawning project itself is refused by the
# isolation guard; the abort then leaves that checkout and its lease alone.
test_spawn_rejected_lease_is_neither_cleaned_nor_returned() {
  local id out rc
  id=$(t3_uid t3rejectz)
  t3_case spawn-rejected-lease
  t3_worker_setup "$id"
  mkdir -p "$WORKER_PROJ/.claude"
  printf '{"permissions":{"allow":["Bash(ls)"]}}\n' > "$WORKER_PROJ/.claude/settings.local.json"
  WORKER_WT=$WORKER_PROJ
  out=$(t3_worker_spawn "$id" claude --model claude-sonnet-5); rc=$?
  expect_code 1 "$rc" "a lease on the spawning project must be refused"$'\n'"$out"
  assert_contains "$out" "did not yield an isolated worktree" "the isolation guard must refuse the project itself"
  assert_contains "$out" "treehouse return --force $WORKER_PROJ" "the refusal must name the manual return"
  assert_grep "Bash(ls)" "$WORKER_PROJ/.claude/settings.local.json" "the abort must leave the project's own settings in place"
  [ "$(t3_log_line_of 'r.tool === "treehouse" && r.args.indexOf("return --force") === 0')" -eq 0 ] \
    || fail "the abort must not return a path the isolation guard rejected"
  [ -z "$(t3_dispatch_types)" ] || fail "no thread may be launched on a rejected path, got '$(t3_dispatch_types)'"
  pass "fm-spawn.sh --backend t3code: a lease the isolation guard rejects is neither cleaned nor returned"
}

# A T3 worker writes neither CLAUDE.local.md nor Codex config, so ones the
# project tracks are project files that teardown leaves in the slot.
test_teardown_keeps_tracked_claude_local_md_and_codex_config() {
  local proj wt data state id out rc neutral fb thread=mcp:5a9b1c2d-3e4f-4a5b-8c6d-7e8f9a0b1c2d
  id=$(t3_uid t3teardownz2)
  t3_case teardown-tracked-claude-local completed
  t3_world "$(t3_thread_json "$thread" completed false)"
  proj="$CASE_DIR/project"; wt="$CASE_DIR/wt"; data="$CASE_DIR/data"; state="$CASE_DIR/state"
  fm_git_worktree "$proj" "$wt" "fm/$id"
  printf 'project instructions\n' > "$wt/CLAUDE.local.md"
  mkdir -p "$wt/.codex"
  printf 'model = "project-model"\n' > "$wt/.codex/config.toml"
  git -C "$wt" add CLAUDE.local.md .codex/config.toml
  git -C "$wt" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null commit -qm instructions
  mkdir -p "$data/$id" "$state" "$CASE_DIR/home/state"
  printf 'report\n' > "$data/$id/report.md"
  touch "$state/.last-watcher-beat"
  fm_write_meta "$state/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$wt" "project=$proj" \
    "harness=codex" "kind=scout" "mode=no-mistakes" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-1" \
    "decisions_reviewed=1" "decision_keys="
  fb=$(make_treehouse_fakebin "$CASE_DIR")
  neutral=$(neutral_fm_root "$CASE_DIR/neutral")
  out=$( PATH="$fb:$PATH" FM_T3_TREEHOUSE_LOG="$LOG" FM_T3_TREEHOUSE_WT="$wt" \
    FM_ROOT_OVERRIDE="$neutral" FM_HOME="$CASE_DIR/home" FM_STATE_OVERRIDE="$state" FM_DATA_OVERRIDE="$data" FM_CONFIG_OVERRIDE="$CONFIG" \
    "$ROOT/bin/fm-teardown.sh" "$id" 2>&1 )
  rc=$?
  expect_code 0 "$rc" "t3code scout teardown should succeed once the report exists"$'\n'"$out"
  assert_grep "project instructions" "$wt/CLAUDE.local.md" "teardown must keep a CLAUDE.local.md the project tracks"
  [ "$(cat "$wt/.codex/config.toml")" = 'model = "project-model"' ] || fail "teardown must keep a Codex config the project tracks"
  pass "fm-teardown.sh backend=t3code: a tracked CLAUDE.local.md and Codex config stay in the slot"
}

# The watcher accepts a fractional poll interval, so the T3 event wait does too.
test_fractional_poll_event_wait() {
  local state rec rc
  t3_case push-fractional running
  state="$CASE_DIR/state"; mkdir -p "$state"
  rec=$(t3_run '. "$0/bin/fm-transition-lib.sh"; fm_backend_t3code_wait_transition sess 0.5 "$1" thread-live' "$state" 2>&1); rc=$?
  expect_code 1 "$rc" "a fractional poll must run a full event wait, got '$rec'"
  assert_equals 500 "$(field_of_last_wait_call)" "the wait budget is the poll in milliseconds"
  t3_world_set 'w.threads["thread-live"].runtimeRequests = [{ id: "req-q1", kind: "user_input", status: "pending", questions: [] }]'
  rec=$(t3_run '. "$0/bin/fm-transition-lib.sh"; fm_backend_t3code_wait_transition sess 0.5 "$1" thread-live' "$state" 2>&1); rc=$?
  expect_code 0 "$rc" "a fractional poll must still escalate a pending request, got '$rec'"
  assert_contains "$rec" "thread-live"$'\t'"q:req-q1;a:0" "the pending question is reported under a fractional poll"
  pass "t3code push wait: a fractional poll interval runs the event wait with its budget in milliseconds"
}

field_of_last_wait_call() {
  node -e '
let last = null;
for (const line of require("fs").readFileSync(process.argv[1], "utf8").split("\n")) {
  if (!line) continue;
  const e = JSON.parse(line);
  if (e.tool === "t3_thread_wait") last = e.arguments;
}
process.stdout.write(String(last?.timeoutMs ?? ""));
' "$LOG"
}

# Two task records that resolve the same endpoint: the stale recheck removes
# the marker it is iterating, not the one the endpoint maps back to.
test_housekeeping_removes_the_iterated_stale_marker() {
  local state
  t3_case housekeeping-shared-endpoint running
  state="$CASE_DIR/state"; mkdir -p "$state"
  fm_write_meta "$state/aworker.meta" "window=fm-aworker" "backend=t3code" "t3_thread_id=thread-live" "harness=claude"
  fm_write_meta "$state/worker.meta" "window=fm-worker" "backend=t3code" "t3_thread_id=thread-live" "harness=claude"
  printf 1 > "$state/.subsuper-stale-worker"
  t3_run '
    . "$0/bin/fm-supervise-daemon.sh"
    _now() { printf 1000; }
    LOG="$1/daemon.log"
    FM_STATE_OVERRIDE=$1 FM_ESCALATE_BATCH_SECS=999999 FM_STALE_ESCALATE_SECS=5
    housekeeping "$1"
  ' "$state" || fail "housekeeping failed"
  assert_absent "$state/.subsuper-stale-worker" "a busy endpoint must clear the very marker being rechecked"
  pass "away housekeeping clears the stale marker it rechecked when two records share an endpoint"
}

if [ -n "${FM_TEST_ONLY:-}" ]; then
  "$FM_TEST_ONLY"
  exit
fi



# --- T3 server restart -------------------------------------------------------

# t3_restart_task <id> <thread-id> <kind> [status-line]: a recorded T3 worker in
# the restart case's home, its own isolated copy, and its status log.
t3_restart_task() {
  local id=$1 thread=$2 kind=$3 line=${4:-}
  if [ -d "$RS_PROJ/.git" ]; then
    git -C "$RS_PROJ" worktree add --quiet -b "fm/$id" "$CASE_DIR/wt-$id"
  else
    fm_git_worktree "$RS_PROJ" "$CASE_DIR/wt-$id" "fm/$id"
  fi
  mkdir -p "$RS_DATA/$id"
  write_spawn_brief "$RS_DATA" "$id"
  fm_write_meta "$RS_STATE/$id.meta" \
    "window=fm-$id" "endpoint_task_id=$id" "worktree=$CASE_DIR/wt-$id" "project=$RS_PROJ" \
    "harness=claude" "kind=$kind" "mode=local-only" "yolo=off" \
    "backend=t3code" "t3_thread_id=$thread" "t3_project_id=proj-1" \
    "decisions_reviewed=1" "decision_keys="
  [ -z "$line" ] || printf '%s\n' "$line" > "$RS_STATE/$id.status"
}

t3_restart_env() {  # <command...>
  FM_HOME="$RS_HOME" FM_STATE_OVERRIDE="$RS_STATE" FM_DATA_OVERRIDE="$RS_DATA" FM_CONFIG_OVERRIDE="$CONFIG" "$@"
}

# t3_sent_threads: the thread ids T3 accepted a send for, sorted, one line.
t3_sent_threads() {
  t3_fake_calls t3_thread_send | node -e '
const ids = require("fs").readFileSync(0, "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l).threadId);
process.stdout.write(ids.sort().join(" "));'
}

t3_crew_state() {  # <id>
  PATH="$RS_FAKEBIN:$PATH" FM_CREW_STATE_NO_FORGE=1 t3_restart_env "$ROOT/bin/fm-crew-state.sh" "$1" 2>/dev/null
}

t3_declared_wait() {  # <status-file>
  bash -c '. "$0/bin/fm-classify-lib.sh"; status_declared_wait_line "$1"' "$ROOT" "$1"
}

# t3_restart_home <case>: a home of its own for T3 workers, on the T3 Code
# fork's world from t3_case.
t3_restart_home() {
  t3_case "$1" completed
  RS_HOME="$CASE_DIR/home"; RS_STATE="$RS_HOME/state"; RS_DATA="$RS_HOME/data"; RS_PROJ="$CASE_DIR/project"
  RS_FAKEBIN="$CASE_DIR/fakebin"
  mkdir -p "$RS_STATE" "$RS_DATA" "$RS_FAKEBIN"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$RS_FAKEBIN/no-mistakes"
  chmod +x "$RS_FAKEBIN/no-mistakes"
  touch "$RS_STATE/.last-watcher-beat"
}

# t3_restart_world <thread-json...>: t3_world on a T3 that reports its
# restart identity (t3_restart_status serverStartedAt).
t3_restart_world() {
  t3_world "$@"
  t3_world_set 'w.restartStatus = true'
}

# t3_restart_at <epoch>: T3 now reports a server that started at <epoch> and a
# quarter second, as it does after a restart behind the same origin.
t3_restart_at() {
  FM_T3_STARTED=$1 t3_world_set 'w.serverStartedAt = new Date(Number(process.env.FM_T3_STARTED) * 1000 + 250).toISOString()'
}

# A T3 restart ends every session it hosts. T3 resumes the runs it cut and
# wakes the workers whose marked wait it cut; every other thread stays asleep.
# Recovery steers only a worker whose thread T3 still shows as cut off (a
# cancelled or interrupted turn nothing picked up again), reports a gone
# thread, and leaves everyone else asleep with the last claim still trusted: a
# resumed run, a failed run, an idle waiter, a decision, finished work. The
# steered workers' earlier claims stay untrusted until each answers.
test_t3_restart_recovery() {
  local out now pause wcut wp wi wb wf wn wd wg
  local tc=mcp:aa000001-0000-4000-8000-000000000001 tp=mcp:aa000003-0000-4000-8000-000000000003
  local ti=mcp:aa000002-0000-4000-8000-000000000002 tb=mcp:aa000004-0000-4000-8000-000000000004
  local tf=mcp:aa000008-0000-4000-8000-000000000008
  local tn=mcp:aa000005-0000-4000-8000-000000000005 td=mcp:aa000006-0000-4000-8000-000000000006
  local tg=mcp:aa000007-0000-4000-8000-000000000007
  t3_restart_home restart-recovery
  t3_restart_world "$(t3_thread_json "$tc" completed false)" "$(t3_thread_json "$tp" completed false)" \
    "$(t3_thread_json "$ti" completed false)" "$(t3_thread_json "$tb" completed false)" \
    "$(t3_thread_json "$tf" completed false)" "$(t3_thread_json "$tn" completed false)" \
    "$(t3_thread_json "$td" completed false)" "$(t3_thread_json "$tg" completed true)"
  now=$(date +%s)
  wcut=$(t3_uid t3rscut); wp=$(t3_uid t3rspaused); wi=$(t3_uid t3rsidle); wb=$(t3_uid t3rsbusy)
  wf=$(t3_uid t3rsfailed); wn=$(t3_uid t3rsdecide); wd=$(t3_uid t3rsdone); wg=$(t3_uid t3rsgone)
  pause="paused [at=$((now - 3600))]: waiting on a background gate wait; resumes when it prints gate-open. until 2099-01-01T00:00Z"
  t3_restart_task "$wcut" "$tc" ship "working [at=$((now - 3600))]: implementing the fix"
  t3_restart_task "$wp" "$tp" scout "$pause"
  t3_restart_task "$wi" "$ti" scout "paused [at=$((now - 3600))]: waiting on the captain's word. until 2099-01-01T00:00Z"
  t3_restart_task "$wb" "$tb" ship "working [at=$((now - 3600))]: running the full suite"
  t3_restart_task "$wf" "$tf" ship "working [at=$((now - 3600))]: reading the code"
  t3_restart_task "$wn" "$tn" ship "needs-decision [at=$((now - 3600))]: which API shape?"
  t3_restart_task "$wd" "$td" scout "done [at=$((now - 3600))]: report written"
  t3_restart_task "$wg" "$tg" scout "working [at=$((now - 3600))]: reading the code"

  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)
  assert_equals "t3-restart: first" "$out" "nothing recorded yet reads first"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "the first recovery only records the server and prints nothing"
  [ -z "$(t3_sent_threads)" ] || fail "nothing is rung before any restart, got '$(t3_sent_threads)'"
  assert_equals "t3-restart: same" "$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)" "the running server reads same"
  assert_equals "$pause" "$(t3_declared_wait "$RS_STATE/$wp.status")" "before a restart the pause is a declared wait"

  # The restart, two minutes ago. T3 cut the implementing worker's turn and a
  # paused worker's turn and did not pick either up again; it resumed the busy
  # worker's run; the reader's last run failed on a limit; the idle waiter lost
  # nothing. One worker even reported after the restart: a stamp proves nothing.
  t3_restart_at $((now - 120))
  t3_world_set "w.threads['$tc'].status = 'cancelled'; w.threads['$tp'].status = 'interrupted';
    w.threads['$tb'].status = 'running'; w.threads['$tb'].activeRunId = 'run-1'; w.threads['$tf'].status = 'failed';
    for (const id of ['$tn', '$td']) w.threads[id].status = 'interrupted';"
  printf 'working [at=%s]: carrying on\n' $((now - 60)) >> "$RS_STATE/$wcut.status"
  assert_equals "t3-restart: restarted" "$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)" \
    "a new serverStartedAt reads restarted"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_contains "$out" "the T3 server restarted at $(node -e 'process.stdout.write(new Date(Number(process.argv[1]) * 1000 + 250).toISOString())' $((now - 120)))" \
    "recovery names the restart by T3's own time"
  assert_contains "$out" "$wcut: sent the restart steer" "a worker whose turn T3 shows cut off is rung, whatever it reported"
  assert_contains "$out" "$wp: sent the restart steer" "a paused worker whose turn was stopped is rung"
  assert_contains "$out" "$wg: its T3 thread $tg is gone or archived" "an archived worker thread is reported, not rung"
  assert_not_contains "$out" "$wb" "a worker T3 resumed is left asleep and unmentioned"
  assert_not_contains "$out" "$wi" "an idle waiter that lost nothing is left asleep and unmentioned"
  assert_not_contains "$out" "$wf" "a failed run is usage-limit handling's, not a restart steer"
  assert_equals "$(printf '%s\n%s\n' "$tc" "$tp" | sort | tr '\n' ' ' | sed 's/ $//')" "$(t3_sent_threads)" \
    "exactly the workers whose turn is cut off are rung, once each"
  for w in "$wi" "$wb" "$wf" "$wn" "$wd"; do
    assert_absent "$RS_STATE/$w.t3-restart" "$w keeps its claim: nothing was steered"
  done
  assert_grep 'doorbell=sent' "$RS_STATE/$wp.t3-restart" "the paused worker's marker records its ring"
  [ -n "$(find "$RS_STATE/$wp.inbox" -maxdepth 1 -name '*.msg' 2>/dev/null)" ] || fail "the recovery steer is a durable inbox record"
  assert_contains "$(cat "$RS_STATE/$wp.inbox"/*.msg)" "the T3 server restarted at" "the steer tells the worker what happened"
  assert_contains "$(cat "$RS_STATE/$wp.inbox"/*.msg)" "fm-job.sh status" "the steer sends a worker to check its detached job, not rerun it"
  assert_contains "$(cat "$RS_STATE/$wp.inbox"/*.msg)" "follow <your task id> <job> --from-end" "the steer re-attaches a worker from the log's last lines"
  assert_not_contains "$(cat "$RS_STATE/$wp.inbox"/*.msg)" "any command that was still running" "the steer no longer claims a detached job ended with the session"

  # The rung workers end their turns without answering, the case the marker
  # exists for: their threads read idle again.
  t3_world_set 'for (const id of Object.keys(w.threads)) { w.threads[id].status = "completed"; w.threads[id].activeRunId = null; }'
  assert_equals "" "$(t3_declared_wait "$RS_STATE/$wp.status")" "a pause from before an unanswered restart is no declared wait"
  out=$(t3_crew_state "$wp")
  assert_contains "$out" "state: unknown" "an unanswered pre-restart pause is not current state: $out"
  assert_contains "$out" "predates a T3 server restart" "crew-state names why the pause is untrusted"
  out=$(t3_crew_state "$wcut")
  assert_contains "$out" "carrying on" "the rung worker's own later line is still its newest claim: $out"
  assert_equals "paused [at=$((now - 3600))]: waiting on the captain's word. until 2099-01-01T00:00Z" "$(t3_declared_wait "$RS_STATE/$wi.status")" \
    "a worker left asleep keeps its declared wait"
  out=$(t3_crew_state "$wi")
  assert_contains "$out" "state: paused" "a worker left asleep still reads paused: $out"
  assert_not_contains "$out" "predates a T3 server restart" "its claim is trusted: $out"
  out=$(t3_crew_state "$wn")
  assert_contains "$out" "state: parked" "an open decision still reads parked: $out"

  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "a handled restart is not recovered twice"
  [ "$(t3_sent_threads | wc -w | tr -d ' ')" = 2 ] || fail "a rerun rings nobody again, got '$(t3_sent_threads)'"

  printf 'resolved [key=other]: answered elsewhere\n' >> "$RS_STATE/$wp.status"
  assert_equals "" "$(t3_declared_wait "$RS_STATE/$wp.status")" "a resolved line alone is not the worker's answer"
  printf 'paused [at=%s]: re-armed the gate wait. until 2099-01-01T00:00Z\n' "$now" >> "$RS_STATE/$wp.status"
  assert_contains "$(t3_declared_wait "$RS_STATE/$wp.status")" "re-armed the gate wait" "the worker's fresh pause is trusted again"
  assert_contains "$(t3_crew_state "$wp")" "state: paused" "after its answer the worker's pause is current state"
  pass "t3code restart: only a worker whose turn T3 shows cut off is rung, once, and untrusted until it answers; a gone thread is reported"
}

# The lab case: seven workers against one restart. T3 shows one turn
# cancelled, one stopped, one resumed and running, and one failed on a limit;
# three workers are idle, waiting on the captain, on a detached job, and on an
# open decision. Exactly the cut turns are messaged, and a second run does
# nothing.
test_t3_restart_rings_only_cut_turns() {
  local out now w
  local tcan=mcp:aa000031-0000-4000-8000-000000000031 tstop=mcp:aa000032-0000-4000-8000-000000000032
  local tres=mcp:aa000033-0000-4000-8000-000000000033 tfail=mcp:aa000034-0000-4000-8000-000000000034
  local tcap=mcp:aa000035-0000-4000-8000-000000000035 tjob=mcp:aa000036-0000-4000-8000-000000000036
  local tdec=mcp:aa000037-0000-4000-8000-000000000037
  local wcan wstop wres wfail wcap wjob wdec
  t3_restart_home restart-cut-only
  t3_restart_world "$(t3_thread_json "$tcan" completed false)" "$(t3_thread_json "$tstop" completed false)" \
    "$(t3_thread_json "$tres" completed false)" "$(t3_thread_json "$tfail" completed false)" \
    "$(t3_thread_json "$tcap" completed false)" "$(t3_thread_json "$tjob" completed false)" \
    "$(t3_thread_json "$tdec" completed false)"
  now=$(date +%s)
  wcan=$(t3_uid t3cutcan); wstop=$(t3_uid t3cutstop); wres=$(t3_uid t3cutres); wfail=$(t3_uid t3cutfail)
  wcap=$(t3_uid t3cutcap); wjob=$(t3_uid t3cutjob); wdec=$(t3_uid t3cutdec)
  t3_restart_task "$wcan" "$tcan" ship "working [at=$((now - 3600))]: implementing the fix"
  t3_restart_task "$wstop" "$tstop" ship "working [at=$((now - 3600))]: reading the code"
  t3_restart_task "$wres" "$tres" ship "working [at=$((now - 3600))]: running the full suite"
  t3_restart_task "$wfail" "$tfail" scout "working [at=$((now - 3600))]: auditing the module"
  t3_restart_task "$wcap" "$tcap" ship "paused [at=$((now - 3600))]: waiting on the captain's word. until 2099-01-01T00:00Z"
  t3_restart_task "$wjob" "$tjob" ship "paused [at=$((now - 3600))]: waiting on the detached test job. until 2099-01-01T00:00Z"
  t3_restart_task "$wdec" "$tdec" ship "needs-decision [at=$((now - 3600))]: which API shape?"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "the first recovery only records the server"

  t3_restart_at $((now - 120))
  t3_world_set "w.threads['$tcan'].status = 'cancelled'; w.threads['$tstop'].status = 'interrupted';
    w.threads['$tres'].status = 'running'; w.threads['$tres'].activeRunId = 'run-1'; w.threads['$tfail'].status = 'failed';"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_contains "$out" "$wcan: sent the restart steer" "the cancelled turn is rung"
  assert_contains "$out" "$wstop: sent the restart steer" "the stopped turn is rung"
  assert_equals "$(printf '%s\n%s\n' "$tcan" "$tstop" | sort | tr '\n' ' ' | sed 's/ $//')" "$(t3_sent_threads)" \
    "exactly the two cut turns are messaged"
  for w in "$wres" "$wfail" "$wcap" "$wjob" "$wdec"; do
    assert_absent "$RS_STATE/$w.t3-restart" "$w was left asleep with its claim trusted"
    assert_not_contains "$out" "$w" "$w is not mentioned"
  done
  assert_contains "$(t3_crew_state "$wcap")" "state: paused" "the worker waiting on the captain still reads paused"
  assert_contains "$(t3_crew_state "$wjob")" "state: paused" "the worker waiting on its detached job still reads paused"

  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "a second run does nothing"
  [ "$(t3_sent_threads | wc -w | tr -d ' ')" = 2 ] || fail "a second run messages nobody, got '$(t3_sent_threads)'"
  assert_equals "t3-restart: same" "$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)" "the restart is recorded as handled"
  pass "t3code restart: of seven workers exactly the cancelled and the stopped turn are messaged, and a second run does nothing"
}

# With continuation off T3 resumes no run and sends no note, but its restart
# identity still changes. The session start the captain's next message brings
# finds the restart and rings the worker whose run was cut and not resumed; a
# waiting worker whose thread shows nothing cut is left asleep.
test_t3_restart_with_continuation_off() {
  local out now wk wp tk=mcp:aa000011-0000-4000-8000-000000000011 tp=mcp:aa000012-0000-4000-8000-000000000012
  t3_restart_home restart-continuation-off
  t3_restart_world "$(t3_thread_json "$tk" running false)" "$(t3_thread_json "$tp" completed false)"
  now=$(date +%s)
  wk=$(t3_uid t3rscut); wp=$(t3_uid t3rswait)
  t3_restart_task "$wk" "$tk" ship "working [at=$((now - 3600))]: implementing the fix"
  t3_restart_task "$wp" "$tp" scout "paused [at=$((now - 3600))]: waiting on CI; resumes when it is green. until 2099-01-01T00:00Z"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "the first recovery only records the server"
  t3_restart_at $((now - 600))
  t3_world_set "w.threads['$tk'].status = 'interrupted'; w.threads['$tk'].activeRunId = null;"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_contains "$out" "the T3 server restarted at" "the restart is found though T3 told nobody"
  assert_contains "$out" "$wk: sent the restart steer" "the worker whose run was cut and not resumed is rung"
  assert_not_contains "$out" "$wp" "the waiting worker is left asleep"
  assert_equals "$tk" "$(t3_sent_threads)" "only the cut worker is rung"
  pass "t3code restart: with continuation off only the worker whose run was cut and not resumed is rung"
}

# A step only a newly installed T3 build can take is held for later with a
# reason starting "After the T3 restart". The restart notice reaches the session
# that starts after it, so recovery names every such item, and only those;
# another future hold, or the same words on a done item, are not named.
test_t3_restart_names_work_held_for_it() {
  local out now
  command -v tasks-axi >/dev/null 2>&1 || { pass "skipped after-restart backlog case (tasks-axi is not installed)"; return 0; }
  t3_restart_home restart-held-work
  t3_restart_world
  fm_test_tasks_toml "$RS_HOME/.tasks.toml"
  printf '## In flight\n\n## Queued\n\n## Done\n' > "$RS_DATA/backlog.md"
  ( cd "$RS_HOME" \
    && tasks-axi add key-after-install "Set the voice key once the new build runs" --repo t3code-fork >/dev/null \
    && tasks-axi hold key-after-install --kind future --reason "After the T3 restart: once T3 runs staged-voice" >/dev/null \
    && tasks-axi add tonight-sweep "Run the nightly sweep" --repo t3code-fork >/dev/null \
    && tasks-axi hold tonight-sweep --kind future --reason "At bedtime: after the reviews" >/dev/null \
    && tasks-axi add old-setting "An after-restart step already done" --repo t3code-fork >/dev/null \
    && tasks-axi hold old-setting --kind future --reason "After the T3 restart: once T3 runs staged-old" >/dev/null \
    && tasks-axi "done" old-setting >/dev/null ) || fail "seeding the backlog failed"
  now=$(date +%s)
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "the first recovery only records the server"

  t3_restart_at $((now - 60))
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_contains "$out" "t3-restart: key-after-install waited on a T3 restart: Set the voice key once the new build runs; if the running build has what it needs, release its hold and do it now" \
    "the item held for after a T3 restart was not named: $out"
  assert_not_contains "$out" "tonight-sweep" "a bedtime hold was named as waiting on the restart"
  assert_not_contains "$out" "old-setting" "a done item was named as waiting on the restart"
  assert_equals "t3-restart: same" "$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)" "naming held work does not hold the restart back"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "a handled restart names nothing again"
  if [ "$(id -u)" -ne 0 ]; then
    t3_restart_at $((now - 30))
    chmod 000 "$RS_DATA/backlog.md"
    out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
    chmod 600 "$RS_DATA/backlog.md"
    assert_contains "$out" "t3-restart: the backlog could not be read, so work held for after a T3 restart is not listed" \
      "a backlog the snapshot cannot read was not reported: $out"
    assert_not_contains "$out" "key-after-install" "an unreadable backlog still named held work"
  fi
  pass "t3code restart: the session after a restart is told each item held for after a T3 restart, or that the backlog could not be read"
}

# A ring that does not send leaves the restart unrecorded, so the next recovery
# retries exactly that worker; a server that cannot be read, or that reports
# no restart identity, is never taken for a restart.
test_t3_restart_failed_ring_retries() {
  local out now wk tk=mcp:aa000021-0000-4000-8000-000000000021 sends
  t3_restart_home restart-retry
  t3_world "$(t3_thread_json "$tk" interrupted false)"
  now=$(date +%s)
  wk=$(t3_uid t3rsretry)
  t3_restart_task "$wk" "$tk" ship "working [at=$((now - 3600))]: implementing the fix"
  printf '2026-01-01T00:00:00.000Z\n' > "$RS_STATE/.t3code-server-started"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)
  assert_equals "t3-restart: unknown" "$out" "a T3 without t3_restart_status is unknown, never a restart"
  t3_world_set 'w.restartStatus = true'
  t3_restart_at $((now - 120))
  out=$(FM_CONFIG_OVERRIDE="$(t3_down_config)" FM_HOME="$RS_HOME" FM_STATE_OVERRIDE="$RS_STATE" \
    "$ROOT/bin/fm-t3-restart.sh" check)
  assert_equals "t3-restart: unknown" "$out" "an unreachable server is unknown, never a restart"
  # A thread T3 cannot be asked about is not known to be cut or not: the
  # restart stays unhandled and nobody is rung.
  t3_world_set 'w.failTools = { t3_thread_read: { code: "unavailable", message: "read unavailable" } }'
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_contains "$out" "$wk: its T3 thread $tk could not be read" "an unreadable thread is reported: $out"
  assert_grep '2026-01-01T' "$RS_STATE/.t3code-server-started" "an unreadable thread leaves the old identity recorded"
  [ -z "$(t3_sent_threads)" ] || fail "an unreadable thread rings nobody, got '$(t3_sent_threads)'"
  t3_world_set 'delete w.failTools'
  # An inbox the steer cannot be written into is a steer that was not sent.
  mkdir -p "$RS_STATE/$wk.inbox"
  chmod 500 "$RS_STATE/$wk.inbox"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  chmod 700 "$RS_STATE/$wk.inbox"
  assert_contains "$out" "$wk: the restart steer was not recorded" "a steer that was not recorded is reported: $out"
  assert_grep '2026-01-01T' "$RS_STATE/.t3code-server-started" "a recovery with a failed steer leaves the old identity recorded"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_contains "$out" "$wk: sent the restart steer" "the rerun rings the worker whose ring failed: $out"
  assert_equals "t3-restart: same" "$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)" "a complete recovery records the new identity"
  sends=$(t3_fake_calls t3_thread_send | grep -c . || true)
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  [ "$(t3_fake_calls t3_thread_send | grep -c . || true)" = "$sends" ] || fail "once recorded, the restart rings nobody again"
  pass "t3code restart: an unreadable thread or a failed ring keeps the restart pending for exactly that worker, and an unreadable server is no restart"
}

# A steer that was not recorded reached nobody, so when a rerun finds the
# worker no longer cut (something else gave it a turn) or its thread gone, it
# leaves the worker asleep and its earlier claim is trusted again.
test_t3_restart_failed_ring_then_left_asleep() {
  local out now pr pg wr wg tr=mcp:aa000051-0000-4000-8000-000000000051 tg=mcp:aa000052-0000-4000-8000-000000000052
  t3_restart_home restart-failed-then-asleep
  t3_restart_world "$(t3_thread_json "$tr" completed false)" "$(t3_thread_json "$tg" completed false)"
  now=$(date +%s)
  wr=$(t3_uid t3rsready); wg=$(t3_uid t3rsgone)
  pr="paused [at=$((now - 3600))]: waiting on CI; resumes when it is green. until 2099-01-01T00:00Z"
  pg="paused [at=$((now - 3600))]: waiting on the review; resumes when it lands. until 2099-01-01T00:00Z"
  t3_restart_task "$wr" "$tr" ship "$pr"
  t3_restart_task "$wg" "$tg" scout "$pg"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "the first recovery only records the server"

  t3_restart_at $((now - 120))
  t3_world_set "for (const id of ['$tr', '$tg']) w.threads[id].status = 'interrupted';"
  mkdir -p "$RS_STATE/$wr.inbox" "$RS_STATE/$wg.inbox"
  chmod 500 "$RS_STATE/$wr.inbox" "$RS_STATE/$wg.inbox"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  chmod 700 "$RS_STATE/$wr.inbox" "$RS_STATE/$wg.inbox"
  assert_contains "$out" "$wr: the restart steer was not recorded" "the first steer fails: $out"
  assert_contains "$out" "$wg: the restart steer was not recorded" "the second steer fails: $out"
  assert_grep 'doorbell=failed' "$RS_STATE/$wr.t3-restart" "the failed steer is marked"
  assert_equals "" "$(t3_declared_wait "$RS_STATE/$wr.status")" "until recovery finishes the pause is not trusted"

  # Before the rerun the captain gives one worker a turn, so its thread reads
  # ready, and the other worker's thread is archived.
  t3_world_set "w.threads['$tr'].status = 'completed'; w.threads['$tg'].status = 'completed'; w.threads['$tg'].archived = true;"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_not_contains "$out" "$wr" "the worker no longer cut is left asleep and unmentioned"
  assert_contains "$out" "$wg: its T3 thread $tg is gone or archived" "the archived thread is reported"
  [ -z "$(t3_sent_threads)" ] || fail "nobody is rung once neither thread reads cut, got '$(t3_sent_threads)'"
  assert_absent "$RS_STATE/$wr.t3-restart" "the failed marker of a worker left asleep is dropped"
  assert_absent "$RS_STATE/$wg.t3-restart" "the failed marker of a gone worker is dropped"
  assert_equals "$pr" "$(t3_declared_wait "$RS_STATE/$wr.status")" "the worker left asleep keeps its declared wait"
  assert_equals "$pg" "$(t3_declared_wait "$RS_STATE/$wg.status")" "the gone worker's pause is trusted again"
  out=$(t3_crew_state "$wr")
  assert_contains "$out" "state: paused" "the worker left asleep reads paused: $out"
  assert_not_contains "$out" "predates a T3 server restart" "its claim is trusted: $out"
  assert_equals "t3-restart: same" "$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" check)" "the rerun records the restart as handled"
  pass "t3code restart: a failed steer's marker is dropped when a rerun leaves the worker asleep, so its claim is trusted again"
}

# Every recovery pins this home's own live T3 thread (the root thread running
# in the home, a main's or a secondmate's alike) as its project's coordinator
# where T3 offers it, so the next restart wakes it even with no crew run cut.
# The pin is silent, repeatable, skipped on a T3 without the feature, and never
# stops recovery.
test_t3_restart_recover_pins_coordinator() {
  local out main=mcp:aa000021-0000-4000-8000-000000000021 other=mcp:aa000022-0000-4000-8000-000000000022
  t3_case restart-pin completed
  # The home is the project root its own thread runs in.
  RS_HOME="$REPO"; RS_STATE="$RS_HOME/state"; RS_DATA="$RS_HOME/data"
  mkdir -p "$RS_STATE" "$RS_DATA"
  t3_world "$(t3_thread_json "$main" running false)"
  t3_world_set 'w.coordinatorRestartNote = true'
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "the pin prints nothing"
  assert_equals 1 "$(t3_fake_calls t3_thread_configure | grep -c "\"threadId\":\"$main\",\"coordinator\":true" || true)" \
    "recovery pins the home's own live thread once"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "a repeat pin prints nothing"
  assert_equals 2 "$(t3_fake_calls t3_thread_configure | grep -c '"coordinator":true' || true)" "every recovery pins again"

  # Two live root threads leave the home's own thread unknown: nothing is
  # pinned, and recovery still runs and stays silent.
  t3_world "$(t3_thread_json "$main" running false)" "$(t3_thread_json "$other" running false)"
  t3_world_set 'w.coordinatorRestartNote = true'
  : > "$LOG"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "an unresolvable pin is silent"
  [ -z "$(t3_fake_calls t3_thread_configure)" ] || fail "an ambiguous home thread is never pinned"

  # A T3 without the feature gets no thread lookup and no pin.
  t3_world "$(t3_thread_json "$main" running false)"
  : > "$LOG"
  out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
  assert_equals "" "$out" "a T3 without coordinator pins is silent"
  [ -z "$(t3_fake_calls t3_thread_configure)$(t3_fake_calls t3_thread_list)" ] \
    || fail "a T3 without coordinatorRestartNote gets no lookup or pin"
  pass "t3code restart: recovery pins the home's own thread as coordinator where T3 offers it, silently and repeatably"
}

# T3 tells the pinned main about every restart, whatever its agent: a main
# whose turn the restart cut gets the note at the head of T3's resume, an idle
# one gets it on its own. Either way the main runs session start, whose
# recovery reads the restart from T3's identity across a real server restart,
# pins the main again for the next one, and stays silent when a second prompt
# (the harness's own resume nudge) runs session start again.
test_t3_restart_main_follows_t3s_note() {
  local out shape provider run main=mcp:aa000041-0000-4000-8000-000000000041
  for shape in resumed:claudeAgent:interrupted idle:claudeAgent:completed resumed:codex:interrupted; do
    provider=${shape#*:}; run=${provider#*:}; provider=${provider%%:*}
    t3_case "restart-main-${shape%%:*}-$provider" completed
    RS_HOME="$REPO"; RS_STATE="$RS_HOME/state"; RS_DATA="$RS_HOME/data"
    mkdir -p "$RS_STATE" "$RS_DATA"
    t3_restart_world "$(t3_thread_json "$main" running false)"
    FM_T3_PROVIDER=$provider t3_world_set "w.coordinatorRestartNote = true;
      w.threads['$main'].providerInstanceId = process.env.FM_T3_PROVIDER;"
    out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
    assert_equals "" "$out" "$shape: the first session start records the server and pins silently"
    t3_fake_restart "$TMP_ROOT/server"
    # The run the restart reached, cut (and resumed by T3) or finished, sits
    # behind the turn the note started.
    FM_T3_RUN=$run t3_world_set "w.threads['$main'].runs = [
      { runId: 'run-0', status: process.env.FM_T3_RUN, requestedAt: '2026-09-13T00:00:00.000Z', startedAt: '2026-09-13T00:00:00.000Z', completedAt: null },
      ...w.threads['$main'].runs ];"
    out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
    assert_contains "$out" "the T3 server restarted at" "$shape: session start finds the restart from T3's identity"
    assert_contains "$out" "no T3 worker needed a steer." "$shape: with no crew nobody is rung"
    assert_equals 2 "$(t3_fake_calls t3_thread_configure | grep -c "\"threadId\":\"$main\",\"coordinator\":true" || true)" \
      "$shape: every session start pins the main again"
    out=$(t3_restart_env "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)
    assert_equals "" "$out" "$shape: a second session start for the same restart is silent"
  done
  pass "t3code restart: a resumed, an idle, and a Codex main each handle the restart once through session start and stay pinned"
}

# Only a home signed in to T3 runs any of it.
test_t3_restart_inert_without_t3() {
  local home="$TMP_ROOT/restart-off"
  mkdir -p "$home/state" "$home/config"
  assert_equals "t3-restart: off" "$(FM_HOME="$home" "$ROOT/bin/fm-t3-restart.sh" check)" "a home without the credential is off"
  assert_equals "" "$(FM_HOME="$home" "$ROOT/bin/fm-t3-restart.sh" recover 2>&1)" "recovery is silent there"
  assert_absent "$home/state/.t3code-server-started" "and records nothing"
  pass "t3code restart: a home not signed in to T3 runs nothing"
}

# t3_main_home <name>: a primary-shaped home checkout (git-dir equals
# git-common-dir) carrying the real guard, with a T3 credential.
t3_main_home() {
  local home="$TMP_ROOT/main-$1"
  mkdir -p "$home/bin" "$home/state" "$home/config"
  printf '# Firstmate\n' > "$home/AGENTS.md"
  cp "$ROOT/bin/fm-t3-main-pretool-check.sh" "$ROOT/bin/fm-t3-token-command-policy.mjs" "$ROOT/bin/fm-arm-command-policy.mjs" "$home/bin/"
  git init -q "$home"
  printf '{"origin":"http://127.0.0.1:9","access_token":"tok-secret-value"}\n' > "$home/config/t3code-token"
  chmod 600 "$home/config/t3code-token"
  printf '%s' "$home"
}

t3_guard() {  # <home> <payload-json> -> stderr in GUARD_ERR, exit in GUARD_RC
  GUARD_ERR=$(printf '%s' "$2" | env -u FM_HOME -u FM_CONFIG_OVERRIDE -u FM_STATE_OVERRIDE -u FM_ROOT_OVERRIDE \
    "$1/bin/fm-t3-main-pretool-check.sh" --claude 2>&1 >/dev/null)
  GUARD_RC=$?
}

t3_bash_payload() {  # <command>
  node -e 'process.stdout.write(JSON.stringify({ tool_name: "Bash", tool_input: { command: process.argv[1] } }))' "$1"
}

# The main's credential seatbelt: reads that would print config/t3code-token
# are denied, ordinary config and credential checks pass.
test_t3_main_guard_keeps_the_token_out_of_the_transcript() {
  local home link cmd path
  home=$(t3_main_home token)
  link="$TMP_ROOT/main-token-link"
  ln -s "$home" "$link"
  for cmd in 'cat config/*' 'head -40 config/*' 'cat config/t3code-token' "cat '$home/config/t3code-token'" \
    'jq . config/t3code-token' 'grep -r origin config' 'cat < config/t3code-token' 'for f in config/*; do cat "$f"; done' \
    'x=$(cat config/t3code-token)' 'tail -n 5 ./config/t3*' \
    'grep -rn x ./config' 'grep --recursive x config' 'grep -d recurse x config' "grep -rn x \"$home/config\"" \
    'grep -rn x config; ls' 'grep -rn x "$PWD/config"' 'grep -rn x ${PWD}/config' 'grep -rn x "$(pwd)/config"' \
    'cd bin && grep -r x ../config' 'grep -r x bin/../config' "grep -rn x $link/config" "grep -rn x '$link/config/'"; do
    t3_guard "$home" "$(t3_bash_payload "$cmd")"
    expect_code 2 "$GUARD_RC" "a command that prints the credential is denied: $cmd"
    assert_contains "$GUARD_ERR" "t3-token" "the denial names the credential: $cmd"
    assert_not_contains "$GUARD_ERR" "tok-secret-value" "the denial never echoes the secret"
  done
  for cmd in 'cat config/backend' 'ls config/*' 'ls -l config/t3code-token' 'chmod 600 config/t3code-token' \
    'bin/fm-t3-mcp.mjs status' 'grep -r origin bin' 'git status' \
    'grep -rn x .git/config' 'grep -rn Host ~/.ssh/config' 'grep -rn x projects/p/config' \
    'git config --get user.name && grep -rn x bin' 'grep --color=auto x a; ls config' \
    'grep -rn x . --exclude-dir=config' 'grep -rn x bin --include=config' "grep -rn x $link/.git/config"; do
    t3_guard "$home" "$(t3_bash_payload "$cmd")"
    expect_code 0 "$GUARD_RC" "an ordinary command is allowed: $cmd ($GUARD_ERR)"
  done
  t3_guard "$home" '{"tool_name":"Read","tool_input":{"file_path":"'"$home"'/config/t3code-token"}}'
  expect_code 2 "$GUARD_RC" "reading the credential file is denied"
  t3_guard "$home" '{"tool_name":"Read","tool_input":{"file_path":"'"$home"'/config/backend"}}'
  expect_code 0 "$GUARD_RC" "reading another config file is allowed"
  for path in config ./config "$home/config" "$home/config/" "$link/config"; do
    t3_guard "$home" "$(jq -cn --arg p "$path" '{tool_name: "Grep", tool_input: {pattern: "origin", path: $p}}')"
    expect_code 2 "$GUARD_RC" "grepping this home's config directory is denied: $path"
  done
  for path in "$home/.git/config" "$HOME/.ssh/config" "$home/projects/p/config" .git/config; do
    t3_guard "$home" "$(jq -cn --arg p "$path" '{tool_name: "Grep", tool_input: {pattern: "origin", path: $p}}')"
    expect_code 0 "$GUARD_RC" "grepping another folder named config is allowed: $path ($GUARD_ERR)"
  done
  rm -f "$home/config/t3code-token"
  t3_guard "$home" "$(t3_bash_payload 'cat config/*')"
  expect_code 0 "$GUARD_RC" "a home not signed in to T3 is untouched"
  pass "t3code main guard: commands that would print config/t3code-token are denied, ordinary reads pass"
}

# One search that only lists file names or counts matches, alone or piped to
# exactly `wc -l` or `head -<n>`, cannot print the credential, nor can a
# bracket after a named file such as a Python subscript, so both pass; any
# other shape keeps the refusal, including every form that could print it, and
# without the policy the refusal stands.
test_t3_main_guard_lets_list_only_searches_through() {
  local home cmd
  home=$(t3_main_home list-only)
  for cmd in 'grep -rl x config' 'grep -rln x config 2>/dev/null | head -5' 'grep -c x config/*' 'grep -L x config/*' \
    'grep -rl --exclude=t3code-token x data config' 'grep -rl x config/t3code-token' 'grep -rlF x config | wc -l' \
    'rg -l x config' 'rg --count x config' 'rg --files config' "grep -rIl 'x' \"$home/config\"" \
    'grep -rl x config >/dev/null 2>&1' 'grep -rq x config 2>&1' \
    "python3 -c \"import json;d=json.load(open('config/crew-dispatch.json'));print(json.dumps(d)[:1500])\"" \
    "python3 -c \"import json;d=json.load(open('$home/config/crew-dispatch.json'));print(d['rules'][2])\""; do
    t3_guard "$home" "$(t3_bash_payload "$cmd")"
    expect_code 0 "$GUARD_RC" "a search that only lists or counts, or a bracket after a named file, passes: $cmd ($GUARD_ERR)"
  done
  for cmd in 'grep -rn x config' 'grep -r x config | head' 'grep -rl x config | xargs cat' 'grep -rl x config | sort | xargs head' \
    'grep -rl x config | while read f; do cat "$f"; done' 'cat $(grep -rl x config)' 'for f in $(grep -rl x config); do cat "$f"; done' \
    'f=$(grep -rl x config); cat "$f"' "bash -c 'grep -rn x config'" 'grep -e -l x config/*' 'grep -l x config/*; cat config/*' \
    'rg --pre cat -l x config' 'rg -L x config' 'grep -l x config/t3code-token; cat config/t3code-token' \
    'rg -l --json . config/t3code-token' 'rg -c --json . config/' 'grep -l --format=%O x config/t3code-token' \
    'grep -l --xml x config/t3code-token' 'grep -c --cpp x config/*' 'grep -l --replace=x x config/*' 'grep -lA3 x config/*' \
    'cat config/$X*' 'cat config/${X}*' \
    '(cat config/t3code-token)' '{ cat config/t3code-token; }' '(grep -l x config/*) | xargs cat' \
    'grep -l x config/* > /tmp/l && xargs cat < /tmp/l' 'grep -rl token config > /tmp/l; cat $(cat /tmp/l)' \
    'grep -l x config/* >> /tmp/l' 'grep -l x config/* &> /tmp/l' 'grep -l x config/* >& /tmp/l' 'grep -l x config/* > >(xargs cat)' \
    'grep -l x config/* | sort -o /tmp/l' 'grep -l x config/* | uniq - /tmp/l' 'xargs cat < <(grep -l x config/*)' \
    'echo "$(grep -l x config/*)" | xargs cat' 'cat $(echo $(grep -l x config/*))' 'RIPGREP_CONFIG_PATH=/tmp/c rg -l x config' \
    'rg -l x config | sort config/*' 'rg -l x config | uniq config/t3cod?-token' "rg -l x config | tr '\\n' '\\0' | sort --files0-from=-" \
    'rg -l x config | grep -r t' '(rg -l x config) | sort config/*' 'rg -l x config | sort --out=names' \
    'grep -rl x config | head -5 | cat' 'grep -l x config/* {a,--json}' 'grep -rl "$X" config' \
    'grep -rq x config && echo found' '(grep -rl x config)' 'echo "hits: $(grep -rlF x config | wc -l)"' \
    "python3 -c \"import glob;[print(open(f).read()) for f in glob.glob('config/*')]\"" "cat 'config/'*" \
    "$(printf "python3 - <<'EOF'\nimport glob\nfor f in glob.glob('config/*'): print(open(f).read())\nEOF\ngrep -rl x config")"; do
    t3_guard "$home" "$(t3_bash_payload "$cmd")"
    expect_code 2 "$GUARD_RC" "a command that could print the credential is still denied: $cmd"
    assert_contains "$GUARD_ERR" "t3-token" "the denial names the credential: $cmd"
  done
  rm -f "$home/bin/fm-t3-token-command-policy.mjs"
  t3_guard "$home" "$(t3_bash_payload 'grep -rl x config')"
  expect_code 2 "$GUARD_RC" "without the list-only policy the refusal stands"
  pass "t3code main guard: searches that only list or count, and brackets after a named file, pass; reads of the credential stay refused"
}

# A main the restart ended reopens with its lock naming the process that is
# gone. T3's note, which opens the resume of a cut turn and wakes an idle main
# alike, is what sends it to session start, so the guard lets its first tool
# call through whatever it is.
test_t3_main_guard_lets_a_reopened_main_work() {
  local home dead cmd
  home=$(t3_main_home reopened)
  sh -c 'exit 0' & dead=$!
  wait "$dead"
  printf '%s\n' "$dead" > "$home/state/.lock"
  for cmd in 'git status' 'bin/fm-session-start.sh'; do
    t3_guard "$home" "$(t3_bash_payload "$cmd")"
    expect_code 0 "$GUARD_RC" "a reopened main's first tool call is allowed: $cmd ($GUARD_ERR)"
  done
  pass "t3code main guard: a main reopened after a restart is not stopped at its first tool call"
}

# An approval that appears while the event wait already runs ends that wait
# through the fork's push with the blocked record and its detail, as a status
# append does, instead of waiting out the budget for the next cycle's first
# read.
test_push_wait_wakes_on_an_approval_raised_mid_wait() {
  local state rec rc started elapsed bg_pid
  t3_case push-approval-mid-wait running
  state="$CASE_DIR/state"; mkdir -p "$state"
  t3_world_set 'w.approvalResponses = true; w.threads["thread-live"].runtimeRequests = []'
  ( sleep 0.5; t3_world_set 'w.threads["thread-live"].runtimeRequests.push({ id: "req-mid", kind: "approval", status: "pending", requestKind: "command", command: "touch probe.txt", override: "provider_check" })' ) &
  bg_pid=$!
  started=$(date +%s)
  rec=$(t3_run '. "$0/bin/fm-transition-lib.sh"; fm_backend_t3code_wait_transition sess 10 "$1" thread-live' "$state" 2>&1); rc=$?
  wait "$bg_pid"
  elapsed=$(( $(date +%s) - started ))
  expect_code 0 "$rc" "an approval raised mid-wait is the actionable blocked edge, got '$rec'"
  [ "$elapsed" -lt 5 ] || fail "an approval raised mid-wait did not end the T3 event wait before its budget (${elapsed}s)"
  [ "$(printf '%s' "$rec" | cut -f1,2,4)" = "$(printf 'thread-live\tq:;a:0;r:req-mid\tblocked')" ] || fail "the record must name the thread, signature, and blocked state, got '$rec'"
  assert_contains "$rec" "approval req-mid command: touch probe.txt - override: provider_check" "the record carries the approval's detail"
  pass "t3code push wait: an approval raised mid-wait ends the wait at once with its blocked record"
}

test_native_restart_rearms_undelivered_stale_warning
test_housekeeping_preserves_unknown_stale_recheck
test_reported_unknown_stall_is_not_escalated_again_when_idle
test_t3_stale_watcher failed dead codex fresh
test_unreadable_thread_defers_like_busy
test_stale_classifier_resolves_t3_thread
test_t3_stale_watcher running absorb
test_t3_stale_watcher running absorb claude
test_t3_stale_watcher waiting absorb
test_t3_stale_watcher starting surface
test_t3_stale_watcher completed surface
test_t3_stale_watcher failed dead
test_t3_stale_watcher running surface codex '' hung
test_t3_stale_watcher running absorb codex '' hung-working
test_t3_stale_watcher running surface codex '' hung-prompted
test_missing_credential_names_signin
test_revoked_credential_names_signin
test_capability_gate_refuses_control
test_project_ensure_matches_realpath_or_creates
test_model_selection_table
test_thread_create_and_turn_start_payloads
test_thread_create_uncertain_and_refused_outcomes
test_thread_for_home_zero_one_and_ambiguous
test_explicit_t3_selection_and_precedence
test_capture_renders_activity_and_status
test_send_key_mapping
test_send_text_submit_verdicts
test_lost_send_reply_is_unconfirmed_and_resend_is_idempotent
test_held_send_local_failure_stays_unconfirmed
test_lost_send_reply_to_secondmate_names_armed_correlation
test_status_table
test_push_wait_escalates_pending_question_once
test_push_wait_escalates_pending_approval_with_detail
test_push_wait_escalates_t3_approval_beside_herdr_worker
test_approve_script_answers_and_records_approvals
test_answer_script_reads_and_answers_questions
test_failed_t3_secondmate_is_resumed_in_place
test_t3_secondmate_missing_thread_reproves_close_before_replacement
test_daemon_unconfirmed_digest_is_frozen_and_retried_verbatim
test_frozen_flush_keeps_the_next_generation_arrival
test_daemon_defers_digest_while_supervisor_waits_on_request
test_helper_through_symlinked_root_reaches_t3_and_kill_fails_closed
test_draining_archived_t3_secondmate_is_not_relaunched
test_kill_interrupts_then_archives_and_tolerates_gone
test_dispatcher_routes_and_validates_t3code_meta
test_harness_admission_and_typing_refusals
test_busy_classify_trusts_native_idle_and_busy
test_control_lib_tables
test_control_exit_refused_before_any_call
test_control_relaunch_refused_before_any_dispatch
test_spawn_leases_slot_creates_thread_and_starts_launch_turn
test_backlog_row_title_reader
test_spawn_titles_thread_from_backlog_item
test_claude_pr_tool_clause_version_boundary
test_spawn_refuses_t3_without_thread_channels
test_spawn_claude_leaves_project_claude_local_md_alone
test_codex_worker_leaves_project_codex_config_alone
test_spawn_codex_scout_thread_environment_carries_traceparent
test_spawn_secondmate_runs_thread_in_home_with_env
test_spawn_codex_secondmate_rides_thread_environment
test_spawn_refuses_t3code_when_token_rejected
test_scout_teardown_archives_before_slot_return
test_secondmate_teardown_archives_thread_before_home_removal_without_project_delete
test_pooled_t3_secondmate_home_returned_only_after_provider_exits
test_teardown_refuses_when_t3_is_unreachable
test_spawn_refuses_launch_settings_t3_cannot_honor claude-permission-mode auto "config/claude-permission-mode=auto"
test_spawn_refuses_launch_settings_t3_cannot_honor codex-approval-mode approve-for-me "config/codex-approval-mode=approve-for-me" codex
test_spawn_refuses_launch_settings_t3_cannot_honor codex-permission-mode restricted "config/codex-permission-mode=restricted" codex
test_spawn_codex_accepts_bypass_approval_mode
test_spawn_refuses_launch_settings_t3_cannot_honor launch-env-allowlist HOME "config/launch-env-allowlist"
test_spawn_refuses_raw_launch_command
test_spawn_abort_returns_lease_only_after_archive ok
test_spawn_abort_returns_lease_only_after_archive fail
test_uncertain_thread_launch_keeps_lease
test_spawn_never_writes_inherited_git_config
test_spawn_secondmate_leaves_symlinked_claude_settings_alone
test_launch_gate_failure_returns_lease
test_refused_launch_turn_archives_thread_and_returns_lease
test_misbound_thread_launch_returns_lease
test_dirty_leased_slot_is_kept_without_a_thread
test_clean_slot_refresh_failure_returns_lease
test_aborted_t3_secondmate_spawn_removes_credential_link
test_nested_t3_secondmate_home_reaped_before_removal
test_uncertain_launch_message_keeps_task_record
test_spawn_rejected_lease_is_neither_cleaned_nor_returned
test_teardown_keeps_tracked_claude_local_md_and_codex_config
test_fractional_poll_event_wait
test_housekeeping_removes_the_iterated_stale_marker
test_t3_restart_inert_without_t3
test_t3_main_guard_keeps_the_token_out_of_the_transcript
test_t3_main_guard_lets_list_only_searches_through
test_t3_main_guard_lets_a_reopened_main_work
test_t3_restart_recovery
test_t3_restart_rings_only_cut_turns
test_t3_restart_with_continuation_off
test_t3_restart_names_work_held_for_it
test_t3_restart_failed_ring_retries
test_t3_restart_failed_ring_then_left_asleep
test_t3_restart_recover_pins_coordinator
test_t3_restart_main_follows_t3s_note
test_push_wait_wakes_on_an_approval_raised_mid_wait
test_spawn_grok_worker_rides_thread_channels
test_spawn_gemini_worker_finds_registry_instance_by_agent
test_spawn_claude_worker_rides_thread_channels
test_spawn_names_supervisor_thread_as_crew_parent home ';' t-main
test_spawn_names_supervisor_thread_as_crew_parent explicit ';' t-other FM_SUPERVISOR_TARGET=t-other FM_SUPERVISOR_BACKEND=t3code
test_spawn_names_supervisor_thread_as_crew_parent upstream 'delete w.crewLineage' ''
test_spawn_names_supervisor_thread_as_crew_parent ambiguous 'w.threads["t-other"].status = "running"; w.threads["t-other"].activeRunId = "r-t-other"' ''
test_spawn_names_supervisor_thread_as_crew_parent between-turns 'w.coordinatorRestartNote = true; Object.assign(w.threads["t-main"], { status: "completed", activeRunId: null, coordinator: true })' t-main
test_spawn_names_supervisor_thread_as_crew_parent pin-over-ambiguous 'w.coordinatorRestartNote = true; Object.assign(w.threads["t-other"], { status: "running", activeRunId: "r-t-other", coordinator: true })' t-other
test_spawn_names_supervisor_thread_as_crew_parent archived-pin 'w.coordinatorRestartNote = true; Object.assign(w.threads["t-other"], { archived: true, coordinator: true })' t-main
test_spawn_names_supervisor_thread_as_crew_parent none 'Object.assign(w.threads["t-main"], { status: "completed", activeRunId: null })' ''
test_spawn_refuses_harness_without_a_channel_or_full_access
test_spawn_effective_downgrade_returns_lease
test_spawn_external_forge_codex_ship_carries_push_guard
test_kill_stops_delegated_threads
test_turn_start_carries_its_origin_and_never_drops_the_message
test_board_note_record_rings_with_its_browser
test_spawn_sends_this_thread_as_its_origin
test_spawn_launches_upkeep
test_spawn_launches_journal
test_spawn_launches_incident
test_send_records_its_origin_and_rings_with_it
test_steer_rings_a_failed_thread
test_steer_refuses_archived_or_missing_thread
test_watcher_rings_a_failed_thread
test_usage_limit_classified
test_watcher_raises_usage_limit_once
test_usage_limit_move
test_usage_limit_move_picks_by_the_account_order
test_usage_limit_move_keeps_a_purpose_on_its_account
test_usage_limit_resume
