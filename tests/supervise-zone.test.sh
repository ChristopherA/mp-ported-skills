#!/bin/sh
# supervise-zone.test.sh -- tests for the supervise skill's zone.sh, and
# watch.sh --zone, which returns `zone` when a working worker's reading is
# due for a capture (#60).
#
# Checks the reading against the status line on a live pair: a session's
# transcript, cut to its shapes and usage counts (tests/fixtures/
# transcripts/zone-reading.jsonl), and the record its status line wrote
# after its last call (zone-reading-record.json), read through glance.sh.
# Reads the recorded hand-run transcript (hand-run.jsonl) for the rest. The safe-point cases
# build small transcripts in the row shapes Claude Code writes: tool_use and
# tool_result blocks paired by id, a background Bash result carrying
# toolUseResult.backgroundTaskId, an async agent's carrying isAsync and
# agentId, and the <task-notification> that ends either, as a user row or
# in a queue-operation row's content. Touches nothing outside its own
# mktemp directory.
#
# Usage: sh tests/supervise-zone.test.sh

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
unset MP_SMART_ZONE_K CLAUDE_CODE_SESSION_ID WORKSTREAM_KIT_CONTEXT_DIR CLAUDE_CODE_SESSION_ATTENDED CLAUDE_AUTOCOMPACT_PCT_OVERRIDE
cfg="$work/config"
mkdir -p "$cfg"
export CLAUDE_CONFIG_DIR="$cfg"

zone() { sh "$scripts/zone.sh" "$@" </dev/null 2>&1; }

# --- the reading, from a recorded transcript --------------------------------
# The live pair: what the status line recorded, and the transcript's reading.
pair_sid=$(jq -r .session_id "$transcripts/zone-reading-record.json")
mkdir -p "$work/live-ctx" "$work/project"
jq -c --arg p "$work/project" '.project_dir = $p' "$transcripts/zone-reading-record.json" \
    >"$work/live-ctx/claude-$pair_sid-zone.json"
out=$(zone --transcript "$transcripts/zone-reading.jsonl")
check "reading: a live session's, as its status line recorded it" \
    "$( (export WORKSTREAM_KIT_CONTEXT_DIR="$work/live-ctx"
        sh "$root/plugins/mp-ported-skills/skills/glance/scripts/glance.sh" "$work/project" "$pair_sid" </dev/null) )" "$out"
check "reading: that live session's reading" "103% of zone" "$out"

hand="$transcripts/hand-run.jsonl"
out=$(zone --transcript "$hand"); rc=$?
check "reading: exit 0" "0" "$rc"
check "reading: the last call's context, of the zone" "61% of zone" "$out"

# It matches what the status line shows for the same call: glance.sh reads
# the record the status line writes, holding input plus cache read and
# written as the context's tokens.
last=$(jq -s '[.[] | select(.type == "assistant" and .message.usage != null) | .message.usage
        | .input_tokens + .cache_read_input_tokens + .cache_creation_input_tokens] | last' "$hand")
sid=0f3c2b1a-0000-4000-8000-000000000002
mkdir -p "$work/ctx"
printf '{"session_id":"%s","project_dir":"%s","tokens":%s,"remaining_pct":50,"updated":"2026-09-25T20:52:06Z"}\n' \
    "$sid" "$work/project" "$last" >"$work/ctx/claude-$sid-zone.json"
glance() { (export WORKSTREAM_KIT_CONTEXT_DIR="$work/ctx"
    sh "$root/plugins/mp-ported-skills/skills/glance/scripts/glance.sh" "$work/project" "$sid" </dev/null); }
check "reading: matches glance" "$(glance)" "$out"
check "reading: matches glance for another zone" \
    "$( (export MP_SMART_ZONE_K=40; glance) )" "$( (export MP_SMART_ZONE_K=40; zone --transcript "$hand") )"

# A subagent's call, in the main transcript as a sidechain row, is not the
# worker's context.
{ command cat "$hand"
  printf '%s\n' '{"type":"assistant","isSidechain":true,"message":{"role":"assistant","usage":{"input_tokens":2,"cache_read_input_tokens":180000,"cache_creation_input_tokens":0,"output_tokens":5},"content":[{"type":"text"}]}}'
} >"$work/sidechain.jsonl"
check "reading: a sidechain call is left out" "61% of zone" "$(zone --transcript "$work/sidechain.jsonl")"

out=$(zone --transcript "$transcripts/just-launched.jsonl"); rc=$?
check "reading: none before the first call exits 2" "2" "$rc"
check "reading: none before the first call says so" "No reading yet: the session has made no call" "$out"

# --session and --id find the transcript in any project folder.
mkdir -p "$cfg/projects/-work-project-wt" "$cfg/jobs/c2a368ee"
command cp "$hand" "$cfg/projects/-work-project-wt/c2a368ee-c513-484c-83d3-581830e209a5.jsonl"
check "reading: --session" "61% of zone" "$(zone --session c2a368ee-c513-484c-83d3-581830e209a5)"
printf '{"sessionId":"c2a368ee-c513-484c-83d3-581830e209a5"}\n' >"$cfg/jobs/c2a368ee/state.json"
check "reading: --id reads the job's session" "61% of zone" "$(zone --id c2a368ee)"

zone --session nope >/dev/null; check "reading: no transcript exits 1" "1" "$?"
zone --id nope >/dev/null; check "reading: no job exits 1" "1" "$?"
zone --transcript "$work/missing.jsonl" >/dev/null; check "reading: a missing file exits 1" "1" "$?"
zone >/dev/null; check "reading: no source exits 1" "1" "$?"
zone --id a --session b >/dev/null; check "reading: two sources exit 1" "1" "$?"
zone --bogus >/dev/null; check "reading: an unknown option exits 1" "1" "$?"

# --- the threshold -----------------------------------------------------------
# The capture must fire before the session compacts. With the profile's
# CLAUDE_AUTOCOMPACT_PCT_OVERRIDE of 80, a 200k-token window compacts at
# 160k tokens, about 106% of a 150k zone; a 1M window at about 533%. Between
# two polls 30 seconds apart a worker's context grew by up to the margin
# measured in docs/research/zone-poll-margin.md, so the force point plus
# that margin must stay under the smaller window's point.
threshold=$(sed -n 's/^ZONE_CAPTURE=\([0-9][0-9]*\).*/\1/p' "$scripts/zone.sh")
force=$(sed -n 's/^ZONE_FORCE=\([0-9][0-9]*\).*/\1/p' "$scripts/zone.sh")
margin=$(sed -n 's/^ZONE_MARGIN_K=\([0-9][0-9]*\).*/\1/p' "$scripts/zone.sh")
note="$root/docs/research/zone-poll-margin.md"
measured=$(sed -n 's/^- Largest growth in 30 seconds: \([0-9][0-9]*\) tokens.*/\1/p' "$note" 2>/dev/null)
check "threshold: set in zone.sh" "yes" "$([ -n "$threshold" ] && echo yes || echo no)"
check "threshold: the force point, set in zone.sh, is past the threshold" "yes" \
    "$([ -n "$force" ] && [ "$force" -gt "$threshold" ] && echo yes || echo no)"
check "threshold: the margin is the research note's measurement, rounded up to 1k" "yes" \
    "$([ -n "$margin" ] && [ -n "$measured" ] && [ $((margin * 1000)) -ge "$measured" ] &&
        [ $((margin * 1000 - 1000)) -lt "$measured" ] && echo yes || echo "no (margin $margin, measured $measured)")"
check "threshold: plus the margin stays below a 200k window's auto-compact point" "yes" \
    "$([ $((threshold * 150000 / 100 + margin * 1000)) -lt $((200000 * 80 / 100)) ] && echo yes || echo no)"
check "threshold: the force point plus the margin stays below that point" "yes" \
    "$([ $((force * 150000 / 100 + margin * 1000)) -lt $((200000 * 80 / 100)) ] && echo yes || echo no)"
check "threshold: zone.sh names it in its not-due line" "not due: below $threshold% of zone" \
    "$(zone --transcript "$hand" --due | sed -n 2p)"

# --- the auto-compact point, against the force point ---------------------------
compact() { zone --compact "$@"; }
out=$(compact claude-opus-5-5); rc=$?
check "compact: a 1M model passes, and captures at 100%" "compact point 533% of zone (80% of a 1000k window)
capture due at 100% of zone, forced at 108%" "$out"
check "compact: a 1M model exits 0" "0" "$rc"
check "compact: a [1m] model id is a 1M window" "compact point 533% of zone (80% of a 1000k window)
capture due at 100% of zone, forced at 108%" \
    "$(compact 'claude-sonnet-5[1m]')"
# The models #226's triage probe read at a 1M contextWindow, plain and dated.
for m in claude-sonnet-5 claude-sonnet-5-5 claude-haiku-5-5 claude-sonnet-5-20261001; do
    out=$(compact "$m"); rc=$?
    check "compact: $m is a 1M window, with no note" "compact point 533% of zone (80% of a 1000k window)
capture due at 100% of zone, forced at 108%" "$out"
    check "compact: $m exits 0" "0" "$rc"
done
# Opus 5.6, read from status-line records (#332), and 5.5's dated form.
for m in claude-opus-5-6 claude-opus-5-6-20261201 claude-opus-5-5-20260901; do
    out=$(compact "$m"); rc=$?
    check "compact: $m is a 1M window, with no note" "compact point 533% of zone (80% of a 1000k window)
capture due at 100% of zone, forced at 108%" "$out"
    check "compact: $m exits 0" "0" "$rc"
done
check "compact: claude-sonnet-5 holds a 225k zone" "compact point 355% of zone (80% of a 1000k window)
capture due at 100% of zone, forced at 108%" \
    "$( (export MP_SMART_ZONE_K=225; compact claude-sonnet-5) )"
check "compact: claude-sonnet-5's dated form does not take in an unobserved claude-sonnet-5-6" "note: the context window of model claude-sonnet-5-6 is not known, so the smallest, 200k, is used" \
    "$(compact claude-sonnet-5-6 | sed -n 1p)"
check "compact: a 200k model of the same family stays unknown" "note: the context window of model claude-sonnet-4-5 is not known, so the smallest, 200k, is used" \
    "$(compact claude-sonnet-4-5 | sed -n 1p)"
check "compact: an alias is an unknown window, and the note asks for the full id" "note: the context window of model opus is not known, so the smallest, 200k, is used; give the full model id (claude-...), since an alias names no fixed window
compact point 106% of zone (80% of a 200k window)
capture due at 64% of zone, forced at 72%" "$(compact opus)"
out=$(compact claude-made-up-1); rc=$?
check "compact: an unknown window is read as 200k, and says so" "note: the context window of model claude-made-up-1 is not known, so the smallest, 200k, is used
compact point 106% of zone (80% of a 200k window)
capture due at 64% of zone, forced at 72%" "$out"
check "compact: the default override with a 200k window exits 0" "0" "$rc"
check "compact: no model is read as 200k, and says so" "note: the worker's model is not known, so the smallest context window, 200k, is used
compact point 106% of zone (80% of a 200k window)
capture due at 64% of zone, forced at 72%" "$(compact '')"
out=$( (export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60; compact claude-made-up-1 2>&1 | grep -v '^note: ') )
check "compact: a low override refuses, naming both points" "Error: the zone capture's force point, $force% of zone, plus the largest growth measured between two polls, ${margin}k tokens, reaches the worker's auto-compact point, 80% of zone (60% of a 200k window), so it could compact before the capture" "$out"
(export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60; compact claude-made-up-1 >/dev/null 2>&1); rc=$?
check "compact: a refusal exits 1" "1" "$rc"
check "compact: the same low override passes on a 1M window" "compact point 400% of zone (60% of a 1000k window)
capture due at 100% of zone, forced at 108%" \
    "$( (export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60; compact claude-opus-5-5) )"
check "compact: an override with a leading zero is read as decimal" "compact point 400% of zone (60% of a 1000k window)
capture due at 100% of zone, forced at 108%" \
    "$( (export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=060; compact claude-opus-5-5) )"
check "compact: a larger zone moves the force point" "1" \
    "$( (export MP_SMART_ZONE_K=220; compact claude-made-up-1 >/dev/null 2>&1; echo $?) )"
compact >/dev/null; check "compact: needs a value" "1" "$?"

# --- the capture point, by the room the compact point leaves -------------------
# A compact point at least ZONE_CAPTURE_ROOM past the wide capture point, 150%
# of zone, captures at 100% and forces 8 points later; any lower one keeps
# the 200k window's pair. 1000k * 33% / 220k is exactly 150%; 1000k * 82% /
# 550k is 149%.
wide=$(sed -n 's/^ZONE_CAPTURE_WIDE=\([0-9][0-9]*\).*/\1/p' "$scripts/zone.sh")
room=$(sed -n 's/^ZONE_CAPTURE_ROOM=\([0-9][0-9]*\).*/\1/p' "$scripts/zone.sh")
check "capture point: the wide one is 100% of zone" "100" "$wide"
check "capture point: it needs 50 points of room" "50" "$room"
check "capture point: a compact point of exactly 150% captures at 100%" "compact point 150% of zone (33% of a 1000k window)
capture due at 100% of zone, forced at 108%" \
    "$( (export MP_SMART_ZONE_K=220 CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=33; compact claude-opus-5-5) )"
check "capture point: one at 149% keeps 64% and 72%" "compact point 149% of zone (82% of a 1000k window)
capture due at 64% of zone, forced at 72%" \
    "$( (export MP_SMART_ZONE_K=550 CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=82; compact claude-opus-5-5) )"
# The wide pair also needs its force point plus the margin below the compact
# point. On a 100k zone at 15%, 1000k compacts at exactly 150%, but 108% of
# 100k plus 50k reaches it, so the worker keeps the pair that clears.
check "capture point: a wide pair the margin refuses falls back to 64% and 72%" "compact point 150% of zone (15% of a 1000k window)
capture due at 64% of zone, forced at 72%" \
    "$( (export MP_SMART_ZONE_K=100 CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=15; compact claude-opus-5-5) )"

# --- due, at a safe point ----------------------------------------------------
# call <tokens> <tool_use id or empty> -- a main-chain call row
call() {
    jq -cn --argjson t "$1" --arg id "$2" '{type: "assistant", isSidechain: false,
        message: {role: "assistant", usage: {input_tokens: 2, cache_read_input_tokens: ($t - 2),
            cache_creation_input_tokens: 0, output_tokens: 10},
            content: (if $id == "" then [{type: "text"}] else [{type: "tool_use", id: $id, name: "Bash"}] end)}}'
}
result() { # <tool_use id> [toolUseResult json] -- its result row
    jq -cn --arg id "$1" --argjson r "${2:-null}" '{type: "user", isSidechain: false,
        message: {role: "user", content: [{type: "tool_result", tool_use_id: $id}]}}
        + (if $r == null then {} else {toolUseResult: $r} end)'
}
notified() { # <task id> -- a task-notification prompt row
    jq -cn --arg id "$1" '{type: "user", origin: {kind: "task-notification"},
        message: {role: "user", content: ("<task-notification>\n<task-id>" + $id + "</task-id>\n<status>completed</status>\n</task-notification>")}}'
}
due() { zone --transcript "$work/t.jsonl" --due; }
due_on() { zone --transcript "$work/t.jsonl" --due --model "$1"; } # <model>

{ call 60000 a; result a; call 96000 b; result b; } >"$work/t.jsonl"
out=$(due); rc=$?
check "due: at 64% with every call answered" "64% of zone
due" "$out"
check "due: exit 0" "0" "$rc"

{ call 60000 a; result a; call 94500 b; result b; } >"$work/t.jsonl"
out=$(due); rc=$?
check "due: below the threshold is not due" "63% of zone
not due: below 64% of zone" "$out"
check "due: not due exits 2" "2" "$rc"

{ call 60000 a; result a; call 102000 b; } >"$work/t.jsonl"
check "due: a tool call still running is not a safe point" "68% of zone
not due: a tool call is running" "$(due)"

{ call 60000 a; call 102000 b; result b; } >"$work/t.jsonl"
check "due: an earlier call with no result is still running" "68% of zone
not due: a tool call is running" "$(due)"

# The recorded mid-turn fixture keeps no ids; its last row is a tool_use.
jq -c 'if .type == "assistant" then .message.usage = {input_tokens: 2, cache_read_input_tokens: 101998,
        cache_creation_input_tokens: 0, output_tokens: 1} else . end' \
    "$transcripts/mid-turn.jsonl" >"$work/t.jsonl"
check "due: a last row that calls a tool, with no ids" "68% of zone
not due: a tool call is running" "$(due)"

{ call 60000 a; result a '{"backgroundTaskId":"bbij1","stdout":""}'; call 102000 b; result b; } >"$work/t.jsonl"
check "due: a background command still running" "68% of zone
not due: background task bbij1 is running" "$(due)"
# A tool's output that quotes a notification's tag does not end the task.
jq -cn '{type: "user", isSidechain: false, message: {role: "user",
    content: [{type: "tool_result", tool_use_id: "q", content: "<task-id>bbij1</task-id>"}]}}' >>"$work/t.jsonl"
check "due: a quoted task tag does not end the task" "68% of zone
not due: background task bbij1 is running" "$(due)"
notified bbij1 >>"$work/t.jsonl"
check "due: a background command that ended" "68% of zone
due" "$(due)"
# A background command the worker ended itself with TaskStop (#247); a
# failed stop, whose result is an error string, leaves it running.
{ call 60000 a; result a '{"backgroundTaskId":"bbij1","stdout":""}'; call 60000 s
  result s '"Error: Task bbij1 is not running (status: failed)"'; call 102000 b; result b; } >"$work/t.jsonl"
check "due: a failed TaskStop leaves the command running" "68% of zone
not due: background task bbij1 is running" "$(due)"
{ call 60000 a; result a '{"backgroundTaskId":"bbij1","stdout":""}'; call 60000 s
  result s '{"message":"Successfully stopped task: bbij1 (sh x.sh)","task_id":"bbij1","task_type":"local_bash"}'
  call 102000 b; result b; } >"$work/t.jsonl"
check "due: a background command ended by TaskStop" "68% of zone
due" "$(due)"
# A command moved to the background records its output file. With no
# process holding it, the command has finished, though no notification was
# written (#308); with one still writing to it, it holds the capture.
: >"$work/bbij1.output"
{ call 60000 a; result a '{"backgroundTaskId":"bbij1","timedOutAfterMs":600000,"backgroundOutputPath":"'"$work"'/bbij1.output"}'
  call 102000 b; result b; } >"$work/t.jsonl"
check "due: a moved command nobody holds the output of has finished" "68% of zone
due" "$(due)"
sleep 60 >"$work/bbij1.output" 2>&1 </dev/null &
holder=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do lsof -t -w -- "$work/bbij1.output" >/dev/null 2>&1 && break; sleep 0.2; done
check "the test's holder holds bbij1.output" "0" "$(lsof -t -w -- "$work/bbij1.output" >/dev/null 2>&1; echo $?)"
check "due: a moved command whose output is held still runs" "68% of zone
not due: background task bbij1 is running" "$(due)"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

{ call 60000 a; result a '{"isAsync":true,"status":"async_launched","agentId":"aa30"}'; call 102000 b; result b; } >"$work/t.jsonl"
check "due: an async agent still running" "68% of zone
not due: background task aa30 is running" "$(due)"
jq -cn '{type: "queue-operation", operation: "enqueue",
    content: "<task-notification>\n<task-id>aa30</task-id>\n<status>completed</status>\n</task-notification>"}' >>"$work/t.jsonl"
check "due: an async agent whose report is queued" "68% of zone
due" "$(due)"

# From the force point, a background task no longer holds the capture; a
# running tool call still does.
{ call 60000 a; result a '{"isAsync":true,"agentId":"rev1"}'; call "$((force * 1500))" b; result b; } >"$work/t.jsonl"
out=$(due); rc=$?
check "due: at the force point, a background task is cut" "$force% of zone
due: background task rev1 is cut" "$out"
check "due: a cut is due, exit 0" "0" "$rc"
{ call 60000 a; result a '{"isAsync":true,"agentId":"rev1"}'; call "$((force * 1500 - 1500))" b; result b; } >"$work/t.jsonl"
check "due: just below it, a background task still holds" "$((force - 1))% of zone
not due: background task rev1 is running" "$(due)"
{ call 60000 a; result a; call 160000 b; } >"$work/t.jsonl"
check "due: a running tool call holds at any reading" "106% of zone
not due: a tool call is running" "$(due)"

# The capture point follows the worker's model: a 1M window captures at 100%
# and forces at 108%; a window not known, or no model, keeps 64% and 72%.
{ call 60000 a; result a; call 120000 b; result b; } >"$work/t.jsonl"
check "due: a 1M model is not due at 80%" "80% of zone
not due: below 100% of zone" "$(due_on claude-opus-5-5)"
{ call 60000 a; result a; call 149999 b; result b; } >"$work/t.jsonl"
check "due: a 1M model is not due at 99%" "99% of zone
not due: below 100% of zone" "$(due_on claude-opus-5-5)"
{ call 60000 a; result a; call 150000 b; result b; } >"$work/t.jsonl"
out=$(due_on claude-opus-5-5); rc=$?
check "due: a 1M model is due at 100%" "100% of zone
due" "$out"
check "due: a 1M model due exits 0" "0" "$rc"
{ call 60000 a; result a '{"isAsync":true,"agentId":"rev1"}'; call 160499 b; result b; } >"$work/t.jsonl"
check "due: a 1M model's background task holds at 106%" "106% of zone
not due: background task rev1 is running" "$(due_on 'claude-sonnet-5[1m]')"
{ call 60000 a; result a '{"isAsync":true,"agentId":"rev1"}'; call 162000 b; result b; } >"$work/t.jsonl"
check "due: a 1M model's background task is cut at 108%" "108% of zone
due: background task rev1 is cut" "$(due_on claude-opus-5-5)"
{ call 60000 a; result a; call 96000 b; result b; } >"$work/t.jsonl"
check "due: a window not known is due at 64%" "64% of zone
due" "$(due_on claude-made-up-1)"
check "due: an empty model is due at 64%" "64% of zone
due" "$(due_on '')"
{ call 60000 a; result a; call 94500 b; result b; } >"$work/t.jsonl"
check "due: a window not known names 64% in its not-due line" "63% of zone
not due: below 64% of zone" "$(due_on claude-made-up-1)"
{ call 60000 a; result a '{"isAsync":true,"agentId":"rev1"}'; call 108000 b; result b; } >"$work/t.jsonl"
check "due: a window not known cuts a background task at 72%" "72% of zone
due: background task rev1 is cut" "$(due_on claude-made-up-1)"
{ call 60000 a; result a; call 352000 b; result b; } >"$work/t.jsonl"
check "due: a compact point of 149% is due at 64%" "64% of zone
due" "$( (export MP_SMART_ZONE_K=550 CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=82; due_on claude-opus-5-5) )"
zone --transcript "$work/t.jsonl" --model >/dev/null; check "due: --model needs a value" "1" "$?"
check "due: --model is not for --compact" "Error: --compact takes the model as its value; give it alone" \
    "$(zone --compact claude-opus-5-5 --model claude-opus-5-5)"
check "due: --pid is not for --compact" "Error: --pid is read only with --due; give --compact alone" \
    "$(zone --compact claude-opus-5-5 --pid 4100)"

# --- a commit signature pending holds the capture (#206) ----------------------
# A fake ps serves a stub process list from FAKE_PS, as
# tests/supervise-watch-signing.test.sh does. The worker is 4100; its Bash
# shell runs a background `git commit -S`, whose ssh-keygen -Y sign started
# ssh-sk-helper, which waits at the sensor.
bin="$work/bin"
mkdir -p "$bin"
cat >"$bin/ps" <<'EOF'
#!/bin/sh
[ -n "${FAKE_PS:-}" ] && [ -f "$FAKE_PS" ] || { echo "ps: no stub" >&2; exit 1; }
cat "$FAKE_PS"
EOF
chmod +x "$bin/ps"
PATH="$bin:$PATH"
export PATH
[ "$(command -v ps)" = "$bin/ps" ] || { echo "FAIL the fake ps is not first on PATH"; exit 1; }
printf '%s\n' "  4100     1    1:02:03 claude --bg
  4200  4100      05:20 /bin/zsh -c git commit -S -s -m x
  4201  4200      05:19 git commit -S -s -m x
  4202  4201      05:19 ssh-keygen -Y sign -n git -f /var/folders/xx/key /var/folders/xx/buffer
  4203  4202      05:18 /usr/libexec/ssh-sk-helper
  1     0   9-00:00:00 /sbin/launchd" >"$work/ps-signing.txt"
printf '%s\n' "  4100     1    1:02:03 claude --bg
  4200  4100      05:20 /bin/zsh -c git commit -S -s -m x
  1     0   9-00:00:00 /sbin/launchd" >"$work/ps-gone.txt"
signed() { (FAKE_PS="$work/ps-$1.txt"; export FAKE_PS; shift
    zone --transcript "$work/t.jsonl" --due --pid 4100 "$@"); } # <signing|gone> [option]...
held="held for a commit signing approval at the Mac: ssh-sk-helper (pid 4203) has waited 05:18"
bgcommit() { # <tokens> -- a background git commit -S still running, then a call
    call 60000 a; result a '{"backgroundTaskId":"bsig1","stdout":""}'; call "$1" b; result b
}
bgcommit 90000 >"$work/t.jsonl"
out=$(signed signing); rc=$?
check "signing: below the capture point, the pending signature is named" "60% of zone
not due: below 64% of zone, and $held" "$out"
check "signing: not due exits 2" "2" "$rc"
bgcommit 102000 >"$work/t.jsonl"
check "signing: between the points, the signature holds it" "68% of zone
not due: $held" "$(signed signing)"
bgcommit "$((force * 1500))" >"$work/t.jsonl"
out=$(signed signing); rc=$?
check "signing: at the force point, the signature is not cut" "$force% of zone
not due: $held" "$out"
check "signing: held at the force point exits 2" "2" "$rc"
bgcommit 162000 >"$work/t.jsonl"
check "signing: a 1M model at 108% is held too" "108% of zone
not due: $held" "$(signed signing --model claude-opus-5-5)"
check "signing: once the helper is gone, past the force point it is cut" "108% of zone
due: background task bsig1 is cut" "$(signed gone)"
check "signing: once the helper is gone, a 1M model at 108% is cut" "108% of zone
due: background task bsig1 is cut" "$(signed gone --model claude-opus-5-5)"
check "signing: with no --pid, ps is not read and the task is cut" "108% of zone
due: background task bsig1 is cut" "$( (FAKE_PS="$work/ps-signing.txt"; export FAKE_PS; due) )"
{ call 60000 a; result a; call 102000 b; } >"$work/t.jsonl"
check "signing: a foreground commit at the prompt names the signature" "68% of zone
not due: $held" "$(signed signing)"
zone --transcript "$work/t.jsonl" --pid 4100 >/dev/null; check "signing: --pid is read only with --due" "1" "$?"
zone --transcript "$work/t.jsonl" --due --pid >/dev/null; check "signing: --pid needs a value" "1" "$?"

# A last line still being written is skipped.
{ call 60000 a; result a; call 102000 b; result b; printf '{"type":"assistant","mess'; } >"$work/t.jsonl"
check "due: a half-written last line is skipped" "68% of zone
due" "$(due)"

# A subagent's own pending call, on a sidechain row, is the Agent call's,
# which is already counted on the main chain.
{ call 60000 a; result a; call 102000 b; result b
  jq -cn '{type: "assistant", isSidechain: true, message: {role: "assistant",
      content: [{type: "tool_use", id: "sub1", name: "Read"}]}}'; } >"$work/t.jsonl"
check "due: a sidechain call does not hold it" "68% of zone
due" "$(due)"

: >"$work/t.jsonl"
out=$(due); rc=$?
check "due: no reading is not due" "No reading yet: the session has made no call
not due: no reading" "$out"
check "due: no reading exits 2" "2" "$rc"

# --- watch.sh --zone ---------------------------------------------------------
# working-busy's worker is c2a368ee, in /work/project.
wsid=c2a368ee-c513-484c-83d3-581830e209a5
put() { command rm -rf "$cfg/projects"; mkdir -p "$cfg/projects/-work-project"; command cp "$work/t.jsonl" "$cfg/projects/-work-project/$wsid.jsonl"; }
watch() { sh "$scripts/watch.sh" --id c2a368ee --file "$fixtures/working-busy.json" "$@" </dev/null 2>&1; }
# The job's flags name the worker's model, as launch.sh launches it.
job() { # <model or empty>
    jq -cn --arg s "$wsid" --arg m "$1" '{sessionId: $s,
        respawnFlags: (["--permission-mode", "auto"] + (if $m == "" then [] else ["--model", $m] end))}' \
        >"$cfg/jobs/c2a368ee/state.json"
}

{ call 60000 a; result a; call 90000 b; result b; } >"$work/t.jsonl"; put
job claude-made-up-1
out=$( (export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60; watch --zone) ); rc=$?
check "watch --zone: a low override refuses before the watch, naming both points" "Error: the zone capture's force point, $force% of zone, plus the largest growth measured between two polls, ${margin}k tokens, reaches the worker's auto-compact point, 80% of zone (60% of a 200k window), so it could compact before the capture" \
    "$(printf '%s\n' "$out" | grep -v '^note: ')"
check "watch --zone: a refusal exits 1" "1" "$rc"
check "watch: without --zone, the override is not checked" "working
cwd /work/project" "$( (export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60; watch) )"
check "watch --zone: an unknown window says so, and watches on" "note: the context window of model claude-made-up-1 is not known, so the smallest, 200k, is used
working
cwd /work/project" "$(watch --zone)"
job ""
check "watch --zone: a job naming no model says so, and watches on" "note: the worker's model is not known, so the smallest context window, 200k, is used
working
cwd /work/project" "$(watch --zone)"
job claude-opus-5-5
check "watch --zone: the low override passes on a 1M model" "working
cwd /work/project" "$( (export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=60; watch --zone) )"
job claude-opus-5-6
check "watch --zone: a 300k zone is watched on claude-opus-5-6" "working
cwd /work/project" "$( (export MP_SMART_ZONE_K=300; watch --zone) )"
job claude-opus-5-5
{ call 60000 a; result a; call 148500 b; result b; } >"$work/t.jsonl"; put
check "watch --zone: a 1M model at 99% is still working" "working
cwd /work/project" "$(watch --zone)"
{ call 60000 a; result a; call 150000 b; result b; } >"$work/t.jsonl"; put
check "watch --zone: a 1M model at 100% is capture-due" "capture-due
cwd /work/project
reading 100% of zone
due" "$(watch --zone)"
# The checks below read the 200k window's points; its note is checked above.
job claude-made-up-1
watch() { sh "$scripts/watch.sh" --id c2a368ee --file "$fixtures/working-busy.json" "$@" </dev/null 2>&1 | grep -v '^note: '; }

{ call 60000 a; result a; call 102000 b; result b; } >"$work/t.jsonl"; put
check "watch --zone: due returns capture-due, with the reading" "capture-due
cwd /work/project
reading 68% of zone
due" "$(watch --zone)"
check "watch: without --zone, still working" "working
cwd /work/project" "$(watch)"

{ call 60000 a; result a; call 102000 b; } >"$work/t.jsonl"; put
check "watch --zone: not at a safe point, still working" "working
cwd /work/project" "$(watch --zone)"

{ call 60000 a; result a; call 90000 b; result b; } >"$work/t.jsonl"; put
check "watch --zone: below the threshold, still working" "working
cwd /work/project" "$(watch --zone)"

command rm -rf "$cfg/projects"
check "watch --zone: no transcript, still working" "working
cwd /work/project" "$(watch --zone)"

# A done worker is not capture-due: its settled capture follows the report.
{ call 60000 a; result a; call 102000 b; result b; } >"$work/t.jsonl"
command rm -rf "$cfg/projects"; mkdir -p "$cfg/projects/-work-project"
command cp "$work/t.jsonl" "$cfg/projects/-work-project/9121ff49-5e25-43f0-bf48-307db0776c36.jsonl"
mkdir -p "$cfg/jobs/9121ff49"
printf '{"respawnFlags":["--model","claude-opus-5-5"]}\n' >"$cfg/jobs/9121ff49/state.json"
check "watch --zone: a done worker stays done" "done
cwd /work/project" \
    "$(sh "$scripts/watch.sh" --id 9121ff49 --zone --file "$fixtures/done.json" </dev/null 2>&1)"

# A worker that has made parked-<its ticket> is parking, and ran its capture
# before its park comment: past the capture point it is not capture-due
# (#260). --ticket names its ticket. A snapshot taken mid-park does not list
# the branch, so its reflog says whether it was made since the worker started.
repo="$work/zproj"
rgit() { git -C "$repo" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null; }
mkdir -p "$repo"; rgit init -b main; rgit commit --allow-empty -m seed
sh "$scripts/watch.sh" --dir "$repo" --snapshot </dev/null >"$work/zsince"
zfixture() { # <startedAt ms> -- working-busy in $repo, started then
    jq --arg d "$repo" --argjson s "$1" '[.[] | .cwd |= (if . then sub("^/work/project"; $d) else . end)
        | if .id == "c2a368ee" then .startedAt = $s else . end]' \
        "$fixtures/working-busy.json" >"$work/zbusy.json"
}
zfixture 1790661685745
{ call 60000 a; result a; call 102000 b; result b; } >"$work/t.jsonl"; put
job claude-made-up-1
zwatch() { # [option]... -- watch.sh --dir $repo --zone on zbusy, as the worker for #158
    sh "$scripts/watch.sh" --id c2a368ee --dir "$repo" --ticket 158 --zone "$@" \
        --file "$work/zbusy.json" </dev/null 2>&1 | grep -v '^note: '; }
due68="reading 68% of zone
due"
check "watch --zone --since: past the point with nothing made is capture-due" "capture-due
cwd $repo
$due68" "$(zwatch --since "$work/zsince")"
rgit branch parked-158
check "watch --zone --since: past the point after parked-<own ticket> is working" "working
cwd $repo
branch parked-158" "$(zwatch --since "$work/zsince")"
sh "$scripts/watch.sh" --dir "$repo" --snapshot </dev/null >"$work/zsince-mid"
check "watch --zone: a snapshot taken mid-park, parked-<own ticket> made since the start, is working" "working
cwd $repo" "$(zwatch --since "$work/zsince-mid")"
check "watch --zone: with no --since, parked-<own ticket> made since the start is working" "working
cwd $repo" "$(zwatch)"
zfixture 4102444800000
check "watch --zone: a parked-<own ticket> made before the worker started is capture-due" "capture-due
cwd $repo
$due68" "$(zwatch --since "$work/zsince-mid")"
zfixture 1790661685745
check "watch --zone: without --ticket, parked-158 is capture-due" "capture-due
cwd $repo
$due68" "$(sh "$scripts/watch.sh" --id c2a368ee --dir "$repo" --zone --file "$work/zbusy.json" </dev/null 2>&1 | grep -v '^note: ')"
rgit branch -m parked-158 parked-159
check "watch --zone --since: parked-<another ticket> is still moved" "moved
cwd $repo
$due68
branch parked-159" "$(zwatch --since "$work/zsince")"

printf 'supervise-zone: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
