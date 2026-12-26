#!/bin/sh
# run.sh -- run the whole suite, several test files at a time, and report
# every failing one (#335).
#
# Runs each tests/*.test.sh beside it in an `sh` process of its own, from
# the checkout's root, with stdin from /dev/null: the largest files first,
# N at a time, then the run-alone files (run_alone below) one at a time
# once the rest have ended. tests/live/ is not part of the suite.
#
# Each file's output and status go to files of their own in a mktemp -d
# folder. At the end it prints, for each failing file, `FAIL <name>: <why>`
# and its output, where <why> is `exit N`, `killed by signal N` or `no
# status reported`. The last line is the summary:
#   53 of 53 test files passed
#   51 of 53 test files passed; failed: <name> <name>
# The folder is removed at the end, or kept and named on a line before the
# summary when a file failed.
#
# Usage:
#   run.sh [--jobs N] [--worker]
#
# N is how many files run at once, 6 unless given. --worker runs the files
# the way a /supervise worker does, with the plugin's scripts/worker-bin
# first on PATH and CLAUDE_CODE_SESSION_ATTENDED=0; without it, both are
# left as they were found. One run covers one environment: run the two in
# turn, never side by side.
#
# Exits 0 only when every file passed, 1 when one did not or an option is
# wrong. An INT, TERM, HUP or QUIT stops the files it started, with TERM and
# then, after 2 seconds, KILL, and exits 128 plus the signal's number.
# Started with `&` from a script, it has INT and QUIT ignored, as sh leaves
# them: stop it there with TERM.

set -u

# The files that have failed beside other test files, one per line, each with
# what was seen.
run_alone() {
    cat <<'EOF'
live-worker-cleanup  its INT checks failed beside another suite run (#235)
EOF
}

JOBS=6
WORKER=""

fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
need_value() { [ $# -ge 2 ] || fail "$1 needs a value"; }
while [ $# -gt 0 ]; do
    case "$1" in
        --jobs)   need_value "$@"; JOBS="$2"; shift 2 ;;
        --worker) WORKER=1; shift ;;
        --help)
            printf 'Usage: run.sh [--jobs N] [--worker]\n'
            printf 'Runs every tests/*.test.sh, N at a time (default 6); --worker runs them as a /supervise worker does. Outputs: each failing file with its output, then N of M test files passed\n'
            exit 0 ;;
        *) fail "unknown option: $1" ;;
    esac
done
case $JOBS in
    '' | *[!0-9]* | 0*) fail "--jobs needs a whole number of 1 or more, not '$JOBS'" ;;
esac

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
cd "$root" || exit 1

# Largest first: the longest runs start early, so none is left to finish by
# itself at the end.
together="" alone=""
alone_names=" $(run_alone | awk '{ print $1 }' | tr '\n' ' ')"
for f in $(ls -S tests/*.test.sh 2>/dev/null); do
    name=${f#tests/}
    name=${name%.test.sh}
    case $alone_names in
        *" $name "*) alone="$alone $name" ;;
        *) together="$together $name" ;;
    esac
done
[ -n "$together$alone" ] || fail "no test files in $root/tests"

if [ -n "$WORKER" ]; then
    worker_bin=$root/plugins/mp-ported-skills/scripts/worker-bin
    [ -d "$worker_bin" ] || fail "no worker-bin folder at $worker_bin"
    PATH="$worker_bin:$PATH"
    CLAUDE_CODE_SESSION_ATTENDED=0
    export PATH CLAUDE_CODE_SESSION_ATTENDED
fi

out=$(mktemp -d) && [ -d "$out" ] || fail "mktemp -d made no folder"

# pool <jobs> <name>...: runs the named test files, <jobs> at a time in the
# order given, and returns once all have ended. Writes <name>.out, and
# <name>.status, `exit N` or `killed by signal N`, in $out. perl, not sh,
# since sh has no wait for whichever job ends next. Each file runs in a
# process group of its own, so that a stop reaches its children too, and
# with the signals' default actions: sh starts a background job with INT
# ignored, and a shell cannot trap a signal ignored when it started. The
# signals are held from the fork until the file is listed, so a stop misses
# none. Call it with `&`: it replaces its shell with perl, so that $! is the
# process that takes the stop.
pool() {
    # shellcheck disable=SC2016
    exec perl -e '
        use POSIX qw(:signal_h :sys_wait_h);
        my ($jobs, $out, @names) = @ARGV;
        my %running;
        my @sigs = qw(HUP INT QUIT TERM);
        my $held = POSIX::SigSet->new(SIGHUP, SIGINT, SIGQUIT, SIGTERM);
        my $stop = sub {
            $SIG{$_} = "IGNORE" for @sigs;
            kill "TERM", map { -$_ } keys %running;
            for (1 .. 20) {
                1 while waitpid(-1, WNOHANG) > 0;
                last unless grep { kill 0, -$_ } keys %running;
                select undef, undef, undef, 0.1;
            }
            kill "KILL", map { -$_ } keys %running;
            1 while waitpid(-1, 0) > 0;
            exit 1;
        };
        $SIG{$_} = $stop for @sigs;
        while (@names or %running) {
            while (@names and keys %running < $jobs) {
                my $name = shift @names;
                sigprocmask(SIG_BLOCK, $held);
                my $pid = fork;
                defined $pid or do { print STDERR "fork: $!\n"; $stop->() };
                if ($pid == 0) {
                    $SIG{$_} = "DEFAULT" for @sigs;
                    setpgrp(0, 0);
                    open STDIN, "<", "/dev/null" or POSIX::_exit(126);
                    open STDOUT, ">", "$out/$name.out" or POSIX::_exit(126);
                    open STDERR, ">&", \*STDOUT or POSIX::_exit(126);
                    sigprocmask(SIG_UNBLOCK, $held);
                    exec "sh", "tests/$name.test.sh";
                    POSIX::_exit(127);
                }
                setpgrp($pid, $pid);
                $running{$pid} = $name;
                sigprocmask(SIG_UNBLOCK, $held);
            }
            my $pid = waitpid(-1, 0);
            my $s = $?;
            my $name = delete $running{$pid} or next;
            open my $fh, ">", "$out/$name.status" or next;
            print $fh $s & 127 ? "killed by signal " . ($s & 127) : "exit " . ($s >> 8), "\n";
            close $fh;
        }
    ' "$@"
}

# A trap waits for a foreground command to end but interrupts `wait`, so
# each pool runs in the background. $! names it as soon as it starts.
stop() { # <exit status>
    trap '' HUP INT QUIT TERM
    if [ -n "${!:-}" ]; then
        kill -s TERM "$!" 2>/dev/null
        wait "$!"
    fi
    rm -rf "$out"
    exit "$1"
}
trap 'stop 129' HUP
trap 'stop 130' INT
trap 'stop 131' QUIT
trap 'stop 143' TERM

# shellcheck disable=SC2086
if [ -n "$together" ]; then
    pool "$JOBS" "$out" $together &
    wait "$!"
fi
# shellcheck disable=SC2086
if [ -n "$alone" ]; then
    pool 1 "$out" $alone &
    wait "$!"
fi

total=0 passed=0 failed=""
for name in $together $alone; do
    total=$((total + 1))
    ended=$(cat "$out/$name.status" 2>/dev/null)
    if [ "$ended" = "exit 0" ]; then
        passed=$((passed + 1))
        continue
    fi
    failed="$failed $name"
    printf 'FAIL %s: %s\n' "$name" "${ended:-no status reported}"
    cat "$out/$name.out" 2>/dev/null
    echo
done
if [ -z "$failed" ]; then
    rm -rf "$out"
    printf '%s of %s test files passed\n' "$passed" "$total"
    exit 0
fi
printf 'output kept in %s\n' "$out"
printf '%s of %s test files passed; failed:%s\n' "$passed" "$total" "$failed"
exit 1
