<!-- derived-from: docs/supervision-protocols/claude.md sha256=b0b30eee77292b1c95f2037971aeb14357e8ad39411a67feab4b9c4ef8691c10 -->
# Supervision on Claude: the always-loaded core

The Stop hook owns the watcher on Claude; AGENTS.md section 8 owns how a wake is handled.

- Never arm or re-arm the watcher yourself after an ordinary wake: every turn end does it (`bin/fm-claude-stop-autoarm.sh`), and `watcher: started` or `watcher: attached` in its output is proof that one live cycle exists.
- A wake reaches you as a `Stop hook feedback` message (`signal:`, `stale:`, `check:` or `heartbeat`): run `bin/fm-wake-drain.sh` first, handle what it presents, then run the exact `--ack-through` command it prints as `WAKE_ACK_REQUIRED`.
- Act only on real wake records, the drain's `OPEN DECISIONS` and `UNREAD STATUS` entries, or a real watcher reason line; an attach-status line alone is never a wake.
- On the one `firstmate watcher auto-arm FAILED ...` notice: drain, inspect the automatic mechanism's failure, and do not turn it into a repeating manual-arm loop.
  If the Stop hook does not claim the home or reports an exhausted failure, inspect its registration and the watcher's startup before ending the turn.
- Waiting on the watcher is silent: send no idle progress while it is parked.
