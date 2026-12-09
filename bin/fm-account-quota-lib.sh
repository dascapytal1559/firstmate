#!/usr/bin/env bash
# fm-account-quota-lib.sh - the single owner of measuring each account a home
# declares in a runner's account list (config/claude-accounts or
# config/codex-accounts), in isolation, and printing each one's quota facts.
# Sourced by bin/fm-claude-account-quota.sh and bin/fm-codex-account-quota.sh,
# which own only their argument parsing.
#
# fm_account_quota_report <harness> <config-dir> <model>
# For every declared entry, in file order, runs
#   bin/fm-quota.sh --login <harness>:<root> --provider <harness> --full --json
# where <root> is the entry's own directory, or ~/.claude or ~/.codex for
# `ordinary`: the reading T3 keeps for the T3 instance of that runner whose
# login folder is <root>, so each row is that account's own quota and never
# another's, and nothing asks the vendor. A root no T3 instance reads, or whose
# reading is over a week old, is reported unmeasured with bin/fm-quota.sh's own reason
# (its first stderr line). fm-quota.sh exits nonzero when it cannot answer the
# provider yet still prints a valid snapshot naming that state; such a
# snapshot is kept, so the account is reported unmeasured with that reason
# rather than as an unreadable root.
#
# Each entry binds to its own snapshot's <harness> row and to the scopes that
# bound <model>: all_models/all_products plus model:<id> and product:<id> for
# the bare id. This prints facts only; it never judges eligibility or picks an
# account. The quota-array-dispatch skill applies its gates and weekly score
# ranking to these rows and chooses the --account to pass. weeklyScore is the
# scope's quota_weekly from bin/fm-quota-axi-lib.sh, which owns the score and
# why this fork ranks by it rather than upstream's spendPriority.
#
# Output (stdout, TOON-style block), one or more lines per declared entry in
# file order:
#   <harness>-account-quota:
#     row: <entry>  root=<dir>  scope=<scope>  status=..  remaining=..%  weeklyScore=..  [inflated=planned-reset]  [trust=last-known age=<n>s]  runway=..  usableRunwaySeconds=..  confidence=..
#     row: <entry>  root=<dir>  uncertainty: <why this account is not fully measured>
#   inflated=planned-reset: the weekly score counts an extra week for a
#   standing planned-reset mark on that Claude account (bin/fm-planned-reset.sh);
#   remaining= stays the real figure.
#   trust=last-known: T3 could not read the account again, so the figures are
#   that old (bin/fm-quota-axi-lib.sh "Freshness"); rank it below every
#   measured row.
#   usableRunwaySeconds is that scope's own runway time from the same snapshot,
#   printed whenever quota-axi reports it and always for projected_exhaustion,
#   where `-` means the snapshot gave no finite time. confidence is the
#   runway's projectionConfidence, the default TOON's confidence column.
#   Uncertainty names a failed or invalid read, quota-axi's own unknown or
#   rate-limited state and reason, a missing <harness> row, or no applicable
#   scope. A missing quota-axi prints `error: quota-axi not installed` in the
#   block. Readings return 0. Returns 2, with one error, for a missing jq, an
#   absent list, or a list that bin/fm-worker-account-lib.sh refuses, which is
#   actionable, never selected around.
#
# Data only: this never launches a runner, checks a sign-in, writes a
# credential, or changes any home or account file. bin/fm-spawn.sh runs the
# sign-in check for the account a launch names.
#
# FM_ACCOUNT_QUOTA_SECONDS bounds each read (default 60).

# shellcheck source=bin/fm-worker-account-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-worker-account-lib.sh"
# shellcheck source=bin/fm-quota-axi-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-quota-axi-lib.sh"
# shellcheck source=bin/fm-planned-reset-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-planned-reset-lib.sh"

fm_account_quota_report() {
  local harness=$1 config=$2 model=$3 file listed work entry root error rc=0 read_at
  local quota note seconds=${FM_ACCOUNT_QUOTA_SECONDS:-60} marks='[]'
  quota="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-quota.sh"
  file=$(fm_worker_account_list_file "$harness") || {
    printf 'error: %s has no declared account list\n' "$harness" >&2
    return 2
  }
  command -v jq >/dev/null 2>&1 || { printf 'error: jq is required\n' >&2; return 2; }
  listed=$(fm_worker_account_list "$harness" "$config") || return 2
  [ -n "$listed" ] || {
    printf 'error: this home declares no config/%s; there is nothing to measure\n' "$file" >&2
    return 2
  }

  if ! command -v quota-axi >/dev/null 2>&1; then
    printf '%s-account-quota:\n  error: quota-axi not installed\n' "$harness"
    return 0
  fi

  work=$(mktemp -d "${TMPDIR:-/tmp}/fm-$harness-account-quota.XXXXXX") || {
    printf 'error: cannot create a scratch directory\n' >&2
    return 2
  }

  # Claude accounts the captain plans to reset read inflated (quota_weekly).
  [ "$harness" != claude ] || marks=$(fm_planned_resets_json "$config") || :
  # Every entry becomes {account, root, now, snapshot} or {account, root,
  # error}; now is when its read began, the clock bin/fm-quota.sh aged it by.
  : > "$work/accounts.jsonl"
  while IFS= read -r entry; do
    root=$entry
    [ "$entry" != ordinary ] || root="${HOME:?HOME is required to measure the ordinary account}/.$harness"
    error=
    : > "$work/note"
    read_at=$(date +%s)
    if fm_run_timed "$seconds" "$quota" --login "$harness:$root" --provider "$harness" --full --json \
        > "$work/snapshot.json" 2> "$work/note" </dev/null; then
      fm_quota_json_valid < "$work/snapshot.json" || error="quota-axi returned an invalid snapshot"
    elif ! fm_quota_json_valid < "$work/snapshot.json"; then
      error="quota-axi could not read this account"
    fi
    # fm-quota.sh's own reason (no T3 instance reads this login, its reading
    # is over a week old, or the T3 data belongs to another server) explains
    # an unmeasured account best; its other notes (a last-known or
    # rolled-forward reading) leave the row measured.
    note=$(sed -n 's/^fm-quota: \(.*reported unknown\)$/\1/p' "$work/note" | head -1)
    [ -z "$note" ] || error=$note
    if [ -n "$error" ]; then
      jq -cn --arg account "$entry" --arg root "$root" --arg error "$error" '{account: $account, root: $root, error: $error}'
    else
      jq -c --arg account "$entry" --arg root "$root" --argjson now "$read_at" '{account: $account, root: $root, now: $now, snapshot: .}' "$work/snapshot.json"
    fi >> "$work/accounts.jsonl" || {
      printf 'error: cannot record the quota reading for %s\n' "$entry" >&2
      rm -rf "$work"
      return 2
    }
  done <<< "$listed"

  jq -rs --arg model "$model" --arg provider "$harness" --argjson marks "${marks:-[]}" --arg home "${HOME:-}" \
    --argjson maxAge "$(fm_quota_max_age || printf 600)" "$FM_QUOTA_WEEKLY_JQ"'
    def flat: tostring | gsub("[\t\r\n]"; " ");
    def show($value): ($value // "-") | flat;
    def bare($m): ($m | split("/") | last);
    def applicable($row):
      bare($model) as $b |
      [$row.quotaSemantics.effectiveAvailability[]? | select(
        .scope == "all_models" or .scope == "all_products" or
        ($model != "" and (.scope == ("model:" + $b) or .scope == ("product:" + $b)))
      )];
    "\($provider)-account-quota:",
    (.[] | "  row: \(.account | flat)  root=\(.root | flat)" as $head |
      if .error then "\($head)  uncertainty: \(.error | flat)"
      else
        ([.snapshot.providers[]? | select(.provider == $provider)] | first) as $row |
        if $row == null then "\($head)  uncertainty: no \($provider) quota row"
        else
          applicable($row) as $rows |
          (.root | rtrimstr("/") | if . == "\($home)/.\($provider)" then "" else . end) as $root |
          quota_planned_reset($marks; $row; [.account, "root:" + $root]) as $mark |
          quota_trust($row; .now; $maxAge) as $t |
          (if (["known", "partial"] | index($row.quotaSemantics.status)) == null then
            "\($head)  uncertainty: quota \(show($row.quotaSemantics.status))\(if $row.state.status then " (\($row.state.status | flat): \(show($row.state.error)))" else "" end)"
           else empty end),
          (if ($rows | length) == 0 then "\($head)  uncertainty: no applicable quota scope" else empty end),
          ($rows[] | "\($head)  scope=\(.scope | flat)  status=\(show(.status))  remaining=\(show(.effectivePercentRemaining))%  weeklyScore=\(show(quota_weekly($row; .; $mark).value))"
            + (if quota_weekly($row; .; $mark).inflated then "  inflated=planned-reset" else "" end)
            + (if $t.trust == "last-known" then "  trust=last-known age=\($t.age)s" else "" end)
            + "  runway=\(show(.runway.status))"
            + (if .runway.usableRunwaySeconds != null or .runway.status == "projected_exhaustion"
               then "  usableRunwaySeconds=\(show(.runway.usableRunwaySeconds))" else "" end)
            + ((.runway.projectionConfidence // .confidence) as $c | if $c then "  confidence=\($c | flat)" else "" end))
        end
      end)
  ' "$work/accounts.jsonl" || {
    printf 'error: cannot format the quota readings\n' >&2
    rc=2
  }
  rm -rf "$work"
  return "$rc"
}
