#!/usr/bin/env bash
# tests/fm-osv-scan.test.sh - bin/fm-osv-scan.sh, the nightly OSV-Scanner pass
# over every registered project's lockfiles, driven through its CLI against
# fixture git clones and a fixture osv-scanner on PATH that answers from
# canned reports. No case reaches the network.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v jq >/dev/null 2>&1 || { echo "skip: jq absent"; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-osv-scan-tests)
trap fm_test_cleanup EXIT
SCAN="$ROOT/bin/fm-osv-scan.sh"
unset FM_DATA_OVERRIDE FM_PROJECTS_OVERRIDE
HOME_DIR="$TMP_ROOT/fleet"
export FM_HOME="$HOME_DIR"
LOG="$HOME_DIR/data/security/log.md"
BRIEFING="$HOME_DIR/data/morning/$(date +%F).md"
FAKEBIN=$(fm_fakebin "$TMP_ROOT")
export FAKE_OSV_DIR="$TMP_ROOT/osv" FAKE_OSV_LOG="$TMP_ROOT/osv.log" FAKE_OSV_PROJECTS="$HOME_DIR/projects"
export PATH="$FAKEBIN:$PATH"
# The nightly step runs under whatever bash the scheduler finds, which on macOS
# is /bin/bash 3.2, so every case runs the scan under /bin/bash when it exists.
SCAN_SHELL=bash
[ -x /bin/bash ] && SCAN_SHELL=/bin/bash
scan() { "$SCAN_SHELL" "$SCAN" "$@"; }

cat > "$FAKEBIN/osv-scanner" <<'SH'
#!/usr/bin/env bash
# Fixture osv-scanner: records its arguments, then answers for the project the
# first lockfile belongs to from $FAKE_OSV_DIR/<project>.json (exit 1) or with
# no findings (exit 0); <project>.exit overrides the exit status. Like the real
# scanner, it drops a finding whose id the config lists under IgnoredVulns, as
# [[IgnoredVulns]] entries or the inline IgnoredVulns = [...] form: the
# --config file when one is given, else an osv-scanner.toml beside the lockfile.
printf '%s\n' "$*" >> "$FAKE_OSV_LOG"
first= config=
while [ $# -gt 0 ]; do
  [ "$1" = --config ] && config=$2
  [ "$1" = -L ] && [ -z "$first" ] && first=$2
  shift
done
[ -n "$config" ] || config="${first%/*}/osv-scanner.toml"
rel=${first#"$FAKE_OSV_PROJECTS"/}
project=${rel%%/*}
[ "$rel" = "$first" ] && project=HOME
if [ -f "$FAKE_OSV_DIR/$project.exit" ]; then
  echo "fixture failure" >&2
  exit "$(cat "$FAKE_OSV_DIR/$project.exit")"
fi
if [ -f "$FAKE_OSV_DIR/$project.json" ]; then
  ignored=$(awk '
    /^[ \t]*\[/ { section = $0; next }
    { line = $0 }
    (section ~ /^[ \t]*\[\[IgnoredVulns\]\]/ && line ~ /^[ \t]*id[ \t]*=/) || line ~ /^[ \t]*IgnoredVulns[ \t]*=/ {
      while (match(line, /id[ \t]*=[ \t]*"[^"]*"/)) {
        id = substr(line, RSTART, RLENGTH); sub(/^id[ \t]*=[ \t]*"/, "", id); sub(/"$/, "", id); print id
        line = substr(line, RSTART + RLENGTH)
      }
    }' "$config" 2>/dev/null | jq -Rsc 'split("\n") | map(select(. != ""))')
  jq -c --argjson ig "${ignored:-[]}" '.results[].packages |= map(.groups |= map(select(any(.ids[]; . as $i | $ig | index($i)) | not)) | select(.groups | length > 0))' \
    "$FAKE_OSV_DIR/$project.json"
  exit 1
fi
printf '{"results":[]}'
exit 0
SH
chmod 0755 "$FAKEBIN/osv-scanner"

# report <project> <eco> <name> <version> <group>... where a group is ids
# joined by "/"; prints an osv-scanner JSON report.
report() {
  local project=$1 eco=$2 name=$3 version=$4 groups='[]' g
  shift 4
  for g in "$@"; do
    groups=$(printf '%s' "$groups" | jq -c --arg g "$g" '. + [{ids: ($g | split("/"))}]')
  done
  jq -cn --arg p "$FAKE_OSV_PROJECTS/$project/package-lock.json" --arg e "$eco" --arg n "$name" --arg v "$version" --argjson g "$groups" \
    '{results: [{source: {path: $p, type: "lockfile"}, packages: [{package: {name: $n, version: $v, ecosystem: $e}, groups: $g, vulnerabilities: []}]}]}'
}

# clone <project> <tracked-file>...: a git clone under projects/ tracking the files.
clone() {
  local dir="$HOME_DIR/projects/$1" f
  shift
  fm_git_init_commit "$dir"
  for f in "$@"; do
    mkdir -p "$dir/$(dirname "$f")"
    printf '{}\n' > "$dir/$f"
    git -C "$dir" add "$f"
  done
  git -C "$dir" -c user.name=t -c user.email=t@example.invalid commit -qm lockfiles
}

fresh() {
  rm -rf "$HOME_DIR" "$FAKE_OSV_DIR" "$FAKE_OSV_LOG"
  mkdir -p "$HOME_DIR/data" "$FAKE_OSV_DIR"
  cat > "$HOME_DIR/data/projects.md" <<'MD'
# Fleet project registry
- shop [local-only +yolo] - A shop (added 2026-01-01)
- tools - Some tools (added 2026-01-02)
- oldie [local-only] - RETIRED 2026-02-02: kept read-only
MD
  clone shop package-lock.json .repos/vendored/package-lock.json docs/notes.md
  clone tools go.mod requirements-dev.txt
  clone oldie package-lock.json
  printf '{}\n' > "$HOME_DIR/projects/shop/yarn.lock"   # untracked
}

test_new_findings_are_logged_and_briefed_once() {
  fresh
  report shop npm left-pad 1.0.0 GHSA-aaaa-bbbb-cccc MAL-2099-7 > "$FAKE_OSV_DIR/shop.json"
  report tools Go golang.org/x/net 0.1.0 GO-2099-1/CVE-2099-1 > "$FAKE_OSV_DIR/tools.json"
  local out
  out=$(scan)
  expect_code 0 "$?" "a scan with findings succeeds"
  assert_contains "$out" "2 projects scanned, 2 new rows" "the summary counts the night"
  assert_grep "| malware | shop: npm left-pad@1.0.0 | nightly OSV scan: GHSA-aaaa-bbbb-cccc, MAL-2099-7 | open |" "$LOG" "a malware finding is logged as malware"
  assert_grep "| advisory | tools: Go golang.org/x/net@0.1.0 | nightly OSV scan: CVE-2099-1/GO-2099-1 | open |" "$LOG" "an advisory keeps its aliases together"
  assert_grep "## Dependency scan" "$BRIEFING" "the briefing gets the heading"
  assert_grep "- **Dependency scan:** MALWARE in 1 package versions (shop); 1 package versions with new advisories (tools); rows in data/security/log.md." "$BRIEFING" "malware leads the briefing line"
  out=$(scan)
  expect_code 0 "$?" "a second night succeeds"
  assert_contains "$out" "nothing new" "known findings are not news"
  assert_equals 2 "$(grep -c '^| 20' "$LOG")" "no row is repeated"
  pass "fm-osv-scan: new findings are logged and briefed once"
}

test_only_new_ids_for_a_known_version_are_logged() {
  fresh
  report tools Go golang.org/x/net 0.1.0 GO-2099-1/CVE-2099-1 > "$FAKE_OSV_DIR/tools.json"
  scan >/dev/null
  # The same issue under a new alias set, plus one new issue.
  report tools Go golang.org/x/net 0.1.0 GO-2099-1/CVE-2099-1/GHSA-xxxx-yyyy-zzzz GO-2099-2 > "$FAKE_OSV_DIR/tools.json"
  scan >/dev/null
  assert_equals 2 "$(grep -c 'tools: Go golang.org/x/net@0.1.0' "$LOG")" "the second night adds one row"
  assert_grep "| advisory | tools: Go golang.org/x/net@0.1.0 | nightly OSV scan: GO-2099-2 | open |" "$LOG" "only the new issue is in it"
  pass "fm-osv-scan: a known package version logs only its new findings"
}

test_lockfile_selection() {
  fresh
  scan >/dev/null
  local shop tools
  shop=$(grep "/shop/" "$FAKE_OSV_LOG")
  tools=$(grep "/tools/" "$FAKE_OSV_LOG")
  assert_contains "$shop" "--no-resolve" "versions are never guessed"
  assert_contains "$shop" "-L $HOME_DIR/projects/shop/package-lock.json" "a tracked lockfile is scanned"
  assert_not_contains "$shop" ".repos" "a lockfile under a dot folder is left out"
  assert_not_contains "$shop" "yarn.lock" "an untracked lockfile is left out"
  assert_contains "$tools" "-L $HOME_DIR/projects/tools/go.mod" "go.mod stands for a Go module"
  assert_contains "$tools" "-L $HOME_DIR/projects/tools/requirements-dev.txt" "every requirements file counts"
  assert_no_grep "/oldie/" "$FAKE_OSV_LOG" "a retired project is not scanned"
  pass "fm-osv-scan: tracked lockfiles of live projects are scanned, vendored ones are not"
}

test_failures_are_reported_not_silent() {
  fresh
  rm -rf "$HOME_DIR/projects/tools"
  printf '127\n' > "$FAKE_OSV_DIR/shop.exit"
  local out
  out=$(scan 2>&1)
  expect_code 1 "$?" "a project that cannot be scanned fails the step"
  assert_contains "$out" "tools: registered, but there is no clone" "a missing clone is named"
  assert_grep "- **Dependency scan failed for shop:** osv-scanner exited 127: fixture failure" "$BRIEFING" "a scanner error reaches the briefing"
  assert_grep "- **Dependency scan failed for tools:**" "$BRIEFING" "a missing clone reaches the briefing"
  assert_absent "$LOG" "a failure is not a security event"
  pass "fm-osv-scan: a project that cannot be scanned is reported, never passed"
}

# A failure-only night and a findings-only night each leave one array empty;
# both must still reach the briefing, and --no-write must print them.
test_a_night_with_only_failures_or_only_findings_is_briefed() {
  fresh
  rm -rf "$HOME_DIR/projects/tools"
  local out
  out=$(scan --no-write 2>/dev/null)
  expect_code 1 "$?" "a dry run with a failure fails"
  assert_contains "$out" "would brief: - **Dependency scan failed for tools:**" "a dry run shows the failure"
  scan >/dev/null 2>&1
  expect_code 1 "$?" "a failure-only night fails the step"
  assert_grep "- **Dependency scan failed for tools:** registered, but there is no clone" "$BRIEFING" "a failure-only night reaches the briefing"
  fresh
  report shop npm left-pad 1.0.0 GHSA-aaaa-bbbb-cccc > "$FAKE_OSV_DIR/shop.json"
  out=$(scan --no-write)
  expect_code 0 "$?" "a dry run with findings succeeds"
  assert_contains "$out" "would log: advisory | shop: npm left-pad@1.0.0" "a dry run shows the row"
  scan >/dev/null
  expect_code 0 "$?" "a findings-only night succeeds"
  assert_grep "| advisory | shop: npm left-pad@1.0.0 | nightly OSV scan: GHSA-aaaa-bbbb-cccc | open |" "$LOG" "a findings-only night logs its row"
  assert_grep "- **Dependency scan:** 1 package versions with new advisories (shop)" "$BRIEFING" "a findings-only night reaches the briefing"
  pass "fm-osv-scan: a night with only failures or only findings is still briefed"
}

# A briefing line is skipped only when the same label is already there, not
# when an earlier line's label merely starts with it.
test_a_briefing_line_is_not_hidden_by_a_longer_label() {
  fresh
  mkdir -p "${BRIEFING%/*}"
  printf '## Dependency scan\n\n- **Dependency scan failed for tools2:** earlier\n' > "$BRIEFING"
  rm -rf "$HOME_DIR/projects/tools"
  report shop npm left-pad 1.0.0 MAL-2099-9 > "$FAKE_OSV_DIR/shop.json"
  scan >/dev/null 2>&1
  assert_grep "- **Dependency scan failed for tools:** registered, but there is no clone" "$BRIEFING" "a project's failure is briefed beside a longer name's"
  assert_grep "- **Dependency scan:** MALWARE in 1 package versions (shop)" "$BRIEFING" "the night's summary is briefed after an earlier failure line"
  scan >/dev/null 2>&1
  assert_equals 1 "$(grep -c -F -- '- **Dependency scan failed for tools:**' "$BRIEFING")" "the same failure is briefed once"
  pass "fm-osv-scan: a briefing line is matched by its whole label"
}

# osv-scanner reads a ranged requirements line such as "flask>=0.10" as its
# lower bound; that version is a guess, so only exactly pinned lines count.
test_only_exact_requirement_pins_are_logged() {
  fresh
  local req="$HOME_DIR/projects/tools/requirements-dev.txt"
  printf 'flask>=0.10\nRequests[socks] == 2.0.0  # pinned\nmarkupsafe==2.0.1 \\\n    --hash=sha256:aaaa \\\n    --hash=sha256:bbbb\njinja2==3.0.0 --hash=sha256:cccc\n-r requirements/base.txt\n--constraint=requirements/constraints.txt\n' > "$req"
  mkdir -p "$HOME_DIR/projects/tools/requirements"
  printf 'django==3.2.0\nclick>=7\n-r ../requirements-dev.txt\n' > "$HOME_DIR/projects/tools/requirements/base.txt"
  printf 'urllib3==1.26.0\n' > "$HOME_DIR/projects/tools/requirements/constraints.txt"
  git -C "$HOME_DIR/projects/tools" add requirements
  git -C "$HOME_DIR/projects/tools" -c user.name=t -c user.email=t@example.invalid commit -qam requirements
  jq -cn --arg p "$req" '{results: [{source: {path: $p, type: "lockfile"}, packages: [
      {package: {name: "flask", version: "0.10", ecosystem: "PyPI"}, groups: [{ids: ["PYSEC-2099-1"]}], vulnerabilities: []},
      {package: {name: "requests", version: "2.0.0", ecosystem: "PyPI"}, groups: [{ids: ["PYSEC-2099-2"]}], vulnerabilities: []},
      {package: {name: "markupsafe", version: "2.0.1", ecosystem: "PyPI"}, groups: [{ids: ["PYSEC-2099-3"]}], vulnerabilities: []},
      {package: {name: "jinja2", version: "3.0.0", ecosystem: "PyPI"}, groups: [{ids: ["PYSEC-2099-4"]}], vulnerabilities: []},
      {package: {name: "Django", version: "3.2.0", ecosystem: "PyPI"}, groups: [{ids: ["PYSEC-2099-5"]}], vulnerabilities: []},
      {package: {name: "click", version: "7", ecosystem: "PyPI"}, groups: [{ids: ["PYSEC-2099-6"]}], vulnerabilities: []}]}]}' \
    > "$FAKE_OSV_DIR/tools.json"
  scan >/dev/null
  expect_code 0 "$?" "the scan succeeds"
  assert_no_grep "flask" "$LOG" "a ranged requirement was scanned at a guessed version"
  assert_grep "| advisory | tools: PyPI requests@2.0.0 | nightly OSV scan: PYSEC-2099-2 | open |" "$LOG" "an exact pin is still scanned"
  assert_grep "| advisory | tools: PyPI markupsafe@2.0.1 | nightly OSV scan: PYSEC-2099-3 | open |" "$LOG" "a hash-pinned line continued onto --hash lines was dropped"
  assert_grep "| advisory | tools: PyPI jinja2@3.0.0 | nightly OSV scan: PYSEC-2099-4 | open |" "$LOG" "a pin with an inline --hash was dropped"
  assert_grep "| advisory | tools: PyPI Django@3.2.0 | nightly OSV scan: PYSEC-2099-5 | open |" "$LOG" "a pin in a file included with -r was dropped"
  assert_no_grep "click" "$LOG" "a ranged line in an included file was scanned at a guessed version"
  pass "fm-osv-scan: a ranged requirements line is never guessed at, an exact pin is scanned"
}

# A finding already logged as an advisory that OSV later merges with a MAL-
# entry is malware news: it is logged again as malware and leads the briefing.
test_an_advisory_that_becomes_malware_is_logged_again() {
  fresh
  report shop npm left-pad 1.0.0 GHSA-aaaa-bbbb-cccc > "$FAKE_OSV_DIR/shop.json"
  scan >/dev/null
  assert_grep "| advisory | shop: npm left-pad@1.0.0 | nightly OSV scan: GHSA-aaaa-bbbb-cccc | open |" "$LOG" "night one logs the advisory"
  rm -f "$BRIEFING"
  report shop npm left-pad 1.0.0 GHSA-aaaa-bbbb-cccc/MAL-2099-1 > "$FAKE_OSV_DIR/shop.json"
  scan >/dev/null
  assert_grep "| malware | shop: npm left-pad@1.0.0 | nightly OSV scan: GHSA-aaaa-bbbb-cccc/MAL-2099-1 | open |" "$LOG" "the advisory now marked as malware was not logged as malware"
  assert_grep "- **Dependency scan:** MALWARE in 1 package versions (shop)" "$BRIEFING" "the malware was not briefed"
  scan >/dev/null
  assert_equals 2 "$(grep -c 'shop: npm left-pad@1.0.0' "$LOG")" "the malware row is written once"
  pass "fm-osv-scan: an advisory OSV later marks as malware is logged again as malware"
}

# git quotes a path with non-ASCII characters unless asked not to; such a
# lockfile is scanned like any other.
test_a_lockfile_under_a_non_ascii_folder_is_scanned() {
  fresh
  local dir="$HOME_DIR/projects/tools/caf\303\251"
  dir=$(printf '%b' "$dir")
  mkdir -p "$dir"
  printf '{}\n' > "$dir/package-lock.json"
  git -C "$HOME_DIR/projects/tools" add .
  git -C "$HOME_DIR/projects/tools" -c user.name=t -c user.email=t@example.invalid commit -qm accent
  scan >/dev/null
  assert_grep "-L $dir/package-lock.json" "$FAKE_OSV_LOG" "a lockfile under a non-ASCII folder was not scanned"
  pass "fm-osv-scan: a lockfile under a non-ASCII folder is scanned"
}

test_no_write_and_missing_scanner() {
  fresh
  report shop npm left-pad 1.0.0 GHSA-aaaa-bbbb-cccc > "$FAKE_OSV_DIR/shop.json"
  local out
  out=$(scan --no-write)
  expect_code 0 "$?" "a dry run succeeds"
  assert_contains "$out" "would log: advisory | shop: npm left-pad@1.0.0 | nightly OSV scan: GHSA-aaaa-bbbb-cccc" "the row is shown"
  assert_absent "$LOG" "a dry run writes no log"
  assert_absent "$BRIEFING" "a dry run writes no briefing"
  out=$(PATH="$(fm_test_base_path_sans "$PATH" osv-scanner)" scan 2>&1)
  expect_code 1 "$?" "a missing scanner fails the step"
  assert_contains "$out" "osv-scanner is not on PATH" "the missing scanner is named"
  scan --bogus >/dev/null 2>&1
  expect_code 2 "$?" "an unknown argument is a usage error"
  pass "fm-osv-scan: --no-write writes nothing, and a missing scanner is a failure"
}

test_the_homes_own_repository_is_scanned() {
  fresh
  printf -- '- fleet [local-only] - This home (added 2026-01-03)\n' >> "$HOME_DIR/data/projects.md"
  git -C "$HOME_DIR" init -q -b main
  printf '{}\n' > "$HOME_DIR/package-lock.json"
  git -C "$HOME_DIR" add package-lock.json
  report HOME npm self-dep 2.0.0 GHSA-1111-2222-3333 > "$FAKE_OSV_DIR/HOME.json"
  scan >/dev/null
  assert_grep "| advisory | fleet: npm self-dep@2.0.0 |" "$LOG" "the home's own lockfile is scanned under its registry name"
  pass "fm-osv-scan: a project named like the home is the home's own repository"
}

test_only_the_homes_exceptions_silence_a_finding() {
  fresh
  report shop npm left-pad 1.0.0 GHSA-aaaa-bbbb-cccc > "$FAKE_OSV_DIR/shop.json"
  report tools Go golang.org/x/net 0.1.0 GO-2099-1 > "$FAKE_OSV_DIR/tools.json"
  # The project's own config tries to silence its finding.
  printf '[[IgnoredVulns]]\nid = "GHSA-aaaa-bbbb-cccc"\nreason = "not us"\n' > "$HOME_DIR/projects/shop/osv-scanner.toml"
  scan >/dev/null
  expect_code 0 "$?" "a scan with no home exceptions succeeds"
  assert_grep "| advisory | shop: npm left-pad@1.0.0 |" "$LOG" "a project's own osv-scanner.toml must not silence its finding"
  assert_contains "$(grep "/shop/" "$FAKE_OSV_LOG")" "--config " "every scan names a config of the home's own, replacing the project's"

  # An exception the home lists with the captain's word silences it everywhere.
  fresh
  report tools Go golang.org/x/net 0.1.0 GO-2099-1 GO-2099-2 > "$FAKE_OSV_DIR/tools.json"
  mkdir -p "$HOME_DIR/config"
  printf '[[IgnoredVulns]]\nid = "GO-2099-1"\nreason = "8 Dec 2026, captain: fine until the next release"\n' > "$HOME_DIR/config/osv-scanner.toml"
  scan >/dev/null
  assert_grep "| advisory | tools: Go golang.org/x/net@0.1.0 | nightly OSV scan: GO-2099-2 | open |" "$LOG" "the home's exception silences only its own id"
  assert_grep "--config $HOME_DIR/config/osv-scanner.toml" "$FAKE_OSV_LOG" "the home's exception list is the scanner's config"

  # An exception with no reason is not his word: the scan stops.
  fresh
  report tools Go golang.org/x/net 0.1.0 GO-2099-1 > "$FAKE_OSV_DIR/tools.json"
  mkdir -p "$HOME_DIR/config"
  printf '[[IgnoredVulns]]\nid = "GO-2099-1"\nreason = "8 Dec: yes"\n\n[[IgnoredVulns]]\nid = "GO-2099-9"\nreason = " "\n' > "$HOME_DIR/config/osv-scanner.toml"
  local out
  out=$(scan 2>&1)
  expect_code 1 "$?" "an exception with no reason fails the step"
  assert_contains "$out" "with no reason recording the captain's word" "the failure says why"
  assert_absent "$FAKE_OSV_LOG" "no project is scanned under an unapproved exception"
  assert_grep "- **Dependency scan failed for all:**" "$BRIEFING" "the stopped scan reaches the briefing"

  # The inline form silences a finding in the real scanner just the same, but
  # has no entry of its own to hold his word, so it stops the scan too.
  local inline
  for inline in 'IgnoredVulns = [{ id = "GO-2099-1" }]' \
    'ignoredvulns = [{ id = "GO-2099-1", reason = "8 Dec: yes" }]' \
    'PackageOverrides = [{ name = "golang.org/x/net", ignore = true }]'; do
    fresh
    report tools Go golang.org/x/net 0.1.0 GO-2099-1 > "$FAKE_OSV_DIR/tools.json"
    mkdir -p "$HOME_DIR/config"
    printf '%s\n\n[[IgnoredVulns]]\nid = "GO-2099-9"\nreason = "8 Dec: yes"\n' "$inline" > "$HOME_DIR/config/osv-scanner.toml"
    out=$(scan 2>&1)
    expect_code 1 "$?" "an inline exception fails the step: $inline"
    assert_contains "$out" "with no reason recording the captain's word" "the inline failure says why: $inline"
    assert_absent "$FAKE_OSV_LOG" "no project is scanned under an inline exception: $inline"
  done
  pass "fm-osv-scan: only the home's exception list, each entry with his word, can silence a finding"
}

# osv-scanner's PackageOverrides entry takes its license and vulnerability
# settings as dotted keys, and TOML lets the same keys be written as a
# [PackageOverrides.license] sub-table of the entry above it: that sub-table is
# part of the entry, and a reason inside it is the sub-table's, not the entry's.
test_a_package_override_sub_table_belongs_to_its_entry() {
  local out
  fresh
  report tools Go golang.org/x/net 0.1.0 GO-2099-1 > "$FAKE_OSV_DIR/tools.json"
  mkdir -p "$HOME_DIR/config"
  printf '[[PackageOverrides]]\nname = "golang.org/x/net"\necosystem = "Go"\nreason = "8 Dec: license checked by hand"\n\n[PackageOverrides.license]\noverride = ["MIT"]\n' \
    > "$HOME_DIR/config/osv-scanner.toml"
  out=$(scan 2>&1)
  expect_code 0 "$?" "an entry with its reason and a license sub-table is approved: $out"
  assert_grep "--config $HOME_DIR/config/osv-scanner.toml" "$FAKE_OSV_LOG" "the approved exception list is the scanner's config"

  fresh
  report tools Go golang.org/x/net 0.1.0 GO-2099-1 > "$FAKE_OSV_DIR/tools.json"
  mkdir -p "$HOME_DIR/config"
  printf '[[PackageOverrides]]\nname = "golang.org/x/net"\necosystem = "Go"\n\n[PackageOverrides.vulnerability]\nignore = true\nreason = "8 Dec: yes"\n' \
    > "$HOME_DIR/config/osv-scanner.toml"
  out=$(scan 2>&1)
  expect_code 1 "$?" "an entry whose only reason sits in its sub-table fails the step"
  assert_contains "$out" "with no reason recording the captain's word" "the failure says why"
  assert_absent "$FAKE_OSV_LOG" "no project is scanned under an entry without its own reason"
  pass "fm-osv-scan: a dotted sub-table belongs to its entry, whose own reason still decides"
}

fm_test_run \
  test_new_findings_are_logged_and_briefed_once \
  test_only_new_ids_for_a_known_version_are_logged \
  test_lockfile_selection \
  test_failures_are_reported_not_silent \
  test_a_night_with_only_failures_or_only_findings_is_briefed \
  test_a_briefing_line_is_not_hidden_by_a_longer_label \
  test_only_exact_requirement_pins_are_logged \
  test_an_advisory_that_becomes_malware_is_logged_again \
  test_a_lockfile_under_a_non_ascii_folder_is_scanned \
  test_no_write_and_missing_scanner \
  test_the_homes_own_repository_is_scanned \
  test_only_the_homes_exceptions_silence_a_finding \
  test_a_package_override_sub_table_belongs_to_its_entry
