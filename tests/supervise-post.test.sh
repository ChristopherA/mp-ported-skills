#!/bin/sh
# supervise-post.test.sh -- tests for the supervise skill's post.sh, and for
# actions.sh's report of a post it made (#144).
#
# Each case builds a scratch Project and a body file, with a fake `gh` first
# on PATH that records its arguments and the body it was given, and prints
# a URL. The sweep is a stub script that records the file it was given and
# exits as the case asks. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise-post.test.sh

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
# depend on the session running the test.
unset MP_SUPERVISE_HELD CLAUDE_CODE_SESSION_ATTENDED FAKE_GH_FAIL
export CLAUDE_CONFIG_DIR="$work/config"
mkdir -p "$CLAUDE_CONFIG_DIR"

# --- fake gh ---------------------------------------------------------------
# Records its arguments one a line, and the body file's text, then prints
# the URL a real gh prints for the post.
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<EOF
#!/bin/sh
[ -n "\${FAKE_GH_FAIL:-}" ] && { echo "gh: HTTP 404: Not Found" >&2; exit 1; }
printf '%s\n' "\$@" >"$work/gh-args"
prev=""
for a in "\$@"; do
    [ "\$prev" = --body-file ] && command cp "\$a" "$work/gh-body"
    prev=\$a
done
case "\$1 \$2" in
    "issue comment") echo "https://github.com/o/r/issues/\$3#issuecomment-77" ;;
    "issue create") echo "Creating issue in o/r" >&2; echo "https://github.com/o/r/issues/150" ;;
    "api "*)
        # A link's reads and writes (#279), one call a line.
        printf '%s\n' "\$*" >>"$work/gh-api-calls"
        case "\$*" in
            *--method\ POST*) [ -n "\${FAKE_LINK_FAIL:-}" ] && { echo "gh: HTTP 422: already a sub-issue" >&2; exit 1; }; echo '{}' ;;
            *--method\ PATCH*) echo '{}' ;;
            *) n=\${2##*/}; printf '{"id": %s, "html_url": "https://github.com/o/r/issues/%s"}\n' "\$((1000 + n))" "\$n" ;;
        esac ;;
    *) echo "fake gh: unexpected \$*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"
PATH="$work/bin:$PATH"
if [ "$(command -v gh)" != "$work/bin/gh" ]; then
    echo "FAIL fake gh is not first on PATH; not running the rest" >&2
    exit 1
fi

# The sweep stub: records its arguments and the file's text, prints a hit
# and exits 1 when $work/sweep-hit exists.
sweep="$work/sweep.sh"
cat >"$sweep" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >"$work/sweep-args"
command cat "\$1" >"$work/sweep-text"
if [ -f "$work/sweep-hit" ]; then echo "\$1:2: private path"; exit 1; fi
echo 'sweep: clean'
EOF
chmod +x "$sweep"

project="$work/project"
git init -q -b main "$project"
git -C "$project" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
start=$(git -C "$project" rev-parse HEAD)
body="$work/body.md"
printf 'Data point from the #108 run.\n\nThe push closed #108; no grant covered the close.\n' >"$body"
record=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-posted)
marker=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-worker)

post() { # [args...] -- post.sh for worker 2da1baa1 in $project, its output
    sh "$scripts/post.sh" --dir "$project" --id 2da1baa1 "$@" </dev/null 2>&1
}
reset() { command rm -f "$work/gh-args" "$work/gh-body" "$work/sweep-args" "$work/sweep-text" "$work/sweep-hit" "$record" "$marker"; }

# --- --check on a comment: every check passes, nothing is posted -----------
reset
out=$(post --comment 139 --body-file "$body" --sweep "$sweep" --check)
check "check comment: exits 0" "0" "$?"
check "check comment: the command and body, then the checks" "post issue-comment: gh issue comment 139 --body-file $body
body:
  Data point from the #108 run.

  The push closed #108; no grant covered the close.
ok marker: no worker marker in the checkout
ok body: 3 lines
ok sweep: clean" "$out"
check "check comment: the sweep reads the body" "$(command cat "$body")" "$(command cat "$work/sweep-text")"
check "check comment: nothing posted" "no" "$([ -f "$work/gh-args" ] && echo yes || echo no)"
check "check comment: nothing recorded" "no" "$([ -f "$record" ] && echo yes || echo no)"

# --- a comment ---------------------------------------------------------------
out=$(post --comment 139 --body-file "$body" --sweep "$sweep")
check "comment: exits 0" "0" "$?"
check "comment: the last line names the post" "posted issue-comment https://github.com/o/r/issues/139#issuecomment-77" \
    "$(printf '%s\n' "$out" | tail -n 1)"
check "comment: gh gets the command it showed" "issue
comment
139
--body-file
$body" "$(command cat "$work/gh-args")"
check "comment: gh gets the body unchanged" "$(command cat "$body")" "$(command cat "$work/gh-body")"
check "comment: recorded for actions.sh" "2da1baa1 issue-comment https://github.com/o/r/issues/139#issuecomment-77" \
    "$(awk '{ print $1, $3, $4 }' "$record")"
check "comment: recorded with its time" "yes" \
    "$(awk '{ print $2 }' "$record" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' && echo yes || echo no)"

# actions.sh names the post as the supervisor's, for this worker only.
mkdir -p "$CLAUDE_CONFIG_DIR/jobs/2da1baa1"
echo '{}' >"$CLAUDE_CONFIG_DIR/jobs/2da1baa1/state.json"
out=$(sh "$scripts/actions.sh" --id 2da1baa1 --dir "$project" --start "$start" </dev/null 2>&1)
check "actions: the post is the supervisor's" \
    "issue-comment posted by the supervisor on the maintainer's approval: https://github.com/o/r/issues/139#issuecomment-77" \
    "$(printf '%s\n' "$out" | grep '^issue-')"
mkdir -p "$CLAUDE_CONFIG_DIR/jobs/3d2d302a"
echo '{}' >"$CLAUDE_CONFIG_DIR/jobs/3d2d302a/state.json"
out=$(sh "$scripts/actions.sh" --id 3d2d302a --dir "$project" --start "$start" </dev/null 2>&1)
check "actions: another worker's post is not listed" "" "$(printf '%s\n' "$out" | grep '^issue-')"

# --- a new issue -------------------------------------------------------------
reset
out=$(post --create --title "state.sh: match linked blockers by repo" --label ready-for-agent --label bug \
    --repo o/r --body-file "$body" --sweep "$sweep" --check)
check "check create: exits 0" "0" "$?"
check "check create: the command" \
    "post issue-create: gh issue create --repo o/r --title 'state.sh: match linked blockers by repo' --label ready-for-agent --label bug --body-file $body" \
    "$(printf '%s\n' "$out" | head -n 1)"
check "check create: the sweep reads the title and body" "state.sh: match linked blockers by repo
$(command cat "$body")" "$(command cat "$work/sweep-text")"
out=$(post --create --title "state.sh: match linked blockers by repo" --label ready-for-agent --label bug \
    --repo o/r --body-file "$body" --sweep "$sweep")
check "create: exits 0" "0" "$?"
check "create: the last line names the new issue" "posted issue-create https://github.com/o/r/issues/150" \
    "$(printf '%s\n' "$out" | tail -n 1)"
check "create: gh gets the command it showed" "issue
create
--repo
o/r
--title
state.sh: match linked blockers by repo
--label
ready-for-agent
--label
bug
--body-file
$body" "$(command cat "$work/gh-args")"
check "create: recorded" "2da1baa1 issue-create https://github.com/o/r/issues/150" "$(awk '{ print $1, $3, $4 }' "$record")"

# A title with a quote is shown quoted so it reads back as one word.
out=$(post --create --title "don't drop it" --body-file "$body" --no-sweep --check)
check "check create: a quote in the title" "post issue-create: gh issue create --title 'don'\\''t drop it' --body-file $body" \
    "$(printf '%s\n' "$out" | head -n 1)"
check "no sweep: said" "skip sweep: --no-sweep given, the text was not swept" "$(printf '%s\n' "$out" | tail -n 1)"

# --- each failing check is named, and nothing is posted ----------------------
refused() { # <name> <expected fail lines> [post args...]
    name=$1 expected=$2; shift 2
    command rm -f "$work/gh-args" "$record"
    out=$(post "$@")
    rc=$?
    check "$name: exits 2" "2" "$rc"
    check "$name: says which" "$expected" "$(printf '%s\n' "$out" | grep '^fail')"
    check "$name: nothing posted" "no" "$([ -f "$work/gh-args" ] && echo yes || echo no)"
    check "$name: nothing recorded" "no" "$([ -f "$record" ] && echo yes || echo no)"
}

reset
echo 2da1baa1 >"$marker"
refused "marker" "fail marker: worker 2da1baa1 still holds the checkout; stop it and release its marker first" \
    --comment 139 --body-file "$body" --sweep "$sweep"
command rm -f "$marker"

reset
touch "$work/sweep-hit"
refused "sweep hits" "fail sweep: exit 1" --comment 139 --body-file "$body" --sweep "$sweep"
check "sweep hits: its output is shown" "yes" \
    "$(post --comment 139 --body-file "$body" --sweep "$sweep" | grep -q '^  .*:2: private path$' && echo yes || echo no)"

reset
: >"$work/empty.md"
refused "empty body" "fail body: $work/empty.md is empty or blank" --comment 139 --body-file "$work/empty.md" --sweep "$sweep"
printf '\n  \n' >"$work/blank.md"
refused "blank body" "fail body: $work/blank.md is empty or blank" --comment 139 --body-file "$work/blank.md" --sweep "$sweep"

# --- gh prints no URL: the record still has four fields ----------------------
reset
mkdir -p "$work/quiet"
printf '#!/bin/sh\nexit 0\n' >"$work/quiet/gh"
chmod +x "$work/quiet/gh"
out=$(PATH="$work/quiet:$PATH"; post --comment 139 --body-file "$body" --sweep "$sweep")
check "no url: said" "posted issue-comment no-url" "$(printf '%s\n' "$out" | tail -n 1)"
check "no url: actions.sh reads it whole" \
    "issue-comment posted by the supervisor on the maintainer's approval: no-url" \
    "$(sh "$scripts/actions.sh" --id 2da1baa1 --dir "$project" --start "$start" </dev/null 2>&1 | grep '^issue-')"

# --- gh fails ----------------------------------------------------------------
reset
out=$(export FAKE_GH_FAIL=1; post --comment 139 --body-file "$body" --sweep "$sweep")
check "gh fails: exits 3" "3" "$(export FAKE_GH_FAIL=1; post --comment 139 --body-file "$body" --sweep "$sweep" >/dev/null; echo $?)"
check "gh fails: its error is shown" "yes" "$(printf '%s\n' "$out" | grep -q 'HTTP 404' && echo yes || echo no)"
check "gh fails: nothing recorded" "no" "$([ -f "$record" ] && echo yes || echo no)"

# --- usage -------------------------------------------------------------------
usage() { # <name> [post args...] -- exits 1, posting nothing
    name=$1; shift
    command rm -f "$work/gh-args"
    post "$@" >/dev/null
    check "$name: exits 1" "1" "$?"
    check "$name: nothing posted" "no" "$([ -f "$work/gh-args" ] && echo yes || echo no)"
}
usage "no action" --body-file "$body" --sweep "$sweep"
usage "both actions" --comment 139 --create --title t --body-file "$body" --sweep "$sweep"
usage "create without a title" --create --body-file "$body" --sweep "$sweep"
usage "a label on a comment" --comment 139 --label bug --body-file "$body" --sweep "$sweep"
usage "a comment on no number" --comment x --body-file "$body" --sweep "$sweep"
usage "no body file" --comment 139 --sweep "$sweep"
usage "a missing body file" --comment 139 --body-file "$work/nope.md" --sweep "$sweep"
usage "no sweep choice" --comment 139 --body-file "$body"
usage "both sweep choices" --comment 139 --body-file "$body" --sweep "$sweep" --no-sweep
sh "$scripts/post.sh" --id 2da1baa1 --comment 139 --body-file "$body" --no-sweep </dev/null >/dev/null 2>&1
check "no dir: exits 1" "1" "$?"
sh "$scripts/post.sh" --dir "$project" --comment 139 --body-file "$body" --no-sweep </dev/null >/dev/null 2>&1
check "no id: exits 1" "1" "$?"

# A background session posts only on a standing grant: post.sh refuses.
reset
out=$( (export CLAUDE_CODE_SESSION_ATTENDED=0; post --comment 139 --body-file "$body" --sweep "$sweep") )
check "background: refused" "Error: post.sh posts for the maintainer's attended session; a background session posts only on a standing grant" "$out"
check "background: nothing posted" "no" "$([ -f "$work/gh-args" ] && echo yes || echo no)"
out=$( (export CLAUDE_CODE_SESSION_ATTENDED=0; post --comment 139 --body-file "$body" --sweep "$sweep" --check) )
check "background: --check still runs" "ok sweep: clean" "$(printf '%s\n' "$out" | tail -n 1)"

# --- a Local Markdown tracker (#235) ----------------------------------------
# A post is a file edit and one scoped commit, with no gh call: a gh that
# exits 99 logs any call. The repo's own config turns signing off.
lm="$work/lm"
git init -q -b main "$lm"
git -C "$lm" config commit.gpgsign false
git -C "$lm" config user.name t
git -C "$lm" config user.email t@t
mkdir -p "$lm/docs/agents" "$lm/.scratch/api/issues" "$work/gh99"
echo '# Issue tracker: Local Markdown' >"$lm/docs/agents/issue-tracker.md"
printf '# Add the endpoint\n\nStatus: ready-for-agent\n\nThe body.\n' >"$lm/.scratch/api/issues/02-add-endpoint.md"
printf '# Old one\n\nStatus: needs-info\n' >"$lm/.scratch/api/issues/09-old-one.md"
git -C "$lm" add . && git -C "$lm" commit -q -m start
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/gh99-calls"\nexit 99\n' "$work" >"$work/gh99/gh"
chmod +x "$work/gh99/gh"
lmpost() { (PATH="$work/gh99:$PATH"; sh "$scripts/post.sh" --dir "$lm" --id 2da1baa1 "$@" </dev/null 2>&1); }
tf=.scratch/api/issues/02-add-endpoint.md
today=$(date -u +%Y-%m-%d)

out=$(lmpost --comment 'api#02' --body-file "$body" --sweep "$sweep" --check)
check "local check comment: the file and the checks" "post issue-comment: $tf
body:
  Data point from the #108 run.

  The push closed #108; no grant covered the close.
ok marker: no worker marker in the checkout
ok body: 3 lines
ok file: $tf has no changes not committed
ok sweep: clean" "$out"
before=$(git -C "$lm" rev-parse HEAD)
out=$(lmpost --comment 'api#02' --body-file "$body" --sweep "$sweep"); rc=$?
sha=$(git -C "$lm" rev-parse --short HEAD)
check "local comment: exits 0" "0" "$rc"
check "local comment: names the file and commit" "posted issue-comment $tf at $sha" "$(printf '%s\n' "$out" | tail -n 1)"
check "local comment: one commit" "$before" "$(git -C "$lm" rev-parse HEAD~1)"
check "local comment: only the ticket file" "$tf" "$(git -C "$lm" show --format= --name-only HEAD)"
check "local comment: the dated comment" "## Comments

**$today.** Data point from the #108 run.

The push closed #108; no grant covered the close." "$(sed -n '/^## Comments$/,$p' "$lm/$tf")"
check "local comment: recorded" "issue-comment $tf@$sha" "$(cut -d' ' -f3- "$(git -C "$lm" rev-parse --path-format=absolute --git-path mp-supervise-posted)")"
check "local comment: no gh call" "" "$(command cat "$work/gh99-calls" 2>/dev/null)"

# A heading in a comment, and a ticket file with uncommitted changes, are
# refused, with nothing committed.
printf 'A finding.\n\n## Details\n' >"$work/hbody.md"
before=$(git -C "$lm" rev-parse HEAD)
out=$(lmpost --comment 'api#02' --body-file "$work/hbody.md" --no-sweep); rc=$?
check "local heading: refused" "2 fail body: line 3 is a #-heading, which would end the ticket file's ## Comments section" \
    "$rc $(printf '%s\n' "$out" | grep '^fail')"
printf 'A finding.\n\n####\n' >"$work/hbody.md"
out=$(lmpost --comment 'api#02' --body-file "$work/hbody.md" --no-sweep); rc=$?
check "local bare heading: refused" "2 fail body: line 3 is a #-heading, which would end the ticket file's ## Comments section" \
    "$rc $(printf '%s\n' "$out" | grep '^fail')"
echo edit >>"$lm/$tf"
out=$(lmpost --comment 'api#02' --body-file "$body" --no-sweep); rc=$?
check "local dirty: refused" "2 fail file: $tf has changes not committed; commit or drop them first" \
    "$rc $(printf '%s\n' "$out" | grep '^fail')"
git -C "$lm" checkout -q -- "$tf"
check "local refusals: nothing committed" "$before" "$(git -C "$lm" rev-parse HEAD)"

# A line that starts with an issue number is not a heading.
printf 'A finding.\n\n#12 landed first.\n' >"$work/nbody.md"
out=$(lmpost --comment 'api#02' --body-file "$work/nbody.md" --no-sweep); rc=$?
check "local #12 line: posted" "0" "$rc"
check "local #12 line: in the file" "#12 landed first." "$(tail -n 1 "$lm/$tf")"

# A new ticket at the next free NN, Status needs-triage, and its labels.
out=$(lmpost --create --folder api --title 'Count the posts: twice!' --label needs-triage --label bug --label docs --body-file "$body" --sweep "$sweep"); rc=$?
nf=.scratch/api/issues/10-count-the-posts-twice.md
check "local create: exits 0" "0" "$rc"
check "local create: shows the new file" "post issue-create: $nf" "$(printf '%s\n' "$out" | head -n 1)"
check "local create: names the file and commit" "posted issue-create $nf at $(git -C "$lm" rev-parse --short HEAD)" "$(printf '%s\n' "$out" | tail -n 1)"
check "local create: only the new file" "$nf" "$(git -C "$lm" show --format= --name-only HEAD)"
check "local create: the file" "# Count the posts: twice!

Status: needs-triage
Labels: bug, docs

$(command cat "$body")" "$(command cat "$lm/$nf")"
check "local create: the sweep reads the title and body" "Count the posts: twice!
$(command cat "$body")" "$(command cat "$work/sweep-text")"
check "local create, no labels: none" "Status: needs-triage" \
    "$(lmpost --create --folder api --title x --body-file "$body" --no-sweep >/dev/null; sed -n 3,4p "$lm/.scratch/api/issues/11-x.md" | grep .)"
check "local: no gh call" "" "$(command cat "$work/gh99-calls" 2>/dev/null)"

# What each backend refuses.
lmusage() { name=$1; want=$2; shift 2
    before=$(git -C "$lm" rev-parse HEAD)
    out=$(lmpost "$@"); rc=$?
    check "$name: refused" "1 Error: $want" "$rc $out"
    check "$name: nothing committed" "$before" "$(git -C "$lm" rev-parse HEAD)"
}
lmusage "local issue number" "--comment on this tracker needs a Local Markdown id, <feature-slug>#<NN>, not '139'" --comment 139 --body-file "$body" --no-sweep
lmusage "local missing file" "no ticket file .scratch/api/issues/03-*.md in $lm" --comment 'api#03' --body-file "$body" --no-sweep
lmusage "local create, no folder" "--create on a Local Markdown tracker needs --folder <feature-slug>" --create --title t --body-file "$body" --no-sweep
lmusage "local create, missing folder" "no folder .scratch/web in $lm" --create --folder web --title t --body-file "$body" --no-sweep
lmusage "local --repo" "--repo names a GitHub repo, and this tracker is Local Markdown" --comment 'api#02' --repo o/r --body-file "$body" --no-sweep
out=$(post --comment 'api#02' --body-file "$body" --no-sweep); rc=$?
check "github: a Local Markdown id refused" "1 Error: --comment 'api#02' is a Local Markdown id, but $project's docs/agents/issue-tracker.md does not name a Local Markdown tracker (backend none)" "$rc $out"
out=$(post --create --folder api --title t --body-file "$body" --no-sweep); rc=$?
check "github: --folder refused" "1 Error: --folder goes with --create on a Local Markdown tracker" "$rc $out"
echo 2da1baa1 >"$(git -C "$lm" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
out=$(lmpost --comment 'api#02' --body-file "$body" --no-sweep); rc=$?
check "local marker: refused" "2" "$rc"
command rm -f "$(git -C "$lm" rev-parse --path-format=absolute --git-path mp-supervise-worker)"

# --- a sub-issue link (#279) -------------------------------------------------
# The loop-end review links a ticket a capture filed under its parent, at
# the place the capture named. No body and no sweep: a link has no text.
reset; command rm -f "$work/gh-api-calls"
out=$(post --link 290 --parent 40 --before 281 --check); rc=$?
check "check link: exits 0" "0" "$rc"
check "check link: the action and the checks" "post sub-issue: #290 under #40, before #281
ok marker: no worker marker in the checkout" "$out"
check "check link: no gh call" "" "$(command cat "$work/gh-api-calls" 2>/dev/null)"

out=$(post --link 290 --parent 40 --before 281); rc=$?
check "link: exits 0" "0" "$rc"
check "link: reads both ids, links, then moves" "api repos/{owner}/{repo}/issues/290
api repos/{owner}/{repo}/issues/281
api --method POST repos/{owner}/{repo}/issues/40/sub_issues -F sub_issue_id=1290
api --method PATCH repos/{owner}/{repo}/issues/40/sub_issues/priority -F sub_issue_id=1290 -F before_id=1281" \
    "$(command cat "$work/gh-api-calls")"
check "link: the last line names the link" "posted sub-issue https://github.com/o/r/issues/290" "$(printf '%s\n' "$out" | tail -n 1)"
check "link: recorded" "2da1baa1 sub-issue https://github.com/o/r/issues/290" "$(awk '{ print $1, $3, $4 }' "$record")"

reset; command rm -f "$work/gh-api-calls"
out=$(post --link 290 --parent 40 --repo o/r); rc=$?
check "link, no place: linked at the end" "0 api repos/o/r/issues/290
api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=1290" "$rc $(command cat "$work/gh-api-calls")"
check "link, no place: shown" "post sub-issue: #290 under #40, at the end" "$(printf '%s\n' "$out" | head -n 1)"

reset; command rm -f "$work/gh-api-calls"
out=$(post --link 290 --parent 40 --after 281); rc=$?
check "link after: moves after" "0 api --method PATCH repos/{owner}/{repo}/issues/40/sub_issues/priority -F sub_issue_id=1290 -F after_id=1281" \
    "$rc $(tail -n 1 "$work/gh-api-calls")"

reset; command rm -f "$work/gh-api-calls"
out=$( (FAKE_LINK_FAIL=1 && export FAKE_LINK_FAIL && post --link 290 --parent 40 --before 281) ); rc=$?
check "link fails: exits 3" "3" "$rc"
check "link fails: no move" "api --method POST repos/{owner}/{repo}/issues/40/sub_issues -F sub_issue_id=1290" "$(tail -n 1 "$work/gh-api-calls")"
check "link fails: nothing recorded" "no" "$([ -f "$record" ] && echo yes || echo no)"

reset; command rm -f "$work/gh-api-calls"
echo 3d2d302a >"$marker"
out=$(post --link 290 --parent 40); rc=$?
check "link, marker: refused" "2 no" "$rc $([ -f "$work/gh-api-calls" ] && echo yes || echo no)"
reset

linkusage() { name=$1; want=$2; shift 2
    out=$(post "$@"); rc=$?
    check "$name: refused" "1 Error: $want" "$rc $out"
}
linkusage "link, no parent" "--link needs --parent P" --link 290
linkusage "link, both places" "give --before or --after, not both" --link 290 --parent 40 --before 1 --after 2
linkusage "link and comment" "give one of --comment N, --create or --link N" --link 290 --parent 40 --comment 139 --body-file "$body" --no-sweep
linkusage "link, a body" "--body-file goes with --comment or --create, not --link" --link 290 --parent 40 --body-file "$body"
linkusage "link, not a number" "--link needs an issue number, not 'api#02'" --link 'api#02' --parent 40
linkusage "parent, not a number" "--parent needs an issue number, not 'x'" --link 290 --parent x
linkusage "place without link" "--parent, --before and --after go with --link" --comment 139 --parent 40 --body-file "$body" --no-sweep
out=$(lmpost --link 2 --parent 1); rc=$?
check "local link: refused" "1 Error: --link links a GitHub sub-issue, and this tracker is Local Markdown, where a ticket names its parent on its Part of: line" "$rc $out"

echo "supervise-post: $pass passed, $fail failed"
[ "$fail" = 0 ]
