#!/bin/sh
# records.sh -- where the supervisor's records in a checkout's git folder
# are, and the push, post and watch record lines, for the supervise
# scripts to source (#211, #267).
#
# The records are mp-supervise-pushed (push.sh), mp-supervise-posted
# (post.sh, close.sh), mp-supervise-watched (watch.sh) and
# mp-capture-findings (capturing's findings.sh: what an unattended capture
# would have posted or run, for the loop-end review; #278, and the review's
# mark on a comment it dropped; #330), each written
# with --dir the Project folder. records_path resolves a record in the main
# git folder of the repo holding the folder it is given, the same file
# `git rev-parse --git-path <name>` names in the Project folder. So a reader
# given a worker's cwd in a linked worktree, which has a git folder of its
# own, finds the Project folder's record, not none (#182).
#
# push.sh appends one line to mp-supervise-pushed per push:
#   <key> <upstream> <old> <new> <time>
# and, for a checked push (#188), after the time:
#   ` checked-push`, a tab, the grant's citation, a tab, the check lines
#   joined by `; `
# <key> is the worker's session id for a worker's push, or `pre-launch`
# for a push /supervise makes before its first launch (#223): an opaque
# key, matched whole. <upstream> is the remote branch, as `origin/main`, or
# `distribution:origin/main` for a Distribution repo's push. A line from
# before push.sh wrote a time has four fields.
#
# Usage:
#   . "$(dirname -- "$0")/records.sh"
#   path=$(records_path FOLDER NAME)     # status 1 when FOLDER is in no repo
#   records_push_write FILE KEY UPSTREAM OLD NEW TIME [CITATION CHECKS]
#                                        # appends the line; the write's status
#   lines=$(records_lines FILE KEY)      # KEY's lines, in any of the three
#                                        # records; none for no file
#   line=$(records_push_last LINES UPSTREAM)
#                                        # the last of LINES for UPSTREAM
#   records_push_read LINE               # sets records_push_id, _upstream,
#                                        # _old, _new, _time, _mark (empty or
#                                        # checked-push), _citation, _checks
#
# post.sh and close.sh append one line to mp-supervise-posted per post or
# close (#267):
#   <id> <time> <action> <url>[ project][ approved]
# and watch.sh one line to mp-supervise-watched per return:
#   <id> <time> <state>
#   records_posted_write FILE ID TIME ACTION URL [MARK...]
#   records_posted_read LINE             # sets records_posted_id, _time,
#                                        # _action, _url, _project, _approved
#   records_watched_write FILE ID TIME STATE
#   records_watched_read LINE            # sets records_watched_id, _time,
#                                        # _state
# Error text is the caller's.

records_tab=$(printf '\t')

# records_path <folder> <name>: the record's absolute path.
records_path() {
    records_common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
    [ -n "$records_common" ] || return 1
    printf '%s/%s\n' "$records_common" "$2"
}

# records_push_write <file> <key> <upstream> <old> <new> <time> [<citation> <checks>]:
# append one line; with a citation and checks, a checked push's. A tab or
# newline in either is written as a space, so the line keeps its layout.
records_push_write() {
    records_push_suffix=""
    if [ $# -ge 8 ]; then
        records_push_suffix=$(printf ' checked-push\t%s\t%s' "$(printf '%s' "$7" | tr '\t\n' '  ')" \
            "$(printf '%s' "$8" | tr '\t\n' '  ')")
    fi
    printf '%s %s %s %s %s%s\n' "$2" "$3" "$4" "$5" "$6" "$records_push_suffix" >>"$1"
}

# records_lines <file> <key>: the record's lines whose first field is
# <key>, in order, for the push, post and watch records alike. No file, or
# an empty path, has none.
records_lines() {
    [ -n "$1" ] && [ -f "$1" ] || return 0
    records_key=$2 awk '$1 == ENVIRON["records_key"]' "$1"
}

# records_push_read <line>: set the line's fields, as the header names them.
records_push_read() {
    records_push_head=${1%%"$records_tab"*}
    records_push_citation=""
    records_push_checks=""
    case $1 in
        (*"$records_tab"*)
            records_push_rest=${1#*"$records_tab"}
            records_push_citation=${records_push_rest%%"$records_tab"*}
            case $records_push_rest in
                (*"$records_tab"*) records_push_checks=${records_push_rest#*"$records_tab"} ;;
            esac ;;
    esac
    IFS=' ' read -r records_push_id records_push_upstream records_push_old records_push_new \
        records_push_time records_push_mark records_push_more <<EOF_RECORDS_LINE
$records_push_head
EOF_RECORDS_LINE
    [ "$records_push_mark" = checked-push ] || records_push_mark=""
}

# records_push_last <lines> <upstream>: the last of the lines whose
# upstream is <upstream>, or nothing. Run it in $( ) and read the line it
# prints with records_push_read.
records_push_last() {
    records_push_found=""
    while IFS= read -r records_push_line; do
        [ -n "$records_push_line" ] || continue
        records_push_read "$records_push_line"
        [ "$records_push_upstream" != "$2" ] || records_push_found=$records_push_line
    done <<EOF_RECORDS_LINES
$1
EOF_RECORDS_LINES
    [ -z "$records_push_found" ] || printf '%s\n' "$records_push_found"
}

# records_posted_write <file> <id> <time> <action> <url> [<mark>...]:
# append one post line, `<id> <time> <action> <url>`, then each mark given,
# in the one order the line keeps: ` project` (a close in a Project with no
# Distribution repo), then ` approved` (a close the maintainer approved).
# Other marks are not written. The url is one word: a Local Markdown
# `<file> at <sha>` is written `<file>@<sha>`.
records_posted_write() {
    records_posted_line=$(printf '%s %s %s %s' "$2" "$3" "$4" "$(printf '%s' "$5" | sed 's/ at /@/')")
    records_posted_file=$1
    shift 5
    records_posted_w_project="" records_posted_w_approved=""
    for records_posted_m in "$@"; do
        case $records_posted_m in
            (project) records_posted_w_project=" project" ;;
            (approved) records_posted_w_approved=" approved" ;;
        esac
    done
    printf '%s%s%s\n' "$records_posted_line" "$records_posted_w_project" "$records_posted_w_approved" >>"$records_posted_file"
}

# records_posted_read <line>: set records_posted_id, _time, _action, _url,
# _project (empty or project) and _approved (empty or approved). A mark is
# found wherever it sits after the url, and a line from before the marks,
# four fields, has neither: an issue-close there was a Distribution push's.
records_posted_read() {
    IFS=' 	' read -r records_posted_id records_posted_time records_posted_action records_posted_url \
        records_posted_rest <<EOF_RECORDS_POSTED
$1
EOF_RECORDS_POSTED
    records_posted_project=""
    records_posted_approved=""
    case " $records_posted_rest " in (*" project "*) records_posted_project=project ;; esac
    case " $records_posted_rest " in (*" approved "*) records_posted_approved=approved ;; esac
}

# records_watched_write <file> <id> <time> <state>: append one watch line,
# `<id> <time> <state>`, with the state's first line only.
records_watched_write() {
    printf '%s %s %s\n' "$2" "$3" "$(printf '%s\n' "$4" | sed -n 1p)" >>"$1"
}

# records_watched_read <line>: set records_watched_id, _time and _state,
# the state with its spaces. Fields split on spaces and tabs, as the post
# line's do.
records_watched_read() {
    IFS=' 	' read -r records_watched_id records_watched_time records_watched_state <<EOF_RECORDS_WATCHED
$1
EOF_RECORDS_WATCHED
}
