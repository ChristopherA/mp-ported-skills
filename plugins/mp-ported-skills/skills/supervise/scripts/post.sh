#!/bin/sh
# post.sh -- post a stopped worker's issue comment or new issue for the
# maintainer, after checking it (#144).
#
# A worker's capture lists a finding it could not post when no standing
# grant covers `gh issue comment` or `gh issue create`, either ending its
# turn on `Waiting on: gh issue comment N` or ending on a statement. The
# maintainer approves the post in the supervisor's attended session, and
# the supervisor runs this: one named, checked action, as push.sh is for a
# push (docs/adr/0007). The command is built from the options, never run
# from the worker's command text, so nothing in that text is evaluated.
#
# Before the checks it prints the command it will run, quoted as a shell
# would read it, and the body file's text, its non-blank lines indented:
#   post <action>: gh issue ...
#   body:
#     <each line>
# Checks, each printed as `ok <check>: ...` or `fail <check>: ...`:
#   marker  no worker marker in the checkout (the worker was stopped and
#           release.sh run)
#   body    the body file holds a line that is not blank
#   sweep   the --sweep command, run in DIR with a file holding the title
#           (for a new issue) and the body appended, exits 0; on a hit its
#           output follows, indented. CMD is shell code: give one command,
#           since the file is appended to its last one
#
# Without --check, when every check passes, it runs the command and prints
# `posted <action> <url>` (`no-url` when gh printed none), and appends
# `ID <time> <action> <url>` to the checkout's mp-supervise-posted
# (records.sh), which actions.sh reads to
# name the post as the supervisor's, and record.sh to keep the worker's wait
# for it off the waits on a human; a `note` line follows when that write
# fails.
#
# On a Local Markdown tracker (docs/agents/issue-tracker.md, #235) a post is
# a file edit and a commit scoped to it, with no gh call: --comment
# <feature-slug>#<NN> appends the body under the ticket file's `## Comments`
# as a comment dated today (UTC), and --create --folder <feature-slug>
# writes .scratch/<feature-slug>/issues/<NN>-<slug>.md at the next free NN,
# with `Status: needs-triage` and a `Labels:` line from --label. The first
# line reads `post <action>: <file>`, the comment adds a `body` check that it
# holds no `#`-heading, a run of `#` then a space or the line end (one
# would end the `## Comments` section), and a `file` check that the ticket file holds no uncommitted changes, and the result
# reads `posted <action> <file> at <sha>`, recorded as `<file>@<sha>`.
#
# A post is refused in a background session (CLAUDE_CODE_SESSION_ATTENDED=0),
# as push.sh refuses a push, though --check still runs there: there an issue
# comment or new issue goes only on a standing grant.
#
# Usage:
#   post.sh --dir DIR --id ID (--comment N|SLUG#NN
#                              | --create --title T [--folder SLUG] [--label L]...)
#           [--repo OWNER/REPO] --body-file FILE (--sweep CMD | --no-sweep)
#           [--check]
#
# Exits 0 when every check passed (and, without --check, the post landed);
# 1 on a usage error or in a background session; 2 when a check failed,
# with nothing posted; 3 when gh itself failed.

set -u
. "$(dirname -- "$0")/marker.sh"
. "$(dirname -- "$0")/records.sh"
. "$(dirname -- "$0")/tracker.sh"
. "$(dirname -- "$0")/ticket.sh"

DIR=""
ID=""
COMMENT=""
CREATE=0
TITLE=""
LABELS=""
FOLDER=""
REPO=""
BODY=""
SWEEP=""
NO_SWEEP=0
CHECK=0

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)       need_value "$@"; DIR="$2"; shift 2 ;;
        --id)        need_value "$@"; ID="$2"; shift 2 ;;
        --comment)   need_value "$@"; COMMENT="${2#\#}"; shift 2 ;;
        --create)    CREATE=1; shift ;;
        --title)     need_value "$@"; TITLE="$2"; shift 2 ;;
        --label)     need_value "$@"; LABELS="$LABELS$2
"; shift 2 ;;
        --repo)      need_value "$@"; REPO="$2"; shift 2 ;;
        --folder)    need_value "$@"; FOLDER="$2"; shift 2 ;;
        --body-file) need_value "$@"; BODY="$2"; shift 2 ;;
        --sweep)     need_value "$@"; SWEEP="$2"; shift 2 ;;
        --no-sweep)  NO_SWEEP=1; shift ;;
        --check)     CHECK=1; shift ;;
        --help)
            printf 'Usage: post.sh --dir DIR --id ID (--comment N|SLUG#NN | --create --title T [--folder SLUG] [--label L]...) [--repo OWNER/REPO]\n'
            printf '               --body-file FILE (--sweep CMD | --no-sweep) [--check]\n'
            printf 'Checks a stopped worker'\''s issue comment or new issue and, without --check, posts it.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$ID" ] || fail "--id is required"
if [ -n "$COMMENT" ] && [ "$CREATE" = 1 ]; then
    fail "give --comment N or --create, not both"
fi
[ -n "$COMMENT" ] || [ "$CREATE" = 1 ] || fail "--comment N or --create is required"
[ -z "$COMMENT" ] || ticket_kind "$COMMENT" >/dev/null ||
    fail "--comment needs an issue number or a <feature-slug>#<NN> id, not '$COMMENT'"
if [ "$CREATE" = 1 ]; then
    [ -n "$TITLE" ] || fail "--create needs --title"
else
    [ -z "$TITLE" ] || fail "--title goes with --create, not --comment"
    [ -z "$LABELS" ] || fail "--label goes with --create, not --comment"
fi
[ -n "$BODY" ] || fail "--body-file is required"
[ -f "$BODY" ] || fail "no such body file: $BODY"
if [ -n "$SWEEP" ] && [ "$NO_SWEEP" = 1 ]; then
    fail "give --sweep or --no-sweep, not both"
fi
[ -n "$SWEEP" ] || [ "$NO_SWEEP" = 1 ] ||
    fail "--sweep CMD is required, or --no-sweep to post with the text unswept"
[ -d "$DIR" ] || fail "not a directory: $DIR"
if [ "$CHECK" = 0 ] && [ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ]; then
    fail "post.sh posts for the maintainer's attended session; a background session posts only on a standing grant"
fi
DIR=$(CDPATH= cd -- "$DIR" && pwd -P)
git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "not a git checkout: $DIR"

# The tracker (#235). Local Markdown takes a <feature-slug>#<NN> id and a
# --folder for a new ticket; GitHub takes neither.
backend=$(ticket_backend_of "$DIR")
if [ "$backend" = local ]; then
    top=$(git -C "$DIR" rev-parse --show-toplevel)
    [ -z "$REPO" ] || fail "--repo names a GitHub repo, and this tracker is Local Markdown"
    if [ "$CREATE" = 1 ]; then
        [ -n "$FOLDER" ] || fail "--create on a Local Markdown tracker needs --folder <feature-slug>"
        ticket_kind "$FOLDER#01" >/dev/null || fail "--folder needs a <feature-slug>, not '$FOLDER'"
        [ -d "$top/.scratch/$FOLDER" ] || fail "no folder .scratch/$FOLDER in $top"
    else
        why=$(ticket_check local "$COMMENT") || fail "--comment on this tracker needs $why"
        ticket_path=$(ticket_file "$top" "$COMMENT") || fail "$ticket_path in $top"
    fi
else
    [ -z "$FOLDER" ] || fail "--folder goes with --create on a Local Markdown tracker"
    [ -z "$COMMENT" ] || [ "$(ticket_kind "$COMMENT")" = github ] ||
        fail "--comment '$COMMENT' is a Local Markdown id, but $DIR's docs/agents/issue-tracker.md does not name a Local Markdown tracker (backend $backend)"
fi

# The command, as positional parameters, built only from the options.
if [ "$CREATE" = 1 ]; then
    action=issue-create
    set -- issue create
    [ -z "$REPO" ] || set -- "$@" --repo "$REPO"
    set -- "$@" --title "$TITLE"
    oldIFS=$IFS
    IFS='
'
    set -f
    for l in $LABELS; do set -- "$@" --label "$l"; done
    set +f
    IFS=$oldIFS
else
    action=issue-comment
    set -- issue comment "$COMMENT"
    [ -z "$REPO" ] || set -- "$@" --repo "$REPO"
fi
set -- "$@" --body-file "$BODY"

# quote <word>: the word as a shell reads it back, single-quoted only when
# it holds anything but plain characters.
quote() {
    case "$1" in
        '' | *[!A-Za-z0-9_./:@%+=,-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
        *) printf '%s' "$1" ;;
    esac
}
shown="gh"
for w in "$@"; do shown="$shown $(quote "$w")"; done
if [ "$backend" = local ] && [ "$CREATE" = 1 ]; then
    # The next free NN in the folder, two digits at least, and a slug from
    # the title.
    last=0
    for f in "$top/.scratch/$FOLDER/issues/"[0-9]*-*.md; do
        [ -f "$f" ] || continue
        n=${f##*/}; n=${n%%-*}
        case $n in (*[!0-9]*) continue ;; esac
        n=$(printf '%s\n' "$n" | sed 's/^0*//'); n=${n:-0}
        [ "$n" -le "$last" ] || last=$n
    done
    nn=$(printf '%02d' $((last + 1)))
    slug=$(printf '%s' "$TITLE" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9][^a-z0-9]*/-/g; s/^-//; s/-$//' | cut -c 1-50 | sed 's/-$//')
    ticket_path=".scratch/$FOLDER/issues/$nn-${slug:-ticket}.md"
    shown=$ticket_path
elif [ "$backend" = local ]; then
    shown=$ticket_path
fi

failed=0
ok() { printf 'ok %s\n' "$1"; }
bad() { printf 'fail %s\n' "$1"; failed=1; }

echo "post $action: $shown"
echo "body:"
sed '/./s/^/  /' "$BODY"

marker=$(marker_path "$DIR")
if [ -f "$marker" ]; then
    bad "marker: worker $(head -n 1 "$marker") still holds the checkout; stop it and release its marker first"
else
    ok "marker: no worker marker in the checkout"
fi

lines=$(grep -c '' "$BODY")
if ! grep -q '[^[:space:]]' "$BODY"; then
    bad "body: $BODY is empty or blank"
elif [ "$lines" = 1 ]; then
    ok "body: 1 line"
else
    ok "body: $lines lines"
fi
if [ "$backend" = local ] && [ "$CREATE" = 0 ]; then
    heading=$(grep -nE '^#+([[:space:]]|$)' "$BODY" | head -n 1 | cut -d: -f1)
    if [ -n "$heading" ]; then
        bad "body: line $heading is a #-heading, which would end the ticket file's ## Comments section"
    fi
    if [ -n "$(git -C "$top" status --porcelain -- "$ticket_path" 2>&1)" ]; then
        bad "file: $ticket_path has changes not committed; commit or drop them first"
    else
        ok "file: $ticket_path has no changes not committed"
    fi
fi

if [ "$NO_SWEEP" = 1 ]; then
    echo "skip sweep: --no-sweep given, the text was not swept"
else
    text=$(mktemp)
    { [ -z "$TITLE" ] || printf '%s\n' "$TITLE"; command cat "$BODY"; } >"$text"
    swept=$(cd "$DIR" && sh -c "$SWEEP"' "$1"' sh "$text" </dev/null 2>&1)
    rc=$?
    command rm -f "$text"
    if [ "$rc" = 0 ]; then
        ok "sweep: clean"
    else
        bad "sweep: exit $rc"
        printf '%s\n' "$swept" | sed 's/^/  /'
    fi
fi

[ "$failed" = 0 ] || exit 2
[ "$CHECK" = 0 ] || exit 0

# post_local: the file edit and its commit (#235); prints the result's
# `<file> at <sha>`.
post_local() {
    pl_today=$(date -u +%Y-%m-%d)
    if [ "$CREATE" = 1 ]; then
        pl_labels=$(printf '%s' "$LABELS" | grep -vx 'needs-triage' | grep . | paste -sd, - | sed 's/,/, /g')
        {
            printf '# %s\n\nStatus: needs-triage\n' "$TITLE"
            [ -z "$pl_labels" ] || printf 'Labels: %s\n' "$pl_labels"
            printf '\n'
            cat "$BODY"
        } >"$top/$ticket_path" || return 1
        pl_msg="Add ticket $FOLDER#$nn: $TITLE"
    else
        pl_block=$(mktemp) || return 1
        ticket_comment_block "$pl_today" "$BODY" "$pl_block" &&
            ticket_append "$top/$ticket_path" "$pl_block"
        pl_rc=$?
        rm -f "$pl_block"
        [ "$pl_rc" = 0 ] || return 1
        pl_msg="Comment on $COMMENT"
    fi
    if pl_sha=$(ticket_commit "$top" "$ticket_path" "$pl_msg"); then
        printf '%s at %s\n' "$ticket_path" "$pl_sha"
    else
        if [ "$CREATE" = 1 ]; then
            git -C "$top" rm -q --cached -- "$ticket_path" 2>/dev/null
            rm -f "$top/$ticket_path"
        else
            git -C "$top" checkout -q HEAD -- "$ticket_path" 2>/dev/null
        fi
        return 1
    fi
}

err=$(mktemp)
if [ "$backend" = local ]; then
    if ! url=$(post_local 2>"$err"); then
        command cat "$err" >&2
        command rm -f "$err"
        printf 'Error: the %s to %s failed, and the file was put back\n' "$action" "$ticket_path" >&2
        exit 3
    fi
    command rm -f "$err"
elif ! out=$(cd "$DIR" && gh "$@" </dev/null 2>"$err"); then
    command cat "$err" >&2
    command rm -f "$err"
    printf 'Error: %s failed\n' "$shown" >&2
    exit 3
else
    command rm -f "$err"
    url=$(printf '%s\n' "$out" | grep '^https\{0,1\}://' | tail -n 1)
    [ -n "$url" ] || url=no-url
fi
echo "posted $action $url"
record=$(records_path "$DIR" mp-supervise-posted)
# The record's url is one word, <file>@<sha> on Local Markdown.
printf '%s %s %s %s\n' "$ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$action" "$(printf '%s' "$url" | sed 's/ at /@/')" >>"$record" ||
    echo "note the post was not recorded in $record, so record.sh will count the worker's wait for it as a human's"
