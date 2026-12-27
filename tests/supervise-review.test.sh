#!/bin/sh
# supervise-review.test.sh -- tests for the supervise skill's review.sh, the
# loop-end review's list (#279).
#
# Each case builds a scratch Project with a run's commits and a findings
# file, with a fake `gh` first on PATH that reads an issue's state from a
# file. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise-review.test.sh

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

unset CLAUDE_CODE_SESSION_ATTENDED
export CLAUDE_CONFIG_DIR="$work/config"
mkdir -p "$CLAUDE_CONFIG_DIR"

# --- fake gh: `issue view N --json state --jq .state` reads $work/closed-N
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$work/gh-calls"
case "\$1 \$2" in
    "issue view") [ -f "$work/gh-fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
        if [ -f "$work/closed-\$3" ]; then echo CLOSED; else echo OPEN; fi ;;
    *) echo "fake gh: unexpected \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"
PATH="$work/bin:$PATH"
if [ "$(command -v gh)" != "$work/bin/gh" ]; then
    echo "FAIL fake gh is not first on PATH; not running the rest" >&2
    exit 1
fi

project="$work/project"
git init -q -b main "$project"
commit() { git -C "$project" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; git -C "$project" rev-parse HEAD; }
s0=$(commit start)
a1=$(commit "first #279 change")
a2=$(commit "second #279 change")
b1=$(commit "the #280 change")
findings=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-capture-findings)
out="$work/out"
mkdir -p "$out"

add() { printf '%s\n' "$1" >>"$findings"; }
# An old run's worker, not in this run: never listed.
add '{"time":1,"session":"00000000-old","kind":"comment","ticket":278,"body":"old run"}'
# Worker one (#279, session 1111aaaa-...).
add '{"time":2,"session":"1111aaaa-0000","kind":"comment","ticket":278,"body":"first wording"}'
add '{"time":3,"session":"1111aaaa-0000","kind":"job","command":"gh issue close 279","note":""}'
add '{"time":4,"session":"1111aaaa-0000","kind":"ticket","title":"Follow-up: read held commits","labels":["needs-triage"],"body":"Body line one.\n\nBlocked by: #279"}'
add '{"time":5,"session":"1111aaaa-0000","kind":"job","command":"gh api --method POST '"'"'repos/{owner}/{repo}/issues/40/sub_issues'"'"' -F sub_issue_id=<new ticket id>","note":"links Follow-up: read held commits"}'
# Worker two (#280, session 2222bbbb-...): replaces the #278 comment, writes
# the close twice, a relabel, and a close of a ticket already closed.
add '{"time":6,"session":"2222bbbb-0000","kind":"comment","ticket":278,"body":"second wording"}'
add '{"time":7,"session":"2222bbbb-0000","kind":"job","command":"gh issue edit 281 --add-label ready-for-human","note":"live check left"}'
add '{"time":8,"session":"2222bbbb-0000","kind":"job","command":"gh issue edit 281 --add-label ready-for-human","note":"live check left"}'
add '{"time":9,"session":"2222bbbb-0000","kind":"job","command":"gh issue close 270","note":""}'
# An earlier review's mark on a dropped comment (#330) is no item.
add '{"time":9,"session":"2222bbbb","kind":"dropped","ticket":278}'
touch "$work/closed-270"

review() { sh "$scripts/review.sh" --dir "$project" --out "$out" "$@" </dev/null 2>&1; }

# --- the whole list ----------------------------------------------------------
res=$(review --ticket "279:1111aaaa:$s0:$a2" --ticket "280:2222bbbb:$a2:$b1"); rc=$?
short() { git -C "$project" rev-parse --short "$1"; }
check "list: exits 0" "0" "$rc"
check "list: ranges, closes, posts, superseded, link, jobs" "ticket #279 worker 1111aaaa: $(short "$s0")..$(short "$a2"), 2 commits
ticket #280 worker 2222bbbb: $(short "$a2")..$(short "$b1"), 1 commit
close #279: gh issue close 279
close #280: none, its capture wrote no close
close #270: closed already
post 1 ticket \"Follow-up: read held commits\" labels needs-triage (worker 1111aaaa): $out/post-1.md
post 2 comment #278 (worker 2222bbbb): $out/post-2.md
superseded comment #278 (worker 1111aaaa): a later worker's comment replaces it
link post 1 under #40 (worker 1111aaaa): post.sh --link <post 1's number> --parent 40
job (worker 2222bbbb): gh issue edit 281 --add-label ready-for-human -- live check left" "$res"
check "list: the new ticket's body" "Body line one.

Blocked by: #279" "$(command cat "$out/post-1.md")"
check "list: the newer comment's body" "second wording" "$(command cat "$out/post-2.md")"
check "list: an old run's line is not read" "no" "$(grep -l 'old run' "$out"/* >/dev/null 2>&1 && echo yes || echo no)"

# --- a close written as the capture quotes it, and a closed ticket of the run
command rm -f "$out"/*
add '{"time":10,"session":"3333cccc-0000","kind":"job","command":"gh issue close '"'"'282'"'"'","note":""}'
res=$(review --ticket "282:3333cccc:$s0:$a1"); rc=$?
check "quoted close: read as the close" "close #282: gh issue close 282" "$(printf '%s\n' "$res" | grep '^close')"
touch "$work/closed-282"
res=$(review --ticket "282:3333cccc:$s0:$a1")
check "closed ticket of the run: closed already" "close #282: closed already" "$(printf '%s\n' "$res" | grep '^close')"

# --- a close with its reason is the ticket's close, not a job (#345) ---------
add '{"time":10,"session":"6666ffff-0000","kind":"job","command":"gh issue close 164 --reason completed","note":""}'
add '{"time":10,"session":"6666ffff-0000","kind":"job","command":"gh issue close 165 --reason completed && git push","note":""}'
add '{"time":10,"session":"6666ffff-0000","kind":"job","command":"gh issue close 166","note":""}'
add '{"time":10,"session":"6666ffff-0000","kind":"job","command":"gh issue close 166 --reason completed","note":""}'
res=$(review --ticket "164:6666ffff:$s0:$a1")
check "close with a reason: the close, another ticket's once, a compound one a job" "close #164: gh issue close 164
close #166: gh issue close 166
job (worker 6666ffff): gh issue close 165 --reason completed && git push" "$(printf '%s\n' "$res" | grep -E '^(close|job)')"

# --- a state gh could not read is said so, not read as open ---------------
touch "$work/gh-fail"
res=$(review --ticket "282:3333cccc:$s0:$a1" --ticket "284:5555eeee:$s0:$a1")
check "unread state: the close is offered with a warning" "close #282: gh issue close 282 (its state was not read, so it may be closed already)" \
    "$(printf '%s\n' "$res" | grep '^close #282')"
check "unread state: no close written is still none" "close #284: none, its capture wrote no close" \
    "$(printf '%s\n' "$res" | grep '^close #284')"
command rm -f "$work/gh-fail"

# --- a link whose note names no ticket the worker filed is a plain job ------
add '{"time":11,"session":"4444dddd-0000","kind":"job","command":"gh api --method POST '"'"'repos/{owner}/{repo}/issues/40/sub_issues'"'"' -F sub_issue_id=<new ticket id>","note":"links something else"}'
res=$(review --ticket "283:4444dddd:$s0:$a1")
check "unmatched link: a job" "job (worker 4444dddd): gh api --method POST 'repos/{owner}/{repo}/issues/40/sub_issues' -F sub_issue_id=<new ticket id> -- links something else" \
    "$(printf '%s\n' "$res" | grep '^job')"

# --- each drafted ticket's link, matched and listed once (#329) --------------
# ticket <session> <title> / link <session> <parent> <note> [<owner/repo>]:
# a drafted ticket, and the link job an unattended capture writes for it.
ticket() { jq -cn --arg s "$1" --arg t "$2" '{time: 20, session: $s, kind: "ticket", title: $t, labels: ["needs-triage"], body: "b"}' >>"$findings"; }
link_command() {
    lc_repo=${2:-}
    [ -n "$lc_repo" ] || lc_repo='{owner}/{repo}'
    printf "gh api --method POST 'repos/%s/issues/%s/sub_issues' -F sub_issue_id=<new ticket id>" "$lc_repo" "$1"
}
job() { jq -cn --arg s "$1" --arg c "$2" --arg n "$3" '{time: 21, session: $s, kind: "job", command: $c, note: $n}' >>"$findings"; }
link() { job "$1" "$(link_command "$2" "${4:-}")" "$3"; }
links_and_jobs() { printf '%s\n' "$res" | grep -E '^(link|job)'; }
check "links: the fixture's command is the one capturing's text gives" "$(link_command '<parent>')" \
    "$(grep -F -- '--method POST' "$root/plugins/mp-ported-skills/skills/capturing/SKILL.md" | grep -F '<new ticket id>' | sed 's/^ *//')"

ticket 6666aaaa-0000 "Red one"
link 6666aaaa-0000 40 "link 'Red one' under #40"
ticket 6666aaaa-0000 "Blue two"
link 6666aaaa-0000 40 "link 'Blue two' under #40"
ticket 6666bbbb-0000 "Green three"
link 6666bbbb-0000 40 "link 'Green three' under #40"
res=$(review --ticket "301:6666aaaa:$s0:$a1" --ticket "302:6666bbbb:$a1:$a2")
check "links: one for each drafted ticket, across workers" "link post 1 under #40 (worker 6666aaaa): post.sh --link <post 1's number> --parent 40
link post 2 under #40 (worker 6666aaaa): post.sh --link <post 2's number> --parent 40
link post 3 under #40 (worker 6666bbbb): post.sh --link <post 3's number> --parent 40" "$(links_and_jobs)"

# Two parents, so the commands differ and only the title match is tested.
ticket 7777aaaa-0000 "Alpha one"
ticket 7777aaaa-0000 "Alpha one more"
link 7777aaaa-0000 40 "link 'Alpha one' under #40"
link 7777aaaa-0000 41 "link 'Alpha one more' under #41"
res=$(review --ticket "303:7777aaaa:$s0:$a1")
check "links: the longest title in the note is the ticket" "link post 1 under #40 (worker 7777aaaa): post.sh --link <post 1's number> --parent 40
link post 2 under #41 (worker 7777aaaa): post.sh --link <post 2's number> --parent 41" "$(links_and_jobs)"
ticket 7777bbbb-0000 "Alpha one"
ticket 7777bbbb-0000 "Alpha one more"
link 7777bbbb-0000 40 "link 'Alpha one more' under #40"
link 7777bbbb-0000 40 "link 'Alpha one' under #40"
res=$(review --ticket "304:7777bbbb:$s0:$a1")
check "links: a title that starts another, under one parent" "link post 2 under #40 (worker 7777bbbb): post.sh --link <post 2's number> --parent 40
link post 1 under #40 (worker 7777bbbb): post.sh --link <post 1's number> --parent 40" "$(links_and_jobs)"

# The third writes the repo out, so its command differs too: comparing jobs
# by command fails on it, and by command, note and worker on the first two.
ticket 8888aaaa-0000 "Written twice"
link 8888aaaa-0000 40 "link 'Written twice' under #40"
link 8888aaaa-0000 40 "Written twice goes under the parent"
link 8888aaaa-0000 40 "Written twice, again" "o/r"
res=$(review --ticket "305:8888aaaa:$s0:$a1")
check "links: one ticket and parent, however worded, once" \
    "link post 1 under #40 (worker 8888aaaa): post.sh --link <post 1's number> --parent 40" "$(links_and_jobs)"

link 9999aaaa-0000 40 "link the ticket starting 'Short'"
link 9999aaaa-0000 40 "link the ticket starting 'Other'"
link 9999aaaa-0000 40 "link the ticket starting 'Other'"
link 9999bbbb-0000 40 "link the ticket starting 'Other'"
res=$(review --ticket "306:9999aaaa:$s0:$a1" --ticket "307:9999bbbb:$a1:$a2")
check "links: unmatched ones are jobs, by note and worker" "job (worker 9999aaaa): $(link_command 40) -- link the ticket starting 'Short'
job (worker 9999aaaa): $(link_command 40) -- link the ticket starting 'Other'
job (worker 9999bbbb): $(link_command 40) -- link the ticket starting 'Other'" "$(links_and_jobs)"

job aaaa1111-0000 "git push origin main" "the work"
job aaaa1111-0000 "claude plugin update p@m" "after the push"
job aaaa2222-0000 "git push origin main" "its own work"
job aaaa2222-0000 "claude plugin update p@m" "the new version"
res=$(review --ticket "308:aaaa1111:$s0:$a1" --ticket "309:aaaa2222:$a1:$a2")
check "jobs: a push and an update several workers wrote, once each" "job (worker aaaa1111): git push origin main -- the work
job (worker aaaa1111): claude plugin update p@m -- after the push" "$(links_and_jobs)"

# --- no findings file at all --------------------------------------------------
command mv "$findings" "$work/findings.saved"
res=$(review --ticket "279:1111aaaa:$s0:$a2"); rc=$?
check "no findings: the range and no close" "0 ticket #279 worker 1111aaaa: $(short "$s0")..$(short "$a2"), 2 commits
close #279: none, its capture wrote no close" "$rc $res"
command mv "$work/findings.saved" "$findings"

# --- usage ---------------------------------------------------------------------
res=$(review); rc=$?
check "no ticket: refused" "1 Error: --ticket is required, once per ticket the run built" "$rc $res"
res=$(review --ticket "279:1111aaaa:$s0"); rc=$?
check "short ticket: refused" "1 Error: --ticket needs N:ID:START:END or N:ID:START:END:DSTART:DEND, not '279:1111aaaa:$s0'" "$rc $res"
res=$(review --ticket "279:1111aaaa:nope:$a2"); rc=$?
check "bad start: refused" "1 Error: --ticket '279:1111aaaa:nope:$a2': START and END must be commits in $project" "$rc $res"
res=$(review --ticket "279:1111aaaa:$s0:$a2:$s0:$a2"); rc=$?
check "Distribution range with none named: refused" "1 Error: --ticket '279:1111aaaa:$s0:$a2:$s0:$a2' gives Distribution commits, but $project names no Distribution repo" "$rc $res"
echo 'not json' >>"$findings"
res=$(review --ticket "279:1111aaaa:$s0:$a2"); rc=$?
check "bad line: refused" "1 Error: the findings file $findings holds a line that is not JSON" "$rc $res"

# --- it changes nothing --------------------------------------------------------
check "nothing posted or closed: only reads" "" "$(grep -v '^issue view [0-9]* --json state --jq .state$' "$work/gh-calls")"

# --- the question's length limit (#322) -----------------------------------------
# Claude Code refuses an AskUserQuestion over about 2,000 characters, and the
# maintainer sees nothing. The texts that build a question from a list say
# what it always carries, where the rest goes, and how to split it.
skill="$root/plugins/mp-ported-skills/skills/supervise"
says() { # <name> <file> <phrase>
    if grep -qF -- "$3" "$skill/$2"; then check "$1" yes yes; else check "$1" "has: $3" "missing in $2"; fi
}
says "review: names the limit" review.md 'about 2,000 characters'
says "review: a margin under it" review.md 'under 1,800 characters'
says "review: what it always carries" review.md 'always carries, however long the run: each ticket'"'"'s range with its commit count, every `fail` and `skip` check line word for word, each ticket to close, each post'"'"'s kind with its title or ticket and its target, each link with its parent, and each job'"'"'s command'
says "review: the rest goes to a file" review.md '`<scratchpad>/review/list.md`'
says "review: the question names its path" review.md 'Name the file'"'"'s full path in the question'
says "review: the message is not relied on" review.md 'the maintainer may not see that message while the question is open'
says "review: never cut an always-carried item" review.md 'Never shorten or drop an item the question always carries'
says "review: always-carried items past the limit" review.md 'When those items pass the limit by themselves'
says "review: the second question too" review.md 'under the same limit as step 3'"'"'s'
says "push: suite output to the list file" push-on-approval.md 'the sweep'"'"'s or the suite'"'"'s indented output (a failing suite shows its last 40 lines) in the review'"'"'s list file'
says "relay: nothing added to the question" report-states.md 'Add nothing to the question text'
says "relay: the worker named where it is seen" report-states.md 'Name the worker in the question'"'"'s header'
says "post: sweep output to the list file" post-on-approval.md 'the sweep'"'"'s indented output in the review'"'"'s list file'
says "push: counts, not commits, in the question" push-on-approval.md 'with each range'"'"'s commit count, the check lines'
says "review: Pick's questions keep the limit" review.md 'each under the same limit'
says "review: a split's answers recorded" review.md 'each part'"'"'s answer in order'
for f in post-on-approval.md push-on-approval.md; do
    if grep -qF "output in the review's question" "$skill/$f"; then check "$f: no output in the question" absent present; else check "$f: no output in the question" absent absent; fi
done
if grep -qF 'its text holding the whole list' "$skill/review.md"; then check "review: no whole list in the question" absent present; else check "review: no whole list in the question" absent absent; fi

echo "supervise-review: $pass passed, $fail failed"
[ "$fail" = 0 ]
