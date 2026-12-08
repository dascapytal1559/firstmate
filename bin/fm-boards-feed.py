#!/usr/bin/env python3
"""fm-boards-feed.py - push this home's open Lavish review boards to the Boards Chrome extension.

A board is open while its Lavish process-event source is registered in
state/procevent (one `lavish-<key>.source` record per board, written when the
board is armed and removed when it retires) and its Lavish session is not
ended. The board's address is the `url` Lavish saved for that session key in
its own session store. Nothing here changes either record; it only reads them.

The feed is event-driven end to end. A kqueue watch on the source folder and
on Lavish's state folder wakes it when a board is armed, retired, or its
session changes; it then recomputes the list and pushes it only when the list
changed. Clients connect over a WebSocket on 127.0.0.1 and receive:

  {"type": "boards", "boards": [{"key", "url"}, ...], "origins": [...]}
      once on connect and again after every change, boards sorted by key.
      `origins` lists every board server origin in Lavish's store, so the
      extension can recognise a retired board's tab after it restarts.
  {"type": "ping"}
      every PING_SECONDS while connected. A Chrome extension service worker
      stays alive only while it exchanges WebSocket messages at least every
      30 seconds, so this ping is what keeps the extension listening.

Only an Origin of chrome-extension://... may connect, so an ordinary web page
in the captain's browser cannot read the list. `--once` prints the current
list as JSON and exits, for checks.

The launch wrapper bin/fm-boards-feed.sh owns starting, installing and naming
this process; docs/configuration.md "Review boards in a Chrome tab group" owns
the operator contract.
"""

import argparse
import base64
import hashlib
import json
import os
import re
import select
import socket
import struct
import sys
import threading
import time

PING_SECONDS = 20
SETTLE_SECONDS = 0.2
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
SOURCE_RE = re.compile(r"\Alavish-([0-9a-f]{16})\.source\Z")
URL_RE = re.compile(r"\Ahttps?://[A-Za-z0-9.\-\[\]:]+/session/[0-9a-f]{16}\Z")
ORIGIN_RE = re.compile(r"\A(https?://[A-Za-z0-9.\-\[\]:]+)/session/[0-9a-f]{16}\Z")


def log(msg):
    sys.stderr.write(time.strftime("%Y-%m-%dT%H:%M:%S ") + msg + "\n")
    sys.stderr.flush()


def read_boards(source_dir, lavish_state):
    """Return (open boards as a sorted list of dicts, sorted board server origins)."""
    try:
        names = os.listdir(source_dir)
    except FileNotFoundError:
        names = []
    keys = sorted(m.group(1) for m in map(SOURCE_RE.match, names) if m)
    sessions = {}
    try:
        with open(lavish_state, encoding="utf-8") as fh:
            sessions = json.load(fh).get("sessions") or {}
    except (OSError, ValueError) as err:
        log(f"cannot read Lavish session store: {err}")
    origins = sorted({m.group(1) for m in (ORIGIN_RE.match(s.get("url") or "")
                                           for s in sessions.values() if isinstance(s, dict)) if m})
    boards = []
    for key in keys:
        sess = sessions.get(key)
        if not isinstance(sess, dict) or sess.get("status") == "ended":
            continue
        url = sess.get("url") or ""
        if not URL_RE.match(url):
            continue
        boards.append({"key": key, "url": url})
    return boards, origins


class Feed:
    def __init__(self, source_dir, lavish_state):
        self.source_dir = source_dir
        self.lavish_state = lavish_state
        self.lock = threading.Lock()
        self.clients = set()
        self.boards, self.origins = read_boards(source_dir, lavish_state)

    def message(self):
        return json.dumps({"type": "boards", "boards": self.boards, "origins": self.origins})

    def refresh(self):
        boards, origins = read_boards(self.source_dir, self.lavish_state)
        with self.lock:
            if (boards, origins) == (self.boards, self.origins):
                return
            self.boards, self.origins = boards, origins
            msg = self.message()
            clients = list(self.clients)
        log(f"boards changed: {len(boards)} open; pushing to {len(clients)} client(s)")
        for c in clients:
            c.send_text(msg)


class Client:
    def __init__(self, sock):
        self.sock = sock
        self.wlock = threading.Lock()
        self.alive = True

    def send_text(self, text):
        data = text.encode("utf-8")
        n = len(data)
        if n < 126:
            head = struct.pack("!BB", 0x81, n)
        elif n < 65536:
            head = struct.pack("!BBH", 0x81, 126, n)
        else:
            head = struct.pack("!BBQ", 0x81, 127, n)
        self._send(head + data)

    def _send(self, frame):
        with self.wlock:
            if not self.alive:
                return
            try:
                self.sock.sendall(frame)
            except OSError:
                self.alive = False

    def close(self):
        self.alive = False
        try:
            self.sock.close()
        except OSError:
            pass


def recv_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("closed")
        buf += chunk
    return buf


def handshake(sock):
    """Read the HTTP upgrade request; return True when it is accepted."""
    sock.settimeout(10)
    raw = b""
    while b"\r\n\r\n" not in raw:
        chunk = sock.recv(4096)
        if not chunk or len(raw) > 16384:
            return False
        raw += chunk
    lines = raw.split(b"\r\n\r\n", 1)[0].decode("latin-1").split("\r\n")
    headers = {}
    for line in lines[1:]:
        if ":" in line:
            k, v = line.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    origin = headers.get("origin", "")
    key = headers.get("sec-websocket-key", "")
    if not lines[0].startswith("GET /boards ") or headers.get("upgrade", "").lower() != "websocket" or not key:
        sock.sendall(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        return False
    if not origin.startswith("chrome-extension://"):
        sock.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        log(f"refused a connection from origin {origin or '(none)'}")
        return False
    accept = base64.b64encode(hashlib.sha1((key + WS_GUID).encode()).digest()).decode()
    sock.sendall(
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        f"Sec-WebSocket-Accept: {accept}\r\n\r\n".encode()
    )
    sock.settimeout(None)
    return True


def serve_client(feed, sock):
    if not handshake(sock):
        sock.close()
        return
    client = Client(sock)
    with feed.lock:
        feed.clients.add(client)
        msg = feed.message()
    client.send_text(msg)
    try:
        while client.alive:
            b1, b2 = recv_exact(sock, 2)
            opcode, masked, n = b1 & 0x0F, b2 & 0x80, b2 & 0x7F
            if n == 126:
                n = struct.unpack("!H", recv_exact(sock, 2))[0]
            elif n == 127:
                n = struct.unpack("!Q", recv_exact(sock, 8))[0]
            if n > 65536:
                break
            mask = recv_exact(sock, 4) if masked else b"\0\0\0\0"
            payload = bytes(c ^ mask[i % 4] for i, c in enumerate(recv_exact(sock, n)))
            if opcode == 0x8:
                client._send(struct.pack("!BB", 0x88, 0))
                break
            if opcode == 0x9:
                client._send(struct.pack("!BB", 0x8A, len(payload[:125])) + payload[:125])
    except (OSError, ConnectionError, ValueError):
        pass
    finally:
        with feed.lock:
            feed.clients.discard(client)
        client.close()


def pinger(feed):
    ping = json.dumps({"type": "ping"})
    while True:
        time.sleep(PING_SECONDS)
        with feed.lock:
            clients = list(feed.clients)
        for c in clients:
            c.send_text(ping)


def watcher(feed, dirs):
    """Recompute on every change in the watched folders (kqueue, no polling)."""
    kq = select.kqueue()
    fds = []
    for d in dirs:
        try:
            fd = os.open(d, os.O_RDONLY)
        except OSError as err:
            sys.exit(f"cannot watch {d}: {err}")
        fds.append(fd)
        kq.control([select.kevent(fd, select.KQ_FILTER_VNODE, select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                                  select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND | select.KQ_NOTE_ATTRIB)], 0)
    # Lavish rewrites its store in place as well as by rename, so watch the
    # file itself too and re-open that watch whenever it is replaced.
    file_fd = None

    def watch_file():
        nonlocal file_fd
        if file_fd is not None:
            os.close(file_fd)
            file_fd = None
        try:
            file_fd = os.open(feed.lavish_state, os.O_RDONLY)
        except OSError:
            return
        kq.control([select.kevent(file_fd, select.KQ_FILTER_VNODE, select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                                  select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND | select.KQ_NOTE_DELETE
                                  | select.KQ_NOTE_RENAME)], 0)

    watch_file()
    while True:
        kq.control(None, 8, None)
        # Let a burst of writes (an arm writes several records) settle into one push.
        while kq.control(None, 8, SETTLE_SECONDS):
            pass
        watch_file()
        feed.refresh()


def main():
    ap = argparse.ArgumentParser(description="Push this home's open Lavish boards to the Boards Chrome extension.")
    ap.add_argument("--state", required=True, help="state folder of the firstmate home whose boards to serve")
    ap.add_argument("--port", type=int, default=4391)
    ap.add_argument("--lavish-state", default=os.path.join(
        os.environ.get("LAVISH_AXI_STATE_DIR") or os.path.expanduser("~/.lavish-axi"), "state.json"))
    ap.add_argument("--once", action="store_true", help="print the open boards as JSON and exit")
    args = ap.parse_args()
    source_dir = os.path.join(args.state, "procevent")
    if args.once:
        boards, origins = read_boards(source_dir, args.lavish_state)
        print(json.dumps({"boards": boards, "origins": origins}, indent=2))
        return
    feed = Feed(source_dir, args.lavish_state)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", args.port))
    srv.listen(8)
    log(f"serving {len(feed.boards)} open board(s) on ws://127.0.0.1:{args.port}/boards")
    threading.Thread(target=watcher, args=(feed, [source_dir, os.path.dirname(args.lavish_state)]),
                     daemon=True).start()
    threading.Thread(target=pinger, args=(feed,), daemon=True).start()
    while True:
        sock, _ = srv.accept()
        threading.Thread(target=serve_client, args=(feed, sock), daemon=True).start()


if __name__ == "__main__":
    main()
