#!/bin/sh
# push.sh -- push a stopped worker's commits, or unpushed commits before any
# launch, for the maintainer, after checking them (#100).
#
# A worker with no standing grant ends its turn on `Waiting on: git push
# ...`, and the #66 hook and the git wrappers refuse its own push. The
# maintainer approves the push in the supervisor's attended session, and the
# supervisor runs this: one named, checked action, rather than an ad hoc
# `git push` (docs/adr/0007). It pushes only DIR's current branch, to its
# upstream, and only the commit it checked.
#
# A Project that names a Distribution repo (distribution.sh, #125) has that
# repo checked and pushed too (#141): the same checks over its current
# branch, from DIST_START, the commit the worker started from there (the
# snapshot's `dist head` line). Every check runs in both repos before
# anything is pushed, but for the sweep, which skips a private repo, and a
# failure in either pushes neither. A repo with
# nothing to push is passed over, as long as the other has something. Each
# line then names its repo after its first word: `push project ...`,
# `commit distribution ...`, `ok project marker: ...`.
#
# Checks, each printed as `ok <check>: ...` or `fail <check>: ...`, or a
# skipped sweep as `skip <check>: ...`:
#   marker        no worker marker in the checkout (the worker was stopped
#                 and release.sh run)
#   tree          no uncommitted or untracked paths
#   fast-forward  after a fetch, HEAD is ahead of the upstream and not behind
#   start         START is on the upstream, so nothing from before the
#                 worker's start goes out with its commits
#   version       every .claude-plugin/plugin.json the range changes moves
#                 by a patch bump at most
#   sweep         the --sweep command, run in the repo with `--range
#                 UP..HEAD` appended, exits 0; on a hit its output follows,
#                 indented. CMD is shell code: give one command, since the
#                 range is appended to its last one. A repo with nothing to
#                 push is not swept: `ok sweep: nothing to push`. Nor is a
#                 repo whose upstream remote pushes only to github.com repos
#                 that `gh repo view` reports PRIVATE, since nothing in it
#                 goes public (#210): `skip sweep: private repo`. A push URL
#                 not on GitHub, or a visibility read that fails or prints
#                 nothing, is swept. With --no-sweep, `skip sweep: --no-sweep given,
#                 the range was not swept`, and no visibility read
#   test          the --test command in the Project, or the --dist-test
#                 command in the Distribution repo, run there with sh -c,
#                 exits 0: `ok test: CMD`. On a failure, `fail test: CMD`
#                 and the suite's last 40 lines, indented, after a note of
#                 how many came before. A repo with nothing to push is not
#                 tested: `ok test: nothing to push`. With --to (or
#                 --dist-to) below HEAD, the working tree holds the commits
#                 that stay, so the suite runs in a copy of the --to commit
#                 that `git archive` exports to a temporary folder, removed
#                 afterwards (#286): `ok test: CMD, in an exported copy of
#                 <sha>`, or `fail test: CMD not run: <sha> could not be
#                 exported: <error>`. Without the option, no test line
#   closes        no commit in the range names a ticket after a closing
#                 keyword (Closes #N, Fixes #N, Resolves #N, any case or
#                 tense, owner/repo#N included), which GitHub would act on
#                 when the push lands, whatever the review decided (#279):
#                 `ok closes: no closing keyword in the range`, or `fail
#                 closes: <sha> <keyword> #N` per match. A repo with nothing
#                 to push is not read
#   to            with --to (or --dist-to), the commit to push up to is
#                 HEAD or one of its ancestors, so a later ticket's commits
#                 stay local when its work was declined (#279)
#   prose         with --checked only: no file the range adds, changes or
#                 removes is prose, a README* or CHANGELOG* file, a file
#                 under a docs/ folder, or a *.md file, at any depth:
#                 `ok prose: no README, CHANGELOG, docs/ or .md file
#                 changed`, or `fail prose: N files: <path>, <path>`. A
#                 repo with nothing to push is not read: `ok prose: nothing
#                 to push`
# Before them it prints `push <branch> to <upstream>: UP..TIP` and a
# `commit <sha> <subject>` line for each commit in the range, TIP being
# HEAD, or the --to commit.
#
# Without --check, when every check passes, it pushes and prints `pushed
# <upstream> UP..HEAD`, and appends `ID <upstream> UP HEAD <time>` to the
# checkout's mp-supervise-pushed, through records.sh, which owns the
# line's layout. ID is the line's key, matched whole: a worker's session
# id, or `pre-launch` for unpushed commits /supervise pushes before its
# first launch (#223), which no worker's read matches. actions.sh reads
# the record to name the push as the supervisor's, not the worker's,
# and record.sh to keep the worker's wait for it off the waits on a human;
# a `note` line follows when that write fails. A Distribution repo's push
# is recorded there too, as `distribution:<upstream>`, so it names no
# branch of DIR's. With two repos to push, both are tried with --dry-run
# before either is pushed, so a remote that cannot be reached, or a ref it
# would refuse as not a fast-forward, pushes neither. A dry run runs no hook
# or branch rule on the remote, and two remotes cannot be pushed as one:
# when the second push is still refused, the first stays pushed, and the
# error says so.
# A push is refused in a background session (CLAUDE_CODE_SESSION_ATTENDED=0):
# there a push goes only on a standing grant.
#
# ID may name several workers, space separated, for a loop's one push of
# every ticket it held (#279): the Distribution repo is read from the
# first one's launch record, and the push is recorded once for each.
#
# --accept-failed is the maintainer's second yes, after a check run failed
# (#279): a fail line from the version, sweep, test, closes or prose check
# no longer stops the push, which goes on that yes and is recorded as the
# maintainer's, not as a checked push. The marker, tree, branch, fetch,
# fast-forward, start and to checks still stop it, since a push past them
# would send the wrong commits or none.
#
# --checked is the checked push (#188): the supervisor pushes with no
# question to the maintainer, under the Project's `checked-push` grant,
# which grant.sh reads from origin's default branch. It needs that grant,
# --sweep, --test, and --dist-test with a Distribution repo, since the push
# goes unread on the strength of those checks; it adds the prose check, and
# records each push with ` checked-push`, a tab, the grant's citation, a
# tab, and that repo's `ok` lines and private-repo `skip` line joined by
# `; `, after the time.
#
# Usage:
#   push.sh --dir DIR --id "ID ..." --start SHA [--dist-start SHA] (--sweep CMD | --no-sweep)
#           [--to SHA] [--dist-to SHA] [--test CMD] [--dist-test CMD]
#           [--checked | --accept-failed] [--check]
#
# --dist-start is required when DIR names a Distribution repo, and refused
# when it names none; --dist-test is refused when it names none.
#
# Exits 0 when every check passed (and, without --check, the push landed);
# 1 on a usage error or in a background session; 2 when a check failed,
# with nothing pushed; 3 when a push itself failed; 4, with --checked, when
# the prose check was the only one that failed, with nothing pushed: the
# push goes on the maintainer's approval instead, without --checked.

set -u
. "$(dirname -- "$0")/marker.sh"
. "$(dirname -- "$0")/own-repo.sh"
. "$(dirname -- "$0")/records.sh"
. "$(dirname -- "$0")/distribution-repo.sh"

DIR=""
ID=""
START=""
DIST_START=""
SWEEP=""
NO_SWEEP=0
TEST=""
DIST_TEST=""
CHECK=0
CHECKED=0
TO=""
DIST_TO=""
ACCEPT_FAILED=0

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)        need_value "$@"; DIR="$2"; shift 2 ;;
        --id)         need_value "$@"; ID="$2"; shift 2 ;;
        --start)      need_value "$@"; START="$2"; shift 2 ;;
        --dist-start) need_value "$@"; DIST_START="$2"; shift 2 ;;
        --sweep)      need_value "$@"; SWEEP="$2"; shift 2 ;;
        --no-sweep)   NO_SWEEP=1; shift ;;
        --test)       need_value "$@"; TEST="$2"; shift 2 ;;
        --dist-test)  need_value "$@"; DIST_TEST="$2"; shift 2 ;;
        --check)      CHECK=1; shift ;;
        --checked)    CHECKED=1; shift ;;
        --to)         need_value "$@"; TO="$2"; shift 2 ;;
        --dist-to)    need_value "$@"; DIST_TO="$2"; shift 2 ;;
        --accept-failed) ACCEPT_FAILED=1; shift ;;
        --help)
            printf 'Usage: push.sh --dir DIR --id "ID ..." --start SHA [--dist-start SHA] (--sweep CMD | --no-sweep) [--to SHA] [--dist-to SHA] [--test CMD] [--dist-test CMD] [--checked | --accept-failed] [--check]\n'
            printf 'Checks a stopped worker'\''s commits, or unpushed commits before any launch, and, without --check, pushes them to the branch'\''s upstream.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$ID" ] || fail "--id is required"
[ -n "$START" ] || fail "--start is required"
[ "$CHECKED" = 0 ] || [ "$ACCEPT_FAILED" = 0 ] ||
    fail "give --checked or --accept-failed, not both: a push past a failed check goes on the maintainer's yes, not the grant"
# The first worker's id, whose launch record names the Distribution repo.
FIRST_ID=${ID%% *}
if [ -n "$SWEEP" ] && [ "$NO_SWEEP" = 1 ]; then
    fail "give --sweep or --no-sweep, not both"
fi
[ -n "$SWEEP" ] || [ "$NO_SWEEP" = 1 ] ||
    fail "--sweep CMD is required, or --no-sweep to push with the range unswept"
[ -d "$DIR" ] || fail "not a directory: $DIR"
if [ "$CHECK" = 0 ] && [ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ]; then
    fail "push.sh pushes for the maintainer's attended session; a background session pushes only on a standing grant"
fi
DIR=$(CDPATH= cd -- "$DIR" && pwd -P)
git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "not a git checkout: $DIR"
START=$(git -C "$DIR" rev-parse -q --verify "$START^{commit}") || fail "not a commit in $DIR: $START"
if [ -n "$TO" ]; then
    given=$TO
    TO=$(git -C "$DIR" rev-parse -q --verify "$TO^{commit}") || fail "--to is not a commit in $DIR: $given"
fi

# The Distribution repo the launch checked (#164), from the launch record
# release.sh left (marker.sh): the marker that also names it is gone by
# now, since the marker check needs it gone. A fetch since cannot repoint
# it; when origin now names another, a `note` line says so. With no record,
# as for a worker launched before the record existed, it is read from origin
# as launch.sh read it, with a `note` line when origin names one, and a
# failed read is an error only then.
if DIST=$(marker_launch_dist "$DIR" "$FIRST_ID"); then
    dist_named="checked at the launch of $FIRST_ID"
    if origin_dist=$(sh "$(dirname -- "$0")/distribution.sh" --dir "$DIR" </dev/null 2>/dev/null) &&
        [ "$DIST" != "$origin_dist" ]; then
        echo "note the Distribution repo is ${DIST:-none}, as the launch of $FIRST_ID checked; origin now names ${origin_dist:-none}"
    fi
else
    DIST=$(sh "$(dirname -- "$0")/distribution.sh" --dir "$DIR" </dev/null) ||
        fail "distribution.sh failed, so the Distribution repo is unknown"
    dist_named="named in docs/agents/distribution-repo.md"
    [ -z "$DIST" ] ||
        echo "note no Distribution repo was recorded at $FIRST_ID's launch, so it was read from origin: $DIST"
fi
if [ -n "$DIST" ]; then
    [ -n "$DIST_START" ] ||
        fail "--dist-start is required: $DIR names Distribution repo $DIST (give the snapshot's dist head line)"
    # The path's checks are distribution-repo.sh's, shared with launch.sh
    # and resuming's state.sh (#209); the words are this script's.
    if ! reason=$(distribution_check "$DIST" "$(git -C "$DIR" rev-parse --show-toplevel)"); then
        case $reason in
            missing) fail "Distribution repo $DIST, $dist_named, is missing" ;;
            not-top) fail "Distribution repo $DIST is not a git checkout" ;;
            linked-worktree) fail "Distribution repo $DIST is a linked git worktree, not its repo's main checkout" ;;
            own-repo) fail "Distribution repo $DIST is the Project's own repo" ;;
            *) fail "Distribution repo $DIST failed its path check ($reason)" ;;
        esac
    fi
    DIST_START=$(git -C "$DIST" rev-parse -q --verify "$DIST_START^{commit}") ||
        fail "not a commit in Distribution repo $DIST: $DIST_START"
    if [ -n "$DIST_TO" ]; then
        given=$DIST_TO
        DIST_TO=$(git -C "$DIST" rev-parse -q --verify "$DIST_TO^{commit}") ||
            fail "--dist-to is not a commit in Distribution repo $DIST: $given"
    fi
elif [ -n "$DIST_TO" ]; then
    fail "--dist-to given, but $DIR names no Distribution repo"
elif [ -n "$DIST_START" ]; then
    fail "--dist-start given, but $DIR names no Distribution repo"
elif [ -n "$DIST_TEST" ]; then
    fail "--dist-test given, but $DIR names no Distribution repo"
fi

CITATION=""
if [ "$CHECKED" = 1 ]; then
    [ "$NO_SWEEP" = 0 ] || fail "--checked needs --sweep: a checked push is not read by anyone, so each public repo's range is swept"
    [ -n "$TEST" ] || fail "--checked needs --test: a checked push counts on the suite passing"
    [ -z "$DIST" ] || [ -n "$DIST_TEST" ] ||
        fail "--checked needs --dist-test: $DIR names Distribution repo $DIST, and a checked push counts on its suite passing"
    errs=$(mktemp) || fail "mktemp failed, so the checked-push grant cannot be read"
    CITATION=$(sh "$(dirname -- "$0")/grant.sh" --dir "$DIR" --action checked-push </dev/null 2>"$errs")
    granted=$?
    command cat "$errs" >&2
    command rm -f "$errs"
    [ "$granted" = 0 ] && [ -n "$CITATION" ] ||
        fail "--checked needs a checked-push grant in docs/agents/supervision.md on origin's default branch, and $DIR has none"
    CITATION=$(printf '%s' "$CITATION" | tr '\t' ' ')
fi

failed=0
prose_failed=0
# A fail from a check the maintainer's second yes can pass (--accept-failed).
soft_failed=0
# The ok lines, and a private repo's skip line, of the repo being checked,
# joined by "; ", for the record.
rchecks=""
ok() { printf 'ok %s%s\n' "$label" "$1"; rchecks="${rchecks:+$rchecks; }ok $label$1"; }
skip() { printf 'skip %s%s\n' "$label" "$1"; rchecks="${rchecks:+$rchecks; }skip $label$1"; }
bad() { printf 'fail %s%s\n' "$label" "$1"; failed=1; }
# soft <line>: a failed check that --accept-failed lets the push go past.
soft() {
    printf 'fail %s%s\n' "$label" "$1"
    if [ "$ACCEPT_FAILED" = 1 ]; then soft_failed=1; else failed=1; fi
}

# closing_refs <repo> <up> <tip>: "<sha> <keyword> <ref>" for each closing
# keyword GitHub would act on in the range's commit messages, one a line.
# Returns 1 when git log fails.
closing_refs() {
    cr_log=$(git -C "$1" log --format='%x01%h%x02%B' "$2..$3") || return 1
    printf '%s\n' "$cr_log" | awk '
        /^\001/ { sub(/^\001/, ""); split($0, a, "\002"); sha = a[1]; $0 = a[2] }
        {
            line = $0
            while (match(tolower(line), /(^|[^a-z0-9_])(close[sd]?|fix(e[sd])?|resolve[sd]?):? +([a-z0-9_.-]+\/[a-z0-9_.-]+)?#[0-9]+/)) {
                hit = substr(line, RSTART, RLENGTH)
                sub(/^[^A-Za-z]+/, "", hit)
                print sha " " hit
                line = substr(line, RSTART + RLENGTH)
            }
        }'
}

# prose_files <repo> <up> <tip>: the paths the range adds, changes or
# removes that are prose, one a line. Returns 1 when git diff fails, so an
# unread range never reads as one with no prose.
prose_files() {
    names=$(git -C "$1" diff --no-renames --name-only "$2" "$3") || return 1
    printf '%s\n' "$names" | while IFS= read -r p; do
        case "/$p" in
            (*/README* | */CHANGELOG* | */docs/* | *.[mM][dD]) printf '%s\n' "$p" ;;
        esac
    done
}

# export_copy <repo> <commit>: export <commit>'s tree to $export_tmp/copy, a
# new temporary folder, for a suite run below HEAD (#286). Not `git worktree
# add`: watch.sh reads a new worktree in the Project's repo as a worker
# moving. Returns 1, with $export_err set, when the export fails; the folder
# is removed by drop_copy, or by the exit trap on any way out.
export_tmp=""
export_copy() {
    export_err=""
    export_tmp=$(mktemp -d) || { export_err="mktemp failed"; return 1; }
    if ! export_err=$(mkdir "$export_tmp/copy" 2>&1 &&
        git -C "$1" archive -o "$export_tmp/copy.tar" "$2" 2>&1 &&
        tar -x -f "$export_tmp/copy.tar" -C "$export_tmp/copy" 2>&1); then
        export_err=$(printf '%s\n' "$export_err" | head -n 1); export_err=${export_err:-the export failed}
        drop_copy
        return 1
    fi
}
drop_copy() { [ -z "$export_tmp" ] || command rm -rf "$export_tmp"; export_tmp=""; }
trap drop_copy EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# version_parts <version>: "major minor patch", or empty when not X.Y.Z.
version_parts() {
    printf '%s\n' "$1" | sed -n 's/^\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\)$/\1 \2 \3/p'
}

# github_slug <url>: "owner/repo" when <url> is a github.com repo in one of
# the forms GitHub gives (git@github.com:, ssh://git@github.com/,
# https://github.com/, each with or without .git), else nothing. Any other
# host, GitHub Enterprise included, is not GitHub.
github_slug() {
    printf '%s\n' "$1" |
        sed -n -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$#\2#p' |
        sed 's/\.git$//'
}

# repo_private <repo> <remote>: returns 0 only when every URL the remote
# pushes to is a github.com repo that GitHub reports PRIVATE (#210). The
# URLs are the ones `git push` uses: each pushurl, or each url without one,
# after git's insteadOf and pushInsteadOf rewrites. A rewrite to a path on
# this machine publishes nothing, so there the configured URL names the
# repo, as it does in this script's tests. A destination not on GitHub, a
# failed or empty read, or any other visibility returns 1, so a read that
# goes wrong never makes the sweep quieter.
repo_private() {
    rp_raw=$(git -C "$1" config --get-all "remote.$2.pushurl") ||
        rp_raw=$(git -C "$1" config --get-all "remote.$2.url") || return 1
    rp_dest=$(git -C "$1" remote get-url --push --all "$2" 2>/dev/null) || return 1
    rp_n=$(printf '%s\n' "$rp_raw" | grep -c '^')
    [ "$rp_n" -gt 0 ] && [ "$rp_n" = "$(printf '%s\n' "$rp_dest" | grep -c '^')" ] || return 1
    rp_i=0
    while [ "$rp_i" -lt "$rp_n" ]; do
        rp_i=$((rp_i + 1))
        rp_url=$(printf '%s\n' "$rp_dest" | sed -n "${rp_i}p")
        case $rp_url in
            (/* | file://*) rp_url=$(printf '%s\n' "$rp_raw" | sed -n "${rp_i}p") ;;
        esac
        rp_slug=$(github_slug "$rp_url")
        case $rp_slug in
            (?*/?*) ;;
            (*) return 1 ;;
        esac
        # Named with its host, so GH_HOST cannot point the read elsewhere.
        rp_vis=$(gh repo view "github.com/$rp_slug" --json visibility --jq .visibility </dev/null 2>/dev/null) || return 1
        [ "$rp_vis" = PRIVATE ] || return 1
    done
}

# check_repo <repo> <start> <label> <test> [to]: print the repo's push line,
# commits and checks, each named by <label> ("" with one repo). Sets remote,
# merge, up, tip, upname, range and ahead for the push; returns 1, with
# failed set, when the repo cannot be read far enough to check its commits.
check_repo() {
    repo=$1 rstart=$2 label=$3 rtest=$4 rto=${5:-}
    short() { git -C "$repo" rev-parse --short "$1"; }
    ahead=0
    rchecks=""
    branch=$(git -C "$repo" symbolic-ref -q --short HEAD) || { bad "branch: HEAD is detached"; return 1; }
    remote=$(git -C "$repo" config "branch.$branch.remote")
    merge=$(git -C "$repo" config "branch.$branch.merge")
    if [ -z "$remote" ] || [ -z "$merge" ]; then
        bad "branch: $branch has no upstream"
        return 1
    fi
    if ! err=$(git -C "$repo" fetch -q "$remote" 2>&1); then
        bad "fetch: git fetch $remote failed: $(printf '%s\n' "$err" | head -n 1)"
        return 1
    fi
    upname=$(git -C "$repo" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) ||
        { bad "branch: $branch's upstream $remote/${merge#refs/heads/} does not exist"; return 1; }
    up=$(git -C "$repo" rev-parse '@{u}')
    head=$(git -C "$repo" rev-parse HEAD)
    tip=${rto:-$head}
    if [ -n "$rto" ] && ! git -C "$repo" merge-base --is-ancestor "$rto" "$head"; then
        bad "to: $(short "$rto") is not on $branch"
        return 1
    fi
    range="$(short "$up")..$(short "$tip")"

    echo "push $label$branch to $upname: $range"
    git -C "$repo" log --format="commit $label%h %s" "$up..$tip"
    if [ "$tip" != "$head" ]; then
        held=$(git -C "$repo" rev-list --count "$tip..$head")
        if [ "$held" = 1 ]; then n="1 commit"; else n="$held commits"; fi
        ok "to: $(short "$tip") is on $branch; $n after it stay local"
    fi

    marker=$(marker_path "$repo")
    if [ -f "$marker" ]; then
        bad "marker: worker $(head -n 1 "$marker") still holds the checkout; stop it and release its marker first"
    else
        ok "marker: no worker marker in the checkout"
    fi

    if ! status=$(git -C "$repo" status --porcelain 2>&1); then
        bad "tree: git status failed: $(printf '%s\n' "$status" | head -n 1)"
    else
        dirty=$(printf '%s' "$status" | grep -c '^')
        case "$dirty" in
            0) ok "tree: clean" ;;
            1) bad "tree: 1 uncommitted path" ;;
            *) bad "tree: $dirty uncommitted paths" ;;
        esac
    fi

    counts=$(git -C "$repo" rev-list --left-right --count "$up...$tip")
    behind=${counts%%[[:space:]]*}
    ahead=${counts##*[[:space:]]}
    if [ "$behind" != 0 ]; then
        bad "fast-forward: $ahead ahead of $upname, $behind behind"
    elif [ "$ahead" = 0 ] && [ -n "$label" ]; then
        # With two repos, one may have nothing to go; below, one of them
        # must have something.
        ok "fast-forward: nothing to push, 0 ahead of $upname"
    elif [ "$ahead" = 0 ]; then
        bad "fast-forward: nothing to push, 0 ahead of $upname"
    else
        ok "fast-forward: $ahead ahead of $upname, 0 behind"
    fi

    if git -C "$repo" merge-base --is-ancestor "$rstart" "$up"; then
        ok "start: $(short "$rstart") is on $upname"
    else
        before=$(git -C "$repo" rev-list --count "$up..$rstart")
        if [ "$before" = 1 ]; then n="1 commit"; else n="$before commits"; fi
        bad "start: $(short "$rstart") is not on $upname; $n before the worker's start would go too"
    fi

    manifests=$(git -C "$repo" diff --name-only "$up" "$tip" -- '*.claude-plugin/plugin.json')
    if [ -z "$manifests" ]; then
        ok "version: no plugin version change"
    fi
    for f in $manifests; do
        new=$(git -C "$repo" show "${tip}:$f" 2>/dev/null | jq -r '.version // empty' 2>/dev/null)
        old=$(git -C "$repo" show "${up}:$f" 2>/dev/null | jq -r '.version // empty' 2>/dev/null)
        if [ -z "$old" ]; then
            ok "version: $f new at ${new:-no version}"
            continue
        elif [ -z "$new" ]; then
            ok "version: $f removed, was $old"
            continue
        elif [ "$old" = "$new" ]; then
            ok "version: $f $old (no bump)"
            continue
        fi
        o=$(version_parts "$old")
        v=$(version_parts "$new")
        if [ -n "$o" ] && [ -n "$v" ] && [ "${o% *}" = "${v% *}" ] && [ "${v##* }" -gt "${o##* }" ]; then
            ok "version: $f $old -> $new (patch)"
        else
            soft "version: $f $old -> ${new:-none} is past a patch bump"
        fi
    done

    if [ "$NO_SWEEP" = 1 ]; then
        echo "skip ${label}sweep: --no-sweep given, the range was not swept"
    elif [ "$ahead" = 0 ]; then
        # An empty range has nothing to sweep, and a sweep may refuse one.
        ok "sweep: nothing to push"
    elif repo_private "$repo" "$remote"; then
        # The sweep guards text that goes public, and none of this does.
        skip "sweep: private repo"
    else
        swept=$(CDPATH= cd -- "$repo" && sh -c "$SWEEP"' --range "$1"' sh "$up..$tip" </dev/null 2>&1)
        rc=$?
        if [ "$rc" = 0 ]; then
            ok "sweep: clean over $range"
        else
            soft "sweep: exit $rc over $range"
            printf '%s\n' "$swept" | sed 's/^/  /'
        fi
    fi

    if [ "$ahead" = 0 ]; then
        :
    elif ! closing=$(closing_refs "$repo" "$up" "$tip"); then
        bad "closes: git log failed, so the commit messages are unknown"
    elif [ -z "$closing" ]; then
        ok "closes: no closing keyword in the range"
    else
        # GitHub closes each named ticket when the push lands, whatever the
        # review decided: the closes go only from the review's list.
        printf '%s\n' "$closing" | while IFS= read -r c; do
            printf 'fail %scloses: %s\n' "$label" "$c"
        done
        if [ "$ACCEPT_FAILED" = 1 ]; then soft_failed=1; else failed=1; fi
    fi

    if [ -z "$rtest" ]; then
        :
    elif [ "$ahead" = 0 ]; then
        # Nothing goes out from this repo, so its suite gates nothing.
        ok "test: nothing to push"
    elif [ "$tip" != "$head" ] && ! export_copy "$repo" "$tip"; then
        soft "test: $rtest not run: $(short "$tip") could not be exported: $export_err"
    else
        test_dir=$repo test_label=$rtest
        if [ "$tip" != "$head" ]; then
            # The working tree holds the commits that stay, so the suite runs
            # in a copy of the commits that go (#286).
            test_dir=$export_tmp/copy test_label="$rtest, in an exported copy of $(short "$tip")"
        fi
        tested=$(CDPATH= cd -- "$test_dir" && sh -c "$rtest" </dev/null 2>&1)
        rc=$?
        drop_copy
        if [ "$rc" = 0 ]; then
            ok "test: $test_label"
        else
            soft "test: $test_label"
            # A whole suite's output would fill the supervisor's context;
            # its failures and summary come last.
            if [ -n "$tested" ]; then
                lines=$(printf '%s\n' "$tested" | grep -c '^')
                if [ "$lines" -gt 40 ]; then
                    echo "  ... $((lines - 40)) earlier lines not shown"
                fi
                printf '%s\n' "$tested" | tail -n 40 | sed 's/^/  /'
            fi
        fi
    fi

    if [ "$CHECKED" = 0 ]; then
        :
    elif [ "$ahead" = 0 ]; then
        ok "prose: nothing to push"
    else
        if ! prose=$(prose_files "$repo" "$up" "$tip"); then
            bad "prose: git diff failed, so the changed files are unknown"
        elif [ -z "$prose" ]; then
            ok "prose: no README, CHANGELOG, docs/ or .md file changed"
        else
            k=$(printf '%s\n' "$prose" | grep -c '^')
            if [ "$k" = 1 ]; then n="1 file"; else n="$k files"; fi
            # Its own failure: the push still goes, on the maintainer's yes.
            printf 'fail %sprose: %s: %s\n' "$label" "$n" "$(printf '%s\n' "$prose" | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
            prose_failed=1
        fi
    fi
}

# Each repo's push: <remote> <merge> <up> <tip> <upname> <range> <repo>,
# one line each, for the repos with something to push.
pushes=""
if [ -z "$DIST" ]; then
    check_repo "$DIR" "$START" "" "$TEST" "$TO" || exit 2
    pushes="$remote $merge $up $tip $upname $range $DIR"
    project_checks=$rchecks
else
    if check_repo "$DIR" "$START" "project " "$TEST" "$TO" && [ "$ahead" != 0 ]; then
        pushes="$remote $merge $up $tip $upname $range $DIR"
    fi
    project_checks=$rchecks
    if check_repo "$DIST" "$DIST_START" "distribution " "$DIST_TEST" "$DIST_TO" && [ "$ahead" != 0 ]; then
        pushes="${pushes:+$pushes
}$remote $merge $up $tip $upname $range $DIST"
    fi
    dist_checks=$rchecks
    label=""
    [ "$failed" = 1 ] || [ -n "$pushes" ] || bad "fast-forward: nothing to push in the Project or its Distribution repo"
fi

[ "$failed" = 0 ] || exit 2
[ "$prose_failed" = 0 ] || exit 4
[ "$CHECK" = 0 ] || exit 0

# repo_name <repo>: how a pushed line names it.
repo_name() { if [ "$1" = "$DIR" ]; then echo "$2"; else echo "distribution:$2"; fi; }

if [ -n "$DIST" ]; then
    printf '%s\n' "$pushes" | while read -r remote merge up tip upname range repo; do
        if ! err=$(git -C "$repo" push -q --dry-run "$remote" "$tip:$merge" 2>&1); then
            printf '%s\n' "$err" >&2
            printf 'Error: git push --dry-run %s %s:%s failed in %s, so neither repo was pushed\n' "$remote" "$range" "$merge" "$repo" >&2
            exit 3
        fi
    done || exit 3
fi

record=$(records_path "$DIR" mp-supervise-pushed)
landed=""
printf '%s\n' "$pushes" | {
    while read -r remote merge up tip upname range repo; do
        if ! err=$(git -C "$repo" push -q "$remote" "$tip:$merge" 2>&1); then
            printf '%s\n' "$err" >&2
            printf 'Error: git push %s %s:%s failed in %s\n' "$remote" "$(git -C "$repo" rev-parse --short "$tip")" "$merge" "$repo" >&2
            [ -z "$landed" ] || printf 'Error: %s was already pushed\n' "$landed" >&2
            exit 3
        fi
        name=$(repo_name "$repo" "$upname")
        echo "pushed $name $range"
        landed="${landed:+$landed, }$name"
        at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        if [ "$repo" = "$DIR" ]; then c=$project_checks; else c=$dist_checks; fi
        for rid in $ID; do
            set -- "$rid" "$name" "$up" "$tip" "$at"
            [ "$CHECKED" = 0 ] || set -- "$@" "$CITATION" "$c"
            records_push_write "$record" "$@" ||
                echo "note the push was not recorded in $record for $rid, so actions.sh will read $name as the worker's ungranted push"
        done
    done
} || exit 3
