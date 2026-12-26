#!/bin/sh
# watch.sh -- watch one background session until it needs the supervisor.
#
# Reads `claude agents --json --all` and finds the background session with
# the given short id. Prints its state on the first line:
#   working            still running (the loop keeps polling)
#   moved              still running, but no longer in DIR (with --dir): it
#                      entered a worktree or another folder
#   done               its turn ended; the session is still live
#   hang               still working, but its transcript has not grown in
#                      --stall seconds (#58): report it, leave it running.
#                      Never while a commit signing helper it started waits
#                      (#196, below), nor while a background command or
#                      async agent it started has not finished, as
#                      background.sh reads them (#295): it waits on those,
#                      unless one such command has run past
#                      --background-limit seconds and the transcript has had
#                      no new row in that time (#309). Then it reports hang
#                      with a `background <task> pid <pid> has run <etime> at
#                      <cpu>% CPU: <command>` line for each process holding
#                      the command's output file that has run that long,
#                      found with lsof and ps, and a note that the command is
#                      the worker's own and the worker was left running. A
#                      command with no recorded output file, no holder, or no
#                      lsof or ps to ask is waited on as before
#   blocked <what>     waiting on a human: `permission prompt`, `input needed`,
#                      or `question` when claude agents names no waitingFor:
#                      the worker asked in plain text (#85)
#   blocked signing approval
#                      its turn ended (done, or blocked on a question or a
#                      `Waiting on:` line) while a commit signing helper it
#                      started, `ssh-sk-helper` or `ssh-keygen -Y sign`,
#                      still runs: a Secure Enclave or Touch ID approval
#                      waits at the Mac, which only the maintainer can give
#                      (#196). Its `needs biometric approval at the Mac: ...`
#                      line names the helper, its pid and how long it has
#                      waited, and a `helper <pid>` line its pid; a
#                      `Waiting on:` action or the job's needs
#                      becomes `note after the approval it waits on <text>`;
#                      and an `after <epoch>` line gives the time the watch
#                      returned. Once the maintainer approves, watch again
#                      with `--after <epoch>`, which reads only the turn end
#                      the worker writes after the signing finishes; while
#                      the helper still waits, that watch goes on working
#                      and never reports hang. The helper is found among the
#                      descendants of the pid claude agents lists, from
#                      `ps`; with no pid, or ps failing, the state is as
#                      before. A `blocked input needed` that claude agents
#                      names itself is a prompt mid-turn, and is left as it is.
#                      With --zone, a working session whose zone capture
#                      zone.sh holds for a waiting helper, at or past the
#                      capture point, returns it too, with a `reading` line
#                      before the needs line (#206): stopping it then would
#                      cut the commit mid-sign. A watch with --held <pid>,
#                      the pid on the first watch's `helper` line, goes on
#                      while that same helper waits, returns for any other,
#                      and returns capture-due once it is gone. --held holds
#                      only the zone check: a turn that ends while the held
#                      helper still waits returns it again, from the turn
#                      end. Below the capture point a working worker's
#                      helper returns nothing: only the turn end above
#                      reports it.
#   parked             its turn ended on a line starting `Parked:`: an
#                      unattended worker parked its ticket on a question
#                      only the maintainer can answer (#158)
#   capture-due        still working, and with --zone its context reading
#                      is due for a capture at a safe point (zone.sh --due,
#                      #60): the supervisor captures it and continues the
#                      ticket in a fresh session
#   stopped            stopped, conversation kept
#   gone               not in the list: removed, or never started
#   unknown <state>    a state this script does not know
# then `cwd <path>` (where the session runs), for capture-due `reading <N>%
# of zone` and the due line, and for a blocked session
# `needs <text>`: the action a `Waiting on:` line names (below), or else what
# its job's state.json under $CLAUDE_CONFIG_DIR names, when it names one.
# A parked session's last line is `question <text>`, from its `Parked:` line,
# before any lines --since adds; a `Parked:` line wins over a `Waiting on:`
# line, and a branch --since lists (the worker's parked-<n>) keeps it parked.
#
# `hang` is a polling-loop state, not something a single classification can
# see: it needs the session's transcript size at an earlier poll to compare
# against. --file classifies one snapshot and never reports it. A long tool
# call can hold the transcript's size steady for a while in its own right
# (the result is appended only once the call returns), so `hang` is a
# "no progress for a while" signal to report, not proof the worker is stuck
# -- hence left running rather than stopped.
#
# With --since, it also compares DIR's repo with a snapshot taken before the
# launch, and prints `worktree <path>` for each worktree added since, and
# `branch <name>` for each branch other than the snapshot's current one that
# was made or moved since, each followed by a `commit <sha> <subject>` line
# for each of its commits that neither the snapshot's HEAD nor that current
# branch holds. Any such line turns working or done into moved.
# With --ticket N, the worker's own ticket, a `branch parked-<N>` line moves
# nothing while the worker works: it is a park in progress, so the watch goes
# on until the turn ends on `Parked:` (#260). A turn that ends otherwise is
# moved. A parked-<M> for another ticket, or any branch without --ticket, is
# moved as before.
# With --ticket N and --zone, a working worker that has made parked-N is not
# capture-due, since a parking worker runs its capture before its park
# comment; a signature it waits on is still returned. It has made parked-N
# when the snapshot's list holds it or, in DIR or the snapshot's Distribution
# repo, the branch's reflog dates it at or after the worker's startedAt: a
# snapshot taken mid-park does not list it, and a parked-N an earlier run
# left is not counted. A Project
# with a Distribution repo (#125) has it in the snapshot too; what it gained
# follows a `distribution <path>` line, in the same lines.
# A worker denied EnterWorktree made its worktree with `git worktree add`
# from Bash and kept its cwd in DIR, so its cwd alone does not show it (#83).
# A worktree locked with a reason starting `claude agent bridge-` is a
# session the Claude app started through a remote-control server in DIR
# during the run, not the worker: it is listed as `other <path>` instead,
# its branch is left out of the branch lines, and neither turns the state
# into moved (#84).
#
# The state comes from `state`, not `status`: a session just launched shows
# `status: idle` while its `state` is `working`. But `state` can go on saying
# working for hours after the turn ended (#73), so a working session with
# `status: idle` whose transcript shows the turn ended is reported as done,
# with a last line `note claude agents still said working`. A done session
# whose last text has a line starting `Waiting on:` is reported as `blocked
# input needed`, with a `needs` line naming the action (#88). So is a blocked
# session with no waitingFor whose last text has one; that line wins over
# the job's needs (#97). A blocked session with no waitingFor whose last
# text ends on a statement, not a question, is reported as done, with a last
# line `note claude agents said blocked` (#114): a finished report that
# quotes a decision reads as a question to claude agents.
#
# With --wait-blocked, as on the watch after the maintainer answers a
# blocked worker in `claude attach` (#87), a blocked session keeps the watch
# polling while its transcript grows: the list can go on saying blocked
# while the worker reads the answer and goes on. A blocked session is
# returned, not waited on in silence, when its transcript shows its turn
# ended, at once, with a last line `note waiting since its turn ended at
# <time>, <N>h <M>m ago` (claude agents keeps a worker that ended on a
# question blocked until someone answers, and a watch that waited for it to
# leave blocked sat silent for hours, #58); or when its turn has not ended
# (a question asked through a tool) and its transcript did not grow between
# two polls, with a last line `note still blocked; its transcript has not
# grown in <N>s`. --file sees one snapshot, so it adds only the first note.
#
# A permission prompt under --wait-blocked is waited on longer (#342), since
# one can end by itself: Claude Code refuses an unanswered prompt of its
# removal check after 120 seconds, and the worker goes on. It is returned,
# with the same `note still blocked` line, once the transcript has not grown
# in --prompt-limit seconds (default 180: the 120, and time for the worker's
# next row), or once the same prompt has shown for twice that while the
# transcript grew, as a subagent's rows can grow it with nobody answering:
# `note still blocked; the same prompt has shown for <N>s while its
# transcript grew`. An ordinary prompt can wait until someone answers it, so
# it reaches the limit. Whether its turn reads as ended is not asked. A
# prompt this watch did not start on is a second one, which the maintainer
# has not been told of: one after a working poll or another block, or one
# whose needs line names something else. It is returned at once, with no
# such note.
# Whether a prompt still waits is read from claude agents alone: the job's
# state.json reads `state: working` with a null block all the while.
#
# Usage:
#   watch.sh --id ID [--dir DIR [--since FILE]] [--after EPOCH] [--ticket N] [--zone [--held PID]] [--wait-blocked [--prompt-limit SECONDS]] [--detail PATH [--capture]] [--interval SECONDS] [--timeout SECONDS] [--stall SECONDS] [--background-limit SECONDS]
#       poll while working (and, with --wait-blocked, while blocked as
#       above); on timeout print the last
#       one and exit 124
#   watch.sh --id ID [--dir DIR [--since FILE]] [--after EPOCH] [--ticket N] [--zone [--held PID]] [--wait-blocked] [--detail PATH [--capture]] --file PATH
#       classify one saved `claude agents --json --all` output
#   watch.sh --dir DIR --snapshot
#       print DIR's repo state for --since: take it before the launch
#
# DIR is the Project folder the worker was launched in. Without it, a working
# session is working wherever it runs. --stall is how long the transcript
# may hold steady before a poll reports hang (default 1800), counted only
# while no signing helper or background task of the worker's runs; --file never
# reports it, since it has only one snapshot to look at. --background-limit
# (default 3600) is how long a background command may run, with no new row
# in the transcript in that time, before a poll reports it as hang (#309);
# the transcript's age is its newest file's modification time, so a command
# that ran away before the watch started is reported at its first poll.
# --after is the `after` line resume.sh prints: a watch that follows a
# resume passes it, so the turn that ended before the resume is not read as
# the resumed one's end (#122). With it, a done needs a turn end in the
# transcript stamped at or after it, whether the transcript or claude
# agents says done (a done from the list with no transcript found stands),
# a `Waiting on:` line counts only in text stamped at or after it (#126),
# and a blocked question from the list needs assistant text stamped at or
# after it, or reads as working
# (one with no transcript found stands; a block that names its waitingFor is
# not gated) (#127). --zone reads a working worker's zone reading from its
# transcript at each poll, and returns `capture-due` once zone.sh calls it due,
# at the capture point for the model the job's flags name (#215); a
# worker with no transcript found, or no reading, goes on working.
#
# With --detail PATH, the full result goes to PATH: every line above, then
# a `message:` line and the worker's whole last message, built as
# last-message.sh builds it (main chain, blocks merged by message id, and
# with --after only text stamped at or after it). What it prints is cut to a
# verdict, ending on a `detail PATH` line (#192):
#   - a settled done prints the state, cwd and other lines, less any `note
#     claude agents ...` line, and no message. Settled is: --since given,
#     the session's cwd is DIR, DIR's HEAD has commits the snapshot's HEAD
#     lacks, no background command or async agent the worker started is
#     still running (background.sh), and its last message does not end on a question.
#   - any other done prints every line, an `unsettled: <reason>` line, and
#     after the detail line `message:` and the last message, cut to 3000
#     characters with a line saying so when it was cut.
#   - every other state prints every line; a `blocked question` with no
#     needs line also prints the message, as an unsettled done does.
#   - a blocked state whose needs line is the job's `answer: ...` and whose
#     state.json holds the question the worker waits on through
#     AskUserQuestion (block.questions) adds it to the
#     detail file after the message, under a `question:` line, every option's
#     label and description whole, and prints a note saying so before the
#     detail line: the job's needs line, which Claude Code cuts, stays as it
#     is (#272).
# With --capture, as on the watch of a worker's capture, whose report the
# supervisor passes on, every state prints the message. Without --detail,
# the output is as above, whole, and --capture changes nothing.
#
# With --dir, each time the polling loop returns a state (exit 0; not a
# timeout, and not --file), it appends `ID <time> <state>` to the checkout's
# mp-supervise-watched (records.sh), beside push.sh's
# mp-supervise-pushed: the worker's short id, the UTC time as
# 2026-09-29T06:15:24Z, and the first line it printed, such as `done` or
# `blocked input needed`. record.sh reads it for how long after the turn end
# the watch returned (#182). The write changes neither the output nor the
# exit status; when it fails, a `note` line on stderr says so.
#
# Exits 1 when the list cannot be read, which is never reported as gone.
# Each read goes through agents.sh, which ends a call that runs past its
# limit (MP_AGENTS_TIMEOUT, default 60 seconds) (#240): a hung read is one
# failed poll, read again after --interval, and 3 in a row exit 1 with an
# error naming the call. Before that, a hung call held the watch for hours
# past its own --stall and --timeout, which are read between polls.

set -u

ID=""
FILE=""
DIR=""
SINCE=""
SNAPSHOT=""
AFTER=""
ZONE=""
WAIT_BLOCKED=""
DETAIL=""
CAPTURE=""
HELD=""
TICKET=""
TICKET_GIVEN=""
INTERVAL=30
TIMEOUT=14400
STALL=1800
BG_LIMIT=3600
PROMPT_LIMIT=180
PROMPT_LIMIT_GIVEN=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --id)       need_value "$@"; ID="$2"; shift 2 ;;
        --file)     need_value "$@"; FILE="$2"; shift 2 ;;
        --dir)      need_value "$@"; DIR="$2"; shift 2 ;;
        --since)    need_value "$@"; SINCE="$2"; shift 2 ;;
        --snapshot) SNAPSHOT=1; shift ;;
        --after)    need_value "$@"; AFTER="$2"; shift 2 ;;
        --zone)     ZONE=1; shift ;;
        --held)     need_value "$@"; HELD="$2"; shift 2 ;;
        --ticket)   need_value "$@"; TICKET="${2#\#}"; TICKET_GIVEN=1; shift 2 ;;
        --wait-blocked) WAIT_BLOCKED=1; shift ;;
        --prompt-limit) need_value "$@"; PROMPT_LIMIT="$2"; PROMPT_LIMIT_GIVEN=1; shift 2 ;;
        --detail)   need_value "$@"; DETAIL="$2"; shift 2 ;;
        --capture)  CAPTURE=1; shift ;;
        --interval) need_value "$@"; INTERVAL="$2"; shift 2 ;;
        --timeout)  need_value "$@"; TIMEOUT="$2"; shift 2 ;;
        --stall)    need_value "$@"; STALL="$2"; shift 2 ;;
        --background-limit) need_value "$@"; BG_LIMIT="$2"; shift 2 ;;
        --help)
            printf 'Usage: watch.sh --id ID [--dir DIR [--since FILE]] [--after EPOCH] [--ticket N] [--zone [--held PID]] [--wait-blocked [--prompt-limit S]] [--detail PATH [--capture]] [--interval S] [--timeout S] [--stall S] [--background-limit S] | watch.sh --id ID [--dir DIR [--since FILE]] [--after EPOCH] [--ticket N] [--zone [--held PID]] [--wait-blocked] [--detail PATH [--capture]] --file PATH | watch.sh --dir DIR --snapshot\n'
            printf 'Prints: working, moved, done, blocked signing approval, parked, capture-due, hang, blocked <what>, stopped, gone or unknown <state>; then cwd, reading, needs, helper, background, after, question, worktree, branch and commit lines.\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done
fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
. "$(dirname -- "$0")/agents.sh"
. "$(dirname -- "$0")/park.sh"
. "$(dirname -- "$0")/transcript.sh"
. "$(dirname -- "$0")/signing.sh"
. "$(dirname -- "$0")/background.sh"
. "$(dirname -- "$0")/records.sh"
. "$(dirname -- "$0")/ticket.sh"
. "$(dirname -- "$0")/asked.sh"
if [ -n "$DIR" ]; then
    [ -d "$DIR" ] || fail "not a directory: $DIR"
    DIR=$(CDPATH= cd -- "$DIR" && pwd -P)
fi

# snapshot <repo>: its HEAD, current branch, worktrees and branch tips, one
# per line, or exit 1 when it is not in a repo with a commit.
snapshot() {
    head=$(git -C "$1" rev-parse --verify -q HEAD) || return 1
    printf 'head %s\nbranch %s\n' "$head" "$(git -C "$1" branch --show-current)"
    git -C "$1" worktree list --porcelain | sed -n '/^worktree /p'
    git -C "$1" for-each-ref refs/heads --format='ref %(refname:short) %(objectname)'
}

# The Project's Distribution repo (#125), as launch.sh reads it, follows
# DIR's lines in the snapshot: a `distribution <path>` line, then its own
# lines, each starting `dist `. A --since watch reads the path from there,
# so it watches the repo the launch checked for the whole run.
if [ -n "$SNAPSHOT" ]; then
    [ -n "$DIR" ] || fail "--snapshot needs --dir"
    snap=$(snapshot "$DIR") || fail "no commit to snapshot in $DIR"
    dist=$(sh "$(dirname -- "$0")/distribution.sh" --dir "$DIR" </dev/null) ||
        fail "distribution.sh failed, so the Distribution repo is unknown"
    if [ -n "$dist" ]; then
        dist_snap=$(snapshot "$dist") || fail "no commit to snapshot in Distribution repo $dist"
        snap=$(printf '%s\ndistribution %s\n%s' "$snap" "$dist" "$(printf '%s\n' "$dist_snap" | sed 's/^/dist /')")
    fi
    printf '%s\n' "$snap"
    exit 0
fi

[ -n "$ID" ] || fail "--id is required"
case $INTERVAL in '' | *[!0-9]*) fail "--interval needs whole seconds, not '$INTERVAL'" ;; esac
case $TIMEOUT in '' | *[!0-9]*) fail "--timeout needs whole seconds, not '$TIMEOUT'" ;; esac
case $STALL in '' | *[!0-9]*) fail "--stall needs whole seconds, not '$STALL'" ;; esac
case $BG_LIMIT in '' | *[!0-9]*) fail "--background-limit needs whole seconds, not '$BG_LIMIT'" ;; esac
case $PROMPT_LIMIT in '' | *[!0-9]*) fail "--prompt-limit needs whole seconds, not '$PROMPT_LIMIT'" ;; esac
case $AFTER in *[!0-9]*) fail "--after needs epoch seconds, not '$AFTER'" ;; esac
case $HELD in *[!0-9]*) fail "--held needs the pid on a helper line, not '$HELD'" ;; esac
[ -z "$HELD" ] || [ -n "$ZONE" ] || fail "--held is read only with --zone"
[ -z "$PROMPT_LIMIT_GIVEN" ] || [ -n "$WAIT_BLOCKED" ] || fail "--prompt-limit is read only with --wait-blocked"
[ -z "$TICKET_GIVEN" ] || ticket_kind "$TICKET" >/dev/null ||
    fail "--ticket needs the ticket's number or its <feature-slug>#<NN> id, not '$TICKET'"
# The parked branch's name carries the id as ticket_key gives it,
# parked-api-02 for a Local Markdown api#02 (#235).
KEY=""
[ -z "$TICKET" ] || KEY=$(ticket_key "$TICKET")
# claude agents and the job's state.json both follow the config dir, so an
# unset one would read another profile's sessions.
[ -n "${CLAUDE_CONFIG_DIR:-}" ] || fail "CLAUDE_CONFIG_DIR is not set, so the profile being watched is unknown"
# With --zone, the capture must come before the worker compacts: zone.sh
# --compact refuses a force point at or past the auto-compact point of the
# model the job's flags name (#181), before the first poll. Each poll's
# zone.sh --due takes the same model, which sets the capture point (#215).
zone_model=""
if [ -n "$ZONE" ]; then
    job="$CLAUDE_CONFIG_DIR/jobs/$ID/state.json"
    [ ! -f "$job" ] || zone_model=$(jq -r '(.respawnFlags // []) as $f | ($f | index("--model")) as $i
        | if $i == null then empty else $f[$i + 1] // empty end' "$job" 2>/dev/null)
    sh "$(dirname -- "$0")/zone.sh" --compact "$zone_model" </dev/null >/dev/null || exit 1
fi
if [ -n "$SINCE" ]; then
    [ -n "$DIR" ] || fail "--since needs --dir"
    [ -f "$SINCE" ] || fail "no such snapshot: $SINCE"
fi

# classify <agents json>: the report lines for $ID, or exit 1 when the input
# is not a JSON array.
classify() {
    printf '%s' "$1" | jq -e 'type == "array"' >/dev/null 2>&1 || return 1
    printf '%s' "$1" | jq -r --arg id "$ID" '
        [.[] | select(.kind == "background" and .id == $id)] | first
        | if . == null then "gone"
          else (if .state == "working" or .state == "done" or .state == "stopped" then .state
                elif .state == "blocked" then "blocked \(.waitingFor // "question")"
                else "unknown \(.state // "none")" end),
               (.cwd // empty | "cwd \(.)")
          end'
}

# AFTER_JQ: defines the jq filter `not_before`, true for a row stamped at or
# after --after (never for a row with no timestamp jq can read), and for
# every row without --after. turn_ended, stale_since and last_text pass it
# with --arg after "$AFTER".
AFTER_JQ='def not_before: $after == "" or ((.timestamp // "" | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) >= ($after | tonumber));'

# turn_ended <session id>: whether the session's transcript shows its turn
# ended: its last conversation row is a turn_duration row with no background
# agents pending, since their reports start another turn. With --after, that
# row counts only when it is stamped at or after AFTER: right after a
# resume, the last row is still the turn_duration that ended the previous
# turn (#122).
turn_ended() {
    t=$(transcript_of "$1")
    [ -n "$t" ] || return 1
    jq -e -s "$AFTER_JQ"'[.[] | select(.type == "user" or .type == "assistant" or .type == "system")] | last
        | .type == "system" and .subtype == "turn_duration"
          and (.pendingBackgroundAgentCount // 0) == 0 and not_before' --arg after "$AFTER" "$t" >/dev/null 2>&1
}

# waited_note <session id>: the note on how long a blocked session whose
# turn ended has waited, from its last turn_duration row's time.
waited_note() {
    t=$(transcript_of "$1")
    at=""
    [ -z "$t" ] || at=$(jq -r -s '[.[] | select(.type == "system" and .subtype == "turn_duration")] | last
        | .timestamp // "" | sub("\\.[0-9]+Z$"; "Z")' "$t" 2>/dev/null)
    if ! ended=$(jq -en --arg at "$at" '$at | fromdateiso8601' 2>/dev/null); then
        echo "note waiting since its turn ended, at a time its transcript does not record"
        return
    fi
    waited=$(( $(date +%s) - ended ))
    [ "$waited" -ge 0 ] || waited=0
    printf 'note waiting since its turn ended at %s, %dh %dm ago\n' "$at" $((waited / 3600)) $((waited % 3600 / 60))
}

# stale_since <session id> <jq row test>: whether what the list says is the
# previous turn's: with --after, the session's transcript is found and has
# no row passing the test stamped at or after AFTER. With no transcript
# found, the list stands. stale_done and stale_question name the tests.
stale_since() {
    t=$(transcript_of "$1")
    [ -n "$t" ] || return 1
    jq -e -s "$AFTER_JQ"'any(.[]; ('"$2"') and not_before) | not' \
        --arg after "$AFTER" "$t" >/dev/null 2>&1
}

# stale_done <session id>: whether a done from claude agents is the previous
# turn's: no turn_duration row at or after AFTER. Time is all it checks, so
# a turn that ended with background agents pending still counts (#126).
stale_done() {
    stale_since "$1" '.type == "system" and .subtype == "turn_duration"'
}

# stale_question <session id>: whether a blocked question from claude
# agents is the previous turn's: no assistant text at or after AFTER (#127).
stale_question() {
    stale_since "$1" '.type == "assistant" and (.isSidechain | not) and any(.message.content[]?; .type == "text")'
}

# last_text <session id>: the session's last text, read from the main
# transcript only, as turn_ended reads it; empty when it has none. With
# --after, only text stamped at or after AFTER is read: the previous turn's
# text is not what a resumed worker ended on (#126).
last_text() {
    t=$(transcript_of "$1")
    [ -n "$t" ] || return 0
    jq -r -s "$AFTER_JQ"'[.[] | select(.type == "assistant" and (.isSidechain | not) and not_before)
               | .message.content[]? | select(.type == "text") | .text // empty]
              | last // empty' --arg after "$AFTER" "$t" 2>/dev/null
    return 0
}

# waiting_on <session id>: the action a worker whose turn ended waits on,
# from a line starting `Waiting on:` in its last text, which launch.sh tells
# it to end on when a shared action has no grant (#88); empty when none. The
# line may be wrapped in backticks or bold.
waiting_on() {
    last_text "$1" | sed -n 's/^[`* ]*Waiting on: *//p' | sed 's/[`* ]*$//' | tail -n 1
}

# parked_on <session id>: the question a worker that parked its ticket asks,
# from the last line starting `Parked:` in its last text (#158); empty when
# none.
parked_on() {
    last_text "$1" | sed -n "$park_line_sed" | tail -n 1
}

# QUESTION_JQ: defines the jq filter `asks`, true for a text whose last
# non-blank line, less trailing markdown, ends on a question mark. record.sh
# carries the same definition, and the same `Waiting on:` line test, to count
# only the waits this confirms.
QUESTION_JQ='def asks: [splits("\n") | sub("[\\s`*_\")]+$"; "") | select(. != "")] | last // "" | endswith("?");'

# ends_unasked <session id>: whether its last text is found and ends on a
# statement rather than a question to the maintainer: a finished report that
# quotes a decision, which claude agents can read as a question (#114).
ends_unasked() {
    text=$(last_text "$1")
    [ -n "$text" ] || return 1
    jq -en --arg t "$text" "$QUESTION_JQ"'$t | asks | not' >/dev/null 2>&1
}

# pid_of <agents json>: the job's pid, or empty when the list cannot be read
# or names none. signing.sh's signing_wait looks for a commit signing helper
# among its descendants (#196).
pid_of() {
    printf '%s' "$1" | jq -r --arg id "$ID" '
        [.[] | select(.kind == "background" and .id == $id)] | first
        | .pid // empty' 2>/dev/null
}

# helper_pid <helper text>: the pid in signing_wait's `(pid N)`.
helper_pid() {
    printf '%s\n' "$1" | sed -n 's/.*(pid \([0-9][0-9]*\)).*/\1/p'
}

# session_id_of <agents json>: the job's sessionId, or empty when the list
# cannot be read or names none. classify() only reads this for an idle
# session (to call turn_ended); the stall check below needs it whatever the
# status is.
session_id_of() {
    printf '%s' "$1" | jq -r --arg id "$ID" '
        [.[] | select(.kind == "background" and .id == $id)] | first
        | .sessionId // empty' 2>/dev/null
}

# started_of <agents json>: when the job started, in epoch seconds, or empty
# when the list names no time.
started_of() {
    printf '%s' "$1" | jq -r --arg id "$ID" '
        [.[] | select(.kind == "background" and .id == $id)] | first
        | .startedAt // empty | . / 1000 | floor' 2>/dev/null
}

# made_after <repo> <branch> <epoch>: whether the branch's reflog shows it
# made at or after the epoch. Its oldest entry is the one that made it; a
# branch with no reflog, or no epoch, is not.
made_after() {
    [ -n "$3" ] || return 1
    made_at=$(git -C "$1" log -g --format=%gd --date=unix "refs/heads/$2" -- 2>/dev/null |
        tail -n 1 | sed -n 's/.*@{\([0-9][0-9]*\)}$/\1/p')
    [ -n "$made_at" ] && [ "$made_at" -ge "$3" ]
}

# transcript_size <session id>: total bytes across its transcript and the
# subagent transcripts in the folder beside it, or empty when it has none
# (never 0 for "no transcript yet", so a session with no transcript at all
# never compares equal across polls and falsely reports no progress).
transcript_size() {
    main=$(transcript_of "$1")
    [ -n "$main" ] || { echo ""; return; }
    total=0
    for t in "$main" "$(transcript_subagents_dir "$main")"/*.jsonl; do
        [ -f "$t" ] || continue
        sz=$(wc -c <"$t" 2>/dev/null) || sz=0
        total=$((total + sz))
    done
    echo "$total"
}

# background_of <session id>: the background commands and async agents the
# worker started and has not finished (background.sh), space-separated, or
# empty when there are none or its transcript cannot be read. A command
# moved to the background whose output file no process holds has finished,
# though no notification for it was written (background_live, #308).
background_of() {
    main=$(transcript_of "$1")
    [ -n "$main" ] || return 0
    background_live "$(jq -cs "$background_defs"'background_pending | unique_by(.id)' "$main" 2>/dev/null)"
}

# mtime_of <file>: its modification time in epoch seconds, or nothing.
mtime_of() {
    m=$(stat -c %Y -- "$1" 2>/dev/null) || m=$(stat -f %m -- "$1" 2>/dev/null) || m=""
    case $m in '' | *[!0-9]*) ;; *) echo "$m" ;; esac
}

# runaway_of <session id> <now>: when the worker's transcript, subagents'
# included, has had no new row in --background-limit seconds, a `background
# <task> pid <pid> has run <etime> at <cpu>% CPU: <command>` line for each
# process holding the output file of a background command it started and
# has not finished (background.sh) that has run that long too, then a note
# (#309). Nothing otherwise: a command with no recorded output file, no
# holder, or no lsof or ps to ask cannot be named, and is waited on (#295).
runaway_of() {
    main=$(transcript_of "$1")
    [ -n "$main" ] || return 0
    newest=""
    for t in "$main" "$(transcript_subagents_dir "$main")"/*.jsonl; do
        [ -f "$t" ] || continue
        m=$(mtime_of "$t")
        [ -n "$m" ] || continue
        [ -n "$newest" ] && [ "$newest" -ge "$m" ] || newest=$m
    done
    [ -n "$newest" ] || return 0
    quiet=$(($2 - newest))
    [ "$quiet" -ge "$BG_LIMIT" ] || return 0
    runaway_tab=$(printf '\t')
    runaway_rows=$(jq -rs "$background_defs"'background_pending | unique_by(.id) | .[]
        | select(.path) | [.id, .path] | @tsv' "$main" 2>/dev/null)
    runaway_lines=""
    while IFS=$runaway_tab read -r runaway_id runaway_path; do
        [ -n "$runaway_id" ] && [ -e "$runaway_path" ] || continue
        runaway_pids=$(lsof -t -w -- "$runaway_path" 2>/dev/null | tr -s '\n' ',' | sed 's/^,//; s/,$//')
        [ -n "$runaway_pids" ] || continue
        found=$(ps -o pid=,etime=,pcpu=,command= -p "$runaway_pids" </dev/null 2>/dev/null |
            awk -v id="$runaway_id" -v want=",$runaway_pids," -v limit="$BG_LIMIT" '
                index(want, "," $1 ",") == 0 { next }
                {
                    days = 0; clock = $2
                    if (split($2, d, "-") == 2) { days = d[1]; clock = d[2] }
                    n = split(clock, c, ":")
                    secs = days * 86400 + (n == 3 ? c[1] * 3600 + c[2] * 60 + c[3] : c[1] * 60 + c[2])
                    if (secs < limit) next
                    cmd = $0
                    sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]*/, "", cmd)
                    printf "background %s pid %s has run %s at %s%% CPU: %s\n", id, $1, $2, $3, substr(cmd, 1, 120)
                }')
        [ -z "$found" ] || runaway_lines="${runaway_lines:+$runaway_lines
}$found"
    done <<EOF
$runaway_rows
EOF
    [ -n "$runaway_lines" ] || return 0
    printf '%s\n' "$runaway_lines"
    printf "note the worker's own background command has run past %ss while its transcript has not grown in %ss; the worker was left running\n" "$BG_LIMIT" "$quiet"
}

# lock_reason <worktree path>: its "locked" reason in $repo, or empty when
# it is not locked.
lock_reason() {
    git -C "$repo" worktree list --porcelain | awk -v target="$1" '
        /^worktree / { path = substr($0, 10); next }
        path == target && /^locked / { print substr($0, 8); exit }
    '
}

# made_since <repo> <snapshot lines>: the worktree, branch, other and
# commit lines for what the repo gained since its snapshot, or a note when
# the repo was not read.
made_since() {
    repo=$1
    snap=$2
    now=$(snapshot "$repo") || { printf 'note the repo in %s was not read\n' "$repo"; return 0; }
    base=$(printf '%s\n' "$snap" | sed -n 's/^head //p')
    current=$(printf '%s\n' "$snap" | sed -n 's/^branch //p')
    # Commits listed are those neither the snapshot's HEAD nor the folder's
    # branch holds.
    set -- "$base"
    if [ -n "$current" ] && git -C "$repo" rev-parse -q --verify "refs/heads/$current" >/dev/null; then
        set -- "$base" "refs/heads/$current"
    fi
    new_worktrees=$(printf '%s\n' "$now" | sed -n 's/^worktree //p')
    bridge_branches=""
    old_ifs=$IFS
    IFS='
'
    for w in $new_worktrees; do
        IFS=$old_ifs
        printf '%s\n' "$snap" | grep -Fqx "worktree $w" && continue
        reason=$(lock_reason "$w")
        case $reason in
            "claude agent bridge-"*)
                printf 'other %s\n' "$w"
                br=$(git -C "$w" symbolic-ref -q --short HEAD 2>/dev/null)
                [ -z "$br" ] || bridge_branches="$bridge_branches
$br"
                continue ;;
        esac
        printf 'worktree %s\n' "$w"
        # A detached worktree's commits are on no branch, so list them here.
        git -C "$w" symbolic-ref -q HEAD >/dev/null && continue
        commits "$(git -C "$w" rev-parse HEAD)" "$@"
    done
    IFS=$old_ifs
    printf '%s\n' "$now" | sed -n 's/^ref //p' | while read -r name tip; do
        [ "$name" != "$current" ] || continue
        printf '%s\n' "$bridge_branches" | grep -Fqx "$name" && continue
        printf '%s\n' "$snap" | grep -Fqx "ref $name $tip" && continue
        printf 'branch %s\n' "$name"
        commits "$tip" "$@"
    done
}

# commits <tip> <excluded>...: a commit line for each commit on tip and not
# on any excluded one, or a note when git could not list them.
commits() {
    tip=$1; shift
    git -C "$repo" log --format='commit %h %s' "$tip" --not "$@" ||
        printf 'note the commits on %s were not read\n' "$tip"
}

# report <agents json>: classify, adding the job's needs to a blocked state.
# A working session whose cwd is not DIR has moved. A working session with
# status idle whose transcript says its turn ended is done: the state list
# can go on saying working for hours after that. A done session, or a
# blocked one with no waitingFor, whose last text has a `Waiting on:` line
# is `blocked input needed`, with that action as its needs line in place of
# the job's: the service can mark that worker blocked before it is seen
# done, and the job's needs can name a side question from its report (#97).
# A `Parked:` line, read the same way, makes it parked instead, with a
# question line (#158).
# A blocked one with no waitingFor and no such line, whose last text ends on
# a statement rather than a question, is done, with a note (#114).
# With --after, a done from the list whose transcript shows no turn end at
# or after it is still working: the list can show the previous turn's done
# for a moment after a resume (#126). So is a blocked question from the list
# whose transcript holds no assistant text at or after it (#127).
# With --zone, a working session whose reading zone.sh calls due is
# capture-due.
# With --since, a worktree or branch made in the repo since the snapshot is
# listed, and makes a working, done or capture-due session moved. So is one made in the
# Distribution repo the snapshot names, after a `distribution <path>` line.
# With --ticket N, the worker's own parked-N branch is listed but moves
# nothing while the worker works, and with --zone keeps a working session
# from being capture-due (#260).
report() {
    out=$(classify "$1") || return 1
    made=""
    dist=""
    if [ -n "$SINCE" ]; then
        made=$(made_since "$DIR" "$(command cat "$SINCE")")
        dist=$(sed -n 's/^distribution //p' "$SINCE")
        if [ -n "$dist" ]; then
            dist_made=$(made_since "$dist" "$(sed -n 's/^dist //p' "$SINCE")")
            [ -z "$dist_made" ] || made=$(printf '%s\n%s' "${made:+$made
}distribution $dist" "$dist_made")
        fi
    fi
    # The worker's own parked-<ticket> branch, made since the snapshot or
    # since the worker started, is a park in progress: not a move, and its
    # capture ran before it (#260). A snapshot taken mid-park, as a second
    # watch takes, does not list it, so the reflog says when it was made.
    own_park=""
    parking=""
    if [ -n "$TICKET" ]; then
        own_park="branch parked-$KEY"
        if printf '%s\n' "$made" | grep -Fqx "$own_park"; then
            parking=1
        elif [ -n "$ZONE" ]; then
            started=$(started_of "$1")
            for park_repo in "$DIR" "$dist"; do
                [ -n "$park_repo" ] || continue
                if made_after "$park_repo" "parked-$KEY" "$started"; then parking=1; fi
            done
        fi
    fi
    case $out in
        done*)
            if [ -n "$AFTER" ] && stale_done "$(session_id_of "$1")"; then
                out=$(printf 'working%s' "${out#done}")
            fi ;;
        "blocked question"*)
            if [ -n "$AFTER" ] && stale_question "$(session_id_of "$1")"; then
                out=$(printf 'working%s' "${out#blocked question}")
            fi ;;
    esac
    case $out in
        working*)
            cwd=$(printf '%s\n' "$out" | sed -n 's/^cwd //p')
            if [ -n "$DIR" ] && [ -n "$cwd" ] && [ "$cwd" != "$DIR" ]; then
                out=$(printf 'moved\ncwd %s' "$cwd")
            else
                session_id=$(printf '%s' "$1" | jq -r --arg id "$ID" '
                    [.[] | select(.kind == "background" and .id == $id)] | first
                    | select(.status == "idle") | .sessionId // empty')
                if turn_ended "$session_id"; then
                    out=$(printf 'done%s\nnote claude agents still said working' "${out#working}")
                elif [ -n "$ZONE" ] && t=$(transcript_of "$(session_id_of "$1")") && [ -n "$t" ]; then
                    zone_rc=0
                    reading=$(sh "$(dirname -- "$0")/zone.sh" --transcript "$t" --due --model "$zone_model" \
                        --pid "$(pid_of "$1")" </dev/null 2>/dev/null) || zone_rc=$?
                    held=$(printf '%s\n' "$reading" | sed -n 's/^not due: held for a commit signing approval at the Mac: //p')
                    if [ "$zone_rc" -eq 0 ] && [ -z "$parking" ]; then
                        out=$(printf 'capture-due%s\nreading %s\n%s' "${out#working}" \
                            "$(printf '%s\n' "$reading" | head -n 1)" "$(printf '%s\n' "$reading" | sed -n 2p)")
                    elif [ "$zone_rc" -ne 0 ] && [ -n "$held" ] && [ "$(helper_pid "$held")" != "$HELD" ]; then
                        # The capture is held for a signature at or past the
                        # capture point: only the maintainer at the Mac can
                        # release it (#206). The helper --held names was
                        # reported already, so the watch goes on for it.
                        out=$(printf 'blocked signing approval%s\nreading %s\nneeds biometric approval at the Mac: %s\nhelper %s\nafter %s' \
                            "${out#working}" "$(printf '%s\n' "$reading" | head -n 1)" "$held" \
                            "$(helper_pid "$held")" "$(date +%s)")
                    fi
                fi
            fi ;;
    esac
    waits=""
    parked=""
    case $out in
        done* | "blocked question"*)
            parked=$(parked_on "$(session_id_of "$1")")
            [ -n "$parked" ] || waits=$(waiting_on "$(session_id_of "$1")") ;;
    esac
    if [ -n "$parked" ]; then
        out=$(printf '%s\nquestion %s' "$(printf '%s\n' "$out" | sed '1s/.*/parked/')" "$parked")
    elif [ -n "$waits" ]; then
        out=$(printf '%s\nneeds %s' "$(printf '%s\n' "$out" | sed '1s/.*/blocked input needed/')" "$waits")
    else
        case $out in
            "blocked question"*)
                if ends_unasked "$(session_id_of "$1")"; then
                    out=$(printf '%s\nnote claude agents said blocked' "$(printf '%s\n' "$out" | sed '1s/.*/done/')")
                fi ;;
        esac
        case $out in
            "blocked signing approval"*) ;;
            blocked*)
                job="$CLAUDE_CONFIG_DIR/jobs/$ID/state.json"
                if [ -f "$job" ]; then
                    needs=$(jq -r '.needs // empty' "$job" 2>/dev/null)
                    [ -z "$needs" ] || out=$(printf '%s\nneeds %s' "$out" "$needs")
                fi ;;
        esac
    fi
    # A blocked input needed counts only when a `Waiting on:` line made it:
    # one claude agents names is a prompt mid-turn, not a turn that ended.
    signing=""
    case $out in
        done* | "blocked question"*) signing=$(signing_wait "$(pid_of "$1")") ;;
        "blocked input needed"*) [ -z "$waits" ] || signing=$(signing_wait "$(pid_of "$1")") ;;
    esac
    if [ -n "$signing" ]; then
        out=$(printf '%s\nneeds biometric approval at the Mac: %s\nhelper %s\nafter %s' \
            "$(printf '%s\n' "$out" | sed -e '1s/.*/blocked signing approval/' \
                -e 's/^needs /note after the approval it waits on /')" \
            "$signing" "$(helper_pid "$signing")" "$(date +%s)")
    fi
    if [ -n "$WAIT_BLOCKED" ]; then
        case $out in
            "blocked signing approval"* | "blocked permission prompt"*) ;;
            blocked*)
                sid=$(session_id_of "$1")
                if turn_ended "$sid"; then
                    out=$(printf '%s\n%s' "$out" "$(waited_note "$sid")")
                fi ;;
        esac
    fi
    if [ -n "$made" ]; then
        # Any worktree or branch line is a move, but for the worker's own
        # park while it is still working: a turn that ended on anything but
        # `Parked:` (parked, which no move changes) left it for no park.
        moves=$(printf '%s\n' "$made" | grep -E '^(worktree|branch) ')
        case $out in
            working*) [ -z "$own_park" ] || moves=$(printf '%s\n' "$moves" | grep -Fvx "$own_park") ;;
        esac
        if [ -n "$moves" ]; then
            case $out in
                working* | done* | capture-due*) out=$(printf '%s\n' "$out" | sed '1s/.*/moved/') ;;
            esac
        fi
        out=$(printf '%s\n%s' "$out" "$made")
    fi
    printf '%s\n' "$out"
}

# FACTS_JQ: the session's last message, built as last-message.sh builds it
# (with --after, from text stamped at or after it), and the background
# commands and async agents it started that have not finished, as zone.sh
# reads them (background.sh), as {text, pending}; unsettled checks which of
# those may still run (background_live).
FACTS_JQ="$AFTER_JQ$background_defs"'
    [.[] | select((.isSidechain // false) | not)] as $main
    | {text: ([$main | to_entries[] | select(.value.type == "assistant" and (.value | not_before))
               | {key: (.value.message.id // "row \(.key)"),
                  text: [.value.message.content[]? | objects | select(.type == "text") | .text // empty]}]
              | reduce .[] as $r ([];
                  if length > 0 and .[-1].key == $r.key then .[-1].text += $r.text else . + [$r] end)
              | [.[] | select(.text | length > 0) | .text | join("\n\n")] | last // ""),
       pending: (background_pending | unique_by(.id))}'

# unsettled <report lines> <facts json>: why a done is not settled, or
# empty when it is.
unsettled() {
    if [ -z "$SINCE" ]; then
        echo "no snapshot given, so its commits are not counted"; return
    fi
    cwd=$(printf '%s\n' "$1" | sed -n 's/^cwd //p')
    if [ "$cwd" != "$DIR" ]; then
        echo "it runs in ${cwd:-no folder}, not $DIR"; return
    fi
    base=$(sed -n 's/^head //p' "$SINCE")
    if [ -z "$base" ]; then
        echo "the snapshot holds no head line, so its commits are not counted"; return
    fi
    if ! n=$(git -C "$DIR" rev-list --count "$base..HEAD" 2>/dev/null); then
        echo "its commits since $base were not read"; return
    fi
    if [ "$n" -eq 0 ]; then
        echo "no new commits since $(printf '%.7s' "$base")"; return
    fi
    running=$(background_live "$(printf '%s' "$2" | jq -c '.pending')")
    if [ -n "$running" ]; then
        echo "background task $running still running at the turn end"; return
    fi
    text=$(printf '%s' "$2" | jq -r .text)
    if [ -z "$text" ]; then
        echo "no last message found"; return
    fi
    if jq -en --arg t "$text" "$QUESTION_JQ"'$t | asks' >/dev/null 2>&1; then
        echo "its last message asks a question"; return
    fi
}

# verdict <report lines> <agents json>: the report as it is without
# --detail; with it, the report and the last message written to DETAIL and
# the verdict printed, as the header says.
verdict() {
    [ -n "$DETAIL" ] || { printf '%s\n' "$1"; return; }
    facts='{"text":"","pending":[]}'
    t=$(transcript_of "$(session_id_of "$2")")
    if [ -n "$t" ]; then
        facts=$(jq -s "$FACTS_JQ" --arg after "$AFTER" "$t" 2>/dev/null) ||
            facts='{"text":"","pending":[]}'
    fi
    if ! (: >"$DETAIL") 2>/dev/null; then
        printf '%s\nnote the detail file %s was not written\n' "$1" "$DETAIL"
        return
    fi
    { printf '%s\nmessage:\n' "$1"; printf '%s' "$facts" | jq -r .text; } >"$DETAIL"
    # Only a block whose needs line is the job's question (`needs answer: `)
    # reads block.questions: one named by a `Waiting on:` line, a permission
    # prompt or a signing hold is not that question, whatever state.json
    # still holds.
    asked=""
    if printf '%s\n' "$1" | grep -q '^needs answer: '; then
        asked=$(asked_questions "$CLAUDE_CONFIG_DIR/jobs/$ID/state.json")
        [ -z "$asked" ] || printf '%s\n' "$asked" >>"$DETAIL"
    fi
    message=""
    case $1 in
        done*)
            if [ -z "$CAPTURE" ]; then
                why=$(unsettled "$1" "$facts")
                if [ -z "$why" ]; then
                    printf '%s\n' "$1" | grep -v '^note claude agents '
                    printf 'detail %s\n' "$DETAIL"
                    return
                fi
                printf '%s\nunsettled: %s\n' "$1" "$why"
            else
                printf '%s\n' "$1"
            fi
            message=1 ;;
        "blocked question"*)
            printf '%s\n' "$1"
            printf '%s\n' "$1" | grep -q '^needs ' || message=1 ;;
        *) printf '%s\n' "$1" ;;
    esac
    [ -z "$CAPTURE" ] || message=1
    [ -z "$asked" ] || printf 'note the whole question, with every option and its description, is in the detail file\n'
    printf 'detail %s\n' "$DETAIL"
    [ -n "$message" ] || return 0
    printf 'message:\n'
    printf '%s' "$facts" | jq -r '.text[0:3000],
        if (.text | length) > 3000 then "(cut at 3000 characters; the whole message is in the detail file)" else empty end'
}

# returned <report lines>: with --dir, append `ID <time> <state>` to the
# checkout's mp-supervise-watched, as the header says. It prints nothing on
# stdout and never fails the watch: an unwritten record is a note on stderr.
returned() {
    [ -n "$DIR" ] || return 0
    if ! watched=$(records_path "$DIR" mp-supervise-watched); then
        printf "note the watch's return was not recorded: %s is not in a git checkout\n" "$DIR" >&2
        return 0
    fi
    if ! records_watched_write "$watched" "$ID" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" 2>/dev/null; then
        printf "note the watch's return was not recorded in %s, so record.sh will read the watch time as unknown\n" "$watched" >&2
    fi
    return 0
}

# finish_watch: end the polling loop on this poll's report.
finish_watch() { returned "$out"; verdict "$out" "$list"; exit 0; }

if [ -n "$FILE" ]; then
    [ -f "$FILE" ] || { printf 'Error: no such file: %s\n' "$FILE" >&2; exit 1; }
    list=$(command cat "$FILE")
    out=$(report "$list") || { printf 'Error: not a JSON array: %s\n' "$FILE" >&2; exit 1; }
    verdict "$out" "$list"
    exit 0
fi

start=$(date +%s)
stall_size=""
stall_since=$start
block_seen=""
block_size=""
block_since=$start
prompt_since=""
prompt_needs=""
worked=""
hung=0
while :; do
    # A read past agents.sh's limit is one failed poll, read again at the
    # next; agents_tries in a row is a failed read (#240).
    list=$(agents_list); rc=$?
    if [ "$rc" -eq 124 ]; then
        hung=$((hung + 1))
        if [ "$hung" -ge "$(agents_tries)" ]; then
            printf 'Error: claude agents --json --all did not answer in %ss, %s times in a row\n' "$(agents_limit)" "$hung" >&2
            exit 1
        fi
        sleep "$INTERVAL"
        continue
    fi
    hung=0
    if [ "$rc" -ne 0 ]; then
        printf 'Error: claude agents --json --all failed\n' >&2
        exit 1
    fi
    out=$(report "$list") || { printf 'Error: claude agents --json --all printed no JSON array\n' >&2; exit 1; }
    now=$(date +%s)
    case $out in
        working*)
            sid=$(session_id_of "$list")
            size=$(transcript_size "$sid")
            if [ -z "$size" ]; then
                stall_size="" stall_since=$now
            elif [ -n "$(signing_wait "$(pid_of "$list")")" ]; then
                # A signing helper still waiting holds the transcript
                # steady: the second watch after a blocked signing
                # approval waits for it, not a hang (#196).
                stall_size=$size stall_since=$now
            elif [ -n "$(background_of "$sid")" ]; then
                # So does a background command or async agent the worker
                # started and waits on, such as the full suite (#295),
                # unless a command has run past --background-limit with
                # no new transcript row in that time (#309). That reads
                # the transcript's age, not the last poll's size, so it
                # runs from the first poll.
                stall_size=$size stall_since=$now
                runaway=$(runaway_of "$sid" "$now")
                if [ -n "$runaway" ]; then
                    out=$(printf '%s\n%s\n' "$(printf '%s\n' "$out" | sed '1s/.*/hang/')" "$runaway")
                fi
            elif [ "$size" != "$stall_size" ]; then
                stall_size=$size stall_since=$now
            elif [ $((now - stall_since)) -ge "$STALL" ]; then
                out=$(printf '%s\n' "$out" | sed '1s/.*/hang/')
                out=$(printf '%s\nnote its transcript has not grown in %ss\n' "$out" "$((now - stall_since))")
            fi ;;
    esac
    case $out in
        working*) worked=1 ;;
        "blocked signing approval"*) finish_watch ;;
        blocked*)
            # With --wait-blocked, a block mid-turn is waited on while its
            # transcript grows; report() added the note to one whose turn
            # ended. A permission prompt is waited on for --prompt-limit.
            [ -n "$WAIT_BLOCKED" ] || finish_watch
            sid=$(session_id_of "$list")
            size=$(transcript_size "$sid")
            still=0
            case $out in
                "blocked permission prompt"*)
                    still=$PROMPT_LIMIT
                    needs=$(printf '%s\n' "$out" | sed -n 's/^needs //p')
                    # A second prompt: the worker went on, or was blocked on
                    # something else, or the needs line changed. An empty
                    # one says nothing, since an answer can clear it before
                    # the list leaves blocked.
                    [ -z "$worked" ] || finish_watch
                    if [ -z "$prompt_since" ]; then
                        [ -z "$block_seen" ] || finish_watch
                        prompt_since=$now
                    elif [ -n "$needs" ] && [ -n "$prompt_needs" ] && [ "$needs" != "$prompt_needs" ]; then
                        finish_watch
                    elif [ $((now - prompt_since)) -ge $((2 * PROMPT_LIMIT)) ]; then
                        out=$(printf '%s\nnote still blocked; the same prompt has shown for %ss while its transcript grew' "$out" "$((now - prompt_since))")
                        finish_watch
                    fi
                    [ -z "$needs" ] || prompt_needs=$needs ;;
                *) ! turn_ended "$sid" || finish_watch ;;
            esac
            if [ -z "$block_seen" ] || [ "$size" != "$block_size" ]; then
                block_seen=1 block_size=$size block_since=$now
            elif [ $((now - block_since)) -ge "$still" ]; then
                out=$(printf '%s\nnote still blocked; its transcript has not grown in %ss' "$out" "$((now - block_since))")
                finish_watch
            fi ;;
        *) finish_watch ;;
    esac
    if [ $((now - start)) -ge "$TIMEOUT" ]; then
        verdict "$out" "$list"
        exit 124
    fi
    sleep "$INTERVAL"
done
