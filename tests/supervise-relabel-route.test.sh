#!/bin/sh
# supervise-relabel-route.test.sh -- checks the supervise skill's route for
# a worker that pushed its ticket and then waits on relabelling it
# ready-for-human (#204).
#
# No grant covers that relabel, so the build's turn ends on `Waiting on: gh
# issue edit N --add-label ready-for-human ...`. The work is settled, and
# the capture's live-check step already takes the relabel and the reorder
# on one question, so the Report step sends the capture rather than leaving
# the worker running. This checks that route in SKILL.md, that a capture
# waiting on the live check, a push or a post carries each to the loop-end
# review in SKILL.md and zone-capture.md (#279), that routine-answers.md
# leaves the block to the Report step, and that loop.md holds a ticket whose
# capture wrote its live check. Reads only files in this checkout.
#
# Usage: sh tests/supervise-relabel-route.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
dir="$root/plugins/mp-ported-skills/skills/supervise"
skill="$dir/SKILL.md"
zone="$dir/zone-capture.md"
loop="$dir/loop.md"
routine="$dir/routine-answers.md"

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

# The Report step routes the post-push relabel to the capture.
head_relabel="**\`blocked input needed\`** whose \`needs\` line relabels the worker's own ticket to \`ready-for-human\`"
report=$(line "$skill" "- $head_relabel")
check "the Report step has the relabel route" yes "$(has_in "$report" "$head_relabel")"
check "the route holds only when the work is pushed" yes \
    "$(has_in "$report" "shows the branch even with its upstream")"
check "the route sends the capture" yes "$(has_in "$report" "Send the capture (Capture, below)")"
check "the route asks the maintainer nothing first" yes \
    "$(has_in "$report" "ask the maintainer nothing first")"
check "the capture's live check takes the relabel and the move" yes \
    "$(has_in "$report" "its live-check step runs \`live-check.sh\`, which takes the relabel and the move")"
check "the live check is one question" yes \
    "$(has_in "$report" "which Capture's step 3 puts to the maintainer as one question")"
check "the route checks a Distribution repo too" yes \
    "$(has_in "$report" "with a Distribution repo, that repo's too")"
check "a capture that ends done leaves no shipped ticket ready-for-agent" yes \
    "$(has_in "$report" "When the capture then returns \`done\` with the ticket still labelled \`ready-for-agent\`")"
check "a branch still ahead is reported as other states are" yes \
    "$(has_in "$report" "A branch ahead of its upstream")"
report_line=$(grep -nF -- "- $head_relabel" "$skill" | cut -d: -f1)
other_line=$(grep -nF -- '- **Any other state** (`moved`' "$skill" | cut -d: -f1)
check "the route comes before Any other state" yes \
    "$([ -n "$report_line" ] && [ -n "$other_line" ] && [ "$report_line" -lt "$other_line" ] && echo yes || echo no)"

# Capture's When list names the block.
when=$(line "$skill" "- **When:**")
check "Capture runs after the relabel block" yes \
    "$(has_in "$when" "the post-push \`ready-for-human\` relabel of the worker's own ticket")"

# From #279, a capture waiting on a push, a post or the live check, from a
# worker launched before #278, is settled: one bullet carries every command
# its message names to the loop-end review, since the needs line holds only
# the last Waiting on line, and nothing is pushed, posted or relabelled
# before the review asks.
waits=$(line "$skill" "   - **\`blocked input needed\`** on a \`git push\`, a \`gh issue comment\` or \`gh issue create\`, or \`live-check.sh --apply N\`")
check "Capture has one route for a push, a post and the live check" yes \
    "$(has_in "$waits" "from a worker launched before #278")"
check "Capture's route carries every named command to the review" yes \
    "$(has_in "$waits" "Carry every command its message names (the \`needs\` line holds only the last \`Waiting on:\` line) to the review as a job")"
check "Capture's route goes on as for done" yes "$(has_in "$waits" "go on as for \`done\`")"
check "Capture's route runs live-check.sh from this plugin" yes \
    "$(has_in "$waits" "A \`live-check.sh\` command runs from this plugin with \`--dir \"<project folder>\"\`")"
check "Capture has no separate live-check route" no \
    "$(has_in "$(line "$skill" "   - **\`blocked input needed\`** on \`live-check.sh --apply N\`")" "live-check")"
zwaits=$(line "$zone" "   - **\`blocked input needed\`** on a \`git push\`, a \`gh issue comment\` or \`gh issue create\`, or \`live-check.sh --apply N\`")
check "the zone capture carries every named command to the review" yes \
    "$(has_in "$zwaits" "carry every command the capture's message names to the review as a job waiting on the maintainer")"
check "the zone capture reads a live check as landed work" yes \
    "$(has_in "$zwaits" "A capture that names \`live-check.sh --apply N\` has landed the work.")"

# Routine answers' not-routine exit leaves a settled route to the Report step.
exit2=$(line "$routine" "- **Exit 2**")
check "a not-routine block goes on by the Report step" yes \
    "$(has_in "$exit2" "Go on by the items of \`SKILL.md\`'s Report step")"
check "claude attach only for a block reported to the maintainer" yes \
    "$(has_in "$exit2" "for one they report to the maintainer, add \`claude attach ID\`")"

# loop.md holds a ticket whose capture wrote its close or its live check,
# so the next ticket neither rebuilds it nor waits on it (#279).
held=$(line "$loop" "The ticket is **held** when")
check "loop holds a ticket whose capture wrote its live check" yes \
    "$(has_in "$held" "its capture wrote its close (\`gh issue close N\`) or its \`live-check.sh --apply N\` to the findings file")"
check "loop holds a pre-#278 worker's named wait too" yes \
    "$(has_in "$held" "named one on a \`Waiting on:\` line")"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
