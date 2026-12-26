#!/bin/sh
# supervise-prompt-route.test.sh -- checks the supervise skill's route for a
# worker blocked on a permission prompt (#342).
#
# A prompt can end by itself, refused after its time limit, with the worker
# going on. So the supervisor tells the maintainer what it asks and watches
# again with --wait-blocked, and only a prompt still waiting after that is
# reported as a stuck worker or ends a loop. What that watch returns is
# tested in supervise.test.sh. Reads only files in this checkout.
#
# Usage: sh tests/supervise-prompt-route.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
dir="$root/plugins/mp-ported-skills/skills/supervise"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}
# has_in <text> <fixed string> -- yes or no
has_in() { if printf '%s\n' "$1" | grep -qF -- "$2"; then echo yes; else echo no; fi; }
# lineno <file> <fixed string>: the first line number holding the string.
lineno() { grep -nF -- "$2" "$dir/$1" | head -n 1 | cut -d: -f1; }
before() { # <a> <b> -- yes when both are set and a < b
    if [ -n "$1" ] && [ -n "$2" ] && [ "$1" -lt "$2" ]; then echo yes; else echo no; fi
}

# The route in report-states.md: from its own item to the next one.
route=$(awk '/^- \*\*`blocked permission prompt`\*\*:/ { on = 1; print; next } /^- / { on = 0 } on' "$dir/report-states.md")
check "report-states has a route for the prompt" yes "$(has_in "$route" "blocked permission prompt")"
check "it says an unanswered prompt is refused and the worker goes on" yes \
    "$(has_in "$route" "after 120 seconds, \`the permission prompt timed out, or none was shown\`, and the worker goes on")"
check "it tells the maintainer what the prompt asks" yes \
    "$(has_in "$route" "Tell the maintainer at once what the prompt asks (the \`needs\` line")"
check "it watches again with --wait-blocked" yes \
    "$(has_in "$route" "run the same watch again, in the background, with the same options and \`--wait-blocked\` added")"
check "a second prompt goes to the maintainer too" yes \
    "$(has_in "$route" "with no \`note still blocked\` line is a second prompt")"
check "so does one with another needs line than the one reported" yes \
    "$(has_in "$route" "whose \`needs\` line is not the one you told the maintainer")"
check "a watch that timed out on it is no second prompt" yes \
    "$(has_in "$route" "or from a watch that exited 124, is still waiting")"
check "claude agents, not state.json, says whether it still waits" yes \
    "$(has_in "$route" "Whether a prompt still waits is what \`claude agents\` says, which the watch reads, never the job's \`state.json\`")"
check "one still waiting is reported as stuck, after the route" yes \
    "$(before "$(lineno report-states.md '- **`blocked permission prompt`**:')" "$(lineno report-states.md '- **`blocked permission prompt`** still waiting after that second watch')")"

# The limit the text gives is the script's default, and past the prompt's own.
limit=$(sed -n 's/^PROMPT_LIMIT=//p' "$dir/scripts/watch.sh")
check "the text's limit is watch.sh's default" yes \
    "$(has_in "$route" "held the transcript still for $limit seconds (\`--prompt-limit\`), past the 120")"
check "the limit is past the prompt's own" yes "$( [ "${limit:-0}" -gt 120 ] && echo yes || echo no)"

# A capture's watch and a zone capture's come back to their own step.
for f in SKILL.md zone-capture.md; do
    check "$f: the capture's route comes before Any other state" yes \
        "$(before "$(lineno "$f" '   - **`blocked permission prompt`**: ')" "$(lineno "$f" '   - **Any other state**: ')")"
    check "$f: its second watch comes back to the step" yes \
        "$(has_in "$(grep -F -- '   - **`blocked permission prompt`**: ' "$dir/$f")" "and comes back to this step")"
done

# The loop ends only on a prompt still waiting.
ends=$(grep -F -- 'Any other outcome ends the loop at that ticket' "$dir/loop.md")
check "loop: ends on a prompt still waiting after the second watch" yes \
    "$(has_in "$ends" "a permission prompt still waiting after the second watch")"
check "loop: one answered or timed out ends nothing" yes \
    "$(has_in "$ends" "one that was answered, or timed out and was refused, ends nothing")"

echo "supervise-prompt-route: $pass passed, $fail failed"
[ "$fail" = 0 ]
