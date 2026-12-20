#!/bin/sh
# background.sh -- which background tasks a worker started and has not
# finished, read from its transcript, as jq definitions to put before a
# filter, for watch.sh and zone.sh to source (#248). zone.sh holds a capture
# while one runs, and watch.sh does not read a turn end as settled while one
# runs, so the two must agree on the rule.
#
# A task is started by a row of the worker's own (not a subagent's) whose
# toolUseResult carries backgroundTaskId (a background command), or isAsync
# with agentId (an async agent). It is finished by a <task-notification>
# naming its <task-id>, as a prompt or queued, or by a TaskStop whose result
# reads "Successfully stopped task".
#
# The transcript alone can miss an end: a command that passed the Bash
# tool's time limit is moved to the background, and its row records its
# output file (backgroundOutputPath), but in the #294 run it finished with
# no <task-notification> written. So background_live checks each such
# command on the machine: while it runs, its shell and children hold that
# file open, and once none does, or the file is gone, it has finished (#308).
# A command with no recorded file, or an async agent, cannot be checked so,
# and is still taken as running.
#
# background_defs holds:
#   background_pending   on the transcript's rows as one array: the tasks
#                        started and not finished, in the order started, as
#                        {id, path}, path the output file the row records,
#                        or null
#   background_running   the same tasks' ids
#
# background_live <pending json>: of background_pending's tasks, the ids of
# those that may still run, space-separated, in order, each once; nothing
# when none may.
#
# Usage:
#   . "$(dirname -- "$0")/background.sh"
#   jq -s "$background_defs"'<filter using background_running>'
#   background_live "$(jq -sc "$background_defs"'background_pending' <transcript>)"

background_defs='
def background_pending:
    . as $rows
    | [$rows[] | select((.isSidechain // false) | not)] as $main
    | ([$rows[] | if .type == "queue-operation" then .content
                  elif .type == "user" and .origin.kind? == "task-notification" then .message.content
                  else empty end
        | if type == "array" then map(.text? // empty) | join("\n") else . end
        | strings | scan("<task-id>([^<]*)</task-id>") | .[0]]
       + [$main[] | select(.type == "user") | .toolUseResult? | objects
          | select((.message? // "") | strings | startswith("Successfully stopped task"))
          | .task_id // empty]) as $ended
    | [$main[] | select(.type == "user") | .toolUseResult? | objects
       | if .backgroundTaskId then {id: .backgroundTaskId, path: (.backgroundOutputPath // null)}
         elif .isAsync == true and .agentId then {id: .agentId, path: null}
         else empty end
       | select(.id as $id | $ended | index([$id]) | not)];
def background_running: [background_pending[].id];
'

# background_task_live <output file or empty>: whether the task writing it
# may still run. Empty, or no lsof to ask, reads as running.
background_task_live() {
    [ -n "$1" ] || return 0
    [ -e "$1" ] || return 1
    command -v lsof >/dev/null 2>&1 || return 0
    lsof -t -w -- "$1" >/dev/null 2>&1
}

background_live() {
    background_live_ids=""
    background_live_tab=$(printf '\t')
    background_live_rows=$(printf '%s' "$1" | jq -r '.[]? | [.id, (.path // "")] | @tsv' 2>/dev/null)
    while IFS=$background_live_tab read -r background_live_id background_live_path; do
        [ -n "$background_live_id" ] || continue
        case " $background_live_ids " in (*" $background_live_id "*) continue ;; esac
        background_task_live "$background_live_path" || continue
        background_live_ids="${background_live_ids:+$background_live_ids }$background_live_id"
    done <<EOF
$background_live_rows
EOF
    [ -z "$background_live_ids" ] || printf '%s\n' "$background_live_ids"
}
