#!/usr/bin/env bash
# Backend-neutral harness-process identity.
# Sourced by the runtime backends that probe a pane's processes and by the
# readers that ask whether a worker still has work running
# (bin/fm-teardown.sh, bin/fm-fleet-idle.sh). It has no side effects on source.
#
# Why one owner: every runtime backend that proves an agent is alive does it by
# attributing operating-system processes - the pane's foreground process group
# on tmux, Herdr's `pane process-info` view plus the pane shell's descendants
# on Herdr - and the two must agree on what a given process name means, or a
# harness one backend recognizes silently reads as a dead pane on the other.
# The classifier moved here verbatim from the tmux adapter, where it was born;
# docs/tmux-backend.md "Agent liveness probe" owns the empirical basis for the
# names below, and tests/fm-tmux-agent-liveness.test.sh plus
# tests/fm-harness-liveness-drift-live-e2e.test.sh keep them honest.

_FM_AGENT_PROCESS_LIB_DIR=${BASH_SOURCE[0]%/*}
[ "$_FM_AGENT_PROCESS_LIB_DIR" != "${BASH_SOURCE[0]}" ] || _FM_AGENT_PROCESS_LIB_DIR=.
# shellcheck source=bin/fm-session-lock-lib.sh
. "${_FM_AGENT_PROCESS_LIB_DIR:-/}/fm-session-lock-lib.sh"
# shellcheck source=bin/fm-gemini-lib.sh
. "${_FM_AGENT_PROCESS_LIB_DIR:-/}/fm-gemini-lib.sh"
# shellcheck source=bin/fm-hermes-process-lib.sh
. "${_FM_AGENT_PROCESS_LIB_DIR:-/}/fm-hermes-process-lib.sh"
unset _FM_AGENT_PROCESS_LIB_DIR

# fm_agent_process_classify_name: the single owner of the process-name
# vocabulary shared by every liveness signal - `agent` for a verified harness,
# `shell` for an idle login/interactive shell, `other` for anything else.
# Keeping one classifier means independent name sources (a kernel process
# name, an argv[0], a rendered pane title) can never drift into disagreeing
# about what a given name means.
fm_agent_process_classify_name() {  # <path> [argv0] -> agent|shell|other
  local path=$1 argv0=${2:-} base
  base=${path##*/}
  base=${base#-}
  case "$base" in
    # muse is anchored rather than globbed like its neighbours: its installed
    # binary is muse-bin-<version> (the launcher execs it, so the version is the
    # live process name and changes on every auto-update), and unlike `claude` or
    # `codex` the substring `muse` is a common English fragment - a *muse* glob
    # would classify musescore or amuse as a live agent pane. The install path
    # cannot carry it either: ~/.local/bin/muse-bin-<version> has no `muse` path
    # COMPONENT, so the fm_harness_path_name fallback below never fires for it.
    muse|muse-bin-*) printf 'agent' ;;
    # omp (Oh My Pi) is anchored for the same reason as muse: its live process
    # name is the bare word `omp` (verified, omp 18.1.11) and a glob would claim
    # unrelated commands such as ompd or comp.
    *claude*|*codex*|*opencode*|*grok*|*kimi*|*rovo*|pi|pi-signed|pi-launcher|Pi|omp) printf 'agent' ;;
    # agy (Antigravity CLI) is anchored for the same reason as muse and omp: its
    # live process name is the exact word `agy` or `antigravity` (verified, agy
    # 1.5.20: the Homebrew wrapper launches antigravity), and a glob would claim
    # unrelated commands containing those fragments. devin is anchored the same
    # way (verified, devin 3000.11.1: comm=devin), so a `*devin*` glob never
    # claims an unrelated command. Command Code is anchored on its own process
    # title (verified, Command Code 1.74.1: comm=command-code). polytoken is
    # anchored the same way (verified, polytoken 0.8.19: a TUI pane's foreground
    # process is comm `polytoken`, the same binary name as its per-session
    # daemon), so a `*polytoken*` glob never claims an unrelated command.
    # cortex (Cortex Code) is anchored too (verified, cortex 1.1.104: a
    # Bun-compiled single binary, comm=cortex), and so is abacusai (verified,
    # abacusai 2.10.23: a native binary whose basename is abacusai).
    agy|antigravity|devin|command-code|polytoken|cortex|hermes|abacusai) printf 'agent' ;;
    # kiro (Kiro CLI) is anchored for the same reason as muse, omp, and agy: its
    # live foreground process name is the bare word `kiro-cli` (verified,
    # kiro-cli 2.21.4: a toolbox/aim-sandbox wrapper whose comm and tmux
    # #{pane_current_command} both read kiro-cli), and a glob would claim
    # unrelated commands containing that fragment.
    kiro-cli) printf 'agent' ;;
    zsh|bash|sh|dash|ash|ksh|mksh|tcsh|csh|fish) printf 'shell' ;;
    *)
      if fm_harness_path_name "$path" >/dev/null || fm_harness_path_name "$argv0" >/dev/null; then
        printf 'agent'
      # cursor-agent runs as a bundled node script, so tmux reports the pane
      # command as a bare `node` that no name pattern above can own, and its
      # other installed name is the far-too-generic `agent` (verified live on
      # cursor-agent 2026.08.11-e8db854: #{pane_current_command} is `node` while
      # `ps -o comm=` carries the cursor-agent install path). Identity therefore
      # comes from the narrowed structural rule in bin/fm-cursor-lib.sh, which
      # demands Cursor's own name or install tree in the path or argv[0]. An
      # unrelated `node` or `agent` matches nothing here and stays `other`,
      # which the callers fold into `ambiguous` rather than `dead`, so a
      # stranger's node pane is never reported as an agent-free pane.
      elif fm_cursor_process_matches "${path:-$argv0}" '' "$argv0"; then
        printf 'agent'
      else
        printf 'other'
      fi
      ;;
  esac
}

# fm_agent_process_classify: one process, from every identity surface a
# backend can hand over, as agent|shell|other. Any single surface naming a
# verified harness carries `agent`, because a false negative is the one outcome
# that launches a duplicate agent onto a live worktree; `shell` needs every
# readable surface to agree the process is a shell; anything else is `other`.
#
#   <name>   the kernel process name (ps comm, or Herdr's process-info .name):
#            on Linux the exec name, on macOS argv[0] truncated to 16 bytes.
#   <argv0>  argv[0] as the process reports it - a bare name or an install
#            path, whichever the launcher used (empty when unknown).
#   <args>   the flattened command line, read only for the node-bundle
#            harnesses whose identity sits in argv[1] (bin/fm-gemini-lib.sh).
#   [pid]    when given, lets the Gemini rule read argv boundaries from the
#            live process instead of the flattened line.
fm_agent_process_classify() {  # <name> <argv0> <args> [pid] -> agent|shell|other
  local name=${1:-} argv0=${2:-} args=${3:-} pid=${4:-} by_name by_argv0
  by_name=$(fm_agent_process_classify_name "$name" "$argv0")
  [ "$by_name" != agent ] || { printf 'agent'; return 0; }
  if [ -n "$argv0" ]; then
    # argv[0] is classified as a path in its own right, so a bare `pi` or a
    # `-zsh` login name reads by basename and an install path by component.
    by_argv0=$(fm_agent_process_classify_name "$argv0" "$argv0")
    [ "$by_argv0" != agent ] || { printf 'agent'; return 0; }
  else
    by_argv0=$by_name
  fi
  if fm_hermes_process_matches "$args" "$pid"; then
    printf 'agent'
    return 0
  fi
  if [ -n "$pid" ] && fm_gemini_pid_is_gemini "$pid"; then
    printf 'agent'
    return 0
  fi
  if [ -n "$args" ] && fm_gemini_args_are_gemini "$args"; then
    printf 'agent'
    return 0
  fi
  if [ "$by_name" = shell ] && [ "$by_argv0" = shell ]; then
    printf 'shell'
  else
    printf 'other'
  fi
}

# fm_agent_mcp_server_pids: the MCP servers a worker's own agent started,
# shared by the readers that ask whether a worker still has work running:
# bin/fm-teardown.sh's live-work scan and bin/fm-fleet-idle.sh.
#
# A harness starts each stdio MCP server its configuration declares as its own
# direct child (verified on Claude Code and Codex: the server runs with the
# agent's working directory, so it sits in the worker's copy), and the server
# exits when the agent closes its pipe. It is part of the agent, which closing
# the worker ends, not work the worker started.
#
# The test is evidence, never a server name: a process is the agent's MCP
# server only when its direct parent is a harness process and its exact argv is
# a stdio server declared in the configuration that agent loaded. Being a direct
# child alone is not enough, because a shell runs a lone command by exec, so a
# background `bash -lc "sleep 300"` from a shell tool is also a non-shell direct
# child of the agent, and it must keep holding cleanup (kunchenguid/firstmate#7606).
# The callers pass only non-shell children of harness processes. Anything
# unproven - an unread or unparseable configuration, a harness whose
# configuration is not read here, a server started through a wrapper that
# rewrites its argv (npx), a process the server itself started - keeps counting.
#
# Which configuration an agent loaded is read from the agent process itself:
# its environment (CLAUDE_CONFIG_DIR, CODEX_HOME, HOME), its working directory,
# and its command line. Exact argv and environment come from /proc on Linux and
# sysctl KERN_PROCARGS2 on macOS, so paths with spaces stay exact.
#   - Claude Code: <config dir>/.claude.json `mcpServers` and the local-scope
#     `projects[<cwd>].mcpServers`, `.mcp.json` in the working directory or a
#     parent, the managed managed-mcp.json, and every --mcp-config value (a
#     file or inline JSON); --strict-mcp-config limits it to those values.
#     A `.mcp.json` server counts only when Claude would start it: approved by
#     `enableAllProjectMcpServers` or `enabledMcpjsonServers`, and named by no
#     `disabledMcpjsonServers`, read from `projects[<cwd>]` in .claude.json,
#     <config dir>/settings.json, and `.claude/settings.json` and
#     `.claude/settings.local.json` in the working directory or a parent. A
#     server named by `projects[<cwd>].disabledMcpServers` is never declared.
#     `${VAR}` and `${VAR:-default}` expand from the agent's environment.
#   - Codex: <CODEX_HOME or ~/.codex>/config.toml `[mcp_servers.<name>]`, with
#     every `-c mcp_servers.<name>.<command|args|enabled>=<toml>` override from
#     the command line applied; a disabled server is not declared.
#   - An agent T3 Code starts over ACP (Antigravity, the ACP registry agents):
#     T3 declares its own `t3-code` bridge in the session it opens, as T3's
#     own executable, then its script when it runs as one, then
#     `acp-mcp-bridge`, with T3_ACP_MCP_ENDPOINT in the server's environment
#     (T3's `acpMcpContext`; verified live on T3 Code fork 0.1.13 with
#     Antigravity 1.5.25, docs/verification/agy.md). That
#     configuration is read from T3 itself, the agent's direct parent: the
#     server's first word must be the parent's executable and its script one
#     of the parent's own arguments, resolved against the parent's working
#     directory as T3 resolves it.
# A server matches when the process argv equals its command and arguments, with
# the command compared by basename when the harness resolved it to a path, or
# when an interpreter (node, bun, deno, python*, ruby, perl, uv, uvx) ran it
# as a script, as one leading word.
# Needs python3 (with tomllib for Codex); without it nothing is recognized.

# fm_agent_mcp_server_pids <pairs>: of "<child-pid> <agent-pid>" lines, print
# each child pid whose argv is a stdio MCP server that agent's configuration
# declares, one per line. Prints nothing, and never fails, when nothing can be
# proven.
fm_agent_mcp_server_pids() {  # <pairs>
  [ -n "${1:-}" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  python3 -I - "$1" 2>/dev/null <<'PY' || true
import json, os, re, subprocess, sys

def proc_linux(pid):
    base = "/proc/%s" % pid
    try:
        with open(base + "/cmdline", "rb") as f:
            argv = f.read().split(b"\0")
        with open(base + "/environ", "rb") as f:
            envl = f.read().split(b"\0")
    except OSError:
        return None
    if argv and argv[-1] == b"":
        argv.pop()
    env = {}
    for e in envl:
        k, sep, v = e.partition(b"=")
        if sep:
            env[k.decode(errors="replace")] = v.decode(errors="replace")
    return [a.decode(errors="replace") for a in argv], env

LIBC = []

def proc_darwin(pid):
    import ctypes, ctypes.util, struct
    if not LIBC:
        LIBC.append(ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True))
    libc = LIBC[0]
    def sysctl(mib, size):
        arr = (ctypes.c_int * len(mib))(*mib)
        buf = ctypes.create_string_buffer(size)
        sz = ctypes.c_size_t(size)
        if libc.sysctl(arr, len(mib), buf, ctypes.byref(sz), None, 0) != 0:
            return None
        return buf.raw[:sz.value]
    raw = sysctl([1, 8], 4)  # CTL_KERN, KERN_ARGMAX
    if not raw:
        return None
    data = sysctl([1, 49, int(pid)], struct.unpack("i", raw)[0])  # KERN_PROCARGS2
    if not data or len(data) < 4:
        return None
    argc = struct.unpack("i", data[:4])[0]
    rest = data[4:]
    end = rest.find(b"\0")
    if end < 0:
        return None
    rest = rest[end:].lstrip(b"\0")
    words = rest.split(b"\0")
    argv = [w.decode(errors="replace") for w in words[:argc]]
    env = {}
    for w in words[argc:]:
        if not w:
            break
        k, sep, v = w.partition(b"=")
        if sep:
            env[k.decode(errors="replace")] = v.decode(errors="replace")
    if len(argv) != argc:
        return None
    return argv, env

def cwd_of(pid):
    try:
        return os.readlink("/proc/%s/cwd" % pid)
    except OSError:
        pass
    try:
        out = subprocess.run(["lsof", "-a", "-d", "cwd", "-p", str(pid), "-Fn"],
                             capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    for line in out.splitlines():
        if line.startswith("n"):
            return line[1:]
    return None

def proc(pid):
    if os.path.isdir("/proc/%s" % pid):
        return proc_linux(pid)
    if sys.platform == "darwin":
        try:
            return proc_darwin(pid)
        except Exception:
            return None
    return None

def harness(argv):
    if not argv:
        return None
    name = os.path.basename(argv[0])
    if name in ("node", "bun", "deno") and len(argv) > 1:
        name = os.path.basename(argv[1])
    for family in ("claude", "codex"):
        if family in name:
            return family
    return None

def expand(value, env):
    def sub(m):
        key, default = m.group(1), m.group(3)
        if key in env and env[key] != "":
            return env[key]
        return default if default is not None else m.group(0)
    return re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(:-([^}]*))?\}", sub, value)

def stdio_servers(table, env, out, keep=lambda name: True):
    if not isinstance(table, dict):
        return
    for name, spec in table.items():
        if not keep(name):
            continue
        if not isinstance(spec, dict) or spec.get("type", "stdio") != "stdio":
            continue
        command, args = spec.get("command"), spec.get("args", [])
        if not isinstance(command, str) or not command or not isinstance(args, list):
            continue
        if not all(isinstance(a, str) for a in args):
            continue
        out.append([expand(command, env)] + [expand(a, env) for a in args])

def load_json(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None

def claude_servers(argv, env, cwd):
    out, inline, strict, i = [], [], False, 1
    while i < len(argv):
        a = argv[i]
        if a == "--strict-mcp-config":
            strict = True
        elif a.startswith("--mcp-config="):
            inline.append(a.split("=", 1)[1])
        elif a == "--mcp-config":
            while i + 1 < len(argv) and not argv[i + 1].startswith("-"):
                i += 1
                inline.append(argv[i])
        i += 1
    for value in inline:
        try:
            data = json.loads(value)
        except ValueError:
            path = value if os.path.isabs(value) or not cwd else os.path.join(cwd, value)
            data = load_json(path)
        if isinstance(data, dict):
            stdio_servers(data.get("mcpServers"), env, out)
    if strict:
        return out
    home = env.get("HOME") or os.environ.get("HOME", "")
    config_dir = env.get("CLAUDE_CONFIG_DIR")
    root = config_dir or home
    store = load_json(os.path.join(root, ".claude.json")) if root else None
    # What decides whether a project .mcp.json server is started: approvals
    # and disables from the project's local entry and every settings file.
    approve_all, enabled, disabled, off = False, set(), set(), set()
    def approvals(scope):
        nonlocal approve_all
        if not isinstance(scope, dict):
            return
        if scope.get("enableAllProjectMcpServers") is True:
            approve_all = True
        for key, names in (("enabledMcpjsonServers", enabled), ("disabledMcpjsonServers", disabled)):
            value = scope.get(key)
            if isinstance(value, list):
                names.update(v for v in value if isinstance(v, str))
    local = []
    if isinstance(store, dict):
        projects = store.get("projects")
        if cwd and isinstance(projects, dict):
            for key in {cwd, os.path.realpath(cwd)}:
                if isinstance(projects.get(key), dict):
                    local.append(projects[key])
    for scope in local:
        approvals(scope)
        value = scope.get("disabledMcpServers")
        if isinstance(value, list):
            off.update(v for v in value if isinstance(v, str))
    settings_dir = config_dir or (os.path.join(home, ".claude") if home else "")
    if settings_dir:
        approvals(load_json(os.path.join(settings_dir, "settings.json")))
    d = cwd
    while d:
        for name in ("settings.json", "settings.local.json"):
            approvals(load_json(os.path.join(d, ".claude", name)))
        parent = os.path.dirname(d)
        d = parent if parent != d else None
    def keep(name):
        return name not in off
    if isinstance(store, dict):
        stdio_servers(store.get("mcpServers"), env, out, keep)
    for scope in local:
        stdio_servers(scope.get("mcpServers"), env, out, keep)
    def project_keep(name):
        return keep(name) and name not in disabled and (approve_all or name in enabled)
    d = cwd
    while d:
        data = load_json(os.path.join(d, ".mcp.json"))
        if isinstance(data, dict):
            stdio_servers(data.get("mcpServers"), env, out, project_keep)
        parent = os.path.dirname(d)
        d = parent if parent != d else None
    for managed in ("/Library/Application Support/ClaudeCode/managed-mcp.json",
                    "/etc/claude-code/managed-mcp.json"):
        data = load_json(managed)
        if isinstance(data, dict):
            stdio_servers(data.get("mcpServers"), env, out)
    return out

def codex_servers(argv, env):
    try:
        import tomllib
    except ImportError:
        return []
    home = env.get("CODEX_HOME") or os.path.join(env.get("HOME") or os.environ.get("HOME", ""), ".codex")
    try:
        with open(os.path.join(home, "config.toml"), "rb") as f:
            table = tomllib.load(f).get("mcp_servers", {})
    except (OSError, ValueError):
        table = {}
    if not isinstance(table, dict):
        table = {}
    key_re = re.compile(r'^mcp_servers\.(?:"([^"]+)"|([^.]+))\.(command|args|enabled)$')
    i = 1
    while i < len(argv):
        a, value = argv[i], None
        if a in ("-c", "--config") and i + 1 < len(argv):
            i += 1
            value = argv[i]
        elif a.startswith("--config="):
            value = a.split("=", 1)[1]
        i += 1
        if value is None or "=" not in value:
            continue
        key, raw = value.split("=", 1)
        m = key_re.match(key.strip())
        if not m:
            continue
        try:
            parsed = tomllib.loads("v = " + raw)["v"]
        except ValueError:
            parsed = raw
        entry = table.setdefault(m.group(1) or m.group(2), {})
        if isinstance(entry, dict):
            entry[m.group(3)] = parsed
    out = []
    for spec in table.values():
        if not isinstance(spec, dict) or spec.get("enabled", True) is False:
            continue
        command, args = spec.get("command"), spec.get("args", [])
        if isinstance(command, str) and command and isinstance(args, list) \
                and all(isinstance(a, str) for a in args):
            out.append([command] + args)
    return out

INTERPRETERS = {"node", "bun", "deno", "ruby", "perl", "uv", "uvx"}

def matches(argv, server):
    command, args = server[0], server[1:]
    base = os.path.basename(command)
    def same(word):
        return word == command or os.path.basename(word) == base
    if len(argv) == len(server) and same(argv[0]) and argv[1:] == args:
        return True
    runner = os.path.basename(argv[0]) if argv else ""
    interpreter = runner in INTERPRETERS or re.match(r"^python[0-9.]*$", runner)
    return bool(interpreter) and len(argv) == len(server) + 1 and same(argv[1]) and argv[2:] == args

def parent_of(pid):
    try:
        with open("/proc/%s/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[1]
    except (OSError, IndexError):
        pass
    try:
        out = subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)],
                             capture_output=True, text=True, timeout=10).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    return out if out.isdigit() else None

def same_executable(word, parent_word):
    if word == parent_word:
        return True
    if "/" not in parent_word:
        return os.path.basename(word) == parent_word
    return os.path.isabs(word) and os.path.isabs(parent_word) \
        and os.path.realpath(word) == os.path.realpath(parent_word)

def t3_bridges(agent):
    # The bridge argv T3 would declare, as (executable, scripts) from the
    # agent's parent; None when that parent cannot be read.
    parent = parent_of(agent)
    info = proc(parent) if parent and parent != "1" else None
    if not info or not info[0]:
        return None
    argv, cwd = info[0], cwd_of(parent)
    scripts = set()
    for word in argv[1:]:
        if not word or word.startswith("-"):
            continue
        if not os.path.isabs(word):
            if not cwd:
                continue
            word = os.path.join(cwd, word)
        scripts.add(os.path.realpath(word))
    return argv[0], scripts

def is_t3_bridge(argv, env, bridge):
    if bridge is None or len(argv) not in (2, 3) or argv[-1] != "acp-mcp-bridge":
        return False
    if not env.get("T3_ACP_MCP_ENDPOINT"):
        return False
    executable, scripts = bridge
    return same_executable(argv[0], executable) and \
        (len(argv) == 2 or (os.path.isabs(argv[1]) and os.path.realpath(argv[1]) in scripts))

declared, bridges = {}, {}
for line in sys.argv[1].splitlines():
    fields = line.split()
    if len(fields) != 2 or not all(f.isdigit() for f in fields):
        continue
    child, agent = fields
    if agent not in declared:
        servers, info = [], proc(agent)
        if info:
            argv, env = info
            family = harness(argv)
            if family == "claude":
                servers = claude_servers(argv, env, cwd_of(agent))
            elif family == "codex":
                servers = codex_servers(argv, env)
        declared[agent] = servers
    info = proc(child)
    if not info:
        continue
    if any(matches(info[0], s) for s in declared[agent]):
        print(child)
        continue
    if info[0] and info[0][-1] == "acp-mcp-bridge":
        if agent not in bridges:
            bridges[agent] = t3_bridges(agent)
        if is_t3_bridge(info[0], info[1], bridges[agent]):
            print(child)
PY
}
