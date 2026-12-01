#!/bin/sh
# worker-gate.sh -- run git or gh for a background session, refusing every
# shared action (#66), whatever docs/agents/supervision.md grants (#278,
# docs/adr/0009): a supervised worker commits only.
#
# worker-bin/git and worker-bin/gh call this as `worker-gate.sh <git|gh>
# <args>`; worker-path.sh puts them first on an unattended session's PATH.
# This is the argv-level half of deny-shared-actions.sh: the hook reads a
# Bash command's text, this reads the arguments git or gh was actually
# started with, so a push inside a script, behind a variable or under
# `find -exec` is caught too. Both classify with shared-action-classify.sh.
#
# Outside an unattended session (CLAUDE_CODE_SESSION_ATTENDED other than 0,
# or unset) it runs the real program untouched. A refusal prints the reason
# on stderr and exits 1, without running the real program.
#
# Known gaps: a program run by its full path (`/usr/bin/git push`) or with
# PATH reset never reaches a wrapper, and nor does a write made without git
# or gh at all (curl with a token).

prog=$1
shift
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)

# The real program: the first on PATH outside any worker-bin folder, this
# copy's or another plugin copy's (an install beside a --plugin-dir).
real=""
oldIFS=$IFS
IFS=:
for d in $PATH; do
    case "$d" in '' | */worker-bin | */worker-bin/) continue ;; esac
    [ -x "$d/$prog" ] && [ ! -d "$d/$prog" ] || continue
    real="$d/$prog"
    break
done
IFS=$oldIFS
if [ -z "$real" ]; then
    printf '%s: not found on PATH past %s\n' "$prog" "$here/worker-bin" >&2
    exit 127
fi

[ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ] || exec "$real" "$@"

. "$here/shared-action-classify.sh"
matched=""
# The real git, so an alias lookup does not run this wrapper again; for gh,
# git on PATH (the wrapper passes a read such as rev-list straight through).
classify_git_cmd=git
[ "$prog" != git ] || classify_git_cmd=$real
classify_base=$PWD
classify_text="$*"
classify_session=$PWD
classify_distribution_sh="$here/../skills/supervise/scripts/distribution.sh"
case "$prog" in
git) classify_git "$@" ;;
gh) classify_gh "$@" ;;
esac
[ -n "$matched" ] || exec "$real" "$@"
# A push to a path on this machine, such as a scratch bare repo a test made,
# is no shared action (#94): resolved here, when the remote exists, from
# the arguments git was started with.
if [ "$matched" = "git push" ]; then
    classify_push_where "$@"
    [ "$classify_push_where" != local ] || exec "$real" "$@"
fi
printf "%s\n" "A background session cannot run '$matched' (#278), from a script or otherwise: a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." >&2
exit 1
