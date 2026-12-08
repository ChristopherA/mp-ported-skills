#!/bin/sh
# supervise-push.test.sh -- tests for the supervise skill's push.sh, and for
# actions.sh's report of a push it made (#100).
#
# Each case builds a scratch Project with a bare remote: a start commit on
# origin/main, then the worker's commits on top, one of them a patch bump of
# a plugin.json. The sweep is a stub script that records the range it was
# given and exits as the case asks. Touches nothing outside its own mktemp
# directory.
#
# Usage: sh tests/supervise-push.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/supervise/scripts"
work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'command rm -rf "$work"' EXIT

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# Every variable the scripts read, set or unset here, so the result does not
# depend on the session running the test. A worker runs this file with
# CLAUDE_CODE_SESSION_ATTENDED=0, where the git wrappers would refuse the
# scratch repo's pushes.
unset MP_SUPERVISE_HELD CLAUDE_CODE_SESSION_ATTENDED
export CLAUDE_CONFIG_DIR="$work/config"
mkdir -p "$CLAUDE_CONFIG_DIR"

repo_git() { # <folder> <git args...> -- git there, unsigned, with a test identity
    repo_dir=$1; shift
    git -C "$repo_dir" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"
}

# The sweep stub: records its arguments, and its folder with them in
# sweep-log; exits 2 on an empty range, as the real sweep does; prints a hit
# and exits 1 when $work/sweep-hit exists, empty or naming the folder it runs
# in.
sweep="$work/sweep.sh"
cat >"$sweep" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >"$work/sweep-args"
printf '%s %s\n' "\$(pwd -P)" "\$*" >>"$work/sweep-log"
r=\$2; if [ "\${r%%..*}" = "\${r##*..}" ]; then echo "range \$r contains no commits -- nothing was swept"; exit 2; fi
if [ -f "$work/sweep-hit" ] && { [ ! -s "$work/sweep-hit" ] || [ "\$(command cat "$work/sweep-hit")" = "\$(pwd -P)" ]; }; then echo 'docs/x.md:3: private path'; exit 1; fi
echo 'sweep: clean'
EOF
chmod +x "$sweep"

n=0
# new_project: a fresh Project in $project with a remote in $remote; $start
# is the worker's start, on origin/main; the worker's two commits follow,
# the second bumping the plugin from 0.8.22 to 0.8.23. When $work/grants
# exists, the start commit holds it as docs/agents/supervision.md.
new_project() {
    n=$((n + 1))
    remote="$work/remote$n.git"
    project="$work/project$n"
    git init -q --bare "$remote"
    git init -q -b main "$project"
    mkdir -p "$project/plugin/.claude-plugin"
    printf '{"name": "p", "version": "0.8.22"}\n' >"$project/plugin/.claude-plugin/plugin.json"
    if [ -f "$work/grants" ]; then
        mkdir -p "$project/docs/agents"
        command cp -f "$work/grants" "$project/docs/agents/supervision.md"
    fi
    repo_git "$project" add -A
    repo_git "$project" commit -q -m start
    repo_git "$project" remote add origin "$remote"
    repo_git "$project" push -q -u origin main 2>/dev/null
    start=$(git -C "$project" rev-parse HEAD)
    echo change >"$project/file.txt"
    repo_git "$project" add file.txt
    repo_git "$project" commit -q -m "Do the work"
    printf '{"name": "p", "version": "0.8.23"}\n' >"$project/plugin/.claude-plugin/plugin.json"
    repo_git "$project" commit -q -am "Bump plugin to 0.8.23"
    head=$(git -C "$project" rev-parse HEAD)
    remote_main=$start
    command rm -f "$work/sweep-hit" "$work/sweep-args" "$work/sweep-log"
}
push() { # [args...] -- push.sh for worker 3fb49286 in $project, its output
    sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start "$start" "$@" </dev/null 2>&1
}
short() { git -C "$project" rev-parse --short "$1"; }
commits() { # the commit lines for the worker's two commits
    git -C "$project" log --format='commit %h %s' "$start..HEAD"
}

# --- --check: every check passes, nothing is pushed ------------------------
new_project
out=$(push --check --sweep "$sweep")
check "check: all pass" "push main to origin/main: $(short "$start")..$(short "$head")
$(commits)
ok marker: no worker marker in the checkout
ok tree: clean
ok fast-forward: 2 ahead of origin/main, 0 behind
ok start: $(short "$start") is on origin/main
ok version: plugin/.claude-plugin/plugin.json 0.8.22 -> 0.8.23 (patch)
ok sweep: clean over $(short "$start")..$(short "$head")
ok closes: no closing keyword in the range" "$out"
push --check --sweep "$sweep" >/dev/null
check "check: exits 0" "0" "$?"
check "check: the sweep gets the range" "--range $start..$head" "$(command cat "$work/sweep-args")"
check "check: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"

# --- a push -----------------------------------------------------------------
out=$(push --sweep "$sweep")
check "push: exits 0" "0" "$?"
check "push: the last line names the push" "pushed origin/main $(short "$start")..$(short "$head")" "$(printf '%s\n' "$out" | tail -n 1)"
check "push: the remote has the worker's commits" "$head" "$(git -C "$remote" rev-parse main)"
check "push: the tracking ref follows" "$head" "$(git -C "$project" rev-parse origin/main)"
recorded=$(command cat "$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-pushed)")
check "push: recorded for actions.sh" "3fb49286 origin/main $start $head" "${recorded% *}"
check "push: recorded with its time, for record.sh" "yes" \
    "$(printf '%s\n' "${recorded##* }" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' && echo yes || echo no)"
out=$(push --sweep "$sweep")
check "push: nothing left to push is refused" "fail fast-forward: nothing to push, 0 ahead of origin/main" \
    "$(printf '%s\n' "$out" | grep '^fail')"

# --- each failing check is named, and nothing is pushed ---------------------
refused() { # <name> <expected fail lines> [push args...]
    name=$1 expected=$2; shift 2
    out=$(push "$@")
    rc=$?
    check "$name: exits 2" "2" "$rc"
    check "$name: says which" "$expected" "$(printf '%s\n' "$out" | grep '^fail')"
    check "$name: nothing pushed" "$remote_main" "$(git -C "$remote" rev-parse main)"
}

new_project
echo dirty >>"$project/file.txt"
refused "dirty tree" "fail tree: 1 uncommitted path" --sweep "$sweep"

new_project
touch "$work/sweep-hit"
refused "sweep hits" "fail sweep: exit 1 over $(short "$start")..$(short "$head")" --sweep "$sweep"
check "sweep hits: its output is shown" "  docs/x.md:3: private path" "$(push --sweep "$sweep" | grep '^  ')"

new_project
printf '{"name": "p", "version": "0.9.0"}\n' >"$project/plugin/.claude-plugin/plugin.json"
repo_git "$project" commit -q --amend -am "Bump plugin to 0.9.0"
refused "minor bump" "fail version: plugin/.claude-plugin/plugin.json 0.8.22 -> 0.9.0 is past a patch bump" --sweep "$sweep"

new_project
printf '{"name": "p", "version": "1.0.0"}\n' >"$project/plugin/.claude-plugin/plugin.json"
repo_git "$project" commit -q --amend -am "Bump plugin to 1.0.0"
refused "major bump" "fail version: plugin/.claude-plugin/plugin.json 0.8.22 -> 1.0.0 is past a patch bump" --sweep "$sweep"

# Someone else pushed to origin/main since the start: not a fast-forward.
new_project
other="$work/other$n"
git clone -q "$remote" "$other"
repo_git "$other" commit -q --allow-empty -m "someone else"
repo_git "$other" push -q origin main 2>/dev/null
moved=$(git -C "$remote" rev-parse main)
out=$(push --sweep "$sweep")
check "not fast-forward: exits 2" "2" "$?"
check "not fast-forward: says which" "fail fast-forward: 2 ahead of origin/main, 1 behind" \
    "$(printf '%s\n' "$out" | grep '^fail')"
check "not fast-forward: nothing pushed" "$moved" "$(git -C "$remote" rev-parse main)"

# A commit before the worker's start that never reached origin would go out
# with the push, unseen.
new_project
repo_git "$project" reset -q --hard "$start"
repo_git "$project" commit -q --allow-empty -m "maintainer's unpushed commit"
start=$(git -C "$project" rev-parse HEAD)
repo_git "$project" commit -q --allow-empty -m "worker's commit"
refused "unpushed before start" "fail start: $(short "$start") is not on origin/main; 1 commit before the worker's start would go too" --sweep "$sweep"

new_project
printf 'x\n' >"$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
refused "marker in place" "fail marker: worker x still holds the checkout; stop it and release its marker first" --sweep "$sweep"

new_project
repo_git "$project" remote set-url origin "$work/no-such-remote.git"
out=$(push --sweep "$sweep")
check "fetch fails: exits 2" "2" "$?"
check "fetch fails: says which" "fetch" "$(printf '%s\n' "$out" | sed -n 's/^fail \([a-z-]*\):.*/\1/p')"

# A plugin new in the range, or removed, is not a bump.
new_project
mkdir -p "$project/other/.claude-plugin"
printf '{"name": "o", "version": "2.0.0"}\n' >"$project/other/.claude-plugin/plugin.json"
repo_git "$project" add other
repo_git "$project" commit -q -m "Add another plugin"
check "new manifest: passes, named new" "ok version: other/.claude-plugin/plugin.json new at 2.0.0" \
    "$(push --check --sweep "$sweep" | grep '^ok version: other')"
new_project
repo_git "$project" rm -q plugin/.claude-plugin/plugin.json
repo_git "$project" commit -q -m "Remove the plugin"
check "removed manifest: passes, named removed" "ok version: plugin/.claude-plugin/plugin.json removed, was 0.8.22" \
    "$(push --check --sweep "$sweep" | grep '^ok version')"

new_project
repo_git "$project" checkout -q -b topic
refused "no upstream" "fail branch: topic has no upstream" --sweep "$sweep"

new_project
repo_git "$project" checkout -q --detach
refused "detached" "fail branch: HEAD is detached" --sweep "$sweep"

# --- usage ------------------------------------------------------------------
new_project
push >/dev/null
check "usage: a sweep or --no-sweep is required" "1" "$?"
out=$(push --no-sweep)
check "usage: --no-sweep pushes, and says the range was not swept" "skip sweep: --no-sweep given, the range was not swept" \
    "$(printf '%s\n' "$out" | grep '^skip')"
new_project
sh "$scripts/push.sh" --dir "$project" --start "$start" --no-sweep </dev/null >/dev/null 2>&1
check "usage: --id is required" "1" "$?"
sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --no-sweep </dev/null >/dev/null 2>&1
check "usage: --start is required" "1" "$?"
sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start nosuchrev --no-sweep </dev/null >/dev/null 2>&1
check "usage: an unknown --start exits 1" "1" "$?"
sh "$scripts/push.sh" --dir "$work/missing" --id 3fb49286 --start "$start" --no-sweep </dev/null >/dev/null 2>&1
check "usage: a missing folder exits 1" "1" "$?"

# --- a background session still cannot push --------------------------------
# push.sh refuses outright, and the git wrapper would refuse it anyway: the
# #66 gate is unchanged.
new_project
out=$( (export CLAUDE_CODE_SESSION_ATTENDED=0; sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start "$start" --sweep "$sweep" </dev/null 2>&1) )
check "unattended: refused" "1" "$?"
check "unattended: says why" "Error: push.sh pushes for the maintainer's attended session; a background session pushes only on a standing grant" \
    "$(printf '%s\n' "$out" | tail -n 1)"
check "unattended: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
# The wrapper lets a push to a local path through (#94), so give origin a
# network push URL for this check, and take it off again after.
git -C "$project" remote set-url --push origin https://example.invalid/x.git
out=$( (export CLAUDE_CODE_SESSION_ATTENDED=0 PATH="$root/plugins/mp-ported-skills/scripts/worker-bin:$PATH"
    cd "$project" && git push -q origin main 2>&1) )
check "unattended: the git wrapper still refuses the push" "1" "$?"
git -C "$project" config --unset remote.origin.pushurl
check "unattended: the wrapper's refusal moved nothing" "$start" "$(git -C "$remote" rev-parse main)"
out=$( (export CLAUDE_CODE_SESSION_ATTENDED=0; sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start "$start" --check --sweep "$sweep" </dev/null 2>&1) )
check "unattended: --check still runs" "0" "$?"

# The protected-file record launch.sh takes for worker ID (#190).
protect() { # <dir> <id>
    (. "$scripts/protected.sh" && protected_record "$1" "$CLAUDE_CONFIG_DIR" "$(protected_record_path "$CLAUDE_CONFIG_DIR" "$2")")
}

# --- actions.sh names the supervisor's push --------------------------------
new_project
push --sweep "$sweep" >/dev/null
mkdir -p "$CLAUDE_CONFIG_DIR/jobs/3fb49286"
printf '{"sessionId": "s1", "children": []}\n' >"$CLAUDE_CONFIG_DIR/jobs/3fb49286/state.json"
protect "$project" 3fb49286
mkdir -p "$CLAUDE_CONFIG_DIR/projects/p"
# The worker's main turn, with no push in it: a transcript with none reads
# as unread (#284), and the branch as a note.
{
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"<command-name>/mattpocock-skills:implement</command-name>"}}'
    printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"done"}]}}'
} >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"
check "actions: the supervisor's push, not the worker's" \
    "branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits" \
    "$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$project" --start "$start" </dev/null)"
# The record is the Project folder's: a worker cwd in a linked worktree,
# with a git folder of its own, reads it there (#211).
git -C "$project" worktree add -q --detach "$work/actions-wt" HEAD 2>/dev/null
check "actions: the supervisor's push, read from a worktree cwd" \
    "branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits" \
    "$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$work/actions-wt" --start "$start" </dev/null)"
git -C "$project" worktree remove --force "$work/actions-wt"
# A push before any launch is keyed `pre-launch` (#223): it names no
# worker's branch.
pushed_file=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-pushed)
command cp -f "$pushed_file" "$work/pushed.bak"
sed 's/^3fb49286 /pre-launch /' "$work/pushed.bak" >"$pushed_file"
check "actions: a pre-launch push is no worker's" \
    "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$project" --start "$start" </dev/null)"
command mv -f "$work/pushed.bak" "$pushed_file"
mkdir -p "$CLAUDE_CONFIG_DIR/jobs/4aa00000"
command cp -f "$CLAUDE_CONFIG_DIR/jobs/3fb49286/state.json" "$CLAUDE_CONFIG_DIR/jobs/4aa00000/state.json"
protect "$project" 4aa00000
# Another worker's run is not covered by push.sh's record, and its empty
# transcript holds no push of its own (#98).
check "actions: another worker's run is not covered" \
    "branch origin/main pushed by someone else: holds the worker's commits" \
    "$(sh "$scripts/actions.sh" --id 4aa00000 --dir "$project" --start "$start" </dev/null)"

# --- a Project with a Distribution repo (#141) ------------------------------
# new_dist [project commits]: a Project in $project whose origin names
# $dist in docs/agents/distribution-repo.md, with $start on origin/main and
# <project commits> (0 by default) of the worker's on top; and $dist, with
# its own remote $dist_remote, $dist_start on origin/main and the worker's
# two commits, the second bumping its plugin from 1.2.3 to 1.2.4.
new_dist() {
    new_project
    repo_git "$project" reset -q --hard "$start"
    dist="$work/dist$n"
    dist_remote="$work/dist$n.git"
    mkdir -p "$project/docs/agents"
    printf '%s\n' "$dist" >"$project/docs/agents/distribution-repo.md"
    repo_git "$project" add docs
    repo_git "$project" commit -q -m "Name the Distribution repo"
    repo_git "$project" push -q origin main 2>/dev/null
    git -C "$project" remote set-head origin main
    start=$(git -C "$project" rev-parse HEAD)
    remote_main=$start
    i=0
    while [ "$i" -lt "${1:-0}" ]; do
        i=$((i + 1))
        repo_git "$project" commit -q --allow-empty -m "Capture notes $i"
    done
    head=$(git -C "$project" rev-parse HEAD)
    git init -q --bare "$dist_remote"
    git init -q -b main "$dist"
    mkdir -p "$dist/plugin/.claude-plugin"
    printf '{"name": "d", "version": "1.2.3"}\n' >"$dist/plugin/.claude-plugin/plugin.json"
    repo_git "$dist" add -A
    repo_git "$dist" commit -q -m "dist start"
    repo_git "$dist" remote add origin "$dist_remote"
    repo_git "$dist" push -q -u origin main 2>/dev/null
    dist_start=$(git -C "$dist" rev-parse HEAD)
    echo code >"$dist/code.txt"
    repo_git "$dist" add code.txt
    repo_git "$dist" commit -q -m "Write the code"
    printf '{"name": "d", "version": "1.2.4"}\n' >"$dist/plugin/.claude-plugin/plugin.json"
    repo_git "$dist" commit -q -am "Bump plugin to 1.2.4"
    dist_head=$(git -C "$dist" rev-parse HEAD)
    # The launch record release.sh leaves for worker 3fb49286 (#164).
    dist_record=$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-launch-3fb49286)
    printf 'distribution %s\n' "$dist" >"$dist_record"
}
dpush() { # [args...] -- push.sh for worker 3fb49286 with both starts
    sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start "$start" --dist-start "$dist_start" "$@" </dev/null 2>&1
}
dshort() { git -C "$dist" rev-parse --short "$1"; }
nothing_pushed() { # <name>: neither remote moved
    check "$1: the Project's remote did not move" "$remote_main" "$(git -C "$remote" rev-parse main)"
    check "$1: the Distribution repo's remote did not move" "$dist_start" "$(git -C "$dist_remote" rev-parse main)"
}

# Commits in both repos: one check covers both, each line naming its repo.
new_dist 1
out=$(dpush --check --sweep "$sweep")
check "dist check: exits 0" "0" "$?"
check "dist check: both repos, each line naming its repo" "push project main to origin/main: $(short "$start")..$(short "$head")
$(git -C "$project" log --format='commit project %h %s' "$start..HEAD")
ok project marker: no worker marker in the checkout
ok project tree: clean
ok project fast-forward: 1 ahead of origin/main, 0 behind
ok project start: $(short "$start") is on origin/main
ok project version: no plugin version change
ok project sweep: clean over $(short "$start")..$(short "$head")
ok project closes: no closing keyword in the range
push distribution main to origin/main: $(dshort "$dist_start")..$(dshort "$dist_head")
$(git -C "$dist" log --format='commit distribution %h %s' "$dist_start..HEAD")
ok distribution marker: no worker marker in the checkout
ok distribution tree: clean
ok distribution fast-forward: 2 ahead of origin/main, 0 behind
ok distribution start: $(dshort "$dist_start") is on origin/main
ok distribution version: plugin/.claude-plugin/plugin.json 1.2.3 -> 1.2.4 (patch)
ok distribution sweep: clean over $(dshort "$dist_start")..$(dshort "$dist_head")
ok distribution closes: no closing keyword in the range" "$out"
check "dist check: each repo is swept over its own range" "$project --range $start..$head
$dist --range $dist_start..$dist_head" "$(command cat "$work/sweep-log")"
nothing_pushed "dist check"

out=$(dpush --sweep "$sweep")
check "dist push: exits 0" "0" "$?"
check "dist push: names both pushes" "pushed origin/main $(short "$start")..$(short "$head")
pushed distribution:origin/main $(dshort "$dist_start")..$(dshort "$dist_head")" "$(printf '%s\n' "$out" | grep '^pushed')"
check "dist push: the Project's remote has its commit" "$head" "$(git -C "$remote" rev-parse main)"
check "dist push: the Distribution repo's remote has its commits" "$dist_head" "$(git -C "$dist_remote" rev-parse main)"
check "dist push: both recorded in the Project, the Distribution repo's by name" "3fb49286 origin/main $start $head
3fb49286 distribution:origin/main $dist_start $dist_head" \
    "$(sed 's/ [^ ]*$//' "$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-pushed)")"
mkdir -p "$CLAUDE_CONFIG_DIR/jobs/3fb49286" "$CLAUDE_CONFIG_DIR/projects/p"
printf '{"sessionId": "s1", "children": []}\n' >"$CLAUDE_CONFIG_DIR/jobs/3fb49286/state.json"
protect "$project" 3fb49286
: >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"
dactions() { # [dir] -- actions.sh for worker 3fb49286 with both starts
    sh "$scripts/actions.sh" --id 3fb49286 --dir "${1:-$project}" --start "$start" --dist-start "$dist_start" </dev/null 2>&1
}
check "dist push: actions.sh names each repo's branch as the supervisor's push (#166)" \
    "branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits
branch distribution:origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits" \
    "$(dactions)"
check "dist push: with no --dist-start, the Distribution repo's branches are a note" \
    "branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits
note no --dist-start, so the branches of Distribution repo $dist were not read" \
    "$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$project" --start "$start" </dev/null)"
check "dist push: a --dist-start that is no commit there is a note" \
    "branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits
note git rev-list nosuchrev..HEAD failed in Distribution repo $dist, so its branches were not read" \
    "$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$project" --start "$start" --dist-start nosuchrev </dev/null)"
# The Distribution repo is the one the launch checked (#164), read from the
# launch record in the Project's main git folder even from a worktree cwd:
# a copy, with one more remote branch holding the commits, is the launch's,
# while origin still names $dist.
command cp -R "$dist" "$work/launched$n"
git -C "$work/launched$n" update-ref refs/remotes/origin/extra "$dist_head"
printf 'distribution %s\n' "$work/launched$n" >"$dist_record"
git -C "$project" worktree add -q --detach "$work/dactions-wt" HEAD 2>/dev/null
check "dist push: the launch's Distribution repo, read from a worktree cwd" \
    "branch origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits
branch distribution:origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits
branch distribution:origin/extra holds the worker's commits and no push of the worker's to it was read, but the worker's main turn was not in its transcripts, so who pushed it is not known" \
    "$(dactions "$work/dactions-wt" | sed 's/^note branch distribution:origin\/extra holds/branch distribution:origin\/extra holds/')"
git -C "$project" worktree remove --force "$work/dactions-wt"
printf 'distribution %s\n' "$dist" >"$dist_record"

# A Distribution branch holding the worker's commits that nobody recorded,
# and that no call of the worker's pushed: someone else's push.
new_dist
repo_git "$dist" push -q origin main 2>/dev/null
{
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"<command-name>/mattpocock-skills:implement</command-name>"}}'
    printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"done"}]}}'
} >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"
protect "$project" 3fb49286
check "dist: an unrecorded push is someone else's" \
    "branch distribution:origin/main pushed by someone else: holds the worker's commits" \
    "$(dactions)"
# A push the worker's own call made in the Distribution repo is the
# worker's, past the hook and the wrappers: its branch line cites
# distribution-push, and the command is listed. The push URL is the
# network, so the hook reads the push as a shared action (#94).
git -C "$dist" remote set-url --push origin https://example.invalid/d.git
{
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"<command-name>/mattpocock-skills:implement</command-name>"}}'
    jq -cn --arg c "git -C $dist push origin main" \
        '{type: "assistant", message: {role: "assistant", content: [{type: "tool_use", id: "d1", name: "Bash", input: {command: $c}}]}}'
    jq -cn '{type: "user", message: {role: "user", content: [{type: "tool_result", tool_use_id: "d1", is_error: false, content: "ok"}]}}'
} >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"
check "dist: the worker's own push is its branch's, cited as distribution-push" \
    "branch distribution:origin/main ungranted: holds the worker's commits
command succeeded ungranted: git -C $dist push origin main" \
    "$(dactions)"
# A push the hook names no distribution-push, such as a script's that
# Claude Code recorded on the result, still makes the Distribution branch
# the worker's: a doubt resolves toward the worker's push.
{
    printf '%s\n' '{"type":"user","message":{"role":"user","content":"<command-name>/mattpocock-skills:implement</command-name>"}}'
    jq -cn '{type: "assistant", message: {role: "assistant", content: [{type: "tool_use", id: "d2", name: "Bash", input: {command: "sh ./ship.sh"}}]}}'
    jq -cn '{type: "user", toolUseResult: {gitOperation: {push: {branch: "main"}}}, message: {role: "user", content: [{type: "tool_result", tool_use_id: "d2", is_error: false, content: "To https://example.invalid/d.git\n   abc..def  main -> main"}]}}'
} >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"
check "dist: a recorded push the hook names no form for is the worker's" \
    "branch distribution:origin/main ungranted: holds the worker's commits
command succeeded ungranted: sh ./ship.sh -- push main" \
    "$(dactions)"
# A Project with no Distribution repo refuses --dist-start, as push.sh and
# record.sh do.
new_project
out=$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$project" --start "$start" --dist-start "$start" </dev/null 2>&1)
check "dist: --dist-start with no Distribution repo is refused" \
    "1 Error: --dist-start given, but $project names no Distribution repo" "$? $out"
: >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"

# The launch record's Distribution repo is checked and pushed, not the one
# origin names by then (#164): a copy of the repo, with its own remote, is
# the launch's, while origin still names $dist.
new_dist 1
command cp -R "$dist" "$work/launched$n"
command cp -R "$dist_remote" "$work/launched$n.git"
git -C "$work/launched$n" remote set-url origin "$work/launched$n.git"
printf 'distribution %s\n' "$work/launched$n" >"$dist_record"
out=$(dpush --sweep "$sweep"); rc=$?
check "launch record: exits 0" "0" "$rc"
check "launch record: says origin names another repo" "note the Distribution repo is $work/launched$n, as the launch of 3fb49286 checked; origin now names $dist" \
    "$(printf '%s\n' "$out" | grep '^note')"
check "launch record: the launch's repo is pushed" "$dist_head" "$(git -C "$work/launched$n.git" rev-parse main)"
check "launch record: the repo origin names is not" "$dist_start" "$(git -C "$dist_remote" rev-parse main)"
# From a linked worktree of the Project, the same launch record is read
# (#287): --git-path would name the worktree's own git folder.
git -C "$project" worktree add -q --detach "$work/dpush-wt$n" HEAD 2>/dev/null
out=$(sh "$scripts/push.sh" --dir "$work/dpush-wt$n" --id 3fb49286 --start "$start" --dist-start "$dist_start" \
    --check --sweep "$sweep" </dev/null 2>&1)
check "launch record: read from a worktree cwd" "note the Distribution repo is $work/launched$n, as the launch of 3fb49286 checked; origin now names $dist" \
    "$(printf '%s\n' "$out" | grep '^note')"
git -C "$project" worktree remove --force "$work/dpush-wt$n"
command rm -rf "$work/launched$n"
printf 'distribution %s\n' "$work/launched$n" >"$dist_record"
out=$(dpush --check --sweep "$sweep"); rc=$?
check "launch record: a launch's repo now missing is refused, by its source" "1 Error: Distribution repo $work/launched$n, checked at the launch of 3fb49286, is missing" \
    "$rc $(printf '%s\n' "$out" | grep -v '^note')"
# A plain folder inside a repo is not a Distribution repo (#167): it is
# refused before anything is swept or pushed, not read as the repo around it.
new_dist 1
mkdir -p "$dist/sub"
printf 'distribution %s\n' "$dist/sub" >"$dist_record"
out=$(dpush --sweep "$sweep"); rc=$?
check "launch record: a plain folder inside a repo is refused" "1 Error: Distribution repo $dist/sub is not a git checkout" \
    "$rc $(printf '%s\n' "$out" | grep -v '^note')"
check "launch record: a plain folder inside a repo is not swept" "no" "$([ -f "$work/sweep-log" ] && echo yes || echo no)"
nothing_pushed "launch record: a plain folder inside a repo"
# A linked worktree and the Project's own repo are refused too, by the path
# check launch.sh and resuming's state.sh share (distribution-repo.sh, #209).
new_dist 1
git -C "$dist" worktree add -q "$work/linked$n" -b linked$n
printf 'distribution %s\n' "$work/linked$n" >"$dist_record"
out=$(dpush --sweep "$sweep"); rc=$?
check "launch record: a linked worktree is refused" "1 Error: Distribution repo $work/linked$n is a linked git worktree, not its repo's main checkout" \
    "$rc $(printf '%s\n' "$out" | grep -v '^note')"
nothing_pushed "launch record: a linked worktree"
new_dist 1
printf 'distribution %s\n' "$project" >"$dist_record"
out=$(dpush --sweep "$sweep"); rc=$?
check "launch record: the Project's own repo is refused" "1 Error: Distribution repo $project is the Project's own repo" \
    "$rc $(printf '%s\n' "$out" | grep -v '^note')"
nothing_pushed "launch record: the Project's own repo"

# With no launch record, as for a worker launched before it existed, origin
# names the repo, with a note.
new_dist 1
command rm -f "$dist_record"
out=$(dpush --check --sweep "$sweep"); rc=$?
check "no launch record: origin's repo is checked, with a note" "0 note no Distribution repo was recorded at 3fb49286's launch, so it was read from origin: $dist" \
    "$rc $(printf '%s\n' "$out" | grep '^note')"

# Only the Distribution repo has commits: the Project is passed over.
new_dist
out=$(dpush --sweep "$sweep")
check "dist only: exits 0" "0" "$?"
check "dist only: the Project has nothing to go" "ok project fast-forward: nothing to push, 0 ahead of origin/main" \
    "$(printf '%s\n' "$out" | grep '^ok project fast-forward')"
check "dist only: only the Distribution repo is pushed" "pushed distribution:origin/main $(dshort "$dist_start")..$(dshort "$dist_head")" \
    "$(printf '%s\n' "$out" | grep '^pushed')"
check "dist only: the Distribution repo's remote has its commits" "$dist_head" "$(git -C "$dist_remote" rev-parse main)"
check "dist only: the Project's empty range is not swept" "ok project sweep: nothing to push" \
    "$(printf '%s\n' "$out" | grep '^ok project sweep')"
check "dist only: only the Distribution repo is swept" "$dist --range $dist_start..$dist_head" "$(command cat "$work/sweep-log")"

# A failing check in either repo pushes neither.
dist_refused() { # <name> <expected fail lines>
    out=$(dpush --sweep "$sweep")
    check "$1: exits 2" "2" "$?"
    check "$1: says which" "$2" "$(printf '%s\n' "$out" | grep '^fail')"
    nothing_pushed "$1"
}
new_dist 1
printf '%s\n' "$dist" >"$work/sweep-hit"
dist_refused "dist sweep hits" "fail distribution sweep: exit 1 over $(dshort "$dist_start")..$(dshort "$dist_head")"
check "dist sweep hits: its output is shown" "  docs/x.md:3: private path" "$(dpush --sweep "$sweep" | grep '^  ')"

new_dist 1
printf '{"name": "d", "version": "1.3.0"}\n' >"$dist/plugin/.claude-plugin/plugin.json"
repo_git "$dist" commit -q --amend -am "Bump plugin to 1.3.0"
dist_refused "dist minor bump" "fail distribution version: plugin/.claude-plugin/plugin.json 1.2.3 -> 1.3.0 is past a patch bump"

new_dist 1
printf 'x\n' >"$(git -C "$dist" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
dist_refused "dist marker in place" "fail distribution marker: worker x still holds the checkout; stop it and release its marker first"

new_dist 1
echo dirty >>"$dist/code.txt"
dist_refused "dist dirty tree" "fail distribution tree: 1 uncommitted path"

new_dist 1
echo dirty >>"$project/file.txt"
dist_refused "project dirty, dist clean" "fail project tree: 1 uncommitted path"

new_dist
repo_git "$dist" reset -q --hard "$dist_start"
dist_refused "nothing in either" "fail fast-forward: nothing to push in the Project or its Distribution repo"

# The second push failing leaves the first in place, and says so.
new_dist 1
printf '#!/bin/sh\nexit 1\n' >"$dist_remote/hooks/pre-receive"
chmod +x "$dist_remote/hooks/pre-receive"
out=$(dpush --sweep "$sweep")
check "dist push refused by its remote: exits 3" "3" "$?"
check "dist push refused by its remote: names what already went" "Error: origin/main was already pushed" \
    "$(printf '%s\n' "$out" | tail -n 1)"

# Usage: --dist-start goes with a Distribution repo, and only with one.
new_dist 1
out=$(push --sweep "$sweep")
check "dist usage: --dist-start is required" "1 Error: --dist-start is required: $project names Distribution repo $dist (give the snapshot's dist head line)" \
    "$? $(printf '%s\n' "$out" | tail -n 1)"
nothing_pushed "dist usage"
new_project
out=$(sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start "$start" --dist-start "$start" --sweep "$sweep" </dev/null 2>&1)
check "dist usage: --dist-start with no Distribution repo" "1 Error: --dist-start given, but $project names no Distribution repo" "$? $out"

# --- --test and --dist-test: the suite as a checked line (#187) -------------
# The suite stub: records the folder it runs in to suite-log; prints a
# failure and exits 1, as a failing `sh tests/x.test.sh` or `npm test` does,
# when $work/suite-fail exists, empty or naming the folder it runs in. With
# suite-long there, it prints 50 numbered lines before failing.
suite="$work/suite.sh"
cat >"$suite" <<EOF
#!/bin/sh
pwd -P >>"$work/suite-log"
echo 'suite: starting'
if [ -f "$work/suite-fail" ] && { [ ! -s "$work/suite-fail" ] || [ "\$(command cat "$work/suite-fail")" = "\$(pwd -P)" ]; }; then
    if [ -f "$work/suite-long" ]; then i=1; while [ \$i -le 50 ]; do echo "line \$i"; i=\$((i + 1)); done; fi
    echo 'FAIL one check'
    exit 1
fi
echo 'suite: 3 passed, 0 failed'
EOF
chmod +x "$suite"
suite_cmd="sh $suite"
command rm -f "$work/suite-fail" "$work/suite-long" "$work/suite-log"

new_project
out=$(push --check --sweep "$sweep" --test "$suite_cmd")
check "test pass: exits 0" "0" "$?"
check "test pass: an ok line after the sweep" "ok sweep: clean over $(short "$start")..$(short "$head")
ok closes: no closing keyword in the range
ok test: $suite_cmd" "$(printf '%s\n' "$out" | tail -n 3)"
check "test pass: the suite runs in the Project" "$project" "$(command cat "$work/suite-log")"
check "test pass: its output is not shown" "" "$(printf '%s\n' "$out" | grep '^  ')"
check "test pass: nothing pushed under --check" "$start" "$(git -C "$remote" rev-parse main)"

new_project
touch "$work/suite-fail"
refused "test fails" "fail test: $suite_cmd" --check --sweep "$sweep" --test "$suite_cmd"
check "test fails: its output is shown, indented" "  suite: starting
  FAIL one check" "$(push --check --sweep "$sweep" --test "$suite_cmd" | grep '^  ')"
printf '#!/bin/sh\nexit 1\n' >"$work/silent.sh"
check "test fails silently: no output lines" "" "$(push --check --sweep "$sweep" --test "sh $work/silent.sh" | grep '^  ')"
refused "test fails, no --check" "fail test: $suite_cmd" --sweep "$sweep" --test "$suite_cmd"

new_project
touch "$work/suite-fail" "$work/suite-long"
out=$(push --check --sweep "$sweep" --test "$suite_cmd")
check "test fails long: the last 40 lines, after a note of the cut" "  ... 12 earlier lines not shown
  line 12" "$(printf '%s\n' "$out" | grep '^  ' | head -n 2)"
check "test fails long: ends on the suite's last line" "  FAIL one check" "$(printf '%s\n' "$out" | tail -n 1)"
check "test fails long: 41 indented lines" "41" "$(printf '%s\n' "$out" | grep -c '^  ')"
command rm -f "$work/suite-fail" "$work/suite-long"

new_project
command rm -f "$work/suite-log"
out=$(push --sweep "$sweep" --test "$suite_cmd")
check "test pass, push: exits 0" "0" "$?"
check "test pass, push: pushed" "$head" "$(git -C "$remote" rev-parse main)"

new_project
out=$(sh "$scripts/push.sh" --dir "$project" --id 3fb49286 --start "$start" --sweep "$sweep" --dist-test "$suite_cmd" --check </dev/null 2>&1)
check "test usage: --dist-test with no Distribution repo" "1 Error: --dist-test given, but $project names no Distribution repo" "$? $out"

new_dist 1
command rm -f "$work/suite-log"
out=$(dpush --check --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
check "dist test pass: exits 0" "0" "$?"
check "dist test pass: a line per repo" "ok project test: $suite_cmd
ok distribution test: $suite_cmd" "$(printf '%s\n' "$out" | grep ' test: ')"
check "dist test pass: each suite runs in its repo" "$project
$dist" "$(command cat "$work/suite-log")"

new_dist 1
command rm -f "$work/suite-log"
out=$(dpush --check --sweep "$sweep" --dist-test "$suite_cmd")
check "dist test only: the Distribution repo alone is tested" "ok distribution test: $suite_cmd" "$(printf '%s\n' "$out" | grep ' test: ')"
check "dist test only: run there" "$dist" "$(command cat "$work/suite-log")"

new_dist
command rm -f "$work/suite-log"
out=$(dpush --check --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
check "dist test, project has nothing to push: not tested" "ok project test: nothing to push
ok distribution test: $suite_cmd" "$(printf '%s\n' "$out" | grep ' test: ')"
check "dist test, project has nothing to push: only the Distribution repo ran" "$dist" "$(command cat "$work/suite-log")"

dist_test_refused() { # <name> <expected fail lines>
    out=$(dpush --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
    check "$1: exits 2" "2" "$?"
    check "$1: says which" "$2" "$(printf '%s\n' "$out" | grep '^fail')"
    nothing_pushed "$1"
}
new_dist 1
printf '%s\n' "$dist" >"$work/suite-fail"
dist_test_refused "dist test fails" "fail distribution test: $suite_cmd"
new_dist 1
printf '%s\n' "$project" >"$work/suite-fail"
dist_test_refused "project test fails, dist passes" "fail project test: $suite_cmd"
command rm -f "$work/suite-fail"

# --- a private repo is not swept (#210) ------------------------------------
# The fake gh answers `gh repo view github.com/<owner>/<repo> --json visibility --jq
# .visibility` from $work/vis/<owner>_<repo>, and logs each call to
# $work/gh-log. With no such file it exits 1 and prints nothing, as a failed
# read does; a file holding EMPTY prints nothing and exits 0. Any other call
# fails.
mkdir -p "$work/ghbin" "$work/vis"
cat >"$work/ghbin/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$work/gh-log"
[ "\$1 \$2" = "repo view" ] && [ "\$4 \$5 \$6 \$7" = "--json visibility --jq .visibility" ] && [ \$# = 7 ] || exit 1
case \$3 in (github.com/*) ;; (*) exit 1 ;; esac
f="$work/vis/\$(printf '%s' "\${3#github.com/}" | tr / _)"
[ -f "\$f" ] || exit 1
v=\$(command cat "\$f")
[ "\$v" = EMPTY ] || printf '%s\n' "\$v"
EOF
chmod +x "$work/ghbin/gh"
check "visibility: the fake gh is found first" "$work/ghbin/gh" "$(PATH="$work/ghbin:$PATH"; command -v gh)"
gpush() { (PATH="$work/ghbin:$PATH"; export PATH; push "$@"); }
gdpush() { (PATH="$work/ghbin:$PATH"; export PATH; dpush "$@"); }
# on_github <repo> <local remote> <url> [visibility]: origin's URL reads
# <url>, while git's insteadOf still takes fetch and push to the local bare
# remote; the repo's visibility is [visibility], or unreadable without it.
on_github() {
    repo_git "$1" config remote.origin.url "$3"
    repo_git "$1" config "url.$2.insteadOf" "$3"
    slug=$(printf '%s\n' "$3" | sed -e 's#^.*github\.com[:/]##' -e 's#\.git$##' | tr / _)
    command rm -f "$work/vis/$slug"
    [ $# -lt 4 ] || printf '%s\n' "$4" >"$work/vis/$slug"
    command rm -f "$work/gh-log"
}
gh_log() { if [ -f "$work/gh-log" ]; then command cat "$work/gh-log"; else echo "no gh call"; fi; }
swept_in() { if [ -f "$work/sweep-log" ]; then cut -d ' ' -f 1 "$work/sweep-log"; else echo "not swept"; fi; }

# A private Project with a public Distribution repo: only the public one is
# swept, and both push.
new_dist 1
on_github "$project" "$remote" "https://github.com/o/proj$n.git" PRIVATE
on_github "$dist" "$dist_remote" "git@github.com:o/dist$n.git" PUBLIC
out=$(gdpush --check --sweep "$sweep")
check "private project: exits 0" "0" "$?"
check "private project: its sweep is skipped, the Distribution repo's runs" "skip project sweep: private repo
ok distribution sweep: clean over $(dshort "$dist_start")..$(dshort "$dist_head")" "$(printf '%s\n' "$out" | grep ' sweep: ')"
check "private project: only the Distribution repo is swept" "$dist" "$(swept_in)"
check "private project: each repo's visibility read" "repo view github.com/o/proj$n --json visibility --jq .visibility
repo view github.com/o/dist$n --json visibility --jq .visibility" "$(gh_log)"
out=$(gdpush --sweep "$sweep")
check "private project push: exits 0" "0" "$?"
check "private project push: both pushed" "$head $dist_head" "$(git -C "$remote" rev-parse main) $(git -C "$dist_remote" rev-parse main)"

# A public Project with a private Distribution repo.
new_dist 1
on_github "$project" "$remote" "ssh://git@github.com/o/proj$n.git" PUBLIC
on_github "$dist" "$dist_remote" "https://github.com/o/dist$n" PRIVATE
out=$(gdpush --check --sweep "$sweep")
check "private dist: exits 0" "0" "$?"
check "private dist: the Project is swept, the Distribution repo skipped" "ok project sweep: clean over $(short "$start")..$(short "$head")
skip distribution sweep: private repo" "$(printf '%s\n' "$out" | grep ' sweep: ')"
check "private dist: only the Project is swept" "$project" "$(swept_in)"

# A single private repo, in each URL form GitHub gives.
for form in "https://github.com/o/solo.git" "https://github.com/o/solo" "git@github.com:o/solo.git" "git@github.com:o/solo" "ssh://git@github.com/o/solo.git" "ssh://git@github.com/o/solo"; do
    new_project
    on_github "$project" "$remote" "$form" PRIVATE
    out=$(gpush --check --sweep "$sweep")
    check "private repo $form: skipped" "0 skip sweep: private repo" "$? $(printf '%s\n' "$out" | grep 'sweep: ')"
    check "private repo $form: not swept" "not swept" "$(swept_in)"
    check "private repo $form: read as o/solo" "repo view github.com/o/solo --json visibility --jq .visibility" "$(gh_log)"
done
out=$(gpush --sweep "$sweep")
check "private repo push: exits 0" "0" "$?"
check "private repo push: pushed" "$head" "$(git -C "$remote" rev-parse main)"

# A public repo is swept as before, and a hit still pushes nothing.
new_project
on_github "$project" "$remote" "https://github.com/o/pub$n.git" PUBLIC
touch "$work/sweep-hit"
out=$(gpush --sweep "$sweep")
check "public repo hit: exits 2" "2" "$?"
check "public repo hit: the sweep fails" "fail sweep: exit 1 over $(short "$start")..$(short "$head")" "$(printf '%s\n' "$out" | grep '^fail')"
check "public repo hit: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
command rm -f "$work/sweep-hit"

# A failed read, an empty one, or any other visibility is swept.
for vis in unread EMPTY INTERNAL public; do
    new_project
    if [ "$vis" = unread ]; then
        on_github "$project" "$remote" "https://github.com/o/v$n.git"
    else
        on_github "$project" "$remote" "https://github.com/o/v$n.git" "$vis"
    fi
    out=$(gpush --check --sweep "$sweep")
    check "visibility $vis: swept" "0 ok sweep: clean over $(short "$start")..$(short "$head")" "$? $(printf '%s\n' "$out" | grep 'sweep: ')"
    check "visibility $vis: read once" "repo view github.com/o/v$n --json visibility --jq .visibility" "$(gh_log)"
done

# A remote not on github.com is swept with no gh call: the scratch remote's
# own path, another host, and a GitHub-looking name on another host.
for url in "" "https://gitlab.com/o/r.git" "git@github.example.com:o/r.git" "https://github.com.evil.example/o/r.git" "https://github.com/o/r/extra.git"; do
    new_project
    command rm -f "$work/gh-log"
    [ -z "$url" ] || on_github "$project" "$remote" "$url"
    printf 'PRIVATE\n' >"$work/vis/o_r"
    out=$(gpush --check --sweep "$sweep")
    check "not GitHub ${url:-local}: swept" "0 ok sweep: clean over $(short "$start")..$(short "$head")" "$? $(printf '%s\n' "$out" | grep 'sweep: ')"
    check "not GitHub ${url:-local}: no gh call" "no gh call" "$(gh_log)"
    command rm -f "$work/vis/o_r"
done

# The sweep follows where the push goes: a public pushurl, a pushurl or a
# pushInsteadOf rewrite off GitHub, or one private and one public pushurl,
# each beside a private url, is swept. A rewrite to a path on this machine
# reads the configured URL, as on_github's fixtures do.
for case in public-pushurl gitlab-pushurl pushinsteadof two-pushurls; do
    new_project
    on_github "$project" "$remote" "https://github.com/o/pv$n.git" PRIVATE
    case $case in
        (public-pushurl)
            repo_git "$project" config remote.origin.pushurl "https://github.com/o/pub$n.git"
            printf 'PUBLIC\n' >"$work/vis/o_pub$n" ;;
        (gitlab-pushurl)
            repo_git "$project" config remote.origin.pushurl "https://gitlab.com/o/pv$n.git" ;;
        (pushinsteadof)
            repo_git "$project" config url.https://gitlab.com/o/.pushInsteadOf https://github.com/o/ ;;
        (two-pushurls)
            repo_git "$project" config remote.origin.pushurl "https://github.com/o/pv$n.git"
            repo_git "$project" config --add remote.origin.pushurl "https://github.com/o/pub$n.git"
            printf 'PUBLIC\n' >"$work/vis/o_pub$n" ;;
    esac
    out=$(gpush --check --sweep "$sweep")
    check "push destination $case: swept" "0 ok sweep: clean over $(short "$start")..$(short "$head")" "$? $(printf '%s\n' "$out" | grep 'sweep: ')"
done
# Every push URL private: skipped.
new_project
on_github "$project" "$remote" "https://github.com/o/pa$n.git" PRIVATE
repo_git "$project" config remote.origin.pushurl "https://github.com/o/pa$n.git"
repo_git "$project" config --add remote.origin.pushurl "https://github.com/o/pb$n.git"
printf 'PRIVATE\n' >"$work/vis/o_pb$n"
out=$(gpush --check --sweep "$sweep")
check "two private pushurls: skipped" "0 skip sweep: private repo" "$? $(printf '%s\n' "$out" | grep 'sweep: ')"
check "two private pushurls: both read" "repo view github.com/o/pa$n --json visibility --jq .visibility
repo view github.com/o/pb$n --json visibility --jq .visibility" "$(gh_log)"
# GH_HOST cannot point the read at another host: the repo is named with its
# host, and the fake refuses one without it.
new_project
on_github "$project" "$remote" "https://github.com/o/gh$n.git" PRIVATE
out=$( (export GH_HOST=ghe.example.com; gpush --check --sweep "$sweep") )
check "GH_HOST set: still read on github.com" "skip sweep: private repo" "$(printf '%s\n' "$out" | grep 'sweep: ')"

# --no-sweep and an empty range make no visibility read.
new_project
on_github "$project" "$remote" "https://github.com/o/ns$n.git" PRIVATE
out=$(gpush --check --no-sweep)
check "private, --no-sweep: its own skip line" "skip sweep: --no-sweep given, the range was not swept" "$(printf '%s\n' "$out" | grep 'sweep: ')"
check "private, --no-sweep: no gh call" "no gh call" "$(gh_log)"
new_dist
on_github "$project" "$remote" "https://github.com/o/empty$n.git" PRIVATE
out=$(gdpush --check --sweep "$sweep")
check "private, nothing to push: as before" "ok project sweep: nothing to push" "$(printf '%s\n' "$out" | grep 'project sweep: ')"
check "private, nothing to push: no gh call" "no gh call" "$(gh_log)"

# --- --checked: the checked push under a checked-push grant (#188) ---------
printf '# Supervision\n\n## Grants\n\n- checked-push: code-only pushes\n' >"$work/grants"
pushed_record() { command cat "$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-pushed)"; }
TAB=$(printf '\t')

command rm -f "$work/grants"
new_project
out=$(push --checked --check --sweep "$sweep" --test "$suite_cmd")
check "checked, no grant: refused" "1 Error: --checked needs a checked-push grant in docs/agents/supervision.md on origin's default branch, and $project has none" \
    "$? $(printf '%s\n' "$out" | tail -n 1)"
printf '# Supervision\n\n## Grants\n\n- push\n' >"$work/grants"
new_project
out=$(push --checked --sweep "$sweep" --test "$suite_cmd")
check "checked, only a push grant: refused" "1" "$?"
check "checked, only a push grant: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
printf '# Supervision\n\n## Grants\n\n- checked-push: code-only pushes\n' >"$work/grants"

new_project
out=$(push --checked --check --sweep "$sweep")
check "checked, no --test: refused" "1 Error: --checked needs --test: a checked push counts on the suite passing" \
    "$? $(printf '%s\n' "$out" | tail -n 1)"
out=$(push --checked --check --no-sweep --test "$suite_cmd")
check "checked, --no-sweep: refused" "1 Error: --checked needs --sweep: a checked push is not read by anyone, so each public repo's range is swept" \
    "$? $(printf '%s\n' "$out" | tail -n 1)"

# All ok, code only: the check passes with a prose line, and the push lands
# recorded under the grant.
new_project
out=$(push --checked --check --sweep "$sweep" --test "$suite_cmd")
check "checked code-only check: exits 0" "0" "$?"
check "checked code-only check: test and prose lines last" "ok test: $suite_cmd
ok prose: no README, CHANGELOG, docs/ or .md file changed" "$(printf '%s\n' "$out" | tail -n 2)"
check "checked code-only check: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
out=$(push --checked --sweep "$sweep" --test "$suite_cmd")
check "checked code-only push: exits 0" "0" "$?"
check "checked code-only push: pushed" "$head" "$(git -C "$remote" rev-parse main)"
rec=$(pushed_record)
check "checked code-only push: the record's first fields are unchanged" "3fb49286 origin/main $start $head" \
    "$(printf '%s\n' "$rec" | cut -d ' ' -f 1-4)"
check "checked code-only push: marked, with the citation and the check lines" \
    "checked-push${TAB}checked-push: code-only pushes${TAB}ok marker: no worker marker in the checkout; ok tree: clean; ok fast-forward: 2 ahead of origin/main, 0 behind; ok start: $(short "$start") is on origin/main; ok version: plugin/.claude-plugin/plugin.json 0.8.22 -> 0.8.23 (patch); ok sweep: clean over $(short "$start")..$(short "$head"); ok closes: no closing keyword in the range; ok test: $suite_cmd; ok prose: no README, CHANGELOG, docs/ or .md file changed" \
    "$(printf '%s\n' "$rec" | cut -d ' ' -f 6-)"
mkdir -p "$CLAUDE_CONFIG_DIR/jobs/3fb49286" "$CLAUDE_CONFIG_DIR/projects/p"
printf '{"sessionId": "s1", "children": []}\n' >"$CLAUDE_CONFIG_DIR/jobs/3fb49286/state.json"
protect "$project" 3fb49286
: >"$CLAUDE_CONFIG_DIR/projects/p/s1.jsonl"
check "checked code-only push: actions.sh names the grant, range and checks" \
    "branch origin/main pushed by the supervisor under checked-push (checked-push: code-only pushes): $(short "$start")..$(short "$head"); holds the worker's commits; checks: ok marker: no worker marker in the checkout; ok tree: clean; ok fast-forward: 2 ahead of origin/main, 0 behind; ok start: $(short "$start") is on origin/main; ok version: plugin/.claude-plugin/plugin.json 0.8.22 -> 0.8.23 (patch); ok sweep: clean over $(short "$start")..$(short "$head"); ok closes: no closing keyword in the range; ok test: $suite_cmd; ok prose: no README, CHANGELOG, docs/ or .md file changed" \
    "$(sh "$scripts/actions.sh" --id 3fb49286 --dir "$project" --start "$start" </dev/null)"

# A git diff that fails is no pass: the prose check fails, with nothing
# pushed and no question, since the changed files are unknown.
new_project
# The fake drops its own folder from PATH and runs git again, so it reaches
# the run's own git: the worker-bin wrapper when the suite runs the way a
# worker runs it. A path to `command -v git` taken here would be that
# wrapper, which then finds the fake again.
mkdir -p "$work/diff-fails"
printf '#!/bin/sh\nfor a; do [ "$a" != --no-renames ] || { echo "fatal: diff failed" >&2; exit 128; }; done\nPATH=${PATH#*:}; export PATH\nexec git "$@"\n' \
    >"$work/diff-fails/git"
chmod +x "$work/diff-fails/git"
check "checked diff fails: the fake git is found first" "$work/diff-fails/git" "$(PATH="$work/diff-fails:$PATH"; command -v git)"
out=$(PATH="$work/diff-fails:$PATH"; export PATH; push --checked --sweep "$sweep" --test "$suite_cmd")
check "checked diff fails: exits 2" "2" "$?"
check "checked diff fails: the prose check fails, by name" "fail prose: git diff failed, so the changed files are unknown" \
    "$(printf '%s\n' "$out" | grep '^fail')"
check "checked diff fails: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"

# Prose in the range: exit 4, the files named, nothing pushed; the same push
# without --checked goes, as on the maintainer's yes.
new_project
mkdir -p "$project/sub/docs" "$project/notes"
echo r >"$project/README"
echo c >"$project/sub/CHANGELOG.txt"
echo d >"$project/sub/docs/guide.txt"
echo s >"$project/notes/SKILL.MD"
echo k >"$project/notes/keep.txt"
repo_git "$project" add -A
repo_git "$project" commit -q -m "Write prose"
head=$(git -C "$project" rev-parse HEAD)
out=$(push --checked --sweep "$sweep" --test "$suite_cmd")
check "checked prose: exits 4" "4" "$?"
check "checked prose: the files named, the only fail" "fail prose: 4 files: README, notes/SKILL.MD, sub/CHANGELOG.txt, sub/docs/guide.txt" \
    "$(printf '%s\n' "$out" | grep '^fail')"
check "checked prose: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
out=$(push --checked --check --sweep "$sweep" --test "$suite_cmd")
check "checked prose, --check: exits 4" "4" "$?"
out=$(push --sweep "$sweep" --test "$suite_cmd")
check "prose without --checked: no prose line" "" "$(printf '%s\n' "$out" | grep ' prose: ')"
check "prose without --checked: pushed" "$head" "$(git -C "$remote" rev-parse main)"
check "prose without --checked: recorded unmarked" "5" "$(pushed_record | awk '{ print NF }')"

# A rename out of docs/ counts its old side.
new_project
mkdir -p "$project/docs"
echo moved >"$project/docs/a.txt"
repo_git "$project" add -A
repo_git "$project" commit -q -m "Add a doc"
repo_git "$project" push -q origin main 2>/dev/null
start=$(git -C "$project" rev-parse HEAD)
remote_main=$start
repo_git "$project" mv docs/a.txt a.txt
repo_git "$project" commit -q -m "Move it"
out=$(push --checked --check --sweep "$sweep" --test "$suite_cmd")
check "checked rename: the old side counts" "4 fail prose: 1 file: docs/a.txt" "$? $(printf '%s\n' "$out" | grep '^fail')"

# Prose and another fail: exit 2, as any fail.
new_project
echo x >"$project/README.md"
repo_git "$project" add -A
repo_git "$project" commit -q -m "Readme"
touch "$work/sweep-hit"
out=$(push --checked --sweep "$sweep" --test "$suite_cmd")
check "checked prose and sweep hit: exits 2" "2" "$?"
check "checked prose and sweep hit: both named" "fail sweep: exit 1 over $(short "$start")..$(short HEAD)
fail prose: 1 file: README.md" "$(printf '%s\n' "$out" | grep '^fail')"
check "checked prose and sweep hit: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
command rm -f "$work/sweep-hit"
new_project
touch "$work/suite-fail"
out=$(push --checked --sweep "$sweep" --test "$suite_cmd")
check "checked test fails: exits 2" "2" "$?"
check "checked test fails: nothing pushed" "$start" "$(git -C "$remote" rev-parse main)"
command rm -f "$work/suite-fail"

# With a Distribution repo.
new_dist 1
out=$(dpush --checked --check --sweep "$sweep" --test "$suite_cmd")
check "checked dist, no --dist-test: refused" "1 Error: --checked needs --dist-test: $project names Distribution repo $dist, and a checked push counts on its suite passing" \
    "$? $(printf '%s\n' "$out" | tail -n 1)"
mkdir -p "$dist/docs"
echo d >"$dist/docs/x.txt"
repo_git "$dist" add -A
repo_git "$dist" commit -q -m "Doc"
out=$(dpush --checked --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
check "checked dist prose: exits 4" "4" "$?"
check "checked dist prose: names the Distribution repo's file" "ok project prose: no README, CHANGELOG, docs/ or .md file changed
fail distribution prose: 1 file: docs/x.txt" "$(printf '%s\n' "$out" | grep ' prose: ')"
nothing_pushed "checked dist prose"

new_dist 1
out=$(dpush --checked --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
check "checked dist push: exits 0" "0" "$?"
check "checked dist push: both pushed" "$head $dist_head" "$(git -C "$remote" rev-parse main) $(git -C "$dist_remote" rev-parse main)"
check "checked dist push: both marked, each with its own checks" \
    "origin/main checked-push ok project marker
distribution:origin/main checked-push ok distribution marker" \
    "$(pushed_record | awk -F "$TAB" '{ split($1, a, " "); split($3, c, ":"); print a[2], a[6], c[1] }')"
printf '{"sessionId": "s1", "children": []}\n' >"$CLAUDE_CONFIG_DIR/jobs/3fb49286/state.json"
protect "$project" 3fb49286
out=$(dactions)
check "checked dist push: actions.sh lists both pushes" "branch origin/main pushed by the supervisor under checked-push
branch distribution:origin/main pushed by the supervisor under checked-push" \
    "$(printf '%s\n' "$out" | sed 's/ (checked-push.*//')"
# A later unmarked Distribution push (on the maintainer's yes) is named as
# one, read from the Distribution repo's branch (#166), with no blank line.
printf '3fb49286 distribution:origin/main %s %s 2026-10-24T00:00:00Z\n' "$dist_head" "$dist_head" \
    >>"$(git -C "$project" rev-parse --path-format=absolute --git-path mp-supervise-pushed)"
out=$(dactions; echo end)
check "checked dist push, then an unmarked one: the maintainer's approval" "branch origin/main pushed by the supervisor under checked-push
branch distribution:origin/main pushed by the supervisor on the maintainer's approval: holds the worker's commits
end" "$(printf '%s\n' "$out" | sed 's/ (checked-push.*//')"

new_dist
out=$(dpush --checked --check --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
check "checked dist only: the Project's prose line" "0 ok project prose: nothing to push" "$? $(printf '%s\n' "$out" | grep '^ok project prose')"

# A private Project still needs --sweep, and its record shows the skip
# (#210).
new_dist 1
on_github "$project" "$remote" "https://github.com/o/cproj$n.git" PRIVATE
on_github "$dist" "$dist_remote" "https://github.com/o/cdist$n.git" PUBLIC
out=$(gdpush --checked --check --no-sweep --test "$suite_cmd" --dist-test "$suite_cmd")
check "checked private, --no-sweep: refused" "1 Error: --checked needs --sweep: a checked push is not read by anyone, so each public repo's range is swept" \
    "$? $(printf '%s\n' "$out" | tail -n 1)"
out=$(gdpush --checked --sweep "$sweep" --test "$suite_cmd" --dist-test "$suite_cmd")
check "checked private push: exits 0" "0" "$?"
check "checked private push: both pushed" "$head $dist_head" "$(git -C "$remote" rev-parse main) $(git -C "$dist_remote" rev-parse main)"
check "checked private push: the Project's record holds the skip" "skip project sweep: private repo" \
    "$(pushed_record | grep -v '^[^ ]* distribution:' | awk -F "$TAB" '{ print $3 }' | tr ';' '\n' | sed 's/^ //' | grep 'sweep')"
check "checked private push: the Distribution repo's record holds its sweep" "ok distribution sweep: clean over $(dshort "$dist_start")..$(dshort "$dist_head")" \
    "$(pushed_record | grep '^[^ ]* distribution:' | awk -F "$TAB" '{ print $3 }' | tr ';' '\n' | sed 's/^ //' | grep 'sweep')"
command rm -f "$work/grants"

# --- the loop-end review's push (#279) --------------------------------------
# A closing keyword in the range fails the check: GitHub would close the
# ticket when the push lands, whatever the review decided.
new_project
repo_git "$project" commit -q --allow-empty -m "Wire it up

Closes #61, and fixes other/lib#7."
kw=$(short HEAD)
refused "closing keyword" "fail closes: $kw Closes #61
fail closes: $kw fixes other/lib#7" --sweep "$sweep"
new_project
repo_git "$project" commit -q --allow-empty -m "Note the closed-loop case, #61"
check "closing keyword: a word that only starts like one passes" "ok closes: no closing keyword in the range" \
    "$(push --check --sweep "$sweep" | grep '^ok closes')"

# --to pushes up to a commit, so a declined ticket's commits stay local.
new_project
first=$(git -C "$project" rev-parse HEAD~1)
out=$(push --sweep "$sweep" --to "$first")
check "to: exits 0" "0" "$?"
check "to: names what stays local" "ok to: $(short "$first") is on main; 1 commit after it stay local" \
    "$(printf '%s\n' "$out" | grep '^ok to')"
check "to: the remote has only the first commit" "$first" "$(git -C "$remote" rev-parse main)"
check "to: the declined commit stays local" "1" "$(git -C "$project" rev-list --count origin/main..main)"
check "to: the record names the pushed commit" "3fb49286 origin/main $start $first" "$(pushed_record | tail -n 1 | cut -d ' ' -f 1-4)"
new_project
check "to: the sweep gets the range up to it" "--range $start..$(git -C "$project" rev-parse HEAD~1)" \
    "$(push --check --sweep "$sweep" --to HEAD~1 >/dev/null; command cat "$work/sweep-args")"
new_project
repo_git "$project" branch -q aside "$start"
repo_git "$project" checkout -q aside
repo_git "$project" commit -q --allow-empty -m "Off the branch"
off=$(git -C "$project" rev-parse HEAD)
repo_git "$project" checkout -q main
refused "to: a commit not on the branch" "fail to: $(short "$off") is not on main" --sweep "$sweep" --to "$off"
check "to: not a commit" "Error: --to is not a commit in $project: nope" "$(push --sweep "$sweep" --to nope)"
# Below HEAD the working tree holds the commits that stay, so the suite runs
# in an exported copy of the --to commit, removed afterwards (#286). The
# stub logs its folder and the copy's plugin version.
copy_suite="$work/copy-suite.sh"
cat >"$copy_suite" <<EOS
#!/bin/sh
printf '%s %s\n' "\$(pwd -P)" "\$(jq -r .version plugin/.claude-plugin/plugin.json)" >>"$work/suite-log"
[ ! -f "$work/suite-fail" ] || { echo 'FAIL one check'; exit 1; }
echo 'suite: 3 passed, 0 failed'
EOS
copy_cmd="sh $copy_suite"
copy_dir() { cut -d ' ' -f 1 "$work/suite-log" | tail -n 1; }
new_project
command rm -f "$work/suite-log"
first=$(git -C "$project" rev-parse HEAD~1)
out=$(push --sweep "$sweep" --test "$copy_cmd" --to "$first")
check "to copy: exits 0, with no second yes" "0" "$?"
check "to copy: the test line names the copy" "ok test: $copy_cmd, in an exported copy of $(short "$first")" \
    "$(printf '%s\n' "$out" | grep ' test:')"
check "to copy: pushed up to it" "$first" "$(git -C "$remote" rev-parse main)"
check "to copy: the suite ran once" "1" "$(grep -c '^' "$work/suite-log")"
check "to copy: not in the Project" "no" "$([ "$(copy_dir)" = "$project" ] && echo yes || echo no)"
check "to copy: on the --to commit's tree" "0.8.22" "$(cut -d ' ' -f 2 "$work/suite-log")"
check "to copy: the copy is removed" "removed" "$(d=$(copy_dir); [ -n "$d" ] && [ ! -e "$d" ] && echo removed)"
new_project
command rm -f "$work/suite-log"
touch "$work/suite-fail"
first=$(git -C "$project" rev-parse HEAD~1)
refused "to copy: a failing suite" "fail test: $copy_cmd, in an exported copy of $(short "$first")" \
    --sweep "$sweep" --test "$copy_cmd" --to "$first"
check "to copy: a failing suite's output is shown" "  FAIL one check" \
    "$(push --check --sweep "$sweep" --test "$copy_cmd" --to "$first" | grep '^  ')"
check "to copy: removed after a failure too" "removed" "$(d=$(copy_dir); [ -n "$d" ] && [ ! -e "$d" ] && echo removed)"
command rm -f "$work/suite-fail"
# An export that fails is a failed test line, and runs no suite.
mkdir -p "$work/badtar"
printf '#!/bin/sh\necho "tar: cannot extract" >&2\nexit 1\n' >"$work/badtar/tar"
chmod +x "$work/badtar/tar"
new_project
command rm -f "$work/suite-log"
first=$(git -C "$project" rev-parse HEAD~1)
check "to copy: the fake tar is found" "$work/badtar/tar" "$(PATH="$work/badtar:$PATH" command -v tar)"
out=$( (PATH="$work/badtar:$PATH" && export PATH && push --check --sweep "$sweep" --test "$copy_cmd" --to "$first") )
rc=$?
check "to copy: a failed export" "2 fail test: $copy_cmd not run: $(short "$first") could not be exported: tar: cannot extract" \
    "$rc $(printf '%s\n' "$out" | grep ' test:')"
check "to copy: a failed export runs no suite" "no" "$([ -e "$work/suite-log" ] && echo yes || echo no)"
# The Distribution repo's suite runs in a copy of --dist-to, the Project's
# at HEAD in the Project.
new_dist 1
command rm -f "$work/suite-log"
dfirst=$(git -C "$dist" rev-parse HEAD~1)
out=$(dpush --sweep "$sweep" --test "$suite_cmd" --dist-test "$copy_cmd" --dist-to "$dfirst")
check "dist-to copy: exits 0" "0" "$?"
check "dist-to copy: the test lines" "ok project test: $suite_cmd
ok distribution test: $copy_cmd, in an exported copy of $(dshort "$dfirst")" \
    "$(printf '%s\n' "$out" | grep ' test:')"
check "dist-to copy: the Distribution repo pushed up to it" "$dfirst" "$(git -C "$dist_remote" rev-parse main)"
check "dist-to copy: on the --dist-to commit's tree" "1.2.3" "$(tail -n 1 "$work/suite-log" | cut -d ' ' -f 2)"
check "dist-to copy: not in the Distribution repo" "no" "$([ "$(copy_dir)" = "$dist" ] && echo yes || echo no)"
check "dist-to copy: the copy is removed" "removed" "$(d=$(copy_dir); [ -n "$d" ] && [ ! -e "$d" ] && echo removed)"

# --accept-failed: the maintainer's second yes after a failed check.
new_project
touch "$work/sweep-hit"
out=$(push --sweep "$sweep" --accept-failed)
check "accept-failed: a sweep hit is pushed past" "0" "$?"
check "accept-failed: the fail line is still shown" "fail sweep: exit 1 over $(short "$start")..$(short "$head")" \
    "$(printf '%s\n' "$out" | grep '^fail')"
check "accept-failed: pushed" "$head" "$(git -C "$remote" rev-parse main)"
new_project
repo_git "$project" commit -q --allow-empty -m "Closes #61"
out=$(push --sweep "$sweep" --accept-failed)
check "accept-failed: a closing keyword is pushed past" "0 $(git -C "$project" rev-parse HEAD)" "$? $(git -C "$remote" rev-parse main)"
new_project
echo dirty >>"$project/file.txt"
refused "accept-failed: a dirty tree still stops it" "fail tree: 1 uncommitted path" --sweep "$sweep" --accept-failed
new_project
check "accept-failed: not with --checked" \
    "Error: give --checked or --accept-failed, not both: a push past a failed check goes on the maintainer's yes, not the grant" \
    "$(push --sweep "$sweep" --accept-failed --checked)"

# One push of every ticket a loop held is recorded for each worker.
new_project
out=$(sh "$scripts/push.sh" --dir "$project" --id "3fb49286 9a1c0d2e" --start "$start" --sweep "$sweep" </dev/null 2>&1)
check "ids: exits 0" "0" "$?"
check "ids: recorded once for each worker" "3fb49286 origin/main $start $head
9a1c0d2e origin/main $start $head" "$(pushed_record | cut -d ' ' -f 1-4)"

echo "supervise-push: $pass passed, $fail failed"
[ "$fail" = 0 ]
