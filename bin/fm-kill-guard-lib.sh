#!/usr/bin/env bash
# fm-kill-guard-lib.sh - launch wiring for the worker kill guard's PATH layer.
#
# docs/kill-guard.md owns the contract. bin/fm-spawn.sh sources this file and,
# for every ship and scout, puts bin/fm-kill-guard/ (the pkill and killall
# stand-ins) first on the worker's PATH and points ZDOTDIR at a per-launch
# zsh startup folder written here, both on the launch's own environment
# channel (the T3 thread environment, or the pane exports).
#
# The startup folder exists because a macOS login shell runs path_helper from
# /etc/zprofile, which moves the system folders (/usr/bin among them) ahead of
# every folder the shell inherited, so /usr/bin/pkill would win again in every
# `zsh -l` - the shell Codex runs each command in. Each file it holds reads the
# user's own file of the same name, from the user's own ZDOTDIR (their home
# folder unless they set one), with ZDOTDIR set back to that folder while it
# runs, and then puts the stand-ins first on PATH again. A ZDOTDIR the user's
# own file sets (as a ~/.zshenv that moves the rest to ~/.config/zsh does) is
# where the shell's later startup files are read from, as in a plain zsh.
#
# Functions:
#   fm_kill_guard_bin <fm-root>
#       The stand-in folder of that firstmate code root.
#   fm_kill_guard_path <stand-in-folder> <path>
#       <path> with the stand-in folder first and nowhere else.
#   fm_kill_guard_user_zdotdir
#       The folder whose zsh startup files the user's shells read: the folder
#       a kill-guard startup folder in ZDOTDIR records (a spawn run from inside
#       a worker), else ZDOTDIR, else HOME.
#   fm_kill_guard_write_zdotdir <folder> <stand-in-folder> <user-zdotdir>
#       Write the startup folder (created private if missing). Returns nonzero
#       when it cannot be written.

FM_KILL_GUARD_ZSH_FILES=(.zshenv .zprofile .zshrc .zlogin .zlogout)
FM_KILL_GUARD_RECORD=.fm-kill-guard-user-zdotdir

fm_kill_guard_bin() {  # <fm-root>
  printf '%s/bin/fm-kill-guard' "$1"
}

fm_kill_guard_path() {  # <stand-in-folder> <path>
  local bin=$1 rest=":$2:"
  while [[ $rest == *":$bin:"* ]]; do rest=${rest//":$bin:"/:}; done
  rest=${rest#:}
  rest=${rest%:}
  printf '%s%s' "$bin" "${rest:+:$rest}"
}

fm_kill_guard_user_zdotdir() {
  local current=${ZDOTDIR:-}
  if [ -n "$current" ] && [ -f "$current/$FM_KILL_GUARD_RECORD" ]; then
    cat "$current/$FM_KILL_GUARD_RECORD"
  else
    printf '%s' "${current:-$HOME}"
  fi
}

# _fm_kill_guard_zsh_quote <text>: <text> as one single-quoted zsh word.
_fm_kill_guard_zsh_quote() {
  local quote="'\\''"
  printf "'%s'" "${1//\'/$quote}"
}

# shellcheck disable=SC2016 # The $ expansions are zsh text for the files, expanded when zsh reads them.
fm_kill_guard_write_zdotdir() {  # <folder> <stand-in-folder> <user-zdotdir>
  local dir=$1 user=$3 name q_bin q_user
  q_bin=$(_fm_kill_guard_zsh_quote "$2")
  q_user=$(_fm_kill_guard_zsh_quote "$user")
  ( umask 077 && mkdir -p "$dir" ) || return 1
  printf '%s' "$user" > "$dir/$FM_KILL_GUARD_RECORD" || return 1
  for name in "${FM_KILL_GUARD_ZSH_FILES[@]}"; do
    {
      printf '%s\n' "# Written by firstmate's worker kill guard for one launch (docs/kill-guard.md)."
      printf '%s\n' "# Reads the user's own $name, then puts the pkill and killall stand-ins"
      printf '%s\n' "# first on PATH again, ahead of the folders a login shell's path_helper moved."
      printf '%s\n' '_fm_kill_guard_zdotdir=$ZDOTDIR'
      printf 'ZDOTDIR=${_fm_kill_guard_user_zdotdir:-%s}\n' "$q_user"
      printf '[[ -r $ZDOTDIR/%s ]] && source $ZDOTDIR/%s\n' "$name" "$name"
      printf '%s\n' '_fm_kill_guard_user_zdotdir=$ZDOTDIR'
      printf '%s\n' 'ZDOTDIR=$_fm_kill_guard_zdotdir'
      printf '%s\n' 'unset _fm_kill_guard_zdotdir'
      [ "$name" = .zlogout ] || printf 'path=(%s ${path:#%s})\n' "$q_bin" "$q_bin"
    } > "$dir/$name" || return 1
  done
}
