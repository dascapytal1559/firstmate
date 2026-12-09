#!/usr/bin/env bash
# Behavioral coverage for the visible startup-memory budget, its safe parser,
# accounting command, primary-to-secondmate convergence, and exact reread bytes.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}
TMP_ROOT=$(fm_test_tmproot fm-startup-memory-budget)
BUDGET="$ROOT/bin/fm-startup-memory-budget.sh"
BOOTSTRAP="$ROOT/bin/fm-bootstrap.sh"
CONFIG_PUSH="$ROOT/bin/fm-config-push.sh"

make_fake_toolchain() {
  local dir=$1 fakebin
  fakebin=$(fm_fakebin "$dir")
  fm_fake_exit0 "$fakebin" node chrome-devtools-axi
  fm_fake_version_tool "$fakebin" lavish-axi FM_FAKE_LAVISH_AXI_VERSION 0.1.80
  cat > "$fakebin/gh-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' '0.1.29'
fi
exit 0
SH
  cat > "$fakebin/quota-axi" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' 'quota-axi 0.1.51 (fake)'
fi
exit 0
SH
  cat > "$fakebin/gh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  cat > "$fakebin/treehouse" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' "${FM_FAKE_TREEHOUSE_VERSION:-treehouse version v3.1.8 (fake)}"
  exit 0
fi
if [ "${1:-}" = get ] && [ "${2:-}" = --help ]; then
  printf '%s\n' 'Usage: treehouse get [--lease] [--root <dir>]'
fi
SH
  cat > "$fakebin/no-mistakes" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then
  printf '%s\n' 'no-mistakes version v1.46.0 (fake)'
fi
SH
  cat > "$fakebin/tasks-axi" <<'SH'
#!/usr/bin/env bash
case "${1:-}:${2:-}" in
  --version:*) printf '%s\n' '0.2.6' ;;
  update:--help) printf '%s\n' '--archive-body' ;;
  mv:--help) printf '%s\n' 'usage: tasks-axi mv <id> [<id>...]' ;;
esac
SH
  cat > "$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
[ -z "${FM_FAKE_TMUX_LOG:-}" ] || printf '%s\n' "$*" >> "$FM_FAKE_TMUX_LOG"
case "$*" in
  *display-message*'#{pane_current_command}'*) printf '%s\n' codex ;;
  *display-message*'#{pane_id}'*) printf '%s\n' '%1' ;;
  *display-message*'#{cursor_y}'*) printf '%s\n' 0 ;;
  *list-windows*) printf '%s\n' fm-sm ;;
  *capture-pane*) printf '❯\n' ;;
esac
exit 0
SH
  chmod +x "$fakebin"/*
  printf '%s\n' "$fakebin"
}

new_bootstrap_world() {
  local name=$1 world root home
  world="$TMP_ROOT/$name"
  root="$world/root"
  home="$world/home"
  mkdir -p "$home/config" "$home/data" "$home/state" "$root/bin"
  git init -q -b main "$root"
  printf '%s\n' 'config/' > "$root/.gitignore"
  printf '%s\n' '# Firstmate test root' > "$root/AGENTS.md"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$root/bin/placeholder.sh"
  chmod +x "$root/bin/placeholder.sh"
  git -C "$root" add -A
  git -C "$root" -c user.name=fmtest -c user.email=fmtest@example.invalid commit -qm initial
  printf '%s|%s\n' "$root" "$home"
}

run_bootstrap() {
  local root=$1 home=$2 fakebin=$3
  PATH="$fakebin:$BASE_PATH" FM_BACKEND=tmux FM_HOME="$home" FM_ROOT_OVERRIDE="$root" \
    "$BOOTSTRAP"
}

test_primary_bootstrap_materializes_visible_default() {
  local rec root home fakebin out second
  rec=$(new_bootstrap_world materialize)
  root=${rec%%|*}
  home=${rec#*|}
  fakebin=$(make_fake_toolchain "$TMP_ROOT/materialize")

  out=$(run_bootstrap "$root" "$home" "$fakebin")
  [ -z "$out" ] || fail "default materialization should stay quiet, got: $out"
  [ "$(<"$home/config/startup-memory-budget")" = 7500 ] \
    || fail "bootstrap did not materialize the visible 7500 default"
  [ "$(FM_HOME="$home" "$BUDGET" read)" = 7500 ] \
    || fail "read command did not expose the generated default"

  printf '321\n' > "$home/config/startup-memory-budget"
  run_bootstrap "$root" "$home" "$fakebin" >/dev/null
  [ "$(<"$home/config/startup-memory-budget")" = 321 ] \
    || fail "bootstrap replaced a valid captain-selected budget"

  second="$TMP_ROOT/materialize/secondmate"
  mkdir -p "$second/config" "$second/data" "$second/state"
  printf '%s\n' sm > "$second/.fm-secondmate-home"
  run_bootstrap "$root" "$second" "$fakebin" >/dev/null
  [ ! -e "$second/config/startup-memory-budget" ] \
    || fail "secondmate bootstrap created an independent budget instead of awaiting inheritance"
  pass "primary bootstrap materializes only the visible default and preserves valid captain choices"
}

expect_rejected_read() {
  local home=$1 expected=$2 out rc
  set +e
  out=$(FM_HOME="$home" "$BUDGET" read 2>&1)
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "unsafe budget unexpectedly parsed: $expected"
  assert_contains "$out" "$expected" "unsafe budget rejection was not specific"
}

test_safe_parser_rejects_ambiguous_and_unsafe_values() {
  local home outside
  home="$TMP_ROOT/parser-home"
  mkdir -p "$home/config" "$home/data"
  printf '42\n' > "$home/config/startup-memory-budget"
  [ "$(FM_HOME="$home" "$BUDGET" read)" = 42 ] || fail "valid positive decimal budget was rejected"

  printf '0\n' > "$home/config/startup-memory-budget"
  expect_rejected_read "$home" 'value must be one positive decimal integer'
  printf '42\nextra\n' > "$home/config/startup-memory-budget"
  expect_rejected_read "$home" 'value must be one positive decimal integer'
  printf '+42\n' > "$home/config/startup-memory-budget"
  expect_rejected_read "$home" 'value must be one positive decimal integer'

  outside="$TMP_ROOT/parser-outside"
  printf '77\n' > "$outside"
  rm -f "$home/config/startup-memory-budget"
  ln -s "$outside" "$home/config/startup-memory-budget"
  expect_rejected_read "$home" 'file is symlinked'
  [ "$(<"$outside")" = 77 ] || fail "symlink rejection changed its external target"

  rm -f "$home/config/startup-memory-budget"
  ln "$outside" "$home/config/startup-memory-budget"
  expect_rejected_read "$home" 'file is hardlinked'
  [ "$(<"$outside")" = 77 ] || fail "hardlink rejection changed its external source"

  rm -f "$home/config/startup-memory-budget"
  rm -rf "$home/config"
  ln -s "$TMP_ROOT/parser-config-target" "$home/config"
  mkdir -p "$TMP_ROOT/parser-config-target"
  printf '88\n' > "$TMP_ROOT/parser-config-target/startup-memory-budget"
  expect_rejected_read "$home" 'config directory is symlinked'
  pass "budget parser accepts one exact positive value and rejects malformed or unsafe inputs"
}

test_budget_accounting_reports_every_printed_file_and_safe_failure() {
  local home out rc outside
  home="$TMP_ROOT/accounting-home"
  mkdir -p "$home/config" "$home/data"
  printf '10\n' > "$home/config/startup-memory-budget"
  printf 'abc\n' > "$home/data/captain.md"
  printf 'abcdef\n' > "$home/data/captain-shared.md"

  out=$(FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$BUDGET" report)
  assert_contains "$out" 'estimator=ceil(UTF-8 bytes / 3) conservative-local-estimate' \
    "report did not name the stable estimator"
  assert_contains "$out" 'file=data/captain.md bytes=4 estimated_tokens=2 status=present' \
    "report did not account for captain memory"
  assert_contains "$out" 'file=data/captain-shared.md bytes=7 estimated_tokens=3 status=present' \
    "report did not account for shared memory"
  assert_contains "$out" 'file=data/learnings.md bytes=0 estimated_tokens=0 status=absent' \
    "report did not account for absent learnings"
  assert_contains "$out" 'file=preferences/crew.md bytes=0 estimated_tokens=0 status=absent' \
    "report did not account for an absent shared preference file"
  assert_contains "$out" 'total_estimated_tokens=5' "report total was not the sum of the printed files"
  assert_contains "$out" 'budget_status=within-budget' "report did not classify the initial total"

  # The shared preferences session start prints count too.
  mkdir -p "$home/preferences"
  printf 'abcdefghijk\n' > "$home/preferences/crew.md"
  printf 'ab\n' > "$home/preferences/firstmate.md"
  printf 'not printed at session start\n' > "$home/preferences/workers-howto.md"
  out=$(FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$BUDGET" report)
  assert_contains "$out" 'file=preferences/crew.md bytes=12 estimated_tokens=4 status=present' \
    "report did not account for preferences/crew.md"
  assert_contains "$out" 'file=preferences/firstmate.md bytes=3 estimated_tokens=1 status=present' \
    "report did not account for preferences/firstmate.md"
  assert_not_contains "$out" 'workers-howto' "a preference file session start does not print must not count"
  assert_contains "$out" 'total_estimated_tokens=10' "report total did not add the printed preference files"
  rm -rf "$home/preferences"

  printf 'abcdefabcdefabcdefabcdef\n' > "$home/data/learnings.md"
  out=$(FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$BUDGET" report)
  assert_contains "$out" 'budget_status=over-budget' "report did not surface an over-budget total"

  outside="$TMP_ROOT/accounting-outside"
  printf 'outside\n' > "$outside"
  rm -f "$home/data/captain.md"
  ln -s "$outside" "$home/data/captain.md"
  set +e
  out=$(FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$BUDGET" report 2>&1)
  rc=$?
  set -e
  expect_code 2 "$rc" "unsafe memory input should fail the accounting command"
  assert_contains "$out" 'memory file is not an ordinary regular file' \
    "accounting failure did not identify the unsafe memory file"
  [ "$(<"$outside")" = outside ] || fail "accounting failure changed a symlink target"
  pass "budget accounting sums every printed startup memory file and reports safe failures"
}

new_propagation_world() {
  local world=$1 root="$1/root" home="$1/home" sm="$1/sm" head
  mkdir -p "$home/config" "$home/data" "$home/state" "$root/bin"
  touch "$home/state/.last-watcher-beat"
  git init -q -b main "$root"
  printf '%s\n' 'config/' > "$root/.gitignore"
  printf '%s\n' '# Firstmate test root' > "$root/AGENTS.md"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$root/bin/placeholder.sh"
  chmod +x "$root/bin/placeholder.sh"
  git -C "$root" add -A
  git -C "$root" -c user.name=fmtest -c user.email=fmtest@example.invalid commit -qm initial
  head=$(git -C "$root" rev-parse HEAD)
  git -C "$root" worktree add -q --detach "$sm" "$head"
  printf '%s\n' sm > "$sm/.fm-secondmate-home"
  mkdir -p "$sm/config" "$sm/data" "$sm/state" "$sm/projects"
  {
    printf 'window=firstmate:fm-sm\n'
    printf 'kind=secondmate\n'
    printf 'harness=codex\n'
    printf 'home=%s\n' "$sm"
  } > "$home/state/sm.meta"
  printf '%s|%s|%s\n' "$root" "$home" "$sm"
}

latest_reread_instruction() {
  local home=$1 state path latest=
  state=$(cd "$home/state" && pwd -P) || return 1
  for path in "$state"/.fm-inherited-config-reread.*; do
    case "$path" in *.pending) continue ;; esac
    [ -f "$path" ] && [ ! -L "$path" ] || continue
    latest=$path
  done
  [ -n "$latest" ] || return 1
  printf '%s\n' "$latest"
}

inbox_record_body() {  # <record>
  bash -c '. "$1"; fm_task_inbox_body "$2"' _ "$ROOT/bin/fm-task-inbox-lib.sh" "$1"
}

run_config_push() {
  local root=$1 home=$2 fakebin=$3 log=$4
  PATH="$fakebin:$BASE_PATH" FM_HOME="$home" FM_ROOT_OVERRIDE="$root" FM_SEND_SETTLE=0 \
    FM_FAKE_TMUX_LOG="$log" "$CONFIG_PUSH"
}

test_primary_budget_converges_with_exact_reread_and_safe_failures() {
  local world="$TMP_ROOT/propagation" rec root home sm fakebin log out rc instruction expected outside
  mkdir -p "$world"
  rec=$(new_propagation_world "$world")
  root=${rec%%|*}
  rec=${rec#*|}
  home=${rec%%|*}
  sm=${rec#*|}
  fakebin=$(make_fake_toolchain "$world")
  log="$world/tmux.log"

  printf '321\n' > "$home/config/startup-memory-budget"
  out=$(run_config_push "$root" "$home" "$fakebin" "$log")
  assert_contains "$out" 'startup-memory-budget: pushed' \
    "config push did not report the new budget as inherited"
  [ "$(<"$sm/config/startup-memory-budget")" = 321 ] \
    || fail "secondmate did not receive the primary budget bytes"
  instruction=$(latest_reread_instruction "$sm") || fail "budget propagation did not publish a reread instruction"
  expected=$(printf '%s\n\n%s\n%s\n321\n%s' \
    'These inherited config files changed. Re-read and apply their exact contents at every future intake. They are defaults/rules and do not remove your judgment to choose differently when warranted.' \
    'config/startup-memory-budget' \
    '-----BEGIN config/startup-memory-budget-----' \
    '-----END config/startup-memory-budget-----')
  [ "$(<"$instruction")" = "$expected" ] \
    || fail "budget reread payload was not the exact destination bytes"
  assert_contains "$(inbox_record_body "$home/state/sm.inbox/001.msg")" "CONFIG_REREAD: $instruction" \
    "budget propagation did not enqueue the pointer to its exact reread generation"
  assert_contains "$(<"$log")" "Firstmate instruction waiting: list " \
    "budget propagation did not ring the durable inbox doorbell"
  assert_contains "$(<"$log")" "'sm.inbox' steering inbox" \
    "budget propagation doorbell did not identify the durable inbox"

  outside="$world/unsafe-budget"
  printf '555\n' > "$outside"
  rm -f "$sm/config/startup-memory-budget"
  ln "$outside" "$sm/config/startup-memory-budget"
  set +e
  out=$(run_config_push "$root" "$home" "$fakebin" "$log" 2>&1)
  rc=$?
  set -e
  expect_code 1 "$rc" "unsafe inherited destination should stop propagation"
  assert_contains "$out" 'startup-memory-budget: error - unsafe or invalid destination: file is hardlinked' \
    "unsafe inherited destination did not produce a concrete propagation error"
  [ "$(<"$outside")" = 555 ] || fail "unsafe destination handling changed its hardlinked source"
  rm -f "$sm/config/startup-memory-budget"
  run_config_push "$root" "$home" "$fakebin" "$log" >/dev/null
  [ "$(<"$sm/config/startup-memory-budget")" = 321 ] \
    || fail "safe retry did not restore the converged primary budget"

  rm -f "$home/config/startup-memory-budget"
  out=$(run_config_push "$root" "$home" "$fakebin" "$log")
  assert_contains "$out" 'startup-memory-budget: pushed - mirrored primary absence' \
    "primary absence was not reported as a converging removal"
  [ ! -e "$sm/config/startup-memory-budget" ] \
    || fail "primary absence did not remove the inherited budget"
  instruction=$(latest_reread_instruction "$sm") || fail "budget absence did not publish a reread instruction"
  assert_contains "$(<"$instruction")" $'-----BEGIN config/startup-memory-budget-----\nABSENT\n-----END config/startup-memory-budget-----' \
    "budget absence reread did not use the explicit ABSENT payload"

  rm -f "$sm/config/startup-memory-budget"
  printf '555\n' > "$outside"
  ln -s "$outside" "$home/config/startup-memory-budget"
  set +e
  out=$(run_config_push "$root" "$home" "$fakebin" "$log" 2>&1)
  rc=$?
  set -e
  expect_code 1 "$rc" "unsafe primary budget should stop propagation"
  assert_contains "$out" 'startup-memory-budget: error - unsafe or invalid primary source: file is symlinked' \
    "unsafe primary budget did not produce a concrete propagation error"
  [ ! -e "$sm/config/startup-memory-budget" ] \
    || fail "unsafe primary budget changed the converged secondmate copy"
  [ "$(<"$outside")" = 555 ] || fail "unsafe primary budget handling changed its symlink target"
  pass "budget propagation converges through config push with exact rereads, absence, and safe rejection"
}

# Each startup channel is measured against its own ceiling, from a code root of
# its own (FM_ROOT_OVERRIDE), so the real repository's files never move.
test_channels_measure_each_startup_channel_against_its_ceiling() {
  local root="$TMP_ROOT/channels" out rc
  mkdir -p "$root/data" "$root/docs"
  awk 'BEGIN { for (i = 0; i < 400; i++) printf "contract line %04d padding padding pad\n", i }' > "$root/AGENTS.md"
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels) || fail "a contract within its ceiling should pass: $out"
  assert_contains "$out" "channel=contract file=AGENTS.md bytes=$(wc -c < "$root/AGENTS.md" | tr -d ' ') ceiling_bytes=32000 status=within" \
    "the contract was not measured in bytes"
  assert_contains "$out" "channel=always-loaded file=CLAUDE.local.md chars=0 ceiling_chars=22000 status=absent" \
    "a home without CLAUDE.local.md was not reported absent"
  assert_contains "$out" "channel=startup-summary target_chars=6000 ceiling_chars=9000 status=not-measured" \
    "an unmeasured summary was not said to be one"

  awk 'BEGIN { for (i = 0; i < 100; i++) printf "r" }' > "$root/data/captain.md"
  printf 'rules\n' > "$root/docs/core.md"
  printf '# local\n@data/captain.md\n@docs/core.md\n' > "$root/CLAUDE.local.md"
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels) || fail "imports within the ceiling should pass: $out"
  assert_contains "$out" "channel=always-loaded file=CLAUDE.local.md chars=145 ceiling_chars=22000 status=within" \
    "the always-loaded channel did not count CLAUDE.local.md and its imports"
  assert_contains "$out" "import=data/captain.md chars=100" "an import was not counted"
  assert_contains "$out" "import=docs/core.md chars=6" "an import was not listed"
  # A two-byte character counts once where a UTF-8 locale exists, and never
  # more than its bytes where none does.
  printf 'é%.0s' $(seq 1 100) > "$root/data/captain.md"
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels | sed -n 's/^import=data\/captain.md chars=//p')
  [ -n "$out" ] && [ "$out" -ge 100 ] && [ "$out" -le 200 ] || fail "100 two-byte characters measured as '$out'"

  printf '@data/absent.md\n' >> "$root/CLAUDE.local.md"
  set +e
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels)
  rc=$?
  set -e
  expect_code 1 "$rc" "a missing import should fail the channels check"
  assert_contains "$out" "import=data/absent.md missing" "a missing import was not named"

  printf '# local\n@data/captain.md\n' > "$root/CLAUDE.local.md"
  awk 'BEGIN { for (i = 0; i < 1000; i++) printf "standing rule %04d padding padding\n", i }' > "$root/data/captain.md"
  set +e
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels)
  rc=$?
  set -e
  expect_code 1 "$rc" "rule files over 22,000 characters should fail"
  assert_contains "$out" "ceiling_chars=22000 status=over" "rule files over their ceiling were not reported over"

  rm -f "$root/CLAUDE.local.md"
  # Per brief: the two tracked preference files and the home's brief include.
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels) || fail "a home with no brief text should pass: $out"
  assert_contains "$out" "channel=per-brief chars=0 ceiling_chars=18000 status=within" "an empty brief channel was not reported"
  mkdir -p "$root/preferences" "$root/config"
  awk 'BEGIN { for (i = 0; i < 300; i++) printf "c" }' > "$root/preferences/crew.md"
  awk 'BEGIN { for (i = 0; i < 200; i++) printf "w" }' > "$root/preferences/workers-howto.md"
  awk 'BEGIN { for (i = 0; i < 100; i++) printf "b" }' > "$root/config/brief-include.md"
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels) || fail "brief text within its ceiling should pass: $out"
  assert_contains "$out" "channel=per-brief chars=600 ceiling_chars=18000 status=within" "the brief channel did not add its three files"
  assert_contains "$out" "part=preferences/crew.md chars=300" "crew.md was not listed"
  assert_contains "$out" "part=preferences/workers-howto.md chars=200" "workers-howto.md was not listed"
  assert_contains "$out" "part=config/brief-include.md chars=100" "the home's brief include was not listed"
  awk 'BEGIN { for (i = 0; i < 17500; i++) printf "b" }' > "$root/config/brief-include.md"
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels) || fail "brief text at its ceiling should pass: $out"
  assert_contains "$out" "channel=per-brief chars=18000 ceiling_chars=18000 status=within" "brief text at its ceiling was not within"
  awk 'BEGIN { for (i = 0; i < 17501; i++) printf "b" }' > "$root/config/brief-include.md"
  set +e
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels)
  rc=$?
  set -e
  expect_code 1 "$rc" "brief text over 18,000 characters should fail"
  assert_contains "$out" "channel=per-brief chars=18001 ceiling_chars=18000 status=over" "brief text over its ceiling was not reported over"
  rm -rf "$root/preferences" "$root/config"

  awk 'BEGIN { for (i = 0; i < 7000; i++) printf "x" }' > "$root/summary.txt"
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels --summary "$root/summary.txt") \
    || fail "a summary over its target but within its ceiling should pass: $out"
  assert_contains "$out" "channel=startup-summary chars=7000 target_chars=6000 ceiling_chars=9000 status=over-target" \
    "a summary above its target was not flagged"
  set +e
  out=$(awk 'BEGIN { for (i = 0; i < 9001; i++) printf "x" }' | FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels --summary -)
  rc=$?
  set -e
  expect_code 1 "$rc" "a summary over 9,000 characters should fail"
  assert_contains "$out" "chars=9001 target_chars=6000 ceiling_chars=9000 status=over" "an oversized summary was not reported over"

  awk 'BEGIN { for (i = 0; i < 32001; i++) printf "x" }' > "$root/AGENTS.md"
  set +e
  out=$(FM_ROOT_OVERRIDE="$root" FM_HOME="$root" "$BUDGET" channels)
  rc=$?
  set -e
  expect_code 1 "$rc" "a contract over 32,000 bytes should fail"
  assert_contains "$out" "channel=contract file=AGENTS.md bytes=32001 ceiling_bytes=32000 status=over" \
    "a contract over its ceiling was not reported over"
  pass "channels: the contract, the always-loaded rules, the per-brief text and a summary are each measured against their own ceiling"
}

# The tracked contract itself must stay under Codex's cut (project_doc_max_bytes,
# 32,768 bytes by default), with room to spare: a contract that grows past
# 32,000 bytes fails here before a session ever loses its tail.
test_the_contract_stays_under_its_ceiling() {
  local out
  out=$("$BUDGET" channels | grep '^channel=contract ') || true
  case "$out" in
    *status=within) pass "AGENTS.md is within its 32,000-byte ceiling ($out)" ;;
    *) fail "AGENTS.md is over its 32,000-byte ceiling: move conditional detail to the skill that loads at its moment ($out)" ;;
  esac
}

# In a secondmate home data/captain-shared.md and the shared preference files
# are primary-owned and read-only, so the report marks an overrun they cause
# together as theirs; ceil(bytes / 3) per file gives 3 + 4 = 7 tokens over a
# budget of 5, though neither file alone exceeds it.
test_secondmate_exception_counts_every_primary_owned_file() {
  local home out
  home="$TMP_ROOT/secondmate-exception"
  mkdir -p "$home/config" "$home/data" "$home/preferences"
  printf 'sm\n' > "$home/.fm-secondmate-home"
  printf '5\n' > "$home/config/startup-memory-budget"
  printf 'abcdef\n' > "$home/data/captain-shared.md"
  printf 'abcdefghijk\n' > "$home/preferences/crew.md"
  out=$(FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$BUDGET" report)
  assert_contains "$out" 'role=secondmate' "the secondmate home was not recognised"
  assert_contains "$out" 'budget_status=over-budget' "the shared files did not put the secondmate over budget"
  assert_contains "$out" 'exception=primary-owned-shared-files-alone-exceed-budget' \
    "an overrun caused by the primary-owned files together was not marked as theirs"

  rm -f "$home/preferences/crew.md"
  printf 'abcdefghijk\n' > "$home/data/captain.md"
  out=$(FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$BUDGET" report)
  assert_contains "$out" 'budget_status=over-budget' "the secondmate's own file did not put it over budget"
  assert_not_contains "$out" 'exception=' "an overrun the secondmate's own file causes was marked as primary-owned"
  pass "a secondmate's overrun is marked primary-owned only when the shared files alone exceed the budget"
}

test_primary_bootstrap_materializes_visible_default
test_safe_parser_rejects_ambiguous_and_unsafe_values
test_secondmate_exception_counts_every_primary_owned_file
test_budget_accounting_reports_every_printed_file_and_safe_failure
test_primary_budget_converges_with_exact_reread_and_safe_failures
test_channels_measure_each_startup_channel_against_its_ceiling
test_the_contract_stays_under_its_ceiling

echo '# all fm-startup-memory-budget tests passed'
