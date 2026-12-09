#!/usr/bin/env bash
# Behavior tests for bin/fm-boards-feed.py, the feed bin/fm-boards-feed.sh
# serves: the open board list it derives from registered Lavish sources and
# Lavish's session store (~/.lavish-axi/state.json, here under a test HOME, or
# state.json in LAVISH_AXI_STATE_DIR when that is set),
# the WebSocket push on arm and retire, silence when nothing changed, a store
# it cannot use, a folder it cannot watch, and refusal of a connection that is
# not from a browser extension. Each run listens on a free port of its own.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

FEED="$ROOT/bin/fm-boards-feed.py"
TMP_ROOT=$(fm_test_tmproot fm-boards-feed)
FEED_PID=''
unset LAVISH_AXI_STATE_DIR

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
  mkdir -p "$home/state/procevent" "$home/.lavish-axi"
  for k in "$K1" "$K2" "$KE"; do
    printf 'adapter=lavish\n' > "$home/state/procevent/lavish-$k.source"
  done
  printf 'x\n' > "$home/state/procevent/lavish-$K1.16777229-1.last-launch"
  cat > "$home/.lavish-axi/state.json" <<JSON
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
  HOME="$1" python3 "$FEED" --state "$1/state" --port "$2" 2>"$1/feed.log" &
  FEED_PID=$!
  for _ in $(seq 1 50); do
    python3 -c 'import socket,sys; socket.create_connection(("127.0.0.1", int(sys.argv[1])), 0.2)' "$2" 2>/dev/null && return 0
    sleep 0.1
  done
  fail "feed did not start listening: $(cat "$1/feed.log")"
}

# A minimal WebSocket client: print the board addresses of each boards message, one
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
            print("boards", " ".join(b["url"] for b in msg["boards"]), flush=True)
        if trigger and not fired:
            fired = True
            subprocess.run(["bash", trigger], check=True)
except (socket.timeout, EOFError):
    pass
PY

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
  expected=$(printf 'status 101\nboards %s %s\nboards %s %s %s\nboards %s %s' \
    "$HOST/session/$K1" "$HOST/session/$K2" \
    "$HOST/session/$K1" "$HOST/session/$K2" "http://127.0.0.1:4387/session/$K3" \
    "$HOST/session/$K2" "http://127.0.0.1:4387/session/$K3")
  [ "$out" = "$expected" ] || fail "unexpected pushes:
$out
expected:
$expected"
  pass "the feed lists registered, unended boards at their saved address, pushes on arm and retire, and stays quiet on unrelated writes"
}

test_a_store_with_no_sessions_object_lists_nothing_until_fixed() {
  local home port out
  home=$(make_home badstore)
  mv "$home/.lavish-axi/state.json" "$home/good.json"
  printf '[]\n' > "$home/.lavish-axi/state.json"
  port=$(free_port)
  start_feed "$home" "$port"
  cat > "$home/trigger.sh" <<SH
sleep 0.5
mv "$home/good.json" "$home/.lavish-axi/state.json"
SH
  out=$(python3 "$TMP_ROOT/client.py" "$port" "chrome-extension://abc" 2.5 "$home/trigger.sh") || fail "client failed"
  stop_feed
  [ "$out" = "$(printf 'status 101\nboards \nboards %s %s' "$HOST/session/$K1" "$HOST/session/$K2")" ] \
    || fail "unexpected pushes with an unusable store: $out
log: $(cat "$home/feed.log")"
  assert_contains "$(cat "$home/feed.log")" "holds no sessions object" "the unusable store is logged"
  pass "a store that is not an object lists no board, and the feed keeps watching until it is usable"
}

test_reads_and_watches_the_store_in_lavish_axi_state_dir() {
  local home port out
  home=$(make_home statedir)
  mkdir -p "$home/lavish-state"
  mv "$home/.lavish-axi/state.json" "$home/lavish-state/state.json"
  printf '{"sessions": {}}\n' > "$home/.lavish-axi/state.json"
  port=$(free_port)
  LAVISH_AXI_STATE_DIR="$home/lavish-state" start_feed "$home" "$port"
  cat > "$home/trigger.sh" <<SH
sleep 0.5
python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); d["sessions"][sys.argv[2]]["status"] = "ended"; json.dump(d, open(sys.argv[3], "w"))' "$home/lavish-state/state.json" "$K2" "$home/next.json"
mv "$home/next.json" "$home/lavish-state/state.json"
SH
  out=$(python3 "$TMP_ROOT/client.py" "$port" "chrome-extension://abc" 2.5 "$home/trigger.sh") || fail "client failed"
  stop_feed
  [ "$out" = "$(printf 'status 101\nboards %s %s\nboards %s' "$HOST/session/$K1" "$HOST/session/$K2" "$HOST/session/$K1")" ] \
    || fail "unexpected pushes with LAVISH_AXI_STATE_DIR set: $out
log: $(cat "$home/feed.log")"
  pass "with LAVISH_AXI_STATE_DIR set, the feed reads and watches the store there, as lavish-axi does, not ~/.lavish-axi"
}

test_a_folder_it_cannot_watch_ends_the_feed() {
  local home port rc
  home=$(make_home nofolder)
  rm -rf "$home/state/procevent"
  port=$(free_port)
  HOME="$home" python3 "$FEED" --state "$home/state" --port "$port" 2>"$home/feed.log" &
  FEED_PID=$!
  for _ in $(seq 1 50); do
    kill -0 "$FEED_PID" 2>/dev/null || break
    sleep 0.1
  done
  kill -0 "$FEED_PID" 2>/dev/null && fail "the feed kept running with a folder it cannot watch"
  wait "$FEED_PID"
  rc=$?
  FEED_PID=''
  [ "$rc" -ne 0 ] || fail "the feed exited 0 with a folder it cannot watch"
  assert_contains "$(cat "$home/feed.log")" "cannot watch $home/state/procevent" "it names the folder"
  pass "a folder it cannot watch ends the feed non-zero, for the launch agent to start it again"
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

test_install_waits_out_a_loaded_agent_before_loading_again() {
  local h fb out
  h="$TMP_ROOT/install"
  fb="$h/fakebin"
  mkdir -p "$fb" "$h/home" "$h/fmhome/state"
  cat > "$fb/launchctl" <<'SH'
#!/usr/bin/env bash
s="$FAKE_LAUNCHD/state"
case "$1" in
  bootout) [ "$(cat "$s" 2>/dev/null)" != loaded ] || echo 'tearing 2' > "$s" ;;
  print)
    case "$(cat "$s" 2>/dev/null)" in
      loaded) exit 0 ;;
      'tearing 0') rm -f "$s"; exit 113 ;;
      tearing*) n=$(cut -d' ' -f2 "$s"); echo "tearing $((n - 1))" > "$s"; exit 0 ;;
      *) exit 113 ;;
    esac ;;
  bootstrap)
    [ ! -e "$s" ] || { echo 'Bootstrap failed: 5: Input/output error' >&2; exit 5; }
    echo loaded > "$s" ;;
esac
exit 0
SH
  chmod +x "$fb/launchctl"
  if ! command -v plutil >/dev/null 2>&1; then
    printf '#!/bin/sh\nexit 0\n' > "$fb/plutil"
    chmod +x "$fb/plutil"
  fi
  echo loaded > "$h/state"
  out=$(env HOME="$h/home" PATH="$fb:$PATH" FAKE_LAUNCHD="$h" FM_HOME="$h/fmhome" \
    "$ROOT/bin/fm-boards-feed.sh" install 2>&1) || fail "install over a loaded agent whose teardown lags failed: $out"
  assert_contains "$out" "installed: local.firstmate.boards-feed" "install must report the agent it loaded"
  [ "$(cat "$h/state")" = loaded ] || fail "the agent was not loaded again after its teardown finished"
  [ -f "$h/home/Library/LaunchAgents/local.firstmate.boards-feed.plist" ] || fail "install did not write the agent's plist"
  pass "install over a loaded agent waits for its teardown, then loads the new one"
}

fm_test_run \
  test_push_on_arm_and_retire_only \
  test_a_store_with_no_sessions_object_lists_nothing_until_fixed \
  test_reads_and_watches_the_store_in_lavish_axi_state_dir \
  test_a_folder_it_cannot_watch_ends_the_feed \
  test_refuses_web_page_origin \
  test_install_waits_out_a_loaded_agent_before_loading_again
