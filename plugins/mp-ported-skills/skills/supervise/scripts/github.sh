#!/bin/sh
# github.sh -- sourced by push.sh, close.sh and record.sh: name a repo the way GitHub
# does, as `owner/name`. push.sh reads a remote's visibility by it (#210);
# close.sh names a Distribution repo by it in a public comment, where a
# local path would tell a reader nothing and show the maintainer's machine
# (#288), and record.sh does the same in a posted record (#348).

# github_slug <url>: "owner/repo" when <url> is a github.com repo in one of
# the forms GitHub gives (git@github.com:, ssh://git@github.com/,
# https://github.com/, each with or without .git), else nothing. Any other
# host, GitHub Enterprise included, is not GitHub.
github_slug() {
    printf '%s\n' "$1" |
        sed -n -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$#\2#p' |
        sed 's/\.git$//'
}

# github_repo_slug <repo>: "owner/repo" of the remote <repo>'s current
# branch tracks (origin when it tracks none or HEAD is detached), read from
# the remote's configured url before any insteadOf rewrite, so a rewrite to
# a path on this machine still names the GitHub repo. Prints nothing and
# returns 1 when that url is not on github.com.
github_repo_slug() {
    github_branch=$(git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null)
    github_remote=""
    [ -z "$github_branch" ] || github_remote=$(git -C "$1" config "branch.$github_branch.remote" 2>/dev/null)
    github_url=$(git -C "$1" config --get "remote.${github_remote:-origin}.url" 2>/dev/null) || return 1
    github_name=$(github_slug "$github_url")
    [ -n "$github_name" ] || return 1
    printf '%s\n' "$github_name"
}
