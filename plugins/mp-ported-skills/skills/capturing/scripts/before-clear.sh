#!/bin/sh
# before-clear.sh -- whether capturing's before-clear question can be asked,
# and whether one job in it may run unasked (#89). Capturing's sweep also
# calls it with --action other to learn whether its findings can be
# confirmed with the user (#105), then once per finding, with issue-comment
# for a comment on an open ticket or issue-create for a new ticket, to
# learn whether that finding may be posted unasked or only listed in the
# report (#110), and with sub-issue to learn whether a new ticket may be
# linked under its parent and placed in the order (#162), and with label
# to learn whether a ticket it leaves open may be relabelled (#184).
#
# A supervised worker resumed with `/mp-ported-skills:capturing` has nobody
# to answer the before-clear question, and blocked on it the way a worker
# did on resuming's SessionStart question (#69). Detection is the same
# CLAUDE_CODE_SESSION_ATTENDED a background session carries in its own
# process environment (ADR 0004): unset or other than 0 means someone can
# answer, so capturing asks as before.
#
# When nobody can answer, no shared job runs (#278, docs/adr/0009): a
# supervised worker commits only, and the hook and the wrappers refuse its
# push, close, comment, new issue, link, label and PR whatever
# docs/agents/supervision.md grants. So every shared action, and any job
# that maps to none (a plugin update, say), is `ungranted`, and the capture
# writes it to its findings file (findings.sh) for the loop-end review
# (#279). A grant still covers an attended session's job, which this
# script answers `attended` for, so it is not read here.
#
# Usage:
#   before-clear.sh --action <push|distribution-push|pr-create|pr-merge|issue-close|issue-comment|issue-create|sub-issue|label|other> [--dir DIR]
#
# DIR defaults to the working directory, and is read only for the
# shared actions; `other` needs no git checkout.
#
# Prints:
#   attended            someone can answer; ask the question
#   ungranted           unattended: every job, grant or not (#278)
#   local: not a shared action on this tracker
#                       attended or not, for a tracker action (issue-close,
#                       issue-comment, issue-create, label, sub-issue) on a
#                       Local Markdown tracker, as grant.sh answers it
#                       (#234): the job is an edit to a ticket file,
#                       committed with the capture's other work, so there is
#                       nothing to ask or grant; push and distribution-push
#                       answer as on GitHub. An issue-close there waits while
#                       the Distribution repo holds commits its upstream
#                       lacks (#186, #235): a note on stderr names the hold,
#                       and the Closed: line is left for /supervise
#
# Exits 0 for all three. Exits 1 on a usage error, or when grant.sh itself
# fails reading a tracker action's backend (its stderr starts with Error);
# that stderr is passed through.

set -u

ACTION=""
DIR="."

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --action) need_value "$@"; ACTION="$2"; shift 2 ;;
        --dir)    need_value "$@"; DIR="$2"; shift 2 ;;
        --help)
            printf 'Usage: before-clear.sh --action <push|distribution-push|pr-create|pr-merge|issue-close|issue-comment|issue-create|sub-issue|label|other> [--dir DIR]\n'
            printf 'Prints attended, ungranted, or "local: not a shared action on this tracker".\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
case "$ACTION" in
    push | distribution-push | pr-create | pr-merge | issue-close | issue-comment | issue-create | sub-issue | label | other) ;;
    '') fail "--action is required" ;;
    *) fail "--action must be push, distribution-push, pr-create, pr-merge, issue-close, issue-comment, issue-create, sub-issue, label or other, not '$ACTION'" ;;
esac

attended=""
[ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ] || attended=1
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/../../supervise/scripts/tracker.sh"
tracker_action=""
! tracker_action "$ACTION" || tracker_action=1
# Attended, only a tracker action reads the grants, for grant.sh's Local
# Markdown answer (#234); a folder it cannot read still asks.
if [ -n "$attended" ] && { [ -z "$tracker_action" ] || [ ! -d "$DIR" ]; }; then
    echo attended
    exit 0
fi

# Unattended, only a tracker action reads grant.sh, for its Local Markdown
# answer; anything else is ungranted (#278).
if [ -z "$tracker_action" ]; then
    echo ungranted
    exit 0
fi

[ -d "$DIR" ] || fail "not a directory: $DIR"
grant_sh="$SCRIPT_DIR/../../supervise/scripts/grant.sh"
errs=$(mktemp) || fail "mktemp failed, so the grant cannot be read"
cited=$(sh "$grant_sh" --dir "$DIR" --action "$ACTION" 2>"$errs")
rc=$?
if [ "$rc" = 3 ]; then
    command cat "$errs" >&2
    command rm -f "$errs"
    # The close on Local Markdown is the ticket file's Closed: line, which
    # waits for the Distribution push as a GitHub close does (#235).
    if [ "$ACTION" = issue-close ]; then
        . "$SCRIPT_DIR/../../../scripts/shared-action-classify.sh"
        classify_distribution_sh="$SCRIPT_DIR/../../supervise/scripts/distribution.sh"
        # The worker the checkout's marker names, whose launch record
        # outranks origin's doc as it reads now (#239); none, origin's.
        . "$SCRIPT_DIR/../../supervise/scripts/marker.sh"
        holder=""
        if marker=$(marker_path "$DIR" 2>/dev/null) && [ -f "$marker" ]; then
            holder=$(marker_holder "$marker")
        fi
        classify_close_held "$DIR" "$holder"
        [ -z "$classify_held" ] ||
            printf 'note: the close waits: %s; do not add the Closed: line; list the close with the push, or unattended write it to the findings file\n' "$classify_held" >&2
    fi
    printf '%s\n' "$cited"
    exit 0
fi
if [ -n "$attended" ]; then
    command rm -f "$errs"
    echo attended
    exit 0
fi
if grep -q '^Error' "$errs"; then
    command cat "$errs" >&2
    command rm -f "$errs"
    exit 1
fi
command rm -f "$errs"
echo ungranted
exit 0
