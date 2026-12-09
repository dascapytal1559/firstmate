#!/usr/bin/env bash
# tests/fm-contract-gauges.test.sh - bin/fm-contract-gauges.sh, the nightly
# gauges of the life archive's module contract, driven through its CLI against
# a made-up archive history: a git clone whose commits carry fixed times, a
# contract record, modules arriving, a breaking step, shared services that
# change, and a branch merged in that renumbers a step. The script measures up
# to the real clock, so the history is written as if today were Thursday 11
# December 2026 and every date moves by whole days onto today's calendar: the
# figures, worked out by hand for that calendar, are the same on any day.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v node >/dev/null 2>&1 || { echo "skip: node absent"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "skip: jq absent"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-contract-gauges-tests)
trap fm_test_cleanup EXIT
GAUGES="$ROOT/bin/fm-contract-gauges.sh"
unset FM_DATA_OVERRIDE FM_PROJECTS_OVERRIDE
export TZ=Australia/Melbourne
HOME_DIR="$TMP_ROOT/fleet"
export FM_HOME="$HOME_DIR"
CLONE="$HOME_DIR/projects/life-archive"
SERIES="$HOME_DIR/data/contract-gauges/weekly.json"
TODAY=$(node -e 'const d = new Date(); console.log(d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0"))')
SHIFT_DAYS=$(node -e 'console.log((Date.parse(process.argv[1]) - Date.parse("2026-12-11")) / 864e5)' "$TODAY")
BRIEFING="$HOME_DIR/data/morning/$TODAY.md"
# on <YYYY-MM-DD as of 11 Dec 2026>: the same day on today's calendar
on() { node -e 'console.log(new Date(Date.parse(process.argv[1]) + Number(process.argv[2]) * 864e5).toISOString().slice(0, 10))' "$1" "$SHIFT_DAYS"; }
# days_ago <n>: the date n days before today
days_ago() { node -e 'console.log(new Date(Date.parse(process.argv[1]) - Number(process.argv[2]) * 864e5).toISOString().slice(0, 10))' "$TODAY" "$1"; }
# short <YYYY-MM-DD>: how the line names a day, "9 Dec"
short() { node -e 'const d = new Date(process.argv[1]); console.log(d.getUTCDate() + " " + ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"][d.getUTCMonth()])' "$1"; }
# span <first> <last>: how the line names a week, "2–8 Dec" or "30 Nov–6 Dec"
span() {
  local a b
  a=$(short "$1"); b=$(short "$2")
  if [ "${a#* }" = "${b#* }" ]; then printf '%s–%s\n' "${a%% *}" "$b"; else printf '%s–%s\n' "$a" "$b"; fi
}

g() { git -C "$CLONE" "$@"; }
# put <path> <text>: write a file of the clone
put() { mkdir -p "$(dirname "$CLONE/$1")" && printf '%s\n' "$2" > "$CLONE/$1"; }
# land <YYYY-MM-DD as of 11 Dec 2026> <time> <subject>: commit everything then
land() {
  local at
  at="$(on "$1") $2 +1100"
  g add -A
  GIT_AUTHOR_DATE="$at" GIT_COMMITTER_DATE="$at" g -c user.name=t -c user.email=t@example.invalid commit -q --no-verify -m "$3"
}
# record <entry>...: the contract record holding these entries, oldest first
RECORD=()
record() {
  RECORD+=("$@")
  local IFS=,
  put sdk/api.json "{\"history\":[${RECORD[*]}]}"
}
service() {  # <class> <members, one per line>
  printf 'import { serviceKey } from "life-archive/sdk/server.ts";\n\nexport class %s extends serviceKey<%s, {\n%s\n}>()("life-archive/%s") {}\n' "$1" "$1" "$2" "$1"
}

build_archive() {
  mkdir -p "$CLONE"
  g init -q -b main
  put modules/alpha/module.ts 'export default {};'
  put modules/beta/module.ts 'export default {};'
  put src/core.ts 'export const core = 1;'
  land 2026-11-10 10:00:00 'The archive'
  # the week from 11 Nov, before the contract: one module change alone, one with the core
  put modules/alpha/a.ts 'export const a = 1;'
  land 2026-11-12 10:00:00 'Alpha alone'
  put modules/alpha/a.ts 'export const a = 2;'
  put src/core.ts 'export const core = 2;'
  land 2026-11-13 10:00:00 'Alpha with the core'
  # 18 Nov: the contract's first version, so weeks start on Wednesdays
  record '{"version":"1.0.0"}'
  put src/sdkVersion.ts 'export const SDK_VERSION = "1.0.0";'
  land 2026-11-18 10:00:00 'The contract gets a version'
  # gamma arrives with a door made for it
  record '{"version":"1.1.0","added":{"server.ts":{"values":["newDoor"]}}}'
  put src/sdkVersion.ts 'export const SDK_VERSION = "1.1.0";'
  put modules/gamma/module.ts 'export default {};'
  put modules/gamma/x.ts 'import { newDoor } from "life-archive/sdk/server.ts";
export const x = newDoor;'
  land 2026-11-19 10:00:00 'Gamma arrives'
  # a step every module takes up is not made for gamma; a name in a comment is no use
  record '{"version":"1.2.0","added":{"server.ts":{"values":["commonThing","onlyInWords"]}}}'
  put src/sdkVersion.ts 'export const SDK_VERSION = "1.2.0";'
  put modules/alpha/a.ts 'export const a = commonThing;'
  put modules/beta/b.ts 'export const b = commonThing;'
  put modules/gamma/y.ts '// onlyInWords is named here and never used
export const y = commonThing;'
  land 2026-11-20 10:00:00 'commonThing for everyone'
  # a service beta asks of alpha, each keeping its copy
  put modules/alpha/services.ts "$(service Svc '  readonly get: () => string;
  readonly list: () => string[];')"
  put modules/beta/services.ts "$(service Svc '  readonly get: () => string;
  readonly list: () => string[];')"
  put modules/alpha/solo.ts 'export const solo = 1;'
  land 2026-11-21 10:00:00 'Beta asks alpha'
  # 26 Nov: a breaking step that edits two modules
  record '{"version":"2.0.0"}'
  put src/sdkVersion.ts 'export const SDK_VERSION = "2.0.0";'
  put modules/alpha/module.ts 'export default { v: 2 };'
  put modules/beta/module.ts 'export default { v: 2 };'
  land 2026-11-26 10:00:00 'Contract 2'
  put modules/delta/module.ts 'export default {};'
  land 2026-11-27 10:00:00 'Delta arrives'
  # 3 Dec: the shared service loses a member; epsilon arrives
  put modules/alpha/services.ts "$(service Svc '  readonly get: () => string;')"
  put modules/beta/services.ts "$(service Svc '  readonly get: () => string;')"
  land 2026-12-03 10:00:00 'Svc: list taken away'
  put modules/epsilon/module.ts 'export default {};'
  land 2026-12-03 11:00:00 'Epsilon arrives'
  # 4 Dec: it only grows
  put modules/alpha/services.ts "$(service Svc '  readonly get: () => string;
  readonly more: () => number;')"
  put modules/beta/services.ts "$(service Svc '  readonly get: () => string;
  readonly more: () => number;')"
  land 2026-12-04 10:00:00 'Svc: more'
  # 5 Dec: a service no other module asks for loses a member
  put modules/alpha/services.ts "$(service Svc '  readonly get: () => string;
  readonly more: () => number;')
$(service Solo '  readonly one: () => number;')"
  land 2026-12-05 09:00:00 'Solo'
  put modules/alpha/services.ts "$(service Svc '  readonly get: () => string;
  readonly more: () => number;')
$(service Solo '  readonly two: () => number;')"
  land 2026-12-05 09:30:00 'Solo reshaped'
  put modules/zeta/module.ts 'export default {};'
  land 2026-12-05 10:00:00 'Zeta arrives'
  # a branch numbers a breaking step on 6 Dec; the merge on 9 Dec renumbers it and edits beta itself
  g checkout -q -b review
  record '{"version":"3.0.0","shapes":{"sha256":"branch"}}'
  put src/sdkVersion.ts 'export const SDK_VERSION = "3.0.0";'
  land 2026-12-06 10:00:00 'Review: contract 3'
  g checkout -q main
  put src/core.ts 'export const core = 3;'
  land 2026-12-07 10:00:00 'Core'
  GIT_AUTHOR_DATE="$(on 2026-12-09) 10:00:00 +1100" GIT_COMMITTER_DATE="$(on 2026-12-09) 10:00:00 +1100" \
    g -c user.name=t -c user.email=t@example.invalid merge -q --no-ff --no-commit review >/dev/null 2>&1
  RECORD[${#RECORD[@]}-1]='{"version":"3.0.0","shapes":{"sha256":"merged"}}'
  record
  put modules/beta/module.ts 'export default { v: 3 };'
  land 2026-12-09 10:00:00 'Merge the review'
  put modules/beta/b.ts 'export const b = 3;'
  land 2026-12-10 10:00:00 'Beta alone'
}

build_archive
HEAD_BEFORE=$(g rev-parse HEAD)

week() { jq -c --arg s "$1" ".weeks[] | select(.start == \$s) | $2" "$SERIES"; }

test_the_four_gauges_by_week() {
  local out
  out=$("$GAUGES" 2>&1)
  expect_code 0 "$?" "a measured run succeeds"
  assert_equals "[\"$(on 2026-11-11)\",\"$(on 2026-11-18)\",\"$(on 2026-11-25)\",\"$(on 2026-12-02)\",\"$(on 2026-12-09)\"]" "$(jq -c '[.weeks[].start]' "$SERIES")" "weeks start on the first step's weekday, from the first full week"
  assert_equals '[null,null,1,2,50]' "$(week "$(on 2026-11-11)" '[.newModules, .forcedEdits, .alone, .moduleCommits, .aloneShare]')" "before the contract only the module changes count"
  assert_equals '[{"module":"gamma","steps":1,"versions":["1.1.0"]}]' "$(week "$(on 2026-11-18)" '[.newModules[] | {module, steps, versions}]')" "a step counts for a new module that uses what it added, not one every module took up"
  assert_equals '[2,["alpha","beta"]]' "$(week "$(on 2026-11-25)" '[.forcedEdits, .breakingSteps[0].modules]')" "a breaking step forces the modules its commit edits"
  assert_equals '[1,"life-archive/Svc",["Svc.list"]]' "$(week "$(on 2026-12-02)" '[.breakingBetweenModules, .breakingChanges[0].services[0].service, .breakingChanges[0].services[0].taken]')" "only a shared service's lost member counts, not a growth or an unshared service"
  assert_equals '[0,1]' "$(week "$(on 2026-12-02)" '[.forcedEdits, .noneNeededRun]')" "the step numbered on the branch is not counted where the branch made it"
  assert_equals '[1,"3.0.0",["beta"]]' "$(week "$(on 2026-12-09)" '[.forcedEdits, .breakingSteps[0].version, .breakingSteps[0].modules]')" "it lands with the merge, forcing what the merge itself edited"
  assert_equals '[3,false,2]' "$(week "$(on 2026-12-09)" '[.days, .complete, .noneNeededRun]')" "this week so far, with two finished arrivals in a row that needed nothing"
  assert_equals '["gamma","delta","epsilon","zeta"]' "$(jq -c '[.arrivals[].module]' "$SERIES")" "the modules there at the start never arrive"
  assert_equals "$(g rev-parse HEAD)" "$(jq -r .head "$SERIES")" "the series names the commit it read"
  assert_contains "$out" "Module contract:" "it prints its line"
  pass "fm-contract-gauges: the four gauges, week by week"
}

test_one_line_in_the_morning_briefing() {
  local line
  line=$(grep -F '**Module contract:**' "$BRIEFING")
  assert_contains "$line" "- **Module contract:** $(span "$(on 2026-12-02)" "$(on 2026-12-08)"), with this week so far (from $(short "$(on 2026-12-09)"), 3 of 7 days) in brackets." "it leads with the last full week"
  assert_contains "$line" 'epsilon 0, zeta 0 so far (none arrived); 1 in a row needed none, the bar is 3 (2).' "the new modules and the run"
  assert_contains "$line" 'Module edits forced by the core: 0 (1).' "forced edits"
  assert_contains "$line" 'Module changes that touched nothing else: 67%, 4 of 6 (100%, 1 of 1).' "the share alone"
  assert_contains "$line" 'Changes that changed or took away what another module uses: 1 (0).' "changes between modules"
  "$GAUGES" >/dev/null 2>&1
  assert_equals '1 1' "$(grep -cx '## Module contract' "$BRIEFING") $(grep -cF '**Module contract:**' "$BRIEFING")" "a second run that night adds neither the heading nor the line again"
  assert_equals "$HEAD_BEFORE" "$(g rev-parse HEAD)" "the archive's branch is untouched"
  assert_equals "" "$(g status --porcelain)" "and so is its working copy"
  pass "fm-contract-gauges: one line a night in the morning briefing, the archive read only"
}

test_no_write_and_nothing_to_measure() {
  local out
  rm -rf "$HOME_DIR/data"
  out=$("$GAUGES" --no-write 2>&1)
  expect_code 0 "$?" "--no-write runs"
  assert_contains "$out" "\"weekStartsOn\": \"$(on 2026-11-18)\"" "it prints the series"
  [ ! -e "$HOME_DIR/data" ] || fail "--no-write wrote $HOME_DIR/data"
  out=$(FM_PROJECTS_OVERRIDE="$TMP_ROOT/none" "$GAUGES" 2>&1)
  expect_code 0 "$?" "a home with no life archive has nothing to measure"
  assert_contains "$out" "nothing to measure" "and says so"
  [ ! -e "$HOME_DIR/data" ] || fail "a home with nothing to measure wrote $HOME_DIR/data"
  pass "fm-contract-gauges: --no-write and a home with no archive write nothing"
}

test_a_history_it_cannot_read() {
  local out bad="$TMP_ROOT/bad"
  mkdir -p "$bad/life-archive"
  git -C "$bad/life-archive" init -q -b main
  printf 'x\n' > "$bad/life-archive/README.md"
  git -C "$bad/life-archive" add -A
  git -C "$bad/life-archive" -c user.name=t -c user.email=t@example.invalid commit -q -m one
  out=$(FM_PROJECTS_OVERRIDE="$bad" "$GAUGES" 2>&1)
  expect_code 1 "$?" "a clone with no contract record fails"
  assert_contains "$(cat "$BRIEFING")" '- **Module contract:** could not be measured: no contract record (sdk/api.json) on HEAD' "the morning briefing says why"
  "$GAUGES" --bogus >/dev/null 2>&1
  expect_code 2 "$?" "an unknown flag is invalid use"
  pass "fm-contract-gauges: a history it cannot read is reported, and invalid use exits 2"
}

# young <name> <days before today the archive began> <days before today of the contract's first version>:
# a clone with one module and a contract record, then a run writing into its own data folder; prints the line
young() {
  local dir="$TMP_ROOT/young-$1" at
  mkdir -p "$dir/projects/life-archive"
  git -C "$dir/projects/life-archive" init -q -b main
  mkdir -p "$dir/projects/life-archive/modules/alpha" "$dir/projects/life-archive/sdk"
  printf 'export default {};\n' > "$dir/projects/life-archive/modules/alpha/module.ts"
  git -C "$dir/projects/life-archive" add -A
  at="$(days_ago "$2") 10:00:00 +1100"
  GIT_AUTHOR_DATE="$at" GIT_COMMITTER_DATE="$at" git -C "$dir/projects/life-archive" -c user.name=t -c user.email=t@example.invalid commit -q -m archive
  printf '{"history":[{"version":"1.0.0"}]}\n' > "$dir/projects/life-archive/sdk/api.json"
  git -C "$dir/projects/life-archive" add -A
  at="$(days_ago "$3") 11:00:00 +1100"
  GIT_AUTHOR_DATE="$at" GIT_COMMITTER_DATE="$at" git -C "$dir/projects/life-archive" -c user.name=t -c user.email=t@example.invalid commit -q -m contract
  FM_PROJECTS_OVERRIDE="$dir/projects" FM_DATA_OVERRIDE="$dir/data" "$GAUGES" >"$dir/out" 2>&1
  expect_code 0 "$?" "$1: a young history is measured: $(cat "$dir/out")"
  grep -F '**Module contract:**' "$dir/data/morning/$TODAY.md"
}

test_a_young_history() {
  assert_equals '- **Module contract:** no full week of the contract measured yet.' "$(young same-day 1 1)" \
    "an archive whose first commit and first contract version share a day has no full week yet"
  assert_equals '- **Module contract:** no full week of the contract measured yet.' "$(young before-contract 20 3)" \
    "a last full week from before the contract's first version is not reported as the contract's"
  assert_contains "$(young seventh-day 30 13)" \
    "$(span "$(days_ago 13)" "$(days_ago 7)"), with this week so far (from $(short "$(days_ago 6)"), 7 of 7 days) in brackets." \
    "on a week's seventh day the week is still this week so far, and the week before it is the last full one"
  pass "fm-contract-gauges: a young history and a week's last day are reported as they stand"
}

fm_test_run \
  test_the_four_gauges_by_week \
  test_one_line_in_the_morning_briefing \
  test_no_write_and_nothing_to_measure \
  test_a_history_it_cannot_read \
  test_a_young_history
