#!/bin/sh
# record.sh -- print one supervised run's record, for a comment on its ticket.
#
# Prints a Markdown list, one field a line (with --session, see below, the
# fields marked * are left out):
# * worker                   short id and model (the job's --model flag)
# * launched                 the job's createdAt
#   turn ended               the worker transcript's last turn_duration row
#                            with no background agents pending, and how long
#                            after launch
# * reported                 --now (default: now), and how long after the
#                            turn ended: how late the supervisor saw it, and
#                            after the last approval below, when one came
#                            after the turn end
# * watch                    the first time watch.sh returned a state for
#                            the worker at or after the turn end, from its
#                            mp-supervise-watched record (#182), how long
#                            after the turn end that was, and how long
#                            after it the report came; unknown when no
#                            return was recorded then
# * approval waits           for each post.sh post or link, close.sh
#                            --approved close and push.sh push for this
#                            worker on the maintainer's approval, how long
#                            it came after the worker's last turn end before
#                            it with no background agents pending: the
#                            maintainer's answer, which waits on a human
#                            leaves out (#86). A run's loop-end review
#                            (review.md) comes after its records are
#                            posted, so a record lists none of its wait,
#                            and with no approval says so; the review's own
#                            `review:` line gives it, once for the run (#276)
#   API calls                distinct requests in the worker's transcript
#                            and its subagents'
#   tokens and cost          by model, from the worker transcript's last
#                            cost-state row, which Claude Code keeps for the
#                            whole session, subagents included; when the
#                            transcript holds none yet, the record waits up
#                            to MP_RECORD_COST_WAIT seconds (default 10) for
#                            the one `claude stop` writes a moment after the
#                            stop (#86), and for a worker (--id) also for
#                            the one that closes the last turn; a --session
#                            record does not wait for that one, since a live
#                            session's current turn has no closing row yet
#   turns                    one line per turn (#99): the launch prompt and
#                            each follow-up, opened by the first prompt after
#                            a turn end with no agents pending (a prompt
#                            that opens no API call, such as /clear, gives
#                            way to the next). Each names its prompt (a
#                            slash command by its name), its start and turn
#                            end, its calls and tokens, the worker's and its
#                            subagents' (a subagent call by its time), and
#                            its cost: the cost-state row that closes it less
#                            the last row before it; a turn no row closes
#                            reads unknown, with a note, and the next turn a
#                            row closes shows its cost as covering it too
#                            ("$0.55 for turns 1 to 2")
# * supervisor since launch  the supervisor transcript's calls and tokens
#                            after launch, and its cost-state total less the
#                            last one written before launch
# * supervisor context       the supervisor's context size, input plus
#                            cache read and written, at its last call before
#                            launch and at its last call so far, each as a
#                            percentage of the smart zone: what this run
#                            cost a looping supervisor's zone (#118)
#   peak zone                the largest context, input plus cache read and
#                            written, of any worker call, as a percentage of
#                            the smart zone (MP_SMART_ZONE_K, default 150k
#                            tokens, as the status line reads it), and the
#                            first worker call at or past 100%
#   captures and clears      capturing skill calls and prompts, /clear
#                            prompts and compactions in the worker
# * supervisor answers       prompts answer.sh wrote for the supervisor to
#                            send, `[supervisor answer to "<q>"] <answer>`,
#                            each as its question and the answer's first
#                            sentence
#   human interventions      the job timeline's blocked entries, each with
#                            its detail (*), plain prompts typed into the
#                            worker after its first (by `claude attach`),
#                            those typed mid-turn included, which join the
#                            running turn and open no new one (#275),
#                            and AskUserQuestion calls answered there, which
#                            come back as a tool_result, not a prompt. The
#                            transcript adds waits the timeline has no
#                            blocked entry for (#86): an answered
#                            AskUserQuestion, and a turn end whose last text
#                            has a `Waiting on:` line (*). A blocked entry
#                            stamped from 5 seconds before the question or
#                            turn end, up to its answer or the next prompt,
#                            is the same wait. A
#                            blocked entry whose next prompt is a supervisor
#                            answer, or the capture it sends once the work
#                            is settled (#131), is the supervisor's, not a
#                            human's, and
#                            one that follows a turn end whose last text
#                            ends on a statement, with no `Waiting on:`
#                            line, is a finished report watch.sh reads as
#                            done, not a wait (#114); nor is one the
#                            supervisor ended by a post.sh post (#144) or a
#                            push.sh push (#156) for this worker on the
#                            maintainer's approval, with no prompt to the
#                            worker between the block and it; nor is one
#                            that follows a turn end with background agents
#                            pending, when the worker ended another turn
#                            after it with no prompt between: the agents'
#                            reports restarted it (#138)
# * shared actions           actions.sh's lines, or none
#   outcome                  commits in START..HEAD, the job's PRs and
#                            issues (*), and the ticket's state from gh.
#                            When the Project names a Distribution repo
#                            (the launch's, else origin's: marker_dist,
#                            #287), each repo's count apart:
#                            the Project's, then the Distribution repo's
#                            in DIST_START..HEAD, each after its own start
#                            (#216). With no --dist-start, the Distribution
#                            part says it was not counted. It ends `, held
#                            for review` when this worker's capture wrote
#                            the ticket's close or its `live-check.sh
#                            --apply` to the findings file (#280)
#   parked                   only for a parked worker (#158): the question
#                            from the last turn end whose text has a
#                            `Parked:` line, and its local branch parked-N
#                            in DIR with its commits after START; a
#                            parked-N branch alone, left by an earlier
#                            run, adds none
# then a `note` line for each source it could not read. A field whose source
# was not read says unknown, never none or zero.
#
# The record is posted on a ticket, which can be public, so the
# maintainer's local paths in it are rewritten (#348, public-paths.sh): one
# in the Project reads relative to its root, one in the Distribution repo
# as owner/name/<path> (`[Distribution repo]/<path>` when its remote is not
# on GitHub), one in the profile as $CLAUDE_CONFIG_DIR/<path>, and any other
# in the home folder as ~/<path>. --full FILE also writes the record with
# its paths as they were read, for the supervisor alone.
#
# With --session, it records a plain interactive session instead, such as
# a hand-run /implement, the baseline a supervised run is measured against:
# the session's id and most-called model, when its transcript starts, and
# the fields above not marked *.
#
# The job's state.json and timeline.jsonl are read under $CLAUDE_CONFIG_DIR,
# and each transcript by session id in any project folder.
#
# Usage:
#   record.sh --id ID --dir DIR --start SHA --ticket N
#             [--supervisor SESSION_ID] [--now ISO-8601 UTC]
#             [--project PROJECT] [--dist-start DIST_SHA] [--full FILE]
#   record.sh --session SESSION_ID --dir DIR --start SHA --ticket N
#             [--project PROJECT] [--dist-start DIST_SHA] [--full FILE]
#
# DIR is the checkout the worker committed in (watch.sh's cwd line), START
# the commit the branch started at. The supervisor's session defaults to
# $CLAUDE_CODE_SESSION_ID, the session running this script. PROJECT is the
# Project folder, which names the Distribution repo and whose tracker holds
# the ticket; it defaults to DIR, or to DIR's main checkout when DIR is a
# linked worktree. DIST_SHA is the Distribution repo's head when the
# run started (the snapshot's `dist head` line); giving it for a Project with
# no Distribution repo is a usage error. When DIR is the Distribution repo,
# the Project's commits are counted in PROJECT.

set -u
. "$(dirname -- "$0")/tracker.sh"
. "$(dirname -- "$0")/ticket.sh"
. "$(dirname -- "$0")/worktree.sh"

ID=""
SESSION=""
DIR=""
START=""
TICKET=""
PROJECT=""
DIST_START=""
FULL=""
SUPERVISOR="${CLAUDE_CODE_SESSION_ID:-}"
NOW=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --id)         need_value "$@"; ID="$2"; shift 2 ;;
        --session)    need_value "$@"; SESSION="$2"; shift 2 ;;
        --dir)        need_value "$@"; DIR="$2"; shift 2 ;;
        --start)      need_value "$@"; START="$2"; shift 2 ;;
        --ticket)     need_value "$@"; TICKET="${2#\#}"; shift 2 ;;
        --supervisor) need_value "$@"; SUPERVISOR="$2"; shift 2 ;;
        --now)        need_value "$@"; NOW="$2"; shift 2 ;;
        --project)    need_value "$@"; PROJECT="$2"; shift 2 ;;
        --dist-start) need_value "$@"; DIST_START="$2"; shift 2 ;;
        --full)       need_value "$@"; FULL="$2"; shift 2 ;;
        --help)
            printf 'Usage: record.sh --id ID --dir DIR --start SHA --ticket N [--supervisor SESSION_ID] [--now ISO] [--project DIR] [--dist-start SHA] [--full FILE]\n'
            printf '       record.sh --session SESSION_ID --dir DIR --start SHA --ticket N [--project DIR] [--dist-start SHA] [--full FILE]\n'
            printf 'Prints the run record as a Markdown list, then note lines for sources it could not read.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$ID$SESSION" ] || fail "--id or --session is required"
[ -z "$ID" ] || [ -z "$SESSION" ] || fail "--id and --session are exclusive"
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$START" ] || fail "--start is required"
[ -n "$TICKET" ] || fail "--ticket is required"
ticket_kind "$TICKET" >/dev/null || fail "--ticket needs an issue number or a <feature-slug>#<NN> id, not '$TICKET'"
[ -d "$DIR" ] || fail "not a directory: $DIR"
[ -n "${CLAUDE_CONFIG_DIR:-}" ] || fail "CLAUDE_CONFIG_DIR is not set, so the worker's job is unknown"
# From a linked worktree, the Project is its main checkout (worktree.sh).
if [ -z "$PROJECT" ]; then
    PROJECT=$DIR
    if worktree_linked "$DIR"; then
        PROJECT=$(worktree_main "$DIR")
    fi
fi
[ -d "$PROJECT" ] || fail "not a directory: $PROJECT"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# The tracker (#235): on Local Markdown the ticket is a
# <feature-slug>#<NN> id, read from its file, and the record a comment.
backend=$(ticket_backend_of "$PROJECT")
case $backend in
    github | local) why=$(ticket_check "$backend" "$TICKET") ||
        fail "--ticket on this tracker needs $why" ;;
esac
REF=$(ticket_ref "$TICKET")
KEY=$(ticket_key "$TICKET")
# The Project's Distribution repo, when it names one (#216): the one worker
# ID's launch checked, else origin's, by marker_dist (#287), which
# actions.sh shares, so one finish.sh run reads one repo. One it names that
# distribution.sh cannot read, or that is not a repo of its own, is counted
# as unknown, not as none: a plain folder inside another repo would have
# git count that repo's commits.
. "$SCRIPT_DIR/marker.sh"
dist="" dist_unread=""
if marker_dist "$PROJECT" "$ID" "$SCRIPT_DIR/distribution.sh" 2>/dev/null; then
    dist=$marker_dist_repo
else
    dist_unread=1
fi
[ -z "$DIST_START" ] || [ -n "$dist$dist_unread" ] || fail "--dist-start given, but $PROJECT names no Distribution repo"
# Whether it is a repo of its own is own-repo.sh's, shared with launch.sh,
# push.sh and close.sh; a symlinked path to a repo's top passes, resolved.
. "$SCRIPT_DIR/own-repo.sh"
if [ -n "$dist" ]; then
    if dist_top=$(own_repo_top "$dist"); then
        dist=$dist_top
    else
        dist_unread="$dist is not a repo of its own"
    fi
fi
# The Project's commits are counted in DIR, or in PROJECT when DIR is in
# the Distribution repo.
proj_git=$DIR
[ -z "$dist" ] || [ -n "$dist_unread" ] ||
    [ "$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" != "$dist" ] || proj_git=$PROJECT
git -C "$proj_git" rev-parse -q --verify "$START^{commit}" >/dev/null || fail "not a commit in $proj_git: $START"
[ -n "$NOW" ] || NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
jq -en --arg t "$NOW" '$t | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601' >/dev/null 2>&1 ||
    fail "--now needs an ISO 8601 UTC time such as 2026-09-29T06:15:24Z, not '$NOW'"
zone_k=${MP_SMART_ZONE_K:-150}
cost_wait=${MP_RECORD_COST_WAIT:-10}
case $cost_wait in '' | *[!0-9]*) cost_wait=10 ;; esac
case $zone_k in '' | *[!0-9]* | 0) zone_k=150 ;; esac
. "$SCRIPT_DIR/park.sh"
errors=$(mktemp)
text=$(mktemp)
trap 'command rm -f "$errors" "$text"' EXIT
[ -n "$errors" ] && [ -n "$text" ] || fail "mktemp failed"

notes=""
note() { notes="${notes}- note: $1
"; }

. "$SCRIPT_DIR/transcript.sh"
. "$SCRIPT_DIR/records.sh"
. "$SCRIPT_DIR/findings-match.sh"

# Shared jq definitions: time, size and money as the record prints them, a
# transcript's API calls, one per request in the order first written
# (dedupe_calls drops the repeats and keeps every other row), transcript.sh's
# prompt_row, the turn-end tests, and watch.sh's
# `asks` (its QUESTION_JQ, kept the same): true for a text whose last
# non-blank line, less trailing markdown, ends on a question mark, and
# park.sh's park_question.
defs='
def asks: [splits("\n") | sub("[\\s`*_\")]+$"; "") | select(. != "")] | last // "" | endswith("?");
def epoch: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
def epoch_or_null: if . == null then null else try epoch catch null end;
def stamp: sub("\\.[0-9]+Z$"; "Z");
def span: (. / 60 | round) as $m
    | if . < 60 then "under a minute" elif $m < 60 then "\($m) min" else "\($m / 60 | floor) h \($m % 60) min" end;
def size: if . >= 1000000 then "\(. / 100000 | round / 10 | tostring | if test("\\.") then . else . + ".0" end)M"
    elif . >= 1000 then "\(. / 1000 | round)k" else tostring end;
def money: (. * 100 | round) as $c | "$\($c / 100 | floor).\($c % 100 | tostring | if length < 2 then "0" + . else . end)";
def is_call: .type == "assistant" and .message.usage != null;
def dedupe_calls: reduce .[] as $r ({seen: {}, list: []};
        if $r | is_call | not then .list += [$r]
        else ($r.requestId // $r.message.id // "") as $k
            | if $k != "" and .seen[$k] then . else .seen[$k] = true | .list += [$r] end end)
    | .list;
def calls: dedupe_calls | map(select(is_call));
'"$transcript_prompt_row_def"'
def turn_row: .type == "system" and .subtype == "turn_duration";
# A turn end with no background agents pending, whose reports would start
# the next turn.
def turn_end: turn_row and (.pendingBackgroundAgentCount // 0) == 0;
def context: .message.usage | (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0);
def tokens: context + (.message.usage.output_tokens // 0);
'"$park_question_def"

# --- the job ---------------------------------------------------------------
job="$CLAUDE_CONFIG_DIR/jobs/$ID/state.json"
timeline="$CLAUDE_CONFIG_DIR/jobs/$ID/timeline.jsonl"
model="unknown" launched="" sid="$SESSION" children=""
if [ -n "$SESSION" ]; then
    :
elif [ ! -f "$job" ]; then
    note "no job state for $ID under $CLAUDE_CONFIG_DIR/jobs, so the worker's model, launch, session, PRs and waits were not read"
elif ! jobrow=$(jq -r '[(.respawnFlags // [] | . as $f | (index("--model") // null) as $i
        | if $i == null then "" else $f[$i + 1] // "" end),
        (.createdAt // ""), (.sessionId // ""),
        ([.children // [] | .[] | "\(if .kind == "pr" then "PR" else .kind // "item" end) #\(.id)"] | join(", "))]
        | @tsv' "$job" 2>/dev/null); then
    note "job state $job could not be read, so the worker's model, launch, session, PRs and waits were not read"
else
    model=$(printf '%s' "$jobrow" | cut -f1)
    launched=$(printf '%s' "$jobrow" | cut -f2)
    sid=$(printf '%s' "$jobrow" | cut -f3)
    children=$(printf '%s' "$jobrow" | cut -f4)
    [ -n "$model" ] || model="default model"
    [ -n "$launched" ] || note "job state $job names no createdAt, so the launch time was not read"
    [ -n "$sid" ] || note "job state $job names no session, so the worker's transcript was not read"
fi

# read_worker: the worker transcript $wt read into $worker; on a failed
# read, $worker is left as it was.
read_worker() {
    read_out=$(jq -cs --argjson z "$zone_k" "$defs"'
        # A user row'"'"'s text: its string content, or its text blocks
        # joined, beside an image or any other block but a tool result
        # (#252); null when it holds no text but white space.
        def text: .message.content
            | (if type == "string" then .
               elif type == "array" and all(.[]; .type? != "tool_result")
               then map(select(.type? == "text") | .text // "") | join("\n")
               else null end)
            | if type == "string" and test("\\S") then . else null end;
        # The text of the last line starting `Waiting on:`, less markdown.
        def waiting: [splits("\n") | select(test("^[`* ]*Waiting on:"))] | last
            | if . == null then null else gsub("[`*]"; "") | sub("^\\s+"; "") | sub("\\s+$"; "") end;
        # A prompt as a turn line names it: a slash command by its name,
        # plain text by its first line, quoted, cut to 60 characters.
        def prompt_label: (capture("<command-name>(?<c>[^<]*)</command-name>") | .c)
            // (capture("<command-message>(?<c>[^<]*)</command-message>") | "/" + .c)
            // (split("\n") | map(select(test("\\S"))) | first // ""
                | if length > 60 then .[0:57] + "..." else . end | "\"\(.)\"");
        [.[] | objects] as $rows
        # AskUserQuestion calls answered through claude attach: the answer
        # comes back as a tool_result, the answers in the row'"'"'s
        # toolUseResult. One the supervisor answered comes back as a prompt.
        | ([$rows[] | select(.type == "assistant" and (.isSidechain // false | not)) | .timestamp as $at
            | .message.content[]? | objects | select(.type == "tool_use" and .name == "AskUserQuestion")
            | {id, at: $at, detail: (.input.questions // [] | first // {} | .header // .question // "")}]) as $calls_q
        | ([$rows[] | select(.type == "user" and (.isSidechain // false | not)) | . as $r
            | .message.content | arrays | .[] | objects
            | select(.type == "tool_result" and (.is_error // false | not)
                     and ($r.toolUseResult.answers? != null
                          or (.content | if type == "string" then . else tostring end
                              | startswith("Your questions have been answered"))))
            | {id: .tool_use_id, at: $r.timestamp}]) as $replies
        | ($rows | calls) as $calls
        | ($calls | map(context * 100 / ($z * 1000) | floor)) as $pct
        | {calls: ($pct | length),
           peak: ($pct | max),
           crossed: ([range($pct | length) | select($pct[.] >= 100)] | first | if . == null then null else . + 1 end),
           started: ([$rows[] | .timestamp // empty] | first),
           model: ($calls | group_by(.message.model // "unknown") | max_by(length) | if . == null then null else .[0].message.model // "unknown" end),
           turnEnd: ([$rows[] | select(turn_end) | .timestamp // empty] | last),
           captures: ([$rows[] | select(.type == "assistant") | .message.content[]? | objects
                        | select(.type == "tool_use" and .name == "Skill"
                                 and (.input.skill // "" | test("(^|:)capturing$")))] | length)
                     + ([$rows[] | select(.type == "user") | text // empty
                        | select(test("<command-name>/([^<]*:)?capturing</command-name>"))] | length),
           # Whether the worker pushed itself, as under a push grant: its
           # work had landed before any zone capture (zone-capture.md).
           pushedSelf: ([$rows[] | select(.type == "user") | .toolUseResult | objects
                         | .gitOperation | objects | .push | objects] | length > 0),
           clears: ([$rows[] | select(.type == "user") | text // empty
                     | select(test("<command-name>/clear</command-name>"))] | length),
           compacts: ([$rows[] | select(.type == "system" and .subtype == "compact_boundary")] | length),
           # The first prompt is the launch prompt, a slash command or plain text.
           typed: ([$rows[] | select(prompt_row) | text // empty] | .[1:]
                   | map(select(test("^\\s*[<\\[]") | not)) | length)
                  # A prompt typed through claude attach mid-turn writes no
                  # user row, only a queued_command attachment; an agent'"'"'s
                  # report absorbed mid-turn has another origin (#275).
                  # prompts, asked, marks and turns read user rows only: a
                  # prompt absorbed mid-turn answers no turn end'"'"'s wait and
                  # joins the running turn.
                  + ([$rows[] | select(.type == "attachment") | .attachment | objects
                      | select(.type == "queued_command" and .origin.kind? == "human")
                      | .prompt | select(type != "string" or (test("^\\s*[<\\[]") | not))] | length),
           # Prompts that answer a wait, typed or the supervisor'"'"'s, by time:
           # its answers and its capture follow-up, which resume.sh sends (#131).
           # The transcript does not say who sent a prompt, so a capture the
           # maintainer types through claude attach reads as the supervisor'"'"'s.
           prompts: ([$rows[] | select(prompt_row)
                      | {at: (.timestamp // null), text: (text // null)} | select(.text != null)] | .[1:]
                     | map(select(.at != null)
                           | .sup = (.text | test("^\\[supervisor answer to |<command-name>/([^<]*:)?capturing</command-name>"))
                           # A zone capture names the continuation, in the prompt
                           # zone-capture.md'"'"'s step 2 sends; tests/supervise-record.test.sh
                           # reads that prompt from the skill text.
                           | .zone = (.sup and (.text | test("<command-args>next: a fresh worker continues #")))
                           | select(.sup or (.text | test("^\\s*[<\\[]") | not))
                           | {at, sup, zone})),
           # Every prompt after the first, slash commands included, by time;
           # a background agent'"'"'s report is no prompt. Each row'"'"'s own origin
           # says so, since a typed prompt can share an agent report'"'"'s
           # timestamp (#315).
           asked: ([$rows[] | select(prompt_row)
                   | select(text != null) | .timestamp // empty] | .[1:]),
           # Prompts and turn ends by time; a turn end is unasked when its
           # last text ends on a statement with no Waiting on: line, the
           # line watch.sh reads (#114), and pending when background agents
           # were still running, whose reports start the next turn (#138).
           marks: (reduce $rows[] as $r ({text: "", list: []};
               if $r.type == "assistant" and ($r.isSidechain // false | not) then
                   ([$r.message.content[]? | objects | select(.type == "text") | .text // empty] | last) as $t
                   | if $t == null then . else .text = $t end
               elif ($r.timestamp // null) == null then .
               elif $r | prompt_row then
                   .list += [{at: $r.timestamp, end: false, pending: false, unasked: false}]
               elif $r | turn_row then
                   ($r | turn_end | not) as $pending
                   | .list += [{at: $r.timestamp, end: true, pending: $pending,
                                waiting: (if $pending then null else .text | waiting end),
                                parked: (if $pending then null else .text | park_question end),
                                unasked: ($pending | not) and .text != "" and (.text | asks | not)
                                         and (.text | waiting) == null}]
               else . end) | .list),
           answers: [$rows[] | select(prompt_row) | text // empty
                     | capture("^\\[supervisor answer to \"(?<q>.*)\"\\] (?<a>[^.!?]*[.!?]?)")],
           # Turns in file order (#99): a turn opens at the first prompt
           # after the last turn end with no agents pending, and holds the
           # calls and cost-state rows up to the next such prompt. A turn
           # with no calls yet gives way to the next prompt, so a /clear or
           # /plugin before a prompt opens no turn of its own.
           turns: (reduce ($rows | dedupe_calls)[] as $r ({closed: true, list: []};
               (.list | length - 1) as $n
               | ($r | text) as $t
               | if ($r | prompt_row) and $t != null then
                   {at: ($r.timestamp // null), prompt: ($t | prompt_label), end: null, calls: 0, tokens: 0, cost: null} as $new
                   | if $n >= 0 and .list[$n].calls == 0 and (.closed | not) then .list[$n] = $new
                     elif .closed then .list += [$new] | .closed = false
                     else . end
                 elif $n < 0 then .
                 elif $r | is_call then
                   .list[$n].calls += 1 | .list[$n].tokens += ($r | tokens)
                 elif $r | turn_end then
                   .list[$n].end = ($r.timestamp // null) | .closed = true
                 elif $r.type == "cost-state" then
                   # A prompt that opened no work since does not take the row
                   # claude stop writes: the turn before it does.
                   (if .list[$n].calls == 0 and $n > 0 then $n - 1 else $n end) as $i
                   | .list[$i].cost = ($r.totalCostUSD // 0)
                 else . end) | .list | map(select(.calls > 0))),
           usage: ([$rows[] | select(.type == "cost-state")] | last
                   | if . == null then null
                     else {total: (.totalCostUSD // 0),
                           models: [.modelUsage // {} | to_entries[]
                                    | {model: .key, cost: (.value.costUSD // 0),
                                       tokens: ([.value | .inputTokens, .outputTokens, .cacheReadInputTokens,
                                                 .cacheCreationInputTokens] | map(. // 0) | add)}]} end),
           questions: [$calls_q[] as $q | ([$replies[] | select(.id == $q.id and .at != null)] | first) as $r
                       | select($r != null and $q.at != null) | {asked: $q.at, at: $r.at, detail: $q.detail}]}' \
        "$wt" 2>/dev/null) || return 1
    worker=$read_out
}

# --- the worker's transcript -----------------------------------------------
worker='{}'
if [ -n "$sid" ]; then
    if ! wt=$(transcript_of "$sid"); then
        note "no transcript for session $sid under $CLAUDE_CONFIG_DIR/projects, so its calls, cost, zone, captures and typed messages were not read"
    elif ! read_worker; then
        note "transcript $wt could not be read, so its calls, cost, zone, captures and typed messages were not read"
        worker='{}'
    else
        # claude stop writes the cost-state row a moment after the stop, and
        # that row closes a worker's last turn. A --session record is of a
        # session that may still be live, whose current turn has no closing
        # row yet, so it waits only for a first row.
        waited=0
        while [ "$(printf '%s' "$worker" | jq -r --arg session "$SESSION" '.usage == null
                or ($session == "" and ((.turns // []) | length > 0 and (last.cost == null)))')" = true ] &&
            [ "$waited" -lt "$cost_wait" ]; do
            sleep 1
            waited=$((waited + 1))
            read_worker || break
        done
        if [ "$(printf '%s' "$worker" | jq -r '.usage == null')" = true ]; then
            if [ "$cost_wait" -gt 0 ]; then
                note "the transcript holds no cost-state row after $cost_wait s waiting for the one claude stop writes, so its tokens and cost were not read"
            else
                note "the transcript holds no cost-state row, so its tokens and cost were not read"
            fi
        fi
        [ "$(printf '%s' "$worker" | jq -r '.turnEnd == null')" = false ] ||
            note "the transcript holds no turn end, so its turn had not ended when this was recorded"
        # A turn's cost is its closing cost-state row less the one closing
        # the turn before it, so it needs both. One note names every turn
        # with no closing row, and every turn whose cost is unknown for it.
        turn_note=$(printf '%s' "$worker" | jq -r '.turns // [] | . as $t
            | def names: if length == 1 then "turn \(.[0])"
                         else "turns " + (.[:-1] | map(tostring) | join(", ")) + " and \(last)" end;
            [range(length) | select($t[.].cost == null) | . + 1] as $open
            | [range(length) as $i | select($t[$i].cost != null and $i > 0 and $t[$i - 1].cost == null)
               | (([range($i) | select($t[.].cost != null)] | last) // -1) as $j
               | "turn \($i + 1)'"'"'s cost covers turns \($j + 2) to \($i + 1)"] as $cover
            | select($open | length > 0)
            | "no cost-state row closes \($open | names), so "
              + (if ($open | length) == 1 then "its cost was" else "their costs were" end) + " not read"
              + ($cover | map("; " + .) | add // "")')
        [ -z "$turn_note" ] || note "$turn_note"
    fi
fi

# Subagents' calls, only when the worker's own transcript was read, and each
# call's time and tokens, which put it in a turn; null when unread.
subcalls=""
subs_json=null
if [ "$(printf '%s' "$worker" | jq -r '.calls != null')" = true ]; then
    subcalls=0
    subs_json='[]'
    for t in "$(transcript_subagents_dir "$wt")"/*.jsonl; do
        [ -f "$t" ] || continue
        if s=$(jq -cs "$defs"'[.[] | objects] | calls
                | map({at: (.timestamp // null | epoch_or_null), tokens: tokens})' \
                "$t" 2>/dev/null); then
            subs_json=$(jq -cn --argjson a "$subs_json" --argjson b "$s" '$a + $b')
            subcalls=$((subcalls + $(printf '%s' "$s" | jq length)))
        else
            note "subagent transcript $t could not be read, so its calls were not counted"
            subcalls=""
            subs_json=null
            break
        fi
    done
fi

# --- the supervisor's share ------------------------------------------------
supervisor=""
sup_context=""
if [ -n "$SESSION" ]; then
    :
elif [ -z "$SUPERVISOR" ]; then
    note "no supervisor session id (--supervisor or CLAUDE_CODE_SESSION_ID), so its share was not read"
elif [ -z "$launched" ]; then
    note "the launch time is unknown, so the supervisor's share was not read"
elif ! st=$(transcript_of "$SUPERVISOR"); then
    note "no transcript for supervisor session $SUPERVISOR under $CLAUDE_CONFIG_DIR/projects, so its share was not read"
elif ! sup_row=$(jq -rs --arg l "$launched" --argjson z "$zone_k" "$defs"'
        ($l | epoch) as $launch
        | [.[] | objects] as $rows
        | ($rows | calls | map(select((.timestamp // "") != "" and (.timestamp | epoch) >= $launch))) as $after
        # Each cost-state row is taken as written at the last timestamp before it.
        | (reduce $rows[] as $r ({at: null, before: 0, last: null};
            if $r.timestamp then .at = ($r.timestamp | epoch) else . end
            | if $r.type == "cost-state" then
                .last = ($r.totalCostUSD // 0)
                | if .at == null or .at < $launch then .before = ($r.totalCostUSD // 0) else . end
              else . end)) as $cost
        | ($rows | calls) as $all
        # The first reading in the field says what the percentage is of.
        | def reading($of): "\(context | size) (\(context * 100 / ($z * 1000) | floor)%\($of))";
          ([$all[] | select((.timestamp // "") != "" and (.timestamp | epoch) < $launch)] | last) as $before
        | [("\($after | length) API calls, \($after | map(tokens) | add // 0 | size) tokens"
            + (if $cost.last == null then ", cost unknown" else ", \($cost.last - $cost.before | money)" end)),
           (if ($all | length) == 0 then ""
            else (if $before == null then "unknown at launch" else ($before | reading(" of zone")) + " at launch" end)
                 + ", " + ($all | last | reading(if $before == null then " of zone" else "" end)) + " at report" end)]
        | @tsv' \
        "$st" 2>/dev/null); then
    note "supervisor transcript $st could not be read, so its share was not read"
else
    supervisor=$(printf '%s' "$sup_row" | cut -f1)
    sup_context=$(printf '%s' "$sup_row" | cut -f2)
fi

# --- waits on a human ------------------------------------------------------
# The times post.sh posted, close.sh closed and push.sh pushed for this
# worker, one a line with its kind after it, from the checkout's records:
# `post` for an issue-comment or issue-create, `link` for post.sh's
# sub-issue, `close` for a close the maintainer approved (close.sh
# --approved), `granted-close` for one under the issue-close grant, `push`,
# or `checked-push` for a push under the checked-push grant with no
# question (#188). Each clears the wait before it as the supervisor's; a
# granted close asked nobody, so it is left out of approval waits and of
# the last approval the report counts from (#276). With none, or
# none readable, every wait they would clear stays a human's. A push.sh line
# from before it wrote a time has none, and is skipped. post.sh and push.sh
# write them with --dir the Project folder, so they are read in PROJECT
# (records.sh), as the watch record below is (#211).
approvals=""
posted=$(records_path "$PROJECT" mp-supervise-posted) || posted=""
pushed=$(records_path "$PROJECT" mp-supervise-pushed) || pushed=""
# push_approvals: `<time> push` or `<time> checked-push` for each of the
# worker's push.sh lines.
push_approvals() {
    records_lines "$pushed" "$ID" | while IFS= read -r line; do
        records_push_read "$line"
        printf '%s %s\n' "$records_push_time" "${records_push_mark:-push}"
    done
}
if [ -n "$ID" ]; then
    approvals=$({
        records_lines "$posted" "$ID" | while IFS= read -r line; do
            records_posted_read "$line"
            case $records_posted_action in
                (sub-issue) kind=link ;;
                (issue-close) kind=granted-close; [ -z "$records_posted_approved" ] || kind=close ;;
                (*) kind=post ;;
            esac
            printf '%s %s\n' "$records_posted_time" "$kind"
        done
        push_approvals
    # granted-close is kept for the waits it clears; only the approval
    # waits field and the reported line leave it out.
    } | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z (post|link|close|granted-close|push|checked-push)$')
fi
approvals_json=$(jq -cn --arg t "$approvals" '[$t | splits("\n") | select(. != "") | split(" ") | {at: .[0], kind: .[1]}]')
# The times watch.sh returned a state for this worker, `ID <time> <state>`
# in mp-supervise-watched (#182). watch.sh writes it with --dir the Project
# folder, so it is read in PROJECT, not in DIR, which may be a linked
# worktree with a git folder of its own. A line with no time it can read is
# skipped.
watches=""
watched=$(records_path "$PROJECT" mp-supervise-watched) || watched=""
if [ -n "$ID" ] && [ -n "$watched" ] && [ -f "$watched" ]; then
    watches=$(records_lines "$watched" "$ID" | while IFS= read -r line; do
            records_watched_read "$line"
            printf '%s %s\n' "$records_watched_time" "$records_watched_state"
        done |
        grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ')
fi
watches_json=$(jq -cn --arg t "$watches" '[$t | splits("\n") | select(. != "") | capture("^(?<at>[^ ]+) (?<state>.*)$")]')
waits=""
if [ -n "$SESSION" ]; then
    :
elif [ ! -f "$timeline" ]; then
    [ ! -f "$job" ] || note "no timeline for $ID under $CLAUDE_CONFIG_DIR/jobs, so its waits on a human were not read"
    waits="unknown"
elif ! waits=$(jq -rs --argjson p "$(printf '%s' "$worker" | jq -c '.prompts // []')" \
        --argjson m "$(printf '%s' "$worker" | jq -c '.marks // []')" \
        --argjson a "$(printf '%s' "$worker" | jq -c '.asked // []')" \
        --argjson q "$(printf '%s' "$worker" | jq -c '.questions // []')" \
        --argjson ps "$(printf '%s' "$worker" | jq -c '.pushedSelf // false')" \
        --argjson approvals "$(printf '%s' "$approvals_json" | jq -c 'map(.at)')" "$defs"'
        # A wait is the supervisor'"'"'s when the first prompt after it is its answer.
        # It is no wait when the worker'"'"'s last prompt or turn end before it is
        # an unasked turn end: a finished report watch.sh reads as done.
        # It is no wait when that last mark is a turn end with background
        # agents pending and the worker went on to end another turn with no
        # prompt, typed or the supervisor'"'"'s, before it: the agents'"'"' reports
        # restarted it.
        # It is the supervisor'"'"'s too when post.sh posted or push.sh pushed
        # for the worker at or after it, with no prompt to the worker in
        # between.
        # It is the supervisor'"'"'s too when it waits on a git push, the
        # last prompt before it is a zone capture, none follows, and the
        # worker made no push of its own: the supervisor finishes that
        # worker and leaves the push to the continuation, asking nobody
        # (#131). A worker that pushed had landed its work, so its zone
        # capture'"'"'s push goes to the loop-end review, which asks.
        # The transcript adds two waits the timeline may hold no blocked
        # entry for (#86), each counted once when one is stamped from 5
        # seconds before it: a turn end with a Waiting on: line, up to the
        # next prompt, which goes through the same rules; and an
        # AskUserQuestion answered through claude attach, up to the answer,
        # which is a human'"'"'s.
        [.[] | objects | select(.state == "blocked") | {at: (.at // ""), detail: (.detail // "")}] as $blocks
        | [$blocks[] | select(.at != "") | .at | epoch] as $bt
        | [$m[] | select(.end and (.waiting // null) != null) | (.at | epoch) as $e
           | ([$a[] | epoch | select(. > $e)] | min) as $next
           | select([$bt[] | select(. >= $e - 5 and ($next == null or . < $next))] | length == 0)
           | {at, detail: .waiting}] as $waiting
        | [$q[] | (.asked | epoch) as $s | (.at | epoch) as $r
           | select([$bt[] | select(. >= $s - 5 and . <= $r)] | length == 0)
           | {at: .asked, detail: "AskUserQuestion: \(.detail)"}] as $questions
        | [($blocks + $waiting)[]
         | .at as $b
         | select($b == "" or ([$p[] | select((.at | epoch) > ($b | epoch))] | min_by(.at | epoch) | .sup // false | not))
         | select($b == "" or (($b | epoch) as $be
             | ([$m[] | select((.at | epoch) <= $be)] | max_by(.at | epoch) // {}) as $last
             | ([$m[] | select(.end and (.at | epoch) > $be) | .at | epoch] | min) as $on
             | ([$a[] | epoch | select(. > $be)] | min) as $asked
             | ($last.unasked // false) or (($last.pending // false) and $on != null and ($asked == null or $asked > $on))
             | not))
         | select($b == "" or (($b | epoch) as $be
             | [$approvals[] | epoch | select(. >= $be) | . as $pe
                | select([$a[] | epoch | select(. > $be and . <= $pe)] | length == 0)] | length == 0))
         | select($b == "" or (($b | epoch) as $be
             | ($ps | not) and (.detail | test("^git push")) and ([$a[] | epoch | select(. > $be)] | length == 0)
               and ([$p[] | select((.at | epoch) <= $be)] | max_by(.at | epoch) | .zone // false)
             | not))]
        | (. + $questions | sort_by(.at) | map(.detail)) as $w
        | if ($w | length) == 0 then ""
          else "\($w | length) wait\(if ($w | length) > 1 then "s" else "" end) on a human"
               + (($w | map(select(. != "")) | join("; ")) as $d | if $d == "" then "" else " (\($d))" end) end' \
        "$timeline" 2>/dev/null); then
    note "timeline $timeline could not be read, so its waits on a human were not read"
    waits="unknown"
fi

# --- shared actions and outcome --------------------------------------------
actions=""
if [ -n "$SESSION" ]; then
    :
elif ! actions=$(sh "$SCRIPT_DIR/actions.sh" --id "$ID" --dir "$DIR" --start "$START" ${DIST_START:+--dist-start "$DIST_START"} </dev/null 2>"$errors"); then
    note "actions.sh failed, so the shared actions were not read: $(head -n 1 "$errors")"
    actions="unknown"
fi
shared_notes=$(printf '%s\n' "$actions" | sed -n 's/^note //p')
actions=$(printf '%s\n' "$actions" | grep -v '^note ' | grep -v '^$')
if [ -n "$shared_notes" ]; then
    oldIFS=$IFS; IFS='
'
    for n in $shared_notes; do note "$n"; done
    IFS=$oldIFS
fi

short=$(git -C "$proj_git" rev-parse --short "$START")
count=$(git -C "$proj_git" rev-list --count "$START..HEAD" 2>/dev/null) || {
    note "git rev-list $START..HEAD failed in $proj_git, so the commits were not counted"
    count=""
}
# The Distribution repo's count for the outcome: none (no such repo),
# uncounted (no --dist-start), unknown, or counted, with dist_count after
# dist_short.
dist_outcome=none dist_count="" dist_short=""
if [ "$dist_unread" = 1 ]; then
    note "distribution.sh failed in $PROJECT, so the Distribution repo's commits were not counted"
    dist_outcome=unknown
elif [ -n "$dist_unread" ]; then
    note "$dist_unread, so the Distribution repo's commits were not counted"
    dist_outcome=unknown
elif [ -z "$dist" ]; then
    :
elif [ -z "$DIST_START" ]; then
    note "no --dist-start, so the commits in Distribution repo $dist were not counted"
    dist_outcome=uncounted
elif dist_sha=$(git -C "$dist" rev-parse -q --verify "$DIST_START^{commit}" 2>/dev/null) &&
    dist_count=$(git -C "$dist" rev-list --count "$dist_sha..HEAD" 2>/dev/null); then
    dist_short=$(git -C "$dist" rev-parse --short "$dist_sha")
    dist_outcome=counted
else
    note "git rev-list $DIST_START..HEAD failed in Distribution repo $dist, so its commits were not counted"
    dist_outcome=unknown
fi
# The ticket is read from the Project's tracker, which DIR may not be. On
# Local Markdown it is closed when its file has a Closed: line (#235), as
# state.sh reads it, and the state is named as gh names it.
if [ "$backend" = local ]; then
    ptop=$(git -C "$PROJECT" rev-parse --show-toplevel 2>/dev/null)
    if tpath=$(ticket_file "$ptop" "$TICKET") && [ -r "$ptop/$tpath" ]; then
        if [ -n "$(ticket_header "$ptop/$tpath" Closed)" ]; then state=CLOSED; else state=OPEN; fi
        ticket="ticket $REF $state"
    else
        note "$tpath, so the ticket's state was not read"
        ticket="ticket $REF state unknown"
    fi
elif state=$(cd "$PROJECT" && gh issue view "$TICKET" --json state --jq .state </dev/null 2>/dev/null) && [ -n "$state" ]; then
    ticket="ticket #$TICKET $state"
else
    note "gh issue view $TICKET failed, so the ticket's state was not read"
    ticket="ticket #$TICKET state unknown"
fi
# A worker whose capture wrote its ticket's close, or its live check, to the
# findings file finished the ticket, and the close waits for the loop-end
# review (#279). The outcome says `held for review`, which run-start.sh
# reads to tell a finished run's unpushed commits from one to continue
# (#280). Only this worker's lines count, and only a command naming this
# ticket, read as review.sh reads them (findings-match.sh).
if [ -z "$SESSION" ] && findings=$(records_path "$PROJECT" mp-capture-findings) && [ -f "$findings" ]; then
    if held=$(jq -rs --arg id "$ID" --arg n "$TICKET" "$findings_defs"'
        any(.[]; findings_of_worker($id) and .kind == "job"
              and (findings_close_of == $n or findings_live_check_of == $n))' "$findings" 2>/dev/null); then
        [ "$held" = true ] && ticket="$ticket, held for review"
    else
        note "the findings file $findings could not be read, so whether the ticket's close is held for review was not read"
    fi
fi

# A parked worker's work, on its local branch parked-N (#158), or
# parked-<feature-slug>-<NN> on Local Markdown (ticket_key).
parked_branch=""
if git -C "$proj_git" rev-parse -q --verify "refs/heads/parked-$KEY" >/dev/null 2>&1; then
    parked_branch="parked-$KEY"
    parked_count=$(git -C "$proj_git" rev-list --count "$START..$parked_branch" 2>/dev/null) || parked_count=""
    parked_branch="$parked_branch, $(if [ -z "$parked_count" ]; then echo "commits unknown"
        elif [ "$parked_count" = 1 ]; then echo "1 commit after $short"
        else echo "$parked_count commits after $short"; fi)"
fi

# --- print -----------------------------------------------------------------
{
jq -rn --arg id "$ID" --arg session "$SESSION" --arg model "$model" --arg launched "$launched" --arg now "$NOW" \
    --argjson w "$worker" --arg sub "$subcalls" --argjson subs "$subs_json" --arg sup "$supervisor" --arg supctx "$sup_context" --arg waits "$waits" \
    --arg actions "$actions" --arg short "$short" --arg count "$count" --arg children "$children" \
    --arg ticket "$ticket" --arg n "$TICKET" --arg ref "$REF" --arg key "$KEY" --arg local "$( [ "$backend" = local ] && echo 1)" --argjson ap "$approvals_json" --argjson wr "$watches_json" --arg pb "$parked_branch" \
    --arg dist "$dist_outcome" --arg dcount "$dist_count" --arg dshort "$dist_short" "$defs"'
    def plural($k; $word): "\($k) \($word)\(if $k == 1 then "" else "s" end)";
    def after($k; $s): if $k == "" then "commits unknown"
                       elif $k == "0" then "no commits after \($s)"
                       else "\(plural($k | tonumber; "commit")) after \($s)" end;
    ($session != "") as $hand
    | (if $hand then "session" else "worker" end) as $who
    | (if $hand then $w.started // "" else $launched end) as $launched
    | ($launched | if . == "" then null else epoch end) as $l
    | ($w.turnEnd | if . == null then null else epoch end) as $e
    # Each approval with the worker'"'"'s last turn end before it, with no
    # agents pending.
    | [$ap[] | (.at | epoch) as $pe
       | ([$w.marks // [] | .[] | select(.end and (.pending | not)) | .at | epoch | select(. <= $pe)] | max) as $te
       | . + {epoch: $pe, span: (if $te == null then null else $pe - $te end)}]
      # A close under the grant asked nobody (#276).
      | map(select(.kind != "granted-close")) | sort_by(.epoch) as $ap
    | ($ap | last) as $lastap
    # The first watch return at or after the last turn end.
    | (if $e == null then null
       else [$wr[] | . + {epoch: (.at | epoch)} | select(.epoch >= $e)] | sort_by(.epoch) | first end) as $wret
    # On Local Markdown the heading is the bold first line of a comment,
    # dated (#235), the form local_run_record in park.sh reads.
    | (if $hand then "Hand run of \($ref)" else "Supervised run of \($ref)" end) as $title
    | (if $local == "" then "## \($title)" else "**\($now | .[0:10]).** **\($title).**" end),
      "",
      (if $hand then "- session: \($session), \($w.model // "unknown")",
                     "- started: \(if $launched == "" then "unknown" else $launched | stamp end)"
       else "- worker: \($id), \($model)",
            "- launched: \(if $launched == "" then "unknown" else $launched | stamp end)" end),
      "- turn ended: \(if $e == null then "unknown"
                       else ($w.turnEnd | stamp) + (if $l == null then ""
                            else ", \($e - $l | span) after \(if $hand then "the start" else "launch" end)" end) end)",
      (select($hand | not)
       | "- reported: \($now | stamp)\(if $e == null then "" else ", \(($now | epoch) - $e | span) after the turn ended" end)"
         + (if $e == null or $lastap == null or $lastap.epoch < $e then ""
            else ", \(($now | epoch) - $lastap.epoch | span) after the last approval" end)),
      (select($hand | not)
       | "- watch: \(if $wret == null then "unknown, no watch return recorded at or after the turn ended"
                     else "returned \($wret.epoch - $e | span) after the turn ended, at \($wret.at) (\($wret.state)); reported \(($now | epoch) - $wret.epoch | span) after the watch returned" end)"),
      (select($hand | not)
       | "- approval waits: \(if $w.calls == null then "unknown"
                              # The record is posted before the review (#279),
                              # so say where its wait is (#276).
                              elif ($ap | length) == 0 then "none in this record; the review at the run'"'"'s end gives its own wait on its review: line"
                              else [$ap[] | "\(if .span == null then "unknown time" else .span | span end) before the \(if .kind == "checked-push" then "checked push" else "\(.kind) on approval" end) at \(.at)"]
                                   | join("; ") end)"),
      "- API calls: \(if $w.calls == null then "unknown"
                     elif $sub == "" then "\($w.calls) by the \($who), its subagents unknown"
                     else "\($w.calls + ($sub | tonumber)), \($w.calls) by the \($who) and \($sub) by its subagents" end)",
      "- tokens and cost: \(if $w.usage == null then "unknown"
                            else ([$w.usage.models | sort_by(.model)[] | "\(.model) \(.tokens | size) tokens \(.cost | money)"]
                                  + ["\($w.usage.total | money) in all"]) | join("; ") end)",
      # Each turn with its own calls, tokens, times and cost (#99). A
      # subagent call is in the turn whose start is the last at or before it.
      (($w.turns // null) as $t
       | if $t == null then "- turns: unknown"
         else ($t | map(.at | epoch_or_null)) as $s
         | ($t | length) as $k
         | (if $subs == null or ($s | any(. == null)) or ($subs | any(.at == null)) then null
            else [range($k) as $i | [$subs[] | select(($i == 0 or .at >= $s[$i]) and ($i == $k - 1 or .at < $s[$i + 1]))]] end) as $by
         | "- turns:\(if $k == 0 then " none" else "" end)",
           (range($k) as $i | $t[$i] as $u
            | "  - turn \($i + 1), \($u.prompt): "
              + (if $s[$i] == null then "start unknown" else $u.at | stamp end)
              + (if $u.end == null then ", not ended"
                 else ($u.end | epoch_or_null) as $ue
                      | if $ue == null then ", end unknown"
                        else " to \($u.end | stamp)" + (if $s[$i] == null then "" else " (\($ue - $s[$i] | span))" end) end end)
              + (if $by == null then ", \(plural($u.calls; "API call")) by the \($who), its subagents unknown, \($u.tokens | size) tokens by the \($who)"
                 else ($by[$i] | length) as $n
                      | ", \(plural($u.calls + $n; "API call")), \($u.calls) by the \($who) and \($n) by its subagents, \($u.tokens + ($by[$i] | map(.tokens) | add // 0) | size) tokens" end)
              + (if $u.cost == null then ", cost unknown"
                 else (([range($i) | select($t[.].cost != null)] | last) // -1) as $j
                      | ", \($u.cost - (if $j < 0 then 0 else $t[$j].cost end) | money)"
                        + (if $j == $i - 1 then "" else " for turns \($j + 2) to \($i + 1)" end) end))
         end),
      (select($hand | not) | "- supervisor since launch: \(if $sup == "" then "unknown" else $sup end)"),
      (select($hand | not) | "- supervisor context: \(if $supctx == "" then "unknown" else $supctx end)"),
      "- peak zone: \(if $w.calls == null then "unknown"
                     elif $w.calls == 0 then "none: no API calls"
                     else "\($w.peak)%" + (if $w.crossed == null then "" else ", past 100% from \($who) call \($w.crossed)" end) end)",
      "- captures and clears: \(if $w.calls == null then "unknown"
                               else [(select($w.captures > 0) | plural($w.captures; "capture")),
                                     (select($w.clears > 0) | plural($w.clears; "clear")),
                                     (select($w.compacts > 0) | plural($w.compacts; "compact"))]
                                    | if length == 0 then "none" else join(", ") end end)",
      (select($hand | not)
       | "- supervisor answers: \(if $w.calls == null then "unknown"
                                 elif ($w.answers | length) == 0 then "none"
                                 else plural($w.answers | length; "answer") + ": "
                                      + ([$w.answers[] | "\(.q) -> \(.a)"] | join("; ")) end)"),
      "- human interventions: \([(select($waits != "") | if $waits == "unknown" then "unknown waits" else $waits end),
                                 (if $w.calls == null then "unknown typed messages"
                                  elif $w.typed > 0 then "\(plural($w.typed; "message")) typed into the \($who)"
                                  else empty end),
                                 (select(($w.questions // []) | length > 0)
                                  | "\(plural($w.questions | length; "question")) answered in the \($who)")]
                                | if length == 0 then "none" else join(", ") end)",
      (select($hand | not)
       | if $actions == "" or $actions == "none" then "- shared actions: none"
         elif $actions == "unknown" then "- shared actions: unknown"
         else "- shared actions:", ($actions | split("\n")[] | "  - \(.)") end),
      "- outcome: \([after($count; $short) + (if $dist == "none" then "" else " in the Project repo" end),
                     (if $dist == "none" then empty
                      elif $dist == "uncounted" then "Distribution repo commits not counted (no --dist-start)"
                      elif $dist == "unknown" then "commits unknown in the Distribution repo"
                      else "\(after($dcount; $dshort)) in the Distribution repo" end),
                     (select($children != "") | $children), $ticket] | join(", "))",
      ([$w.marks // [] | .[] | select(.end and (.parked // null) != null) | .parked] | last) as $pq
      | select($pq != null)
      | "- parked: \"\($pq)\", \(if $pb == "" then "no branch parked-\($key)" else "work on branch \($pb)" end)"'
printf '%s' "$notes"
} >"$text"
if [ -n "$FULL" ]; then
    command cp "$text" "$FULL" || fail "the full record could not be written to $FULL"
fi
. "$SCRIPT_DIR/github.sh"
. "$SCRIPT_DIR/public-paths.sh"
roots=$(public_paths_repo . "$PROJECT"
    public_paths_repo . "$proj_git"
    [ -z "$dist" ] || [ -n "$dist_unread" ] ||
        public_paths_repo "$(github_repo_slug "$dist" || echo '[Distribution repo]')" "$dist")
public_paths "$roots" <"$text" || fail "the record's local paths could not be rewritten, so it is not printed"
