#!/bin/sh
# findings-match.sh -- how the supervise scripts read a line of capturing's
# findings file (mp-capture-findings, findings.sh), as jq definitions to put
# before a filter, for review.sh and record.sh to source (#280). The two
# must agree on which worker wrote a line and which ticket a held close
# names: review.sh lists the close for the loop-end review, and record.sh
# marks the run record `held for review` from the same line.
#
# findings_defs holds:
#   findings_of_worker($id)  a line whose session starts with $id, a worker
#                            id as `claude agents` gives it (the session id
#                            or its first characters)
#   findings_close_of        a job `gh issue close N` (N quoted or not): N,
#                            as a string; otherwise null
#   findings_live_check_of   a job `... live-check.sh ... --apply ... N`: N;
#                            otherwise null
#
# Usage:
#   . "$(dirname -- "$0")/findings-match.sh"
#   jq "$findings_defs"'<filter>'

findings_defs='
def findings_of_worker($id): (.session // "") | startswith($id);
def findings_close_of:
    first((.command // "") | capture("^gh issue close \\x27?(?<n>[^ \\x27]+)\\x27?$") | .n) // null;
def findings_live_check_of:
    first((.command // "") | capture("live-check\\.sh( .*)? --apply( .*)? \\x27?(?<n>[^ \\x27]+)\\x27?$") | .n) // null;
'
