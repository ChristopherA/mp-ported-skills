#!/bin/sh
# scan-limit.sh -- run a PreToolUse hook's scan within a time limit, for
# deny-shared-actions.sh and deny-worker-grant-edits.sh to source (#325).
#
# Claude Code runs the tool call when a hook passes its `timeout` in
# hooks.json (seen on 2.1.358, docs/adr/0004), so a scan that never ends
# would turn its hook off. Each hook therefore runs itself again, with
# --scan as its first argument, under agents.sh's agents_limited, which
# sends SIGKILL to the scan's whole process group once the limit passes,
# and then refuses the call itself. The limit is under the hook's timeout
# by the time it takes to start, stop the scan and print the refusal.
#
# Usage, with the payload on stdin:
#   . "$(dirname -- "$0")/scan-limit.sh"
#   printf '%s' "$input" | scan_limit <seconds> "$0" [<arg>...]
#
# scan_limit prints what the scan printed and returns its exit status, or
# prints nothing and returns 124 when the scan ran past the limit. It
# returns 125, with nothing run, when no limit can be set (no perl, or no
# temporary file); the hook then scans without one, as it did before #325.

. "$(dirname -- "$0")/../skills/supervise/scripts/agents.sh"

scan_limit() {
    scan_limit_secs=$1
    scan_limit_hook=$2
    shift 2
    command -v perl >/dev/null 2>&1 || return 125
    scan_limit_out=$(mktemp) || return 125
    agents_limited "$scan_limit_secs" "$scan_limit_out" /dev/null sh "$scan_limit_hook" --scan "$@"
    scan_limit_rc=$?
    [ "$scan_limit_rc" -eq 124 ] || cat "$scan_limit_out"
    rm -f "$scan_limit_out"
    return "$scan_limit_rc"
}
