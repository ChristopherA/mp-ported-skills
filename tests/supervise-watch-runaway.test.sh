#!/bin/sh
# supervise-watch-runaway.test.sh -- tests for watch.sh reporting a worker's
# background command that has run past a limit while the worker's transcript
# has had no new row in that time (#309), and still waiting on one within the
# limit (#295).
#
# The polling loop runs against a fake `claude` printing the recorded
# working-busy.json fixture (worker c2a368ee, pid 83582), with a transcript
# installed under the config dir's projects/ whose only background command
# records an output file. A fake `lsof` names FAKE_LSOF's pids as holding any
# file, and a fake `ps` prints FAKE_PS's stub for a `-p` read (and nothing
# for the signing check's `-axo` read). The transcript's age is set with
# perl's utime. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise-watch-runaway.test.sh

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
unset CLAUDE_CODE_SESSION_ATTENDED MP_SMART_ZONE_K CLAUDE_AUTOCOMPACT_PCT_OVERRIDE MP_AGENTS_TIMEOUT FAKE_PS FAKE_LSOF FAKE_LIST
cfg="$work/config"
mkdir -p "$cfg"
export CLAUDE_CONFIG_DIR="$cfg"

# Fake claude, lsof and ps, checked on PATH before any call could reach the
# real ones.
bin="$work/bin"
mkdir -p "$bin"
cat >"$bin/claude" <<'EOF'
#!/bin/sh
[ "$1 $2 $3" = "agents --json --all" ] || exit 1
cat "$FAKE_LIST"
EOF
cat >"$bin/lsof" <<'EOF'
#!/bin/sh
[ -n "${FAKE_LSOF:-}" ] || exit 1
for p in $FAKE_LSOF; do echo "$p"; done
EOF
cat >"$bin/ps" <<'EOF'
#!/bin/sh
case " $* " in (*" -p "*) ;; (*) exit 0 ;; esac
[ -n "${FAKE_PS:-}" ] && [ -f "$FAKE_PS" ] || { echo "ps: no stub" >&2; exit 1; }
cat "$FAKE_PS"
EOF
chmod +x "$bin/claude" "$bin/lsof" "$bin/ps"
PATH="$bin:$PATH"
export PATH
for c in claude lsof ps; do
    [ "$(command -v "$c")" = "$bin/$c" ] || { echo "FAIL the fake $c is not first on PATH"; exit 1; }
done
FAKE_LIST="$fixtures/working-busy.json"; export FAKE_LIST

wsid=c2a368ee-c513-484c-83d3-581830e209a5
tdir="$cfg/projects/-work-project"
out_file="$work/bsig1.output"
transcript() { # <age in seconds> [output file] -- a background command still running, then a call
    command rm -rf "$cfg/projects"; mkdir -p "$tdir"
    jq -cn --arg out "${2:-}" '
        def call($id): {type: "assistant", isSidechain: false, message: {role: "assistant",
            usage: {input_tokens: 2, cache_read_input_tokens: 9000, cache_creation_input_tokens: 0, output_tokens: 10},
            content: [{type: "tool_use", id: $id, name: "Bash"}]}};
        def result($id): {type: "user", isSidechain: false,
            message: {role: "user", content: [{type: "tool_result", tool_use_id: $id}]}};
        call("a"), (result("a") + {toolUseResult: ({backgroundTaskId: "bsig1", stdout: ""}
            + if $out == "" then {} else {backgroundOutputPath: $out} end)}),
        call("b"), result("b")' >"$tdir/$wsid.jsonl"
    t=$(($(date +%s) - $1))
    perl -e '$t = shift; utime $t, $t, @ARGV' "$t" "$tdir/$wsid.jsonl"
}
stub() { printf '%s\n' "$1" >"$work/ps.txt"; FAKE_PS="$work/ps.txt"; export FAKE_PS; }
holders() { FAKE_LSOF=$1; export FAKE_LSOF; }

# watch [option]... -- the polling loop, one poll, its exit status last and
# the seconds in its note masked.
watch() {
    { sh "$scripts/watch.sh" --id c2a368ee --interval 0 --timeout 0 "$@" </dev/null 2>&1; echo "rc $?"; } |
        sed 's/has not grown in [0-9][0-9]*s/has not grown in Ns/'
}

: >"$out_file"
runaway="  900   16:02:12   0.0 /bin/sh replay.sh
  901   16:02:11  99.8 awk -f replay.awk
  1   9-00:00:00   0.1 /sbin/launchd"
note="note the worker's own background command has run past 1800s while its transcript has not grown in Ns; the worker was left running"

# --- a runaway background command is reported (#309) --------------------------
# The #291 case: a replay script ran for 16 hours in the background, its awk
# at full CPU, and the worker wrote no row the whole time.
transcript 57600 "$out_file"
holders "900 901"
stub "$runaway"
check "runaway: the command's processes are named, with their time and CPU" "hang
cwd /work/project
background bsig1 pid 900 has run 16:02:12 at 0.0% CPU: /bin/sh replay.sh
background bsig1 pid 901 has run 16:02:11 at 99.8% CPU: awk -f replay.awk
$note
rc 0" "$(watch)"

# Only a holder past the limit is named; the shell and a fresh child differ.
stub "  900   16:02:12   0.0 /bin/sh replay.sh
  901      00:40  99.8 awk -f replay.awk"
check "runaway: a holder within the limit is not named" "hang
cwd /work/project
background bsig1 pid 900 has run 16:02:12 at 0.0% CPU: /bin/sh replay.sh
$note
rc 0" "$(watch)"

# A day or more in ps's etime reads as days.
stub "  900 1-02:00:00   3.0 /bin/sh replay.sh"
check "runaway: an etime in days is past the limit" "hang
cwd /work/project
background bsig1 pid 900 has run 1-02:00:00 at 3.0% CPU: /bin/sh replay.sh
$note
rc 0" "$(watch)"

# --background-limit sets the limit, for both the command and the transcript.
transcript 300 "$out_file"
stub "  900      05:00   0.0 /bin/sh replay.sh
  901      04:59  99.8 awk -f replay.awk"
check "runaway: --background-limit sets the limit" "hang
cwd /work/project
background bsig1 pid 900 has run 05:00 at 0.0% CPU: /bin/sh replay.sh
background bsig1 pid 901 has run 04:59 at 99.8% CPU: awk -f replay.awk
note the worker's own background command has run past 60s while its transcript has not grown in Ns; the worker was left running
rc 0" "$(watch --background-limit 60)"

# At the edge: a command that has run exactly the limit is past it, one a
# second short is not.
transcript 400 "$out_file"
stub "  900      05:00   0.0 /bin/sh replay.sh
  901      04:59  99.8 awk -f replay.awk"
check "edge: a command at exactly the limit is named, one a second short is not" "hang
cwd /work/project
background bsig1 pid 900 has run 05:00 at 0.0% CPU: /bin/sh replay.sh
note the worker's own background command has run past 300s while its transcript has not grown in Ns; the worker was left running
rc 0" "$(watch --background-limit 300)"
transcript 300 "$out_file"

# --- within the limit, a background command is still waited on (#295) ---------
check "within: a command and transcript within the limit are no hang" "working
cwd /work/project
rc 124" "$(watch)"
# A long command while the worker still writes rows, such as a suite run it
# waits beside, is no hang either.
transcript 10 "$out_file"
stub "$runaway"
check "within: a long command with a fresh transcript is no hang" "working
cwd /work/project
rc 124" "$(watch)"
# A quiet transcript with a command started within the limit is no hang.
transcript 57600 "$out_file"
stub "  900      05:00   0.0 /bin/sh replay.sh"
check "within: a quiet transcript and a recent command are no hang" "working
cwd /work/project
rc 124" "$(watch)"

# --- what cannot be named is waited on, as before ------------------------------
# A command that recorded no output file has no process to name.
transcript 57600
stub "$runaway"
check "no output file: waited on, as before" "working
cwd /work/project
rc 124" "$(watch)"
# ps cannot read the processes.
transcript 57600 "$out_file"
unset FAKE_PS
check "ps fails: waited on, as before" "working
cwd /work/project
rc 124" "$(watch)"
stub "$runaway"

# --- --file sees one snapshot and never reports hang ---------------------------
out=$(sh "$scripts/watch.sh" --id c2a368ee --file "$fixtures/working-busy.json" </dev/null 2>&1)
check "--file: no hang" "working
cwd /work/project" "$out"

check "--background-limit needs whole seconds" "Error: --background-limit needs whole seconds, not 'x'
rc 1" "$(watch --background-limit x)"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
