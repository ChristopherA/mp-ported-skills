#!/bin/sh
# supervise-workers.test.sh -- tests for the supervise skill's workers.sh,
# which says after a zone-captured worker's finish.sh whether its ticket gets
# another worker: while each worker added commits, up to four (#281).
#
# Each case runs against a scratch repo with a fake gh serving the ticket's
# comments, or a Local Markdown ticket file. Touches nothing outside its own
# mktemp directory.
#
# Usage: sh tests/supervise-workers.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

unset CLAUDE_CODE_SESSION_ATTENDED CLAUDE_PROJECT_DIR CLAUDE_CODE_SESSION_ID 2>/dev/null || true

# A fake gh: `gh api repos/{owner}/{repo}/issues/N/comments...` serves
# comments-N.json, then comments-N.page2.json when it exists, as --paginate
# prints one array a page, and fails when comments-N.fail exists.
bin="$work/bin"
mkdir -p "$bin"
cat >"$bin/gh" <<'EOF'
#!/bin/sh
[ "$1" = api ] || exit 1
n=$(printf '%s\n' "$2" | sed -n 's|.*/issues/\([0-9]*\)/comments.*|\1|p')
[ -n "$n" ] || exit 1
if [ -f "$FAKE_GH/comments-$n.fail" ]; then exit 1; fi
cat "$FAKE_GH/comments-$n.json" || exit 1
if [ -f "$FAKE_GH/comments-$n.page2.json" ]; then cat "$FAKE_GH/comments-$n.page2.json"; fi
EOF
chmod +x "$bin/gh"
PATH="$bin:$PATH"
export PATH
FAKE_GH="$work/gh"
export FAKE_GH
mkdir -p "$FAKE_GH"
[ "$(command -v gh)" = "$bin/gh" ] || { echo "FAIL the fake gh is not first on PATH"; exit 1; }

proj="$work/proj"
mkdir -p "$proj"
git init -q -b main "$proj"

records() { # <ticket> <outcome or "hand">... -- the ticket's records, oldest first
    rt=$1; shift; rj='[]'
    for o in "$@"; do
        if [ "$o" = hand ]; then rb="## Hand run of #$rt

- outcome: 1 commit"
        else rb="## Supervised run of #$rt

- worker: aa11, claude-opus-5-5
- outcome: $o, ticket #$rt OPEN"; fi
        rj=$(printf '%s' "$rj" | jq -c --arg b "$rb" '. + [{user: {login: "me"}, body: $b}]')
    done
    printf '%s\n' "$rj" >"$FAKE_GH/comments-$rt.json"
}
workers() { # <ticket> -- workers.sh's output, then `exit N`
    out=$(sh "$scripts/workers.sh" --dir "$proj" --ticket "$1" </dev/null 2>&1)
    printf '%s\nexit %s' "$out" "$?"
}

s=abc1234
records 52 "2 commits after $s"
check "one worker that added commits: a second" "continue: worker 2 of 4
exit 0" "$(workers 52)"
records 52 "2 commits after $s" "5 commits after $s"
check "two workers that each added commits: a third" "continue: worker 3 of 4
exit 0" "$(workers 52)"
records 52 "2 commits after $s" "5 commits after $s" "6 commits after $s"
check "three workers that each added commits: a fourth" "continue: worker 4 of 4
exit 0" "$(workers 52)"
records 52 "2 commits after $s" "5 commits after $s" "6 commits after $s" "8 commits after $s"
check "four workers: no fifth" "capped: 4 workers ran, the most a ticket gets
exit 0" "$(workers 52)"
records 52 "2 commits after $s" "5 commits after $s" "5 commits after $s"
check "a worker that added no commits: stalled" "stalled: worker 3 added no commits
exit 0" "$(workers 52)"
records 52 "no commits after $s"
check "a first worker with no commits: stalled" "stalled: worker 1 added no commits
exit 0" "$(workers 52)"
# A Distribution repo's commits count with the Project's.
records 52 "1 commit after $s in the Project repo, 1 commit after def5678 in the Distribution repo" \
    "1 commit after $s in the Project repo, 3 commits after def5678 in the Distribution repo"
check "commits only in the Distribution repo count" "continue: worker 3 of 4
exit 0" "$(workers 52)"
# Records before a hand run, or with another start, are another run's.
records 52 "1 commit after $s" "2 commits after $s" "3 commits after $s" hand "1 commit after $s"
check "a hand run ends the count" "continue: worker 2 of 4
exit 0" "$(workers 52)"
records 52 "1 commit after 0000000" "2 commits after 0000000" "3 commits after 0000000" "1 commit after $s"
check "another start ends the count" "continue: worker 2 of 4
exit 0" "$(workers 52)"
# Records of another ticket are not this one's.
records 52 "1 commit after $s"
jq -c '. + [{user: {login: "me"}, body: "## Supervised run of #521\n\n- outcome: 9 commits after abc1234, ticket #521 OPEN"}]' \
    "$FAKE_GH/comments-52.json" >"$work/c.json" && cat "$work/c.json" >"$FAKE_GH/comments-52.json"
check "another ticket's record does not count" "continue: worker 2 of 4
exit 0" "$(workers 52)"

# Records on two pages count as one list: the first page alone holds one
# worker's record, the second alone two that read as stalled.
records 52 "1 commit after $s"
mv "$FAKE_GH/comments-52.json" "$work/page1.json"
records 52 "4 commits after $s" "6 commits after $s"
mv "$FAKE_GH/comments-52.json" "$FAKE_GH/comments-52.page2.json"
mv "$work/page1.json" "$FAKE_GH/comments-52.json"
check "records on two pages" "continue: worker 4 of 4
exit 0" "$(workers 52)"
rm -f "$FAKE_GH/comments-52.page2.json"

records 52 hand
check "no supervised run" "Error: no supervised run record with a start is the newest run record on #52
exit 1" "$(workers 52)"
: >"$FAKE_GH/comments-52.fail"
check "a failed read is an error" "Error: the comments on #52 could not be read
exit 1" "$(workers 52)"
rm -f "$FAKE_GH/comments-52.fail"
check "the ticket is required" "Error: --ticket is required
exit 1" "$(out=$(sh "$scripts/workers.sh" --dir "$proj" </dev/null 2>&1); printf '%s\nexit %s' "$out" "$?")"

# A Local Markdown ticket's records are its file's comment blocks (#235).
mkdir -p "$proj/.scratch/api/issues"
cat >"$proj/.scratch/api/issues/02-two.md" <<EOF
# Two

## Comments

**2026-12-01.** **Supervised run of api#02.**

- worker: aa11
- outcome: 1 commit after $s, ticket api#02 open

**2026-12-01.** **Supervised run of api#02.**

- worker: bb22
- outcome: 4 commits after $s, ticket api#02 open
EOF
check "a Local Markdown ticket's records" "continue: worker 3 of 4
exit 0" "$(workers 'api#02')"
# There finish.sh commits each record after record.sh counted, so a worker
# whose count is one above the record before it added only that commit.
sed 's/- outcome: 4 commits/- outcome: 2 commits/' "$proj/.scratch/api/issues/02-two.md" >"$work/two.md" &&
    cat "$work/two.md" >"$proj/.scratch/api/issues/02-two.md"
check "a Local Markdown worker that added only the record before it: stalled" "stalled: worker 2 added no commits
exit 0" "$(workers 'api#02')"

printf 'supervise-workers: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
