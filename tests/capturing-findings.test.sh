#!/bin/sh
# capturing-findings.test.sh -- an unattended capture writes its findings
# to a file and posts nothing (#278, docs/adr/0009).
#
# In a scratch Project whose supervision.md, committed on origin, grants
# every action: before-clear.sh answers `ungranted` for each shared action
# when nobody can answer, and findings.sh writes each finding to
# mp-capture-findings in the main git folder, which this test reads back,
# from the Project folder and from a linked worktree.
#
# Usage: sh tests/capturing-findings.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/capturing/scripts"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

unset GIT_DIR GIT_WORK_TREE CLAUDE_CODE_SESSION_ATTENDED
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
work=$(mktemp -d)
[ -n "$work" ] && [ -d "$work" ] || exit 1
p="$work/p"
git init -q --bare "$work/origin.git"
git init -q -b main "$p"
mkdir -p "$p/docs/agents"
printf '## Grants\n\n- push\n- distribution-push\n- pr-create\n- pr-merge\n- issue-close\n- issue-comment\n- issue-create\n- sub-issue\n- label\n' \
    >"$p/docs/agents/supervision.md"
printf '# Issue tracker: GitHub\n' >"$p/docs/agents/issue-tracker.md"
git -C "$p" add docs
git -C "$p" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -m grants
git -C "$p" remote add origin "$work/origin.git"
git -C "$p" push -q -u origin main
git -C "$p" remote set-head origin main

# Unattended: every shared action is ungranted, grant or not.
for action in push distribution-push pr-create pr-merge issue-close issue-comment issue-create sub-issue label; do
    check "unattended, every grant: $action is ungranted" "ungranted" \
        "$(CLAUDE_CODE_SESSION_ATTENDED=0 sh "$scripts/before-clear.sh" --action "$action" --dir "$p" </dev/null 2>/dev/null)"
done
# Attended: unchanged, the question is asked.
check "attended: a push asks" "attended" \
    "$(CLAUDE_CODE_SESSION_ATTENDED=1 sh "$scripts/before-clear.sh" --action push --dir "$p" </dev/null 2>/dev/null)"

# The findings file.
file=$(sh "$scripts/findings.sh" --dir "$p" path)
check "path: in the main git folder" "$(cd "$p/.git" && pwd -P)/mp-capture-findings" "$(cd "$(dirname "$file")" && pwd -P)/$(basename "$file")"
printf 'Seen while building: the hook misreads X.\n' >"$work/c.md"
printf '## What\n\nA defect.\n' >"$work/t.md"
check "add comment: reports the file" "finding: comment -> $file" \
    "$(sh "$scripts/findings.sh" --dir "$p" --session s1 add --kind comment --ticket '#257' --body-file "$work/c.md")"
sh "$scripts/findings.sh" --dir "$p" --session s1 add --kind ticket --title 'hook: a defect' \
    --label needs-triage --label bug --body-file "$work/t.md" >/dev/null
sh "$scripts/findings.sh" --dir "$p" add --kind job --command 'gh issue edit 40 --add-label in-motion' --note relabel >/dev/null
check "file: three lines" "3" "$(wc -l <"$file" | tr -d ' ')"
check "comment: keeps its ticket and body" '{"session":"s1","kind":"comment","ticket":257,"body":"Seen while building: the hook misreads X.\n"}' \
    "$(sed -n 1p "$file" | jq -c 'del(.time)')"
check "ticket: keeps its title, body and labels" '{"session":"s1","kind":"ticket","title":"hook: a defect","labels":["needs-triage","bug"],"body":"## What\n\nA defect.\n"}' \
    "$(sed -n 2p "$file" | jq -c 'del(.time)')"
check "job: keeps its command, with no session" '{"session":null,"kind":"job","command":"gh issue edit 40 --add-label in-motion","note":"relabel"}' \
    "$(sed -n 3p "$file" | jq -c 'del(.time)')"
check "every line has a time" "true" "$(jq -s 'all(.time | type == "number")' "$file")"

# A linked worktree writes the Project folder's file.
git -C "$p" worktree add -q "$work/wt" 2>/dev/null
sh "$scripts/findings.sh" --dir "$work/wt" add --kind job --command 'git push origin main' >/dev/null
check "worktree: same file" "4" "$(wc -l <"$file" | tr -d ' ')"

# The review's mark on a comment it dropped (#330), read by launch.sh.
check "add dropped: reports the file" "finding: dropped -> $file" \
    "$(sh "$scripts/findings.sh" --dir "$p" --session s1 add --kind dropped --ticket '#257' 2>&1)"
check "dropped: keeps its worker and ticket" '{"session":"s1","kind":"dropped","ticket":257}' \
    "$(tail -n 1 "$file" | jq -c 'del(.time)')"

# Refusals write nothing.
: >"$work/empty.md"
out=$(sh "$scripts/findings.sh" --dir "$p" add --kind comment --ticket 5 --body-file "$work/empty.md" 2>&1); rc=$?
check "empty body: refused" "1 Error: body file missing or empty: $work/empty.md" "$rc $out"
out=$(sh "$scripts/findings.sh" --dir "$p" add --kind comment --ticket x5 --body-file "$work/c.md" 2>&1); rc=$?
check "bad ticket: refused" "1 Error: --kind comment needs --ticket N, a number" "$rc $out"
out=$(sh "$scripts/findings.sh" --dir "$p" add --kind ticket --body-file "$work/t.md" 2>&1); rc=$?
check "ticket without title: refused" "1 Error: --kind ticket needs --title" "$rc $out"
out=$(sh "$scripts/findings.sh" --dir "$p" add --kind post --command x 2>&1); rc=$?
check "unknown kind: refused" "1 Error: --kind must be comment, ticket, job or dropped, not 'post'" "$rc $out"
out=$(sh "$scripts/findings.sh" --dir "$p" --session s1 add --kind dropped 2>&1); rc=$?
check "dropped without ticket: refused" "1 Error: --kind dropped needs --ticket N, a number" "$rc $out"
out=$(sh "$scripts/findings.sh" --dir "$p" add --kind dropped --ticket 257 2>&1); rc=$?
check "dropped without session: refused" "1 Error: --kind dropped needs --session ID, the worker that wrote the comment" "$rc $out"
out=$(sh "$scripts/findings.sh" --dir "$work" path 2>&1); rc=$?
check "no repo: refused" "1 Error: not in a git repo: $work" "$rc $out"
check "refusals wrote nothing" "5" "$(wc -l <"$file" | tr -d ' ')"

command rm -rf "$work"
echo "capturing-findings: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
