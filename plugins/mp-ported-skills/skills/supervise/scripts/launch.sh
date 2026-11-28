#!/bin/sh
# launch.sh -- start /implement #N as a background session in a Project, and
# confirm the session got what it was launched with.
#
# Runs `claude --bg --model MODEL [--effort LEVEL] [--add-dir DIST] --disallowedTools DENY
# --no-chrome --settings '{"worktree":{"bgIsolation":"none"}}' --append-system-prompt
# GRANTS --name NAME --permission-mode auto '/mattpocock-skills:implement #N'` in DIR with
# CLAUDE_CONFIG_DIR set explicitly, so the session runs under this profile
# whatever the shell would pick for DIR. Then reads the job's state.json,
# which the background service writes under that config dir, and checks that
# the session runs under the same config dir, in DIR itself (not a worktree),
# in auto mode, without EnterWorktree, with the background worktree guard
# off, with its grants text, under NAME, at LEVEL when one was given, and
# without the tools in DENY or Claude in Chrome. A session that fails a check is stopped.
# Prints the session's short id.
#
# Just before the launch it records what the worker's protected files hold
# (protected.sh, #190), under the id once claude prints it, so actions.sh
# can report a change to one that the edit hook could not see. A record it
# could not take is a `note:` line on stderr; the launch goes on, and the
# report says the files were not checked.
#
# EnterWorktree is denied because /implement workers called it on their own,
# after launch, and committed on a worktree branch nobody pushed. The deny
# reaches a background session. Checked live with Claude Code 2.1.285: two
# `claude --bg --model claude-sonnet-5 [--disallowedTools EnterWorktree]
# --permission-mode auto` sessions, each told to call ToolSearch with
# "select:EnterWorktree". With the flag it returned "No matching deferred
# tools found"; without it, the EnterWorktree schema. The flagged job's
# respawnFlags began ["--disallowedTools","EnterWorktree", ...]. The flag
# takes a list, so it comes before another option, never right before the
# prompt, which it would swallow as a tool name.
#
# DENY is EnterWorktree and the tools a worker never uses: Artifact
# (publishing a page is a shared action, and its description cost a worker
# 11.4k tokens of context before its first step), Workflow (it needs the
# user's opt-in, and a worker has no user), ScheduleWakeup (only /loop uses
# it) and SendFeedback (its drafts wait for a user who never sees a
# worker's session). --no-chrome drops Claude in Chrome, which drives the
# user's own browser and has nobody to watch it. Together they cut a
# worker's context at its first call from 64.8k to 45.3k tokens, measured
# live with Claude Code 2.1.289 (docs/research/worker-fixed-load.md, #130).
# Checked live: the job's respawnFlags recorded the comma-joined list as
# one value and --no-chrome, and ToolSearch for "select:EnterWorktree"
# still returned "No matching deferred tools found".
#
# The guard is off because, from Claude Code 2.1.286, the background service
# refuses a session's edits in the shared checkout until it isolates in a
# worktree, and a worker denied EnterWorktree made one with `git worktree add`
# from Bash instead, keeping its cwd in DIR (#83). Checked live with 2.1.286:
# three such sessions in scratch repos, each told to create and commit a file.
# With no setting the first Write was refused and the session committed in a
# worktree it made; with --settings '{"worktree":{"bgIsolation":"none"}}', or
# the same in the repo's .claude/settings.local.json, it wrote and committed
# on main in the folder. --settings is used because it leaves the Project's
# files alone and the job's respawnFlags record it, so it can be confirmed.
#
# The profile may list instruction files a worker does without (#133), such
# as rules that govern only an attended or supervising session: one path or
# glob per line in $CLAUDE_CONFIG_DIR/mp-supervise-worker-excludes, relative
# to $CLAUDE_CONFIG_DIR unless absolute or starting ~/. They join bgIsolation in --settings as
# claudeMdExcludes, which a session's --settings adds to the profile's own
# list rather than replacing (measured in #130, docs/research/worker-fixed-load.md),
# and the job's respawnFlags must record them. The list comes from the
# profile because the public plugin cannot name its private files; a missing
# file, or one with no paths, leaves the settings as they were.
#
# An environment variable meant for the worker goes in an "env" block in
# --settings, never in the shell before `claude --bg`: the background service
# starts the session, so a variable set on the launching command does not
# reach it or its hooks. Checked live (#62): a SessionStart hook in the worker
# recorded a variable set before `claude --bg` as unset, and one passed as
# --settings '{"env":{...}}' as 1.
#
# The worker is told its Project's standing grants (#88) in an
# --append-system-prompt: each shared action grant.sh finds granted on the
# default branch as committed on origin (never DIR's working tree or local
# commits), that a granted one goes ahead without asking, and that any other
# ends its turn on one `Waiting on:` line naming it, which watch.sh's `needs`
# line can carry. Without it, workers asked before every push, as /implement
# and the maintainer's rules say, and the run stalled at blocked with a grant
# in place. With a push grant, it is also told to push before the capture
# the supervisor sends, and that the capture's own commits are covered only
# when the grant's note names them (#131). Since the auto-mode classifier
# can refuse a granted action anyway, it is told to take each once and wait
# on a refusal, and, with those grants, to expect one for its first push and
# how to post a comment (#225). Checked live with 2.1.286: a
# `claude --bg` session given --append-system-prompt replied with a codeword
# only that text held, and its job's respawnFlags began with the flag and its
# text, so it can be confirmed.
#
# The same text tells the worker how to read files without paying for them
# twice (#134): the #132 worker printed a 34KB SKILL.md with two scripts in
# one cat, which came back saved to a file over the output limit, and read it
# twice more; it printed resume.sh in three calls. The state.json check
# covers this line with the grants.
#
# Usage:
#   launch.sh --dir DIR --ticket N [--model MODEL] [--effort LEVEL] [--continue START [--dist-start DIST_START]]
#
# --continue starts a worker that continues ticket N after an earlier
# worker's zone capture (#60): its prompt tells /implement that the commits
# since START and the capture's notes on the ticket are the work so far, and
# its name ends `#N (continued)`. START is the first worker's start, a
# commit in DIR. --dist-start, only with --continue and a Distribution
# repo, is the first worker's start there, a commit in that repo: the prompt
# names its commits since then as work so far too, and a parked worker
# resets that repo to it (#263).
#
# With issue-comment and sub-issue both granted, the worker is told to park
# its ticket rather than wait when it reaches a decision only the maintainer
# can make (#158): its work on a local branch parked-N, its checkout reset
# to the commit it started from (START with --continue, else DIR's HEAD at
# launch), a capture (/mp-ported-skills:capturing) run first, so its commits
# go on parked-N and the question stays the ticket's newest comment, a comment
# opening with park.sh's heading, the ticket moved to the end of its
# parent's order, and a last line `Parked: <question>`, which watch.sh reads
# as parked; /supervise sends no capture after it. A wait /supervise asks the maintainer about (a
# push, an issue comment, a new issue) is not parked. Without both grants
# the worker ends as before. In a Distribution repo it parks the same way,
# back to that repo's HEAD at launch, or with --continue DIST_START, or
# with --continue alone its upstream, since the first worker's start there
# is not known.
#
# MODEL defaults to claude-sonnet-5 and must support auto mode, so a Haiku
# model is refused. LEVEL is one of claude's effort levels (low, medium,
# high, xhigh, max); without it the session runs at the model's default.
# The job's respawnFlags record --effort, so it can be confirmed: checked
# live with 2.1.286, a `claude --bg --model claude-opus-5-5 --effort medium`
# job's flags read ["--model","claude-opus-5-5","--effort","medium", ...]. MP_SUPERVISE_WAIT: seconds to wait for the job's
# state.json (default 20).
#
# The worker is named `worker@#N » <repo> (<tag>) » <ticket title>` with
# --name, cut to 80 characters, so `claude agents` and the Claude app tell
# workers apart (#103): without it, Claude Code named every worker from its
# first prompt, the same for every ticket. It takes the form the session-title
# hook gives sessions (#171), and the tag is the hook's, session_tag in
# scripts/session-tag.sh: the profile's session-tag file's first line, or the
# profile's name. A --continue worker reads `worker@#N (continued) » ...`.
# The app adds the machine's name, so the name leaves it out. The title comes
# from `gh issue view` in DIR; when that fails, the name is
# `worker@#N » <repo> (<tag>)` and a note says so. Checked
# live with 2.1.288: a `claude --bg --name` session's SessionStart title hook
# (MP_SESSION_TITLE) wrote its own title first, then the name was written
# over it, and it stayed the last custom-title in the transcript; the job's
# state.json recorded the name in .name and --name in respawnFlags, so it can
# be confirmed; a stop and a flagless `claude --bg --resume`, as resume.sh
# runs, woke the session "with its saved options (..., --name)" and kept the
# name, in .name and in `claude agents`. The hook also fires on /clear and
# fork; whether it then replaces the name is unchecked. The `backgrounded`
# line then ends ` · <name>`, and with FORCE_COLOR set its id is colored, so
# both are read past.
#
# Before launching, it checks that DIR is a git checkout, in the main
# checkout rather than a linked worktree (main-checkout.sh, #79), on its
# default branch with a clean tree and no other live background session in it
# (#76), and that its repo holds docs/agents/issue-tracker.md and
# docs/agents/triage-labels.md (#140). It reports those and
# docs/agents/supervision.md on origin's default branch, present or not, on
# `setup:` lines on stderr. Once the session passes its checks, it writes
# the session's id to the marker
# `git rev-parse --git-path mp-supervise-worker`, which keeps an attended
# session read-only in the checkout (scripts/supervise-read-only.sh) until
# release.sh removes it.
#
# A Project that names a Distribution repo in docs/agents/distribution-repo.md
# on origin (distribution.sh, #125) has it checked the same way, each error
# naming it, and refused when it is missing, not a repo's top, a linked
# worktree or the Project's own repo (distribution_check, shared with
# push.sh and resuming's state.sh, #209). It is also refused when this
# profile's .claude.json has not recorded it as trusted (distribution_trusted,
# #268), since claude --bg refuses an untrusted --add-dir folder and prints
# no session id; the error names the one-time trust step.
# The worker still runs in DIR, so `gh` reads the Project's tracker; it is
# told the repo's path in its --append-system-prompt and given --add-dir
# with it, which the job's respawnFlags must record. Checked live with
# Claude Code 2.1.292: a `claude --bg --add-dir <repo> --settings
# '{"worktree":{"bgIsolation":"none"}}' --permission-mode auto` session in
# another folder wrote a file in <repo> and committed it there, and its
# job's respawnFlags began ["--add-dir","<repo>", ...]. The same session
# without --add-dir also committed in a repo under /tmp, so the flag is the
# access the launch declares and checks, not one auto mode was seen to
# require. The marker is written in both repos, each naming the other on
# its second line, so the read-only hook holds the supervisor out of both.
# The grants text then names distribution-push, the grant a push in that
# repo needs (#141), and the Waiting on line for that push.
#
# Exits 0 launched and confirmed; 1 not launched; 2 launched, failed a check
# and stopped.

set -u
. "$(dirname -- "$0")/marker.sh"
. "$(dirname -- "$0")/agents.sh"
. "$(dirname -- "$0")/live.sh"
. "$(dirname -- "$0")/park.sh"
. "$(dirname -- "$0")/own-repo.sh"
. "$(dirname -- "$0")/protected.sh"
. "$(dirname -- "$0")/distribution-repo.sh"
. "$(dirname -- "$0")/tracker.sh"
. "$(dirname -- "$0")/ticket.sh"
. "$(dirname -- "$0")/../../../scripts/session-tag.sh"

DIR=""
TICKET=""
MODEL="claude-sonnet-5"
EFFORT=""
CONTINUE=""
DIST_CONTINUE=""

need_value() { [ $# -ge 2 ] || { printf 'Error: %s needs a value\n' "$1" >&2; exit 1; }; }
while [ $# -gt 0 ]; do
    case "$1" in
        --dir)    need_value "$@"; DIR="$2"; shift 2 ;;
        --ticket) need_value "$@"; TICKET="$2"; shift 2 ;;
        --model)  need_value "$@"; MODEL="$2"; shift 2 ;;
        --effort) need_value "$@"; EFFORT="$2"; shift 2 ;;
        --continue) need_value "$@"; CONTINUE="$2"; shift 2 ;;
        --dist-start) need_value "$@"; DIST_CONTINUE="$2"; shift 2 ;;
        --help)
            printf 'Usage: launch.sh --dir DIR --ticket N|SLUG#NN [--model MODEL] [--effort LEVEL] [--continue START [--dist-start DIST_START]]\n'
            printf 'Starts /mattpocock-skills:implement #N (or SLUG#NN on Local Markdown) as a background session in DIR. Outputs: its short id\n'
            exit 0 ;;
        *) printf 'Unknown option: %s\n' "$1" >&2; exit 1 ;;
    esac
done

fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
[ -n "$DIR" ] || fail "--dir is required"
[ -d "$DIR" ] || fail "not a directory: $DIR"
ticket_kind "$TICKET" >/dev/null ||
    fail "--ticket needs an issue number or a <feature-slug>#<NN> id, not '$TICKET'"
REF=$(ticket_ref "$TICKET")
KEY=$(ticket_key "$TICKET")
case $MODEL in
    *haiku*) fail "$MODEL has no auto mode, so its session would stop at the first permission prompt; use a model that supports auto mode" ;;
esac
case $EFFORT in
    '' | low | medium | high | xhigh | max) ;;
    *) fail "--effort is low, medium, high, xhigh or max, not '$EFFORT'" ;;
esac
[ -z "$DIST_CONTINUE" ] || [ -n "$CONTINUE" ] ||
    fail "--dist-start goes with --continue, the first worker's start in the Distribution repo; not launched"
GUARD_OFF='{"worktree":{"bgIsolation":"none"}}'
UNUSED="Artifact Workflow ScheduleWakeup SendFeedback"
DENY="EnterWorktree,$(printf '%s' "$UNUSED" | tr ' ' ',')"
CONFIG="${CLAUDE_CONFIG_DIR:-}"
[ -n "$CONFIG" ] || fail "CLAUDE_CONFIG_DIR is not set, so the session's profile cannot be pinned"
[ -d "$CONFIG" ] || fail "CLAUDE_CONFIG_DIR is not a directory: $CONFIG"
CONFIG=$(CDPATH= cd -- "$CONFIG" && pwd -P)
DIR=$(CDPATH= cd -- "$DIR" && pwd -P)

set -- "$CONFIG"/plugins/cache/*/mattpocock-skills/*/skills/*/implement/SKILL.md
[ -f "$1" ] || fail "mattpocock-skills:implement is not installed under $CONFIG/plugins/cache; install mattpocock-skills first"

# The entry check (#76): the checkout is on its default branch, its tree is
# clean, and no other background session is live in it, so the worker
# starts where its commits belong and alone. check_repo <dir> <label> runs
# it on one repo, its errors naming the repo as <label><dir>, its state read
# as resuming's state.sh reads it (distribution-repo.sh, #209). The Project
# folder is checked here for a git checkout and a linked worktree, and need
# not sit at its repo's top; the Distribution repo takes the same state
# checks (#125) after distribution_check, below, has checked its path.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
check_repo() {
    if [ -z "$2" ]; then
        git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || fail "$1 is not a git checkout; not launched"
        # A linked worktree is refused first (#79), whatever branch it
        # holds: a worktree can hold the default branch while the main
        # checkout is elsewhere.
        linked=$(sh "$SCRIPT_DIR/main-checkout.sh" "$1" </dev/null) || fail "$linked; not launched"
    fi
    distribution_state "$1" || fail "git status failed in $2$1, so its tree is unconfirmed; not launched"
    dirty=$distribution_dirty
    if [ "$dirty" -gt 0 ]; then
        [ "$dirty" = 1 ] && paths=path || paths=paths
        fail "$2$1 has uncommitted changes ($dirty $paths); commit or clear them before launching a worker there; not launched"
    fi
    default=$distribution_default
    [ "$distribution_branch" = "$default" ] || fail "$2$1 is on $distribution_branch, not the default branch $default; not launched"
}
check_repo "$DIR" ""
project_default=$default
PROMPT="/mattpocock-skills:implement $REF"
start=$(git -C "$DIR" rev-parse --short HEAD)
if [ -n "$CONTINUE" ]; then
    short=$(git -C "$DIR" rev-parse -q --verify --short "$CONTINUE^{commit}") ||
        fail "--continue needs a commit in $DIR, not '$CONTINUE'; not launched"
    start=$short
fi
top=$(git -C "$DIR" rev-parse --show-toplevel)

# The setup files a run relies on (#140), each reported on stderr as a
# `setup:` line before anything launches, a refusal included. The tracker
# docs, which resuming's state.sh reads for the tracker and its labels, are
# read at the repo's top in the working tree, which the check above found
# clean; a missing one refuses the launch, naming the command that writes it.
# supervision.md is read where grant.sh reads grants, origin's default branch
# (docs/adr/0005): without it there every shared action waits for approval,
# which is legal, so the launch goes on and its line says so. Each command
# named is user-invoked, so the line says the maintainer types it.
you_type="(you type it; user-invoked)"
missing=""
for f in docs/agents/issue-tracker.md docs/agents/triage-labels.md; do
    if [ -f "$top/$f" ]; then
        printf 'setup: %s present\n' "$f" >&2
    else
        printf 'setup: %s missing; /setup-matt-pocock-skills writes it %s\n' "$f" "$you_type" >&2
        missing="$missing${missing:+ and }$f"
    fi
done
SUPERVISION=docs/agents/supervision.md
if git -C "$DIR" cat-file -e "origin/${project_default}:$SUPERVISION" 2>/dev/null; then
    supervision="present on origin/$project_default"
elif git -C "$DIR" cat-file -e "HEAD:$SUPERVISION" 2>/dev/null; then
    supervision="committed here but not on origin/$project_default, so not yet in force: every shared action waits for approval until it is pushed"
else
    supervision="missing on origin/$project_default, so every shared action waits for approval; /setup-mp-ported-skills offers it $you_type"
fi
printf 'setup: %s %s\n' "$SUPERVISION" "$supervision" >&2
[ -z "$missing" ] ||
    fail "$top lacks $missing; /setup-matt-pocock-skills writes them $you_type; not launched"

# The tracker (#235), as resuming's state.sh reads it: GitHub takes an issue
# number, Local Markdown a <feature-slug>#<NN> id whose file must exist, and
# any other backend is refused, since its tickets cannot be read.
backend=$(tracker_backend "$top/docs/agents/issue-tracker.md")
case $backend in
    github | local) ;;
    *) fail "$top's docs/agents/issue-tracker.md names a tracker that is neither GitHub nor Local Markdown (backend $backend), so /supervise cannot read its tickets; not launched" ;;
esac
if ! why=$(ticket_check "$backend" "$TICKET"); then
    [ "$backend" = local ] && tname="a Local Markdown" || tname="a GitHub"
    fail "--ticket on $tname tracker needs $why; not launched"
fi
ticket_path=""
if [ "$backend" = local ]; then
    ticket_path=$(ticket_file "$top" "$TICKET") || fail "$ticket_path in $top; not launched"
fi

# The Distribution repo (#125), named on origin's default branch, read once
# here and kept for the run. distribution.sh passes its own notes (a copy
# only in the working tree) and errors to stderr.
DIST=$(sh "$SCRIPT_DIR/distribution.sh" --dir "$DIR" </dev/null) ||
    fail "distribution.sh failed, so the Distribution repo is unknown; not launched"
if [ -n "$DIST" ]; then
    # The path's checks are distribution-repo.sh's, shared with push.sh and
    # resuming's state.sh (#209); the words are this script's.
    if ! reason=$(distribution_check "$DIST" "$top"); then
        case $reason in
            missing) fail "Distribution repo $DIST, named in docs/agents/distribution-repo.md, is missing; not launched" ;;
            not-top) fail "Distribution repo $DIST is not a git checkout; not launched" ;;
            linked-worktree) fail "Distribution repo $DIST is a linked git worktree, not its repo's main checkout; name the main checkout in docs/agents/distribution-repo.md; not launched" ;;
            own-repo) fail "Distribution repo $DIST is the Project's own repo; name another repo in docs/agents/distribution-repo.md, or remove it; not launched" ;;
            *) fail "Distribution repo $DIST failed its path check ($reason); not launched" ;;
        esac
    fi
    check_repo "$DIST" "Distribution repo "
    # claude --bg refuses an --add-dir folder this profile has not trusted
    # (#268), after the setup lines and with no session id; refuse it here
    # instead, naming the one-time step.
    distribution_trusted "$DIST" "$CONFIG/.claude.json"
    case $? in
        0) ;;
        1) fail "Distribution repo $DIST is not trusted under this profile ($CONFIG), so claude --bg refuses its --add-dir; start \`claude\` there once with CLAUDE_CONFIG_DIR=$CONFIG and choose \"Yes, I trust this folder\", then launch again; not launched" ;;
        *) fail "jq could not read $CONFIG/.claude.json (not JSON, .projects not an object, or no jq), so whether Distribution repo $DIST is trusted is unknown; not launched" ;;
    esac
    dist_default=$default
    # Where a parked worker resets the Distribution repo (#158). A continued
    # worker resets to the first worker's start there when --dist-start names
    # it (#263); without it that start is not known, so it resets to the
    # upstream, which holds none of the ticket's unpushed work.
    dist_start=$(git -C "$DIST" rev-parse --short HEAD)
    [ -z "$CONTINUE" ] || dist_start="origin/$dist_default"
    if [ -n "$DIST_CONTINUE" ]; then
        dist_start=$(git -C "$DIST" rev-parse -q --verify --short "$DIST_CONTINUE^{commit}") ||
            fail "--dist-start needs a commit in Distribution repo $DIST, not '$DIST_CONTINUE'; not launched"
    fi
elif [ -n "$DIST_CONTINUE" ]; then
    fail "--dist-start given, but $DIR names no Distribution repo; not launched"
fi
if [ -n "$CONTINUE" ]; then
    work="Its commits since $start"
    [ -z "$DIST_CONTINUE" ] || work="$work, its commits since $dist_start in Distribution repo $DIST,"
    PROMPT="$PROMPT continues: an earlier worker on $REF passed its capture threshold, ran /mp-ported-skills:capturing and was stopped. $work and its capture's notes on $REF are the work so far: build on them and finish the ticket."
fi
default=$project_default

# Within agents.sh's time limit (#240).
list=$(export CLAUDE_CONFIG_DIR="$CONFIG"; agents_list 2>/dev/null); rc=$?
[ "$rc" -ne 124 ] ||
    fail "claude agents --json --all did not answer in $(agents_limit)s, so other sessions in $DIR are unknown; not launched"
[ "$rc" -eq 0 ] ||
    fail "claude agents --json --all failed, so other sessions in $DIR are unknown; not launched"
# Which sessions are live is live.sh's, shared with resume.sh and state.sh.
others=$(live_others "$list" "$DIR") ||
    fail "claude agents --json --all printed no list jq could read, so other sessions in $DIR are unknown; not launched"
[ -z "$others" ] || fail "another live background session in $DIR: $others; not launched"
if [ -n "$DIST" ]; then
    others=$(live_others "$list" "$DIST")
    [ -z "$others" ] || fail "another live background session in Distribution repo $DIST: $others; not launched"
fi
# The marker the read-only hook reads. One left by a worker that is no
# longer live (the check above found none) is stale and is replaced below.
marker=$(marker_path "$DIR")
[ -z "$DIST" ] || dist_marker=$(marker_path "$DIST")

# The standing grants, each as grant.sh cites it, from its source alone.
# On a Local Markdown tracker grant.sh answers a tracker action with exit 3
# (#234): the worker is told such a write is a commit, and the action is
# not listed as a grant. grant.sh exits 1 both for "not granted" and for
# an error, so its stderr tells them apart: an error stops the launch rather than reading as no
# grant, and a note (a grant committed only locally) is passed on.
errs=$(mktemp) || fail "mktemp failed, so the grants cannot be read; not launched"
granted=""
push_granted=""
checked_granted=""
comment_granted=""
sub_issue_granted=""
local_tracker=""
actions="push pr-create pr-merge issue-close issue-comment issue-create sub-issue label checked-push"
[ -z "$DIST" ] || actions="$actions distribution-push"
for action in $actions; do
    # Exit 3 (#234): a tracker action on a Local Markdown tracker is no
    # shared action, and its line is no citation.
    cited=$(sh "$SCRIPT_DIR/grant.sh" --dir "$DIR" --action "$action" </dev/null 2>"$errs")
    rc=$?
    [ "$rc" != 3 ] || local_tracker=1
    [ "$rc" = 0 ] &&
        granted="$granted
- $cited" && { [ "$action" != push ] || push_granted=1; } &&
        { [ "$action" != checked-push ] || checked_granted=1; } &&
        { [ "$action" != issue-comment ] || comment_granted=1; } &&
        { [ "$action" != sub-issue ] || sub_issue_granted=1; }
    if grep -q '^Error' "$errs"; then
        printf 'grant.sh: %s\n' "$(command cat "$errs")" >&2
        command rm -f "$errs"
        fail "grant.sh failed for $action, so the worker's grants are unknown; not launched"
    fi
    command cat "$errs" >&2
done
command rm -f "$errs"
pushes="push is git push"
[ -z "$DIST" ] || pushes="push is git push in this Project's repo, distribution-push is git push in its Distribution repo"
if [ -n "$granted" ]; then
    GRANTS="You are a supervised worker, launched by /supervise. This Project's standing grants, from docs/agents/supervision.md as committed on origin/$default ($pushes; pr-create, pr-merge, issue-close, issue-comment and issue-create are gh pr create, gh pr merge, gh issue close, gh issue comment and gh issue create (a create with --parent also needs sub-issue, and no grant covers one with --blocked-by or --blocking); sub-issue is a gh api POST to an issue's sub_issues or a PATCH to its sub_issues/priority, or gh issue edit with only --parent or --add-sub-issue; label is gh issue edit with only --add-label or --remove-label):$granted
A shared action one of these grants covers goes ahead without asking: when /implement or a capture reaches it, take it, and do not end your turn to ask first."
    [ -z "$push_granted" ] || GRANTS="$GRANTS
A granted push goes ahead as soon as its grant's conditions hold, before any capture: the supervisor sends /mp-ported-skills:capturing after your turn ends. A commit that capture makes is pushed under the push grant only when the grant's note names a capture's commits, as \`its capture's commits included\` does; otherwise end the capture's turn on \`Waiting on: git push origin $default\`."
    # checked-push (#188) is read only by the supervisor's Push on approval:
    # no command maps to it, so without a push grant the worker's push waits.
    [ -z "$checked_granted" ] || [ -n "$push_granted" ] || GRANTS="$GRANTS
checked-push is the supervisor's grant, not yours: it covers no push of yours. End your turn on \`Waiting on: git push origin $default\` as with no push grant; /supervise pushes after your turn ends, without asking when every check passes."
    # The auto-mode classifier judges a granted action on its own (#225,
    # docs/research/classifier-granted-actions.md): since 2026-11-12 it
    # refused every worker's first granted push, whatever its form, and the
    # same push went through after the supervisor's answer; granted
    # comments, nearly all as --body-file, passed 91 of the 96 the
    # classifier judged, its refusals in the same form as calls that passed.
    GRANTS="$GRANTS
The auto-mode classifier can still refuse a granted action, and a change of form has not got one through: a refused push sent again in the same turn, as is or in another form, was refused too. Take each granted action once, in its own Bash call. When one is refused, do not send it again or try another form: finish the rest of the work, then end your turn on \`Waiting on: <the command>\`, as for an action no grant covers, and /supervise answers it."
    [ -z "$push_granted" ] || GRANTS="$GRANTS
Expect that refusal for your first granted push, whatever its form: the same push has gone through after the supervisor's answer."
    [ -z "$comment_granted" ] || GRANTS="$GRANTS
Post a granted comment as \`gh issue comment N --body-file <file>\`, with the body written to the file first: that form goes through most of the time, and its refusals came in the same form as calls that went through. A refused comment waits like any other refused action, its \`Waiting on:\` line naming that command, and leave the file in place for Post on approval to post."
else
    GRANTS="You are a supervised worker, launched by /supervise. This Project grants no shared action: docs/agents/supervision.md, as committed on origin/$default, holds no standing grant."
fi
[ -z "$local_tracker" ] || GRANTS="$GRANTS
This Project's tracker is Local Markdown, so issue-close, issue-comment, issue-create, label and sub-issue are not shared actions here: a tracker write is an edit to a ticket file, committed like any other change and seen by nobody until git push, so make it and commit it without asking or waiting. A gh issue or gh api command is not a tracker write here, and no grant covers one."
GRANTS="$GRANTS
A shared action no grant covers (git push, gh pr create, gh pr merge, gh issue close, gh issue comment, gh issue create, a gh api link or reorder of a sub-issue, a gh issue edit) is not yours to take: do not take it or try it. Finish and commit the rest of the work, then end your turn with one line naming the action you wait on, as \`Waiting on: git push origin $default\`."
if [ "$backend" = local ]; then
    # On Local Markdown the park comment is a commit of the ticket file,
    # made after the reset so it stays on the default branch, and a
    # ticket has no order to move in (#235). Its form is park.sh's
    # park_local_def, which state.sh reads.
    parking=1
    GRANTS="$GRANTS
Park the ticket instead of waiting when you reach a decision only the maintainer can make: a spec question, or a shared action no grant covers other than a push, which /supervise asks the maintainer for after your turn ends. To park: commit any uncommitted work, then run /mp-ported-skills:capturing yourself, now and not after the park comment: /supervise sends no capture after a park, and the question must stay the ticket's newest comment, since a later comment re-arms the ticket. Then put your commits, the capture's included, on a local branch \`parked-$KEY\` (\`git branch parked-$KEY\`), and run \`git reset --hard $start\`, the commit you started from, so the checkout is clean for the next ticket. Push nothing while parking, under a push grant or not. Then add your question to $ticket_path as its last comment under \`## Comments\` (the heading added at the end when it has none): a block whose first line opens \`**YYYY-MM-DD.** **Parked.**\` with today's date in UTC, which names the branch and holds no \`#\`-heading. Commit that file alone, after the reset, so the comment stays on the default branch; the ticket is not moved. Then end your turn on one line, \`Parked: <your question>\`."
elif [ -n "$comment_granted" ] && [ -n "$sub_issue_granted" ]; then
    parking=1
    GRANTS="$GRANTS
Park the ticket instead of waiting when you reach a decision only the maintainer can make: a spec question, or a shared action no grant covers other than a push, an issue comment or a new issue, which /supervise asks the maintainer for after your turn ends. To park: commit any uncommitted work, then run /mp-ported-skills:capturing yourself, now and not after the park comment: /supervise sends no capture after a park, and the question must stay the ticket's newest comment, since a later comment re-arms the ticket. Then put your commits, the capture's included, on a local branch \`parked-$KEY\` (\`git branch parked-$KEY\`), and run \`git reset --hard $start\`, the commit you started from, so the checkout is clean for the next ticket. Push nothing while parking, under a push grant or not. Post your question on $REF under the issue-comment grant, as a comment whose first line is \`$park_heading\` and which names the branch. Move $REF to the end of its parent's open sub-issues under the sub-issue grant: \`gh api repos/{owner}/{repo}/issues/$TICKET/parent\` names the parent (with none, skip this), and a PATCH to the parent's sub_issues/priority with sub_issue_id set to $REF's id (the issue's \`id\` field, not its number) and after_id to the id of the last open child other than $REF moves it. Then end your turn on one line, \`Parked: <your question>\`."
else
    parking=""
fi
GRANTS="$GRANTS
Read each file once: read a large file (over about 20KB, or a long one such as a SKILL.md or a test file) with Read in ranges, or grep -n it first and read the range you need, never whole with cat; read one file per call, since a result over the output limit is saved to a file and has to be read again; and do not print a file you have already read in this session unless it has changed since."
# A worker that wanted the code before its change (a control run, a red
# check) made a worktree with `git worktree add`, and watch.sh's `moved`
# stopped the run mid-ticket (#213). The line sits just before the
# Distribution repo's "no new branch or worktree" line when there is one.
GRANTS="$GRANTS
For a copy of another commit (a control run, or a test shown failing on the code before your change), never run \`git worktree add\`: /supervise sees the new worktree and stops the run. Put one file back with \`git show <sha>:<path> > <path>\` and restore it after, or export the commit into a scratch folder under your job's directory, \$CLAUDE_JOB_DIR/tmp: \`mkdir -p <dir>; git -C <repo> archive <sha> | tar -x -C <dir>\`."
# The held close (#186, #217). On Local Markdown the close is the ticket
# file's Closed: line, which close.sh --pushed writes after the push
# (#235): the worker still names it as \`gh issue close <id>\`, the form
# Push on approval reads, and runs nothing.
if [ -z "$DIST" ]; then
    dist_close=""
elif [ "$backend" = local ]; then
    dist_close="Closing the ticket waits for the Distribution push (#186): while the Distribution repo holds commits its upstream lacks, do not add the Closed: line to $ticket_path. Name the close with the push only when the ticket's work is done, as \`Waiting on: git -C $DIST push origin $dist_default; gh issue close $TICKET\`, a line /supervise reads and runs no gh for; when work is left on the ticket, name the push alone, as \`Waiting on: git -C $DIST push origin $dist_default\` (#217). /supervise writes the Closed: line after the push lands."
else
    dist_close="Closing the ticket waits for the Distribution push, under an issue-close grant or not (#186): while the Distribution repo holds commits its upstream lacks, do not close it. Name the close with the push only when the ticket's work is done, as \`Waiting on: git -C $DIST push origin $dist_default; gh issue close $TICKET\`; when work is left on the ticket, name the push alone, as \`Waiting on: git -C $DIST push origin $dist_default\` (#217). /supervise closes the ticket after the push lands."
fi
[ -z "$DIST" ] || GRANTS="$GRANTS
This Project's code lives in its Distribution repo, $DIST, named in docs/agents/distribution-repo.md. Make the ticket's code changes and commits there, by path (\`git -C $DIST\`), on its current branch, with no new branch or worktree; read the ticket and the Project's docs from this folder.
A push in the Distribution repo is covered only by a distribution-push grant, never by push (#141). With none, do not push it: end your turn on \`Waiting on: git -C $DIST push origin $dist_default\`, or, when this Project's push waits too, on \`Waiting on: git push origin $default; git -C $DIST push origin $dist_default\`.
$dist_close"
[ -z "$DIST" ] || [ -z "$parking" ] || GRANTS="$GRANTS
When you park, park the Distribution repo the same way: put its commits on a local branch \`parked-$KEY\` there (\`git -C $DIST branch parked-$KEY\`), run \`git -C $DIST reset --hard $dist_start\`, and name both branches in the comment."

# The worker's name (#103, #171), in characters, not bytes, whatever the
# locale.
NAME="worker@$REF"
[ -z "$CONTINUE" ] || NAME="$NAME (continued)"
NAME="$NAME » ${top##*/} ($(session_tag "$CONFIG"))"
NAME_MAX=80
if [ "$backend" = local ]; then
    # The file's `# ` title line (#235), with no gh call.
    title=$(ticket_title "$top/$ticket_path")
    if [ -n "$title" ]; then NAME="$NAME » $title"
    else printf "note: %s has no \`# \` title line, so the worker's name leaves out the ticket's title\n" "$ticket_path" >&2; fi
elif title=$(cd "$DIR" && gh issue view "$TICKET" --json title --jq .title </dev/null 2>&1); then
    [ -z "$title" ] || NAME="$NAME » $title"
else
    printf "note: gh issue view %s failed (%s), so the worker's name leaves out the ticket's title\n" \
        "$TICKET" "$(printf '%s\n' "$title" | head -n 1)" >&2
fi
if [ "$(printf '%s' "$NAME" | LC_ALL=en_US.UTF-8 wc -m)" -gt "$NAME_MAX" ]; then
    NAME="$(printf '%s' "$NAME" | LC_ALL=en_US.UTF-8 cut -c1-$((NAME_MAX - 3)) | sed 's/ *$//')..."
fi

# The profile's worker excludes (#133), one path or glob per line, relative
# to $CLAUDE_CONFIG_DIR unless absolute or starting ~/; blank lines and #
# comments are skipped.
# claudeMdExcludes takes absolute paths, so each is made absolute here. A
# literal path that names no file is noted, since it excludes nothing.
SETTINGS=$GUARD_OFF
EXCLUDES_FILE="$CONFIG/mp-supervise-worker-excludes"
excludes=""
if [ -f "$EXCLUDES_FILE" ]; then
    while IFS= read -r p || [ -n "$p" ]; do
        p=$(printf '%s' "$p" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        case $p in
            '' | '#'*) continue ;;
            /*) ;;
            '~/'*) p="$HOME/${p#'~/'}" ;;
            *) p="$CONFIG/$p" ;;
        esac
        case $p in
            *[*?[]*) ;;
            *) [ -e "$p" ] || printf 'note: %s, listed in %s, does not exist\n' "$p" "$EXCLUDES_FILE" >&2 ;;
        esac
        excludes="$excludes$p
"
    done <"$EXCLUDES_FILE"
fi
if [ -n "$excludes" ]; then
    SETTINGS=$(jq -cn --argjson g "$GUARD_OFF" --arg x "$excludes" '$g + {claudeMdExcludes: ($x | rtrimstr("\n") | split("\n"))}') ||
        fail "jq could not build the worker's settings from $EXCLUDES_FILE; not launched"
    n=$(printf '%s' "$excludes" | grep -c '^')
    [ "$n" = 1 ] && paths=path || paths=paths
    printf 'note: the worker leaves out the %s instruction %s listed in %s\n' "$n" "$paths" "$EXCLUDES_FILE" >&2
fi

set -- --model "$MODEL"
[ -z "$EFFORT" ] || set -- "$@" --effort "$EFFORT"
# --add-dir takes a list, so another option follows it.
[ -z "$DIST" ] || set -- "$@" --add-dir "$DIST"
# The protected files before the worker can touch them, renamed to the id
# below.
pending=$(protected_record_path "$CONFIG" "pending-$$")
protected_why=$(protected_record "$DIR" "$CONFIG" "$pending" 2>&1 >/dev/null) ||
    printf "note: the worker's protected files were not recorded in %s%s, so its report cannot check them\n" \
        "$pending" "${protected_why:+ ($protected_why)}" >&2
out=$(cd "$DIR" && CLAUDE_CONFIG_DIR="$CONFIG" claude --bg "$@" \
    --disallowedTools "$DENY" --no-chrome --settings "$SETTINGS" \
    --append-system-prompt "$GRANTS" --name "$NAME" --permission-mode auto \
    "$PROMPT" </dev/null 2>&1)
esc=$(printf '\033')
id=$(printf '%s\n' "$out" | sed "s/$esc\[[0-9;]*m//g" |
    sed -n 's/^backgrounded · \([0-9a-f][0-9a-f]*\)\( · .*\)\{0,1\}$/\1/p' | head -n 1)
if [ -z "$id" ]; then
    rm -f "$pending"
    printf 'Error: claude --bg printed no session id:\n%s\n' "$out" >&2
    exit 1
fi
[ ! -f "$pending" ] || mv -f "$pending" "$(protected_record_path "$CONFIG" "$id")" ||
    printf "note: the worker's protected-file record %s was not named for %s, so its report cannot check them\n" "$pending" "$id" >&2

# A session that fails a check is stopped, not removed, so its transcript
# stays for reading.
reject_as() {
    CLAUDE_CONFIG_DIR="$CONFIG" claude stop "$id" </dev/null >/dev/null 2>&1
    printf 'Error: %s; stopped it\n' "$1" >&2
    exit 2
}
reject() { reject_as "session $id $1"; }

job="$CONFIG/jobs/$id/state.json"
wait=${MP_SUPERVISE_WAIT:-20}
waited=0
until jq -e .cwd "$job" >/dev/null 2>&1; do
    [ "$waited" -lt "$wait" ] ||
        reject_as "no job state for session $id under $CONFIG/jobs after ${wait}s, so its profile is unconfirmed"
    sleep 1
    waited=$((waited + 1))
done

got=$(jq -r '.providerEnv.CLAUDE_CONFIG_DIR // "(none recorded)"' "$job")
[ "$got" = "$CONFIG" ] || reject "runs under config $got, not $CONFIG"
tree=$(jq -r '.worktreePath // empty' "$job")
[ -z "$tree" ] || reject "was placed in worktree $tree, not $DIR"
got=$(jq -r .cwd "$job")
[ "$got" = "$DIR" ] || reject "runs in $got, not $DIR"
jq -e '.respawnFlags as $f | [range(0; ($f | length) - 1)]
        | any(. as $i | $f[$i] == "--permission-mode" and $f[$i + 1] == "auto")' "$job" >/dev/null ||
    reject "is not in auto mode (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
jq -e '.respawnFlags as $f | [range(0; ($f | length) - 1)]
        | any(. as $i | $f[$i] == "--disallowedTools"
              and ($f[$i + 1] | split("[, ]+"; null) | index("EnterWorktree")) != null)' "$job" >/dev/null ||
    reject "can enter a worktree: EnterWorktree is not in its disallowed tools (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
jq -e '.respawnFlags as $f | [range(0; ($f | length) - 1)]
        | any(. as $i | $f[$i] == "--settings"
              and (($f[$i + 1] | try fromjson catch null) | .worktree.bgIsolation? == "none"))' "$job" >/dev/null ||
    reject "has the background worktree guard on, so its edits in $DIR would be refused: bgIsolation none is not in its settings (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
if [ -n "$excludes" ]; then
    jq -e --argjson s "$SETTINGS" '.respawnFlags as $f | [range(0; ($f | length) - 1)]
            | any(. as $i | $f[$i] == "--settings"
                  and (($f[$i + 1] | try fromjson catch null) | .claudeMdExcludes? == $s.claudeMdExcludes))' "$job" >/dev/null ||
        reject "loads the profile instructions listed in $EXCLUDES_FILE: its settings hold no claudeMdExcludes with them (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
fi
jq -e --arg g "$GRANTS" '.respawnFlags as $f | [range(0; ($f | length) - 1)]
        | any(. as $i | $f[$i] == "--append-system-prompt" and $f[$i + 1] == $g)' "$job" >/dev/null ||
    reject "was not told its Project's grants and how to read files: its flags hold no --append-system-prompt with them (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
# The name is a label for telling workers apart, not a check, so
# a name the job did not record is noted and the launch goes on (#107).
got=$(jq -r '.name // "(none recorded)"' "$job")
[ "$got" = "$NAME" ] || printf "note: session %s is named '%s', not '%s'\n" "$id" "$got" "$NAME" >&2
if [ -n "$EFFORT" ]; then
    jq -e --arg e "$EFFORT" '.respawnFlags as $f | [range(0; ($f | length) - 1)]
            | any(. as $i | $f[$i] == "--effort" and $f[$i + 1] == $e)' "$job" >/dev/null ||
        reject "does not run at effort $EFFORT (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
fi

kept=$(jq -r --arg u "$UNUSED" '.respawnFlags as $f
        | ([range(0; ($f | length) - 1) | select($f[.] == "--disallowedTools")
            | $f[. + 1] | split("[, ]+"; null)[]]) as $denied
        | [$u | split(" ")[] | select(. as $t | $denied | index($t) == null)] | join(" ")' "$job")
[ -z "$kept" ] ||
    reject "keeps tools a worker does not use: $kept not in its disallowed tools (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
jq -e '.respawnFlags | index("--no-chrome") != null' "$job" >/dev/null ||
    reject "has Claude in Chrome on: --no-chrome is not in its flags (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"

if [ -n "$DIST" ]; then
    jq -e --arg d "$DIST" '.respawnFlags as $f | [range(0; ($f | length) - 1)]
            | any(. as $i | $f[$i] == "--add-dir" and $f[$i + 1] == $d)' "$job" >/dev/null ||
        reject "cannot write in Distribution repo $DIST: --add-dir $DIST is not in its flags (its flags: $(jq -r '.respawnFlags // [] | join(" ")' "$job"))"
fi

# Each marker names the other repo on its second line, so release.sh clears
# both from the Project and the read-only hook's refusal in the Distribution
# repo names the Project folder to release. With no Distribution repo the
# Project's marker says so on a bare `distribution` line, which release.sh
# keeps for a resume after it (marker.sh, #164).
if [ -n "$DIST" ]; then
    marker_write "$dist_marker" "$id" project "$DIR" ||
        reject "could not write the marker $dist_marker, so Distribution repo $DIST is not held read-only"
    marker_write "$marker" "$id" distribution "$DIST" || {
        command rm -f "$dist_marker"
        reject "could not write the marker $marker, so this checkout is not held read-only"
    }
else
    marker_write "$marker" "$id" distribution || reject "could not write the marker $marker, so this checkout is not held read-only"
fi
echo "$id"
