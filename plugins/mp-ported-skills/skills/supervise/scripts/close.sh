#!/bin/sh
# close.sh -- hold a stopped worker's ticket while its Distribution push
# waits, and settle it once the maintainer has answered (#186, #203); in a
# Project with no Distribution repo, close the ticket once the supervisor's
# push of the Project landed (--pushed only, #261).
#
# A worker closes nothing itself: the hook and the wrappers refuse its
# close, whatever docs/agents/supervision.md grants (docs/adr/0009). When
# the ticket's work is done, its capture writes `gh issue close <N>` to the
# findings file as a job. In a Project with a Distribution repo, Push on
# approval then runs this before it checks the push, then after the check
# or the maintainer's answer:
#
#   --held      before the push is checked or asked: the ticket stays open
#               (reopened if it was closed), is relabelled ready-for-human,
#               and gets a comment naming the unpushed commits and that the
#               push waits on the maintainer, so a supervisor session that
#               ends at any later point leaves a ticket /supervise's next
#               step does not build again; on a ticket already held it
#               prints `held already <url>` and runs nothing more
#   --pushed    the push landed: close the ticket, then remove
#               ready-for-human if it carries it, with a comment naming
#               the pushed commit, under the Project's issue-close grant or
#               the maintainer's own approval of the close (--approved).
#               In a Project with no Distribution repo, nothing was held,
#               but the close the capture wrote waits on the push the
#               supervisor then makes; there --pushed
#               checks the Project's own branch instead (#261), and only
#               --pushed runs. With --at SHA, the loop-end review's push of
#               the tickets before a declined one (#279): the upstream need
#               only hold SHA, the ticket's last commit, since the declined
#               ticket's commits after it stay local
#   --declined  the push was declined: on a held ticket, a comment says so;
#               on one not held, it is held as --held holds it, with a
#               comment that the push was declined
#   --failed F  `push.sh --check` failed, its output in file F: a comment
#               gives F's `fail` lines, and the ticket is held as above if
#               it was not already
#
# A ticket is held when it is open, carries ready-for-human and not
# ready-for-agent, and has the comment --held posts (hold_lead below); the
# comments are read only when the labels already say held.
#
# Every comment goes on a public issue, so it names no local path (#288):
# the Project is "this repo", the Distribution repo "the Distribution repo"
# with its GitHub owner/name when its remote is on GitHub (github.sh), and
# in --failed's fail lines any other absolute path reads "<local path>".
#
# The commands are built from the options, never from the worker's text.
# Label strings come from DIR's docs/agents/triage-labels.md, as capturing's
# live-check.sh reads them.
#
# Checks, each printed as `ok <check>: ...` or `fail <check>: ...`:
#   marker        no worker marker in the checkout
#   distribution  DIR names a Distribution repo, or, for --pushed, names
#                 none and DIR's own repo is checked: the repo worker ID's
#                 launch checked, from its launch record (marker_dist,
#                 #239), and distribution.sh's read of origin only when
#                 the launch left none
#   upstream      --pushed: the Distribution repo (or DIR's) is even with
#                 its upstream, or with --at, its upstream holds SHA;
#                 the others: it holds commits its upstream lacks
#   grant         --pushed: the Project grants issue-close, or --approved
#                 was given (then printed as `skip grant: ...`)
#
# Without --check, when every check passes, it runs the commands, each
# printed as `ran: gh ...`. --pushed on a ticket already closed prints
# `closed already: #N` and records nothing, since the close was not the
# supervisor's. Otherwise --pushed prints `closed <url>` and appends
# `ID <time> issue-close <url>` to the checkout's mp-supervise-posted
# (records.sh), with ` project` added when no Distribution repo is named,
# and then ` approved` with --approved, which actions.sh reads to
# name the close as the supervisor's, after the push, and record.sh to keep
# the worker's wait off the waits on a human; record.sh lists an approved
# close as a close on approval, and a close under the grant not at all
# (#276). --held prints `held open
# <url>`, --declined and --failed `kept open <url>`; they record nothing:
# the ticket now waits on the maintainer.
#
# Once the close has landed (`closed` or `closed already`, on either
# tracker), --pushed removes worker ID's launch record (#164,
# marker_record_path), the last read of it (#239): the loop-end review runs
# push.sh before it, and nothing reads the record after it. A held,
# declined or failed ticket keeps its record, for the close that settles
# it later, and so does one whose run ends with no close (a parked ticket,
# or one with work left); those records stay in the git folder.
#
# All are refused in a background session (CLAUDE_CODE_SESSION_ATTENDED=0),
# as push.sh and post.sh are, though --check still runs there.
#
# On a Local Markdown tracker (docs/agents/issue-tracker.md, #235) the
# ticket is a <feature-slug>#<NN> id and every outcome is an edit of its
# file and one commit scoped to it, with no gh call: --pushed adds a
# `Closed: <date> -- <reason>` line and the comment, and leaves `Status:` as
# it is; --held, --declined and --failed remove any `Closed:` line, set
# `Status: ready-for-human` and add the comment. Comments go under
# `## Comments`, dated today (UTC). A ticket is held there when it has no
# `Closed:` line, its `Status:` is ready-for-human, and a comment opens with
# hold_lead after its date. The close is no shared action there (#234), so
# the grant is not checked (`skip grant: ...`), and a `file` check refuses
# a ticket file with changes not committed. The result lines name
# `<file> at <sha>` where GitHub names the issue's URL (recorded as
# `<file>@<sha>`), `closed already` and
# `held already` the file.
#
# Usage:
#   close.sh --dir DIR --id ID --ticket N|SLUG#NN
#            (--held | --pushed [--at SHA] [--approved] | --declined | --failed FILE)
#            [--check]
#
# Exits 0 when every check passed (and, without --check, the commands ran);
# 1 on a usage error (a --failed FILE that is missing or holds no `fail`
# line among them) or in a background session; 2 when a check failed,
# with nothing run; 3 when gh itself failed.

set -u
here=$(dirname -- "$0")
. "$here/marker.sh"
. "$here/own-repo.sh"
. "$here/records.sh"
. "$here/tracker.sh"
. "$here/ticket.sh"
. "$here/github.sh"

DIR=""
ID=""
TICKET=""
OUTCOME=""
FAILED_FILE=""
APPROVED=0
CHECK=0
AT=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
set_outcome() {
    [ -z "$OUTCOME" ] || [ "$OUTCOME" = "$1" ] || fail "give one of --held, --pushed, --declined or --failed"
    OUTCOME=$1
}
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)      need_value "$@"; DIR="$2"; shift 2 ;;
        --id)       need_value "$@"; ID="$2"; shift 2 ;;
        --ticket)   need_value "$@"; TICKET="${2#\#}"; shift 2 ;;
        --pushed)   set_outcome pushed; shift ;;
        --declined) set_outcome declined; shift ;;
        --held)     set_outcome held; shift ;;
        --failed)   need_value "$@"; set_outcome failed; FAILED_FILE="$2"; shift 2 ;;
        --approved) APPROVED=1; shift ;;
        --at)       need_value "$@"; AT="$2"; shift 2 ;;
        --check)    CHECK=1; shift ;;
        --help)
            printf 'Usage: close.sh --dir DIR --id ID --ticket N (--held | --pushed [--at SHA] [--approved] | --declined | --failed FILE) [--check]\n'
            printf 'Holds a worker'\''s ticket open for the maintainer while its Distribution push waits, and closes it once the push landed.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$ID" ] || fail "--id is required"
[ -n "$TICKET" ] || fail "--ticket is required"
ticket_kind "$TICKET" >/dev/null || fail "--ticket needs an issue number or a <feature-slug>#<NN> id, not '$TICKET'"
[ -n "$OUTCOME" ] || fail "one of --held, --pushed, --declined or --failed is required"
[ "$APPROVED" = 0 ] || [ "$OUTCOME" = pushed ] || fail "--approved goes with --pushed"
# The record's mark for a close the maintainer approved, which record.sh
# lists as a close on approval; a close under the grant asked nobody (#276).
approved_tag=""
[ "$APPROVED" = 0 ] || approved_tag=approved
[ -z "$AT" ] || [ "$OUTCOME" = pushed ] || fail "--at goes with --pushed"
[ -d "$DIR" ] || fail "not a directory: $DIR"
fail_lines=""
if [ "$OUTCOME" = failed ]; then
    [ -f "$FAILED_FILE" ] || fail "--failed needs push.sh --check's output in a file: no file $FAILED_FILE"
    fail_lines=$(grep '^fail ' "$FAILED_FILE")
    [ -n "$fail_lines" ] || fail "$FAILED_FILE holds no fail line, so no check failed"
fi
if [ "$CHECK" = 0 ] && [ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ]; then
    fail "close.sh settles a ticket for the maintainer's attended session; a background session closes only on a standing grant"
fi
DIR=$(CDPATH= cd -- "$DIR" && pwd -P)
git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "not a git checkout: $DIR"
# The tracker (#235), read from the working tree as resuming's state.sh
# reads it.
backend=$(ticket_backend_of "$DIR")
if [ "$backend" = local ]; then
    why=$(ticket_check local "$TICKET") || fail "--ticket on this tracker needs $why"
    top=$(git -C "$DIR" rev-parse --show-toplevel)
    ticket_path=$(ticket_file "$top" "$TICKET") || fail "$ticket_path in $top"
elif [ "$(ticket_kind "$TICKET")" = local ]; then
    fail "--ticket '$TICKET' is a Local Markdown id, but $DIR's docs/agents/issue-tracker.md does not name a Local Markdown tracker (backend $backend)"
fi
REF=$(ticket_ref "$TICKET")

# drop_launch_record: the close landed, so worker ID's launch record is read
# no more (#239). A record that cannot be removed only stays behind.
drop_launch_record() {
    launch_record=$(marker_record_path "$DIR" "$ID" 2>/dev/null) || return 0
    command rm -f "$launch_record"
}

failed=0
ok() { printf 'ok %s\n' "$1"; }
bad() { printf 'fail %s\n' "$1"; failed=1; }

echo "close $OUTCOME: $REF"

marker=$(marker_path "$DIR")
if [ -f "$marker" ]; then
    bad "marker: worker $(marker_holder "$marker") still holds the checkout; stop it and release its marker first"
else
    ok "marker: no worker marker in the checkout"
fi

DIST=""
# REPO is the repo whose push the ticket waited on: the Distribution repo,
# or, with none named, the Project's own (--pushed only, #261).
REPO=""
# The repo worker ID's launch checked, from its launch record, and origin's
# doc only when the launch left none (marker_dist, #239): a doc changed on
# origin after the launch must not move the close to another repo.
marker_dist "$DIR" "$ID" "$here/distribution.sh" 2>/dev/null
dist_rc=$?
DIST=$marker_dist_repo
if [ "$dist_rc" != 0 ]; then
    bad "distribution: distribution.sh failed in $DIR"
elif [ -z "$DIST" ]; then
    if [ "$OUTCOME" = pushed ]; then
        REPO=$DIR
        ok "distribution: none named, so $DIR's own branch is checked"
    else
        bad "distribution: $DIR names no Distribution repo, so its ticket is not held; only --pushed runs there"
    fi
elif ! real=$(own_repo_top "$DIST"); then
    bad "distribution: $DIST is not a git checkout of its own"
    DIST=""
else
    DIST=$real
    REPO=$DIST
    ok "distribution: $DIST"
fi

head_line=""
unpushed=""
# How the close's comment names where the work landed.
landed_at="is even with its upstream at"
if [ -n "$REPO" ]; then
    if ! n=$(git -C "$REPO" rev-list --count '@{upstream}..HEAD' 2>/dev/null); then
        bad "upstream: $REPO has no upstream to compare with"
    elif [ "$OUTCOME" = pushed ] && [ -n "$AT" ]; then
        if ! at=$(git -C "$REPO" rev-parse -q --verify "$AT^{commit}"); then
            bad "upstream: $AT is not a commit in $REPO"
        elif git -C "$REPO" merge-base --is-ancestor "$at" '@{upstream}'; then
            head_line=$(git -C "$REPO" log -1 --format='%h %s' "$at")
            landed_at="holds on its upstream"
            ok "upstream: $REPO's upstream holds $head_line"
        else
            bad "upstream: $REPO's upstream does not hold $(git -C "$REPO" rev-parse --short "$at"); push it first"
        fi
    elif [ "$OUTCOME" = pushed ]; then
        if [ "$n" = 0 ]; then
            head_line=$(git -C "$REPO" log -1 --format='%h %s')
            ok "upstream: $REPO is even with its upstream at $head_line"
        else
            bad "upstream: $REPO still holds $n commit(s) its upstream lacks; push first"
        fi
    elif [ "$n" = 0 ]; then
        bad "upstream: $REPO is even with its upstream, so nothing is unpushed; was the push made?"
    else
        unpushed=$(git -C "$REPO" log '@{upstream}..HEAD' --format='%h %s')
        ok "upstream: $REPO holds $n commit(s) its upstream lacks"
        printf '%s\n' "$unpushed" | sed 's/^/  /'
    fi
fi

# How a comment names each repo (#288): the issue is public, and a local
# path tells its reader nothing while showing the maintainer's machine. The
# comment sits on the Project's own tracker, so the Project is "this repo";
# the Distribution repo is named by its GitHub owner/name when its remote
# is on GitHub.
dist_label="the Distribution repo"
if [ -n "$DIST" ] && dist_slug=$(github_repo_slug "$DIST"); then
    dist_label="the Distribution repo $dist_slug"
fi
dist_label_start="The${dist_label#the}"
if [ -n "$DIST" ]; then repo_label=$dist_label; else repo_label="this repo"; fi
# public_text: stdin with each local path replaced, for a comment: the
# Project's checkout by "this repo", the Distribution repo's by its label,
# and any other absolute path by "<local path>". A path counts only up to a
# space, a quote or a bracket, so a URL's "//" is never one. DIR and DIST
# are absolute here, resolved above: a relative one would match inside
# ordinary text. A subshell, so its variables reach no later command.
public_text() (
    proj_real=$(CDPATH= cd -- "$DIR" 2>/dev/null && pwd -P)
    proj_top=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)
    PT_PROJ=$(printf '%s\n' "$DIR" "$proj_real" "$proj_top")
    PT_DIST=$DIST
    PT_DIST_LABEL=$dist_label
    export PT_PROJ PT_DIST PT_DIST_LABEL
    awk '
        # swap(line, path, label): path replaced where it ends at a
        # character no path name holds.
        function swap(line, p, r,    out, i, nx) {
            out = ""
            while (p != "" && (i = index(line, p)) > 0) {
                nx = substr(line, i + length(p), 1)
                if (nx ~ /[A-Za-z0-9._\/-]/) {
                    out = out substr(line, 1, i + length(p) - 1)
                } else {
                    out = out substr(line, 1, i - 1) r
                }
                line = substr(line, i + length(p))
            }
            return out line
        }
        BEGIN {
            np = split(ENVIRON["PT_PROJ"], proj, "\n")
            dist = ENVIRON["PT_DIST"]; dlabel = ENVIRON["PT_DIST_LABEL"]
        }
        {
            line = swap($0, dist, dlabel)
            for (k = 1; k <= np; k++) line = swap(line, proj[k], "this repo")
            out = ""
            while (match(line, /(^|[ \t\047"`(=:])\/[^\/ \t\047"`)][^ \t\047"`)]*/)) {
                lead = substr(line, RSTART, 1)
                if (lead == "/") lead = ""
                out = out substr(line, 1, RSTART - 1) lead "<local path>"
                line = substr(line, RSTART + RLENGTH)
            }
            print out line
        }'
)

if [ "$backend" = local ]; then
    if [ -n "$(git -C "$top" status --porcelain -- "$ticket_path" 2>&1)" ]; then
        bad "file: $ticket_path has changes not committed; commit or drop them first"
    else
        ok "file: $ticket_path has no changes not committed"
    fi
fi

# grant.sh exits 3 on a Local Markdown tracker (#234), read from origin as
# its grants are: the close there is a ticket-file edit, no shared action.
# On a working tree that names Local Markdown too, that edit is made below
# (#235); one that names another tracker while origin names Local Markdown
# is refused before any gh call, and grant.sh's line is never a citation.
if [ "$backend" = local ]; then
    cited="" grant_rc=3
else
    cited=$(sh "$here/grant.sh" --dir "$DIR" --action issue-close </dev/null 2>/dev/null)
    grant_rc=$?
fi
if [ "$backend" = local ]; then
    [ "$OUTCOME" != pushed ] || [ "$APPROVED" = 1 ] ||
        echo "skip grant: the tracker is Local Markdown, where the close is an edit to the ticket file, not a shared action"
elif [ "$grant_rc" = 3 ]; then
    bad "tracker: origin's docs/agents/issue-tracker.md in $DIR names Local Markdown, where the close is an edit to the ticket file, not a shared action, but the working tree's names another tracker; settle the doc first"
fi
if [ "$OUTCOME" = pushed ]; then
    if [ "$APPROVED" = 1 ]; then
        echo "skip grant: --approved given, the maintainer approved the close"
    elif [ "$grant_rc" = 0 ]; then
        ok "grant: $cited"
    elif [ "$grant_rc" != 3 ]; then
        bad "grant: the Project grants no issue-close; ask the maintainer, then run with --approved"
    fi
fi

[ "$failed" = 0 ] || exit 2
[ "$CHECK" = 0 ] || exit 0

err=$(mktemp) || fail "mktemp failed"
body=$(mktemp) || fail "mktemp failed"
trap 'command rm -f "$err" "$body"' EXIT
# run <gh args...>: gh in DIR, printed first; exits 3 when it fails.
run() {
    echo "ran: gh $*"
    if ! out=$(cd "$DIR" && gh "$@" </dev/null 2>"$err"); then
        command cat "$err" >&2
        printf 'Error: gh %s failed\n' "$*" >&2
        exit 3
    fi
}

# --- Local Markdown (#235): the outcome is one commit of the ticket file.
if [ "$backend" = local ]; then
    tfile="$top/$ticket_path"
    today=$(date -u +%Y-%m-%d)
    hold_lead='The Distribution push is waiting on the maintainer, so this ticket is held open'
    closed_line=$(ticket_header "$tfile" Closed)
    held=0
    if [ "$OUTCOME" != pushed ] && [ -z "$closed_line" ] &&
        [ "$(ticket_header "$tfile" Status)" = ready-for-human ] &&
        ticket_comments "$tfile" | jq -e --arg l "$hold_lead" -s \
            'any(.[]; sub("^\\*\\*[0-9]{4}-[0-9]{2}-[0-9]{2}\\.\\*\\* "; "") | startswith($l))' >/dev/null; then
        held=1
    fi
    # commit_ticket <message>: commits the file alone, and prints the sha;
    # on a failure puts the file back and exits 3.
    commit_ticket() {
        if ! sha=$(ticket_commit "$top" "$ticket_path" "$1" 2>"$err"); then
            command cat "$err" >&2
            git -C "$top" checkout -q HEAD -- "$ticket_path" 2>/dev/null
            printf 'Error: the commit of %s failed, and the file was put back\n' "$ticket_path" >&2
            exit 3
        fi
        echo "ran: commit $sha $ticket_path"
    }
    # comment_ticket: the body appended as today's comment.
    block=$(mktemp) || fail "mktemp failed"
    trap 'command rm -f "$err" "$body" "$block"' EXIT
    comment_ticket() { ticket_comment_block "$today" "$body" "$block" && ticket_append "$tfile" "$block"; }
    if [ "$OUTCOME" = pushed ]; then
        if [ -n "$DIST" ]; then
            landed="the Distribution push landed" record_tag=""
        else
            landed="the push landed" record_tag=project
        fi
        if [ -n "$closed_line" ]; then
            echo "closed already: $ticket_path"
            drop_launch_record
            exit 0
        fi
        printf 'Closed after %s: %s %s %s.\n' "$landed" "$repo_label" "$landed_at" "$head_line" >"$body"
        ticket_set_header "$tfile" Closed "$today -- $landed at $(printf '%s' "$head_line" | cut -d' ' -f1)" &&
            comment_ticket || fail "the edit of $ticket_path failed"
        commit_ticket "Close $TICKET after the push"
        echo "closed $ticket_path at $sha"
        record=$(records_path "$DIR" mp-supervise-posted)
        records_posted_write "$record" "$ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" issue-close "$ticket_path@$sha" $record_tag $approved_tag ||
            echo "note the close was not recorded in $record, so record.sh will count the worker's wait for it as a human's"
        drop_launch_record
        exit 0
    fi
    if [ "$OUTCOME" = held ] && [ "$held" = 1 ]; then
        echo "held already $ticket_path"
        exit 0
    fi
    human=ready-for-human
    case $OUTCOME in
        held)
            {
                printf '%s for them (Status: %s) until it lands. %s holds these commits its upstream lacks:\n\n' "$hold_lead" "$human" "$dist_label_start"
                printf '%s\n' "$unpushed" | sed 's/^/- /'
            } >"$body" ;;
        declined)
            if [ "$held" = 1 ]; then
                printf 'The Distribution push was declined, so this ticket stays held for the maintainer (Status: %s). Its unpushed commits are listed in the comment that held it.\n' "$human" >"$body"
            else
                {
                    printf 'The Distribution push was declined, so this ticket stays open and waits on the maintainer (Status: %s). %s holds these commits its upstream lacks:\n\n' "$human" "$dist_label_start"
                    printf '%s\n' "$unpushed" | sed 's/^/- /'
                } >"$body"
            fi ;;
        failed)
            {
                printf 'The Distribution push was not asked: `push.sh --check` failed, so this ticket stays held for the maintainer (Status: %s). The failed checks:\n\n```\n' "$human"
                printf '%s\n' "$fail_lines" | public_text
                printf '```\n'
            } >"$body" ;;
    esac
    { [ -z "$closed_line" ] || ticket_set_header "$tfile" Closed; } &&
        ticket_set_header "$tfile" Status "$human" &&
        comment_ticket || fail "the edit of $ticket_path failed"
    case $OUTCOME in
        held) commit_ticket "Hold $TICKET open while its Distribution push waits" ;;
        declined) commit_ticket "Keep $TICKET open: its Distribution push was declined" ;;
        failed) commit_ticket "Keep $TICKET open: its Distribution push check failed" ;;
    esac
    if [ "$OUTCOME" = held ]; then
        echo "held open $ticket_path at $sha"
    else
        echo "kept open $ticket_path at $sha"
    fi
    exit 0
fi

# Label string for a triage role, as live-check.sh reads it.
label_for() {
    l=""
    if [ -f "$DIR/docs/agents/triage-labels.md" ]; then
        l=$(awk -F'|' -v role="$1" '
            { r = $2; s = $3; gsub(/[ `]/, "", r); gsub(/[ `]/, "", s) }
            r == role && s != "" { print s; exit }' "$DIR/docs/agents/triage-labels.md")
    fi
    printf '%s' "${l:-$1}"
}

run issue view "$TICKET" --json state,labels,url
view=$out
url=$(printf '%s' "$view" | jq -r '.url // empty')
[ -n "$url" ] || url=no-url
agent=$(label_for ready-for-agent)
human=$(label_for ready-for-human)
# has_label <label>: the ticket carries it.
has_label() { printf '%s' "$view" | jq -e --arg l "$1" '[.labels[].name] | index($l)' >/dev/null; }
state=$(printf '%s' "$view" | jq -r '.state')
# The first words of the comment --held posts, which mark the ticket held.
hold_lead='The Distribution push is waiting on the maintainer, so this ticket is held open'
held=0
if [ "$OUTCOME" != pushed ] && [ "$state" != CLOSED ] && has_label "$human" && ! has_label "$agent"; then
    run issue view "$TICKET" --json comments
    ! printf '%s' "$out" | jq -e --arg l "$hold_lead" 'any(.comments[].body; startswith($l))' >/dev/null || held=1
fi

if [ "$OUTCOME" = pushed ]; then
    if [ -n "$DIST" ]; then
        landed="the Distribution push landed" record_tag=""
    else
        landed="the push landed" record_tag=project
    fi
    printf 'Closed after %s: %s %s %s.\n' "$landed" "$repo_label" "$landed_at" "$head_line" >"$body"
    if [ "$state" = CLOSED ]; then
        # Someone else closed it, so the close is not the supervisor's.
        echo "closed already: #$TICKET"
        drop_launch_record
        exit 0
    fi
    run issue close "$TICKET" --comment "$(command cat "$body")"
    echo "closed $url"
    drop_launch_record
    record=$(records_path "$DIR" mp-supervise-posted)
    records_posted_write "$record" "$ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" issue-close "$url" $record_tag $approved_tag ||
        echo "note the close was not recorded in $record, so record.sh will count the worker's wait for it as a human's"
    # After the close, so a failed close leaves the ticket held, not
    # unlabelled; a closed ticket left ready-for-human is built by nothing.
    ! has_label "$human" || run issue edit "$TICKET" --remove-label "$human"
    exit 0
fi

# --held, --declined and --failed: the ticket stays open for the maintainer.
if [ "$OUTCOME" = held ] && [ "$held" = 1 ]; then
    echo "held already $url"
    exit 0
fi
[ "$state" != CLOSED ] || run issue reopen "$TICKET"
case $OUTCOME in
    held)
        {
            printf '%s for them (%s) until it lands. %s holds these commits its upstream lacks:\n\n' "$hold_lead" "$human" "$dist_label_start"
            printf '%s\n' "$unpushed" | sed 's/^/- /'
        } >"$body" ;;
    declined)
        if [ "$held" = 1 ]; then
            printf 'The Distribution push was declined, so this ticket stays held for the maintainer (%s). Its unpushed commits are listed in the comment that held it.\n' "$human" >"$body"
        else
            {
                printf 'The Distribution push was declined, so this ticket stays open and waits on the maintainer (%s). %s holds these commits its upstream lacks:\n\n' "$human" "$dist_label_start"
                printf '%s\n' "$unpushed" | sed 's/^/- /'
            } >"$body"
        fi ;;
    failed)
        {
            printf 'The Distribution push was not asked: `push.sh --check` failed, so this ticket stays held for the maintainer (%s). The failed checks:\n\n```\n' "$human"
            printf '%s\n' "$fail_lines" | public_text
            printf '```\n'
        } >"$body" ;;
esac
run issue comment "$TICKET" --body-file "$body"
set --
! has_label "$agent" || set -- "$@" --remove-label "$agent"
has_label "$human" || set -- "$@" --add-label "$human"
[ $# = 0 ] || run issue edit "$TICKET" "$@"
if [ "$OUTCOME" = held ]; then
    echo "held open $url"
else
    echo "kept open $url"
fi
