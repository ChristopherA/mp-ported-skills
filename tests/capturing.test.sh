#!/bin/sh
# capturing.test.sh -- checks the capturing skill's text against what it
# depends on (#108).
#
# Capturing's first next step is read from resuming's state.sh, not reasoned
# out, so the two cannot disagree: this checks that the path capturing names
# resolves to the script from capturing's own folder, and that both skills
# carry the rule, and the use of what the step unblocks, in the same words.
# It also checks that move 1 reads a ticket's parent before moving the
# in-motion label, so an in-motion parent keeps it, and that a ticket the
# sweep files under a parent gets its blockers and a place in the parent's
# order (#124), and where move 3 puts a new rule (#350). What state.sh prints in
# that state is checked in tests/resuming.test.sh. Reads only files in this
# checkout.
#
# Usage: sh tests/capturing.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
skills="$root/plugins/mp-ported-skills/skills"
capturing="$skills/capturing/SKILL.md"
resuming="$skills/resuming/SKILL.md"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}
contains() { # <file> <fixed string> -- yes or no
    if grep -qF -- "$2" "$1"; then echo yes; else echo no; fi
}

# The state.sh call, with CLAUDE_SKILL_DIR as capturing's folder.
call='sh "${CLAUDE_SKILL_DIR}/../resuming/scripts/state.sh" </dev/null'
check "capturing calls state.sh" yes "$(contains "$capturing" "$call")"
# The path as the text quotes it, resolved from capturing's folder.
quoted=$(printf '%s' "$call" | sed -n 's/^sh "${CLAUDE_SKILL_DIR}\/\([^"]*\)".*/\1/p')
if [ -n "$quoted" ] && [ -f "$skills/capturing/$quoted" ]; then found=yes; else found=no; fi
check "the path resolves from capturing's folder" yes "$found"

# The rule both skills state, word for word.
rule="capturing's one first next step is the in-motion ticket \`state.sh\`'s \`next:\` line names, or that ticket's next child when the line names one; otherwise the ticket on its \`2 /implement\` line, in \`next:\` or \`runner-up:\`. When the line names every open child of that ticket blocked, the step is the blockers it names."
check "capturing states the shared rule" yes "$(contains "$capturing" "$rule")"
check "resuming states the shared rule" yes "$(contains "$resuming" "$rule")"
# What the step unblocks reaches the reason in both, in the same words (#123).
unblocks="When the step's ticket is the last open blocker of a High ticket, \`state.sh\`'s \`next unblocks:\` or \`runner-up unblocks:\` line names it with \`(High)\`; say in the reason that the step unblocks it."
check "capturing names what the step unblocks" yes "$(contains "$capturing" "$unblocks")"
check "resuming names what the step unblocks" yes "$(contains "$resuming" "$unblocks")"

# Move 1 reads the parent before moving the label.
check "move 1 reads the ticket's parent" yes \
    "$(contains "$capturing" "gh api 'repos/{owner}/{repo}/issues/N/parent'")"
check "an in-motion parent keeps its label" yes \
    "$(contains "$capturing" "When the parent is labelled \`in-motion\`, change no label")"

# A ticket the session deferred is parked, not labelled in-motion (#201).
check "a deferred ticket is not labelled in-motion" yes \
    "$(contains "$capturing" "When this session deferred the ticket")"
check "a deferred ticket is offered parked with a trigger comment" yes \
    "$(contains "$capturing" "offer \`parked\` with a trigger comment in one AskUserQuestion")"
check "unattended, the park goes to the findings file" yes \
    "$(contains "$capturing" "Unattended, write the park to the findings file")"
check "a ticket left mid-work still gets in-motion" yes \
    "$(contains "$capturing" "A ticket left mid-work, not deferred, takes the route below")"

# A ticket filed under a parent: blockers from what the session reasoned,
# a placement asked with the filing, and no reorder unattended (#124).
check "the new-ticket routes point at placing" yes \
    "$(contains "$capturing" "placed per **A new ticket under a parent**")"
check "an ordering reasoned in prose becomes a Blocked by line" yes \
    "$(contains "$capturing" "\"land #N first\" becomes \`Blocked by: #N\`")"
check "the placement is asked in the filing's question" yes \
    "$(contains "$capturing" "in the same AskUserQuestion that confirms the filing")"
check "a yes applies the placement through the priority API" yes \
    "$(contains "$capturing" "sub_issues/priority")"

# Unattended, a drafted ticket is needs-triage, and it, its link and its
# placement go to the findings file, posting nothing (#162, #278).
check "unattended drafts its ticket needs-triage" yes \
    "$(contains "$capturing" "labelled \`needs-triage\` whichever route it came from")"
check "unattended checks the sub-issue action" yes \
    "$(contains "$capturing" 'before-clear.sh" --action sub-issue </dev/null')"
check "the link is a job in the findings file" yes \
    "$(contains "$capturing" "issues/<parent>/sub_issues' -F sub_issue_id=<new ticket id>")"
check "ungranted links nothing and leaves the order alone" yes \
    "$(contains "$capturing" "On \`ungranted\`, link nothing and leave the order alone")"
check "unattended never files a ticket with gh" no \
    "$(contains "$capturing" "File it with a plain \`gh issue create\`")"

# A ticket left open for a live check is relabelled and moved after its
# parent's ready-for-agent children in one step, gated like the relabel, and
# the supervisor runs it on approval (#194). What the script does is checked
# in tests/capturing-live-check.test.sh.
live='sh "${CLAUDE_SKILL_DIR}/scripts/live-check.sh" N </dev/null'
check "capturing calls live-check.sh" yes "$(contains "$capturing" "$live")"
if [ -f "$skills/capturing/scripts/live-check.sh" ]; then found=yes; else found=no; fi
check "live-check.sh is in capturing's folder" yes "$found"
check "unattended, the relabel and the move go to the findings file" yes \
    "$(contains "$capturing" "write the step to the findings file as a \`job\`, its command \`sh <this skill's folder>/scripts/live-check.sh --apply N\`")"
check "unattended, the capture no longer waits on the live check" no \
    "$(contains "$capturing" "Waiting on: sh <this skill's folder>/scripts/live-check.sh --apply N")"
check "attended, the capture asks before the relabel and the move" yes \
    "$(contains "$capturing" "\`attended\`: both are tracker changes others see, so ask once")"

# Unattended, no grant runs anything (#278, docs/adr/0009): the in-motion
# relabel goes to the findings file, and no granted branch is left.
check "unattended checks the label action" yes \
    "$(contains "$capturing" 'before-clear.sh" --action label </dev/null')"
check "an unattended in-motion relabel goes to the findings file" yes \
    "$(contains "$capturing" "On \`ungranted\`, change no label, and write each label edit to the findings file")"
check "no unattended branch runs on a grant" no \
    "$(contains "$capturing" "granted: <citation>")"
# Every unattended write goes through findings.sh, with the session id.
check "capturing names findings.sh's three kinds" yes \
    "$(for k in 'add --kind comment --ticket N --body-file F' 'add --kind ticket --title T [--label L]... --body-file F' 'add --kind job --command C [--note T]'; do contains "$capturing" "sh \"\${CLAUDE_SKILL_DIR}/scripts/findings.sh\" --session \"\${CLAUDE_SESSION_ID}\" $k </dev/null"; done | sort -u)"
check "unattended ends with no Waiting on: line" yes \
    "$(contains "$capturing" "Post nothing and end the turn with no \`Waiting on:\` line for any of them.")"
check "a ticket close is a job only when nothing is left on it (#217)" yes \
    "$(contains "$capturing" "A ticket close is a before-clear job only when this capture's report says nothing is left on the ticket for an agent (#217)")"
check "an unfinished ticket's close is neither run, offered nor listed, attended or not" yes \
    "$(contains "$capturing" "do not run, offer or list its close, attended or not, under any grant")"
check "the exact form of an unattended close (#345)" yes \
    "$(contains "$capturing" "Write a ticket's close as exactly \`gh issue close N\`, with no flags and nothing chained to it")"
check "the push of the work so far stays a job" yes \
    "$(contains "$capturing" "a push of the work so far stays a job as before")"
# An unposted command that reads its body from a file names a file that
# exists (#224): a refused heredoc can leave the file unwritten.
check "an unposted command's body file is checked before it is listed (#224)" yes \
    "$(contains "$capturing" "Before listing an unposted item whose command reads its body from a file (\`--body-file\`, \`-F\`), check that the file exists and is not empty (\`test -s <file>\`)")"
check "a missing body file is written again or the text listed inline" yes \
    "$(contains "$capturing" "write the body to it again with the Write tool rather than a heredoc, or list the text inline with the command")"
check "an inline text replaces the missing file in the command" yes \
    "$(contains "$capturing" "change the command to post that text, not the missing file")"
check "the body-file -F is not gh api's field" yes \
    "$(contains "$capturing" "The \`-F\` here is \`gh issue\`'s and \`git commit\`'s body file, not \`gh api\`'s field")"
supervise="$skills/supervise/SKILL.md"
sup_call='sh "${CLAUDE_SKILL_DIR}/../capturing/scripts/live-check.sh" --dir "<project folder>" N </dev/null'
check "the supervisor routes the wait" yes \
    "$(contains "$supervise" "or \`live-check.sh --apply N\`, from a worker launched before #278")"
check "the supervisor calls live-check.sh from its own plugin" yes "$(contains "$supervise" "$sup_call")"

# On a Local Markdown tracker the capture's tracker writes are file edits
# through local-tracker.sh, committed together (#236).
lt="$skills/capturing/scripts/local-tracker.sh"
check "local-tracker.sh is there" yes "$([ -f "$lt" ] && echo yes || echo no)"
check "capturing calls local-tracker.sh" yes \
    "$(contains "$capturing" 'sh "${CLAUDE_SKILL_DIR}/scripts/local-tracker.sh" <create|comment|label|in-motion|close|commit> ... </dev/null')"
check "a placement before #X is a Blocked by: line on X" yes \
    "$(contains "$capturing" "\"before #X\" becomes \`--before X\` on \`local-tracker.sh create\`, a \`Blocked by:\` line on X")"
check "local writes are made and listed as waiting on no one" yes \
    "$(contains "$capturing" "make the write and go on, and list none of them as granted, ungranted or waiting on anyone")"
check "the tracker edits go in one commit" yes \
    "$(contains "$capturing" "commit every ticket file this capture changed (new files, comments, header edits, \`live-check.sh --apply\`'s edit) in one commit scoped to them")"
check "the report names every changed ticket file" yes \
    "$(contains "$capturing" "every ticket file the capture changed, from \`local-tracker.sh\`'s and \`live-check.sh\`'s lines")"
check "the next step names a Local Markdown ticket by its id" yes \
    "$(contains "$capturing" "name each ticket by its \`<feature-slug>#<NN>\` id")"
check "the held close is kept" yes \
    "$(contains "$capturing" "so do not add the line; without the note, write it with \`local-tracker.sh close\`")"

# Move 3 puts a new rule in the narrowest place that loads when it is needed,
# short, and inside the repo's size check (#350). Read from the move's own
# section, so the same words elsewhere in the file do not count.
move3=$(sed -n '/^## 3\. Synthesis$/,/^## 4\. /p' "$capturing")
in_move3() { # <fixed string> -- yes or no
    if printf '%s\n' "$move3" | grep -qF -- "$1"; then echo yes; else echo no; fi
}
check "a rule goes to the narrowest place" yes \
    "$(in_move3 "Put it in the narrowest place that loads when it is needed")"
check "a rule for certain files goes beside them" yes \
    "$(in_move3 "in the \`CLAUDE.md\` or \`AGENTS.md\` of their folder, whichever the repo uses, in a file the repo already names for the subject, or in the skill it concerns")"
check "the root file takes only what any ticket could need" yes \
    "$(in_move3 "The root \`CLAUDE.md\` or \`AGENTS.md\` takes only a rule that any ticket could need")"
check "a repo with one instruction file keeps its rules there" yes \
    "$(in_move3 "In a repo with one instruction file and no size check, every repo rule goes in that file")"
check "a user-level rule for certain files gets a paths: header" yes \
    "$(in_move3 "one that matters only with certain files gets a \`paths:\` header")"
check "a rule carries one clause of reason" yes \
    "$(in_move3 "Write the rule and one clause of reason")"
check "the incident goes in the commit message" yes \
    "$(in_move3 "The incident that taught it goes in the message of the commit that adds the rule, or in the report when no commit holds the rule")"
check "the repo's size check runs before the commit" yes \
    "$(in_move3 "When the repo has a size check for its instruction files, run it before the commit")"
check "the size check covers a file the capture made" yes \
    "$(in_move3 "first adding any instruction file this capture made that it does not cover")"
check "over the limit, something moves and the limit stays" yes \
    "$(in_move3 "move or shorten something in the same commit rather than raise the limit, and name what moved in the report")"
check "an unattended capture follows move 3 without a question" yes \
    "$(in_move3 "An unattended capture does the same and asks nothing")"
check "a refused rule is reported" yes \
    "$(in_move3 "put the rule's text, its place and its incident in the report")"
check "the report lists what move 3 did" yes \
    "$(contains "$capturing" "Move 3's rule with the file it went in, or that there was none; what moved to keep a file under its size limit; and a refused rule's text, place and incident.")"
# These three held before #350 too, and guard what it had to keep.
check "a rule is never a memory" yes "$(in_move3 "A rule, never a memory")"
check "no rule is reported too" yes "$(in_move3 "If nothing would, say so")"
check "move 3 names no file particular to this repo" "" \
    "$(printf '%s\n' "$move3" | grep -E 'instruction-size|docs/agents|tests/|hook-scans|session-transcripts')"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
