#!/usr/bin/env bash
# fm-boards-feed.sh - run or install the feed that keeps the captain's
# "Boards" Chrome tab group in step with this home's open review boards.
#
# Usage:
#   fm-boards-feed.sh serve
#   fm-boards-feed.sh install
#   fm-boards-feed.sh uninstall
#
# serve      Run the feed in the foreground on 127.0.0.1:4391, the address the
#            extension in chrome-extension/boards/ connects to
#            (bin/fm-boards-feed.py owns what it serves and how). This is the
#            launch agent's command.
# install    Write and load the launch agent local.firstmate.boards-feed
#            (~/Library/LaunchAgents/local.firstmate.boards-feed.plist), which
#            runs `serve` at login with the installing shell's PATH (and its
#            LAVISH_AXI_STATE_DIR when set) and restarts it if it exits. Its
#            log is $STATE/boards-feed.log. Idempotent: an existing agent
#            is unloaded, waited out (up to 5 s) and reloaded with the
#            current settings.
# uninstall  Unload and delete that launch agent and its log.
#
# Environment: FM_HOME selects the home (FM_STATE_OVERRIDE its state folder).
# docs/configuration.md "Review boards in a Chrome tab group" owns the operator
# contract.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
LABEL=local.firstmate.boards-feed
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$STATE/boards-feed.log"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
usage() { sed -n '2,/^set -u$/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'; exit 2; }

cmd_serve() {
  exec python3 "$FM_ROOT/bin/fm-boards-feed.py" --state "$STATE"
}

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' <<<"$1"; }

cmd_install() {
  local tmp lavish_env=''
  [ -z "${LAVISH_AXI_STATE_DIR-}" ] || lavish_env="
    <key>LAVISH_AXI_STATE_DIR</key><string>$(xml_escape "$LAVISH_AXI_STATE_DIR")</string>"
  command -v python3 >/dev/null 2>&1 || die "python3 not found"
  mkdir -p "$STATE" "$(dirname "$PLIST")" || die "cannot create the agent folders"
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
    <key>PATH</key><string>$(xml_escape "$PATH")</string>$lavish_env
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$(xml_escape "$LOG")</string>
  <key>StandardErrorPath</key><string>$(xml_escape "$LOG")</string>
</dict>
</plist>
PLIST
  plutil -lint "$tmp" >/dev/null || { rm -f "$tmp"; die "generated plist is invalid"; }
  mv "$tmp" "$PLIST" || die "cannot install $PLIST"
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  for _ in $(seq 50); do
    launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || break
    sleep 0.1
  done
  launchctl bootstrap "gui/$(id -u)" "$PLIST" || die "launchctl could not load $LABEL"
  printf 'installed: %s (log %s)\n' "$LABEL" "$LOG"
}

cmd_uninstall() {
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  rm -f "$PLIST" "$LOG"
  printf 'removed: %s\n' "$LABEL"
}

case "${1-}" in
  serve)     cmd_serve ;;
  install)   cmd_install ;;
  uninstall) cmd_uninstall ;;
  *)         usage ;;
esac
