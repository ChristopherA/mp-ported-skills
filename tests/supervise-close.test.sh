#!/bin/sh
# supervise-close.test.sh -- tests for the supervise skill's close.sh, and
# for actions.sh's report of a close it made (#186).
#
# Builds a scratch Project that names a Distribution repo, each with a bare
# remote, and a fake `gh` first on PATH that records every call and answers
# `gh issue view` from a state file. Touches nothing outside its own mktemp
# directory.
#
# Usage: sh tests/supervise-close.test.sh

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

# Every variable the scripts read, set or unset here, so the result does not
# depend on the session running the test. The git wrappers a background
# session inherits would refuse the scratch pushes; the attended flag is
# set per case below.
unset MP_SUPERVISE_HELD CLAUDE_CODE_SESSION_ATTENDED FAKE_GH_FAIL
PATH=$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '/worker-bin/*$' | paste -sd: -)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export CLAUDE_CONFIG_DIR="$work/config"
mkdir -p "$CLAUDE_CONFIG_DIR"

# --- fake gh ---------------------------------------------------------------
# Logs each call's arguments on one line to gh-log, a comment's body to
# gh-body, and answers `issue view` with $work/state ("OPEN" or "CLOSED")
# and $work/labels (a JSON array of names), or, asked for comments, with
# $work/comments (a JSON array of bodies).
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<EOF
#!/bin/sh
[ -n "\${FAKE_GH_FAIL:-}" ] && { echo "gh: HTTP 404: Not Found" >&2; exit 1; }
echo "\$*" >>"$work/gh-log"
prev=""
for a in "\$@"; do
    [ "\$prev" = --body-file ] && command cp "\$a" "$work/gh-body"
    [ "\$prev" = --comment ] && printf '%s\n' "\$a" >"$work/gh-body"
    prev=\$a
done
case "\$1 \$2" in
    "issue view")
        case "\$*" in *comments*)
            jq -n --argjson c "\$(command cat "$work/comments")" '{comments: [\$c[] | {body: .}]}'
            exit 0 ;;
        esac
        jq -n --arg s "\$(command cat "$work/state")" --argjson l "\$(command cat "$work/labels")" \
            '{state: \$s, labels: [\$l[] | {name: .}], url: "https://github.com/o/r/issues/7"}' ;;
    "issue close" | "issue reopen" | "issue edit") ;;
    "issue comment") echo "https://github.com/o/r/issues/7#issuecomment-9" ;;
    *) echo "fake gh: unexpected \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"
PATH="$work/bin:$PATH"
if [ "$(command -v gh)" != "$work/bin/gh" ]; then
    echo "FAIL fake gh is not first on PATH; not running the rest" >&2
    exit 1
fi

g() { git -C "$@"; }
for r in proj dist; do
    git init -q --bare "$work/$r.git"
    git init -q -b main "$work/$r"
    g "$work/$r" -c commit.gpgsign=false commit -q --allow-empty -m start
    g "$work/$r" remote add origin "$work/$r.git"
    g "$work/$r" push -q -u origin main 2>/dev/null
    g "$work/$r" remote set-head origin main
done
proj="$work/proj"
dist="$work/dist"
mkdir -p "$proj/docs/agents"
printf '## Grants\n\n- issue-close\n' >"$proj/docs/agents/supervision.md"
printf '../dist\n' >"$proj/docs/agents/distribution-repo.md"
printf '| Role | Label |\n|---|---|\n| `ready-for-agent` | `afk` |\n| `ready-for-human` | `hitl` |\n' >"$proj/docs/agents/triage-labels.md"
g "$proj" add docs
g "$proj" -c commit.gpgsign=false commit -q -m 'grants, dist, labels'
g "$proj" push -q origin main 2>/dev/null
start=$(g "$proj" rev-parse HEAD)
record=$(g "$proj" rev-parse --path-format=absolute --git-path mp-supervise-posted)
marker=$(g "$proj" rev-parse --path-format=absolute --git-path mp-supervise-worker)
# Worker 2da1baa1's launch record (#164), naming the repo its launch
# checked; --pushed removes it once the close lands (#239).
launch_record=$(g "$proj" rev-parse --path-format=absolute --git-common-dir)/mp-supervise-launch-2da1baa1
launched() { printf '%s\n' 2da1baa1 "distribution $dist" >"$launch_record"; }
record_kept() { # <name>: the launch record is still there
    check "$1: the launch record is kept" "yes" "$([ -f "$launch_record" ] && echo yes || echo no)"
}
record_gone() { # <name>: the launch record was removed
    check "$1: the launch record is removed" "no" "$([ -f "$launch_record" ] && echo yes || echo no)"
}

close() { # [args...] -- close.sh for worker 2da1baa1, ticket 7, its output then exit=N
    sh "$scripts/close.sh" --dir "$proj" --id 2da1baa1 --ticket 7 "$@" </dev/null 2>&1
    echo "exit=$?"
}
last() { printf '%s\n' "$1" | tail -n 1; }
# no_path <name>: the comment gh was given holds no path under $work, where
# the scratch checkouts live (#288).
no_path() {
    check "$1: the comment names no local path" "0" "$(grep -c "$work" "$work/gh-body")"
}
# on_github <repo> <owner/name>: the repo's origin reads as that GitHub repo,
# while git still reaches the local bare repo through insteadOf.
on_github() {
    g "$1" config url."$1.git".insteadOf "https://github.com/$2.git"
    g "$1" remote set-url origin "https://github.com/$2.git"
}
off_github() { # <repo>: origin back to the local bare repo
    g "$1" remote set-url origin "$1.git"
    g "$1" config --remove-section url."$1.git"
}
reset() { # <state> <labels json>
    command rm -f "$work/gh-log" "$work/gh-body" "$record" "$marker"
    printf '%s' "$1" >"$work/state"
    printf '%s' "$2" >"$work/labels"
    printf '%s' "${3:-[]}" >"$work/comments"
}
hold_comment='["The Distribution push is waiting on the maintainer, so this ticket is held open for them (hitl) until it lands. x holds these commits its upstream lacks:\n\n- abc x"]'

# --- the Distribution repo holds an unpushed commit ------------------------
g "$dist" -c commit.gpgsign=false commit -q --allow-empty -m 'Add the parser'
code=$(g "$dist" log -1 --format='%h %s')

reset OPEN '["afk"]'
launched
out=$(close --pushed)
check "pushed, unpushed commits: refused" "exit=2" "$(last "$out")"
record_kept "pushed, unpushed commits"
check "pushed, unpushed commits: names the hold" "fail upstream: $dist still holds 1 commit(s) its upstream lacks; push first" \
    "$(printf '%s\n' "$out" | grep '^fail upstream')"
check "pushed, unpushed commits: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

# --- declined --------------------------------------------------------------
reset CLOSED '["afk","bug"]'
out=$(close --declined --check)
check "declined --check: passes" "exit=0" "$(last "$out")"
check "declined --check: lists the unpushed commit" "  $code" "$(printf '%s\n' "$out" | grep '^  ')"
check "declined --check: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

out=$(close --declined)
check "declined: exit 0" "exit=0" "$(last "$out")"
check "declined: reopens the closed ticket, comments, relabels" "issue view 7 --json state,labels,url
issue reopen 7
issue comment 7 --body-file $(sed -n 's/^issue comment 7 --body-file //p' "$work/gh-log")
issue edit 7 --remove-label afk --add-label hitl" "$(command cat "$work/gh-log")"
check "declined: the comment names the unpushed commit" "The Distribution push was declined, so this ticket stays open and waits on the maintainer (hitl). The Distribution repo holds these commits its upstream lacks:

- $code" "$(command cat "$work/gh-body")"
no_path "declined"
check "declined: nothing recorded as the supervisor's" "no" "$([ -f "$record" ] && echo yes || echo no)"

reset OPEN '["afk"]'
out=$(close --declined)
check "declined, never held: prints as before" "kept open https://github.com/o/r/issues/7" "$(printf '%s\n' "$out" | grep '^kept open')"

reset OPEN '["hitl"]' '["an unrelated note"]'
out=$(close --declined)
check "declined, already hitl but never held: no reopen, no relabel" "issue view 7 --json state,labels,url
issue view 7 --json comments
issue comment 7 --body-file $(sed -n 's/^issue comment 7 --body-file //p' "$work/gh-log")" "$(command cat "$work/gh-log")"
check "declined, already hitl but never held: lists the commits as before" "The Distribution push was declined, so this ticket stays open and waits on the maintainer (hitl). The Distribution repo holds these commits its upstream lacks:

- $code" "$(command cat "$work/gh-body")"

# --- held, before the push is checked or asked (#203) ----------------------
reset OPEN '["afk","bug"]'
out=$(close --held --check)
check "held --check: passes" "exit=0" "$(last "$out")"
check "held --check: lists the unpushed commit" "  $code" "$(printf '%s\n' "$out" | grep '^  ')"
check "held --check: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

out=$(close --held)
check "held: exit 0" "exit=0" "$(last "$out")"
check "held: comments, relabels, does not close" "issue view 7 --json state,labels,url
issue comment 7 --body-file $(sed -n 's/^issue comment 7 --body-file //p' "$work/gh-log")
issue edit 7 --remove-label afk --add-label hitl" "$(command cat "$work/gh-log")"
check "held: the comment names the unpushed commit and the wait" "The Distribution push is waiting on the maintainer, so this ticket is held open for them (hitl) until it lands. The Distribution repo holds these commits its upstream lacks:

- $code" "$(command cat "$work/gh-body")"
no_path "held"
check "held: prints the url" "held open https://github.com/o/r/issues/7" "$(printf '%s\n' "$out" | grep '^held open')"
check "held: nothing recorded as the supervisor's" "no" "$([ -f "$record" ] && echo yes || echo no)"
record_kept "held"
reset OPEN '["afk"]'
on_github "$dist" o/dist
out=$(close --held)
check "held, on GitHub: names the Distribution repo by owner/name" "The Distribution push is waiting on the maintainer, so this ticket is held open for them (hitl) until it lands. The Distribution repo o/dist holds these commits its upstream lacks:

- $code" "$(command cat "$work/gh-body")"
reset OPEN '["afk"]'
out=$(close --declined)
record_kept "declined"
check "declined, on GitHub: names the Distribution repo by owner/name" "The Distribution push was declined, so this ticket stays open and waits on the maintainer (hitl). The Distribution repo o/dist holds these commits its upstream lacks:

- $code" "$(command cat "$work/gh-body")"
off_github "$dist"

reset CLOSED '["afk"]'
out=$(close --held)
check "held, closed: reopens first" "issue reopen 7" "$(sed -n 2p "$work/gh-log")"

reset OPEN '["hitl"]' "$hold_comment"
out=$(close --held)
check "held twice: exit 0" "exit=0" "$(last "$out")"
check "held twice: no second comment" "issue view 7 --json state,labels,url
issue view 7 --json comments" "$(command cat "$work/gh-log")"
check "held twice: says so" "held already https://github.com/o/r/issues/7" "$(printf '%s\n' "$out" | grep '^held already')"

reset OPEN '["afk"]'
echo 3d2d302a >"$marker"
out=$(close --held)
check "held: refused while a worker holds the checkout" "exit=2" "$(last "$out")"
check "held, marker: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

reset OPEN '["afk"]'
out=$(CLAUDE_CODE_SESSION_ATTENDED=0; export CLAUDE_CODE_SESSION_ATTENDED; close --held)
check "held: refused in a background session" "exit=1" "$(last "$out")"

# --- declined on a held ticket ---------------------------------------------
reset OPEN '["hitl","bug"]' "$hold_comment"
out=$(close --declined)
check "declined, held: exit 0" "exit=0" "$(last "$out")"
check "declined, held: comments only, no reopen, no relabel" "issue view 7 --json state,labels,url
issue view 7 --json comments
issue comment 7 --body-file $(sed -n 's/^issue comment 7 --body-file //p' "$work/gh-log")" "$(command cat "$work/gh-log")"
check "declined, held: says declined, no commit list" "The Distribution push was declined, so this ticket stays held for the maintainer (hitl). Its unpushed commits are listed in the comment that held it." \
    "$(command cat "$work/gh-body")"

# --- a failed push.sh --check on a held ticket -----------------------------
printf '%s\n' 'push project main -> origin/main' 'ok marker: no worker marker' 'fail clean: the tree has changes' \
    'ok distribution upstream: x' 'fail distribution sweep: 2 hits' '  README.md:3: hit' >"$work/check-out"
reset OPEN '["hitl"]' "$hold_comment"
launched
out=$(close --failed "$work/check-out")
check "failed, held: exit 0" "exit=0" "$(last "$out")"
record_kept "failed"
check "failed, held: comments only" "issue view 7 --json state,labels,url
issue view 7 --json comments
issue comment 7 --body-file $(sed -n 's/^issue comment 7 --body-file //p' "$work/gh-log")" "$(command cat "$work/gh-log")"
check "failed, held: the comment gives the fail lines" "The Distribution push was not asked: \`push.sh --check\` failed, so this ticket stays held for the maintainer (hitl). The failed checks:

\`\`\`
fail clean: the tree has changes
fail distribution sweep: 2 hits
\`\`\`" "$(command cat "$work/gh-body")"
check "failed, held: prints the url" "kept open https://github.com/o/r/issues/7" "$(printf '%s\n' "$out" | grep '^kept open')"

# Fail lines that name a local path carry a name a reader can resolve.
{
    printf '%s\n' "fail tree: 1 uncommitted path in $proj"
    printf '%s\n' "fail distribution upstream: $dist still holds 1 commit"
    printf '%s\n' "fail distribution fetch: git fetch origin failed: fatal: '$work/dist.git' does not appear to be a git repository"
    printf '%s\n' "fail marker: see $proj/docs/agents/supervision.md"
    printf '%s\n' "fail fetch: unable to access https://github.com/o/r.git/"
} >"$work/check-paths"
reset OPEN '["hitl"]' "$hold_comment"
out=$(close --failed "$work/check-paths")
check "failed, local paths: replaced" "The Distribution push was not asked: \`push.sh --check\` failed, so this ticket stays held for the maintainer (hitl). The failed checks:

\`\`\`
fail tree: 1 uncommitted path in this repo
fail distribution upstream: the Distribution repo still holds 1 commit
fail distribution fetch: git fetch origin failed: fatal: '<local path>' does not appear to be a git repository
fail marker: see <local path>
fail fetch: unable to access https://github.com/o/r.git/
\`\`\`" "$(command cat "$work/gh-body")"
no_path "failed, local paths"
on_github "$dist" o/dist
out=$(close --failed "$work/check-paths")
check "failed, on GitHub: the Distribution repo by owner/name" "fail distribution upstream: the Distribution repo o/dist still holds 1 commit" \
    "$(grep '^fail distribution upstream' "$work/gh-body")"
off_github "$dist"

reset OPEN '["afk"]'
out=$(close --failed "$work/check-out")
check "failed, never held: relabels too" "issue edit 7 --remove-label afk --add-label hitl" "$(sed -n 3p "$work/gh-log")"

printf 'ok marker: fine\n' >"$work/check-ok"
reset OPEN '["hitl"]'
out=$(close --failed "$work/check-ok")
check "failed, no fail lines: usage error" "exit=1" "$(last "$out")"
check "failed, no fail lines: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"
out=$(close --failed "$work/missing")
check "failed, no such file: usage error" "exit=1" "$(last "$out")"

reset OPEN '["afk"]'
out=$(CLAUDE_CODE_SESSION_ATTENDED=0; export CLAUDE_CODE_SESSION_ATTENDED; close --declined)
check "declined: refused in a background session" "exit=1" "$(last "$out")"
check "background: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

reset OPEN '["afk"]'
echo 3d2d302a >"$marker"
out=$(close --declined)
check "declined: refused while a worker holds the checkout" "exit=2" "$(last "$out")"
check "marker: names the worker" "fail marker: worker 3d2d302a still holds the checkout; stop it and release its marker first" \
    "$(printf '%s\n' "$out" | grep '^fail marker')"

# --- pushed ----------------------------------------------------------------
g "$dist" push -q origin main 2>/dev/null

reset OPEN '["afk"]'
out=$(close --declined)
check "declined after the push: refused, nothing is unpushed" "exit=2" "$(last "$out")"

reset OPEN '["afk"]'
out=$(close --held)
check "held after the push: refused, nothing is unpushed" "exit=2" "$(last "$out")"
check "held after the push: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

reset OPEN '["hitl","bug"]' "$hold_comment"
out=$(close --pushed)
check "pushed, held: closes, then removes hitl" "issue view 7 --json state,labels,url
issue close 7 --comment Closed after the Distribution push landed: the Distribution repo is even with its upstream at $code.
issue edit 7 --remove-label hitl" \
    "$(command cat "$work/gh-log")"
check "pushed, held: recorded for actions.sh" "2da1baa1 issue-close https://github.com/o/r/issues/7" \
    "$(awk '{ print $1, $3, $4 }' "$record")"

reset OPEN '["afk"]'
launched
out=$(close --pushed --check)
record_kept "pushed --check"
out=$(close --pushed)
check "pushed: exit 0" "exit=0" "$(last "$out")"
record_gone "pushed"
check "pushed: cites the grant" "ok grant: issue-close" "$(printf '%s\n' "$out" | grep '^ok grant')"
check "pushed: closes with a comment" "issue view 7 --json state,labels,url
issue close 7 --comment Closed after the Distribution push landed: the Distribution repo is even with its upstream at $code." \
    "$(command cat "$work/gh-log")"
no_path "pushed"
check "pushed: prints the url" "closed https://github.com/o/r/issues/7" "$(printf '%s\n' "$out" | grep '^closed ')"
check "pushed: recorded for actions.sh" "2da1baa1 issue-close https://github.com/o/r/issues/7" \
    "$(awk '{ print $1, $3, $4 }' "$record")"
reset OPEN '["afk"]'
on_github "$dist" o/dist
out=$(close --pushed)
check "pushed, on GitHub: names the Distribution repo by owner/name" "Closed after the Distribution push landed: the Distribution repo o/dist is even with its upstream at $code." \
    "$(command cat "$work/gh-body")"
off_github "$dist"
# A close under the grant is no wait on the maintainer, so record.sh
# lists none for it; only --approved marks the row (#276).
check "pushed: a granted close is not marked approved" "4" "$(awk '{ print NF }' "$record")"

mkdir -p "$CLAUDE_CONFIG_DIR/jobs/2da1baa1"
echo '{}' >"$CLAUDE_CONFIG_DIR/jobs/2da1baa1/state.json"
out=$(sh "$scripts/actions.sh" --id 2da1baa1 --dir "$proj" --start "$start" </dev/null 2>&1)
check "actions: the close is the supervisor's, after the push" \
    "issue-close by the supervisor after the Distribution push landed: https://github.com/o/r/issues/7" \
    "$(printf '%s\n' "$out" | grep '^issue-')"

reset CLOSED '["afk"]'
launched
out=$(close --pushed)
record_gone "pushed, already closed"
check "pushed, already closed: no second close" "issue view 7 --json state,labels,url" "$(command cat "$work/gh-log")"
check "pushed, already closed: not recorded as the supervisor's" "no" "$([ -f "$record" ] && echo yes || echo no)"

reset OPEN '["afk"]'
launched
out=$(FAKE_GH_FAIL=1; export FAKE_GH_FAIL; close --pushed)
record_kept "pushed, gh failure"
command rm -f "$launch_record"
check "pushed: gh failure exits 3" "exit=3" "$(last "$out")"
check "pushed: gh failure records nothing" "no" "$([ -f "$record" ] && echo yes || echo no)"

# Without the issue-close grant, the close needs the maintainer's approval.
printf '## Grants\n\n- push\n' >"$proj/docs/agents/supervision.md"
g "$proj" -c commit.gpgsign=false commit -q -am 'no issue-close'
g "$proj" push -q origin main 2>/dev/null
reset OPEN '["afk"]'
out=$(close --pushed)
check "pushed, no grant: refused" "exit=2" "$(last "$out")"
check "pushed, no grant: says to ask" "fail grant: the Project grants no issue-close; ask the maintainer, then run with --approved" \
    "$(printf '%s\n' "$out" | grep '^fail grant')"
out=$(close --pushed --approved)
check "pushed --approved: closes" "exit=0" "$(last "$out")"
check "pushed --approved: recorded as a close on approval" \
    "2da1baa1 issue-close https://github.com/o/r/issues/7 approved" \
    "$(awk '{ print $1, $3, $4, $5 }' "$record")"

# A Distribution path that is a plain folder inside the Project's repo is
# no repo of its own: its upstream count would be the Project's.
mkdir -p "$proj/plain"
printf 'plain\n' >"$proj/docs/agents/distribution-repo.md"
g "$proj" -c commit.gpgsign=false commit -q -am 'dist is a plain folder'
g "$proj" push -q origin main 2>/dev/null
reset OPEN '["afk"]'
out=$(close --pushed --approved)
check "plain-folder Distribution path: refused" "exit=2" "$(last "$out")"
check "plain-folder Distribution path: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

# The worker's launch record (#164) names the repo its launch checked, and
# the close is held or let through by that repo, not by origin's doc as it
# reads now (#239).
launched
reset OPEN '["afk"]'
out=$(close --pushed --approved --check)
check "launch record names the Distribution repo: checked, not origin's" "exit=0" "$(last "$out")"
check "launch record names the Distribution repo: names it" "ok distribution: $dist" \
    "$(printf '%s\n' "$out" | grep '^ok distribution')"
g "$dist" -c commit.gpgsign=false commit -q --allow-empty -m 'Add the lexer'
out=$(close --held --check)
check "launch record, unpushed commit: held by the launch's repo" "ok upstream: $dist holds 1 commit(s) its upstream lacks" \
    "$(printf '%s\n' "$out" | grep '^ok upstream')"
g "$dist" push -q origin main 2>/dev/null
code=$(g "$dist" log -1 --format='%h %s')
# A record whose launch found none: the Project's own branch is checked.
printf '%s\n' 2da1baa1 distribution >"$launch_record"
out=$(close --pushed --approved --check)
check "launch record names none: the Project's own branch" "ok distribution: none named, so $proj's own branch is checked" \
    "$(printf '%s\n' "$out" | grep '^ok distribution')"
# Another worker's record is not read: origin's doc decides.
command mv "$launch_record" "${launch_record%-*}-0ther1d0"
out=$(close --pushed --approved --check)
check "another worker's launch record: origin's doc read" "exit=2" "$(last "$out")"
command rm -f "${launch_record%-*}-0ther1d0"

# A Project that names no Distribution repo (#261): nothing is held there,
# but a close that waits on the supervisor's push (from #278, one the
# worker's capture wrote to the findings file) is settled by --pushed, once the
# Project's own branch is even with its upstream.
printf '## Grants\n\n- push\n- issue-close\n' >"$proj/docs/agents/supervision.md"
g "$proj" rm -q docs/agents/distribution-repo.md
g "$proj" -c commit.gpgsign=false commit -q -am 'no dist'
# distribution.sh reads the Project's origin, so the removal is pushed; the
# worker's commit is not.
g "$proj" push -q origin main 2>/dev/null
g "$proj" -c commit.gpgsign=false commit -q --allow-empty -m 'Add the feature'
for o in --held --declined; do
    reset OPEN '["afk"]'
    out=$(close $o)
    check "no Distribution repo, $o: refused" "exit=2" "$(last "$out")"
    check "no Distribution repo, $o: says nothing is held" \
        "fail distribution: $proj names no Distribution repo, so its ticket is not held; only --pushed runs there" \
        "$(printf '%s\n' "$out" | grep '^fail distribution')"
    check "no Distribution repo, $o: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"
done
reset OPEN '["afk"]'
out=$(close --failed "$work/check-out")
check "no Distribution repo, --failed: refused" "exit=2" "$(last "$out")"

reset OPEN '["afk"]'
out=$(close --pushed)
check "no Distribution repo, unpushed: refused" "exit=2" "$(last "$out")"
check "no Distribution repo, unpushed: names the Project's branch" \
    "fail upstream: $proj still holds 1 commit(s) its upstream lacks; push first" \
    "$(printf '%s\n' "$out" | grep '^fail upstream')"
check "no Distribution repo, unpushed: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

g "$proj" push -q origin main 2>/dev/null
head=$(g "$proj" log -1 --format='%h %s')
reset OPEN '["afk"]'
out=$(close --pushed --check)
check "no Distribution repo, --check: passes" "exit=0" "$(last "$out")"
check "no Distribution repo, --check: says the Project is checked" \
    "ok distribution: none named, so $proj's own branch is checked" \
    "$(printf '%s\n' "$out" | grep '^ok distribution')"
check "no Distribution repo, --check: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"

out=$(close --pushed)
check "no Distribution repo, pushed: exit 0" "exit=0" "$(last "$out")"
check "no Distribution repo, pushed: cites the grant" "ok grant: issue-close" "$(printf '%s\n' "$out" | grep '^ok grant')"
check "no Distribution repo, pushed: closes with a comment" "issue view 7 --json state,labels,url
issue close 7 --comment Closed after the push landed: this repo is even with its upstream at $head." \
    "$(command cat "$work/gh-log")"
no_path "no Distribution repo, pushed"
check "no Distribution repo, pushed: prints the url" "closed https://github.com/o/r/issues/7" \
    "$(printf '%s\n' "$out" | grep '^closed ')"
check "no Distribution repo, pushed: recorded as the Project's push" \
    "2da1baa1 issue-close https://github.com/o/r/issues/7 project" \
    "$(awk '{ print $1, $3, $4, $5 }' "$record")"
out=$(sh "$scripts/actions.sh" --id 2da1baa1 --dir "$proj" --start "$start" </dev/null 2>&1)
check "no Distribution repo, actions: the close is the supervisor's, after the push" \
    "issue-close by the supervisor after the push landed: https://github.com/o/r/issues/7" \
    "$(printf '%s\n' "$out" | grep '^issue-')"

reset CLOSED '["afk"]'
out=$(close --pushed)
check "no Distribution repo, already closed: no second close" "issue view 7 --json state,labels,url" "$(command cat "$work/gh-log")"
check "no Distribution repo, already closed: not recorded" "no" "$([ -f "$record" ] && echo yes || echo no)"

printf '## Grants\n\n- push\n' >"$proj/docs/agents/supervision.md"
g "$proj" -c commit.gpgsign=false commit -q -am 'no issue-close, no dist'
g "$proj" push -q origin main 2>/dev/null
reset OPEN '["afk"]'
out=$(close --pushed)
check "no Distribution repo, no grant: refused" "exit=2" "$(last "$out")"
check "no Distribution repo, no grant: says to ask" "fail grant: the Project grants no issue-close; ask the maintainer, then run with --approved" \
    "$(printf '%s\n' "$out" | grep '^fail grant')"
check "no Distribution repo, no grant: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"
out=$(close --pushed --approved)
check "no Distribution repo, --approved: closes" "exit=0" "$(last "$out")"
check "no Distribution repo, --approved: closed" "closed https://github.com/o/r/issues/7" \
    "$(printf '%s\n' "$out" | grep '^closed ')"
check "no Distribution repo, --approved: recorded as a close on approval" \
    "2da1baa1 issue-close https://github.com/o/r/issues/7 project approved" \
    "$(awk '{ print $1, $3, $4, $5, $6 }' "$record")"

# The loop-end review's push of the tickets before a declined one (#279):
# --at closes a ticket whose last commit is on the upstream, while the
# declined ticket's commits after it stay local.
g "$proj" -c commit.gpgsign=false commit -q --allow-empty -m 'First ticket'
first=$(g "$proj" rev-parse HEAD)
g "$proj" push -q origin main 2>/dev/null
g "$proj" -c commit.gpgsign=false commit -q --allow-empty -m 'Declined ticket'
declined=$(g "$proj" rev-parse HEAD)
reset OPEN '["afk"]'
out=$(close --pushed --approved --at "$first")
check "at: closes with later commits local" "exit=0" "$(last "$out")"
check "at: names the commit the upstream holds" "ok upstream: $proj's upstream holds $(g "$proj" log -1 --format='%h %s' "$first")" \
    "$(printf '%s\n' "$out" | grep '^ok upstream')"
check "at: the comment names it" "issue view 7 --json state,labels,url
issue close 7 --comment Closed after the push landed: this repo holds on its upstream $(g "$proj" log -1 --format='%h %s' "$first")." \
    "$(command cat "$work/gh-log")"
reset OPEN '["afk"]'
out=$(close --pushed --approved --at "$declined")
check "at: a commit still local is refused" "fail upstream: $proj's upstream does not hold $(g "$proj" rev-parse --short "$declined"); push it first" \
    "$(printf '%s\n' "$out" | grep '^fail upstream')"
out=$(close --pushed --approved)
check "at: without it, the branch must be even" "fail upstream: $proj still holds 1 commit(s) its upstream lacks; push first" \
    "$(printf '%s\n' "$out" | grep '^fail upstream')"
check "at: only with --pushed" "Error: --at goes with --pushed" "$(close --held --at "$first" 2>&1 | head -n 1)"
g "$proj" push -q origin main 2>/dev/null

# On a Local Markdown tracker (#234) the close is no shared action. When
# origin's doc names Local Markdown but the working tree's names GitHub,
# every outcome is still refused before gh runs, and grant.sh's line is
# never cited.
printf '# Issue tracker: Local Markdown\n' >"$proj/docs/agents/issue-tracker.md"
g "$proj" add docs/agents/issue-tracker.md
g "$proj" -c commit.gpgsign=false commit -q -m 'a local tracker'
g "$proj" push -q origin main 2>/dev/null
printf '# Issue tracker: GitHub\n' >"$proj/docs/agents/issue-tracker.md"
for a in "" --approved; do
    reset OPEN '["afk"]'
    # shellcheck disable=SC2086
    out=$(close --pushed $a)
    check "origin local $a: refused" "exit=2" "$(last "$out")"
    [ -n "$a" ] || check "origin local: no grant line, and grant.sh's line is never cited" "" \
        "$(printf '%s\n' "$out" | grep -e 'grant' -e 'not a shared action on this tracker')"
    check "origin local $a: says the close is a file edit" \
        "fail tracker: origin's docs/agents/issue-tracker.md in $proj names Local Markdown, where the close is an edit to the ticket file, not a shared action, but the working tree's names another tracker; settle the doc first" \
        "$(printf '%s\n' "$out" | grep '^fail tracker')"
    check "origin local $a: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"
done
g "$proj" -c commit.gpgsign=false commit -q -am 'back to GitHub'
g "$proj" push -q origin main 2>/dev/null

# --- a Local Markdown tracker (#235) ----------------------------------------
# Each outcome is one commit of the ticket file, with no gh call: FAKE_GH_FAIL
# makes any call fail, and gh-log stays absent.
for r in lm lmdist; do
    git init -q --bare "$work/$r.git"
    git init -q -b main "$work/$r"
    g "$work/$r" commit -q --allow-empty -m start
    g "$work/$r" remote add origin "$work/$r.git"
    g "$work/$r" push -q -u origin main 2>/dev/null
done
lm="$work/lm"
lmdist="$work/lmdist"
mkdir -p "$lm/docs/agents" "$lm/.scratch/api/issues"
printf '# Issue tracker: Local Markdown\n' >"$lm/docs/agents/issue-tracker.md"
printf '## Grants\n\n- push\n' >"$lm/docs/agents/supervision.md"
printf '../lmdist\n' >"$lm/docs/agents/distribution-repo.md"
tf=.scratch/api/issues/02-add-endpoint.md
printf '# Add the endpoint\n\nStatus: ready-for-agent\nLabels: bug\n\nPriority: Medium.\n\nThe body.\n' >"$lm/$tf"
g "$lm" add docs .scratch
g "$lm" commit -q -m 'a Local Markdown ticket'
g "$lm" push -q origin main 2>/dev/null
lmrecord=$(g "$lm" rev-parse --path-format=absolute --git-path mp-supervise-posted)
g "$lmdist" commit -q --allow-empty -m 'Add the endpoint'
lcode=$(g "$lmdist" log -1 --format='%h %s')
today=$(date -u +%Y-%m-%d)
lclose() { # [args...] -- close.sh on api#02 with any gh call failing
    (export FAKE_GH_FAIL=1; sh "$scripts/close.sh" --dir "$lm" --id 2da1baa1 --ticket 'api#02' "$@" </dev/null 2>&1; echo "exit=$?")
}
lreset() { command rm -f "$work/gh-log" "$lmrecord"; }
# one_commit <name> <sha before>: HEAD is one commit after it, of the ticket file alone.
one_commit() {
    check "$1: one commit" "$2" "$(g "$lm" rev-parse HEAD~1)"
    check "$1: the commit changes only the ticket file" "$tf" "$(g "$lm" show --format= --name-only HEAD)"
    check "$1: the tree is clean" "" "$(g "$lm" status --porcelain)"
    check "$1: gh not called" "no" "$([ -f "$work/gh-log" ] && echo yes || echo no)"
}
comments() { sed -n '/^## Comments$/,$p' "$lm/$tf"; }

lreset
out=$(lclose --held --check)
check "local held --check: passes" "exit=0" "$(last "$out")"
check "local held --check: names the id" "close held: api#02" "$(printf '%s\n' "$out" | head -n 1)"
check "local held --check: the file is clean" "ok file: $tf has no changes not committed" "$(printf '%s\n' "$out" | grep '^ok file')"

before=$(g "$lm" rev-parse HEAD)
out=$(lclose --held)
check "local held: exit 0" "exit=0" "$(last "$out")"
check "local held: names the file and commit" "held open $tf at $(g "$lm" rev-parse --short HEAD)" "$(printf '%s\n' "$out" | grep '^held open')"
one_commit "local held" "$before"
check "local held: Status ready-for-human, labels kept" "Status: ready-for-human
Labels: bug" "$(sed -n 3,4p "$lm/$tf")"
check "local held: the dated comment" "## Comments

**$today.** The Distribution push is waiting on the maintainer, so this ticket is held open for them (Status: ready-for-human) until it lands. The Distribution repo holds these commits its upstream lacks:

- $lcode" "$(comments)"

before=$(g "$lm" rev-parse HEAD)
out=$(lclose --held)
check "local held again: held already" "held already $tf" "$(printf '%s\n' "$out" | grep '^held already')"
check "local held again: no commit" "$before" "$(g "$lm" rev-parse HEAD)"

out=$(lclose --declined)
check "local declined on a held ticket: says so" "**$today.** The Distribution push was declined, so this ticket stays held for the maintainer (Status: ready-for-human). Its unpushed commits are listed in the comment that held it." \
    "$(comments | tail -n 1)"
check "local declined: kept open" "kept open $tf at $(g "$lm" rev-parse --short HEAD)" "$(printf '%s\n' "$out" | grep '^kept open')"

printf 'ok marker: x\nfail sweep: 2 hits\nfail distribution upstream: %s still holds 1 commit\n' "$lmdist" >"$work/lfailed"
before=$(g "$lm" rev-parse HEAD)
out=$(lclose --failed "$work/lfailed")
check "local failed: exit 0" "exit=0" "$(last "$out")"
one_commit "local failed" "$before"
check "local failed: the fenced fail lines, with no local path" '```
fail sweep: 2 hits
fail distribution upstream: the Distribution repo still holds 1 commit
```' "$(comments | tail -n 4)"

# A file with changes not committed is refused, nothing committed.
echo edit >>"$lm/$tf"
before=$(g "$lm" rev-parse HEAD)
out=$(lclose --held)
check "local dirty: refused" "exit=2" "$(last "$out")"
check "local dirty: says so" "fail file: $tf has changes not committed; commit or drop them first" "$(printf '%s\n' "$out" | grep '^fail file')"
check "local dirty: no commit" "$before" "$(g "$lm" rev-parse HEAD)"
g "$lm" checkout -q -- "$tf"

# --pushed before the push lands: refused, as on GitHub.
out=$(lclose --pushed)
check "local pushed, unpushed: refused" "exit=2" "$(last "$out")"

# --pushed after it: the Closed: line and the comment, Status unchanged, with
# no grant asked for.
g "$lmdist" push -q origin main 2>/dev/null
lreset
before=$(g "$lm" rev-parse HEAD)
lm_launch=$(g "$lm" rev-parse --path-format=absolute --git-common-dir)/mp-supervise-launch-2da1baa1
printf '%s\n' 2da1baa1 "distribution $lmdist" >"$lm_launch"
out=$(lclose --pushed)
sha=$(g "$lm" rev-parse --short HEAD)
check "local pushed: exit 0" "exit=0" "$(last "$out")"
check "local pushed: the launch record is removed" "no" "$([ -f "$lm_launch" ] && echo yes || echo no)"
check "local pushed: no grant needed" "skip grant: the tracker is Local Markdown, where the close is an edit to the ticket file, not a shared action" \
    "$(printf '%s\n' "$out" | grep 'grant')"
check "local pushed: names the file and commit" "closed $tf at $sha" "$(printf '%s\n' "$out" | grep '^closed ')"
one_commit "local pushed" "$before"
check "local pushed: the header" "Status: ready-for-human
Labels: bug
Closed: $today -- the Distribution push landed at ${lcode%% *}" "$(sed -n 3,5p "$lm/$tf")"
check "local pushed: the comment" "**$today.** Closed after the Distribution push landed: the Distribution repo is even with its upstream at $lcode." "$(comments | tail -n 1)"
check "local pushed: recorded" "2da1baa1 issue-close $tf@$sha" "$(awk '{ print $1, $3, $4 }' "$lmrecord")"
check "local pushed: state.sh reads it closed" "$today -- the Distribution push landed at ${lcode%% *}" \
    "$(. "$scripts/ticket.sh"; ticket_header "$lm/$tf" Closed)"

lreset
before=$(g "$lm" rev-parse HEAD)
out=$(lclose --pushed)
check "local pushed again: closed already" "closed already: $tf" "$(printf '%s\n' "$out" | grep '^closed already')"
check "local pushed again: no commit, no record" "$before no" "$(g "$lm" rev-parse HEAD) $([ -f "$lmrecord" ] && echo yes || echo no)"

# A held outcome on a closed ticket removes the Closed: line.
g "$lmdist" commit -q --allow-empty -m 'Fix the endpoint'
out=$(lclose --declined)
check "local declined on a closed ticket: reopened" "" "$(. "$scripts/ticket.sh"; ticket_header "$lm/$tf" Closed)"
check "local declined on a closed ticket: kept open" "exit=0" "$(last "$out")"

# What each backend refuses.
out=$( (export FAKE_GH_FAIL=1; sh "$scripts/close.sh" --dir "$lm" --id 2da1baa1 --ticket 7 --held </dev/null 2>&1) ); rc=$?
check "local: an issue number refused" "1 Error: --ticket on this tracker needs a Local Markdown id, <feature-slug>#<NN>, not '7'" "$rc $out"
out=$( (export FAKE_GH_FAIL=1; sh "$scripts/close.sh" --dir "$lm" --id 2da1baa1 --ticket 'api#05' --held </dev/null 2>&1) ); rc=$?
check "local: a missing file refused" "1 Error: no ticket file .scratch/api/issues/05-*.md in $lm" "$rc $out"
out=$(sh "$scripts/close.sh" --dir "$proj" --id 2da1baa1 --ticket 'api#02' --held </dev/null 2>&1); rc=$?
check "GitHub: a Local Markdown id refused" "1 Error: --ticket 'api#02' is a Local Markdown id, but $proj's docs/agents/issue-tracker.md does not name a Local Markdown tracker (backend github)" "$rc $out"

# A Project branch with no upstream holds the close.
g "$proj" branch -q --unset-upstream
reset OPEN '["afk"]'
out=$(close --pushed --approved)
check "no Distribution repo, no upstream: refused" "exit=2" "$(last "$out")"
check "no Distribution repo, no upstream: says so" "fail upstream: $proj has no upstream to compare with" \
    "$(printf '%s\n' "$out" | grep '^fail upstream')"

# Usage errors.
check "usage: both outcomes" "exit=1" "$(last "$(close --pushed --declined)")"
check "usage: no outcome" "exit=1" "$(last "$(close)")"
check "usage: --approved with --declined" "exit=1" "$(last "$(close --declined --approved)")"
check "usage: --approved with --held" "exit=1" "$(last "$(close --held --approved)")"
check "usage: --held with --declined" "exit=1" "$(last "$(close --held --declined)")"
check "usage: --failed with no file" "exit=1" "$(last "$(close --failed)")"
out=$(sh "$scripts/close.sh" --dir "$proj" --id 2da1baa1 --ticket x7 --pushed </dev/null 2>&1; echo "exit=$?")
check "usage: a ticket that is not a number" "exit=1" "$(last "$out")"

echo "supervise-close: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
