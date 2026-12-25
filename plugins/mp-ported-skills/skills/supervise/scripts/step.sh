#!/bin/sh
# step.sh -- the step /supervise may launch in a Project, from resuming's
# state.sh.
#
# Runs state.sh in the Project's folder and reads its `next:` line. Prints
# `implement #N` (`implement <feature-slug>#<NN>` on a Local Markdown
# tracker, #235) when that step is /implement of a ready-for-agent ticket
# and nothing else is in flight: case 2, or case 1 when its only work in
# flight is an in-motion parent whose next child is ready-for-agent. When
# the step is refused only because it carries unpushed commits that an
# unfinished supervised run accounts for, of that ticket or of one it was
# moved ahead of (#338), state.sh prints `continue: #N
# from <sha>`, and step.sh prints `continue #N from <sha>`: the supervisor
# launches a continuation from that start (#214). With a Distribution repo
# both lines end `, dist start <sha>`, that repo's start (#263). When that
# record says the ticket finished, its close held for the loop-end review,
# state.sh prints `review: #N <start>..<end>, worker <id>` and step.sh
# prints `review #N <start>..<end>, worker <id>`: the supervisor asks that
# review before any launch (#280); with a Distribution repo, `, dist
# <start>..<end>` comes before the worker. The line names every finished
# ticket held in a row from the upstream's commit, `; ` between them, for
# one review of them all (#333). When unpushed commits no run accounts for
# are all that refuses it, state.sh prints `push: #N after ...`, and step.sh
# prints `push then implement #N`: the supervisor asks the maintainer to
# push them before it launches #N (#223). Otherwise prints `stop: ` and the
# `next:` line, for the supervisor to report. A folder in a linked git
# worktree stops first, with main-checkout.sh's reason in place of the
# `next:` line. A `plugin:` line in the report, an installed plugin older
# than the checkout's (#238), goes to stderr, as does a `review note:` line,
# when the other held tickets could not be read, so stdout stays the one
# step line next.sh reads. Writes nothing.
#
# Usage:
#   step.sh DIR          run state.sh in DIR
#   step.sh --from FILE  read a saved state.sh report instead

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
state="$SCRIPT_DIR/../../resuming/scripts/state.sh"
. "$SCRIPT_DIR/accept.sh"
. "$SCRIPT_DIR/ticket.sh"

case "${1:-}" in
    --from)
        [ -f "${2:-}" ] || { printf 'Error: no such file: %s\n' "${2:-}" >&2; exit 1; }
        report=$(command cat "$2") ;;
    --help)
        printf 'Usage: step.sh DIR | step.sh --from FILE\n'
        printf 'Prints "implement #N", "review #N A..B, worker ID[; #M ...]", "continue #N from SHA",\n'
        printf '"push then implement #N",\n'
        printf 'or "stop: " and state.sh'\''s next: line.\n'
        exit 0 ;;
    '')
        printf 'Usage: step.sh DIR | step.sh --from FILE\n' >&2
        exit 1 ;;
    *)
        [ -d "$1" ] || { printf 'Error: not a directory: %s\n' "$1" >&2; exit 1; }
        # A linked worktree stops here, named as one (#79), before state.sh
        # would call its branch work in flight.
        linked=$(sh "$SCRIPT_DIR/main-checkout.sh" "$1" </dev/null) || { echo "stop: $linked"; exit 0; }
        report=$(sh "$state" "$1" </dev/null) ;;
esac

printf '%s\n' "$report" | grep -e '^plugin: ' -e '^review note: ' >&2 || :
line=$(printf '%s\n' "$report" | sed -n 's/^next: //p' | head -n 1)
if [ -z "$line" ]; then
    echo "stop: state.sh printed no next: line"
    exit 0
fi

# Which steps it takes is accept.sh's, shared with state.sh's supervise:
# offer (#115).
n=$(accept_step "$line")
# The id in continue: and push: lines is `#N`, or `<feature-slug>#<NN>` on
# Local Markdown (#235).
push=$(printf '%s\n' "$report" | sed -n "s/^push: \($accept_id_re\) after [0-9][0-9]* unpushed commits; .*/\1/p" | head -n 1)
# A review: line whose record named no worker (`worker -`) is not taken: the
# review reads the findings file by that id.
sha40='[0-9a-f]\{40\}'
held="$accept_id_re $sha40\.\.$sha40\(, dist $sha40\.\.$sha40\)\{0,1\}, worker [^ ,;-][^ ,;]*"
review=$(printf '%s\n' "$report" | sed -n "s/^review: \($held\(; $held\)*\)\$/\1/p" | head -n 1)
cont=$(printf '%s\n' "$report" | sed -n "s/^continue: \($accept_id_re from $sha40\(, dist start $sha40\)\{0,1\}\)\$/\1/p" | head -n 1)
if [ -n "$n" ]; then
    echo "implement $(ticket_ref "$n")"
elif [ -n "$review" ]; then
    echo "review $review"
elif [ -n "$cont" ]; then
    echo "continue $cont"
elif [ -n "$push" ]; then
    echo "push then implement $push"
else
    echo "stop: next: $line"
fi
