#!/bin/sh
# supervise-read-only.test.sh -- tests for the PreToolUse hook that keeps an
# attended session read-only in a checkout a supervised worker holds (#76).
#
# Runs the command string from hooks.json, as Claude Code does, with a
# PreToolUse payload on stdin, CLAUDE_CODE_SESSION_ATTENDED set as Claude
# Code sets it, and CLAUDE_PLUGIN_ROOT pointed at this checkout. The worker's
# marker is the file launch.sh writes in the repo's main git folder
# (marker.sh's marker_path). Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/supervise-read-only.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
hooks="$root/plugins/mp-ported-skills/hooks/hooks.json"
export CLAUDE_PLUGIN_ROOT="$root/plugins/mp-ported-skills"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# Every variable the hook reads, set or unset here; git reads no global or
# system config.
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT CLAUDE_CODE_SESSION_ATTENDED
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'command rm -rf "$work"' EXIT
cd "$work" || exit 1

entry='.hooks.PreToolUse[] | select(.hooks[0].command | test("supervise-read-only"))'
hook_cmd=$(jq -r "$entry | .hooks[0].command" "$hooks")

# A Project checkout a worker holds, a second checkout nobody holds, and a
# linked worktree of the first, which the hook does not hold.
project="$work/project"
other="$work/other"
for d in "$project" "$other"; do
    git init -q -b main "$d"
    git -C "$d" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m seed
done
mkdir -p "$project/sub"
git -C "$project" worktree add -q "$work/linked" -b linked
echo c2a368ee >"$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-worker)"

run() { # <attended> <cwd> <tool> <tool_input json>: the hook's full output
    payload=$(jq -cn --arg cwd "$2" --arg tool "$3" --argjson input "$4" \
        '{hook_event_name:"PreToolUse",session_id:"s1",cwd:$cwd,permission_mode:"default",tool_name:$tool,tool_input:$input}')
    if [ "$1" = unset ]; then
        printf '%s' "$payload" | (unset CLAUDE_CODE_SESSION_ATTENDED; sh -c "$hook_cmd")
    else
        printf '%s' "$payload" | (CLAUDE_CODE_SESSION_ATTENDED="$1"; export CLAUDE_CODE_SESSION_ATTENDED; sh -c "$hook_cmd")
    fi
}
decide() { run "$@" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
bash_in() { # <cwd> <command>: the decision on an attended Bash call
    decide 1 "$1" Bash "$(jq -cn --arg c "$2" '{command:$c}')"
}
edit() { # <tool> <cwd> <path>: the decision on an attended file edit
    case $1 in
        NotebookEdit) decide 1 "$2" "$1" "$(jq -cn --arg p "$3" '{notebook_path:$p,new_source:"x"}')" ;;
        *) decide 1 "$2" "$1" "$(jq -cn --arg p "$3" '{file_path:$p,content:"x"}')" ;;
    esac
}

# File edits in the held checkout are refused, whatever the session's folder.
check "Edit in the checkout" "deny" "$(edit Edit "$project" "$project/README")"
check "Write in the checkout" "deny" "$(edit Write "$project" "$project/new.txt")"
check "NotebookEdit in the checkout" "deny" "$(edit NotebookEdit "$project" "$project/n.ipynb")"
check "Write to a new folder in the checkout" "deny" "$(edit Write "$project" "$project/a/b/new.txt")"
check "Edit by a relative path" "deny" "$(edit Edit "$project/sub" "../README")"
check "Edit from a parent folder" "deny" "$(edit Edit "$work" "$project/README")"
check "Edit elsewhere" "" "$(edit Edit "$project" "$other/README")"
check "Write outside any repo" "" "$(edit Write "$project" "$work/scratch.txt")"
check "Edit in a linked worktree of the repo" "" "$(edit Edit "$project" "$work/linked/README")"

# State-changing git commands in the held checkout are refused.
for sub in commit merge rebase checkout switch reset stash; do
    check "git $sub in the checkout" "deny" "$(bash_in "$project" "git $sub x")"
done
check "git stash push" "deny" "$(bash_in "$project" 'git stash push -m wip')"
check "git with options before the subcommand" "deny" "$(bash_in "$project" 'git -c user.name=x commit -m m')"
check "git -C into the checkout" "deny" "$(bash_in "$work" "git -C $project commit -m m")"
check "git -C relative into the checkout" "deny" "$(bash_in "$work" 'git -C project commit -m m')"
check "cd into the checkout first" "deny" "$(bash_in "$work" "cd $project && git commit -m m")"
check "from a subfolder" "deny" "$(bash_in "$project/sub" 'git commit -am m')"
check "in a compound command" "deny" "$(bash_in "$project" 'git status; git reset --hard')"
check "env-prefixed" "deny" "$(bash_in "$project" 'GIT_EDITOR=true git rebase --continue')"
check "command git" "deny" "$(bash_in "$project" 'command git switch main')"
check "absolute path to git" "deny" "$(bash_in "$project" '/usr/bin/git merge x')"
check "sh -c" "deny" "$(bash_in "$project" "sh -c 'git commit -m m'")"
check "if/then" "deny" "$(bash_in "$project" 'if true; then git commit -m m; fi')"
check "a loop body" "deny" "$(bash_in "$project" 'for f in a; do git reset --hard; done')"
check "brace group" "deny" "$(bash_in "$project" '{ git stash; }')"
check "bare git stash" "deny" "$(bash_in "$project" 'git stash')"
check "nice" "deny" "$(bash_in "$project" 'nice -n 5 git commit -m m')"
check "timeout" "deny" "$(bash_in "$project" 'timeout 30 git rebase main')"
check "xargs" "deny" "$(bash_in "$project" 'echo main | xargs git checkout')"

# A command after a `}` or a `]]` that is a word of its own, or after a
# redirection, is seen (#346): refused with a git command that changes
# state, allowed with one that reads. COMMAND stands for the git command.
while IFS= read -r shape; do
    check "refused: $shape" "deny" "$(bash_in "$project" "${shape%%COMMAND*}git commit -m x${shape#*COMMAND}")"
    check "allowed with git status: $shape" "" "$(bash_in "$project" "${shape%%COMMAND*}git status${shape#*COMMAND}")"
done <<'EOF'
if [[ a == a ]] then COMMAND; fi
{ true } always { COMMAND }
if { true } then COMMAND; fi
{ { true } } always { COMMAND }
>/dev/null COMMAND
2>/dev/null COMMAND
> /dev/null COMMAND
2>&1 COMMAND
&>/dev/null COMMAND
if true; then >/dev/null COMMAND; fi
>| /dev/null COMMAND
>|/dev/null COMMAND
>! /dev/null COMMAND
</dev/null 2>&1 >>/dev/null COMMAND
<<- E COMMAND
command 2>/dev/null COMMAND
if true; then>/dev/null COMMAND; fi
if true; then 2>/dev/null COMMAND; fi
timeout 5 2> /dev/null COMMAND
timeout 5>/dev/null 10 COMMAND
env -u>/dev/null X COMMAND
nice -n 2>/dev/null 5 COMMAND
nice -n 10> /dev/null COMMAND
echo a | xargs 2> /dev/null COMMAND
EOF
# A redirection attached to git's own words, or between them, is cut out
# (#352). SUB stands for the subcommand.
while IFS= read -r shape; do
    check "refused: $shape" "deny" "$(bash_in "$project" "${shape%%SUB*}commit${shape#*SUB}")"
    check "allowed with status: $shape" "" "$(bash_in "$project" "${shape%%SUB*}status${shape#*SUB}")"
done <<'EOF'
git SUB>/dev/null
git SUB</dev/null>>/dev/null
git 2>/dev/null SUB -m x
git 2> /dev/null SUB -m x
git>/dev/null SUB -m x
git 2>&1>/dev/null SUB -m x
git >! /dev/null SUB -m x
git <<- E SUB -m x
git <<! SUB -F -
git -c user.name="A <a@b>" SUB -m x
git -c 2>/dev/null a=b SUB -m x
git -C>/dev/null . SUB -m x
git -c x="a>b" SUB
git -c x="<a>" SUB
git -c x="a>" SUB>/dev/null
git -c x="a>" 2>/dev/null SUB
git -c x="a>" 2> /dev/null SUB
EOF
# `git stash list` and `show` are reads wherever the redirection stands, and
# any other stash is not.
while IFS= read -r c; do
    check "allowed: $c" "" "$(bash_in "$project" "$c")"
done <<'EOF'
git stash list>/dev/null
git stash show>/dev/null
git stash>/dev/null list
git stash> /dev/null list
git stash 2>/dev/null list
git -c x="a b" 2>/dev/null stash >/dev/null list
git -c x="a b" stash>/dev/null 2>/dev/null list
git stash 2> /dev/null show -p
EOF
while IFS= read -r c; do
    check "refused: $c" "deny" "$(bash_in "$project" "$c")"
done <<'EOF'
git stash>/dev/null
git stash 2>/dev/null
git stash > list
git stash> list
git stash >! list
git stash>/dev/null push
git stash >"a list"
git stash >a\ list
git stash >${x:-a list }
EOF
# The `&` of a redirection is no separator, and one beside it still is.
check "a pipe after 2>&1" "" "$(bash_in "$project" 'git status 2>&1 | head')"
check "git log with stderr dropped" "" "$(bash_in "$project" 'git log 2>/dev/null')"
check "git words after a redirection's &" "" "$(bash_in "$project" 'echo a &>/dev/null git commit')"
check "git stash list with &> attached" "" "$(bash_in "$project" 'git stash list&>/dev/null')"
check "git stash with &> attached" "deny" "$(bash_in "$project" 'git stash&>/dev/null')"
check "git commit with &>> attached" "deny" "$(bash_in "$project" 'git commit&>>/dev/null')"
check "cd with &> attached" "deny" "$(bash_in "$work" "cd $project&>/dev/null && git commit -m x")"
# Each reading follows its own `cd`.
check "cd with a redirection attached" "deny" "$(bash_in "$work" "cd $project>/dev/null; git commit -m x")"
check "cd with a redirection before its folder" "deny" "$(bash_in "$work" "cd 2>/dev/null $project; git commit -m x")"
check "a cd only the second reading sees" "deny" "$(bash_in "$project" 'if true; then>/dev/null cd /tmp | git commit -m x; fi')"
check "a cd elsewhere with a redirection attached" "" "$(bash_in "$project" "cd $other>/dev/null; git commit -m x")"
for sep in '&&' '&' '|'; do
    check "a zsh number glob before $sep" "deny" "$(bash_in "$project" "echo f<->$sep git commit -m x")"
done
# A `cd` seen only after one of these is followed, and does not hide a later
# git command from the folder before it.
check "cd into the checkout after a redirection" "deny" "$(bash_in "$work" ">/dev/null cd $project; git commit -m x")"
check "cd into the checkout after a ]]" "deny" "$(bash_in "$work" "if [[ a == a ]] then cd $project; fi; git commit -m x")"
check "a cd that is an argument after ]]" "deny" "$(bash_in "$project" 'echo ]] cd /tmp; git commit -m x')"
check "a cd in quoted text after }" "deny" "$(bash_in "$project" 'echo "{ a } cd /tmp"; git commit -m x')"
check "a cd after a redirection, in a pipe" "deny" "$(bash_in "$project" '2>/dev/null cd /tmp | git commit -m x')"
check "a background & after 2>&1" "deny" "$(bash_in "$project" 'sleep 1 2>&1& git commit -m x')"
check "a background & after an escaped >" "deny" "$(bash_in "$project" 'echo \>& git commit -m x')"
check "&& before a redirection" "deny" "$(bash_in "$project" 'true &&>/dev/null git commit -m x')"

# A long command is read well inside the hook's 5-second timeout, past which
# Claude Code runs it. The scan starts a process only for a line with a `cd` or
# a `git -C`, so 4,000 others, which took the one before #352 about 10 seconds,
# leave room for a loaded machine. So do thousands of redirections on one line.
lines=$(awk 'BEGIN { for (i = 0; i < 4000; i++) print "echo a" i " >/dev/null" }')
start=$(date +%s)
check "a long command" "deny" "$(bash_in "$project" "$lines
git commit -m x")"
check "many redirections on a line" "deny" "$(bash_in "$project" "$(awk 'BEGIN { for (i = 0; i < 12000; i++) printf ">f " }')git commit -m x")"
took=$(($(date +%s) - start))
check "a long command is read in time" "under 5s" "$([ "$took" -lt 5 ] && echo 'under 5s' || echo "${took}s")"

# Reads, gh and the supervise scripts still run.
check "git status" "" "$(bash_in "$project" 'git status')"
check "git log" "" "$(bash_in "$project" 'git log --oneline -5')"
check "git diff" "" "$(bash_in "$project" 'git diff HEAD~1')"
check "git stash list" "" "$(bash_in "$project" 'git stash list')"
check "git stash show" "" "$(bash_in "$project" 'git stash show -p')"
check "git worktree list" "" "$(bash_in "$project" 'git worktree list')"
check "gh issue view" "" "$(bash_in "$project" 'gh issue view 76 --json title,body,comments')"
check "gh issue comment" "" "$(bash_in "$project" 'gh issue comment 76 --body-file r.md')"
check "a supervise script" "" "$(bash_in "$project" "sh $CLAUDE_PLUGIN_ROOT/skills/supervise/scripts/watch.sh --id c2a368ee --dir $project")"
check "claude stop" "" "$(bash_in "$project" 'claude stop c2a368ee')"
check "a commit message naming a refused command" "" "$(bash_in "$project" 'git log --grep "git commit"')"
check "git -C another checkout" "" "$(bash_in "$project" "git -C $other commit -m m")"
check "cd to another checkout first" "" "$(bash_in "$project" "cd $other && git commit -m m")"
check "git commit in another checkout" "" "$(bash_in "$other" 'git commit -m m')"
check "git commit in a linked worktree" "" "$(bash_in "$work/linked" 'git commit -m m')"
# A linked worktree of a held Project is not held, though its marker sits in
# the main git folder it shares (#287): a worktree has its own files and its
# own branch, so the maintainer can keep working there during a run
# (#293, #298). The main checkout stays held from a session in the worktree.
mkdir -p "$work/linked/sub"
check "a session in a linked worktree: Write there" "" "$(edit Write "$work/linked" "$work/linked/new.txt")"
check "a session in a linked worktree: git commit from a subfolder" "" "$(bash_in "$work/linked/sub" 'git commit -m m')"
check "a session in a linked worktree: git switch there" "" "$(bash_in "$work/linked" 'git switch -c other')"
check "a session in a linked worktree: Edit in the main checkout is refused" "deny" \
    "$(edit Edit "$work/linked" "$project/README")"
check "a session in a linked worktree: git -C the main checkout is refused" "deny" \
    "$(bash_in "$work/linked" "git -C $project commit -m m")"

# The refusal names the worker, claude attach, and how to clear a stale
# marker.
reason=$(run 1 "$project" Bash '{"command":"git commit -m m"}' | jq -r '.hookSpecificOutput.permissionDecisionReason // empty')
check "refusal names the worker and how to clear its marker" \
    "Background worker c2a368ee holds the checkout $project, so this session stays read-only there until it stops (#76): no file edits and no git commit, merge, rebase, checkout, switch, reset or stash. Open the worker with \`claude attach c2a368ee\`. If it has stopped, clear its marker: sh '$CLAUDE_PLUGIN_ROOT/skills/supervise/scripts/release.sh' --dir '$project' --id c2a368ee" \
    "$reason"

# Worker sessions (unattended) are unaffected; a session that does not say
# is attended.
check "unattended: Edit allowed" "" "$(decide 0 "$project" Edit "$(jq -cn --arg p "$project/README" '{file_path:$p}')")"
check "unattended: git commit allowed" "" "$(decide 0 "$project" Bash '{"command":"git commit -m m"}')"
check "attended unset: git commit refused" "deny" "$(decide unset "$project" Bash '{"command":"git commit -m m"}')"

# Without a marker, nothing is refused.
command rm -f "$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
check "no marker: Edit allowed" "" "$(edit Edit "$project" "$project/README")"
check "no marker: git commit allowed" "" "$(bash_in "$project" 'git commit -m m')"

# The matcher names the four tools the hook reads.
check "matcher" "Edit|Write|NotebookEdit|Bash" "$(jq -r "$entry | .matcher" "$hooks")"
check "timeout set" "5" "$(jq -r "$entry | .hooks[0].timeout" "$hooks")"

echo "supervise-read-only: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
