#!/bin/sh
# asked.sh -- the question a worker waits on through AskUserQuestion, from
# its job's state.json. Sourced by watch.sh and answer.sh (#294).
#
# Claude Code writes a pending AskUserQuestion to the transcript only once it
# is answered, and cuts the job's `needs` line, options and all, but keeps
# every question whole under block.questions while it waits (#272).

# asked_questions_json <state.json>: block.questions as one JSON array, when
# the job's needs starts `answer: `; nothing when the file is missing or
# unreadable, its needs is another block (a permission prompt, a signing
# hold), or it holds no question.
asked_questions_json() {
    [ -f "$1" ] || return 0
    jq -c 'select((.needs // "") | startswith("answer: "))
        | .block.questions? // empty | arrays | select(length > 0)' "$1" 2>/dev/null || :
}

# asked_questions <state.json>: a `question:` block per question: its text,
# then each option's label after `- ` and its description indented below;
# nothing when the job holds none. Does not read needs: watch.sh gates on
# its own report line.
asked_questions() {
    [ -f "$1" ] || return 0
    jq -r '.block.questions? // empty | arrays | .[]
        | "question\(if .multiSelect == true then " (choose any number)" else "" end):",
          (.question // ""),
          (.options // [] | .[] | "- \(.label // "")",
            (.description // empty | select(. != "") | "  \(.)"))' "$1" 2>/dev/null
}
