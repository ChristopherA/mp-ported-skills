#!/bin/sh
# supervise-watch-detail.test.sh -- tests for watch.sh --detail and
# --capture, which cut a watch's output to a verdict and write the full
# result and the worker's last message to a file (#192).
#
# Runs watch.sh --file on the recorded `claude agents --json --all` fixture
# done.json, with its worker's cwd set to a scratch repo, and the
# turn-ended transcript fixture with its last text filled in, installed
# under the config dir's projects/. A background Bash result carrying
# toolUseResult.backgroundTaskId, with no <task-notification> for it, stands
# for a command still running at the turn end. Touches nothing outside its
# own mktemp directory.
#
# Usage: sh tests/supervise-watch-detail.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
fixtures="$root/tests/fixtures/agents-json"
transcripts="$root/tests/fixtures/transcripts"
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
unset CLAUDE_CODE_SESSION_ATTENDED MP_SMART_ZONE_K CLAUDE_AUTOCOMPACT_PCT_OVERRIDE
cfg="$work/config"
mkdir -p "$cfg"
export CLAUDE_CONFIG_DIR="$cfg"

repo="$work/project"
mkdir -p "$repo"
git -C "$repo" init -q -b main
commit() { git -C "$repo" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; }
commit start
sh "$scripts/watch.sh" --dir "$repo" --snapshot </dev/null >"$work/snap"
start=$(git -C "$repo" rev-parse --short=7 HEAD)
agents() { # <state> -- done.json with the worker in that state, its cwd the scratch repo
    jq --arg d "$repo" --arg s "$1" 'map(if .id == "9121ff49" then .cwd = $d | .state = $s else . end)' \
        "$fixtures/done.json" >"$work/$1.json"
}
agents done
sid=9121ff49-5e25-43f0-bf48-307db0776c36

transcript() { # <last text> [jq filter on each row] -- the worker's transcript
    dir="$cfg/projects/-project"
    command rm -rf "$cfg/projects"; mkdir -p "$dir"
    jq -c --arg t "$1" 'if .type == "assistant" and .message.content == [{"type": "text"}]
        then .message.content[0].text = $t else . end' "$transcripts/turn-ended.jsonl" >"$dir/$sid.jsonl"
    [ $# -lt 2 ] || { jq -c "$2" "$dir/$sid.jsonl" >"$dir/x" && command mv "$dir/x" "$dir/$sid.jsonl"; }
}
detail="$work/detail.txt"
watch_as() { # <state> [option]... -- watch.sh --detail on that state
    s=$1; shift
    sh "$scripts/watch.sh" --id 9121ff49 --dir "$repo" --since "$work/snap" --file "$work/$s.json" \
        --detail "$detail" "$@" </dev/null 2>&1
}
watch() { watch_as done "$@"; }

# --- without --detail, nothing changes ---------------------------------------
transcript "Built it."
check "no detail: the report as before" "done
cwd $repo" "$(sh "$scripts/watch.sh" --id 9121ff49 --dir "$repo" --since "$work/snap" --file "$work/done.json" </dev/null)"
check "no detail: --capture changes nothing" "done
cwd $repo" "$(sh "$scripts/watch.sh" --id 9121ff49 --dir "$repo" --since "$work/snap" --capture --file "$work/done.json" </dev/null)"

# --- a done with no new commits prints the message ---------------------------
check "no commits: unsettled, with the message" "done
cwd $repo
unsettled: no new commits since $start
detail $detail
message:
Built it." "$(watch)"
check "detail file: the report and the whole message" "done
cwd $repo
message:
Built it." "$(command cat "$detail")"

# --- a settled done prints no message ----------------------------------------
commit "Add the thing"
check "settled: state, cwd and detail only" "done
cwd $repo
detail $detail" "$(watch)"
check "settled: the detail file still holds the message" "Built it." "$(sed -n '/^message:$/,$p' "$detail" | sed 1d)"

# The note that claude agents still said working is left out of a settled done.
agents working
check "settled: no note from the list" "done
cwd $repo
detail $detail" "$(watch_as working)"

# --- a background command still running at the turn end ----------------------
started='if .type == "user" and (.message.content | type) == "array" and .message.content[0].type == "tool_result"
    then .toolUseResult = {"backgroundTaskId": "bash-7"} else . end'
transcript "Committed; the signing runs in the background." "$started"
check "running: unsettled, with the message" "done
cwd $repo
unsettled: background task bash-7 still running at the turn end
detail $detail
message:
Committed; the signing runs in the background." "$(watch)"
# Once its notification arrives, it no longer runs.
transcript "Committed; the signing runs in the background." "$started"'
    | if .type == "last-prompt" then {"type": "queue-operation", "content": "<task-notification><task-id>bash-7</task-id></task-notification>"} else . end'
check "ended: settled again" "done
cwd $repo
detail $detail" "$(watch)"
# A task the worker ended itself with TaskStop no longer runs (#247). The
# stop's result row comes before the turn's last text, as a worker's does.
stopped() { # <task id> -- a jq filter adding a TaskStop result row for it
    printf '%s' 'if .type == "assistant" and .message.content[0].type? == "thinking"
        then ., {"type": "user", "isSidechain": false,
                 "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "stop1",
                    "content": "{\"message\":\"Successfully stopped task: '"$1"' (sh tests/x.test.sh)\",\"task_id\":\"'"$1"'\"}"}]},
                 "toolUseResult": {"message": "Successfully stopped task: '"$1"' (sh tests/x.test.sh)",
                    "task_id": "'"$1"'", "task_type": "local_bash", "command": "sh tests/x.test.sh"}}
        else . end'
}
transcript "Committed; the suite ran in the background." "$started | $(stopped bash-7)"
check "stopped: a task ended by TaskStop is settled" "done
cwd $repo
detail $detail" "$(watch)"
# A stop of another task leaves this one running.
transcript "Committed; the suite ran in the background." "$started | $(stopped bash-8)"
check "stopped: a stop of another task leaves it running" "done
cwd $repo
unsettled: background task bash-7 still running at the turn end
detail $detail
message:
Committed; the suite ran in the background." "$(watch)"
# A TaskStop that failed returns an error string, not the stop's result,
# as a recorded one did ("Error: Task <id> is not running (status: ...)").
failed='if .type == "assistant" and .message.content[0].type? == "thinking"
    then ., {"type": "user", "isSidechain": false,
             "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "stop1", "is_error": true,
                "content": "<tool_use_error>Task bash-7 is not running (status: failed)</tool_use_error>"}]},
             "toolUseResult": "Error: Task bash-7 is not running (status: failed)"}
    else . end'
transcript "Committed; the suite ran in the background." "$started | $failed"
check "stopped: a failed TaskStop leaves it running" "done
cwd $repo
unsettled: background task bash-7 still running at the turn end
detail $detail
message:
Committed; the suite ran in the background." "$(watch)"

# --- a command moved to the background, with no notification (#308) ---------
# A command that passed the Bash tool's time limit is moved to the background
# and its row records its output file. When no process holds that file open,
# the command has finished, though no notification for it was written.
: >"$work/bash-7.output"
moved='if .type == "user" and (.message.content | type) == "array" and .message.content[0].type == "tool_result"
    then .toolUseResult = {"backgroundTaskId": "bash-7", "timedOutAfterMs": 600000,
                           "backgroundOutputPath": "'"$work"'/bash-7.output"} else . end'
transcript "The suite passed; its result files show no failure." "$moved"
check "moved: no process holds its output, so settled" "done
cwd $repo
detail $detail" "$(watch)"
transcript "The suite passed; its result files show no failure." "$(printf '%s' "$moved" | sed "s|$work/bash-7.output|$work/gone.output|")"
check "moved: its output file is gone, so settled" "done
cwd $repo
detail $detail" "$(watch)"
# A process still writing to it: the command still runs.
sleep 60 >"$work/bash-7.output" 2>&1 </dev/null &
holder=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do lsof -t -w -- "$work/bash-7.output" >/dev/null 2>&1 && break; sleep 0.2; done
check "the test's holder holds bash-7.output" "0" "$(lsof -t -w -- "$work/bash-7.output" >/dev/null 2>&1; echo $?)"
transcript "The suite passed; its result files show no failure." "$moved"
check "moved: a process holds its output, so still running" "done
cwd $repo
unsettled: background task bash-7 still running at the turn end
detail $detail
message:
The suite passed; its result files show no failure." "$(watch)"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

# --- a turn that ended on a question -----------------------------------------
transcript "Built it. Should the flag default to on?"
check "question: unsettled, with the message" "done
cwd $repo
unsettled: its last message asks a question
detail $detail
message:
Built it. Should the flag default to on?" "$(watch)"

# --- a long message is cut ---------------------------------------------------
# A question, so the message is printed.
transcript "$(printf '%03099d?' 0)"
out=$(watch)
check "cut: 3000 characters printed" "3000" \
    "$(printf '%s\n' "$out" | sed -n '/^message:$/{n;p;}' | tr -d '\n' | wc -c | tr -d ' ')"
check "cut: says so" "(cut at 3000 characters; the whole message is in the detail file)" \
    "$(printf '%s\n' "$out" | tail -n 1)"
check "cut: the detail file holds it whole" "3100" \
    "$(sed -n '/^message:$/{n;p;}' "$detail" | tr -d '\n' | wc -c | tr -d ' ')"

# --- a capture's done always prints the message ------------------------------
transcript "Capture: two notes posted on #192."
check "capture: a settled done still prints the message" "done
cwd $repo
detail $detail
message:
Capture: two notes posted on #192." "$(watch --capture)"

# --- other states keep their lines --------------------------------------------
transcript "Committed.

\`Waiting on: the maintainer's push\`"
check "blocked input needed: its lines, no message" "blocked input needed
cwd $repo
needs the maintainer's push
detail $detail" "$(watch)"
check "capture: a blocked state prints the message" "blocked input needed
cwd $repo
needs the maintainer's push
detail $detail
message:
Committed.

\`Waiting on: the maintainer's push\`" "$(watch --capture)"
agents blocked
transcript "Which name should the option take?"
check "blocked question with no needs: prints the message" "blocked question
cwd $repo
detail $detail
message:
Which name should the option take?" "$(watch_as blocked)"

# A question asked through AskUserQuestion and still waiting: Claude Code
# cuts the job's needs, but its state.json holds the whole question under
# block.questions (job-question.json, recorded from a live background
# session, #272). The detail file gets every option's label and description.
jq '.[] |= if .id == "9121ff49" then .waitingFor = "input needed" else . end' "$work/blocked.json" >"$work/asked.json"
mkdir -p "$cfg/jobs/9121ff49"
cp "$root/tests/fixtures/agents-json/job-question.json" "$cfg/jobs/9121ff49/state.json"
needs=$(jq -r .needs "$cfg/jobs/9121ff49/state.json")
transcript "I need one decision before I go on."
check "asked: its lines, a note, no message" "blocked input needed
cwd $repo
needs $needs
note the whole question, with every option and its description, is in the detail file
detail $detail" "$(watch_as asked)"
check "asked: the detail file holds the whole question" "question:
Which storage layout should the release notes use for the archived per-version changelog sections going forward?
- Keep one long CHANGELOG file at the repository root (Recommended)
  Every version stays in one file; readers scroll, and links to old anchors keep working without redirects of any kind.
- Split each minor version into its own file under docs/changelog
  Each file stays short and easy to review, but every old link to an anchor in the root file breaks unless a stub points onward.
- Same as the previous option but keep the newest ten versions in the root file
  Recent history stays where readers expect it while old versions move out; needs a rotation step at each release." \
    "$(sed -n '/^question:$/,$p' "$detail")"
check "asked: the message stays in the detail file" "I need one decision before I go on." \
    "$(sed -n '/^message:$/,/^question:$/p' "$detail" | sed '1d;$d')"
jq '.block.questions = [{"question": "Which hosts?", "multiSelect": true, "options": [{"label": "A"}, {"label": "B"}]},
    {"question": "Ship it now?", "options": [{"label": "Yes"}, {"label": "No", "description": "Hold it."}]}]' \
    "$root/tests/fixtures/agents-json/job-question.json" >"$cfg/jobs/9121ff49/state.json"
watch_as asked >/dev/null
check "asked: several questions, each in full" "question (choose any number):
Which hosts?
- A
- B
question:
Ship it now?
- Yes
- No
  Hold it." "$(sed -n '/^question/,$p' "$detail")"
# A block.questions left in state.json does not reach a block whose needs
# line is not the job's question, such as a `Waiting on:` action.
cp "$root/tests/fixtures/agents-json/job-question.json" "$cfg/jobs/9121ff49/state.json"
transcript "Committed.

\`Waiting on: the maintainer's push\`"
check "asked: a Waiting on block, no note" "blocked input needed
cwd $repo
needs the maintainer's push
detail $detail" "$(watch_as blocked)"
check "asked: a Waiting on block, no question" "" "$(sed -n '/^question/p' "$detail")"
transcript "I need one decision before I go on."
jq '.block = null' "$root/tests/fixtures/agents-json/job-question.json" >"$cfg/jobs/9121ff49/state.json"
check "asked: no block, no note and no question" "blocked input needed
cwd $repo
needs $needs
detail $detail" "$(watch_as asked)"
check "asked: no block, nothing after the message" "" "$(sed -n '/^question/p' "$detail")"
command rm -rf "$cfg/jobs"
transcript "Which name should the option take?"

# A snapshot with no head line counts no commits, and says why.
grep -v '^head ' "$work/snap" >"$work/snap-nohead"
check "no head line: unsettled, saying why" "unsettled: the snapshot holds no head line, so its commits are not counted" \
    "$(sh "$scripts/watch.sh" --id 9121ff49 --dir "$repo" --since "$work/snap-nohead" --file "$work/done.json" \
        --detail "$detail" </dev/null 2>&1 | grep '^unsettled')"

# A detail file that cannot be written leaves the report whole, with a note.
check "unwritable detail: the report and a note" "blocked question
cwd $repo
note the detail file $work/none/d.txt was not written" \
    "$(sh "$scripts/watch.sh" --id 9121ff49 --dir "$repo" --since "$work/snap" --file "$work/blocked.json" \
        --detail "$work/none/d.txt" </dev/null 2>&1)"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
