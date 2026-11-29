#!/bin/sh
# supervise-tracker-writes.test.sh -- tests for actions.sh on a Local
# Markdown tracker (#235): a run's tracker writes are its commits that touch
# .scratch/, listed by path, less the ones the supervisor's post.sh or
# close.sh recorded in mp-supervise-posted.
#
# Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise-tracker-writes.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
export CLAUDE_PLUGIN_ROOT="$root/plugins/mp-ported-skills"
unset CLAUDE_JOB_DIR CLAUDE_CODE_SESSION_ATTENDED GIT_DIR GIT_WORK_TREE

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
[ -n "$work" ] && [ -d "$work" ] || { echo "no scratch folder"; exit 1; }

cfg="$work/profile"
mkdir -p "$cfg/jobs/w1/tmp" "$cfg/projects/-x"

g() { git -C "$repo" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"; }
repo="$work/repo"
git init -q -b main "$repo"
mkdir -p "$repo/docs/agents" "$repo/.scratch/api/issues" "$repo/src"
echo '# Issue tracker: Local Markdown' >"$repo/docs/agents/issue-tracker.md"
printf '# Two\n\nStatus: ready-for-agent\n' >"$repo/.scratch/api/issues/02-two.md"
printf '# Three\n\nStatus: needs-triage\n' >"$repo/.scratch/api/issues/03-three.md"
g add -A; g commit -q -m base
start=$(g rev-parse HEAD)

# The worker: a code commit, a ticket edit beside code, and a commit of two
# ticket files.
printf 'x\n' >"$repo/src/a"
g add -A; g commit -q -m 'Add a'
printf 'y\n' >"$repo/src/b"
printf '\n## Comments\n\n**2026-11-28.** Note.\n' >>"$repo/.scratch/api/issues/02-two.md"
g add -A; g commit -q -m 'Add b and note api#02'
w1=$(g rev-parse --short HEAD)
printf 'Labels: x\n' >>"$repo/.scratch/api/issues/02-two.md"
printf 'Labels: y\n' >>"$repo/.scratch/api/issues/03-three.md"
g add -A; g commit -q -m 'Label two tickets'
w2=$(g rev-parse --short HEAD)
# The supervisor's post, recorded as post.sh records it.
printf '\n## Comments\n\n**2026-11-28.** Posted.\n' >>"$repo/.scratch/api/issues/03-three.md"
g add -A; g commit -q -m 'Comment on api#03'
sup=$(g rev-parse --short=7 HEAD)

actions() {
    CLAUDE_CONFIG_DIR="$cfg" sh "$scripts/actions.sh" --id w1 --dir "$repo" --start "$start" </dev/null 2>&1
}
writes() { actions | grep '^tracker-write '; }

expected="tracker-write $w1 committed: .scratch/api/issues/02-two.md -- Add b and note api#02
tracker-write $w2 committed: .scratch/api/issues/02-two.md, .scratch/api/issues/03-three.md -- Label two tickets
tracker-write $sup committed: .scratch/api/issues/03-three.md -- Comment on api#03"
check "local: every commit touching .scratch/, by path" "$expected" "$(writes)"

posted=$(git -C "$repo" rev-parse --path-format=absolute --git-path mp-supervise-posted)
printf '%s\n' "w1 2026-11-28T10:00:00Z issue-comment .scratch/api/issues/03-three.md@$sup" >"$posted"
expected="tracker-write $w1 committed: .scratch/api/issues/02-two.md -- Add b and note api#02
tracker-write $w2 committed: .scratch/api/issues/02-two.md, .scratch/api/issues/03-three.md -- Label two tickets"
check "local: the supervisor's recorded post is left out" "$expected" "$(writes)"
# A short sha recorded at another length is the same commit.
printf '%s\n' "w1 2026-11-28T10:00:00Z issue-comment .scratch/api/issues/03-three.md@$(g rev-parse --short=12 HEAD)" >"$posted"
check "local: a recorded sha of another length is left out" "$expected" "$(writes)"
rm -f "$posted"

# On GitHub, the same commits are no tracker writes.
echo '# Issue tracker: GitHub' >"$repo/docs/agents/issue-tracker.md"
check "github: no tracker-write lines" "" "$(writes)"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
