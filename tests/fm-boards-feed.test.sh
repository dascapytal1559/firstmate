#!/usr/bin/env bash
# Behavior tests for bin/fm-boards-feed.sh and bin/fm-boards-feed.py: the open
# board list it derives from registered Lavish sources and Lavish's session
# store, the WebSocket push on arm and retire, silence when nothing changed,
# and refusal of a connection that is not from a browser extension.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FEED="$ROOT/bin/fm-boards-feed.sh"
TMP_ROOT=$(fm_test_tmproot fm-boards-feed)
FEED_PID=''

command -v python3 >/dev/null 2>&1 || { echo "skip: python3 not found"; exit 0; }
python3 -c 'import select; select.kqueue' 2>/dev/null || { echo "skip: needs kqueue (macOS or BSD)"; exit 0; }

stop_feed() {
  if [ -n "$FEED_PID" ]; then
    kill "$FEED_PID" 2>/dev/null
    wait "$FEED_PID" 2>/dev/null
    FEED_PID=''
  fi
}
trap 'stop_feed; fm_test_cleanup' EXIT

HOST=http://boards.test:4387
K1=1111111111111111
K2=2222222222222222
K3=3333333333333333
KE=eeeeeeeeeeeeeeee

# A home with three registered Lavish sources (one whose session ended) and a
# Lavish store that also holds an unregistered session.
make_home() {  # <name>
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state/procevent" "$home/lavish"
  for k in "$K1" "$K2" "$KE"; do
    printf 'adapter=lavish\n' > "$home/state/procevent/lavish-$k.source"
  done
  printf 'x\n' > "$home/state/procevent/lavish-$K1.16777229-1.last-launch"
  cat > "$home/lavish/state.json" <<JSON
{"sessions": {
  "$K1": {"key": "$K1", "file": "/b/one/board.html", "url": "$HOST/session/$K1", "status": "open"},
  "$K2": {"key": "$K2", "file": "/b/two/board.html", "url": "$HOST/session/$K2", "status": "open"},
  "$K3": {"key": "$K3", "file": "/b/three/board.html", "url": "http://127.0.0.1:4387/session/$K3", "status": "open"},
  "$KE": {"key": "$KE", "file": "/b/e/board.html", "url": "$HOST/session/$KE", "status": "ended"}
}}
JSON
  printf '%s\n' "$home"
}

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

start_feed() {  # <home> <port>
  FM_STATE_OVERRIDE="$1/state" LAVISH_AXI_STATE_DIR="$1/lavish" FM_BOARDS_FEED_PORT="$2" \
    FM_BOARDS_FEED_PYTHON=python3 "$FEED" serve 2>"$1/feed.log" &
  FEED_PID=$!
  local i
  for i in $(seq 1 50); do
    python3 -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), 0.2)' "$2" 2>/dev/null && return 0
    sleep 0.1
  done
  fail "feed did not start listening: $(cat "$1/feed.log")"
}

# A minimal WebSocket client: print the board keys of each boards message, one
# line per message, for <seconds>; `ping` lines for pings. With a <trigger>
# file, run it through bash after the first message.
cat > "$TMP_ROOT/client.py" <<'PY'
import base64, json, os, socket, struct, subprocess, sys, time
port, origin, seconds = int(sys.argv[1]), sys.argv[2], float(sys.argv[3])
trigger = sys.argv[4] if len(sys.argv) > 4 else ""
s = socket.create_connection(("127.0.0.1", port), 5)
key = base64.b64encode(os.urandom(16)).decode()
s.sendall(("GET /boards HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
           f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\nOrigin: {origin}\r\n\r\n").encode())
head = b""
while b"\r\n\r\n" not in head:
    c = s.recv(1)
    if not c: break
    head += c
status = head.split(b"\r\n", 1)[0].decode()
print("status", status.split(" ")[1] if " " in status else status, flush=True)
if " 101 " not in status: sys.exit(0)
end = time.time() + seconds
buf = b""
fired = False
def need(n):
    global buf
    while len(buf) < n:
        s.settimeout(max(0.01, end - time.time()))
        c = s.recv(4096)
        if not c: raise EOFError
        buf += c
    out, buf = buf[:n], buf[n:]
    return out
try:
    while time.time() < end:
        b1, b2 = need(2)
        n = b2 & 0x7F
        if n == 126: n = struct.unpack("!H", need(2))[0]
        elif n == 127: n = struct.unpack("!Q", need(8))[0]
        msg = json.loads(need(n))
        if msg["type"] == "ping":
            print("ping", flush=True)
        else:
            print("boards", " ".join(b["key"] for b in msg["boards"]), "|", " ".join(msg["origins"]), flush=True)
        if trigger and not fired:
            fired = True
            subprocess.run(["bash", trigger], check=True)
except (socket.timeout, EOFError):
    pass
PY

test_once_lists_registered_open_boards() {
  local home out
  home=$(make_home once)
  out=$(FM_STATE_OVERRIDE="$home/state" LAVISH_AXI_STATE_DIR="$home/lavish" FM_BOARDS_FEED_PYTHON=python3 "$FEED" once) \
    || fail "once failed"
  [ "$(jq -r '[.boards[].key] | join(" ")' <<<"$out")" = "$K1 $K2" ] || fail "once listed the wrong boards: $out"
  [ "$(jq -r '.boards[0].url' <<<"$out")" = "$HOST/session/$K1" ] || fail "once gave the wrong url: $out"
  [ "$(jq -r '.origins | join(" ")' <<<"$out")" = "http://127.0.0.1:4387 $HOST" ] || fail "once gave the wrong origins: $out"
  pass "once lists registered, unended boards with their saved address"
}

test_push_on_arm_and_retire_only() {
  local home port out
  home=$(make_home push)
  port=$(free_port)
  start_feed "$home" "$port"
  # Arm K3, then an unrelated write, then retire K1: exactly two pushes follow the first.
  cat > "$home/trigger.sh" <<SH
sleep 0.5
printf 'adapter=lavish\n' > "$home/state/procevent/lavish-$K3.source"
sleep 0.8
printf 'y\n' > "$home/state/procevent/lavish-$K1.16777230-2.last-launch"
sleep 0.8
rm "$home/state/procevent/lavish-$K1.source"
SH
  out=$(python3 "$TMP_ROOT/client.py" "$port" "chrome-extension://abc" 5 "$home/trigger.sh") || fail "client failed"
  stop_feed
  local expected
  expected=$(printf 'status 101\nboards %s %s | http://127.0.0.1:4387 %s\nboards %s %s %s | http://127.0.0.1:4387 %s\nboards %s %s | http://127.0.0.1:4387 %s' \
    "$K1" "$K2" "$HOST" "$K1" "$K2" "$K3" "$HOST" "$K2" "$K3" "$HOST")
  [ "$out" = "$expected" ] || fail "unexpected pushes:
$out
expected:
$expected"
  pass "the feed pushes on arm and retire and stays quiet on unrelated writes"
}

test_refuses_web_page_origin() {
  local home port out
  home=$(make_home origin)
  port=$(free_port)
  start_feed "$home" "$port"
  out=$(python3 "$TMP_ROOT/client.py" "$port" "https://example.com" 2) || fail "client failed"
  stop_feed
  [ "$out" = "status 403" ] || fail "a web page origin was not refused: $out"
  pass "a connection from a web page is refused"
}

fm_test_run \
  test_once_lists_registered_open_boards \
  test_push_on_arm_and_retire_only \
  test_refuses_web_page_origin
