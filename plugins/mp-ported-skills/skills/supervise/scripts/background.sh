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
# background_defs holds:
#   background_running   on the transcript's rows as one array: the ids
#                        started and not finished, in the order started
#
# Usage:
#   . "$(dirname -- "$0")/background.sh"
#   jq -s "$background_defs"'<filter using background_running>'

background_defs='
def background_running:
    . as $rows
    | [$rows[] | select((.isSidechain // false) | not)] as $main
    | [$main[] | select(.type == "user") | .toolUseResult? | objects
       | .backgroundTaskId // (select(.isAsync == true) | .agentId) // empty]
    - ([$rows[] | if .type == "queue-operation" then .content
                  elif .type == "user" and .origin.kind? == "task-notification" then .message.content
                  else empty end
        | if type == "array" then map(.text? // empty) | join("\n") else . end
        | strings | scan("<task-id>([^<]*)</task-id>") | .[0]]
       + [$main[] | select(.type == "user") | .toolUseResult? | objects
          | select((.message? // "") | strings | startswith("Successfully stopped task"))
          | .task_id // empty]);
'
