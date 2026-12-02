#!/bin/sh
# supervise-commit-only-routes.test.sh -- checks the supervise and
# capturing texts that route a worker that commits only (#278,
# docs/adr/0009).
#
# A worker's turn and its capture now end `done` with the work committed
# and unpushed, and no `Waiting on:` line for the push or the close. So
# Capture's step 3 sends a `done` whose branch is ahead of its upstream to
# Push on approval, and the report names the findings file. Push on
# approval closes the ticket after its push when the capture wrote the
# close to the findings file, not only when a `needs` line named it. The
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

# Capture's step 3: a `done` capture with the branch ahead goes to Push on
# approval, in either repo; with both even, to the Report step.
done_route=$(line "$skill" "   - **\`done\`**")
check "capture done: reads the Project's branch" yes \
    "$(has_in "$done_route" 'git -C "<project folder>" status -sb')"
check "capture done: reads the Distribution repo's branch" yes \
    "$(has_in "$done_route" 'git -C "<distribution repo>" status -sb')"
check "capture done: ahead goes to Push on approval" yes \
    "$(has_in "$done_route" 'read `${CLAUDE_SKILL_DIR}/push-on-approval.md` and follow it')"
check "capture done: even goes to the Report step" yes \
    "$(has_in "$done_route" "With both even, the Report step for \`done\`")"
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
    "$(has "$poa" "2. With a Distribution repo, when the ticket's close waits, hold")"
check "push on approval: the Distribution close reads it" yes \
    "$(has "$poa" "and the ticket's close waits, close the ticket:")"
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

# Zone capture: a landed ticket's `done` with commits ahead goes to Push
# on approval too (Capture routes), since no continuation will push it;
# step 5 reads a branch still ahead as a declined or failed push.
zdone=$(line "$zone" "   - **\`done\`**")
check "zone capture done: landed and ahead goes to Push on approval" yes \
    "$(has_in "$zdone" 'read `${CLAUDE_SKILL_DIR}/push-on-approval.md` and follow it')"
check "zone capture done: reads the Distribution repo's branch" yes \
    "$(has_in "$zdone" 'git -C "<distribution repo>" status -sb')"
check "zone capture: landed means nothing left, pushed or not" yes \
    "$(has "$zone" "when nothing is left on it for an agent, pushed or not")"
check "zone capture step 5: ahead is a declined or failed push" yes \
    "$(has "$zone" "still shows the branch ahead of its upstream, Push on approval was declined or failed")"

# The loop goes on only when the ticket is closed or ready-for-human, since
# a worker closes nothing.
check "loop: the ticket is closed or ready-for-human" yes \
    "$(has "$loop" "its ticket, unless parked, is closed or labelled \`ready-for-human\`")"

# The close job is read from this worker's own lines only.
check "push on approval: the close job is this worker's" yes \
    "$(has_in "$waits" 'startswith($id)')"

# An unattended capture's link job keeps <new ticket id> for the review
# and proposes no place, which is #124's.
link=$(line "$capturing" "On \`ungranted\`, link nothing and leave the order alone")
check "capturing: the link keeps its placeholder" yes \
    "$(has_in "$link" "\`<new ticket id>\` left as written")"
check "capturing: no proposed place in the link's note" no \
    "$(has_in "$link" "the proposed place with its reason")"
check "capturing: the report proposes no place" no \
    "$(has "$capturing" "unattended, the proposed place and its reason")"

printf 'supervise-commit-only-routes: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
