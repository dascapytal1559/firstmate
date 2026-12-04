#!/usr/bin/env bash
# Behavior tests for the supervision host's dialog mirror (bin/fm-host-mirror.sh,
# docs/supervision-host.md "The dialog mirror"): its writers, driven through the
# tracked hook registrations each primary harness runs, and its feed.
#
# Every writer runs as a child of a fake harness (a bash symlink named
# "claude") whose pid is the home's session lock, from a git checkout that
# passes the primary-scope check, exactly as a primary's own hook runs. Hook
# payloads are the shapes measured from the real harnesses
# (docs/supervision-host.md "The dialog mirror").
# shellcheck disable=SC2016 # single-quoted scripts expand inside their own shells
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MIRROR="$ROOT/bin/fm-host-mirror.sh"
command -v jq >/dev/null 2>&1 || { printf 'skip: jq absent\n'; exit 0; }

TMP_ROOT=$(fm_test_tmproot fm-host-mirror)
FAKEBIN=$(fm_fakebin "$TMP_ROOT/fakebin")
ln -s /bin/bash "$FAKEBIN/claude"
FAKE_CLAUDE="$FAKEBIN/claude"
trap fm_test_cleanup EXIT
unset FM_ROOT_OVERRIDE FM_STATE_OVERRIDE FM_CONFIG_OVERRIDE CLAUDE_PROJECT_DIR CURSOR_PROJECT_DIR

# A primary checkout: git, AGENTS.md, and this repo's bin.
PRIMARY_ROOT="$TMP_ROOT/primary"
mkdir -p "$PRIMARY_ROOT"
git init -q "$PRIMARY_ROOT"
: > "$PRIMARY_ROOT/AGENTS.md"
ln -s "$ROOT/bin" "$PRIMARY_ROOT/bin"

make_home() {  # <name> [1 (empty config/supervision-host) | 0 (none) | off (config/supervision-host-off)]
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/config"
  case "${2:-1}" in
    1) : > "$home/config/supervision-host" ;;
    off) : > "$home/config/supervision-host-off" ;;
  esac
  printf '%s\n' "$home"
}

# Run a shell script as the lock-owning primary session of <home>: the script
# runs under the fake harness whose pid it records as the session lock.
as_session() {  # <home> <script>
  FM_HOME="$1" PRIMARY_ROOT="$PRIMARY_ROOT" MIRROR="$MIRROR" "$FAKE_CLAUDE" -c \
    'printf "%s\n" "$$" > "$FM_HOME/state/.lock"; '"$2"
}

# The command string one tracked registration runs.
claude_cmd() { jq -r --arg e "$1" '.hooks[$e][].hooks[] | select(.command | contains("fm-host-mirror.sh")) | .command' "$ROOT/.claude/settings.json"; }
cursor_cmd() { jq -r --arg e "$1" '.hooks[$e][] | select(.command | contains("fm-host-mirror.sh")) | .command' "$ROOT/.cursor/hooks.json"; }

# Inside an as_session script: one Claude prompt-submit (captain) or Stop
# (main) hook payload carrying <text>, through the mirror's hook writer.
SAY='say() {  # <captain|main> <text> [<id>]
  if [ "$1" = captain ]; then
    jq -cn --arg t "$2" --arg id "${3:-}" "{hook_event_name: \"UserPromptSubmit\", prompt_id: \$id, prompt: \$t}"
  else
    jq -cn --arg t "$2" --arg id "${3:-}" "{hook_event_name: \"Stop\", prompt_id: \$id, last_assistant_message: \$t}"
  fi | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
}
'

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

entries() {  # <home> -> "<tag>|<text>" per entry
  jq -r '"\(.tag)|\(.text)"' "$1/state/.host-mirror.jsonl" 2>/dev/null
}

test_every_harness_registration_writes_the_mirror() {
  local home out
  home=$(make_home harnesses)
  CLAUDE_PROMPT=$(claude_cmd UserPromptSubmit) CLAUDE_STOP=$(claude_cmd Stop) \
  CURSOR_PROMPT=$(cursor_cmd beforeSubmitPrompt) CURSOR_RESPONSE=$(cursor_cmd afterAgentResponse) \
  as_session "$home" '
    run() { printf "%s" "$2" | env CLAUDE_PROJECT_DIR="$PRIMARY_ROOT" CURSOR_PROJECT_DIR="$PRIMARY_ROOT" \
      bash -c "cd \"$PRIMARY_ROOT\" && $1"; }
    run "$CLAUDE_PROMPT" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt_id\":\"c1\",\"prompt\":\"claude captain\"}"
    run "$CLAUDE_STOP" "{\"hook_event_name\":\"Stop\",\"prompt_id\":\"c1\",\"last_assistant_message\":\"claude main\"}"
    run "$CURSOR_PROMPT" "{\"hook_event_name\":\"beforeSubmitPrompt\",\"generation_id\":\"u1\",\"prompt\":\"cursor captain\",\"cursor_version\":\"x\"}"
    run "$CURSOR_RESPONSE" "{\"hook_event_name\":\"afterAgentResponse\",\"generation_id\":\"u1\",\"text\":\"cursor main\",\"cursor_version\":\"x\"}"
  ' || fail "a tracked mirror hook failed"
  out=$(entries "$home")
  assert_equals "captain|claude captain
main|claude main
captain|cursor captain
main|cursor main" "$out" "every tracked registration must write its captain prompt and main reply, in order"
  pass "mirror: the Claude and Cursor registrations each write the captain's prompt and main's reply"
}

# Non-host invariance: on a home opted out by config/supervision-host-off, every
# tracked mirror registration prints nothing and leaves the home's state
# byte-for-byte as it was, even for the lock-owning primary session in a
# primary checkout.
test_home_that_opted_out_is_untouched() {
  local home before after
  home=$(make_home opted-out off)
  printf 'working: demo\n' > "$home/state/demo.status"
  # The fixture's own session lock is written by as_session, not by a writer.
  snapshot() { (cd "$1/state" && find . -type f ! -name .lock | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done); }
  before=$(snapshot "$home")
  CLAUDE_PROMPT=$(claude_cmd UserPromptSubmit) CLAUDE_STOP=$(claude_cmd Stop) \
  CURSOR_PROMPT=$(cursor_cmd beforeSubmitPrompt) CURSOR_RESPONSE=$(cursor_cmd afterAgentResponse) \
  as_session "$home" '
    run() { printf "%s" "$2" | env CLAUDE_PROJECT_DIR="$PRIMARY_ROOT" CURSOR_PROJECT_DIR="$PRIMARY_ROOT" \
      bash -c "cd \"$PRIMARY_ROOT\" && $1"; }
    run "$CLAUDE_PROMPT" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"hello\"}"
    run "$CURSOR_PROMPT" "{\"hook_event_name\":\"beforeSubmitPrompt\",\"prompt\":\"hello\",\"cursor_version\":\"x\"}"
    run "$CLAUDE_STOP" "{\"hook_event_name\":\"Stop\",\"last_assistant_message\":\"hi\"}"
    run "$CURSOR_RESPONSE" "{\"hook_event_name\":\"afterAgentResponse\",\"text\":\"hi\",\"cursor_version\":\"x\"}"
  ' > "$home/writers.out" 2>&1 || fail "a mirror registration failed on a home that opted out: $(cat "$home/writers.out")"
  [ ! -s "$home/writers.out" ] || fail "a mirror registration printed on a home that opted out: $(cat "$home/writers.out")"
  after=$(snapshot "$home")
  assert_equals "$before" "$after" "a mirror writer changed the state of a home that opted out"
  pass "mirror: a home opted out by config/supervision-host-off is untouched by every tracked mirror registration"
}

# Default-on for Claude: with no config/supervision-host, the Claude
# registrations write the mirror, while Cursor's stay file-gated and write
# nothing.
test_home_without_the_file_mirrors_only_claude() {
  local home out
  home=$(make_home without-file 0)
  CLAUDE_PROMPT=$(claude_cmd UserPromptSubmit) CLAUDE_STOP=$(claude_cmd Stop) \
  CURSOR_PROMPT=$(cursor_cmd beforeSubmitPrompt) CURSOR_RESPONSE=$(cursor_cmd afterAgentResponse) \
  as_session "$home" '
    run() { printf "%s" "$2" | env CLAUDE_PROJECT_DIR="$PRIMARY_ROOT" CURSOR_PROJECT_DIR="$PRIMARY_ROOT" \
      bash -c "cd \"$PRIMARY_ROOT\" && $1"; }
    run "$CLAUDE_PROMPT" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt_id\":\"c1\",\"prompt\":\"claude captain\"}"
    run "$CLAUDE_STOP" "{\"hook_event_name\":\"Stop\",\"prompt_id\":\"c1\",\"last_assistant_message\":\"claude main\"}"
    run "$CURSOR_PROMPT" "{\"hook_event_name\":\"beforeSubmitPrompt\",\"generation_id\":\"u1\",\"prompt\":\"cursor captain\",\"cursor_version\":\"x\"}"
    run "$CURSOR_RESPONSE" "{\"hook_event_name\":\"afterAgentResponse\",\"generation_id\":\"u1\",\"text\":\"cursor main\",\"cursor_version\":\"x\"}"
  ' || fail "a tracked mirror hook failed"
  out=$(entries "$home")
  assert_equals "captain|claude captain
main|claude main" "$out" "only the Claude registrations may write the mirror on a home without the file"
  pass "mirror: without config/supervision-host the Claude registrations write the mirror and Cursor's stay inert"
}

test_writers_are_inert_on_a_home_that_opted_out() {
  local home crew out
  home=$(make_home opted-out-writer off)
  as_session "$home" '
    printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"hello\"}" | "$MIRROR" hook claude
  ' || fail "an inert writer failed"
  assert_absent "$home/state/.host-mirror.jsonl" "a home opted out by config/supervision-host-off must mirror nothing"
  crew="$TMP_ROOT/crew-worktree"
  mkdir -p "$crew"
  out=$(printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"hello"}' | FM_HOME="$crew" "$MIRROR" hook claude 2>&1)
  [ -z "$out" ] || fail "an inert writer printed: $out"
  assert_absent "$crew/state" "an inert writer must create nothing in a home without config/ or state/"
  pass "mirror: writers stay silent and write nothing on a home that opted out or has no state"
}

test_operational_foreign_and_unowned_input_is_dropped() {
  local home other
  home=$(make_home dropped)
  as_session "$home" '
    printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"\342\201\243FIRSTMATE_OP: v1 watcher: signal: demo.status\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
    printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"from cursor\",\"cursor_version\":\"x\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
    printf "%s" "{\"hook_event_name\":\"PreToolUse\",\"prompt\":\"not dialog\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
    printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"\\n\\n<task-notification>\\n<summary>Stop hook feedback</summary>\\n</task-notification>\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
    printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"kept\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
  ' || fail "a writer failed"
  assert_equals "captain|kept" "$(entries "$home")" \
    "operational input, a harness-started turn, a Cursor payload on the Claude registration, and a non-dialog event must not be mirrored"

  other=$(make_home unowned)
  sleep 30 &
  printf '%s\n' "$!" > "$other/state/.lock"
  printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"not the owner"}' \
    | FM_HOME="$other" FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$FAKE_CLAUDE" -c '"$0" hook claude' "$MIRROR"
  kill "$(cat "$other/state/.lock")" 2>/dev/null || true
  assert_absent "$other/state/.host-mirror.jsonl" "a session that does not hold the fleet lock must mirror nothing"
  pass "mirror: operational input, a harness-started turn, a foreign host's payload, other events, and a session without the lock are never mirrored"
}

# A record-backed operational doorbell (bin/fm-operational-input.sh record),
# which a harness that strips the typed marker receives instead of the envelope,
# is fleet machinery when its record sits in this home's own inbox; the doorbell
# shape alone proves nothing, so one naming another home's record is dialog.
test_this_homes_operational_doorbell_is_dropped() {
  local home other ours theirs
  home=$(make_home doorbell)
  other=$(make_home doorbell-other)
  ours=$(printf 'A supervision wake is waiting.' | FM_HOME="$home" "$ROOT/bin/fm-operational-input.sh" record watcher) \
    || fail "this home's doorbell could not be written"
  theirs=$(printf 'A supervision wake is waiting.' | FM_HOME="$other" "$ROOT/bin/fm-operational-input.sh" record watcher) \
    || fail "the other home's doorbell could not be written"
  OURS=$ours THEIRS=$theirs as_session "$home" "$SAY"'
    say captain "$OURS" p1
    say captain "$THEIRS" p2
    say captain "kept" p3
  ' || fail "a writer failed"
  assert_equals "captain|$theirs
captain|kept" "$(entries "$home")" \
    "only a doorbell whose record sits in this home's inbox may be dropped as operational input"
  pass "mirror: this home's operational doorbell is never mirrored as the captain's words"
}

# Dialog is recorded as said: a line ending in spaces, blank lines, and
# indentation inside a message survive, and only the whitespace at the very
# end of the message is trimmed.
test_internal_whitespace_is_recorded_verbatim() {
  local home
  home=$(make_home whitespace)
  as_session "$home" "$SAY"'
    say captain "$(printf "first line  \n\n  second line\t\nthird  \n \n")" p1
    say main "$(printf "reply line \n    indented\n\nlast")"$(printf " \n\t ") p1
  ' || fail "a writer failed"
  assert_equals "$(printf 'first line  \n\n  second line\t\nthird')" \
    "$(jq -r 'select(.tag == "captain") | .text' "$home/state/.host-mirror.jsonl")" \
    "a captain prompt must keep its internal whitespace and lose only its trailing whitespace"
  assert_equals "$(printf 'reply line \n    indented\n\nlast')" \
    "$(jq -r 'select(.tag == "main") | .text' "$home/state/.host-mirror.jsonl")" \
    "a main reply must keep its internal whitespace and lose only its trailing whitespace"
  [ "$(jq -j 'select(.tag == "captain") | .text' "$home/state/.host-mirror.jsonl" | tail -c 1)" = d ] \
    || fail "the trailing whitespace at the end of a message must be trimmed"
  pass "mirror: a captain prompt and a main reply keep their internal whitespace and newlines verbatim"
}

test_entries_are_deduplicated_and_capped() {
  local home long text kept
  home=$(make_home capped)
  long=$(awk 'BEGIN { for (i = 0; i < 5000; i++) printf "x" }')
  LONG=$long as_session "$home" "$SAY"'
    for n in 1 2; do printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt_id\":\"p1\",\"prompt\":\"once\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude; done
    say main "$LONG" long
  ' || fail "a writer failed"
  [ "$(grep -c '"text":"once"' "$home/state/.host-mirror.jsonl")" -eq 1 ] || fail "an entry whose id is already recorded must not be appended again"
  text=$(jq -r 'select(.id == "long") | .text' "$home/state/.host-mirror.jsonl")
  kept=$(printf '%s' "$text" | tr -cd x | wc -c | tr -d ' ')
  assert_contains "$text" "[mirror truncated: $((5000 - kept)) characters omitted]" "a long entry must be capped with a truncation note naming what it left out"
  [ "${#text}" -eq 4000 ] || fail "a capped entry must hold 4000 characters with its note, got ${#text}"
  pass "mirror: a repeated entry is recorded once, and a long entry keeps its head and tail within the cap"
}

# A turn that continues after a blocked Stop fires Stop again under the same
# prompt id with its real final reply: only an identical repeat is dropped.
test_a_different_reply_under_the_same_id_is_recorded() {
  local home
  home=$(make_home same-id-reply)
  as_session "$home" "$SAY"'
    say captain "the real final answer" p1
    say main "interim reply before the guard blocked" p1
    say main "the real final answer" p1
    say main "the real final answer" p1
    say main "the real final answer" p2
  ' || fail "a writer failed"
  assert_equals "captain|the real final answer
main|interim reply before the guard blocked
main|the real final answer
main|the real final answer" "$(entries "$home")" \
    "deduplication must preserve different text, tags, and ids, while recording an identical repeat only once"
  pass "mirror: reply deduplication preserves different text, tags, and ids, while recording an identical repeat once"
}

# Presentation can be identical while the uncapped reply changes. Exercise
# both tracked writers, including the transition from records without a raw
# identity, after the first reply has already advanced the feed cursor.
test_equal_capped_replies_keep_their_uncapped_identity() {
  local harness legacy home mirror
  for harness in claude cursor; do
    for legacy in no yes; do
      home=$(make_home "raw-identity-$harness-$legacy")
      mirror="$home/state/.host-mirror.jsonl"
      HARNESS=$harness LEGACY=$legacy \
      RESPONSE_CMD=$(if [ "$harness" = claude ]; then claude_cmd Stop; else cursor_cmd afterAgentResponse; fi) \
      as_session "$home" '
        run() {
          env CLAUDE_PROJECT_DIR="$PRIMARY_ROOT" CURSOR_PROJECT_DIR="$PRIMARY_ROOT" \
            bash -c "$RESPONSE_CMD" < "$FM_HOME/$1.json"
        }
        for middle in A B; do
          jq -cn --arg middle "$middle" --arg harness "$HARNESS" '\''
            ("H" * 2500 + $middle * 1000 + "T" * 2500) as $text
            | if $harness == "claude" then
                {hook_event_name: "Stop", prompt_id: "same-id", last_assistant_message: $text}
              else
                {hook_event_name: "afterAgentResponse", generation_id: "same-id", text: $text, cursor_version: "x"}
              end'\'' > "$FM_HOME/$middle.json"
        done
        run A
        if [ "$LEGACY" = yes ]; then
          jq -c "{seq, epoch, key, id, tag, text}" "$FM_HOME/state/.host-mirror.jsonl" > "$FM_HOME/legacy.jsonl"
          mv "$FM_HOME/legacy.jsonl" "$FM_HOME/state/.host-mirror.jsonl"
        fi
        "$MIRROR" check || exit 1
        "$MIRROR" feed s1 new > "$FM_HOME/feed.first" && "$MIRROR" commit || exit 1
        run B
        "$MIRROR" feed s1 resume > "$FM_HOME/feed.final" && "$MIRROR" commit || exit 1
        # Trailing whitespace is normalized before reply identity is compared.
        jq '\''if .text then .text += " \n\t" else .last_assistant_message += " \n\t" end'\'' \
          "$FM_HOME/B.json" > "$FM_HOME/repeat.json"
        run repeat
        "$MIRROR" check || exit 1
        "$MIRROR" feed s1 resume > "$FM_HOME/feed.repeat"
      ' || fail "$harness writer or feed failed with legacy=$legacy"
      assert_equals "2" "$(jq -s 'length' "$mirror")" \
        "$harness must retain both uncapped replies and suppress an identical final callback with legacy=$legacy"
      jq -se 'all(.tag == "main" and .id == "same-id" and (.text | length) == 4000)
        and (.[0].text == .[1].text)' "$mirror" >/dev/null \
        || fail "$harness replies must have identical capped text with legacy=$legacy"
      [ -s "$home/feed.first" ] || fail "$harness first reply must remain feedable with legacy=$legacy"
      assert_equals "$(cat "$home/feed.first")" "$(cat "$home/feed.final")" \
        "$harness must feed the distinct final event even when its capped text is unchanged with legacy=$legacy"
      assert_contains "$(cat "$home/feed.final")" "[mirror truncated:" "the feed must preserve capping"
      assert_equals "" "$(cat "$home/feed.repeat")" "$harness must not feed the identical final callback twice"
    done
  done
  pass "mirror: Claude and Cursor keep distinct uncapped replies, deduplicate normalized repeats, and conservatively accept legacy records"
}

# A hook id names an entry only within one main session: a later session
# reusing it is new dialog.
test_a_later_session_may_reuse_an_entry_id() {
  local home
  home=$(make_home reused-id)
  as_session "$home" "$SAY"'say captain "the same ask" p1' || fail "the first session failed"
  as_session "$home" "$SAY"'
    say captain "the same ask" p1
    "$MIRROR" feed s1 new > "$FM_HOME/feed.second"
  ' || fail "the second session failed"
  assert_equals "[captain] the same ask" "$(cat "$home/feed.second")" \
    "a later session's entry must be recorded even when an earlier session used its id"
  pass "mirror: an entry id already recorded by an earlier main session does not drop a later session's dialog"
}

# A write that fails partway (here a file-size limit, as a full disk would)
# must leave the mirror as it was, print nothing, and let later dialog land.
test_a_failed_append_leaves_the_mirror_valid() {
  local home
  home=$(make_home failed-append)
  as_session "$home" "$SAY"'
    say captain "asked before the disk filled" p1
    big=$(awk "BEGIN { for (i = 0; i < 3000; i++) printf \"z\" }")
    (ulimit -f 1; trap "" XFSZ; say main "$big" p1) > "$FM_HOME/full.out" 2>&1
    printf "%s\n" "$?" > "$FM_HOME/full.rc"
    say captain "asked once space returned" p2
    "$MIRROR" feed s1 new > "$FM_HOME/feed.after"
  ' || fail "the mirror did not stay valid across a failed append"
  assert_equals "0" "$(cat "$home/full.rc")" "a failed append must still exit 0"
  assert_equals "" "$(cat "$home/full.out")" "a failed append must print nothing"
  assert_equals "[captain] asked before the disk filled
[captain] asked once space returned" "$(cat "$home/feed.after")" \
    "a failed append must record nothing and leave later dialog feedable"
  [ -z "$(find "$home/state" -name '.host-mirror.jsonl.tmp.*')" ] || fail "a failed append left its temporary file"
  pass "mirror: a failed append leaves the mirror valid, prints nothing, and later dialog still lands"
}

test_mirror_is_owner_only_under_an_open_umask() {
  local home mirror
  home=$(make_home private)
  mirror="$home/state/.host-mirror.jsonl"
  (umask 022; as_session "$home" "$SAY"'say captain "keep this between us" p1') || fail "a writer failed"
  [ "$(mode_of "$mirror")" = 600 ] || fail "a new mirror must be owner-only, got $(mode_of "$mirror")"
  chmod 644 "$mirror"
  (umask 022; as_session "$home" "$SAY"'say main "understood" p1') || fail "a writer failed"
  [ "$(mode_of "$mirror")" = 600 ] || fail "an existing readable mirror must be owner-only after an append, got $(mode_of "$mirror")"
  [ "$(entries "$home" | wc -l | tr -d ' ')" -eq 2 ] || fail "both entries must be recorded: $(entries "$home")"
  pass "mirror: the captain's dialog lands only in an owner-only mirror, even when the file already existed readable by others"
}

# A jq on PATH that appends its own argv to $FM_HOME/jq-argv.log, then runs
# the real jq.
JQ_SHIM="$TMP_ROOT/jq-shim"
mkdir -p "$JQ_SHIM"
{
  printf '#!/usr/bin/env bash\nREAL_JQ=%q\n' "$(command -v jq)"
  cat <<'SH'
printf '%s\n' "$@" >> "$FM_HOME/jq-argv.log"
exec "$REAL_JQ" "$@"
SH
} > "$JQ_SHIM/jq"
chmod +x "$JQ_SHIM/jq"

test_dialog_text_never_enters_process_arguments() {
  local home
  home=$(make_home argv)
  agy_step "$home/transcript.jsonl" 0 USER_INPUT "$(agy_request 'agy-captain-secret-41d0')"
  agy_step "$home/transcript.jsonl" 1 PLANNER_RESPONSE 'agy-main-secret-b27e'
  PATH="$JQ_SHIM:$PATH" as_session "$home" "$AGY_STOP"'
    printf "%s" "{\"hook_event_name\":\"UserPromptSubmit\",\"prompt_id\":\"p1\",\"prompt\":\"captain-secret-7f3a\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
    printf "%s" "{\"hook_event_name\":\"Stop\",\"prompt_id\":\"p1\",\"last_assistant_message\":\"main-secret-9c1e\"}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook claude
    agy_stop c "$FM_HOME/transcript.jsonl"
  ' || fail "a writer failed"
  assert_equals "captain|captain-secret-7f3a
main|main-secret-9c1e
captain|agy-captain-secret-41d0
main|agy-main-secret-b27e" "$(entries "$home")" "every entry must be recorded"
  [ -s "$home/jq-argv.log" ] || fail "the writers must have run through the recording jq"
  ! grep -q 'secret' "$home/jq-argv.log" || fail "dialog text must never appear in a jq argument list"
  pass "mirror: captain prompts and main replies reach the mirror without ever entering a process argument list"
}

test_feed_resumes_reanchors_and_is_bounded() {
  local home out
  home=$(make_home feed)
  as_session "$home" "$SAY"'
    say captain "first ask"; say main "first answer"
    "$MIRROR" feed s1 new > "$FM_HOME/feed.1" && "$MIRROR" commit
    say captain "second ask"
    "$MIRROR" feed s1 resume > "$FM_HOME/feed.uncommitted"
    "$MIRROR" feed s1 resume > "$FM_HOME/feed.2" && "$MIRROR" commit
    "$MIRROR" feed s1 resume > "$FM_HOME/feed.3" && "$MIRROR" commit
    "$MIRROR" feed s2 resume > "$FM_HOME/feed.4"
  ' || fail "the first session failed"
  assert_equals "[captain] first ask
[main] first answer" "$(cat "$home/feed.1")" "a new conversation must be fed this session's dialog"
  assert_equals "[captain] second ask" "$(cat "$home/feed.uncommitted")" "a resumed conversation must be fed only what is new"
  assert_equals "[captain] second ask" "$(cat "$home/feed.2")" "a feed never committed to the engine must leave its entries for the next feed"
  assert_equals "" "$(cat "$home/feed.3")" "a resumed conversation with nothing new must be fed nothing"
  assert_equals "[captain] first ask
[main] first answer
[captain] second ask" "$(cat "$home/feed.4")" "a conversation the cursor does not belong to must re-anchor"

  as_session "$home" "$SAY"'
    say captain "a later session"
    "$MIRROR" feed s3 new > "$FM_HOME/feed.5"
    big=$(awk "BEGIN { for (i = 0; i < 3000; i++) printf \"y\" }")
    for n in 1 2 3 4 5 6 7; do say main "$n $big"; done
    "$MIRROR" feed s4 new > "$FM_HOME/feed.6"
  ' || fail "the second session failed"
  assert_equals "[captain] a later session" "$(cat "$home/feed.5")" "a new main session must never be fed an earlier session's dialog"
  out=$(cat "$home/feed.6")
  assert_contains "$(head -n 1 "$home/feed.6")" "earlier mirrored entries are not shown)" "a bounded feed must say what it left out"
  assert_contains "$out" "[main] 7 yyy" "a bounded feed must keep the newest entries"
  assert_not_contains "$out" "[captain] a later session" "a bounded feed must drop the oldest entries"
  [ "$(wc -c < "$home/feed.6")" -le 16000 ] || fail "the feed was not bounded: $(wc -c < "$home/feed.6") characters"
  pass "mirror: the feed resumes from its committed cursor, re-anchors on a new conversation or session, and is bounded"
}

# Newest entries that alone fill the bound leave no room for the note naming
# what was left out: the note counts within the bound, so one more entry goes.
test_feed_bound_includes_its_omitted_note() {
  local home out
  home=$(make_home feed-note)
  as_session "$home" "$SAY"'
    say captain "the oldest ask"
    big=$(awk "BEGIN { for (i = 0; i < 3988; i++) printf \"y\" }")
    for n in 1 2 3 4; do say main "$n $big"; done
    "$MIRROR" feed s1 new > "$FM_HOME/feed"
  ' || fail "the session failed"
  out=$(cat "$home/feed")
  [ "$(wc -c < "$home/feed")" -le 16000 ] || fail "the feed and its note must fit 16000 characters, got $(wc -c < "$home/feed")"
  assert_equals "(2 earlier mirrored entries are not shown)" "$(head -n 1 "$home/feed")" "the note must count every entry it left out"
  assert_contains "$out" "[main] 4 yyy" "a bounded feed must keep the newest entry"
  assert_not_contains "$out" "[main] 1 yyy" "a bounded feed must drop the oldest entries to fit its note"
  pass "mirror: the feed's bound includes the note naming how many earlier entries it left out"
}

test_recycled_lock_pid_is_a_new_main_session() {
  local home
  home=$(make_home recycled)
  as_session "$home" "$SAY"'
    fake_proc() {  # <root> <starttime>: this pid with that process start
      mkdir -p "$1/$$"
      printf "%s (claude) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 %s 0 0\n" "$$" "$2" > "$1/$$/stat"
      printf "claude\0" > "$1/$$/cmdline"
    }
    fake_proc "$FM_HOME/proc.first" 1000
    fake_proc "$FM_HOME/proc.recycled" 2000
    export FM_PROC_ROOT_OVERRIDE="$FM_HOME/proc.first"
    say captain "asked in the first session"
    "$MIRROR" feed s1 new > "$FM_HOME/feed.first" && "$MIRROR" commit
    export FM_PROC_ROOT_OVERRIDE="$FM_HOME/proc.recycled"
    "$MIRROR" feed s2 new > "$FM_HOME/feed.recycled"
    say captain "asked in the recycled session"
    "$MIRROR" feed s3 new > "$FM_HOME/feed.second"
  ' || fail "the session failed"
  assert_equals "[captain] asked in the first session" "$(cat "$home/feed.first")" \
    "one lock holder must keep one key across its writes and feeds"
  assert_equals "" "$(cat "$home/feed.recycled")" \
    "a later lock holder given the same pid must not be fed the earlier holder's dialog"
  assert_equals "[captain] asked in the recycled session" "$(cat "$home/feed.second")" \
    "a later lock holder given the same pid must be fed only its own dialog"
  pass "mirror: a later lock holder with a recycled pid is a new main session"
}

# A mirror whose sequence numbers are not positive integers rising in file
# order, or whose final record is unterminated, cannot vouch for the dialog it
# carries: the feed refuses it and stages nothing.
test_feed_refuses_unfeedable_sequences_and_unterminated_records() {
  local home bad good
  home=$(make_home unfeedable)
  as_session "$home" "$SAY"'say captain "a sound ask"; "$MIRROR" feed s1 new >/dev/null' || fail "the feed refused a sound mirror"
  good=$(cat "$home/state/.host-mirror.jsonl")
  for bad in "$(printf '%s' "$good" | jq -c '.seq = 0')"$'\n' \
    "$(printf '%s' "$good" | jq -c '.seq = 1.5')"$'\n' \
    "$good"$'\n'"$good"$'\n' \
    "$good"; do
    printf '%s' "$bad" > "$home/state/.host-mirror.jsonl"
    as_session "$home" '"$MIRROR" feed s1 new' >/dev/null && fail "the feed accepted an unfeedable mirror:"$'\n'"$bad"
    [ ! -e "$home/state/.host-mirror-cursor.next" ] || fail "the feed staged a cursor for an unfeedable mirror"
  done
  pass "mirror: the feed refuses a mirror with a zero, fractional, or non-rising sequence, or an unterminated final record"
}

test_recreated_mirror_continues_past_both_cursors() {
  local home
  home=$(make_home recreate)
  as_session "$home" "$SAY"'
    for n in 1 2 3 4 5; do say captain "earlier ask $n"; done
    "$MIRROR" feed s1 new > /dev/null && "$MIRROR" commit
    rm "$FM_HOME/state/.host-mirror.jsonl"
    say captain "asked after the mirror was lost"
    "$MIRROR" feed s1 resume > "$FM_HOME/feed.recreated"
    rm "$FM_HOME/state/.host-mirror.jsonl"
    say captain "asked while that turn ran"
    "$MIRROR" commit
    "$MIRROR" feed s1 resume > "$FM_HOME/feed.after-commit"
  ' || fail "the session failed"
  assert_equals "[captain] asked after the mirror was lost" "$(cat "$home/feed.recreated")" \
    "a recreated mirror must not number new dialog at or below the committed cursor"
  assert_equals "[captain] asked while that turn ran" "$(cat "$home/feed.after-commit")" \
    "a mirror recreated during a turn must not let that turn's commit skip new dialog"
  pass "mirror: a recreated mirror continues past the committed and staged cursors, so a resumed conversation still gets new dialog"
}

# `previous` names the main session before this one by the key its entries
# were recorded under, and only until this session has dialog of its own.
test_previous_names_the_session_before_this_one() {
  local home prev
  home=$(make_home previous)
  as_session "$home" "$SAY"'"$MIRROR" previous > "$FM_HOME/previous.first"; say captain "an ask from long ago"' \
    || fail "the first session failed"
  as_session "$home" "$SAY"'
    say captain "shall I merge the fix?" p1
    say main "Captain, the fix is ready. Merge it?" p1
  ' || fail "the second session failed"
  as_session "$home" "$SAY"'
    "$MIRROR" previous > "$FM_HOME/previous.fresh"; printf "%s\n" "$?" > "$FM_HOME/previous.rc"
    say captain "yes" p2
    "$MIRROR" previous > "$FM_HOME/previous.after"
  ' || fail "the third session failed"
  prev=$(jq -r 'select(.text == "shall I merge the fix?") | .key' "$home/state/.host-mirror.jsonl")
  [ -n "$prev" ] || fail "the second session's dialog was not recorded"
  assert_equals "" "$(cat "$home/previous.first")" "a session with no earlier session must name none"
  assert_equals "0" "$(cat "$home/previous.rc")" "previous must exit 0"
  assert_equals "$prev" "$(cat "$home/previous.fresh")" "a fresh session must name the session just before it"
  assert_equals "" "$(cat "$home/previous.after")" "a session with dialog of its own must name none"
  pass "mirror: previous names the session before a fresh one, and none once it has its own dialog"
}

# A session that recorded nothing but no-op replies has no dialog to point at.
test_previous_skips_a_session_of_no_op_replies() {
  local home
  home=$(make_home previous-noop)
  as_session "$home" "$SAY"'say main "Captain, shipshape."; say main "Captain, shipshape."' || fail "the quiet session failed"
  as_session "$home" '"$MIRROR" previous > "$FM_HOME/previous.quiet"' || fail "the fresh session failed"
  assert_equals "" "$(cat "$home/previous.quiet")" "a session with only no-op replies must be named by none"
  as_session "$home" "$SAY"'say main "Captain, shipshape."; say captain "ping"' || fail "the asked session failed"
  as_session "$home" '"$MIRROR" previous > "$FM_HOME/previous.asked"' || fail "the second fresh session failed"
  [ -n "$(cat "$home/previous.asked")" ] || fail "a session with a captain entry must be named"
  pass "mirror: previous names no session that recorded only no-op replies"
}

test_previous_names_nothing_without_sound_records() {
  local home
  home=$(make_home previous-nothing)
  as_session "$home" '"$MIRROR" previous > "$FM_HOME/previous.missing"' || fail "previous failed without a mirror"
  assert_equals "" "$(cat "$home/previous.missing")" "a missing mirror must name nothing"
  as_session "$home" "$SAY"'say captain "an earlier ask"' || fail "the earlier session failed"
  printf '%s\n' "$(cat "$home/state/.host-mirror.jsonl")" '{"seq":0}' > "$home/state/.host-mirror.jsonl"
  as_session "$home" '"$MIRROR" previous > "$FM_HOME/previous.invalid"' || fail "previous failed on an invalid mirror"
  assert_equals "" "$(cat "$home/previous.invalid")" "an invalid mirror must name nothing"
  sed -i.bak '$d' "$home/state/.host-mirror.jsonl"
  printf '%s\n' "$$" > "$home/state/.lock"
  expect_code 0 "$(FM_HOME="$home" "$MIRROR" previous > "$home/previous.unowned"; echo $?)" "previous must exit 0 without the lock"
  assert_equals "" "$(cat "$home/previous.unowned")" "a session that does not hold the fleet lock must name nothing"
  as_session "$home" '"$MIRROR" previous > "$FM_HOME/previous.sound"' || fail "previous failed on a sound mirror"
  assert_equals "$(jq -r .key "$home/state/.host-mirror.jsonl")" "$(cat "$home/previous.sound")" \
    "the repaired mirror must name the earlier session"
  pass "mirror: previous names nothing from a missing or invalid mirror, or into a session without the fleet lock"
}

# `dialog` prints a session's newest entries, oldest first, without MAIN's
# no-op replies (AGENTS.md section 9's "Captain, shipshape.") and without
# other sessions' entries.
test_dialog_prints_a_sessions_newest_entries() {
  local home n
  home=$(make_home dialog)
  {
    jq -cn '{seq: 1, epoch: 1, key: "other", id: "", tag: "captain", text: "another session"}'
    for n in 1 2 3 4 5 6 7; do
      jq -cn --argjson n "$n" '{seq: (1 + $n), epoch: 1, key: "s", id: "", tag: "main", text: "note \($n)"}'
    done
    jq -cn '{seq: 9, epoch: 1, key: "s", id: "", tag: "captain", text: "Captain, shipshape."}'
    jq -cn '{seq: 10, epoch: 1, key: "s", id: "", tag: "main", text: "Captain, shipshape."}'
    jq -cn '{seq: 11, epoch: 1, key: "other", id: "", tag: "main", text: "another reply"}'
  } > "$home/state/.host-mirror.jsonl"
  assert_equals "[main] note 3
[main] note 4
[main] note 5
[main] note 6
[main] note 7
[captain] Captain, shipshape." "$(FM_HOME="$home" "$MIRROR" dialog s)" \
    "dialog must print the session's newest six entries, keeping a captain entry and skipping a no-op reply"
  assert_equals "[main] note 7
[captain] Captain, shipshape." "$(FM_HOME="$home" "$MIRROR" dialog s 2)" "a count must bound what dialog prints"
  assert_equals "8" "$(FM_HOME="$home" "$MIRROR" dialog s 50 | wc -l | tr -d ' ')" \
    "a larger count must read further back, to the session's first entry"
  assert_equals "" "$(FM_HOME="$home" "$MIRROR" dialog unknown)" "a session with no entries must print nothing"
  expect_code 2 "$(FM_HOME="$home" "$MIRROR" dialog s 0 2>/dev/null; echo $?)" "a zero count must be a usage error"
  expect_code 2 "$(FM_HOME="$home" "$MIRROR" dialog 2>/dev/null; echo $?)" "dialog without a key must be a usage error"
  printf '%s\n' '{"seq":0}' >> "$home/state/.host-mirror.jsonl"
  expect_code 1 "$(FM_HOME="$home" "$MIRROR" dialog s >/dev/null; echo $?)" "an invalid mirror must fail"
  rm -f "$home/state/.host-mirror.jsonl"
  expect_code 1 "$(FM_HOME="$home" "$MIRROR" dialog s >/dev/null; echo $?)" "a missing mirror must fail"
  pass "mirror: dialog prints a session's newest entries without no-op replies, and fails on an unreadable mirror"
}

# `told` prints MAIN's replies since the captain's last message at or before an
# epoch, from every main session, oldest first and stamped, without no-op
# replies, bounded as the feed is.
test_told_prints_mains_replies_since_the_captains_last_message() {
  local home big
  home=$(make_home told)
  {
    jq -cn '{seq: 1, epoch: 100, key: "a", id: "", tag: "main", text: "read before"}'
    jq -cn '{seq: 2, epoch: 200, key: "a", id: "", tag: "captain", text: "good night"}'
    jq -cn '{seq: 3, epoch: 300, key: "a", id: "", tag: "main", text: "night"}'
    jq -cn '{seq: 4, epoch: 1000, key: "a", id: "", tag: "captain", text: "a tool note"}'
    jq -cn '{seq: 5, epoch: 1100, key: "b", id: "", tag: "main", text: "Captain, shipshape."}'
    jq -cn '{seq: 6, epoch: 1200, key: "b", id: "", tag: "main", text: "landed"}'
  } > "$home/state/.host-mirror.jsonl"
  assert_equals "[main 1970-01-01T00:05:00Z] night
[main 1970-01-01T00:20:00Z] landed" "$(FM_HOME="$home" "$MIRROR" told 500)" \
    "told must start after the captain's last message at or before the epoch, across sessions, skipping no-op replies"
  assert_equals "[main 1970-01-01T00:20:00Z] landed" "$(FM_HOME="$home" "$MIRROR" told 1000)" \
    "a captain entry at the epoch must be the boundary"
  assert_equals "[main 1970-01-01T00:05:00Z] night
[main 1970-01-01T00:20:00Z] landed" "$(FM_HOME="$home" "$MIRROR" told 150)" \
    "with no captain entry at or before the epoch, told must print MAIN's entries from the epoch on"
  big=$(printf 'x%.0s' $(seq 1 9000))
  jq -cn --arg t "$big" '{seq: 7, epoch: 1300, key: "b", id: "", tag: "main", text: $t}' >> "$home/state/.host-mirror.jsonl"
  jq -cn --arg t "$big" '{seq: 8, epoch: 1400, key: "b", id: "", tag: "main", text: $t}' >> "$home/state/.host-mirror.jsonl"
  assert_contains "$(FM_HOME="$home" "$MIRROR" told 500 | head -1)" "earlier mirrored entries are not shown" \
    "told must be bounded, naming what it left out"
  expect_code 2 "$(FM_HOME="$home" "$MIRROR" told 2>/dev/null; echo $?)" "told without an epoch must be a usage error"
  expect_code 2 "$(FM_HOME="$home" "$MIRROR" told soon 2>/dev/null; echo $?)" "told with a non-numeric epoch must be a usage error"
  rm -f "$home/state/.host-mirror.jsonl"
  expect_code 1 "$(FM_HOME="$home" "$MIRROR" told 500 >/dev/null; echo $?)" "a missing mirror must fail"
  pass "mirror: told prints MAIN's replies since the captain's last message, bounded, and fails on a missing mirror"
}

# The host runs the attended posture only beside a primary whose writers were
# proven to record the session's dialog from its first captain prompt.
test_only_proven_writers_are_verified() {
  local harness
  for harness in claude cursor; do
    "$MIRROR" verified "$harness" || fail "$harness has proven writers but is not verified"
  done
  for harness in codex grok opencode omp pi kimi agy unknown; do
    if "$MIRROR" verified "$harness"; then
      fail "$harness has no proven writer but is verified"
    fi
  done
  expect_code 2 "$("$MIRROR" verified >/dev/null 2>&1; echo $?)" "verified without a harness must be a usage error"
  pass "only Claude and Cursor, the primaries with proven writers, have a verified dialog mirror"
}

# --- Antigravity (fork): the Stop payload names the conversation's transcript --

# Inside an as_session script: one Antigravity Stop payload for <conversation>
# naming <transcript>, through the mirror's hook writer.
AGY_STOP='agy_stop() {  # <conversation> <transcript>
  jq -cn --arg c "$1" --arg t "$2" "{hookEventName: \"Stop\", conversationId: \$c, transcriptPath: \$t, executionNum: 0, terminationReason: \"NO_TOOL_CALL\"}" \
    | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook agy
}
'

# agy_step <file> <index> <type> <content> [<tool-calls-json>]: one made-up step
# in Antigravity's transcript format (docs/verification/agy.md).
agy_step() {
  jq -cn --argjson i "$2" --arg type "$3" --arg c "$4" --argjson tools "${5:-null}" '
    {step_index: $i, source: (if $type == "USER_INPUT" then "USER_EXPLICIT" else "MODEL" end),
     type: $type, status: "DONE", created_at: "2026-11-20T00:00:00Z", content: $c}
    + (if $tools == null then {} else {tool_calls: $tools} end)' >> "$1"
}

# agy_request <text> [<t3-wrapped>]: a USER_INPUT step's content as Antigravity
# records it, optionally with the instructions T3 Code puts around a first prompt.
agy_request() {
  if [ -n "${2:-}" ]; then
    printf '<USER_REQUEST>\n<t3_code_instructions>\nRules — keep “quotes” and é intact\n</t3_code_instructions>\n<user_request>\n%s\n</user_request>\n<runtime_info>\nmade up\n</runtime_info>\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nnow\n</ADDITIONAL_METADATA>' "$1"
  else
    printf '<USER_REQUEST>\n%s\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nnow\n</ADDITIONAL_METADATA>' "$1"
  fi
}

test_antigravity_stop_mirrors_each_turn_from_its_transcript() {
  local home logs full compact doorbell ids
  home=$(make_home antigravity)
  logs="$home/brain/conv-1/.system_generated/logs"
  mkdir -p "$logs"
  full="$logs/transcript_full.jsonl"
  compact="$logs/transcript.jsonl"
  agy_step "$full" 0 USER_INPUT "$(agy_request 'hi there' t3)"
  agy_step "$full" 1 PLANNER_RESPONSE 'Let me look first.' '[{"name":"run_command","args":{}}]'
  agy_step "$full" 2 GENERIC 'tool output'
  agy_step "$full" 3 PLANNER_RESPONSE $'Ready, captain.\n\n'
  # The compact copy truncates long fields; the writer reads the full one.
  jq -c 'if .step_index == 0 then .content = "<USER_REQUEST>\n<t3_code" | .truncated_fields = ["content"] else . end' \
    "$full" > "$compact"
  LOGS=$logs as_session "$home" "$AGY_STOP"'agy_stop conv-1 "$LOGS/transcript.jsonl"' || fail "the Antigravity writer failed"
  assert_equals "captain|hi there
main|Ready, captain." "$(entries "$home")" \
    "the first turn must mirror the captain's own words from inside T3's wrapper, and the turn's final reply"

  agy_step "$full" 4 USER_INPUT "$(agy_request 'ship it — now')"
  agy_step "$full" 5 PLANNER_RESPONSE 'On it.'
  doorbell=$(printf 'A supervision wake is waiting.' | FM_HOME="$home" "$ROOT/bin/fm-operational-input.sh" record watcher) \
    || fail "fixture: this home's doorbell could not be written"
  LOGS=$logs as_session "$home" "$AGY_STOP"'agy_stop conv-1 "$LOGS/transcript.jsonl"; agy_stop conv-1 "$LOGS/transcript.jsonl"' \
    || fail "the Antigravity writer failed"
  agy_step "$full" 6 USER_INPUT "$(agy_request "$doorbell")"
  agy_step "$full" 7 PLANNER_RESPONSE 'Handled the wake.'
  LOGS=$logs as_session "$home" "$AGY_STOP"'agy_stop conv-1 "$LOGS/transcript.jsonl"' || fail "the Antigravity writer failed"
  assert_equals "captain|hi there
main|Ready, captain.
captain|ship it — now
main|On it.
main|Handled the wake." "$(entries "$home")" \
    "each turn must be mirrored once, and a rung doorbell is machinery while its reply is MAIN's"
  ids=$(jq -r .id "$home/state/.host-mirror.jsonl" | tr '\n' ' ')
  assert_equals "conv-1:0 conv-1:3 conv-1:4 conv-1:5 conv-1:7 " "$ids" "each entry must carry its conversation and step"
  pass "mirror: an Antigravity Stop mirrors each turn's captain prompt and final reply from the transcript once"
}

test_antigravity_writer_is_inert_without_its_conditions() {
  local home logs other
  home=$(make_home antigravity-no-host 0)
  logs="$home/logs"
  mkdir -p "$logs"
  agy_step "$logs/transcript.jsonl" 0 USER_INPUT "$(agy_request 'not mirrored')"
  agy_step "$logs/transcript.jsonl" 1 PLANNER_RESPONSE 'nor this'
  LOGS=$logs as_session "$home" "$AGY_STOP"'agy_stop c "$LOGS/transcript.jsonl"' || fail "the Antigravity writer failed"
  assert_absent "$home/state/.host-mirror.jsonl" "a home that does not run the host for agy must mirror nothing"

  other=$(make_home antigravity-bad-payloads)
  cp "$logs/transcript.jsonl" "$other/transcript.jsonl"
  OTHER=$other as_session "$other" '
    for payload in "{\"hookEventName\":\"Stop\"}" "{\"hookEventName\":\"Stop\",\"transcriptPath\":\"transcript.jsonl\"}" \
      "{\"hookEventName\":\"Stop\",\"transcriptPath\":\"$OTHER/missing.jsonl\"}" "not json"; do
      printf "%s" "$payload" | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook agy || exit 1
    done
  ' || fail "an Antigravity payload without a usable transcript must still exit 0"
  assert_absent "$other/state/.host-mirror.jsonl" "a payload without an absolute, readable transcript must mirror nothing"

  printf '%s' "{\"hookEventName\":\"Stop\",\"transcriptPath\":\"$logs/transcript.jsonl\"}" \
    | FM_HOME="$other" FM_ROOT_OVERRIDE="$PRIMARY_ROOT" "$MIRROR" hook agy
  assert_absent "$other/state/.host-mirror.jsonl" "a session that does not hold the fleet lock must mirror nothing"
  pass "mirror: the Antigravity writer needs the host, an absolute readable transcript, and the fleet lock"
}

# The tracked Antigravity Stop registration (.agents/hooks.json, run from
# .agents/ as agy runs it) feeds the writer before anything else it decides.
test_antigravity_stop_registration_writes_the_mirror() {
  local home logs cmd out
  home=$(make_home antigravity-registration)
  logs="$home/logs"
  mkdir -p "$logs" "$PRIMARY_ROOT/.agents"
  agy_step "$logs/transcript.jsonl" 0 USER_INPUT "$(agy_request 'registered captain')"
  agy_step "$logs/transcript.jsonl" 1 PLANNER_RESPONSE 'registered main'
  cmd=$(jq -r '[.[] | .Stop // empty | .[].command | select(contains("fm-turnend-guard-agy.sh"))][0] // empty' "$ROOT/.agents/hooks.json")
  [ -n "$cmd" ] || fail "the Antigravity Stop registration is missing from .agents/hooks.json"
  out=$(LOGS=$logs CMD=$cmd as_session "$home" '
    jq -cn --arg t "$LOGS/transcript.jsonl" "{hookEventName: \"Stop\", conversationId: \"c\", transcriptPath: \$t, terminationReason: \"NO_TOOL_CALL\", executionNum: 0}" \
      | FM_ROOT_OVERRIDE="$PRIMARY_ROOT" bash -c "cd \"$PRIMARY_ROOT/.agents\" && $CMD"
  ') || fail "the Antigravity Stop registration failed"
  assert_equals "{}" "$out" "with nothing to supervise the Stop hook must end the turn"
  assert_equals "captain|registered captain
main|registered main" "$(entries "$home")" "the tracked Stop registration must write the turn to the mirror"
  pass "mirror: the tracked Antigravity Stop registration writes the turn's dialog"
}

test_every_harness_registration_writes_the_mirror
test_antigravity_stop_mirrors_each_turn_from_its_transcript
test_antigravity_writer_is_inert_without_its_conditions
test_antigravity_stop_registration_writes_the_mirror
test_writers_are_inert_on_a_home_that_opted_out
test_only_proven_writers_are_verified
test_home_that_opted_out_is_untouched
test_home_without_the_file_mirrors_only_claude
test_operational_foreign_and_unowned_input_is_dropped
test_this_homes_operational_doorbell_is_dropped
test_internal_whitespace_is_recorded_verbatim
test_entries_are_deduplicated_and_capped
test_a_different_reply_under_the_same_id_is_recorded
test_equal_capped_replies_keep_their_uncapped_identity
test_a_later_session_may_reuse_an_entry_id
test_a_failed_append_leaves_the_mirror_valid
test_mirror_is_owner_only_under_an_open_umask
test_dialog_text_never_enters_process_arguments
test_feed_resumes_reanchors_and_is_bounded
test_feed_bound_includes_its_omitted_note
test_recycled_lock_pid_is_a_new_main_session
test_feed_refuses_unfeedable_sequences_and_unterminated_records
test_recreated_mirror_continues_past_both_cursors
test_previous_names_the_session_before_this_one
test_previous_skips_a_session_of_no_op_replies
test_previous_names_nothing_without_sound_records
test_dialog_prints_a_sessions_newest_entries
test_told_prints_mains_replies_since_the_captains_last_message
