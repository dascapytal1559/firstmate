#!/usr/bin/env bash
# Behavioral coverage for bin/fm-rule-pretool-check.sh: the skill gate that
# refuses a step once until the skill holding its rules is loaded, the three
# command habits it refuses every time, its reset and self-test, and its scope
# to a primary home.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-rule-pretool-check)
CHECK="$ROOT/bin/fm-rule-pretool-check.sh"
export NODE_NO_WARNINGS=1

# One hook call against an explicit state directory. Sets RC and OUT (stderr)
# and STDOUT.
call() {  # <state> <payload> [extra args...]
  local state=$1 payload=$2 errfile="$TMP_ROOT/err.$$"
  shift 2
  RC=0
  STDOUT=$(printf '%s' "$payload" | env -u FM_TASK_ID "$CHECK" --state-dir "$state" "$@" 2>"$errfile") || RC=$?
  OUT=$(cat "$errfile")
  rm -f "$errfile"
}

bash_payload() {  # <session> <command>
  jq -cn --arg s "$1" --arg c "$2" '{session_id:$s,tool_name:"Bash",tool_input:{command:$c}}'
}

test_gated_step_is_refused_once_until_its_skill_loads() {
  local state="$TMP_ROOT/gate"
  mkdir -p "$state"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh fix-typo')" --claude
  expect_code 2 "$RC" "a spawn with task-dispatch unloaded must be refused"
  assert_contains "$OUT" 'Load the task-dispatch skill first' "the refusal must name the skill"
  assert_equals '' "$STDOUT" "Claude mode keeps stdout empty on a refusal"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh fix-typo')" --claude
  expect_code 0 "$RC" "a deliberate retry must pass: the gate refuses once per skill per session"

  call "$state" "$(bash_payload s2 'FM_HOME=/h bin/fm-merge-local.sh fix-typo --expected-head abc1234')"
  expect_code 2 "$RC" "a landing with ship-landing unloaded must be refused"
  assert_contains "$OUT" 'ship-landing' "the landing refusal must name ship-landing"
  assert_contains "$STDOUT" '"decision":"deny"' "without --claude a Grok-shaped object is printed on stdout"
  call "$state" '{"session_id":"s2","tool_name":"Skill","tool_input":{"skill":"ship-landing"}}'
  expect_code 0 "$RC" "loading a skill is never refused"
  call "$state" "$(bash_payload s2 'bin/fm-teardown.sh fix-typo')"
  expect_code 0 "$RC" "a cleanup after ship-landing loaded must pass"

  call "$state" '{"session_id":"s3","tool_name":"Read","tool_input":{"file_path":"/home/fm/.agents/skills/task-dispatch/SKILL.md"}}'
  call "$state" "$(bash_payload s3 'bin/fm-brief.sh fix-typo')"
  expect_code 0 "$RC" "a skill opened with the Read tool counts as loaded"

  call "$state" "$(bash_payload s4 'sed -n 1,200p .agents/skills/task-dispatch/SKILL.md')"
  call "$state" "$(bash_payload s4 'bin/fm-promote.sh scout-1')"
  expect_code 0 "$RC" "a skill printed by a shell reader counts as loaded"

  call "$state" "$(bash_payload s5 'grep -n spawn .agents/skills/task-dispatch/SKILL.md')"
  call "$state" "$(bash_payload s5 'bin/fm-spawn.sh fix-typo')"
  expect_code 2 "$RC" "grepping a skill for one line does not count as loading it"
  pass "a gated step is refused once until its skill is loaded by the Skill tool, the Read tool or a shell reader"
}

test_gate_matches_what_runs_not_what_is_named() {
  local state="$TMP_ROOT/shape" cmd
  mkdir -p "$state"
  for cmd in 'echo bin/fm-spawn.sh' 'grep -n fm-teardown.sh bin/*.sh' "git log --grep 'fm-pr-merge.sh'" \
    'bin/fm-spawn.sh --help' 'bin/fm-merge-local.sh -h'; do
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 0 "$RC" "a command that only names a gated script or asks for help must pass: $cmd"
  done
  # shellcheck disable=SC2016 # single quotes intentional: these are commands under test, never expanded here
  for cmd in 'bash bin/fm-teardown.sh x' 'env FM_HOME=/h timeout 9 /abs/bin/fm-pr-check.sh x https://example.invalid/pr/1' \
    'out=$(bin/fm-pr-merge.sh x)' 'if true; then ( bin/fm-review-check.sh x u ); fi' "bash -c 'bin/fm-teardown.sh y'"; do
    rm -rf "$state/.skill-gate"
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 2 "$RC" "a gated script run through a wrapper, subshell or substitution must be gated: $cmd"
  done
  rm -rf "$state/.skill-gate"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh mate --secondmate')"
  expect_code 2 "$RC" "a second-mate launch must be gated"
  assert_contains "$OUT" 'secondmate-provisioning' "a second-mate launch needs secondmate-provisioning"
  pass "the gate follows the command actually run, through wrappers and substitutions, and never a mention"
}

test_reset_clears_every_mark() {
  local state="$TMP_ROOT/reset"
  mkdir -p "$state"
  call "$state" '{"session_id":"s1","tool_name":"Skill","tool_input":{"skill":"firstmate:task-dispatch"}}'
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh x')"
  expect_code 0 "$RC" "a plugin-prefixed skill name must mark the bare skill"
  env -u FM_TASK_ID "$CHECK" --reset --state-dir "$state" || fail "--reset failed"
  call "$state" "$(bash_payload s1 'bin/fm-spawn.sh x')"
  expect_code 2 "$RC" "after a reset (a compacted session) the gate must refuse again"
  pass "a reset clears the marks, so a compacted session is asked to load the skill again"
}

test_command_habits_are_refused_every_time() {
  local state="$TMP_ROOT/habits" cmd
  mkdir -p "$state"
  for cmd in 'bin/fm-wake-drain.sh | grep -v x' 'bin/fm-wake-drain.sh 2>&1 | head -50' 'bin/fm-wake-drain.sh | tail -1'; do
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 2 "$RC" "a filtered drain must be refused: $cmd"
    assert_contains "$OUT" 'drain-filter' "the drain refusal must carry its code"
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 2 "$RC" "a habit check refuses every time, not once: $cmd"
  done
  call "$state" "$(bash_payload s1 'bin/fm-wake-drain.sh --ack-through 9 --recovery-generation g | tail -1')"
  expect_code 0 "$RC" "the acknowledgement may be filtered"

  call "$state" '{"session_id":"s1","tool_name":"Skill","tool_input":{"skill":"ship-landing"}}'
  call "$state" "$(bash_payload s1 'bin/fm-merge-local.sh t | tail -1 && git branch -d fm/t')"
  expect_code 2 "$RC" "a guarded step piped before && must be refused"
  assert_contains "$OUT" 'guarded-pipe' "the pipe refusal must carry its code"
  for cmd in 'set -o pipefail; bin/fm-merge-local.sh t | tail -1 && git branch -d fm/t' \
    'bin/fm-merge-local.sh t && git branch -d fm/t' 'bin/fm-teardown.sh t | tail -3' \
    'bin/fm-merge-local.sh t >| /tmp/merge.log && git branch -d fm/t'; do
    call "$state" "$(bash_payload s1 "$cmd")"
    expect_code 0 "$RC" "a guarded step run alone, under pipefail, into a >| file or with no chain after its pipe must pass: $cmd"
  done
  call "$state" "$(bash_payload s1 'bin/fm-merge-local.sh t >| /tmp/merge.log | tail -1 && git branch -d fm/t')"
  expect_code 2 "$RC" "a guarded step whose >| redirection is followed by a real pipe into a chain must be refused"
  call "$state" "$(bash_payload s1 'bin/fm-wake-drain.sh >| head')"
  expect_code 0 "$RC" "a drain written to a file through >| is not a filtered drain, whatever the file is called"
  pass "a filtered drain and a guarded step piped into a chain are refused every time"
}

test_page_reader_on_x_names_the_fxtwitter_command() {
  local state="$TMP_ROOT/x"
  mkdir -p "$state"
  call "$state" '{"tool_name":"WebFetch","tool_input":{"url":"https://x.com/someone/status/1234567?s=20"}}'
  expect_code 2 "$RC" "the page reader on an x.com post must be refused"
  assert_contains "$OUT" 'curl -s https://api.fxtwitter.com/status/1234567' "the refusal must name the command with the post id"
  call "$state" '{"tool_name":"Agent","tool_input":{"subagent_type":"web-fetch","prompt":"Summarise https://twitter.com/a/article/42"}}'
  expect_code 2 "$RC" "the web-fetch helper on a twitter.com article must be refused"
  assert_contains "$OUT" 'fxtwitter.com/status/42' "the refusal must carry the article id"
  call "$state" '{"tool_name":"WebFetch","tool_input":{"url":"https://example.com/inbox.com"}}'
  expect_code 0 "$RC" "an address that only ends in x.com letters must pass"
  call "$state" '{"tool_name":"Agent","tool_input":{"subagent_type":"Explore","prompt":"look at https://x.com/a/status/1"}}'
  expect_code 0 "$RC" "other helper types are not this check's concern"
  pass "the page reader is refused on x.com and twitter.com with the fxtwitter command"
}

test_self_test_passes_and_reports_a_broken_check() {
  local out rc=0 tools tool
  out=$(env -u FM_TASK_ID "$CHECK" --self-test 2>&1) || rc=$?
  expect_code 0 "$rc" "the self-test must pass on a working check: $out"
  assert_equals '' "$out" "a passing self-test prints nothing"

  tools="$TMP_ROOT/no-node-bin"
  mkdir -p "$tools"
  for tool in bash sed tr mktemp rm mkdir jq grep head cat dirname env; do
    ln -sf "$(command -v "$tool")" "$tools/$tool"
  done
  rc=0
  out=$(env -u FM_TASK_ID PATH="$tools" "$CHECK" --self-test 2>&1) || rc=$?
  expect_code 1 "$rc" "a check that cannot run its policy must fail its self-test"
  assert_contains "$out" 'RULE_CHECK: self-test failed' "the failure must print one RULE_CHECK line"
  assert_contains "$out" 'load task-dispatch before a brief' "the failure must say which skills to load by hand"
  pass "the self-test is silent on a working check and loud when the check would let everything through"
}

test_acts_only_in_a_primary_home() {
  local home="$TMP_ROOT/primary" rc payload wt
  fm_git_init_commit "$home"
  mkdir -p "$home/bin" "$home/state"
  printf '# fixture\n' > "$home/AGENTS.md"
  payload=$(bash_payload s1 'bin/fm-spawn.sh x')
  rc=0
  printf '%s' "$payload" | env -u FM_TASK_ID FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "the check must act in a primary home"
  rm -rf "$home/state/.skill-gate"
  rc=0
  printf '%s' "$payload" | FM_TASK_ID=worker FM_ROOT_OVERRIDE="$home" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 0 "$rc" "a task worker's call must pass untouched"
  wt="$TMP_ROOT/linked"
  git -C "$home" worktree add -q "$wt" -b linked >/dev/null 2>&1 || fail "could not add a linked worktree"
  mkdir -p "$wt/bin" "$wt/state"
  rc=0
  printf '%s' "$payload" | env -u FM_TASK_ID FM_ROOT_OVERRIDE="$wt" FM_HOME="$wt" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 0 "$rc" "a linked task worktree must be inert"
  pass "the check acts in a primary home and is inert for a task worker and in a linked worktree"
}

# A home with the rules runbook and a private list of rule files: the home's own
# files, every captain-* skill, one file beside the user's home, and a comment.
make_rules_home() {  # <home>
  local home=$1
  mkdir -p "$home/config" "$home/data/archived" "$home/state" "$home/preferences" \
    "$home/.agents/skills/captain-rules" "$home/.agents/skills/captain-t3code" \
    "$home/.agents/skills/captain-upstream" "$TMP_ROOT/user/rules"
  mkdir -p "$home/.claude"
  ln -sfn ../.agents/skills "$home/.claude/skills"
  printf '# runbook\n' > "$home/.agents/skills/captain-rules/SKILL.md"
  printf -- '- a rule\n' > "$home/.agents/skills/captain-t3code/SKILL.md"
  printf -- '- upstream\n' > "$home/.agents/skills/captain-upstream/SKILL.md"
  printf -- '- a rule\n' > "$home/data/captain.md"
  printf -- '- a fact\n' > "$home/data/notes.md"
  printf -- '- shared\n' > "$home/preferences/crew.md"
  printf -- '- his\n' > "$TMP_ROOT/user/rules/shared.md"
  cat > "$home/config/rule-files" <<'EOF'
# This home's rule files (the tracked default adds preferences/*.md).
data/captain.md
  .agents/skills/captain-*/SKILL.md   # every captain skill
!.agents/skills/captain-upstream/SKILL.md
~/rules/shared.md
data/missing.md
EOF
}

# One hook call for a home. Sets RC, OUT and STDOUT.
home_call() {  # <home> <payload> [extra args...]
  local home=$1 payload=$2 errfile="$TMP_ROOT/err.$$"
  shift 2
  RC=0
  STDOUT=$(printf '%s' "$payload" | env -u FM_TASK_ID -u FM_CONFIG_OVERRIDE -u FM_STATE_OVERRIDE \
    HOME="$TMP_ROOT/user" FM_HOME="$home" "$CHECK" --claude --state-dir "$home/state" "$@" 2>"$errfile") || RC=$?
  OUT=$(cat "$errfile")
  rm -f "$errfile"
}

edit_payload() {  # <session> <tool> <path>
  jq -cn --arg s "$1" --arg t "$2" --arg p "$3" '{session_id:$s,tool_name:$t,tool_input:{file_path:$p}}'
}

shell_payload() {  # <session> <cwd> <command>
  jq -cn --arg s "$1" --arg d "$2" --arg c "$3" '{session_id:$s,cwd:$d,tool_name:"Bash",tool_input:{command:$c}}'
}

test_rule_file_edit_is_refused_every_time_until_the_runbook_loads() {
  local home="$TMP_ROOT/rules-edit" tool
  make_rules_home "$home"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 2 "$RC" "an edit of a rule file with captain-rules unloaded must be refused"
  assert_contains "$OUT" '[rule-file] data/captain.md is a rule file' "the refusal must name the file"
  assert_contains "$OUT" "$home/.agents/skills/captain-rules/SKILL.md" "the refusal must say where the runbook is"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 2 "$RC" "a retry without the runbook must be refused again: this gate never lets a retry through"
  for tool in Write MultiEdit; do
    home_call "$home" "$(edit_payload s1 "$tool" "$home/preferences/crew.md")"
    expect_code 2 "$RC" "$tool of a tracked preferences file must be refused"
  done
  home_call "$home" "$(jq -cn --arg p "$home/.agents/skills/captain-t3code/SKILL.md" '{session_id:"s1",tool_name:"NotebookEdit",tool_input:{notebook_path:$p}}')"
  expect_code 2 "$RC" "a NotebookEdit of a rule file must be refused"
  home_call "$home" "$(edit_payload s1 Write "$home/.claude/skills/captain-new/SKILL.md")"
  expect_code 2 "$RC" "a new captain skill written through the .claude/skills link must be refused"
  home_call "$home" "$(edit_payload s1 Edit "$TMP_ROOT/user/rules/shared.md")"
  expect_code 2 "$RC" "a ~/ entry must guard the file in the user's home"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/notes.md")"
  expect_code 0 "$RC" "a file that is not on the list must pass"
  home_call "$home" "$(edit_payload s1 Read "$home/.claude/skills/captain-rules/SKILL.md")"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 0 "$RC" "after the runbook is read, an edit of a rule file must pass"
  home_call "$home" '{"session_id":"s2","tool_name":"Skill","tool_input":{"skill":"captain-rules"}}'
  home_call "$home" "$(edit_payload s2 Write "$home/data/captain.md")"
  expect_code 0 "$RC" "the Skill tool counts as loading the runbook"
  pass "an edit of a rule file is refused every time until captain-rules is loaded, whatever the tool or link"
}

test_shell_writes_to_rule_files_are_gated() {
  local home="$TMP_ROOT/rules-shell" cmd
  make_rules_home "$home"
  # shellcheck disable=SC2016 # single quotes intentional: commands under test, never expanded here
  for cmd in 'echo x >> data/captain.md' "sed -i '' s/a/b/ data/captain.md" 'perl -pi -e s/a/b/ preferences/crew.md' \
    'cp /tmp/new.md data/captain.md' 'mv data/captain.md.new data/captain.md' 'cat new.md | tee -a data/captain.md' \
    'rm -f .agents/skills/captain-t3code/SKILL.md' 'printf x > ~/rules/shared.md' 'echo x > "$HOME/rules/shared.md"' \
    'bash -c "echo x >> data/captain.md"' 'cp /tmp/captain.md data/' 'dd if=/dev/zero of=data/captain.md'; do
    home_call "$home" "$(shell_payload s1 "$home" "$cmd")"
    expect_code 2 "$RC" "a shell write to a rule file must be refused: $cmd"
    assert_contains "$OUT" 'rule-file' "the shell refusal must carry its code: $cmd"
  done
  for cmd in 'cat data/captain.md' 'cp data/captain.md data/archived/captain-before.md' 'grep -n rule data/captain.md > /tmp/out' \
    'sed -n 1,20p preferences/crew.md' 'echo x >> data/notes.md'; do
    home_call "$home" "$(shell_payload s1 "$home" "$cmd")"
    expect_code 0 "$RC" "reading a rule file, or writing another file, must pass: $cmd"
  done
  home_call "$home" "$(shell_payload s1 "$home/data" 'echo x >> captain.md')"
  expect_code 2 "$RC" "a relative path must resolve against the payload's cwd"
  home_call "$home" "$(shell_payload s1 "$home" 'sed -i s/x/y/ .agents/skills/captain-rules/SKILL.md')"
  expect_code 2 "$RC" "an in-place edit of the runbook is a write to a rule file, never a load of it"
  home_call "$home" "$(shell_payload s1 "$home" 'cat .agents/skills/captain-rules/SKILL.md; echo x >> data/captain.md')"
  expect_code 2 "$RC" "a command that loads the runbook and writes a rule file at once must be refused"
  home_call "$home" "$(shell_payload s1 "$home" 'cat .agents/skills/captain-rules/SKILL.md')"
  expect_code 0 "$RC" "printing the runbook must pass"
  home_call "$home" "$(shell_payload s1 "$home" 'echo x >> data/captain.md')"
  expect_code 0 "$RC" "after the runbook is printed, a shell write to a rule file must pass"
  pass "a shell command that writes a rule file is refused until the runbook is loaded, and reading one never is"
}

# A shell reaches a rule file without spelling its path: a glob or brace form
# the shell expands, a >| redirection, or a relative path after a cd (the
# subshell form workers are told to use). Each is a write the gate covers, and
# none of these forms refuses a file that is not a rule file.
test_shell_forms_that_reach_a_rule_file_are_gated() {
  local home="$TMP_ROOT/rules-shell-forms" cmd
  make_rules_home "$home"
  for cmd in 'sed -i s/a/b/ data/capt*' 'sed -i s/a/b/ data/*.md' 'sed -i s/a/b/ data/captain.m?' \
    'sed -i s/a/b/ data/{captain,notes}.md' 'echo x >| data/captain.md' \
    '(cd data && sed -i s/a/b/ captain.md)' "(cd $home/data && echo x > captain.md)" 'cd data; echo x >> captain.md' \
    'bash -c "cd data && echo x > captain.md"'; do
    home_call "$home" "$(shell_payload s1 "$home" "$cmd")"
    expect_code 2 "$RC" "a shell form that reaches a rule file must be refused: $cmd"
    assert_contains "$OUT" '[rule-file] data/captain.md is a rule file' "the refusal must name the file the form reaches: $cmd"
  done
  home_call "$home" "$(shell_payload s1 "$home" $'cat <<EOF\n$(echo x > data/captain.md)\nEOF')"
  expect_code 2 "$RC" "a substitution in an unquoted here-document body runs before the command and must be refused"
  assert_contains "$OUT" '[rule-file] data/captain.md is a rule file' "the here-document refusal must name the file"
  home_call "$home" "$(shell_payload s1 "$home" $'cat <<\'EOF\'\n$(echo x > data/captain.md)\nEOF')"
  expect_code 0 "$RC" "a quoted here-document body is text and must pass"
  home_call "$home" "$(shell_payload s1 "$home" 'sed -i s/a/b/ pref*/crew.md')"
  expect_code 2 "$RC" "a glob that names no rule file's folder must still be refused"
  assert_contains "$OUT" '[rule-file] preferences/crew.md is a rule file' "the refusal must name the tracked preferences file"
  for cmd in 'sed -i s/a/b/ data/n*.md' 'cat data/*.md' 'echo x >| data/notes.md' '(cd /tmp && echo x > data/captain.md)' \
    '(cd data) && echo x > captain.md' 'cd data/archived; echo x > captain.md' 'rm -f /tmp/fm-rule-none-*'; do
    home_call "$home" "$(shell_payload s1 "$home" "$cmd")"
    expect_code 0 "$RC" "a form that reaches no rule file must pass: $cmd"
  done
  pass "a glob, brace, >| or cd form that reaches a rule file is refused, and one that reaches another file is not"
}

# The session can name the home through $FM_HOME or ${FM_HOME}, in a path or as
# the directory a cd moves to; every spelling reaches the same rule file.
test_home_variable_spellings_are_gated() {
  local home="$TMP_ROOT/rules-home-vars" cmd
  make_rules_home "$home"
  # shellcheck disable=SC2016 # single quotes intentional: commands under test, never expanded here
  for cmd in 'echo x > "$FM_HOME/data/captain.md"' 'echo x > "${FM_HOME}/data/captain.md"' \
    'cd "$FM_HOME" && echo x >> data/captain.md' 'cd "${FM_HOME}/data"; echo x > captain.md' \
    '(cd $FM_HOME/data && sed -i s/a/b/ captain.md)'; do
    home_call "$home" "$(shell_payload s1 /tmp "$cmd")"
    expect_code 2 "$RC" "a write that names the home through a variable must be refused: $cmd"
    assert_contains "$OUT" '[rule-file] data/captain.md is a rule file' "the refusal must name the file: $cmd"
  done
  # shellcheck disable=SC2016 # single quotes intentional: commands under test, never expanded here
  for cmd in 'echo x > "${FM_HOME}/data/notes.md"' 'cd "$FM_HOME/data/archived" && echo x > captain.md'; do
    home_call "$home" "$(shell_payload s1 /tmp "$cmd")"
    expect_code 0 "$RC" "a write through the home variable to another file must pass: $cmd"
  done
  pass "a write that reaches a rule file through \$FM_HOME or \${FM_HOME}, in a path or a cd, is refused"
}

# A pattern matches as the shell's pathname expansion does, the way
# --rule-files lists files: * stays inside one folder and skips a leading dot.
test_rule_file_patterns_match_one_folder_like_rule_files() {
  local home="$TMP_ROOT/rules-one-folder" listed
  make_rules_home "$home"
  mkdir -p "$home/preferences/drafts"
  printf -- '- draft\n' > "$home/preferences/drafts/x.md"
  printf -- '- hidden\n' > "$home/preferences/.draft.md"
  listed=$(env -u FM_CONFIG_OVERRIDE HOME="$TMP_ROOT/user" FM_HOME="$home" "$CHECK" --rule-files)
  assert_not_contains "$listed" 'drafts/x.md' "--rule-files must not list a file one folder below preferences/*.md"
  assert_not_contains "$listed" '.draft.md' "--rule-files must not list a dot file under preferences/*.md"
  home_call "$home" "$(edit_payload s1 Edit "$home/preferences/drafts/x.md")"
  expect_code 0 "$RC" "an edit of a file --rule-files does not list must pass"
  home_call "$home" "$(edit_payload s1 Edit "$home/preferences/.draft.md")"
  expect_code 0 "$RC" "an edit of a dot file --rule-files does not list must pass"
  home_call "$home" "$(shell_payload s1 "$home" 'cp preferences/crew.md preferences/crew.md.bak')"
  expect_code 0 "$RC" "a backup copy beside a rule file must pass"
  home_call "$home" "$(shell_payload s1 "$home" 'cp /tmp/new.md preferences/')"
  expect_code 2 "$RC" "a copy into the rule files' folder must still be refused"
  pass "the gate and --rule-files agree: a pattern's * never crosses a folder or reaches a dot file"
}

# A relative path from inside a rule file's folder never names that folder,
# and the session's working directory survives between commands, so a write
# from there is judged like one that names the folder.
test_relative_write_inside_a_rule_folder_is_gated() {
  local home="$TMP_ROOT/rules-inside-folder" cmd
  make_rules_home "$home"
  mkdir -p "$home/preferences/drafts"
  for cmd in "sed -i '' s/r/x/ crew.md" 'echo x >> crew.md'; do
    home_call "$home" "$(shell_payload s1 "$home/preferences" "$cmd")"
    expect_code 2 "$RC" "a relative write from inside the rule folder must be refused: $cmd"
    assert_contains "$OUT" '[rule-file] preferences/crew.md is a rule file' "the refusal must name the file: $cmd"
  done
  home_call "$home" "$(shell_payload s1 "$home/preferences/drafts" 'echo x >> ../crew.md')"
  expect_code 2 "$RC" "a relative write from a folder below the rule folder must be refused"
  home_call "$home" "$(shell_payload s1 "$home/preferences" 'echo x >> notes.txt')"
  expect_code 0 "$RC" "a write to a file no pattern matches must pass from inside the rule folder"
  pass "a relative write from inside a rule file's folder, or below it, is refused"
}

test_rule_file_list_is_the_tracked_default_plus_the_home_list() {
  local home="$TMP_ROOT/rules-list" out root
  make_rules_home "$home"
  root=$(cd "$ROOT" && pwd -P)
  out=$(env -u FM_CONFIG_OVERRIDE HOME="$TMP_ROOT/user" FM_HOME="$home" "$CHECK" --rule-files)
  assert_contains "$out" "$root/preferences/crew.md" "the tracked default must cover the code root's preferences"
  assert_contains "$out" "$(cd "$home" && pwd -P)/preferences/crew.md" "the tracked default must cover the home's preferences"
  assert_contains "$out" "$(cd "$home" && pwd -P)/data/captain.md" "a home entry must be listed"
  assert_contains "$out" "$(cd "$home" && pwd -P)/.agents/skills/captain-rules/SKILL.md" "a glob entry must expand"
  assert_contains "$out" "$(cd "$TMP_ROOT/user" && pwd -P)/rules/shared.md" "a ~/ entry must resolve in the user's home"
  assert_not_contains "$out" 'missing.md' "a listed file that does not exist must not be printed"
  assert_not_contains "$out" 'notes.md' "a file not on the list must not be printed"
  assert_not_contains "$out" 'captain-upstream' "a ! entry must remove the files it matches"
  assert_equals "$(printf '%s\n' "$out" | sort | uniq -d)" '' "no file may be printed twice"
  pass "--rule-files prints the tracked default and the home's list, resolved and deduplicated"
}

test_excluded_file_is_not_gated() {
  local home="$TMP_ROOT/rules-excluded"
  make_rules_home "$home"
  home_call "$home" "$(edit_payload s1 Edit "$home/.agents/skills/captain-upstream/SKILL.md")"
  expect_code 0 "$RC" "an edit of a file a ! entry removes must pass"
  home_call "$home" "$(shell_payload s1 "$home" 'echo x >> .agents/skills/captain-upstream/SKILL.md')"
  expect_code 0 "$RC" "a shell write to a file a ! entry removes must pass"
  home_call "$home" "$(edit_payload s1 Edit "$home/.agents/skills/captain-t3code/SKILL.md")"
  expect_code 2 "$RC" "the rest of the glob must stay gated"
  pass "a file a ! entry removes from the rule-file list is not gated"
}

# A relative FM_HOME that does not resolve from where the hook runs names no
# rule file; listing the rule files must still finish, not hang the session.
test_relative_home_that_does_not_resolve_lists_promptly() {
  local cwd="$TMP_ROOT/relative-home-cwd" rc=0
  mkdir -p "$cwd"
  (cd "$cwd" && env -u FM_TASK_ID -u FM_CONFIG_OVERRIDE -u FM_STATE_OVERRIDE HOME="$TMP_ROOT/user" FM_HOME=missing-home \
    timeout 10 "$CHECK" --rule-files >/dev/null 2>&1) || rc=$?
  [ "$rc" -ne 124 ] || fail "--rule-files hung on a relative FM_HOME that does not resolve"
  expect_code 0 "$rc" "--rule-files on a relative FM_HOME that does not resolve must succeed"
  pass "a relative FM_HOME that does not resolve lists its rule files without hanging"
}

test_rule_file_gate_needs_the_runbook_in_the_home() {
  local home="$TMP_ROOT/rules-none"
  make_rules_home "$home"
  rm -rf "$home/.agents/skills/captain-rules"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 0 "$RC" "a home without the runbook must never be stuck behind the gate"
  home_call "$home" "$(shell_payload s1 "$home" 'echo x >> data/captain.md')"
  expect_code 0 "$RC" "a shell write in a home without the runbook must pass"
  pass "the rule-file gate acts only in a home that has captain-rules"
}

test_worker_runs_only_the_rule_file_gate() {
  local home="$TMP_ROOT/rules-worker" wt payload rc out
  make_rules_home "$home"
  # A task worker with an explicit state directory: only the rule-file gate.
  for payload in "$(bash_payload w1 'bin/fm-spawn.sh x')" "$(bash_payload w1 'bin/fm-wake-drain.sh | grep x')" \
    '{"session_id":"w1","tool_name":"WebFetch","tool_input":{"url":"https://x.com/a/status/1"}}'; do
    rc=0
    printf '%s' "$payload" | FM_TASK_ID=w HOME="$TMP_ROOT/user" FM_HOME="$home" "$CHECK" --claude --state-dir "$home/state" >/dev/null 2>&1 || rc=$?
    expect_code 0 "$rc" "a task worker's call must not meet the main session's checks: $payload"
  done
  rc=0
  out=$(edit_payload w1 Edit "$home/preferences/crew.md" | FM_TASK_ID=w HOME="$TMP_ROOT/user" FM_HOME="$home" "$CHECK" --claude --state-dir "$home/state" 2>&1 >/dev/null) || rc=$?
  expect_code 2 "$rc" "a task worker's edit of a rule file must be refused"
  assert_contains "$out" 'captain-rules' "the worker's refusal must name the runbook"

  # A linked worktree of the repository: marks stay in its own state folder.
  fm_git_init_commit "$home"
  mkdir -p "$home/bin"
  printf '# fixture\n' > "$home/AGENTS.md"
  wt="$TMP_ROOT/rules-worker-wt"
  git -C "$home" worktree add -q "$wt" -b worker >/dev/null 2>&1 || fail "could not add a linked worktree"
  mkdir -p "$wt/bin" "$wt/preferences"
  printf -- '- shared\n' > "$wt/preferences/crew.md"
  rc=0
  edit_payload w2 Edit "$wt/preferences/crew.md" | env -u FM_TASK_ID HOME="$TMP_ROOT/user" FM_ROOT_OVERRIDE="$wt" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 2 "$rc" "an edit of the worktree's own preferences must be refused"
  jq -cn --arg p "$home/.agents/skills/captain-rules/SKILL.md" '{session_id:"w2",tool_name:"Read",tool_input:{file_path:$p}}' \
    | env -u FM_TASK_ID HOME="$TMP_ROOT/user" FM_ROOT_OVERRIDE="$wt" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1
  assert_present "$wt/state/.skill-gate/w2/captain-rules" "a worker's mark must be kept in its own checkout's state folder"
  assert_absent "$home/state/.skill-gate/w2" "a worker's mark must never be written into the home"
  rc=0
  edit_payload w2 Edit "$wt/preferences/crew.md" | env -u FM_TASK_ID HOME="$TMP_ROOT/user" FM_ROOT_OVERRIDE="$wt" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1 || rc=$?
  expect_code 0 "$rc" "after the worker reads the home's runbook its edit must pass"
  pass "a worker meets only the rule-file gate, with its marks in its own checkout"
}

test_runbook_load_expires_after_an_hour() {
  local home="$TMP_ROOT/rules-expiry" wt rc out
  make_rules_home "$home"
  home_call "$home" '{"session_id":"s1","tool_name":"Skill","tool_input":{"skill":"captain-rules"}}'
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 0 "$RC" "a fresh runbook load lets a rule-file edit through"
  touch -t 202001010000 "$home/state/.skill-gate/s1/captain-rules"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 2 "$RC" "a runbook load over an hour old must no longer let a rule-file edit through"
  assert_contains "$OUT" 'Load the captain-rules skill again' "the refusal must say the runbook needs loading again"
  home_call "$home" "$(edit_payload s1 Read "$home/.agents/skills/captain-rules/SKILL.md")"
  home_call "$home" "$(edit_payload s1 Edit "$home/data/captain.md")"
  expect_code 0 "$RC" "loading the runbook again renews the pass"

  # A worker's mark, which nothing resets when its session is compacted.
  fm_git_init_commit "$home"
  mkdir -p "$home/bin"
  wt="$TMP_ROOT/rules-expiry-wt"
  git -C "$home" worktree add -q "$wt" -b expiry-worker >/dev/null 2>&1 || fail "could not add a linked worktree"
  mkdir -p "$wt/bin" "$wt/preferences"
  printf -- '- shared\n' > "$wt/preferences/crew.md"
  jq -cn --arg p "$home/.agents/skills/captain-rules/SKILL.md" '{session_id:"w1",tool_name:"Read",tool_input:{file_path:$p}}' \
    | env -u FM_TASK_ID HOME="$TMP_ROOT/user" FM_ROOT_OVERRIDE="$wt" FM_HOME="$home" "$CHECK" --claude >/dev/null 2>&1
  touch -t 202001010000 "$wt/state/.skill-gate/w1/captain-rules"
  rc=0
  out=$(edit_payload w1 Edit "$wt/preferences/crew.md" | env -u FM_TASK_ID HOME="$TMP_ROOT/user" FM_ROOT_OVERRIDE="$wt" FM_HOME="$home" "$CHECK" --claude 2>&1 >/dev/null) || rc=$?
  expect_code 2 "$rc" "a worker's runbook load over an hour old must no longer let its edit through"
  assert_contains "$out" 'again' "the worker's refusal must say to load the runbook again"
  pass "a captain-rules load lets rule-file writes through for an hour, in the main session and a worker alike"
}

call_payload() {  # <session> <tool use id> <cwd> <command>
  jq -cn --arg s "$1" --arg i "$2" --arg d "$3" --arg c "$4" '{session_id:$s,tool_use_id:$i,cwd:$d,tool_name:"Bash",tool_input:{command:$c}}'
}

test_after_command_reports_a_rule_file_the_gate_missed() {
  local home="$TMP_ROOT/rules-after" before
  make_rules_home "$home"
  # A write the shell parser cannot see, played out as before, change, after.
  home_call "$home" "$(call_payload s1 t1 "$home" 'ls data | xargs touch')"
  expect_code 0 "$RC" "a command whose write the parser cannot see passes the gate"
  printf -- '- a changed rule\n' >> "$home/data/captain.md"
  home_call "$home" "$(call_payload s1 t1 "$home" 'ls data | xargs touch')" --post
  expect_code 0 "$RC" "the after-command check never fails the hook"
  assert_contains "$STDOUT" '"decision":"block"' "a rule file changed during the command must be reported as a block decision"
  assert_contains "$STDOUT" '[rule-file-after] data/captain.md changed while this command ran' "the report must name the changed file"
  assert_absent "$home/state/.skill-gate/s1/.before-t1" "the record for the command must be removed once it is compared"

  home_call "$home" "$(call_payload s1 t2 "$home" 'true')"
  home_call "$home" "$(call_payload s1 t2 "$home" 'true')" --post
  assert_equals '' "$STDOUT" "a command that changed no rule file must be silent"

  # A new rule file and a removed one count too; parallel calls keep apart.
  home_call "$home" "$(call_payload s1 t3 "$home" 'true')"
  home_call "$home" "$(call_payload s1 t4 "$home" 'true')"
  mkdir -p "$home/.agents/skills/captain-new"
  printf -- '- new\n' > "$home/.agents/skills/captain-new/SKILL.md"
  rm "$TMP_ROOT/user/rules/shared.md"
  home_call "$home" "$(call_payload s1 t3 "$home" 'true')" --post
  assert_contains "$STDOUT" '.agents/skills/captain-new/SKILL.md' "a rule file created during the command must be reported"
  assert_contains "$STDOUT" "$TMP_ROOT/user/rules/shared.md" "a rule file removed during the command must be reported"
  home_call "$home" "$(call_payload s1 t4 "$home" 'true')" --post
  assert_contains "$STDOUT" 'captain-new' "a parallel call keeps its own record"

  # With the runbook loaded nothing is recorded, so nothing is reported.
  home_call "$home" '{"session_id":"s2","tool_name":"Skill","tool_input":{"skill":"captain-rules"}}'
  home_call "$home" "$(call_payload s2 t5 "$home" 'ls data | xargs touch')"
  printf -- '- another change\n' >> "$home/data/captain.md"
  home_call "$home" "$(call_payload s2 t5 "$home" 'ls data | xargs touch')" --post
  assert_equals '' "$STDOUT" "a change with captain-rules loaded is the intake's to judge, not this report's"

  # A refused command leaves no record behind.
  home_call "$home" "$(call_payload s3 t6 "$home" 'echo x >> data/captain.md')"
  expect_code 2 "$RC" "a visible write is still refused before it runs"
  before=$(find "$home/state/.skill-gate/s3" -name '.before-*' 2>/dev/null)
  assert_equals '' "$before" "a refused command must leave no record"
  pass "after a shell command, a rule file it created, removed or changed while the runbook was not loaded is reported"
}

test_after_command_in_a_worker_watches_its_own_checkout() {
  local home="$TMP_ROOT/rules-after-worker" wt out
  make_rules_home "$home"
  fm_git_init_commit "$home"
  mkdir -p "$home/bin"
  wt="$TMP_ROOT/rules-after-worker-wt"
  git -C "$home" worktree add -q "$wt" -b after-worker >/dev/null 2>&1 || fail "could not add a linked worktree"
  mkdir -p "$wt/bin" "$wt/preferences"
  printf -- '- shared\n' > "$wt/preferences/crew.md"
  worker_hook() {  # <tool use id> [--post]
    call_payload w1 "$1" "$wt" 'git checkout -- .' \
      | FM_TASK_ID=w HOME="$TMP_ROOT/user" FM_ROOT_OVERRIDE="$wt" FM_HOME="$home" "$CHECK" --claude "${@:2}" 2>/dev/null
  }
  worker_hook u1 >/dev/null
  printf -- '- changed by firstmate\n' >> "$home/data/captain.md"
  out=$(worker_hook u1 --post)
  assert_equals '' "$out" "a change to the home's rule files is never reported to a worker as its own"
  worker_hook u2 >/dev/null
  printf -- '- changed\n' >> "$wt/preferences/crew.md"
  out=$(worker_hook u2 --post)
  assert_contains "$out" 'preferences/crew.md' "a change to the worker's own rule file must be reported"
  pass "a worker's after-command check watches only the rule files in its own checkout"
}

test_after_command_follows_a_failed_command_and_never_undoes_a_landing() {
  local home="$TMP_ROOT/rules-after-failure" project="$TMP_ROOT/rules-after-project" cmd out stale fresh
  make_rules_home "$home"

  # Claude sends a failed shell command to PostToolUseFailure, not PostToolUse.
  mkdir -p "$project/bin"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*"\n' > "$project/bin/fm-rule-pretool-check.sh"
  chmod +x "$project/bin/fm-rule-pretool-check.sh"
  out=''
  while IFS= read -r cmd; do
    out="$out$(env -u GROK_AGENT -u GROK_HOOK_EVENT CLAUDE_PROJECT_DIR="$project" bash -c "$cmd" </dev/null)"$'\n'
  done < <(jq -r '.hooks.PostToolUseFailure[]? | select(.matcher == "Bash") | .hooks[].command' "$ROOT/.claude/settings.json")
  assert_contains "$out" '--claude --post' "a failed shell command must reach the after-command check"

  home_call "$home" "$(call_payload s1 f1 "$home" 'ls data | xargs touch; false')"
  printf -- '- changed by a failing command\n' >> "$home/data/captain.md"
  home_call "$home" "$(call_payload s1 f1 "$home" 'ls data | xargs touch; false' | jq -c '.hook_event_name = "PostToolUseFailure"')" --post
  expect_code 0 "$RC" "the after-command check never fails the hook"
  assert_equals 'PostToolUseFailure' "$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.hookEventName')" "a failed command's report must be in the PostToolUseFailure shape"
  assert_contains "$(printf '%s' "$STDOUT" | jq -r '.hookSpecificOutput.additionalContext')" 'data/captain.md changed while this command ran' "a failed command's report must name the changed file"

  # A landing brings reviewed work in: run the intake on it, never undo it.
  home_call "$home" '{"session_id":"s1","tool_name":"Skill","tool_input":{"skill":"ship-landing"}}'
  home_call "$home" "$(call_payload s1 l1 "$home" 'bin/fm-merge-local.sh ship-1 --yes')"
  printf -- '- landed by a reviewed ship\n' >> "$home/preferences/crew.md"
  home_call "$home" "$(call_payload s1 l1 "$home" 'bin/fm-merge-local.sh ship-1 --yes')" --post
  out=$(printf '%s' "$STDOUT" | jq -r '.reason')
  assert_contains "$out" 'preferences/crew.md' "a landing's change must be reported"
  assert_contains "$out" 'run its intake on it now' "a landing's change must be sent to the intake"
  assert_not_contains "$out" 'undo' "a landing's change must never be offered for undoing"
  home_call "$home" "$(call_payload s1 l2 "$home" 'bin/fm-reviewed-line.sh land nightly --expected-head abc')"
  printf -- '- landed by a nightly review\n' >> "$home/preferences/crew.md"
  home_call "$home" "$(call_payload s1 l2 "$home" 'bin/fm-reviewed-line.sh land nightly --expected-head abc')" --post
  out=$(printf '%s' "$STDOUT" | jq -r '.reason')
  assert_contains "$out" 'run its intake on it now' "a reviewed-line landing's change must be sent to the intake"
  assert_not_contains "$out" 'undo' "a reviewed-line landing's change must never be offered for undoing"
  home_call "$home" "$(call_payload s1 l3 "$home" 'bin/fm-reviewed-line.sh status nightly')"
  printf -- '- written beside a status read\n' >> "$home/preferences/crew.md"
  home_call "$home" "$(call_payload s1 l3 "$home" 'bin/fm-reviewed-line.sh status nightly')" --post
  out=$(printf '%s' "$STDOUT" | jq -r '.reason')
  assert_contains "$out" 'or undo it' "a reviewed-line command that lands nothing must still offer undoing the change"
  cmd='bin/fm-merge-local.sh ship-1 --yes; git checkout HEAD~1 -- preferences/crew.md'
  home_call "$home" "$(call_payload s1 l4 "$home" "$cmd")"
  printf -- '- restored beside a landing\n' >> "$home/preferences/crew.md"
  home_call "$home" "$(call_payload s1 l4 "$home" "$cmd")" --post
  out=$(printf '%s' "$STDOUT" | jq -r '.reason')
  assert_contains "$out" 'or undo it' "a landing followed by another command must still offer undoing the change"

  # A record whose after-command check never came is swept once it is stale.
  mkdir -p "$home/state/.skill-gate/old-session"
  stale="$home/state/.skill-gate/old-session/.before-refused"
  fresh="$home/state/.skill-gate/old-session/.before-running"
  : > "$stale"; : > "$fresh"
  touch -t 202001010000 "$stale"
  home_call "$home" "$(call_payload s1 n1 "$home" 'true')"
  assert_absent "$stale" "a record over an hour old must be swept"
  [ -e "$fresh" ] || fail "a record of a command still running must be kept"
  pass "the after-command check follows a failed command too, asks only for the intake after a command that is only a landing, and sweeps stale records"
}

test_after_command_reads_gnu_stat() {
  local home="$TMP_ROOT/rules-after-gnu" fake="$TMP_ROOT/gnu-stat"
  make_rules_home "$home"
  mkdir -p "$fake"
  # GNU coreutils stat: -f is file-system mode, so a BSD format string is read
  # as a file name and the call fails after printing file-system blocks; -c
  # takes the format, with %i inode, %s size, %.9Y modification time in
  # seconds with nine decimals, %n file name (coreutils stat(1)).
  cat > "$fake/stat" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  -f) printf '  File: "%s"\n    ID: 0 Namelen: 255 Free: %s\n' "$3" "$RANDOM$RANDOM"; exit 1 ;;
  -c)
    exec python3 -I -c '
import os, re, sys
fmt, status = sys.argv[1], 0
def render(path, st):
    fields = {"i": str(st.st_ino), "s": str(st.st_size), "n": path,
              ".9Y": "%d.%09d" % divmod(st.st_mtime_ns, 10**9), "%": "%"}
    return re.sub(r"%(\.9Y|[isn%])", lambda m: fields[m.group(1)], fmt)
for path in sys.argv[2:]:
    try:
        print(render(path, os.stat(path)))
    except OSError:
        print("stat: cannot statx %r: No such file or directory" % path, file=sys.stderr)
        status = 1
sys.exit(status)
' "$2" "${@:3}"
    ;;
esac
echo "stat: unsupported in this GNU stand-in: $*" >&2
exit 1
STUB
  chmod +x "$fake/stat"
  PATH="$fake:$PATH" home_call "$home" "$(call_payload s1 g1 "$home" 'true')"
  PATH="$fake:$PATH" home_call "$home" "$(call_payload s1 g1 "$home" 'true')" --post
  assert_equals '' "$STDOUT" "with GNU stat a command that changed no rule file must be silent"
  PATH="$fake:$PATH" home_call "$home" "$(call_payload s1 g2 "$home" 'true')"
  printf -- '- changed\n' >> "$home/data/captain.md"
  PATH="$fake:$PATH" home_call "$home" "$(call_payload s1 g2 "$home" 'true')" --post
  assert_contains "$STDOUT" 'data/captain.md changed while this command ran' "with GNU stat a changed rule file must still be reported"
  pass "the after-command check fingerprints rule files with GNU stat as with BSD stat"
}

fm_test_run \
  test_gated_step_is_refused_once_until_its_skill_loads \
  test_gate_matches_what_runs_not_what_is_named \
  test_reset_clears_every_mark \
  test_command_habits_are_refused_every_time \
  test_page_reader_on_x_names_the_fxtwitter_command \
  test_self_test_passes_and_reports_a_broken_check \
  test_acts_only_in_a_primary_home \
  test_rule_file_edit_is_refused_every_time_until_the_runbook_loads \
  test_shell_writes_to_rule_files_are_gated \
  test_shell_forms_that_reach_a_rule_file_are_gated \
  test_home_variable_spellings_are_gated \
  test_rule_file_patterns_match_one_folder_like_rule_files \
  test_relative_write_inside_a_rule_folder_is_gated \
  test_rule_file_list_is_the_tracked_default_plus_the_home_list \
  test_excluded_file_is_not_gated \
  test_rule_file_gate_needs_the_runbook_in_the_home \
  test_relative_home_that_does_not_resolve_lists_promptly \
  test_worker_runs_only_the_rule_file_gate \
  test_runbook_load_expires_after_an_hour \
  test_after_command_reports_a_rule_file_the_gate_missed \
  test_after_command_in_a_worker_watches_its_own_checkout \
  test_after_command_follows_a_failed_command_and_never_undoes_a_landing \
  test_after_command_reads_gnu_stat
