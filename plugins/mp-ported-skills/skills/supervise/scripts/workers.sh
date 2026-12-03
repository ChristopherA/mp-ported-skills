#!/bin/sh
# workers.sh -- after a zone-captured worker's finish.sh, whether its ticket
# gets another worker (#281).
#
# A ticket continues while each of its workers adds commits, up to four
# workers. Reads the ticket's run records, the newest being the one the
# worker's finish.sh just posted, as resuming's state.sh reads them for a
# later session's continue: line (run_workers in run-start.sh, shared with
# it), and prints one line:
#   continue: worker W of 4   the last worker added commits and fewer than
#                             four ran: launch worker W
#   stalled: worker W added no commits
#                             the ticket's run ends as stalled
#   capped: 4 workers ran, the most a ticket gets
#                             the ticket's run ends; no fifth worker
# A worker added commits when its record counts more commits since the
# run's start, the Distribution repo's included, than the record before it
# (on Local Markdown, more than one more: finish.sh's commit of the record
# before it is counted too).
# The workers are the newest supervised run records on the ticket with the
# newest one's start, back to a hand run's record or another start.
#
# On GitHub the records are the issue's comments, read in DIR; on a Local
# Markdown tracker (`<feature-slug>#<NN>`, #235) the ticket file's comment
# blocks. Writes nothing.
#
# Usage: workers.sh --dir DIR --ticket N
# Exits 0 with a line above, 1 on an error: a failed read, or no supervised
# run record with a start as the newest run record on the ticket.

set -u

here="$(cd "$(dirname "$0")" && pwd)"
. "$here/tracker.sh"
. "$here/ticket.sh"
. "$here/run-start.sh"

DIR="" TICKET=""
need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --dir) need_value "$@"; DIR="$2"; shift 2 ;;
        --ticket) need_value "$@"; TICKET="${2#\#}"; shift 2 ;;
        --help)
            printf 'Usage: workers.sh --dir DIR --ticket N\n'
            printf 'Prints "continue: worker W of %s", "stalled: worker W added no commits"\n' "$RUN_WORKERS_MAX"
            printf 'or "capped: W workers ran, the most a ticket gets".\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$TICKET" ] || fail "--ticket is required"
[ -n "$DIR" ] || fail "--dir is required"
[ -d "$DIR" ] || fail "not a directory: $DIR"
kind=$(ticket_kind "$TICKET") || fail "not a ticket id: $TICKET"
ref=$(ticket_ref "$TICKET")

if [ "$kind" = local ]; then
    top=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) || fail "$DIR is not a git checkout"
    file=$(ticket_file "$top" "$TICKET") || fail "$file in $top"
    comments=$(ticket_comments "$top/$file" | jq -cs 'map({body: .})' 2>/dev/null) ||
        fail "the comments on $ref could not be read"
else
    comments=$(cd "$DIR" && gh api "repos/{owner}/{repo}/issues/$TICKET/comments?per_page=100" --paginate 2>/dev/null </dev/null) &&
        comments=$(printf '%s' "$comments" | jq -cs 'add // []' 2>/dev/null) ||
        fail "the comments on $ref could not be read"
fi

verdict=$(run_workers "$TICKET" "$comments") ||
    fail "no supervised run record with a start is the newest run record on $ref"
w=${verdict#* }
case $verdict in
    (capped*) echo "capped: $w workers ran, the most a ticket gets" ;;
    (stalled*) echo "stalled: worker $w added no commits" ;;
    (*) echo "continue: worker $((w + 1)) of $RUN_WORKERS_MAX" ;;
esac
