#!/bin/sh
# main-checkout.sh -- check that a Project folder is in its repo's main
# checkout, not a linked git worktree (#79).
#
# A worker launched in a linked worktree commits to that worktree's branch,
# which nobody pushes, and launch.sh's folder checks pass it, since the
# worker's cwd matches the folder it was given. A supervisor lands in one
# without choosing to: a `claude remote-control --spawn worktree` server
# gives each session started from the Claude app its own worktree, so `.`
# resolves there. Whether the folder is linked, and where the main checkout
# is, are worktree.sh's (#297).
#
# Usage:
#   main-checkout.sh DIR
#
# Exits 0, printing nothing, when DIR is in the main checkout or in no git
# repo (the callers check that themselves); 1, printing why, when it is in a
# linked worktree; 2 called without DIR.

set -u

DIR=${1:-}
[ -n "$DIR" ] || { printf 'Error: usage: main-checkout.sh DIR\n' >&2; exit 2; }
. "$(dirname -- "$0")/worktree.sh"
worktree_linked "$DIR" || exit 0
top=$(git -C "$DIR" rev-parse --show-toplevel)
branch=$(git -C "$DIR" symbolic-ref --short -q HEAD || echo "(detached)")
main=$(worktree_main "$DIR")
printf '%s is a linked git worktree on branch %s, not the main checkout %s; a worker there would commit to a branch nobody pushes, so run /supervise from %s\n' \
    "$top" "$branch" "$main" "$main"
exit 1
