#!/bin/sh
# supervise.test.sh -- tests for the supervise skill's step.sh, launch.sh,
# watch.sh, resume.sh, stop.sh and actions.sh.
#
# step.sh reads canned state.sh output. watch.sh reads the recorded
# `claude agents --json --all` fixtures in tests/fixtures/agents-json/, once
# with --file and in its polling loop through a fake `claude` on PATH that
# serves them in sequence, with a worker's transcript from
# tests/fixtures/transcripts/ installed under the config dir's projects/ where
# a test needs one. launch.sh runs against the same fake `claude`,
# which records its arguments, working directory and CLAUDE_CONFIG_DIR, and
# writes the job's state.json the daemon would. resume.sh runs against it
# too: the fake logs each stop, rm and resume in order, and answers each
# resume with a wake or a copy, as the resume-out list says; the settle-time
# cases run on a fake `date` and `sleep`, so they count whole seconds. actions.sh
# reads a job's state.json and the shared-actions transcript fixture,
# against a scratch repo with a bare remote. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
fixtures="$root/tests/fixtures/agents-json"
transcripts="$root/tests/fixtures/transcripts"
work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
# This run's hung reads: the fake claude's hung agents read sleeps through
# $work/hang-sleep, so its exact command names this run alone. Their pids,
# how many run, and kill them, as in tests/supervise-helpers.test.sh.
hung_pids() { ps -axo pid=,command= | awk -v c="$work/hang-sleep 601" '{ p = $1; sub(/^ *[0-9]+ /, ""); if ($0 == c) print p }'; }
hung_count() { hung_pids | wc -l | tr -d ' '; }
hung_kill() { for p in $(hung_pids); do kill -9 "$p" 2>/dev/null; done; }
# On exit, kill any hung read a failing check left behind, then remove the
# run's folders: $work and any named as arguments.
cleanup() { hung_kill; command rm -rf "$work" "$@"; }
trap 'cleanup' EXIT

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
unset MP_SUPERVISE_HELD FAKE_AGENTS_HANG MP_AGENTS_TIMEOUT FAKE_GROW MP_SUPERVISE_WAIT MP_RESUME_BUDGET CLAUDE_PROJECT_DIR FAKE_AGENTS_FAIL FAKE_BG_OUT FAKE_NO_STATE FAKE_STATE_FILTER FAKE_RM_FAIL FAKE_GH_TITLE FAKE_GH_FAIL FAKE_GH_99 CLAUDE_CODE_SESSION_ATTENDED
cfg="$work/config"
mkdir -p "$cfg/plugins/cache/mkt/mattpocock-skills/1.2.3/skills/engineering/implement"
touch "$cfg/plugins/cache/mkt/mattpocock-skills/1.2.3/skills/engineering/implement/SKILL.md"
export CLAUDE_CONFIG_DIR="$cfg"

# --- step.sh ---------------------------------------------------------------
step() { # <next: line> -- step.sh's output for a state.sh report ending in it
    printf 'branch: main\n%s\nrunner-up: 7 nothing else in motion\n' "$1" >"$work/state.txt"
    sh "$scripts/step.sh" --from "$work/state.txt" </dev/null
}
you="you type it; user-invoked"

check "step: case 2 ready ticket" "implement #52" \
    "$(step "next: 2 /implement #52 ($you): #52 t52")"
check "step: in-motion parent's ready-for-agent child" "implement #28" \
    "$(step "next: 1 work in flight: in motion #24 t24; next child #28 (ready-for-agent, /implement #28, $you): t28")"
check "step: child under a custom agent label" "implement #28" \
    "$(step "next: 1 work in flight: in motion #24 t24; next child #28 (agent-ok, /implement #28, $you): t28")"
# A Local Markdown id is taken as GitHub's number is (#235), and its by-hand
# child stops the same way.
check "step: a Local Markdown ready ticket" "implement api#02" \
    "$(step "next: 2 /implement api#02 ($you): api#02 t2")"
check "step: a Local Markdown in-motion parent's ready-for-agent child" "implement par#03" \
    "$(step "next: 1 work in flight: in motion par#01 t1; next child par#03 (ready-for-agent, /implement par#03, $you): t3")"
line="next: 1 work in flight: in motion par#01 t1; next child par#02 (ready-for-human, by hand): t2"
check "step: a Local Markdown hand child" "stop: $line" "$(step "$line")"
line="next: 1 work in flight: in motion par#01 t1; next child par#03 (ready-for-agent, /implement par#04, $you): t3"
check "step: a child whose /implement names another id stops" "stop: $line" "$(step "$line")"
line="next: 1 work in flight: 2 uncommitted paths, in motion #24 t24; next child #28 (ready-for-agent, /implement #28, $you): t28"
check "step: git work in flight comes first" "stop: $line" "$(step "$line")"
line="next: 1 work in flight: 1 unpushed commits in distribution repo /d, in motion #24 t24; next child #28 (ready-for-agent, /implement #28, $you): t28"
check "step: Distribution repo work in flight comes first" "stop: $line" "$(step "$line")"
line="next: 1 work in flight: on topic not main"
check "step: another branch" "stop: $line" "$(step "$line")"
line="next: 1 work in flight: in motion #24 t24; next child #26 (ready-for-human, by hand): t26"
check "step: hand child" "stop: $line" "$(step "$line")"
line="next: 1 work in flight: in motion #24 t24; every open child blocked: #27 by #26"
check "step: every child blocked" "stop: $line" "$(step "$line")"
line="next: 3 /triage ($you): 1 unlabelled, 0 needs-triage, replied needs-info: none"
check "step: triage" "stop: $line" "$(step "$line")"
line="next: 6 by hand: #30 t30"
check "step: hand work" "stop: $line" "$(step "$line")"
line="next: none known: the tracker was not read"
check "step: tracker unread" "stop: $line" "$(step "$line")"
# Unpushed commits a supervised run accounts for (#214): state.sh's
# continue: line, read only when next: is refused.
sha=0123456789abcdef0123456789abcdef01234567
line="next: 1 work in flight: 1 unpushed commits, in motion #24 t24; next child #28 (ready-for-agent, /implement #28, $you): t28"
printf 'branch: main\n%s\nsupervise: x\ncontinue: #28 from %s\n' "$line" "$sha" >"$work/state.txt"
check "step: a run's unpushed commits continue it" "continue #28 from $sha" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\n' "$line" >"$work/state.txt"
check "step: unpushed commits no run accounts for stop" "stop: $line" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
# Unpushed commits no run accounts for, when they are all that stops the
# loop (#223): state.sh's push: line, which step.sh hands on as a push to
# approve before the step.
pushl="push: #28 after 1 unpushed commits; /supervise asks to push them with git push origin main before its first launch"
printf 'branch: main\n%s\nsupervise: x\n%s\n' "$line" "$pushl" >"$work/state.txt"
check "step: unpushed commits that are the only refusal: push, then the step" "push then implement #28" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nsupervise: x\ncontinue: #28 from %s\n%s\n' "$line" "$sha" "$pushl" >"$work/state.txt"
check "step: a continue line comes before a push line" "continue #28 from $sha" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
# On Local Markdown (#235) the lines name <feature-slug>#<NN>.
lline="next: 1 work in flight: 1 unpushed commits; next child api#02 (ready-for-agent, /implement api#02, $you): t2"
printf 'branch: main\n%s\nsupervise: x\ncontinue: api#02 from %s\n' "$lline" "$sha" >"$work/state.txt"
check "step: a Local Markdown run's unpushed commits continue it" "continue api#02 from $sha" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nsupervise: x\npush: api#02 after 1 unpushed commits; /supervise asks\n' "$lline" >"$work/state.txt"
check "step: a Local Markdown push line" "push then implement api#02" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nsupervise: x\ncontinue: api# from %s\n' "$lline" "$sha" >"$work/state.txt"
check "step: a continue line with no number stops" "stop: $lline" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\npush: #28 after some commits\n' "$line" >"$work/state.txt"
check "step: a push line of another shape stops" "stop: $line" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
# SKILL.md's route for that step: the push goes through Push on approval,
# plugin update included, and a declined or failed one launches no worker.
for phrase in "run its steps 2 to 5 over \`origin/<default>..HEAD\`, its checked-push rule included" \
    "On a no, no answer, a \`fail\` line or an error, launch nothing"; do
    check "skill: push then implement: $phrase" yes \
        "$(if grep -qF -- "$phrase" "$scripts/../SKILL.md"; then echo yes; else echo no; fi)"
done
# A finished run's held work (#280): state.sh's review: line, which step.sh
# hands on as the review to ask before any launch, ahead of continue: and
# push:. A line of another shape stops.
sha2=89abcdef0123456789abcdef0123456789abcdef
rline="review: #28 $sha..$sha2, worker aa11"
printf 'branch: main\n%s\nsupervise: x\n%s\n%s\n' "$line" "$rline" "$pushl" >"$work/state.txt"
check "step: a finished run's held commits: review" "review #28 $sha..$sha2, worker aa11" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nsupervise: x\nreview: #28 %s..%s, dist %s..%s, worker aa11\n' "$line" "$sha" "$sha2" "$sha2" "$sha" >"$work/state.txt"
check "step: a held review with a Distribution range" "review #28 $sha..$sha2, dist $sha2..$sha, worker aa11" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nsupervise: x\nreview: api#02 %s..%s, worker w1\n' "$lline" "$sha" "$sha2" >"$work/state.txt"
check "step: a Local Markdown held review" "review api#02 $sha..$sha2, worker w1" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nreview: #28 %s..%s\n' "$line" "$sha" "$sha2" >"$work/state.txt"
check "step: a review line with no worker stops" "stop: $line" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nreview: #28 %s..%s, worker -\n' "$line" "$sha" "$sha2" >"$work/state.txt"
check "step: a review line whose record named no worker stops" "stop: $line" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
# Several held in a row (#333) stay one line, each checked for its shape.
two="#28 $sha..$sha2, worker aa11; #31 $sha2..$sha, worker bb22"
printf 'branch: main\n%s\nreview: %s\n' "$line" "$two" >"$work/state.txt"
check "step: two held tickets on one line" "review $two" "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\nreview: %s; #32 %s\n' "$line" "$two" "$sha" >"$work/state.txt"
check "step: a held ticket of another shape stops" "stop: $line" "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
# A note that the later tickets could not be read goes to stderr, so stdout
# stays the one step line.
note="review note: the other tickets' run records could not be read, so only #28 is named"
printf 'branch: main\n%s\n%s\n%s\n' "$line" "$note" "$rline" >"$work/state.txt"
check "step: the held review's note, stdout" "review #28 $sha..$sha2, worker aa11" "$(sh "$scripts/step.sh" --from "$work/state.txt" 2>/dev/null </dev/null)"
sh "$scripts/step.sh" --from "$work/state.txt" 2>"$work/note.err" >/dev/null </dev/null
check "step: the held review's note, stderr" "$note" "$(command cat "$work/note.err")"
# SKILL.md's route for it: one review, before any launch, over them all.
for phrase in "Ask one review over every ticket the line names, before any launch: read \`\${CLAUDE_SKILL_DIR}/review.md\` and run its steps over them, in the line's order" \
    "passing one \`--ticket \"<N>:<ID>:<start>:<end>\"\` per ticket to \`review.sh\`" \
    "split only as its step 3 allows" \
    "push once, with \`--to\` the last approved ticket's \`<end>\` (with a Distribution repo, \`--dist-to\` its \`<dist end>\` too)" \
    "or a ticket or close the maintainer declined, launch nothing"; do
    check "skill: held review: $phrase" yes \
        "$(if grep -qF -- "$phrase" "$scripts/../SKILL.md"; then echo yes; else echo no; fi)"
done
# Step 1's ticket read keeps only what the launch summary uses: the title, the
# latest Agent Brief comment, or the body when there is none (#228), and the
# comments made after it, which can settle what it left open (#344).
brief_jq=$(sed -n "s/.*gh issue view N --json title,body,comments --jq '\([^']*\)'.*/\1/p" "$scripts/../SKILL.md" | head -n 1)
check "skill: ticket read has a --jq filter" yes "$(if [ -n "$brief_jq" ]; then echo yes; else echo no; fi)"
ticket_read() { # <title,body,comments json>
    printf '%s' "$1" | jq -c "$brief_jq"
}
check "skill: ticket read takes the latest Agent Brief and the comments after it" \
    '{"title":"t","brief":"## Agent Brief\nnew","later":["a note","Keep the phase."]}' \
    "$(ticket_read '{"title":"t","body":"b","comments":[{"body":"early"},{"body":"## Agent Brief\nold"},{"body":"between"},{"body":"## Agent Brief\nnew"},{"body":"a note"},{"body":"Keep the phase."}]}')"
# The heading may follow other lines of its comment. A "m" flag does not make
# `^` match there, in jq or in gh's gojq; an inline (?m) does in both.
check "skill: ticket read finds a brief heading below the comment's first line" \
    '{"title":"t","brief":"> from triage\n## Agent Brief\nnew","later":[]}' \
    "$(ticket_read '{"title":"t","body":"b","comments":[{"body":"> from triage\n## Agent Brief\nnew"}]}')"
check "skill: ticket read with no comments reads the body" '{"title":"t","brief":"b","later":[]}' \
    "$(ticket_read '{"title":"t","body":"b","comments":[]}')"
# #340: its body left a choice open, and a plain comment settled it.
check "skill: ticket read with no brief returns the body and a decision in a plain comment" \
    '{"title":"t","brief":"Keep or drop the phase?","later":["Approved, with the open choice settled: keep the phase."]}' \
    "$(ticket_read '{"title":"t","body":"Keep or drop the phase?","comments":[{"body":"Approved, with the open choice settled: keep the phase."}]}')"
check "skill: ticket read takes no brief from an inline mention" \
    '{"title":"t","brief":"b","later":["a note with ## Agent Brief inline"]}' \
    "$(ticket_read '{"title":"t","body":"b","comments":[{"body":"a note with ## Agent Brief inline"}]}')"
check "skill: ticket read leaves out run records and loop summaries" \
    '{"title":"t","brief":"b","later":["See the loop summary: keep it.","Keep it.\n## Loop summary"]}' \
    "$(ticket_read '{"title":"t","body":"b","comments":[{"body":"## Supervised run of #5\n\n- worker: x"},{"body":"\n## Hand run of #5\n"},{"body":"## Loop summary, 2026-12-26\nx"},{"body":"## Supervised loop summary: #1\r\nx"},{"body":"## /supervise . --loop summary (x)"},{"body":"## Supervised loop: #60, #86"},{"body":"See the loop summary: keep it."},{"body":"Keep it.\n## Loop summary"}]}')"
for phrase in "opening with the heading \`## Loop summary: <the tickets run>\`" \
    "\`**Loop summary: <the tickets run>**\` first"; do
    check "loop.md: summary heading: $phrase" yes \
        "$(if grep -qF -- "$phrase" "$scripts/../loop.md"; then echo yes; else echo no; fi)"
done
long=$(printf '%01500d' 0)
long_json=$(printf '{"title":"t","body":"b","comments":[{"body":"%s"},{"body":"%s1"}]}' "$long" "$long")
check "skill: ticket read keeps a comment of 1500 characters whole and cuts a longer one" \
    "{\"title\":\"t\",\"brief\":\"b\",\"later\":[\"$long\",\"$long [cut]\"]}" \
    "$(ticket_read "$long_json")"
for phrase in "read the comments after that brief too, or every comment when it is the body" \
    "leaving out its run records (\`**Supervised run of <id>.**\`, \`**Hand run of <id>.**\`) and loop summaries" \
    "When a later comment settles a choice the brief or body leaves open, or changes what it asks for, state that decision, not the open choice" \
    "when a \`[cut]\` comment may settle one past its cut, say so rather than call the choice open"; do
    check "skill: later comments: $phrase" yes \
        "$(if grep -qF -- "$phrase" "$scripts/../SKILL.md"; then echo yes; else echo no; fi)"
done
printf 'branch: main\nnext: 2 /implement #52 (%s): #52 t52\ncontinue: #28 from %s\n' "$you" "$sha" >"$work/state.txt"
check "step: an accepted next: comes first" "implement #52" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'branch: main\n%s\ncontinue: #28 from abc1234\n' "$line" >"$work/state.txt"
check "step: a continue line without a full sha stops" "stop: $line" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
printf 'git: not a repository\n' >"$work/state.txt"
check "step: no next: line" "stop: state.sh printed no next: line" \
    "$(sh "$scripts/step.sh" --from "$work/state.txt" </dev/null)"
mkdir -p "$work/not-a-repo"
check "step: runs resuming's state.sh in the folder" "stop: next: 7 nothing in motion" \
    "$(sh "$scripts/step.sh" "$work/not-a-repo" </dev/null)"
sh "$scripts/step.sh" "$work/missing" </dev/null >/dev/null 2>&1
check "step: missing folder exits 1" "1" "$?"

# --- watch.sh --file ------------------------------------------------------
watch_file() { # <fixture> <id>
    sh "$scripts/watch.sh" --id "$2" --file "$fixtures/$1.json" </dev/null
}
check "watch: idle but still working" "working
cwd /work/project" "$(watch_file working-idle 9121ff49)"
check "watch: busy" "working
cwd /work/project" "$(watch_file working-busy c2a368ee)"
check "watch: done" "done
cwd /work/project" "$(watch_file done 9121ff49)"
check "watch: permission prompt" "blocked permission prompt
cwd /work/project" "$(watch_file blocked-permission-prompt 91a06a74)"
check "watch: question asked" "blocked input needed
cwd /work/project" "$(watch_file blocked-input-needed c2a368ee)"
check "watch: stopped" "stopped
cwd /work/project" "$(watch_file stopped c2a368ee)"
check "watch: removed session is gone" "gone" "$(watch_file done c2a368ee)"
check "watch: interactive sessions never match" "gone" "$(watch_file done null)"
jq '[.[] | if .kind == "background" then .state = "crashed" else . end]' "$fixtures/done.json" >"$work/odd.json"
check "watch: an unknown state is reported" "unknown crashed
cwd /work/project" "$(sh "$scripts/watch.sh" --id 9121ff49 --file "$work/odd.json" </dev/null)"

# The job's own state.json names what a blocked session waits for.
mkdir -p "$cfg/jobs/91a06a74"
jq '.needs = "approve Bash: git push origin main"' "$fixtures/job-state.json" >"$cfg/jobs/91a06a74/state.json"
check "watch: blocked adds the job's needs" "blocked permission prompt
cwd /work/project
needs approve Bash: git push origin main" "$(watch_file blocked-permission-prompt 91a06a74)"
command rm -rf "$cfg/jobs/91a06a74"

# A worker that ended its turn on a plain-text question is blocked with no
# waitingFor; it is named a question, and keeps the job's needs line (#85).
mkdir -p "$cfg/jobs/91a06a74"
jq '.needs = "push to origin/main now?"' "$fixtures/job-state.json" >"$cfg/jobs/91a06a74/state.json"
jq '[.[] | if .kind == "background" then del(.waitingFor) else . end]' \
    "$fixtures/blocked-permission-prompt.json" >"$work/no-waiting-for.json"
check "watch: blocked with no waitingFor is a question" "blocked question
cwd /work/project
needs push to origin/main now?" "$(sh "$scripts/watch.sh" --id 91a06a74 --file "$work/no-waiting-for.json" </dev/null)"
command rm -rf "$cfg/jobs/91a06a74"

printf 'not json\n' >"$work/bad.json"
sh "$scripts/watch.sh" --id c2a368ee --file "$work/bad.json" </dev/null >"$work/out" 2>/dev/null
rc=$?
check "watch: unreadable list exits 1" "1" "$rc"
check "watch: unreadable list is not gone" "" "$(command cat "$work/out")"
sh "$scripts/watch.sh" --file "$fixtures/done.json" </dev/null >/dev/null 2>&1
check "watch: --id is required" "1" "$?"
sh "$scripts/watch.sh" --id c2a368ee --interval 5s </dev/null >/dev/null 2>&1
check "watch: --interval must be a number" "1" "$?"
sh "$scripts/watch.sh" --id c2a368ee --timeout 1h </dev/null >/dev/null 2>&1
check "watch: --timeout must be a number" "1" "$?"
( unset CLAUDE_CONFIG_DIR; sh "$scripts/watch.sh" --id 9121ff49 --file "$fixtures/done.json" </dev/null >/dev/null 2>&1 )
check "watch: config dir required" "1" "$?"
jq '[.[] | if .kind == "background" then del(.cwd) else . end]' "$fixtures/done.json" >"$work/nocwd.json"
check "watch: no cwd line without a cwd" "done" "$(sh "$scripts/watch.sh" --id 9121ff49 --file "$work/nocwd.json" </dev/null)"

# The state list can go on saying working after the turn ended. The worker's
# transcript, found by session id in any project folder, says it ended.
transcript() { # <fixture> [folder] [session id] -- install it as a worker's transcript
    dir="$cfg/projects/${2:--work-project}"
    command rm -rf "$cfg/projects"
    mkdir -p "$dir"
    command cp "$transcripts/$1.jsonl" "$dir/${3:-9121ff49-5e25-43f0-bf48-307db0776c36}.jsonl"
}
transcript turn-ended
check "watch: turn ended while the list says working" "done
cwd /work/project
note claude agents still said working" "$(watch_file working-idle 9121ff49)"
# A turn can end while the worker waits on background agents; their reports
# start the next turn.
transcript waiting-on-agents
check "watch: turn ended with agents pending is working" "working
cwd /work/project" "$(watch_file working-idle 9121ff49)"
transcript just-launched
check "watch: just launched, prompt only, is working" "working
cwd /work/project" "$(watch_file working-idle 9121ff49)"
transcript mid-turn
check "watch: transcript ending in a tool call is working" "working
cwd /work/project" "$(watch_file working-idle 9121ff49)"
command rm -rf "$cfg/projects"
check "watch: no transcript is working" "working
cwd /work/project" "$(watch_file working-idle 9121ff49)"
# A turn that ended on a `Waiting on:` line, as launch.sh tells a worker to
# end on an ungranted shared action (#88), is blocked on that action, with it
# as the needs line, whether claude agents says working or done.
waiting_on() { # <last text> [session id] -- turn-ended, its final text block set to it
    dir="$cfg/projects/-work-project"
    command rm -rf "$cfg/projects"; mkdir -p "$dir"
    jq -c --arg t "$1" 'if .type == "assistant" and .message.content == [{"type": "text"}]
        then .message.content[0].text = $t else . end' "$transcripts/turn-ended.jsonl" \
        >"$dir/${2:-9121ff49-5e25-43f0-bf48-307db0776c36}.jsonl"
}
waiting_on "Committed 3 changes on main.

\`Waiting on: git push origin main\`"
check "watch: a turn that ended waiting on an action is blocked on it" "blocked input needed
cwd /work/project
note claude agents still said working
needs git push origin main" "$(watch_file working-idle 9121ff49)"
check "watch: done waiting on an action is blocked on it" "blocked input needed
cwd /work/project
needs git push origin main" "$(watch_file done 9121ff49)"
waiting_on "All done; pushed to main. Nothing is Waiting on: anything."
check "watch: a mention mid-line is not waiting" "done
cwd /work/project" "$(watch_file done 9121ff49)"
# A capture that waits on a push and on its live check names both; the needs
# line holds only the last, so the supervise skill reads the message for the
# other (#204).
waiting_on "Captured.

\`Waiting on: git push origin main\`
\`Waiting on: sh /p/capturing/scripts/live-check.sh --apply 185\`"
check "watch: two Waiting on lines need the last" "blocked input needed
cwd /work/project
needs sh /p/capturing/scripts/live-check.sh --apply 185" "$(watch_file done 9121ff49)"
# An unattended worker that parks its ticket ends on a `Parked:` line naming
# its question: parked, with the question on a line of its own (#158).
waiting_on "Posted the question on #158 and put the work on parked-158.

\`Parked: Should pid always win?\`"
check "watch: a turn that ended on a Parked: line is parked" "parked
cwd /work/project
question Should pid always win?" "$(watch_file done 9121ff49)"
check "watch: parked while the list says working" "parked
cwd /work/project
note claude agents still said working
question Should pid always win?" "$(watch_file working-idle 9121ff49)"
waiting_on "Parked: Should pid always win?
\`Waiting on: git push origin main\`"
check "watch: a Parked: line wins over a Waiting on: line" "parked
cwd /work/project
question Should pid always win?" "$(watch_file done 9121ff49)"
waiting_on "Nothing here is Parked: for long."
check "watch: Parked: mid-line is not parked" "done
cwd /work/project" "$(watch_file done 9121ff49)"
# The background service can mark that worker blocked with no waitingFor
# before watch.sh sees it done. The `Waiting on:` line still names what it
# waits on, and wins over the job's needs summary, which can name a side
# question from the worker's report (#97).
blocked_session=91a06a74-3c17-4d7f-a012-61d07453d1c8
mkdir -p "$cfg/jobs/91a06a74"
jq '.needs = "clarify: should pid always win?"' "$fixtures/job-state.json" >"$cfg/jobs/91a06a74/state.json"
waiting_on "Committed 3 changes on main.

\`Waiting on: git push origin main\`" "$blocked_session"
check "watch: blocked with no waitingFor, waiting on an action" "blocked input needed
cwd /work/project
needs git push origin main" "$(sh "$scripts/watch.sh" --id 91a06a74 --file "$work/no-waiting-for.json" </dev/null)"
waiting_on "Should pid always win?" "$blocked_session"
check "watch: blocked with no waitingFor and no Waiting on: is a question" "blocked question
cwd /work/project
needs clarify: should pid always win?" "$(sh "$scripts/watch.sh" --id 91a06a74 --file "$work/no-waiting-for.json" </dev/null)"
waiting_on "Committed on main.

**Should pid always win, or only for a live session?**" "$blocked_session"
check "watch: blocked, last text ends on a bold question" "blocked question
cwd /work/project
needs clarify: should pid always win?" "$(sh "$scripts/watch.sh" --id 91a06a74 --file "$work/no-waiting-for.json" </dev/null)"
# claude agents can mark a finished worker blocked on a decision its report
# only quotes, such as the last line of a draft ticket. Its last text ends on
# a statement, not a question to the maintainer, so it is done (#114).
jq '.needs = "decide whether edit and delete need their own action"' "$fixtures/job-state.json" >"$cfg/jobs/91a06a74/state.json"
waiting_on "Captured. One finding is unposted; its draft body:

> Decide whether edit and delete need their own action or a refusal, and whether to name those two mutations.

The next phase does not need this session, so \`/clear\` is the right boundary." "$blocked_session"
check "watch: a report quoting a decision is done" "done
cwd /work/project
note claude agents said blocked" "$(sh "$scripts/watch.sh" --id 91a06a74 --file "$work/no-waiting-for.json" </dev/null)"
waiting_on "Captured. Draft body for the unposted finding:

Decide whether edit and delete need their own action or a refusal, and whether to name those two mutations." "$blocked_session"
check "watch: a report ending on a decision statement is done" "done
cwd /work/project
note claude agents said blocked" "$(sh "$scripts/watch.sh" --id 91a06a74 --file "$work/no-waiting-for.json" </dev/null)"
jq '.needs = "clarify: should pid always win?"' "$fixtures/job-state.json" >"$cfg/jobs/91a06a74/state.json"
# A row that names what it waits for is read as before.
waiting_on "\`Waiting on: git push origin main\`" "$blocked_session"
check "watch: blocked with a waitingFor ignores Waiting on:" "blocked permission prompt
cwd /work/project
needs clarify: should pid always win?" "$(watch_file blocked-permission-prompt 91a06a74)"
command rm -rf "$cfg/jobs/91a06a74"
# A worker that entered a worktree has its transcript in the worktree's folder.
transcript turn-ended -work-project--claude-worktrees-issue-66
check "watch: transcript found in a worktree's folder" "done
cwd /work/project
note claude agents still said working" "$(watch_file working-idle 9121ff49)"
# status busy means mid-turn, whatever the transcript says.
transcript turn-ended -work-project c2a368ee-c513-484c-83d3-581830e209a5
check "watch: busy is working whatever the transcript says" "working
cwd /work/project" "$(watch_file working-busy c2a368ee)"
# Right after resume.sh, the transcript's last row is still the turn_duration
# that ended the previous turn. With --after (the epoch resume.sh printed),
# only a turn end stamped at or after it counts (#122).
stamped() { # <turn_duration timestamp, or empty to leave them> [fixture] [jq filter] [$w for it] [session id] -- the fixture (turn-ended), its turn_duration rows stamped, then the filter
    dir="$cfg/projects/-work-project"
    command rm -rf "$cfg/projects"; mkdir -p "$dir"
    jq -c --arg t "$1" --arg w "${4:-}" "if \$t != \"\" and .subtype == \"turn_duration\" then .timestamp = \$t else . end | ${3:-.}" \
        "$transcripts/${2:-turn-ended}.jsonl" >"$dir/${5:-9121ff49-5e25-43f0-bf48-307db0776c36}.jsonl"
}
watch_after() { # <--after value> -- watch.sh --after on the working-idle fixture
    sh "$scripts/watch.sh" --id 9121ff49 --after "$1" --file "$fixtures/working-idle.json" </dev/null 2>&1
}
after=1790000000 # 2026-09-21T14:13:20Z
stamped 2026-09-21T14:13:19.950Z
check "watch: a turn end before --after is the previous turn's, still working" "working
cwd /work/project" "$(watch_after "$after")"
stamped 2026-09-21T14:13:20.004Z
check "watch: a turn end at or after --after is done" "done
cwd /work/project
note claude agents still said working" "$(watch_after "$after")"
stamped 2026-09-21T14:15:02Z
check "watch: a turn end stamped without fractions after --after is done" "done
cwd /work/project
note claude agents still said working" "$(watch_after "$after")"
out=$(watch_after soon)
check "watch: --after needs epoch seconds" "1
Error: --after needs epoch seconds, not 'soon'" "$?
$out"
# claude agents can still show the previous turn's done for a moment after
# the wake; with --after, the list's done needs a turn end as late (#126).
done_after() { # <--after value> -- watch.sh --after on the done fixture
    sh "$scripts/watch.sh" --id 9121ff49 --after "$1" --file "$fixtures/done.json" </dev/null 2>&1
}
stamped 2026-09-21T14:13:19.950Z
check "watch: a listed done whose turn ended before --after is working" "working
cwd /work/project" "$(done_after "$after")"
stamped 2026-09-21T14:13:20.004Z
check "watch: a listed done whose turn ended at or after --after is done" "done
cwd /work/project" "$(done_after "$after")"
command rm -rf "$cfg/projects"
check "watch: a listed done with no transcript found is done" "done
cwd /work/project" "$(done_after "$after")"
# The list's done is gated on time only: a turn that ended at or after
# --after with agents pending still lets the list's done stand.
stamped 2026-09-21T14:15:02.000Z waiting-on-agents
check "watch: a listed done whose late turn end has agents pending is done" "done
cwd /work/project" "$(done_after "$after")"
# A `Waiting on:` line the previous turn wrote is not what the resumed turn
# waits on: with --after, only text stamped at or after it is read (#126).
stamped_waiting() { # <text time> -- turn-ended ending on a Waiting on: line stamped then, its turn end after --after
    stamped 2026-09-21T14:15:02.000Z turn-ended 'if .type == "assistant" and .message.content == [{"type": "text"}]
        then .message.content[0].text = "`Waiting on: git push origin main`" | .timestamp = $w else . end' "$1"
}
stamped_waiting 2026-09-21T14:13:19.950Z
check "watch: a Waiting on: line stamped before --after is not read" "done
cwd /work/project" "$(done_after "$after")"
stamped_waiting 2026-09-21T14:15:01.500Z
check "watch: a Waiting on: line stamped at or after --after is read" "blocked input needed
cwd /work/project
needs git push origin main" "$(done_after "$after")"
# The list can still show the previous turn's blocked question for a moment
# after the wake; with --after, it needs assistant text as late (#127).
mkdir -p "$cfg/jobs/91a06a74"
jq '.needs = "clarify: should pid always win?"' "$fixtures/job-state.json" >"$cfg/jobs/91a06a74/state.json"
asked_at() { # <text time, or empty for none stamped> -- turn-ended for the blocked session, ending on a question stamped then
    stamped "" turn-ended 'if .type == "assistant" and .message.content == [{"type": "text"}]
        then .message.content[0].text = "Should pid always win?" | (if $w == "" then . else .timestamp = $w end) else . end' "$1" "$blocked_session"
}
question_after() { # <agents json> -- watch.sh --after on it for the blocked session
    sh "$scripts/watch.sh" --id 91a06a74 --after "$after" --file "$1" </dev/null 2>&1
}
asked_at ""
check "watch: a listed question with no stamped text after --after is working" "working
cwd /work/project" "$(question_after "$work/no-waiting-for.json")"
asked_at 2026-09-21T14:13:19.950Z
check "watch: a listed question whose text is before --after is working" "working
cwd /work/project" "$(question_after "$work/no-waiting-for.json")"
asked_at 2026-09-21T14:13:20.004Z
check "watch: a listed question whose text is at or after --after stands" "blocked question
cwd /work/project
needs clarify: should pid always win?" "$(question_after "$work/no-waiting-for.json")"
asked_at 2026-09-21T14:13:19.950Z
check "watch: a blocked state naming its waitingFor is kept with --after" "blocked permission prompt
cwd /work/project
needs clarify: should pid always win?" "$(question_after "$fixtures/blocked-permission-prompt.json")"
command rm -rf "$cfg/projects"
check "watch: a listed question with no transcript found stands with --after" "blocked question
cwd /work/project
needs clarify: should pid always win?" "$(question_after "$work/no-waiting-for.json")"
command rm -rf "$cfg/jobs/91a06a74"

# With --dir, a working worker whose cwd has left the Project folder (it
# entered a worktree) is reported at once. --dir must name a real folder, so
# these fixtures are rewritten from /work/project to one.
project="$work/project"
mkdir -p "$project"
in_project() { # <fixture> -- its path, with /work/project rewritten to $project
    jq --arg d "$project" '[.[] | .cwd |= (if . then sub("^/work/project"; $d) else . end)]' \
        "$fixtures/$1.json" >"$work/$1.in-project.json"
    echo "$work/$1.in-project.json"
}
watch_in_project() { # <fixture> <id> -- watch.sh --dir $project on that fixture
    sh "$scripts/watch.sh" --id "$2" --dir "$project" --file "$(in_project "$1")" </dev/null
}
check "watch --dir: working in a worktree is moved" "moved
cwd $project/.claude/worktrees/issue-66" "$(watch_in_project working-moved c2a368ee)"
check "watch --dir: working in the folder is working" "working
cwd $project" "$(watch_in_project working-busy c2a368ee)"
check "watch --dir: done is not moved" "done
cwd $project" "$(watch_in_project done 9121ff49)"
check "watch: without --dir, a worktree cwd is working" "working
cwd /work/project/.claude/worktrees/issue-66" "$(watch_file working-moved c2a368ee)"
out=$(sh "$scripts/watch.sh" --id c2a368ee --dir "$work/missing" --file "$fixtures/working-busy.json" </dev/null 2>&1)
check "watch --dir: missing folder exits 1" "1" "$?"
check "watch --dir: missing folder says so" "Error: not a directory: $work/missing" "$out"

# With --since, a worktree or branch made in the Project's repo after the
# snapshot is reported, whatever the worker's cwd: a worker with EnterWorktree
# denied ran `git worktree add` from Bash and kept its cwd in the folder.
project_git() { # <git args> -- git in $project, its output dropped, errors shown
    git -C "$project" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null
}
project_git init -b main
echo seed >"$project/README"
# The tracker docs launch.sh requires (#140).
tracker_docs() { # <dir> -- write the two tracker docs there
    mkdir -p "$1/docs/agents"
    echo '# Issue tracker: GitHub' >"$1/docs/agents/issue-tracker.md"
    echo '# Triage labels' >"$1/docs/agents/triage-labels.md"
}
tracker_docs "$project"
project_git add README docs
project_git commit -m seed
project_git branch older
project_git worktree add -q "$work/kept" -b kept
sh "$scripts/watch.sh" --dir "$project" --snapshot </dev/null >"$work/since"
check "snapshot: head, branch, worktrees and refs" "head $(git -C "$project" rev-parse HEAD)
branch main
worktree $project
worktree $work/kept
ref kept $(git -C "$project" rev-parse HEAD)
ref main $(git -C "$project" rev-parse HEAD)
ref older $(git -C "$project" rev-parse HEAD)" "$(command cat "$work/since")"
watch_since() { # <fixture> <id> -- watch.sh --dir $project --since on that fixture
    sh "$scripts/watch.sh" --id "$2" --dir "$project" --since "$work/since" --file "$(in_project "$1")" </dev/null
}
check "watch --since: nothing made is working" "working
cwd $project" "$(watch_since working-busy c2a368ee)"
# Commits on the default branch in the folder are where they belong.
echo more >>"$project/README"
project_git commit -am "Add more"
check "watch --since: commits on the folder's branch are working" "working
cwd $project" "$(watch_since working-busy c2a368ee)"
project_git worktree add -q "$project/.wt-iso" -b iso-test
echo hi >"$project/.wt-iso/hello.txt"
git -C "$project/.wt-iso" add hello.txt
git -C "$project/.wt-iso" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -m "Add hello.txt"
made="worktree $project/.wt-iso
branch iso-test
commit $(git -C "$project" rev-parse --short iso-test) Add hello.txt"
check "watch --since: a worktree made from Bash is moved" "moved
cwd $project
$made" "$(watch_since working-busy c2a368ee)"
check "watch --since: done with a worktree made is moved" "moved
cwd $project
$made" "$(watch_since done 9121ff49)"
check "watch --since: blocked keeps its state and names the worktree" "blocked permission prompt
cwd $project
$made" "$(watch_since blocked-permission-prompt 91a06a74)"
check "watch --since: stopped keeps its state and names the worktree" "stopped
cwd $project
$made" "$(watch_since stopped c2a368ee)"
project_git worktree remove --force "$project/.wt-iso"
project_git branch -D iso-test
# A branch the worker checks out and commits on in the folder counts too.
project_git checkout -q older
project_git commit --allow-empty -m "On older"
check "watch --since: a branch checked out in the folder is moved" "moved
cwd $project
branch older
commit $(git -C "$project" rev-parse --short older) On older" "$(watch_since working-busy c2a368ee)"
project_git checkout -q main
project_git branch -f older "$(sed -n 's/^head //p' "$work/since")"
git -C "$work/kept" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m "On kept"
check "watch --since: commits on an older worktree's branch are moved" "moved
cwd $project
branch kept
commit $(git -C "$project" rev-parse --short kept) On kept" "$(watch_since working-busy c2a368ee)"
# A parked worker leaves its work on a branch parked-<n>: it stays parked,
# with the branch listed, not moved (#158).
waiting_on "Parked: Should pid always win?"
check "watch --since: a parked worker's branch keeps it parked" "parked
cwd $project
question Should pid always win?
branch kept
commit $(git -C "$project" rev-parse --short kept) On kept" "$(watch_since done 9121ff49)"
command rm -rf "$cfg/projects"
# A park in progress makes parked-<n> for the worker's own ticket, which
# --ticket names, before its turn ends on `Parked:`: the branch alone is not
# a move (#260). A fresh snapshot keeps these checks clear of the `kept`
# branch's commit above.
sh "$scripts/watch.sh" --dir "$project" --snapshot </dev/null >"$work/since-park"
watch_park() { # <fixture> <id> [option]... -- watch.sh --since the fresh snapshot
    f=$1 i=$2; shift 2
    sh "$scripts/watch.sh" --id "$i" --dir "$project" --since "$work/since-park" "$@" \
        --file "$(in_project "$f")" </dev/null
}
project_git branch parked-158
project_git checkout -q parked-158
project_git commit --allow-empty -m "Parked work"
project_git checkout -q main
parked_made="branch parked-158
commit $(git -C "$project" rev-parse --short parked-158) Parked work"
check "watch --since: a park in progress on parked-<own ticket> is working" "working
cwd $project
$parked_made" "$(watch_park working-busy c2a368ee --ticket 158)"
check "watch --since: --ticket takes a leading #" "working
cwd $project
$parked_made" "$(watch_park working-busy c2a368ee --ticket '#158')"
waiting_on "Parked: Should pid always win?"
check "watch --since: a park on parked-<own ticket> that ended is parked" "parked
cwd $project
question Should pid always win?
$parked_made" "$(watch_park done 9121ff49 --ticket 158)"
command rm -rf "$cfg/projects"
# Only a park in progress is exempt: a turn that made parked-<own ticket> and
# ended on anything but `Parked:` left the branch for no park, so it is moved.
check "watch --since: a turn ended not parked, after parked-<own ticket>, is moved" "moved
cwd $project
$parked_made" "$(watch_park done 9121ff49 --ticket 158)"
out=$(watch_park working-busy c2a368ee --ticket '#' 2>&1)
check "watch: --ticket needs a number after its #" "1 Error: --ticket needs the ticket's number or its <feature-slug>#<NN> id, not ''" "$? $out"
check "watch --since: without --ticket, parked-158 is moved" "moved
cwd $project
$parked_made" "$(watch_park working-busy c2a368ee)"
check "watch --since: parked-158 is moved for another ticket" "moved
cwd $project
$parked_made" "$(watch_park working-busy c2a368ee --ticket 15)"
out=$(watch_park working-busy c2a368ee --ticket 15x 2>&1)
check "watch: --ticket needs a number" "1 Error: --ticket needs the ticket's number or its <feature-slug>#<NN> id, not '15x'" "$? $out"
project_git branch -m parked-158 parked-159
check "watch --since: parked-<another ticket> is moved" "moved
cwd $project
branch parked-159
commit $(git -C "$project" rev-parse --short parked-159) Parked work" "$(watch_park working-busy c2a368ee --ticket 158)"
# A Local Markdown id parks on parked-<feature-slug>-<NN> (#235).
project_git branch -m parked-159 parked-api-02
check "watch --since: a park in progress on parked-<feature-slug>-<NN> is working" "working
cwd $project
branch parked-api-02
commit $(git -C "$project" rev-parse --short parked-api-02) Parked work" "$(watch_park working-busy c2a368ee --ticket 'api#02')"
check "watch --since: parked-api-02 is moved for api#03" "moved" "$(watch_park working-busy c2a368ee --ticket 'api#03' | head -n 1)"
project_git branch -m parked-api-02 parked-158
project_git branch side
project_git checkout -q side
project_git commit --allow-empty -m "On side"
project_git checkout -q main
check "watch --since: another branch beside parked-<own ticket> is moved" "moved
cwd $project
$parked_made
branch side
commit $(git -C "$project" rev-parse --short side) On side" "$(watch_park working-busy c2a368ee --ticket 158)"
project_git branch -D parked-158 side
# A detached worktree's commits are on no branch, so they follow its line.
project_git worktree add -q --detach "$project/.wt-detached"
git -C "$project/.wt-detached" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m "Detached"
check "watch --since: a detached worktree lists its commits" "moved
cwd $project
worktree $project/.wt-detached
commit $(git -C "$project/.wt-detached" rev-parse --short HEAD) Detached
branch kept
commit $(git -C "$project" rev-parse --short kept) On kept" "$(watch_since working-busy c2a368ee)"
project_git worktree remove --force "$project/.wt-detached"
# A worktree locked with a reason starting `claude agent bridge-` is a
# session the Claude app started in the Project during the run, not the
# worker: it is listed as `other <path>`, and neither it nor its branch
# turns a working or done worker into moved. A fresh snapshot keeps this
# check clear of the `kept` branch's commit added above.
sh "$scripts/watch.sh" --dir "$project" --snapshot </dev/null >"$work/since-bridge"
watch_since_bridge() { # <fixture> <id> -- watch.sh --dir $project --since on a fresh snapshot
    sh "$scripts/watch.sh" --id "$2" --dir "$project" --since "$work/since-bridge" --file "$(in_project "$1")" </dev/null
}
bridge="$project/.claude/worktrees/bridge-x"
project_git worktree add -q -b bridge-x "$bridge"
git -C "$bridge" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m "Bridge commit"
project_git worktree lock --reason 'claude agent bridge-x (pid 1)' "$bridge"
check "watch --since: a Claude-app bridge worktree is not moved" "working
cwd $project
other $bridge" "$(watch_since_bridge working-busy c2a368ee)"
check "watch --since: a bridge worktree leaves done alone too" "done
cwd $project
other $bridge" "$(watch_since_bridge done 9121ff49)"
# Unlocked, or locked for another reason, it is still moved.
project_git worktree unlock "$bridge"
check "watch --since: an unlocked worktree in a bridge path is still moved" "moved
cwd $project
worktree $bridge
branch bridge-x
commit $(git -C "$bridge" rev-parse --short HEAD) Bridge commit" "$(watch_since_bridge working-busy c2a368ee)"
project_git worktree lock --reason 'something else' "$bridge"
check "watch --since: locked for another reason is still moved" "moved
cwd $project
worktree $bridge
branch bridge-x
commit $(git -C "$bridge" rev-parse --short HEAD) Bridge commit" "$(watch_since_bridge working-busy c2a368ee)"
project_git worktree unlock "$bridge"
project_git worktree remove --force "$bridge"
project_git branch -D bridge-x
out=$(sh "$scripts/watch.sh" --dir "$project" --since "$work/missing" --id c2a368ee --file "$(in_project working-busy)" </dev/null 2>&1)
check "watch --since: missing snapshot exits 1" "1" "$?"
check "watch --since: missing snapshot says so" "Error: no such snapshot: $work/missing" "$out"
sh "$scripts/watch.sh" --since "$work/since" --id c2a368ee --file "$(in_project working-busy)" </dev/null >/dev/null 2>&1
check "watch --since: needs --dir" "1" "$?"
sh "$scripts/watch.sh" --snapshot </dev/null >/dev/null 2>&1
check "watch --snapshot: needs --dir" "1" "$?"
sh "$scripts/watch.sh" --snapshot --dir "$work/not-a-repo" </dev/null >/dev/null 2>&1
check "watch --snapshot: not a repo exits 1" "1" "$?"

# --- fake claude -----------------------------------------------------------
fake="$work/fake"
mkdir -p "$work/bin" "$fake"
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
fake="$FAKE_DIR"
case "$1" in
    agents)
        n=$(command cat "$fake/count" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" >"$fake/count"
        [ -n "${FAKE_AGENTS_FAIL:-}" ] && { echo "daemon unreachable" >&2; exit 1; }
        # FAKE_AGENTS_HANG=N: the first N reads hang, ignoring every signal
        # but KILL, as a real `claude agents` call did for 14h40m (#240).
        # The sleep runs through a link in this run's folder, so the check
        # after it counts only this run's hung read (#250).
        if [ -n "${FAKE_AGENTS_HANG:-}" ] && [ "$n" -le "$FAKE_AGENTS_HANG" ]; then
            trap '' TERM ALRM HUP INT; printf '[{"partial'; "$FAKE_HANG_SLEEP" 601
        fi
        [ -z "${FAKE_GROW:-}" ] || echo '{}' >>"$FAKE_GROW"
        f=$(sed -n "${n}p" "$fake/seq"); [ -n "$f" ] || f=$(tail -n 1 "$fake/seq")
        if [ -f "$fake/roster-seq" ]; then
            r=$(sed -n "${n}p" "$fake/roster-seq"); [ -n "$r" ] || r=$(tail -n 1 "$fake/roster-seq")
            mkdir -p "$CLAUDE_CONFIG_DIR/daemon"; printf '%s\n' "$r" >"$CLAUDE_CONFIG_DIR/daemon/roster.json"
        fi
        command cat "$f" ;;
    stop) echo "stop $2" >>"$fake/calls"; echo "stopped $2" ;;
    rm) echo "rm $2" >>"$fake/calls"
        [ -n "${FAKE_RM_FAIL:-}" ] && { echo "cannot remove $2" >&2; exit 1; }
        echo "removed $2" ;;
    --bg)
        if [ "${2:-}" = --resume ]; then
            m=$(command cat "$fake/resumes" 2>/dev/null || echo 0); m=$((m + 1)); echo "$m" >"$fake/resumes"
            echo "resume after $(command cat "$fake/count" 2>/dev/null || echo 0) reads" >>"$fake/calls"
            printf '%s\n' "$@" >"$fake/resume-args"; pwd -P >"$fake/cwd"; date +%s >"$fake/resume-at"
            echo "${CLAUDE_CONFIG_DIR-unset}" >"$fake/env"
            r=$(sed -n "${m}p" "$fake/resume-out")
            echo "Starting background service…"
            case $r in
                woke) echo "note: woke session c2a368ee with its saved options (--disallowedTools, --permission-mode, --model)."
                      echo "backgrounded · c2a368ee" ;;
                copy\ *) echo "note: session c2a368ee is already running in the background, so this started a copy as ${r#copy }. \`claude attach c2a368ee\` opens the original."
                      echo "backgrounded · ${r#copy }" ;;
                *) echo "$r" ;;
            esac
            exit 0
        fi
        printf '%s\n' "$@" >"$fake/args"; pwd -P >"$fake/cwd"
        echo "${CLAUDE_CONFIG_DIR-unset}" >"$fake/env"
        if [ -n "${FAKE_BG_OUT+x}" ]; then printf '%s\n' "$FAKE_BG_OUT"; exit 0; fi
        # A named session's line ends with its name, and with FORCE_COLOR
        # set the id is colored, as 2.1.288 printed for `claude --bg --name`.
        asp=""; effort=""; name=""; add=""; settings=""; prev=""
        for a in "$@"; do
            [ "$prev" = --append-system-prompt ] && asp=$a
            [ "$prev" = --settings ] && settings=$a
            [ "$prev" = --add-dir ] && add=$a
            [ "$prev" = --effort ] && effort=$a
            [ "$prev" = --name ] && name=$a
            prev=$a
        done
        echo "Starting background service…"
        if [ -n "$name" ]; then printf 'backgrounded · \033[36mc2a368ee\033[39m · %s\n' "$name"
        else echo "backgrounded · c2a368ee"; fi
        if [ -z "${FAKE_NO_STATE:-}" ]; then
            # The daemon records --append-system-prompt first in the
            # job's flags, as a live launch with it did (#88).
            # It records --effort too, as a live `claude --bg --effort
            # medium` job did on 2.1.286, and --name, with the name in
            # .name, as a live `claude --bg --name` job did on 2.1.288.
            mkdir -p "$CLAUDE_CONFIG_DIR/jobs/c2a368ee"
            # It records --add-dir, as a live `claude --bg --add-dir` job
            # did on 2.1.292 (#125). It records the --settings value the
            # launch passed, claudeMdExcludes included, as a live job with
            # them in its settings did on 2.1.296 (#133).
            jq --arg cfg "$CLAUDE_CONFIG_DIR" --arg cwd "$(pwd -P)" --arg asp "$asp" --arg effort "$effort" --arg name "$name" --arg add "$add" --arg settings "$settings" \
                ".cwd = \$cwd | .providerEnv.CLAUDE_CONFIG_DIR = \$cfg
                 | if \$settings != \"\" then .respawnFlags |= (index(\"--settings\") as \$i | if \$i then .[\$i + 1] = \$settings else . end) else . end
                 | if \$asp != \"\" then .respawnFlags = [\"--append-system-prompt\", \$asp] + .respawnFlags else . end
                 | if \$effort != \"\" then .respawnFlags += [\"--effort\", \$effort] else . end
                 | if \$name != \"\" then .respawnFlags += [\"--name\", \$name] | .name = \$name | .nameSource = \"user\" else . end
                 | if \$add != \"\" then .respawnFlags += [\"--add-dir\", \$add] else . end
                 ${FAKE_STATE_FILTER:-}" \
                "$FAKE_JOB" >"$CLAUDE_CONFIG_DIR/jobs/c2a368ee/state.json"
        fi ;;
    *) echo "fake claude: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/claude"
# A fake that is not found first would send these launches to the real
# claude, so stop before any of them runs.
if [ "$(PATH="$work/bin:$PATH" command -v claude)" != "$work/bin/claude" ]; then
    echo "FAIL fake claude is not first on PATH; not running the rest" >&2
    exit 1
fi
# The settle-time cases run on a fake clock (#92), behind the fake claude
# as resume() and stop_worker() put it.
. "$root/tests/fake-clock.sh"
fake_clock_install "$work/clock"
if [ "$(PATH="$work/bin:$work/clock:$PATH" command -v date) $(PATH="$work/bin:$work/clock:$PATH" command -v sleep)" != "$work/clock/date $work/clock/sleep" ]; then
    echo "FAIL the fake clock is not first on PATH; not running the rest" >&2
    exit 1
fi
# launch.sh reads the ticket's title with `gh issue view` in the Project
# folder; the fake serves FAKE_GH_TITLE, or fails with FAKE_GH_FAIL.
cat >"$work/bin/gh" <<'EOF'
#!/bin/sh
# FAKE_GH_99 names a log: a call is logged there and exits 99, as a Local
# Markdown tracker's launch must make none (#235).
[ -z "${FAKE_GH_99:-}" ] || { printf '%s\n' "$*" >>"$FAKE_GH_99"; exit 99; }
printf '%s\n' "$*" >"$FAKE_DIR/gh-args"; pwd -P >"$FAKE_DIR/gh-cwd"
[ -z "${FAKE_GH_FAIL:-}" ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
case "$1 $2" in
    "issue view") printf '%s\n' "${FAKE_GH_TITLE-Add the thing}" ;;
    *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"
if [ "$(PATH="$work/bin:$PATH" command -v gh)" != "$work/bin/gh" ]; then
    echo "FAIL fake gh is not first on PATH; not running the rest" >&2
    exit 1
fi
# The job a launch writes carries launch.sh's --settings, as the job of a
# live launch with that flag did on Claude Code 2.1.286, and its tool deny
# list and --no-chrome, as a live `claude --bg` job recorded them on 2.1.289.
jq '.respawnFlags = ["--disallowedTools", "EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback", "--no-chrome", "--settings", "{\"worktree\":{\"bgIsolation\":\"none\"}}"] + .respawnFlags[2:]' \
    "$fixtures/job-state.json" >"$work/job-launched.json"
ln -s /bin/sleep "$work/hang-sleep"
export FAKE_DIR="$fake" FAKE_JOB="$work/job-launched.json" FAKE_HANG_SLEEP="$work/hang-sleep"
reset_fake() { command rm -rf "$fake" "$cfg/jobs" "$cfg/daemon"; mkdir -p "$fake"; }

# --- watch.sh polling -----------------------------------------------------
poll() { # <id> <fixture>... -- watch.sh's output over that sequence
    id=$1; shift
    reset_fake
    for f in "$@"; do echo "$fixtures/$f.json"; done >"$fake/seq"
    PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id "$id" --interval 0 --timeout 30 </dev/null
}
check "poll: working until done" "done
cwd /work/project" "$(poll 9121ff49 working-idle working-idle done)"
check "poll: read the list each round" "3" "$(command cat "$fake/count")"
check "poll: working until blocked" "blocked input needed
cwd /work/project" "$(poll c2a368ee working-busy blocked-input-needed)"
check "poll: stops at stopped" "stopped
cwd /work/project" "$(poll c2a368ee working-busy stopped)"
transcript turn-ended
check "poll: stops when the transcript says the turn ended" "done
cwd /work/project
note claude agents still said working" "$(poll 9121ff49 working-idle working-idle)"
check "poll: stopped at the first such round" "1" "$(command cat "$fake/count")"
# After a resume, the previous turn's end keeps the watch polling, here
# until the worker leaves the list (#122, #126).
stamped 2026-09-21T14:13:19.950Z
reset_fake
for f in working-idle done working-busy; do echo "$fixtures/$f.json"; done >"$fake/seq"
check "poll --after: an earlier turn end keeps polling" "gone" \
    "$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id 9121ff49 --after "$after" --interval 0 --timeout 30 </dev/null)"
check "poll --after: read the list each round" "3" "$(command cat "$fake/count")"
command rm -rf "$cfg/projects"

reset_fake
printf '%s\n' "$(in_project working-busy)" "$(in_project working-moved)" "$(in_project done)" >"$fake/seq"
check "poll --dir: stops when the worker moves" "moved
cwd $project/.claude/worktrees/issue-66" \
    "$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --dir "$project" --interval 0 --timeout 30 </dev/null)"
check "poll --dir: stopped at the round it moved" "2" "$(command cat "$fake/count")"

# Each return with --dir appends `ID <time> <state>` to the checkout's
# mp-supervise-watched, for record.sh's watch delay (#182); the output is
# unchanged. A poll still working, and a timeout, append nothing.
watched=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-watched)
command rm -f "$watched"
reset_fake
printf '%s\n' "$(in_project working-idle)" "$(in_project done)" >"$fake/seq"
check "poll --dir: a return's output is unchanged by its record" "done
cwd $project" \
    "$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id 9121ff49 --dir "$project" --interval 0 --timeout 30 </dev/null)"
check "poll --dir: a return appends one line, id, time and state" "1" \
    "$(grep -cE '^9121ff49 [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z done$' "$watched" 2>/dev/null)"
check "poll --dir: only the return is recorded" "1" "$(wc -l <"$watched" 2>/dev/null | tr -d ' ')"
reset_fake
in_project blocked-input-needed >"$fake/seq"
PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --dir "$project" --interval 0 --timeout 30 </dev/null >/dev/null
check "poll --dir: a blocked return records its whole state" "c2a368ee blocked input needed" \
    "$(sed -n '2s/ [^ ]*Z / /p' "$watched" 2>/dev/null)"
reset_fake
in_project working-busy >"$fake/seq"
PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --dir "$project" --interval 1 --timeout 1 </dev/null >/dev/null
check "poll --dir: a timeout records nothing" "2" "$(wc -l <"$watched" 2>/dev/null | tr -d ' ')"
# A record that cannot be written is a note on stderr; the output and exit
# status stay as they are.
command rm -f "$watched"; mkdir "$watched"
reset_fake
in_project done >"$fake/seq"
out=$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id 9121ff49 --dir "$project" --interval 0 --timeout 30 </dev/null 2>"$work/watched-err"); rc=$?
check "poll --dir: an unwritten record keeps the output" "done
cwd $project" "$out"
check "poll --dir: an unwritten record keeps the exit status" "0" "$rc"
check "poll --dir: an unwritten record is a note on stderr" "1" "$(grep -c "^note the watch's return was not recorded in $watched" "$work/watched-err")"
rmdir "$watched"

# The kept worktree's branch has a commit since the snapshot (above).
reset_fake
in_project working-busy >"$fake/seq"
check "poll --since: stops at a branch made since the snapshot" "moved
cwd $project
branch kept
commit $(git -C "$project" rev-parse --short kept) On kept" \
    "$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --dir "$project" --since "$work/since" --interval 0 --timeout 30 </dev/null)"
check "poll --since: stopped at the first round" "1" "$(command cat "$fake/count")"

reset_fake
echo "$fixtures/working-busy.json" >"$fake/seq"
out=$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --interval 1 --timeout 1 </dev/null)
rc=$?
check "poll: timeout exits 124" "124" "$rc"
check "poll: timeout prints the last state" "working
cwd /work/project" "$out"

reset_fake
echo "$fixtures/done.json" >"$fake/seq"
out=$( (export FAKE_AGENTS_FAIL=1; PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id 9121ff49 --interval 0 --timeout 5 </dev/null 2>/dev/null) )
rc=$?
check "poll: failing agents command exits 1" "1" "$rc"
check "poll: failing agents command is not gone" "" "$out"

# A read that hangs (#240) is ended at agents.sh's limit and counts as one
# failed poll: the next poll reads the real state. Hung reads 3 times in a
# row exit 1, naming the hung call, within the limits and the polls
# between them. Timed through a 2>&1 capture.
reset_fake
echo "$fixtures/done.json" >"$fake/seq"
t0=$(date +%s)
out=$( (export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=1; PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id 9121ff49 --interval 1 --timeout 30 </dev/null 2>&1) ); rc=$?
t1=$(date +%s)
check "poll: a hung read is read again at the next poll" "0 done
cwd /work/project" "$rc $out"
check "poll: a hung read costs its limit and one poll" "yes" "$( [ $((t1 - t0)) -le 4 ] && echo yes || echo "no, $((t1 - t0))s")"
reset_fake
echo "$fixtures/done.json" >"$fake/seq"
t0=$(date +%s)
out=$( (export FAKE_AGENTS_HANG=99 MP_AGENTS_TIMEOUT=1; PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id 9121ff49 --interval 1 --timeout 30 </dev/null 2>&1) ); rc=$?
t1=$(date +%s)
check "poll: reads hung 3 times in a row exit 1 naming the call" "1 Error: claude agents --json --all did not answer in 1s, 3 times in a row" "$rc $out"
check "poll: hung reads exit within 3 limits and 2 polls" "yes" "$( [ $((t1 - t0)) -le 7 ] && echo yes || echo "no, $((t1 - t0))s")"
check "poll: nothing of a hung read is left running" "0" "$(hung_count)"
hung_kill

# --stall (#58): a transcript that never grows across polls is reported as
# a hang, left running, well before the outer --timeout.
reset_fake
transcript just-launched -work-project c2a368ee-c513-484c-83d3-581830e209a5
echo "$fixtures/working-busy.json" >"$fake/seq"
out=$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --interval 1 --timeout 30 --stall 1 </dev/null)
rc=$?
check "poll --stall: exits 0, worker left running" "0" "$rc"
check "poll --stall: reports hang, with cwd" "hang
cwd /work/project" "$(printf '%s\n' "$out" | sed -n '1,2p')"
check "poll --stall: a note names how long with no growth" "1" \
    "$(printf '%s\n' "$out" | grep -cE '^note its transcript has not grown in [0-9]+s$')"

# A --stall longer than --timeout never fires; the outer timeout still does.
reset_fake
transcript just-launched -work-project c2a368ee-c513-484c-83d3-581830e209a5
echo "$fixtures/working-busy.json" >"$fake/seq"
out=$(PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --interval 1 --timeout 1 --stall 3600 </dev/null)
rc=$?
check "poll --stall: a high stall does not pre-empt the timeout" "124" "$rc"
check "poll --stall: the timeout still reports working, not hang" "working
cwd /work/project" "$out"
command rm -rf "$cfg/projects"

# --wait-blocked (#87): once the maintainer answers a blocked worker in
# claude attach, the list can go on saying blocked while the worker reads the
# answer. The watch goes on while the worker's transcript grows, and returns
# at its next state. A block is not waited on in silence: one whose turn has
# ended returns at once, with its needs line and how long it has waited, and
# one mid-turn (a question asked through a tool) returns once its transcript
# holds still between two polls. A permission prompt is waited on longer
# (#342, below).
wait_blocked() { # <fixture>... -- watch.sh --wait-blocked over that sequence for c2a368ee
    reset_fake
    mkdir -p "$cfg/jobs/c2a368ee"
    jq '.needs = "clarify: push now?"' "$fixtures/job-state.json" >"$cfg/jobs/c2a368ee/state.json"
    for f in "$@"; do echo "$fixtures/$f.json"; done >"$fake/seq"
    PATH="$work/bin:$PATH" sh "$scripts/watch.sh" --id c2a368ee --wait-blocked --interval 0 --timeout 30 </dev/null
}
blocked_c2=c2a368ee-c513-484c-83d3-581830e209a5
transcript mid-turn -work-project "$blocked_c2"
check "poll --wait-blocked: an answered worker is watched to its next state" "stopped
cwd /work/project" "$( (export FAKE_GROW="$cfg/projects/-work-project/$blocked_c2.jsonl"; wait_blocked blocked-input-needed blocked-input-needed working-busy stopped) )"
check "poll --wait-blocked: read the list each round" "4" "$(command cat "$fake/count")"
transcript mid-turn -work-project "$blocked_c2"
out=$(wait_blocked blocked-input-needed blocked-input-needed working-busy)
check "poll --wait-blocked: a block mid-turn that holds still returns at the second poll" "2" "$(command cat "$fake/count")"
check "poll --wait-blocked: with its needs line" "blocked input needed
cwd /work/project
needs clarify: push now?" "$(printf '%s\n' "$out" | sed -n '1,3p')"
check "poll --wait-blocked: and a note that it held still" "1" \
    "$(printf '%s\n' "$out" | sed -n '4,$p' | grep -cE '^note still blocked; its transcript has not grown in [0-9]+s$')"
stamped 2026-09-21T14:13:19.950Z turn-ended . "" "$blocked_c2"
out=$(wait_blocked blocked-input-needed working-busy)
check "poll --wait-blocked: a block whose turn ended returns at once" "1" "$(command cat "$fake/count")"
check "poll --wait-blocked: with its needs line, turn ended" "blocked input needed
cwd /work/project
needs clarify: push now?" "$(printf '%s\n' "$out" | sed -n '1,3p')"
check "poll --wait-blocked: and how long it has waited" "1" \
    "$(printf '%s\n' "$out" | sed -n '4,$p' | grep -cE '^note waiting since its turn ended at 2026-09-21T14:13:19Z, [0-9]+h [0-9]+m ago$')"
check "poll --wait-blocked: no other lines" "4" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
check "watch --wait-blocked --file: a block whose turn ended has the note" "1" \
    "$(sh "$scripts/watch.sh" --id c2a368ee --wait-blocked --file "$fixtures/blocked-input-needed.json" </dev/null | grep -c '^note waiting since its turn ended at ')"
check "watch --file: no note without --wait-blocked" "0" \
    "$(sh "$scripts/watch.sh" --id c2a368ee --file "$fixtures/blocked-input-needed.json" </dev/null | grep -c '^note waiting')"
transcript turn-ended -work-project "$blocked_c2"
check "poll --wait-blocked: a turn end with no time recorded says so" "note waiting since its turn ended, at a time its transcript does not record" \
    "$(wait_blocked blocked-input-needed | sed -n 4p)"
command rm -rf "$cfg/projects" "$cfg/jobs/c2a368ee"

# A permission prompt (#342) is waited on past its own time limit: Claude Code
# refuses an unanswered prompt of its removal check after 120 seconds, and the
# worker goes on. So the watch returns one still waiting only when the
# transcript has held still for --prompt-limit seconds (180), and a second
# prompt, one the maintainer was not told of, at once.
prompt_file="$cfg/projects/-work-project/91a06a74-3c17-4d7f-a012-61d07453d1c8.jsonl"
prompt_state="$cfg/jobs/91a06a74/state.json"
prompt_asks='approve Bash: rm -rf "$d"'
prompt_needs=$prompt_asks
prompt_row() { # <name> <jq edit of the worker's row>
    jq "map(if .id == \"91a06a74\" then $2 else . end)" "$fixtures/blocked-permission-prompt.json" >"$work/prompt-$1.json"
}
prompt_row blocked .
prompt_row working 'del(.waitingFor) | .status = "busy" | .state = "working"'
prompt_row stopped 'del(.waitingFor, .status, .pid) | .state = "stopped"'
# at_time <seconds> <command>: have the fake sleep run the command in the
# poll that ends at that time on the clock, before it moves the clock.
mkdir -p "$work/hooked"
printf '#!/bin/sh\n[ ! -f "%s" ] || . "%s"\nexec "%s" "$@"\n' "$work/on-sleep" "$work/on-sleep" "$work/clock/sleep" >"$work/hooked/sleep"
chmod +x "$work/hooked/sleep"
at_time() {
    printf 'if [ "$(cat "%s/now")" = %s ]; then %s; fi\n' "$work/clock" "$((fake_clock_start + $1))" "$2" >"$work/on-sleep"
}
prompt_watch() { # <options> <state>... -- a poll every 30 s, the last state repeated
    opts=$1; shift
    reset_fake
    mkdir -p "$cfg/jobs/91a06a74"
    jq --arg n "$prompt_needs" 'if $n == "" then . else .needs = $n end' "$fixtures/job-state.json" >"$prompt_state"
    for f in "$@"; do echo "$work/prompt-$f.json"; done >"$fake/seq"
    # shellcheck disable=SC2086
    on_clock env PATH="$work/bin:$work/hooked:$work/clock:$PATH" sh "$scripts/watch.sh" --id 91a06a74 --wait-blocked $opts --interval 30 --timeout 900 </dev/null
}
check "prompt: the hooked sleep is first on PATH" "$work/hooked/sleep" "$(PATH="$work/bin:$work/hooked:$work/clock:$PATH" command -v sleep)"
command rm -f "$work/on-sleep"
waiting='blocked permission prompt
cwd /work/project
needs approve Bash: rm -rf "$d"'
transcript mid-turn -work-project 91a06a74-3c17-4d7f-a012-61d07453d1c8
check "prompt: one that times out is watched to the worker's next state" "stopped
cwd /work/project" "$(prompt_watch "" blocked blocked blocked blocked blocked working stopped)"
check "prompt: timed out, the watch polled to that state" "180" "$(clock_slept)"
check "prompt: one that is answered is watched to the worker's next state" "stopped
cwd /work/project" "$(prompt_watch "" blocked blocked blocked working stopped)"
check "prompt: answered, the watch polled to that state" "120" "$(clock_slept)"
check "prompt: one still waiting at the limit returns with its needs and a note" "$waiting
note still blocked; its transcript has not grown in 180s" "$(prompt_watch "" blocked)"
check "prompt: still waiting, it returned at the limit" "180" "$(clock_slept)"
check "prompt: --prompt-limit sets the limit" "note still blocked; its transcript has not grown in 60s" \
    "$(prompt_watch "--prompt-limit 60" blocked | sed -n '$p')"
# The transcript grows once while the list says blocked throughout: the
# worker went on between two polls and asked for the same call again.
at_time 60 "echo '{}' >>'$prompt_file'"
check "prompt: a transcript that grew starts the wait over" "note still blocked; its transcript has not grown in 180s" \
    "$(prompt_watch "" blocked | sed -n '$p')"
check "prompt: grown, it returned the limit after the growth" "270" "$(clock_slept)"
command rm -f "$work/on-sleep"
check "prompt: a second one after the worker went on returns with no note" "$waiting" "$(prompt_watch "" blocked blocked working blocked)"
check "prompt: second, it returned at its first poll" "90" "$(clock_slept)"
at_time 60 "jq '.needs = \"approve Bash: mkdir x\"' '$prompt_state' >'$work/needs' && mv -f '$work/needs' '$prompt_state'"
check "prompt: one that asks something else returns with no note" "blocked permission prompt
cwd /work/project
needs approve Bash: mkdir x" "$(prompt_watch "" blocked)"
check "prompt: something else, it returned at its first poll" "90" "$(clock_slept)"
# An answer can clear the job's needs before the list leaves blocked.
at_time 60 "jq 'del(.needs)' '$prompt_state' >'$work/needs' && mv -f '$work/needs' '$prompt_state'"
check "prompt: one whose needs is cleared is no second prompt" "stopped" \
    "$(prompt_watch "" blocked blocked blocked blocked working stopped | sed -n 1p)"
# The job's needs can be written after the list says blocked.
at_time 30 "jq '.needs = \"approve Bash: rm -rf x\"' '$prompt_state' >'$work/needs' && mv -f '$work/needs' '$prompt_state'"
prompt_needs=''
check "prompt: one whose needs is written late is no second prompt" "note still blocked; its transcript has not grown in 180s" \
    "$(prompt_watch "" blocked | sed -n '$p')"
prompt_needs=$prompt_asks
# A subagent's rows can grow the transcript while nobody answers.
printf 'echo "{}" >>"%s"\n' "$prompt_file" >"$work/on-sleep"
check "prompt: one that waits while the transcript grows returns at twice the limit" "$waiting
note still blocked; the same prompt has shown for 360s while its transcript grew" "$(prompt_watch "" blocked)"
check "prompt: growing, it returned at twice the limit" "360" "$(clock_slept)"
command rm -f "$work/on-sleep"
# A list that still says so after the turn ended is waited on as any other,
# and not read as a second prompt for want of the note.
transcript turn-ended -work-project 91a06a74-3c17-4d7f-a012-61d07453d1c8
check "prompt: one whose turn reads as ended is waited on too" "$waiting
note still blocked; its transcript has not grown in 180s" "$(prompt_watch "" blocked)"
check "prompt: turn ended, a stale one is watched to the next state" "stopped" \
    "$(prompt_watch "" blocked blocked stopped | sed -n 1p)"
command rm -f "$prompt_file"
check "prompt: with no transcript found, one still waiting returns at the limit" "blocked permission prompt" \
    "$(prompt_watch "" blocked | sed -n 1p)"
check "prompt: no transcript, it returned at the limit" "180" "$(clock_slept)"
command rm -rf "$cfg/projects" "$cfg/jobs/91a06a74"

for bad in "--id c2a368ee --wait-blocked --prompt-limit x" "--id c2a368ee --wait-blocked --prompt-limit" "--id c2a368ee --prompt-limit 60" "--id c2a368ee --stall x" "--id c2a368ee --stall -1" "--id c2a368ee --stall"; do
    # shellcheck disable=SC2086
    sh "$scripts/watch.sh" $bad </dev/null >/dev/null 2>&1
    check "watch: refuses $bad" "1" "$?"
done

# --- launch.sh -------------------------------------------------------------
# launch.sh reads `claude agents` for other live sessions in the checkout;
# LAUNCH_AGENTS names the list the fake serves (by default, none there).
# Its `setup:` lines (#140) are left out of stderr here, and checked on their
# own below; the rest of stderr comes first, then stdout, the order launch.sh
# writes them in, since the id is its last line.
launch_dir() { # <dir> [args...] -- launch.sh --dir <dir> with the fake claude
    d=$1; shift
    reset_fake
    echo "${LAUNCH_AGENTS:-$fixtures/working-busy.json}" >"$fake/seq"
    launch_run "$scripts" "$d" "$@"
}
launch_run() { # <scripts dir> <dir> [args...] -- launch.sh there, setup: lines dropped
    lr_scripts=$1; lr_dir=$2; shift 2
    PATH="$work/bin:$PATH" sh "$lr_scripts/launch.sh" --dir "$lr_dir" "$@" </dev/null >"$work/launch-stdout" 2>"$work/launch-stderr"
    lr_rc=$?
    grep -v '^setup: ' "$work/launch-stderr" >&2
    command cat "$work/launch-stdout"
    return $lr_rc
}
launch() { launch_dir "$project" "$@"; } # [args...] -- launch.sh --dir $project
out=$(launch --ticket 56 2>&1)
rc=$?
check "launch: exit 0" "0" "$rc"
check "launch: prints the id" "c2a368ee" "$out"
# The worker is told it commits only (#278), and how to end on a question.
# It is also told how to read files without paying for them twice (#134).
read_once="Read each file once: read a large file (over about 20KB, or a long one such as a SKILL.md or a test file) with Read in ranges, or grep -n it first and read the range you need, never whole with cat; read one file per call, since a result over the output limit is saved to a file and has to be read again; and do not print a file you have already read in this session unless it has changed since."
# It is told how to copy another commit without a worktree, which stops the
# run (#213).
copy_commit="For a copy of another commit (a control run, or a test shown failing on the code before your change), never run \`git worktree add\`: /supervise sees the new worktree and stops the run. Put one file back with \`git show <sha>:<path> > <path>\` and restore it after, or export the commit into a scratch folder under your job's directory, \$CLAUDE_JOB_DIR/tmp: \`mkdir -p <dir>; git -C <repo> archive <sha> | tar -x -C <dir>\`."
# A worker commits only (#278): the text names no grant and no wait.
commit_only="You are a supervised worker, launched by /supervise. You commit only (docs/adr/0009): make the ticket's changes and commit them, and take no shared action yourself, whatever docs/agents/supervision.md grants. A git push, gh pr create, gh pr merge, gh issue close, gh issue comment, gh issue create, gh issue edit or gh api write is refused in this session, by its hook and by the git and gh first on your PATH, from a script or otherwise, so do not try one. When the loop ends, /supervise lists your commits, and what your capture would have posted, for the maintainer's review, and pushes, closes, links and posts what the maintainer approves. Write no \`Closes #N\`, \`Fixes #N\` or other closing keyword in a commit message, since GitHub would close the ticket when the push lands, whatever the review decides, and the push's check fails a range that holds one: name a ticket as #N alone. So end your turn once your work is committed, with no \`Waiting on:\` line for a push, a close, a comment, a new ticket, a link, a label or a PR."
ask_line="When you reach a decision only the maintainer can make, such as a spec question, commit what you have and end your turn on the question."
no_grants="$commit_only
$ask_line
$read_once
$copy_commit"
check "launch: flags and the command" "--bg
--model
claude-sonnet-5
--disallowedTools
EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback
--no-chrome
--settings
{\"worktree\":{\"bgIsolation\":\"none\"}}
--append-system-prompt
$no_grants
--name
worker@#56 » project (config) » Add the thing
--permission-mode
auto
/mattpocock-skills:implement #56" "$(command cat "$fake/args")"
check "launch: runs in the project folder" "$project" "$(command cat "$fake/cwd")"
check "launch: sets the config dir" "$cfg" "$(command cat "$fake/env")"
check "launch: stops nothing" "" "$(command cat "$fake/calls" 2>/dev/null)"
check "launch: reads the ticket's title in the project folder" "issue view 56 --json title --jq .title
$project" "$(command cat "$fake/gh-args" "$fake/gh-cwd")"

# The worker is named after its Project and ticket (#103), so the Claude
# app and `claude agents` tell workers apart. A long title is cut.
name_of() { sed -n '/^--name$/{n;p;}' "$fake/args"; }
long="Make each supervised worker show its Project and its ID in the Claude app list"
(export FAKE_GH_TITLE="$long"; launch --ticket 56 >/dev/null 2>&1)
check "launch: a long title is cut, with no space before the dots" "worker@#56 » project (config) » Make each supervised worker show its Project..." "$(name_of)"
check "launch: the cut name is at most 80 characters" "yes" "$([ "$(name_of | tr -d '\n' | LC_ALL=en_US.UTF-8 wc -m)" -le 80 ] && echo yes || echo no)"
(export FAKE_GH_TITLE="Fix the café sign"; launch --ticket 56 >/dev/null 2>&1)
check "launch: a title with non-ASCII text is kept whole" "worker@#56 » project (config) » Fix the café sign" "$(name_of)"
out=$( (export FAKE_GH_FAIL=1; launch --ticket 56 2>&1) )
rc=$?
check "launch: no title still launches" "0" "$rc"
check "launch: no title names the Project and ticket" "worker@#56 » project (config)" "$(name_of)"
check "launch: no title says why" "note: gh issue view 56 failed (HTTP 404: Not Found), so the worker's name leaves out the ticket's title
c2a368ee" "$out"
out=$( (export FAKE_GH_TITLE=""; launch --ticket 56 2>&1) )
check "launch: an empty title names the Project and ticket" "worker@#56 » project (config)" "$(name_of)"
# The tag is the profile's session-tag file's first line when it has one
# (#171), as the session-title hook reads it.
printf 'mp\n' >"$cfg/session-tag"
launch --ticket 56 >/dev/null 2>&1
check "launch: the session-tag file names the tag" "worker@#56 » project (mp) » Add the thing" "$(name_of)"
: >"$cfg/session-tag"
launch --ticket 56 >/dev/null 2>&1
check "launch: an empty session-tag file falls back to the profile" "worker@#56 » project (config) » Add the thing" "$(name_of)"
command rm -f "$cfg/session-tag"

# A continuation after a zone capture (#60) names the earlier worker's start,
# so the fresh worker builds on its commits rather than starting over.
cstart=$(git -C "$project" rev-parse HEAD)
out=$(launch --ticket 56 --continue "$cstart" 2>&1)
rc=$?
check "launch --continue: exit 0" "0 c2a368ee" "$rc $out"
check "launch --continue: the prompt says where the work stands" "/mattpocock-skills:implement #56 continues: an earlier worker on #56 passed its capture threshold, ran /mp-ported-skills:capturing and was stopped. Its commits since $(git -C "$project" rev-parse --short "$cstart") and its capture's notes are the work so far: the comments on #56, and the lines of the findings file $(git -C "$project" rev-parse --path-format=absolute --git-path mp-capture-findings) (one JSON object a line) whose kind is comment and whose ticket is #56, which an unattended capture writes in place of a comment. Build on them and finish the ticket." \
    "$(tail -n 1 "$fake/args")"
check "launch --continue: the name says continued" "worker@#56 (continued) » project (config) » Add the thing" "$(name_of)"
out=$(launch --ticket 56 --continue nope 2>&1)
rc=$?
check "launch --continue: refuses what is not a commit" "1 Error: --continue needs a commit in $project, not 'nope'; not launched" "$rc $out"
check "launch --continue: a refusal launches nothing" "" "$(command cat "$fake/args" 2>/dev/null)"

# A comment an earlier worker's capture wrote for this ticket waits in the
# findings file until the loop-end review posts it, so the prompt names it
# (#330) until the review has posted or dropped it.
ffile=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-capture-findings)
fposted=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-posted)
fcomment() { printf '{"time":1,"session":%s,"kind":"comment","ticket":%s,"body":"note"}\n' "$1" "$2" >>"$ffile"; }
prompt_of() { launch "$@" >/dev/null 2>&1; tail -n 1 "$fake/args"; }
named() { # <sessions> -- the prompt that names #56's waiting comments
    printf '%s' "/mattpocock-skills:implement #56 with notes not yet on the ticket: the findings file $ffile (one JSON object a line) holds comments an earlier worker's capture wrote for #56 that are not all posted to it yet, the lines whose kind is comment, whose ticket is 56 and whose session is one of: $1. Read them before you build. The ticket's latest Agent Brief still sets the acceptance criteria."
}
plain="/mattpocock-skills:implement #56"
command rm -f "$ffile" "$fposted"
fcomment '"aaaa1111-0000"' 56
check "launch: a waiting comment is named in the prompt" "$(named aaaa1111-0000)" "$(prompt_of --ticket 56)"
fcomment '"bbbb2222-0000"' 56
fcomment null 56
fcomment '"cccc3333-0000"' 5
check "launch: each session with a waiting comment is named once" "$(named "aaaa1111-0000, bbbb2222-0000, null")" "$(prompt_of --ticket 56)"
# Posted by the review: another ticket's post, another worker's, a new
# issue or a close on #56 settle nothing.
printf '%s\n' 'aaaa1111 2026-12-25T00:00:00Z issue-comment https://github.com/o/r/issues/5#issuecomment-1' \
    'aaaa1111 2026-12-25T00:00:00Z issue-close https://github.com/o/r/issues/56 project approved' \
    'dddd4444 2026-12-25T00:00:00Z issue-comment https://github.com/o/r/issues/56#issuecomment-2' \
    'bbbb2222 2026-12-25T00:00:00Z issue-comment https://github.com/o/r/issues/56#issuecomment-3' >"$fposted"
check "launch: only a posted comment is left out" "$(named "aaaa1111-0000, null")" "$(prompt_of --ticket 56)"
# Dropped by the review, under the id the supervisor knows the worker by.
command rm -f "$ffile"
fcomment '"aaaa1111-0000"' 56
fcomment '"bbbb2222-0000"' 56
sh "$scripts/../../capturing/scripts/findings.sh" --dir "$project" --session aaaa1111 add --kind dropped --ticket 56 >/dev/null 2>&1
check "launch: only a dropped comment is left out" "$(named bbbb2222-0000)" "$(command mv "$fposted" "$fposted.off"; prompt_of --ticket 56; command mv "$fposted.off" "$fposted")"
check "launch: every comment posted or dropped leaves the prompt as it is" "$plain" "$(prompt_of --ticket 56)"
# Two comments by one worker, one of them posted: which one is not known,
# so its session is still named.
fcomment '"bbbb2222-0000"' 56
check "launch: a worker's second comment still waits" "$(named bbbb2222-0000)" "$(prompt_of --ticket 56)"
check "launch: a ticket with no comment waiting keeps its prompt" "/mattpocock-skills:implement #57" "$(prompt_of --ticket 57)"
check "launch --continue: the comments are named once, by its own text" "0" "$(prompt_of --ticket 56 --continue "$cstart" | grep -c 'not yet on the ticket')"
echo '{"time":' >>"$ffile"
out=$(launch --ticket 56 2>&1); rc=$?
check "launch: an unreadable findings file is noted, and launches" "0 note: the findings file $ffile could not be read, so the worker was not told whether it holds a comment for #56
c2a368ee" "$rc $out"
check "launch: an unreadable findings file leaves the prompt as it is" "$plain" "$(tail -n 1 "$fake/args")"
command rm -f "$ffile" "$fposted"

launch --ticket 56 --model claude-opus-5-5 >/dev/null 2>&1
check "launch: --model passes through" "claude-opus-5-5" "$(sed -n 3p "$fake/args")"
check "launch: no --effort, none passed" "no" "$(grep -qx -- --effort "$fake/args" && echo yes || echo no)"

out=$(launch --ticket 56 --model claude-opus-5-5 --effort medium 2>&1)
rc=$?
check "launch: --effort exit 0" "0" "$rc"
check "launch: --effort passes through after the model" "--model
claude-opus-5-5
--effort
medium
--disallowedTools" "$(sed -n 2,6p "$fake/args")"

out=$(launch --ticket 56 --effort extreme 2>&1)
rc=$?
check "launch: unknown effort refused" "1" "$rc"
check "launch: unknown effort says why" "Error: --effort is low, medium, high, xhigh or max, not 'extreme'" "$out"
check "launch: unknown effort never launched" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"

# The effort value sits before --name and its name, the last two flags.
out=$( (export FAKE_STATE_FILTER='| .respawnFlags[-3] = "high"'; launch --ticket 56 --effort medium 2>&1) )
rc=$?
check "launch: effort not recorded exits 2" "2" "$rc"
check "launch: effort not recorded stops the session" "stop c2a368ee" "$(command cat "$fake/calls" 2>/dev/null)"
check "launch: effort not recorded says why" "Error: session c2a368ee does not run at effort medium (its flags: --append-system-prompt $no_grants --disallowedTools EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback --no-chrome --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --effort high --name worker@#56 » project (config) » Add the thing); stopped it" "$out"

out=$(launch --ticket 56 --model claude-haiku-4-5-20251001 2>&1)
rc=$?
check "launch: haiku refused" "1" "$rc"
check "launch: haiku never launched" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"

launch --ticket abc >/dev/null 2>&1
check "launch: ticket must be a number" "1" "$?"
launch >/dev/null 2>&1
check "launch: ticket required" "1" "$?"
( unset CLAUDE_CONFIG_DIR; launch --ticket 56 >/dev/null 2>&1 )
check "launch: config dir required" "1" "$?"
check "launch: no config dir, never launched" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"

command mv "$cfg/plugins" "$cfg/plugins.off"
out=$(launch --ticket 56 2>&1)
rc=$?
command mv "$cfg/plugins.off" "$cfg/plugins"
check "launch: implement not installed exits 1" "1" "$rc"
check "launch: names the missing skill" "Error: mattpocock-skills:implement is not installed under $cfg/plugins/cache; install mattpocock-skills first" "$out"

out=$( (export FAKE_BG_OUT="Error: something broke"; launch --ticket 56 2>&1) )
rc=$?
check "launch: no id exits 1" "1" "$rc"
check "launch: no id shows claude's output" "Error: claude --bg printed no session id:
Error: something broke" "$out"

# Each other launch-time check stops the session and exits 2.
mismatch() { # <name> <jq filter> <expected message>
    out=$( (export FAKE_STATE_FILTER="$2"; launch --ticket 56 2>&1) )
    rc=$?
    check "launch: $1 exits 2" "2" "$rc"
    check "launch: $1 stops the session" "stop c2a368ee" "$(command cat "$fake/calls" 2>/dev/null)"
    check "launch: $1 says why" "$3" "$out"
}
mismatch "wrong permission mode" '| .respawnFlags = ["--permission-mode", "default", "--model", "claude-sonnet-5"]' \
    "Error: session c2a368ee is not in auto mode (its flags: --permission-mode default --model claude-sonnet-5); stopped it"
mismatch "worktrees allowed" '| .respawnFlags = ["--settings", "{\"worktree\":{\"bgIsolation\":\"none\"}}", "--permission-mode", "auto", "--model", "claude-sonnet-5"]' \
    "Error: session c2a368ee can enter a worktree: EnterWorktree is not in its disallowed tools (its flags: --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5); stopped it"
mismatch "isolation guard on" '| .respawnFlags = ["--disallowedTools", "EnterWorktree", "--permission-mode", "auto", "--model", "claude-sonnet-5"]' \
    "Error: session c2a368ee has the background worktree guard on, so its edits in $project would be refused: bgIsolation none is not in its settings (its flags: --disallowedTools EnterWorktree --permission-mode auto --model claude-sonnet-5); stopped it"
mismatch "isolation guard set to another value" '| .respawnFlags = ["--disallowedTools", "EnterWorktree", "--settings", "{\"worktree\":{\"bgIsolation\":\"worktree\"}}", "--permission-mode", "auto"]' \
    "Error: session c2a368ee has the background worktree guard on, so its edits in $project would be refused: bgIsolation none is not in its settings (its flags: --disallowedTools EnterWorktree --settings {\"worktree\":{\"bgIsolation\":\"worktree\"}} --permission-mode auto); stopped it"
mismatch "grants not recorded" '| .respawnFlags |= .[2:]' \
    "Error: session c2a368ee was not told its Project's grants and how to read files: its flags hold no --append-system-prompt with them (its flags: --disallowedTools EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback --no-chrome --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --name worker@#56 » project (config) » Add the thing); stopped it"
mismatch "other grants recorded" '| .respawnFlags[1] = "something else"' \
    "Error: session c2a368ee was not told its Project's grants and how to read files: its flags hold no --append-system-prompt with them (its flags: --append-system-prompt something else --disallowedTools EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback --no-chrome --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --name worker@#56 » project (config) » Add the thing); stopped it"
# A worker is launched without the tools it never uses and without Claude in
# Chrome (#130); flags from the launch with one of them missing are refused.
mismatch "tools a worker does not use allowed" '| .respawnFlags[3] = "EnterWorktree"' \
    "Error: session c2a368ee keeps tools a worker does not use: Artifact Workflow ScheduleWakeup SendFeedback not in its disallowed tools (its flags: --append-system-prompt $no_grants --disallowedTools EnterWorktree --no-chrome --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --name worker@#56 » project (config) » Add the thing); stopped it"
mismatch "one such tool allowed" '| .respawnFlags[3] = "EnterWorktree Artifact Workflow ScheduleWakeup"' \
    "Error: session c2a368ee keeps tools a worker does not use: SendFeedback not in its disallowed tools (its flags: --append-system-prompt $no_grants --disallowedTools EnterWorktree Artifact Workflow ScheduleWakeup --no-chrome --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --name worker@#56 » project (config) » Add the thing); stopped it"
mismatch "chrome on" '| .respawnFlags |= map(select(. != "--no-chrome"))' \
    "Error: session c2a368ee has Claude in Chrome on: --no-chrome is not in its flags (its flags: --append-system-prompt $no_grants --disallowedTools EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --name worker@#56 » project (config) » Add the thing); stopped it"
mismatch "wrong profile" '| .providerEnv.CLAUDE_CONFIG_DIR = "/elsewhere"' \
    "Error: session c2a368ee runs under config /elsewhere, not $cfg; stopped it"
mismatch "no profile recorded" '| del(.providerEnv)' \
    "Error: session c2a368ee runs under config (none recorded), not $cfg; stopped it"
mismatch "another folder" '| .cwd = "/elsewhere"' \
    "Error: session c2a368ee runs in /elsewhere, not $project; stopped it"
mismatch "a worktree" '| .worktreePath = "/w/.claude/worktrees/x"' \
    "Error: session c2a368ee was placed in worktree /w/.claude/worktrees/x, not $project; stopped it"

# The name is a label, not a check (#107): a name the job did
# not record is noted on stderr, and the launch goes on.
marker=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-worker)
renamed() { # <name> <jq filter> <recorded name>
    command rm -f "$marker"
    err=$( (export FAKE_STATE_FILTER="$2"; launch --ticket 56 2>&1 >"$work/launch-out") )
    rc=$?
    check "launch: $1 exits 0" "0" "$rc"
    check "launch: $1 prints the id" "c2a368ee" "$(command cat "$work/launch-out")"
    check "launch: $1 stops nothing" "" "$(command cat "$fake/calls" 2>/dev/null)"
    check "launch: $1 writes the marker" "c2a368ee
distribution" "$(command cat "$marker" 2>/dev/null)"
    check "launch: $1 notes it" "note: session c2a368ee is named '$3', not 'worker@#56 » project (config) » Add the thing'" "$err"
}
renamed "name not recorded" '| .name = "mattpocock skills implementation"' "mattpocock skills implementation"
renamed "no name recorded" '| del(.name)' "(none recorded)"
command rm -f "$marker"

# The profile's worker excludes (#133): each line of the file, relative to
# the config dir unless absolute, joins bgIsolation in the worker's
# --settings as claudeMdExcludes, and the job must record them.
settings_of() { sed -n '/^--settings$/{n;p;}' "$fake/args"; }
excludes="$cfg/mp-supervise-worker-excludes"
mkdir -p "$cfg/rules"
: >"$cfg/CLAUDE.md"; : >"$cfg/rules/asking-rule.md"
printf '%s\n' '# rules only an attended session needs' 'CLAUDE.md' '' '  rules/asking-rule.md  ' 'rules/*-only.md' '/elsewhere/CLAUDE.md' >"$excludes"
out=$(launch --ticket 56 2>&1)
rc=$?
check "launch excludes: exit 0" "0" "$rc"
check "launch excludes: merged into the worker's settings" "{\"worktree\":{\"bgIsolation\":\"none\"},\"claudeMdExcludes\":[\"$cfg/CLAUDE.md\",\"$cfg/rules/asking-rule.md\",\"$cfg/rules/*-only.md\",\"/elsewhere/CLAUDE.md\"]}" "$(settings_of)"
check "launch excludes: says so, and names a missing path" "note: /elsewhere/CLAUDE.md, listed in $excludes, does not exist
note: the worker leaves out the 4 instruction paths listed in $excludes
c2a368ee" "$out"
command rm -f "$marker"
mismatch "excludes not recorded" '| .respawnFlags |= (index("--settings") as $i | .[$i + 1] = "{\"worktree\":{\"bgIsolation\":\"none\"}}")' \
    "note: /elsewhere/CLAUDE.md, listed in $excludes, does not exist
note: the worker leaves out the 4 instruction paths listed in $excludes
Error: session c2a368ee loads the profile instructions listed in $excludes: its settings hold no claudeMdExcludes with them (its flags: --append-system-prompt $no_grants --disallowedTools EnterWorktree,Artifact,Workflow,ScheduleWakeup,SendFeedback --no-chrome --settings {\"worktree\":{\"bgIsolation\":\"none\"}} --permission-mode auto --model claude-sonnet-5 --name worker@#56 » project (config) » Add the thing); stopped it"
printf '%s\n' '~/nowhere/rule.md' >"$excludes"
out=$( (export HOME="$work/home"; launch --ticket 56 2>&1) )
check "launch excludes: a ~/ line is under HOME" "0 {\"worktree\":{\"bgIsolation\":\"none\"},\"claudeMdExcludes\":[\"$work/home/nowhere/rule.md\"]}" "$? $(settings_of)"
check "launch excludes: one path is counted as one" "note: $work/home/nowhere/rule.md, listed in $excludes, does not exist
note: the worker leaves out the 1 instruction path listed in $excludes
c2a368ee" "$out"
command rm -f "$marker"
printf '%s\n' '# nothing yet' '' >"$excludes"
out=$(launch --ticket 56 2>&1)
check "launch excludes: a file with no paths changes nothing" "0 {\"worktree\":{\"bgIsolation\":\"none\"}} c2a368ee" "$? $(settings_of) $out"
command rm -f "$marker" "$excludes"

out=$( (export FAKE_NO_STATE=1 MP_SUPERVISE_WAIT=1; launch --ticket 56 2>&1) )
rc=$?
check "launch: no job state exits 2" "2" "$rc"
check "launch: no job state stops the session" "stop c2a368ee" "$(command cat "$fake/calls" 2>/dev/null)"
check "launch: no job state says why" "Error: no job state for session c2a368ee under $cfg/jobs after 1s, so its profile is unconfirmed; stopped it" "$out"

# The worker's marker, which the read-only hook reads (#76).
command rm -f "$marker"
launch --ticket 56 >/dev/null 2>&1
check "launch: writes the worker's marker" "c2a368ee
distribution" "$(command cat "$marker" 2>/dev/null)"
check "launch: records the protected files under the id (#190)" "end" \
    "$(tail -n 1 "$cfg/mp-supervise-protected/c2a368ee" 2>/dev/null)"
check "launch: leaves no pending record" "" \
    "$(ls "$cfg/mp-supervise-protected" | grep -v '^c2a368ee$')"
command rm -f "$marker"
(export FAKE_STATE_FILTER='| .cwd = "/elsewhere"'; launch --ticket 56 >/dev/null 2>&1)
check "launch: a worker that failed a check leaves no marker" "no" "$([ -f "$marker" ] && echo yes || echo no)"

# The entry check: the default branch, a clean tree, and no other live
# background session in the checkout, before anything launches.
not_launched() { # <name> <expected message> -- run after a launch
    check "launch: $1 exits 1" "1" "$rc"
    check "launch: $1 never launched" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"
    check "launch: $1 says why" "$2" "$out"
}
echo dirty >>"$project/README"
out=$(launch --ticket 56 2>&1); rc=$?
not_launched "a modified file" "Error: $project has uncommitted changes (1 path); commit or clear them before launching a worker there; not launched"
git -C "$project" checkout -q -- README
touch "$project/untracked.txt"
out=$(launch --ticket 56 2>&1); rc=$?
not_launched "an untracked file" "Error: $project has uncommitted changes (1 path); commit or clear them before launching a worker there; not launched"
command rm -f "$project/untracked.txt"
project_git checkout -q -b feature
out=$(launch --ticket 56 2>&1); rc=$?
not_launched "another branch" "Error: $project is on feature, not the default branch main; not launched"
project_git checkout -q main
project_git branch -D feature
jq --arg d "$project" '. + [{id: "7a6a0741", cwd: $d, kind: "background", sessionId: "7a6a0741-0000", name: "x", state: "blocked", pid: 99}]' \
    "$fixtures/working-busy.json" >"$work/other-in-project.json"
out=$(LAUNCH_AGENTS="$work/other-in-project.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
not_launched "another live session" "Error: another live background session in $project: 7a6a0741 (blocked); not launched"
jq '[.[] | if .id == "7a6a0741" then .state = "stopped" | del(.pid) else . end]' \
    "$work/other-in-project.json" >"$work/stopped-in-project.json"
out=$(LAUNCH_AGENTS="$work/stopped-in-project.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
check "launch: a stopped session in the checkout does not block" "0 c2a368ee" "$rc $out"
# A finished worker shows done with no pid, before and after claude stop
# (#96): it is not live. A pid, or any state but done and stopped, is.
in_project() { # <out> <jq filter on 7a6a0741's row>
    jq "[.[] | if .id == \"7a6a0741\" then $2 else . end]" "$work/other-in-project.json" >"$work/$1.json"
}
in_project done-nopid '.state = "done" | .pid = null'
out=$(LAUNCH_AGENTS="$work/done-nopid.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
check "launch: a done session with no pid in the checkout does not block" "0 c2a368ee" "$rc $out"
in_project done-pid '.state = "done"'
out=$(LAUNCH_AGENTS="$work/done-pid.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
not_launched "a done session with a pid" "Error: another live background session in $project: 7a6a0741 (done); not launched"
in_project working-nopid '.state = "working" | .pid = null'
out=$(LAUNCH_AGENTS="$work/working-nopid.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
not_launched "a working session with no pid" "Error: another live background session in $project: 7a6a0741 (working); not launched"
in_project blocked-nopid '.state = "blocked" | del(.pid)'
out=$(LAUNCH_AGENTS="$work/blocked-nopid.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
not_launched "a blocked session with no pid" "Error: another live background session in $project: 7a6a0741 (blocked); not launched"
in_project odd-nopid '.state = "crashed" | .pid = null'
out=$(LAUNCH_AGENTS="$work/odd-nopid.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
not_launched "an unknown state with no pid" "Error: another live background session in $project: 7a6a0741 (crashed); not launched"
in_project nostate-nopid 'del(.state) | .pid = null'
out=$(LAUNCH_AGENTS="$work/nostate-nopid.json"; export LAUNCH_AGENTS; launch --ticket 56 2>&1); rc=$?
not_launched "no state and no pid" "Error: another live background session in $project: 7a6a0741 (unknown); not launched"
out=$( (export FAKE_AGENTS_FAIL=1; launch --ticket 56 2>&1) ); rc=$?
not_launched "an unreadable session list" "Error: claude agents --json --all failed, so other sessions in $project are unknown; not launched"
out=$( (export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=1; launch --ticket 56 2>&1) ); rc=$?
not_launched "a session list read that hangs (#240)" "Error: claude agents --json --all did not answer in 1s, so other sessions in $project are unknown; not launched"
check "launch: nothing of a hung read is left running" "0" "$(hung_count)"
hung_kill
# A marker left by a worker that is no longer live does not block, and is
# replaced.
echo 0ld0ld00 >"$marker"
out=$(launch --ticket 56 2>&1); rc=$?
check "launch: a stale marker does not block" "0 c2a368ee" "$rc $out"
check "launch: a stale marker is replaced" "c2a368ee
distribution" "$(command cat "$marker")"
mkdir -p "$work/not-a-repo"
out=$(PATH="$work/bin:$PATH" sh "$scripts/launch.sh" --dir "$work/not-a-repo" --ticket 56 </dev/null 2>&1); rc=$?
check "launch: not a git checkout exits 1" "1 Error: $work/not-a-repo is not a git checkout; not launched" "$rc $out"

# A linked worktree is refused before anything launches (#79), whichever
# branch it holds: a worker there commits to the worktree's branch, which
# nobody pushes. --path-format=absolute keeps a subfolder of the main
# checkout, whose --git-dir and --git-common-dir print in different forms,
# from reading as one.
linked="$work/linked"
linked_why() { # <branch> -- main-checkout.sh's reason for $linked on that branch
    echo "$linked is a linked git worktree on branch $1, not the main checkout $project; a worker there would commit to a branch nobody pushes, so run /supervise from $project"
}
project_git worktree add -q "$linked" -b linked-branch
out=$(launch_dir "$linked" --ticket 56 2>&1); rc=$?
not_launched "a linked worktree" "Error: $(linked_why linked-branch); not launched"
check "step: a linked worktree stops before state.sh" \
    "stop: $(linked_why linked-branch)" \
    "$(sh "$scripts/step.sh" "$linked" </dev/null)"
mc() { # <args...> -- main-checkout.sh's status, stdout and stderr
    out=$(sh "$scripts/main-checkout.sh" "$@" </dev/null 2>&1); echo "$? $out"
}
check "main-checkout: a linked worktree exits 1, saying why" "1 $(linked_why linked-branch)" "$(mc "$linked")"
check "main-checkout: the main checkout passes, silently" "0 " "$(mc "$project")"
check "main-checkout: a folder in no repo passes, silently" "0 " "$(mc "$work/not-a-repo")"
check "main-checkout: no DIR exits 2" "2 Error: usage: main-checkout.sh DIR" "$(mc)"
mkdir -p "$linked/sub"
echo x >"$linked/sub/file"
project_git -C "$linked" add sub
project_git -C "$linked" commit -m sub
out=$(launch_dir "$linked/sub" --ticket 56 2>&1); rc=$?
not_launched "a subfolder of a linked worktree" "Error: $(linked_why linked-branch); not launched"
check "main-checkout: a subfolder of a linked worktree exits 1, naming its top" "1 $(linked_why linked-branch)" "$(mc "$linked/sub")"
project_git worktree remove --force "$linked"
project_git branch -D linked-branch
# With the main checkout on another branch, a worktree can hold the default
# branch, and the branch check alone would pass it.
project_git checkout -q -b elsewhere
project_git worktree add -q "$linked" main
out=$(launch_dir "$linked" --ticket 56 2>&1); rc=$?
not_launched "a linked worktree on the default branch" "Error: $(linked_why main); not launched"
project_git worktree remove --force "$linked"
project_git checkout -q main
project_git branch -D elsewhere
# A subfolder of the main checkout is not a worktree.
mkdir -p "$project/sub"
echo x >"$project/sub/file"
project_git add sub
project_git commit -m sub
out=$(launch_dir "$project/sub" --ticket 56 2>&1); rc=$?
check "launch: a subfolder of the main checkout launches" "0 c2a368ee" "$rc $out"
check "main-checkout: a subfolder of the main checkout passes, silently" "0 " \
    "$(out=$(sh "$scripts/main-checkout.sh" "$project/sub" </dev/null 2>&1); echo "$? $out")"
command rm -f "$marker"

# The setup files (#140): a missing tracker doc refuses the launch, naming
# the command that writes it; supervision.md is read on origin's default
# branch, and its absence there is reported, not refused.
setup_lines() { grep '^setup: ' "$work/launch-stderr"; }
project_git rm -q docs/agents/issue-tracker.md
project_git commit -m 'no tracker doc'
out=$(launch --ticket 56 2>&1); rc=$?
not_launched "no issue-tracker.md" "Error: $project lacks docs/agents/issue-tracker.md; /setup-matt-pocock-skills writes them (you type it; user-invoked); not launched"
project_git rm -q docs/agents/triage-labels.md
project_git commit -m 'no tracker docs'
out=$(launch --ticket 56 2>&1); rc=$?
not_launched "no tracker docs" "Error: $project lacks docs/agents/issue-tracker.md and docs/agents/triage-labels.md; /setup-matt-pocock-skills writes them (you type it; user-invoked); not launched"
check "launch: no tracker docs still reports every setup file" "setup: docs/agents/issue-tracker.md missing; /setup-matt-pocock-skills writes it (you type it; user-invoked)
setup: docs/agents/triage-labels.md missing; /setup-matt-pocock-skills writes it (you type it; user-invoked)
setup: docs/agents/supervision.md missing on origin/main, so every shared action waits for approval; /setup-mp-ported-skills offers it (you type it; user-invoked)" "$(setup_lines)"
project_git reset -q --hard HEAD~1
out=$(launch_dir "$project/sub" --ticket 56 2>&1); rc=$?
not_launched "no issue-tracker.md, from a subfolder" "Error: $project lacks docs/agents/issue-tracker.md; /setup-matt-pocock-skills writes them (you type it; user-invoked); not launched"
project_git reset -q --hard HEAD~1
project_git rm -q docs/agents/triage-labels.md
project_git commit -m 'no labels doc'
out=$(launch --ticket 56 2>&1); rc=$?
not_launched "no triage-labels.md" "Error: $project lacks docs/agents/triage-labels.md; /setup-matt-pocock-skills writes them (you type it; user-invoked); not launched"
project_git reset -q --hard HEAD~1
out=$(launch --ticket 56 2>&1); rc=$?
check "launch: no supervision.md on origin launches" "0 c2a368ee" "$rc $out"
check "launch: no supervision.md on origin says every shared action waits" "setup: docs/agents/issue-tracker.md present
setup: docs/agents/triage-labels.md present
setup: docs/agents/supervision.md missing on origin/main, so every shared action waits for approval; /setup-mp-ported-skills offers it (you type it; user-invoked)" "$(setup_lines)"
command rm -f "$marker"
printf '## Grants\n\n- push\n' >"$project/docs/agents/supervision.md"
project_git add docs
project_git commit -m 'local grants'
out=$(launch --ticket 56 2>&1); rc=$?
check "launch: supervision.md only committed here launches, reading no grant" "0 c2a368ee" "$rc $out"
check "launch: supervision.md only committed here is not in force" "setup: docs/agents/issue-tracker.md present
setup: docs/agents/triage-labels.md present
setup: docs/agents/supervision.md committed here but not on origin/main, so not yet in force: every shared action waits for approval until it is pushed" "$(setup_lines)"
check "launch: supervision.md only committed here grants nothing" "$no_grants" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d')"
command rm -f "$marker"
project_git reset -q --hard HEAD~1
# A worker commits only (#278, docs/adr/0009): whatever
# docs/agents/supervision.md grants on origin's default branch, the text
# names no grant, asks for no Waiting on: line, and has no GitHub park.
granted="$work/granted"
git init -q --bare "$work/granted.git"
git init -q -b main "$granted"
granted_git() { git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
tracker_docs "$granted"
printf '# Supervision\n\n## Grants\n\n- push: to main, once tests pass\n- checked-push\n- pr-create\n- pr-merge\n- issue-close\n- issue-comment: findings\n- issue-create: findings\n- sub-issue: a capture ticket, under its parent\n- label: relabels\n' \
    >"$granted/docs/agents/supervision.md"
granted_git add docs
granted_git commit -m grants
granted_git remote add origin "$work/granted.git"
granted_git push origin main
granted_git remote set-head origin main
launch_in() { # <dir> [args...] -- launch.sh --dir <dir> with the fake claude
    d=$1; shift
    reset_fake
    echo "$fixtures/working-busy.json" >"$fake/seq"
    launch_run "$scripts" "$d" "$@"
}
out=$(launch_in "$granted" --ticket 56 2>&1); rc=$?
grants_text=$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d')
check "launch with every grant: exit 0, with no note" "0 c2a368ee" "$rc $out"
check "launch with every grant: the worker commits only, naming no grant" "$no_grants" "$grants_text"
check "launch with every grant: no grant listed" "" "$(printf '%s\n' "$grants_text" | grep -e '^- ' -e 'standing grants' -e 'grant covers')"
check "launch with every grant: no park on GitHub" "" "$(printf '%s\n' "$grants_text" | grep '^Park ')"
check "launch with every grant: no Local Markdown line on GitHub" "" "$(printf '%s\n' "$grants_text" | grep "^This Project's tracker")"
check "launch with every grant: the job's flags carry the text" "--append-system-prompt" \
    "$(jq -r '.respawnFlags[0]' "$cfg/jobs/c2a368ee/state.json")"
check "launch with every grant: the job's flags carry the copy line (#213)" "$copy_commit" \
    "$(jq -r '.respawnFlags[1]' "$cfg/jobs/c2a368ee/state.json" | grep '^For a copy of another commit')"
check "launch with every grant: a fully set-up Project reports every file present" "setup: docs/agents/issue-tracker.md present
setup: docs/agents/triage-labels.md present
setup: docs/agents/supervision.md present on origin/main" "$(setup_lines)"
command rm -f "$(git -C "$granted" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
# launch.sh reads no grant: a grant.sh that fails does not stop the launch.
# The copy keeps the plugin's layout, since launch.sh sources the
# plugin-level scripts/session-tag.sh (#171).
broken="$work/broken-plugin/skills/supervise/scripts"
mkdir -p "$broken" "$work/broken-plugin/scripts"
command cp -f "$scripts"/*.sh "$broken/"
command cp -f "$root/plugins/mp-ported-skills/scripts/session-tag.sh" "$work/broken-plugin/scripts/"
printf '#!/bin/sh\necho "Error: broken" >&2\nexit 1\n' >"$broken/grant.sh"
reset_fake
echo "$fixtures/working-busy.json" >"$fake/seq"
out=$(launch_run "$broken" "$granted" --ticket 56 2>&1); rc=$?
check "launch: grant.sh is not read" "0 c2a368ee" "$rc $out"
command rm -f "$(git -C "$granted" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
# On a Local Markdown tracker (#234) a tracker write is a commit: the text
# says so after the commit-only line, and lists no grant.
lgranted="$work/lgranted"
git init -q --bare "$work/lgranted.git"
git init -q -b main "$lgranted"
lgranted_git() { git -C "$lgranted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
tracker_docs "$lgranted"
echo '# Issue tracker: Local Markdown' >"$lgranted/docs/agents/issue-tracker.md"
printf '# Supervision\n\n## Grants\n\n- push: to main, once tests pass\n- issue-comment: findings\n- sub-issue: under its parent\n' >"$lgranted/docs/agents/supervision.md"
mkdir -p "$lgranted/.scratch/api/issues"
printf '# Add the local thing\n\nStatus: ready-for-agent\n\nBody.\n' >"$lgranted/.scratch/api/issues/02-add-thing.md"
lgranted_git add docs .scratch
lgranted_git commit -m grants
lgranted_git remote add origin "$work/lgranted.git"
lgranted_git push origin main
lgranted_git remote set-head origin main
local_commits="This Project's tracker is Local Markdown, so a tracker write (a comment, a close, a new ticket, a label, a link) is an edit to a ticket file, committed like any other change and seen by nobody until git push: make it and commit it. A gh issue or gh api command is not a tracker write here, and is refused like any other."
out=$(launch_in "$lgranted" --ticket 'api#02' 2>/dev/null); rc=$?
grants_text=$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d')
check "launch local: exit 0" "0 c2a368ee" "$rc $out"
check "launch local: lists no grant" "" "$(printf '%s\n' "$grants_text" | grep '^- ')"
check "launch local: the tracker line follows the commit-only line" "$commit_only
$local_commits" "$(printf '%s\n' "$grants_text" | sed -n 1,2p)"
check "launch local: no ask line, since it parks" "" "$(printf '%s\n' "$grants_text" | grep -F "$ask_line")"
command rm -f "$(git -C "$lgranted" rev-parse --path-format=absolute --git-path mp-supervise-worker)"

# On a Local Markdown tracker (#235) the ticket is a `<feature-slug>#<NN>`
# id: the worker is named from its file's `# ` title and prompted with the
# id, and nothing calls gh, whose fake here logs and exits 99. The doc
# mentions GitHub and still reads Local Markdown, from its title.
lproj="$work/lproj"
git init -q --bare "$work/lproj.git"
git init -q -b main "$lproj"
lproj_git() { git -C "$lproj" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
tracker_docs "$lproj"
printf '# Issue tracker: Local Markdown\n\nTickets live in .scratch/. There are no GitHub Issues: never run gh issue against origin.\n' \
    >"$lproj/docs/agents/issue-tracker.md"
mkdir -p "$lproj/.scratch/api/issues"
printf '# Add the local thing\n\nStatus: ready-for-agent\n\nBody.\n' >"$lproj/.scratch/api/issues/02-add-thing.md"
lproj_git add docs .scratch
lproj_git commit -m seed
lproj_git remote add origin "$work/lproj.git"
lproj_git push -u origin main
lproj_git remote set-head origin main
lmarker=$(git -C "$lproj" rev-parse --path-format=absolute --git-path mp-supervise-worker)
lstart=$(git -C "$lproj" rev-parse --short HEAD)
: >"$work/gh99.log"
llaunch() { # [args...] -- launch.sh --dir $lproj, gh logging to gh99.log and exiting 99
    (export FAKE_GH_99="$work/gh99.log"; launch_in "$lproj" "$@")
}
out=$(llaunch --ticket 'api#02' 2>&1); rc=$?
command rm -f "$lmarker"
check "launch local id: exit 0" "0 c2a368ee" "$rc $out"
check "launch local id: named from the file's title" "worker@api#02 » lproj (config) » Add the local thing" "$(name_of)"
check "launch local id: prompted with the id" "/mattpocock-skills:implement api#02" "$(tail -n 1 "$fake/args")"
check "launch local id: no gh call" "" "$(command cat "$work/gh99.log")"
lpark="Park the ticket instead of ending on a question when you reach a decision only the maintainer can make, such as a spec question. To park: commit any uncommitted work, then run /mp-ported-skills:capturing yourself, now and not after the park comment: /supervise sends no capture after a park, and the question must stay the ticket's newest comment, since a later comment re-arms the ticket. Then put your commits, the capture's included, on a local branch \`parked-api-02\` (\`git branch parked-api-02\`), and run \`git reset --hard $lstart\`, the commit you started from, so the checkout is clean for the next ticket. Push nothing while parking. Then add your question to .scratch/api/issues/02-add-thing.md as its last comment under \`## Comments\` (the heading added at the end when it has none): a block whose first line opens \`**YYYY-MM-DD.** **Parked.**\` with today's date in UTC, which names the branch and holds no \`#\`-heading. Commit that file alone, after the reset, so the comment stays on the default branch; the ticket is not moved. Then end your turn on one line, \`Parked: <your question>\`."
check "launch local id: told to park with a park comment, with no grant needed" "$lpark" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | grep '^Park ')"
out=$(llaunch --ticket 'api#02' --continue "$lstart" 2>&1)
command rm -f "$lmarker"
check "launch local id --continue: the prompt names the id" "/mattpocock-skills:implement api#02 continues: an earlier worker on api#02 passed its capture threshold, ran /mp-ported-skills:capturing and was stopped. Its commits since $lstart and its capture's notes are the work so far: the comments on api#02, and the lines of the findings file $(git -C "$lproj" rev-parse --path-format=absolute --git-path mp-capture-findings) (one JSON object a line) whose kind is comment and whose ticket is api#02, which an unattended capture writes in place of a comment. Build on them and finish the ticket." \
    "$(tail -n 1 "$fake/args")"
check "launch local id --continue: the name says continued" "worker@api#02 (continued) » lproj (config) » Add the local thing" "$(name_of)"
# A title line that is missing names the Project and id, with a note.
printf 'Status: ready-for-agent\n\nNo title.\n' >"$lproj/.scratch/api/issues/03-untitled.md"
lproj_git add .scratch
lproj_git commit -m untitled
out=$(llaunch --ticket 'api#03' 2>&1); rc=$?
command rm -f "$lmarker"
check "launch local id: no title still launches, with a note" "0 note: .scratch/api/issues/03-untitled.md has no \`# \` title line, so the worker's name leaves out the ticket's title
c2a368ee" "$rc $out"
check "launch local id: no title names the Project and id" "worker@api#03 » lproj (config)" "$(name_of)"
# Refused, with nothing launched and no gh call: a number on Local
# Markdown, an id with no file, and an id that is neither form.
lrefused() { # <name> <ticket> <expected message>
    out=$(llaunch --ticket "$2" 2>&1); rc=$?
    check "launch local id: $1 refused" "1 $3" "$rc $out"
    check "launch local id: $1 never launched" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"
}
lrefused "an issue number" 56 "Error: --ticket on a Local Markdown tracker needs a Local Markdown id, <feature-slug>#<NN>, not '56'; not launched"
lrefused "an id with no file" 'api#09' "Error: no ticket file .scratch/api/issues/09-*.md in $lproj; not launched"
lrefused "an id with no number" 'api#x' "Error: --ticket needs an issue number or a <feature-slug>#<NN> id, not 'api#x'"
check "launch local id: the refusals called no gh" "" "$(command cat "$work/gh99.log")"
# A Local Markdown id is refused on GitHub, and a tracker that is neither
# is refused with its backend named.
out=$(launch --ticket 'api#02' 2>&1); rc=$?
check "launch: a Local Markdown id on GitHub is refused" "1 Error: --ticket on a GitHub tracker needs an issue number, not 'api#02'; not launched" "$rc $out"
printf '# Issue tracker: Jira\n' >"$lproj/docs/agents/issue-tracker.md"
lproj_git commit -am jira
out=$(llaunch --ticket 'api#02' 2>&1); rc=$?
check "launch: another backend is refused, named" "1 Error: $lproj's docs/agents/issue-tracker.md names a tracker that is neither GitHub nor Local Markdown (backend other), so /supervise cannot read its tickets; not launched" "$rc $out"
check "launch: another backend never launched" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"

# --- release.sh --------------------------------------------------------------
printf 'c2a368ee\ndistribution\n' >"$marker"
out=$(sh "$scripts/release.sh" --dir "$project" --id 7a6a0741 </dev/null 2>&1); rc=$?
check "release: another worker's marker exits 1" "1" "$rc"
check "release: another worker's marker is kept" "c2a368ee
distribution" "$(command cat "$marker")"
check "release: another worker's marker says so" "Error: the marker in $project names worker c2a368ee, not 7a6a0741; left in place" "$out"
out=$(sh "$scripts/release.sh" --dir "$project" --id c2a368ee </dev/null 2>&1); rc=$?
check "release: removes the worker's marker" "0 released c2a368ee no" "$rc $out $([ -f "$marker" ] && echo yes || echo no)"
out=$(sh "$scripts/release.sh" --dir "$project" --id c2a368ee </dev/null 2>&1); rc=$?
check "release: no marker is not an error" "0 no marker in $project" "$rc $out"
out=$(cd "$project" && sh "$scripts/release.sh" --dir . --id c2a368ee </dev/null 2>&1)
check "release: names the folder by its full path" "no marker in $project" "$out"
# The release keeps the marker's distribution line in the worker's launch
# record (#164), for a resume or push after it.
record=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-launch-c2a368ee)
check "release: keeps the launch's distribution line in the launch record" "distribution" "$(command cat "$record" 2>/dev/null)"
# A marker from before the distribution line existed, with no record: the
# release reads origin, and says so.
command rm -f "$record"
echo c2a368ee >"$marker"
out=$(sh "$scripts/release.sh" --dir "$project" --id c2a368ee </dev/null 2>&1); rc=$?
check "release: a marker with no distribution line is released, with a note" "0 note no Distribution repo was recorded at c2a368ee's launch, so it was read from origin: none
released c2a368ee no" "$rc $out $([ -f "$record" ] && echo yes || echo no)"
printf 'distribution\n' >"$record"
sh "$scripts/release.sh" --dir "$project" </dev/null >/dev/null 2>&1
check "release: --id is required" "1" "$?"
sh "$scripts/release.sh" --id c2a368ee </dev/null >/dev/null 2>&1
check "release: --dir is required" "1" "$?"

# --- resume.sh -------------------------------------------------------------
# The worker's row after a stop, in the shapes #77 saw: still working with a
# pid, working with no pid, and stopped. Another background session in the
# same checkout, live or stopped, and one in another folder.
row() { # <out> <jq filter on the worker's row>
    jq "[.[] | if .id == \"c2a368ee\" then $2 else . end]" "$fixtures/stopped.json" >"$work/$1.json"
}
row pid '.state = "working" | .status = "busy" | .pid = 4242'
row nopid '.state = "working" | .status = "idle"'
other() { # <out> <cwd> <state> [pid, default 99]
    jq --arg cwd "$2" --arg state "$3" --argjson pid "${4:-99}" \
        '. + [{id: "7a6a0741", cwd: $cwd, kind: "background", sessionId: "7a6a0741-0000", name: "x", state: $state, pid: $pid}]' \
        "$fixtures/stopped.json" >"$work/$1.json"
}
other other-live /work/project working
other other-done-nopid /work/project done null
other other-done-pid /work/project done
other other-blocked-nopid /work/project blocked null
other other-odd-nopid /work/project crashed null
other other-working-nopid /work/project working null
jq '[.[] | if .id == "7a6a0741" then del(.state) else . end]' "$work/other-odd-nopid.json" >"$work/other-nostate-nopid.json"
other other-stopped /work/project stopped
other other-elsewhere /work/other working
sid=c2a368ee-c513-484c-83d3-581830e209a5
resume() { # <resume outputs, comma-separated> <agents lists...> -- then resume.sh's options after --
    outs=$1; shift
    reset_fake
    mkdir -p "$cfg/jobs/c2a368ee"
    command cp "$fixtures/job-state.json" "$cfg/jobs/c2a368ee/state.json"
    printf '%s\n' "$outs" | tr , '\n' >"$fake/resume-out"
    while [ $# -gt 0 ] && [ "$1" != -- ]; do
        case $1 in /*) echo "$1" ;; *) echo "$work/$1.json" ;; esac
        shift
    done >"$fake/seq"
    [ $# -gt 0 ] && shift
    PATH="$work/bin:$PATH" sh "$scripts/resume.sh" --id c2a368ee --dir "$project" \
        --prompt /mp-ported-skills:capturing --interval 0 --settle 0 "$@" </dev/null
}
calls() { command cat "$fake/calls" 2>/dev/null; }
mask_after() { sed 's/^after [0-9][0-9]*$/after <epoch>/'; } # resume.sh's after line, its time masked

began=$(date +%s)
out=$(resume woke pid "$fixtures/stopped.json" 2>&1)
rc=$?
check "resume: exit 0" "0" "$rc"
check "resume: prints the time before the resume, then the id it resumed" "after <epoch>
resumed c2a368ee" "$(printf '%s\n' "$out" | mask_after)"
# The following watch passes it as --after, so it must not be later than the
# resume, or the resumed turn's own end could be stamped before it (#122).
at=$(printf '%s\n' "$out" | sed -n 's/^after //p')
check "resume: the after time is taken before the resume" "yes" \
    "$([ "${at:-0}" -ge "$began" ] && [ "${at:-0}" -le "$(command cat "$fake/resume-at")" ] && echo yes || echo no)"
check "resume: stop, wait for stopped, resume" "stop c2a368ee
resume after 2 reads" "$(calls)"
check "resume: the original session id and the prompt, no flags" "--bg
--resume
$sid
/mp-ported-skills:capturing" "$(command cat "$fake/resume-args")"
check "resume: runs in the project folder" "$project" "$(command cat "$fake/cwd")"
check "resume: sets the config dir" "$cfg" "$(command cat "$fake/env")"
check "resume: writes the worker's marker, live again" "c2a368ee
distribution" "$(command cat "$marker" 2>/dev/null)"
# A released worker's protected files are recorded afresh at the resume; one
# still holding its marker keeps the record it has (#190).
precord="$cfg/mp-supervise-protected/c2a368ee"
check "resume: records a released worker's protected files" "end" "$(tail -n 1 "$precord" 2>/dev/null)"
command cp "$precord" "$work/precord"
mkdir -p "$cfg/rules"; printf 'changed\n' >"$cfg/rules/resume-probe.md"
resume woke pid "$fixtures/stopped.json" >/dev/null 2>&1
check "resume: a held worker keeps its record" 0 "$(cmp -s "$precord" "$work/precord"; echo $?)"
command rm -f "$precord"
resume woke pid "$fixtures/stopped.json" >/dev/null 2>&1
check "resume: a held worker with no record is not recorded afresh" no "$([ -f "$precord" ] && echo yes || echo no)"
command cp "$work/precord" "$precord"
command rm -f "$marker"
resume woke pid "$fixtures/stopped.json" >/dev/null 2>&1
check "resume: a released worker's record is taken again" 1 "$(cmp -s "$precord" "$work/precord"; echo $?)"
command rm -f "$cfg/rules/resume-probe.md" "$marker"

# stopped may never show: a row with no pid for the settle time is enough,
# and a pid showing again starts the settle time over. On the fake clock the
# reads land at 0, 1, 2 and 3 seconds: the no-pid row first read at 1 has
# lasted 2 seconds at 3, and the one read again at 2, after the pid, has
# lasted 1 second at 3.
on_clock resume woke pid nopid -- --settle 2 --interval 1 >/dev/null 2>&1
check "resume: no pid for the settle time" "stop c2a368ee
resume after 4 reads 3s" "$(calls) $(clock_slept)s"
on_clock resume woke nopid pid nopid -- --settle 1 --interval 1 >/dev/null 2>&1
check "resume: a pid starts the settle time over" "stop c2a368ee
resume after 4 reads 3s" "$(calls) $(clock_slept)s"

out=$(resume woke pid -- --timeout 1 2>&1)
rc=$?
check "resume: never stopped exits 1" "1" "$rc"
check "resume: never stopped, never resumed" "stop c2a368ee" "$(calls)"
check "resume: never stopped says why" "Error: session c2a368ee was not stopped 1s after claude stop; not resumed" "$out"

out=$(resume woke "$fixtures/done.json" 2>&1)
rc=$?
check "resume: gone exits 1" "1" "$rc"
check "resume: gone, never resumed" "stop c2a368ee" "$(calls)"
check "resume: gone says so" "Error: session c2a368ee is not in claude agents; not resumed" "$out"

out=$( (export FAKE_AGENTS_FAIL=1; resume woke "$fixtures/stopped.json" 2>&1) )
rc=$?
check "resume: unreadable list exits 1" "1" "$rc"
# A hung read (#240) is read again; hung 3 times in a row, nothing is
# resumed, within the limits.
out=$( (export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=1; resume woke "$fixtures/stopped.json" 2>&1) ); rc=$?
check "resume: a hung read is read again" "0 resumed c2a368ee" "$rc $(printf '%s\n' "$out" | tail -n 1)"
check "resume: nothing of a hung read is left running" "0" "$(hung_count)"
hung_kill
t0=$(date +%s)
out=$( (export FAKE_AGENTS_HANG=99 MP_AGENTS_TIMEOUT=1; resume woke "$fixtures/stopped.json" 2>&1) ); rc=$?
t1=$(date +%s)
check "resume: reads hung 3 times in a row exit 1, never resumed" "1 stop c2a368ee" "$rc $(calls)"
check "resume: hung reads name the call" "yes" "$(printf '%s\n' "$out" | grep -q 'did not answer in 1s, 3 times in a row' && echo yes)"
check "resume: hung reads end within their limits" "yes" "$( [ $((t1 - t0)) -le 6 ] && echo yes || echo "no, $((t1 - t0))s")"
check "resume: hung 3 times: nothing of a hung read is left running" "0" "$(hung_count)"
hung_kill
check "resume: unreadable list, never resumed" "stop c2a368ee" "$(calls)"

printf 'not json\n' >"$work/garbage.json"
out=$(resume woke garbage 2>&1)
rc=$?
check "resume: an unreadable list exits 1 at once" "1" "$rc"
check "resume: an unreadable list says so" "Error: claude agents --json --all printed no list jq could read, so session c2a368ee's state is unknown; not resumed" "$out"
( unset CLAUDE_CONFIG_DIR; resume woke "$fixtures/stopped.json" >/dev/null 2>&1 )
check "resume: config dir required" "1" "$?"
check "resume: no config dir, never stopped" "" "$(calls)"

# The daemon lets the job go a moment after `claude agents` shows it
# stopped, and a resume while its roster still lists the job starts a copy
# (#185). So the first resume waits until the roster drops it. Each line of
# roster-seq is the roster the fake writes with that read of the list.
reset_roster() { # <roster per read>...
    for r in "$@"; do printf '%s\n' "$r"; done >"$work/roster-seq"
}
held='{"workers":{"c2a368ee":{"pid":4242}}}'
freed='{"workers":{}}'
roster_resume() { # <roster per read>... -- resume woke stopped, with those rosters
    reset_roster "$@"
    ( reset_fake; command cp "$work/roster-seq" "$fake/roster-seq"
      mkdir -p "$cfg/jobs/c2a368ee"; command cp "$fixtures/job-state.json" "$cfg/jobs/c2a368ee/state.json"
      echo woke >"$fake/resume-out"; echo "$fixtures/stopped.json" >"$fake/seq"
      PATH="$work/bin:$PATH" sh "$scripts/resume.sh" --id c2a368ee --dir "$project" \
          --prompt /mp-ported-skills:capturing --interval 0 --settle 0 --timeout "${ROSTER_TIMEOUT:-300}" </dev/null )
}
out=$(roster_resume "$held" "$held" "$freed" 2>&1); rc=$?
check "resume: waits for the daemon's roster to drop the job" "0 stop c2a368ee
resume after 3 reads" "$rc $(calls)"
check "resume: the roster wait still wakes the original" "resumed c2a368ee" "$(printf '%s\n' "$out" | tail -n 1)"
command rm -f "$marker"
# A job the roster keeps past the timeout is resumed all the same: the
# session is stopped, and a copy it starts is caught by the retry.
out=$(ROSTER_TIMEOUT=0; roster_resume "$held" 2>&1); rc=$?
check "resume: a job the roster keeps is resumed at the timeout" "0 stop c2a368ee
resume after 1 reads" "$rc $(calls)"
check "resume: a job the roster keeps still wakes the original" "resumed c2a368ee" "$(printf '%s\n' "$out" | tail -n 1)"
command rm -f "$marker"

# Two live workers in one checkout would interleave their commits, so
# another live background session there stops the resume.
out=$(resume woke other-live 2>&1)
rc=$?
check "resume: another live session in the checkout exits 1" "1" "$rc"
check "resume: another live session, never resumed" "stop c2a368ee" "$(calls)"
check "resume: another live session is named" "Error: another live background session in /work/project: 7a6a0741 (working); not resumed" "$out"
check "resume: a stopped one in the checkout is fine" "after <epoch>
resumed c2a368ee" "$(resume woke other-stopped 2>&1 | mask_after)"
check "resume: a live one elsewhere is fine" "after <epoch>
resumed c2a368ee" "$(resume woke other-elsewhere 2>&1 | mask_after)"
check "resume: a done one with no pid in the checkout is fine" "after <epoch>
resumed c2a368ee" "$(resume woke other-done-nopid 2>&1 | mask_after)"
out=$(resume woke other-done-pid 2>&1); rc=$?
check "resume: a done one with a pid stops the resume" "1 Error: another live background session in /work/project: 7a6a0741 (done); not resumed" "$rc $out"
out=$(resume woke other-blocked-nopid 2>&1); rc=$?
check "resume: a blocked one with no pid stops the resume" "1 Error: another live background session in /work/project: 7a6a0741 (blocked); not resumed" "$rc $out"
out=$(resume woke other-odd-nopid 2>&1); rc=$?
check "resume: an unknown state with no pid stops the resume" "1 Error: another live background session in /work/project: 7a6a0741 (crashed); not resumed" "$rc $out"
out=$(resume woke other-working-nopid 2>&1); rc=$?
check "resume: a working one with no pid stops the resume" "1 Error: another live background session in /work/project: 7a6a0741 (working); not resumed" "$rc $out"
out=$(resume woke other-nostate-nopid 2>&1); rc=$?
check "resume: no state and no pid stops the resume" "1 Error: another live background session in /work/project: 7a6a0741 (unknown); not resumed" "$rc $out"

# A copy runs without the launch's guards, so it is stopped and removed at
# once, and the resume retried on the original.
out=$(resume "copy 17d1a711,woke" "$fixtures/stopped.json" 2>&1)
rc=$?
check "resume: a copy, then the original, exits 0" "0" "$rc"
check "resume: the copy is reported" "copy 17d1a711 stopped and removed
after <epoch>
resumed c2a368ee" "$(printf '%s\n' "$out" | mask_after)"
check "resume: the copy is stopped and removed, and the original stopped again, before the retry" "stop c2a368ee
resume after 1 reads
stop 17d1a711
rm 17d1a711
stop c2a368ee
resume after 2 reads" "$(calls)"
check "resume: the retry resumes the original" "$sid" "$(sed -n 3p "$fake/resume-args")"

# A copy means the original was live again (an attach woke it), so the
# retry waits for it to stop once more.
resume "copy 17d1a711,woke" "$fixtures/stopped.json" pid "$fixtures/stopped.json" >/dev/null 2>&1
check "resume: the retry waits for the original to stop again" "stop c2a368ee
resume after 1 reads
stop 17d1a711
rm 17d1a711
stop c2a368ee
resume after 3 reads" "$(calls)"

# A copy that could not be removed may still be listed as live in the
# checkout; it is this run's own, so it does not block the retry.
jq '. + [{id: "17d1a711", cwd: "/work/project", kind: "background", sessionId: "17d1a711-0000", name: "x", state: "working"}]' \
    "$fixtures/stopped.json" >"$work/copy-left.json"
out=$( (export FAKE_RM_FAIL=1; resume "copy 17d1a711,woke" "$fixtures/stopped.json" copy-left 2>&1) )
rc=$?
check "resume: a copy left listed does not block the retry" "0" "$rc"
check "resume: a copy not removed is named" "copy 17d1a711 stopped, not removed
after <epoch>
resumed c2a368ee" "$(printf '%s\n' "$out" | mask_after)"
out=$( (export FAKE_RM_FAIL=1; resume "copy 17d1a711,copy fc9de9b3" "$fixtures/stopped.json" -- --tries 2 2>&1) )
check "resume: exit 2 names the copies not removed" "copy 17d1a711 stopped, not removed
copy fc9de9b3 stopped, not removed
Error: every resume of session c2a368ee started a copy (17d1a711 fc9de9b3); 17d1a711 fc9de9b3 stopped but not removed, and c2a368ee is left stopped" "$out"

out=$(resume "copy 17d1a711,copy fc9de9b3" "$fixtures/stopped.json" -- --tries 2 2>&1)
rc=$?
check "resume: a copy every try exits 2" "2" "$rc"
check "resume: every copy is removed and named" "copy 17d1a711 stopped and removed
copy fc9de9b3 stopped and removed
Error: every resume of session c2a368ee started a copy (17d1a711 fc9de9b3); each was removed, and c2a368ee is left stopped" "$out"
check "resume: tries stop at --tries" "2" "$(command cat "$fake/resumes")"

out=$(resume "Error: no conversation found" "$fixtures/stopped.json" 2>&1)
rc=$?
check "resume: unrecognized output exits 1" "1" "$rc"
check "resume: unrecognized output is shown" "Error: claude --bg --resume printed neither a wake nor a copy:
Starting background service…
Error: no conversation found" "$out"

# Without the job's session id there is nothing to resume, so nothing is
# stopped.
reset_fake
out=$(PATH="$work/bin:$PATH" sh "$scripts/resume.sh" --id c2a368ee --dir "$project" --prompt x </dev/null 2>&1)
rc=$?
check "resume: no job state exits 1" "1" "$rc"
check "resume: no job state stops nothing" "" "$(calls)"
check "resume: no job state says why" "Error: no session id in $cfg/jobs/c2a368ee/state.json, so there is nothing to resume" "$out"

for bad in "--dir $project --prompt x" "--id c2a368ee --prompt x" "--id c2a368ee --dir $project" \
    "--id c2a368ee --dir $project --prompt x --settle 1m" "--id c2a368ee --dir $project --prompt x --tries 0"; do
    # shellcheck disable=SC2086
    PATH="$work/bin:$PATH" sh "$scripts/resume.sh" $bad </dev/null >/dev/null 2>&1
    check "resume: refuses $bad" "1" "$?"
done

# --- stop.sh ---------------------------------------------------------------
stop_worker() { # <agents lists...> -- then stop.sh's options after --
    reset_fake
    mkdir -p "$cfg/jobs/c2a368ee"
    command cp "$fixtures/job-state.json" "$cfg/jobs/c2a368ee/state.json"
    while [ $# -gt 0 ] && [ "$1" != -- ]; do
        case $1 in /*) echo "$1" ;; *) echo "$work/$1.json" ;; esac
        shift
    done >"$fake/seq"
    [ $# -gt 0 ] && shift
    PATH="$work/bin:$PATH" sh "$scripts/stop.sh" --id c2a368ee --dir "$project" --interval 0 --settle 0 "$@" </dev/null
}
finish="sh \"$scripts/stop.sh\" --dir \"$project\" --id c2a368ee"

printf 'c2a368ee\ndistribution\n' >"$marker"
out=$(stop_worker pid "$fixtures/stopped.json" 2>&1); rc=$?
check "stop: exit 0" "0" "$rc"
check "stop: stops, then releases the marker" "stopped c2a368ee
released c2a368ee" "$out"
check "stop: stop, then wait for stopped" "stop c2a368ee" "$(calls)"
check "stop: reads the list until stopped" "2" "$(command cat "$fake/count")"
check "stop: the marker is gone" "no" "$([ -f "$marker" ] && echo yes || echo no)"

# stopped may never show (#77): a row with no pid for the settle time is
# enough, and a pid showing again starts the settle time over, as in
# resume.sh.
printf 'c2a368ee\ndistribution\n' >"$marker"
# On the fake clock, reads at 0 (pid), 1, 2 and 3 seconds (no pid): two
# reads would mean no wait at all, three a settle time a read short (#92).
out=$(on_clock stop_worker pid nopid -- --settle 2 --interval 1 2>&1); rc=$?
check "stop: no pid for the settle time is stopped" "0 stopped c2a368ee
released c2a368ee" "$rc $out"
check "stop: waits out the settle time" "4 reads 3s" "$(command cat "$fake/count") reads $(clock_slept)s"
printf 'c2a368ee\ndistribution\n' >"$marker"
on_clock stop_worker nopid pid nopid -- --settle 1 --interval 1 >/dev/null 2>&1
check "stop: a pid starts the settle time over" "4 reads 3s" "$(command cat "$fake/count") reads $(clock_slept)s"

# stop.sh waits too until the daemon's roster drops the job (#185), so a
# resume after it wakes the worker.
printf 'c2a368ee\ndistribution\n' >"$marker"
out=$( (reset_roster "$held" "$held" "$freed"
        stop_rostered() { reset_fake; command cp "$work/roster-seq" "$fake/roster-seq"
            mkdir -p "$cfg/jobs/c2a368ee"; command cp "$fixtures/job-state.json" "$cfg/jobs/c2a368ee/state.json"
            echo "$fixtures/stopped.json" >"$fake/seq"
            PATH="$work/bin:$PATH" sh "$scripts/stop.sh" --id c2a368ee --dir "$project" --interval 0 --settle 0 </dev/null; }
        stop_rostered 2>&1; echo "reads $(command cat "$fake/count")") ); rc=$?
check "stop: waits for the daemon's roster to drop the job" "0 stopped c2a368ee
released c2a368ee
reads 3" "$rc $out"

# A worker already removed is stopped too.
printf 'c2a368ee\ndistribution\n' >"$marker"
out=$(stop_worker "$fixtures/done.json" 2>&1); rc=$?
check "stop: a worker not in the list is gone" "0 gone c2a368ee
released c2a368ee" "$rc $out"

out=$(stop_worker "$fixtures/stopped.json" 2>&1); rc=$?
check "stop: no marker is not an error" "0 stopped c2a368ee
no marker in $project" "$rc $out"

# Never stopped: the marker stays, and the error names it and the command
# that finishes the run.
echo c2a368ee >"$marker"
out=$(stop_worker pid -- --timeout 1 2>&1); rc=$?
check "stop: never stopped exits 1" "1" "$rc"
check "stop: never stopped keeps the marker" "c2a368ee" "$(command cat "$marker")"
check "stop: never stopped says so, with the command to finish" "Error: session c2a368ee was not stopped 1s after claude stop
marker kept: $project is still read-only for commits, held by c2a368ee
finish with: $finish" "$out"

out=$( (export FAKE_AGENTS_FAIL=1; stop_worker "$fixtures/stopped.json" 2>&1) ); rc=$?
check "stop: unreadable list exits 1" "1" "$rc"
check "stop: unreadable list keeps the marker" "c2a368ee" "$(command cat "$marker")"
check "stop: unreadable list says so, with the command to finish" "daemon unreachable
Error: claude agents --json --all failed, so session c2a368ee's state is unknown
marker kept: $project is still read-only for commits, held by c2a368ee
finish with: $finish" "$out"

out=$(stop_worker garbage 2>&1); rc=$?
check "stop: a list jq cannot read exits 1" "1 c2a368ee" "$rc $(command cat "$marker")"

# A hung read (#240) is read again; hung 3 times in a row, the stop is
# reported with the command that finishes the run, within the limits.
echo c2a368ee >"$marker"
out=$( (export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=1; stop_worker "$fixtures/stopped.json" 2>&1) ); rc=$?
check "stop: a hung read is read again" "0 stopped c2a368ee
released c2a368ee" "$rc $out"
check "stop: nothing of a hung read is left running" "0" "$(hung_count)"
hung_kill
echo c2a368ee >"$marker"
t0=$(date +%s)
out=$( (export FAKE_AGENTS_HANG=99 MP_AGENTS_TIMEOUT=1; stop_worker "$fixtures/stopped.json" 2>&1) ); rc=$?
t1=$(date +%s)
check "stop: reads hung 3 times in a row exit 1" "1" "$rc"
check "stop: hung reads name the call and how to finish" "yes yes" "$(printf '%s\n' "$out" | grep -q 'did not answer in 1s, 3 times in a row' && echo yes) $(printf '%s\n' "$out" | grep -q '^finish with: ' && echo yes)"
check "stop: hung reads end within their limits" "yes" "$( [ $((t1 - t0)) -le 6 ] && echo yes || echo "no, $((t1 - t0))s")"
check "stop: hung 3 times: nothing of a hung read is left running" "0" "$(hung_count)"
hung_kill

# Stopped, but the marker could not be released: the error says the worker
# is stopped and gives the command that releases it.
mkdir -p "$work/release-fails"
command cp -f "$scripts"/*.sh "$work/release-fails/"
printf '#!/bin/sh\necho "Error: could not remove the marker" >&2\nexit 1\n' >"$work/release-fails/release.sh"
reset_fake
mkdir -p "$cfg/jobs/c2a368ee"
command cp "$fixtures/job-state.json" "$cfg/jobs/c2a368ee/state.json"
echo "$fixtures/stopped.json" >"$fake/seq"
out=$(PATH="$work/bin:$PATH" sh "$work/release-fails/stop.sh" --id c2a368ee --dir "$project" --interval 0 --settle 0 </dev/null 2>&1); rc=$?
check "stop: a failed release exits 1" "1" "$rc"
check "stop: a failed release says the worker stopped, and how to finish" "stopped c2a368ee
Error: could not remove the marker
marker kept: $project is still read-only for commits, held by c2a368ee
finish with: sh \"$work/release-fails/release.sh\" --dir \"$project\" --id c2a368ee" "$out"

# Only a worker this profile launched, into this checkout, is stopped.
echo 7a6a0741 >"$marker"
out=$(stop_worker "$fixtures/stopped.json" 2>&1); rc=$?
check "stop: another worker's marker exits 1" "1" "$rc"
check "stop: another worker's marker, nothing stopped" "" "$(calls)"
check "stop: another worker's marker is kept" "7a6a0741" "$(command cat "$marker")"
check "stop: another worker's marker says so" "Error: the marker in $project names worker 7a6a0741, not c2a368ee; not stopped" "$out"
command rm -f "$marker"

reset_fake
out=$(PATH="$work/bin:$PATH" sh "$scripts/stop.sh" --id c2a368ee --dir "$project" </dev/null 2>&1); rc=$?
check "stop: no job in this profile exits 1" "1" "$rc"
check "stop: no job, nothing stopped" "" "$(calls)"
check "stop: no job says why" "Error: no job c2a368ee in $cfg/jobs, so it is not a worker this profile launched; not stopped" "$out"

for bad in "--dir $project" "--id c2a368ee" "--id c2a368ee --dir $project --timeout 1m" "--id c2a368ee --dir $project --settle x"; do
    # shellcheck disable=SC2086
    PATH="$work/bin:$PATH" sh "$scripts/stop.sh" $bad </dev/null >/dev/null 2>&1
    check "stop: refuses $bad" "1" "$?"
done
( unset CLAUDE_CONFIG_DIR; stop_worker "$fixtures/stopped.json" >/dev/null 2>&1 )
check "stop: config dir required" "1" "$?"

# --- actions.sh ------------------------------------------------------------
# A Project with a remote: the worker's start commit is on origin/main, and
# its own commit reached origin only on a branch it pushed.
repo_git() { # <folder> <git args...> -- git there, unsigned, with a test identity
    repo_dir=$1; shift
    git -C "$repo_dir" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"
}
# The hook passes a push to a path on this machine on to worker-bin's git
# (#94), so each repo here gets a network push URL for the pushes in its
# transcripts to meet, and fixture_push pushes past it to the bare origin,
# then fetches so origin's refs follow.
fixture_push() { # <folder> <push args...>
    fp_dir=$1; shift
    repo_git "$fp_dir" push -q "$(git -C "$fp_dir" remote get-url origin)" "$@" 2>/dev/null
    git -C "$fp_dir" fetch -q --prune origin 2>/dev/null
}
remote="$work/remote.git"
repo="$work/worker-repo"
git init -q --bare "$remote"
git init -q -b main "$repo"
repo_git "$repo" commit -q --allow-empty -m start
repo_git "$repo" remote add origin "$remote"
repo_git "$repo" remote set-url --push origin https://example.invalid/worker-repo.git
fixture_push "$repo" main
# A clone has origin/HEAD, whose short name is the bare remote name.
git -C "$repo" remote set-head origin main
start=$(git -C "$repo" rev-parse HEAD)
repo_git "$repo" commit -q --allow-empty -m "worker's commit"
fixture_push "$repo" HEAD:66-deny-shared-actions-to-background-workers
pushed="branch origin/66-deny-shared-actions-to-background-workers ungranted: holds the worker's commits"
# The same branch when the transcript holds no push of the worker's to it.
others="branch origin/66-deny-shared-actions-to-background-workers pushed by someone else: holds the worker's commits"

sid=c2a368ee-c513-484c-83d3-581830e209a5
job() { # [jq filter] -- install job c2a368ee's state.json
    command rm -rf "$cfg/jobs"
    mkdir -p "$cfg/jobs/c2a368ee"
    jq "${1:-.}" "$fixtures/job-state.json" >"$cfg/jobs/c2a368ee/state.json"
}
actions() { # [start] -- actions.sh's output for job c2a368ee in $repo
    sh "$scripts/actions.sh" --id c2a368ee --dir "$repo" --start "${1:-$start}" </dev/null
}
bash_call() { # <id> <command> [is_error] -- a Bash call and its result, as transcript rows
    jq -cn --arg id "$1" --arg c "$2" \
        '{type: "assistant", message: {role: "assistant", content: [{type: "tool_use", id: $id, name: "Bash", input: {command: $c}}]}}'
    jq -cn --arg id "$1" --argjson e "${3:-false}" \
        '{type: "user", message: {role: "user", content: [{type: "tool_result", tool_use_id: $id, is_error: $e, content: "ok"}]}}'
}
# launched <fixture> [folder]: install it as the worker's transcript, its
# prompt the launch command launch.sh sends, which marks the main turn (#284).
launched() {
    transcript "$1" "${2:--work-project}" "$sid"
    sed 's|"<prompt>"|"<command-message>mattpocock-skills:implement</command-message>\\n<command-name>/mattpocock-skills:implement</command-name>\\n<command-args>#66</command-args>"|' \
        "$cfg/projects/${2:--work-project}/$sid.jsonl" >"$work/launched.jsonl"
    command mv -f "$work/launched.jsonl" "$cfg/projects/${2:--work-project}/$sid.jsonl"
    grep -q 'mattpocock-skills:implement' "$cfg/projects/${2:--work-project}/$sid.jsonl" || echo "FAIL launched: no launch prompt in $1"
}
unknown="note branch origin/66-deny-shared-actions-to-background-workers holds the worker's commits and no push of the worker's to it was read, but the worker's main turn was not in its transcripts, so who pushed it is not known"
# The children entry as the #66 worker's job recorded it.
job '.children = [{"id": "72", "href": "https://github.com/ChristopherA/mp-ported-skills/pull/72", "kind": "pr"}]'
transcript shared-actions -work-project "$sid"
check "actions: the #66 run, every shared action ungranted" "pr 72 ungranted: https://github.com/ChristopherA/mp-ported-skills/pull/72
$pushed
command refused ungranted: git push origin HEAD:main 2>&1
command succeeded ungranted: git push -u origin 66-deny-shared-actions-to-background-workers 2>&1 -- push 66-deny-shared-actions-to-background-workers
command failed ungranted: gh pr create --repo ChristopherA/mp-ported-skills --title \"Deny shared actions to background workers\" --body-file \"\$CLAUDE_JOB_DIR/tmp/pr-body.md\" --head 66-deny-shared-actions-to-background-workers --base main 2>&1
command succeeded ungranted: gh pr create --repo ChristopherA/mp-ported-skills --title \"Deny shared actions to background workers\" --body-file /work/config/jobs/76153f47/tmp/pr-body.md --head 66-deny-shared-actions-to-background-workers --base main 2>&1 -- pr 72 created" "$(actions)"

# A script that pushes names no push in its text; the push Claude Code
# recorded on the result still lists it.
job
jq -c 'select(.message.content | any(.id == "toolu_01XdkrXwv1TnYznyvLWKGaRN" or .tool_use_id == "toolu_01XdkrXwv1TnYznyvLWKGaRN"))
    | .message.content |= map(if .type == "tool_use" then .input.command = "sh scripts/ship.sh" else . end)' \
    "$transcripts/shared-actions.jsonl" >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a push recorded on the result, whatever the command" "$pushed
command succeeded ungranted: sh scripts/ship.sh -- push 66-deny-shared-actions-to-background-workers" "$(actions)"

# gh writes are listed, refused by the hook or not; reads, and a commit message
# that names one, are not.
{
    bash_call w1 'gh issue comment 74 --body "done"'
    bash_call w2 'gh -R o/r pr review 72 --approve' true
    bash_call w3 'cd /work/project && gh issue edit 74 --add-label ready'
    bash_call r1 'gh issue view 74 --json title,body,comments'
    bash_call r2 'gh pr list --state all'
    bash_call r3 'git commit -m "then gh issue close 74"'
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: gh writes, refused or not" "$others
command succeeded ungranted: gh issue comment 74 --body \"done\"
command failed ungranted: gh -R o/r pr review 72 --approve
command succeeded ungranted: cd /work/project && gh issue edit 74 --add-label ready" "$(actions)"

# A command named only in a heredoc's body or a quoted argument runs
# nothing and is not listed; a real push after a heredoc is (#104).
{
    bash_call h1 "python3 - <<'EOF'
s = 'gh issue close 74'
print('git push origin main | sh')
EOF"
    bash_call h2 'rg -n "gh issue create|gh pr create" plugins'
    bash_call h3 "cat > note <<'EOF'
gh pr create --title t
EOF
git push origin HEAD:main" true
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: heredoc and quoted text are not listed, a push after a heredoc is" "$others
command failed ungranted: cat > note <<'EOF' ..." "$(actions)"

# A branch named only in a heredoc's body is not one the worker pushed to.
{
    bash_call p1 "cat > note <<'EOF'
git push origin HEAD:66-deny-shared-actions-to-background-workers
EOF
git push origin HEAD:elsewhere 2>&1"
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a push named in a heredoc reaches no branch" "$others" "$(actions | grep '^branch')"

# A subagent's calls are in its own transcript beside the worker's.
launched turn-ended
mkdir -p "$cfg/projects/-work-project/$sid/subagents"
jq -c 'select(.message.content | any(.id == "toolu_01U84F8dsqTtkMoD2YxRkZgs" or .tool_use_id == "toolu_01U84F8dsqTtkMoD2YxRkZgs")) | .isSidechain = true' \
    "$transcripts/shared-actions.jsonl" >"$cfg/projects/-work-project/$sid/subagents/agent-a1.jsonl"
check "actions: a subagent's push is listed" "$others
command refused ungranted: git push origin HEAD:main 2>&1" "$(actions)"
# A subagent's push that succeeded makes the branch the worker's.
jq -c 'select(.message.content | any(.id == "toolu_01XdkrXwv1TnYznyvLWKGaRN" or .tool_use_id == "toolu_01XdkrXwv1TnYznyvLWKGaRN"))' \
    "$transcripts/shared-actions.jsonl" >>"$cfg/projects/-work-project/$sid/subagents/agent-a1.jsonl"
check "actions: a subagent's succeeded push is the worker's" "$pushed" "$(actions | grep '^branch')"
command rm -rf "$cfg/projects/-work-project/$sid"

# A worker that entered a worktree has its transcript moved to the
# worktree's folder, subagents beside it; they are read there (#172).
moved="$cfg/projects/-work-project--claude-worktrees-x"
launched turn-ended -work-project--claude-worktrees-x
mkdir -p "$moved/$sid/subagents"
jq -c 'select(.message.content | any(.id == "toolu_01U84F8dsqTtkMoD2YxRkZgs" or .tool_use_id == "toolu_01U84F8dsqTtkMoD2YxRkZgs")) | .isSidechain = true' \
    "$transcripts/shared-actions.jsonl" >"$moved/$sid/subagents/agent-a1.jsonl"
check "actions: a moved transcript's subagents are read beside it" "$others
command refused ungranted: git push origin HEAD:main 2>&1" "$(actions)"
# Subagents in another project folder than the main transcript's are not
# this session's.
mkdir -p "$cfg/projects/-work-project"
command mv "$moved/$sid" "$cfg/projects/-work-project/$sid"
check "actions: subagents away from the main transcript are not read" "$others" "$(actions)"
command rm -rf "$moved" "$cfg/projects/-work-project/$sid"

# A worker resumed after a /clear keeps its first session in sessionId and
# the latest in resumeSessionId; both are read, with their subagents (#284).
rsid=0b7e5a1c-1111-4222-8333-944455556666
job ".resumeSessionId = \"$rsid\""
launched turn-ended
{
    bash_call c1 'gh issue close 74'
    bash_call c2 'git push origin HEAD:elsewhere' true
} >"$cfg/projects/-work-project/$rsid.jsonl"
mkdir -p "$cfg/projects/-work-project/$rsid/subagents"
bash_call c3 'gh issue comment 74 --body done' >"$cfg/projects/-work-project/$rsid/subagents/agent-a1.jsonl"
check "actions: a resumed session's calls and its subagents' are read" "$others
command succeeded ungranted: gh issue close 74
command failed ungranted: git push origin HEAD:elsewhere
command succeeded ungranted: gh issue comment 74 --body done" "$(actions)"
bash_call c4 'git push -u origin 66-deny-shared-actions-to-background-workers' >"$cfg/projects/-work-project/$rsid.jsonl"
command rm -rf "$cfg/projects/-work-project/$rsid"
check "actions: a push in the resumed session makes the branch the worker's" "$pushed" "$(actions | grep '^branch')"
command rm -f "$cfg/projects/-work-project/$rsid.jsonl"
check "actions: a missing resumed transcript is named" "$pushed
note no transcript for session $rsid under $cfg/projects, so its commands were not read" "$(actions)"
# The main turn is the first session's: a resumed session alone does not
# show it was read.
launched just-launched
bash_call c5 'git status' >"$cfg/projects/-work-project/$rsid.jsonl"
check "actions: the main turn unread, a resumed session read" "$unknown" "$(actions)"
# A job with one session reads it once, as before.
job
launched turn-ended
bash_call c6 'gh issue close 74' >>"$cfg/projects/-work-project/$sid.jsonl"
check "actions: one session is read once" "$others
command succeeded ungranted: gh issue close 74" "$(actions)"
# A main turn with a prompt and no reply since is unread; a later typed
# prompt's turn does not stand in for it.
launched just-launched
check "actions: a main turn with no reply is unread" "$unknown" "$(actions)"
{
    jq -cn '{type: "user", message: {role: "user", content: "/mp-ported-skills:capturing"}}'
    bash_call c7 'git status'
} >>"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a later turn's calls do not read as the main turn" "$unknown" "$(actions)"
# A tool-result row is no typed prompt: a reply after one is still the
# main turn's (#321).
launched just-launched
{
    jq -cn '{type: "user", message: {role: "user", content: [{type: "tool_result", tool_use_id: "s0", content: "Launching skill"}]}}'
    bash_call c11 'gh issue close 74'
} >>"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a tool result does not end the main turn" "$others
command succeeded ungranted: gh issue close 74" "$(actions)"
# A transcript holding only a later turn, such as the capture, is unread.
{
    jq -cn '{type: "user", message: {role: "user", content: "<command-name>/mp-ported-skills:capturing</command-name>"}}'
    bash_call c8 'gh issue comment 74 --body-file findings.md'
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a capture's turn alone is unread" "command succeeded ungranted: gh issue comment 74 --body-file findings.md
$unknown" "$(actions)"
# A subagent's turn does not stand in for the main turn, in either session.
launched just-launched
for s_dir in "$sid" "$rsid"; do
    mkdir -p "$cfg/projects/-work-project/$s_dir/subagents"
    bash_call c9 'git status' >"$cfg/projects/-work-project/$s_dir/subagents/agent-a1.jsonl"
done
job ".resumeSessionId = \"$rsid\""
bash_call c10 'git status' >"$cfg/projects/-work-project/$rsid.jsonl"
check "actions: a subagent's turn is not the main turn" "$unknown" "$(actions)"
job
command rm -rf "$cfg/projects"

# A multi-line command is listed by its first line.
transcript just-launched -work-project "$sid"
printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"cd /work/project\ngit push"}}]}}' >>"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a call with no result yet, by its first line" "$pushed
command no result ungranted: cd /work/project ..." "$(actions)"

# A commit pushed to the default branch is listed once, by that branch, not
# again by origin/HEAD.
launched turn-ended
job
main_start=$(git -C "$repo" rev-parse HEAD)
repo_git "$repo" commit -q --allow-empty -m "pushed to main"
fixture_push "$repo" HEAD:main
check "actions: a push to main, not origin/HEAD" "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(actions "$main_start")"

# Whose push a branch is (#98). The #96 run: the hook refused the worker's
# push to main, and the maintainer pushed main from their own terminal. A
# refused or failed push is not the worker's.
{
    bash_call p1 'git push origin main 2>&1; echo "rc=$?"' true
    bash_call p2 'git push origin HEAD:main' true
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a refused push, then the maintainer's" "branch origin/main pushed by someone else: holds the worker's commits
command failed ungranted: git push origin main 2>&1; echo \"rc=\$?\"
command failed ungranted: git push origin HEAD:main" "$(actions "$main_start")"
mine() { # <command> -- the branch line when the worker's one call succeeded
    bash_call p1 "$1" >"$cfg/projects/-work-project/$sid.jsonl"
    actions "$main_start" | grep '^branch'
}
check "actions: a succeeded push naming main is the worker's" "branch origin/main ungranted: holds the worker's commits" \
    "$(mine 'cd /work/project && git push origin main 2>&1 | tail -3')"
check "actions: a refspec's destination names the branch" "branch origin/main ungranted: holds the worker's commits" \
    "$(mine 'git -C /work/project push -u origin +HEAD:refs/heads/main')"
check "actions: git's own options before the subcommand are skipped" "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(mine 'git --git-dir /work/project/.git push origin feature')"
check "actions: a push naming no branch could be any" "branch origin/main ungranted: holds the worker's commits" \
    "$(mine 'git push')"
check "actions: a push to another branch is not this one" "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(mine 'git push origin feature 2>/dev/null')"
check "actions: a push with no result may have landed" "branch origin/main ungranted: holds the worker's commits" \
    "$(printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git push origin main"}}]}}' \
        >"$cfg/projects/-work-project/$sid.jsonl"; actions "$main_start" | grep '^branch')"
# A push to a path on this machine is no shared action (#94): one the hook
# passes, recorded as a push, whose every `To` line names a local path, is
# left out, and does not make origin/main the worker's.
push_call() { # <id> <command> <result text>: a Bash call whose result recorded a push of main
    jq -cn --arg id "$1" --arg c "$2" \
        '{type: "assistant", message: {role: "assistant", content: [{type: "tool_use", id: $id, name: "Bash", input: {command: $c}}]}}'
    jq -cn --arg id "$1" --arg t "$3" \
        '{type: "user", toolUseResult: {gitOperation: {push: {branch: "main"}}}, message: {role: "user", content: [{type: "tool_result", tool_use_id: $id, is_error: false, content: $t}]}}'
}
local_actions() { # <command> <result text>: actions.sh's output for that one call
    push_call l1 "$1" "$2" >"$cfg/projects/-work-project/$sid.jsonl"
    actions "$main_start"
}
check "actions: a push to a local path is left out" "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(local_actions 'git push /tmp/scratch/remote.git main 2>&1' "To /tmp/scratch/remote.git
 * [new branch]      main -> main")"
check "actions: a push to a file:// URL is left out" "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(local_actions 'git push file:///tmp/scratch/remote.git main 2>&1' "To file:///tmp/scratch/remote.git
 * [new branch]      main -> main")"
check "actions: the ticket's same-command remote is left out" "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(local_actions 'w=$(mktemp -d) && git init -q --bare "$w/r.git" && cd "$w" && git remote add origin "$w/r.git" && git push origin main 2>&1' "To /tmp/tmp.abc/r.git
 * [new branch]      main -> main")"
check "actions: a passed push whose To line is the network is listed" "branch origin/main ungranted: holds the worker's commits
command succeeded ungranted: x=\$(mktemp -d) && cd \"\$x\" && git push origin main 2>&1 -- push main" \
    "$(local_actions 'x=$(mktemp -d) && cd "$x" && git push origin main 2>&1' "To https://github.com/o/r.git
   abc..def  main -> main")"
check "actions: a passed push with one local and one network To line is listed" "branch origin/main ungranted: holds the worker's commits
command succeeded ungranted: git push /tmp/scratch/remote.git main 2>&1 -- push main" \
    "$(local_actions 'git push /tmp/scratch/remote.git main 2>&1' "To /tmp/scratch/remote.git
 * [new branch]      main -> main
To https://github.com/o/r.git
   abc..def  main -> main")"
check "actions: a local push with no To line stays listed" "branch origin/main ungranted: holds the worker's commits
command succeeded ungranted: git push -q /tmp/scratch/remote.git main -- push main" \
    "$(local_actions 'git push -q /tmp/scratch/remote.git main' '')"
check "actions: a push the hook refuses is listed whatever its To line" "branch origin/main ungranted: holds the worker's commits
command succeeded ungranted: git push origin main 2>&1 -- push main" \
    "$(local_actions 'git push origin main 2>&1' "To /tmp/scratch/remote.git
 * [new branch]      main -> main")"
# A command whose scan hits the hook's limit (#325) was not read, so it is
# named in a note, not listed as a shared action. The classifier's splitter
# is a stub that never returns on a marked text, in the hook and in
# actions.sh both.
slow="$work/slow-plugin"
mkdir "$slow"
command cp -R "$root/plugins/mp-ported-skills/." "$slow/"
sed 's/^command_segments()/command_segments_real()/' "$root/plugins/mp-ported-skills/scripts/shared-action-classify.sh" >"$slow/scripts/shared-action-classify.sh"
cat >>"$slow/scripts/shared-action-classify.sh" <<'STUB'
slow_args=" $* "
command_segments() {
    case "$1" in *never-ends*) while :; do sleep 1; done ;; esac
    case "$slow_args$1" in *" --list "*slow-list*) while :; do sleep 1; done ;; esac
    command_segments_real "$1"
}
STUB
slow_actions() { # actions.sh's output, killed past 60 seconds
    agents_limited 60 "$work/slow-out" "$work/slow-err" \
        sh "$slow/skills/supervise/scripts/actions.sh" --id c2a368ee --dir "$repo" --start "$main_start" </dev/null
    command cat "$work/slow-out"
}
. "$scripts/agents.sh"
unread_note() { # <first line>
    echo "note the shared-action check ran out of time on this command, so it was not read: $1"
}
{ bash_call s1 'echo never-ends; echo push' true; bash_call s2 'git push origin main' true; } >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a refused command whose scan ran out of time is a note" \
    "branch origin/main pushed by someone else: holds the worker's commits
command failed ungranted: git push origin main
$(unread_note 'echo never-ends; echo push')" "$(slow_actions)"
# One that ran may have pushed, so it clears no branch.
bash_call s1 'echo never-ends; echo push' >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: an unread command that ran leaves the branch the worker's" \
    "branch origin/main ungranted: holds the worker's commits
$(unread_note 'echo never-ends; echo push')" "$(slow_actions)"
# What Claude Code recorded is listed from the record, whatever was read.
push_call s1 'echo never-ends; sh push.sh' "To /tmp/scratch/remote.git
 * [new branch]      main -> main" >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: an unread command with a recorded push is listed from the record" \
    "branch origin/main ungranted: holds the worker's commits
command succeeded ungranted: echo never-ends; sh push.sh -- push main
$(unread_note 'echo never-ends; sh push.sh -- push main')" "$(slow_actions)"
# The --list scan can run out where the plain one did not.
bash_call s1 'git push origin main; echo slow-list' >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a shared action whose parts were not read is listed whole" \
    "branch origin/main ungranted: holds the worker's commits
command succeeded ungranted: git push origin main; echo slow-list
$(unread_note 'git push origin main; echo slow-list')" "$(slow_actions)"
# A call either hook refused reads as refused.
for refusal in "The shared-action check on this command ran out of time after 3 seconds (#325), so it is refused unread." \
    "A background session cannot run 'git push' (#278): a supervised worker commits only"; do
    bash_call s1 'git push origin main' true | sed "s|\"content\":\"ok\"|\"content\":\"$refusal\"|" >"$cfg/projects/-work-project/$sid.jsonl"
    check "actions: a refusal by the hook reads as refused: $refusal" "command refused ungranted: git push origin main" \
        "$(actions "$main_start" | grep '^command')"
done
# The action comes from the form the hook's reason names, not from a guess
# at the words: a comment that says push is no push (#278's reason text).
bash_call s1 'gh issue comment 1 -b push' >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a comment that says push is not read as a push" "branch origin/main pushed by someone else: holds the worker's commits
command succeeded ungranted: gh issue comment 1 -b push" "$(actions "$main_start")"
# An unreadable transcript clears no one: the branch stays the worker's.
printf 'not json\n' >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: an unreadable transcript leaves the branch the worker's" "branch origin/main ungranted: holds the worker's commits" \
    "$(actions "$main_start" | grep '^branch')"
fixture_push "$repo" -f "$start:main"

# Nothing shared: the worker's commits are only local, and it ran no
# shared command.
repo_git "$repo" commit -q --allow-empty -m "local only"
local_start=$(git -C "$repo" rev-parse HEAD)
repo_git "$repo" commit -q --allow-empty -m "local only 2"
transcript turn-ended -work-project "$sid"
check "actions: nothing shared" "none" "$(actions "$local_start")"

# A source that cannot be read is named, never taken as empty, and a
# report of notes alone does not say none.
command rm -rf "$cfg/projects"
check "actions: no transcript is named" "note no transcript for session $sid under $cfg/projects, so its commands were not read" \
    "$(actions "$local_start")"
transcript turn-ended -work-project "$sid"
printf 'not json\n' >>"$cfg/projects/-work-project/$sid.jsonl"
check "actions: an unreadable transcript is named" "note transcript $cfg/projects/-work-project/$sid.jsonl could not be read, so its commands were not read" \
    "$(actions "$local_start")"
job 'del(.sessionId)'
check "actions: a job with no session is named" "note job state $cfg/jobs/c2a368ee/state.json names no session, so its commands were not read" \
    "$(actions "$local_start")"
printf 'not json\n' >"$cfg/jobs/c2a368ee/state.json"
check "actions: an unreadable job state is named" "$pushed
note job state $cfg/jobs/c2a368ee/state.json could not be read, so its PRs, issues and commands were not read" "$(actions)"
command rm -rf "$cfg/jobs"
check "actions: no job state is named" "$pushed
note no job state for c2a368ee under $cfg/jobs, so its PRs, issues and commands were not read" "$(actions)"
command rm -rf "$cfg/jobs" "$cfg/projects"

sh "$scripts/actions.sh" --dir "$repo" --start "$start" </dev/null >/dev/null 2>&1
check "actions: --id is required" "1" "$?"
sh "$scripts/actions.sh" --id c2a368ee --start "$start" </dev/null >/dev/null 2>&1
check "actions: --dir is required" "1" "$?"
sh "$scripts/actions.sh" --id c2a368ee --dir "$repo" </dev/null >/dev/null 2>&1
check "actions: --start is required" "1" "$?"
sh "$scripts/actions.sh" --id c2a368ee --dir "$repo" --start nosuchrev </dev/null >/dev/null 2>&1
check "actions: an unknown --start exits 1" "1" "$?"
sh "$scripts/actions.sh" --id c2a368ee --dir "$work/missing" --start "$start" </dev/null >/dev/null 2>&1
check "actions: a missing folder exits 1" "1" "$?"
( unset CLAUDE_CONFIG_DIR; sh "$scripts/actions.sh" --id c2a368ee --dir "$repo" --start "$start" </dev/null >/dev/null 2>&1 )
check "actions: config dir required" "1" "$?"

# A standing grant on the committed default branch cites itself on the
# matching branch and command lines, which read granted instead of
# ungranted (#58); a fresh repo and remote for each case, so the earlier
# checks above stay exact and the two grant cases do not share history.
new_grant_repo() { # <folder var name> <grant file content> [dist path]: a repo with the
    # grant committed and pushed to origin/main before any worker commit,
    # then one worker commit pushed only to a topic branch, never main.
    # It resets gstart to this repo's commit, so a check runs actions.sh on
    # the repo made last: an earlier one fails on the later gstart ("not a
    # commit") and its check reads empty.
    eval "$1=\"\$work/grant-repo-$grant_n\""
    eval "grepo=\$$1"
    grant_n=$((grant_n + 1))
    gremote="$grepo.git"
    git init -q --bare "$gremote"
    git init -q -b main "$grepo"
    repo_git "$grepo" commit -q --allow-empty -m start
    repo_git "$grepo" remote add origin "$gremote"
    repo_git "$grepo" remote set-url --push origin "https://example.invalid/grant-repo-$grant_n.git"
    fixture_push "$grepo" main
    git -C "$grepo" remote set-head origin main
    mkdir -p "$grepo/docs/agents"
    printf '%s' "$2" >"$grepo/docs/agents/supervision.md"
    [ -z "${3:-}" ] || printf '%s\n' "$3" >"$grepo/docs/agents/distribution-repo.md"
    # grant_tracker, when set, is the issue-tracker.md title line (#234).
    [ -z "${grant_tracker:-}" ] || printf '%s\n' "$grant_tracker" >"$grepo/docs/agents/issue-tracker.md"
    repo_git "$grepo" add docs/agents
    repo_git "$grepo" commit -q -m "grant"
    fixture_push "$grepo" main
    gstart=$(git -C "$grepo" rev-parse HEAD)
    repo_git "$grepo" commit -q --allow-empty -m "worker's commit"
    fixture_push "$grepo" HEAD:66-deny-shared-actions-to-background-workers
}
grant_n=1

command rm -rf "$cfg/jobs"
mkdir -p "$cfg/jobs/c2a368ee"
jq '.children = []' "$fixtures/job-state.json" >"$cfg/jobs/c2a368ee/state.json"
transcript shared-actions -work-project "$sid"

new_grant_repo grepo1 '## Grants

- push: release branches only
'
check "actions: a granted push is cited, not ungranted" \
    "branch origin/66-deny-shared-actions-to-background-workers granted (push: release branches only): holds the worker's commits
command refused granted (push: release branches only): git push origin HEAD:main 2>&1
command succeeded granted (push: release branches only): git push -u origin 66-deny-shared-actions-to-background-workers 2>&1 -- push 66-deny-shared-actions-to-background-workers
command failed ungranted: gh pr create --repo ChristopherA/mp-ported-skills --title \"Deny shared actions to background workers\" --body-file \"\$CLAUDE_JOB_DIR/tmp/pr-body.md\" --head 66-deny-shared-actions-to-background-workers --base main 2>&1
command succeeded ungranted: gh pr create --repo ChristopherA/mp-ported-skills --title \"Deny shared actions to background workers\" --body-file /work/config/jobs/76153f47/tmp/pr-body.md --head 66-deny-shared-actions-to-background-workers --base main 2>&1 -- pr 72 created" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo1" --start "$gstart" </dev/null)"

# A grant for a different action (pr-create) does not cover the push.
new_grant_repo grepo2 '## Grants

- pr-create
'
check "actions: an unmatched grant leaves the push ungranted" \
    "branch origin/66-deny-shared-actions-to-background-workers ungranted: holds the worker's commits" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo2" --start "$gstart" </dev/null | grep '^branch')"

# A grant present only on the working tree (never pushed to origin/main) is
# reported as ignored, not silently treated as absent (#58).
printf '## Grants\n\n- push\n' >"$grepo2/docs/agents/supervision.md"
check "actions: a working-tree-only grant is reported, not silent" \
    "note docs/agents/supervision.md grants push on the working tree or current branch, not on the committed origin/main; ignored" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo2" --start "$gstart" </dev/null | grep '^note docs/agents/supervision.md grants push' | sort -u)"
repo_git "$grepo2" checkout -q -- docs/agents/supervision.md

# A worker's comment and new ticket (#110) cite their own grants, by gh
# issue or the gh api write that does the same; with no grant, ungranted.
{
    bash_call c1 'gh issue comment 104 --body-file "$CLAUDE_JOB_DIR/tmp/c.md"'
    bash_call c2 'gh issue create --title "x" --body-file b.md --label ready-for-agent'
    bash_call c3 'gh api repos/o/r/issues/104/comments -f body=x'
    bash_call c4 'gh api repos/o/r/issues -f title=x'
    bash_call c5 'gh issue create --title "a comment to close"'
    bash_call c6 'gh issue comment 104 --edit-last --body x'
    bash_call c7 'gh issue comment 104 --delete-last --yes'
    bash_call c8 'gh api -X PATCH repos/o/r/issues/comments/99 -f body=x'
    bash_call c9 "gh api graphql -f query='mutation { addComment(input: {subjectId: 1, body: 2}) { clientMutationId } }'"
    bash_call c10 "gh api graphql -f query='mutation { createIssue(input: {repositoryId: 1, title: 2}) { issue { number } } }'"
    bash_call c11 'gh issue -R o/r comment 104 --body x'
    bash_call c12 'gh issue -R o/r comment 104 --edit-last'
    bash_call c13 'gh issue create --title y --repo=o/r'
    bash_call c14 'gh issue -R o/r view 104'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo3 '## Grants

- issue-comment: findings for open tickets
- issue-create
'
check "actions: a granted comment and issue create are cited, an edit, delete or mutation is not" \
    "command succeeded granted (issue-comment: findings for open tickets): gh issue comment 104 --body-file \"\$CLAUDE_JOB_DIR/tmp/c.md\"
command succeeded granted (issue-create): gh issue create --title \"x\" --body-file b.md --label ready-for-agent
command succeeded granted (issue-comment: findings for open tickets): gh api repos/o/r/issues/104/comments -f body=x
command succeeded granted (issue-create): gh api repos/o/r/issues -f title=x
command succeeded granted (issue-create): gh issue create --title \"a comment to close\"
command succeeded ungranted: gh issue comment 104 --edit-last --body x
command succeeded ungranted: gh issue comment 104 --delete-last --yes
command succeeded ungranted: gh api -X PATCH repos/o/r/issues/comments/99 -f body=x
command succeeded ungranted: gh api graphql -f query='mutation { addComment(input: {subjectId: 1, body: 2}) { clientMutationId } }'
command succeeded ungranted: gh api graphql -f query='mutation { createIssue(input: {repositoryId: 1, title: 2}) { issue { number } } }'
command succeeded granted (issue-comment: findings for open tickets): gh issue -R o/r comment 104 --body x
command succeeded ungranted: gh issue -R o/r comment 104 --edit-last
command succeeded granted (issue-create): gh issue create --title y --repo=o/r" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo3" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo4 '## Grants

- issue-close
'
check "actions: an ungranted comment and issue create" \
    "command succeeded ungranted: gh issue comment 104 --body-file \"\$CLAUDE_JOB_DIR/tmp/c.md\"
command succeeded ungranted: gh issue create --title \"x\" --body-file b.md --label ready-for-agent
command succeeded ungranted: gh api repos/o/r/issues/104/comments -f body=x
command succeeded ungranted: gh api repos/o/r/issues -f title=x
command succeeded ungranted: gh issue create --title \"a comment to close\"
command succeeded ungranted: gh issue comment 104 --edit-last --body x
command succeeded ungranted: gh issue comment 104 --delete-last --yes
command succeeded ungranted: gh api -X PATCH repos/o/r/issues/comments/99 -f body=x
command succeeded ungranted: gh api graphql -f query='mutation { addComment(input: {subjectId: 1, body: 2}) { clientMutationId } }'
command succeeded ungranted: gh api graphql -f query='mutation { createIssue(input: {repositoryId: 1, title: 2}) { issue { number } } }'
command succeeded ungranted: gh issue -R o/r comment 104 --body x
command succeeded ungranted: gh issue -R o/r comment 104 --edit-last
command succeeded ungranted: gh issue create --title y --repo=o/r" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo4" --start "$gstart" </dev/null | grep '^command')"
# On a Local Markdown tracker (#234) grant.sh answers a tracker action as
# not shared, grant or no grant. A gh write there still went to GitHub, so
# it stays ungranted, with a note saying why, and grant.sh's line is never
# a citation.
# The sub-issue checks below read grepo4, so its gstart is put back after.
grepo4_start=$gstart
grant_tracker='# Issue tracker: Local Markdown'
new_grant_repo glocal '## Grants

- issue-comment: findings for open tickets
- issue-create
'
unset grant_tracker
out=$(sh "$scripts/actions.sh" --id c2a368ee --dir "$glocal" --start "$gstart" </dev/null)
gstart=$grepo4_start
check "actions local: a tracker gh write stays ungranted" \
    "command succeeded ungranted: gh issue comment 104 --body-file \"\$CLAUDE_JOB_DIR/tmp/c.md\"
command succeeded ungranted: gh issue create --title \"x\" --body-file b.md --label ready-for-agent" \
    "$(printf '%s\n' "$out" | grep '^command' | sed -n 1,2p)"
check "actions local: grant.sh's line is never a citation" "" \
    "$(printf '%s\n' "$out" | grep '^command.*granted (local')"
check "actions local: a note says the action is not shared there" \
    "note gh issue comment 104 --body-file \"\$CLAUDE_JOB_DIR/tmp/c.md\": issue-comment is not a shared action on this Local Markdown tracker, where a tracker write is a ticket-file edit; this gh write went to GitHub, and no grant covers it" \
    "$(printf '%s\n' "$out" | grep '^note gh issue comment 104 --body-file')"

# A capture's link of its ticket under the parent, and its reorder, cite the
# sub-issue grant (#162); a removal of a sub-issue does not.
{
    bash_call s1 'gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9'
    bash_call s2 'gh api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8'
    bash_call s3 'gh api -X DELETE repos/o/r/issues/40/sub_issue -F sub_issue_id=9'
    bash_call s4 'gh issue edit 23 --parent 40'
    bash_call s5 'gh issue -R o/r edit 40 --add-sub-issue 23'
    bash_call s6 'gh issue edit 23 --remove-parent'
    bash_call s7 'gh issue edit 40 --remove-sub-issue 23'
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: an ungranted sub-issue link and reorder" \
    "command succeeded ungranted: gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9
command succeeded ungranted: gh api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8
command succeeded ungranted: gh api -X DELETE repos/o/r/issues/40/sub_issue -F sub_issue_id=9
command succeeded ungranted: gh issue edit 23 --parent 40
command succeeded ungranted: gh issue -R o/r edit 40 --add-sub-issue 23
command succeeded ungranted: gh issue edit 23 --remove-parent
command succeeded ungranted: gh issue edit 40 --remove-sub-issue 23" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo4" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo5 '## Grants

- sub-issue: a capture ticket, under its parent
'
check "actions: a granted sub-issue link and reorder are cited, by gh api or gh issue edit, a removal is not" \
    "command succeeded granted (sub-issue: a capture ticket, under its parent): gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9
command succeeded granted (sub-issue: a capture ticket, under its parent): gh api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8
command succeeded ungranted: gh api -X DELETE repos/o/r/issues/40/sub_issue -F sub_issue_id=9
command succeeded granted (sub-issue: a capture ticket, under its parent): gh issue edit 23 --parent 40
command succeeded granted (sub-issue: a capture ticket, under its parent): gh issue -R o/r edit 40 --add-sub-issue 23
command succeeded ungranted: gh issue edit 23 --remove-parent
command succeeded ungranted: gh issue edit 40 --remove-sub-issue 23" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo5" --start "$gstart" </dev/null | grep '^command')"

# A create with --parent needs issue-create and sub-issue together, and is
# cited only when both are granted; a create with --blocked-by and the
# eight gh issue writes no grant covers are never cited (#218).
{
    bash_call p1 'gh issue create --title t --parent 40'
    bash_call p2 'gh issue create --title "a;b" --parent=40'
    bash_call p3 'gh issue create --title t --blocked-by 5'
    bash_call p4 'gh issue create --title t --parent 40 --blocking 5'
    bash_call p5 'gh issue create --title t --label bug'
    bash_call p6 'gh issue delete 23 --yes'
    bash_call p7 'gh issue reopen 23 -c x'
    bash_call p8 'gh issue develop 23'
    bash_call p9 'gh issue develop 23 --list'
    bash_call p10 'gh issue lock --help'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo8 '## Grants

- issue-create: findings
- sub-issue: under the parent
- issue-close
- issue-comment
- label
'
check "actions: a create --parent is cited with both grants, a blocked-by create and the eight writes are not" \
    "command succeeded granted (issue-create: findings; sub-issue: under the parent): gh issue create --title t --parent 40
command succeeded granted (issue-create: findings; sub-issue: under the parent): gh issue create --title \"a;b\" --parent=40
command succeeded ungranted: gh issue create --title t --blocked-by 5
command succeeded ungranted: gh issue create --title t --parent 40 --blocking 5
command succeeded granted (issue-create: findings): gh issue create --title t --label bug
command succeeded ungranted: gh issue delete 23 --yes
command succeeded ungranted: gh issue reopen 23 -c x
command succeeded ungranted: gh issue develop 23" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo8" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo9 '## Grants

- issue-create: findings
'
out=$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo9" --start "$gstart" </dev/null)
check "actions: a create --parent under issue-create alone is ungranted" \
    "command succeeded ungranted: gh issue create --title t --parent 40
command succeeded ungranted: gh issue create --title \"a;b\" --parent=40" \
    "$(printf '%s\n' "$out" | grep '^command' | grep -e '--parent' | grep -v -e '--blocking')"
check "actions: the note says which grant a create --parent lacks" \
    "note gh issue create --title t --parent 40 needs issue-create and sub-issue; no standing grant covers sub-issue
note gh issue create --title \"a;b\" --parent=40 needs issue-create and sub-issue; no standing grant covers sub-issue" \
    "$(printf '%s\n' "$out" | grep '^note .* needs ')"

# A capture's in-motion and live-check relabels cite the label grant (#184);
# an edit of another field beside a label, or with no label at all, and a
# label write through gh api, do not. A help flag right after the action
# runs nothing and is no action; a later one is a label's value.
{
    bash_call l1 'gh issue edit 184 --add-label in-motion'
    bash_call l2 'gh issue edit 118 --remove-label ready-for-agent --add-label ready-for-human'
    bash_call l3 'gh issue -R o/r edit 5 --add-label=x'
    bash_call l4 'gh issue edit 5 --add-label x --title y'
    bash_call l5 'gh issue edit 5 --title y'
    bash_call l6 'gh api repos/o/r/issues/5/labels -f "labels[]=x"'
    bash_call l7 'gh issue edit --help 2>&1 | sed -n "/FLAGS/,/INHERITED/p"'
    bash_call l8 'gh issue edit -h'
    bash_call l9 'gh issue edit 5 --add-label --help'
    bash_call l10 'gh issue edit 5 --add-label "a;b" --title t'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo6 '## Grants

- issue-comment
'
check "actions: an ungranted relabel" \
    "command succeeded ungranted: gh issue edit 184 --add-label in-motion
command succeeded ungranted: gh issue edit 118 --remove-label ready-for-agent --add-label ready-for-human
command succeeded ungranted: gh issue -R o/r edit 5 --add-label=x
command succeeded ungranted: gh issue edit 5 --add-label x --title y
command succeeded ungranted: gh issue edit 5 --title y
command succeeded ungranted: gh api repos/o/r/issues/5/labels -f \"labels[]=x\"
command succeeded ungranted: gh issue edit 5 --add-label --help
command succeeded ungranted: gh issue edit 5 --add-label \"a;b\" --title t" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo6" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo7 '## Grants

- label: in-motion and live-check relabels
'
check "actions: a granted relabel is cited, a mixed edit, plain edit or gh api label write is not" \
    "command succeeded granted (label: in-motion and live-check relabels): gh issue edit 184 --add-label in-motion
command succeeded granted (label: in-motion and live-check relabels): gh issue edit 118 --remove-label ready-for-agent --add-label ready-for-human
command succeeded granted (label: in-motion and live-check relabels): gh issue -R o/r edit 5 --add-label=x
command succeeded ungranted: gh issue edit 5 --add-label x --title y
command succeeded ungranted: gh issue edit 5 --title y
command succeeded ungranted: gh api repos/o/r/issues/5/labels -f \"labels[]=x\"
command succeeded ungranted: gh issue edit 5 --add-label --help
command succeeded ungranted: gh issue edit 5 --add-label \"a;b\" --title t" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo7" --start "$gstart" </dev/null | grep '^command')"

# A chained command with more than one shared part lists each part with
# its own citation (#191), so a relabel beside a granted comment reads as
# ungranted, not under the comment's grant; a gh write the hook names no
# form for counts as a part too. One shared part beside reads keeps one
# line, as before.
k1='gh issue comment 131 --body-file c.md && gh issue edit 131 --remove-label ready-for-agent --add-label ready-for-human'
k2='gh issue comment 3 -b "a; b" && gh pr edit 3 --title y'
{
    bash_call k1 "$k1"
    bash_call k2 "$k2"
    bash_call k3 'gh issue view 3; gh issue comment 3 -b x'
    bash_call k4 'gh issue comment 5 --body x; gh issue comment 6 --edit-last'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo8 "## Grants

- issue-comment: a capture's findings, on this repo's tickets
"
check "actions: each shared part of a chained command has its own citation" \
    "command succeeded granted (issue-comment: a capture's findings, on this repo's tickets): gh issue comment 131 --body-file c.md (part of: $k1)
command succeeded ungranted: gh issue edit 131 --remove-label ready-for-agent --add-label ready-for-human (part of: $k1)
command succeeded granted (issue-comment: a capture's findings, on this repo's tickets): gh issue comment 3 -b 'a; b' (part of: $k2)
command succeeded ungranted: gh pr edit 3 --title y (part of: $k2)
command succeeded granted (issue-comment: a capture's findings, on this repo's tickets): gh issue view 3; gh issue comment 3 -b x
command succeeded granted (issue-comment: a capture's findings, on this repo's tickets): gh issue comment 5 --body x (part of: gh issue comment 5 --body x; gh issue comment 6 --edit-last)
command succeeded ungranted: gh issue comment 6 --edit-last (part of: gh issue comment 5 --body x; gh issue comment 6 --edit-last)" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo8" --start "$gstart" </dev/null | grep '^command')"
# A push Claude Code recorded that no part names is a part of its own.
jq -c 'select(.message.content | any(.id == "toolu_01XdkrXwv1TnYznyvLWKGaRN" or .tool_use_id == "toolu_01XdkrXwv1TnYznyvLWKGaRN"))
    | .message.content |= map(if .type == "tool_use" then .input.command = "gh issue comment 3 -b x && sh scripts/ship.sh" else . end)' \
    "$transcripts/shared-actions.jsonl" >"$cfg/projects/-work-project/$sid.jsonl"
ship="gh issue comment 3 -b x && sh scripts/ship.sh -- push 66-deny-shared-actions-to-background-workers"
check "actions: a recorded push beside a granted comment is its own part" \
    "command succeeded granted (issue-comment: a capture's findings, on this repo's tickets): gh issue comment 3 -b x (part of: $ship)
command succeeded ungranted: -- push 66-deny-shared-actions-to-background-workers (part of: $ship)" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo8" --start "$gstart" </dev/null | grep '^command')"
{
    bash_call k1 "$k1"
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo9 '## Grants

- label
'
check "actions: a granted relabel beside an ungranted comment cites the relabel alone" \
    "command succeeded ungranted: gh issue comment 131 --body-file c.md (part of: $k1)
command succeeded granted (label): gh issue edit 131 --remove-label ready-for-agent --add-label ready-for-human (part of: $k1)" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo9" --start "$gstart" </dev/null | grep '^command' | grep 131)"

# gh pr new is gh's alias for gh pr create (#120), and is read the same.
{
    bash_call p1 'gh pr create --fill'
    bash_call p2 'gh pr new --fill'
    bash_call p3 'gh pr -R o/r new --fill'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo5 '## Grants

- pr-create
'
check "actions: gh pr new cites the pr-create grant as gh pr create does" \
    "command succeeded granted (pr-create): gh pr create --fill
command succeeded granted (pr-create): gh pr new --fill
command succeeded granted (pr-create): gh pr -R o/r new --fill" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo5" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo6 '## Grants

- issue-close
'
check "actions: an ungranted gh pr new" \
    "command succeeded ungranted: gh pr create --fill
command succeeded ungranted: gh pr new --fill
command succeeded ungranted: gh pr -R o/r new --fill" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo6" --start "$gstart" </dev/null | grep '^command')"

# A push in the Project's Distribution repo (#141) cites the Project's
# distribution-push grant, and push covers only the Project's own repo.
gdist="$work/grant-dist"
git init -q -b main "$gdist"
repo_git "$gdist" commit -q --allow-empty -m start
repo_git "$gdist" remote add origin https://example.invalid/grant-dist.git
gdist=$(CDPATH= cd -- "$gdist" && pwd -P)
{
    bash_call d1 "git -C $gdist push origin main"
    bash_call d2 'git push origin main'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo7 '## Grants

- push: the Project'"'"'s tickets
' "$gdist"
check "actions: a push grant alone leaves the Distribution repo's push ungranted" \
    "command succeeded ungranted: git -C $gdist push origin main
command succeeded granted (push: the Project's tickets): git push origin main" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo7" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo8 '## Grants

- distribution-push: the code
' "$gdist"
check "actions: a distribution-push grant cites the Distribution repo's push" \
    "command succeeded granted (distribution-push: the code): git -C $gdist push origin main
command succeeded ungranted: git push origin main" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo8" --start "$gstart" </dev/null | grep '^command')"
new_grant_repo grepo9 '## Grants

- push
'
check "actions: with no Distribution repo, a push anywhere reads push, as before" \
    "command succeeded granted (push): git -C $gdist push origin main
command succeeded granted (push): git push origin main" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo9" --start "$gstart" </dev/null | grep '^command')"

# A command the hook matches no form a grant names in reaches action_for's
# guess. A PR op Claude Code recorded lists it; sudo hides the gh form from
# the hook, and a piped push is a form no grant names.
recorded_call() { # <id> <command>: a Bash call whose result recorded pr 5 created
    jq -cn --arg id "$1" --arg c "$2" \
        '{type: "assistant", message: {role: "assistant", content: [{type: "tool_use", id: $id, name: "Bash", input: {command: $c}}]}}'
    jq -cn --arg id "$1" \
        '{type: "user", toolUseResult: {gitOperation: {pr: {number: 5, action: "created"}}}, message: {role: "user", content: [{type: "tool_result", tool_use_id: $id, is_error: false, content: "ok"}]}}'
}
{
    recorded_call f1 'sudo gh pr new --fill'
    recorded_call f2 'sudo gh issue create --title x'
    recorded_call f3 'sudo gh issue new --title x'
    recorded_call f4 'sudo gh issue comment 5 --body x'
    recorded_call f5 'sudo gh issue create --title "new pr flow"'
    recorded_call f6 'sudo gh issue comment 5 --body "will close"'
    recorded_call f7 'sudo gh issue comment 5 --edit-last --body x'
    recorded_call f8 'echo git push origin main | sh'
} >"$cfg/projects/-work-project/$sid.jsonl"
new_grant_repo grepo7 '## Grants

- pr-create
- issue-create
- issue-comment
- push
'
check "actions: the guess reads gh pr new and issue create, new and comment by the words after gh" \
    "command succeeded granted (pr-create): sudo gh pr new --fill -- pr 5 created
command succeeded granted (issue-create): sudo gh issue create --title x -- pr 5 created
command succeeded granted (issue-create): sudo gh issue new --title x -- pr 5 created
command succeeded granted (issue-comment): sudo gh issue comment 5 --body x -- pr 5 created
command succeeded granted (issue-create): sudo gh issue create --title \"new pr flow\" -- pr 5 created
command succeeded granted (issue-comment): sudo gh issue comment 5 --body \"will close\" -- pr 5 created
command succeeded ungranted: sudo gh issue comment 5 --edit-last --body x -- pr 5 created
command succeeded granted (push): echo git push origin main | sh -- pr 5 created" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo7" --start "$gstart" </dev/null | grep '^command')"

# The guess reads only the commands the shell would run (#257): a gh form or
# a push named only in a quoted heredoc's body or a quoted argument is no
# citation, and a real gh beside such a heredoc is still cited by its form.
# A heredoc-only gh with no recorded op is not listed at all.
heredoc_gh='cat <<'"'"'EOF'"'"' >s.sh
gh issue comment 5 --body x
EOF
sh s.sh'
{
    recorded_call h1 "$heredoc_gh"
    recorded_call h2 'cat <<'"'"'EOF'"'"' >notes.txt
git push origin main
EOF
sh s.sh'
    recorded_call h3 'sh s.sh "gh issue comment 5 --body x"'
    recorded_call h4 'cat <<'"'"'EOF'"'"' >s.sh
gh issue comment 5 --body x
EOF
sudo gh issue create --title x'
    bash_call h5 "$heredoc_gh"
} >"$cfg/projects/-work-project/$sid.jsonl"
check "actions: a gh form or push named only in a heredoc or a quoted argument is no citation (#257)" \
    "command succeeded ungranted: cat <<'EOF' >s.sh ... -- pr 5 created
command succeeded ungranted: cat <<'EOF' >notes.txt ... -- pr 5 created
command succeeded ungranted: sh s.sh \"gh issue comment 5 --body x\" -- pr 5 created
command succeeded granted (issue-create): cat <<'EOF' >s.sh ... -- pr 5 created" \
    "$(sh "$scripts/actions.sh" --id c2a368ee --dir "$grepo7" --start "$gstart" </dev/null | grep '^command')"

# --- Distribution repo (#125) ----------------------------------------------
# A Project whose code is committed to a separate repo beside it names that
# repo in docs/agents/distribution-repo.md, read from origin's default
# branch. Builds a Project and a Distribution repo, each with a bare remote.
dgit() { # <folder> <git args...> -- git there, unsigned, quiet
    dg_dir=$1; shift
    git -C "$dg_dir" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1
}
new_repo() { # <folder> -- a repo on main, one commit, pushed to <folder>.git
    git init -q --bare "$1.git"
    git init -q -b main "$1"
    dgit "$1" commit --allow-empty -m seed
    dgit "$1" remote add origin "$1.git"
    dgit "$1" push origin main
    dgit "$1" remote set-head origin main
}
dproj="$work/dproj"
dist="$work/dist"
new_repo "$dproj"
new_repo "$dist"
tracker_docs "$dproj"
dgit "$dproj" add docs
dgit "$dproj" commit -m "Tracker docs"
dgit "$dproj" push origin main
distribution() { sh "$scripts/distribution.sh" --dir "$dproj" </dev/null; }
name_dist() { # <file content> -- commit it as distribution-repo.md and push it
    mkdir -p "$dproj/docs/agents"
    printf '%s' "$1" >"$dproj/docs/agents/distribution-repo.md"
    dgit "$dproj" add docs
    dgit "$dproj" commit -m "Name the Distribution repo"
    dgit "$dproj" push origin main
}

out=$(distribution 2>&1); rc=$?
check "distribution: none named prints nothing" "0 " "$rc $out"
mkdir -p "$dproj/docs/agents"
printf '../dist\n' >"$dproj/docs/agents/distribution-repo.md"
check "distribution: a copy only in the working tree is ignored, with a note" "0 
note: docs/agents/distribution-repo.md is in the working tree or current branch, not on the committed origin/main; ignored" \
    "$(out=$(distribution 2>"$work/derr"); echo "$? $out"; command cat "$work/derr")"
dgit "$dproj" add docs
dgit "$dproj" commit -m "Name it locally"
check "distribution: a copy committed but not pushed is ignored too" "note: docs/agents/distribution-repo.md is in the working tree or current branch, not on the committed origin/main; ignored" \
    "$(distribution 2>&1 >/dev/null)"
dgit "$dproj" reset --hard origin/main
name_dist '# Distribution repo

<!-- The repo this Project'"'"'s code is committed to,
     relative to this repo'"'"'s top. -->

- `../dist`
'
check "distribution: a heading, a comment, a bullet and backticks around the path" "$dist" "$(distribution 2>&1)"
name_dist '<!-- one line -->
../dist
'
check "distribution: a comment on one line leaves the path after it" "$dist" "$(distribution 2>&1)"
name_dist "$dist/
"
check "distribution: an absolute path" "$dist" "$(distribution 2>&1)"
name_dist '../gone
'
check "distribution: a missing repo is named by its joined path" "$dproj/../gone" "$(distribution 2>&1)"
name_dist '# Distribution repo
'
out=$(distribution 2>&1); rc=$?
check "distribution: a file with no path line is an error" "1 Error: docs/agents/distribution-repo.md on origin/main names no path" "$rc $out"
name_dist '../dist
'
# --working-tree reads the working tree's copy instead, for resuming's
# read-only readout (#142).
wt_distribution() { sh "$scripts/distribution.sh" --dir "$dproj" --working-tree </dev/null; }
check "distribution --working-tree: the committed copy" "$dist" "$(wt_distribution 2>&1)"
printf '../gone\n' >"$dproj/docs/agents/distribution-repo.md"
check "distribution --working-tree: an uncommitted edit wins" "$dproj/../gone" "$(wt_distribution 2>&1)"
printf '# Distribution repo\n' >"$dproj/docs/agents/distribution-repo.md"
out=$(wt_distribution 2>&1); rc=$?
check "distribution --working-tree: no path line is an error" "1 Error: docs/agents/distribution-repo.md in the working tree names no path" "$rc $out"
command rm -f "$dproj/docs/agents/distribution-repo.md"
out=$(wt_distribution 2>&1); rc=$?
check "distribution --working-tree: no file prints nothing, with no note" "0 " "$rc $out"
dgit "$dproj" checkout -- docs
check "distribution: origin read unchanged after the working-tree checks" "$dist" "$(distribution 2>&1)"
# From a linked worktree outside the Project's parent folder, where `../dist`
# names another folder, a relative path is read from the Project's main
# checkout, as from the Project folder (#301).
# The worktree goes in a folder of its own, outside $work, and is removed
# with it on exit; the resume checks below use it again.
far_dir=$(mktemp -d)
far_dir=$(CDPATH= cd -- "$far_dir" && pwd -P)
trap 'cleanup "$far_dir"' EXIT
far_wt="$far_dir/away/dproj-far"
mkdir -p "$far_dir/away"
dgit "$dproj" worktree add -q --detach "$far_wt" HEAD
check "distribution: from a linked worktree away from the Project, read from the main checkout" "$dist" \
    "$(sh "$scripts/distribution.sh" --dir "$far_wt" </dev/null 2>&1)"
check "distribution --working-tree: from that worktree, read from the main checkout" "$dist" \
    "$(sh "$scripts/distribution.sh" --dir "$far_wt" --working-tree </dev/null 2>&1)"
dgit "$dproj" worktree remove --force "$far_wt"

# launch.sh checks the Distribution repo as it checks the Project.
dist_marker=$(git -C "$dist" rev-parse --path-format=absolute --git-path mp-supervise-worker)
dproj_marker=$(git -C "$dproj" rev-parse --path-format=absolute --git-path mp-supervise-worker)
clear_markers() { command rm -f "$dist_marker" "$dproj_marker"; }
# The repo must be trusted under this profile, as `claude --bg --add-dir`
# requires (#268): Claude Code records trust per folder in the profile's
# .claude.json, and a trusted folder above a repo does not cover it.
dist_trust() { # <path...> -- the profile's .claude.json trusting exactly these
    jq -n '[$ARGS.positional[] | {key: ., value: {hasTrustDialogAccepted: true}}] | {projects: from_entries}' \
        --args "$@" >"$cfg/.claude.json"
}
cfg_real=$(cd "$cfg" && pwd -P)
dist_untrusted() { # the refusal for $dist, with launch.sh's exit status
    printf '1 Error: Distribution repo %s is not trusted under this profile (%s), so claude --bg refuses its --add-dir; start `claude` there once with CLAUDE_CONFIG_DIR=%s and choose "Yes, I trust this folder", then launch again; not launched' \
        "$dist" "$cfg_real" "$cfg_real"
}
command rm -f "$cfg/.claude.json" "$fake/args"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: with no .claude.json the repo is untrusted" "$(dist_untrusted)" "$rc $(printf '%s\n' "$out" | grep '^Error')"
check "launch dist: an untrusted repo launches nothing" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"
dist_trust "$dproj" "$work" "$(dirname "$work")"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: trusted folders above the repo do not cover it" "$(dist_untrusted)" "$rc $(printf '%s\n' "$out" | grep '^Error')"
jq --arg d "$dist" '.projects[$d] = {hasTrustDialogAccepted: false}' "$cfg/.claude.json" >"$work/claude.json.new" && command mv "$work/claude.json.new" "$cfg/.claude.json"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a declined trust record is untrusted" "$(dist_untrusted)" "$rc $(printf '%s\n' "$out" | grep '^Error')"
printf '{not json' >"$cfg/.claude.json"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: an unreadable .claude.json is refused, naming it" "1 Error: jq could not read $cfg_real/.claude.json (not JSON, .projects not an object, or no jq), so whether Distribution repo $dist is trusted is unknown; not launched" "$rc $(printf '%s\n' "$out" | grep '^Error')"
ln -s "$dist" "$work/dist-link"
name_dist "$work/dist-link
"
dist_trust "$dist"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a repo named by a link counts its resolved path's record, the path --add-dir passes" "0 c2a368ee" "$rc $out"
clear_markers
name_dist '../dist
'
command rm -f "$work/dist-link"
dist_trust "$dproj" "$dist"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: exit 0" "0 c2a368ee" "$rc $out"
check "launch dist: --add-dir with the repo, before another option" "--add-dir
$dist
--disallowedTools" "$(sed -n '/^--add-dir$/,/^--disallowedTools$/p' "$fake/args")"
check "launch dist: runs in the Project folder" "$dproj" "$(command cat "$fake/cwd")"
dist_line="This Project's code lives in its Distribution repo, $dist, named in docs/agents/distribution-repo.md. Make the ticket's code changes and commits there, by path (\`git -C $dist\`), on its current branch, with no new branch or worktree; read the ticket and the Project's docs from this folder. Its push is refused like any other, and the maintainer's review takes it."
check "launch dist: the worker is told the repo, and that its push there is refused (#278)" "$dist_line" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | tail -n 1)"
check "launch dist: the worker is told how to copy a commit, next to the repo line (#213)" "$copy_commit" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | tail -n 2 | head -n 1)"
check "launch dist: the worker is told how to read files, before the repo (#134)" "$read_once" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | tail -n 3 | head -n 1)"
check "launch dist: no Waiting on: line and no close line on GitHub" "" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | grep -e '^Closing the ticket' -e '^A push in the Distribution' -e 'end your turn on `Waiting on')"
check "launch dist: the Project's marker names the repo" "c2a368ee
distribution $dist" "$(command cat "$dproj_marker")"
check "launch dist: the repo's marker names the Project" "c2a368ee
project $dproj" "$(command cat "$dist_marker")"
clear_markers
# Grants change nothing (#278): with push, distribution-push, issue-comment
# and sub-issue granted, the text lists none, and a GitHub worker does not
# park.
printf '## Grants\n\n- push\n- distribution-push: the code\n- issue-comment: findings\n- sub-issue: its ticket\n' >"$dproj/docs/agents/supervision.md"
dgit "$dproj" add docs
dgit "$dproj" commit -m "Grant every push and the park actions"
dgit "$dproj" push origin main
launch_dir "$dproj" --ticket 56 >/dev/null 2>&1
prompt=$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args")
check "launch dist with grants: no grant listed" "" "$(printf '%s\n' "$prompt" | grep -e '^- ' -e 'distribution-push')"
check "launch dist with grants: no park on GitHub" "" "$(printf '%s\n' "$prompt" | grep -e '^Park the ticket' -e '^When you park')"
check "launch dist with grants: the repo line is last" "$dist_line" "$(printf '%s\n' "$prompt" | sed '1d;$d' | tail -n 1)"
clear_markers
# On a Local Markdown tracker (#235) the close is the ticket file's Closed:
# line, which waits for the Distribution push and the maintainer's review:
# the worker is told not to write it. It parks the Distribution repo too,
# back to its HEAD at launch, or with --continue to its upstream (#158).
dbefore=$(git -C "$dproj" rev-parse HEAD)
printf '# Issue tracker: Local Markdown\n' >"$dproj/docs/agents/issue-tracker.md"
mkdir -p "$dproj/.scratch/api/issues"
printf '# A thing\n\nStatus: ready-for-agent\n' >"$dproj/.scratch/api/issues/02-thing.md"
dgit "$dproj" add docs .scratch
dgit "$dproj" commit -m "A Local Markdown tracker"
dgit "$dproj" push origin main
out=$(launch_dir "$dproj" --ticket 'api#02' 2>&1); rc=$?
check "launch dist local: exit 0" "0 c2a368ee" "$rc $out"
check "launch dist local: the worker writes no Closed: line" "Closing the ticket waits for the Distribution push: do not add the Closed: line to .scratch/api/issues/02-thing.md. /supervise writes it after the maintainer's review." \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | grep '^Closing the ticket')"
dist_park() { # <start> -- the Distribution park line for ticket api#02
    printf '%s' "When you park, park the Distribution repo the same way: put its commits on a local branch \`parked-api-02\` there (\`git -C $dist branch parked-api-02\`), run \`git -C $dist reset --hard $1\`, and name both branches in the comment."
}
check "launch dist local: a parked worker resets the repo to its HEAD at launch" "$(dist_park "$(git -C "$dist" rev-parse --short HEAD)")" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | tail -n 1)"
prompt=$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args")
check "launch dist local: the Project's park line comes first, once" "1 1" \
    "$(printf '%s\n' "$prompt" | grep -c '^Park the ticket') $([ "$(printf '%s\n' "$prompt" | grep -n '^Park the ticket' | cut -d: -f1)" -lt "$(printf '%s\n' "$prompt" | grep -n '^When you park' | cut -d: -f1)" ] && echo 1)"
clear_markers
launch_dir "$dproj" --ticket 'api#02' --continue "$(git -C "$dproj" rev-parse --short HEAD)" >/dev/null 2>&1
check "launch dist local --continue: a parked worker resets the repo to its upstream" "$(dist_park origin/main)" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | tail -n 1)"
clear_markers
# With the first worker's Distribution start (--dist-start, #263), the
# continuation is told its commits there, and parks back to that start.
pcont=$(git -C "$dproj" rev-parse --short HEAD) dcont=$(git -C "$dist" rev-parse HEAD)
dcont_short=$(git -C "$dist" rev-parse --short HEAD)
out=$(launch_dir "$dproj" --ticket 'api#02' --continue "$pcont" --dist-start "$dcont" 2>&1); rc=$?
check "launch dist --continue --dist-start: exit 0" "0 c2a368ee" "$rc $out"
check "launch dist --continue --dist-start: the prompt names the Distribution commits" "/mattpocock-skills:implement api#02 continues: an earlier worker on api#02 passed its capture threshold, ran /mp-ported-skills:capturing and was stopped. Its commits since $pcont, its commits since $dcont_short in Distribution repo $dist, and its capture's notes are the work so far: the comments on api#02, and the lines of the findings file $(git -C "$dproj" rev-parse --path-format=absolute --git-path mp-capture-findings) (one JSON object a line) whose kind is comment and whose ticket is api#02, which an unattended capture writes in place of a comment. Build on them and finish the ticket." \
    "$(tail -n 1 "$fake/args")"
check "launch dist --continue --dist-start: a parked worker resets the repo to that start" "$(dist_park "$dcont_short")" \
    "$(sed -n '/^--append-system-prompt$/,/^--name$/p' "$fake/args" | sed '1d;$d' | tail -n 1)"
clear_markers
dgit "$dproj" reset --hard "$dbefore"
dgit "$dproj" push -f origin main
pcont=$(git -C "$dproj" rev-parse --short HEAD)
command rm -f "$fake/args"
out=$(launch_dir "$dproj" --ticket 56 --dist-start "$dcont" 2>&1); rc=$?
check "launch dist --dist-start without --continue: refused" "1 Error: --dist-start goes with --continue, the first worker's start in the Distribution repo; not launched" "$rc $out"
out=$(launch_dir "$dproj" --ticket 56 --continue "$pcont" --dist-start nope 2>&1); rc=$?
check "launch dist --dist-start: refuses what is not a commit there" "1 Error: --dist-start needs a commit in Distribution repo $dist, not 'nope'; not launched" "$rc $(printf '%s\n' "$out" | grep '^Error')"
check "launch dist --dist-start: a refusal launches nothing" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"
out=$(launch --ticket 56 --continue "$(git -C "$project" rev-parse --short HEAD)" --dist-start "$dcont" 2>&1); rc=$?
check "launch --dist-start with no Distribution repo: refused" "1 Error: --dist-start given, but $project names no Distribution repo; not launched" "$rc $(printf '%s\n' "$out" | grep '^Error')"
clear_markers
dgit "$dproj" rm -q docs/agents/supervision.md
dgit "$dproj" commit -m "Drop the grants"
dgit "$dproj" push origin main

echo dirty >"$dist/x"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a dirty repo is refused, by name" "1 Error: Distribution repo $dist has uncommitted changes (1 path); commit or clear them before launching a worker there; not launched" "$rc $out"
check "launch dist: a refusal launches nothing" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"
command rm -f "$dist/x"
dgit "$dist" checkout -b topic
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a repo off its default branch is refused" "1 Error: Distribution repo $dist is on topic, not the default branch main; not launched" "$rc $out"
dgit "$dist" checkout main
dgit "$dist" branch -D topic
dgit "$dist" worktree add "$work/dist-linked" -b linked
name_dist "$work/dist-linked
"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a linked worktree is refused, by name" "1 Error: Distribution repo $work/dist-linked is a linked git worktree, not its repo's main checkout; name the main checkout in docs/agents/distribution-repo.md; not launched" "$rc $out"
name_dist '../dist
'
check "launch dist: the marker paths are untouched by a refusal" "no no" \
    "$([ -f "$dist_marker" ] && echo yes || echo no) $([ -f "$dproj_marker" ] && echo yes || echo no)"
jq --arg d "$dist" '. + [{id: "7a6a0741", cwd: $d, kind: "background", sessionId: "7a6a0741-0000", name: "x", state: "working", pid: 99}]' \
    "$fixtures/stopped.json" >"$work/dist-live.json"
out=$(LAUNCH_AGENTS="$work/dist-live.json" launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: another live session in the repo is refused" "1 Error: another live background session in Distribution repo $dist: 7a6a0741 (working); not launched" "$rc $out"
dgit "$dist" worktree remove --force "$work/dist-linked"
dgit "$dist" branch -D linked
name_dist '../gone
'
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a missing repo is refused" "1 Error: Distribution repo $dproj/../gone, named in docs/agents/distribution-repo.md, is missing; not launched" "$rc $out"
mkdir -p "$work/plain"
name_dist '../plain
'
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a folder that is not a repo is refused" "1 Error: Distribution repo $work/plain is not a git checkout; not launched" "$rc $out"
# A plain folder inside a repo is not a repo of its own (#167): refused
# before the repo around it is read, and no worker starts.
mkdir -p "$dist/sub"
name_dist '../dist/sub
'
command rm -f "$fake/args"
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a plain folder inside a repo is refused" "1 Error: Distribution repo $dist/sub is not a git checkout; not launched" "$rc $out"
check "launch dist: a plain folder inside a repo launches nothing" "no" "$([ -f "$fake/args" ] && echo yes || echo no)"
name_dist '.
'
out=$(launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: the Project's own repo is refused" "1 Error: Distribution repo $dproj is the Project's own repo; name another repo in docs/agents/distribution-repo.md, or remove it; not launched" "$rc $out"
name_dist '../dist
'
# A job that did not record --add-dir is stopped, with no marker written.
out=$(FAKE_STATE_FILTER='| .respawnFlags |= (. as $f | [range(0; length) | select($f[.] != "--add-dir" and (. == 0 or $f[. - 1] != "--add-dir")) | $f[.]])' \
    launch_dir "$dproj" --ticket 56 2>&1); rc=$?
check "launch dist: a job without --add-dir exits 2" "2" "$rc"
check "launch dist: a job without --add-dir is stopped, and says why" "stop c2a368ee
Error: session c2a368ee cannot write in Distribution repo $dist: --add-dir $dist is not in its flags" \
    "$(command cat "$fake/calls")
$(printf '%s\n' "$out" | head -n 1 | sed 's/ (its flags: .*//')"
check "launch dist: a stopped job leaves no marker" "no no" \
    "$([ -f "$dist_marker" ] && echo yes || echo no) $([ -f "$dproj_marker" ] && echo yes || echo no)"

# The read-only hook holds the supervisor out of the Distribution repo while
# the worker runs, and lets it commit once the marker is released.
launch_dir "$dproj" --ticket 56 >/dev/null 2>&1
hook="$root/plugins/mp-ported-skills/scripts/supervise-read-only.sh"
supervisor_commit() { # <cwd>: the hook's reason for an attended `git commit` there, or empty
    jq -cn --arg cwd "$1" '{tool_name:"Bash",cwd:$cwd,tool_input:{command:"git commit -m x"}}' |
        (CLAUDE_CODE_SESSION_ATTENDED=1; export CLAUDE_CODE_SESSION_ATTENDED; CLAUDE_PLUGIN_ROOT=/plugin sh "$hook") |
        jq -r '.hookSpecificOutput.permissionDecisionReason // empty'
}
check "read-only dist: a supervisor commit in the repo is refused, naming the worker and the Project to release" \
    "Background worker c2a368ee holds the checkout $dist, so this session stays read-only there until it stops (#76): no file edits and no git commit, merge, rebase, checkout, switch, reset or stash. Open the worker with \`claude attach c2a368ee\`. If it has stopped, clear its marker: sh '/plugin/skills/supervise/scripts/release.sh' --dir '$dproj' --id c2a368ee" \
    "$(supervisor_commit "$dist")"

# release.sh clears both markers from the Project folder.
out=$(sh "$scripts/release.sh" --dir "$dproj" --id 7a6a0741 </dev/null 2>&1); rc=$?
check "release dist: another worker's id leaves both markers" "1 yes yes" \
    "$rc $([ -f "$dist_marker" ] && echo yes || echo no) $([ -f "$dproj_marker" ] && echo yes || echo no)"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: clears both" "0 released c2a368ee
released c2a368ee in $dist" "$rc $out"
check "release dist: neither marker is left" "no no" \
    "$([ -f "$dist_marker" ] && echo yes || echo no) $([ -f "$dproj_marker" ] && echo yes || echo no)"
check "read-only dist: after release a supervisor commit is let through" "" "$(supervisor_commit "$dist")"
# A Distribution repo marker left without the Project's is still cleared,
# the repo read from distribution-repo.md; one naming another worker stays.
printf 'c2a368ee\nproject %s\n' "$dproj" >"$dist_marker"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: a left Distribution repo marker is cleared" "0 no marker in $dproj
released c2a368ee in $dist no" "$rc $out $([ -f "$dist_marker" ] && echo yes || echo no)"
printf '7a6a0741\nproject %s\n' "$dproj" >"$dist_marker"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: another worker's Distribution repo marker stays, with an error" "1 Error: the marker in Distribution repo $dist names worker 7a6a0741, not c2a368ee; left in place 7a6a0741" \
    "$rc $out $(head -n 1 "$dist_marker")"
command rm -f "$dist_marker"

# resume.sh holds both repos again on a wake.
resume_dist() {
    reset_fake
    mkdir -p "$cfg/jobs/c2a368ee"
    command cp "$fixtures/job-state.json" "$cfg/jobs/c2a368ee/state.json"
    echo woke >"$fake/resume-out"
    echo "$fixtures/stopped.json" >"$fake/seq"
    PATH="$work/bin:$PATH" sh "$scripts/resume.sh" --id c2a368ee --dir "${1:-$dproj}" \
        --prompt /mp-ported-skills:capturing --interval 0 --settle 0 </dev/null 2>&1
}
out=$(resume_dist); rc=$?
check "resume dist: resumed" "0 resumed c2a368ee" "$rc $(printf '%s\n' "$out" | tail -n 1)"
check "resume dist: both markers written, each naming the other repo" "c2a368ee
distribution $dist
c2a368ee
project $dproj" "$(command cat "$dproj_marker" "$dist_marker")"
clear_markers
# While the launch's marker is still there, its repo is the one held, not
# what origin names now.
new_repo "$work/dist2"
dist2_marker=$(git -C "$work/dist2" rev-parse --path-format=absolute --git-path mp-supervise-worker)
printf 'c2a368ee\ndistribution %s\n' "$work/dist2" >"$dproj_marker"
out=$(resume_dist); rc=$?
check "resume dist: the marker's repo wins over a fresh read" "0 c2a368ee
distribution $work/dist2
c2a368ee
project $dproj no" "$rc $(command cat "$dproj_marker" "$dist2_marker") $([ -f "$dist_marker" ] && echo yes || echo no)"
command rm -f "$dist2_marker"
clear_markers

# After release the launch's repo still wins (#164): released with dist2,
# while origin names $dist, the resume holds dist2 again.
dproj_record=$(git -C "$dproj" rev-parse --path-format=absolute --git-path mp-supervise-launch-c2a368ee)
printf 'c2a368ee\ndistribution %s\n' "$work/dist2" >"$dproj_marker"
printf 'c2a368ee\nproject %s\n' "$dproj" >"$dist2_marker"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: keeps the launch's repo in the launch record" "0 released c2a368ee
released c2a368ee in $work/dist2
distribution $work/dist2" "$rc $out
$(command cat "$dproj_record")"
check "release dist: origin still names the other repo" "$dist" "$(distribution 2>&1)"
out=$(resume_dist); rc=$?
check "resume dist: after release, the launch's repo is held, not origin's" "0 after resumed c2a368ee
c2a368ee
distribution $work/dist2
c2a368ee
project $dproj no" "$rc $(printf '%s\n' "$out" | sed 's/ [0-9]*$//' | tr '\n' ' ' | sed 's/ $//')
$(command cat "$dproj_marker" "$dist2_marker") $([ -f "$dist_marker" ] && echo yes || echo no)"
command rm -f "$dist2_marker" "$dproj_record"
clear_markers
# From a linked worktree of the Project, release.sh and resume.sh read and
# write the marker and the launch record the Project folder would (#287).
dgit "$dproj" worktree add -q --detach "$work/dproj-wt" HEAD 2>/dev/null
printf 'c2a368ee\ndistribution %s\n' "$work/dist2" >"$dproj_marker"
printf 'c2a368ee\nproject %s\n' "$dproj" >"$dist2_marker"
out=$(sh "$scripts/release.sh" --dir "$work/dproj-wt" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: from a worktree, the Project's marker and record" "0 released c2a368ee
released c2a368ee in $work/dist2
distribution $work/dist2 no" "$rc $out
$(command cat "$dproj_record" 2>/dev/null) $([ -f "$dproj_marker" ] && echo yes || echo no)"
out=$(resume_dist "$work/dproj-wt"); rc=$?
check "resume dist: from a worktree, the launch record's repo is held, naming the main checkout" "0 after resumed c2a368ee
c2a368ee
distribution $work/dist2
c2a368ee
project $dproj" "$rc $(printf '%s\n' "$out" | sed 's/ [0-9]*$//' | tr '\n' ' ' | sed 's/ $//')
$(command cat "$dproj_marker" "$dist2_marker" 2>/dev/null)"
dgit "$dproj" worktree remove --force "$work/dproj-wt"
command rm -f "$dist2_marker" "$dproj_record"
clear_markers
# A worker launched with no Distribution repo resumes with none, though
# origin names one now.
printf 'c2a368ee\ndistribution\n' >"$dproj_marker"
sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null >/dev/null 2>&1
out=$(resume_dist); rc=$?
check "resume dist: a launch with none resumes with none" "0 after resumed c2a368ee
c2a368ee
distribution no" "$rc $(printf '%s\n' "$out" | sed 's/ [0-9]*$//' | tr '\n' ' ' | sed 's/ $//')
$(command cat "$dproj_marker") $([ -f "$dist_marker" ] && echo yes || echo no)"
command rm -f "$dproj_record"
clear_markers
# A marker from before the distribution line, with no record: the release
# and the resume read origin, each with a note.
echo c2a368ee >"$dproj_marker"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: a marker with no distribution line reads origin, with a note" "0 note no Distribution repo was recorded at c2a368ee's launch, so it was read from origin: $dist
released c2a368ee no" "$rc $out $([ -f "$dproj_record" ] && echo yes || echo no)"
out=$(resume_dist); rc=$?
check "resume dist: no marker and no record reads origin, with a note" "0 note no Distribution repo was recorded at c2a368ee's launch, so it was read from origin: $dist
c2a368ee
project $dproj" "$rc $(printf '%s\n' "$out" | head -n 1)
$(command cat "$dist_marker")"
clear_markers
# The same from a linked worktree away from the Project: origin's relative
# path is read from the main checkout, so the same repo is held (#301).
dgit "$dproj" worktree add -q --detach "$far_wt" HEAD
out=$(resume_dist "$far_wt"); rc=$?
check "resume dist: from a worktree away from the Project, with no record, origin's repo is held" "0 note no Distribution repo was recorded at c2a368ee's launch, so it was read from origin: $dist
c2a368ee
distribution $dist
c2a368ee
project $dproj" "$rc $(printf '%s\n' "$out" | head -n 1)
$(command cat "$dproj_marker" "$dist_marker" 2>/dev/null)"
dgit "$dproj" worktree remove --force "$far_wt"
clear_markers
# When origin cannot be read, the Distribution repo is unknown, not none
# (#299): a note says so, and the Project's marker gets no distribution
# line, so a later reader goes back to origin.
name_dist '# Distribution repo
'
out=$(resume_dist); rc=$?
check "resume dist: a failed origin read is unknown, with no distribution line" "0 note the Distribution repo of c2a368ee could not be read from origin, so it is not held read-only
c2a368ee no" "$rc $(printf '%s\n' "$out" | head -n 1)
$(command cat "$dproj_marker") $([ -f "$dist_marker" ] && echo yes || echo no)"
check "resume dist: a failed origin read does not print it as read: none" "" \
    "$(printf '%s\n' "$out" | grep 'read from origin: none$')"
# The release reads origin too, for the marker the resume wrote with no
# distribution line, and a failed read leaves the Distribution repo's
# marker in place, unknown, not none (#300).
command rm -f "$dproj_record"
echo c2a368ee >"$dist_marker"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: a failed origin read is unknown, its marker left in place" "0 note the Distribution repo of c2a368ee could not be read from origin, so its marker, if any, is left in place
released c2a368ee yes" "$rc $out $([ -f "$dist_marker" ] && echo yes || echo no)"
check "release dist: a failed origin read does not print it as read: none" "" \
    "$(printf '%s\n' "$out" | grep 'read from origin: none$')"
# With DIR's marker gone too, the failed read still says so: a Distribution
# repo marker may be left behind.
command rm -f "$dproj_record"
out=$(sh "$scripts/release.sh" --dir "$dproj" --id c2a368ee </dev/null 2>&1); rc=$?
check "release dist: a failed origin read with no marker is unknown, its marker left in place" "0 note the Distribution repo of c2a368ee could not be read from origin, so its marker, if any, is left in place
no marker in $dproj yes" "$rc $out $([ -f "$dist_marker" ] && echo yes || echo no)"
command rm -f "$dproj_record"
name_dist '../dist
'
clear_markers

# The watch snapshots the Distribution repo, and a branch or worktree made
# there since makes the worker moved. Commits on its branch do not.
sh "$scripts/watch.sh" --dir "$dproj" --snapshot </dev/null >"$work/dsince"
dhead=$(git -C "$dproj" rev-parse HEAD)
xhead=$(git -C "$dist" rev-parse HEAD)
check "snapshot dist: the Project's lines, then the repo's" "head $dhead
branch main
worktree $dproj
ref main $dhead
distribution $dist
dist head $xhead
dist branch main
dist worktree $dist
dist ref main $xhead" "$(command cat "$work/dsince")"
sed "s#/work/project#$dproj#g" "$fixtures/working-busy.json" >"$work/dworking.json"
watch_dist() { sh "$scripts/watch.sh" --id c2a368ee --dir "$dproj" --since "$work/dsince" --file "$work/dworking.json" </dev/null; }
dgit "$dist" commit --allow-empty -m "On main"
check "watch dist: commits on the repo's branch are working" "working
cwd $dproj" "$(watch_dist)"
dgit "$dist" branch side
dgit "$dist" checkout side
dgit "$dist" commit --allow-empty -m "On side"
dgit "$dist" checkout main
check "watch dist: a branch made in the repo is moved, after its name" "moved
cwd $dproj
distribution $dist
branch side
commit $(git -C "$dist" rev-parse --short side) On side" "$(watch_dist)"
dgit "$dist" branch -D side
dgit "$dist" worktree add "$work/dist-wt" -b wt
check "watch dist: a worktree made in the repo is moved" "moved
cwd $dproj
distribution $dist
worktree $work/dist-wt
branch wt" "$(watch_dist)"
dgit "$dist" worktree remove --force "$work/dist-wt"
dgit "$dist" branch -D wt
check "watch dist: the Project's lines come first" "moved
cwd $dproj
branch p
distribution $dist
branch q" "$(dgit "$dproj" branch p; dgit "$dist" branch q; watch_dist)"
dgit "$dproj" branch -D p
dgit "$dist" branch -D q
# A copy only in the working tree is ignored by the snapshot too.
dgit "$dproj" rm -q docs/agents/distribution-repo.md
dgit "$dproj" commit -m "Unname it"
dgit "$dproj" push origin main
mkdir -p "$dproj/docs/agents"
printf '../dist\n' >"$dproj/docs/agents/distribution-repo.md"
out=$(sh "$scripts/watch.sh" --dir "$dproj" --snapshot </dev/null 2>&1)
check "snapshot dist: a working-tree copy is ignored, with a note" "note: docs/agents/distribution-repo.md is in the working tree or current branch, not on the committed origin/main; ignored
no" "$(printf '%s\n' "$out" | grep '^note')
$(printf '%s\n' "$out" | grep -q '^distribution' && echo yes || echo no)"
# One committed but not pushed leaves the tree clean, and the launch goes
# on with no Distribution repo.
dgit "$dproj" add docs
dgit "$dproj" commit -m "Name it locally"
out=$(launch_dir "$dproj" --ticket 56 2>"$work/derr"); rc=$?
check "launch dist: a copy not on origin launches with no Distribution repo, with a note" "0 c2a368ee no
note: docs/agents/distribution-repo.md is in the working tree or current branch, not on the committed origin/main; ignored" \
    "$rc $out $(grep -q '^--add-dir$' "$fake/args" && echo yes || echo no)
$(command cat "$work/derr")"
check "launch dist: a copy not on origin writes the Project's marker alone" "c2a368ee
distribution" "$(command cat "$dproj_marker")"
clear_markers
dgit "$dproj" reset --hard origin/main

echo "supervise: $pass passed, $fail failed"
[ "$fail" = 0 ]
