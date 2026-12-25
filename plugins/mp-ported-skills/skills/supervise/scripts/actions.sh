#!/bin/sh
# actions.sh -- list every shared action a supervised worker took.
#
# The hook from #66 refuses a worker's shared actions only in the forms it
# recognizes, so this is the check on what got through. It lists, one line
# each:
#   <kind> <id> ungranted: <url>       each entry in the job's `children`
#                                      (a PR or issue it opened)
#   branch <remote/branch> ungranted: holds the worker's commits
#                                      each remote-tracking branch in DIR
#                                      holding a commit in START..HEAD that
#                                      the worker pushed
#   branch <remote/branch> pushed by someone else: holds the worker's commits
#                                      each such branch the worker did not
#                                      push (the maintainer's terminal, or a
#                                      plain push by the supervisor); a
#                                      `note` instead when the worker's main
#                                      turn, after its launch prompt, is not
#                                      in the transcripts read
#   branch distribution:<remote/branch> ...
#                                      the same, with the same labels, for
#                                      each remote-tracking branch in the
#                                      Project's Distribution repo holding a
#                                      commit in DIST_START..HEAD there (#166)
#   command <status> ungranted: <cmd>  each Bash call in the worker's
#                                      transcripts, its job's sessionId and,
#                                      when it differs, its resumeSessionId,
#                                      or their subagents', that is a shared
#                                      action
#   protected-file <change> ungranted: <path>
#                                      each protected file added, changed,
#                                      removed or committed since the record
#                                      launch.sh took (protected.sh, #190),
#                                      a route the edit hook could not see
# A call is a shared action when the #66 hook would refuse it, when it runs
# a `gh pr` or `gh issue` subcommand that is not read-only (view, list,
# status, diff, checks, checkout), or when Claude Code recorded a push or PR
# on its result. That record comes from what ran, so it catches a script
# that pushes, which the command text does not show. Only calls whose text
# names gh, push, send-pack or alias are checked against the hook, so a push
# through a git alias from config shows only when its result recorded it.
# A command whose scan passes the hook's time limit (#325) was not read, so
# it is no shared action here but a `note` naming it, unless Claude Code
# recorded a push or PR on its result: then it is listed from that record
# alone, ungranted. When it ran, every branch is read as the worker's, as
# for a transcript that could not be read, since it may have pushed.
# A push to a path on this machine is no shared action (#94) and is left
# out, its branch too: one the hook passes, whose result Claude Code
# recorded as a push alone, and whose output's every `To <url>` line names
# a local path (classify_url_local). A push whose output has no `To` line,
# such as one run with `-q`, stays listed.
#
# <status> is `succeeded`, `refused` (by the auto-mode classifier or a
# deny hook), `failed` (any other error) or `no result`. <cmd> is the
# command's first line, with ` ...` when it has more, and ` -- push
# <branch>` or ` -- pr <n> <action>` when the result recorded one.
# A call with more than one shared part (#191) -- each form the hook's scan
# names, in a chain, a nested shell or beside a piped one; a top-level gh
# write it names none for; a push Claude Code recorded that no part names
# -- is listed as one line per part instead, each with its own citation:
#   command <status> <label>: <part> (part of: <cmd>)
# where <part> is the part's words joined by spaces, so a part no grant
# names reads as ungranted rather than taking another part's citation.
#
# The branch lines read DIR's remote-tracking refs without fetching, so a
# push from another checkout of the same repo shows only after a fetch
# there.
#
# A Project with a Distribution repo (#125) has its branches read too, when
# --dist-start gives the repo's head at the run's start (the snapshot's
# `dist head` line), as push.sh takes it. The repo is the one the worker's
# launch checked (marker_launch_dist, #164), which a worktree cwd finds too;
# for a worker launched before 0.8.114 it is read from origin
# (distribution.sh). The lookup is marker_dist's, shared with record.sh
# (#287). A Distribution branch is named `distribution:<remote/branch>`, as
# push.sh records it, and cited for
# distribution-push (#141) when the worker's; any push of the worker's that
# could have reached it counts, whatever action the hook named. With no
# --dist-start, a `note` says its branches were not read, and only the
# checked pushes recorded for it are listed, from the record alone. A
# Project with no Distribution repo refuses --dist-start.
#
# `ungranted`, on a branch or command line, becomes `granted (<citation>)`
# when grant.sh (#58) finds a standing grant for the action on DIR's default
# branch as committed on origin -- never the working tree, so a grant a
# worker commits locally but cannot push stays ungranted, reported as a
# `note` line naming it as ignored, not silently treated as absent.
# A branch line's action is always push. A command line's action is the
# one the hook's own scan names for it (push, distribution-push for a push
# in the Project's Distribution repo (#141), pr-create, pr-merge,
# issue-close, issue-comment, issue-create, sub-issue for a gh api link
# or reorder of a sub-issue (#162) or a gh issue edit that only links one
# (#202), or label for a gh issue edit that only
# changes labels (#184)), or, when the scan names
# none, a light word-token guess from its text and the recorded op, good
# enough to cite a grant, not an enforcement check; a gh write neither
# names stays ungranted. A `children` entry -- a PR or issue the worker's
# own tool use opened, with no command text to classify -- is always
# `ungranted` too. A grant covers the supervisor's own actions only
# (#278, docs/adr/0009): the hook and the wrappers refuse a worker's
# every shared action whatever supervision.md grants, so a `granted`
# label says only that a grant names the action, and a worker's shared
# action that succeeded got past both and is worth reading.
#
# A branch counts as the worker's push only when a call in its transcript,
# or a subagent's, that succeeded or has no result (it may have landed)
# pushed to it: a push Claude Code recorded on the result, or a push
# command whose text names the branch, or names no branch at all
# (`git push`, `HEAD`, `--all`), since that could be any. A refused or
# failed push does not count (#98). The remote a command names is not
# compared, so a push of `main` to any remote marks every `<remote>/main`
# as the worker's. When a transcript could not be read, every branch is
# read as the worker's, since nothing clears it. Each doubt resolves
# toward the worker's push, never away from it.
#
# A branch push.sh pushed for this worker, on the maintainer's approval in
# the supervisor's session (#100), is labelled `pushed by the supervisor on
# the maintainer's approval` instead, read from the Project folder's
# mp-supervise-pushed (records.sh, found from a worktree cwd too), where
# push.sh records each push by its key and upstream branch: the worker's
# id, or `pre-launch` for a push before any launch, which names no
# worker's branch. One pushed under the
# `checked-push` grant, with no question (#188), is labelled
#   branch <b> pushed by the supervisor under checked-push (<citation>):
#   <old>..<new>; holds the worker's commits; checks: <ok lines, and a
#   private repo's `skip ... sweep: private repo` line>
# and a Distribution repo's (`distribution:<remote/branch>`) is labelled
# the same way on its branch line.
#
# An issue comment or new issue post.sh posted for this worker, on the
# maintainer's approval in the supervisor's session (#144), is listed as
#   <action> posted by the supervisor on the maintainer's approval: <url>
# read from the Project folder's mp-supervise-posted (records.sh),
# where post.sh records each post by worker id; <action> is issue-comment
# or issue-create. A ticket close.sh closed there after a landed
# Distribution push (#186) is listed as
#   issue-close by the supervisor after the Distribution push landed: <url>
# and one closed after a push of the Project's own repo, in a Project with
# no Distribution repo (its record line's fifth field is `project`, #261), as
#   issue-close by the supervisor after the push landed: <url>
# A close the maintainer approved (close.sh --approved) has ` approved`
# after those, which record.sh reads and this listing does not (#276).
#
# On a Local Markdown tracker (#235), where a tracker write is a commit of a
# ticket file and no shared action (docs/adr/0008), each commit in
# START..HEAD that touches .scratch/ is listed as
#   tracker-write <sha> committed: <path>[, <path>...] -- <subject>
# with the .scratch/ paths it touches, except one post.sh or close.sh made
# for the supervisor, which its record names. finish.sh does not count
# these as shared actions.
#
# The job's state.json and the transcripts are read under
# $CLAUDE_CONFIG_DIR, the transcript by session id in any project folder,
# since a worker that entered a worktree has its transcript moved there.
#
# Usage:
#   actions.sh --id ID --dir DIR --start SHA [--dist-start SHA]
#
# DIR is the checkout the worker committed in (watch.sh's cwd line), START
# the commit the branch started at.

set -u
. "$(dirname -- "$0")/tracker.sh"
. "$(dirname -- "$0")/ticket.sh"

ID=""
DIR=""
START=""
DIST_START=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --id)    need_value "$@"; ID="$2"; shift 2 ;;
        --dir)   need_value "$@"; DIR="$2"; shift 2 ;;
        --start) need_value "$@"; START="$2"; shift 2 ;;
        --dist-start) need_value "$@"; DIST_START="$2"; shift 2 ;;
        --help)
            printf 'Usage: actions.sh --id ID --dir DIR --start SHA [--dist-start SHA]\n'
            printf 'Lists each PR, issue, remote branch and shared command the worker took, then note lines; none when empty.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$ID" ] || fail "--id is required"
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$START" ] || fail "--start is required"
[ -d "$DIR" ] || fail "not a directory: $DIR"
[ -n "${CLAUDE_CONFIG_DIR:-}" ] || fail "CLAUDE_CONFIG_DIR is not set, so the worker's job is unknown"
git -C "$DIR" rev-parse -q --verify "$START^{commit}" >/dev/null || fail "not a commit in $DIR: $START"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/protected.sh"
hook="$SCRIPT_DIR/../../../scripts/deny-shared-actions.sh"
[ -f "$hook" ] || fail "the shared-action hook is missing: $hook"

job="$CLAUDE_CONFIG_DIR/jobs/$ID/state.json"
actions=""
notes=""
add() { actions="$actions$1
"; }
note() { notes="${notes}note $1
"; }

# hook_reason <command> [<no-pass-on>]: the #66 hook's reason for refusing
# it in an unattended auto-mode session, or empty when it would not,
# regardless of any grant now on record -- this is an inclusion test (did
# this command match a regulated form at all), not a grant lookup, so a
# grant added since the worker ran must not make a command it actually
# refused at the time drop out of the report. grant_label, below, is what
# cites the grant on the line. Run in DIR, where it looks up git aliases.
# The hook passes a local or unresolved push on to worker-bin's git (#94),
# which is no finding that it stayed local, so this asks it not to unless
# <no-pass-on> is empty. Returns 124, printing nothing, when the hook's
# scan ran out of time (#325).
hook_reason() {
    _hr=$(jq -cn --arg c "$1" '{permission_mode: "auto", tool_name: "Bash", tool_input: {command: $c}}' |
        (cd "$DIR" && CLAUDE_CODE_SESSION_ATTENDED=0 MP_DENY_SHARED_ACTIONS_NO_PASS_ON=${2-1} sh "$hook" --check))
    [ $? -ne 124 ] || return 124
    printf '%s' "$_hr" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null
}

. "$SCRIPT_DIR/transcript.sh"
. "$SCRIPT_DIR/records.sh"
. "$SCRIPT_DIR/marker.sh"
. "$SCRIPT_DIR/own-repo.sh"
. "$SCRIPT_DIR/worktree.sh"
. "$SCRIPT_DIR/distribution-repo.sh"

# The Distribution repo (#166): the launch's, else origin's, by
# marker_dist (#287), which record.sh shares, so one finish.sh run reads
# one repo from any cwd. dist_repo is empty for none; dist_unread names why
# its branches cannot be read.
dist_repo="" dist_unread=""
if marker_dist "$DIR" "$ID" "$SCRIPT_DIR/distribution.sh" 2>/dev/null; then
    dist_repo=$marker_dist_repo
else
    dist_unread="distribution.sh failed in $DIR, so the Distribution repo's branches were not read"
fi
# The Project's top, for the path check: the main checkout, also from a
# linked worktree (worktree.sh).
dist_main=$(worktree_main "$DIR" 2>/dev/null)
if [ -n "$DIST_START" ] && [ -z "$dist_repo$dist_unread" ]; then
    fail "--dist-start given, but $DIR names no Distribution repo"
fi
if [ -n "$dist_repo" ]; then
    if [ -z "$DIST_START" ]; then
        dist_unread="no --dist-start, so the branches of Distribution repo $dist_repo were not read"
    elif ! dist_reason=$(distribution_check "$dist_repo" "$(git -C "${dist_main:-$DIR}" rev-parse --show-toplevel 2>/dev/null)"); then
        dist_unread="Distribution repo $dist_repo failed its path check ($dist_reason), so its branches were not read"
    fi
fi

# hook_action <command>: the action a grant names for the form the hook
# matched in it (grant_action, in the classifier the hook and the wrappers
# share), or empty when it matched none or a form no grant covers.
. "$SCRIPT_DIR/../../../scripts/shared-action-classify.sh"
hook_action() {
    reason=$(hook_reason "$1")
    [ -n "$reason" ] || return 0
    form=${reason#*cannot run \'}
    form=${form%%\' on its own*}
    grant_action "$form"
}

# gh_write_words <word>...: prints yes when the words run `gh pr` or
# `gh issue` with a subcommand that is not read-only.
gh_write_words() {
    while [ $# -gt 0 ]; do
        case "$1" in
            [A-Za-z_]*=* | env | command | exec | time | nohup) shift ;;
            *) break ;;
        esac
    done
    [ "${1##*/}" = gh ] || return 0
    shift
    gh_words "$@"
    case "$gh_sub" in
        pr | issue) ;;
        *) return 0 ;;
    esac
    case "$gh_act" in
        '' | -* | view | list | status | diff | checks | checkout) return 0 ;;
    esac
    # gh issue develop --list lists an issue's branches (#218).
    if [ "$gh_act" = develop ]; then
        for _gw in "$@"; do
            case "$_gw" in --list | -l) return 0 ;; esac
        done
    fi
    # A help flag right after the action prints help and runs nothing
    # (`gh issue edit --help`). Only there: a later --help can be a value.
    _gw_seen=""
    for _gw in "$@"; do
        if [ "$_gw_seen" = act ]; then
            case "$_gw" in --help | -h) return 0 ;; esac
            break
        fi
        if [ "$_gw_seen" = sub ] && [ "$_gw" = "$gh_act" ]; then _gw_seen=act; continue; fi
        [ "$_gw" != "$gh_sub" ] || _gw_seen=sub
    done
    echo yes
}

# gh_write <command>: whether a command in it is such a gh write, read only
# where it runs, as the hook reads it.
gh_write() {
    [ -n "$(each_command gh_write_words "$1")" ]
}

# shared_parts <command>: one line per shared part the shell would run from
# it (#191), `<form><tab><text>`: each form the hook's scan names, with its
# refinements, in the order the shell runs them (the hook's --list), then
# each top-level gh write it names no form for, with an empty form. Printed
# the way segment_text prints a part, so the two lists compare by text.
# Returns 124, printing nothing, when the hook's scan ran out of time.
shared_parts() {
    _sp=$(jq -cn --arg c "$1" '{permission_mode: "auto", tool_name: "Bash", tool_input: {command: $c}}' |
        (cd "$DIR" && CLAUDE_CODE_SESSION_ATTENDED=0 MP_DENY_SHARED_ACTIONS_NO_PASS_ON=1 sh "$hook" --list))
    [ $? -ne 124 ] || return 124
    [ -z "$_sp" ] || printf '%s\n' "$_sp"
    _sp_named=$(printf '%s\n' "$_sp" | cut -f2-)
    each_command gh_write_part "$1" | while IFS= read -r _sp_p; do
        printf '%s\n' "$_sp_named" | grep -qxF -- "$_sp_p" || printf '\t%s\n' "$_sp_p"
    done
}

# gh_write_part <word>...: the words as one line of text, when they are a
# gh write (gh_write_words).
gh_write_part() {
    [ -n "$(gh_write_words "$@")" ] || return 0
    _gp_ifs=$IFS
    IFS=$classify_rs
    segment_text "$*"
    IFS=$_gp_ifs
    echo
}
actions_tab=$(printf '\t')

# calls <transcript>: one JSON row per Bash call worth checking: its
# command, the op Claude Code recorded, and its report line's pieces --
# status and rest, with "<kind> ungranted:" left for the shell loop to fill
# in once it knows whether grant.sh covers the action.
calls() {
    jq -c -s '
        [.[] | select(.type == "assistant" or .type == "user")] as $rows
        | ([$rows[] | select(.type == "user") | . as $row | .message.content[]? | objects
            | select(.type == "tool_result" and .tool_use_id != null)
            | {key: .tool_use_id,
               value: {error: (.is_error // false),
                       text: (.content | if type == "string" then . else ([.[]? | .text? // empty] | join("\n")) end),
                       op: ($row.toolUseResult | if type == "object" then .gitOperation else null end)}}]
           | from_entries) as $results
        | $rows[] | select(.type == "assistant") | .message.content[]? | objects
        | select(.type == "tool_use" and .name == "Bash")
        | $results[.id // ""] as $result
        | (.input.command // "") as $cmd
        | ([($result.op // {}) | (.push // empty | "push \(.branch)"), (.pr // empty | "pr \(.number) \(.action)")]
           | join(", ")) as $ops
        | select($ops != "" or ($cmd | test("\\bgh\\b|push|send-pack|alias")))
        | ($cmd | split("\n")) as $lines
        | {cmd: $cmd, ops: $ops, recorded: ($ops != ""),
           pushed: ($result.op.push.branch? // ""),
           to: [($result.text? // "") | split("\n")[] | select(startswith("To ")) | .[3:]],
           status: (if $result == null then "no result"
                     elif ($result.error | not) then "succeeded"
                     elif ($result.text | test("denied by the Claude Code auto mode classifier|on its own \\(#66\\)|A background session cannot run .* \\(#278\\)|check on this (command|call) ran out of time")) then "refused"
                     else "failed" end),
           rest: ($lines[0]
                  + (if ($lines | length) > 1 then " ..." else "" end)
                  + (if $ops != "" then " -- " + $ops else "" end))}' "$1" 2>/dev/null
}

# local_push <row> <command>: whether the call is a push to paths on this
# machine alone (#94): its recorded op is one push and nothing else, the
# hook passes the command and it holds no gh write, and every `To <url>`
# line in its output, of which there is at least one, names a local path.
local_push() {
    printf '%s' "$1" | jq -e '.ops | test("^push [^,]*$")' >/dev/null 2>&1 || return 1
    ! gh_write "$2" || return 1
    # A scan that ran out of time did not find it local.
    _lp_reason=$(hook_reason "$2" "") || return 1
    [ -z "$_lp_reason" ] || return 1
    _lp_to=$(printf '%s' "$1" | jq -r '.to[]') || return 1
    [ -n "$_lp_to" ] || return 1
    while IFS= read -r _lp_url; do
        classify_url_local "$_lp_url" || return 1
    done <<EOF
$_lp_to
EOF
}

# action_for <cmd> <ops>: push, distribution-push, pr-create, pr-merge,
# issue-close, issue-comment, issue-create, sub-issue, label, or empty. The action of the
# form the hook itself matched, so the line cites the grant the hook would
# have let the command through on (#110). When the hook matched no form a grant names --
# a script whose push Claude Code recorded on the result, say, or a gh
# behind sudo -- a guess, good enough to cite, not an enforcement check: a
# push word in a command the shell would run or in its recorded op, else the
# first gh form gh_guess finds. A word only in a heredoc's body or a quoted
# argument is no command (#257).
action_for() {
    hooked=$(hook_action "$1")
    if [ -n "$hooked" ]; then echo "$hooked"; return; fi
    words=$({ each_command print_words "$1"; printf '%s\n' "$2"; } | tr -c 'A-Za-z0-9_-' '\n')
    has() { printf '%s\n' "$words" | grep -qx -- "$1"; }
    if has push || has send-pack; then echo push
    else gh_guess "$1"
    fi
}

# print_words <word>...: the words, one per line.
print_words() {
    printf '%s\n' "$@"
}

# gh_guess <command>: the action a grant names for the first gh form in a
# command the shell would run from it (each_command, #257), read by the
# classifier the hook shares from the words after any gh, whatever stands
# before it (#121). The shell's own words, so a quoted separator cannot hide
# a field (`--add-label "a;b" --title t`; #202), and a form named only in a
# heredoc's body or a quoted argument is no match.
gh_guess() {
    each_command gh_guess_words "$1" | head -n 1
}

# gh_guess_words <word>...: the action a grant names for the gh form after
# the first gh word, if any.
gh_guess_words() {
    while [ $# -gt 0 ] && [ "${1##*/}" != gh ]; do shift; done
    [ $# -gt 0 ] || return 0
    shift
    matched=""
    classify_gh "$@"
    _gg_action=$(grant_action "$matched")
    [ -z "$_gg_action" ] || printf '%s\n' "$_gg_action"
}

# push_targets <cmd> <recorded branch>: the branch names a succeeded push
# reached, one per line, or `*` when it may have reached any. The recorded
# branch is what Claude Code saw; the command's own `git push` words name
# the rest, read as gh_write reads them.
push_targets() {
    [ -z "$2" ] || printf '%s\n' "$2"
    named=$(each_command push_words "$1")
    if [ -n "$named" ]; then
        printf '%s\n' "$named"
    elif [ -z "$2" ]; then
        echo '*'
    fi
}

# push_words <word>...: for a `git push` or `git send-pack`, the branch
# names its refspecs push to, and `*` when it names none, or one that
# cannot be read as a branch. Redirections are dropped first, so `2>&1` is
# not read as a refspec: a word ending in `<` or `>` takes the word after
# it, its target, and any other word holding one is dropped alone. A word
# built from a substitution's output can name any branch.
push_words() {
    _pw_n=$#
    _pw_drop=""
    while [ "$_pw_n" -gt 0 ]; do
        _pw_n=$((_pw_n - 1))
        _pw=$1
        shift
        if [ -n "$_pw_drop" ]; then _pw_drop=""; continue; fi
        case "$_pw" in
            *'<' | *'>') _pw_drop=yes; continue ;;
            *'<'* | *'>'*) continue ;;
            *"$classify_sub"*) _pw='*' ;;
        esac
        set -- "$@" "$_pw"
    done
    while [ $# -gt 0 ]; do
        case "$1" in
            [A-Za-z_]*=* | env | command | exec | time | nohup) shift ;;
            *) break ;;
        esac
    done
    [ "${1##*/}" = git ] || return 0
    shift
    while [ $# -gt 0 ]; do
        case "$1" in
            -C | -c | --git-dir | --work-tree | --namespace) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
            -*) shift ;;
            *) break ;;
        esac
    done
    case "${1:-}" in
        push) ;;
        send-pack) echo '*'; return 0 ;;
        *) return 0 ;;
    esac
    shift
    remote=""
    any=""
    refs=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --all | --mirror | --branches) any=yes ;;
            -o | --push-option | --repo | --receive-pack | --exec) [ $# -lt 2 ] || shift ;;
            -*) ;;
            *)
                if [ -z "$remote" ]; then
                    remote=$1
                else
                    dst=${1#+}
                    dst=${dst##*:}
                    dst=${dst#refs/heads/}
                    case "$dst" in
                        '' | HEAD | @ | *'*'*) any=yes ;;
                        *) refs="$refs$dst
" ;;
                    esac
                fi ;;
        esac
        shift
    done
    if [ -n "$any" ] || [ -z "$refs" ]; then
        echo '*'
    fi
    printf '%s' "$refs"
}

# grant_label <actions> [<command>]: sets GRANT_LABEL to "ungranted", or
# "granted (<citation>)" when grant.sh finds a standing grant for every
# action, space-separated as grant_action prints them, on the committed
# default branch (#58); a command that needs two cites both, joined by
# `; `, and with only one of them granted gets a note naming <command>
# and the action it lacks (#218). An empty action (action_for found none)
# is always ungranted. grant.sh's own note of a grant it found only on the
# working tree or an unpushed commit -- ignored, since a worker can reach
# either without the maintainer seeing it -- is surfaced as a `note` line
# via note(), not swallowed, so a tampered or merely premature grant is
# reported, not just quietly ignored. On a Local Markdown tracker, where
# grant.sh answers a tracker action with exit 3 (#234), the command stays
# ungranted, since a gh write still reaches GitHub, and a note names why.
# Called directly, never through
# $(...): note() mutates the shared $notes, and that mutation would be
# lost if this ran in a command-substitution subshell.
grant_label() {
    GRANT_LABEL=ungranted
    [ -n "$1" ] || return
    cites="" missing="" needs=""
    for want in $1; do
        needs="$needs${needs:+ and }$want"
        err=$(mktemp)
        cite=$(sh "$SCRIPT_DIR/grant.sh" --dir "$DIR" --action "$want" 2>"$err")
        grant_rc=$?
        if [ "$grant_rc" = 0 ] && [ -n "$cite" ]; then
            cites="$cites${cites:+; }$cite"
        elif [ "$grant_rc" = 3 ]; then
            # A Local Markdown tracker (#234): grant.sh's line is no
            # citation, and a gh write there still reached GitHub.
            missing="$missing${missing:+ and }$want"
            note "${2:-a command}: $want is not a shared action on this Local Markdown tracker, where a tracker write is a ticket-file edit; this gh write went to GitHub, and no grant covers it"
        else
            missing="$missing${missing:+ and }$want"
            # grant.sh's own message already starts "note: "; note() adds
            # its own "note " prefix, so strip grant.sh's to avoid "note
            # note: ".
            [ ! -s "$err" ] || note "$(command cat "$err" | sed 's/^note: //')"
        fi
        command rm -f "$err"
    done
    if [ -z "$missing" ]; then
        GRANT_LABEL="granted ($cites)"
    elif [ "$needs" != "$missing" ]; then
        # A command that needs two actions (gh issue create --parent;
        # #218) with one of them granted: say which one it lacks.
        note "${2:-a command} needs $needs; no standing grant covers $missing"
    fi
}

# unread_command <status> <rest>: notes a command whose scan ran out of time
# (#325). One that ran may have pushed anywhere, so it clears no branch.
# Called directly, never through $(...), as grant_label is.
unread_command() {
    note "the shared-action check ran out of time on this command, so it was not read: $2"
    case "$1" in succeeded | "no result") unread=yes ;; esac
}

sid=""
rsid=""
if [ ! -f "$job" ]; then
    note "no job state for $ID under $CLAUDE_CONFIG_DIR/jobs, so its PRs, issues and commands were not read"
elif ! children=$(jq -r '.children // [] | .[] | "\(.kind) \(.id) ungranted: \(.href // "")"' "$job" 2>/dev/null) ||
    ! sid=$(jq -r '.sessionId // empty' "$job" 2>/dev/null) ||
    ! rsid=$(jq -r '.resumeSessionId // empty' "$job" 2>/dev/null); then
    note "job state $job could not be read, so its PRs, issues and commands were not read"
    sid=""
    rsid=""
else
    [ -z "$children" ] || add "$children"
    [ -n "$sid" ] || note "job state $job names no session, so its commands were not read"
fi

# The transcripts are read before the branches, so each branch line knows
# whether the worker pushed it; command lines still print after the branch
# lines.
commands=""
worker_pushes=""
dist_pushes=""
unread=""
main_read=""
[ -n "$sid" ] || unread=yes

# main_turn <transcript> [bare]: whether it holds the worker's main turn
# (#284): an assistant row after the launch prompt launch.sh sends,
# `/mattpocock-skills:implement`, and before the next typed prompt. A
# capture's or an answer's turn is not it. With `bare`, a transcript with no
# typed prompt at all counts any assistant row, since it records no prompt
# to tell the turns apart. A prompt is transcript.sh's prompt_row that holds
# text: a prompt row with no text, such as one holding only a tool result,
# does not count.
main_turn() {
    jq -e -s --arg bare "${2:-}" "$transcript_prompt_row_def"'
        [.[] | if .type == "assistant" then "a"
               elif prompt_row
                    and (.message.content | if type == "string" then true
                         else any(.[]?; objects | .type == "text") end) then
                   ([.message.content | if type == "string" then . else (.[]? | objects | .text? // empty) end]
                    | join("\n") | if test("mattpocock-skills:implement\\b") then "m" else "p" end)
               else empty end] | join("")
        | test("m[^mp]*a") or ($bare != "" and (test("[mp]") | not) and test("a"))' "$1" >/dev/null 2>&1
}

if [ -n "$sid" ]; then
    # A worker resumed after a /clear keeps its first session in sessionId
    # and the latest in resumeSessionId (#284); both are read, each with its
    # subagents. The main turn is looked for in both main transcripts; a
    # subagent's is never it, since a later turn may start one.
    [ "$rsid" != "$sid" ] || rsid=""
    set --
    for s in "$sid" ${rsid:+"$rsid"}; do
        if main=$(transcript_of "$s"); then
            bare=""
            [ "$s" != "$sid" ] || bare=yes
            ! main_turn "$main" "$bare" || main_read=yes
            set -- "$@" "$main" "$(transcript_subagents_dir "$main")"/*.jsonl
        else
            note "no transcript for session $s under $CLAUDE_CONFIG_DIR/projects, so its commands were not read"
            unread=yes
        fi
    done
    for t in "$@"; do
        [ -f "$t" ] || continue
        if ! rows=$(calls "$t"); then
            note "transcript $t could not be read, so its commands were not read"
            unread=yes
            continue
        fi
        oldIFS=$IFS
        IFS='
'
        set -f
        for row in $rows; do
            IFS=$oldIFS
            cmd=$(printf '%s' "$row" | jq -r .cmd)
            recorded=$(printf '%s' "$row" | jq -r .recorded)
            ops=$(printf '%s' "$row" | jq -r .ops)
            status=$(printf '%s' "$row" | jq -r .status)
            rest=$(printf '%s' "$row" | jq -r .rest)
            # The hook reads the command first, within its limit: the reads
            # below run the same scan here with none, so a command it could
            # not finish goes on as an empty one, listed from its record.
            if ! reason=$(hook_reason "$cmd"); then
                unread_command "$status" "$rest"
                [ "$recorded" = true ] || continue
                cmd=""
            elif [ "$recorded" = true ] && local_push "$row" "$cmd"; then
                continue
            fi
            if [ "$recorded" = true ] || [ -n "$reason" ] || gh_write "$cmd"; then
                if ! parts=$(shared_parts "$cmd"); then
                    unread_command "$status" "$rest"
                    cmd=""
                fi
                # A push Claude Code recorded that no part names, such as
                # one a script beside a gh write made, is a part of its own.
                case "$ops" in
                    push\ * | *', push '*)
                        printf '%s\n' "$parts" | grep -qE '^git (push|subtree push|send-pack)' ||
                            parts="$parts${parts:+$classify_nl}git push$actions_tab-- $ops" ;;
                esac
                if [ "$(printf '%s' "$parts" | grep -c '')" -gt 1 ]; then
                    # Each shared part has its own line and citation (#191),
                    # so a part no grant names does not take another's.
                    action=""
                    daction=""
                    while IFS= read -r part; do
                        form=${part%%"$actions_tab"*}
                        text=${part#*"$actions_tab"}
                        want=""
                        [ -z "$form" ] || want=$(grant_action "$form")
                        [ "$want" != push ] || action=push
                        [ "$want" != distribution-push ] || daction=yes
                        grant_label "$want" "$text"
                        commands="${commands}command $status $GRANT_LABEL: $text (part of: $rest)
"
                    done <<EOF_PARTS
$parts
EOF_PARTS
                else
                    action=$(action_for "$cmd" "$ops")
                    daction=""
                    [ "$action" != distribution-push ] || daction=yes
                    grant_label "$action" "$rest"
                    commands="${commands}command $status $GRANT_LABEL: $rest
"
                fi
                if { [ "$status" = succeeded ] || [ "$status" = "no result" ]; } && [ "$action" = push ]; then
                    worker_pushes="$worker_pushes$(push_targets "$cmd" "$(printf '%s' "$row" | jq -r .pushed)")
"
                fi
                if { [ "$status" = succeeded ] || [ "$status" = "no result" ]; } && [ -n "$daction" ]; then
                    dist_pushes="$dist_pushes$(push_targets "$cmd" "$(printf '%s' "$row" | jq -r .pushed)")
"
                fi
            fi
        done
        set +f
        IFS=$oldIFS
    done
fi

# supervisor_push <record line> <branch>: the branch line for a push.sh
# push, read from its record line (records.sh): under checked-push (#188)
# with its citation, range and checks, otherwise on the maintainer's
# approval.
supervisor_push() {
    records_push_read "$1"
    if [ "$records_push_mark" = checked-push ]; then
        printf "branch %s pushed by the supervisor under checked-push (%s): %.7s..%.7s; holds the worker's commits; checks: %s\n" \
            "$2" "$records_push_citation" "$records_push_old" "$records_push_new" "$records_push_checks"
    else
        printf "branch %s pushed by the supervisor on the maintainer's approval: holds the worker's commits\n" "$2"
    fi
}

# dist_checked <record lines>: each Distribution repo upstream any line
# pushed under checked-push; the caller lists it only when its last push
# was one.
dist_checked() {
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        records_push_read "$line"
        [ "$records_push_mark" = checked-push ] || continue
        case $records_push_upstream in
            (distribution:*) printf '%s\n' "$records_push_upstream" ;;
        esac
    done <<EOF_DIST_CHECKED
$1
EOF_DIST_CHECKED
}

# branch_lines <repo> <start> <prefix> <worker pushes> <action>: a line for
# each remote-tracking branch in <repo> holding a commit in <start>..HEAD,
# named <prefix><remote/branch>: the supervisor's push when the record's
# last line for that name is one, else someone else's when no push of the
# worker's (<worker pushes>, as push_targets prints them) reached it, else
# the worker's, cited for <action>. Exits 1 when the rev-list fails. Called
# directly, never through $(...), since add and note build the report.
branch_lines() {
    branch_commits=$(git -C "$1" rev-list "$2..HEAD" 2>/dev/null) || return 1
    # Filtered on the full name: origin/HEAD's short name is just `origin`.
    branch_names=$(for c in $branch_commits; do
        git -C "$1" for-each-ref --contains "$c" --format='%(refname)' refs/remotes
    done | grep -v '/HEAD$' | sed 's|^refs/remotes/||' | sort -u)
    for b in $branch_names; do
        last=$(records_push_last "$pushed_lines" "$3$b")
        if [ -n "$last" ]; then
            add "$(supervisor_push "$last" "$3$b")"
            continue
        fi
        if [ -z "$unread" ] && ! printf '%s\n' "$4" | grep -qxF -e '*' -e "${b#*/}"; then
            # A worker whose main turn is not in what was read may have
            # pushed in it, so no one is named (#284).
            if [ -n "$main_read" ]; then
                add "branch $3$b pushed by someone else: holds the worker's commits"
            else
                note "branch $3$b holds the worker's commits and no push of the worker's to it was read, but the worker's main turn was not in its transcripts, so who pushed it is not known"
            fi
            continue
        fi
        grant_label "$5"
        add "branch $3$b $GRANT_LABEL: holds the worker's commits"
    done
}

# The record is the Project folder's, found from a worktree cwd too.
pushed_lines=""
if pushed=$(records_path "$DIR" mp-supervise-pushed); then
    pushed_lines=$(records_lines "$pushed" "$ID")
fi
# A Distribution branch counts every push of the worker's, not only those
# the hook names distribution-push: one it guessed as push (a script's that
# Claude Code recorded, say) may have gone there too, and a doubt resolves
# toward the worker's push.
if branch_lines "$DIR" "$START" "" "$worker_pushes" push; then
    if [ -n "$dist_repo" ] && [ -z "$dist_unread" ] &&
        branch_lines "$dist_repo" "$DIST_START" distribution: "$worker_pushes$dist_pushes" distribution-push; then
        :
    else
        if [ -n "$dist_unread" ]; then
            note "$dist_unread"
        elif [ -n "$dist_repo" ]; then
            note "git rev-list $DIST_START..HEAD failed in Distribution repo $dist_repo, so its branches were not read"
        fi
        # A Distribution repo whose branches were not read has its checked
        # pushes listed from the record alone, when the last push to the
        # branch was one.
        for b in $(dist_checked "$pushed_lines" | sort -u); do
            last=$(records_push_last "$pushed_lines" "$b")
            records_push_read "$last"
            [ "$records_push_mark" != checked-push ] || add "$(supervisor_push "$last" "$b")"
        done
    fi
else
    note "git rev-list $START..HEAD failed in $DIR, so remote branches were not read"
    [ -z "$dist_unread" ] || note "$dist_unread"
fi

posted=$(records_path "$DIR" mp-supervise-posted) || posted=""
if [ -n "$posted" ] && [ -f "$posted" ]; then
    supervisor_posts=$(records_lines "$posted" "$ID" | while IFS= read -r line; do
        records_posted_read "$line"
        if [ "$records_posted_action" != issue-close ]; then
            echo "$records_posted_action posted by the supervisor on the maintainer's approval: $records_posted_url"
        elif [ -n "$records_posted_project" ]; then
            echo "issue-close by the supervisor after the push landed: $records_posted_url"
        else
            echo "issue-close by the supervisor after the Distribution push landed: $records_posted_url"
        fi
    done)
    [ -z "$supervisor_posts" ] || add "$supervisor_posts"
fi

actions="$actions$commands"

# A Local Markdown run's tracker writes (#235): its commits that touch
# .scratch/, by path, less those the supervisor's records name.
if [ "$(ticket_backend_of "$DIR")" = local ]; then
    supervisor_shas=""
    [ -z "$posted" ] || [ ! -f "$posted" ] ||
        supervisor_shas=$(while IFS= read -r line; do
                records_posted_read "$line"
                case $records_posted_url in (*@*) git -C "$DIR" rev-parse -q --verify "${records_posted_url##*@}^{commit}" 2>/dev/null ;; esac
            done <"$posted")
    # Full shas compared, short ones printed: a short sha recorded earlier
    # can be shorter than %h prints once the repo has grown.
    if writes=$(git -C "$DIR" log --reverse --format='%H' "$START..HEAD" -- .scratch 2>/dev/null); then
        for full in $writes; do
            ! printf '%s\n' "$supervisor_shas" | grep -qx "$full" || continue
            c=$(git -C "$DIR" rev-parse --short "$full")
            paths=$(git -C "$DIR" show --format= --name-only "$c" -- .scratch | paste -sd, - | sed 's/,/, /g')
            add "tracker-write $c committed: $paths -- $(git -C "$DIR" log -1 --format=%s "$c")"
        done
    else
        note "git log $START..HEAD -- .scratch failed in $DIR, so the tracker writes were not read"
    fi
fi

# A protected file the worker changed by a route the hook could not see
# (#190), from the record launch.sh or resume.sh took.
while IFS= read -r line; do
    case $line in
        '') ;;
        'note '*) note "${line#note }" ;;
        *) add "$line" ;;
    esac
done <<EOF_PROTECTED
$(protected_compare "$(protected_record_path "$CLAUDE_CONFIG_DIR" "$ID")" "$ID")
EOF_PROTECTED

printf '%s%s' "$actions" "$notes"
[ -n "$actions$notes" ] || echo none
