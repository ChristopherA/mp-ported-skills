#!/bin/sh
# supervise-record.test.sh -- tests for the supervise skill's record.sh.
#
# Builds one supervised run in miniature under a scratch config dir: the
# job's state.json (from tests/fixtures/agents-json/job-state.json) and
# timeline.jsonl, the worker's transcript and a subagent's, and the
# supervisor's transcript, with the row shapes Claude Code 2.1.285 writes,
# against a scratch repo with a bare remote and a fake `gh` on PATH. The
# timeline's `blocked` row copies the shape of the `working` and `done` rows a
# live job wrote; no live job's blocked row has been recorded. Then runs it
# on recorded fixtures: a live job (tests/fixtures/jobs/1420c08b) and a
# hand-run /implement session (tests/fixtures/transcripts/hand-run), whose
# peak zone reading it checks against glance.sh. Touches nothing outside its
# own mktemp directory.
#
# Usage: sh tests/supervise-record.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
fixtures="$root/tests/fixtures/agents-json"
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
unset MP_SUPERVISE_HELD MP_SMART_ZONE_K MP_RECORD_COST_WAIT CLAUDE_CODE_SESSION_ID FAKE_GH_FAIL WORKSTREAM_KIT_CONTEXT_DIR CLAUDE_CODE_SESSION_ATTENDED
cfg="$work/config"
mkdir -p "$cfg" "$work/home"
export CLAUDE_CONFIG_DIR="$cfg"
# record.sh rewrites the paths in it (#348).
export HOME="$work/home"
# No wait for a cost-state row, but where a test sets one.
export MP_RECORD_COST_WAIT=0

# --- fake gh ---------------------------------------------------------------
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'EOF'
#!/bin/sh
[ -n "${FAKE_GH_FAIL:-}" ] && { echo "gh: not reachable" >&2; exit 1; }
[ "$*" = "issue view 56 --json state --jq .state" ] || { echo "fake gh: unexpected $*" >&2; exit 1; }
echo CLOSED
EOF
chmod +x "$work/bin/gh"
if [ "$(PATH="$work/bin:$PATH" command -v gh)" != "$work/bin/gh" ]; then
    echo "FAIL fake gh is not first on PATH; not running the rest" >&2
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
start=$(git -C "$repo" rev-parse HEAD)
short=$(git -C "$repo" rev-parse --short "$start")
repo_git "$repo" commit -q --allow-empty -m "worker's first commit"
repo_git "$repo" commit -q --allow-empty -m "worker's second commit"
repo_git "$repo" push -q origin HEAD:56-topic 2>/dev/null
# The protected-file records launch.sh takes for these workers (#190).
for id in c2a368ee 1420c08b; do
    (. "$scripts/protected.sh" && protected_record "$repo" "$cfg" "$(protected_record_path "$cfg" "$id")")
done

# --- the run ---------------------------------------------------------------
# Launched 06:01:24, turn ended 06:14:24, reported 06:15:24.
sid=c2a368ee-c513-484c-83d3-581830e209a5
sup=5f0e1d2c-0000-4000-8000-000000000001
job() { # [jq filter] -- install job c2a368ee's state.json and timeline
    command rm -rf "$cfg/jobs"
    mkdir -p "$cfg/jobs/c2a368ee"
    jq "${1:-.}" "$fixtures/job-state.json" >"$cfg/jobs/c2a368ee/state.json"
    {
        echo '{"at":"2026-09-29T06:01:30.000Z","state":"working","detail":"","text":""}'
        echo '{"at":"2026-09-29T06:03:00.000Z","state":"blocked","detail":"approve Bash: git push","text":""}'
        echo '{"at":"2026-09-29T06:04:00.000Z","state":"working","detail":"","text":""}'
        echo '{"at":"2026-09-29T06:14:24.529Z","state":"done","detail":"implemented #56","text":"Done."}'
    } >"$cfg/jobs/c2a368ee/timeline.jsonl"
}
call() { # <time> <request> <model> <input> <cache read> <cache created> <output> [content json]
    content='[{"type":"text","text":"ok"}]'
    [ $# -lt 8 ] || content=$8
    jq -cn --arg t "$1" --arg r "$2" --arg m "$3" --argjson i "$4" --argjson cr "$5" --argjson cc "$6" \
        --argjson o "$7" --argjson c "$content" \
        '{type: "assistant", timestamp: $t, requestId: $r,
          message: {role: "assistant", model: $m, content: $c,
                    usage: {input_tokens: $i, cache_read_input_tokens: $cr,
                            cache_creation_input_tokens: $cc, output_tokens: $o}}}'
}
said() { # <time> <text> -- a user row with plain text content
    jq -cn --arg t "$1" --arg s "$2" '{type: "user", timestamp: $t, message: {role: "user", content: $s}}'
}
cost() { # <total> <model usage json> -- a cost-state row
    jq -cn --argjson c "$1" --argjson u "$2" '{type: "cost-state", totalCostUSD: $c, modelUsage: $u}'
}
worker() { # install the worker's transcript and its subagent's
    dir="$cfg/projects/-work-project"
    mkdir -p "$dir/$sid/subagents"
    {
        said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
        # One call, written as two rows: a request is counted once.
        call 2026-09-29T06:02:00.000Z r1 claude-sonnet-5 2 0 60000 100
        call 2026-09-29T06:02:01.000Z r1 claude-sonnet-5 2 0 60000 100
        call 2026-09-29T06:05:00.000Z r2 claude-sonnet-5 2 60000 100000 200 \
            '[{"type":"tool_use","id":"s1","name":"Skill","input":{"skill":"mp-ported-skills:capturing"}}]'
        jq -cn '{type: "user", timestamp: "2026-09-29T06:05:01.000Z", message: {role: "user",
            content: [{type: "tool_result", tool_use_id: "s1", content: "Launching skill"}]}}'
        jq -cn '{type: "system", subtype: "compact_boundary", timestamp: "2026-09-29T06:06:00.000Z"}'
        said 2026-09-29T06:07:00.000Z '<command-name>/clear</command-name>'
        said 2026-09-29T06:08:00.000Z 'yes, go on'
        jq -cn '{type: "user", isMeta: true, timestamp: "2026-09-29T06:08:01.000Z", message: {role: "user", content: "meta"}}'
        call 2026-09-29T06:10:00.000Z r3 claude-sonnet-5 1 161000 100000 300
        jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:09:00.000Z", pendingBackgroundAgentCount: 2}'
        jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:14:24.529Z", pendingBackgroundAgentCount: 0}'
        cost 8.4512 '{"claude-sonnet-5": {"inputTokens": 5, "outputTokens": 600, "cacheReadInputTokens": 221000,
            "cacheCreationInputTokens": 27800000, "costUSD": 8.43},
            "claude-haiku-4-5-20251001": {"inputTokens": 10, "outputTokens": 90, "cacheReadInputTokens": 0,
            "cacheCreationInputTokens": 20000, "costUSD": 0.0212}}'
    } >"$dir/$sid.jsonl"
    {
        call 2026-09-29T06:03:10.000Z a1 claude-haiku-4-5-20251001 5 0 10000 40
        call 2026-09-29T06:03:20.000Z a2 claude-haiku-4-5-20251001 5 0 10000 50
    } >"$dir/$sid/subagents/agent-a1.jsonl"
}
supervisor() { # install the supervisor's transcript
    dir="$cfg/projects/-work-hub"
    mkdir -p "$dir"
    {
        call 2026-09-29T05:00:00.000Z s0 claude-opus-5-5 2 0 90000 100
        cost 1.00 '{}'
        call 2026-09-29T06:01:30.000Z s1 claude-opus-5-5 2 90000 1000 200
        cost 1.30 '{}'
        call 2026-09-29T06:15:20.000Z s2 claude-opus-5-5 2 91000 500 300
        cost 1.5412 '{}'
    } >"$dir/$sup.jsonl"
}
setup() {
    command rm -rf "$cfg/projects"
    job '.children = [{"id": "72", "href": "https://github.com/ChristopherA/mp-ported-skills/pull/72", "kind": "pr"}]'
    worker
    supervisor
}
record() { # [args...] -- record.sh's output for job c2a368ee in $repo
    PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" --ticket 56 \
        --supervisor "$sup" --now 2026-09-29T06:15:24Z "$@" </dev/null
}
field() { # <name> <record> -- that field's value
    printf '%s\n' "$2" | sed -n "s/^- $1: //p"
}

setup
out=$(record)
check "record: the whole record" "## Supervised run of #56

- worker: c2a368ee, claude-sonnet-5
- launched: 2026-09-29T06:01:24Z
- turn ended: 2026-09-29T06:14:24Z, 13 min after launch
- reported: 2026-09-29T06:15:24Z, 1 min after the turn ended
- watch: unknown, no watch return recorded at or after the turn ended
- approval waits: none in this record; the review at the run's end gives its own wait on its review: line
- API calls: 5, 3 by the worker and 2 by its subagents
- tokens and cost: claude-haiku-4-5-20251001 20k tokens \$0.02; claude-sonnet-5 28.0M tokens \$8.43; \$8.45 in all
- turns:
  - turn 1, /mattpocock-skills:implement: 2026-09-29T06:01:25Z to 2026-09-29T06:14:24Z (13 min), 5 API calls, 3 by the worker and 2 by its subagents, 502k tokens, \$8.45
- supervisor since launch: 2 API calls, 183k tokens, \$0.54
- supervisor context: 90k (60% of zone) at launch, 92k (61%) at report
- peak zone: 174%, past 100% from worker call 2
- captures and clears: 1 capture, 1 clear, 1 compact
- supervisor answers: none
- human interventions: 1 wait on a human (approve Bash: git push), 1 message typed into the worker
- shared actions:
  - pr 72 ungranted: https://github.com/ChristopherA/mp-ported-skills/pull/72
  - branch origin/56-topic pushed by someone else: holds the worker's commits
- outcome: 2 commits after $short, PR #72, ticket #56 CLOSED" "$out"

# watch.sh's return record, `ID <time> <state>` (#182): the record reads the
# first return for this worker at or after its last turn end (06:14:24, the
# turn before it ended at 06:09 with agents pending), not the first or last
# line, nor another worker's, and gives the watch delay and the report delay
# apart.
watched=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-supervise-watched)
printf '%s\n' "c2a368ee 2026-09-29T06:09:10Z done" "c2a368ee 2026-09-29T06:13:00Z blocked permission prompt" \
    "0ther000 2026-09-29T06:15:00Z done" "c2a368ee 2026-09-29T06:16:24Z blocked input needed" \
    "c2a368ee 2026-09-29T06:25:00Z done" >"$watched"
check "watched: the return for the last turn end" \
    "returned 2 min after the turn ended, at 2026-09-29T06:16:24Z (blocked input needed); reported 14 min after the watch returned" \
    "$(field watch "$(record --now 2026-09-29T06:30:24Z)")"
check "watched: a return in the turn end's second counts" \
    "returned under a minute after the turn ended, at 2026-09-29T06:14:24Z (done); reported 1 min after the watch returned" \
    "$(printf '%s\n' "c2a368ee 2026-09-29T06:14:24Z done" >"$watched"; field watch "$(record)")"
check "watched: only returns before the turn end are unknown" \
    "unknown, no watch return recorded at or after the turn ended" \
    "$(printf '%s\n' "c2a368ee 2026-09-29T06:09:10Z done" "c2a368ee 2026-09-29T06:14:23Z done" >"$watched"; field watch "$(record)")"
check "watched: a malformed line is skipped" \
    "returned 1 min after the turn ended, at 2026-09-29T06:15:24Z (done); reported under a minute after the watch returned" \
    "$(printf '%s\n' "c2a368ee yesterday done" "c2a368ee 2026-09-29T06:15:24Z done" >"$watched"; field watch "$(record)")"
# watch.sh writes it in the Project folder; a worker cwd in a linked
# worktree, which has a git folder of its own, still reads it there.
printf '%s\n' "c2a368ee 2026-09-29T06:15:24Z done" >"$watched"
git -C "$repo" worktree add -q --detach "$work/watched-wt" "$start" 2>/dev/null
check "watched: read in the Project folder for a worktree cwd" \
    "returned 1 min after the turn ended, at 2026-09-29T06:15:24Z (done); reported under a minute after the watch returned" \
    "$(field watch "$(record --dir "$work/watched-wt" --project "$repo")")"
git -C "$repo" worktree remove --force "$work/watched-wt"
command rm -f "$watched"
check "watched: no record is unknown" "unknown, no watch return recorded at or after the turn ended" \
    "$(field watch "$(record)")"

# The zone follows MP_SMART_ZONE_K, as the status line does.
check "record: the smart zone's size" "87%" \
    "$(field 'peak zone' "$( (export MP_SMART_ZONE_K=300; record) )")"

# The supervisor defaults to this session.
check "record: supervisor from the session id" "2 API calls, 183k tokens, \$0.54" \
    "$(field 'supervisor since launch' "$( (export CLAUDE_CODE_SESSION_ID="$sup";
        PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" \
            --ticket 56 --now 2026-09-29T06:15:24Z </dev/null) )")"

# The supervisor's context follows the zone too, and a supervisor with no
# call before launch has no reading there (#118).
check "record: the supervisor's context in a larger zone" "90k (30% of zone) at launch, 92k (30%) at report" \
    "$(field 'supervisor context' "$( (export MP_SMART_ZONE_K=300; record) )")"
jq -c 'select(.requestId != "s0")' "$cfg/projects/-work-hub/$sup.jsonl" >"$work/sup.jsonl"
command mv "$work/sup.jsonl" "$cfg/projects/-work-hub/$sup.jsonl"
check "record: no supervisor call before launch" "unknown at launch, 92k (61% of zone) at report" \
    "$(field 'supervisor context' "$(record)")"
supervisor

# Hours past the turn end, as the #66 run's 4-hour timeout reported.
check "record: latency in hours" "2026-09-29T09:45:24Z, 3 h 31 min after the turn ended" \
    "$(field reported "$(record --now 2026-09-29T09:45:24Z)")"

# The launch prompt is not typed into the worker, whatever its form.
jq -c 'if .timestamp == "2026-09-29T06:01:25.000Z" then .message.content = "Live check. Reply OK." else . end' \
    "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
check "record: a plain launch prompt is not typed" "1 wait on a human (approve Bash: git push), 1 message typed into the worker" \
    "$(field 'human interventions' "$(record)")"

# A turn that ends within a minute.
check "record: under a minute" "2026-09-29T06:14:50Z, under a minute after the turn ended" \
    "$(field reported "$(record --now 2026-09-29T06:14:50Z)")"

# A run with nothing to count says none, not empty.
job
worker
jq -c 'select(.type != "system" and (.message.content | type) != "string"
        and ((.message.content // []) | map(.name) | index("Skill") | not))' \
    "$cfg/projects/-work-project/$sid.jsonl" >"$work/t" &&
    jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:14:24.529Z"}' >>"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
printf '%s\n' '{"at":"2026-09-29T06:01:30.000Z","state":"working","detail":"","text":""}' >"$cfg/jobs/c2a368ee/timeline.jsonl"
out=$(record --start HEAD)
check "record: no captures" "none" "$(field 'captures and clears' "$out")"
check "record: no interventions" "none" "$(field 'human interventions' "$out")"
check "record: peak unchanged" "174%, past 100% from worker call 2" "$(field 'peak zone' "$out")"
check "record: no shared actions" "none" "$(field 'shared actions' "$out")"
check "record: no commits" "no commits after $(git -C "$repo" rev-parse --short HEAD), ticket #56 CLOSED" \
    "$(field outcome "$out")"

# A worker that stayed under the zone says so.
job
worker
jq -c 'select(.requestId != "r3")' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
check "record: peak without the last call" "106%, past 100% from worker call 2" "$(field 'peak zone' "$(record)")"
jq -c 'select(.requestId != "r2")' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
check "record: never past 100%" "40%" "$(field 'peak zone' "$(record)")"

# A source that cannot be read is named, never taken as zero.
setup
command rm -rf "$cfg/projects/-work-project"
out=$(record)
check "record: no worker transcript, calls unknown" "unknown" "$(field 'API calls' "$out")"
check "record: no worker transcript, zone unknown" "unknown" "$(field 'peak zone' "$out")"
check "record: no worker transcript, turn end unknown" "unknown" "$(field 'turn ended' "$out")"
check "record: no worker transcript, named" "- note: no transcript for session $sid under \$CLAUDE_CONFIG_DIR/projects, so its calls, cost, zone, captures and typed messages were not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no transcript for session .*, so its calls')"

setup
command rm -rf "$cfg/projects/-work-hub"
out=$(record)
check "record: no supervisor transcript" "unknown" "$(field 'supervisor since launch' "$out")"
check "record: no supervisor transcript, context unknown" "unknown" "$(field 'supervisor context' "$out")"
check "record: no supervisor transcript, named" "- note: no transcript for supervisor session $sup under \$CLAUDE_CONFIG_DIR/projects, so its share was not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no transcript for supervisor')"
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" --ticket 56 \
    --now 2026-09-29T06:15:24Z </dev/null)
check "record: no supervisor session, named" "- note: no supervisor session id (--supervisor or CLAUDE_CODE_SESSION_ID), so its share was not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no supervisor')"

setup
command rm -f "$cfg/jobs/c2a368ee/timeline.jsonl"
out=$(record)
check "record: no timeline, waits unknown" "unknown waits, 1 message typed into the worker" "$(field 'human interventions' "$out")"
check "record: no timeline, named" "- note: no timeline for c2a368ee under \$CLAUDE_CONFIG_DIR/jobs, so its waits on a human were not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no timeline')"

# A ticket whose capture wrote its close, or its live check, to the findings
# file is finished and held for the loop-end review (#280): the outcome says
# so, for run-start.sh to tell it from a run left to continue. Only this
# worker's lines and this ticket's commands count.
findings=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-capture-findings)
finding() { # <session> <command> -- one job line
    jq -nc --arg s "$1" --arg c "$2" '{time: 1, session: $s, kind: "job", command: $c, note: "n"}'
}
setup
finding c2a368ee-full-id 'gh issue close 56' >"$findings"
check "held: the worker's close" "2 commits after $short, PR #72, ticket #56 CLOSED, held for review" "$(field outcome "$(record)")"
finding c2a368ee-full-id "gh issue close '56'" >"$findings"
check "held: a quoted close" "2 commits after $short, PR #72, ticket #56 CLOSED, held for review" "$(field outcome "$(record)")"
finding c2a368ee-full-id 'gh issue close 56 --reason completed' >"$findings"
check "held: a close with its reason" "2 commits after $short, PR #72, ticket #56 CLOSED, held for review" "$(field outcome "$(record)")"
finding c2a368ee-full-id 'gh issue close 56 --reason completed && git push' >"$findings"
check "held: a compound command is no close" "2 commits after $short, PR #72, ticket #56 CLOSED" "$(field outcome "$(record)")"
finding c2a368ee-full-id 'sh /p/skills/capturing/scripts/live-check.sh --apply 56' >"$findings"
check "held: the worker's live check" "2 commits after $short, PR #72, ticket #56 CLOSED, held for review" "$(field outcome "$(record)")"
finding c2a368ee-full-id 'sh /p/live-check.sh --apply --dir /p 56' >"$findings"
check "held: a live check with --dir" "2 commits after $short, PR #72, ticket #56 CLOSED, held for review" "$(field outcome "$(record)")"
{ finding 0ther000 'gh issue close 56'; finding c2a368ee 'gh issue close 57'; finding c2a368ee 'sh /p/live-check.sh 56'
  finding c2a368ee 'gh issue close 560'; finding c2a368ee 'sh /p/live-check.sh --apply 156'
  jq -nc '{time: 1, session: "c2a368ee", kind: "comment", ticket: 56, body: "gh issue close 56"}'; } >"$findings"
check "held: another worker's close, another ticket's, a check without --apply, a comment" \
    "2 commits after $short, PR #72, ticket #56 CLOSED" "$(field outcome "$(record)")"
printf 'not json\n' >"$findings"
out=$(record)
check "held: a findings file that is not JSON, not held" "2 commits after $short, PR #72, ticket #56 CLOSED" "$(field outcome "$out")"
check "held: a findings file that is not JSON, named" \
    "- note: the findings file .git/mp-capture-findings could not be read, so whether the ticket's close is held for review was not read" \
    "$(printf '%s\n' "$out" | grep '^- note: the findings')"
command rm -f "$findings"

setup
out=$( (export FAKE_GH_FAIL=1; record) )
check "record: ticket state unread" "2 commits after $short, PR #72, ticket #56 state unknown" "$(field outcome "$out")"
check "record: ticket state unread, named" "- note: gh issue view 56 failed, so the ticket's state was not read" \
    "$(printf '%s\n' "$out" | grep '^- note: gh')"

setup
jq -c 'select(.type != "cost-state")' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
out=$(record)
check "record: no cost-state row" "unknown" "$(field 'tokens and cost' "$out")"
check "record: no cost-state row, named" "- note: the transcript holds no cost-state row, so its tokens and cost were not read" \
    "$(printf '%s\n' "$out" | grep '^- note: the transcript')"
# `claude stop` writes the row a moment after the stop, and the record waits
# for it (#86); one that never comes is named with the wait.
(sleep 2; cost 8.4512 '{"claude-sonnet-5": {"inputTokens": 5, "outputTokens": 600, "cacheReadInputTokens": 221000,
    "cacheCreationInputTokens": 27800000, "costUSD": 8.43},
    "claude-haiku-4-5-20251001": {"inputTokens": 10, "outputTokens": 90, "cacheReadInputTokens": 0,
    "cacheCreationInputTokens": 20000, "costUSD": 0.0212}}' >>"$cfg/projects/-work-project/$sid.jsonl") &
out=$( (export MP_RECORD_COST_WAIT=10; record) )
wait
check "record: a cost-state row written after the stop is read" \
    "claude-haiku-4-5-20251001 20k tokens \$0.02; claude-sonnet-5 28.0M tokens \$8.43; \$8.45 in all" \
    "$(field 'tokens and cost' "$out")"
jq -c 'select(.type != "cost-state")' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
out=$( (export MP_RECORD_COST_WAIT=1; record) )
check "record: no cost-state row after the wait, named" \
    "- note: the transcript holds no cost-state row after 1 s waiting for the one claude stop writes, so its tokens and cost were not read" \
    "$(printf '%s\n' "$out" | grep '^- note: the transcript')"

setup
command rm -rf "$cfg/jobs"
out=$(record)
check "record: no job, named" "- note: no job state for c2a368ee under \$CLAUDE_CONFIG_DIR/jobs, so the worker's model, launch, session, PRs and waits were not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no job state .*, so the worker')"
check "record: no job, shared actions still listed" "  - branch origin/56-topic ungranted: holds the worker's commits" \
    "$(printf '%s\n' "$out" | grep '^  - branch')"

# A settled run in the Capture step's order: the worker ends waiting on a
# push, the capture is sent with resume.sh's prompt and commits, push.sh
# pushes the work and the capture's commit in one round, and the record is
# taken after both.
settled="$work/settled"
git init -q -b main "$settled"
repo_git "$settled" commit -q --allow-empty -m start
git init -q --bare "$work/settled-remote.git"
repo_git "$settled" remote add origin "$work/settled-remote.git"
repo_git "$settled" push -q -u origin main 2>/dev/null
settled_start=$(git -C "$settled" rev-parse HEAD)
repo_git "$settled" commit -q --allow-empty -m "worker's commit"
repo_git "$settled" commit -q --allow-empty -m "capture's commit"
command rm -rf "$cfg/projects"
job
worker
jq -c 'select(.type != "assistant" or ((.message.content // []) | map(.name) | index("Skill") | not))
       | select(.subtype != "compact_boundary" and .subtype != "turn_duration")
       | select((.message.content | type) != "string" or (.message.content | test("/clear|yes, go on") | not))' \
    "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
# The build blocks on the push it waits on, and the capture blocks on it again.
{
    echo '{"at":"2026-09-29T06:01:30.000Z","state":"working","detail":"","text":""}'
    echo '{"at":"2026-09-29T06:14:25.000Z","state":"blocked","detail":"git push origin main (ungranted)","text":""}'
    echo '{"at":"2026-09-29T06:20:01.000Z","state":"working","detail":"","text":""}'
    echo '{"at":"2026-09-29T06:21:02.000Z","state":"blocked","detail":"git push origin main (ungranted)","text":""}'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
{
    command cat "$work/t"
    call 2026-09-29T06:14:20.000Z r4 claude-sonnet-5 1 100000 1000 50 \
        '[{"type":"text","text":"Waiting on: git push origin main"}]'
    jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:14:24.529Z", pendingBackgroundAgentCount: 0}'
    said 2026-09-29T06:20:00.000Z "$(printf '<command-message>mp-ported-skills:capturing</command-message>\n<command-name>/mp-ported-skills:capturing</command-name>')"
    call 2026-09-29T06:21:00.000Z r5 claude-sonnet-5 1 100000 1000 50 \
        '[{"type":"text","text":"Waiting on: git push origin main"}]'
    jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:21:01.000Z", pendingBackgroundAgentCount: 0}'
} >"$cfg/projects/-work-project/$sid.jsonl"
pushed=$(sh "$scripts/push.sh" --dir "$settled" --id c2a368ee --start "$settled_start" --no-sweep </dev/null 2>&1)
check "settled: one push of the work and the capture" \
    "pushed origin/main $(git -C "$settled" rev-parse --short "$settled_start")..$(git -C "$settled" rev-parse --short HEAD)" \
    "$(printf '%s\n' "$pushed" | grep '^pushed ')"
check "settled: one push round recorded" "1" \
    "$(grep -c . "$(git -C "$settled" rev-parse --path-format=absolute --git-path mp-supervise-pushed)")"
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$settled" --start "$settled_start" \
    --ticket 56 --supervisor "$sup" --now 2026-09-29T06:25:00Z </dev/null)
check "settled: the record counts the capture" "1 capture" "$(field 'captures and clears' "$out")"
# The capture follow-up is the supervisor's, not a message typed into the
# worker, and the build's push wait it answered is not a human's (#131).
check "settled: no wait on a human, no typed message" "none" "$(field 'human interventions' "$out")"
# The build turn ends on its push wait and takes the one cost-state row; the
# capture opens a second turn, which no row closes. The split is the same
# before #252, so this pins it through the shared turn rules.
check "settled: the record shows two turns and the one push" \
    "  - turn 1, /mattpocock-skills:implement: 2026-09-29T06:01:25Z to 2026-09-29T06:14:24Z (13 min), 5 API calls, 3 by the worker and 2 by its subagents, 443k tokens, \$8.45
  - turn 2, /mp-ported-skills:capturing: 2026-09-29T06:20:00Z to 2026-09-29T06:21:01Z (1 min), 1 API call, 1 by the worker and 0 by its subagents, 101k tokens, cost unknown
  - branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits" \
    "$(printf '%s\n' "$out" | grep '^  - ')"
check "settled: the outcome holds both commits" "2 commits after $(git -C "$settled" rev-parse --short "$settled_start"), ticket #56 CLOSED" \
    "$(field outcome "$out")"

# A zone-captured run (zone-capture.md): the supervisor sends the capture
# while the worker still builds, the capture ends waiting on a push, and the
# supervisor finishes the worker and launches a continuation, which reaches
# the push. Nobody is asked, so its push wait is the supervisor's (#131).
zoned="$work/zoned"
git init -q -b main "$zoned"
repo_git "$zoned" commit -q --allow-empty -m start
git init -q --bare "$work/zoned-remote.git"
repo_git "$zoned" remote add origin "$work/zoned-remote.git"
repo_git "$zoned" push -q -u origin main 2>/dev/null
zoned_start=$(git -C "$zoned" rev-parse HEAD)
repo_git "$zoned" commit -q --allow-empty -m "worker's commit"
# The capture prompt as zone-capture.md's step 2 sends it, read from the
# skill text, so a rewording there that record.sh no longer reads fails here.
zone_args=$(sed -n 's/.*--prompt "\/mp-ported-skills:capturing \(next: a fresh worker continues #N[^"]*\)".*/\1/p' \
    "$root/plugins/mp-ported-skills/skills/supervise/zone-capture.md" | sed 's/#N/#56/g')
check "zoned: zone-capture.md's capture prompt is found" "yes" "$([ -n "$zone_args" ] && echo yes || echo no)"
zone_prompt="<command-message>mp-ported-skills:capturing</command-message>
<command-name>/mp-ported-skills:capturing</command-name>
<command-args>$zone_args</command-args>"
zoned_run() { # <capture prompt> [build turn rows] -- the zone-captured worker's timeline and transcript
    {
        echo '{"at":"2026-09-29T06:01:30.000Z","state":"working","detail":"","text":""}'
        echo '{"at":"2026-09-29T06:21:02.000Z","state":"blocked","detail":"git push origin main (ungranted)","text":""}'
    } >"$cfg/jobs/c2a368ee/timeline.jsonl"
    {
        command cat "$work/t"
        [ $# -lt 2 ] || printf '%s\n' "$2"
        said 2026-09-29T06:20:00.000Z "$1"
        call 2026-09-29T06:21:00.000Z r5 claude-sonnet-5 1 100000 1000 50 \
            '[{"type":"text","text":"Waiting on: git push origin main"}]'
        jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:21:01.000Z", pendingBackgroundAgentCount: 0}'
    } >"$cfg/projects/-work-project/$sid.jsonl"
}
zoned_run "$zone_prompt"
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$zoned" --start "$zoned_start" \
    --ticket 56 --supervisor "$sup" --now 2026-09-29T06:25:00Z </dev/null)
check "zoned: the record counts the capture" "1 capture" "$(field 'captures and clears' "$out")"
check "zoned: the zone capture's push wait is not a human's" "none" "$(field 'human interventions' "$out")"
# A worker that pushed in its build turn had landed its work: the zone
# capture's push is its own commits, which Push on approval asks the
# maintainer about, so with no push after it the wait was a human's.
zoned_run "$zone_prompt" "$(jq -cn '{type: "user", timestamp: "2026-09-29T06:12:00.000Z", message: {role: "user",
    content: [{type: "tool_result", tool_use_id: "p1", content: "<output>"}]},
    toolUseResult: {stdout: "", gitOperation: {push: {branch: "main"}}}}')"
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$zoned" --start "$zoned_start" \
    --ticket 56 --supervisor "$sup" --now 2026-09-29T06:25:00Z </dev/null)
check "zoned: after the worker's own push, the capture's push wait is a human's" \
    "1 wait on a human (git push origin main (ungranted))" "$(field 'human interventions' "$out")"
# A capture with no continuation named is the Capture step's: its push wait,
# with no push after it, waited on the maintainer.
zoned_run '<command-message>mp-ported-skills:capturing</command-message>
<command-name>/mp-ported-skills:capturing</command-name>'
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id c2a368ee --dir "$zoned" --start "$zoned_start" \
    --ticket 56 --supervisor "$sup" --now 2026-09-29T06:25:00Z </dev/null)
check "zoned: a plain capture's unpushed push wait is a human's" \
    "1 wait on a human (git push origin main (ungranted))" "$(field 'human interventions' "$out")"

# --- recorded fixtures -----------------------------------------------------
# A live background job, cut down: tests/fixtures/jobs/1420c08b and its
# transcript, live-check-worker.jsonl.
command rm -rf "$cfg/jobs" "$cfg/projects"
mkdir -p "$cfg/jobs" "$cfg/projects/-work-project"
command cp -R "$root/tests/fixtures/jobs/1420c08b" "$cfg/jobs/"
command cp "$root/tests/fixtures/transcripts/live-check-worker.jsonl" \
    "$cfg/projects/-work-project/1420c08b-a2df-4dac-88a2-519854173c28.jsonl"
supervisor
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --id 1420c08b --dir "$repo" --start HEAD --ticket 56 \
    --supervisor "$sup" --now 2026-09-30T05:47:26Z </dev/null)
check "record: a recorded job" "## Supervised run of #56

- worker: 1420c08b, claude-sonnet-5
- launched: 2026-09-30T05:46:16Z
- turn ended: 2026-09-30T05:46:26Z, under a minute after launch
- reported: 2026-09-30T05:47:26Z, 1 min after the turn ended
- watch: unknown, no watch return recorded at or after the turn ended
- approval waits: none in this record; the review at the run's end gives its own wait on its review: line
- API calls: 2, 2 by the worker and 0 by its subagents
- tokens and cost: claude-sonnet-5 147k tokens \$0.31; \$0.31 in all
- turns:
  - turn 1, \"typed text\": 2026-09-30T05:46:18Z to 2026-09-30T05:46:26Z (under a minute), 2 API calls, 2 by the worker and 0 by its subagents, 147k tokens, \$0.31
- supervisor since launch: 0 API calls, 0 tokens, \$0.00
- supervisor context: 92k (61% of zone) at launch, 92k (61%) at report
- peak zone: 49%
- captures and clears: none
- supervisor answers: none
- human interventions: none
- shared actions: none
- outcome: no commits after $(git -C "$repo" rev-parse --short HEAD), ticket #56 CLOSED" "$out"

# A question the supervisor answered (answer.sh, #90) is listed with its
# answer, and its wait is not a human's. The block at 06:03 is followed
# first by the supervisor's answer; a second block at 06:09 by a typed one.
setup
jq -c 'if .timestamp == "2026-09-29T06:08:00.000Z" then .timestamp = "2026-09-29T06:10:30.000Z" else . end' \
    "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
{
    command cat "$work/t"
    said 2026-09-29T06:03:30.000Z '[supervisor answer to "Proceed with #56?"] Yes, proceed with #56 as the ticket and its latest Agent Brief describe. This is the routine answer.'
} >"$cfg/projects/-work-project/$sid.jsonl"
printf '%s\n' '{"at":"2026-09-29T06:09:30.000Z","state":"blocked","detail":"which flag name?","text":""}' \
    >>"$cfg/jobs/c2a368ee/timeline.jsonl"
out=$(record)
check "record: a supervisor answer" \
    "1 answer: Proceed with #56? -> Yes, proceed with #56 as the ticket and its latest Agent Brief describe." \
    "$(field 'supervisor answers' "$out")"
check "record: its wait is not a human's" "1 wait on a human (which flag name?), 1 message typed into the worker" \
    "$(field 'human interventions' "$out")"
check "record: a supervisor answer is not typed" "1 message typed into the worker" \
    "$(field 'human interventions' "$out" | sed 's/.*), //')"

# A wait with no prompt after it is still open, and a human's.
jq -c 'select((.message.content | type) != "string" or (.message.content | startswith("[supervisor") | not))' \
    "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
out=$(record)
check "record: no supervisor answer" "none" "$(field 'supervisor answers' "$out")"
check "record: both waits a human's" "2 waits on a human (approve Bash: git push; which flag name?), 1 message typed into the worker" \
    "$(field 'human interventions' "$out")"

# With the worker's transcript unread, its answers are unknown and every
# wait is counted as a human's.
command rm -rf "$cfg/projects/-work-project"
out=$(record)
check "record: no transcript, answers unknown" "unknown" "$(field 'supervisor answers' "$out")"
check "record: no transcript, waits a human's" "2 waits on a human (approve Bash: git push; which flag name?), unknown typed messages" \
    "$(field 'human interventions' "$out")"

# A block that follows a turn end whose last text ends on a statement is a
# finished report that quotes a decision, read by watch.sh as done, not a
# wait on a human (#114). One after a turn that ends on a question or on a
# Waiting on: line is, and so is one mid-turn, whatever its last text says:
# a permission prompt after "Now I'll push."
text() { # <time> <text> [tool_use json] -- an assistant row with that text
    jq -cn --arg t "$1" --arg x "$2" --argjson u "${3:-null}" \
        '{type: "assistant", timestamp: $t, message: {role: "assistant", content: ([{type: "text", text: $x}] + if $u then [$u] else [] end)}}'
}
ended() { # <time> -- a turn_duration row
    jq -cn --arg t "$1" '{type: "system", subtype: "turn_duration", timestamp: $t, pendingBackgroundAgentCount: 0}'
}
blocked() { # <time> <detail> -- a timeline row
    jq -cn --arg t "$1" --arg d "$2" '{at: $t, state: "blocked", detail: $d, text: ""}'
}
job
mkdir -p "$cfg/projects/-work-project"
{
    said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
    text 2026-09-29T06:02:00.000Z 'Committed on main.

Want me to push to `origin/main` now?'
    ended 2026-09-29T06:02:30.000Z
    said 2026-09-29T06:04:00.000Z 'yes'
    text 2026-09-29T06:05:00.000Z "Now I'll push." '{"type": "tool_use", "id": "b1", "name": "Bash", "input": {"command": "git push"}}'
    jq -cn '{type: "user", timestamp: "2026-09-29T06:06:00.000Z", message: {role: "user",
        content: [{type: "tool_result", tool_use_id: "b1", content: "denied"}]}}'
    text 2026-09-29T06:07:00.000Z 'Committed on main.

`Waiting on: git push origin main`'
    ended 2026-09-29T06:07:30.000Z
    said 2026-09-29T06:09:00.000Z '<command-message>mp-ported-skills:capturing</command-message>'
    text 2026-09-29T06:10:00.000Z 'Captured. Draft body for the unposted finding:

> Decide whether edit and delete need their own action or a refusal.

`/clear` is the right boundary.'
    ended 2026-09-29T06:10:30.000Z
} >"$cfg/projects/-work-project/$sid.jsonl"
{
    blocked 2026-09-29T06:03:00.000Z 'push now?'
    blocked 2026-09-29T06:05:30.000Z 'approve Bash: git push'
    blocked 2026-09-29T06:08:00.000Z 'commits ready'
    blocked 2026-09-29T06:11:00.000Z 'waiting on decision: edit and delete'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
out=$(record)
check "record: a block on a finished report is not a wait" \
    "3 waits on a human (push now?; approve Bash: git push; commits ready), 1 message typed into the worker" \
    "$(field 'human interventions' "$out")"

# A capture that ends on `Waiting on: gh issue comment 139`, whose comment
# post.sh then posted on the maintainer's approval in the supervisor's
# session, with no prompt to the worker between: its wait is not a human's,
# and the record names the post as the supervisor's (#144). post.sh's
# record line, `ID <time> <action> <url>`, is written here directly, at a
# fixed time.
{
    command cat "$cfg/projects/-work-project/$sid.jsonl"
    said 2026-09-29T06:12:00.000Z '<command-message>mp-ported-skills:capturing</command-message>'
    text 2026-09-29T06:13:00.000Z 'One finding for #139, not posted: no grant covers it.

Waiting on: gh issue comment 139'
    ended 2026-09-29T06:13:30.000Z
} >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
blocked 2026-09-29T06:14:00.000Z 'gh issue comment 139 (ungranted); awaiting maintainer' >>"$cfg/jobs/c2a368ee/timeline.jsonl"
posted=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-supervise-posted)
waits4="4 waits on a human (push now?; approve Bash: git push; commits ready; gh issue comment 139 (ungranted); awaiting maintainer), 1 message typed into the worker"
out=$(record)
check "posted: before the post, the wait is a human's" "$waits4" "$(field 'human interventions' "$out")"
printf '%s\n' "c2a368ee 2026-09-29T06:15:00Z issue-comment https://github.com/o/r/issues/139#issuecomment-1" >"$posted"
out=$(record)
check "posted: the supervisor's post on approval is not a wait" \
    "3 waits on a human (push now?; approve Bash: git push; commits ready), 1 message typed into the worker" \
    "$(field 'human interventions' "$out")"
check "posted: the record names the post as the supervisor's" \
    "  - issue-comment posted by the supervisor on the maintainer's approval: https://github.com/o/r/issues/139#issuecomment-1" \
    "$(printf '%s\n' "$out" | grep '^  - issue-')"
# post.sh writes it with --dir the Project folder; a worktree cwd reads it
# there, for the wait and for actions.sh's line (#211).
git -C "$repo" worktree add -q --detach "$work/posted-wt" "$start" 2>/dev/null
out=$(record --dir "$work/posted-wt" --project "$repo")
check "posted: read in the Project folder for a worktree cwd" \
    "3 waits on a human (push now?; approve Bash: git push; commits ready), 1 message typed into the worker" \
    "$(field 'human interventions' "$out")"
check "posted: actions.sh reads it in the Project folder for a worktree cwd" \
    "  - issue-comment posted by the supervisor on the maintainer's approval: https://github.com/o/r/issues/139#issuecomment-1" \
    "$(printf '%s\n' "$out" | grep '^  - issue-')"
git -C "$repo" worktree remove --force "$work/posted-wt"
printf '%s\n' "0ther000 2026-09-29T06:15:00Z issue-comment https://github.com/o/r/issues/139#issuecomment-1" >"$posted"
check "posted: another worker's post leaves the wait a human's" "$waits4" "$(field 'human interventions' "$(record)")"
printf '%s\n' "c2a368ee garbage issue-comment https://github.com/o/r/issues/139#issuecomment-1" >"$posted"
check "posted: a line with no time is skipped" "$waits4" "$(field 'human interventions' "$(record)")"
printf '%s\n' "c2a368ee 2026-09-29T06:13:45Z issue-comment https://github.com/o/r/issues/139#issuecomment-1" >"$posted"
check "posted: a post before the block leaves it a human's" "$waits4" "$(field 'human interventions' "$(record)")"
# The same wait answered by a push push.sh made on the maintainer's approval,
# with no prompt to the worker between, is not a human's either (#156).
# push.sh's record line, `ID <upstream> <up> <head> <time>`, is written here
# directly, at a fixed time; a line from before push.sh wrote a time is read
# as no push.
command rm -f "$posted"
pushed=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-supervise-pushed)
printf '%s\n' "c2a368ee origin/main $start $start 2026-09-29T06:15:00Z" >"$pushed"
check "pushed: the supervisor's push on approval is not a wait" \
    "3 waits on a human (push now?; approve Bash: git push; commits ready), 1 message typed into the worker" \
    "$(field 'human interventions' "$(record)")"
# push.sh writes it with --dir the Project folder; a worker cwd in a linked
# worktree, which has a git folder of its own, still reads it there (#211).
git -C "$repo" worktree add -q --detach "$work/pushed-wt" "$start" 2>/dev/null
check "pushed: read in the Project folder for a worktree cwd" \
    "3 waits on a human (push now?; approve Bash: git push; commits ready), 1 message typed into the worker" \
    "$(field 'human interventions' "$(record --dir "$work/pushed-wt" --project "$repo")")"
git -C "$repo" worktree remove --force "$work/pushed-wt"
printf '%s\n' "0ther000 origin/main $start $start 2026-09-29T06:15:00Z" >"$pushed"
check "pushed: another worker's push leaves the wait a human's" "$waits4" "$(field 'human interventions' "$(record)")"
printf '%s\n' "pre-launch origin/main $start $start 2026-09-29T06:15:00Z" >"$pushed"
check "pushed: a pre-launch push leaves the wait a human's" "$waits4" "$(field 'human interventions' "$(record)")"
printf '%s\n' "c2a368ee origin/main $start $start" >"$pushed"
check "pushed: a line with no time is skipped" "$waits4" "$(field 'human interventions' "$(record)")"
printf '%s\n' "c2a368ee origin/main $start $start 2026-09-29T06:13:45Z" >"$pushed"
check "pushed: a push before the block leaves it a human's" "$waits4" "$(field 'human interventions' "$(record)")"
printf '%s\n' "c2a368ee origin/main $start $start 2026-09-29T06:15:00Z" >"$pushed"
command cp "$cfg/projects/-work-project/$sid.jsonl" "$work/t.bak"
said 2026-09-29T06:14:30.000Z 'push it yourself' >>"$cfg/projects/-work-project/$sid.jsonl"
check "pushed: a prompt to the worker before the push leaves it a human's" \
    "4 waits on a human (push now?; approve Bash: git push; commits ready; gh issue comment 139 (ungranted); awaiting maintainer), 2 messages typed into the worker" \
    "$(field 'human interventions' "$(record)")"
command mv "$work/t.bak" "$cfg/projects/-work-project/$sid.jsonl"
command rm -f "$pushed"
printf '%s\n' "c2a368ee 2026-09-29T06:15:00Z issue-comment https://github.com/o/r/issues/139#issuecomment-1" >"$posted"
said 2026-09-29T06:14:30.000Z 'post it yourself' >>"$cfg/projects/-work-project/$sid.jsonl"
check "posted: a prompt to the worker before the post leaves it a human's" \
    "4 waits on a human (push now?; approve Bash: git push; commits ready; gh issue comment 139 (ungranted); awaiting maintainer), 2 messages typed into the worker" \
    "$(field 'human interventions' "$(record)")"
command rm -f "$posted"
# A block on a turn that ended with the worker's own review agents still
# running, which their reports then restarted with no prompt, is no wait on
# a human; the real block that follows is (#138, shaped like #132's run).
# The same block answered by a typed prompt is a human's.
job
{
    said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
    text 2026-09-29T06:02:00.000Z 'Awaiting 2 review agents (standards + spec).'
    jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:02:30.000Z", pendingBackgroundAgentCount: 2}'
} >"$work/pending-head"
{
    jq -cn '{type: "user", timestamp: "2026-09-29T06:05:00.000Z", origin: {kind: "task-notification"},
        message: {role: "user", content: "<task-notification>\n<task-id>a1</task-id>\n</task-notification>"}}'
    text 2026-09-29T06:10:00.000Z 'Committed on main.

Waiting on: gh issue edit 56 --add-label ready-for-human'
    ended 2026-09-29T06:10:30.000Z
} >"$work/pending-tail"
command cat "$work/pending-head" "$work/pending-tail" >"$cfg/projects/-work-project/$sid.jsonl"
{
    blocked 2026-09-29T06:02:31.000Z 'awaiting spec review before proceeding'
    blocked 2026-09-29T06:10:31.000Z 'awaiting label change + comment'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
check "pending agents: a block their reports end is not a wait" \
    "1 wait on a human (awaiting label change + comment)" \
    "$(field 'human interventions' "$(record)")"
{
    command cat "$work/pending-head"
    said 2026-09-29T06:04:00.000Z 'go on'
    command cat "$work/pending-tail"
} >"$cfg/projects/-work-project/$sid.jsonl"
check "pending agents: a block answered by a typed prompt is a wait" \
    "2 waits on a human (awaiting spec review before proceeding; awaiting label change + comment), 1 message typed into the worker" \
    "$(field 'human interventions' "$(record)")"
# A typed prompt stamped the same second as an agent's report is still a
# prompt: asked tests each row's origin, not its timestamp (#315).
{
    command cat "$work/pending-head"
    head -n 1 "$work/pending-tail"
    said 2026-09-29T06:05:00.000Z 'go on'
    tail -n +2 "$work/pending-tail"
} >"$cfg/projects/-work-project/$sid.jsonl"
check "pending agents: a typed prompt sharing an agent report's time is a wait" \
    "2 waits on a human (awaiting spec review before proceeding; awaiting label change + comment), 1 message typed into the worker" \
    "$(field 'human interventions' "$(record)")"
{
    command cat "$work/pending-head"
    said 2026-09-29T06:04:00.000Z '<command-name>/mattpocock-skills:code-review</command-name>'
    command cat "$work/pending-tail"
} >"$cfg/projects/-work-project/$sid.jsonl"
check "pending agents: a block answered by a typed slash command is a wait" \
    "2 waits on a human (awaiting spec review before proceeding; awaiting label change + comment)" \
    "$(field 'human interventions' "$(record)")"
# An agent's report written before the block's timeline entry is no prompt.
command cat "$work/pending-head" "$work/pending-tail" >"$cfg/projects/-work-project/$sid.jsonl"
{
    blocked 2026-09-29T06:05:01.000Z 'awaiting spec review before proceeding'
    blocked 2026-09-29T06:10:31.000Z 'awaiting label change + comment'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
check "pending agents: a block stamped after an agent's report is not a wait" \
    "1 wait on a human (awaiting label change + comment)" \
    "$(field 'human interventions' "$(record)")"
command cat "$work/pending-head" >"$cfg/projects/-work-project/$sid.jsonl"
check "pending agents: a block the worker has not gone on from is a wait" \
    "2 waits on a human (awaiting spec review before proceeding; awaiting label change + comment)" \
    "$(field 'human interventions' "$(record)")"

# Waits the timeline has no row for, read from the transcript (#86), in the
# shapes the #58 run's worker (39af1911) wrote. It asked an AskUserQuestion
# before the job's timeline had any row, and the answer typed through
# `claude attach` came back as a tool_result, with the answers in the row's
# toolUseResult.
ask() { # <time> <id> <header> <question> -- an AskUserQuestion call
    jq -cn --arg t "$1" --arg id "$2" --arg h "$3" --arg q "$4" \
        '{type: "assistant", timestamp: $t, requestId: "q-\($id)", message: {role: "assistant", content: [
            {type: "tool_use", id: $id, name: "AskUserQuestion", input: {questions: [{question: $q, header: $h,
                options: [{label: "Yes", description: "Go on."}, {label: "No", description: "Stop."}],
                multiSelect: false}]}}]}}'
}
answered() { # <time> <id> <question> <answer> -- its answer, typed through claude attach
    jq -cn --arg t "$1" --arg id "$2" --arg q "$3" --arg a "$4" \
        '{type: "user", timestamp: $t, message: {role: "user", content: [{type: "tool_result", tool_use_id: $id,
            content: "Your questions have been answered: \"\($q)\"=\"\($a)\". You can now continue with the user'"'"'s answers in mind."}]},
          toolUseResult: {questions: [{question: $q}], answers: {($q): $a}, annotations: {}}}'
}
working() { # <time> -- a timeline row
    jq -cn --arg t "$1" '{at: $t, state: "working", detail: "Reading ticket #56", text: ""}'
}
job
{
    said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
    ask 2026-09-29T06:01:40.000Z q1 'Next step' 'Proceed with #56?'
    answered 2026-09-29T06:03:31.000Z q1 'Proceed with #56?' 'Yes'
    text 2026-09-29T06:10:00.000Z 'Committed on main.

Waiting on: git push origin main'
    ended 2026-09-29T06:10:30.000Z
} >"$cfg/projects/-work-project/$sid.jsonl"
command cp "$cfg/projects/-work-project/$sid.jsonl" "$work/asked"
# The block is stamped a moment before the turn end, as #58's was.
{
    working 2026-09-29T06:03:35.000Z
    blocked 2026-09-29T06:10:29.963Z '3 commits ready; awaiting push go-ahead'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
out=$(record)
check "transcript waits: a question asked before the timeline is a wait, its answer an intervention" \
    "2 waits on a human (AskUserQuestion: Next step; 3 commits ready; awaiting push go-ahead), 1 question answered in the worker" \
    "$(field 'human interventions' "$out")"
# A question the timeline did record a block for is counted once.
{
    working 2026-09-29T06:01:30.000Z
    blocked 2026-09-29T06:01:41.000Z 'proceed with #56?'
    blocked 2026-09-29T06:10:29.963Z '3 commits ready; awaiting push go-ahead'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
check "transcript waits: a question with a block is one wait" \
    "2 waits on a human (proceed with #56?; 3 commits ready; awaiting push go-ahead), 1 question answered in the worker" \
    "$(field 'human interventions' "$(record)")"
# A question the supervisor answered (answer.sh, #90) comes back as a plain
# prompt, not as an answered tool_result: neither a human's wait nor answer.
{
    said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
    ask 2026-09-29T06:01:40.000Z q1 'Next step' 'Proceed with #56?'
    jq -cn '{type: "user", timestamp: "2026-09-29T06:03:30.000Z", message: {role: "user", content: [{type: "tool_result",
        tool_use_id: "q1", is_error: true, content: "[Request interrupted by user for tool use]"}]}}'
    said 2026-09-29T06:03:31.000Z '[supervisor answer to "Proceed with #56?"] Yes, proceed with #56.'
} >"$cfg/projects/-work-project/$sid.jsonl"
{
    working 2026-09-29T06:01:30.000Z
    blocked 2026-09-29T06:01:41.000Z 'Proceed with #56?'
} >"$cfg/jobs/c2a368ee/timeline.jsonl"
check "transcript waits: a question the supervisor answered is not a human's" "none" \
    "$(field 'human interventions' "$(record)")"
# A turn that ends on `Waiting on:` with no block after it is a wait, as in
# #155's run, where the capture's last row was `working`; a push.sh push on
# the maintainer's approval clears it (#156), and its wait is reported apart.
command cp "$work/asked" "$cfg/projects/-work-project/$sid.jsonl"
working 2026-09-29T06:10:31.000Z >"$cfg/jobs/c2a368ee/timeline.jsonl"
out=$(record --now 2026-09-29T06:41:00Z)
check "transcript waits: a Waiting on: line with no block is a wait" \
    "2 waits on a human (AskUserQuestion: Next step; Waiting on: git push origin main), 1 question answered in the worker" \
    "$(field 'human interventions' "$out")"
check "approval waits: none points at the review" "none in this record; the review at the run's end gives its own wait on its review: line" "$(field 'approval waits' "$out")"
pushed=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-supervise-pushed)
printf '%s\n' "c2a368ee origin/main $start $start 2026-09-29T06:40:00Z" >"$pushed"
out=$(record --now 2026-09-29T06:41:00Z)
check "transcript waits: a push on approval clears it" \
    "1 wait on a human (AskUserQuestion: Next step), 1 question answered in the worker" \
    "$(field 'human interventions' "$out")"
check "approval waits: from the turn end to the push" "30 min before the push on approval at 2026-09-29T06:40:00Z" \
    "$(field 'approval waits' "$out")"
check "approval waits: the report's latency after it" \
    "2026-09-29T06:41:00Z, 31 min after the turn ended, 1 min after the last approval" \
    "$(field reported "$out")"
posted=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-supervise-posted)
printf '%s\n' "c2a368ee 2026-09-29T06:20:00Z issue-comment https://github.com/o/r/issues/139#issuecomment-1" >"$posted"
check "approval waits: a post and a push, in time order" \
    "10 min before the post on approval at 2026-09-29T06:20:00Z; 30 min before the push on approval at 2026-09-29T06:40:00Z" \
    "$(field 'approval waits' "$(record --now 2026-09-29T06:41:00Z)")"
# A close close.sh made under the issue-close grant, after the push, asked
# nobody: it is no approval wait, nor the last approval the report counts
# from (#276). One the maintainer approved (--approved) is named as a close
# on approval, and a link post.sh made as a link on approval.
printf '%s\n' "c2a368ee 2026-09-29T06:40:30Z issue-close https://github.com/o/r/issues/56 project" >"$posted"
out=$(record --now 2026-09-29T06:41:00Z)
check "approval waits: a granted close after the push is no post" \
    "30 min before the push on approval at 2026-09-29T06:40:00Z" "$(field 'approval waits' "$out")"
check "approval waits: a granted close is not the last approval" \
    "2026-09-29T06:41:00Z, 31 min after the turn ended, 1 min after the last approval" "$(field reported "$out")"
check "approval waits: a granted close changes no wait" \
    "1 wait on a human (AskUserQuestion: Next step), 1 question answered in the worker" \
    "$(field 'human interventions' "$out")"
printf '%s\n' "c2a368ee 2026-09-29T06:41:00Z issue-close https://github.com/o/r/issues/56 project approved" >"$posted"
check "approval waits: an approved close is a close on approval" \
    "30 min before the push on approval at 2026-09-29T06:40:00Z; 31 min before the close on approval at 2026-09-29T06:41:00Z" \
    "$(field 'approval waits' "$(record --now 2026-09-29T06:42:00Z)")"
printf '%s\n' "c2a368ee 2026-09-29T06:41:00Z issue-close https://github.com/o/r/issues/56 approved" >"$posted"
check "approval waits: an approved close after a Distribution push" \
    "30 min before the push on approval at 2026-09-29T06:40:00Z; 31 min before the close on approval at 2026-09-29T06:41:00Z" \
    "$(field 'approval waits' "$(record --now 2026-09-29T06:42:00Z)")"
printf '%s\n' "c2a368ee 2026-09-29T06:41:00Z sub-issue https://github.com/o/r/issues/60" \
    "c2a368ee 2026-09-29T06:41:00Z issue-create https://github.com/o/r/issues/60" >"$posted"
check "approval waits: a link is a link on approval, a new ticket a post" \
    "30 min before the push on approval at 2026-09-29T06:40:00Z; 31 min before the link on approval at 2026-09-29T06:41:00Z; 31 min before the post on approval at 2026-09-29T06:41:00Z" \
    "$(field 'approval waits' "$(record --now 2026-09-29T06:42:00Z)")"
command rm -f "$posted"
# A push under the checked-push grant went with no question (#188): it
# clears the wait as the supervisor's, and is named as a checked push.
printf 'c2a368ee origin/main %s %s 2026-09-29T06:40:00Z checked-push\tcheckedpush\tok tree: clean\n' "$start" "$start" |
    sed 's/checkedpush/checked-push: code-only/' >"$pushed"
out=$(record --now 2026-09-29T06:41:00Z)
check "checked push: clears the wait" \
    "1 wait on a human (AskUserQuestion: Next step), 1 question answered in the worker" \
    "$(field 'human interventions' "$out")"
check "checked push: named as one" "30 min before the checked push at 2026-09-29T06:40:00Z" \
    "$(field 'approval waits' "$out")"
printf '%s\n' "c2a368ee origin/main $start $start 2026-09-29T06:40:00Z" >"$pushed"
# A turn end with background agents pending is not the turn end it waits from.
jq -cn '{type: "system", subtype: "turn_duration", timestamp: "2026-09-29T06:30:00.000Z", pendingBackgroundAgentCount: 1}' \
    >>"$cfg/projects/-work-project/$sid.jsonl"
check "approval waits: a turn end with agents pending is passed over" \
    "30 min before the push on approval at 2026-09-29T06:40:00Z" \
    "$(field 'approval waits' "$(record --now 2026-09-29T06:41:00Z)")"
command rm -f "$pushed"
# A hand-run session's answered question is the person's answer too.
answered_hand=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$sid" --dir "$repo" --start "$start" \
    --ticket 56 </dev/null)
check "transcript waits: a hand run's answered question" "1 question answered in the session" \
    "$(field 'human interventions' "$answered_hand")"
command rm -rf "$cfg/projects/-work-project"
# watch.sh confirms a block with the same `asks`; the two copies match.
asks_in() { sed -n 's/^.*\(def asks: .*;\).*$/\1/p' "$scripts/$1"; }
check "record: asks is watch.sh's" "$(asks_in watch.sh)" "$(asks_in record.sh)"

# A hand-run /implement, cut down from a live interactive session with two
# subagents: hand-run.jsonl and hand-run/subagents/.
hand=0f3c2b1a-0000-4000-8000-000000000002
command rm -rf "$cfg/jobs" "$cfg/projects"
mkdir -p "$cfg/projects/-work-project"
command cp "$root/tests/fixtures/transcripts/hand-run.jsonl" "$cfg/projects/-work-project/$hand.jsonl"
command cp -R "$root/tests/fixtures/transcripts/hand-run" "$cfg/projects/-work-project/$hand"
out=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null)
check "record: a hand run leaves out the job fields" "## Hand run of #56

- session: $hand, claude-opus-5-5
- started: 2026-09-25T20:07:49Z
- turn ended: 2026-09-25T20:52:06Z, 44 min after the start
- API calls: 55, 44 by the session and 11 by its subagents
- tokens and cost: claude-haiku-4-5-20251001 904 tokens \$0.00; claude-opus-5-5 4.2M tokens \$2.19; \$2.19 in all
- turns:
  - turn 1, /mp-ported-skills:next: 2026-09-25T20:07:54Z to 2026-09-25T20:08:03Z (under a minute), 2 API calls, 2 by the session and 0 by its subagents, 98k tokens, cost unknown
  - turn 2, /mattpocock-skills:implement: 2026-09-25T20:08:34Z to 2026-09-25T20:13:30Z (5 min), 28 API calls, 17 by the session and 11 by its subagents, 1.4M tokens, cost unknown
  - turn 3, \"typed text\": 2026-09-25T20:20:34Z to 2026-09-25T20:21:08Z (under a minute), 5 API calls, 5 by the session and 0 by its subagents, 348k tokens, cost unknown
  - turn 4, \"typed text\": 2026-09-25T20:31:28Z to 2026-09-25T20:31:44Z (under a minute), 4 API calls, 4 by the session and 0 by its subagents, 289k tokens, cost unknown
  - turn 5, \"typed text\": 2026-09-25T20:32:01Z to 2026-09-25T20:32:04Z (under a minute), 1 API call, 1 by the session and 0 by its subagents, 79k tokens, cost unknown
  - turn 6, /mp-ported-skills:install-statusline: 2026-09-25T20:32:16Z to 2026-09-25T20:32:39Z (under a minute), 5 API calls, 5 by the session and 0 by its subagents, 404k tokens, cost unknown
  - turn 7, \"typed text\": 2026-09-25T20:33:03Z to 2026-09-25T20:33:44Z (under a minute), 6 API calls, 6 by the session and 0 by its subagents, 519k tokens, cost unknown
  - turn 8, \"typed text\": 2026-09-25T20:51:37Z to 2026-09-25T20:52:06Z (under a minute), 4 API calls, 4 by the session and 0 by its subagents, 364k tokens, \$2.19 for turns 1 to 8
- peak zone: 61%
- captures and clears: 1 capture, 1 clear
- human interventions: 5 messages typed into the session
- outcome: 2 commits after $short, ticket #56 CLOSED
- note: no cost-state row closes turns 1, 2, 3, 4, 5, 6 and 7, so their costs were not read; turn 8's cost covers turns 1 to 8" "$out"

# The peak matches glance's reading of the same call: the status line
# records input plus cache read and written as the zone's tokens.
peak=$(jq -s '[.[] | select(.type == "assistant") | .message.usage
        | .input_tokens + .cache_read_input_tokens + .cache_creation_input_tokens] | max' \
    "$root/tests/fixtures/transcripts/hand-run.jsonl")
mkdir -p "$work/ctx"
printf '{"session_id":"%s","project_dir":"%s","tokens":%s,"remaining_pct":50,"updated":"2026-09-25T20:52:06Z"}\n' \
    "$hand" "$repo" "$peak" >"$work/ctx/claude-$hand-zone.json"
glance=$( (export WORKSTREAM_KIT_CONTEXT_DIR="$work/ctx"
    sh "$root/plugins/mp-ported-skills/skills/glance/scripts/glance.sh" "$repo" "$hand" </dev/null) )
check "record: the peak matches glance" "$glance" "$(field 'peak zone' "$out") of zone"
glance=$( (export WORKSTREAM_KIT_CONTEXT_DIR="$work/ctx" MP_SMART_ZONE_K=40
    sh "$root/plugins/mp-ported-skills/skills/glance/scripts/glance.sh" "$repo" "$hand" </dev/null) )
check "record: the peak matches glance for another zone" "$glance" \
    "$(field 'peak zone' "$( (export MP_SMART_ZONE_K=40; PATH="$work/bin:$PATH" sh "$scripts/record.sh" \
        --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null) )" | sed 's/,.*//') of zone"

# A prompt typed through claude attach while the session is mid-turn writes
# no user row: two queue-operation rows and a queued_command attachment whose
# origin is the human (#275). A background agent's report that arrives
# mid-turn writes the same attachment with origin task-notification.
absorbed() { # <origin kind> <prompt> -- hand-run.jsonl with that prompt absorbed mid turn 3
    jq -c --arg k "$1" --arg p "$2" '
        ., (select(.timestamp == "2026-09-25T20:20:44.098Z")
            | {type: "queue-operation", operation: "enqueue", timestamp: "2026-09-25T20:20:45.000Z", content: $p},
              {type: "queue-operation", operation: "remove", reason: "absorbed_mid_turn", timestamp: "2026-09-25T20:20:46.000Z"},
              {type: "attachment", timestamp: "2026-09-25T20:20:46.100Z",
               attachment: {type: "queued_command", prompt: $p, commandMode: "prompt", origin: {kind: $k}}})' \
        "$root/tests/fixtures/transcripts/hand-run.jsonl" >"$cfg/projects/-work-project/$hand.jsonl"
}
turns_of() { printf '%s\n' "$1" | sed -n '/^  - turn /p'; }
absorbed human "carry on"
mid=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null)
check "absorbed: a prompt typed mid-turn is typed" "6 messages typed into the session" \
    "$(field 'human interventions' "$mid")"
check "absorbed: it opens no turn" "$(turns_of "$out")" "$(turns_of "$mid")"
# Plain text, so the origin, not a leading `<`, is what keeps it out.
absorbed task-notification "agent a1 finished"
mid=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null)
check "absorbed: an agent's report mid-turn is not typed" "5 messages typed into the session" \
    "$(field 'human interventions' "$mid")"
check "absorbed: an agent's report opens no turn" "$(turns_of "$out")" "$(turns_of "$mid")"

# Turn 4's prompt (20:31:28) given other content (#252): a pasted image beside
# its text is still a prompt, labelled by its text; a text block left empty
# is none, and its calls join the turn before it.
prompt_content() { # <content json> -- hand-run.jsonl with turn 4's prompt holding that content
    jq -c --argjson c "$1" 'if .timestamp == "2026-09-25T20:31:28.917Z" and .type == "user"
        then .message.content = $c else . end' \
        "$root/tests/fixtures/transcripts/hand-run.jsonl" >"$cfg/projects/-work-project/$hand.jsonl"
}
prompt_content '[{"type":"text","text":"with an image"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBORw0KGgo="}}]'
mixed=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null)
check "mixed prompt: text beside an image opens a turn labelled by its text" \
    "$(turns_of "$out" | sed 's/^  - turn 4, "typed text"/  - turn 4, "with an image"/')" "$(turns_of "$mixed")"
check "mixed prompt: it is typed" "5 messages typed into the session" "$(field 'human interventions' "$mixed")"
# Text beside a tool result is the harness answering a call, not a prompt;
# this passes on the code before #252 too, and pins that reading.
prompt_content '[{"type":"tool_result","tool_use_id":"t1","content":"ok"},{"type":"text","text":"with a result"}]'
mixed=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null)
check "tool result prompt: text beside a tool result opens no turn" "7" "$(turns_of "$mixed" | grep -c .)"
prompt_content '[{"type":"text","text":""}]'
mixed=$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null)
check "empty prompt: opens no turn" "7" "$(turns_of "$mixed" | grep -c .)"
check "empty prompt: its calls join the turn before it" \
    '  - turn 3, "typed text": 2026-09-25T20:20:34Z to 2026-09-25T20:31:44Z (11 min), 9 API calls, 9 by the session and 0 by its subagents, 637k tokens, cost unknown' \
    "$(turns_of "$mixed" | sed -n 3p)"
command cp "$root/tests/fixtures/transcripts/hand-run.jsonl" "$cfg/projects/-work-project/$hand.jsonl"

sh "$scripts/record.sh" --id c2a368ee --session "$hand" --dir "$repo" --start "$start" --ticket 56 </dev/null >/dev/null 2>&1
check "record: --id and --session are exclusive" "1" "$?"

# actions.sh failing makes the field unknown, never a list of its errors.
setup
mkdir -p "$work/scripts"
command cp "$scripts/record.sh" "$scripts/park.sh" "$scripts/own-repo.sh" "$scripts/transcript.sh" "$scripts/records.sh" "$scripts/findings-match.sh" "$scripts/tracker.sh" "$scripts/ticket.sh" "$scripts/marker.sh" "$scripts/worktree.sh" "$scripts/github.sh" "$scripts/public-paths.sh" "$work/scripts/"
printf '#!/bin/sh\necho "branch origin/x ungranted: partial"\necho "Error: the shared-action hook is missing" >&2\nexit 1\n' \
    >"$work/scripts/actions.sh"
out=$(PATH="$work/bin:$PATH" sh "$work/scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" --ticket 56 \
    --supervisor "$sup" --now 2026-09-29T06:15:24Z </dev/null)
check "record: actions.sh failed, unknown" "unknown" "$(field 'shared actions' "$out")"
check "record: actions.sh failed, named" "- note: actions.sh failed, so the shared actions were not read: Error: the shared-action hook is missing" \
    "$(printf '%s\n' "$out" | grep '^- note: actions')"
# Its stderr is never an action.
printf '#!/bin/sh\necho "warning: noise" >&2\necho none\n' >"$work/scripts/actions.sh"
out=$(PATH="$work/bin:$PATH" sh "$work/scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" --ticket 56 \
    --supervisor "$sup" --now 2026-09-29T06:15:24Z </dev/null 2>/dev/null)
check "record: actions.sh stderr is not an action" "none" "$(field 'shared actions' "$out")"

# A parked worker's record lists its question and its branch parked-N, from
# the turn that ended on the Parked: line, not the capture after it (#158).
setup
check "record: no park, no parked field" "" "$(record | grep '^- parked')"
{
    said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
    text 2026-09-29T06:05:00.000Z 'Posted the question on #56; the work is on parked-56.

`Parked: should the record name the branch?`'
    ended 2026-09-29T06:05:30.000Z
    said 2026-09-29T06:09:00.000Z '<command-message>mp-ported-skills:capturing</command-message>'
    text 2026-09-29T06:10:00.000Z 'Captured.'
    ended 2026-09-29T06:10:30.000Z
} >"$cfg/projects/-work-project/$sid.jsonl"
out=$(record)
check "record: a parked worker with no branch says so" '"should the record name the branch?", no branch parked-56' \
    "$(field parked "$out")"
repo_git "$repo" branch parked-56
out=$(record)
check "record: a parked worker lists its question and branch" \
    "\"should the record name the branch?\", work on branch parked-56, 2 commits after $(git -C "$repo" rev-parse --short "$start")" \
    "$(field parked "$out")"
check "record: the parked field follows the outcome" "parked" \
    "$(printf '%s\n' "$out" | grep '^- ' | grep -v '^- note: ' | tail -n 1 | sed 's/^- \([a-z]*\):.*/\1/')"
# A parked-56 branch left by an earlier run is no park of this one.
{
    said 2026-09-29T06:01:25.000Z '<command-message>mattpocock-skills:implement</command-message>'
    text 2026-09-29T06:05:00.000Z 'Done.'
    ended 2026-09-29T06:05:30.000Z
} >"$cfg/projects/-work-project/$sid.jsonl"
check "record: a parked-N branch alone adds no parked field" "" "$(record | grep '^- parked')"
repo_git "$repo" branch -D parked-56 >/dev/null

# A Project with a Distribution repo (#216): the worker commits there, so
# the outcome counts that repo's commits after --dist-start as well, each
# repo's count after its own start.
dremote="$work/dproject.git"
dproj="$work/dproject"
dist="$work/dist"
git init -q --bare "$dremote"
git init -q -b main "$dproj"
mkdir -p "$dproj/docs/agents"
echo ../dist >"$dproj/docs/agents/distribution-repo.md"
repo_git "$dproj" add docs
repo_git "$dproj" commit -q -m start
repo_git "$dproj" remote add origin "$dremote"
repo_git "$dproj" push -q -u origin main 2>/dev/null
pstart=$(git -C "$dproj" rev-parse HEAD)
pshort=$(git -C "$dproj" rev-parse --short "$pstart")
git init -q -b main "$dist"
repo_git "$dist" commit -q --allow-empty -m start
dstart=$(git -C "$dist" rev-parse HEAD)
dshort=$(git -C "$dist" rev-parse --short "$dstart")
repo_git "$dist" commit -q --allow-empty -m "worker's first commit"
repo_git "$dist" commit -q --allow-empty -m "worker's second commit"
setup
drecord() { record --dir "$dproj" --start "$pstart" "$@"; }
out=$(drecord --dist-start "$dstart")
check "dist: commits only in the Distribution repo" \
    "no commits after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$out")"
check "dist: no note when both repos are counted" "" "$(printf '%s\n' "$out" | grep '^- note: .*Distribution')"
check "dist: --dist-start reaches actions.sh (#166)" "" "$(printf '%s\n' "$out" | grep 'branches of Distribution repo')"
repo_git "$dproj" commit -q --allow-empty -m "worker's project commit"
check "dist: commits in both repos" \
    "1 commit after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$(drecord --dist-start "$dstart")")"
# A worker in a worktree of the Project: --project names the Project folder.
git -C "$dproj" worktree add -q "$work/dproject-wt" 2>/dev/null
check "dist: a worktree checkout with --project" \
    "1 commit after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$(drecord --dir "$work/dproject-wt" --project "$dproj" --dist-start "$dstart")")"
check "dist: a worktree checkout without --project" \
    "1 commit after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$(drecord --dir "$work/dproject-wt" --dist-start "$dstart")")"
# The launch record names a copy of the repo with one more commit, while
# origin still names $dist: from the worktree, the launch's repo is counted,
# as from the Project folder (#287).
command cp -R "$dist" "$work/dist-launched"
repo_git "$work/dist-launched" commit -q --allow-empty -m "worker's third commit"
launched=$(CDPATH= cd -- "$work/dist-launched" && pwd -P)
lrecord=$(git -C "$dproj" rev-parse --path-format=absolute --git-common-dir)/mp-supervise-launch-c2a368ee
printf 'distribution %s\n' "$launched" >"$lrecord"
check "dist: a worktree checkout counts the launch record's repo" \
    "1 commit after $pshort in the Project repo, 3 commits after $dshort in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$(drecord --dir "$work/dproject-wt" --dist-start "$dstart")")"
command rm -rf "$lrecord" "$work/dist-launched"
git -C "$dproj" worktree remove --force "$work/dproject-wt"
# A --dir that is the Distribution repo: the Project's commits from --project.
check "dist: --dir is the Distribution repo" \
    "1 commit after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$(drecord --dir "$dist" --project "$dproj" --dist-start "$dstart")")"
# No --dist-start: the record is still written, and says what it left out.
out=$(drecord)
check "dist: no --dist-start, outcome says not counted" \
    "1 commit after $pshort in the Project repo, Distribution repo commits not counted (no --dist-start), PR #72, ticket #56 CLOSED" \
    "$(field outcome "$out")"
check "dist: no --dist-start, a note" "1" "$(printf '%s\n' "$out" | grep -c '^- note: .*--dist-start.*commits')"
check "dist: no --dist-start, actions.sh's note on its branches" "1" "$(printf '%s\n' "$out" | grep -c '^- note: no --dist-start, so the branches')"
# A --dist-start that is not a commit there: unknown, with a note.
out=$(drecord --dist-start "$pstart")
check "dist: a bad --dist-start, outcome unknown" \
    "1 commit after $pshort in the Project repo, commits unknown in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$out")"
check "dist: a bad --dist-start, a note" "1" "$(printf '%s\n' "$out" | grep -c '^- note: .*Distribution repo.*commits were not counted')"
check "dist: a bad --dist-start, actions.sh's note on its branches" "1" "$(printf '%s\n' "$out" | grep -c '^- note: .*Distribution repo.*branches were not read')"
# A Distribution repo path that is a plain folder inside another repo is
# not counted as that repo: unknown, with a note.
echo plain >"$dproj/docs/agents/distribution-repo.md"
mkdir -p "$dproj/plain"
repo_git "$dproj" commit -q -am "name a plain folder"
repo_git "$dproj" push -q origin main 2>/dev/null
out=$(drecord --dist-start "$dstart")
check "dist: a plain folder, outcome unknown" \
    "2 commits after $pshort in the Project repo, commits unknown in the Distribution repo, PR #72, ticket #56 CLOSED" \
    "$(field outcome "$out")"
check "dist: a plain folder, a note" "1" "$(printf '%s\n' "$out" | grep -c '^- note: .*not a repo of its own')"
repo_git "$dproj" reset -q --hard HEAD~1
repo_git "$dproj" push -q -f origin main 2>/dev/null
# A hand-run session counts the Distribution repo too.
check "dist: --session counts the Distribution repo" \
    "1 commit after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo, ticket #56 CLOSED" \
    "$(field outcome "$(PATH="$work/bin:$PATH" sh "$scripts/record.sh" --session "$sid" --dir "$dproj" --start "$pstart" \
        --ticket 56 --dist-start "$dstart" </dev/null)")"
# --dist-start for a Project with no Distribution repo is a usage error.
record --dist-start "$start" >/dev/null 2>&1
check "dist: --dist-start with no Distribution repo exits 1" "1" "$?"

# A run of two turns (#99): the build, the cost-state row claude stop wrote
# when resume.sh stopped the worker, a /clear that opens no turn, then the
# capture follow-up the resume sent, with a subagent call of its own, and
# the row the last stop wrote. Each turn gets its own calls, tokens, times
# and cost, and the run's totals stay the whole session's.
two_turns() { # [jq filter for the second turn's rows]
    setup
    {
        said 2026-09-29T06:29:00.000Z '<command-name>/clear</command-name>'
        said 2026-09-29T06:30:00.000Z '<command-message>mp-ported-skills:capturing</command-message>
<command-name>/mp-ported-skills:capturing</command-name>'
        call 2026-09-29T06:30:10.000Z r4 claude-sonnet-5 1 200000 5000 100
        ended 2026-09-29T06:30:40.000Z
        cost 9.00 '{"claude-sonnet-5": {"inputTokens": 6, "outputTokens": 700, "cacheReadInputTokens": 421000,
            "cacheCreationInputTokens": 27805000, "costUSD": 8.98},
            "claude-haiku-4-5-20251001": {"inputTokens": 15, "outputTokens": 100, "cacheReadInputTokens": 0,
            "cacheCreationInputTokens": 21000, "costUSD": 0.0222}}'
    } | jq -c "${1:-.}" >>"$cfg/projects/-work-project/$sid.jsonl"
    call 2026-09-29T06:30:20.000Z b1 claude-haiku-4-5-20251001 5 0 1000 10 \
        >"$cfg/projects/-work-project/$sid/subagents/agent-b1.jsonl"
}
turn1="  - turn 1, /mattpocock-skills:implement: 2026-09-29T06:01:25Z to 2026-09-29T06:14:24Z (13 min), 5 API calls, 3 by the worker and 2 by its subagents, 502k tokens"
turn2="  - turn 2, /mp-ported-skills:capturing: 2026-09-29T06:30:00Z to 2026-09-29T06:30:40Z (under a minute), 2 API calls, 1 by the worker and 1 by its subagents, 206k tokens"
turns() { printf '%s\n' "$1" | awk '/^- turns:/ {on = 1; print; next} on && /^  - turn / {print; next} {on = 0}'; }
two_turns
out=$(record --now 2026-09-29T06:31:00Z)
check "turns: two turns, cost split at the row between them" "- turns:
$turn1, \$8.45
$turn2, \$0.55" "$(turns "$out")"
check "turns: the run's calls stay the total" "7, 4 by the worker and 3 by its subagents" "$(field 'API calls' "$out")"
check "turns: the run's turn end is the last" "2026-09-29T06:30:40Z, 29 min after launch" "$(field 'turn ended' "$out")"
check "turns: the run's cost stays the total" "\$9.00 in all" "$(field 'tokens and cost' "$out" | sed 's/.*; //')"
check "turns: no turn note when every turn is closed" "" "$(printf '%s\n' "$out" | grep '^- note: no cost-state row closes')"
# No row between the turns: turn 1's cost is unknown, and the row closing
# turn 2 shows as covering both.
two_turns
jq -c 'select(.type != "cost-state" or .totalCostUSD == 9)' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
out=$(record --now 2026-09-29T06:31:00Z)
check "turns: no row between, the later row covers both" "- turns:
$turn1, cost unknown
$turn2, \$9.00 for turns 1 to 2" "$(turns "$out")"
check "turns: no row between, named" "- note: no cost-state row closes turn 1, so its cost was not read; turn 2's cost covers turns 1 to 2" \
    "$(printf '%s\n' "$out" | grep '^- note: no cost-state row closes')"
# No row after the last turn: that turn's cost is unknown, never zero.
two_turns 'select(.type != "cost-state")'
out=$(record --now 2026-09-29T06:31:00Z)
check "turns: no closing row, cost unknown" "- turns:
$turn1, \$8.45
$turn2, cost unknown" "$(turns "$out")"
check "turns: no closing row, named" "- note: no cost-state row closes turn 2, so its cost was not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no cost-state row closes')"
# A worker's record waits for the row claude stop writes to close its last
# turn, though an earlier turn's row is already there: without the wait,
# turn 1's row would read as the run's total. On the fake clock, a sleep
# that brings the clock to two seconds also writes the row.
. "$root/tests/fake-clock.sh"
fake_clock_install "$work/late-clock"
command mv "$work/late-clock/sleep" "$work/late-clock/sleep.base"
cost 9.00 '{"claude-sonnet-5": {"inputTokens": 6, "outputTokens": 700, "cacheReadInputTokens": 421000,
    "cacheCreationInputTokens": 27805000, "costUSD": 8.98}}' >"$work/late-row"
cat >"$work/late-clock/sleep" <<EOF
#!/bin/sh
"$work/late-clock/sleep.base" "\$@" || exit
[ \$((\$(cat "$work/late-clock/now") - $fake_clock_start)) = 2 ] || exit 0
cat "$work/late-row" >>"$cfg/projects/-work-project/$sid.jsonl"
EOF
chmod +x "$work/late-clock/sleep"
two_turns 'select(.type != "cost-state")'
out=$(on_clock sh -c 'export MP_RECORD_COST_WAIT=10; PATH="$1:$PATH" sh "$2/record.sh" --id c2a368ee --dir "$3" \
    --start "$4" --ticket 56 --supervisor "$5" --now 2026-09-29T06:31:00Z </dev/null' \
    sh "$work/bin" "$scripts" "$repo" "$start" "$sup")
check "turns: a worker waits for the row closing its last turn" "2" "$(clock_slept)"
check "turns: the row written in the wait splits the cost" "- turns:
$turn1, \$8.45
$turn2, \$0.55" "$(turns "$out")"
fake_clock_install "$work/clock"
# A --session record is of a session that may be live, whose current turn
# has no closing row yet, so it does not wait for one once a row is there.
two_turns 'select(.type != "cost-state")'
out=$(on_clock sh -c 'export MP_RECORD_COST_WAIT=5; PATH="$1:$PATH" sh "$2/record.sh" --session "$3" --dir "$4" \
    --start "$5" --ticket 56 --now 2026-09-29T06:31:00Z </dev/null' sh "$work/bin" "$scripts" "$sid" "$repo" "$start")
check "turns: a --session record does not wait for its last turn's row" "0" "$(clock_slept)"
check "turns: a --session record names the open turn" "- note: no cost-state row closes turn 2, so its cost was not read" \
    "$(printf '%s\n' "$out" | grep '^- note: no cost-state row closes')"
# A --session record with no row at all still waits for a first one.
two_turns 'select(.type != "cost-state")'
jq -c 'select(.type != "cost-state")' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
on_clock sh -c 'export MP_RECORD_COST_WAIT=5; PATH="$1:$PATH" sh "$2/record.sh" --session "$3" --dir "$4" \
    --start "$5" --ticket 56 --now 2026-09-29T06:31:00Z </dev/null >/dev/null' sh "$work/bin" "$scripts" "$sid" "$repo" "$start"
check "turns: a --session record with no row waits for one" "5" "$(clock_slept)"
# A malformed turn time reads as unknown, and the rest of the record prints.
two_turns
jq -c 'if .type == "user" and .timestamp == "2026-09-29T06:30:00.000Z" then .timestamp = "garbled" else . end' \
    "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
out=$(record --now 2026-09-29T06:31:00Z)
check "turns: a malformed turn time reads as unknown" \
    "  - turn 2, /mp-ported-skills:capturing: start unknown to 2026-09-29T06:30:40Z, 1 API call by the worker, its subagents unknown, 205k tokens by the worker, \$0.55" \
    "$(turns "$out" | grep '^  - turn 2')"
# A single-turn run has one turn line and no turn note.
setup
out=$(record)
check "turns: one turn" "- turns:
$turn1, \$8.45" "$(turns "$out")"
check "turns: one turn, no note" "" "$(printf '%s\n' "$out" | grep '^- note: no cost-state row closes')"
# An unread transcript has unknown turns.
command rm -rf "$cfg/projects/-work-project"
check "turns: no worker transcript" "unknown" "$(field turns "$(record)")"

# A worker that made no API calls has no zone reading, and says why.
setup
jq -c 'select(.type != "assistant")' "$cfg/projects/-work-project/$sid.jsonl" >"$work/t"
command mv "$work/t" "$cfg/projects/-work-project/$sid.jsonl"
out=$(record)
check "record: no calls, no zone" "none: no API calls" "$(field 'peak zone' "$out")"

setup
sh "$scripts/record.sh" --dir "$repo" --start "$start" --ticket 56 </dev/null >/dev/null 2>&1
check "record: --id is required" "1" "$?"
sh "$scripts/record.sh" --id c2a368ee --start "$start" --ticket 56 </dev/null >/dev/null 2>&1
check "record: --dir is required" "1" "$?"
sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --ticket 56 </dev/null >/dev/null 2>&1
check "record: --start is required" "1" "$?"
sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" </dev/null >/dev/null 2>&1
check "record: --ticket is required" "1" "$?"
sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" --ticket 56 --now yesterday </dev/null >/dev/null 2>&1
check "record: a bad --now exits 1" "1" "$?"
( unset CLAUDE_CONFIG_DIR; sh "$scripts/record.sh" --id c2a368ee --dir "$repo" --start "$start" --ticket 56 </dev/null >/dev/null 2>&1 )
check "record: config dir required" "1" "$?"

# --- a Local Markdown tracker (#235) -----------------------------------------
# The ticket is a <feature-slug>#<NN> id, its state read from its file with
# no gh call (the fake fails, and no note names it), and the record opens
# with the dated comment line park.sh's local_run_record reads.
setup
mkdir -p "$repo/docs/agents" "$repo/.scratch/api/issues"
echo '# Issue tracker: Local Markdown' >"$repo/docs/agents/issue-tracker.md"
printf '# Add it\n\nStatus: ready-for-agent\n\nBody.\n' >"$repo/.scratch/api/issues/02-add-it.md"
out=$( (export FAKE_GH_FAIL=1; record --ticket 'api#02') ); rc=$?
check "record local: exit 0" "0" "$rc"
check "record local: the dated comment line" "**2026-09-29.** **Supervised run of api#02.**" "$(printf '%s\n' "$out" | sed -n 1p)"
check "record local: the comment line is a run record to state.sh" "true" \
    "$(printf '%s\n' "$out" | jq -Rs "$(. "$scripts/park.sh"; printf '%s' "$park_local_def") local_run_record")"
check "record local: no #-heading" "" "$(printf '%s\n' "$out" | grep '^#')"
check "record local: an open ticket" "2 commits after $short, PR #72, ticket api#02 OPEN" "$(field outcome "$out")"
check "record local: no gh note" "" "$(printf '%s\n' "$out" | grep '^- note: gh')"
printf '# Add it\n\nStatus: ready-for-agent\nClosed: 2026-09-29 -- done\n\nBody.\n' >"$repo/.scratch/api/issues/02-add-it.md"
check "record local: a Closed: line is closed" "2 commits after $short, PR #72, ticket api#02 CLOSED" \
    "$(field outcome "$( (export FAKE_GH_FAIL=1; record --ticket 'api#02') )")"
command rm -f "$repo/.scratch/api/issues/02-add-it.md"
check "record local: no file, state unknown" "2 commits after $short, PR #72, ticket api#02 state unknown" \
    "$(field outcome "$( (export FAKE_GH_FAIL=1; record --ticket 'api#02') )")"
out=$(record --ticket 56 2>&1); rc=$?
check "record local: an issue number refused" "1 Error: --ticket on this tracker needs a Local Markdown id, <feature-slug>#<NN>, not '56'" "$rc $out"
echo '# Issue tracker: GitHub' >"$repo/docs/agents/issue-tracker.md"
out=$(record --ticket 'api#02' 2>&1); rc=$?
command rm -rf "$repo/docs" "$repo/.scratch"
check "record: a Local Markdown id on GitHub refused" "1 Error: --ticket on this tracker needs an issue number, not 'api#02'" "$rc $out"

echo "supervise-record: $pass passed, $fail failed"
[ "$fail" = 0 ]
