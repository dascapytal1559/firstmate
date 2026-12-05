# shellcheck shell=bash
# Shared tasks-axi backend selection and compatibility probe for bootstrap,
# teardown, and secondmate backlog handoff.
# Usage: . bin/fm-tasks-axi-lib.sh
#
# Compatible means tasks-axi --version reports FM_TASKS_AXI_MIN or newer,
# `tasks-axi update --help` exposes --archive-body for recoverable note rewrites,
# and `tasks-axi mv --help` exposes [<id>...] for atomic multi-ID moves required
# by secondmate handoffs.
# FM_TASKS_AXI_MIN follows the axi-family floor policy owned beside the floor
# constants in bin/fm-bootstrap.sh.
# The feature probes are a separate concern and stay as defense in depth for
# stripped or forked builds that advertise a current version without those flags.
# `config/backlog-backend=manual` opts out of tasks-axi for routine firstmate
# backlog mutations, but validated secondmate handoffs always use `tasks-axi mv`.
# Absent or any other value keeps the default tasks-axi backend path, falling
# back to manual mutation when the tool is not compatible.
# fm_tasks_axi_backend_resolve owns backend precedence: TASKS_AXI_BACKEND when
# set, then a backend in the working root's .tasks.toml, then one in
# $HOME/.tasks-axi/config.toml, then markdown. Lower-priority sources are read
# only when no earlier source supplies a backend; absent files keep that fallback.
# A detected unreadable or nonregular configuration file, including a dangling
# symlink, returns 2 with a path diagnostic on stderr and no backend on stdout.
# fm_tasks_axi_backend delegates to that resolver and preserves its status;
# callers must check it before selecting backend-specific flags or exemptions.
#
# fm_tasks_axi_ready_without_ideas filters `tasks-axi ready` output for its callers:
# tasks-axi has no idea of its own, so it lists every unblocked Queued row, and an
# idea is never ready (docs/configuration.md "Ideas").
#
# This file is the single owner of FM_TASKS_AXI_MIN. bin/fm-bootstrap.sh turns a
# failing check into the operator-facing OUTDATED diagnostic, whose requirement
# text renders the check reason below.
#
# COMPATIBILITY VERDICT REUSE. fm_tasks_axi_compatible costs three tasks-axi
# subprocesses, and one session start needs the same verdict twice: once in
# bin/fm-session-start.sh's backlog listing and once in the bin/fm-bootstrap.sh
# child it runs. Two reuse layers collapse that to a single probe:
#   - Within a process the first probe's answer is memoised, together with the
#     reason it reached.
#   - Across ONE process hop, a parent that already holds the verdict passes it
#     in FM_TASKS_AXI_COMPATIBLE=0|1 and its reason in FM_TASKS_AXI_CHECK_REASON.
#     Sourcing this file CONSUMES both variables (they are unset from the
#     environment and kept only as private shell variables), so they reach the
#     child that needs them and never leak onward into a spawned agent's
#     environment, where they could outlive a tasks-axi upgrade. Any verdict
#     other than exactly 0 or 1, and any reason outside the vocabulary below, is
#     ignored and the probe runs normally.
#
# CHECK REASON. A verdict alone cannot render the OUTDATED requirement text: a
# build below the floor is answered by the version, while a build at or above it
# is answered by the capability probe it fails. fm_tasks_axi_compatible_probe
# records the reason while it runs those probes, so fm_tasks_axi_missing_capabilities
# reuses its results instead of paying for the same `--help` probes a second
# time - in the same process or across the hop above. Both capability probes
# always run, so the reason names every one the build lacks rather than the first
# a short-circuit reached. The vocabulary is closed: compatible, version,
# update-archive-body, mv-multi-id, and update-archive-body,mv-multi-id.
#
# Both layers are bounded by process lifetime, so a tasks-axi install or upgrade
# is picked up by the next process rather than being cached to disk.

FM_TASKS_AXI_MIN=0.2.6

FM_TASKS_AXI_COMPATIBLE_MEMO=${FM_TASKS_AXI_COMPATIBLE:-}
unset FM_TASKS_AXI_COMPATIBLE
case "$FM_TASKS_AXI_COMPATIBLE_MEMO" in
  0|1) ;;
  *) FM_TASKS_AXI_COMPATIBLE_MEMO= ;;
esac

FM_TASKS_AXI_CHECK_REASON_MEMO=${FM_TASKS_AXI_CHECK_REASON:-}
unset FM_TASKS_AXI_CHECK_REASON
case "$FM_TASKS_AXI_CHECK_REASON_MEMO" in
  compatible|version|update-archive-body|mv-multi-id|update-archive-body,mv-multi-id) ;;
  *) FM_TASKS_AXI_CHECK_REASON_MEMO= ;;
esac

fm_tasks_axi_version_parts() {
  local output
  command -v tasks-axi >/dev/null 2>&1 || return 1
  output=$(tasks-axi --version 2>/dev/null) || return 1
  printf '%s\n' "$output" |
    sed -n 's/.*\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2 \3/p' |
    head -1
}

fm_tasks_axi_compatible() {
  case "$FM_TASKS_AXI_COMPATIBLE_MEMO" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  if fm_tasks_axi_compatible_probe; then
    FM_TASKS_AXI_COMPATIBLE_MEMO=1
    return 0
  fi
  FM_TASKS_AXI_COMPATIBLE_MEMO=0
  return 1
}

fm_tasks_axi_compatible_probe() {
  local parts major minor patch extra
  local min_major min_minor min_patch min_extra
  local missing
  # Every failing path leaves the version reason behind, so a caller rendering
  # the requirement text never derives it a second time; the passing path below
  # replaces it with the capability result.
  FM_TASKS_AXI_CHECK_REASON_MEMO=version
  parts=$(fm_tasks_axi_version_parts) || return 1
  [ -n "$parts" ] || return 1
  IFS=' ' read -r major minor patch extra <<< "$parts"
  # An unparseable version is incompatible, never assumed current, so a
  # development or vendored build cannot pass a floor it was never checked against.
  [ -n "$major" ] && [ -n "$minor" ] && [ -n "$patch" ] && [ -z "$extra" ] || return 1
  IFS='.' read -r min_major min_minor min_patch min_extra <<< "$FM_TASKS_AXI_MIN"
  [ -n "$min_major" ] && [ -n "$min_minor" ] && [ -n "$min_patch" ] && [ -z "$min_extra" ] || return 1
  if [ "$major" -gt "$min_major" ] ||
    { [ "$major" -eq "$min_major" ] && [ "$minor" -gt "$min_minor" ]; } ||
    { [ "$major" -eq "$min_major" ] && [ "$minor" -eq "$min_minor" ] && [ "$patch" -ge "$min_patch" ]; }; then
    # Both probes run before either result decides the verdict, so the reason
    # names every missing capability rather than the first one reached.
    missing=
    fm_tasks_axi_update_has_archive_body || missing=update-archive-body
    fm_tasks_axi_mv_has_multi_id || missing="${missing:+$missing,}mv-multi-id"
    if [ -n "$missing" ]; then
      FM_TASKS_AXI_CHECK_REASON_MEMO=$missing
      return 1
    fi
    FM_TASKS_AXI_CHECK_REASON_MEMO=compatible
    return 0
  fi
  return 1
}

fm_tasks_axi_update_has_archive_body() {
  local output
  command -v tasks-axi >/dev/null 2>&1 || return 1
  output=$(tasks-axi update --help 2>&1) || return 1
  printf '%s\n' "$output" | grep -F -- '--archive-body' >/dev/null
}

fm_tasks_axi_mv_has_multi_id() {
  local output
  command -v tasks-axi >/dev/null 2>&1 || return 1
  output=$(tasks-axi mv --help 2>&1) || return 1
  printf '%s\n' "$output" | grep -F -- '[<id>...]' >/dev/null
}

# The reason the compatibility probe reached its verdict: "compatible", "version"
# for an absent, unparseable, or below-floor build, or the capability probes the
# build fails. It reuses the probe's own results and runs the probe only when
# nothing has determined them yet, which is the case when a one-hop verdict
# arrives without its reason.
# The result is printed and left in the memo, so a caller inside a command
# substitution still reuses it within that subshell.
fm_tasks_axi_check_reason() {
  [ -n "$FM_TASKS_AXI_CHECK_REASON_MEMO" ] || fm_tasks_axi_compatible_probe >/dev/null 2>&1 || true
  printf '%s' "$FM_TASKS_AXI_CHECK_REASON_MEMO"
}

# The capabilities this build lacks, rendered with the labels the operator-facing
# requirement text uses and joined by " and ". Empty when the version explains
# the verdict by itself or every capability probe passed.
fm_tasks_axi_missing_capabilities() {
  local missing=
  fm_tasks_axi_check_reason >/dev/null
  case "$FM_TASKS_AXI_CHECK_REASON_MEMO" in
    *update-archive-body*) missing='update --archive-body' ;;
  esac
  case "$FM_TASKS_AXI_CHECK_REASON_MEMO" in
    *mv-multi-id*) missing="${missing:+$missing and }mv multi-ID" ;;
  esac
  printf '%s' "$missing"
}

fm_tasks_axi_backend_from_toml() {  # <toml-path>
  local toml=$1
  [ -f "$toml" ] || return 1
  LC_ALL=C awk '
    function trim(value) {
      sub(/^[[:space:]]+/, "", value)
      sub(/[[:space:]]+$/, "", value)
      return value
    }
    BEGIN { root=1; found=0; single=sprintf("%c", 39) }
    {
      line=$0
      sub(/[[:space:]]*#.*/, "", line)
      line=trim(line)
      if (line ~ /^\[[^]]+\]$/) {
        root=0
        next
      }
      if (root && line ~ /^backend[[:space:]]*=/) {
        sub(/^backend[[:space:]]*=[[:space:]]*/, "", line)
        line=trim(line)
        if ((substr(line, 1, 1) == "\"" && substr(line, length(line), 1) == "\"") ||
            (substr(line, 1, 1) == single && substr(line, length(line), 1) == single)) {
          print substr(line, 2, length(line) - 2)
          found=1
          exit
        }
      }
    }
    END { if (!found) exit 1 }
  ' "$toml"
}

# Resolve the active tasks-axi backend with the same precedence as tasks-axi.
fm_tasks_axi_backend_resolve() {  # <tasks-axi-working-directory>
  local root=$1 backend
  if [ "${TASKS_AXI_BACKEND+x}" = x ]; then
    printf '%s\n' "$TASKS_AXI_BACKEND"
    return 0
  fi
  local config="$root/.tasks.toml"
  if { [ -d "${config%/*}" ] && [ ! -x "${config%/*}" ]; } ||
    { { [ -e "$config" ] || [ -L "$config" ]; } && { [ ! -f "$config" ] || [ ! -r "$config" ]; }; }; then
    printf 'tasks-axi backend configuration cannot be read at %s\n' "$config" >&2
    return 2
  fi
  if backend=$(fm_tasks_axi_backend_from_toml "$config"); then
    printf '%s\n' "$backend"
    return 0
  fi
  if [ -n "${HOME:-}" ]; then
    config="$HOME/.tasks-axi/config.toml"
    if { [ -d "${config%/*}" ] && [ ! -x "${config%/*}" ]; } ||
      { { [ -e "$config" ] || [ -L "$config" ]; } && { [ ! -f "$config" ] || [ ! -r "$config" ]; }; }; then
      printf 'tasks-axi backend configuration cannot be read at %s\n' "$config" >&2
      return 2
    fi
    if backend=$(fm_tasks_axi_backend_from_toml "$config"); then
      printf '%s\n' "$backend"
      return 0
    fi
  fi
  printf '%s\n' markdown
}

fm_tasks_axi_backend() {  # <tasks-axi-working-directory>
  fm_tasks_axi_backend_resolve "$1"
}

fm_backlog_backend_value() {
  local config_dir=$1 backend_file value
  backend_file="$config_dir/backlog-backend"
  if [ -f "$backend_file" ]; then
    value=$(tr -d '[:space:]' < "$backend_file" 2>/dev/null || true)
    [ -n "$value" ] || value=tasks-axi
    printf '%s\n' "$value"
    return 0
  fi
  printf '%s\n' tasks-axi
}

fm_backlog_backend_manual() {
  local config_dir=$1
  [ "$(fm_backlog_backend_value "$config_dir")" = manual ]
}

fm_tasks_axi_backend_available() {
  local config_dir=$1
  fm_backlog_backend_manual "$config_dir" && return 1
  fm_tasks_axi_compatible
}

# Copy `tasks-axi ready` output from stdin to stdout without its idea rows, keeping
# the count and the row table's length true and naming how many were dropped. Any
# other text passes through unchanged. The optional argument lists parked row ids,
# one per line: those rows are left out too, from the ready table, where a date
# written around the parked pile would otherwise list one, and from the held
# table --include-held adds, so they are never named.
fm_tasks_axi_ready_without_ideas() {  # [<parked-ids>]
  FM_READY_PARKED_IDS=${1:-} awk '
    BEGIN { n = split(ENVIRON["FM_READY_PARKED_IDS"], ids, "\n"); for (i = 1; i <= n; i++) if (ids[i] != "") skip[ids[i]] = 1 }
    { line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (!header && line[i] ~ /^ready\[[0-9]+\]\{.*\}:$/) header = i
        if (!held && line[i] ~ /^held\[[0-9]+\]\{.*\}:$/) held = i
      }
      kind = column(header, "kind")
      id = column(header, "id")
      last = header
      if (kind && id) {
        for (i = header + 1; i <= NR && line[i] ~ /^[[:space:]]/; i++) {
          split(line[i], cell, ",")
          sub(/^[[:space:]]+/, "", cell[id])
          if (cell[kind] == "idea") { drop[i] = 1; ideas++ }
          else if (cell[id] in skip) { drop[i] = 1; dropped++ }
          else rows++
          last = i
        }
      }
      held_id = column(held, "id")
      if (held_id) {
        for (i = held + 1; i <= NR && line[i] ~ /^[[:space:]]/; i++) {
          split(line[i], cell, ",")
          sub(/^[[:space:]]+/, "", cell[held_id])
          if (cell[held_id] in skip) { drop[i] = 1; held_dropped++ }
          else held_rows++
        }
      }
      for (i = 1; i <= NR; i++) {
        if (ideas && i == last + 1) note()
        if (i in drop) continue
        if ((ideas || dropped) && i < header && line[i] ~ /^count: /) print "count: " rows + 0
        else if ((ideas || dropped) && i == header) {
          if (rows) { sub(/^ready\[[0-9]+\]/, "ready[" rows "]", line[i]); print line[i] }
          else print "ready: 0 unblocked queued tasks"
        }
        else if (held_dropped && i == held) {
          if (held_rows) { sub(/^held\[[0-9]+\]/, "held[" held_rows "]", line[i]); print line[i] }
        }
        else print line[i]
      }
      if (ideas && last == NR) note()
    }
    function column(at, field,   fields, name, count, i) {
      if (!at) return 0
      fields = line[at]
      sub(/^[^{]*\{/, "", fields)
      sub(/\}:$/, "", fields)
      count = split(fields, name, ",")
      for (i = 1; i <= count; i++) if (name[i] == field) return i
      return 0
    }
    function note() {
      printf "ideas: %d left out, never dispatchable (bin/fm-tasks-axi.sh list --state queued --kind idea)\n", ideas
    }
  '
}

# Copy a `tasks-axi list` listing that requested hold_kind from stdin to stdout
# without the captain's parked rows, keeping the count and the row table's
# length true: the parked pile is only counted, never named, until the captain
# asks for it (docs/configuration.md "Parked"), and the caller states that
# count once over all its listings. With `count`, print only that number; with
# `ids`, only the parked rows' ids, one per line, for
# fm_tasks_axi_ready_without_ideas. A listing without a hold_kind column passes
# through unchanged.
fm_tasks_axi_list_without_parked() {  # [count|ids]
  perl -e '
    use strict;
    use warnings;
    my $mode = shift // "";
    my @lines = <STDIN>;
    my ($header, $column);
    for my $i (0 .. $#lines) {
      next unless $lines[$i] =~ /^tasks\[\d+\]\{([^}]*)\}:\n?$/;
      my @names = split /,/, $1;
      ($column) = grep { $names[$_] eq "hold_kind" } 0 .. $#names;
      $header = $i;
      last;
    }
    my ($kept, $parked, %drop, @ids) = (0, 0);
    if (defined $column) {
      for (my $i = $header + 1; $i <= $#lines && $lines[$i] =~ /^  (.*)\n?$/; $i++) {
        my @fields = $1 =~ /("(?:[^"\\]|\\.)*"|[^,]+)/g;
        if (($fields[$column] // "") eq "parked") { $drop{$i} = 1; $parked++; push @ids, $fields[0] } else { $kept++ }
      }
    }
    if ($mode eq "count") { print "$parked\n"; exit }
    if ($mode eq "ids") { print map { "$_\n" } @ids; exit }
    if (!$parked) { print @lines; exit }
    for my $i (0 .. $#lines) {
      if ($drop{$i}) {
      } elsif ($i < $header && $lines[$i] =~ /^count: /) {
        print "count: $kept\n";
      } elsif ($i == $header) {
        (my $line = $lines[$i]) =~ s/^tasks\[\d+\]/tasks[$kept]/;
        print $kept ? $line : "tasks: 0 besides the parked pile\n";
      } else {
        print $lines[$i];
      }
    }
  ' "${1:-}"
}
