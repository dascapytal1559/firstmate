# shellcheck shell=bash
# Shared per-line cap for agent-facing digest lines.
# Usage: . bin/fm-line-cap-lib.sh; fm_cap_line "<line>" [<max>]
#
# ONE OWNER for the bounded-line shape both digests use. The wake digest's
# OPEN DECISIONS section (bin/fm-wake-drain.sh) and the session-start digest's
# per-task status tails (bin/fm-session-start.sh) render the same kind of
# content - an agent-written status line, which AGENTS.md section 8 treats as a
# wake EVENT rather than current state - into a size-bounded view. An agent
# reading both must recognize one truncation marker, and the two caps must not
# drift apart, so the cut and its marker live here.
#
# Callers keep their own composite policy: fm-wake-drain.sh still owns the
# OPEN DECISIONS global byte cap and its "N more omitted" disclosure, and
# fm-session-start.sh still owns how many tail lines it prints per task. This
# file owns only the per-line cut, and the variant for a line that carries a
# call (fm_cap_decision_var), which never cuts the call's options: a reader
# given a decision cut before its options reads the call as a finished result.
#
# The cap counts characters, so a plain-ASCII line - what status lines are in
# practice - is bounded to the same number of bytes, and a multibyte character
# is never cut in half into an invalid sequence.
# Truncation stays recoverable because the session-start digest prints each
# task's full status log path, while every OPEN DECISIONS entry begins with the
# task id that identifies its durable state/<id>.status source.

FM_LINE_CAP_DEFAULT=220
FM_LINE_CAP_SUFFIX=' [truncated]'

# fm_cap_line_var <line> [<max>]: put <line> in FM_LINE_CAP_LINE, cut to <max>
# characters with FM_LINE_CAP_SUFFIX in place of the tail when it is longer. A
# line at or under the cap is kept unchanged, marker and all bytes intact.
# This is the rule itself. It assigns rather than prints so a caller that needs
# the value - the wake digest builds its section in a variable to weigh each
# item against a global budget - never pays a command substitution per item on
# a path that runs at the top of every wake-handling turn.
fm_cap_line_var() {
  local line=$1 max=${2:-$FM_LINE_CAP_DEFAULT} keep
  if [ "${#line}" -le "$max" ]; then
    FM_LINE_CAP_LINE=$line
    return 0
  fi
  keep=$((max - ${#FM_LINE_CAP_SUFFIX}))
  [ "$keep" -ge 0 ] || keep=0
  FM_LINE_CAP_LINE="${line:0:$keep}$FM_LINE_CAP_SUFFIX"
}

# fm_options_start_var <text>: put in FM_OPTIONS_START the character offset at
# which <text> starts offering a choice, or -1 when it offers none this rule
# can see. Case is ignored. The earliest of: an "Options:" or "Choices:" label;
# the word "pick" or "choose"; a first list item "(1)", "(1,", "(a)" or "(a,";
# a bare "1)" or "a." item followed later by its "2)" or "b." sibling; and,
# only when none of those is present, the clause (after the nearest ". ", "; "
# or ": ") that says "recommend" or "(rec". No subshell: it runs per item.
fm_options_start_var() {
  local text=$1 at sep pre nocase=0
  shopt -q nocasematch && nocase=1
  shopt -s nocasematch
  FM_OPTIONS_START=-1
  _fm_options_first "$text" '(options?|choices?)[[:space:]]*:'
  _fm_options_first "$text" '(^|[^[:alnum:]])(pick|choose)[[:space:]]' item
  _fm_options_first "$text" '\((1|a)[),]'
  [[ ! $text =~ (^|[[:space:]])1\)[[:space:]].*[[:space:]]2\)[[:space:]] ]] \
    || _fm_options_first "$text" '(^|[[:space:]])1\)[[:space:]]' item
  [[ ! $text =~ (^|[[:space:]])a\.[[:space:]].*[[:space:]]b\.[[:space:]] ]] \
    || _fm_options_first "$text" '(^|[[:space:]])a\.[[:space:]]' item
  if [ "$FM_OPTIONS_START" -ge 0 ] || [[ ! $text =~ recommend|\(rec ]]; then
    [ "$nocase" -eq 1 ] || shopt -u nocasematch
    return 0
  fi
  [ "$nocase" -eq 1 ] || shopt -u nocasematch
  pre=${text%%"${BASH_REMATCH[0]}"*}
  at=${#pre}
  FM_OPTIONS_START=0
  for sep in '. ' '; ' ': '; do
    case "${text:0:$at}" in
      *"$sep"*)
        pre=${text:0:$at}
        pre=${pre%"$sep"*}
        [ $((${#pre} + 2)) -le "$FM_OPTIONS_START" ] || FM_OPTIONS_START=$((${#pre} + 2))
        ;;
    esac
  done
}

# _fm_options_first <text> <ere> [item]: lower FM_OPTIONS_START to the
# offset of the first match of <ere>, past the one character that may lead an item.
_fm_options_first() {
  local pre at
  [[ $1 =~ $2 ]] || return 0
  pre=${1%%"${BASH_REMATCH[0]}"*}
  at=${#pre}
  [ -z "${3:-}" ] || [[ ! ${1:$at:1} =~ [^[:alnum:]] ]] || at=$((at + 1))
  [ "$FM_OPTIONS_START" -ge 0 ] && [ "$FM_OPTIONS_START" -le "$at" ] || FM_OPTIONS_START=$at
}

# fm_cap_decision_var <line> [<max>] [<options-start>]: the cut for a line that
# carries a call - an open decision or blocker, a captain call's question - put
# in FM_LINE_CAP_LINE. It never cuts the call's options: a line at or under
# <max> is kept whole, and a longer line that offers options may run to twice
# <max>, its context before the options shortened first, to no less than half
# of <max>, with " [...] " where context was cut, and the options cut at their
# end only when they alone outrun that room. A longer line with no options is
# cut as fm_cap_line_var cuts it. A caller that built <line> around the call
# passes where in it the call's options start (-1 for none), found by
# fm_options_start_var over the call alone, so other text on the line is never
# read as the options; without it the whole line is searched.
fm_cap_decision_var() {
  local line=$1 max=${2:-$FM_LINE_CAP_DEFAULT} start=${3-} total lede opts keep min sep=' [...] '
  total=$((max * 2))
  if [ "${#line}" -le "$max" ]; then
    FM_LINE_CAP_LINE=$line
    return 0
  fi
  if [ -z "$start" ]; then
    fm_options_start_var "$line"
    start=$FM_OPTIONS_START
  fi
  if [ "$start" -lt 0 ]; then
    fm_cap_line_var "$line" "$max"
    return 0
  fi
  if [ "${#line}" -le "$total" ] || [ "$start" -eq 0 ]; then
    fm_cap_line_var "$line" "$total"
    return 0
  fi
  lede=${line:0:$start}
  opts=${line:$start}
  min=$((max / 2))
  keep=$((total - ${#sep} - ${#opts}))
  if [ "${#lede}" -le "$min" ]; then
    fm_cap_line_var "$opts" $((total - ${#lede}))
    FM_LINE_CAP_LINE="$lede$FM_LINE_CAP_LINE"
  elif [ "$keep" -ge "$min" ]; then
    FM_LINE_CAP_LINE="${lede:0:$keep}$sep$opts"
  else
    fm_cap_line_var "$opts" $((total - ${#sep} - min))
    FM_LINE_CAP_LINE="${lede:0:$min}$sep$FM_LINE_CAP_LINE"
  fi
}

# fm_cap_line <line> [<max>]: the same cut, printed on stdout, for a caller that
# is streaming lines rather than accumulating them.
fm_cap_line() {
  fm_cap_line_var "$@"
  printf '%s\n' "$FM_LINE_CAP_LINE"
}
