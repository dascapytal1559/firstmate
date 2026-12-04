#!/usr/bin/env bash
# Behavioral coverage for bin/fm-protocol-core-check.sh: every always-loaded
# supervision core file must still match the upstream protocol file it was
# derived from, so an upstream change to that file fails here until the core is
# reviewed and its recorded hash moved.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-protocol-core-check)
CHECK="$ROOT/bin/fm-protocol-core-check.sh"

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    sha256sum "$1" | awk '{ print $1 }'
  fi
}

# A checkout with one protocol source and one core derived from it.
make_world() {  # <name>
  local world="$TMP_ROOT/$1"
  mkdir -p "$world/docs/supervision-protocols/core"
  printf 'Mode: test protocol.\n1. Drain first.\n' > "$world/docs/supervision-protocols/claude.md"
  {
    printf '<!-- derived-from: docs/supervision-protocols/claude.md sha256=%s -->\n' \
      "$(sha256_of "$world/docs/supervision-protocols/claude.md")"
    printf '# Core\n\n- Drain first.\n'
  } > "$world/docs/supervision-protocols/core/claude.md"
  printf '%s\n' "$world"
}

test_this_checkout_cores_match_their_sources() {
  local out rc=0
  out=$("$CHECK" 2>&1) || rc=$?
  expect_code 0 "$rc" "the tracked supervision cores no longer match their sources: $out"
  assert_equals '' "$out" "a passing check must print nothing"
  pass "every tracked supervision core matches the source hash it records"
}

test_upstream_change_to_a_source_fails_naming_the_core() {
  local world out rc=0
  world=$(make_world changed)
  out=$("$CHECK" --root "$world" 2>&1) || rc=$?
  expect_code 0 "$rc" "a fresh core should pass"
  printf '2. A new upstream line.\n' >> "$world/docs/supervision-protocols/claude.md"
  rc=0
  out=$("$CHECK" --root "$world" 2>&1) || rc=$?
  expect_code 1 "$rc" "a changed source must fail the check"
  assert_contains "$out" 'PROTOCOL_CORE: docs/supervision-protocols/core/claude.md is derived from docs/supervision-protocols/claude.md, which changed' \
    "the failure must name the core and its source"
  pass "an upstream change to a protocol source fails until its core is reviewed"
}

test_malformed_or_orphaned_cores_fail() {
  local world out rc=0
  world=$(make_world malformed)
  printf '# Core with no header\n' > "$world/docs/supervision-protocols/core/t3-thread.md"
  out=$("$CHECK" --root "$world" 2>&1) || rc=$?
  expect_code 1 "$rc" "a core without a header must fail"
  assert_contains "$out" 'core/t3-thread.md has no valid derived-from header' "the headerless core was not named"
  rm -f "$world/docs/supervision-protocols/core/t3-thread.md" "$world/docs/supervision-protocols/claude.md"
  rc=0
  out=$("$CHECK" --root "$world" 2>&1) || rc=$?
  expect_code 1 "$rc" "a core whose source is gone must fail"
  assert_contains "$out" 'which no longer exists' "the missing source was not named"
  rm -f "$world/docs/supervision-protocols/core/claude.md"
  rc=0
  out=$("$CHECK" --root "$world" 2>&1) || rc=$?
  expect_code 1 "$rc" "a checkout with no core files must fail"
  assert_contains "$out" 'no core files found' "an empty core folder was not reported"
  pass "a headerless core, a removed source and an empty core folder each fail"
}

fm_test_run \
  test_this_checkout_cores_match_their_sources \
  test_upstream_change_to_a_source_fails_naming_the_core \
  test_malformed_or_orphaned_cores_fail
