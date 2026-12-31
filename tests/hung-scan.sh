#!/bin/sh
# hung-scan.sh -- the time-limit checks both deny hooks share (#325).
# Sourced by tests/deny-shared-actions.test.sh and
# tests/deny-worker-grant-edits.test.sh, which set root, hooks, entry and
# hook_cmd and define check.
#
# hung_scan_checks REASON DENIED CWD [CONFIG_DIR] checks the hook with a
# scan that never ends, which it must refuse with REASON, and with a limit
# that cannot be set, where it must still refuse DENIED. Claude Code runs
# the command when a hook passes its timeout, so each run is held to the
# hook's own timeout, and a hook with no limit prints nothing here. The
# scan's awk is a fake that never returns and ignores SIGTERM.

. "$root/plugins/mp-ported-skills/skills/supervise/scripts/agents.sh"

# hung_run <bin> <attended> <mode> <command>: the hook's output within its
# timeout, with <bin> first on PATH.
hung_run() {
    : >"$HANG_PIDS"
    jq -cn --arg mode "$3" --arg cmd "$4" --arg cwd "$hung_cwd" \
        '{hook_event_name:"PreToolUse",session_id:"s1",permission_mode:$mode,tool_name:"Bash",tool_input:{command:$cmd},cwd:$cwd}' |
        (export PATH="$1:$PATH" CLAUDE_CODE_SESSION_ATTENDED="$2" CLAUDE_CONFIG_DIR="$hung_cfg"
            hash -r
            hung_limited "$(jq -r "$entry | .hooks[0].timeout" "$hooks")" "$hang/out" "$hang/err" sh -c "$hook_cmd")
    command cat "$hang/out"
}

# hung_limited: agents_limited on the real perl, so a fake perl on PATH
# reaches the hook alone.
hung_limited() {
    (perl() { "$hung_perl" "$@"; }; agents_limited "$@")
}

# hung_left: the fake awks still running, which it then ends.
hung_left() {
    while read -r p; do
        if kill -0 "$p" 2>/dev/null; then echo "$p"; kill -KILL "$p"; fi
    done <"$HANG_PIDS"
}

hung_field() { printf '%s' "$out" | jq -r ".hookSpecificOutput.$1 // empty"; }

hung_scan_checks() {
    hung_reason=$1 hung_denied=$2 hung_cwd=$3 hung_cfg=${4:-}
    hung_perl=$(command -v perl)
    hang=$(mktemp -d)
    export HANG_PIDS="$hang/pids"
    mkdir "$hang/awk" "$hang/perl" "$hang/mktemp"
    cat >"$hang/awk/awk" <<'FAKE'
#!/bin/sh
trap '' TERM
echo $$ >>"$HANG_PIDS"
while :; do sleep 1; done
FAKE
    printf '#!/bin/sh\nexit 126\n' >"$hang/perl/perl"
    printf '#!/bin/sh\nexit 1\n' >"$hang/mktemp/mktemp"
    chmod +x "$hang"/*/*
    for f in awk perl mktemp; do
        check "the fake $f is found" "$hang/$f/$f" "$(PATH="$hang/$f:$PATH"; command -v "$f")"
    done

    out=$(hung_run "$hang/awk" 0 auto 'echo hi')
    check "a scan that never ends: deny" "deny" "$(hung_field permissionDecision)"
    check "a scan that never ends: the reason names the time, not an action" "$hung_reason" "$(hung_field permissionDecisionReason)"
    check "a scan that never ends: the scan did start" "yes" "$([ -s "$HANG_PIDS" ] && echo yes)"
    check "a scan that never ends: none of it is left running" "" "$(hung_left)"
    check "a scan that never ends, attended: allowed" "" "$(hung_run "$hang/awk" 1 auto 'echo hi')"
    check "attended: no scan starts" "" "$(command cat "$HANG_PIDS")"
    check "a scan that never ends, not auto mode: allowed" "" "$(hung_run "$hang/awk" 0 default 'echo hi')"
    check "not auto mode: no scan starts" "" "$(command cat "$HANG_PIDS")"

    # A limit that cannot be set leaves the scan to run without one: the
    # command is still read, never passed unread.
    for f in perl mktemp; do
        out=$(hung_run "$hang/$f" 0 auto "$hung_denied")
        check "no limit ($f fails): a refused command is still refused" "deny" "$(hung_field permissionDecision)"
        check "no limit ($f fails): a harmless command is allowed" "" "$(hung_run "$hang/$f" 0 auto 'echo hi')"
    done
    command rm -rf "$hang"
    unset HANG_PIDS
}

# hung_long [<lines>]: that many lines of harmless commands, 800 by default.
hung_long() {
    i=0
    while [ "$i" -lt "${1:-800}" ]; do echo "echo line $i of a long harmless command"; i=$((i + 1)); done
}
