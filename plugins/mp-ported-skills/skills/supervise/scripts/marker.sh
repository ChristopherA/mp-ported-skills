#!/bin/sh
# marker.sh -- the checkout's worker marker, for the supervise scripts to
# source (#137).
#
# launch.sh and resume.sh write a supervised worker's id to the marker on
# its first line, and while it is there the read-only hook
# (scripts/supervise-read-only.sh) holds an attended session read-only in
# the checkout. In a Project with a Distribution repo (#125) a second line
# names the other repo: `distribution <path>` in the Project's marker,
# `project <path>` in the Distribution repo's. A Project with none has a bare
# `distribution` line (#164), so that a marker from before that line existed,
# with no `distribution` line at all, can be told apart from one whose launch
# found no Distribution repo.
#
# The launch record (#164) keeps the marker's `distribution` line once the
# marker is gone: release.sh writes it, as `mp-supervise-launch-<id>` beside
# the marker, before it removes the Project's marker, so a later resume.sh
# or push.sh holds the Distribution repo the launch checked rather than
# reading origin again. close.sh --pushed removes it once the ticket's close
# lands (#239). A held, declined or parked ticket keeps its record, as does
# a run that ends with no close; those stay in the git folder.
#
# Both sit in the repo's main git folder (--git-common-dir), as records_path
# in records.sh resolves the push, post and watch records, so a call with a
# linked worktree's path finds what the Project folder finds (#287).
# --git-path would name the worktree's own git folder there.
#
# Usage:
#   . "$(dirname -- "$0")/marker.sh"
#   marker=$(marker_path "$DIR")
#
# marker_path DIR prints the absolute path of DIR's repo's marker, in its
# main git folder, whether or not it exists, and fails, with git's error on
# stderr, when DIR is not in a git checkout. A caller that reports the
# failure itself sends that stderr to /dev/null at the call.
#
# marker_holder FILE prints the worker id on FILE's first line.
#
# marker_field FILE KEY prints the value of FILE's first `KEY <value>` line,
# empty for a bare `KEY` line, and exits 1 when FILE has no such line.
#
# marker_line KEY [VALUE] prints a `KEY VALUE` line, or a bare `KEY` line
# for an empty VALUE: the form marker_field reads.
#
# marker_write FILE ID [KEY [VALUE]] writes a marker naming worker ID, with
# one marker_line after it, and fails when FILE cannot be written. With no
# KEY, or an empty one, it names the worker alone, with no `distribution`
# line: the form marker_launch_dist reads as a launch that recorded
# nothing, which resume.sh writes when origin's read failed (#299).
#
# marker_record_path DIR ID prints the absolute path of worker ID's launch
# record in DIR, whether or not it exists, and fails as marker_path does.
#
# marker_launch_dist DIR ID prints the Distribution repo worker ID's launch
# checked, empty for none: from DIR's marker while it names ID, or else from
# ID's launch record. Exits 1 when neither holds a `distribution` line.
#
# marker_dist DIR ID DISTRIBUTION_SH: the one lookup of the Distribution repo
# for worker ID (#287), which push.sh, actions.sh, record.sh, resume.sh and
# close.sh (#239) share, so one finish.sh run reads one repo. It sets marker_dist_repo to
# the repo, empty for none, and marker_dist_from to where it came from:
# `launch` (marker_launch_dist; a record naming none is none) or, only when
# the launch left no `distribution` line or ID is empty, `origin` (running
# DISTRIBUTION_SH --dir DIR). Call it directly, not in $( ), since it sets
# globals. Returns 1, with marker_dist_from `origin` and the script's
# stderr passed on, when origin's read fails.

# marker_git: the git every function here runs, set by a caller that names
# its own, as the action classifier passes its classify_git_cmd (#298), so
# a wrapper is not called back through itself; plain `git` when unset.
#
# marker_git_dir DIR: the absolute path of DIR's repo's main git folder.
# It resolves as records_path in records.sh does, but keeps git's error on
# stderr, which marker_path's callers report, and saves each of the many
# scripts that source this file from sourcing records.sh too.
marker_git_dir() {
    marker_common=$("${marker_git:-git}" -C "$1" rev-parse --path-format=absolute --git-common-dir) || return 1
    [ -n "$marker_common" ] || return 1
    printf '%s\n' "$marker_common"
}

marker_path() {
    marker_dir=$(marker_git_dir "$1") || return 1
    printf '%s/mp-supervise-worker\n' "$marker_dir"
}

marker_holder() {
    head -n 1 "$1"
}

marker_field() {
    awk -v k="$2" '
        $0 == k { found = 1; exit }
        index($0, k " ") == 1 { v = substr($0, length(k) + 2); found = 1; exit }
        END { if (!found) exit 1; print v }' "$1"
}

marker_line() {
    printf '%s%s\n' "$1" "${2:+ $2}"
}

marker_write() {
    { printf '%s\n' "$2"; [ -z "${3:-}" ] || marker_line "$3" "${4:-}"; } >"$1"
}

marker_record_path() {
    marker_dir=$(marker_git_dir "$1") || return 1
    printf '%s/mp-supervise-launch-%s\n' "$marker_dir" "$2"
}

marker_launch_dist() {
    marker_file=$(marker_path "$1" 2>/dev/null) || return 1
    if [ -f "$marker_file" ] && [ "$(marker_holder "$marker_file")" = "$2" ] &&
        marker_field "$marker_file" distribution; then
        return 0
    fi
    marker_record=$(marker_record_path "$1" "$2" 2>/dev/null) || return 1
    [ -f "$marker_record" ] && marker_field "$marker_record" distribution
}

marker_dist() {
    marker_dist_repo="" marker_dist_from=launch
    if [ -n "$2" ] && marker_dist_repo=$(marker_launch_dist "$1" "$2" 2>/dev/null); then
        return 0
    fi
    marker_dist_from=origin
    marker_dist_repo=$(sh "$3" --dir "$1" </dev/null) && return 0
    marker_dist_repo=""
    return 1
}
