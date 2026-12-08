#!/usr/bin/env bash
# fm-boards-feed.sh - run, install, or check the feed that keeps the captain's
# "Boards" Chrome tab group in step with this home's open review boards.
#
# Usage:
#   fm-boards-feed.sh serve
#   fm-boards-feed.sh once
#   fm-boards-feed.sh install
#   fm-boards-feed.sh uninstall
#   fm-boards-feed.sh status
#
# serve      Run the feed in the foreground (bin/fm-boards-feed.py owns what it
#            serves and how). It runs under a clone of the Python interpreter
#            named fm-boards-feed, so Activity Monitor and ps name the job;
#            the clone lives in $STATE/boards-feed/ and is refreshed when the
#            interpreter changes. This is the launch agent's command.
# once       Print the open boards and board server origins as JSON, then exit.
# install    Write and load the launch agent local.firstmate.boards-feed
#            (~/Library/LaunchAgents/local.firstmate.boards-feed.plist), which
#            runs `serve` at login and restarts it if it exits. Its log is
#            $STATE/boards-feed/feed.log. Idempotent: an existing agent is
#            reloaded with the current settings.
# uninstall  Unload and delete that launch agent and remove $STATE/boards-feed/.
# status     Say whether the agent is loaded and the feed is listening.
#
# Environment: FM_HOME selects the home (FM_STATE_OVERRIDE its state folder).
# FM_BOARDS_FEED_PORT sets the port (default 4391; the extension in
# chrome-extension/boards/ connects to 4391). FM_BOARDS_FEED_PYTHON names the
# Python interpreter (default: python3 on PATH when installing; install records
# the resolved interpreter in the agent so launchd's bare PATH does not matter).
# docs/configuration.md "Review boards in a Chrome tab group" owns the operator
# contract.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
PORT="${FM_BOARDS_FEED_PORT:-4391}"
LABEL=local.firstmate.boards-feed
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
RUN_DIR="$STATE/boards-feed"
FEED_PY="$FM_ROOT/bin/fm-boards-feed.py"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
usage() { sed -n '2,/^set -u$/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'; exit 2; }

python_bin() {
  local py=${FM_BOARDS_FEED_PYTHON:-}
  [ -n "$py" ] || py=$(command -v python3) || die "python3 not found"
  "$py" -c 'import os, sys; print(os.path.realpath(sys.executable)); print(sys.base_prefix)' \
    || die "cannot run $py"
}

cmd_serve() {
  local info real base clone
  info=$(python_bin) || exit 1
  real=${info%%$'\n'*}
  base=${info#*$'\n'}
  mkdir -p "$RUN_DIR" || die "cannot create $RUN_DIR"
  clone="$RUN_DIR/fm-boards-feed"
  if ! cmp -s "$real" "$clone"; then
    rm -f "$clone"
    cp -c "$real" "$clone" 2>/dev/null || cp "$real" "$clone" || die "cannot clone $real"
  fi
  PYTHONHOME=$base exec "$clone" "$FEED_PY" --state "$STATE" --port "$PORT"
}

cmd_once() {
  local info
  info=$(python_bin) || exit 1
  exec "${info%%$'\n'*}" "$FEED_PY" --state "$STATE" --once
}

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' <<<"$1"; }

cmd_install() {
  local info py tmp
  info=$(python_bin) || exit 1
  py=${FM_BOARDS_FEED_PYTHON:-$(command -v python3)}
  mkdir -p "$RUN_DIR" "$(dirname "$PLIST")" || die "cannot create the agent folders"
  tmp="$PLIST.tmp.$$"
  cat >"$tmp" <<PLIST || die "cannot write $PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml_escape "$FM_ROOT/bin/fm-boards-feed.sh")</string>
    <string>serve</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>FM_HOME</key><string>$(xml_escape "$FM_HOME")</string>
    <key>FM_STATE_OVERRIDE</key><string>$(xml_escape "$STATE")</string>
    <key>FM_BOARDS_FEED_PORT</key><string>$PORT</string>
    <key>FM_BOARDS_FEED_PYTHON</key><string>$(xml_escape "$py")</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$(xml_escape "$RUN_DIR/feed.log")</string>
  <key>StandardErrorPath</key><string>$(xml_escape "$RUN_DIR/feed.log")</string>
</dict>
</plist>
PLIST
  plutil -lint "$tmp" >/dev/null || { rm -f "$tmp"; die "generated plist is invalid"; }
  mv "$tmp" "$PLIST" || die "cannot install $PLIST"
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST" || die "launchctl could not load $LABEL"
  printf 'installed: %s (port %s, log %s)\n' "$LABEL" "$PORT" "$RUN_DIR/feed.log"
}

cmd_uninstall() {
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  rm -f "$PLIST"
  rm -rf "$RUN_DIR"
  printf 'removed: %s\n' "$LABEL"
}

cmd_status() {
  local loaded=no listening=no
  launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 && loaded=yes
  lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1 && listening=yes
  printf 'agent %s: loaded=%s; feed on 127.0.0.1:%s: listening=%s\n' "$LABEL" "$loaded" "$PORT" "$listening"
  [ "$loaded" = yes ] && [ "$listening" = yes ]
}

case "${1-}" in
  serve)     cmd_serve ;;
  once)      cmd_once ;;
  install)   cmd_install ;;
  uninstall) cmd_uninstall ;;
  status)    cmd_status ;;
  *)         usage ;;
esac
