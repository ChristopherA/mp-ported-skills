#!/bin/sh
# worktree.sh -- whether a folder is in a linked git worktree, and where its
# repo's main checkout is, for the supervise scripts to source (#297), so
# the linked-worktree test is written once (#243). main-checkout.sh,
# distribution-repo.sh's distribution_check, record.sh, actions.sh and
# resume.sh call it; resuming's state.sh reaches it through
# distribution-repo.sh.
#
# A folder is in a linked worktree when its --git-dir differs from its
# --git-common-dir. Both are read with --path-format=absolute, since in a
# subfolder of the main checkout they print in different forms (an absolute
# path and ../.git) for the same folder (#79).
#
# Usage:
#   . "$(dirname -- "$0")/worktree.sh"
#
# worktree_linked DIR exits 0 when DIR is in a linked worktree, 1 when it is
# in its repo's main checkout, and 2 when it is in no git repo (a missing
# folder included). It prints nothing.
#
# worktree_main DIR prints the top folder of DIR's repo's main checkout, the
# first worktree git lists, from the main checkout, a linked worktree, or a
# subfolder of either. It fails, with git's error on stderr, when DIR is in
# no git repo. Error text beyond git's is the caller's.

worktree_linked() {
    worktree_dirs=$(git -C "$1" rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null) || return 2
    [ "$(printf '%s\n' "$worktree_dirs" | sed -n 1p)" != "$(printf '%s\n' "$worktree_dirs" | sed -n 2p)" ]
}

worktree_main() {
    worktree_list=$(git -C "$1" worktree list --porcelain) || return 1
    worktree_top=$(printf '%s\n' "$worktree_list" | sed -n '1s/^worktree //p')
    [ -n "$worktree_top" ] || return 1
    printf '%s\n' "$worktree_top"
}
