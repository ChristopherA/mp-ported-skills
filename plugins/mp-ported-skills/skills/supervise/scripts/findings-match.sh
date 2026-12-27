#!/bin/sh
# findings-match.sh -- how the supervise scripts read a line of capturing's
# findings file (mp-capture-findings, findings.sh): jq definitions to put
# before a filter, for review.sh and record.sh to source (#280), and
# findings_waiting, for launch.sh (#330). review.sh and record.sh
# must agree on which worker wrote a line and which ticket a held close
# names: review.sh lists the close for the loop-end review, and record.sh
# marks the run record `held for review` from the same line.
#
# findings_defs holds:
#   findings_of_worker($id)  a line whose session starts with $id, a worker
#                            id as `claude agents` gives it (the session id
#                            or its first characters)
#   findings_close_of        a job `gh issue close N`, alone or with
#                            `--reason R` or `-r R` after it (N and R quoted
#                            or not): N, as a string; otherwise null, as for
#                            a command that does more than that close (#345).
#                            R is not kept: close.sh closes with no reason
#   findings_live_check_of   a job `... live-check.sh ... --apply ... N`: N;
#                            otherwise null
#
# findings_waiting FILE POSTED TICKET prints the sessions whose comments for
# TICKET, an issue number, still wait in FILE, for launch.sh to name in a
# worker's prompt (#330): `a, b`, in file order, each once, `null` for a
# line with no session, or nothing. A comment is settled by a line of the
# post record POSTED, an issue-comment on TICKET under the id of the worker
# that wrote it, or by a `dropped` line in FILE for that worker and ticket,
# which the review writes for one it left out. Neither says which of a
# worker's comments it settles, so a worker with more comments than
# settlements is named. A post recorded with no URL settles nothing. Fails
# when FILE holds a line that is not JSON. Needs records.sh sourced first.
#
# Usage:
#   . "$(dirname -- "$0")/findings-match.sh"
#   jq "$findings_defs"'<filter>'
#   sessions=$(findings_waiting FILE POSTED TICKET)

findings_defs='
def findings_of_worker($id): (.session // "") | startswith($id);
def findings_close_of:
    first((.command // "") | capture("^gh issue close [\\x27\\x22]?(?<n>[^\\s\\x27\\x22;&|<>(){},$`\\\\]+)[\\x27\\x22]?( +(--reason|-r)[ =]+([A-Za-z][A-Za-z_-]*|\\x27[A-Za-z _-]+\\x27|\\x22[A-Za-z _-]+\\x22))?$") | .n) // null;
def findings_live_check_of:
    first((.command // "") | capture("live-check\\.sh( .*)? --apply( .*)? \\x27?(?<n>[^ \\x27]+)\\x27?$") | .n) // null;
'

findings_waiting() {
    [ -f "$1" ] || return 0
    findings_posted=""
    if [ -f "$2" ]; then
        findings_posted=$(while IFS= read -r findings_line; do
            records_posted_read "$findings_line"
            [ "$records_posted_action" = issue-comment ] || continue
            case $records_posted_url in
                (*"/issues/$3" | *"/issues/$3#"*) printf '%s\n' "$records_posted_id" ;;
            esac
        done <"$2")
    fi
    jq -rs --arg n "$3" --arg posted "$findings_posted" "$findings_defs"'
        ([$posted | split("\n")[] | select(. != "")]
         + [.[] | select(.kind == "dropped" and (.ticket | tostring) == $n) | .session // empty]) as $settled
        | [to_entries[] | .value + {index: .key} | select(.kind == "comment" and (.ticket | tostring) == $n)]
        | group_by(.session) | sort_by(.[0].index)
        | map(. as $mine | select(length > ([$settled[] as $id | select($mine[0] | findings_of_worker($id))] | length))
              | .[0].session // "null")
        | join(", ")' "$1" 2>/dev/null
}
