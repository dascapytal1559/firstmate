#!/usr/bin/env bash
# fm-mcp-tools.sh - keep the reviewed tool list of each remote MCP server, and
# notice nightly when a server changes what it offers.
#
# Usage:
#   fm-mcp-tools.sh record <name> <url> [--bearer-file <path>]
#   fm-mcp-tools.sh [check] [--no-write]
#   fm-mcp-tools.sh --help
#
# A remote MCP server's owner can change its tools, their descriptions and the
# server's instructions at any time without anything on this Mac changing, so
# a review covers only the list it read. This script keeps that list and
# compares it with the live one.
#
# record   lists the server's tools now and writes the reviewed record
#          <data>/security/mcp/<name>.json (<data> is FM_DATA_OVERRIDE, else
#          <FM_HOME>/data): url, bearer file path, date, server name and
#          version, instructions, and every tool's name, title, description,
#          input schema and annotations. It prints the instructions and each
#          tool's name and description for the reviewer to read. Run it as the
#          last step of a server's review, and again once a change is reviewed.
#          <name> is lowercase letters, digits, ".", "_" and "-"; <url> must be
#          https. --bearer-file names a file holding a bearer token; the record
#          keeps the path, made absolute so the nightly check finds it from
#          any folder, never the token.
# check    (the default; a step of bin/fm-nightly-checks.sh) lists every
#          recorded server again. When the instructions or tools differ from
#          the record, it appends one security-log row (kind mcp-change,
#          bin/fm-security-log-lib.sh) naming the server by its record name
#          and its url's scheme and host only (a url's path or query can hold
#          a key, which the log never records), the tools added, removed and
#          changed, and a fingerprint of the new list, and one line in
#          <data>/morning/<local date>.md under "## MCP tool check". It writes
#          again only when the list differs from the one in that server's most
#          recent row, so every change is logged once, including a change
#          back to the reviewed list after a logged change. A server that cannot be listed, or whose
#          record's url is not https, gets a briefing line instead, because an
#          unread list is unknown, not unchanged. The record itself changes
#          only by a new `record`.
#          --no-write prints what it would write instead.
#
# Only servers spoken to over Streamable HTTP (one URL taking JSON-RPC posts)
# are supported; a server that needs an interactive sign-in cannot be listed
# here and its record step fails, which the review then notes.
#
# Requires curl, jq and shasum. Exit status: 0 when every server was read
# (changes are findings, not failures), 1 when any could not be, 2 on a usage
# error.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
export FM_HOME
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
RECORDS="$DATA/security/mcp"
# shellcheck source=bin/fm-security-log-lib.sh
. "$SCRIPT_DIR/fm-security-log-lib.sh"

usage() { sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"; }
die_usage() { echo "fm-mcp-tools: $1" >&2; exit 2; }

action=check
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  record|check) action=$1; shift ;;
  ''|--no-write) ;;
  *) die_usage "unknown action '$1'" ;;
esac
for tool in curl jq shasum; do
  command -v "$tool" >/dev/null 2>&1 || { echo "fm-mcp-tools: $tool is required" >&2; exit 1; }
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/fm-mcp-tools.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

# rpc <url> <auth-header-file|""> <session|""> <body> <id|""> <out>:
# post one JSON-RPC message. For a request (<id> given) <out> gets the reply
# object, read from a JSON or event-stream answer. Prints the session id the
# server gave, if any. Returns 1 with a reason on stderr when it fails.
rpc() {
  local url=$1 auth=$2 session=$3 body=$4 id=$5 out=$6 code args
  args=(-sS --max-time 30 -D "$WORK/headers" -o "$WORK/body" -w '%{http_code}'
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream')
  [ -n "$session" ] && args+=(-H "Mcp-Session-Id: $session")
  [ -n "$auth" ] && args+=(-H "@$auth")
  code=$(curl "${args[@]}" --data "$body" "$url" 2>/dev/null) || code=000
  case "$code" in
    2??) ;;
    *) echo "HTTP ${code:-000}" >&2; return 1 ;;
  esac
  if [ -n "$id" ]; then
    # Event-stream answers carry each message in data: lines; a plain JSON
    # answer is the message itself.
    awk '
      { sub(/\r$/, "") }
      /^data:/ { seen = 1; sub(/^data: ?/, ""); buf = buf $0; next }
      /^$/ { if (buf != "") { print buf; buf = "" }; next }
      { plain = plain $0 }
      END {
        if (buf != "") print buf
        if (!seen && plain != "") print plain
      }
    ' "$WORK/body" | jq -c --argjson id "$id" 'select(type == "object" and .id == $id)' 2>/dev/null | head -1 > "$out"
    if [ ! -s "$out" ]; then
      echo "no reply to request $id" >&2
      return 1
    fi
    if jq -e '.error' "$out" >/dev/null; then
      echo "server error: $(jq -r '.error.message // .error' "$out")" >&2
      return 1
    fi
  fi
  tr -d '\r' < "$WORK/headers" | awk 'tolower($1) == "mcp-session-id:" { print $2 }' | tail -1
}

# list_server <url> <bearer-file|""> <out>: write {server, instructions, tools}
# with tools sorted by name, or return 1 with the reason on stderr.
list_server() {
  local url=$1 bearer=$2 out=$3 auth='' session page cursor='' tools n=0
  if [ -n "$bearer" ]; then
    [ -r "$bearer" ] || { echo "bearer file $bearer is not readable" >&2; return 1; }
    auth="$WORK/auth"
    ( umask 077; printf 'Authorization: Bearer %s\n' "$(tr -d '\r\n' < "$bearer")" > "$auth" )
  fi
  session=$(rpc "$url" "$auth" "" \
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"fm-mcp-tools","version":"1"}}}' \
    1 "$WORK/init.json") || return 1
  rpc "$url" "$auth" "$session" '{"jsonrpc":"2.0","method":"notifications/initialized"}' "" /dev/null >/dev/null || return 1
  printf '[]' > "$WORK/tools.json"
  while :; do
    n=$((n + 1))
    [ "$n" -le 50 ] || { echo "more than 50 pages of tools" >&2; return 1; }
    page=$(jq -cn --argjson id $((n + 1)) --arg c "$cursor" \
      '{jsonrpc: "2.0", id: $id, method: "tools/list", params: (if $c == "" then {} else {cursor: $c} end)}')
    rpc "$url" "$auth" "$session" "$page" $((n + 1)) "$WORK/page.json" >/dev/null || return 1
    tools=$(jq -c --slurpfile have "$WORK/tools.json" '$have[0] + (.result.tools // [])' "$WORK/page.json")
    printf '%s' "$tools" > "$WORK/tools.json"
    cursor=$(jq -r '.result.nextCursor // empty' "$WORK/page.json")
    [ -n "$cursor" ] || break
  done
  jq -S -n --slurpfile init "$WORK/init.json" --slurpfile tools "$WORK/tools.json" '{
      server: {name: ($init[0].result.serverInfo.name // ""), version: ($init[0].result.serverInfo.version // "")},
      instructions: ($init[0].result.instructions // ""),
      tools: ($tools[0] | map({name, title: (.title // ""), description: (.description // ""),
                               inputSchema: (.inputSchema // {}), annotations: (.annotations // {})}) | sort_by(.name))
    }' > "$out"
}

# origin <url>: the url's scheme and host, without any user, path or query.
# The user part ends at the authority's last "@", since a password may hold one.
origin() {
  local authority=${1#*://}
  authority=${authority%%[/?#]*}
  printf '%s://%s' "${1%%://*}" "${authority##*@}"
}

# clean_text: stdin as one line with every control character a space, cut to
# 200 characters, so server-supplied text cannot add or hide briefing lines.
clean_text() {
  jq -Rrs 'rtrimstr("\n") | explode | map(if . < 32 or (. >= 127 and . < 160) then 32 else . end) | implode | .[0:200]'
}

fingerprint() {
  jq -S -c '{instructions, tools}' "$1" | shasum -a 256 | cut -c1-12
}

if [ "$action" = record ]; then
  [ $# -ge 2 ] || die_usage "record needs <name> <url>"
  name=$1 url=$2
  shift 2
  bearer=
  case "${1:-}" in
    --bearer-file)
      [ $# -eq 2 ] || die_usage "--bearer-file needs one path"
      bearer=$2
      case "$bearer" in /*) ;; *) bearer="$PWD/$bearer" ;; esac
      ;;
    '') ;;
    *) die_usage "unknown argument '$1'" ;;
  esac
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die_usage "'$name' is not a record name"
  case "$url" in https://*) ;; *) die_usage "the url must start with https://" ;; esac
  if ! list_server "$url" "$bearer" "$WORK/now.json" 2> "$WORK/why"; then
    echo "fm-mcp-tools: could not list $name's tools: $(cat "$WORK/why")" >&2
    exit 1
  fi
  mkdir -p "$RECORDS" || exit 1
  jq -S --arg name "$name" --arg url "$url" --arg bearer "$bearer" --arg date "$(date +%F)" \
    '{name: $name, url: $url, bearer_file: $bearer, recorded: $date} + .' "$WORK/now.json" \
    > "$RECORDS/$name.json.tmp" && mv "$RECORDS/$name.json.tmp" "$RECORDS/$name.json" || exit 1
  # shellcheck disable=SC2016  # jq program.
  jq -r 'def visible: if (explode | any(. < 9 or (. > 10 and . < 32) or (. >= 127 and . < 160))) then tojson else . end;
         "server: \(.server.name | visible) \(.server.version | visible)",
         "instructions: \(if .instructions == "" then "(none)" else (.instructions | visible) end)",
         "tools: \(.tools | length)",
         (.tools[] | "", "## \(.name | visible)", (.description | visible))' "$RECORDS/$name.json"
  echo
  echo "recorded $RECORDS/$name.json ($(fingerprint "$RECORDS/$name.json"))"
  exit 0
fi

write=1
case "${1:-}" in
  '') ;;
  --no-write) write=0; [ $# -eq 1 ] || die_usage "check takes at most --no-write" ;;
  *) die_usage "unknown argument '$1'" ;;
esac

today=$(date +%F)
BRIEFING="$DATA/morning/$today.md"
briefing_line() { fm_security_briefing_line "$BRIEFING" '## MCP tool check' "$1"; }

status=0 checked=0 changed=0
shopt -s nullglob
for record in "$RECORDS"/*.json; do
  name=$(jq -r '.name // empty' "$record" 2>/dev/null)
  url=$(jq -r '.url // empty' "$record" 2>/dev/null)
  bearer=$(jq -r '.bearer_file // empty' "$record" 2>/dev/null)
  if [ -z "$name" ] || [ -z "$url" ]; then
    name=${record##*/}; name=${name%.json}
    line="- **MCP tool check failed for $name:** its record is unreadable ($record)."
    echo "fm-mcp-tools: $name: unreadable record" >&2
    status=1
    if [ "$write" = 1 ]; then briefing_line "$line" || status=1; else echo "would brief: $line"; fi
    continue
  fi
  case "$url" in
    https://*) ;;
    *)
      line="- **MCP tool check failed for $name:** its record's url is not https, so it was not read."
      echo "fm-mcp-tools: $name: the recorded url is not https" >&2
      status=1
      if [ "$write" = 1 ]; then briefing_line "$line" || status=1; else echo "would brief: $line"; fi
      continue
      ;;
  esac
  if ! list_server "$url" "$bearer" "$WORK/now.json" 2> "$WORK/why"; then
    why=$(head -1 "$WORK/why" | clean_text)
    line="- **MCP tool check failed for $name:** could not list its tools ($why), so a change would go unseen."
    echo "fm-mcp-tools: $name: $why" >&2
    status=1
    if [ "$write" = 1 ]; then briefing_line "$line" || status=1; else echo "would brief: $line"; fi
    continue
  fi
  checked=$((checked + 1))
  was=$(fingerprint "$record")
  now=$(fingerprint "$WORK/now.json")
  key="$name ($(origin "$url")): tool list now "
  last=$(fm_security_log_rows_containing "| mcp-change | $key" | awk -v head="| mcp-change | $key" '
    BEGIN { h = "[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]" }
    substr($0, 1, 13) ~ /^\| [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] $/ && substr($0, 14, length(head)) == head {
      rest = substr($0, 14 + length(head))
      if (rest ~ ("^" h ", reviewed " h " \\| ")) last = substr(rest, 1, 12) " " substr(rest, 24, 12)
    }
    END { if (last != "") print last }')
  [ "$last" != "$now $was" ] || continue
  if [ "$was" = "$now" ]; then
    [ -n "$last" ] && [ "${last#* }" = "$was" ] || continue
    changed=$((changed + 1))
    diff="back to the reviewed list"
    line="- **MCP tool change on $name:** its tools and instructions are back to the reviewed list."
  else
    changed=$((changed + 1))
    # shellcheck disable=SC2016  # jq program.
    diff=$(jq -r -n --slurpfile a "$record" --slurpfile b "$WORK/now.json" '
    def clean: explode | map(if . < 32 or (. >= 127 and . < 160) then 32 else . end) | implode | .[0:80];
    ($a[0].tools | map({key: .name, value: .}) | from_entries) as $old
    | ($b[0].tools | map({key: .name, value: .}) | from_entries) as $new
    | [ (if $a[0].instructions != $b[0].instructions then "instructions changed" else empty end),
        (($new | keys) - ($old | keys) | if length > 0 then "added " + (map(clean) | join(", ")) else empty end),
        (($old | keys) - ($new | keys) | if length > 0 then "removed " + (map(clean) | join(", ")) else empty end),
        ([$new | keys[] | select($old[.] != null and $old[.] != $new[.])] | if length > 0 then "changed " + (map(clean) | join(", ")) else empty end),
        ($b[0].tools | map(.name) | if length != (unique | length) then "a tool name now repeats" else empty end)
      ] | join("; ") | if . == "" then "tool list changed" else . end' | clean_text)
    line="- **MCP tool change on $name:** $diff; review it before the next session uses it, then record it again."
  fi
  what="$key$now, reviewed $was"
  if [ "$write" = 0 ]; then
    echo "would log: mcp-change | $what | nightly MCP tool check: $diff"
    echo "would brief: $line"
    continue
  fi
  fm_security_log_append mcp-change "$what" "nightly MCP tool check: $diff" open || status=1
  briefing_line "$line" || status=1
done
echo "fm-mcp-tools: $checked servers read, $changed changed"
exit "$status"
