#!/bin/sh
# supervise-helpers.test.sh -- tests for the supervise skill's shared
# helpers: agents.sh (claude agents within a time limit) (#240),
# marker.sh (the checkout's worker marker), settle.sh (stop a
# worker and wait until it has settled) (#137), live.sh (which background
# sessions are live in a checkout), accept.sh (which next: step /supervise
# takes) (#115), park.sh (how a parked ticket and worker are told apart)
# (#158), transcript.sh (where a session's transcripts are) (#172),
# own-repo.sh (whether a path is a repo of its own) (#167), worktree.sh
# (a linked worktree and its main checkout) (#297) and
# distribution-repo.sh (a Distribution repo's path checks and state) (#209),
# github.sh (a repo's GitHub owner/name) (#288), public-paths.sh (local
# paths rewritten for a public ticket) (#348), background.sh (which
# background tasks a worker started and has not finished) (#248) and
# asked.sh (the question a job waits on, from its state.json) (#294).
#
# Sources each helper and runs its function against a scratch repo and a
# fake `claude` first on PATH. The fake logs each call and answers
# `agents --json --all` with the next of the lists agents.1, agents.2, ...
# in its folder, staying on the last, and fails when FAKE_AGENTS_FAIL is
# set. With FAKE_AGENTS_HANG=N, its first N such calls print part of a
# list, ignore TERM, ALRM, HUP and INT, and sleep for 601 seconds
# through hang-sleep, a link to sleep in this run's folder, so the checks
# count and kill only this run's hung call, never a parallel run's (#250).
# With each list N it writes roster.N, when there is one, as the daemon's
# roster file, so the roster changes with the list. The
# settle-time case runs on a fake `date` and `sleep` (#92). Touches
# nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise-helpers.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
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

unset MP_SUPERVISE_HELD FAKE_AGENTS_FAIL FAKE_AGENTS_HANG MP_AGENTS_TIMEOUT CLAUDE_CODE_SESSION_ATTENDED MP_SESSION_TITLE

# --- fake claude -----------------------------------------------------------
mkdir -p "$work/bin" "$work/lists"
cat >"$work/bin/claude" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$work/claude-calls"
case "\$*" in
    "agents --json --all")
        [ -z "\${FAKE_AGENTS_FAIL:-}" ] || exit 1
        if [ -n "\${FAKE_AGENTS_HANG:-}" ]; then
            h=\$(command cat "$work/hangs" 2>/dev/null || echo 0)
            if [ "\$h" -lt "\$FAKE_AGENTS_HANG" ]; then
                echo \$((h + 1)) >"$work/hangs"
                trap '' TERM ALRM HUP INT
                printf '[{"partial'
                "$work/hang-sleep" 601
            fi
        fi
        n=\$(command cat "$work/count" 2>/dev/null || echo 0)
        n=\$((n + 1))
        [ -f "$work/lists/agents.\$n" ] || n=\$((n - 1))
        echo "\$n" >"$work/count"
        [ ! -f "$work/lists/roster.\$n" ] || command cp -f "$work/lists/roster.\$n" "$work/roster.json"
        command cat "$work/lists/agents.\$n" ;;
    stop\ *) ;;
    *) echo "fake claude: unexpected \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/claude"
ln -s /bin/sleep "$work/hang-sleep"
# This run's hung calls: their pids, how many run, and kill them.
hung_pids() { ps -axo pid=,command= | awk -v c="$work/hang-sleep 601" '{ p = $1; sub(/^ *[0-9]+ /, ""); if ($0 == c) print p }'; }
hung_count() { hung_pids | wc -l | tr -d ' '; }
hung_kill() { for p in $(hung_pids); do kill -9 "$p" 2>/dev/null; done; }
PATH="$work/bin:$PATH"
[ "$(command -v claude)" = "$work/bin/claude" ] || {
    echo "FAIL the fake claude is not the one found; not running the rest"
    exit 1
}

# The settle-time case runs on a fake clock (#92). It is on PATH only
# inside on_clock, since the hung-read fake sleeps for real.
. "$root/tests/fake-clock.sh"
fake_clock_install "$work/clock"
[ "$(PATH="$work/clock:$PATH" command -v date) $(PATH="$work/clock:$PATH" command -v sleep)" = "$work/clock/date $work/clock/sleep" ] || {
    echo "FAIL the fake clock is not first on PATH; not running the rest"
    exit 1
}

# lists <json>...: the lists the fake answers, in order.
lists() {
    command rm -f "$work"/lists/agents.* "$work"/lists/roster.* "$work/roster.json" "$work/count" "$work/claude-calls" "$work/hangs"
    i=0
    for l in "$@"; do
        i=$((i + 1))
        printf '%s\n' "$l" >"$work/lists/agents.$i"
    done
}
# rosters <json>...: the roster files written with lists 1, 2, ..., in order.
rosters() {
    i=0
    for r in "$@"; do
        i=$((i + 1))
        printf '%s\n' "$r" >"$work/lists/roster.$i"
    done
}
held='{"workers":{"c2a368ee":{"pid":202}}}'
freed='{"workers":{"0ca7d123":{"pid":303}}}'
row() { printf '[{"kind":"background","id":"c2a368ee","state":"%s","pid":%s}]' "$1" "$2"; }

# --- agents.sh -------------------------------------------------------------
. "$scripts/agents.sh"

check "agents limit: unset reads as 60" "60" "$(unset MP_AGENTS_TIMEOUT; agents_limit)"
check "agents limit: a whole number is kept" "5" "$(export MP_AGENTS_TIMEOUT=5; agents_limit)"
for bad in abc 0 05 -3 1.5; do
    check "agents limit: '$bad' reads as 60" "60" "$(export MP_AGENTS_TIMEOUT=$bad; agents_limit)"
done
lists '[{"id":"a1"}]'
out=$(agents_list); rc=$?
check "agents list: an answer is printed" '[{"id":"a1"}]' "$out"
check "agents list: an answer returns 0" "0" "$rc"
out=$( (export FAKE_AGENTS_FAIL=1; agents_list) ); rc=$?
check "agents list: a failed call returns its status" "1" "$rc"
# Inside a background job, as state.sh's gather runs it, a failed call
# still returns its status: `command cat` there once ended the function
# with cat's 0.
# The bug needs a function as the background job, as gather is.
bg_read() { x=$(agents_list 2>/dev/null); echo $? >"$work/bg-rc"; }
FAKE_AGENTS_FAIL=1; export FAKE_AGENTS_FAIL
bg_read &
wait $!
unset FAKE_AGENTS_FAIL
check "agents list: a failed call in a background job returns its status" "1" "$(command cat "$work/bg-rc")"
# A call that hangs and ignores every signal but KILL is ended at the
# limit. Timed through a 2>&1 capture, so a process left holding the pipe
# would show as a long wait.
lists '[{"id":"a1"}]'
t0=$(date +%s)
out=$( (export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=1; agents_list 2>&1; echo "rc=$?") )
t1=$(date +%s)
check "agents list: a hung call returns 124 and prints nothing" "rc=124" "$out"
check "agents list: a hung call ends within the limit and a second" "yes" "$( [ $((t1 - t0)) -le 2 ] && echo yes || echo "no, $((t1 - t0))s")"
check "agents list: nothing of the hung call is left running" "0" "$(hung_count)"
# Stopping the reader (a TERM to the perl parent, as a stopped watch sends)
# ends the hung call too: it runs in a process group of its own, which a
# signal to the caller's group does not reach.
lists '[{"id":"a1"}]'
(export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=30; agents_list >/dev/null 2>&1) &
reader=$!
i=0
while [ "$i" -lt 50 ] && [ "$(hung_count)" -eq 0 ]; do sleep 0.1; i=$((i + 1)); done
pkill -TERM -P "$reader" perl
wait "$reader"
sleep 1
check "agents list: a TERM to the reader ends the hung call" "0" "$(hung_count)"
hung_kill
out=$( (export FAKE_AGENTS_HANG=1 MP_AGENTS_TIMEOUT=1; agents_list >/dev/null; agents_list) )
check "agents list: the call after a hung one answers" '[{"id":"a1"}]' "$out"
# Every script reads the list through agents_list: a call of its own has
# no time limit.
raw=$(grep -rnE --include='*.sh' '(^|[;&|(])[[:space:]]*([A-Za-z_]+=[^[:space:]]+[[:space:]]+)*(command[[:space:]]+)?claude[[:space:]]+agents' "$root/plugins" | grep -v '^[^:]*/agents\.sh:' | grep -v '^[^:]*:[0-9]*:[[:space:]]*#')
check "agents list: no script calls claude agents on its own" "" "$raw"

# --- marker.sh -------------------------------------------------------------
. "$scripts/marker.sh"

git init -q "$work/repo"
repo=$(CDPATH= cd -- "$work/repo" && pwd -P)
check "marker_path names the checkout's git dir" "$repo/.git/mp-supervise-worker" "$(marker_path "$repo")"
mkdir "$work/repo/sub"
check "marker_path from a folder inside the checkout" "$repo/.git/mp-supervise-worker" "$(marker_path "$repo/sub")"
mkdir "$work/plain"
out=$(marker_path "$work/plain" 2>/dev/null); rc=$?
check "marker_path outside a checkout fails" "1 " "$([ "$rc" -ne 0 ] && echo 1) $out"
err=$(marker_path "$work/plain" 2>&1 >/dev/null)
check "marker_path leaves git's error on stderr for the caller" "yes" "$([ -n "$err" ] && echo yes)"
printf 'c2a368ee\ndistribution /d\n' >"$work/m1"
printf 'c2a368ee\ndistribution\n' >"$work/m2"
printf 'c2a368ee\ndistributions /x\n' >"$work/m3"
check "marker_holder prints the first line" "c2a368ee" "$(marker_holder "$work/m1")"
check "marker_field prints a field's value" "0 /d" "$(v=$(marker_field "$work/m1" distribution); echo "$? $v")"
check "marker_field prints a bare field as empty" "0 " "$(v=$(marker_field "$work/m2" distribution); echo "$? $v")"
check "marker_field fails with no such line, a longer key included" "1 " "$(v=$(marker_field "$work/m3" distribution); echo "$? $v")"
check "marker_record_path names the worker's launch record" "$repo/.git/mp-supervise-launch-c2a368ee" "$(marker_record_path "$repo" c2a368ee)"
# marker_launch_dist: the marker while it names the worker, else the record.
mk=$(marker_path "$repo"); rec=$(marker_record_path "$repo" c2a368ee)
ld() { v=$(marker_launch_dist "$repo" c2a368ee); echo "$? $v"; }
check "marker_launch_dist: neither marker nor record fails" "1 " "$(ld)"
printf 'distribution /r\n' >"$rec"
check "marker_launch_dist: the record with no marker" "0 /r" "$(ld)"
printf 'c2a368ee\ndistribution /m\n' >"$mk"
check "marker_launch_dist: the marker wins over the record" "0 /m" "$(ld)"
printf '7a6a0741\ndistribution /o\n' >"$mk"
check "marker_launch_dist: another worker's marker is passed over" "0 /r" "$(ld)"
printf 'c2a368ee\n' >"$mk"
command rm -f "$rec"
check "marker_launch_dist: a marker with no distribution line and no record fails" "1 " "$(ld)"
command rm -f "$mk"
# From a linked worktree, the marker and the launch record are the main
# git folder's, as the Project folder reads them (#287).
git -C "$repo" -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$repo" worktree add -q "$work/wt" 2>/dev/null
wt=$(CDPATH= cd -- "$work/wt" && pwd -P)
check "marker_path from a linked worktree names the main git folder's" "$mk" "$(marker_path "$wt")"
check "marker_record_path from a linked worktree names the main git folder's" "$rec" "$(marker_record_path "$wt" c2a368ee)"
printf 'distribution /r\n' >"$rec"
check "marker_launch_dist from a linked worktree reads the Project's record" "0 /r" "$(v=$(marker_launch_dist "$wt" c2a368ee); echo "$? $v")"
printf 'c2a368ee\ndistribution /m\n' >"$mk"
check "marker_launch_dist from a linked worktree reads the Project's marker" "0 /m" "$(v=$(marker_launch_dist "$wt" c2a368ee); echo "$? $v")"
command rm -f "$mk" "$rec"
# marker_dist: the launch's Distribution repo, else origin's (#287).
# distribution.sh is a stub here: it prints $FAKE_ORIGIN_DIST, or fails.
cat >"$work/distribution.sh" <<'EOF'
#!/bin/sh
[ -z "${FAKE_ORIGIN_FAIL:-}" ] || { echo "stub failed" >&2; exit 1; }
printf '%s' "${FAKE_ORIGIN_DIST:-}"
[ -z "${FAKE_ORIGIN_DIST:-}" ] || echo
EOF
md() { # <dir> <id>
    if marker_dist "$1" "$2" "$work/distribution.sh" 2>/dev/null; then rc=0; else rc=$?; fi
    echo "$rc $marker_dist_from [$marker_dist_repo]"
}
check "marker_dist: with no record, origin's" "0 origin [/o]" "$( (export FAKE_ORIGIN_DIST=/o; md "$repo" c2a368ee) )"
check "marker_dist: with no record and none on origin, none" "0 origin []" "$(md "$repo" c2a368ee)"
check "marker_dist: a failed origin read fails, naming origin" "1 origin []" "$( (export FAKE_ORIGIN_FAIL=1; md "$repo" c2a368ee) )"
printf 'distribution /r\n' >"$rec"
check "marker_dist: the launch record wins over origin" "0 launch [/r]" "$( (export FAKE_ORIGIN_DIST=/o; md "$repo" c2a368ee) )"
check "marker_dist: the launch record from a linked worktree" "0 launch [/r]" "$( (export FAKE_ORIGIN_DIST=/o; md "$wt" c2a368ee) )"
check "marker_dist: the launch record is read without origin" "0 launch [/r]" "$( (export FAKE_ORIGIN_FAIL=1; md "$repo" c2a368ee) )"
printf 'distribution\n' >"$rec"
check "marker_dist: a record naming none is none, not origin's" "0 launch []" "$( (export FAKE_ORIGIN_DIST=/o; md "$repo" c2a368ee) )"
printf 'c2a368ee\ndistribution /m\n' >"$mk"
check "marker_dist: the marker naming the worker" "0 launch [/m]" "$( (export FAKE_ORIGIN_DIST=/o; md "$wt" c2a368ee) )"
check "marker_dist: no worker id reads origin" "0 origin [/o]" "$( (export FAKE_ORIGIN_DIST=/o; md "$repo" "") )"
command rm -f "$mk" "$rec"
git -C "$repo" worktree remove --force "$wt"
check "marker_line: a key and value, or a bare key" "distribution /d
distribution" "$(marker_line distribution /d; marker_line distribution "")"
marker_write "$work/w1" c2a368ee distribution /d
marker_write "$work/w2" c2a368ee distribution
check "marker_write: the id, then the line, read back by marker_field" "c2a368ee 0 /d c2a368ee 0 " \
    "$(marker_holder "$work/w1") $(v=$(marker_field "$work/w1" distribution); echo "$? $v") $(marker_holder "$work/w2") $(v=$(marker_field "$work/w2" distribution); echo "$? $v")"
check "marker_write: fails when the file cannot be written" "1" "$(marker_write "$work/nodir/m" x distribution 2>/dev/null; echo $?)"
# With no KEY, the marker names the worker alone: no `distribution` line,
# which marker_launch_dist reads as a launch that recorded nothing (#299).
marker_write "$work/w3" c2a368ee
check "marker_write: with no key, the id alone, with no distribution line" "c2a368ee
1" "$(command cat "$work/w3"; marker_field "$work/w3" distribution >/dev/null; echo $?)"
marker_write "$work/w4" c2a368ee "" /ignored
check "marker_write: with an empty key, the id alone" "c2a368ee" "$(command cat "$work/w4")"
check "marker_write: with no key, fails when the file cannot be written" "1" \
    "$(marker_write "$work/nodir/m" x 2>/dev/null; echo $?)"

# --- settle.sh -------------------------------------------------------------
. "$scripts/settle.sh"

lists "$(row running 101)" "$(row stopped null)"
out=$(stop_and_settle c2a368ee 60 0 300 settle_row); rc=$?
check "stopped ends the wait" "0 stopped" "$rc $out"
check "the stop comes before the first read" "stop c2a368ee" "$(head -n 1 "$work/claude-calls")"

lists '[]'
out=$(stop_and_settle c2a368ee 60 0 300 settle_row); rc=$?
check "a session no longer listed is gone" "0 gone" "$rc $out"

lists "$(row done null)"
out=$(stop_and_settle c2a368ee 0 0 300 settle_row); rc=$?
check "no pid for the settle time reads as stopped" "0 stopped" "$rc $out"

# A pid showing again starts the settle time over: with a 1-second settle,
# nopid, pid, nopid, nopid ends only after the pid. On the fake clock the
# reads land at 0, 1, 2 and 3 seconds, and the no-pid row read again at 2
# has lasted 1 second at 3.
lists "$(row done null)" "$(row running 101)" "$(row done null)"
out=$(on_clock stop_and_settle c2a368ee 1 1 300 settle_row); rc=$?
reads=$(grep -c '^agents' "$work/claude-calls")
check "a pid showing again restarts the settle time" "0 stopped 4 reads 3s" "$rc $out $reads reads $(clock_slept)s"

lists "$(row running 101)"
out=$(stop_and_settle c2a368ee 60 0 0 settle_row); rc=$?
check "a session not seen to stop times out" "1 session c2a368ee was not stopped 0s after claude stop" "$rc $out"

lists "$(row running 101)"
out=$(FAKE_AGENTS_FAIL=1; export FAKE_AGENTS_FAIL; stop_and_settle c2a368ee 60 0 300 settle_row); rc=$?
check "a failed agents read is reported" "1 claude agents --json --all failed, so session c2a368ee's state is unknown" "$rc $out"
# A read that hangs past the limit counts as one failed poll (#240): the
# next read decides, and only reads hung that many times in a row fail.
lists "$(row stopped null)"
out=$( (export FAKE_AGENTS_HANG=2 MP_AGENTS_TIMEOUT=1; stop_and_settle c2a368ee 60 0 300 settle_row) ); rc=$?
check "a hung agents read is read again" "0 stopped" "$rc $out"
lists "$(row stopped null)"
t0=$(date +%s)
out=$( (export FAKE_AGENTS_HANG=9 MP_AGENTS_TIMEOUT=1; stop_and_settle c2a368ee 60 0 300 settle_row 2>&1) ); rc=$?
t1=$(date +%s)
check "agents reads hung 3 times in a row are reported" "1 claude agents --json --all did not answer in 1s, 3 times in a row, so session c2a368ee's state is unknown" "$rc $out"
check "hung agents reads end the wait within their limits" "yes" "$( [ $((t1 - t0)) -le 5 ] && echo yes || echo "no, $((t1 - t0))s")"

lists 'not json'
out=$(stop_and_settle c2a368ee 60 0 300 settle_row); rc=$?
check "an unreadable list is reported" "1 claude agents --json --all printed no list jq could read, so session c2a368ee's state is unknown" "$rc $out"

# The daemon lets the job go a moment after `claude agents` shows it
# stopped, and a resume in that moment starts a copy (#185). So a session
# the roster still lists is not settled yet, whichever way it was read as
# stopped, and the wait goes on until the roster drops it.
lists "$(row stopped null)" "$(row stopped null)" "$(row stopped null)"
rosters "$held" "$held" "$freed"
out=$(stop_and_settle c2a368ee 60 0 300 settle_row "$work/roster.json"); rc=$?
check "stopped waits until the roster drops the job" "0 stopped 3" "$rc $out $(grep -c '^agents' "$work/claude-calls")"

lists "$(row done null)" "$(row done null)"
rosters "$held" "$freed"
out=$(stop_and_settle c2a368ee 0 0 300 settle_row "$work/roster.json"); rc=$?
check "the settle time's stopped waits for the roster too" "0 stopped 2" "$rc $out $(grep -c '^agents' "$work/claude-calls")"

lists "$(row stopped null)"
rosters "$held"
out=$(stop_and_settle c2a368ee 60 0 0 settle_row "$work/roster.json"); rc=$?
check "a job the roster keeps is stopped at the timeout" "0 stopped" "$rc $out"

lists "$(row stopped null)" "$(row stopped null)"
rosters 'not json' "$freed"
out=$(stop_and_settle c2a368ee 60 0 300 settle_row "$work/roster.json"); rc=$?
check "an unreadable roster is read again" "0 stopped 2" "$rc $out $(grep -c '^agents' "$work/claude-calls")"

lists "$(row stopped null)"
out=$(stop_and_settle c2a368ee 60 0 300 settle_row "$work/roster.json"); rc=$?
check "no roster file means no daemon holds the job" "0 stopped" "$rc $out"

lists "$(row stopped null)"
rosters '{"proto":1}'
out=$(stop_and_settle c2a368ee 60 0 300 settle_row "$work/roster.json"); rc=$?
check "a roster with no workers holds no job" "0 stopped" "$rc $out"

lists "$(row stopped null)"
rosters '{"workers":[]}'
out=$(stop_and_settle c2a368ee 60 0 300 settle_row "$work/roster.json"); rc=$?
check "a roster whose workers is no object holds no job" "0 stopped" "$rc $out"

# Only a stop waits for the roster: gone and a caller's own word end the
# wait as they did.
lists '[]'
rosters "$held"
out=$(stop_and_settle c2a368ee 60 0 300 settle_row "$work/roster.json"); rc=$?
check "gone does not wait for the roster" "0 gone" "$rc $out"

# A caller's own verdict: any word but pid and nopid ends the wait with it.
mine() { echo "others somewhere"; }
lists "$(row running 101)"
out=$(stop_and_settle c2a368ee 60 0 300 mine); rc=$?
check "a caller's verdict word ends the wait" "0 others somewhere" "$rc $out"

# --- live.sh ---------------------------------------------------------------
. "$scripts/live.sh"

# bg <id> <cwd> <state json> <pid json> [kind]: one claude agents row.
bg() { printf '{"id":"%s","kind":"%s","cwd":"%s","state":%s,"pid":%s}' "$1" "${5:-background}" "$2" "$3" "$4"; }
d=/w/proj
agents="[$(bg a1 $d '"working"' 11),$(bg a2 $d '"stopped"' null),$(bg a3 $d '"done"' null),$(bg a4 $d '"done"' 14),$(bg a5 $d null null),$(bg a6 /w/other '"working"' 16),$(bg a7 $d '"working"' 17 interactive),$(bg a8 $d '"blocked"' null)]"
out=$(live_others "$agents" "$d"); rc=$?
check "live: working, done with a pid, unknown and blocked count; stopped, done with no pid, another folder and an interactive row do not" \
    "0 a1 (working), a4 (done), a5 (unknown), a8 (blocked)" "$rc $out"
out=$(live_others "[$(bg a2 $d '"stopped"' null)]" "$d"); rc=$?
check "live: none live prints nothing" "0 " "$rc $out"
out=$(live_others "[]" "$d"); rc=$?
check "live: an empty list prints nothing" "0 " "$rc $out"
live_others "not json" "$d" >/dev/null; rc=$?
check "live: a list jq cannot read fails" "fail" "$([ $rc -ne 0 ] && echo fail || echo ok)"
out=$(printf '%s' "$agents" | jq -c "$live_def [.[] | select(live) | .id]")
check "live: live_def works inside a caller's own jq" '["a1","a4","a5","a6","a8"]' "$out"

# The rule lives only in live.sh: no script carries its own copy (#115).
skills="$root/plugins/mp-ported-skills/skills"
copies=$(grep -l '.state != "done" or .pid != null' "$skills"/*/scripts/*.sh | sed "s|$skills/||")
check "live: the rule is written only in live.sh" "supervise/scripts/live.sh" "$copies"
for f in supervise/scripts/launch.sh supervise/scripts/resume.sh resuming/scripts/state.sh; do
    grep -q 'live\.sh"' "$skills/$f"; rc=$?
    check "live: $f sources live.sh" 0 "$rc"
done

# --- accept.sh -------------------------------------------------------------
. "$scripts/accept.sh"

check "accept: case 2 names its ticket" 12 \
    "$(accept_step '2 /implement #12 (you type it): #12 Do a thing')"
check "accept: case 1 with only an in-motion parent takes its ready-for-agent child" 41 \
    "$(accept_step '1 work in flight: in motion #40 Supervise; next child #41 (ready-for-agent, /implement #41, you type it)')"
check "accept: case 1 with git work before the parent is not taken" "" \
    "$(accept_step '1 work in flight: 2 uncommitted paths, in motion #40 Supervise; next child #41 (ready-for-agent, /implement #41, you type it)')"
check "accept: a ready-for-human child is not taken" "" \
    "$(accept_step '1 work in flight: in motion #40 Supervise; next child #41 (ready-for-human, by hand)')"
check "accept: case 3 is not taken" "" \
    "$(accept_step '3 /triage (you type it): 1 unlabelled')"
check "hand: a ready-for-human child with only its parent in flight" 41 \
    "$(hand_step '1 work in flight: in motion #40 Supervise; next child #41 (ready-for-human, by hand): t41')"
check "hand: a not-ready child with only its parent in flight" 41 \
    "$(hand_step '1 work in flight: in motion #40 Supervise; next child #41 (not ready): t41')"
check "hand: git work before the parent" "" \
    "$(hand_step '1 work in flight: 1 unpushed commits, in motion #40 Supervise; next child #41 (ready-for-human, by hand): t41')"
check "hand: a second in-motion ticket" "" \
    "$(hand_step '1 work in flight: in motion #39 a; #40 Supervise; next child #41 (ready-for-human, by hand): t41')"
check "hand: a ready-for-agent child is accept_step's" "" \
    "$(hand_step '1 work in flight: in motion #40 Supervise; next child #41 (ready-for-agent, /implement #41, you type it): t41')"

# The patterns live only in accept.sh: step.sh and state.sh both use it.
copies=$(grep -l '\[^;\]\*; next child' "$skills"/*/scripts/*.sh | sed "s|$skills/||")
check "accept: the patterns are written only in accept.sh" "supervise/scripts/accept.sh" "$copies"
for f in supervise/scripts/step.sh resuming/scripts/state.sh; do
    grep -q 'accept\.sh"' "$skills/$f"; rc=$?
    check "accept: $f sources accept.sh" 0 "$rc"
done

# --- park.sh ---------------------------------------------------------------
. "$scripts/park.sh"
parked() { jq -rn --arg b "$1" "$park_def"'$b | parked'; }
check "park: the heading alone" true "$(parked "$park_heading")"
check "park: the heading after blank lines, with its question" true "$(parked "
$park_heading: which name?")"
check "park: a longer word is not the heading" false "$(parked "${park_heading}ness")"
check "park: the heading inside a line is not" false "$(parked "Not $park_heading")"
record() { jq -rn --arg b "$1" "$park_record_def"'$b | run_record'; }
check "park: a supervised run record" true "$(record '## Supervised run of #158
- worker: abc')"
check "park: a hand run record" true "$(record '## Hand run of #7')"
check "park: a comment naming a run record is not one" false "$(record 'See ## Supervised run of #158')"
out=$(printf '%s\n' 'Done.' '**Parked: first?**' 'mid Parked: no' '`Parked: which name?`  ' | sed -n "$park_line_sed")
check "park: park_line_sed prints each question, less its markdown" "first?
which name?" "$out"
check "park: park_question takes the last, less its markdown" "which name?" \
    "$(jq -rn --arg t "$(printf '%s\n' '**Parked: first?**' '`Parked: which name?`')" "$park_question_def"'$t | park_question')"
check "park: park_question with no Parked: line" null "$(jq -rn "$park_question_def"'"Done." | park_question')"

# --- transcript.sh -----------------------------------------------------------
. "$scripts/transcript.sh"
tof() { # <session id>: transcript_of's status and output
    out=$(transcript_of "$1"); printf '%s %s' "$?" "$out"
}
tcfg="$work/tcfg"
mkdir -p "$tcfg/projects/-work-project" "$tcfg/projects/-work-project--claude-worktrees-x"
: >"$tcfg/projects/-work-project--claude-worktrees-x/s1.jsonl"
mkdir -p "$tcfg/projects/-work-project/s2.jsonl"
check "transcript: found in any project folder" "0 $tcfg/projects/-work-project--claude-worktrees-x/s1.jsonl" \
    "$(CLAUDE_CONFIG_DIR=$tcfg; tof s1)"
check "transcript: none found prints nothing, status 1" "1 " "$(CLAUDE_CONFIG_DIR=$tcfg; tof s9)"
check "transcript: a folder of that name is not one" "1 " "$(CLAUDE_CONFIG_DIR=$tcfg; tof s2)"
check "transcript: an empty id finds none" "1 " "$(CLAUDE_CONFIG_DIR=$tcfg; tof '')"
check "transcript: subagents beside the main one" "$tcfg/projects/-w/s1/subagents" \
    "$(transcript_subagents_dir "$tcfg/projects/-w/s1.jsonl")"
# prompt_row (#321): a user row not marked meta that is no background
# agent's report. A tool-result row is one too; a caller that needs text
# tests for it beside.
prow() { # <row json>: prompt_row's answer for it
    printf '%s\n' "$1" | jq "${transcript_prompt_row_def:-}"'prompt_row' 2>&1
}
check "prompt_row: a typed prompt" true "$(prow '{"type":"user","message":{"content":"hi"}}')"
check "prompt_row: a meta row is not one" false "$(prow '{"type":"user","isMeta":true,"message":{"content":"hi"}}')"
check "prompt_row: an agent's report is not one" false \
    "$(prow '{"type":"user","origin":{"kind":"task-notification"},"message":{"content":"<task-notification>"}}')"
check "prompt_row: another origin is one" true "$(prow '{"type":"user","origin":{"kind":"human"},"message":{"content":"hi"}}')"
check "prompt_row: an assistant row is not one" false "$(prow '{"type":"assistant","message":{"content":"hi"}}')"
check "prompt_row: a tool result is one" true \
    "$(prow '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}')"
# The test lives in transcript.sh alone: a copy elsewhere can drift from it.
# background.sh's == test selects the reports and is not a copy.
raw=$(grep -rnE --include='*.sh' '!=[[:space:]]*"task-notification"|"task-notification"[[:space:]]*[|)]*[[:space:]]*\|[[:space:]]*not' "$scripts" | grep -v '^[^:]*/transcript\.sh:' | grep -v '^[^:]*:[0-9]*:[[:space:]]*#')
check "prompt_row: no supervise script writes the test itself" "" "$raw"

# --- own-repo.sh -------------------------------------------------------------
. "$scripts/own-repo.sh"
own() { # <dir>: own_repo_top's output and status
    out=$(own_repo_top "$1"); printf '%s %s' "$?" "$out"
}
mkdir -p "$work/own/repo/sub" "$work/own/plain"
git -C "$work/own/repo" init -q
ln -s "$work/own/repo" "$work/own/link"
check "own-repo: a repo's top passes, resolved" "0 $work/own/repo" "$(own "$work/own/repo")"
check "own-repo: a symlink to a repo's top passes, resolved" "0 $work/own/repo" "$(own "$work/own/link")"
check "own-repo: a relative path to a repo's top passes, resolved" "0 $work/own/repo" "$(cd "$work/own/plain" && own ../repo)"
check "own-repo: a plain folder inside a repo fails" "1 " "$(own "$work/own/repo/sub")"
check "own-repo: a folder in no repo fails" "1 " "$(own "$work/own/plain")"
check "own-repo: a missing folder fails" "1 " "$(own "$work/own/gone")"

# --- worktree.sh (#297) ------------------------------------------------------
# Whether a folder is in a linked worktree, and its repo's main checkout.
. "$scripts/worktree.sh"
wl() { # <dir>: worktree_linked's status and output
    out=$(worktree_linked "$1"); printf '%s %s' "$?" "$out"
}
wm() { # <dir>: worktree_main's status and output
    out=$(worktree_main "$1" 2>/dev/null); printf '%s %s' "$?" "$out"
}
wg() { git -C "$work/wt/main" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
mkdir -p "$work/wt/main/sub" "$work/wt/plain"
git -C "$work/wt/main" init -q -b main
wg commit --allow-empty -m seed
wg worktree add "$work/wt/linked" -b linked
mkdir -p "$work/wt/linked/sub"
check "worktree: the main checkout is not linked" "1 " "$(wl "$work/wt/main")"
check "worktree: a subfolder of the main checkout is not linked" "1 " "$(wl "$work/wt/main/sub")"
check "worktree: a linked worktree is linked" "0 " "$(wl "$work/wt/linked")"
check "worktree: a subfolder of a linked worktree is linked" "0 " "$(wl "$work/wt/linked/sub")"
check "worktree: a folder in no repo is neither" "2 " "$(wl "$work/wt/plain")"
check "worktree: a missing folder is neither" "2 " "$(wl "$work/wt/gone")"
check "worktree: the main checkout's main checkout" "0 $work/wt/main" "$(wm "$work/wt/main")"
check "worktree: a subfolder's main checkout is its top" "0 $work/wt/main" "$(wm "$work/wt/main/sub")"
check "worktree: a linked worktree's main checkout" "0 $work/wt/main" "$(wm "$work/wt/linked")"
check "worktree: a linked worktree's subfolder's main checkout" "0 $work/wt/main" "$(wm "$work/wt/linked/sub")"
check "worktree: a folder in no repo has none" "1 " "$(wm "$work/wt/plain")"
check "worktree: no error text of its own" "" "$(worktree_main "$work/wt/plain" 2>&1 | grep -v '^fatal: ')"
# A caller that names its own git (worktree_git, marker_git) has it run in
# place of the git on PATH, here a fake that fails (#298).
# The real git, not worker-bin's wrapper, which a worker-style run puts
# first on PATH and which would find the fake git again.
real_git=$(PATH=$(printf '%s\n' "$PATH" | tr : '\n' | grep -v '/worker-bin$' | paste -sd : -) && command -v git)
mkdir -p "$work/failbin"
printf '#!/bin/sh\nexit 1\n' >"$work/failbin/git"
chmod +x "$work/failbin/git"
on_failbin() { (PATH="$work/failbin:$PATH" && "$@"); }
check "caller git: the fake git on PATH is the one found" "$work/failbin/git" "$(on_failbin command -v git)"
check "caller git: without worktree_git, the git on PATH runs" "2 " "$(on_failbin wl "$work/wt/linked")"
check "caller git: worktree_linked runs worktree_git" "0 " "$(worktree_git=$real_git && on_failbin wl "$work/wt/linked")"
check "caller git: worktree_main runs worktree_git" "0 $work/wt/main" "$(worktree_git=$real_git && on_failbin wm "$work/wt/linked")"
check "caller git: without marker_git, the git on PATH runs" "1" "$(on_failbin marker_path "$work/wt/linked" >/dev/null 2>&1; echo $?)"
check "caller git: marker_path runs marker_git" "$(marker_path "$work/wt/main")" \
    "$(marker_git=$real_git && on_failbin marker_path "$work/wt/linked")"
check "caller git: marker_record_path runs marker_git" "$(marker_record_path "$work/wt/main" c2a368ee)" \
    "$(marker_git=$real_git && on_failbin marker_record_path "$work/wt/linked" c2a368ee)"
# The linked-worktree test is written once: no other script compares a
# folder's git folder with its common git folder itself.
check "worktree: no script compares --git-dir with --git-common-dir but worktree.sh" "" \
    "$(grep -l -e '--git-dir --git-common-dir' "$root/plugins/mp-ported-skills/skills"/*/scripts/*.sh \
        "$root/plugins/mp-ported-skills/scripts"/*.sh | grep -v '/worktree\.sh$')"
# distribution_check calls worktree_linked, so every script that sources
# distribution-repo.sh sources worktree.sh too.
for f in $(grep -l '/distribution-repo\.sh"$' "$root/plugins/mp-ported-skills/skills"/*/scripts/*.sh); do
    grep -q '/worktree\.sh"$' "$f"; rc=$?
    check "worktree: ${f#"$root/plugins/mp-ported-skills/skills/"} sources worktree.sh" 0 "$rc"
done

# --- distribution-repo.sh -----------------------------------------------------
. "$scripts/distribution-repo.sh"
dcheck() { # <path> <project top>: distribution_check's output and status
    out=$(distribution_check "$1" "$2"); printf '%s %s' "$?" "$out"
}
dg() { git -C "$work/drepo/r" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
mkdir -p "$work/drepo/r/sub" "$work/drepo/proj"
git -C "$work/drepo/r" init -q -b main
git -C "$work/drepo/proj" init -q -b main
dg commit --allow-empty -m seed
dg worktree add "$work/drepo/linked" -b linked
ln -s "$work/drepo/r" "$work/drepo/link"
check "distribution: a repo's top passes, silent" "0 " "$(dcheck "$work/drepo/r" "$work/drepo/proj")"
check "distribution: a symlink to a repo's top passes" "0 " "$(dcheck "$work/drepo/link" "$work/drepo/proj")"
check "distribution: a missing folder" "1 missing" "$(dcheck "$work/drepo/gone" "$work/drepo/proj")"
check "distribution: a plain folder inside a repo is not its top" "1 not-top" "$(dcheck "$work/drepo/r/sub" "$work/drepo/proj")"
check "distribution: a folder in no repo is not a top" "1 not-top" "$(dcheck "$work/own/plain" "$work/drepo/proj")"
check "distribution: a linked worktree" "1 linked-worktree" "$(dcheck "$work/drepo/linked" "$work/drepo/proj")"
check "distribution: the Project's own repo" "1 own-repo" "$(dcheck "$work/drepo/r" "$work/drepo/r")"
check "distribution: the Project's own repo, by a symlink" "1 own-repo" "$(dcheck "$work/drepo/link" "$work/drepo/r")"

dstate() { # <dir>: distribution_state's status and variables
    distribution_state "$1"; printf '%s %s %s %s %s' "$?" "$distribution_branch" "$distribution_default" "$distribution_dirty" "$distribution_unpushed"
}
check "distribution state: clean, no remote" "0 main main 0 0" "$(dstate "$work/drepo/r")"
echo x >"$work/drepo/r/a"; echo y >"$work/drepo/r/b"
check "distribution state: uncommitted paths counted" "0 main main 2 0" "$(dstate "$work/drepo/r")"
command rm -f "$work/drepo/r/a" "$work/drepo/r/b"
git init -q --bare "$work/drepo/r.git"
dg remote add origin "$work/drepo/r.git"
dg push -u origin main
dg remote set-head origin main
dg commit --allow-empty -m wip
check "distribution state: commits no remote holds counted" "0 main main 0 1" "$(dstate "$work/drepo/r")"
dg checkout -b topic
check "distribution state: the branch against origin's default" "0 topic main 0 1" "$(dstate "$work/drepo/r")"
dg checkout --detach
check "distribution state: a detached HEAD" "0 (detached) main 0 1" "$(dstate "$work/drepo/r")"
check "distribution state: git status failing exits 1, dirty 0" "1 (detached) main 0 0" "$(dstate "$work/drepo/gone" 2>/dev/null)"

# --- signing.sh ----------------------------------------------------------------
# signing_wait on a fake ps first on PATH. The worker is 85224; its shell
# 900 runs git 901, ssh-keygen 902 and ssh-sk-helper 903. Session 700's
# ssh-keygen 702 is another worker's. With FAKE_PS_FAIL the fake prints the
# list and still exits 1, so only the status check keeps it from being read.
mkdir -p "$work/psbin"
cat >"$work/psbin/ps" <<'EOF'
#!/bin/sh
cat "$FAKE_PS"
[ -z "${FAKE_PS_FAIL:-}" ]
EOF
chmod +x "$work/psbin/ps"
[ "$(PATH="$work/psbin:$PATH" command -v ps)" = "$work/psbin/ps" ] || { echo "FAIL the fake ps is not first on PATH"; exit 1; }
printf '%s\n' "  85224     1    1:02:03 claude --bg" \
    "  900 85224      05:20 /bin/zsh -c git commit -S -s -m x" \
    "  901   900      05:19 git commit -S -s -m x" \
    "  902   901      05:19 ssh-keygen -Y sign -n git -f /k /b" \
    "  903   902      05:18 /usr/libexec/ssh-sk-helper" \
    "  700     1      02:00 claude --bg" \
    "  702   700      01:58 ssh-keygen -Y sign -n git -f /k2 /b2" >"$work/ps.full"
grep -v ssh-sk-helper "$work/ps.full" >"$work/ps.keygen"
sw() { ( FAKE_PS="$work/$1"; export FAKE_PS; [ -z "${2:-}" ] || { FAKE_PS_FAIL=1; export FAKE_PS_FAIL; }
    PATH="$work/psbin:$PATH"; . "$scripts/signing.sh"; signing_wait "$3" ); }
check "signing: the worker's ssh-sk-helper is named first" "ssh-sk-helper (pid 903) has waited 05:18" "$(sw ps.full '' 85224)"
check "signing: ssh-keygen -Y sign alone" "ssh-keygen -Y sign (pid 902) has waited 05:19" "$(sw ps.keygen '' 85224)"
check "signing: another session's helper is not the worker's" "ssh-keygen -Y sign (pid 702) has waited 01:58" "$(sw ps.full '' 700)"
check "signing: no helper under the pid" "" "$(sw ps.full '' 901000)"
check "signing: ps failing reads as no helper" "" "$(sw ps.full fail 85224)"
# The check lives only in signing.sh: no script carries its own copy (#206).
skills="$root/plugins/mp-ported-skills/skills"
copies=$(grep -l 'ssh-sk-helper (pid %s)' "$skills"/*/scripts/*.sh | sed "s|$skills/||")
check "signing: the check is written only in signing.sh" "supervise/scripts/signing.sh" "$copies"
for f in supervise/scripts/watch.sh supervise/scripts/zone.sh; do
    grep -q 'signing\.sh"' "$skills/$f"; rc=$?
    check "signing: $f sources signing.sh" 0 "$rc"
done

# --- records.sh ----------------------------------------------------------------
# The supervisor's records in a checkout's git folder, and push.sh's record
# line (#211).
. "$scripts/records.sh"
rrepo="$work/records/repo"
mkdir -p "$rrepo" "$work/records/plain"
git -C "$rrepo" init -q
git -C "$rrepo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m one
git -C "$rrepo" worktree add -q --detach "$work/records/wt" 2>/dev/null
rgit=$(git -C "$rrepo" rev-parse --path-format=absolute --git-path mp-supervise-pushed)
rpath() { out=$(records_path "$1" "$2"); printf '%s %s' "$?" "$out"; }
check "records: the path in a checkout is its --git-path" "0 $rgit" "$(rpath "$rrepo" mp-supervise-pushed)"
check "records: a linked worktree reads the main checkout's record" "0 $rgit" "$(rpath "$work/records/wt" mp-supervise-pushed)"
check "records: a subfolder reads the checkout's record" "0 $rgit" "$(mkdir -p "$rrepo/sub"; rpath "$rrepo/sub" mp-supervise-pushed)"
check "records: a folder in no repo fails" "1 " "$(rpath "$work/records/plain" mp-supervise-pushed)"
tab=$(printf '\t')
rfile="$work/records/pushed"
records_push_write "$rfile" c2a368ee origin/main aaa1111222 bbb3333444 2026-09-29T06:15:00Z
check "records: a plain line keeps its layout" "c2a368ee origin/main aaa1111222 bbb3333444 2026-09-29T06:15:00Z" "$(command cat "$rfile")"
: >"$rfile"
records_push_write "$rfile" c2a368ee origin/main aaa1111222 bbb3333444 2026-09-29T06:15:00Z 'checked-push: code-only' "ok tree: clean; ok${tab}test: x"
check "records: a checked line keeps its layout, a tab in the checks made a space" \
    "c2a368ee origin/main aaa1111222 bbb3333444 2026-09-29T06:15:00Z checked-push${tab}checked-push: code-only${tab}ok tree: clean; ok test: x" \
    "$(command cat "$rfile")"
check "records: an unwritable record fails" 1 "$(records_push_write "$work/records/none/x" a b c d e; echo $?)"
rline() { records_push_read "$1"; printf '%s|%s|%s|%s|%s|%s|%s|%s' "$records_push_id" "$records_push_upstream" \
    "$records_push_old" "$records_push_new" "$records_push_time" "$records_push_mark" "$records_push_citation" "$records_push_checks"; }
check "records: a checked line's fields" "c2a368ee|origin/main|aaa1111222|bbb3333444|2026-09-29T06:15:00Z|checked-push|checked-push: code-only|ok tree: clean; ok test: x" \
    "$(rline "$(command cat "$rfile")")"
check "records: a plain line's fields" "c2a368ee|distribution:origin/main|a|b|2026-09-29T06:15:00Z|||" \
    "$(rline "c2a368ee distribution:origin/main a b 2026-09-29T06:15:00Z")"
check "records: a line from before the time has none" "c2a368ee|origin/main|a|b||||" "$(rline "c2a368ee origin/main a b")"
printf '%s\n' "pre-launch origin/main a b 2026-09-29T06:00:00Z" "c2a368ee origin/x a b 2026-09-29T06:01:00Z" \
    "c2a368ee0 origin/main a b 2026-09-29T06:02:00Z" "0ther000 origin/main a b 2026-09-29T06:03:00Z" \
    "c2a368ee origin/main a b 2026-09-29T06:04:00Z" >"$rfile"
check "records: one id's lines, a pre-launch line and a longer id passed over" \
    "c2a368ee origin/x a b 2026-09-29T06:01:00Z
c2a368ee origin/main a b 2026-09-29T06:04:00Z" "$(records_lines "$rfile" c2a368ee)"
check "records: the pre-launch lines read by their own key" "pre-launch origin/main a b 2026-09-29T06:00:00Z" \
    "$(records_lines "$rfile" pre-launch)"
check "records: no record file has no lines" "0 " "$(out=$(records_lines "$work/records/gone" c2a368ee); printf '%s %s' "$?" "$out")"
check "records: an empty path has no lines" "0 " "$(out=$(records_lines '' c2a368ee); printf '%s %s' "$?" "$out")"
rlines="c2a368ee origin/main a b 2026-09-29T06:01:00Z checked-push${tab}c${tab}k
c2a368ee origin/x a b 2026-09-29T06:02:00Z
c2a368ee origin/main b c 2026-09-29T06:03:00Z"
check "records: the last line for an upstream" "c2a368ee origin/main b c 2026-09-29T06:03:00Z" "$(records_push_last "$rlines" origin/main)"
check "records: no line for an upstream" "" "$(records_push_last "$rlines" origin/y)"
# The post record's line, `ID <time> <action> <url>` and its trailing marks,
# and the watch record's, `ID <time> <state>` (#267).
pfile="$work/records/posted"
records_posted_write "$pfile" c2a368ee 2026-09-29T06:15:00Z comment https://github.com/o/r/issues/1#issuecomment-2
records_posted_write "$pfile" c2a368ee 2026-09-29T06:16:00Z issue-close https://github.com/o/r/issues/3 approved project
records_posted_write "$pfile" c2a368ee 2026-09-29T06:17:00Z issue-close .scratch/a/issues/03-x.md@abc1234 project
records_posted_write "$pfile" c2a368ee 2026-09-29T06:18:00Z ticket '.scratch/a/issues/04-y.md at def5678'
check "records: post lines keep their layout, marks in order, a Local Markdown url one word" \
    "c2a368ee 2026-09-29T06:15:00Z comment https://github.com/o/r/issues/1#issuecomment-2
c2a368ee 2026-09-29T06:16:00Z issue-close https://github.com/o/r/issues/3 project approved
c2a368ee 2026-09-29T06:17:00Z issue-close .scratch/a/issues/03-x.md@abc1234 project
c2a368ee 2026-09-29T06:18:00Z ticket .scratch/a/issues/04-y.md@def5678" "$(command cat "$pfile")"
check "records: an unwritable post record fails" 1 "$(records_posted_write "$work/records/none/x" a b c d; echo $?)"
pline() { records_posted_read "$1"; printf '%s|%s|%s|%s|%s|%s' "$records_posted_id" "$records_posted_time" \
    "$records_posted_action" "$records_posted_url" "$records_posted_project" "$records_posted_approved"; }
check "records: a four-field post line has no marks" "c2a368ee|2026-09-29T06:15:00Z|issue-close|https://x/1||" \
    "$(pline "c2a368ee 2026-09-29T06:15:00Z issue-close https://x/1")"
check "records: a post line with project alone" "c2a368ee|t|issue-close|u|project|" "$(pline "c2a368ee t issue-close u project")"
check "records: a post line with approved alone" "c2a368ee|t|issue-close|u||approved" "$(pline "c2a368ee t issue-close u approved")"
check "records: a post line with both marks" "c2a368ee|t|issue-close|u|project|approved" "$(pline "c2a368ee t issue-close u project approved")"
check "records: a post line with both marks in reverse order" "c2a368ee|t|issue-close|u|project|approved" \
    "$(pline "c2a368ee t issue-close u approved project")"
check "records: a post line's marks reset between reads" "c2a368ee|t|comment|u||" \
    "$(records_posted_read "c2a368ee t issue-close u project approved"; pline "c2a368ee t comment u")"
printf '%s\n' "c2a368ee0 t comment u" "c2a368ee t sub-issue u" "0ther000 t comment u" >>"$pfile"
check "records: one id's post lines" "5 c2a368ee t sub-issue u" \
    "$(records_lines "$pfile" c2a368ee | wc -l | tr -d ' ') $(records_lines "$pfile" c2a368ee | tail -n 1)"
check "records: no post record has no lines" "0 " "$(out=$(records_lines "$work/records/gone" c2a368ee); printf '%s %s' "$?" "$out")"
wfile="$work/records/watched"
records_watched_write "$wfile" c2a368ee 2026-09-29T06:15:00Z "blocked question
needs: the answer"
records_watched_write "$wfile" 0ther000 2026-09-29T06:16:00Z done
check "records: a watch line keeps its layout, the state's first line only" \
    "c2a368ee 2026-09-29T06:15:00Z blocked question
0ther000 2026-09-29T06:16:00Z done" "$(command cat "$wfile")"
check "records: an unwritable watch record fails" 1 "$(records_watched_write "$work/records/none/x" a b c; echo $?)"
wline() { records_watched_read "$1"; printf '%s|%s|%s' "$records_watched_id" "$records_watched_time" "$records_watched_state"; }
check "records: a watch line's fields, the state with its spaces" "c2a368ee|2026-09-29T06:15:00Z|blocked question" \
    "$(wline "c2a368ee 2026-09-29T06:15:00Z blocked question")"
check "records: a watch line split on tabs, as the post line is" "c2a368ee|2026-09-29T06:15:00Z|done" \
    "$(wline "c2a368ee${tab}2026-09-29T06:15:00Z${tab}done")"
check "records: one id's watch lines" "c2a368ee 2026-09-29T06:15:00Z blocked question" "$(records_lines "$wfile" c2a368ee)"
check "records: no watch record has no lines" "0 " "$(out=$(records_lines '' c2a368ee); printf '%s %s' "$?" "$out")"
# No script outside records.sh formats or splits a post or watch line:
# none appends to the record, or hands it to awk, itself.
check "records: no script writes or splits a post or watch line of its own" "" \
    "$(cd "$scripts" && grep -nE '>> *"\$(record|posted|watched)"|awk .*"\$(posted|watched)"' \
        post.sh close.sh watch.sh actions.sh record.sh)"
# The record line is written and read only through records.sh, and every
# record path resolved there; the worker marker and the launch record only
# through marker.sh (#298). --git-path names a linked worktree's own git
# folder, where none of them is. The search covers the plugin's top-level
# scripts, where the hooks and the classifier live, too.
check "records: no script resolves a record, marker or launch record path of its own" "" \
    "$(grep -l 'git-path mp-supervise-\(pushed\|posted\|watched\|worker\|launch\)' \
        "$skills"/*/scripts/*.sh "$root"/plugins/mp-ported-skills/scripts/*.sh | grep -v '/skills/supervise/scripts/marker\.sh$')"
for f in push.sh actions.sh record.sh post.sh close.sh watch.sh; do
    grep -q 'records\.sh"' "$scripts/$f"; rc=$?
    check "records: $f sources records.sh" 0 "$rc"
done

# --- ticket.sh: a new ticket's path and a number's file (#236) ---------------
tk="$work/ticket-top"
mkdir -p "$tk/.scratch/api/issues"
: >"$tk/.scratch/api/issues/02-two.md"; : >"$tk/.scratch/api/issues/10-ten.md"
tk_run() { (. "$scripts/tracker.sh"; . "$scripts/ticket.sh"; "$@") 2>&1; }
check "ticket_new_path: the next free NN, slug from the title" ".scratch/api/issues/11-fix-the-thing.md" \
    "$(tk_run ticket_new_path "$tk" api 'Fix the  Thing!')"
check "ticket_number_file: a number matches by value" ".scratch/api/issues/02-two.md" "$(tk_run ticket_number_file "$tk" api 2)"
check "ticket_number_file: a Part of: value reads its leading digits" ".scratch/api/issues/10-ten.md" \
    "$(tk_run ticket_number_file "$tk" api 010-ten)"
check "ticket_number_file: no file" "no ticket api#3 in .scratch/api/issues/" "$(tk_run ticket_number_file "$tk" api 03)"
check "ticket_number_file: no number" "not a ticket number: none" "$(tk_run ticket_number_file "$tk" api none)"
: >"$tk/.scratch/api/issues/002-dup.md"
check "ticket_number_file: two files, one number" "2 ticket files in .scratch/api/issues/ are number 2" \
    "$(tk_run ticket_number_file "$tk" api 2)"

# --- ticket.sh: header lines past a blank line (#306) -----------------------
# The header block runs past blank lines between header lines; after a blank
# line, only a key the tracker defines continues it.
gap="$work/gap.md"
gap_ticket() {
    printf '# One\n\nStatus: ready-for-agent\n\nBlocked by: 02\n\nClosed: 2026-12-01 -- done\nLabels: parked\n\nNote: a body line\n\nBody.\n' >"$gap"
}
gap_ticket
check "ticket_header: Blocked by after a blank line" "02" "$(tk_run ticket_header "$gap" 'Blocked by')"
check "ticket_header: Closed after a blank line" "2026-12-01 -- done" "$(tk_run ticket_header "$gap" Closed)"
check "ticket_header: Labels after a blank line" "parked" "$(tk_run ticket_header "$gap" Labels)"
check "ticket_header: an unknown key after a blank line is body" "" "$(tk_run ticket_header "$gap" Note)"
tk_run ticket_set_header "$gap" 'Blocked by' '03' >/dev/null
check "ticket_set_header: changes the line past a blank line, adds none" "Blocked by: 03" "$(grep '^Blocked by:' "$gap")"
check "ticket_set_header: the changed line stays in place" "# One

Status: ready-for-agent

Blocked by: 03

Closed: 2026-12-01 -- done
Labels: parked

Note: a body line

Body." "$(command cat "$gap")"
gap_ticket
tk_run ticket_set_header "$gap" Closed >/dev/null
check "ticket_set_header: removes a line past a blank line" "" "$(tk_run ticket_header "$gap" Closed)"
check "ticket_set_header: one Closed line removed, none left" "0" "$(grep -c '^Closed:' "$gap")"
printf '# One\n\nStatus: ready-for-agent\n\nBlocked by: 02\n\nNote: body\n' >"$gap"
tk_run ticket_set_header "$gap" 'Blocked by' >/dev/null
check "ticket_set_header: a removal past a blank line leaves one blank line" "# One

Status: ready-for-agent

Note: body" "$(command cat "$gap")"
gap_ticket
tk_run ticket_set_header "$gap" 'Part of' '01-t' >/dev/null
check "ticket_set_header: an added line goes after the last header line" "Labels: parked
Part of: 01-t" "$(sed -n '8,10p' "$gap")"
check "ticket_header: an added line is read back" "01-t" "$(tk_run ticket_header "$gap" 'Part of')"
# Contiguous headers read and write as before.
printf '# One\n\nStatus: ready-for-agent\nBlocked by: 02\n\nNote: body\n' >"$gap"
check "ticket_header: contiguous headers as before" "02" "$(tk_run ticket_header "$gap" 'Blocked by')"
tk_run ticket_set_header "$gap" Closed 'x' >/dev/null
check "ticket_set_header: contiguous headers, added after the last" "# One

Status: ready-for-agent
Blocked by: 02
Closed: x

Note: body" "$(command cat "$gap")"

# --- github.sh (#288) -------------------------------------------------------------
. "$scripts/github.sh"
check "github: https form" "o/r" "$(github_slug https://github.com/o/r.git)"
check "github: ssh scp form" "o/r" "$(github_slug git@github.com:o/r.git)"
check "github: ssh url form, no .git" "o/r" "$(github_slug ssh://git@github.com/o/r)"
check "github: another host is not GitHub" "" "$(github_slug https://gitlab.com/o/r.git)"
slug_rc() { gs_out=$(github_repo_slug "$1"); echo "$? $gs_out"; }
gr="$work/ghrepo"
git init -q -b main "$gr"
git -C "$gr" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
git -C "$gr" remote add origin https://github.com/o/origin.git
git -C "$gr" remote add up git@github.com:o/upstream.git
git -C "$gr" remote add lab https://gitlab.com/o/lab.git
git -C "$gr" config url."$work/none.git".insteadOf https://github.com/o/origin.git
check "github repo: no tracked remote reads origin, before insteadOf" "0 o/origin" "$(slug_rc "$gr")"
git -C "$gr" config branch.main.remote up
check "github repo: the tracked remote" "0 o/upstream" "$(slug_rc "$gr")"
git -C "$gr" config branch.main.remote lab
check "github repo: a tracked remote not on GitHub" "1 " "$(slug_rc "$gr")"
git -C "$gr" checkout -q --detach
check "github repo: detached HEAD reads origin" "0 o/origin" "$(slug_rc "$gr")"
git -C "$gr" remote remove origin
check "github repo: no origin" "1 " "$(slug_rc "$gr")"

# --- background.sh (#248) -------------------------------------------------------
# Which background commands and async agents a worker started and has not
# finished, as watch.sh and zone.sh read it.
. "$scripts/background.sh"
running_of() { # <rows, one json object per line>
    printf '%s\n' "$1" | jq -sc "$background_defs"'background_running'
}
cmd_b1='{"type":"user","toolUseResult":{"backgroundTaskId":"b1"}}'
agent_a1='{"type":"user","toolUseResult":{"isAsync":true,"agentId":"a1"}}'
check "background: a command and an async agent left running" '["b1","a1"]' "$(running_of "$cmd_b1
$agent_a1")"
check "background: a foreground agent is no task" '[]' \
    "$(running_of '{"type":"user","toolUseResult":{"isAsync":false,"agentId":"a9"}}')"
check "background: a subagent's task is not the worker's" '[]' \
    "$(running_of '{"type":"user","isSidechain":true,"toolUseResult":{"backgroundTaskId":"s1"}}')"
note_prompt() { printf '{"type":"user","origin":{"kind":"task-notification"},"message":{"content":"<task-notification><task-id>%s</task-id></task-notification>"}}' "$1"; }
note_array() { printf '{"type":"user","origin":{"kind":"task-notification"},"message":{"content":[{"type":"text","text":"<task-notification>\\n<task-id>%s</task-id>"}]}}' "$1"; }
note_queued() { printf '{"type":"queue-operation","content":"<task-notification><task-id>%s</task-id>"}' "$1"; }
stopped() { printf '{"type":"user","toolUseResult":{"message":"Successfully stopped task: %s","task_id":"%s"}}' "$1" "$1"; }
check "background: a command finished by a notification prompt" '["a1"]' "$(running_of "$cmd_b1
$agent_a1
$(note_prompt b1)")"
check "background: an agent finished by a notification prompt in blocks" '["b1"]' "$(running_of "$cmd_b1
$agent_a1
$(note_array a1)")"
check "background: a command finished by a queued notification" '["a1"]' "$(running_of "$cmd_b1
$agent_a1
$(note_queued b1)")"
check "background: an agent finished by a queued notification" '["b1"]' "$(running_of "$cmd_b1
$agent_a1
$(note_queued a1)")"
check "background: a command ended by TaskStop" '["a1"]' "$(running_of "$cmd_b1
$agent_a1
$(stopped b1)")"
check "background: an agent ended by TaskStop" '["b1"]' "$(running_of "$cmd_b1
$agent_a1
$(stopped a1)")"
check "background: a TaskStop that failed ends nothing" '["b1"]' "$(running_of "$cmd_b1
"'{"type":"user","toolUseResult":{"message":"No task found","task_id":"b1"}}')"
check "background: all finished" '[]' "$(running_of "$cmd_b1
$agent_a1
$(note_queued b1)
$(stopped a1)")"
# background_pending keeps each task's output file, when its row records one
# (a command moved to the background does), for background_live (#308).
pending_of() { printf '%s\n' "$1" | jq -sc "$background_defs"'background_pending'; }
check "background: pending tasks keep the output path a row records" \
    '[{"id":"b1","path":"/t/b1.output"},{"id":"a1","path":null}]' \
    "$(pending_of '{"type":"user","toolUseResult":{"backgroundTaskId":"b1","backgroundOutputPath":"/t/b1.output"}}'"
$agent_a1")"
# background_live: of the pending tasks, those that may still run. A command
# whose output file no process holds open, or which is gone, has finished,
# whatever its missing notification says; one with no recorded file, or an
# agent, is still taken as running.
bgl="$work/bglive"
mkdir -p "$bgl"
: >"$bgl/done.output"
sleep 60 >"$bgl/held.output" 2>&1 </dev/null &
bgl_holder=$!
held_seen=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    lsof -t -w -- "$bgl/held.output" >/dev/null 2>&1 && { held_seen=1; break; }
    sleep 0.2
done
check "background live: the test's holder holds its file" "1" "$held_seen"
live_of() { background_live "$1"; }
# The finished cases expect empty output, so they also check the status: a
# missing background_live prints nothing too.
live_rc() { background_live "$1"; echo "rc $?"; }
check "background live: a file nobody holds is finished" "rc 0" \
    "$(live_rc '[{"id":"b1","path":"'"$bgl"'/done.output"}]')"
check "background live: a file that is gone is finished" "rc 0" \
    "$(live_rc '[{"id":"b1","path":"'"$bgl"'/gone.output"}]')"
check "background live: a file a process holds is running" "b2" \
    "$(live_of '[{"id":"b2","path":"'"$bgl"'/held.output"}]')"
check "background live: no recorded file is running" "b3 a1" \
    "$(live_of '[{"id":"b3","path":null},{"id":"a1","path":null}]')"
check "background live: in order, each once, the finished left out" "b2 b3" \
    "$(live_of '[{"id":"b1","path":"'"$bgl"'/done.output"},{"id":"b2","path":"'"$bgl"'/held.output"},{"id":"b3","path":null},{"id":"b2","path":"'"$bgl"'/held.output"}]')"
check "background live: none pending" "rc 0" "$(live_rc '[]')"
kill "$bgl_holder" 2>/dev/null; wait "$bgl_holder" 2>/dev/null

# --- findings-match.sh ---------------------------------------------------------
# The findings lines review.sh and record.sh read the same way (#280).
. "$scripts/findings-match.sh"
fm() { # <filter> <findings line json>
    printf '%s' "$2" | jq -c "$findings_defs$1"
}
check "findings: a close" '"56"' "$(fm findings_close_of '{"command": "gh issue close 56"}')"
check "findings: a quoted close" '"api#02"' "$(fm findings_close_of '{"command": "gh issue close '"'"'api#02'"'"'"}')"
check "findings: a close with a comment is no close" null "$(fm findings_close_of '{"command": "gh issue close 56 --comment x"}')"
close_of() { fm findings_close_of "$(jq -nc --arg c "$1" '{command: $c}')"; }
# A close with its reason is still the ticket's close (#345).
for c in 'gh issue close 56 --reason completed' 'gh issue close 56 -r completed' 'gh issue close 56 --reason=completed' \
    "gh issue close '56' --reason 'not planned'" 'gh issue close 56 -r "not planned"' 'gh issue close "56"'; do
    check "findings: read as a close: $c" '"56"' "$(close_of "$c")"
done
# Most of these were no close before #345 too: they hold the reason's
# pattern to one close.
nl='
'
for c in 'gh issue close {56,57}' 'gh issue close 56; git push' 'gh issue close 56;ls' 'gh issue close 56&&ls' "gh issue close 56${nl}ls" \
    'gh issue close 56 && git push' 'gh issue close 56 --reason completed; git push' 'gh issue close 56 --reason completed;ls' \
    'gh issue close 56 -r completed && git push' "gh issue close 56 --reason completed${nl}ls" \
    'gh issue close 56 --reason "$(ls)"' 'gh issue close 56 --reason completed --comment x' \
    'gh issue close 56 --reason' 'gh issue close 56 57'; do
    check "findings: no close: $c" null "$(close_of "$c")"
done
check "findings: a live check" '"56"' "$(fm findings_live_check_of '{"command": "sh /p/live-check.sh --apply --dir /p 56"}')"
check "findings: a live check without --apply" null "$(fm findings_live_check_of '{"command": "sh /p/live-check.sh 56"}')"
check "findings: the worker, by its id's start" true "$(fm 'findings_of_worker("c2a3")' '{"session": "c2a368ee-1"}')"
check "findings: another worker" false "$(fm 'findings_of_worker("0th")' '{"session": "c2a368ee-1"}')"
check "findings: no session" false "$(fm 'findings_of_worker("c2a3")' '{"session": null}')"

# --- asked.sh (#294) ---------------------------------------------------------
. "$scripts/asked.sh"
recorded="$root/tests/fixtures/agents-json/job-question.json"
aq="$work/asked-state.json"
check "asked json: the recorded question" \
    "1 Which storage layout should the release notes use for the archived per-version changelog sections going forward?" \
    "$(asked_questions_json "$recorded" | jq -r '"\(length) \(.[0].question)"')"
jq '.needs = "permission: Bash"' "$recorded" >"$aq"
check "asked json: another needs" "" "$(asked_questions_json "$aq")"
jq 'del(.needs)' "$recorded" >"$aq"
check "asked json: no needs" "" "$(asked_questions_json "$aq")"
jq '.block.questions = []' "$recorded" >"$aq"
check "asked json: no questions" "" "$(asked_questions_json "$aq")"
printf '{"needs": "answer: x", "block": ' >"$aq"
check "asked json: unreadable" "0 " "$(out=$(asked_questions_json "$aq"); echo "$? $out")"
check "asked json: missing" "0 " "$(out=$(asked_questions_json "$work/none.json"); echo "$? $out")"
check "asked text: the recorded question" "question:
Which storage layout should the release notes use for the archived per-version changelog sections going forward?
- Keep one long CHANGELOG file at the repository root (Recommended)" \
    "$(asked_questions "$recorded" | sed -n 1,3p)"

# --- public-paths.sh (#348) --------------------------------------------------
. "$scripts/own-repo.sh"
. "$scripts/public-paths.sh"
# The Project, its worktree and the Distribution repo sit in the home
# folder, as the maintainer's do, beside a folder whose name starts with the
# Project's; the profile sits there too.
ph="$work/people/sam"
pp="$ph/w/app"
mkdir -p "$pp" "$ph/w/app-old" "$ph/.profile" "$ph/w/my app"
for r in "$pp" "$ph/w/kit" "$ph/w/my app"; do
    git init -q -b main "$r"
    git -C "$r" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
done
git -C "$pp" worktree add -q "$ph/trees/one" 2>/dev/null
git -C "$pp" worktree add -q "$pp/.claude/worktrees/two" 2>/dev/null
git -C "$ph/w/kit" worktree add -q "$ph/trees/three" 2>/dev/null
ln -s "$pp" "$ph/link"
pub() ( # <text> -- public_paths on it, with the scratch home and profile
    HOME=$ph CLAUDE_CONFIG_DIR=$ph/.profile
    rows=$(public_paths_repo . "$ph/link"; public_paths_repo . "$ph/w/my app"; public_paths_repo o/kit "$ph/w/kit")
    printf '%s\n' "$1" | public_paths "$rows"
)
enc=$(printf '%s' "$ph" | sed 's/[^A-Za-z0-9]/-/g')
same_text() { check "public paths: left as it is: $1" "$1" "$(pub "$1")"; }
check "public paths: the Project's root" "cd . && ls" "$(pub "cd $pp && ls")"
check "public paths: a Project file" "sed -n 1p docs/x.md" "$(pub "sed -n 1p $pp/docs/x.md")"
check "public paths: a dot file, quoted" 'cat ".claude/x"' "$(pub "cat \"$pp/.claude/x\"")"
check "public paths: a path given as an option's value" "--file=docs/x.md" "$(pub "--file=$pp/docs/x.md")"
check "public paths: the root with a slash, a glob after it" "ls ./ ./*.md" "$(pub "ls $pp/ $pp/*.md")"
check "public paths: the root ends a sentence" "changed in ./." "$(pub "changed in $pp.")"
check "public paths: a symlink to the Project" "cat docs/x.md" "$(pub "cat $ph/link/docs/x.md")"
check "public paths: a worktree outside the Project" "cp a [worktree one]/a" "$(pub "cp $pp/a $ph/trees/one/a")"
check "public paths: a worktree inside the Project" "cp a .claude/worktrees/two/a" "$(pub "cp $pp/a $pp/.claude/worktrees/two/a")"
check "public paths: a worktree of the Distribution repo" "o/kit [worktree three]/a" "$(pub "$ph/trees/three/a")"
check "public paths: a repo given by its linked worktree" "a [worktree one]/a" \
    "$(printf '%s\n' "$pp/a $ph/trees/one/a" | HOME=$ph public_paths "$(public_paths_repo . "$ph/trees/one")")"
check "public paths: a repo's path, escaped and quoted" 'cat x.md "x.md"' "$(pub "cat $ph/w/my\\ app/x.md \"$ph/w/my app/x.md\"")"
check "public paths: the Distribution repo" "git -C o/kit add o/kit/a.md" "$(pub "git -C $ph/w/kit add $ph/w/kit/a.md")"
check "public paths: the profile" '$CLAUDE_CONFIG_DIR/rules/x.md' "$(pub "$ph/.profile/rules/x.md")"
check "public paths: elsewhere in the home folder" "ls ~ ~/notes/a.md" "$(pub "ls $ph $ph/notes/a.md")"
check "public paths: a folder whose name starts with the Project's" "~/w/app-old/x ~/w/app.git" "$(pub "$ph/w/app-old/x $ph/w/app.git")"
check "public paths: an option or a default joined to the path" 'git -C. log -Iinc ${X:-x}' "$(pub "git -C$pp log -I$pp/inc \${X:-$pp/x}")"
check "public paths: the end of a longer path" "/backup~/w/app/x" "$(pub "/backup$pp/x")"
check "public paths: a repo's path in escaped quotes" 'print(\".\")' "$(pub "print(\\\"$pp\\\")")"
check "public paths: home in another case" "~/a" "$(pub "$(printf '%s' "$ph/a" | sed 's/people/People/')")"
check "public paths: home with its slashes escaped" 's/~\/w\/app\//X/' "$(pub "s/$(printf '%s' "$pp/" | sed 's,/,\\/,g')/X/")"
check "public paths: home as %2F" "x?f=~%2Fa" "$(pub "x?f=$(printf '%s' "$ph/a" | sed 's,/,%2F,g')")"
check "public paths: a file URL" "file://~/a" "$(pub "file://$ph/a")"
check "public paths: home before an escape" 'a ~\n' "$(pub "a $ph\\n")"
check "public paths: the home path as a folder name" "/tmp/c/~-w-app/x" "$(pub "/tmp/c/$enc-w-app/x")"
check "public paths: a text cut inside the user name" '"cat ~..." next' "$(pub "\"cat ${ph%m}...\" next")"
check "public paths: a folder name cut inside the user name" '"/tmp/~..."' "$(pub "\"/tmp/${enc%m}...\"")"
check "public paths: each line" "docs/a
~/b" "$(pub "$pp/docs/a
$ph/b")"
same_text "/mattpocock-skills:implement /usr/bin/git /tmp/x https://github.com/o/r/issues/1"
same_text "$work/people/samuel/x"
same_text '- peak zone: 174%, past 100% from a - b \ c'
same_text "- outcome: 2 commits after abc1234, PR #72, ticket #56 CLOSED, held for review"
# macOS's /private, dropped or added.
check "public paths: without /private" "x.md" \
    "$(printf '%s\n' "${work#/private}/x.md" | public_paths "$(public_paths_root rel . "$work")")"
check "public paths: no home folder or profile set" "x.md /a/b" \
    "$(unset HOME CLAUDE_CONFIG_DIR; printf '%s\n' "$pp/x.md /a/b" | public_paths "$(public_paths_repo . "$pp")")"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
