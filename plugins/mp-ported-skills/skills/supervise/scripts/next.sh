#!/bin/sh
# next.sh -- between tickets of a /supervise --loop run, whether the loop
# goes on, and when it stops, which condition stopped it (#59).
#
# Runs after a ticket's worker was captured, its work landed, and it was
# stopped and released. Checks, in order, and prints the first that stops
# the loop as `stop <kind>: <detail>`:
#   held          the checkout's worker marker is still there, so a stop
#                 did not finish and the checkout is still read-only
#   not-landed    the tree has uncommitted paths, HEAD is detached, the
#                 branch has no upstream, or it has commits its upstream lacks after a
#                 fetch: the next ticket starts from the default branch as
#                 pushed, so the loop waits rather than stacking work. Commits
#                 step.sh reads as an unfinished supervised run of a ticket
#                 (`continue #N from <sha>`, #214), the next one or one it
#                 was moved ahead of (#338), do not stop it, unless
#                 this loop already ran #N (--ran): this loop continues a
#                 ticket it ran only from that ticket's zone capture, as
#                 workers.sh allows, up to four workers (#281), so a ran
#                 ticket read here as a continuation is one whose worker
#                 ended with work left. Nor do the commits this loop's
#                 own workers made (#279): with --held-from, the commit the
#                 loop's first ticket started from, every commit the
#                 upstream lacks is held for the loop-end review when that
#                 commit is on the upstream and HEAD descends from it. A
#                 commit from before it, which no worker of this loop made,
#                 still stops the loop. With a Distribution repo, its own
#                 unpushed commits are held the same way from
#                 --dist-held-from, and stop the loop without it
#   behind        the upstream has commits the branch lacks, so the next
#                 worker would start from an old commit
#   count-reached --max N was given and N tickets of --ran ran: the count
#                 --loop N asked for (#149). Checked after the landing
#                 checks above, so a ticket that did not land still says so
#   zone          --session was given and that supervisor session's zone
#                 reading is at or past ZONE_STOP (#78), so the loop
#                 wraps up
#   nothing-left  state.sh's next step is case 7, nothing in motion
#   other-step    any other step than /implement of a ready-for-agent
#                 ticket, as step.sh reads it
#   repeat        the step is /implement of a ticket this loop already ran
#                 (--ran), which state.sh still recommends when it is open
#                 and not named in --held
# Otherwise prints `next implement #N`, or `next continue #N from <sha>`
# (ending `, dist start <sha>` with a Distribution repo, #263)
# for a continuation the supervisor launches with launch.sh --continue. The one-session-per-checkout check
# is launch.sh's, which the loop runs next. Writes nothing but the fetch.
#
# Run from the plugin cache (<plugin>/<version>/skills/supervise/scripts),
# it first prints `scripts <version> <dir>`, the newest installed version's
# scripts, which it also reads the next step with (#169). A worker's push
# and plugin update can install a newer version mid-loop, while the
# supervisor's skill text still names the folder it loaded; when the newest
# is newer than this one, the line ends `(newer than the loaded <version>;
# use it for the rest of the loop)`. Outside a cache it prints no such line.
#
# Usage:
#   next.sh --dir DIR [--ran "N M ..."] [--max N]
#           [--held "N M ..." --held-from SHA [--dist-held-from SHA]]
#           [--session ID [--session-dir DIR]] [--from FILE]
#   next.sh --max N     only check the count, before the loop's first launch:
#                       prints `count N`, or refuses one that is not a
#                       positive integer
#
# --session ID names the supervisor's own session, and --session-dir the
# folder it started in (default: the working directory), for its zone
# reading, read as glance.sh reads it, through this plugin's status-line.sh.
# An empty ID falls back to CLAUDE_CODE_SESSION_ID. With no reading, a
# `note:` line on stderr says so and the loop goes on. A ZONE_STOP at or
# above the session's auto-compact point (CLAUDE_AUTOCOMPACT_PCT_OVERRIDE,
# default 80, a share of the window), read in zone units from the same
# record, is an error: the session would compact before the stop was read.
#
# --held names the tickets whose work this loop holds for its review, its
# built tickets left open, since their closes wait for the review too. The
# next step is read with them as closed (state.sh's MP_SUPERVISE_HELD), so
# the loop neither builds one again nor waits on one as a blocker.
#
# --from reads a saved state.sh report instead of running state.sh (tests).
# Exits 0 for next (or a checked count), 2 for stop, 1 on an error.

set -u

# The supervisor's zone reading, in % of zone, at which the loop starts no
# more tickets (#193). The wrap-up (loop summary, capture) runs past the
# zone: in the #141 to #143 loop each ticket added 6 to 10 points. It must
# stay below the auto-compact point of the smallest window: for 200k tokens
# at 80%, 106% of zone (tests/supervise-next.test.sh). A larger window
# compacts later, at 533% of zone for 1M tokens.
ZONE_STOP=100

HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/marker.sh"
. "$HERE/compact.sh"
. "$HERE/ticket.sh"
. "$HERE/own-repo.sh"
. "$HERE/worktree.sh"
. "$HERE/distribution-repo.sh"
DIR=""
SESSION=""
HAS_SESSION=""
SESSION_DIR=""
RAN=""
MAX=""
HAS_MAX=""
FROM=""
HELD=""
HELD_FROM=""
DIST_HELD_FROM=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)  need_value "$@"; DIR="$2"; shift 2 ;;
        --ran)  need_value "$@"; RAN="$2"; shift 2 ;;
        --max)  need_value "$@"; MAX="$2"; HAS_MAX=1; shift 2 ;;
        --from) need_value "$@"; FROM="$2"; shift 2 ;;
        --held) need_value "$@"; HELD="$2"; shift 2 ;;
        --held-from) need_value "$@"; HELD_FROM="$2"; shift 2 ;;
        --dist-held-from) need_value "$@"; DIST_HELD_FROM="$2"; shift 2 ;;
        --session) need_value "$@"; SESSION="$2"; HAS_SESSION=1; shift 2 ;;
        --session-dir) need_value "$@"; SESSION_DIR="$2"; shift 2 ;;
        --help)
            printf 'Usage: next.sh --dir DIR [--ran "N M ..."] [--max N]\n'
            printf '               [--held "N M ..." --held-from SHA [--dist-held-from SHA]]\n'
            printf '               [--session ID [--session-dir DIR]] [--from FILE]\n'
            printf '       next.sh --max N   (only checks the count)\n'
            printf 'Prints "next implement #N", "next continue #N from SHA", or "stop <kind>: <detail>".\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
halt() { printf 'stop %s\n' "$1"; exit 2; }
# One ticket id a line, `N` or `<feature-slug>#<NN>` (#235): --ran's ids
# are split on spaces and commas, a GitHub id's `#` dropped.
ran_list() { printf '%s\n' "$RAN" | tr ', ' '\n\n' | sed 's/^#//' | grep -v '^$'; }
plural() { [ "$1" = 1 ] && printf '%s %s' "$1" "$2" || printf '%s %ss' "$1" "$2"; }
if [ -n "$HAS_MAX" ]; then
    case $MAX in
        '' | *[!0-9]*) fail "--max needs a positive integer, not '$MAX'" ;;
    esac
    n=$(printf '%s' "$MAX" | sed 's/^0*//')
    [ -n "$n" ] || fail "--max needs a positive integer, not '$MAX'"
    MAX=$n
    [ -n "$DIR" ] || { echo "count $MAX"; exit 0; }
fi
[ -n "$DIR" ] || fail "--dir is required"
[ -d "$DIR" ] || fail "not a directory: $DIR"
DIR=$(CDPATH= cd -- "$DIR" && pwd -P)
git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "$DIR is not a git checkout"
if [ -n "$HELD" ] && [ -z "$HELD_FROM" ]; then
    fail "--held needs --held-from, the commit the loop's first ticket started from"
fi
if [ -z "$HELD_FROM" ] && [ -n "$DIST_HELD_FROM" ]; then
    fail "--dist-held-from needs --held-from"
fi
if [ -n "$HELD_FROM" ]; then
    HELD_FROM=$(git -C "$DIR" rev-parse -q --verify "$HELD_FROM^{commit}") ||
        fail "--held-from is not a commit in $DIR"
fi

marker=$(marker_path "$DIR")
if [ -f "$marker" ]; then
    halt "held: the checkout's marker still names worker $(marker_holder "$marker"), so it is read-only; finish its stop first"
fi

SCRIPT_DIR=$HERE
# The newest installed version beside this one, by number, when this script
# runs from a version folder of the plugin cache. A folder the cache marked
# .orphaned_at is no longer installed, so it counts only when it is this one.
is_version() { printf '%s\n' "$1" | grep -qE '^[0-9]+[.][0-9]+[.][0-9]+$'; }
scripts_line=""
plugin_root=$(cd "$SCRIPT_DIR/../../.." && pwd)
loaded=$(basename "$plugin_root")
if is_version "$loaded"; then
    newest=$({
        printf '%s\n' "$loaded"
        for d in "$plugin_root"/../*/skills/supervise/scripts/step.sh; do
            [ -f "$d" ] || continue
            version_dir=$(cd "$(dirname "$d")/../../.." && pwd)
            [ ! -e "$version_dir/.orphaned_at" ] || continue
            version=$(basename "$version_dir")
            is_version "$version" && printf '%s\n' "$version"
        done
    } | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
    SCRIPT_DIR=$(cd "$plugin_root/../$newest/skills/supervise/scripts" && pwd) ||
        fail "could not read the scripts of version $newest beside $plugin_root"
    scripts_line="scripts $newest $SCRIPT_DIR"
    [ "$newest" = "$loaded" ] ||
        scripts_line="$scripts_line (newer than the loaded $loaded; use it for the rest of the loop)"
fi
# The next step as step.sh reads it, read once.
step=""
read_step() {
    [ -z "$step" ] || return 0
    if [ -n "$FROM" ]; then
        step=$(sh "$SCRIPT_DIR/step.sh" --from "$FROM" </dev/null) || fail "step.sh failed on $FROM"
    elif [ -n "$held_ok" ]; then
        # The held tickets read as closed, and the commits checked above as
        # this loop's (#279).
        step=$(MP_SUPERVISE_HELD=$HELD && export MP_SUPERVISE_HELD &&
            sh "$SCRIPT_DIR/step.sh" "$DIR" </dev/null) || fail "step.sh failed in $DIR"
    else
        step=$(sh "$SCRIPT_DIR/step.sh" "$DIR" </dev/null) || fail "step.sh failed in $DIR"
    fi
}
ran_has() { for r in $(ran_list); do [ "$r" = "$1" ] && return 0; done; return 1; }
# held_by_loop <repo> <from> <up>: whether every commit <repo>'s HEAD has
# and <up> lacks came after <from>, the start of this loop's first ticket
# there: <from> is on <up> and HEAD descends from it.
held_by_loop() {
    git -C "$1" merge-base --is-ancestor "$2" "$3" 2>/dev/null &&
        git -C "$1" merge-base --is-ancestor "$2" HEAD 2>/dev/null
}
held_ok=""
# continue #N from S -> N, continue api#02 from S -> api#02 (#235)
cont_ticket() { n=${1#continue }; n=${n%% *}; printf '%s\n' "${n#\#}"; }

status=$(git -C "$DIR" status --porcelain) || fail "git status failed in $DIR"
dirty=$(printf '%s' "$status" | grep -c '^')
[ "$dirty" -eq 0 ] || halt "not-landed: $(plural "$dirty" "uncommitted path") in $DIR"

# The upstream as push.sh reads it: the branch's remote is fetched first,
# then @{u} is resolved, so a missing upstream and a failed fetch differ.
branch=$(git -C "$DIR" symbolic-ref --short -q HEAD) || halt "not-landed: HEAD is detached in $DIR"
remote=$(git -C "$DIR" config "branch.$branch.remote")
merge=$(git -C "$DIR" config "branch.$branch.merge")
[ -n "$remote" ] && [ -n "$merge" ] || halt "not-landed: $branch has no upstream, so its work is on no remote"
err=$(git -C "$DIR" fetch -q "$remote" </dev/null 2>&1) ||
    fail "git fetch $remote failed in $DIR, so whether $branch landed is unknown: $(printf '%s\n' "$err" | head -n 1)"
up=$(git -C "$DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) ||
    halt "not-landed: $branch's upstream $remote/${merge#refs/heads/} does not exist"
counts=$(git -C "$DIR" rev-list --left-right --count "$up...HEAD") || fail "could not compare $branch with $up"
behind=${counts%%[!0-9]*}
ahead=${counts##*[!0-9]}
# Unpushed commits an unfinished supervised run accounts for are
# that ticket's continuation, which the loop launches (#214).
if [ "$ahead" -gt 0 ] && [ -n "$HELD_FROM" ]; then
    if ! held_by_loop "$DIR" "$HELD_FROM" "$up"; then
        before=$(git -C "$DIR" rev-list --count "$up..$HELD_FROM" 2>/dev/null)
        if git -C "$DIR" merge-base --is-ancestor "$HELD_FROM" HEAD 2>/dev/null && [ "${before:-0}" -gt 0 ]; then
            halt "not-landed: $(plural "$before" commit) on $branch not on $up came before this loop's first ticket started at $(git -C "$DIR" rev-parse --short "$HELD_FROM"), so no worker of this loop made them"
        fi
        halt "not-landed: $branch does not descend from $(git -C "$DIR" rev-parse --short "$HELD_FROM"), where this loop's first ticket started, so its unpushed commits are not all this loop's"
    fi
elif [ "$ahead" -gt 0 ]; then
    read_step
    case $step in
        "continue "*) ! ran_has "$(cont_ticket "$step")" ;;
        *) false ;;
    esac || halt "not-landed: $(plural "$ahead" commit) on $branch not on $up"
fi
[ "$behind" -eq 0 ] ||
    halt "behind: $branch is $(plural "$behind" commit) behind $up; the next ticket would start from an old commit"

# With held work, the Distribution repo's unpushed commits are checked here,
# since state.sh then leaves them out of its work in flight (#279).
if [ -n "$HELD_FROM" ]; then
    dist=$(sh "$HERE/distribution.sh" --dir "$DIR" </dev/null 2>/dev/null) ||
        fail "distribution.sh failed in $DIR, so whether a Distribution repo holds work is unknown"
    if [ -n "$dist" ]; then
        # The path's checks are distribution-repo.sh's, shared with
        # launch.sh and push.sh (#209); a folder that is no repo of its own
        # would read the repo around it.
        if ! reason=$(distribution_check "$dist" "$(git -C "$DIR" rev-parse --show-toplevel)"); then
            case $reason in
                (missing) halt "not-landed: Distribution repo $dist is missing" ;;
                (*) halt "not-landed: Distribution repo $dist is not a repo's main checkout of its own ($reason)" ;;
            esac
        fi
        dstatus=$(git -C "$dist" status --porcelain) || fail "git status failed in $dist"
        ddirty=$(printf '%s' "$dstatus" | grep -c '^')
        [ "$ddirty" -eq 0 ] || halt "not-landed: $(plural "$ddirty" "uncommitted path") in Distribution repo $dist"
        dbranch=$(git -C "$dist" symbolic-ref --short -q HEAD) || halt "not-landed: HEAD is detached in Distribution repo $dist"
        dremote=$(git -C "$dist" config "branch.$dbranch.remote")
        [ -n "$dremote" ] || halt "not-landed: $dbranch in Distribution repo $dist has no upstream"
        err=$(git -C "$dist" fetch -q "$dremote" </dev/null 2>&1) ||
            fail "git fetch $dremote failed in $dist: $(printf '%s\n' "$err" | head -n 1)"
        dup=$(git -C "$dist" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) ||
            halt "not-landed: $dbranch's upstream in Distribution repo $dist does not exist"
        dcounts=$(git -C "$dist" rev-list --left-right --count "$dup...HEAD") || fail "could not compare $dbranch with $dup in $dist"
        dbehind=${dcounts%%[!0-9]*}
        dahead=${dcounts##*[!0-9]}
        [ "$dbehind" -eq 0 ] ||
            halt "behind: $dbranch in Distribution repo $dist is $(plural "$dbehind" commit) behind $dup"
        if [ "$dahead" -gt 0 ]; then
            dfrom=""
            [ -z "$DIST_HELD_FROM" ] || dfrom=$(git -C "$dist" rev-parse -q --verify "$DIST_HELD_FROM^{commit}") ||
                fail "--dist-held-from is not a commit in $dist"
            [ -n "$dfrom" ] && held_by_loop "$dist" "$dfrom" "$dup" ||
                halt "not-landed: $(plural "$dahead" commit) on $dbranch in Distribution repo $dist not on $dup, so not all this loop's (--dist-held-from names where its first ticket started there)"
        fi
    fi
    held_ok=1
fi

if [ -n "$HAS_MAX" ]; then
    ran=$(ran_list | sort -u | grep -c '^')
    [ "$ran" -lt "$MAX" ] || halt "count-reached: $(plural "$ran" ticket) ran, the most --loop $MAX allows"
fi

if [ -n "$HAS_SESSION" ]; then
    sid=${SESSION:-${CLAUDE_CODE_SESSION_ID:-}}
    sdir=${SESSION_DIR:-$PWD}
    # "context: 138k tokens, 92% of a 150k smart zone, 86% of window remaining"
    context=""
    [ -z "$sid" ] || context=$(sh "$HERE/../../../scripts/status-line.sh" --context "$sdir" "$sid" </dev/null 2>/dev/null)
    pct=$(printf '%s\n' "$context" | sed -n 's/.* \([0-9][0-9]*\)% of a .*/\1/p')
    left=$(printf '%s\n' "$context" | sed -n 's/.* \([0-9][0-9]*\)% of window remaining.*/\1/p')
    if [ -z "$sid" ]; then
        printf 'note: no session id, so the loop goes on without its zone stop\n' >&2
    elif [ -z "$pct" ] || [ -z "$left" ]; then
        printf 'note: no zone reading for session %s in %s, so the loop goes on without its zone stop\n' "$sid" "$sdir" >&2
    else
        compact=$(compact_pct)
        # Both shares are whole numbers rounded down, so the window is known
        # only to a range; refuse only when the stop is at or above the
        # highest auto-compact point the reading allows. Early in a session
        # the range is too wide to refuse on.
        if [ "$left" -lt 99 ] &&
            [ $((ZONE_STOP * (99 - left))) -ge $(((pct + 1) * compact)) ]; then
            fail "the loop's zone stop, $ZONE_STOP% of zone, is at or above this session's auto-compact point, about $((pct * compact / (100 - left)))% of zone ($compact% of its window), so it would compact before the loop stopped"
        fi
        [ "$pct" -lt "$ZONE_STOP" ] ||
            halt "zone: the supervisor's reading is $pct% of zone, at or past the $ZONE_STOP% the loop stops at, so it starts no more tickets"
    fi
fi

read_step
case $step in
    "implement "*)
        n=${step#implement }
        n=${n#\#}
        if [ "$(ticket_kind "$n")" = local ]; then closed_by="was its ticket file given its Closed: line, or is it named in --held with its work held for the loop's review?"
        else closed_by="is it closed, or named in --held with its work held for the loop's review?"; fi
        ! ran_has "$n" ||
            halt "repeat: $(ticket_ref "$n") ran earlier in this loop and state.sh still recommends it; $closed_by"
        [ -z "$scripts_line" ] || printf '%s\n' "$scripts_line"
        echo "next $step" ;;
    "continue "*)
        n=$(cont_ticket "$step")
        ! ran_has "$n" ||
            halt "repeat: $(ticket_ref "$n") ran earlier in this loop and state.sh still offers to continue it"
        [ -z "$scripts_line" ] || printf '%s\n' "$scripts_line"
        echo "next $step" ;;
    "stop: next: 7 "*) halt "nothing-left: ${step#stop: }" ;;
    *) halt "other-step: ${step#stop: }" ;;
esac
