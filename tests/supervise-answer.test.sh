#!/bin/sh
# supervise-answer.test.sh -- tests for the supervise skill's answer.sh.
#
# Writes a worker transcript under a scratch config dir for each case, with
# the row shapes last-message.sh reads, and a fake `claude` on PATH that
# prints the agents-json/done.json fixture naming the worker's sessionId.
# Grants come from a scratch repo whose origin holds
# docs/agents/supervision.md. Touches nothing outside its own mktemp
# directory.
#
# Usage: sh tests/supervise-answer.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
script="$root/plugins/mp-ported-skills/skills/supervise/scripts/answer.sh"
agents="$root/tests/fixtures/agents-json"
work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'command rm -rf "$work"' EXIT

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# Every variable the scripts read, set or unset here, so the result does not
# depend on the session running the test.
unset FAKE_AGENTS CLAUDE_CODE_SESSION_ATTENDED
cfg="$work/config"
mkdir -p "$cfg/projects"
export CLAUDE_CONFIG_DIR="$cfg"

# --- fake claude -----------------------------------------------------------
mkdir -p "$work/bin"
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
[ "$*" = "agents --json --all" ] || { echo "fake claude: unexpected $*" >&2; exit 1; }
[ -n "${FAKE_AGENTS:-}" ] || { echo "claude agents: not reachable" >&2; exit 1; }
command cat "$FAKE_AGENTS"
EOF
chmod +x "$work/bin/claude"
if [ "$(PATH="$work/bin:$PATH" command -v claude)" != "$work/bin/claude" ]; then
    echo "FAIL fake claude is not first on PATH; not running the rest" >&2
    exit 1
fi

# --- the Project -----------------------------------------------------------
repo_git() { # <folder> <git args...> -- git there, unsigned, with a test identity
    repo_dir=$1; shift
    git -C "$repo_dir" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"
}
remote="$work/remote.git"
repo="$work/project"
git init -q --bare "$remote"
git init -q -b main "$repo"
repo_git "$repo" commit -q --allow-empty -m start
repo_git "$repo" remote add origin "$remote"
repo_git "$repo" push -q origin main 2>/dev/null
grant_push() { # commit a push grant and push it to origin
    mkdir -p "$repo/docs/agents"
    printf '# Supervision\n\n## Grants\n\n- push: to main, after the worker'\''s own tests pass\n' \
        >"$repo/docs/agents/supervision.md"
    repo_git "$repo" add docs/agents/supervision.md
    repo_git "$repo" commit -q -m "Grant push"
    repo_git "$repo" push -q origin main 2>/dev/null
}

# --- the worker ------------------------------------------------------------
sid=9121ff49-5e25-43f0-bf48-307db0776c36
folder="$cfg/projects/-work-project"
prompt() { # <text> -- a user row
    jq -cn --arg s "$1" '{type: "user", message: {role: "user", content: $s}}'
}
said() { # <message id> <text> -- an assistant text row
    jq -cn --arg m "$1" --arg s "$2" '{type: "assistant", message: {id: $m, role: "assistant", content: [{type: "text", text: $s}]}}'
}
asked() { # <message id> <questions json> -- an assistant AskUserQuestion row
    jq -cn --arg m "$1" --argjson q "$2" '{type: "assistant", message: {id: $m, role: "assistant",
        content: [{type: "tool_use", id: "t1", name: "AskUserQuestion", input: {questions: $q}}]}}'
}
transcript() { # rows on stdin become the worker's transcript, after its launch prompt
    command rm -rf "$cfg/projects"
    mkdir -p "$folder"
    { prompt '<command-name>/mattpocock-skills:implement</command-name>'; command cat; } >"$folder/$sid.jsonl"
}
last_says() { # <text> -- a transcript whose last message is that text
    { said m1 'Reading the ticket.'; said m2 "$1"; } | transcript
}

run() { # [args...] -- answer.sh for worker 9121ff49 on ticket 90 in $repo
    (
        PATH="$work/bin:$PATH"
        FAKE_AGENTS=${agents_file-$agents/done.json}
        export FAKE_AGENTS
        sh "$script" --id 9121ff49 --dir "$repo" --ticket "${ticket:-90}" --state "${state:-blocked question}" "$@" \
            >"$work/out" 2>"$work/err" </dev/null
        echo $? >"$work/rc"
    )
}
run_as() { # <state> [args...] -- run, with watch.sh having read that state
    (state=$1; shift; run "$@")
}
out() { command cat "$work/out"; }
err() { command cat "$work/err"; }
rc() { command cat "$work/rc"; }
answer_for() { # <question> <body> -- the answer line answer.sh should print
    printf 'answer [supervisor answer to "%s"] %s' "$1" "$2"
}
confirm="Yes, proceed with #90 as the ticket and its latest Agent Brief describe. This is /supervise's routine answer: it confirms the launched ticket and approves nothing beyond it, so if your plan departs from the ticket, stop and say so."

# --- confirming the launched ticket ----------------------------------------
last_says 'I have read #90 and its brief, and the plan is to add answer.sh.

Proceed with #90?'
run
check "ticket: exit 0" 0 "$(rc)"
check "ticket: the answer" "question Proceed with #90?
rule ticket
$(answer_for 'Proceed with #90?' "$confirm")" "$(out)"

last_says 'Plan above. **Shall I go ahead and start implementing ticket #90 now?**'
run
check "ticket: a longer form" "0 question Shall I go ahead and start implementing ticket #90 now?" \
    "$(rc) $(sed -n 1p "$work/out")"

# A pending AskUserQuestion with one question is read like text.
{ said m1 'Reading the ticket.'; asked m2 '[{"question": "Proceed with #90?", "options": []}]'; } | transcript
run_as 'blocked input needed'
check "ticket: an AskUserQuestion" "0 rule ticket" "$(rc) $(sed -n 2p "$work/out")"

# --- questions it leaves to the maintainer ---------------------------------
not_routine() { # <name> <expected why>
    check "$1: exit 2" 2 "$(rc)"
    check "$1: why" "not routine: $2" "$(sed -n '$p' "$work/out")"
    check "$1: no answer" "" "$(grep '^answer ' "$work/out")"
}

last_says 'Proceed with #91?'
run
not_routine "another ticket" "it names a ticket other than #90"

last_says 'Proceed with #90, or should I split it first?'
run
not_routine "a choice" "it offers a choice"

last_says 'The brief names the flag --force, which CONTEXT.md avoids. Should I call it --overwrite instead?'
run
not_routine "a spec question" "it is not one the policy decides: only confirming #90 or a granted shared action is"
check "a spec question: the question" "question Should I call it --overwrite instead?" "$(sed -n 1p "$work/out")"

last_says 'Proceed with #90 using the approach from the comment instead of the brief?'
run
not_routine "a ticket confirm that changes the spec" \
    "it is not one the policy decides: only confirming #90 or a granted shared action is"

last_says 'Is the brief current? Proceed with #90?'
run
not_routine "two questions" "its last message asks more than one question"

last_says 'Proceed with #90? I will wait.'
run
not_routine "text after the question" "its last message does not end on a question"

{ said m1 'Reading the ticket.'; asked m2 '[{"question": "Proceed with #90?"}, {"question": "Push after?"}]'; } | transcript
run_as 'blocked input needed'
not_routine "an AskUserQuestion with two questions" "it asks 2 questions at once"

last_says 'Proceed with #90?'
run_as 'blocked permission prompt'
not_routine "a permission prompt" "the worker is blocked permission prompt, not waiting on a question"

# A question answered once and asked again goes to the maintainer.
{
    said m1 'Proceed with #90?'
    prompt "[supervisor answer to \"Proceed with #90?\"] $confirm"
    said m2 'Proceed with #90?'
} | transcript
run
not_routine "asked again" "it was answered once already and the worker asked again"

# --- shared actions --------------------------------------------------------
last_says 'Tests pass and /code-review is clean.

Waiting on: git push origin main'
run_as 'blocked input needed'
not_routine "a push no grant covers" "no standing grant covers push"
check "a push no grant covers: the question" "question Waiting on: git push origin main" "$(sed -n 1p "$work/out")"

last_says 'Shall I push to origin main?'
run
not_routine "a push question, no grant" "no standing grant covers push"

grant_push
grant_answer="Yes, go ahead with the push. The Project's standing grant covers it (\"push: to main, after the worker's own tests pass\"), so take it as the grant allows, without asking again."
last_says 'Tests pass and /code-review is clean.

Waiting on: `git push origin main`'
run_as 'blocked input needed'
check "a granted push: exit 0" 0 "$(rc)"
check "a granted push: the answer" "question Waiting on: git push origin main
rule grant push: to main, after the worker's own tests pass
$(answer_for 'Waiting on: git push origin main' "$grant_answer")" "$(out)"

last_says 'Shall I push to origin main?'
run
check "a granted push asked in text" "0 rule grant push: to main, after the worker's own tests pass" \
    "$(rc) $(sed -n 2p "$work/out")"

last_says 'Shall I push to main and close #90?'
run
not_routine "two actions" "it asks about more than one shared action"

last_says 'Shall I close #90?'
run
not_routine "an action granted for push only" "no standing grant covers issue-close"

last_says 'Waiting on: git push origin main && gh pr merge 1'
run_as 'blocked input needed'
not_routine "a Waiting on: line with two commands" "it waits on more than one command"

# A period inside the question does not cut it short.
last_says 'Tests pass. Shall I push v0.9 to main?'
run
check "a period inside the question" "0 question Shall I push v0.9 to main?" "$(rc) $(sed -n 1p "$work/out")"

# A grant that cannot be read is named, not taken as no grant.
last_says 'Shall I push to main?'
(
    repo=$work/bin
    run
)
not_routine "grant.sh failed" "grant.sh failed: Error: not a git checkout: $work/bin"

last_says 'Waiting on: rm -rf build'
run_as 'blocked input needed'
not_routine "a Waiting on: line no grant can cover" "it waits on an action no grant can cover"

# A capture waiting on linking its ticket under the parent, or placing it,
# reads as the sub-issue action (#162); any other gh api write does not.
link='gh api --method POST repos/{owner}/{repo}/issues/40/sub_issues -F sub_issue_id=4242'
reorder='gh api -X PATCH repos/{owner}/{repo}/issues/40/sub_issues/priority -F sub_issue_id=4242 -F after_id=4241'
last_says "Filed #195.

Waiting on: $link"
run_as 'blocked input needed'
not_routine "a sub-issue link, no grant" "no standing grant covers sub-issue"
last_says "Waiting on: $reorder"
run_as 'blocked input needed'
not_routine "a sub-issue reorder, no grant" "no standing grant covers sub-issue"
last_says 'Waiting on: gh api -X DELETE repos/o/r/issues/40/sub_issue -F sub_issue_id=4242'
run_as 'blocked input needed'
not_routine "a sub-issue removal" "it waits on an action no grant can cover"
last_says 'Waiting on: gh api -X POST repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=4242'
run_as 'blocked input needed'
not_routine "a POST to the priority path" "it waits on an action no grant can cover"
printf -- '- sub-issue: tickets a capture files, under the parent\n' >>"$repo/docs/agents/supervision.md"
repo_git "$repo" commit -q -am "Grant sub-issue"
repo_git "$repo" push -q origin main 2>/dev/null
last_says "Filed #195.

Waiting on: $link"
run_as 'blocked input needed'
check "a granted sub-issue link" "0 rule grant sub-issue: tickets a capture files, under the parent" \
    "$(rc) $(sed -n 2p "$work/out")"
last_says "Waiting on: $reorder"
run_as 'blocked input needed'
check "a granted sub-issue reorder" "0 rule grant sub-issue: tickets a capture files, under the parent" \
    "$(rc) $(sed -n 2p "$work/out")"
# With no method and no field, gh sends a GET: a read, not the link.
last_says 'Waiting on: gh issue edit 23 --parent 40'
run_as 'blocked input needed'
check "a granted gh issue edit link" "0 rule grant sub-issue: tickets a capture files, under the parent" \
    "$(rc) $(sed -n 2p "$work/out")"
last_says 'Waiting on: gh issue edit 23 --remove-parent'
run_as 'blocked input needed'
not_routine "a gh issue edit unlink under the grant" "it waits on an action no grant can cover"
last_says 'Waiting on: gh api repos/o/r/issues/40/sub_issues'
run_as 'blocked input needed'
not_routine "a sub-issue read under the grant" "it waits on an action no grant can cover"
last_says "Waiting on: gh api -X PATCH 'repos/o/r?x=/issues/40/sub_issues/priority' -f private=false"
run_as 'blocked input needed'
not_routine "a query hiding a repo PATCH under the grant" "it waits on an action no grant can cover"

# A capture waiting on a relabel reads as the label action (#184), named by
# the classifier the hook uses; an edit of another field does not.
relabel='gh issue edit 118 --remove-label ready-for-agent --add-label ready-for-human'
last_says "Waiting on: $relabel"
run_as 'blocked input needed'
not_routine "a relabel, no grant" "no standing grant covers label"
last_says 'Waiting on: gh issue edit 118 --add-label in-motion --title t'
run_as 'blocked input needed'
not_routine "a relabel with a title, no grant" "it waits on an action no grant can cover"
last_says 'Waiting on: gh issue edit 118 --body x'
run_as 'blocked input needed'
not_routine "an edit with no label flag" "it waits on an action no grant can cover"
printf -- '- label: in-motion and live-check relabels\n' >>"$repo/docs/agents/supervision.md"
repo_git "$repo" commit -q -am "Grant label"
repo_git "$repo" push -q origin main 2>/dev/null
last_says "Waiting on: \`$relabel\`"
run_as 'blocked input needed'
check "a granted relabel" "0 rule grant label: in-motion and live-check relabels" \
    "$(rc) $(sed -n 2p "$work/out")"
last_says 'Waiting on: gh -R o/r issue edit 118 --add-label=in-motion'
run_as 'blocked input needed'
check "a granted relabel with a repo flag" "0 rule grant label: in-motion and live-check relabels" \
    "$(rc) $(sed -n 2p "$work/out")"
last_says 'Waiting on: gh issue edit 118 --add-label in-motion --body x'
run_as 'blocked input needed'
not_routine "a relabel with a body under the grant" "it waits on an action no grant can cover"

# A create with --parent needs issue-create and sub-issue (#218), a create
# with --blocked-by or --blocking no grant covers, nor do the eight gh issue
# writes such as delete.
last_says 'Waiting on: gh issue create --title t --body-file b.md --parent 40'
run_as 'blocked input needed'
not_routine "a create --parent under sub-issue alone" "no standing grant covers issue-create"
printf -- '- issue-create: findings\n' >>"$repo/docs/agents/supervision.md"
repo_git "$repo" commit -q -am "Grant issue-create"
repo_git "$repo" push -q origin main 2>/dev/null
last_says 'Waiting on: gh issue create --title t --body-file b.md --parent 40'
run_as 'blocked input needed'
check "a granted create --parent cites both grants" "0 rule grant issue-create: findings; sub-issue: tickets a capture files, under the parent" \
    "$(rc) $(sed -n 2p "$work/out")"
check "a granted create --parent answer names both actions" "yes" \
    "$(grep -q '^answer .*go ahead with the issue-create and sub-issue\.' "$work/out" && echo yes)"
last_says 'Waiting on: gh issue new --title t --parent=40'
run_as 'blocked input needed'
check "a granted gh issue new --parent cites both grants" "0 rule grant issue-create: findings; sub-issue: tickets a capture files, under the parent" \
    "$(rc) $(sed -n 2p "$work/out")"
last_says 'Waiting on: gh issue create --title t --body-file b.md'
run_as 'blocked input needed'
check "a granted plain create" "0 rule grant issue-create: findings" "$(rc) $(sed -n 2p "$work/out")"
last_says 'Waiting on: gh issue create --title t --blocked-by 5'
run_as 'blocked input needed'
not_routine "a create --blocked-by under both grants" "it waits on an action no grant can cover"
last_says 'Waiting on: gh issue create --title t --parent 40 --blocking 5'
run_as 'blocked input needed'
not_routine "a create --parent --blocking under both grants" "it waits on an action no grant can cover"
last_says 'Waiting on: gh issue delete 23 --yes'
run_as 'blocked input needed'
not_routine "a gh issue delete" "it waits on an action no grant can cover"

# A granted close waits while the Distribution repo is ahead (#186).
dist="$work/dist"
git init -q --bare "$work/dist.git"
git init -q -b main "$dist"
repo_git "$dist" commit -q --allow-empty -m start
repo_git "$dist" remote add origin "$work/dist.git"
repo_git "$dist" push -q -u origin main 2>/dev/null
dist_real=$(CDPATH= cd -- "$dist" && pwd -P)
printf -- '- issue-close: the worker'\''s own ticket, after its work is pushed\n' >>"$repo/docs/agents/supervision.md"
printf '../dist\n' >"$repo/docs/agents/distribution-repo.md"
repo_git "$repo" add docs/agents
repo_git "$repo" commit -q -m "Grant issue-close, name dist"
repo_git "$repo" push -q origin main 2>/dev/null
repo_git "$repo" remote set-head origin main
repo_git "$dist" commit -q --allow-empty -m 'the ticket code'
last_says 'Waiting on: gh issue close 90'
run_as 'blocked input needed'
not_routine "a granted close, Distribution ahead" \
    "the issue-close grant waits: Distribution repo $dist_real holds 1 commit its upstream lacks; the loop-end review closes the ticket after the push"
repo_git "$dist" push -q origin main 2>/dev/null
run_as 'blocked input needed'
check "a granted close, Distribution pushed" "0 rule grant issue-close: the worker's own ticket, after its work is pushed" \
    "$(rc) $(sed -n 2p "$work/out")"

# The worker's launch record (#164) outranks origin's doc as it reads now
# (#239): origin stops naming dist after the launch, and a close is still
# held while dist is ahead.
repo_git "$repo" rm -q docs/agents/distribution-repo.md
repo_git "$repo" commit -q -m "no dist"
repo_git "$repo" push -q origin main 2>/dev/null
repo_git "$dist" commit -q --allow-empty -m 'more ticket code'
launch_record=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)/mp-supervise-launch-9121ff49
printf '9121ff49\ndistribution %s\n' "$dist_real" >"$launch_record"
run_as 'blocked input needed'
not_routine "a granted close, origin changed, launch's dist ahead" \
    "the issue-close grant waits: Distribution repo $dist_real holds 1 commit its upstream lacks; the loop-end review closes the ticket after the push"
# Another worker's record is not this worker's launch: origin's doc decides.
command mv "$launch_record" "${launch_record%-*}-0ther1d0"
run_as 'blocked input needed'
check "a granted close, another worker's launch record" "0 rule grant issue-close: the worker's own ticket, after its work is pushed" \
    "$(rc) $(sed -n 2p "$work/out")"
# A launch that found no Distribution repo holds nothing, whatever origin
# names now.
printf '../dist\n' >"$repo/docs/agents/distribution-repo.md"
repo_git "$repo" add docs/agents
repo_git "$repo" commit -q -m "dist again"
repo_git "$repo" push -q origin main 2>/dev/null
printf '9121ff49\ndistribution\n' >"$launch_record"
run_as 'blocked input needed'
check "a granted close, the launch found none" "0 rule grant issue-close: the worker's own ticket, after its work is pushed" \
    "$(rc) $(sed -n 2p "$work/out")"
command rm -f "$launch_record" "${launch_record%-*}-0ther1d0"
repo_git "$dist" push -q origin main 2>/dev/null

# On a Local Markdown tracker (#234) a tracker action is not shared, grant
# or no grant: not routine, said so, and grant.sh's line never cited.
printf '# Issue tracker: Local Markdown\n' >"$repo/docs/agents/issue-tracker.md"
repo_git "$repo" add docs/agents
repo_git "$repo" commit -q -m "a local tracker"
repo_git "$repo" push -q origin main 2>/dev/null
local_why() { printf '%s is not a shared action on this tracker: a tracker write is an edit to the ticket file, committed like any other change, and a gh command is not one' "$1"; }
last_says 'Waiting on: gh issue close 90'
run_as 'blocked input needed'
not_routine "local: a granted close" "$(local_why issue-close)"
last_says "Waiting on: \`$relabel\`"
run_as 'blocked input needed'
not_routine "local: a granted relabel" "$(local_why label)"
last_says 'Waiting on: gh issue comment 90 --body-file c.md'
run_as 'blocked input needed'
not_routine "local: an ungranted comment" "$(local_why issue-comment)"
last_says 'Waiting on: gh issue create --title t --body-file b.md --parent 40'
run_as 'blocked input needed'
not_routine "local: a create --parent" "$(local_why issue-create)"
check "local: grant.sh's line is never cited" "" "$(grep -e '^rule' -e 'not a shared action on this tracker\"' "$work/out")"
last_says 'Waiting on: git push origin main'
run_as 'blocked input needed'
check "local: a granted push still answers" "0 rule grant push: to main, after the worker's own tests pass" \
    "$(rc) $(sed -n 2p "$work/out")"

# A Local Markdown id (#235): confirmed as the launched ticket, compared
# whole, so another folder's ticket or another number is not routine.
last_says 'Proceed with api#02?'
(ticket='api#02'; run)
check "local id: the answer" "question Proceed with api#02?
rule ticket
$(answer_for 'Proceed with api#02?' "Yes, proceed with api#02 as the ticket and its latest Agent Brief describe. This is /supervise's routine answer: it confirms the launched ticket and approves nothing beyond it, so if your plan departs from the ticket, stop and say so.")" "$(out)"
last_says 'Proceed with api#03?'
(ticket='api#02'; run)
not_routine "local id: another number" "it names a ticket other than api#02"
last_says 'Proceed with web#02?'
(ticket='api#02'; run)
not_routine "local id: another folder" "it names a ticket other than api#02"
last_says 'Proceed with #02?'
(ticket='api#02'; run)
not_routine "local id: a bare number" "it names a ticket other than api#02"
last_says 'Proceed with xapi#02?'
(ticket='api#02'; run)
not_routine "local id: a longer slug" "it names a ticket other than api#02"
last_says 'Proceed with api#90?'
run
not_routine "github: a slugged id is another ticket" "it names a ticket other than #90"

# --- a question still waiting in the job's state.json (#294) ---------------
# Claude Code writes a pending AskUserQuestion to the transcript only once it
# is answered, so while it waits the question is in the job's state.json,
# under block.questions, as job-question.json was recorded from a live
# session (#272).
job="$cfg/jobs/9121ff49/state.json"
job_asks() { # <question> -- job-question.json, asking that question instead
    mkdir -p "$cfg/jobs/9121ff49"
    jq --arg q "$1" '.block.questions[0].question = $q | .needs = "answer: \($q) (Yes · …"' \
        "$agents/job-question.json" >"$job"
}
only_prompt() { : | transcript; }

only_prompt
job_asks 'Proceed with #90?'
run
check "job question: a routine confirmation" "0 question Proceed with #90?
rule ticket
$(answer_for 'Proceed with #90?' "$confirm")" "$(rc) $(out)"

# The text before the call does not hide it.
{ said m1 'Reading the ticket.'; said m2 'Plan: move the reader into a helper.'; } | transcript
run
check "job question: read over the text before it" "0 rule ticket" "$(rc) $(sed -n 2p "$work/out")"

only_prompt
mkdir -p "$cfg/jobs/9121ff49"
cp "$agents/job-question.json" "$job"
run
not_routine "job question: the recorded one" \
    "it is not one the policy decides: only confirming #90 or a granted shared action is"
check "job question: the recorded one, read" \
    "question Which storage layout should the release notes use for the archived per-version changelog sections going forward?" \
    "$(sed -n 1p "$work/out")"

jq '.block.questions += [{"question": "Push after?", "options": []}]' "$agents/job-question.json" >"$job"
run
not_routine "job question: two questions" "it asks 2 questions at once"

# A transcript that holds the call is read as today, whatever state.json holds.
{ said m1 'Reading the ticket.'; asked m2 '[{"question": "Should I call it --overwrite instead?"}]'; } | transcript
job_asks 'Proceed with #90?'
run
not_routine "job question: the transcript's call comes first" \
    "it is not one the policy decides: only confirming #90 or a granted shared action is"
check "job question: the transcript's question" "question Should I call it --overwrite instead?" "$(sed -n 1p "$work/out")"

# A needs that is not the job's question, an unreadable state.json or none
# gives today's result.
only_prompt
job_asks 'Proceed with #90?'
jq '.needs = "permission: Bash git push"' "$job" >"$work/job" && command mv "$work/job" "$job"
run
not_routine "job question: needs not an answer" "its last message holds no text and no question"
printf '{"needs": "answer: Proceed with #90?", "block": ' >"$job"
run
not_routine "job question: state.json unreadable" "its last message holds no text and no question"
command rm -rf "$cfg/jobs"
run
not_routine "job question: no state.json" "its last message holds no text and no question"

# --- an answered call, with the next question waiting (#310) ---------------
# A worker asks question 1, gets an answer, and asks question 2 with no text
# between. Question 2's call is not in the transcript until it is answered,
# so the last assistant message is still question 1's call, answered by the
# tool_result row after it; the question waiting is the one in state.json.
answered() { # <tool_use id> -- the user row answering that call
    jq -cn --arg id "$1" '{type: "user", message: {role: "user",
        content: [{type: "tool_result", tool_use_id: $id, content: "User has answered your questions: \"Which name?\"=\"--force\""}]}}'
}
answered_first() { # the transcript: question 1 asked and answered
    { said m1 'Reading the ticket.'
      asked m2 '[{"question": "Which name should the flag take?"}]'
      answered t1; } | transcript
}
answered_first
job_asks 'Proceed with #90?'
run
check "answered call: the waiting question is judged" "0 question Proceed with #90?
rule ticket
$(answer_for 'Proceed with #90?' "$confirm")" "$(rc) $(out)"

answered_nothing_waits="it asked \"Which name should the flag take?\", which was answered, and its job waits on no question"
answered_first
command rm -rf "$cfg/jobs"
run
not_routine "answered call, no state.json" "$answered_nothing_waits"
check "answered call, no state.json: question 1 not judged" "" "$(grep '^question ' "$work/out")"

answered_first
job_asks 'Proceed with #90?'
jq 'del(.block)' "$job" >"$work/job" && command mv "$work/job" "$job"
run
not_routine "answered call, no block" "$answered_nothing_waits"

answered_first
job_asks 'Proceed with #90?'
jq '.needs = "permission: Bash git push"' "$job" >"$work/job" && command mv "$work/job" "$job"
run
not_routine "answered call, needs not an answer" "$answered_nothing_waits"
check "answered call, needs not an answer: question 1 not judged" "" "$(grep '^question ' "$work/out")"

# A tool_result for another call does not answer this one: the call is read
# as today, whatever state.json holds.
{ said m1 'Reading the ticket.'
  asked m2 '[{"question": "Should I call it --overwrite instead?"}]'
  answered t0; } | transcript
job_asks 'Proceed with #90?'
run
check "unanswered call: still judged from the transcript" "question Should I call it --overwrite instead?" "$(sed -n 1p "$work/out")"
check "unanswered call: exit 2" 2 "$(rc)"
command rm -rf "$cfg/jobs"

# --- errors ----------------------------------------------------------------
last_says 'Proceed with #90?'
(agents_file=''; run)
check "no claude agents: exit 1" 1 "$(rc)"
check "no claude agents: nothing on stdout" "" "$(out)"
check "no claude agents: named" "Error: claude agents --json --all could not be read" "$(err)"

command rm -rf "$cfg/projects"
run
check "no transcript: exit 1" 1 "$(rc)"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
