#!/bin/sh
# run.test.sh -- tests for tests/run.sh, the suite's runner (#335).
#
# Copies run.sh into scratch checkouts whose tests/ folder holds small test
# files made here, and runs the copy, so it never starts the real suite.
# The files leave marks in the scratch checkout, which say what ran, in
# what order and with what environment. Touches nothing outside its own
# mktemp directory.
#
# Usage: sh tests/run.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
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
has() { # <name> <substring> <text>
    case $3 in
        *"$2"*) pass=$((pass + 1)) ;;
        *)
            fail=$((fail + 1))
            printf 'FAIL %s\n  expected to contain: %s\n  actual: %s\n' "$1" "$2" "$3" ;;
    esac
}

worker_bin=plugins/mp-ported-skills/scripts/worker-bin

# checkout <name>: a scratch checkout, $dir, holding run.sh and a place for
# the test files' marks, $dir/marks, which they read as $M.
checkout() {
    dir=$work/$1
    mkdir -p "$dir/tests" "$dir/$worker_bin" "$dir/marks"
    cp "$root/tests/run.sh" "$dir/tests/run.sh"
}
# file <name>: a test file in $dir, its body from stdin.
file() {
    { printf '#!/bin/sh\nM="%s"\n' "$dir/marks"; cat; } >"$dir/tests/$1.test.sh"
}
# runner <args>: runs $dir's run.sh; its output is in $out, its status in $rc.
runner() {
    out=$(sh "$dir/tests/run.sh" "$@" </dev/null 2>&1)
    rc=$?
}
last() { printf '%s\n' "$1" | tail -n 1; }
# until_true <command>...: waits up to 20 seconds for the command to succeed.
until_true() {
    until_n=0
    until "$@" 2>/dev/null; do
        until_n=$((until_n + 1))
        [ "$until_n" -le 200 ] || return 1
        sleep 0.1
    done
}

# Every file passes.
checkout passing
file a </dev/null
file b </dev/null
file c </dev/null
runner
check "all pass: exits 0" 0 "$rc"
check "all pass: prints only the summary" "3 of 3 test files passed" "$out"

# Two of five fail, and the rest still run.
checkout failing
for n in a c e; do echo "echo quiet-$n; : >\"\$M/$n\"" | file "$n"; done
echo 'echo "b went wrong"; echo "b on stderr" >&2; : >"$M/b"; exit 3' | file b
echo 'echo "d went wrong"; : >"$M/d"; exit 1' | file d
runner --jobs 2
check "two fail: exits 1" 1 "$rc"
check "two fail: every file ran" "a b c d e" "$(ls "$dir/marks" | xargs)"
has "two fail: names the first with its status" "FAIL b: exit 3
b went wrong
b on stderr" "$out"
has "two fail: names the second with its output" "FAIL d: exit 1
d went wrong" "$out"
check "two fail: a passing file's output is not printed" 0 "$(printf '%s\n' "$out" | grep -c '^quiet-')"
check "two fail: the last line counts and names them" "3 of 5 test files passed; failed: b d" "$(last "$out")"

# A file that is killed gives no exit status of its own.
checkout killed
file a </dev/null
echo 'echo "got this far"; kill -s KILL $$' | file b
runner
check "killed: exits 1" 1 "$rc"
has "killed: named with its output" "FAIL b: killed by signal 9
got this far" "$out"
check "killed: not counted as passed" "1 of 2 test files passed; failed: b" "$(last "$out")"

# A pool that cannot start leaves every file without a status.
checkout no-status
file a </dev/null
mkdir "$work/no-perl"
printf '#!/bin/sh\nexit 126\n' >"$work/no-perl/perl"
chmod +x "$work/no-perl/perl"
check "no status: the fake perl is found" "$work/no-perl/perl" \
    "$(PATH="$work/no-perl:$PATH"; export PATH; command -v perl)"
out=$(PATH="$work/no-perl:$PATH"; export PATH; sh "$dir/tests/run.sh" </dev/null 2>&1)
rc=$?
check "no status: exits 1" 1 "$rc"
has "no status: named" "FAIL a: no status reported" "$out"
check "no status: not counted as passed" "0 of 1 test files passed; failed: a" "$(last "$out")"

# The largest file starts first. One at a time, none overlaps another.
checkout order
for n in small middle large; do
    {
        echo "echo start-$n >>\"\$M/log\"; sleep 0.2; echo end-$n >>\"\$M/log\"; exit 0"
        case $n in
            middle) printf '# %0500d\n' 0 ;;
            large) printf '# %01000d\n' 0 ;;
        esac
    } | file "$n"
done
runner --jobs 1
check "order: largest first, one at a time" \
    "start-large end-large start-middle end-middle start-small end-small" "$(xargs <"$dir/marks/log")"

# Eight files that each wait for six to have started: the default runs six
# at once, and the seventh waits for one to end.
checkout six
for n in 1 2 3 4 5 6 7 8; do
    file "f$n" <<EOF
mkdir -p "\$M/started" "\$M/on"
: >"\$M/on/$n"; : >"\$M/started/$n"
i=0
while [ "\$(ls "\$M/started" | grep -c .)" -lt 6 ]; do
    i=\$((i + 1)); [ "\$i" -le 200 ] || { echo "never saw six"; exit 1; }
    sleep 0.1
done
sleep 0.5
ls "\$M/on" | grep -c . >"\$M/seen-$n"
rm "\$M/on/$n"
EOF
done
runner
check "six: all eight pass" "8 of 8 test files passed" "$out"
check "six: never more than six at once" "" "$(cat "$dir"/marks/seen-* | awk '$1 > 6')"

# A file on the run-alone list, here also the largest, starts after every
# other file has ended. The copy gets a name of its own on the list.
checkout alone
awk '{ print } /^run_alone\(\) \{$/ { list = 1 }
    list && /<</ { print "listed  seen to fail beside others"; list = 0 }' \
    "$root/tests/run.sh" >"$dir/tests/run.sh"
for n in a b c; do
    echo "sleep 0.5; echo end >>\"\$M/log\"" | file "$n"
done
{ echo 'echo alone >>"$M/log"; exit 1'; printf '# %01000d\n' 0; } | file listed
runner
check "alone: starts after the rest have ended" "end end end alone" "$(xargs <"$dir/marks/log")"
check "alone: its failure counts" "3 of 4 test files passed; failed: listed" "$(last "$out")"

# The environment the test files get.
checkout env
echo 'printf "%s\n%s\n" "$PATH" "${CLAUDE_CODE_SESSION_ATTENDED-unset}" >"$M/env"' | file a
(unset CLAUDE_CODE_SESSION_ATTENDED; sh "$dir/tests/run.sh" </dev/null >/dev/null 2>&1)
check "plain: PATH as found, the variable unset" "$PATH
unset" "$(cat "$dir/marks/env")"
(CLAUDE_CODE_SESSION_ATTENDED=1; export CLAUDE_CODE_SESSION_ATTENDED; sh "$dir/tests/run.sh" </dev/null >/dev/null 2>&1)
check "plain: the variable as found" 1 "$(tail -n 1 "$dir/marks/env")"
(CLAUDE_CODE_SESSION_ATTENDED=1; export CLAUDE_CODE_SESSION_ATTENDED; sh "$dir/tests/run.sh" --worker </dev/null >/dev/null 2>&1)
check "worker: worker-bin first on PATH, the variable 0" "$dir/$worker_bin:$PATH
0" "$(cat "$dir/marks/env")"
rmdir "$dir/$worker_bin"
command rm -f "$dir/marks/env"
runner --worker
check "worker: no worker-bin folder is an error" 1 "$rc"
check "worker: and nothing ran" "no" "$([ -e "$dir/marks/env" ] && echo yes || echo no)"

# From another directory, and through a symlink. Test files get the
# checkout's root as their working directory and an empty stdin.
checkout elsewhere
echo 'pwd -P >"$M/pwd"; cat >"$M/stdin"' | file a
ln -s "$dir" "$work/link"
out=$(CDPATH= cd / && echo typed | sh "$work/link/tests/run.sh" --worker 2>&1)
check "symlink, from /: passes" "1 of 1 test files passed" "$out"
check "symlink, from /: runs in the checkout" "$dir" "$(cat "$dir/marks/pwd")"
check "stdin: empty" "" "$(cat "$dir/marks/stdin")"
command rm -f "$dir/marks/pwd"
out=$(CDPATH= cd -- "$dir/tests" && sh run.sh 2>&1 </dev/null)
check "from tests/: passes" "1 of 1 test files passed" "$out"

# A shell cannot trap a signal ignored when it started, and `sh` starts a
# background job with INT ignored. A test file still gets INT's default.
checkout int-default
echo 'trap "echo trapped >\"\$M/int\"; exit 0" INT; kill -s INT $$; exit 1' | file a
runner
check "a test file can trap INT" "trapped" "$(cat "$dir/marks/int" 2>/dev/null)"

# An interrupted runner stops the files it started, one that ignores TERM
# and their children included, and starts no other.
for sig in INT TERM HUP QUIT; do
    case $sig in INT) want=130 ;; TERM) want=143 ;; HUP) want=129 ;; QUIT) want=131 ;; esac
    checkout "stop-$sig"
    echo 'trap "echo cleaned >\"\$M/cleaned\"" EXIT; sleep 60 & echo $! >"$M/child"; echo $$ >"$M/a"; wait' | file aaa
    echo 'trap "" TERM; echo $$ >"$M/b"; while :; do sleep 0.2; done # the ignoring one' | file bbb
    echo ': >"$M/late"' | file c
    # perl gives the runner the signal's default back, as a terminal does.
    perl -e '$SIG{$_} = "DEFAULT" for qw(INT TERM HUP QUIT); exec @ARGV' \
        sh "$dir/tests/run.sh" --jobs 2 </dev/null >"$dir/out" 2>&1 &
    run_pid=$!
    until_true test -s "$dir/marks/a" -a -s "$dir/marks/b"
    check "$sig: both files started" "yes" "$([ -s "$dir/marks/a" ] && [ -s "$dir/marks/b" ] && echo yes || echo no)"
    kill -s "$sig" "$run_pid"
    wait "$run_pid"
    check "$sig: exit status" "$want" "$?"
    left=""
    for m in a b child; do
        p=$(cat "$dir/marks/$m")
        kill -0 "$p" 2>/dev/null && { left="$left $m"; kill -s KILL "$p"; }
    done
    check "$sig: nothing it started is left" "" "$left"
    check "$sig: a file's own cleanup ran" "cleaned" "$(cat "$dir/marks/cleaned" 2>/dev/null)"
    check "$sig: the waiting file never started" "no" "$([ -e "$dir/marks/late" ] && echo yes || echo no)"
done

# Options.
checkout options
echo ': >"$M/ran"' | file a
runner --help
check "--help: exits 0" 0 "$rc"
has "--help: usage" "Usage: run.sh [--jobs N] [--worker]" "$out"
for bad in "--jobs 0" "--jobs x" "--jobs" "--other"; do
    # shellcheck disable=SC2086
    runner $bad
    check "$bad: exits 1" 1 "$rc"
done
check "options: none of those ran a test file" "no" "$([ -e "$dir/marks/ran" ] && echo yes || echo no)"
checkout empty
runner
check "no test files: exits 1" 1 "$rc"
has "no test files: says so" "no test files" "$out"

echo "run: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
