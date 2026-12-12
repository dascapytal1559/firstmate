#!/usr/bin/env bash
# shellcheck disable=SC2016
# Behavior tests for the worker kill guard (docs/kill-guard.md).
#
# bin/fm-kill-command-policy.mjs owns the refuse/allow decision,
# bin/fm-kill-pretool-check.sh carries a payload or one command to it and owns
# the refusal, bin/fm-kill-guard/ holds the pkill and killall stand-ins, and
# bin/fm-kill-guard-lib.sh writes the PATH value and zsh startup folder a
# launch carries. Every dangerous shape is checked through the check's own
# command-input mode and never run; the stand-ins are run directly, because
# they never start the real program. The launch wiring itself is covered in
# tests/fm-backend-t3code.test.sh and tests/fm-busy-adapter-wiring.test.sh.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-kill-pretool-check)
CHECK="$ROOT/bin/fm-kill-pretool-check.sh"
POLICY="$ROOT/bin/fm-kill-command-policy.mjs"

# Each line: <expected code><TAB><command>. The code is the policy's refusal
# code, or `allow`.
DECISIONS=$(cat <<'EOF'
by-name	pkill -f "guide-world-chrome-" -P 1
by-name	/usr/bin/pkill -f fm-kill-guard-probe
by-name	killall Chrome
by-name	sudo killall -9 node
by-name	env FOO=1 pkill x
by-name	env -v pkill x
by-name	command pkill x
by-name	timeout 5 pkill x
by-name	time nice -n 5 killall x
by-name	bash -c 'pkill x'
by-name	sh -c "killall x"
by-name	(pkill x)
by-name	{ pkill x; }
by-name	echo $(pkill x)
by-name	eval 'pkill x'
by-name	f() { pkill x; }
by-name	xargs -n1 pkill
by-name	ssh -p 22 nas 'pkill -f x'
by-name	bash -o pipefail -c 'pkill x'
by-name	bash -c -- 'pkill x'
by-name	zsh +o nomatch -c 'pkill x'
by-name	flock -w 5 /tmp/l -c 'pkill x'
by-name	flock /tmp/l killall -c Chrome
by-name	script -q /dev/null pkill x
by-name	script -qc 'pkill x' /dev/null
by-name	arch -arm64 pkill x
by-name	arch -arch x86_64 pkill x
by-name	taskpolicy -b pkill x
by-name	ssh nas -t 'pkill -f x'
by-name	watch --interval 1 pkill x
by-name	nice --adjustment 5 pkill x
by-name	stdbuf --output L pkill x
substitution	kill $(pgrep -f foo)
substitution	kill `pgrep foo`
substitution	kill -9 $(lsof -ti :3000)
substitution	kill $((pid + 1))
substitution	kill $(cat $D/server.pid | tr -cd 0-9)
substitution	kill $(cat /tmp/*.pid)
substitution	kill $(cat "$D"/*.pid)
substitution	kill $(cat ${D:-/tmp}/x.pid)
substitution	kill $(cat $(ls -t *.pid | head -1))
substitution	kill -9 $(cat -- $D/x.pid)
piped	pgrep -f foo | xargs kill
piped	lsof -t -i:3000 | xargs kill -9
piped	pgrep foo | xargs -I {} kill {}
piped	xargs -I{} sh -c "kill {}"
piped	xargs sudo kill
piped	find . -name x -exec kill {} \;
piped	parallel kill ::: 1 2
piped	xargs --max-args 1 kill
piped	parallel --jobs 4 kill ::: 1 2
broadcast	kill -1
broadcast	kill 0
broadcast	kill -- -1
broadcast	kill -9 -1
broadcast	kill -s 9 0
broadcast	kill -TERM -1234
broadcast	kill -- -$pgid
broadcast	kill 1
broadcast	builtin kill 0
broadcast	command kill -9 0
broadcast	nohup kill 0
broadcast	trap 'kill 0' EXIT
broadcast	bash -euo pipefail -c "kill -1"
broadcast	bash --rcfile x -c 'kill 0'
broadcast	flock /tmp/l kill -1
broadcast	watch -n 1 'kill 0'
broadcast	coproc kill 0
broadcast	ionice -c3 kill 0
broadcast	bash <<< 'kill 0'
broadcast	ssh nas -- kill -1
broadcast	ssh -t nas -- 'kill -1'
broadcast	ssh -l me nas -o BatchMode=yes kill 0
broadcast	flock --timeout 5 /tmp/l kill -1
broadcast	flock --timeout=5 /tmp/l kill -1
broadcast	nice --adjustment 5 kill -1
broadcast	stdbuf --output=L kill 0
broadcast	watch --interval=1 kill 0
broadcast	ionice --class 3 kill 0
broadcast	kill -0
broadcast	kill -9 -- -1 2>/dev/null; kill -0 1234
unreadable	kill -0 -s 9 -1
unreadable	kill -n 0 -s KILL -1
unreadable	kill -s 0 -s 9 0
unreadable	kill -0 -sKILL -1
unreadable	kill -0 -n9 -1
broadcast	kill -0 -$X 9 -1
unreadable	kill -TERM -s 0 -1
unreadable	kill -TERM -l -1
unreadable	kill -9 -n 0 -1
unreadable	kill -0 1234 -l
broadcast	kill -l -1
broadcast	kill -l 9 -1
broadcast	kill -0 -- -1
broadcast	kill -s0 -1
substitution	kill -s 0 $(pgrep -f vite)
substitution	kill -0 $(echo -s 9 -1)
found	pid=$(pgrep x); kill "$pid"
found	for p in $(pgrep x); do kill $p; done
found	pgrep x | while read p; do kill "$p"; done
found	ps aux | grep server; kill "$pid"
found	pgrep -f vite > /tmp/v.pid; kill $(cat /tmp/v.pid)
found	lsof -ti:3000 > p; kill $(cat p)
found	pgrep -f vite > "$f"; kill "$(cat "$f")"
found	pid=$(ps -eopid,comm | grep node | awk '{print $1}'); kill "$pid"
found	ps -eopid,comm | grep node | awk '{print $1}' > p; kill $(cat p)
found	ps -o pid= -U me; kill "$pid"
found	pgrep -f vite > $D/v.pid; kill $(cat $D/v.pid)
unreadable	kill ${pid:-0}
unreadable	kill node
unreadable	bash -c 'kill "$1"' _ 1234
stdin	echo 'kill -1' | sh
stdin	bash < kill-servers.sh
stdin	bash -s < kill-servers.sh
allow	kill 1234
allow	kill -9 1234 5678
allow	kill -s TERM 1234
allow	kill -n 9 1234
allow	kill -- 1234
allow	kill "$pid"
allow	kill $pid
allow	kill -9 "${pids[@]}"
allow	kill $!
allow	sleep 30 & pid=$!; kill "$pid"
allow	kill %1
allow	kill -l
allow	kill -l 9
allow	kill -l TERM
allow	kill $(jobs -p)
allow	kill "$(cat /tmp/server.pid)"
allow	kill "$(cat "$PIDFILE")"
allow	bash -euo pipefail -c 'kill "$pid"'
allow	flock /tmp/l kill 1234
allow	flock --timeout 5 /tmp/l kill 1234
allow	nice --adjustment 5 kill 1234
allow	bash <<< 'kill 1234'
allow	ps -p "$pid" -o command= && kill "$pid"
allow	ps -o pid=,comm= -p "$pid" && kill "$pid"
allow	ps -fp "$pid" && kill "$pid"
allow	lsof -p "$pid"; kill "$(cat /tmp/server.pid)"
allow	lsof -tp 1234 && kill $(jobs -p)
allow	kill -0 "$pid"
allow	kill $(cat $DIR/name.pid)
allow	kill "$(cat "$DIR/name.pid")"
allow	kill -INT $(cat ${W}/run.pid) $(cat $W/b.$$.pid)
allow	until ! kill -0 $(cat $E/a.pid) 2>/dev/null; do sleep 2; done
allow	kill -0 -1
allow	kill -s 0 -1 %1
allow	kill -n 0 0
allow	pid=$(pgrep -f vite); kill -0 "$pid"
allow	pgrep x; kill -0 1234 $p
unreadable	kill -9 -s 0 -1
unreadable	kill -s 0 -x 1234
broadcast	kill -0 $A 9 -1
unreadable	K=kill; $K -1
unreadable	$(which kill) -1
unreadable	K=kill; sudo "$K" -9 -1
allow	"$ROOT/bin/fm-kill-pretool-check.sh" --command x
substitution	kill -0 $(pkill x)
allow	pgrep -fl chrome
allow	pgrep -f x; kill 4567
allow	echo pkill is refused
allow	grep -n pkill notes.txt
allow	man pkill
allow	xargs grep -l kill
allow	git commit -m "kill pkill"
allow	ssh nas uptime
allow	ssh nas -t uptime
allow	command -v pkill killall
allow	zsh -lc 'command -v pkill'
allow	type pkill; which killall
EOF
)

test_decision_matrix() {
  local expected command verdict code rc out
  while IFS=$'\t' read -r expected command; do
    verdict=$(node "$POLICY" --command "$command") || fail "the policy failed on: $command"
    code=allow
    case "$verdict" in deny$'\t'*) code=${verdict#deny$'\t'}; code=${code%%$'\t'*} ;; esac
    [ "$code" = "$expected" ] || fail "policy: expected $expected, got '$verdict' for: $command"
    out=$("$CHECK" --command "$command" 2>&1); rc=$?
    if [ "$expected" = allow ]; then
      expect_code 0 "$rc" "the check must allow: $command"$'\n'"$out"
      [ -z "$out" ] || fail "an allowed command must print nothing: $command"$'\n'"$out"
    else
      expect_code 2 "$rc" "the check must refuse: $command"
      assert_contains "$out" "Refused before it ran:" "the refusal must say the command did not run: $command"
      assert_contains "$out" 'by the exact pid you recorded' "the refusal must say what to do instead: $command"
      assert_contains "$out" 'kill "$(cat "$DIR/name.pid")"' "the refusal must name the pid-file form it allows: $command"
    fi
  done <<<"$DECISIONS"
  pass "kill guard: every refused shape is refused with its reason and every exact-pid form is allowed"
}

test_payload_transport() {
  local out rc
  out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"pkill -f \"x\" -P 1"}}' | "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "a Claude-shaped payload running pkill must be refused"
  assert_contains "$out" "pkill picks processes by name or pattern" "the refusal must name pkill"
  out=$(printf '%s' '{"tool_name":"Monitor","tool_input":{"command":"tail -f log | xargs kill"}}' | "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "a Monitor payload is checked the same way"
  out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"kill 1234"}}' | "$CHECK" 2>&1); rc=$?
  expect_code 0 "$rc" "an exact pid must be allowed"
  [ -z "$out" ] || fail "an allowed payload must print nothing: $out"
  out=$(printf '' | "$CHECK" 2>&1); rc=$?
  expect_code 0 "$rc" "an empty payload has nothing to check"
  out=$(jq -cn --arg c $'ki\\\nll -9 -1' '{tool_name:"Bash",tool_input:{command:$c}}' | "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "a line continuation inside kill, escaped in the JSON, must not hide it"
  out=$(jq -cn --arg c $'bash <<\'EOF\'\nkill -1\nEOF' '{tool_input:{command:$c}}' | "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "a here-document a shell runs must be read"
  assert_contains "$out" "kill -1 signals a whole process group" "the refusal must name the broadcast in the here-document"
  out=$(jq -cn --arg c $'bash <<\'EOF\'\nkill 1234\nEOF' '{tool_input:{command:$c}}' | "$CHECK" 2>&1); rc=$?
  expect_code 0 "$rc" "an exact pid in a here-document must be allowed: $out"
  pass "kill guard: reads the Claude and Codex PreToolUse payload"
}

test_unquoted_heredoc_substitutions_are_read() {
  local out rc
  out=$("$CHECK" --command $'cat <<EOF\n$(kill -1)\nEOF' 2>&1); rc=$?
  expect_code 2 "$rc" "a substitution in an unquoted here-document runs before cat and must be read"
  assert_contains "$out" "kill -1 signals a whole process group" "the refusal must name the broadcast in the here-document body"
  out=$("$CHECK" --command $'cat <<EOF > f\n$(pkill node)\nEOF' 2>&1); rc=$?
  expect_code 2 "$rc" "a pkill in an unquoted here-document substitution must be refused"
  assert_contains "$out" "pkill picks processes by name or pattern" "the refusal must name pkill"
  out=$("$CHECK" --command $'cat <<EOF\n`kill -1`\nEOF' 2>&1); rc=$?
  expect_code 2 "$rc" "a backtick substitution in an unquoted here-document must be read"
  out=$("$CHECK" --command $'cat <<-EOF\n\tx ${a:-$(kill 0)}\n\tEOF' 2>&1); rc=$?
  expect_code 2 "$rc" "a substitution inside a parameter default in a <<- body must be read"
  out=$("$CHECK" --command $'cat <<EOF\n\\\\$(kill -1)\nEOF' 2>&1); rc=$?
  expect_code 2 "$rc" "an escaped backslash leaves the substitution after it live"
  local delimiter
  for delimiter in "'EOF'" '"EOF"' '\EOF' "E'O'F"; do
    out=$("$CHECK" --command "cat <<$delimiter"$'\n$(kill -1)\nEOF' 2>&1); rc=$?
    expect_code 0 "$rc" "a quoted delimiter ($delimiter) leaves the body as text, so nothing in it runs: $out"
  done
  out=$("$CHECK" --command $'cat <<EOF\n\\$(kill -1)\nEOF' 2>&1); rc=$?
  expect_code 0 "$rc" "an escaped substitution in an unquoted body is text: $out"
  out=$("$CHECK" --command $'cat <<EOF\nkill -1 $(date)\nEOF' 2>&1); rc=$?
  expect_code 0 "$rc" "words of an unquoted body outside its substitutions are text: $out"
  pass "kill guard: reads the substitutions an unquoted here-document runs, and only those"
}

# path_without <tool>...: a PATH holding this host's tools except those named.
path_without() {
  fm_test_base_path_sans "$PATH" "$@"
}

test_unreadable_command_mentioning_kill_is_refused() {
  local out rc
  out=$("$CHECK" --command "kill 'unterminated" 2>&1); rc=$?
  expect_code 2 "$rc" "a kill command the tokenizer cannot read must be refused"
  assert_contains "$out" "could not read the command" "the refusal must say the check could not read it"
  out=$("$CHECK" --command "echo 'unterminated" 2>&1); rc=$?
  expect_code 0 "$rc" "an unreadable command that never mentions kill is allowed"
  pass "kill guard: refuses a kill it cannot read"
}

# The shell tokenizer cannot read a case statement or a here-document inside a
# parenthesized group; such a command is still allowed when kill appears in it
# only as data, and refused when it may still run kill, pkill or killall.
test_unreadable_command_with_kill_only_as_data() {
  local command out rc
  for command in \
    'for f in a bin/fm-kill-pretool-check.sh; do case $f in /*) p=$f;; *) p=x/$f;; esac; done' \
    $'( cd /x && python3 - <<\'EOF\'\nprint("before launchd would kill the launcher (")\nchild.kill("SIGTERM")\nEOF\ngrep -n a b )' \
    $'while IFS=$\'\\t\' read -r a b; do case "$a" in x) : ;; esac; done < kills.tsv' \
    $'case 1 in 1) :;; esac; cat <<\'EOF\' # it\'s data\nkill -1\nEOF' \
    $'case 1 in 1) :;; esac; cat <<\'A\' <<\'B\'\nx\nA\nkill -1 (\nB'; do
    out=$("$CHECK" --command "$command" 2>&1); rc=$?
    expect_code 0 "$rc" "kill only as data in an unreadable command must be allowed: $command"$'\n'"$out"
  done
  for command in \
    'case $a in x) kill -1 ;; esac' \
    'case $a in x) /usr/bin/pkill node ;; esac' \
    'case $a in x) k"il"l 0 ;; esac' \
    $'case $a in x) $\'\\x6bill\' -1 ;; esac' \
    $'case $a in x) $\'\\153ill\' -1 ;; esac' \
    $'case $a in x) echo $\'kill ;; esac' \
    $'( bash <<\'EOF\'\nkill -1 (\nEOF\n)' \
    $'( python3 - <<EOF\n$(kill -1) (\nEOF\n)' \
    $'( python3 - <<\'EOF\'\nprint("(")\nkill -1\n)' \
    $'echo "<<\'X\'" (\nkill -1\nX' \
    $'case 1 in 1) true;; esac # see <<\'EOF\'\nkill -9 -1\nEOF' \
    $'case 1 in 1) true;; esac; echo \\<<\'EOF\'\nkill -9 -1\nEOF' \
    $'case 1 in 1) true;; esac; echo "\n<<\'EOF\'"\nkill -1\nEOF' \
    'case 1 in 1) true;; esac; kill${IFS}-9${IFS}-1' \
    'case 1 in 1) true;; esac; "$X"kill -1' \
    'case 1 in 1) true;; esac; ${X:-kill} -1' \
    'case 1 in 1) true;; esac; {kill,true} -1' \
    'case 1 in 1) true;; esac; {true,pkill} node'; do
    out=$("$CHECK" --command "$command" 2>&1); rc=$?
    expect_code 2 "$rc" "an unreadable command that may run kill must be refused: $command"
    assert_contains "$out" "could not read the command" "the refusal must say the check could not read it: $command"
  done
  pass "kill guard: an unreadable command runs only when kill appears in it as data alone"
}

test_unreadable_check_inputs_are_refused() {
  local nonode nojq out rc
  nonode=$(path_without node)
  out=$(PATH="$nonode" "$CHECK" --command 'kill 1234' 2>&1); rc=$?
  expect_code 2 "$rc" "without Node a command mentioning kill must be refused"
  assert_contains "$out" "Node or its policy is missing" "the refusal must name the missing runtime"
  out=$(PATH="$nonode" "$CHECK" --command 'ls -la' 2>&1); rc=$?
  expect_code 0 "$rc" "without Node a command not mentioning kill is still allowed"
  nojq=$(path_without jq)
  out=$(printf '%s' '{"tool_input":{"command":"pkill x"}}' | PATH="$nojq" "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "without jq a payload mentioning kill must be refused"
  out=$(printf '%s' '{"tool_input":{"command":"ls"}}' | PATH="$nojq" "$CHECK" 2>&1); rc=$?
  expect_code 0 "$rc" "without jq a payload not mentioning kill is allowed"
  out=$(printf '%s' '{"tool_input":{"command":"ki\\\nll -9 -1"}}' | PATH="$nojq" "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "without jq an escaped line continuation must not hide kill"
  out=$(printf '%s' '{"tool_input":{"command":"\u006bill -1"}}' | PATH="$nojq" "$CHECK" 2>&1); rc=$?
  expect_code 2 "$rc" "without jq a unicode escape must not hide kill"
  pass "kill guard: a kill command it cannot read or check does not run; anything else passes"
}

test_quoting_cannot_hide_kill() {
  local out rc
  out=$("$CHECK" --command "pk'i'll -f x" 2>&1); rc=$?
  expect_code 2 "$rc" "quotes inside the word must not hide pkill"
  out=$("$CHECK" --command "\$'\\x70kill' -f x" 2>&1); rc=$?
  expect_code 2 "$rc" "an ANSI-C quoted name must not hide pkill"
  pass "kill guard: quoting inside a word does not hide the program name"
}

test_standins_refuse() {
  local name out rc
  for name in pkill killall; do
    [ -x "$ROOT/bin/fm-kill-guard/$name" ] || fail "the $name stand-in must be executable"
    out=$("$ROOT/bin/fm-kill-guard/$name" -f "fm-kill-guard-probe-$$" 2>&1); rc=$?
    expect_code 2 "$rc" "the $name stand-in must refuse"
    assert_contains "$out" "$name picks processes by name or pattern" "the $name stand-in must say why"
    assert_contains "$out" 'by the exact pid you recorded' "the $name stand-in must say what to do instead"
  done
  [ "$(find "$ROOT/bin/fm-kill-guard" -mindepth 1 | wc -l | tr -d ' ')" = 2 ] \
    || fail "the stand-in folder must hold only pkill and killall, since it shadows every name in it"
  pass "kill guard: the pkill and killall stand-ins refuse without running the real program"
}

test_path_value() {
  local out bin=/fm/bin/fm-kill-guard
  out=$(bash -c '. "$1"; fm_kill_guard_path "$2" "$3"' _ "$ROOT/bin/fm-kill-guard-lib.sh" "$bin" "/usr/bin:$bin:/bin:$bin")
  [ "$out" = "$bin:/usr/bin:/bin" ] || fail "the stand-in folder must come first and only once, got '$out'"
  out=$(bash -c '. "$1"; fm_kill_guard_path "$2" ""' _ "$ROOT/bin/fm-kill-guard-lib.sh" "$bin")
  [ "$out" = "$bin" ] || fail "an empty PATH becomes the stand-in folder alone, got '$out'"
  pass "kill guard: the launch PATH puts the stand-ins first exactly once"
}

# A user's own zsh startup files that move /usr/bin to the front (as a login
# shell's path_helper does) and leave a marker, so the test proves both that
# the user's files still run and that the stand-ins end up first anyway.
make_user_zdotdir() {
  local dir=$1 name
  mkdir -p "$dir"
  for name in .zshenv .zprofile .zshrc .zlogin; do
    printf 'path=(/usr/bin /bin ${path:#/usr/bin})\nexport FM_TEST_READ_%s=1\n' "${name#.}" > "$dir/$name"
  done
}

test_zsh_startup_folder_keeps_standins_first() {
  command -v zsh >/dev/null 2>&1 || { pass "zsh is not installed, so no zsh shell can reorder PATH here (skipped)"; return; }
  local user="$TMP_ROOT/user-zdotdir" dir="$TMP_ROOT/zdotdir" bin="$ROOT/bin/fm-kill-guard" path mode out
  make_user_zdotdir "$user"
  bash -c '. "$1"; fm_kill_guard_write_zdotdir "$2" "$3" "$4"' _ "$ROOT/bin/fm-kill-guard-lib.sh" "$dir" "$bin" "$user" \
    || fail "writing the zsh startup folder failed"
  path=$(bash -c '. "$1"; fm_kill_guard_path "$2" "$3"' _ "$ROOT/bin/fm-kill-guard-lib.sh" "$bin" "$PATH")
  for mode in -c -lc -ic -lic; do
    out=$(env -u FM_TEST_READ_zshenv PATH="$path" ZDOTDIR="$dir" zsh "$mode" 'command -v pkill; command -v killall; echo "zdotdir=$ZDOTDIR env=$FM_TEST_READ_zshenv"' 2>/dev/null)
    assert_contains "$out" "$bin/pkill" "zsh $mode must find the pkill stand-in first"
    assert_contains "$out" "$bin/killall" "zsh $mode must find the killall stand-in first"
    assert_contains "$out" "zdotdir=$dir " "zsh $mode must keep the startup folder for its child shells"
    assert_contains "$out" "env=1" "zsh $mode must still read the user's own .zshenv"
  done
  out=$(PATH="$path" ZDOTDIR="$dir" zsh -lc 'echo "$FM_TEST_READ_zprofile$FM_TEST_READ_zlogin"')
  [ "$out" = 11 ] || fail "a login shell must still read the user's own .zprofile and .zlogin, got '$out'"
  out=$(PATH="$path" ZDOTDIR="$dir" zsh -ic 'echo "$FM_TEST_READ_zshrc"' 2>/dev/null)
  [ "$out" = 1 ] || fail "an interactive shell must still read the user's own .zshrc, got '$out'"
  out=$(ZDOTDIR="$dir" bash -c '. "$1"; fm_kill_guard_user_zdotdir' _ "$ROOT/bin/fm-kill-guard-lib.sh")
  [ "$out" = "$user" ] || fail "a spawn run inside a worker must find the user's own folder, not chain the worker's, got '$out'"
  pass "kill guard: the zsh startup folder reads the user's files and keeps the stand-ins first in login and interactive shells"
}

# A user whose ~/.zshenv moves the rest of their zsh setup to ~/.config/zsh,
# with no ZDOTDIR in the environment spawn ran in.
test_zsh_startup_folder_follows_the_users_own_zdotdir() {
  command -v zsh >/dev/null 2>&1 || { pass "zsh is not installed (skipped)"; return; }
  local home="$TMP_ROOT/moved-home" dir="$TMP_ROOT/moved-zdotdir" bin="$ROOT/bin/fm-kill-guard" path out
  make_user_zdotdir "$home/.config/zsh"
  printf 'export ZDOTDIR=$HOME/.config/zsh\nexport FM_TEST_READ_zshenv=1\n' > "$home/.zshenv"
  rm "$home/.config/zsh/.zshenv"
  bash -c '. "$1"; fm_kill_guard_write_zdotdir "$2" "$3" "$4"' _ "$ROOT/bin/fm-kill-guard-lib.sh" "$dir" "$bin" "$home" \
    || fail "writing the zsh startup folder failed"
  path=$(bash -c '. "$1"; fm_kill_guard_path "$2" "$3"' _ "$ROOT/bin/fm-kill-guard-lib.sh" "$bin" "$PATH")
  out=$(env -u FM_TEST_READ_zshenv HOME="$home" PATH="$path" ZDOTDIR="$dir" zsh -lic 'command -v pkill; echo "read=$FM_TEST_READ_zshenv$FM_TEST_READ_zprofile$FM_TEST_READ_zshrc$FM_TEST_READ_zlogin zdotdir=$ZDOTDIR"' 2>/dev/null)
  assert_contains "$out" "$bin/pkill" "the stand-in must stay first"
  assert_contains "$out" "read=1111 " "the user's .zshenv and the .zprofile, .zshrc and .zlogin of the folder it names must all be read"
  assert_contains "$out" "zdotdir=$dir" "child shells must still start from the startup folder"
  pass "kill guard: a ZDOTDIR the user's own .zshenv sets is where the rest of their startup files are read"
}

test_scripts_are_lint_clean() {
  local out
  command -v shellcheck >/dev/null 2>&1 || { pass "shellcheck not installed, skipping"; return; }
  out=$("$ROOT/bin/fm-lint.sh" "$ROOT/bin/fm-kill-pretool-check.sh" "$ROOT/bin/fm-kill-guard-lib.sh" 2>&1) \
    || fail "the kill guard scripts are not lint-clean under the pinned definition: $out"
  out=$(shellcheck -s sh "$ROOT/bin/fm-kill-guard/pkill" "$ROOT/bin/fm-kill-guard/killall" 2>&1) \
    || fail "the stand-ins are not shellcheck-clean: $out"
  pass "kill guard: scripts are lint-clean"
}

test_decision_matrix
test_payload_transport
test_unquoted_heredoc_substitutions_are_read
test_unreadable_command_mentioning_kill_is_refused
test_unreadable_command_with_kill_only_as_data
test_unreadable_check_inputs_are_refused
test_quoting_cannot_hide_kill
test_standins_refuse
test_path_value
test_zsh_startup_folder_keeps_standins_first
test_zsh_startup_folder_follows_the_users_own_zdotdir
test_scripts_are_lint_clean
