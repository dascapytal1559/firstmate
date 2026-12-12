#!/usr/bin/env bash
# tests/fm-go-live.test.sh - behavior tests for bin/fm-go-live.sh: the one step
# after a landing. It fast-forwards the captain's declared copy (stopping,
# changing nothing, when the copy is off its branch, dirty where the
# fast-forward would touch, or diverged), runs the declared go-live command or
# hands back a runbook, records which commit is live, and answers cleanup's
# question of whether a landed commit is live or not live for a stated reason.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

GO_LIVE="$ROOT/bin/fm-go-live.sh"
TMP_ROOT=$(fm_test_tmproot fm-go-live-tests)
H="$TMP_ROOT/home"
U="$TMP_ROOT/user"
mkdir -p "$H/data" "$H/state" "$H/projects" "$H/golive" "$U/Projects"
fm_git_identity

go_live() {
  HOME="$U" FM_HOME="$H" "$GO_LIVE" "$@"
}

# A landing clone and, optionally, the captain's copy cloned from it.
make_project() {  # <name> [copy]
  fm_git_init_commit "$H/projects/$1"
  [ "${2:-}" != copy ] || git clone --quiet "$H/projects/$1" "$U/Projects/$1"
}

land() {  # <name> <file> [<content>] - commit on the clone's main, as a landing does
  printf '%s\n' "${3:-$2}" > "$H/projects/$1/$2"
  git -C "$H/projects/$1" add "$2"
  git -C "$H/projects/$1" commit -qm "land $2"
  git -C "$H/projects/$1" rev-parse HEAD
}

cat > "$H/golive/site.sh" <<'SH'
#!/bin/sh
printf '%s %s %s %s\n' "$FM_GO_LIVE_PROJECT" "$FM_GO_LIVE_COMMIT" "$FM_GO_LIVE_COPY" "$(pwd -P)" >> "$GO_LIVE_TRACE"
SH
printf '#!/bin/sh\nexit 7\n' > "$H/golive/fails.sh"
chmod +x "$H/golive/site.sh" "$H/golive/fails.sh"
printf '# App\n\n## Going live\n\nRestart the app.\n' > "$H/golive/app.md"
export GO_LIVE_TRACE="$TMP_ROOT/trace"
: > "$GO_LIVE_TRACE"

cat > "$H/data/projects.md" <<'EOF'
- site [local-only +yolo go-live=golive/site.sh copy=~/Projects/site] - a command and a copy (added 2026-01-01)
- app [local-only +yolo copy=~/Projects/app go-live=golive/app.md] - a runbook and a copy (added 2026-01-01)
- plain [local-only copy=~/Projects/plain] - a copy only (added 2026-01-01)
- bare [local-only] - nothing to make live (added 2026-01-01)
- fails [local-only go-live=golive/fails.sh] - a command that fails (added 2026-01-01)
- back [local-only go-live=golive/site.sh] - a command, for landings taken back (added 2026-01-01)
- broken [local-only copy=~/Projects/missing] - a copy that names nothing (added 2026-01-01)
EOF
for p in site app plain; do make_project "$p" copy; done
for p in bare fails back broken; do make_project "$p"; done

# Nothing declared: landing is the end.
out=$(go_live run bare); rc=$?
expect_code 0 "$rc" "a project that declares nothing"
assert_contains "$out" "nothing to do" "a project that declares nothing says so"
landed=$(git -C "$H/projects/bare" rev-parse HEAD)
go_live check bare "$landed" || fail "cleanup must pass a project that declares nothing"
assert_absent "$H/data/go-live.log" "nothing is recorded for a project with nothing to make live"
pass "fm-go-live: a project with no go-live and no copy has nothing to do"

# A command and a copy: the copy is fast-forwarded, the command runs from the
# clone with the landed commit, and the commit is recorded live.
landed=$(land site page.html)
out=$(go_live check site "$landed" 2>&1); rc=$?
expect_code 1 "$rc" "cleanup refuses a landed commit that is not live"
assert_contains "$out" "bin/fm-go-live.sh run site" "the refusal names the command to run"
out=$(go_live run site); rc=$?
expect_code 0 "$rc" "go-live of a command project"
assert_contains "$out" "fast-forwarded site's copy" "the copy's fast-forward is reported"
assert_equals "$landed" "$(git -C "$U/Projects/site" rev-parse HEAD)" "the captain's copy holds the landed commit"
assert_equals "site $landed $U/Projects/site $(cd "$H/projects/site" && pwd -P)" "$(cat "$GO_LIVE_TRACE")" \
  "the command runs once, from the clone, with the project, commit, and copy"
assert_grep "event=live	project=site	commit=$landed	how=command" "$H/data/go-live.log" "the live commit is recorded"
go_live check site "$landed" || fail "cleanup must pass a commit that is live"
out=$(go_live run site); rc=$?
expect_code 0 "$rc" "a second go-live of the same commit"
assert_contains "$out" "already live" "a live commit is not made live again"
assert_equals 1 "$(wc -l < "$GO_LIVE_TRACE" | tr -d ' ')" "the command is not run again for a live commit"
pass "fm-go-live: a command project fast-forwards the copy, runs its command once, and records the live commit"

# The copy needs the captain: off its branch, dirty where the fast-forward
# would touch, or diverged. Each stops with exit 4 and changes nothing.
landed=$(land site style.css)
git -C "$U/Projects/site" checkout -q -b his-experiment
before=$(git -C "$U/Projects/site" rev-parse HEAD)
out=$(go_live run site 2>&1); rc=$?
expect_code 4 "$rc" "a copy off its branch"
assert_contains "$out" "is on his-experiment, not main" "the stop names the branch the copy is on"
git -C "$U/Projects/site" checkout -q main
printf 'his edit\n' > "$U/Projects/site/style.css"
out=$(go_live run site 2>&1); rc=$?
expect_code 4 "$rc" "a copy dirty where the fast-forward would touch"
assert_contains "$out" "style.css" "the stop names the path in the way"
assert_equals "$before" "$(git -C "$U/Projects/site" rev-parse HEAD)" "a stopped go-live leaves the copy where it was"
assert_equals 1 "$(wc -l < "$GO_LIVE_TRACE" | tr -d ' ')" "a stopped go-live runs no command"
go_live check site "$landed" 2>/dev/null && fail "a stopped go-live records nothing live"
rm "$U/Projects/site/style.css"
printf 'notes\n' > "$U/Projects/site/notes.txt"
out=$(go_live run site); rc=$?
expect_code 0 "$rc" "a copy dirty only where the fast-forward does not touch"
assert_present "$U/Projects/site/notes.txt" "his unrelated local file is kept"
rm "$U/Projects/site/notes.txt"
landed=$(land site diverge.txt)
git -C "$U/Projects/site" commit -q --allow-empty -m "his own commit"
before=$(git -C "$U/Projects/site" rev-parse HEAD)
out=$(go_live run site 2>&1); rc=$?
expect_code 4 "$rc" "a diverged copy"
assert_contains "$out" "has diverged" "the stop says the copy diverged"
assert_equals "$before" "$(git -C "$U/Projects/site" rev-parse HEAD)" "a diverged copy is left as it was"
git -C "$U/Projects/site" reset -q --hard HEAD~1
pass "fm-go-live: a copy off its branch, dirty in the way, or diverged stops the go-live and changes nothing"

# A copy ahead of the landing already holds it and is left alone.
landed=$(land plain a.txt)
git -C "$U/Projects/plain" pull -q --ff-only
git -C "$U/Projects/plain" commit -q --allow-empty -m "his newer commit"
ahead=$(git -C "$U/Projects/plain" rev-parse HEAD)
out=$(go_live run plain); rc=$?
expect_code 0 "$rc" "a copy ahead of the landing"
assert_contains "$out" "already holds" "a copy ahead says so"
assert_equals "$ahead" "$(git -C "$U/Projects/plain" rev-parse HEAD)" "a copy ahead is left alone"
assert_grep "event=live	project=plain	commit=$landed	how=copy" "$H/data/go-live.log" "a copy-only project is live once its copy holds the commit"
git -C "$U/Projects/plain" reset -q --hard HEAD~1
pass "fm-go-live: a copy-only project is live once the copy holds the landed commit"

# A runbook: the copy moves, the runbook's steps are handed back, and the
# commit is live only once `live` records it.
landed=$(land app app.js)
out=$(go_live run app); rc=$?
expect_code 5 "$rc" "a runbook project's go-live"
assert_contains "$out" "$H/golive/app.md" "the runbook is named"
assert_contains "$out" "bin/fm-go-live.sh live app $landed" "the exact live command is printed"
assert_equals "$landed" "$(git -C "$U/Projects/app" rev-parse HEAD)" "the copy moves before the runbook steps"
go_live check app "$landed" 2>/dev/null && fail "a runbook's commit is not live before it is recorded"
out=$(go_live live site "$landed" 2>&1); rc=$?
expect_code 1 "$rc" "live on a command project"
assert_contains "$out" "goes live by its command" "live on a command project names run"
go_live live app "$landed" >/dev/null || fail "live records a runbook's live commit"
go_live check app "$landed" || fail "cleanup passes a runbook commit recorded live"
pass "fm-go-live: a runbook hands back its steps and is live only once it is recorded live"

# A stated reason: not live, accepted by cleanup, and still shown by status.
landed=$(land app later.js)
go_live not-live app "$landed" "batched into the next build" >/dev/null || fail "not-live records a stated reason"
go_live check app "$landed" || fail "cleanup accepts a stated reason"
out=$(go_live status app site plain bare)
assert_contains "$out" "app: landed ${landed:0:12}, not live" "status keeps a held commit as not live"
assert_contains "$out" "stated reason: batched into the next build" "status shows the stated reason"
assert_contains "$out" "site: landed" "status shows a landed commit not yet live"
assert_contains "$out" "his copy is 1 commit(s) behind" "status shows where the captain's copy stands"
assert_contains "$out" "plain: live at" "status shows a live project"
assert_not_contains "$out" "bare" "status leaves out a project with nothing to make live"
assert_contains "$out" "landed but not live: 2" "status counts the projects landed but not live"
out=$(go_live not-live app "$landed" 2>&1); rc=$?
expect_code 2 "$rc" "not-live without a reason"
pass "fm-go-live: not-live records a stated reason that cleanup accepts and status keeps showing"

# A squash or rebase landing: the task's own commit is not on the branch, but
# its change is, so a live record covers it.
git -C "$H/projects/plain" checkout -q -b task
printf 'b\n' > "$H/projects/plain/b.txt"
git -C "$H/projects/plain" add b.txt
git -C "$H/projects/plain" commit -qm "task work"
task=$(git -C "$H/projects/plain" rev-parse HEAD)
git -C "$H/projects/plain" checkout -q main
git -C "$H/projects/plain" merge -q --squash task >/dev/null
git -C "$H/projects/plain" commit -qm "squashed task work"
go_live check plain "$task" 2>/dev/null && fail "a squashed commit is not live before its go-live"
go_live run plain >/dev/null || fail "go-live of the squashed landing"
go_live check plain "$task" || fail "a live record covers the squashed task's change"
pass "fm-go-live: a live record covers a squashed task's change"

# The refusal for a squashed task names the squash commit, so the not-live
# command it prints is accepted and clears the cleanup.
squash_task() {  # <branch> <content> - squash-land a branch's change to shared.txt; sets TASK and SQUASH
  git -C "$H/projects/plain" checkout -q -b "$1"
  printf '%s\n' "$2" > "$H/projects/plain/shared.txt"
  git -C "$H/projects/plain" add shared.txt
  git -C "$H/projects/plain" commit -qm "$1 work"
  TASK=$(git -C "$H/projects/plain" rev-parse HEAD)
  git -C "$H/projects/plain" checkout -q main
  git -C "$H/projects/plain" merge -q --squash "$1" >/dev/null
  git -C "$H/projects/plain" commit -qm "squashed $1"
  SQUASH=$(git -C "$H/projects/plain" rev-parse HEAD)
}
squash_task held first
land plain unrelated.txt >/dev/null
out=$(go_live check plain "$TASK" 2>&1); rc=$?
expect_code 1 "$rc" "a squashed task that is not live"
named=$(printf '%s\n' "$out" | sed -n 's/.*fm-go-live.sh not-live plain \([0-9a-f]*\) .*/\1/p')
assert_equals "${SQUASH:0:12}" "$named" "the refusal names the commit that landed the squashed task"
go_live not-live plain "$named" "waits for the next build" >/dev/null || fail "the not-live command the refusal names is accepted"
go_live check plain "$TASK" || fail "cleanup accepts the reason stated for a squashed task"
pass "fm-go-live: the not-live command a squashed task's refusal names clears its cleanup"

# A later landing changes the same lines before the go-live: the live commit
# still holds the squashed task, though the two no longer merge cleanly.
squash_task early second
land plain shared.txt third >/dev/null
go_live check plain "$TASK" 2>/dev/null && fail "a squashed task under a later landing is not live before its go-live"
go_live run plain >/dev/null || fail "go-live of the later landing"
go_live check plain "$TASK" || fail "the live commit holds the squashed task that a later landing changed"
pass "fm-go-live: a squashed task stays covered after a later landing on the same lines"

# Work no landing-branch commit holds is never taken as landed, a conflict git
# settles on the landed side (a delete against an edit) included.
git -C "$H/projects/plain" checkout -q -b unlanded
git -C "$H/projects/plain" rm -q shared.txt
git -C "$H/projects/plain" commit -qm "delete the shared file"
TASK=$(git -C "$H/projects/plain" rev-parse HEAD)
git -C "$H/projects/plain" checkout -q main
land plain shared.txt fourth >/dev/null
go_live run plain >/dev/null || fail "go-live past the unlanded work"
out=$(go_live check plain "$TASK" 2>&1); rc=$?
expect_code 1 "$rc" "work no landing holds"
assert_contains "$out" "is not live at ${TASK:0:12}" "the refusal names the work it could not find landed"
pass "fm-go-live: work no landing is proven to hold is refused"

# A failing command records nothing; a broken registry token refuses.
landed=$(land fails x)
out=$(go_live run fails 2>&1); rc=$?
expect_code 1 "$rc" "a failing go-live command"
assert_contains "$out" "exited 7" "the failure names the command's exit"
go_live check fails "$landed" 2>/dev/null && fail "a failed go-live is not live"
out=$(go_live run broken 2>&1); rc=$?
expect_code 3 "$rc" "a copy token that names nothing"
out=$(go_live check broken "$(git -C "$H/projects/broken" rev-parse HEAD)" 2>&1); rc=$?
expect_code 1 "$rc" "cleanup refuses a project whose registry token is broken"
assert_contains "$out" "cannot be read from the registry" "the refusal says why"
pass "fm-go-live: a failing command records nothing and a broken registry token refuses"

# check reads the clone the task's record names.
mkdir -p "$TMP_ROOT/elsewhere"
git clone --quiet "$H/projects/site" "$TMP_ROOT/elsewhere/site"
other=$(git -C "$H/projects/site" rev-parse HEAD)
go_live check site "$other" "$TMP_ROOT/elsewhere/site" 2>/dev/null && fail "check must refuse the unlive commit in the named clone"
first_live=$(sed -n 's/.*project=site	commit=\([0-9a-f]*\).*/\1/p' "$H/data/go-live.log" | head -1)
# A commit only the named clone holds, adding nothing to the live one: the
# live record covers it there, and the registry's own clone cannot read it.
git -C "$TMP_ROOT/elsewhere/site" checkout -q -b only-here "$first_live"
git -C "$TMP_ROOT/elsewhere/site" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m "only in the named clone"
only=$(git -C "$TMP_ROOT/elsewhere/site" rev-parse HEAD)
git -C "$H/projects/site" cat-file -e "$only^{commit}" 2>/dev/null && fail "the fixture commit must be absent from the registry clone"
go_live check site "$only" "$TMP_ROOT/elsewhere/site" \
  || fail "check passes a commit the named clone shows the live record covers"
go_live check site "$only" 2>/dev/null && fail "without the named clone, check cannot read the commit and must refuse"
pass "fm-go-live: check reads the clone the task's record names"

# The command runs from the clone, so a clone that is not on the landing branch
# at the landed commit, or that has local changes, refuses before any step: the
# captain's copy does not move, the command does not run, nothing is recorded.
landed=$(land site go.txt)
copy_before=$(git -C "$U/Projects/site" rev-parse HEAD)
runs_before=$(wc -l < "$GO_LIVE_TRACE" | tr -d ' ')
git -C "$H/projects/site" checkout -q -b elsewhere
out=$(go_live run site 2>&1); rc=$?
expect_code 1 "$rc" "a clone off its landing branch"
assert_contains "$out" "is on elsewhere" "the refusal names the branch the clone is on"
git -C "$H/projects/site" checkout -q main
git -C "$H/projects/site" branch -q -D elsewhere
printf 'half-done\n' >> "$H/projects/site/go.txt"
out=$(go_live run site 2>&1); rc=$?
expect_code 1 "$rc" "a clone with a changed tracked file"
assert_contains "$out" "has local changes" "the refusal says the clone has local changes"
git -C "$H/projects/site" checkout -q -- go.txt
printf 'stray\n' > "$H/projects/site/stray.txt"
out=$(go_live run site 2>&1); rc=$?
expect_code 1 "$rc" "a clone with an untracked file"
assert_contains "$out" "has local changes" "an untracked file is a local change"
rm "$H/projects/site/stray.txt"
assert_equals "$copy_before" "$(git -C "$U/Projects/site" rev-parse HEAD)" "a refused go-live leaves the captain's copy where it was"
assert_equals "$runs_before" "$(wc -l < "$GO_LIVE_TRACE" | tr -d ' ')" "a refused go-live runs no command"
go_live check site "$landed" 2>/dev/null && fail "a refused go-live records nothing live"
go_live run site >/dev/null || fail "go-live runs once the clone holds the landed commit with a clean tree"
assert_equals "$((runs_before + 1))" "$(wc -l < "$GO_LIVE_TRACE" | tr -d ' ')" "the command runs once the clone is clean"
go_live check site "$landed" || fail "the clean go-live records the commit live"
pass "fm-go-live: a command runs only from a clone on the landing branch at the landed commit with a clean tree"

# check is told the branch the work landed on: a branch other than the landing
# branch has nothing to make live yet, while the landing branch itself still
# needs a record.
landed=$(land site later.txt)
go_live check site "$landed" "$H/projects/site" release || fail "check passes work landed on a branch that does not go live"
go_live check site "$landed" "$H/projects/site" main 2>/dev/null && fail "check must refuse unlive work on the landing branch"
pass "fm-go-live: check holds only work landed on the landing branch"

# Only the newest live commit is live: a landed revert puts the tree back to an
# older live commit's, and still has to go live.
land back page.html good >/dev/null
go_live run back >/dev/null || fail "the first go-live"
land back page.html bad >/dev/null
go_live run back >/dev/null || fail "the go-live to take back"
git -C "$H/projects/back" revert --no-edit HEAD >/dev/null 2>&1 || fail "the revert fixture"
landed=$(git -C "$H/projects/back" rev-parse HEAD)
go_live check back "$landed" 2>/dev/null && fail "check must refuse a landed revert while the reverted commit is live"
assert_contains "$(go_live status back)" "landed but not live: 1" "status counts the landed revert as not live"
out=$(go_live run back); rc=$?
expect_code 0 "$rc" "the revert's go-live"
assert_contains "$(tail -1 "$GO_LIVE_TRACE")" "back $landed" "the command runs for the revert"
go_live check back "$landed" || fail "check passes the revert once it is live"
pass "fm-go-live: a landed revert is not live until its own go-live, whatever was live before"

# A reason stated before the newest go-live holds that commit only, never a
# later landing whose tree happens to match it.
held=$(land back page.html experiment)
go_live not-live back "$held" "an experiment" >/dev/null || fail "not-live records the experiment"
land back page.html settled >/dev/null
go_live run back >/dev/null || fail "the go-live after the experiment"
landed=$(land back page.html experiment)
go_live check back "$landed" 2>/dev/null && fail "an old reason must not answer for a new landing with the same tree"
assert_not_contains "$(go_live status back)" "stated reason" "status must not show the old reason for the new landing"
pass "fm-go-live: a not-live reason older than the live commit covers only the commit it named"

echo "# fm-go-live.test.sh: all assertions passed"
