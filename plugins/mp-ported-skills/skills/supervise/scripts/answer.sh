#!/bin/sh
# answer.sh -- whether a blocked worker's question is one the supervisor's
# policy already decides, and the answer to send it (#90).
#
# Reads the worker's last message from its transcript, found by the job's
# sessionId in any project folder as last-message.sh finds it. The question
# is, in this order:
#   - a pending AskUserQuestion call in that message, when it asks exactly
#     one question; when the transcript holds none, or its call is answered
#     (a user row holds a tool_result for the call's id, #310), the one the
#     job's state.json holds under block.questions while its needs is
#     `answer: `, since Claude Code writes the call to the transcript only
#     once it is answered (#294). An answered call with no question waiting
#     in state.json is not routine, and the answered call is not judged;
#   - a last line `Waiting on: <command>`, as launch.sh tells a worker to end
#     on a shared action it believes no grant covers;
#   - the last sentence of its text, when the text ends on it and holds no
#     other `?`.
# Two kinds are routine:
#   ticket  confirming the ticket it was launched on, "Proceed with #N?"
#           (or "Proceed with api#02?" for a Local Markdown id, #235)
#           and close forms, naming no other ticket, as the whole sentence;
#   grant   one shared action (push, pr-create, pr-merge, issue-close,
#           issue-comment, issue-create, sub-issue for a `Waiting on:`
#           gh api link or reorder or a gh issue edit that only links
#           (--parent, --add-sub-issue), or label for a `Waiting on:` gh
#           issue edit that only adds or removes labels) that grant.sh finds granted on the
#           default branch as committed on origin, asked about anyway.
#           checked-push (#188) is never one: it covers only the
#           supervisor's own push, so a worker's `Waiting on: git push`
#           under it alone is not answered here. Since #278
#           (docs/adr/0009) a worker is told to end with no `Waiting on:`
#           line for a shared action, and the hook and the wrappers refuse
#           its every one whatever is granted, so this answers only a
#           worker launched before then, or one that asks anyway; a grant
#           covers the supervisor's own actions.
# Anything else is not: a question that offers a choice (" or "), names
# another ticket or several actions, an action no grant covers, a block that
# is not a question (a permission prompt), and a question already answered
# once in this worker's transcript, so a worker that asks again goes to the
# maintainer rather than round a loop.
#
# The answer is one line starting `[supervisor answer to "<question>"]`.
# record.sh counts prompts of that form as the supervisor's answers, apart
# from human interventions, and a prompt starting `[` is not counted as a
# message typed into the worker.
#
# Usage:
#   answer.sh --id ID --dir DIR --ticket N|SLUG#NN --state "<watch.sh first line>"
#
# DIR is the Project folder, read for grants. STATE is watch.sh's first line;
# only `blocked question` and `blocked input needed` can be answered.
#
# Exits 0 with three lines: `question <q>`, `rule ticket` or
# `rule grant <citation>`, `answer <the prompt to send>`. Exits 2 when the
# question is not routine: `question <q>` when one was read, then
# `not routine: <why>`, which names grant.sh's error when it could not
# read the grants. Exits 1 on an error, with nothing on stdout.

set -u

ID=""
DIR=""
TICKET=""
STATE=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --id)     need_value "$@"; ID="$2"; shift 2 ;;
        --dir)    need_value "$@"; DIR="$2"; shift 2 ;;
        --ticket) need_value "$@"; TICKET="${2#\#}"; shift 2 ;;
        --state)  need_value "$@"; STATE="$2"; shift 2 ;;
        --help)
            printf 'Usage: answer.sh --id ID --dir DIR --ticket N --state "<watch.sh first line>"\n'
            printf 'Prints question, rule and answer lines (exit 0), or why the question is not routine (exit 2).\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$ID" ] || fail "--id is required"
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$TICKET" ] || fail "--ticket is required"
[ -n "$STATE" ] || fail "--state is required"
. "$(dirname -- "$0")/ticket.sh"
ticket_kind "$TICKET" >/dev/null || fail "--ticket needs an issue number or a <feature-slug>#<NN> id, not '$TICKET'"
# The ticket as the worker names it: #56, or api#02 on Local Markdown.
REF=$(ticket_ref "$TICKET")
[ -d "$DIR" ] || fail "not a directory: $DIR"
[ -n "${CLAUDE_CONFIG_DIR:-}" ] || fail "CLAUDE_CONFIG_DIR is not set, so the worker's profile is unknown"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/agents.sh"
. "$SCRIPT_DIR/transcript.sh"
. "$SCRIPT_DIR/asked.sh"

not_routine() { printf 'not routine: %s\n' "$1"; exit 2; }
errors=$(mktemp)
trap 'command rm -f "$errors"' EXIT

case $STATE in
    'blocked question' | 'blocked input needed') ;;
    *) not_routine "the worker is $STATE, not waiting on a question" ;;
esac

# Within agents.sh's time limit (#240).
agents=$(agents_list 2>/dev/null); rc=$?
[ "$rc" -ne 124 ] || fail "claude agents --json --all did not answer in $(agents_limit)s"
[ "$rc" -eq 0 ] &&
    printf '%s' "$agents" | jq -e 'type == "array"' >/dev/null 2>&1 ||
    fail "claude agents --json --all could not be read"
sid=$(printf '%s' "$agents" | jq -r --arg id "$ID" '
    [.[] | select(.kind == "background" and .id == $id)] | first | .sessionId // empty')
[ -n "$sid" ] || fail "claude agents lists no background session $ID"
transcript=$(transcript_of "$sid") || fail "no transcript for worker $ID (session $sid) under $CLAUDE_CONFIG_DIR/projects"

# The questions the job waits on, as a JSON array, or null when it waits on
# none or its state.json cannot be read.
job_questions=$(asked_questions_json "$CLAUDE_CONFIG_DIR/jobs/$ID/state.json")
[ -n "$job_questions" ] || job_questions=null

# One JSON value: the question, the kind it reads as, the action for a grant
# question, or why it is not routine.
read_out=$(jq -s --arg n "$TICKET" --arg ref "$REF" --argjson job_questions "$job_questions" '
    def norm: gsub("[*`_]"; "") | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");
    # A question as a quoted text holds it: its double quotes made single.
    def unquote: gsub("\""; "'"'"'");
    # A gh api link of a sub-issue (a POST, or no method with a field, to
    # sub_issues) or reorder (a PATCH to sub_issues/priority), the two forms
    # the sub-issue grant covers (#162), on one path, owner and repo spelled
    # as the classifier accepts them. norm has dropped the underscores, so
    # sub_issues reads subissues here.
    def sub_issue_api:
        ([match("(^| )/?repos/[A-Za-z0-9.{}-]+/[A-Za-z0-9.{}-]+/issues/[0-9]+/subissues(/priority)?/?(?= |$)"; "g")]) as $paths
        | ([match("(^| )/?repos/"; "g")] | length) as $all
        | ([capture("(^| )(-X|--method)[ =]?(?<m>[A-Za-z]+)(?= |$)")] | last | .m // "" | ascii_upcase) as $m
        | test("(^| )(-[fF]|--field|--raw-field|--input)( |=|$)") as $fields
        | if ($paths | length) != 1 or $all != 1 then null
          elif ($paths[0].captures[1].string == null) and ($m == "POST" or ($m == "" and $fields)) then "sub-issue"
          elif ($paths[0].captures[1].string != null) and $m == "PATCH" then "sub-issue"
          else null end;
    def action_of_command:
        if test("^git (-c [^ ]+ )*push\\b") then "push"
        elif test("^gh pr (create|new)\\b") then "pr-create"
        elif test("^gh pr merge\\b") then "pr-merge"
        elif test("^gh issue close\\b") then "issue-close"
        elif test("^gh issue comment\\b") then "issue-comment"
        elif test("^gh api ") then sub_issue_api
        # A gh issue edit or create is named by the classifier the hook
        # uses, below, so the two cannot drift: a label-only edit is the
        # label action, and a create with --parent needs issue-create and
        # sub-issue (#218).
        elif test("^gh issue (create|new)\\b") then "classify"
        elif test("^gh ") and test("(^| )edit( |$)") then "classify"
        else null end;
    # The words a go-ahead question may open with, before its verb.
    def lead: "^(ok(ay)?,? )?((shall|should|can|may) i |do you want me to |want me to |ready to |ok(ay)? to )?(go ahead and )?";
    # Every shared action the question mentions anywhere.
    def actions_in:
        [(select(test("\\bpush")) | "push"),
         (select(test("\\b(open|create|raise)\\b.*\\b(pr|pull request)\\b")) | "pr-create"),
         (select(test("\\bmerge")) | "pr-merge"),
         (select(test("\\bclose\\b")) | "issue-close"),
         (select(test("\\b(comment|post)\\b")) | "issue-comment"),
         (select(test("\\b(file|open|create)\\b.*\\bissue\\b")) | "issue-create")];
    # The shared action the question asks to take: its verb right after the lead.
    def action_asked:
        if test(lead + "push\\b") then "push"
        elif test(lead + "(open|create|raise) (a |the )?(pr|pull request)\\b") then "pr-create"
        elif test(lead + "merge\\b") then "pr-merge"
        elif test(lead + "close\\b") then "issue-close"
        elif test(lead + "(comment|post)\\b") then "issue-comment"
        elif test(lead + "(file|open|create) (a |an |the )?(new )?issue\\b") then "issue-create"
        else null end;
    [.[] | objects | select(.isSidechain | not)] as $rows
    # Prompts already sent as a supervisor answer, by question.
    | [$rows[] | select(.type == "user") | .message.content
       | if type == "string" then . elif type == "array" then [.[] | select(.type == "text") | .text] | join("\n") else "" end
       | capture("^\\[supervisor answer to \"(?<q>.*)\"\\]") | .q] as $answered
    # The last message: assistant rows sharing its message id.
    | [$rows | to_entries[] | select(.value.type == "assistant")] as $said
    | ($said | last | .value.message.id // null) as $mid
    | [$said[] | select(if $mid == null then . == ($said | last) else .value.message.id == $mid end)
       | .value.message.content[]? | objects] as $blocks
    # The last AskUserQuestion call in that message, and whether a user row
    # answers it: a tool_result for its id (#310).
    | ([$blocks[] | select(.type == "tool_use" and .name == "AskUserQuestion")] | last) as $call
    | ([$rows[] | select(.type == "user") | .message.content | arrays | .[] | objects
        | select(.type == "tool_result") | .tool_use_id] as $ids
       | ($call.id | type == "string") and ($ids | index($call.id) != null)) as $call_answered
    # A call the transcript holds and nothing answers comes first. One still
    # waiting is only in state.json of the job, read into $job_questions,
    # since Claude Code writes a call only once it is answered: so when the
    # last call is answered, the job waits on the next one, if any.
    | (if $call != null and ($call_answered | not) then ($call.input.questions // [])
       else $job_questions end) as $ask
    | ([$blocks[] | select(.type == "text") | .text // empty] | join("\n\n") | sub("[\\s*_]+$"; "")) as $text
    | ([$text | split("\n")[] | select(test("\\S"))] | last // "") as $lastline
    | if $ask == null and $call != null then
        {why: "it asked \"\($call.input.questions // [] | map(.question // "" | norm | unquote) | join("; "))\", which was answered, and its job waits on no question"}
      elif $ask != null then
        if ($ask | length) != 1 then {why: "it asks \($ask | length) questions at once"}
        else {q: ($ask[0].question // "" | norm)} end
      elif ($lastline | test("^\\s*Waiting on:")) then
        ($lastline | sub("^\\s*Waiting on:\\s*"; "") | norm) as $cmd
        | {q: "Waiting on: \($cmd)", waiting: true, cmd: ($cmd | gsub("`"; "")),
           action: (if ($cmd | test("&&|\\|\\||;|\\|")) then "several" else ($cmd | gsub("`"; "") | action_of_command) end)}
      elif $text == "" then {why: "its last message holds no text and no question"}
      elif ($text | test("\\?$") | not) then {why: "its last message does not end on a question"}
      elif ([$text | match("\\?"; "g")] | length) > 1 then {why: "its last message asks more than one question"}
      # The last sentence: after the last ". ", "! " or ": " on the last line.
      else {q: ($lastline | [splits("(?<=[.!:])\\s+")] | last | norm)} end
    | if .q == "" then {why: "the question could not be read"} else . end
    # The question as an answer quotes it: no double quotes, at most 200
    # characters, so record.sh can read it back.
    | if .q != null then .quoted = (.q | unquote | .[0:200]) else . end
    | . as $r
    | if $r.q == null then $r
      elif ($answered | index($r.quoted)) != null then $r + {why: "it was answered once already and the worker asked again"}
      elif $r.waiting then
        if $r.action == null then $r + {why: "it waits on an action no grant can cover"}
        elif $r.action == "several" then $r + {why: "it waits on more than one command"}
        else $r + {kind: "grant"} end
      else ($r.q | ascii_downcase) as $q
        # Every ticket id the question names, as ticket_ref writes one: #56,
        # or a Local Markdown api#02 (#235), compared whole.
        | ($ref | ascii_downcase) as $own
        | ([$q | match("(?<![a-z0-9._-])([a-z0-9][a-z0-9._-]*)?#[0-9]+"; "g") | .string] | unique) as $refs
        | ($own | gsub("\\."; "\\.")) as $own_re
        | if ($q | test("\\bor\\b")) then $r + {why: "it offers a choice"}
          elif ($refs - [$own] | length) > 0 then $r + {why: "it names a ticket other than \($ref)"}
          elif ($q | test(lead + "(proceed|start|begin|continue|implement|build|work)( (with|on|implementing|building|working on))?( (the )?(ticket|issue))? " + $own_re + "( (now|then|as (specified|described|written)))?\\?$"))
            then $r + {kind: "ticket"}
          elif ($q | actions_in | length) > 1 then $r + {why: "it asks about more than one shared action"}
          elif ($q | action_asked) != null then $r + {kind: "grant", action: ($q | action_asked)}
          else $r + {why: "it is not one the policy decides: only confirming \($ref) or a granted shared action is"} end end
    ' "$transcript" 2>/dev/null) || fail "the transcript $transcript could not be read"

question=$(printf '%s' "$read_out" | jq -r '.q // empty')
why=$(printf '%s' "$read_out" | jq -r '.why // empty')
kind=$(printf '%s' "$read_out" | jq -r '.kind // empty')
action=$(printf '%s' "$read_out" | jq -r '.action // empty')
quoted=$(printf '%s' "$read_out" | jq -r '.quoted // empty')
if [ "$action" = classify ]; then
    # The Waiting on: command's words, read by shared-action-classify.sh as
    # the hook reads a command; a form no grant names cannot be answered.
    . "$SCRIPT_DIR/../../../scripts/shared-action-classify.sh"
    matched=""
    set -f
    # shellcheck disable=SC2046
    set -- $(printf '%s' "$read_out" | jq -r '.cmd')
    set +f
    shift
    classify_gh "$@"
    action=$(grant_action "$matched")
    [ -n "$action" ] || why="it waits on an action no grant can cover"
fi
if [ -z "$why" ]; then
    case $kind in
        ticket | grant) ;;
        *) fail "the question's kind could not be read" ;;
    esac
fi

[ -z "$question" ] || printf 'question %s\n' "$question"
[ -z "$why" ] || not_routine "$why"

case $kind in
    ticket)
        printf 'rule ticket\n'
        printf 'answer [supervisor answer to "%s"] Yes, proceed with %s as the ticket and its latest Agent Brief describe. This is /supervise'\''s routine answer: it confirms the launched ticket and approves nothing beyond it, so if your plan departs from the ticket, stop and say so.\n' \
            "$quoted" "$REF" ;;
    grant)
        # grant.sh exits 1 both for no grant and for an error; only an
        # error writes an Error: line.
        # A command can need two actions (gh issue create --parent; #218):
        # each must be granted, and the answer cites both.
        citation=""
        # On a Local Markdown tracker grant.sh exits 3 for a tracker action
        # (#234): no shared action to answer, and its line is no citation.
        for want in $action; do
            cite=$(sh "$SCRIPT_DIR/grant.sh" --dir "$DIR" --action "$want" </dev/null 2>"$errors")
            grant_rc=$?
            [ "$grant_rc" != 3 ] || not_routine "$want is not a shared action on this tracker: a tracker write is an edit to the ticket file, committed like any other change, and a gh command is not one"
            if [ "$grant_rc" != 0 ]; then
                grep -q '^Error:' "$errors" && { printf 'not routine: grant.sh failed: %s\n' "$(grep '^Error:' "$errors" | head -n 1)"; exit 2; }
                not_routine "no standing grant covers $want"
            fi
            citation="$citation${citation:+; }$cite"
        done
        action=$(printf '%s' "$action" | sed 's/ / and /g')
        # A granted close waits while the Project's Distribution repo, the
        # one worker ID's launch checked (#239), is ahead of its upstream
        # (#186), and the hook would refuse it.
        if [ "$action" = issue-close ]; then
            . "$SCRIPT_DIR/../../../scripts/shared-action-classify.sh"
            classify_distribution_sh="$SCRIPT_DIR/distribution.sh"
            classify_close_held "$DIR" "$ID"
            [ -z "$classify_held" ] || not_routine "the issue-close grant waits: $classify_held; the loop-end review closes the ticket after the push"
        fi
        printf 'rule grant %s\n' "$citation"
        printf 'answer [supervisor answer to "%s"] Yes, go ahead with the %s. The Project'\''s standing grant covers it ("%s"), so take it as the grant allows, without asking again.\n' \
            "$quoted" "$action" "$citation" ;;
esac
