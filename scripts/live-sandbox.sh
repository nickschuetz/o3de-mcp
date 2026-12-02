#!/usr/bin/env bash
# Copyright (c) Contributors to the Open 3D Engine Project.
# For complete copyright and license terms please see the LICENSE at the root of this distribution.
#
# SPDX-License-Identifier: Apache-2.0 OR MIT
#
# Bring up an isolated O3DE Editor for tests/test_live_editor.py and tear it down again.
#
# The editor runs on its own X display and its own ports, so it never collides with an
# editor you already have open (which normally holds 4600 and 45643). The AiCompanion gem
# reads O3DE_EDITOR_PORT for its AgentServer bind port, so the same variable points both
# the editor and o3de-mcp at the sandbox.
#
#   scripts/live-sandbox.sh gate    the release gate: up, test and down, first with a
#                                   normal editor and then with one in the gem's secure
#                                   mode; always tears down; exits non-zero if either
#                                   run fails
#   scripts/live-sandbox.sh up      start Xvfb, AssetProcessor and the Editor, open a level
#   scripts/live-sandbox.sh test    run the live suite against the sandbox
#   scripts/live-sandbox.sh down    stop everything the script started
#
# Arguments after `gate` or `test` go to pytest.
#
# Configure with environment variables (defaults shown):
#   O3DE_SANDBOX_PROJECT    path to a project with the AiCompanion gem enabled and built
#   O3DE_SANDBOX_ENGINE     engine root                     (/opt/O3DE/26.10.0)
#   O3DE_SANDBOX_LEVEL      level to open after start       (DefaultLevel)
#   O3DE_SANDBOX_DISPLAY    X display for Xvfb              (:98)
#   O3DE_SANDBOX_PORT       AgentServer port                (4620)
#   O3DE_SANDBOX_AP_PORT    AssetProcessor port             (45654)
#   O3DE_SANDBOX_CONFIG     engine build config             (profile)
#   O3DE_SANDBOX_STATE      directory for pid files and logs, one log folder per run
#                           ($XDG_RUNTIME_DIR/o3de-live-sandbox)
#   O3DE_SANDBOX_SECURE     1: `up` starts the editor with AI_COMPANION_SECURE_MODE=1
#                           and `test` runs the secure-mode tests (`gate` sets this
#                           itself for its second run)                       (0)
#   O3DE_SANDBOX_EXCLUSIVE  1: refuse to start while any other Editor process is
#                           running, for machines that can only hold one     (0)
#   O3DE_SANDBOX_WAIT       with EXCLUSIVE=1, seconds to wait for the other editor
#                           to exit before giving up                         (0)
set -euo pipefail

PROJECT="${O3DE_SANDBOX_PROJECT:?set O3DE_SANDBOX_PROJECT to a project with the AiCompanion gem built}"
ENGINE="${O3DE_SANDBOX_ENGINE:-/opt/O3DE/26.10.0}"
LEVEL="${O3DE_SANDBOX_LEVEL:-DefaultLevel}"
DISPLAY_NUM="${O3DE_SANDBOX_DISPLAY:-:98}"
PORT="${O3DE_SANDBOX_PORT:-4620}"
AP_PORT="${O3DE_SANDBOX_AP_PORT:-45654}"
CONFIG="${O3DE_SANDBOX_CONFIG:-profile}"
SECURE="${O3DE_SANDBOX_SECURE:-0}"
EXCLUSIVE="${O3DE_SANDBOX_EXCLUSIVE:-0}"
WAIT="${O3DE_SANDBOX_WAIT:-0}"
BIN="$ENGINE/bin/Linux/$CONFIG/Default"
STATE="${O3DE_SANDBOX_STATE:-${XDG_RUNTIME_DIR:-/tmp}/o3de-live-sandbox}"
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

mkdir -p "$STATE"

die() {
    echo "live-sandbox: $1" >&2
    exit "${2:-1}"
}

mode_name() {
    [[ "$SECURE" == "1" ]] && echo secure || echo normal
}

port_open() {
    # No `grep -q`: it exits at the first match, and under pipefail the SIGPIPE that
    # gives `ss` would read as "port closed".
    ss -ltn 2>/dev/null | grep ":$1 " >/dev/null
}

wait_for_port() {
    local port=$1 tries=${2:-60}
    for ((i = 0; i < tries; i++)); do
        port_open "$port" && return 0
        sleep 3
    done
    echo "port $port never opened" >&2
    return 1
}

wait_for_ap_idle() {
    local log=$1 before=$2 tries=${3:-600} now
    for ((i = 0; i < tries; i++)); do
        if ! sandbox_pid ap >/dev/null; then
            echo "AssetProcessor exited while starting" >&2
            return 1
        fi
        if [[ -f "$log" ]]; then
            now="$(wc -l <"$log")"
            (( now < before )) && before=0   # rotated: everything in it is new
            if tail -n +"$((before + 1))" "$log" | grep "Asset Processor is currently idle" >/dev/null; then
                echo "AssetProcessor idle after ${i}s"
                return 0
            fi
        fi
        sleep 1
    done
    echo "AssetProcessor did not report idle within ${tries}s (see $log); continuing" >&2
    return 0
}

# `kill -0` and `pgrep` also match a process that has exited but whose parent has not
# reaped it, which would read a crashed editor as a running one.
alive() {
    local state
    state="$(ps -o stat= -p "$1" 2>/dev/null)" || return 1
    [[ -n "$state" && "$state" != Z* ]]
}

sandbox_pid() {
    local pid
    [[ -f "$STATE/$1.pid" ]] || return 1
    pid="$(cat "$STATE/$1.pid")"
    alive "$pid" || return 1
    echo "$pid"
}

other_editors() {
    local own pid
    own="$(sandbox_pid editor || true)"
    for pid in $(pgrep -x Editor 2>/dev/null); do
        if [[ "$pid" != "$own" ]] && alive "$pid"; then
            echo "$pid"
        fi
    done
}

# Refuse to start on top of anything: a sandbox that is still up, a port or display
# that something else holds, or (EXCLUSIVE=1) any other editor on the machine.
require_free() {
    local name pid
    for name in editor ap xvfb; do
        if pid="$(sandbox_pid "$name")"; then
            die "a sandbox is already running ($name, pid $pid); run: scripts/live-sandbox.sh down"
        fi
    done
    [[ "$LEVEL" =~ ^[A-Za-z0-9_./-]+$ ]] || die "O3DE_SANDBOX_LEVEL has characters a level path cannot hold: $LEVEL"
    [[ -x "$BIN/Editor" && -x "$BIN/AssetProcessor" ]] || die "no Editor and AssetProcessor under $BIN"
    [[ -f "$PROJECT/project.json" ]] || die "$PROJECT has no project.json"
    command -v Xvfb >/dev/null || die "Xvfb is not installed"
    port_open "$PORT" && die "port $PORT is in use; set O3DE_SANDBOX_PORT"
    port_open "$AP_PORT" && die "port $AP_PORT is in use; set O3DE_SANDBOX_AP_PORT"
    [[ -e "/tmp/.X${DISPLAY_NUM#:}-lock" ]] && die "display $DISPLAY_NUM is in use; set O3DE_SANDBOX_DISPLAY"
    require_exclusive "$WAIT"
    return 0
}

# With EXCLUSIVE=1, wait up to $1 seconds for every other Editor to exit, then give up.
require_exclusive() {
    local limit=$1 waited=0
    if [[ "$EXCLUSIVE" == "1" ]]; then
        while [[ -n "$(other_editors)" ]]; do
            if (( waited >= limit )); then
                die "another Editor is running (pid $(other_editors | tr '\n' ' ')) and O3DE_SANDBOX_EXCLUSIVE=1" 3
            fi
            (( waited == 0 )) && echo "Waiting up to ${limit}s for the other Editor to exit"
            sleep 5
            waited=$((waited + 5))
        done
    fi
    return 0
}

# Each call is its own process: the AgentServer serves one client at a time, and a second
# request on a pooled connection right after startup has been seen to fail protocol
# detection.
call() {
    O3DE_PROJECT_PATH="$PROJECT" O3DE_EDITOR_PORT="$PORT" python - "$1" "$2" <<'EOF' 2>/dev/null
import asyncio, json, sys
from mcp.server import MCPServer
from o3de_mcp.tools.editor import register_editor_tools
m = MCPServer("sandbox"); register_editor_tools(m)
print(asyncio.run(m.call_tool(sys.argv[1], json.loads(sys.argv[2]))).content[0].text)
EOF
}

# One readiness probe for a secure-mode editor, through the gem's native request types
# (secure mode refuses editor Python, so the tools `up` normally uses cannot answer).
# Exit 0 ready, 1 no answer yet, 2 the editor is not in secure mode, 3 no level open
# yet, 4 the level cannot be edited yet.
secure_probe() {
    O3DE_EDITOR_PORT="$PORT" python - <<'EOF' 2>/dev/null
import asyncio, json, sys
from o3de_mcp.tools.editor import _pool

async def main() -> int:
    version = await _pool.send_request("get_api_version", timeout=3)
    if version.get("status") != "ok":
        return 1
    if json.loads(version["output"]).get("secure_mode") is not True:
        return 2
    tree = await _pool.send_request("get_entity_tree", timeout=35)
    if tree.get("status") != "ok":
        return 1
    if not json.loads(tree["output"]).get("roots"):
        return 3
    # A populated tree can come before the level's root prefab is assigned, and a
    # mutation then fails; prove a native create works, and remove the probe.
    made = await _pool.send_request("create_entity", timeout=35, params={"name": "SandboxProbe"})
    if made.get("status") != "ok":
        return 4
    entity_id = json.loads(made["output"])["entity_id"]
    gone = await _pool.send_request("delete_entity", timeout=35, params={"entity_id": entity_id})
    return 0 if gone.get("status") == "ok" else 4

try:
    sys.exit(asyncio.run(main()))
except Exception:
    sys.exit(1)
EOF
}

wait_for_secure_ready() {
    local rc=1
    for ((i = 0; i < 90; i++)); do
        rc=0
        secure_probe || rc=$?
        case "$rc" in
        0) return 0 ;;
        2)
            echo "the editor answered but is not in secure mode: AI_COMPANION_SECURE_MODE did not reach it" >&2
            return 1
            ;;
        esac
        sleep 2
    done
    echo "secure sandbox never became ready (last probe: $rc; 1 no answer, 3 no level, 4 level not editable)" >&2
    return 1
}

# One native request that needs the editor's main thread. Exit 0 only for a good answer
# within 2 seconds, well inside the client's 5-second limit for its first ping.
steady_probe() {
    O3DE_EDITOR_PORT="$PORT" python - <<'EOF' 2>/dev/null
import asyncio, sys, time
from o3de_mcp.tools.editor import _pool

start = time.monotonic()
reply = asyncio.run(_pool.send_request("get_entity_tree", timeout=35))
sys.exit(0 if reply.get("status") == "ok" and time.monotonic() - start < 2 else 1)
EOF
}

# An open level does not mean the editor is done starting. Without a saved GPU shader
# cache, its main thread can block for 10 to 30 seconds at a time, also after the level
# has opened, and the first tests then fail as "not reachable". Wait for 5 quick answers
# in a row, so a pause between two answers starts the count again.
wait_for_steady() {
    local in_a_row=0 start=$SECONDS
    while (( SECONDS - start < 300 )); do
        if steady_probe; then
            in_a_row=$((in_a_row + 1))
            if (( in_a_row == 5 )); then
                echo "Editor steady after $((SECONDS - start))s"
                return 0
            fi
        else
            in_a_row=0
        fi
        sleep 1
    done
    echo "the editor did not answer quickly 5 times in a row within 300s" >&2
    return 1
}

do_up() {
    local mode logs ap_gui_log ap_lines_before
    local -a editor_env editor_args
    mode="$(mode_name)"
    logs="$STATE/$mode"
    mkdir -p "$logs"
    echo "$mode" >"$STATE/mode"

    echo "Xvfb on $DISPLAY_NUM"
    Xvfb "$DISPLAY_NUM" -screen 0 1920x1080x24 -nocursor >"$logs/xvfb.log" 2>&1 &
    echo $! >"$STATE/xvfb.pid"

    echo "AssetProcessor for $PROJECT on port $AP_PORT (must be up before the editor)"
    # AP never prints "idle" on stdout; it appends "Asset Processor is currently idle"
    # to the project's user/log/AP_GUI.log, which persists across runs (rotating at
    # 4 MB), so only a line written after this launch counts.
    ap_gui_log="$PROJECT/user/log/AP_GUI.log"
    ap_lines_before=0
    [[ -f "$ap_gui_log" ]] && ap_lines_before="$(wc -l <"$ap_gui_log")"
    DISPLAY="$DISPLAY_NUM" "$BIN/AssetProcessor" --project-path="$PROJECT" \
        --regset="/Amazon/AzCore/Bootstrap/remote_port=$AP_PORT" >"$logs/ap.log" 2>&1 &
    echo $! >"$STATE/ap.pid"
    wait_for_ap_idle "$ap_gui_log" "$ap_lines_before"

    editor_env=("DISPLAY=$DISPLAY_NUM" "O3DE_EDITOR_PORT=$PORT")
    editor_args=()
    if [[ "$mode" == secure ]]; then
        # Secure mode refuses the AgentServer's execute_python, so the level is opened
        # by the editor's own startup script option instead, which it does not touch.
        editor_env+=("AI_COMPANION_SECURE_MODE=1")
        printf 'import azlmbr.legacy.general as general\ngeneral.open_level_no_prompt("%s")\n' \
            "$LEVEL" >"$STATE/open_level.py"
        editor_args+=(--runpython "$STATE/open_level.py")
    fi

    # The Asset Processor wait above can take minutes, long enough for another editor
    # to have started since the first check.
    require_exclusive 0
    echo "Editor ($mode) with AgentServer on $PORT"
    env "${editor_env[@]}" "$BIN/Editor" --project-path="$PROJECT" \
        --skipWelcomeScreenDialog \
        --regset="/Amazon/AzCore/Bootstrap/remote_port=$AP_PORT" "${editor_args[@]}" \
        >"$logs/editor.log" 2>&1 &
    echo $! >"$STATE/editor.pid"
    wait_for_port "$PORT"

    if [[ "$mode" == secure ]]; then
        wait_for_secure_ready
    else
        sleep 20
        # --skipWelcomeScreenDialog opens no level, and several tools need one.
        call run_console_command '{"command": "ed_keepEditorActive 1"}'
        echo "Loading level $LEVEL"
        call load_level "{\"level_path\": \"$LEVEL\"}"
        sleep 5
        if ! call get_level_info '{}' | grep "\"level_name\": \"$LEVEL\"" >/dev/null; then
            echo "level $LEVEL did not open; see $logs/editor.log" >&2
            return 1
        fi
    fi
    wait_for_steady
    echo "Sandbox ready ($mode)."
}

do_test() {
    local mode
    local -a env_vars
    mode="$(cat "$STATE/mode" 2>/dev/null || mode_name)"
    # O3DE_ENGINE_PATH pins the project tools to the engine the sandbox runs, whatever
    # the manifest lists first.
    env_vars=("O3DE_LIVE_EDITOR_TEST=1" "O3DE_PROJECT_PATH=$PROJECT" "O3DE_EDITOR_PORT=$PORT"
        "O3DE_ENGINE_PATH=$ENGINE")
    # conftest.py selects the secure-mode tests with this, and everything else without.
    [[ "$mode" == secure ]] && env_vars+=("O3DE_LIVE_SECURE=1")
    cd "$REPO"
    env "${env_vars[@]}" python -m pytest tests/test_live_editor.py -p no:randomly "$@"
}

do_down() {
    local name pid
    local -a pids=()
    for name in editor ap xvfb; do
        if pid="$(sandbox_pid "$name")"; then
            kill "$pid" 2>/dev/null || true
            pids+=("$pid")
            sleep 2
        fi
        rm -f "$STATE/$name.pid"
    done
    for pid in "${pids[@]}"; do
        for ((i = 0; i < 10; i++)); do
            alive "$pid" || break
            sleep 1
        done
        kill -9 "$pid" 2>/dev/null || true
    done
    # AssetProcessor leaves resident AssetBuilder workers behind.
    pkill -f "[A]ssetBuilder .*-project-path=\"?$PROJECT" 2>/dev/null || true
    rm -f "$STATE/mode" "$STATE/open_level.py"
    echo "Sandbox stopped. Logs in $STATE"
}

case "${1:-}" in
gate)
    shift
    require_free
    step_pid=""
    # Each step runs as a background subshell that the script waits on, so a signal
    # is handled at once instead of after the step, and the step is stopped with it.
    run_step() {
        (set -e; "$@") &
        step_pid=$!
        wait "$step_pid"
    }
    stop_step() {
        [[ -n "$step_pid" ]] || return 0
        pkill -TERM -P "$step_pid" 2>/dev/null
        kill "$step_pid" 2>/dev/null
        return 0
    }
    trap 'do_down >/dev/null 2>&1 || true' EXIT
    trap 'stop_step; exit 130' INT TERM
    failed=()
    # Errors are collected per run instead of ending the script, so the second run
    # and the teardown always happen. Each step runs in a subshell and is checked
    # through $? on purpose: called inside `if`, a function loses errexit.
    set +e
    for SECURE in 0 1; do
        mode="$(mode_name)"
        echo "== live gate: $mode editor =="
        run_step eval 'require_free; do_up'
        # shellcheck disable=SC2181
        if (( $? != 0 )); then
            failed+=("$mode: the sandbox did not come up")
            tail -n 20 "$STATE/$mode/editor.log" 2>/dev/null
        else
            run_step do_test "$@"
            # shellcheck disable=SC2181
            (( $? == 0 )) || failed+=("$mode: tests failed")
            # A suite can pass its last test and still have taken the editor down.
            sandbox_pid editor >/dev/null || failed+=("$mode: the editor did not survive the run")
        fi
        do_down
    done
    set -e
    trap - EXIT
    if (( ${#failed[@]} )); then
        echo "== live gate: FAILED =="
        printf '  %s\n' "${failed[@]}"
        exit 1
    fi
    echo "== live gate: passed (normal and secure) =="
    ;;
up)
    require_free
    set +e
    (set -e; do_up)
    rc=$?
    set -e
    if (( rc != 0 )); then
        do_down
        exit "$rc"
    fi
    echo "Run: scripts/live-sandbox.sh test"
    ;;
test)
    shift
    do_test "$@"
    ;;
down)
    do_down
    ;;
*)
    sed -n '7,40p' "$0"
    exit 2
    ;;
esac
