#!/bin/sh
# local-tracker.sh -- a capture's tracker writes on a Local Markdown tracker
# (#236): new ticket files, comments, label and in-motion moves and closes,
# each an edit of ticket files, and one commit of them. No gh call.
#
# On Local Markdown (docs/agents/issue-tracker.md, #233) a ticket is the file
# .scratch/<feature-slug>/issues/<NN>-<slug>.md, its id `<feature-slug>#<NN>`.
# A tracker write there is no shared action (#234), so a capture makes it and
# goes on, attended or not, and commits all its edits together.
#
# Usage:
#   local-tracker.sh [--dir DIR] create --folder SLUG --title T --status ROLE
#                    [--label L]... [--part-of NN] [--blocked-by 'NN, SLUG#NN'|none]
#                    [--before NN] --body-file F
#   local-tracker.sh [--dir DIR] comment ID --body-file F
#   local-tracker.sh [--dir DIR] label ID (--add L | --remove L)...
#   local-tracker.sh [--dir DIR] in-motion ID
#   local-tracker.sh [--dir DIR] close ID --reason R
#   local-tracker.sh [--dir DIR] commit --message M PATH...
#
# Each edit prints a `changed: <path> (<what>)` line per file it changed, the
# list a capture's report names; create first prints `created: <id> <path>`.
#   create     writes the file at the folder's next free NN: `# <title>`,
#              `Status:` (a triage role; an unattended capture,
#              CLAUDE_CODE_SESSION_ATTENDED=0, files only needs-triage),
#              `Labels:`, `Part of: <NN>-<slug>`, `Blocked by:`, then the
#              body. A --blocked-by entry in another feature folder is
#              `<feature-slug>#<NN>`, and goes on the `Blocked by:` line in
#              that form; one in the same folder goes on as its NN.
#              --before NN places it ahead of ticket NN by adding the new
#              NN to that ticket's `Blocked by:` line; nothing is renamed.
#   comment    appends the body under `## Comments`, opening with today's
#              date (UTC) in bold; a body holding a #-heading is refused.
#   label      adds and removes labels on the `Labels:` line, dropping the
#              line when none is left.
#   in-motion  adds in-motion to the ticket and removes it from every other
#              open ticket file (no `Closed:` line), in every folder; when the
#              ticket's `Part of:` parent holds in-motion it changes nothing
#              and says so, since the parent stays the work in flight.
#   close      writes `Closed: <today> -- <reason>`, leaving `Status:` as it
#              is. A close held for a Distribution push (before-clear.sh's
#              note) is not written: list it with the push instead.
#   commit     commits the named ticket files, paths relative to the repo's
#              top, in one commit with a Signed-off-by line, signed as the
#              repo's config says; prints `committed <sha>: <paths>`.
#
# Exits 0 on success, 1 on a usage error or a refused or failed write.

set -u
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/../../supervise/scripts/tracker.sh"
. "$here/../../supervise/scripts/ticket.sh"

fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
need_value() { [ $# -ge 2 ] || fail "$1 needs a value"; }

DIR=.
if [ "${1-}" = --dir ]; then need_value "$@"; DIR=$2; shift 2; fi
[ $# -gt 0 ] || fail "a command is required: create, comment, label, in-motion, close or commit"
CMD=$1; shift
case $CMD in
    (--help)
        sed -n '/^# Usage:/,/^#   local-tracker.sh .* commit /p' "$0" | sed 's/^# \{0,1\}//'
        exit 0 ;;
    (create | comment | label | in-motion | close | commit) ;;
    (*) fail "unknown command: $CMD" ;;
esac

[ -d "$DIR" ] || fail "not a directory: $DIR"
top=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) || fail "not a git checkout: $DIR"
backend=$(ticket_backend_of "$DIR")
[ "$backend" = local ] ||
    fail "local-tracker.sh writes a Local Markdown tracker, and docs/agents/issue-tracker.md names $backend"

# The ticket id each command but create and commit takes first.
ID=
case $CMD in
    (comment | label | in-motion | close)
        [ $# -gt 0 ] || fail "$CMD needs a ticket id, <feature-slug>#<NN>"
        ID=$1; shift
        why=$(ticket_check local "$ID") || fail "this tracker needs $why"
        path=$(ticket_file "$top" "$ID") || fail "$path" ;;
esac

FOLDER= TITLE= STATUS= LABELS= PARTOF= BLOCKED= BLOCKED_SET= BEFORE= BODY= REASON= MESSAGE=
ADDS= REMOVES=
nl='
'
# for_cmd <option> <command>...: refuses an option the command does not read.
for_cmd() {
    fc_opt=$1; shift
    case " $* " in (*" $CMD "*) return 0 ;; esac
    fail "$fc_opt goes with $(printf '%s' "$*" | sed 's/ /, /g'), not $CMD"
}
while [ $# -gt 0 ]; do
    case "$1" in
        (--folder)     for_cmd "$1" create; need_value "$@"; FOLDER=$2; shift 2 ;;
        (--title)      for_cmd "$1" create; need_value "$@"; TITLE=$2; shift 2 ;;
        (--status)     for_cmd "$1" create; need_value "$@"; STATUS=$2; shift 2 ;;
        (--label)      for_cmd "$1" create; need_value "$@"; LABELS="$LABELS$2$nl"; shift 2 ;;
        (--part-of)    for_cmd "$1" create; need_value "$@"; PARTOF=$2; shift 2 ;;
        (--blocked-by) for_cmd "$1" create; need_value "$@"; BLOCKED=$2; BLOCKED_SET=1; shift 2 ;;
        (--before)     for_cmd "$1" create; need_value "$@"; BEFORE=$2; shift 2 ;;
        (--body-file)  for_cmd "$1" create comment; need_value "$@"; BODY=$2; shift 2 ;;
        (--add)        for_cmd "$1" label; need_value "$@"; ADDS="$ADDS$2$nl"; shift 2 ;;
        (--remove)     for_cmd "$1" label; need_value "$@"; REMOVES="$REMOVES$2$nl"; shift 2 ;;
        (--reason)     for_cmd "$1" close; need_value "$@"; REASON=$2; shift 2 ;;
        (--message)    for_cmd "$1" commit; need_value "$@"; MESSAGE=$2; shift 2 ;;
        (-*) fail "unknown option for $CMD: $1" ;;
        (*) [ "$CMD" = commit ] || fail "unexpected argument: $1"; break ;;
    esac
done

today=$(date -u +%Y-%m-%d)

# labels_of <file>: its Labels: line, one label a line.
labels_of() {
    ticket_header "$1" Labels | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep .
}
# has_label <file> <label>
has_label() { labels_of "$1" | grep -qxF -- "$2"; }
# join_labels: the labels on stdin, one a line, as a Labels: value, each
# once, in order, comma-separated.
join_labels() { grep . | awk '!seen[$0]++' | paste -sd, - | sed 's/,/, /g'; }
# set_labels <file> <adds> <removes>: rewrites the Labels: line, adds last,
# and prints the new list, `none` when empty.
set_labels() {
    sl_new=$({ labels_of "$1" | grep -vxF -e "$3" -e "$2"; printf '%s' "$2"; } | join_labels)
    if [ -n "$sl_new" ]; then ticket_set_header "$1" Labels "$sl_new"; else ticket_set_header "$1" Labels; fi ||
        fail "could not write $1"
    printf '%s\n' "${sl_new:-none}"
}
# is_open <file>: no Closed: line, and not a resolved wayfinder ticket, as
# resuming's state.sh reads closure.
is_open() {
    [ -z "$(ticket_header "$1" Closed)" ] || return 1
    [ -z "$(ticket_header "$1" Type)" ] || [ "$(ticket_header "$1" Status)" != resolved ]
}
# id_of <relative path>: `<feature-slug>#<NN>` as the file names it.
id_of() {
    io_slug=${1#.scratch/}; io_slug=${io_slug%%/*}
    io_nn=${1##*/}; io_nn=${io_nn%%-*}
    printf '%s#%s\n' "$io_slug" "$io_nn"
}
# folder_ticket <slug> <NN or NN-slug> <what>: the file of ticket NN in the
# folder, relative to top, NN matched by value; fails naming <what>.
folder_ticket() {
    ft_path=$(ticket_number_file "$top" "$1" "$2") || fail "$3: $ft_path"
    printf '%s\n' "$ft_path"
}
# body_check <file>: refuses a missing or blank body.
body_check() {
    [ -n "$1" ] || fail "--body-file is required"
    [ -f "$1" ] || fail "no such body file: $1"
    grep -q '[^[:space:]]' "$1" || fail "the body file $1 is empty or blank"
}

case $CMD in
(create)
    [ -n "$FOLDER" ] || fail "create needs --folder <feature-slug>"
    ticket_kind "$FOLDER#01" >/dev/null || fail "--folder needs a <feature-slug>, not '$FOLDER'"
    [ -d "$top/.scratch/$FOLDER/issues" ] || fail "no folder .scratch/$FOLDER/issues"
    [ -n "$TITLE" ] || fail "create needs --title"
    case $STATUS in
        (needs-triage | needs-info | ready-for-agent | ready-for-human | wontfix) ;;
        ('') fail "create needs --status, a triage role" ;;
        (*) fail "--status needs a triage role, not '$STATUS'" ;;
    esac
    [ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" != 0 ] || [ "$STATUS" = needs-triage ] ||
        fail "an unattended capture files needs-triage, not $STATUS"
    body_check "$BODY"
    partof=
    if [ -n "$PARTOF" ]; then
        partof=$(folder_ticket "$FOLDER" "$PARTOF" --part-of) || exit 1
        partof=${partof##*/}; partof=${partof%.md}
    fi
    blocked=
    if [ -n "$BLOCKED_SET" ]; then
        case $BLOCKED in
            (none | '') blocked=none ;;
            (*) # Split with globbing off; ticket_file's glob needs it back on.
                set -f
                set -- $(printf '%s' "$BLOCKED" | tr ',' ' ')
                set +f
                for b in "$@"; do
                    # <feature-slug>#<NN> names another folder's ticket (#304).
                    # A bare #NN is in the folder, as a bare NN is.
                    bslug=$FOLDER bnum=$b
                    case $b in
                        ('#'*) bnum=${b#'#'} ;;
                        (*'#'*)
                            bslug=${b%%#*} bnum=${b#*#}
                            ticket_kind "$bslug#01" >/dev/null || fail "--blocked-by: not a <feature-slug>: $bslug" ;;
                    esac
                    bpath=$(folder_ticket "$bslug" "$bnum" --blocked-by) || exit 1
                    bnn=${bpath##*/}; bnn=${bnn%%-*}
                    [ "$bslug" = "$FOLDER" ] || bnn="$bslug#$bnn"
                    blocked="${blocked:+$blocked, }$bnn"
                done ;;
        esac
    fi
    before=
    [ -z "$BEFORE" ] || { before=$(folder_ticket "$FOLDER" "$BEFORE" --before) || exit 1; }
    new=$(ticket_new_path "$top" "$FOLDER" "$TITLE")
    nn=${new##*/}; nn=${nn%%-*}
    labels=$(printf '%s' "$LABELS" | join_labels)
    {
        printf '# %s\n\nStatus: %s\n' "$TITLE" "$STATUS"
        [ -z "$labels" ] || printf 'Labels: %s\n' "$labels"
        [ -z "$partof" ] || printf 'Part of: %s\n' "$partof"
        [ -z "$blocked" ] || printf 'Blocked by: %s\n' "$blocked"
        printf '\n'
        cat "$BODY"
    } >"$top/$new" || fail "could not write $new"
    echo "created: $FOLDER#$nn $new"
    echo "changed: $new (new)"
    if [ -n "$before" ]; then
        old=$(ticket_header "$top/$before" 'Blocked by')
        case $old in
            ('' | none) line=$nn ;;
            (*) line="$old, $nn" ;;
        esac
        ticket_set_header "$top/$before" 'Blocked by' "$line" || fail "could not write $before"
        echo "changed: $before (Blocked by: $line)"
    fi ;;
(comment)
    body_check "$BODY"
    heading=$(ticket_heading_line "$BODY")
    [ -z "$heading" ] ||
        fail "line $heading of the body is a #-heading, which would end the ticket file's ## Comments section"
    block=$(mktemp) || fail "mktemp failed"
    if ticket_comment_block "$today" "$BODY" "$block" && ticket_append "$top/$path" "$block"; then
        rm -f "$block"
    else
        rm -f "$block"; fail "could not write $path"
    fi
    echo "changed: $path (comment)" ;;
(label)
    [ -n "$ADDS$REMOVES" ] || fail "label needs --add or --remove"
    now=$(set_labels "$top/$path" "$ADDS" "$REMOVES") || exit 1
    echo "changed: $path (Labels: $now)" ;;
(in-motion)
    is_open "$top/$path" || fail "$ID is closed, so it cannot be the work in flight"
    parent=$(ticket_header "$top/$path" 'Part of')
    if [ -n "$parent" ]; then
        slug=${ID%%#*}
        ppath=$(folder_ticket "$slug" "$parent" "the Part of: line of $path") || exit 1
        if has_label "$top/$ppath" in-motion; then
            echo "in-motion: none, its parent $(id_of "$ppath") holds in-motion and stays the work in flight"
            exit 0
        fi
    fi
    changed=0
    if ! has_label "$top/$path" in-motion; then
        now=$(set_labels "$top/$path" in-motion '') || exit 1
        echo "changed: $path (Labels: $now)"; changed=1
    fi
    for f in "$top"/.scratch/*/issues/[0-9]*-*.md; do
        [ -f "$f" ] || continue
        rel=${f#"$top"/}
        [ "$rel" != "$path" ] || continue
        has_label "$f" in-motion && is_open "$f" || continue
        now=$(set_labels "$f" '' in-motion) || exit 1
        echo "changed: $rel (Labels: $now)"; changed=1
    done
    [ "$changed" = 1 ] || echo "in-motion: none, $ID already holds it and no other open ticket does" ;;
(close)
    [ -n "$REASON" ] || fail "close needs --reason"
    [ -z "$(ticket_header "$top/$path" Closed)" ] || fail "$ID is already closed: $(ticket_header "$top/$path" Closed)"
    ticket_set_header "$top/$path" Closed "$today -- $REASON" || fail "could not write $path"
    echo "changed: $path (Closed: $today -- $REASON)" ;;
(commit)
    [ -n "$MESSAGE" ] || fail "commit needs --message"
    [ $# -gt 0 ] || fail "commit needs the ticket files to commit"
    for p in "$@"; do
        rest=${p#.scratch/}; pslug=${rest%%/*}
        case $p in
            (.scratch/*/issues/*.md) [ "$rest" = "$pslug/issues/${rest##*/}" ] ||
                fail "$p is not a ticket file under .scratch/<feature-slug>/issues/" ;;
            (*) fail "$p is not a ticket file under .scratch/<feature-slug>/issues/" ;;
        esac
        [ -n "$(git -C "$top" status --porcelain -- "$p" 2>/dev/null)" ] || fail "$p has no change to commit"
    done
    git -C "$top" add -- "$@" || fail "git add failed"
    git -C "$top" commit -q -s -m "$MESSAGE" -- "$@" </dev/null || fail "the commit failed; the edits stay in the working tree"
    # arrivals.sh reads this line, `committed <sha>: ` at its start, to credit
    # the commit to the session that made it.
    printf 'committed %s: %s\n' "$(git -C "$top" rev-parse --short HEAD)" "$*" ;;
esac
