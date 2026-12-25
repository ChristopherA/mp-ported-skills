#!/bin/sh
# findings.sh -- an unattended capture's findings file (#278, docs/adr/0009).
#
# A supervised worker commits only: the hook and the wrappers refuse its
# comments, new tickets, relabels, links, closes and pushes, whatever
# docs/agents/supervision.md grants. So when nobody can answer, capturing
# writes each thing it would have posted or run here instead, and the
# loop-end review (#279) reads the file, lists it for the maintainer and
# posts what is approved. The review marks there each comment it dropped
# (#330).
#
# The file is mp-capture-findings in the main git folder of the repo
# holding DIR, found with supervise's records.sh (records_path), so a
# worktree finds the Project folder's file. One JSON object per line,
# appended:
#   {"time": <epoch>, "session": "<id>" | null, "kind": "comment",
#    "ticket": <N>, "body": "<text>"}
#   {"time": ..., "session": ..., "kind": "ticket", "title": "<text>",
#    "labels": ["<label>", ...], "body": "<text>"}
#   {"time": ..., "session": ..., "kind": "job", "command": "<command>",
#    "note": "<text>"}
#   {"time": ..., "session": "<id>", "kind": "dropped", "ticket": <N>}
# A comment is one for an open ticket, which keeps its number; a ticket is
# a new one, drafted whole; a job is any other action (a relabel, a
# sub-issue link or reorder, a close, a push, a plugin update), as the
# command that would take it. A dropped line is the supervisor's, not a
# capture's: the review left out the comment worker <id> wrote for ticket N,
# so launch.sh no longer names it to N's worker (#330). Carrying a ticket's Blocked by: line and its
# place in the parent's order is #124's.
#
# Usage:
#   findings.sh [--dir DIR] path
#   findings.sh [--dir DIR] [--session ID] add --kind comment --ticket N --body-file F
#   findings.sh [--dir DIR] [--session ID] add --kind ticket --title T [--label L]... --body-file F
#   findings.sh [--dir DIR] [--session ID] add --kind job --command C [--note T]
#   findings.sh [--dir DIR] --session ID add --kind dropped --ticket N
#
# DIR defaults to the working directory. `path` prints the file's path;
# `add` appends one line and prints `finding: <kind> -> <path>`. Exits 1,
# writing nothing, on a usage error, a body file that is missing or empty,
# or a DIR in no repo.

set -u

fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
need_value() { [ $# -ge 2 ] || fail "$1 needs a value"; }

DIR="."
SESSION=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dir) need_value "$@"; DIR=$2; shift 2 ;;
        --session) need_value "$@"; SESSION=$2; shift 2 ;;
        --help)
            sed -n '/^# Usage:/,/^# or a DIR/p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) break ;;
    esac
done
[ $# -gt 0 ] || fail "path or add is required"
VERB=$1
shift

. "$(dirname -- "$0")/../../supervise/scripts/records.sh"
[ -d "$DIR" ] || fail "not a directory: $DIR"
file=$(records_path "$DIR" mp-capture-findings) || fail "not in a git repo: $DIR"

case "$VERB" in
    path)
        [ $# -eq 0 ] || fail "path takes no options"
        printf '%s\n' "$file"
        exit 0 ;;
    add) ;;
    *) fail "unknown command: $VERB (path or add)" ;;
esac

KIND=""
TICKET=""
TITLE=""
BODY_FILE=""
COMMAND=""
NOTE=""
labels='[]'
while [ $# -gt 0 ]; do
    case "$1" in
        --kind) need_value "$@"; KIND=$2; shift 2 ;;
        --ticket) need_value "$@"; TICKET=$2; shift 2 ;;
        --title) need_value "$@"; TITLE=$2; shift 2 ;;
        --label) need_value "$@"; labels=$(jq -cn --argjson l "$labels" --arg x "$2" '$l + [$x]'); shift 2 ;;
        --body-file) need_value "$@"; BODY_FILE=$2; shift 2 ;;
        --command) need_value "$@"; COMMAND=$2; shift 2 ;;
        --note) need_value "$@"; NOTE=$2; shift 2 ;;
        *) fail "unknown option: $1" ;;
    esac
done

body_needed() {
    [ -n "$BODY_FILE" ] || fail "--kind $KIND needs --body-file"
    [ -s "$BODY_FILE" ] || fail "body file missing or empty: $BODY_FILE"
}

ticket_needed() {
    TICKET=${TICKET#\#}
    case "$TICKET" in '' | *[!0-9]*) fail "--kind $KIND needs --ticket N, a number" ;; esac
}

now=$(date +%s)
case "$KIND" in
    comment)
        body_needed
        ticket_needed
        line=$(jq -cn --argjson t "$now" --arg s "$SESSION" --argjson n "$TICKET" --rawfile b "$BODY_FILE" \
            '{time: $t, session: (if $s == "" then null else $s end), kind: "comment", ticket: $n, body: $b}') ;;
    ticket)
        body_needed
        [ -n "$TITLE" ] || fail "--kind ticket needs --title"
        line=$(jq -cn --argjson t "$now" --arg s "$SESSION" --arg title "$TITLE" --argjson l "$labels" --rawfile b "$BODY_FILE" \
            '{time: $t, session: (if $s == "" then null else $s end), kind: "ticket", title: $title, labels: $l, body: $b}') ;;
    job)
        [ -n "$COMMAND" ] || fail "--kind job needs --command"
        line=$(jq -cn --argjson t "$now" --arg s "$SESSION" --arg c "$COMMAND" --arg note "$NOTE" \
            '{time: $t, session: (if $s == "" then null else $s end), kind: "job", command: $c, note: $note}') ;;
    dropped)
        ticket_needed
        [ -n "$SESSION" ] || fail "--kind dropped needs --session ID, the worker that wrote the comment"
        line=$(jq -cn --argjson t "$now" --arg s "$SESSION" --argjson n "$TICKET" \
            '{time: $t, session: $s, kind: "dropped", ticket: $n}') ;;
    '') fail "--kind is required (comment, ticket, job or dropped)" ;;
    *) fail "--kind must be comment, ticket, job or dropped, not '$KIND'" ;;
esac
[ -n "$line" ] || fail "could not build the finding"
printf '%s\n' "$line" >>"$file" || fail "could not write $file"
printf 'finding: %s -> %s\n' "$KIND" "$file"
