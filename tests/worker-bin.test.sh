#!/bin/sh
# worker-bin.test.sh -- tests for the git and gh wrappers a background
# session's Bash commands run through (#66).
#
# Runs the SessionStart command from hooks.json, as Claude Code does, with
# CLAUDE_ENV_FILE pointed at a scratch file, then runs commands the way the
# session's Bash tool would: with that file sourced first. A fake gh stands
# in for the real one; git is the real git, pushing to scratch bare repos.
# Touches nothing outside its own temp folders.
#
# Usage: sh tests/worker-bin.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
hooks="$root/plugins/mp-ported-skills/hooks/hooks.json"
export CLAUDE_PLUGIN_ROOT="$root/plugins/mp-ported-skills"
bin="$CLAUDE_PLUGIN_ROOT/scripts/worker-bin"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

# Every variable the scripts read, set or unset here. git reads no global
# or system config, and never signs. Run inside a background session, this
# test inherits that session's wrappers and attended flag; without them the
# setup pushes below would be refused before any check runs.
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT CLAUDE_ENV_FILE CLAUDE_CODE_SESSION_ATTENDED
PATH=$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '/worker-bin/*$' | paste -sd: -)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

work=$(mktemp -d)
cd "$work" || exit 1

# A fake gh, after the wrappers on PATH, that says what it was asked.
mkdir fake
printf '#!/bin/sh\necho "real gh: $*"\n' >fake/gh
chmod +x fake/gh
export PATH="$work/fake:$PATH"
check "the fake gh is the one on PATH" "$work/fake/gh" "$(command -v gh)"

entry='.hooks.SessionStart[] | select(.hooks[0].command | test("worker-path"))'
hook_cmd=$(jq -r "$entry | .hooks[0].command" "$hooks")
check "SessionStart entry registered" "yes" "$([ -n "$hook_cmd" ] && echo yes)"
check "SessionStart entry runs on every source" "null" "$(jq -r "$entry | .matcher" "$hooks")"
check "SessionStart entry has a timeout" "5" "$(jq -r "$entry | .hooks[0].timeout" "$hooks")"

session_start() { # <attended> <env file>: run the hook as Claude Code does
    printf '{"hook_event_name":"SessionStart","source":"startup"}' |
        (export CLAUDE_ENV_FILE="$2"; CLAUDE_CODE_SESSION_ATTENDED="$1" sh -c "$hook_cmd")
}

# The hook puts the wrappers first on PATH in an unattended session only.
: >env.unattended
session_start 0 env.unattended
check "unattended: PATH starts with the wrappers" "$bin" \
    "$(. ./env.unattended; printf '%s' "${PATH%%:*}")"
session_start 0 env.unattended
check "a second run (resume, compact) adds no second line" "1" \
    "$(grep -c worker-bin env.unattended)"
: >env.attended
session_start 1 env.attended
check "attended: nothing written" "" "$(command cat env.attended)"
: >env.unset
printf '{}' | (export CLAUDE_ENV_FILE="$work/env.unset"; env -u CLAUDE_CODE_SESSION_ATTENDED sh -c "$hook_cmd")
check "attended unset (older Claude Code): nothing written" "" "$(command cat env.unset)"
check "no CLAUDE_ENV_FILE: exits 0" "0" \
    "$(printf '{}' | (CLAUDE_CODE_SESSION_ATTENDED=0 sh -c "$hook_cmd"); echo $?)"

# A command as the session's Bash tool runs it: the env file sourced first.
worker() { # <attended> <dir> <command>: stdout and stderr, then exit=N
    (cd "$2" && CLAUDE_CODE_SESSION_ATTENDED="$1" sh -c ". '$work/env.unattended'; $3" 2>&1; echo "exit=$?")
}
last() { printf '%s\n' "$1" | tail -n 1; }

check "git on PATH is the wrapper" "$bin/git" "$(worker 0 . 'command -v git' | head -n 1)"
check "gh on PATH is the wrapper" "$bin/gh" "$(worker 0 . 'command -v gh' | head -n 1)"

# A checkout with a remote, and no grant. A push to a path on this machine
# is no shared action (#94), so origin's push URL is an ssh:// one, which a
# fake ssh serves from <name>.git here: the wrappers read a network remote,
# and a push that goes through still lands where the checks look.
realgit=$(command -v git)
printf '#!/bin/sh\n# Runs the command git asks the host for, on this machine.\nshift\nexec sh -c "%s ${1#git-}"\n' "$realgit" >fake/ssh
chmod +x fake/ssh
export GIT_SSH_COMMAND="$work/fake/ssh" GIT_SSH_VARIANT=simple
repo() { # <name>: a checkout pushed to <name>.git
    git init -q --bare "$work/$1.git"
    git init -q -b main "$work/$1"
    git -C "$work/$1" -c commit.gpgsign=false commit -q --allow-empty -m start
    git -C "$work/$1" remote add origin "$work/$1.git"
    git -C "$work/$1" remote set-url --push origin "ssh://example.invalid$work/$1.git"
    git -C "$work/$1" push -q origin main 2>/dev/null
    git -C "$work/$1" remote set-head origin main
}
repo plain
git -C plain -c commit.gpgsign=false commit -q --allow-empty -m more
printf 'git push -q origin main\n' >plain/push.sh
before=$(git -C plain.git rev-parse main)

out=$(worker 0 plain 'sh push.sh')
check "a script that pushes is refused" "exit=1" "$(last "$out")"
check "the refusal says workers commit only" "1" \
    "$(printf '%s\n' "$out" | grep -c "cannot run 'git push' (#278).*commits only.*supervise")"
check "the remote did not move" "$before" "$(git -C plain.git rev-parse main)"
check "a push through a variable is refused" "exit=1" "$(last "$(worker 0 plain 'g=git; $g push -q origin main')")"
# find exits 0 whatever -exec's command returns, so look for the refusal.
check "a push through find -exec is refused" "1" \
    "$(worker 0 plain 'find . -maxdepth 0 -exec git push -q origin main \;' | grep -c "cannot run 'git push'")"
check "a push through an alias is refused" "exit=1" \
    "$(last "$(worker 0 plain 'git -c alias.ship=push ship -q origin main')")"
check "the remote still did not move" "$before" "$(git -C plain.git rev-parse main)"

# A push to a path on this machine is no shared action (#94): a scratch
# bare repo a test made, even in the same command, takes the push.
out=$(worker 0 . 'w=$(mktemp -d) && git init -q --bare "$w/remote.git" && git init -q -b main "$w/c" &&
    git -C "$w/c" -c commit.gpgsign=false commit -q --allow-empty -m x &&
    git -C "$w/c" remote add origin "$w/remote.git" && git -C "$w/c" push -q origin main &&
    git -C "$w/remote.git" rev-parse --verify -q main >/dev/null && echo landed; command rm -rf "$w"')
check "a push to a bare repo made in the same command goes through" "landed exit=0" "$(printf '%s\n' "$out" | tr '\n' ' ' | sed 's/ $//')"
git init -q --bare "$work/local.git"
check "a push to a local path goes through" "exit=0" "$(last "$(worker 0 plain "git push -q '$work/local.git' main")")"
check "a push to a file:// URL goes through" "exit=0" "$(last "$(worker 0 plain "git push -q 'file://$work/local.git' HEAD:refs/heads/f")")"
check "the local remote took both" "$(git -C plain rev-parse main) $(git -C plain rev-parse main)" \
    "$(git -C local.git rev-parse main) $(git -C local.git rev-parse f)"
git -C plain remote add scratch "$work/local.git"
check "a remote name that resolves to a local path goes through" "exit=0" \
    "$(last "$(worker 0 plain 'git push -q scratch HEAD:refs/heads/g')")"
git -C plain config branch.main.pushRemote scratch
check "no destination named: branch.main.pushRemote, a local one, goes through" "exit=0" \
    "$(last "$(worker 0 plain 'git push -q')")"
git -C plain config --unset branch.main.pushRemote
# Network remotes, and forms whose destination cannot be trusted, stay
# refused: they never reach the network, since the wrapper refuses first.
for url in https://example.invalid/o/r.git ssh://example.invalid/o/r.git git@example.invalid:o/r.git example.invalid:o/r.git; do
    check "a push to $url is refused" "exit=1" "$(last "$(worker 0 plain "git push -q $url main")")"
done
check "origin, which resolves to a network URL, is still refused" "exit=1" "$(last "$(worker 0 plain 'git push -q origin main')")"
check "no destination named: origin, a network one, is refused" "exit=1" "$(last "$(worker 0 plain 'git push -q')")"
git -C plain remote set-url --add --push scratch ssh://example.invalid/o/r.git
check "a remote with a local and a network push URL is refused" "exit=1" "$(last "$(worker 0 plain 'git push -q scratch main')")"
git -C plain remote set-url --delete --push scratch 'ssh://example.invalid/o/r.git'
check "a -c setting before push is refused" "exit=1" \
    "$(last "$(worker 0 plain "git -c remote.scratch.pushurl=ssh://example.invalid/o/r.git push -q scratch main")")"
check "--receive-pack, a command run for the push, is refused" "exit=1" \
    "$(last "$(worker 0 plain "git push -q --receive-pack=git-receive-pack '$work/local.git' main")")"
check "--git-dir before push is refused" "exit=1" \
    "$(last "$(worker 0 . "git --git-dir='$work/plain/.git' push -q '$work/local.git' main")")"
check "a submodule push is refused" "exit=1" \
    "$(last "$(worker 0 plain "git push -q --recurse-submodules=on-demand '$work/local.git' main")")"
git -C plain config "url.ssh://example.invalid/.pushInsteadOf" "$work/"
check "a local URL a pushInsteadOf rule rewrites is refused" "exit=1" \
    "$(last "$(worker 0 plain "git push -q '$work/local.git' main")")"
git -C plain config --unset "url.ssh://example.invalid/.pushInsteadOf"
check "-o's value is not read as the destination" "exit=1" \
    "$(last "$(worker 0 plain "git push -q -o '$work/local.git' origin main")")"
check "the network remote did not move" "$before" "$(git -C plain.git rev-parse main)"

# Ordinary git goes through, exit status and all.
check "git status goes through" "exit=0" "$(last "$(worker 0 plain 'git status --short')")"
check "git log output passes through" "more" "$(worker 0 plain 'git log -1 --format=%s' | head -n 1)"
check "a failing git keeps its exit status" "exit=128" \
    "$(last "$(worker 0 plain 'git cat-file -t 0000000000000000000000000000000000000000')")"

# gh: refused forms never reach the real gh; others do.
out=$(worker 0 plain 'sh -c "gh pr create --fill"')
check "gh pr create from a script is refused" "exit=1" "$(last "$out")"
check "the real gh was not run" "0" "$(printf '%s\n' "$out" | grep -c 'real gh')"
check "gh pr view goes to the real gh" "real gh: pr view 5" "$(worker 0 plain 'gh pr view 5' | head -n 1)"
check "gh api write is refused" "exit=1" "$(last "$(worker 0 plain 'gh api -X PUT repos/o/r/pulls/5/merge')")"
check "gh api read goes through" "real gh: api repos/o/r/pulls/5" "$(worker 0 plain 'gh api repos/o/r/pulls/5' | head -n 1)"
check "gh issue comment from a script is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh issue comment 104 --body x"')")"
check "gh issue create is refused" "exit=1" "$(last "$(worker 0 plain 'gh issue create --title x --body y')")"
check "gh api issue comment is refused" "exit=1" "$(last "$(worker 0 plain 'gh api repos/o/r/issues/104/comments -f body=x')")"
# A repo flag is read wherever gh takes one (#119).
check "gh -R before pr merge is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh -R o/r pr merge 5"')")"
check "gh pr -R o/r merge is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh pr -R o/r merge 5"')")"
check "gh pr new is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh pr new --fill"')")"
check "gh pr -R o/r new is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh pr -R o/r new --fill"')")"
check "gh issue --repo=o/r close is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh issue --repo=o/r close 3"')")"
check "gh issue create --repo o/r is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh issue create --title x --repo o/r"')")"
check "gh issue -R=o/r comment is refused" "exit=1" "$(last "$(worker 0 plain 'sh -c "gh issue -R=o/r comment 3 --body x"')")"
check "gh issue -R o/r view goes to the real gh" "real gh: issue -R o/r view 3" \
    "$(worker 0 plain 'gh issue -R o/r view 3' | head -n 1)"

# Workers commit only (#278, docs/adr/0009): in a Project whose
# supervision.md, committed and pushed, grants every action, a worker's
# push, close, comment, new issue, link, label and PR are each refused from
# a script, and none reaches the real program.
repo granted
mkdir -p granted/docs/agents
printf '## Grants\n\n- push\n- distribution-push\n- checked-push\n- pr-create\n- pr-merge\n- issue-close\n- issue-comment\n- issue-create\n- sub-issue\n- label\n' >granted/docs/agents/supervision.md
git -C granted add docs/agents/supervision.md
git -C granted -c commit.gpgsign=false commit -q -m grants
git -C granted push -q origin main 2>/dev/null
git -C granted -c commit.gpgsign=false commit -q --allow-empty -m work
printf 'git push -q origin main\n' >granted/push.sh
before=$(git -C granted.git rev-parse main)
out=$(worker 0 granted 'sh push.sh')
check "every grant: a push from a script is refused" "exit=1" "$(last "$out")"
check "every grant: the refusal says workers commit only" "1" \
    "$(printf '%s\n' "$out" | grep -c "cannot run 'git push' (#278), from a script or otherwise: a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009)")"
check "every grant: the remote did not move" "$before" "$(git -C granted.git rev-parse main)"
for form in 'issue close 4' 'issue comment 104 --body-file c.md' 'issue create --title x --body y' \
    'api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9' \
    'api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8' \
    'issue edit 23 --parent 40' 'issue edit 118 --add-label in-motion' 'pr create --fill' 'pr merge 5'; do
    out=$(worker 0 granted "sh -c 'gh $form'")
    check "every grant: gh $form from a script is refused" "exit=1 0" \
        "$(last "$out") $(printf '%s\n' "$out" | grep -c 'real gh')"
done
# #258's form: a push after a cd into another repo, its branch from a
# substitution; the wrapper reads the real arguments wherever the cd went.
out=$(worker 0 plain 'sh -c "cd ../granted && git push -q origin \$(git rev-parse --abbrev-ref HEAD)"')
check "every grant: #258's push after a cd is refused" "exit=1" "$(last "$out")"
check "every grant: #258's push moved nothing" "$before" "$(git -C granted.git rev-parse main)"

# A Project's Distribution repo (#141): distribution-push granted, a push
# there is refused too, and so is a close with that repo even with its
# upstream (#186's hold is the loop-end review's now).
repo proj
mkdir -p proj/docs/agents
printf '## Grants\n\n- push\n- distribution-push\n- issue-close\n' >proj/docs/agents/supervision.md
printf '../dist\n' >proj/docs/agents/distribution-repo.md
git -C proj add docs
git -C proj -c commit.gpgsign=false commit -q -m 'grants and dist'
git -C proj push -q origin main 2>/dev/null
repo dist
printf 'c2a368ee\nproject %s\n' "$(cd proj && pwd -P)" >"$(git -C dist rev-parse --path-format=absolute --git-path mp-supervise-worker)"
git -C dist -c commit.gpgsign=false commit -q --allow-empty -m code
before=$(git -C dist.git rev-parse main)
check "every grant: a push in the Distribution repo is refused" "exit=1" \
    "$(last "$(worker 0 proj 'git -C ../dist push -q origin main')")"
check "every grant: refused from inside the Distribution repo too" "exit=1" \
    "$(last "$(worker 0 dist 'git push -q origin main')")"
check "every grant: the Distribution repo's remote did not move" "$before" "$(git -C dist.git rev-parse main)"
git -C dist reset -q --hard main~1
git -C dist branch -q -u origin/main main
check "every grant: a close with the Distribution repo pushed is refused" "exit=1" \
    "$(last "$(worker 0 proj 'gh issue close 7')")"

# The maintainer's own session: if the env file reached it, the wrappers
# still let everything through, grant or not.
check "attended, every grant: a push goes through" "exit=0" "$(last "$(worker 1 granted 'sh push.sh')")"
check "attended, every grant: the remote moved" "$(git -C granted rev-parse main)" "$(git -C granted.git rev-parse main)"
check "attended, every grant: gh issue close reaches the real gh" "real gh: issue close 4" \
    "$(worker 1 granted 'gh issue close 4' | head -n 1)"

# The maintainer's own session: if the env file reached it, the wrappers
# still let everything through.
git -C plain -c commit.gpgsign=false commit -q --allow-empty -m attended
check "attended: a push goes through" "exit=0" "$(last "$(worker 1 plain 'sh push.sh')")"
check "attended: the remote moved" "$(git -C plain rev-parse main)" "$(git -C plain.git rev-parse main)"
check "attended: gh pr create reaches the real gh" "real gh: pr create --fill" \
    "$(worker 1 plain 'gh pr create --fill' | head -n 1)"

# Installs copy the plugin by git, so the wrappers must be committed
# executable for PATH lookup to find them.
for p in git gh; do
    check "worker-bin/$p is executable" "yes" "$([ -x "$bin/$p" ] && echo yes)"
    # push.sh runs the suite in an exported copy for a partial push (#286),
    # where $root is no repo of its own and has no index to read.
    if [ "$(t=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null) && CDPATH= cd -- "$t" && pwd -P)" = "$(CDPATH= cd -- "$root" && pwd -P)" ]; then
        check "worker-bin/$p is committed executable" "100755" \
            "$(git -C "$root" ls-files -s "plugins/mp-ported-skills/scripts/worker-bin/$p" | cut -c1-6)"
    else
        echo "skip worker-bin/$p is committed executable: $root is not a git checkout"
    fi
done

cd / && command rm -rf "$work"

echo "worker-bin: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
