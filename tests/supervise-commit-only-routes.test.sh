#!/bin/sh
# supervise-commit-only-routes.test.sh -- checks the supervise and
# capturing texts that route a worker that commits only (#278,
# docs/adr/0009).
#
# A worker's turn and its capture now end `done` with the work committed
# and unpushed, and no `Waiting on:` line for the push or the close. So
# Capture's step 3 holds a `done` run's work for the loop-end review
# (#279), and the report names the findings file. Push on approval, run
# from the review, closes the ticket after its push when the capture wrote
# the close to the findings file, not only when a `needs` line named it. The
# texts that said a worker pushes or closes under a grant say it no
# longer does, and an unattended capture's link job keeps its placeholder
# and proposes no place. Reads only files in this checkout.
#
# Usage: sh tests/supervise-commit-only-routes.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
skills="$root/plugins/mp-ported-skills/skills"
dir="$skills/supervise"
skill="$dir/SKILL.md"
poa="$dir/push-on-approval.md"
loop="$dir/loop.md"
zone="$dir/zone-capture.md"
close="$dir/scripts/close.sh"
capturing="$skills/capturing/SKILL.md"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}
# line <file> <fixed string>: the first line holding the string.
line() { grep -F -- "$2" "$1" | head -n 1; }
# has_in <text> <fixed string> -- yes or no
has_in() { if printf '%s\n' "$1" | grep -qF -- "$2"; then echo yes; else echo no; fi; }
# has <file> <fixed string> -- yes or no
has() { if grep -qF -- "$2" "$1"; then echo yes; else echo no; fi; }

# Capture's step 3: a `done` capture's work is held for the review at the
# run's end (#279): nothing is pushed now, and the Report step ends it.
done_route=$(line "$skill" "   - **\`done\`**")
check "capture done: held for the review" yes \
    "$(has_in "$done_route" 'wait for the review when the run ends (read `${CLAUDE_SKILL_DIR}/review.md` then)')"
check "capture done: pushes nothing now" yes \
    "$(has_in "$done_route" "Push nothing, close nothing and post nothing now")"
check "capture done: no Push on approval" no \
    "$(has_in "$done_route" 'push-on-approval.md')"
check "capture done: the Report step" yes \
    "$(has_in "$done_route" "the Report step for \`done\`, with no second capture")"
check "capture done: no longer needs nothing waiting on a push" no \
    "$(has "$skill" "with nothing waiting on a push")"

# Capture's step 4 names the findings file for the loop-end review.
check "capture report: names the findings file" yes \
    "$(has "$skill" 'capturing/scripts/findings.sh" --dir "<project folder>" path')"

# Push on approval: the close waits when the capture wrote it to the
# findings file, and every close step reads that.
waits=$(line "$poa" "**The ticket's close waits**")
check "push on approval: defines the close that waits" yes \
    "$(has_in "$waits" 'as a `job` with command `gh issue close <N>`')"
check "push on approval: reads the findings file" yes \
    "$(has_in "$waits" 'capturing/scripts/findings.sh" --dir "<project folder>" path')"
check "push on approval: the hold reads it" yes \
    "$(has "$poa" "2. With a Distribution repo, for each ticket whose close waits and was approved in the review, hold #N first, after the answer and before the push")"
check "push on approval: nothing is held before the review's question (#279)" yes \
    "$(has "$poa" "Nothing is held before the review's question, since nothing is posted before it is answered (#279)")"
check "push on approval: the Distribution close reads it" yes \
    "$(has "$poa" "and the ticket's close waits and was approved, close the ticket")"
check "push on approval: the Project close reads it" yes \
    "$(has "$poa" "When the push landed (its \`pushed\` line) and the ticket's close waits, close")"
check "push on approval: no worker's granted push" no \
    "$(has "$poa" "as a worker whose granted push was refused does")"
check "push on approval: no close under an issue-close grant" no \
    "$(has "$poa" "even under an \`issue-close\` grant")"

# The other texts no longer say a worker pushes or closes under a grant.
check "close.sh: no worker naming its close" no \
    "$(has "$close" "The worker ends on")"
check "close.sh: no worker's granted push" no \
    "$(has "$close" "a worker whose granted push was refused")"
check "loop: no worker's own push" no \
    "$(has "$loop" "by the worker's own push under a standing grant")"

# Zone capture: a landed ticket's `done` is held for the review, as
# Capture's is; step 5 launches no continuation and holds its commits.
zdone=$(line "$zone" "   - **\`done\`**")
check "zone capture done: landed work is held for the review" yes \
    "$(has_in "$zdone" 'Work that has landed is held for the review when the run ends (read `${CLAUDE_SKILL_DIR}/review.md` then)')"
check "zone capture done: pushes nothing now" yes \
    "$(has_in "$zdone" "push nothing now")"
check "zone capture: landed means nothing left, pushed or not" yes \
    "$(has "$zone" "when nothing is left on it for an agent, pushed or not")"
check "zone capture step 5: landed commits are held" yes \
    "$(has "$zone" "its commits are held for the review, with the Project's HEAD now as the ticket's \`<end>\`")"

# The loop goes on over held work, and reads a ticket whose close waits as
# held, so it neither builds it again nor waits on it (#279).
check "loop: work held, not landed" yes \
    "$(has "$loop" "its work is settled and held (#279)")"
check "loop: a held ticket is one whose capture wrote its close" yes \
    "$(has "$loop" "The ticket is **held** when its capture wrote its close")"
check "loop: no closed-or-ready-for-human condition" no \
    "$(has "$loop" "its ticket, unless parked, is closed or labelled \`ready-for-human\`")"

# The close job is read from this worker's own lines only.
check "push on approval: the close job is this worker's" yes \
    "$(has_in "$waits" 'startswith($id)')"

# An unattended capture's link job keeps <new ticket id> for the review
# and proposes no place, which is #124's.
link=$(line "$capturing" "On \`ungranted\`, link nothing and leave the order alone")
check "capturing: the link keeps its placeholder" yes \
    "$(has_in "$link" "\`<new ticket id>\` left as written")"
check "capturing: the link's note carries the whole title" yes \
    "$(has_in "$link" "its note carries the drafted ticket's whole title, exactly as written in the ticket entry")"
check "capturing: no proposed place in the link's note" no \
    "$(has_in "$link" "the proposed place with its reason")"
check "capturing: the report proposes no place" no \
    "$(has "$capturing" "unattended, the proposed place and its reason")"

printf 'supervise-commit-only-routes: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
