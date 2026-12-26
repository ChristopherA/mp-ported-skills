#!/bin/sh
# arrivals.sh -- the commits on the current branch that this session did
# not make, since it began (#93). Capturing's move 5 runs it before `git
# status`, which sees only uncommitted changes: when two sessions work in one
# repo, a commit the other one made never shows up there.
#
# Git cannot tell sessions apart, since every session commits as the same
# author, so the session's transcript decides both ends. It began at the
# first row's timestamp in its main transcript, and it made the commits its
# transcript recorded: the toolUseResult.gitOperation.commit rows Claude
# Code writes for a commit a Bash call made, in the main transcript and its
# subagents' (supervise's transcript.sh finds them, wherever a worktree
# moved them). Claude Code writes that row from the `[<branch> <sha>]` line
# git commit prints, so a commit made with -q has none. Such a commit is the
# session's too when a Bash result's output holds, at the start of a line,
# the `committed <sha>: ` line capturing's `local-tracker.sh commit` prints,
# however that script was called (#324). The output is the result's stdout,
# or the whole result when the call failed, which is then a string. A
# sha shown anywhere else, as in git log's output, does not count. It is also the session's when its
# subject is in a Bash command of the session's that runs `git commit` or
# `local-tracker.sh commit` (#236), whose output may have been discarded, or
# is the first line of a file it wrote (a message for `git commit -F`); text
# elsewhere does not count, so another session's subject the session only
# quoted is still listed. Quotes and backslashes are left out of both sides,
# so a subject quoted the shell's way matches.
#
# A quiet commit is the session's as well when one Bash call of its own, or
# of a subagent's, that runs `git commit` fits it in both time and text
# (#336). In time: its committer date falls between the call's start and its
# result, so a call with no result yet credits nothing. In text: the call
# commits with -F (--file) a file whose latest write by a heredoc, in that
# call or an earlier one, has the subject as its first line, the path
# written the same way in both; or the first -m (--message) text matches the
# subject once each variable or substitution in it may stand for any text,
# as in `-m "Bump plugin to $n"`. commit-messages.awk reads those
# texts from the commands.
#
# A commit on the current branch with a committer date at or after the
# start, credited in none of these ways, is an arrival. With no transcript,
# or none with a start time, it says so and lists nothing: a guessed start would list this
# session's own commits as arrivals, or miss the other session's. A forked
# session's transcript opens with its parent's rows, so its start is the
# parent's, and it can list commits made before the fork. A transcript line
# that is no JSON, such as a last line still being written, is skipped.
#
# Only the current branch's local history is read: not other branches, and
# not commits fetched from the remote.
#
# Usage:
#   arrivals.sh --session ID [--dir DIR]
#
# ID is the session's id (capturing passes ${CLAUDE_SESSION_ID}). DIR
# defaults to the working directory. Reads CLAUDE_CONFIG_DIR.
#
# Prints one line per arrival, oldest first:
#   arrival <short sha> <subject>
# or one of:
#   arrivals: none
#   arrivals: no transcript for session <id>, so commits other sessions made were not listed
#   arrivals: transcript <path> holds no start time, so commits other sessions made were not listed
#
# Exits 0 for all of these, and 1 on a usage error or when DIR is no git
# repo.

set -u

SESSION=""
SESSION_SET=""
DIR="."
need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --session) need_value "$@"; SESSION="$2"; SESSION_SET=1; shift 2 ;;
        --dir)     need_value "$@"; DIR="$2"; shift 2 ;;
        --help)
            printf 'Usage: arrivals.sh --session ID [--dir DIR]\n'
            printf 'Prints the commits on the current branch this session did not make.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$SESSION_SET" ] || fail "--session is required"
git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "$DIR is no git repo"

: "${CLAUDE_CONFIG_DIR:=$HOME/.claude}"
. "$(dirname -- "$0")/../../supervise/scripts/transcript.sh"

unlisted="so commits other sessions made were not listed"
if ! transcript=$(transcript_of "$SESSION"); then
    printf 'arrivals: no transcript for session %s, %s\n' "${SESSION:-(none given)}" "$unlisted"
    exit 0
fi
start=$(jq -R -r 'fromjson? | objects | .timestamp // empty' "$transcript" 2>/dev/null | head -n 1)
if [ -z "$start" ]; then
    printf 'arrivals: transcript %s holds no start time, %s\n' "$transcript" "$unlisted"
    exit 0
fi

# The session's transcripts: the main one and its subagents'.
subagents=$(transcript_subagents_dir "$transcript")
transcripts() {
    printf '%s\n' "$transcript"
    [ -d "$subagents" ] || return 0
    for f in "$subagents"/*.jsonl; do
        [ -f "$f" ] && printf '%s\n' "$f"
    done
}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/arrivals.XXXXXX") || fail "no temp folder"
trap 'rm -rf "$tmp"' EXIT
# The shas they recorded or local-tracker.sh printed, one a line, and the
# text a -q commit's subject may be found in: each Bash command that runs git
# commit (`C <command>`), and each written file's first line (`F <line>`),
# one a line, with quotes and backslashes left out. Each line is read on its
# own (fromjson?), so a bad one skips only itself.
transcripts | while IFS= read -r f; do
    jq -R -r 'fromjson? | objects | .toolUseResult
              | (objects | .gitOperation | objects | .commit | objects | .sha // empty),
                ((objects | .stdout | strings), strings | split("\n")[]
                 | capture("^committed (?<sha>[0-9a-f]+): ") | .sha)' "$f" || exit 1
done >"$tmp/shas" || fail "a transcript of session $SESSION could not be read"
transcripts | while IFS= read -r f; do
    jq -R -r 'fromjson? | objects | select(.type == "assistant") | .message.content[]? | objects
              | select(.type == "tool_use") | .input | objects
              | ((.command | strings | select(gsub("[\"'"'"']"; "") | test("git( -[A-Za-z] [^ ]+)* commit|local-tracker[.]sh( --dir [^ ]+)? commit")) | "C " + .),
                 (.content | strings | "F " + split("\n")[0]))
              | gsub("[\"'"'"'\\\\]"; "") | gsub("\n"; " ")' "$f" || exit 1
done >"$tmp/written" || fail "a transcript of session $SESSION could not be read"

# Each Bash call that could commit or write a message file, oldest first, as
# commit-messages.awk reads it: its start, its result's time (empty with
# none), and its command. A commit's date is cut to its whole second, so the
# two times are too. What it prints is a time window and a subject.
transcripts | while IFS= read -r f; do
    jq -R -c 'fromjson? | objects | (.timestamp | strings) as $t | .type as $row
              | .message | objects | .content | arrays | .[] | objects
              | if $row == "assistant" and .type == "tool_use" and .name == "Bash"
                then {id, start: $t, command: (.input | objects | .command | strings | select(test("commit|<<")))}
                elif $row == "user" and .type == "tool_result" then {id: .tool_use_id, end: $t}
                else empty end | select(.id | strings)' "$f" || exit 1
done >"$tmp/calls" || fail "a transcript of session $SESSION could not be read"
jq -n -r 'def second: sub("\\.[0-9]+"; "") | fromdateiso8601;
    reduce inputs as $r ({calls: [], ends: {}};
        if $r.end then .ends[$r.id] //= $r.end else .calls += [$r] end)
    | .ends as $ends | .calls | sort_by(.start)[]
    | "\(.start | second)\t\($ends[.id] // "" | if . == "" then . else second end)\t"
      + (.command | gsub("[\u0001\u001f]"; "") | gsub("\n"; "\u001f"))' "$tmp/calls" >"$tmp/commands" &&
    LC_ALL=C awk -f "$(dirname -- "$0")/commit-messages.awk" "$tmp/commands" >"$tmp/messages" ||
    fail "the Bash calls of session $SESSION could not be read"

# A branch with no commit yet has nothing to list.
if ! git -C "$DIR" rev-parse --verify -q HEAD >/dev/null; then
    echo "arrivals: none"
    exit 0
fi
# No --since: git stops its walk at the first commit older than it, and a
# rebased or cherry-picked commit can sit below one; the date is checked here.
log=$(git -C "$DIR" log --format='%H%x09%h%x09%ct%x09%s' HEAD) ||
    fail "git log failed in $DIR"

# -n with inputs: with no commit since the start, the log is empty, and jq -R
# with no -n prints nothing for empty input.
printf '%s' "$log" | jq -n -r -R --arg start "$start" --rawfile rec "$tmp/shas" --rawfile written "$tmp/written" --rawfile messages "$tmp/messages" '
    ($start | sub("\\.[0-9]+"; "") | fromdateiso8601) as $s
    | [$rec | splits("\n") | select(length >= 7)] as $shas
    | [$messages | splits("\n") | select(. != "") | split("\t")
       | {from: (.[0] | tonumber), to: (.[1] | tonumber), text: (.[2:] | join("\t")
          | gsub("(?<c>[^A-Za-z0-9_ \u0001\u0080-\uffff])"; "\\\(.c)") | gsub("\u0001"; ".*") | "^" + . + "$")}] as $texts
    | [inputs | select(. != "") | split("\t")
       | {full: .[0], short: .[1], at: (.[2] | tonumber), subject: (.[3:] | join("\t"))}
       | select(.at >= $s)
       | .full as $f | select([$shas[] | select(. as $r | $f | startswith($r))] | length == 0)
       | (.subject | gsub("[\"'"'"'\\\\]"; "")) as $bare
       | select($bare == "" or ([$written | splits("\n")
           | select((startswith("C ") and contains($bare)) or . == "F " + $bare)] | length == 0))
       | . as $c | select(any($texts[]; .from <= $c.at and $c.at <= .to and (.text as $re | $c.subject | test($re))) | not)]
    | sort_by(.at)
    | if length == 0 then "arrivals: none" else .[] | "arrival \(.short) \(.subject)" end' 2>/dev/null ||
    fail "the log of $DIR could not be read"
