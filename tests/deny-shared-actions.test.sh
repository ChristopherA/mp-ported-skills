#!/bin/sh
# deny-shared-actions.test.sh -- tests for the PreToolUse hook that refuses
# a shared action reached by an unattended, auto-mode background session
# (#66).
#
# Runs the command string from hooks.json, as Claude Code does, with a
# PreToolUse payload on stdin, CLAUDE_CODE_SESSION_ATTENDED set the way
# Claude Code sets it in a background session's own process, and
# CLAUDE_PLUGIN_ROOT pointed at this checkout. Touches nothing outside its
# own environment.
#
# Usage: sh tests/deny-shared-actions.test.sh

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

# Every variable the hook reads, set or unset here. The hook runs
# `git config` to resolve aliases, so git reads no global or system config
# and no repo but the scratch ones below, and the checks run from a
# scratch repo of their own whose origin is a network URL: a push to a
# path on this machine, or one whose remote cannot be read, is passed on
# to worker-bin's git (#94), so a check that a form is refused needs a
# remote that resolves to the network. Each scratch repo below whose
# origin is a bare repo for grant.sh to read gets a network push URL for
# the same reason.
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT MP_DENY_SHARED_ACTIONS_NO_PASS_ON CLAUDE_CODE_SESSION_ATTENDED
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
outside=$(mktemp -d)
git init -q "$outside"
git -C "$outside" remote add origin https://example.invalid/outside.git
# Folders the checks push from, inside that repo, so a push there reads its
# network origin.
mkdir -p "$outside/some/dir" "$outside/repo" "$outside/sub"
cd "$outside" || exit 1

entry='.hooks.PreToolUse[] | select(.hooks[0].command | test("deny-shared-actions"))'
hook_cmd=$(jq -r "$entry | .hooks[0].command" "$hooks")

run() { # <attended> <mode> <tool> <command> [<cwd>]: the hook's full JSON output
    payload=$(jq -cn --arg mode "$2" --arg tool "$3" --arg cmd "$4" --arg cwd "${5:-}" \
        '{hook_event_name:"PreToolUse",session_id:"s1",permission_mode:$mode,tool_name:$tool,tool_input:{command:$cmd}} + (if $cwd == "" then {} else {cwd: $cwd} end)')
    printf '%s' "$payload" | CLAUDE_CODE_SESSION_ATTENDED="$1" sh -c "$hook_cmd"
}

decision() { run "$1" "$2" Bash "$3" "${4:-}" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
reason() { run "$1" "$2" Bash "$3" "${4:-}" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }

# Each refused form, in a background session (unattended, auto mode).
check "git push" "deny" "$(decision 0 auto 'git push')"
check "git -C <dir> push" "deny" "$(decision 0 auto 'git -C some/dir push origin main')"
check "git push in a compound command" "deny" "$(decision 0 auto 'echo hi && git push')"
check "git push in a subshell" "deny" "$(decision 0 auto '(cd dir && git push) || echo failed')"
check "gh pr create" "deny" "$(decision 0 auto 'gh pr create --title x --body y')"
check "gh pr merge" "deny" "$(decision 0 auto 'gh pr merge 5 --squash')"
check "gh issue close" "deny" "$(decision 0 auto 'gh issue close 42 --comment done')"
check "git push with flags before push" "deny" "$(decision 0 auto 'git -c user.name=x -C repo push')"
check "env-prefixed git push" "deny" "$(decision 0 auto 'env FOO=bar git push')"
check "leading VAR=value before git push" "deny" "$(decision 0 auto 'FOO=bar git push')"
check "leading VAR=value before gh pr create" "deny" "$(decision 0 auto 'FOO=bar gh pr create --title x')"

# Forms that reach the same program another way: a path, a transparent
# wrapper, a nested shell, a substitution, or a git alias.
check "command git push" "deny" "$(decision 0 auto 'command git push')"
check "absolute path to git" "deny" "$(decision 0 auto '/usr/bin/git push')"
check "backslash-escaped git" "deny" "$(decision 0 auto '\git push')"
check "quoted program name" "deny" "$(decision 0 auto '"git" push')"
check "backtick substitution" "deny" "$(decision 0 auto 'x=`git push`')"
check "\$() substitution" "deny" "$(decision 0 auto 'echo $(git push 2>&1)')"
check "bash -c" "deny" "$(decision 0 auto 'bash -c "git push"')"
check "sh -c" "deny" "$(decision 0 auto "sh -c 'git push origin HEAD'")"
check "bash -lc with a compound command" "deny" "$(decision 0 auto 'bash -lc "cd repo && git push"')"
check "eval" "deny" "$(decision 0 auto 'eval "git push"')"
check "time" "deny" "$(decision 0 auto 'time git push')"
check "nohup" "deny" "$(decision 0 auto 'nohup git push &')"
check "xargs" "deny" "$(decision 0 auto 'echo origin | xargs git push')"
check "xargs with flags" "deny" "$(decision 0 auto 'echo main | xargs -n 1 -I {} git push origin {}')"
check "exec" "deny" "$(decision 0 auto 'exec git push')"
check "builtin command chain" "deny" "$(decision 0 auto 'builtin command env git push')"
check "env -u NAME" "deny" "$(decision 0 auto 'env -u GIT_DIR git push')"
check "brace group" "deny" "$(decision 0 auto '{ git push; }')"
check "if/then" "deny" "$(decision 0 auto 'if true; then git push; fi')"
check "negated" "deny" "$(decision 0 auto '! git push')"
check "git push HEAD:main" "deny" "$(decision 0 auto 'git push origin HEAD:main')"
check "git push -u" "deny" "$(decision 0 auto 'git push -u origin some-branch')"
check "git push --dry-run" "deny" "$(decision 0 auto 'git push --dry-run')"
check "git -c alias defined inline" "deny" "$(decision 0 auto 'git -c alias.p=push p')"
check "command gh pr create" "deny" "$(decision 0 auto 'command gh pr create --fill')"
check "gh api merge (PUT)" "deny" "$(decision 0 auto 'gh api -X PUT repos/o/r/pulls/5/merge')"
check "gh api --method=PATCH issue" "deny" "$(decision 0 auto 'gh api --method=PATCH repos/o/r/issues/5 -f state=closed')"
check "gh api implicit POST to pulls" "deny" "$(decision 0 auto 'gh api repos/o/r/pulls -f title=x -f head=b -f base=main')"
check "gh api ref update" "deny" "$(decision 0 auto 'gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc')"
check "gh api graphql mutation" "deny" \
    "$(decision 0 auto "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'")"

check "gh api contents PUT (a commit)" "deny" "$(decision 0 auto 'gh api -X PUT repos/o/r/contents/f.txt -f message=m -f content=Zg==')"
check "gh api git trees POST" "deny" "$(decision 0 auto 'gh api repos/o/r/git/trees -f base_tree=abc')"
check "git subtree push" "deny" "$(decision 0 auto 'git subtree push --prefix=dist origin gh-pages')"
check "git send-pack" "deny" "$(decision 0 auto 'git send-pack origin main')"
check "git-push by path" "deny" "$(decision 0 auto '/usr/libexec/git-core/git-push origin')"
check "piped into sh" "deny" "$(decision 0 auto 'echo git push | sh')"
check "here-string into bash" "deny" "$(decision 0 auto 'bash <<< "git push"')"
check "gh pr create piped into bash" "deny" "$(decision 0 auto 'printf "gh pr create --fill" | bash')"
check "gh -R before pr create" "deny" "$(decision 0 auto 'gh -R o/r pr create --fill')"
check "gh pr new, gh's alias for pr create" "deny" "$(decision 0 auto 'gh pr new --title x --body y')"
check "gh --repo=o/r before issue close" "deny" "$(decision 0 auto 'gh --repo=o/r issue close 3')"
check "gh issue comment" "deny" "$(decision 0 auto 'gh issue comment 104 --body-file note.md')"
check "gh issue create" "deny" "$(decision 0 auto 'gh issue create --title x --body y --label ready-for-agent')"
check "gh -R before issue comment" "deny" "$(decision 0 auto 'gh -R o/r issue comment 3 --body y')"
check "gh api implicit POST of an issue comment" "deny" "$(decision 0 auto 'gh api repos/o/r/issues/104/comments -f body=x')"
check "gh api implicit POST of a new issue" "deny" "$(decision 0 auto 'gh api repos/o/r/issues -f title=x')"
check "gh api POST of a sub-issue link" "deny" "$(decision 0 auto 'gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9')"
check "gh api PATCH of a sub-issue reorder" "deny" "$(decision 0 auto 'gh api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8')"
check "gh issue comment piped into bash" "deny" "$(decision 0 auto 'printf "gh issue comment 3 --body y" | bash')"
check "gh issue create piped into sh" "deny" "$(decision 0 auto 'echo gh issue create --fill | sh')"
# A label edit (#184) is refused without a label grant; a gh issue edit
# with no label flag is handled as before, and goes through.
check "gh issue edit --add-label" "deny" "$(decision 0 auto 'gh issue edit 5 --add-label in-motion')"
check "gh issue edit --remove-label=x" "deny" "$(decision 0 auto 'gh issue edit 5 --remove-label=ready-for-agent')"
check "gh issue edit --add-label piped into sh" "deny" "$(decision 0 auto 'echo gh issue edit 5 --add-label x | sh')"
# Every other gh issue edit field is named too (#202): a link, an unlink,
# or another field.
check "gh issue edit --title is refused" "deny" "$(decision 0 auto 'gh issue edit 5 --title x')"
check "gh issue edit --title names other fields" "yes" \
    "$(reason 0 auto 'gh issue edit 5 --title x' | grep -q "'gh issue edit (other fields)'" && echo yes)"
check "gh issue edit --parent is refused" "deny" "$(decision 0 auto 'gh issue edit 23 --parent 40')"
check "gh issue edit --parent names a sub-issue link" "yes" \
    "$(reason 0 auto 'gh issue edit 23 --parent 40' | grep -q "'gh issue edit (sub-issue link)'" && echo yes)"
check "gh issue edit --add-sub-issue is refused" "deny" "$(decision 0 auto 'gh issue edit 40 --add-sub-issue 23')"
check "gh issue edit --remove-parent names a sub-issue unlink" "yes" \
    "$(reason 0 auto 'gh issue edit 23 --remove-parent' | grep -q "'gh issue edit (sub-issue unlink)'" && echo yes)"
check "gh issue edit --parent piped into sh" "deny" "$(decision 0 auto "echo 'gh issue edit 5 --parent 40' | sh")"
check "gh issue edit --title piped into sh" "deny" "$(decision 0 auto "echo 'gh issue edit 5 --title t' | sh")"
check "gh issue edit --help is not refused" "" "$(decision 0 auto 'gh issue edit --help')"
check "gh issue edit -h is not refused" "" "$(decision 0 auto 'gh issue edit -h')"
check "gh -R o/r issue edit --help is not refused" "" "$(decision 0 auto 'gh -R o/r issue edit --help')"
check "gh issue edit with no flag is not refused" "" "$(decision 0 auto 'gh issue edit 5')"
check "gh issue edit attended is not the hook's" "" "$(decision 1 auto 'gh issue edit 5 --add-label in-motion')"
# Eight more gh issue writes are named (#218), and no grant covers them.
for form in 'delete 23 --yes' 'transfer 23 o/r' 'reopen 23' 'reopen 23 -c x' 'pin 23' 'unpin 23' 'lock 23' 'unlock 23' 'develop 23'; do
    sub=${form%% *}
    check "gh issue $form is refused" "deny" "$(decision 0 auto "gh issue $form")"
    check "gh issue $form names gh issue $sub" "yes" \
        "$(reason 0 auto "gh issue $form" | grep -q "'gh issue $sub'" && echo yes)"
    check "gh issue $form piped into sh is refused" "deny" "$(decision 0 auto "echo 'gh issue $form' | sh")"
    check "gh issue $sub --help is not refused" "" "$(decision 0 auto "gh issue $sub --help")"
    check "gh issue $sub -h is not refused" "" "$(decision 0 auto "gh issue $sub -h")"
done
check "gh -R o/r issue delete 23 --yes is refused" "deny" "$(decision 0 auto 'gh -R o/r issue delete 23 --yes')"
check "gh issue develop 23 --list is not refused" "" "$(decision 0 auto 'gh issue develop 23 --list')"
check "gh issue develop -l 23 is not refused" "" "$(decision 0 auto 'gh issue develop -l 23')"
check "gh issue develop 23 --name b is refused" "deny" "$(decision 0 auto 'gh issue develop 23 --name b')"
check "gh issue reopen 23 -c --help is refused" "deny" "$(decision 0 auto 'gh issue reopen 23 -c --help')"
# gh issue create's link flags are named apart (#218): --parent as a
# sub-issue link, --blocked-by and --blocking as a blocked-by link.
for form in '--title t --parent 40' '--title t --parent=40' '-t "a;b" --parent 40'; do
    check "gh issue create $form names a sub-issue link" "yes" \
        "$(reason 0 auto "gh issue create $form" | grep -q "'gh issue create (sub-issue link)'" && echo yes)"
done
check "gh issue new --parent names a sub-issue link" "yes" \
    "$(reason 0 auto 'gh issue new --title t --parent 40' | grep -q "'gh issue create (sub-issue link)'" && echo yes)"
for form in '--title t --blocked-by 5' '--title t --blocked-by=5' '--title t --blocking 5' '--title t --blocking=5' '--title t --parent 40 --blocked-by 5' '--title "a;b" --blocked-by 5' '--parent 40 --title "a|b" --blocking 5'; do
    check "gh issue create $form names a blocked-by link" "yes" \
        "$(reason 0 auto "gh issue create $form" | grep -q "'gh issue create (blocked-by link)'" && echo yes)"
done
check "a plain gh issue create names gh issue create" "yes" \
    "$(reason 0 auto 'gh issue create --title t --label bug --milestone m' | grep -q "'gh issue create'" && echo yes)"

# A repo flag is read wherever gh takes one: before the subcommand,
# between it and its action, or after the action (#119), in each spelling.
for form in 'issue close 3' 'issue comment 3 --body y' 'issue create --title x' 'issue new --title x' \
    'pr create --fill' 'pr new --fill' 'pr merge 5'; do
    sub=${form%% *} rest=${form#* }
    for repo in '-R o/r' '-R=o/r' '--repo o/r' '--repo=o/r'; do
        check "gh $repo $form" "deny" "$(decision 0 auto "gh $repo $form")"
        check "gh $sub $repo $rest" "deny" "$(decision 0 auto "gh $sub $repo $rest")"
        check "gh $form $repo" "deny" "$(decision 0 auto "gh $form $repo")"
    done
done
check "gh issue -R o/r view is a read" "" "$(decision 0 auto 'gh issue -R o/r view 3')"
check "gh pr --repo o/r list is a read" "" "$(decision 0 auto 'gh pr --repo o/r list')"
check "gh -R o/r api write is still read past the flag" "deny" "$(decision 0 auto 'gh -R o/r api -X PUT repos/o/r/pulls/5/merge')"
check "gh --repo o/r api read is still a read" "" "$(decision 0 auto 'gh --repo o/r api repos/o/r/pulls/5')"

# A git alias in the repo's own config is resolved, since the hook runs
# in the session's working directory.
scratch=$(mktemp -d)
git -C "$scratch" init -q
git -C "$scratch" config alias.ship 'push origin HEAD'
check "git alias from repo config" "deny" "$(cd "$scratch" && decision 0 auto 'git ship')"
check "git alias that does not push" "" \
    "$(git -C "$scratch" config alias.st status; cd "$scratch" && decision 0 auto 'git st')"
command rm -rf "$scratch"

# The refusal says a worker commits only (#278).
check "refusal says a worker commits only" \
    "A background session cannot run 'git push' (#278): a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." \
    "$(reason 0 auto 'git push')"

# A standing grant on the committed default branch lets the matching form
# through; an ungranted action, or a grant read from the working tree only,
# still refuses (#58).
# seed_push <dir>: push the scratch repo's main to its bare origin, past
# the network push URL the hook reads, and fetch so origin/main, where
# grant.sh reads the grants, follows.
seed_push() {
    git -C "$1" -c commit.gpgsign=false push -q "$(git -C "$1" remote get-url origin)" main 2>/dev/null
    git -C "$1" fetch -q origin
}
granted=$(mktemp -d)
remote="$granted.git"
git init -q --bare "$remote"
git init -q -b main "$granted"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
git -C "$granted" remote add origin "$remote"
seed_push "$granted"
git -C "$granted" remote set-head origin main
git -C "$granted" remote set-url --push origin https://example.invalid/granted.git
mkdir -p "$granted/docs/agents"
printf '## Grants\n\n- push\n- issue-close: routine\n- issue-comment\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" add docs/agents/supervision.md
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -m grants
seed_push "$granted"

check "a granted push is refused (#278)" "deny" "$(decision 0 auto 'git push' "$granted")"
check "a granted push in a compound command is refused (#278)" "deny" \
    "$(decision 0 auto 'echo hi && git push' "$granted")"
check "a granted issue close is refused (#278), note cited or not" "deny" \
    "$(decision 0 auto 'gh issue close 42 --comment done' "$granted")"
check "an ungranted action in the same checkout still refuses" "deny" \
    "$(decision 0 auto 'gh pr create --title x --body y' "$granted")"
check "an ungranted gh pr new in the same checkout refuses" "deny" \
    "$(decision 0 auto 'gh pr new --title x --body y' "$granted")"
check "gh api is never granted, even alongside a push grant" "deny" \
    "$(decision 0 auto 'gh api -X PUT repos/o/r/pulls/5/merge' "$granted")"
# A comment or new ticket (#110), granted on its own, by gh issue or the
# gh api write that does the same.
check "a granted issue comment is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue comment 104 --body-file note.md' "$granted")"
check "an issue comment through gh api is refused (#278) on the same grant" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues/104/comments -f body=x' "$granted")"
check "an ungranted issue create beside an issue-comment grant refuses" "deny" \
    "$(decision 0 auto 'gh issue create --title x --body y' "$granted")"
check "a new issue through gh api refuses without an issue-create grant" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues -f title=x' "$granted")"
check "a merge with an issue-comment path in a header value still refuses" "deny" \
    "$(decision 0 auto 'gh api -X POST repos/o/r/pulls/5/merge -H x/issues/1/comments' "$granted")"
check "a merge whose path only ends like an issue comment still refuses" "deny" \
    "$(decision 0 auto 'gh api -X POST repos/o/r/pulls/5/merge/issues/1/comments' "$granted")"
check "two endpoints, one an issue comment, still refuse" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues/1/comments repos/o/r/pulls -f body=x' "$granted")"
check "an issue comment PATCH is not the comment grant" "deny" \
    "$(decision 0 auto 'gh api -X PATCH repos/o/r/issues/1/comments -f body=x' "$granted")"
check "an issue comment piped into a shell is never granted" "deny" \
    "$(decision 0 auto 'echo gh issue comment 3 --body y | sh' "$granted")"
# The comment grant posts a new comment only (#113): editing or deleting
# one, by gh issue comment or gh api, and the GraphQL addComment mutation,
# stay refused.
check "an issue comment --edit-last is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue comment 104 --edit-last --body y' "$granted")"
check "an issue comment --edit-last --create-if-none is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue comment 104 --body y --edit-last --create-if-none' "$granted")"
check "an issue comment --delete-last is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue comment 104 --delete-last --yes' "$granted")"
check "an --edit-last after a body holding parens is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue comment 3 --body "fix (see log)" --edit-last' "$granted")"
check "a --delete-last after a body holding a semicolon is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue comment 3 --body "a; b" --delete-last --yes' "$granted")"
check "a body holding parens still posts on the comment grant (refused, #278)" "deny" \
    "$(decision 0 auto 'gh issue comment 3 --body "fix (see log)"' "$granted")"
check "a REST PATCH of an issue comment is not the comment grant" "deny" \
    "$(decision 0 auto 'gh api -X PATCH repos/o/r/issues/comments/99 -f body=y' "$granted")"
check "a REST DELETE of an issue comment is not the comment grant" "deny" \
    "$(decision 0 auto 'gh api --method DELETE repos/o/r/issues/comments/99' "$granted")"
check "a GraphQL addComment is not the comment grant" "deny" \
    "$(decision 0 auto "gh api graphql -f query='mutation { addComment(input: {subjectId: \"I_1\", body: \"y\"}) { clientMutationId } }'" "$granted")"
# A repo flag after the subcommand changes neither the grant nor its limit
# (#119).
check "gh issue -R o/r comment is refused (#278) on the comment grant" "deny" \
    "$(decision 0 auto 'gh issue -R o/r comment 3 --body x' "$granted")"
check "gh issue -R o/r comment --edit-last is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue -R o/r comment 3 --edit-last' "$granted")"
check "gh issue comment --delete-last --repo=o/r is not the comment grant" "deny" \
    "$(decision 0 auto 'gh issue comment 3 --delete-last --repo=o/r --yes' "$granted")"
check "git -C into a granted repo is refused (#278) from elsewhere" "deny" \
    "$(decision 0 auto "git -C $granted push" "$outside")"
check "git -C into an ungranted repo is refused from a granted one" "deny" \
    "$(decision 0 auto "git -C $outside push" "$granted")"
check "a push piped into a shell is never granted, even alongside a push grant" "deny" \
    "$(decision 0 auto 'echo git push | sh' "$granted")"
# A cd before the git moves the repo the grant is read from (#141).
check "cd into an ungranted repo, then push, is refused from a granted one" "deny" \
    "$(decision 0 auto "cd $outside && git push" "$granted")"
check "cd into a granted repo, then push, is refused (#278) from elsewhere" "deny" \
    "$(decision 0 auto "cd $granted && git push" "$outside")"
# A cd inside sh -c moves only that shell (#104): a push after it runs where
# the outer command stands, and a push inside it where its own cd went.
check "a cd inside sh -c does not move a later push (refused, #278)" "deny" \
    "$(decision 0 auto "sh -c 'cd $outside'; git push" "$granted")"
check "a push inside sh -c follows its own cd" "deny" \
    "$(decision 0 auto "sh -c 'cd $outside && git push'" "$granted")"
check "a heredoc naming a cd does not move a later push (refused, #278)" "deny" \
    "$(decision 0 auto "$(printf 'cat > notes.txt <<EOF\ncd %s\nEOF\ngit push' "$outside")" "$granted")"

# A Project's Distribution repo (#141): a push there needs the Project's
# distribution-push grant, never push, and never the Distribution repo's
# own supervision.md.
dgit_in() { d=$1; shift; git -C "$d" -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"; }
pushed_repo() { # <dir> <grants>: a repo with <grants> in supervision.md on origin/main
    git init -q --bare "$1.git"
    git init -q -b main "$1"
    mkdir -p "$1/docs/agents"
    printf '## Grants\n\n%s\n' "$2" >"$1/docs/agents/supervision.md"
    dgit_in "$1" add docs
    dgit_in "$1" commit -q -m grants
    dgit_in "$1" remote add origin "$1.git"
    seed_push "$1"
    dgit_in "$1" remote set-head origin main
    dgit_in "$1" remote set-url --push origin "https://example.invalid/${1##*/}.git"
}
hproj="$outside/hproj"
hdist="$outside/hdist"
pushed_repo "$hdist" '- push'
pushed_repo "$hproj" '- push'
printf '../hdist\n' >"$hproj/docs/agents/distribution-repo.md"
dgit_in "$hproj" add docs
dgit_in "$hproj" commit -q -m dist
seed_push "$hproj"
hdist_real=$(cd "$hdist" && pwd -P)
check "push grant alone: a push into the Distribution repo is refused" "deny" \
    "$(decision 0 auto "git -C $hdist push origin main" "$hproj")"
check "push grant alone: the refusal names the Distribution repo" \
    "A background session cannot run 'git push in Distribution repo $hdist_real' (#278): a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." \
    "$(reason 0 auto "git -C $hdist push origin main" "$hproj")"
check "push grant alone: a cd into the Distribution repo, then push, is refused" "deny" \
    "$(decision 0 auto "cd ../hdist && git push" "$hproj")"
check "push grant alone: a cd -P into the Distribution repo, then push, is refused" "deny" \
    "$(decision 0 auto "cd -P ../hdist; git push" "$hproj")"
# A cd in a subshell, a pipe or a background job leaves the folder as it
# was, so it is not followed.
printf 'c2a368ee\nproject %s\n' "$hproj" >"$(git -C "$hdist" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
check "a cd in a subshell is not followed into the Project" "deny" \
    "$(decision 0 auto "(cd ../hproj); git push origin main" "$hdist")"
check "a cd in a pipe is not followed into the Project" "deny" \
    "$(decision 0 auto "cd ../hproj | true; git push origin main" "$hdist")"
check "a cd in a background job is not followed into the Project" "deny" \
    "$(decision 0 auto "cd ../hproj & git push origin main" "$hdist")"
command rm -f "$(git -C "$hdist" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
check "push grant alone: the Project's own push is refused (#278)" "deny" \
    "$(decision 0 auto "git push origin main" "$hproj")"
check "push grant alone: with no marker, a session in the Distribution repo reads its own grants (refused, #278)" "deny" \
    "$(decision 0 auto "git push origin main" "$hdist")"
printf 'c2a368ee\nproject %s\n' "$hproj" >"$(git -C "$hdist" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
check "push grant alone: with the worker's marker, a session in the Distribution repo is refused" "deny" \
    "$(decision 0 auto "git push origin main" "$hdist")"
# The marker sits in the repo's main git folder (#287), so a session in a
# linked worktree of the Distribution repo finds the Project there, and the
# push is named by the main checkout's path (#298).
dgit_in "$hdist" worktree add -q "$outside/hdist-wt" -b hdist-wt
check "push grant alone: from a linked worktree of the Distribution repo, the push is a Distribution repo push" \
    "A background session cannot run 'git push in Distribution repo $hdist_real' (#278): a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." \
    "$(reason 0 auto "git push origin main" "$outside/hdist-wt")"
printf '## Grants\n\n- distribution-push\n' >"$hproj/docs/agents/supervision.md"
dgit_in "$hproj" commit -q -am 'distribution-push only'
seed_push "$hproj"
check "distribution-push grant: a push into the Distribution repo is refused (#278)" "deny" \
    "$(decision 0 auto "git -C $hdist push origin main" "$hproj")"
check "distribution-push grant: and from a session in it, by its marker (refused, #278)" "deny" \
    "$(decision 0 auto "git push origin main" "$hdist")"
check "distribution-push grant alone: the Project's own push is refused" "deny" \
    "$(decision 0 auto "git push origin main" "$hproj")"
# checked-push is read only by the supervisor's Push on approval (#188): a
# worker's push under it alone, in either repo, is refused as with no grant.
printf '## Grants\n\n- checked-push: code-only pushes\n' >"$hproj/docs/agents/supervision.md"
dgit_in "$hproj" commit -q -am 'checked-push only'
seed_push "$hproj"
check "checked-push grant alone: the Project's own push is refused" "deny" \
    "$(decision 0 auto "git push origin main" "$hproj")"
check "checked-push grant alone: a push into the Distribution repo is refused" "deny" \
    "$(decision 0 auto "git -C $hdist push origin main" "$hproj")"
check "checked-push grant alone: a session in the Distribution repo is refused" "deny" \
    "$(decision 0 auto "git push origin main" "$hdist")"
# The issue-close grant covers the worker's ticket after its work is pushed
# (#186): while the Distribution repo holds commits its upstream lacks, the
# close is refused and waits for Push on approval.
printf '## Grants\n\n- issue-close\n' >"$hproj/docs/agents/supervision.md"
dgit_in "$hproj" commit -q -am 'issue-close only'
seed_push "$hproj"
dgit_in "$hdist" branch -q -u origin/main main
check "issue-close grant, Distribution repo pushed: the close is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue close 186 --comment done' "$hproj")"
dgit_in "$hdist" commit -q --allow-empty -m 'the ticket code'
check "issue-close grant, Distribution commit unpushed: the close is refused" "deny" \
    "$(decision 0 auto 'gh issue close 186 --comment done' "$hproj")"
check "issue-close grant, Distribution commit unpushed: the reason is the commit-only one" \
    "A background session cannot run 'gh issue close' (#278): a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." \
    "$(reason 0 auto 'gh issue close 186' "$hproj")"
check "issue-close grant, Distribution commit unpushed: refused from a session in the Distribution repo too" "deny" \
    "$(decision 0 auto 'gh issue close 186' "$hdist")"
check "issue-close grant, Distribution commit unpushed: a comment is not held" "deny" \
    "$(decision 0 auto 'gh issue comment 186 --body x' "$hproj")"
seed_push "$hdist"
check "issue-close grant, Distribution commit pushed: the close is refused (#278) again" "deny" \
    "$(decision 0 auto 'gh issue close 186' "$hproj")"
dgit_in "$hdist" checkout -q -b local-only
check "issue-close grant, Distribution branch with no upstream: the close is refused" "deny" \
    "$(decision 0 auto 'gh issue close 186' "$hproj")"
dgit_in "$hdist" checkout -q main
# A Distribution path that is a plain folder inside the Project's repo is no
# repo of its own, so the Project's own unpushed commit does not hold it.
mkdir -p "$hproj/plain"
printf 'plain\n' >"$hproj/docs/agents/distribution-repo.md"
dgit_in "$hproj" commit -q -am 'dist is a plain folder'
seed_push "$hproj"
dgit_in "$hproj" commit -q --allow-empty -m 'unpushed Project commit'
check "issue-close grant, a plain-folder Distribution path: the close is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue close 186' "$hproj")"

# classify_close_held, as answer.sh and before-clear.sh call it: the
# Project's marker sits in its main git folder (#287), so a close is held
# from a linked worktree of the Project as from its main checkout (#298).
# The Project's committed doc names no repo here, so only the marker's
# `distribution` line can hold it.
held_in() { # <dir> [<id>] [<PATH>]: classify_held for a close in <dir>
    (
        [ -z "${3:-}" ] || PATH=$3
        . "$CLAUDE_PLUGIN_ROOT/scripts/shared-action-classify.sh"
        classify_git_cmd=$real_git
        classify_distribution_sh="$CLAUDE_PLUGIN_ROOT/skills/supervise/scripts/distribution.sh"
        classify_close_held "$1" "${2:-}"
        printf '%s' "$classify_held"
    )
}
# The real git, not worker-bin's wrapper, which a worker-style run puts
# first on PATH and which would find the fake git again.
real_git=$(PATH=$(printf '%s\n' "$PATH" | tr : '\n' | grep -v '/worker-bin$' | paste -sd : -) && command -v git)
dgit_in "$hproj" worktree add -q "$outside/hproj-wt" -b hproj-wt
dgit_in "$hdist" commit -q --allow-empty -m 'unpushed Distribution commit'
hproj_marker=$(git -C "$hproj" rev-parse --path-format=absolute --git-path mp-supervise-worker)
printf 'c2a368ee\ndistribution %s\n' "$hdist" >"$hproj_marker"
check "held close: with no worker id, held from the Project's main checkout" \
    "Distribution repo $hdist_real holds 1 commit its upstream lacks" "$(held_in "$hproj")"
check "held close: with no worker id, held from a linked worktree of the Project" \
    "Distribution repo $hdist_real holds 1 commit its upstream lacks" "$(held_in "$outside/hproj-wt")"
# Every marker read runs the caller's git (classify_git_cmd), never the git
# on PATH, which here is a fake that fails: the launch's marker is read
# through marker.sh with the worker's id, so origin is never asked.
mkdir -p "$outside/failbin"
printf '#!/bin/sh\nexit 1\n' >"$outside/failbin/git"
chmod +x "$outside/failbin/git"
check "held close: the fake git on PATH is the one found" "$outside/failbin/git" \
    "$(PATH="$outside/failbin:$PATH"; command -v git)"
check "held close: the launch's marker is read with the caller's git" \
    "Distribution repo $hdist_real holds 1 commit its upstream lacks" \
    "$(held_in "$outside/hproj-wt" c2a368ee "$outside/failbin:$PATH")"
command rm -f "$hproj_marker"
# distribution.sh reads a relative Distribution path from the Project's main
# checkout (#301): from a linked worktree away from the Project, where
# `../hdist` names nothing, the repo is still found, with no marker and no
# worker id (#298).
command rm -f "$(git -C "$hdist" rev-parse --path-format=absolute --git-path mp-supervise-worker)"
printf '../hdist\n' >"$hproj/docs/agents/distribution-repo.md"
dgit_in "$hproj" commit -q -am 'dist is ../hdist again'
seed_push "$hproj"
mkdir -p "$outside/deep"
dgit_in "$hproj" worktree add -q "$outside/deep/hproj-wt" -b hproj-deep
check "held close: with no marker or id, held from the Project's main checkout" \
    "Distribution repo $hdist_real holds 1 commit its upstream lacks" "$(held_in "$hproj")"
check "held close: with no marker or id, held from a linked worktree away from the Project" \
    "Distribution repo $hdist_real holds 1 commit its upstream lacks" "$(held_in "$outside/deep/hproj-wt")"
check "push from a linked worktree away from the Project: a push into the Distribution repo names it" \
    "A background session cannot run 'git push in Distribution repo $hdist_real' (#278): a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." \
    "$(reason 0 auto "git -C $hdist push origin main" "$outside/deep/hproj-wt")"

ungranted=$(mktemp -d)
git init -q -b main "$ungranted"
git -C "$ungranted" remote add origin https://example.invalid/ungranted.git
git -C "$ungranted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
mkdir -p "$ungranted/docs/agents"
printf '## Grants\n\n- push\n' >"$ungranted/docs/agents/supervision.md"
check "a grant only in the working tree, not pushed, still refuses" "deny" \
    "$(decision 0 auto 'git push' "$ungranted")"
printf '## Grants\n\n- issue-create\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "issue-create only"
seed_push "$granted"
check "a granted issue create is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue create --title x --body y --label ready-for-agent' "$granted")"
check "a new issue through gh api is refused (#278) on the same grant" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues -f title=x' "$granted")"
check "an ungranted issue comment beside an issue-create grant refuses" "deny" \
    "$(decision 0 auto 'gh issue comment 104 --body y' "$granted")"
check "a GraphQL createIssue is not the issue-create grant" "deny" \
    "$(decision 0 auto "gh api graphql -f query='mutation { createIssue(input: {repositoryId: \"R_1\", title: \"x\"}) { issue { number } } }'" "$granted")"
check "a sub-issue link is not the issue-create grant" "deny" \
    "$(decision 0 auto 'gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9' "$granted")"
# The sub-issue grant (#162) covers linking a child and reordering a
# parent's sub-issues, and no other gh api write to an issue.
printf '## Grants\n\n- sub-issue\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "sub-issue only"
seed_push "$granted"
check "a granted sub-issue link is refused (#278)" "deny" \
    "$(decision 0 auto 'gh api --method POST repos/{owner}/{repo}/issues/40/sub_issues -F sub_issue_id=9' "$granted")"
check "a granted sub-issue link with an implicit POST is refused (#278)" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues/40/sub_issues -F sub_issue_id=9' "$granted")"
check "a granted sub-issue reorder is refused (#278)" "deny" \
    "$(decision 0 auto 'gh api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8' "$granted")"
check "a sub-issue grant does not cover a PATCH of the issue" "deny" \
    "$(decision 0 auto 'gh api -X PATCH repos/o/r/issues/40 -f state=closed' "$granted")"
check "a sub-issue grant does not cover removing a sub-issue" "deny" \
    "$(decision 0 auto 'gh api -X DELETE repos/o/r/issues/40/sub_issue -F sub_issue_id=9' "$granted")"
check "a sub-issue grant does not cover a POST to the priority path" "deny" \
    "$(decision 0 auto 'gh api -X POST repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9' "$granted")"
check "a sub-issue grant does not cover a PATCH of the sub_issues list" "deny" \
    "$(decision 0 auto 'gh api -X PATCH repos/o/r/issues/40/sub_issues -F sub_issue_id=9' "$granted")"
check "a sub-issue grant does not cover a second path" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues/40/sub_issues repos/o/r/pulls -F sub_issue_id=9' "$granted")"
check "a sub-issue grant does not cover an issue create" "deny" \
    "$(decision 0 auto 'gh issue create --title x --body y' "$granted")"
check "a GraphQL addSubIssue is not the sub-issue grant" "deny" \
    "$(decision 0 auto "gh api graphql -f query='mutation { addSubIssue(input: {issueId: \"I_1\", subIssueId: \"I_2\"}) { issue { number } } }'" "$granted")"
# A ? or # in the owner or repo would send the call to the repo itself, and
# a .. segment could step out of the granted path.
check "a sub-issue grant does not cover a query hiding a repo PATCH" "deny" \
    "$(decision 0 auto "gh api -X PATCH 'repos/o/r?x=/issues/1/sub_issues/priority' -f private=false" "$granted")"
check "a sub-issue grant does not cover a fragment hiding the path" "deny" \
    "$(decision 0 auto "gh api 'repos/o/r#/issues/1/sub_issues' -F sub_issue_id=9" "$granted")"
check "a sub-issue grant does not cover a .. segment" "deny" \
    "$(decision 0 auto 'gh api -X PATCH repos/o/../issues/1/sub_issues/priority -F sub_issue_id=9' "$granted")"
check "a granted sub-issue link to a dotted repo name is refused (#278)" "deny" \
    "$(decision 0 auto 'gh api repos/o/.github/issues/40/sub_issues -F sub_issue_id=9' "$granted")"
check "a sub-issue grant does not cover a label edit" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label in-motion' "$granted")"
# gh issue edit's link flags are the same link (#202); its unlink flags,
# like the DELETE, are not the grant's.
check "a granted --parent link is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --parent 40' "$granted")"
check "a granted --parent= link is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --parent=40' "$granted")"
check "a granted --add-sub-issue link is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 40 --add-sub-issue 23' "$granted")"
check "a granted link of two children is refused (#278)" "deny" \
    "$(decision 0 auto 'gh -R o/r issue edit 40 --add-sub-issue 23 --add-sub-issue 24' "$granted")"
check "a granted link with a quoted semicolon is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 40 --add-sub-issue "5;6"' "$granted")"
check "a granted link beside a git commit -m is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --parent 40 && git commit -S -s -m msg -- f' "$granted")"
check "a sub-issue grant does not cover --remove-parent" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --remove-parent' "$granted")"
check "a sub-issue grant does not cover --remove-sub-issue" "deny" \
    "$(decision 0 auto 'gh issue edit 40 --remove-sub-issue 23' "$granted")"
check "a sub-issue grant does not cover a link beside an unlink" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --parent 40 --remove-sub-issue 5' "$granted")"
check "a sub-issue grant does not cover a link beside a label" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --add-label bug --parent 40' "$granted")"
check "a sub-issue grant does not cover a link beside a title" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --parent 40 --title t' "$granted")"
check "a title after a quoted semicolon is not the sub-issue grant" "deny" \
    "$(decision 0 auto 'gh issue edit 40 --add-sub-issue "5;6" --title t' "$granted")"
check "a title after a quoted semicolon names other fields" "yes" \
    "$(reason 0 auto 'gh issue edit 40 --add-sub-issue "5;6" --title t' "$granted" | grep -q "'gh issue edit (other fields)'" && echo yes)"
check "an unlink in a second gh issue edit is not the sub-issue grant" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --parent 40; gh issue edit 24 --remove-parent' "$granted")"
# Two gh issue edits with different granted names are a label edit beside a
# link, which no one grant covers, in either order.
check "a label edit before a link is not the sub-issue grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label x; gh issue edit 6 --parent 40' "$granted")"
# Under sub-issue alone, the reason names the part no grant covers, the
# label edit (#191); with both grants the pair still refuses, as label and
# other fields, below.
check "a label edit beside a link names the ungranted label part" "yes" \
    "$(reason 0 auto 'gh issue edit 5 --add-label x; gh issue edit 6 --parent 40' "$granted" | grep -q "'gh issue edit (label)'" && echo yes)"
check "a link before a label edit is not the sub-issue grant" "deny" \
    "$(decision 0 auto 'gh issue edit 6 --parent 40; gh issue edit 5 --add-label x' "$granted")"
check "a title after a label edit and a link is not the sub-issue grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label x; gh issue edit 6 --parent 40; gh issue edit 7 --title t' "$granted")"
check "a title edit is not the sub-issue grant" "deny" \
    "$(decision 0 auto 'gh issue edit 23 --title t' "$granted")"
check "a link piped into a shell is never granted" "deny" \
    "$(decision 0 auto "echo 'gh issue edit 5 --parent 40' | sh" "$granted")"
check "gh issue edit --help under the sub-issue grant is not refused" "" \
    "$(decision 0 auto 'gh issue edit --help' "$granted")"
# The label grant (#184) covers a gh issue edit that only adds or removes
# labels. One that changes another field, and any label write through gh
# api, stay refused.
printf '## Grants\n\n- label: relabels\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "label only"
seed_push "$granted"
check "a granted label edit is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label in-motion' "$granted")"
check "a granted relabel of two labels is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 118 --remove-label ready-for-agent --add-label ready-for-human' "$granted")"
check "a granted label edit with a quoted label is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label "needs triage"' "$granted")"
for repo in '-R o/r' '-R=o/r' '--repo o/r' '--repo=o/r' '-Ro/r'; do
    check "a granted label edit with gh $repo first is refused (#278)" "deny" \
        "$(decision 0 auto "gh $repo issue edit 5 --add-label x" "$granted")"
    check "a granted label edit with gh issue $repo edit is refused (#278)" "deny" \
        "$(decision 0 auto "gh issue $repo edit 5 --add-label x" "$granted")"
    check "a granted label edit with $repo last is refused (#278)" "deny" \
        "$(decision 0 auto "gh issue edit 5 --add-label x $repo" "$granted")"
done
check "a label edit with --body is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label x --body y' "$granted")"
check "a label edit with --title is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --title y --remove-label x' "$granted")"
check "a label edit with -t is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label=x -t y' "$granted")"
check "a label edit with --add-assignee is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label x --add-assignee me' "$granted")"
check "a title after a quoted semicolon is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label "a;b" --title t' "$granted")"
check "a body after a quoted pipe is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label "a|b" --body t' "$granted")"
check "a joined -tT after a quoted semicolon is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label "a;b" -tT' "$granted")"
check "a joined -bX after a quoted semicolon is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label "a;b" -bX' "$granted")"
check "a granted label edit with a quoted semicolon is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label "a;b" -R o/r' "$granted")"
check "a link before a label edit is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 6 --parent 40; gh issue edit 5 --add-label x' "$granted")"
check "a label edit before a link is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label x; gh issue edit 6 --parent 40' "$granted")"
# Only the gh issue edit's own words are read for another field: a flag on
# another command beside it is that command's.
check "a granted label edit beside a git commit -m is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label in-motion && git commit -S -s -m msg -- f' "$granted")"
check "a granted label edit after a git commit -m is refused (#278)" "deny" \
    "$(decision 0 auto 'git commit -m msg -- f; gh issue edit 5 --add-label in-motion' "$granted")"
check "a granted label edit piped to tail is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label in-motion 2>&1 | tail -1' "$granted")"
check "a title in a second gh issue edit is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label x; gh issue edit 6 --add-label y --title t' "$granted")"
check "a title after an escaped semicolon is not the label grant" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label a\;b --title t' "$granted")"
check "a title after an unclosed quote is not the label grant" "deny" \
    "$(decision 0 auto "gh issue edit 5 --add-label 'a; --title t" "$granted")"
check "a title after a newline in single quotes is not the label grant" "deny" \
    "$(decision 0 auto "$(printf "gh issue edit 5 --add-label 'a\nb' --title t")" "$granted")"
check "a title after a newline in double quotes is not the label grant" "deny" \
    "$(decision 0 auto "$(printf 'gh issue edit 5 --add-label "a\nb" --title t')" "$granted")"
check "a title after a continued line is not the label grant" "deny" \
    "$(decision 0 auto "$(printf 'gh issue edit 5 --add-label x \\\n  --title t')" "$granted")"
check "a granted label edit on its own line is refused (#278)" "deny" \
    "$(decision 0 auto "$(printf 'git commit -m msg -- f\ngh issue edit 5 --add-label in-motion')" "$granted")"
for field in '--title x' '--body y' '--add-assignee me' '--milestone m' '--add-blocked-by 7' '--parent 40' '--remove-parent'; do
    check "a label grant does not cover gh issue edit $field" "deny" \
        "$(decision 0 auto "gh issue edit 5 $field" "$granted")"
done
check "a label grant does not cover a label beside a link" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label bug --parent 40' "$granted")"
check "a label edit piped into a shell is never granted" "deny" \
    "$(decision 0 auto 'echo gh issue edit 5 --add-label x | sh' "$granted")"
check "a label grant does not cover an issue comment" "deny" \
    "$(decision 0 auto 'gh issue comment 5 --body y' "$granted")"
check "a label grant does not cover a REST label POST" "deny" \
    "$(decision 0 auto 'gh api repos/o/r/issues/5/labels -f "labels[]=x"' "$granted")"
check "a label grant does not cover a REST label DELETE" "deny" \
    "$(decision 0 auto 'gh api -X DELETE repos/o/r/issues/5/labels/x' "$granted")"
check "a label grant does not cover a REST label PUT" "deny" \
    "$(decision 0 auto 'gh api -X PUT repos/o/r/issues/5/labels -f "labels[]=x"' "$granted")"
check "a label grant does not cover a query hiding a REST label write" "deny" \
    "$(decision 0 auto "gh api 'repos/o/r?x=/issues/5/labels' -f 'labels[]=x'" "$granted")"
check "a label grant does not cover a fragment hiding a REST label write" "deny" \
    "$(decision 0 auto "gh api 'repos/o/r#/issues/5/labels' -f 'labels[]=x'" "$granted")"
check "a label grant does not cover a .. segment in a REST label write" "deny" \
    "$(decision 0 auto 'gh api repos/o/../issues/5/labels -f "labels[]=x"' "$granted")"
check "a GraphQL addLabelsToLabelable is not the label grant" "deny" \
    "$(decision 0 auto "gh api graphql -f query='mutation { addLabelsToLabelable(input: {labelableId: \"I_1\", labelIds: [\"L_1\"]}) { clientMutationId } }'" "$granted")"
printf '## Grants\n\n- label: relabels\n- issue-comment: findings\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "label and comment"
seed_push "$granted"
check "a granted label edit beside a granted comment -F is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue edit 5 --add-label in-motion; gh issue comment 5 -F /tmp/x.md' "$granted")"
# gh pr new is gh's alias for gh pr create (#120): the same grant covers it.
printf '## Grants\n\n- pr-create\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "pr-create only"
seed_push "$granted"
check "a granted pr create is refused (#278)" "deny" \
    "$(decision 0 auto 'gh pr create --fill' "$granted")"
check "a granted gh pr new is refused (#278)" "deny" \
    "$(decision 0 auto 'gh pr new --fill' "$granted")"
check "a granted gh pr -R o/r new is refused (#278)" "deny" \
    "$(decision 0 auto 'gh pr -R o/r new --fill' "$granted")"
# A gh issue create with --parent needs both issue-create and sub-issue
# (#218); one alone refuses it.
parent_forms='--title t --parent 40|--title t --parent=40|-t "a;b" --parent 40'
grant_with() { # <grant>...: commit and push a supervision.md granting them
    { printf '## Grants\n\n'; for g in "$@"; do printf -- '- %s\n' "$g"; done; } >"$granted/docs/agents/supervision.md"
    git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "grants: $*"
    seed_push "$granted"
}
for grants in issue-create sub-issue 'issue-create sub-issue'; do
    # shellcheck disable=SC2086
    grant_with $grants
    # Both granted is refused too (#278).
    expect=deny
    oldIFS=$IFS IFS='|'
    for form in $parent_forms; do
        IFS=$oldIFS
        check "gh issue create $form under $grants" "$expect" "$(decision 0 auto "gh issue create $form" "$granted")"
    done
    IFS=$oldIFS
    check "gh issue new --parent under $grants" "$expect" "$(decision 0 auto 'gh issue new --title t --parent 40' "$granted")"
done
check "a plain create beside a quoted create --parent is the link" "deny" \
    "$(grant_with issue-create; decision 0 auto 'gh issue create --title x; gh issue create -t "a;b" --parent 40' "$granted")"
check "a plain create under issue-create is refused (#278) as before" "deny" \
    "$(decision 0 auto 'gh issue create --title t --label bug --milestone m' "$granted")"
check "a piped create --parent stays refused under issue-create" "deny" \
    "$(decision 0 auto "echo 'gh issue create --title t --parent 40' | sh" "$granted")"
grant_with push issue-close issue-comment issue-create pr-create pr-merge sub-issue label
for form in '--title t --blocked-by 5' '--title t --blocked-by=5' '--title t --blocking 5' '--title t --parent 40 --blocked-by 5' '--title "a;b" --blocked-by 5'; do
    check "gh issue create $form is refused under every grant" "deny" \
        "$(decision 0 auto "gh issue create $form" "$granted")"
done
for form in 'delete 23 --yes' 'transfer 23 o/r' 'reopen 23' 'reopen 23 -c x' 'pin 23' 'unpin 23' 'lock 23' 'unlock 23' 'develop 23'; do
    check "gh issue $form is refused under every grant" "deny" "$(decision 0 auto "gh issue $form" "$granted")"
done
check "a piped create --parent stays refused under every grant" "deny" \
    "$(decision 0 auto "echo 'gh issue create --title t --parent 40' | sh" "$granted")"
check "a create --parent is refused (#278) under every grant" "deny" \
    "$(decision 0 auto 'gh issue create --title t --parent 40' "$granted")"
# On a Local Markdown tracker (#234), grant.sh answers a tracker action with
# exit 3, which the hook reads as no grant: a gh tracker write is refused
# there under every grant, since its tracker writes are ticket-file edits.
printf '# Issue tracker: Local Markdown\n' >"$granted/docs/agents/issue-tracker.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t add docs/agents/issue-tracker.md
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -m "a local tracker"
seed_push "$granted"
for c in 'gh issue comment 3 -b x' 'gh issue close 3' 'gh issue create --title t' 'gh issue edit 3 --add-label x' 'gh issue edit 3 --parent 40' \
    "gh api --method POST 'repos/{owner}/{repo}/issues/40/sub_issues' -F sub_issue_id=9" \
    "gh api --method PATCH 'repos/{owner}/{repo}/issues/40/sub_issues/priority' -F sub_issue_id=9 -F after_id=8"; do
    check "local tracker: $c is refused under every grant" "deny" "$(decision 0 auto "$c" "$granted")"
done
check "local tracker: a pr create still is refused (#278) under its grant" "deny" \
    "$(decision 0 auto 'gh pr create --fill' "$granted")"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t rm -q docs/agents/issue-tracker.md
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -m "no tracker doc"
seed_push "$granted"
check "a label edit beside a link still refuses with both grants, naming the label edit" "yes" \
    "$(reason 0 auto 'gh issue edit 5 --add-label x; gh issue edit 6 --parent 40' "$granted" | grep -q "'gh issue edit (label)'" && echo yes)"
# Each part a command runs is checked against its own grant (#191): a
# granted part first no longer carries an ungranted one behind it, in a
# sequence, a nested shell or a piped one.
grant_with issue-comment issue-create
for c in 'gh issue comment 1 -b x; gh pr create' \
    'gh issue create -t x; gh issue delete 23 --yes' \
    'gh issue comment 3 -b x; gh issue delete 23 --yes' \
    'gh issue comment 3 -b x && gh issue create --parent 40 -t y' \
    'gh issue create -t x; gh issue edit 3 --title y' \
    'gh issue comment 3 -b x && gh issue edit 3 --add-label y' \
    'gh issue comment 3 -b x; git push' \
    'gh issue comment 3 -b x; sh -c "gh pr merge 5"' \
    'sh -c "gh issue comment 3 -b x; gh pr merge 5"' \
    'gh issue comment 3 -b x; echo gh pr create | sh' \
    'gh issue comment 3 -b x; gh issue comment 4 --delete-last'; do
    check "a granted part does not carry: $c" "deny" "$(decision 0 auto "$c" "$granted")"
done
for form in 'delete 23 --yes' 'transfer 23 o/r' 'reopen 23' 'pin 23' 'unpin 23' 'lock 23' 'unlock 23' 'develop 23'; do
    check "gh issue $form behind a granted comment is refused" "deny" \
        "$(decision 0 auto "gh issue comment 3 -b x && gh issue $form" "$granted")"
done
check "the refusal names the first part, granted or not" \
    "A background session cannot run 'gh issue comment'" \
    "$(reason 0 auto 'gh issue comment 1 -b x; gh pr create' "$granted" | sed 's/ (#278).*//')"
check "two granted parts go through (refused, #278)" "deny" \
    "$(decision 0 auto 'gh issue comment 3 -b x && gh issue create -t y' "$granted")"
check "a granted part beside a read is refused (#278)" "deny" \
    "$(decision 0 auto 'gh issue view 3; gh issue comment 3 -b x; gh issue list' "$granted")"
# --list, which only actions.sh passes, prints each part's form and words,
# a tab between, in the order the shell runs them.
list() { # <command> [<cwd>]
    jq -cn --arg cmd "$1" '{permission_mode:"auto",tool_name:"Bash",tool_input:{command:$cmd}}' |
        (cd "${2:-.}" && CLAUDE_CODE_SESSION_ATTENDED=0 sh "$CLAUDE_PLUGIN_ROOT/scripts/deny-shared-actions.sh" --list)
}
tab=$(printf '\t')
check "--list names each part of a chained command" \
    "gh issue comment${tab}gh issue comment 131 --body-file c.md
gh issue edit (label)${tab}gh issue edit 131 --remove-label ready-for-agent --add-label ready-for-human" \
    "$(list 'gh issue comment 131 --body-file c.md && gh issue edit 131 --remove-label ready-for-agent --add-label ready-for-human' "$granted")"
check "--list prints nothing for a command with no shared part" "" "$(list 'gh issue view 3; git status' "$granted")"
check "--list keeps a quoted word whole, in quotes" "gh issue comment${tab}gh issue comment 3 -b 'a; b'" \
    "$(list "gh issue comment 3 -b 'a; b'" "$granted")"
# Each part is named from its own words: another part's flag is not its.
check "--list: an edit-last comment does not rename the plain one beside it" \
    "gh issue comment${tab}gh issue comment 5 --body x
gh issue comment (edit)${tab}gh issue comment 6 --edit-last" \
    "$(list 'gh issue comment 5 --body x; gh issue comment 6 --edit-last' "$granted")"
check "--list: a title edit does not rename the label edit beside it" \
    "gh issue edit (label)${tab}gh issue edit 5 --add-label x
gh issue edit (other fields)${tab}gh issue edit 6 --title t" \
    "$(list 'gh issue edit 5 --add-label x; gh issue edit 6 --title t' "$granted")"
check "--list: a create --parent does not rename the plain create beside it" \
    "gh issue create${tab}gh issue create -t t
gh issue create (sub-issue link)${tab}gh issue create -t u --parent 4" \
    "$(list 'gh issue create -t t; gh issue create -t u --parent 4' "$granted")"
check "the refusal names the comment, the first part" \
    "A background session cannot run 'gh issue comment'" \
    "$(reason 0 auto 'gh issue comment 3 -b x; gh issue edit 6 --title t' "$granted" | sed 's/ (#278).*//')"
# Text the lexer cannot read falls back to the quote-blind split, where a
# quoted separator cuts --edit-last off its comment; the whole-command pass
# still refuses it.
check "a fallback split cannot hide --edit-last from the granted comment" "deny" \
    "$(decision 0 auto 'gh issue comment 3 --body "a; b" --edit-last; echo "' "$granted")"
# An output flag's value and a redirect are no endpoint words (#227): each
# granted gh api form is still its form with one added, and an ungranted
# write still refuses. A header or another host stays ungranted.
printf '## Grants\n\n- issue-comment\n- issue-create\n- sub-issue\n' >"$granted/docs/agents/supervision.md"
git -C "$granted" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -am "gh api grants"
seed_push "$granted"
for form in \
    "--method POST 'repos/{owner}/{repo}/issues/40/sub_issues' -F sub_issue_id=9" \
    "-X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8" \
    "repos/o/r/issues/40/comments -F body=x" \
    "repos/o/r/issues -f title=x"; do
    for extra in "--jq .number" "--jq=.number" "-q .number" "-q.number" \
        "--template '{{.number}}'" "--template={{.number}}" "-t '{{.number}}'" "-t{{.number}}" \
        "--cache 1h" "--cache=1h" \
        ">/dev/null" "2>&1" "> /dev/null" "<f" "< f" ">/dev/null 2>&1; echo rc=\$?" "--jq .number </dev/null"; do
        check "granted gh api $form with $extra is refused (#278)" "deny" \
            "$(decision 0 auto "gh api $form $extra" "$granted")"
    done
    for extra in "-H 'Accept: x'" "--header=Accept:x" "-HAccept:x" "--hostname example.com" "--hostname=example.com"; do
        check "granted gh api $form with $extra still refuses" "deny" \
            "$(decision 0 auto "gh api $form $extra" "$granted")"
    done
done
for form in "-X POST repos/o/r/issues/40/labels -f labels[]=x" "-X PATCH repos/o/r/issues/comments/7 -f body=x"; do
    for extra in "--jq .id" "-q.id" ">/dev/null" "2>&1" "</dev/null"; do
        check "ungranted gh api $form with $extra still refuses" "deny" \
            "$(decision 0 auto "gh api $form $extra" "$granted")"
    done
done
# A quoted redirect word that names an API target is what gh would read as
# its endpoint, so it still counts and the form stays a plain write.
check "a quoted '>' before a second target still refuses" "deny" \
    "$(decision 0 auto "gh api repos/o/r/issues/40/comments -F body=x '>' repos/o/r/pulls" "$granted")"
check "a quoted '>pulls' word still refuses" "deny" \
    "$(decision 0 auto "gh api repos/o/r/issues/40/comments -F body=x '>repos/o/r/pulls'" "$granted")"
# A quoted redirect word given as a flag's value is that value, and cannot
# pass over the header or host flag after it.
for extra in "-p '>' --hostname=evil.example" "-H '>' -HX:y" "--preview '<' --hostname=evil.example" "--header '>' --header=X:y"; do
    check "a quoted redirect as a flag value before $extra still refuses" "deny" \
        "$(decision 0 auto "gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9 $extra" "$granted")"
done
check "a granted link with a quoted path and nothing added is refused (#278)" "deny" \
    "$(decision 0 auto "gh api --method POST 'repos/{owner}/{repo}/issues/40/sub_issues' -F sub_issue_id=9" "$granted")"
check "an output flag after -- is an endpoint word to gh, and refuses" "deny" \
    "$(decision 0 auto "gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9 -- --jq .number" "$granted")"
check "a link with a header names plain gh api POST" "yes" \
    "$(reason 0 auto "gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9 --jq .number -H x" "$granted" | grep -q "'gh api POST'" && echo yes)"

command rm -rf "$granted" "$remote" "$ungranted"

# A command that is not a shared action goes through.
check "gh pr view (not a shared action)" "" "$(decision 0 auto 'gh pr view 5')"
check "gh api read (GET)" "" "$(decision 0 auto 'gh api repos/o/r/pulls/5')"
check "gh api read with -X GET and a field" "" "$(decision 0 auto 'gh api -X GET repos/o/r/issues -f state=open')"
check "gh api graphql query" "" "$(decision 0 auto "gh api graphql -f query='{ viewer { login } }'")"
check "bash -c without a shared action" "" "$(decision 0 auto 'bash -c "git status && echo push"')"
check "command -v git" "" "$(decision 0 auto 'command -v git')"
check "sh running a script file" "" "$(decision 0 auto 'sh tests/some.test.sh')"
check "piped into sh without a shared action" "" "$(decision 0 auto 'echo git status | sh')"
check "gh api contents read" "" "$(decision 0 auto 'gh api repos/o/r/contents/README.md')"

# The hook sees only the command text, never what a named script goes on to
# run, so a script that pushes gets past it whatever its content; the
# wrappers in tests/worker-bin.test.sh catch it there (docs/adr/0006).
check "a script that runs git push is not inspected" "" \
    "$(decision 0 auto 'sh scripts/granted-push.sh')"

# Commands that only resemble a refused form.
check "git commit whose message says push" "" \
    "$(decision 0 auto 'git commit -m "remember to push later"')"
check "git status" "" "$(decision 0 auto 'git status')"
check "a git-named command that is not git" "" "$(decision 0 auto 'mygit push')"
check "gh issue list is not gh issue close" "" "$(decision 0 auto 'gh issue list')"
check "gh api read of an issue's comments" "" "$(decision 0 auto 'gh api repos/o/r/issues/104/comments')"
check "env with no git/gh is unaffected" "" "$(decision 0 auto 'env NODE_ENV=test npm test')"

# Text that only names a refused form (#104): quoted text and a heredoc's
# body are data for the command, not commands, so they run.
check "quoted text holding a separated git push runs" "" \
    "$(decision 0 auto 'git commit -m "wip; git push later"')"
check "a quoted heredoc naming git push runs" "" \
    "$(decision 0 auto "$(printf "cat > edit.py <<'EOF'\nsubprocess.run('git push origin main')\nEOF\npython3 edit.py")")"
check "an unquoted heredoc naming git push runs" "" \
    "$(decision 0 auto "$(printf 'python3 - <<EOF\ngit push origin main\nEOF')")"
check "a <<- heredoc naming git push runs" "" \
    "$(decision 0 auto "$(printf "cat > f <<-'EOF'\n\tgit push\n\tEOF\necho done")")"
check "a heredoc naming a piped push runs" "" \
    "$(decision 0 auto "$(printf "cat > t.sh <<'EOF'\necho git push origin main | sh\nEOF")")"
check "a heredoc naming gh pr create runs" "" \
    "$(decision 0 auto "$(printf "python3 - <<'EOF'\ngh pr create --fill\nEOF")")"
check "a heredoc naming gh issue close runs" "" \
    "$(decision 0 auto "$(printf "python3 - <<'EOF'\ngh issue close 5\nEOF")")"
check "a heredoc naming gh issue comment runs" "" \
    "$(decision 0 auto "$(printf "cat > c.md <<'EOF'\ngh issue comment 104 --body x\nEOF")")"
check "a heredoc naming gh issue create runs" "" \
    "$(decision 0 auto "$(printf "cat > c.md <<'EOF'\ngh issue create --title x\nEOF")")"
check "a heredoc naming a gh api PATCH runs" "" \
    "$(decision 0 auto "$(printf "cat > r.sh <<'EOF'\ngh api --method PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=1\nEOF")")"
check "a quoted search for gh forms runs" "" \
    "$(decision 0 auto 'rg -n "gh issue create|gh pr create" plugins </dev/null')"
check "a quoted argument naming gh issue close runs" "" \
    "$(decision 0 auto "printf '%s\n' 'a; gh issue close 3' > note.txt")"
check "a trailing comment naming git push runs" "" \
    "$(decision 0 auto 'git status # then; git push')"
check "a perl edit naming git push runs" "" \
    "$(decision 0 auto "perl -pi -e 's/a/b/; git push origin main' docs/adr/0004.md")"

# Commands that still run a refused form beside such text.
check "a push after a heredoc is refused" "deny" \
    "$(decision 0 auto "$(printf "cat > f <<'EOF'\nnotes\nEOF\ngit push")")"
check "a push after cd && is refused" "deny" "$(decision 0 auto 'cd sub && git push')"
check "a push inside a subshell is refused" "deny" "$(decision 0 auto '(git push)')"
check "sh reading a heredoc that pushes is refused" "deny" \
    "$(decision 0 auto "$(printf "sh <<'EOF'\ngit push\nEOF")")"
check "a heredoc piped into sh is refused" "deny" \
    "$(decision 0 auto "$(printf "cat <<'EOF' | sh\ngit push\nEOF")")"
check "bash -s reading a heredoc is refused" "deny" \
    "$(decision 0 auto "$(printf 'bash -s <<EOF\ngit push\nEOF')")"
check "sh -c of a heredoc's substitution is refused" "deny" \
    "$(decision 0 auto "$(printf "sh -c \"\$(cat <<'EOF'\ngit push\nEOF\n)\"")")"
check "a push in a double-quoted substitution is refused" "deny" \
    "$(decision 0 auto 'x="$(git push)"')"
check "a push in backticks inside quotes is refused" "deny" \
    "$(decision 0 auto 'echo "now `git push` done"')"
check "a push in an unquoted heredoc's substitution is refused" "deny" \
    "$(decision 0 auto "$(printf 'cat <<EOF\n$(git push)\nEOF')")"
check "a push after arithmetic holding << is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo $((1<<2))\ngit push')")"
check "a push after an unclosed quote is refused" "deny" \
    "$(decision 0 auto 'echo "abc; git push')"
check "a push after a word holding # is refused" "deny" "$(decision 0 auto 'a#b; git push')"
check "a push in a process substitution is refused" "deny" "$(decision 0 auto 'tee >(git push) < f')"
# A case pattern's ) inside a substitution does not close it (#291).
check "a push in a case arm in a substitution is refused" "deny" \
    "$(decision 0 auto 'echo "$(case x in a|b) git push;; esac)"')"
check "a push in a case arm in a process substitution is refused" "deny" \
    "$(decision 0 auto 'tee >(case x in a) git push;; esac) < f')"
segs_of() { # <command>: command_segments, separators shown as | and @
    (
        . "$CLAUDE_PLUGIN_ROOT/scripts/shared-action-classify.sh"
        command_segments "$1" | tr '\036\035' '|@'
    )
}
check "command_segments: a case arm in \"\$(...)\" is a command of its own" "nofollow
case|x|in|a
echo|x|>|f
esac
echo|@" "$(segs_of 'echo "$(case x in a) echo x > f;; esac)"')"
check "command_segments: case arms after ;; and ;& in \$(...)" "nofollow
case|x|in|a
:
b
echo|x|>|f
esac
v=@" "$(segs_of 'v=$(case x in a) :;& b) echo x > f;; esac)')"
check "a push in a case arm whose word holds a substitution is refused" "deny" \
    "$(decision 0 auto 'echo "$(case a$(y)b in a) git push;; esac)"')"
# A ) in a comment, a heredoc body or a ${...} inside a substitution does
# not close it (#311).
check "a push after a ) in a comment in a case arm is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$(case x in a) # )\ngit push https://example.invalid/x.git;; esac)"')")"
check "a push after a heredoc body line ) in a case arm is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$(case x in a) cat <<EOF\n)\nEOF\ngit push https://example.invalid/x.git;; esac)"')")"
check "a push after a ) in a \${...} case word is refused" "deny" \
    "$(decision 0 auto 'echo "$(case ${x%)} in a) git push https://example.invalid/x.git;; esac)"')"
check "a push after a ) in a <<- heredoc with a quoted delimiter is refused" "deny" \
    "$(decision 0 auto "$(printf "echo \"\$(cat <<-'E F'\n\t)\n\tE F\ngit push https://example.invalid/x.git)\"")")"
check "a push after a heredoc body line EOF), as zsh reads it, is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$(cat <<EOF\nEOF)\nEOF\ngit push https://example.invalid/x.git)"')")"
check "a << in arithmetic is no heredoc: a push quoted after it is data" "" \
    "$(decision 0 auto 'echo "$(echo $((1<<2))) git push https://example.invalid/x.git"')"
check "a herestring is no heredoc: a push quoted after it is data" "" \
    "$(decision 0 auto 'echo "$(cat <<<x) git push https://example.invalid/x.git"')"
check "\${...} closes at its }: a push quoted after it is data" "" \
    "$(decision 0 auto 'echo "$(echo ${x%a}) git push https://example.invalid/x.git"')"
# A (( is arithmetic only when its inner paren closes right before the
# outer one, as zsh decides it (#320). ((cd x; ...) ) is two subshells, and
# a ) in a comment or a heredoc body inside them closes nothing.
check "a (( subshell in a subshell: a push after a comment holding three ) is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$( ((cd /tmp; : # ) ) )\ngit push https://example.invalid/x.git) ) )"')")"
check "a (( subshell in a subshell: a push after three ) heredoc lines is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$( ((cd /tmp; cat <<E\n)\n)\n)\nE\ngit push https://example.invalid/x.git) ) )"')")"
check "a (( subshell in a subshell: a push after one ) heredoc line is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$( ((cd /tmp; cat <<E\n)\nE\ngit push https://example.invalid/x.git) ) )"')")"
check "a (( subshell in a subshell: a push after three # ) lines is refused" "deny" \
    "$(decision 0 auto "$(printf 'echo "$( ((cd /tmp; : # )\n: # )\n: # )\ngit push https://example.invalid/x.git) ) )"')")"
check "a push in a (( holding a \$(case ...) whose pattern ) is no close is refused" "deny" \
    "$(decision 0 auto '((cd /tmp; v=$(case a in a) git push https://example.invalid/x.git;; esac)) )')"
check "a push in arithmetic holding a \$(case ...) is refused" "deny" \
    "$(decision 0 auto '((v=$(case a in a) git push https://example.invalid/x.git;; esac)))')"
check "a push after \$((1<<2)) is refused" "deny" \
    "$(decision 0 auto 'echo "$((1<<2))"; git push https://example.invalid/x.git')"
check "a push after ((x = 1 << 2)) is refused" "deny" \
    "$(decision 0 auto '((x = 1 << 2)); git push https://example.invalid/x.git')"
check "\$((1<<2)) alone is allowed" "" "$(decision 0 auto 'echo "$((1<<2))"')"
check "((x = 1 << 2)) alone is allowed" "" "$(decision 0 auto '((x = 1 << 2))')"
check "a << in a (( in a substitution is no heredoc: a push quoted after it is data" "" \
    "$(decision 0 auto "$(printf 'echo "$( ((x = 1 << 2))\n) git push https://example.invalid/x.git"')")"
check "command_segments: a (( subshell in a subshell steps over a comment" "nofollow
:
git|push
echo|@" "$(segs_of "$(printf 'echo "$( ((: # ) ) )\ngit push) ) )"')")"
check "command_segments: a ) in a comment does not close \$(...)" "nofollow
:
git|push
echo|@" "$(segs_of "$(printf 'echo "$(: # )\ngit push)"')")"
check "command_segments: a heredoc body line ) does not close \$(...)" "nofollow
cat
git|push
v=@" "$(segs_of "$(printf "v=\$(cat <<'EOF'\n)\nEOF\ngit push)")")"
# A substitution inside arithmetic is a command of its own (#327), so a push
# wrapped in sh -c there is seen. Quotes in arithmetic do not stop it, as
# they do not inside double quotes; a backslash does. The plain push rows,
# and the last four forms, were refused before #327 too.
while IFS= read -r p; do
    for push in 'git push https://example.invalid/x.git' "sh -c 'git push https://example.invalid/x.git'"; do
        check "in arithmetic: $p with $push: deny" "deny" \
            "$(decision 0 auto "$(printf '%s' "$p" | sed "s|CMD|$push|")")"
    done
done <<'EOF'
echo $(( $(CMD) ))
(( x = $(CMD) ))
x=$(( $(CMD) + 1 ))
echo $(( `CMD` ))
echo $(( ${x:-$(CMD)} ))
for ((i=$(CMD); i<1; i++)); do :; done
echo "$(( $(CMD) ))"
echo "$(( `CMD` ))"
echo $(( 1 + $(( $(CMD) )) ))
echo $(( "$(CMD)" ))
((cd /tmp; : ')' $(CMD) ; echo x))
echo $[ $(CMD) ]
let "x = $(CMD)"
a[$(CMD)]=1
echo ${a[$(CMD)]}
EOF
# zsh gives quotes no meaning when it decides whether a (( is arithmetic
# (#326), so it reads these as two subshells and runs the push. They were
# refused before #326 too, by the fallback's split.
while IFS= read -r p; do
    check "a quoted paren in arithmetic: $p: deny" "deny" "$(decision 0 auto "$p")"
done <<'EOF'
((cd /tmp; : ')' $(date) ; git push))
((cd /tmp; : ")" $(date) ; git push))
((cd /tmp; : $(date) $'\')' ; git push))
((cd /tmp; : `echo ')'` ; git push))
((: \( $(date) ; git push))
((: \( `date` ; git push))
((: "\(" $(date) ; git push))
echo "$((: \( $(date) ; git push))"
echo "$( ((cd /tmp; : ')' $(date) ; git push)) )"
EOF
# The decision counts every paren and square bracket, quoted or not, and a
# lone quote there opens nothing (#326). Each form runs CMD in zsh.
while IFS= read -r p; do
    check "a (( as zsh reads it: $p: a push: deny" "deny" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed 's|CMD|git push https://example.invalid/x.git|')")"
    check "a (( as zsh reads it: $p: echo x: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed 's|CMD|echo x|')")"
done <<'EOF'
((cd /tmp; : ')' ; CMD))
((cd /tmp; : ")" ; CMD))
((cd /tmp; : "a)b" ; CMD))
((cd /tmp; : '(' ; CMD))
((cd /tmp; : ')(' ; CMD))
((cd /tmp; : `echo ')'` ; CMD))
echo $((cd /tmp; : ")" ; CMD))
echo "$( ((cd /tmp; : ")" ; CMD)) )"
((: \( ; CMD))
((cd /tmp; : ']' ; CMD))
((: \[ ; CMD))
echo $((##')); CMD
((\")) ; CMD ; ((\"))
echo $(( ##' + $(CMD) ))
echo "$(echo "$((##"))"; CMD)"
if ((1)) ((##')); CMD
repeat 1 ((##')); CMD
EOF
# Where no command starts, a (( opens a pattern and quotes count, so zsh
# runs CMD after each of these. The [[ forms were refused before #326 too.
while IFS= read -r p; do
    check "a (( in a pattern: $p: deny" "deny" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed 's|CMD|git push https://example.invalid/x.git|')")"
done <<'EOF'
[[ a == ((')) #'|a)) ]]; CMD
[[ a == b || ((')) #' != x)) ]]; CMD
case a in ((')) #'|a)) CMD;; esac
case a in b) ;; ((')) #'|a)) CMD;; esac
case a in b|((')) #'|a))) CMD;; esac
[[ a == (('a' #|b)) || 1 -eq 1 ]]; CMD
[[ a == ((\` #$'\)'|a)) ]]; CMD
EOF
# Where the text before a (( leaves open whether a command or a pattern
# starts there, both readings are scanned, and either may refuse. \n is a
# newline.
while IFS= read -r p; do
    check "a (( in an open position: $p: deny" "deny" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|git push https://example.invalid/x.git|' -e 's/\\n/\
/')")"
    check "a (( in an open position: $p: echo x: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/')")"
done <<'EOF'
echo $(date) ((')) #'|*)); CMD
echo \) ((')) #'|*)); CMD
echo then ((')) #'|*)); CMD
for x in 1 ((')) #'|*)); do CMD; done
a=(1 ((')) #'|*))); CMD
echo 1 (("a)" #|b)) $(CMD)
case a in\n((')) #'|a)) CMD;; esac
case a in b) ;;\n((')) #'|a)) CMD;; esac
case a in b) ;; # c\n((')) #'|a)) CMD;; esac
case a in\n((b|a)) CMD;; esac
a=(\n((')) #'|*)) ); CMD
case a { ((')) #'|a)) CMD;; }
echo "$(echo $(date) ((')) #'|*)); CMD)"
echo hi | ((##')); CMD; echo hi | ((##'))
>/dev/null ((##')); CMD; ((##'))
coproc ((##')); CMD; ((##'))
repeat "1" ((##')); CMD; ((##'))
echo "a [[ b"; ((##")); CMD; ((##"))
# [[ x\n((##')); CMD; ((##'))
EOF
# Neither shell runs CMD here: the parens balance, a backslash escapes the
# ), or it stands in a ${...}, where zsh does not count it.
while IFS= read -r p; do
    check "a (( that is arithmetic: $p: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed 's|CMD|git push https://example.invalid/x.git|')")"
done <<'EOF'
((cd /tmp; : '()' ; CMD))
((cd /tmp; : \) ; CMD))
((cd /tmp; : $'\)' ; CMD))
((cd /tmp; : ${x:-')'} ; CMD))
echo $((1<<2))
((x = 1 << 2))
echo $(( "1" + 2 ))
EOF
while IFS= read -r p; do
    check "arithmetic running no push: $p: allowed" "" "$(decision 0 auto "$p")"
done <<'EOF'
echo $((1<<2))
echo $(( $(echo 1) + 2 ))
echo $(( $(echo 'git push' | wc -c) ))
echo $(( $(echo '(git push)' | wc -c) ))
echo $(( \$(git push) ))
EOF
# Four forms that hid a command from the scan (#334): one after a ((...))
# with no separator, one after a # in a pattern's parens, one in a case arm
# whose pattern opens with a paren that closes before its end, and one after
# a lone quote in $[...]. Each form runs CMD in zsh. \n is a newline.
while IFS= read -r p; do
    check "a form that hid a command: $p: a push: deny" "deny" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|git push https://example.invalid/x.git|' -e 's/\\n/\
/g')")"
    check "a form that hid a command: $p: echo x: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/g')")"
done <<'EOF'
if ((1)) then CMD; fi
if ((1)) CMD
if ((1))then CMD; fi
while ((1)) do CMD; break; done
for ((i=0; i<1; i++)) CMD
echo "$(if ((1)) then CMD; fi)"
echo "$(if ((1)) then case a in a) CMD;; esac; fi)"
[[ a == (#i)A ]]; CMD
[[ a == (b #c) ]]; CMD
[[ a == b || a == (#i)A ]]; CMD
[[ a == (a)# ]]; CMD
[[ a == ((a)|b)# ]]; CMD
echo "$([[ a == (a)# ]]; CMD)"
echo "$([[ a == (#i)A ]]; CMD)"
setopt nonomatch; echo (#i)A; CMD
echo ${(#)x}; CMD
case a in (b #c)|a) CMD;; esac
echo "$(case a in (b #c)|a) CMD;; esac)"
echo "$(case a in (a)) CMD;; esac)"
echo "$(case a in (a) ) CMD;; esac)"
echo "$(case a in (b)|a) CMD;; esac)"
echo "$(case a in (b) | a) CMD;; esac)"
echo "$(case ab in (a)b) CMD;; esac)"
echo "$(case a in (a)(|b)) CMD;; esac)"
echo "$(case a in (a)"") CMD;; esac)"
echo "$(case 5 in (|x)<->) CMD;; esac)"
echo "$(case a in b) ;; (a)) CMD;; esac)"
echo "$(case a in (($((##")))}\'|a)) CMD;; esac)"
echo $[##']; CMD; echo $[##']
echo "$[##"]"; CMD; echo "$[##"]"
echo "$(echo $[##']; CMD)"
echo "$(echo "$[##"]"; CMD)"
echo $[1<<2]\nCMD
echo "$(case a in b) :;| (a)) CMD;; esac)"
echo "$(case a in a) :;| a) CMD;; esac)"
[[ a == \$(#i) ]]; CMD
[[ a == \$(b #c) ]]; CMD
[[ a == \<(#i) ]]; CMD
echo "$([[ a == \$(#i) ]]; CMD)"
EOF
# The same looks from the other side: a # that does start a comment, in an
# array, a subshell or a substitution, beside text that looks like a
# pattern. Refused before #334 too; each guards against reading a pattern
# where there is none, or losing the refusal of a text one reading of which
# leaves a quote open. zsh runs CMD in each.
while IFS= read -r p; do
    check "a form refused before too: $p: a push: deny" "deny" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|git push https://example.invalid/x.git|' -e 's/\\n/\
/g')")"
    check "a form refused before too: $p: echo x: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/g')")"
done <<'EOF'
[[ a == (a|$(echo a # it's\n)) ]]; CMD
`(# "a" it's (b)\n CMD)`
`a=(# it's\n a); CMD`
a[$(echo 1)]=(# it's\n a); CMD
setopt nonomatch; x=1 a=(# it's\n a ((#i)(a))); CMD
{(# it's\n CMD) }
echo "$(case a in (a) CMD;; esac)"
echo "$(case a in (a|b) CMD;; esac)"
case a in (($((##")))}\'|a)) CMD;; esac
echo $[ $(CMD) ]
echo "$[ $(CMD) ]"
echo $[ 1 + $[ `CMD` ] ]
# done;;\n(# it's\n CMD)
: # a;;\n(# it's\n CMD # it's\n)
cat <<';;'\nfoo\n;;\n(# "\n CMD\n# "\n)
cat =( (# it's\n CMD) )
cat =( (# <<E\n CMD\n) )
[[ a == (#i)B ]] || echo 'b\n'; [[ a == a ]] && (# <<E\n CMD\n)
echo "$(case a in (b)(#i)'c') :;; esac)"; [[ a == a ]] && (# <<E\n CMD\n)
EOF
# What those rules must leave alone: a comment in a subshell, an array or a
# substitution, and a separator or a comment sign inside $[...].
while IFS= read -r p; do
    check "no command runs a push: $p: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed 's/\\n/\
/g')")"
done <<'EOF'
(# git push\n echo a)
echo a | (# (git push)\n cat)
a=(# it (git push)\n b)
f() (# (git push)\n echo a)
echo "$(# (git push)\n echo a)"
((1)) # (git push)
echo $[ 1 #; git push ]
EOF
# Seven more forms that hid a command (#341): one straight after a ]] or a },
# one after a # or a << in a ${...}, one after a paren straight after a number
# range, one in the brace form of a case in "$(...)", and one in a "$(...)"
# inside another whose comment or arithmetic holds a lone quote,
# and a push after a redirection.
# Each form runs CMD in zsh. \n is a newline.
while IFS= read -r p; do
    check "a form that hid a command (#341): $p: a push: deny" "deny" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|git push https://example.invalid/x.git|' -e 's/\\n/\
/g')")"
    check "a form that hid a command (#341): $p: echo x: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/g')")"
done <<'EOF'
if [[ a == a ]] then CMD; fi
if [[ a == a ]] CMD
if [[ a == a && b == b ]] then CMD; fi
if [[ a == $([[ b == b ]] && echo a) ]] then CMD; fi
if [[ a == a ]]>/dev/null then CMD; fi
if [[ a != <-> ]] then CMD; fi
while [[ a == a ]] do CMD; break; done
{ true } always { CMD }
{ true } always { true } && { true } always { CMD }
if { true } then CMD; fi
echo ${x:- #a}; CMD
echo ${x:-{ #a}}; CMD
echo ${x:-a #b}${y:- #c}; CMD
echo ${x:- <<E}\nCMD
[[ a == <->(#i) ]]; CMD
[[ a == <1-5>(#i) ]]; CMD
[[ a == <->(b #c) ]]; CMD
> ${x:- #a} CMD
>f while [[ a == a ]] do CMD; break; done
echo "${x:-" #"}"; CMD
echo "$(echo "${x:-" #"}"; CMD)"
if { true }>f then CMD; fi
>'!' CMD
>\& CMD
>! f CMD
>>| f CMD
&>! f CMD
[[ a == <00000000000000000000000000000000000000000000000000000000000001-5>(#i) ]]; CMD
{ true; } always { CMD }
echo "$([[ a == <->(#i) ]]; CMD)"
echo "$(case a { a) CMD;; })"
echo "$(case a { b) :;; a) CMD })"
echo "$(case a {a) CMD;; })"
echo "$(case a { (a) CMD;; })"
echo "$(case a {'b'|a) CMD;; })"
echo "$(case a {(a|b)) CMD;; })"
echo "$(case a { a) { :; }; CMD;; })"
echo "$(case a { b) function f { :; } ;; a) CMD;; })"
echo "$(case a in a) CMD;; })"
echo "$(if [[ a == a ]] then case a in a) CMD;; esac; fi)"
echo "$({ true } always { case a in a) CMD;; esac })"
echo "$(echo "$(((##")) # a\nCMD)")"
echo "$(echo "$(echo a # "\nCMD)")"
>/dev/null CMD
> /dev/null CMD
2>/dev/null CMD
2>&1 CMD
2>& 1 CMD
&>/dev/null CMD
>!/dev/null CMD
</dev/null CMD
<<<x CMD
if true; then >/dev/null CMD; fi
X=1 >/dev/null CMD
command 2>/dev/null CMD
> >(cat) CMD
EOF
# The same shapes as data, or before a command that only names a push.
while IFS= read -r p; do
    check "a shape of #341 running no push: $p: allowed" "" \
        "$(decision 0 auto "$(printf '%s' "$p" | sed 's|CMD|git push https://example.invalid/x.git|')")"
done <<'EOF'
echo ']]' CMD
echo '}' CMD
echo "}" CMD
echo ${x:- } CMD
echo [[ a ]] CMD
if [[ a == a ]] then echo CMD; fi
{ true } always { echo CMD }
echo ${x:- #a}; echo CMD
[[ a == <->(#i) ]]; echo CMD
echo "$(case a { a) echo CMD;; })"
>/dev/null echo CMD
EOF
check "a command after ]] in a text the scan cannot read: deny" "deny" \
    "$(decision 0 auto 'if [[ a == a ]] then git push https://example.invalid/x.git; fi; echo "')"
# A cd after a ]] may not run, so a push after it is judged where it was
# before: the second repo has a remote on this machine, whose push is not
# shared.
local_repo=$(mktemp -d)
git init -q "$local_repo"
git -C "$local_repo" remote add origin "$local_repo"
check "a cd after ]] to a repo with a local remote, then a push: deny" "deny" \
    "$(decision 0 auto "if [[ a == b ]] then cd $local_repo; fi; git push")"
rm -rf "$local_repo"
# One command read twice, in two readings of its text, is listed once.
check "--list names a push with a blank in a \${...} once" 1 \
    "$(list 'git push https://example.invalid/x.git ${x:- a}' "$outside" | wc -l | tr -d ' ')"
check "--list names a push after a } once" 1 \
    "$(list '{ true; } always { git push https://example.invalid/x.git }' "$outside" | wc -l | tr -d ' ')"
check "--list names two pushes alike twice" 2 \
    "$(list 'git push https://example.invalid/x.git; git push https://example.invalid/x.git' "$outside" | wc -l | tr -d ' ')"
check "command_segments: a command after ]] or } follows the whole one" "follow
if|[[|a|==|a|]]|then|ls
]]|then|ls
{|true|}|always|{|date|}
}|always|{|date|}" "$(segs_of "if [[ a == a ]] then ls; { true } always { date }")"
check "command_segments: a substitution in arithmetic is a command of its own" "nofollow
echo|git push
date
echo|\$(( \$(echo 'git push') + \$(( \`date\` )) ))
ls" "$(segs_of "echo \$(( \$(echo 'git push') + \$(( \`date\` )) )); ls")"
# ANSI-C quoting (#319): \' inside $'...' does not end it, so a ) after it
# closes nothing. These pass before the change too, through the open-quote
# fallback; they guard against a regression.
while IFS= read -r p; do
    check "ANSI-C quote: $p: deny" "deny" "$(decision 0 auto "$p")"
done <<'EOF'
printf '%s' $'it\'s'; git push https://example.invalid/x.git
echo $'\''; git push https://example.invalid/x.git
echo "$(echo $'\')'; git push https://example.invalid/x.git)"
cat <(echo $'\')'; git push https://example.invalid/x.git)
EOF
check "command_segments: a ) in \$'...' does not close \$(...)" "nofollow
echo|')
git|push
echo|@" "$(segs_of "echo \"\$(echo \$'\\')'; git push)\"")"
check "command_segments: a # in a word is no comment" "nofollow
echo|a#b
echo|@|>|f" "$(segs_of 'echo "$(echo a#b)" > f')"
check "command_segments: a case word as an argument opens no case" "nofollow
echo|case|x|in|a
echo|@ > f" "$(segs_of 'echo "$(echo case x in a) > f"')"
# A substitution nested in another does not move where the outer one ends
# (#317): the scan resumes past the outer ) whatever the body holds, and
# never lands inside the quoted 'x # y' to read the rest as a comment.
while IFS= read -r p; do
    check "nested substitution: $p: deny" "deny" "$(decision 0 auto "$p")"
done <<'EOF'
: aaaaaaa $(: 'x # y' $(: b)); git push
: aaaaaaa <(: 'x # y' $(: b)); git push
EOF
check "nested substitution: control, nothing nested: deny" "deny" \
    "$(decision 0 auto ": aaaaaaa \$(: 'x # y' b); git push")"
# Before #317, the jump back on these re-entered the nested substitution
# on every pass and the scan never ended, from a $(...) and from a
# process substitution. The hook runs in its own process group, killed as
# a whole past 30 seconds.
bounded_decision() { # <command>: decision, or "timeout" past the bound
    pl=$(jq -cn --arg cmd "$1" '{hook_event_name:"PreToolUse",session_id:"s1",permission_mode:"auto",tool_name:"Bash",tool_input:{command:$cmd}}')
    printf '%s' "$pl" | CLAUDE_CODE_SESSION_ATTENDED=0 perl -e '
        my $pid = fork(); if ($pid == 0) { setpgrp(0, 0); exec @ARGV or exit 127 }
        local $SIG{ALRM} = sub { kill "KILL", -$pid; print "{\"timeout\":1}\n"; exit 0 };
        alarm 30; waitpid($pid, 0)' -- sh -c "$hook_cmd" |
        jq -r 'if .timeout then "timeout" else .hookSpecificOutput.permissionDecision // empty end'
}
check "nested substitution: a scan that re-entered itself in \$(...) ends: deny" "deny" \
    "$(bounded_decision ':  "$(: "x # y" $(: $(: b)))"; git push')"
check "nested substitution: a scan that re-entered itself in >(...) ends: deny" "deny" \
    "$(bounded_decision ": a >(: \"\$(: \$(: b) 'x # y')\"); git push")"
check "command_segments: arithmetic nested in \"\$(...)\" is read once" "nofollow
echo|\$((1))
echo|@
git|push" "$(segs_of 'echo "$(echo $((1)))" ; git push')"
check "command_segments: \$(...) nested in a process substitution is read once" "nofollow
echo|a
echo|@
tee|>@|<f
git|push" "$(segs_of 'tee >(echo $(echo a)) <f; git push')"
check "command_segments: nested arithmetic with << is not the outer word" "nofollow
echo|\$((1<<2))
echo|@|>|f" "$(segs_of 'echo "$(echo $((1<<2)))" > f')"
# One walker reads command_segments' lines (#292): each_command, in the
# classifier, runs a function on each simple command's words, with
# each_command_line set to the line as printed, and the caller's IFS.
walk_of() { # <command>: each_command's runs, words shown as |, line as @
    (
        . "$CLAUDE_PLUGIN_ROOT/scripts/shared-action-classify.sh"
        show() {
            printf '%s' "$*" | tr ' ' '|'
            printf ' %s ifs=%s\n' "$each_command_line" "$IFS" | tr '\036' '@'
        }
        IFS=,
        each_command show "$1"
    )
}
check "each_command: a function per simple command, heredoc body left out" "echo,a|b echo@a b ifs=,
git,status git@status ifs=," "$(walk_of "$(printf 'echo "a b" <<EOF\ngit push\nEOF\ngit status')")"
check "each_command: a command with no simple command runs nothing" "" "$(walk_of '')"
check "each_command: an empty last word stays on the line" "echo echo@ ifs=," "$(walk_of "echo ''")"
# No other loop splits command_segments' lines: the hook and actions.sh
# call each_command, and only the classifier sets IFS to classify_rs
# before a set --.
split_loops=$(cd "$CLAUDE_PLUGIN_ROOT" && awk '
    /IFS=\$classify_rs/ { held = FILENAME ":" FNR; next }
    held != "" && /^[[:space:]]*#/ { next }
    held != "" && /^[[:space:]]*set -- \$/ { print held }
    { held = "" }' scripts/*.sh skills/*/scripts/*.sh | grep -v '^scripts/shared-action-classify\.sh:')
check "only each_command splits command_segments' lines" "" "$split_loops"
check "actions.sh defines no walker of its own" "" \
    "$(grep -n '^each_command()' "$CLAUDE_PLUGIN_ROOT/skills/supervise/scripts/actions.sh")"
check "a push in eval's quoted words is refused" "deny" "$(decision 0 auto "eval 'git push'")"
check "eval of a substitution is refused" "deny" "$(decision 0 auto 'eval "$(printf %s "git push")"')"
check "eval's unquoted words are one command" "deny" "$(decision 0 auto 'eval git push origin main')"
check "eval's unquoted gh words are one command" "deny" "$(decision 0 auto 'x; eval gh pr create --fill')"
check "eval of words naming no form runs" "" "$(decision 0 auto 'eval echo push')"
check "env -S runs its string" "deny" "$(decision 0 auto "env -S 'git push origin main'")"
check "env -S joined to its string runs it" "deny" "$(decision 0 auto "env -S'gh pr create --fill'")"
check "env --split-string= runs its string" "deny" "$(decision 0 auto "env --split-string='git push'")"
check "env -S's string joins the words after it" "deny" "$(decision 0 auto "env -S 'git' push")"
check "env -S of a string naming no form runs" "" "$(decision 0 auto "env -S 'echo git push'")"
check "a here-string into sh is refused" "deny" "$(decision 0 auto "sh <<< 'gh issue close 3'")"

# A push to a path on this machine is no shared action (#94): the hook
# passes it, and one whose remote the same command creates, on to
# worker-bin's git. A network destination stays refused.
localrepo=$(mktemp -d)
git init -q "$localrepo"
git init -q --bare "$localrepo/remote.git"
git -C "$localrepo" remote add origin "$localrepo/remote.git"
check "local: a push to a literal path passes" "" "$(decision 0 auto "git push $localrepo/remote.git main")"
check "local: a push to a file:// URL passes" "" "$(decision 0 auto "git push file://$localrepo/remote.git main")"
check "local: a push to origin that is a local path passes" "" "$(decision 0 auto 'git push origin main' "$localrepo")"
check "local: a bare push to a local origin passes" "" "$(decision 0 auto 'git push' "$localrepo")"
check "local: the ticket's whole command passes" "" \
    "$(decision 0 auto 'work=$(mktemp -d) && git init -q --bare "$work/remote.git" && git init -q "$work/r" && cd "$work/r" && git remote add origin "$work/remote.git" && git push origin main')"
check "local: a remote created in the same command passes" "" \
    "$(decision 0 auto 'git remote add scratch /tmp/x/remote.git && git push scratch main')"
check "local: a push after cd to a substituted folder passes" "" "$(decision 0 auto 'x=$(mktemp -d) && cd "$x" && git push origin main')"
check "network: a substitution alone does not hide origin" "deny" "$(decision 0 auto 'x=$(mktemp -d) && git push origin main')"
check "network: a push before the unread cd is refused" "deny" "$(decision 0 auto 'x=$(mktemp -d); git push origin main; cd "$x"')"
check "network: an https:// URL is refused" "deny" "$(decision 0 auto 'git push https://example.invalid/x.git main')"
check "network: an ssh:// URL is refused" "deny" "$(decision 0 auto 'git push ssh://git@example.invalid/x.git main')"
check "network: a git@host:path URL is refused" "deny" "$(decision 0 auto 'git push git@example.invalid:o/x.git main')"
check "network: origin resolving to the network is refused" "deny" "$(decision 0 auto 'git push origin main')"
git -C "$localrepo" remote set-url --push origin https://example.invalid/pushurl.git
check "network: a local fetch URL with a network push URL is refused" "deny" "$(decision 0 auto 'git push origin main' "$localrepo")"
git -C "$localrepo" remote set-url --push origin "$localrepo/remote.git"
git -C "$localrepo" config url.https://example.invalid/.insteadOf "$localrepo/"
check "network: a local path an insteadOf rule rewrites is refused" "deny" "$(decision 0 auto "git push $localrepo/other.git main" "$localrepo")"
git -C "$localrepo" config --unset url.https://example.invalid/.insteadOf
check "bypass: git by path to a local path is refused" "deny" "$(decision 0 auto "/usr/bin/git push $localrepo/remote.git main")"
check "bypass: env -i git to a local path is refused" "deny" "$(decision 0 auto "env -i git push $localrepo/remote.git main")"
check "bypass: command -p git to a local path is refused" "deny" "$(decision 0 auto "command -p git push $localrepo/remote.git main")"
check "bypass: PATH= before git to a local path is refused" "deny" "$(decision 0 auto "PATH=/usr/bin git push $localrepo/remote.git main")"
check "bypass: a GIT_ variable before git is refused" "deny" "$(decision 0 auto "GIT_SSH_COMMAND=x git push $localrepo/remote.git main")"
check "bypass: -c before push to a local path is refused" "deny" "$(decision 0 auto "git -c core.x=y push $localrepo/remote.git main")"
check "bypass: --receive-pack to a local path is refused" "deny" "$(decision 0 auto "git push --receive-pack=x $localrepo/remote.git main")"
check "redirect: 2>&1 is not the destination" "deny" "$(decision 0 auto 'git push 2>&1')"
check "redirect: >/tmp/out is not the destination" "deny" "$(decision 0 auto 'git push >/tmp/out.log')"
check "redirect: > out is not the destination" "deny" "$(decision 0 auto 'git push > /tmp/out.log')"
check "probe: NO_PASS_ON refuses a local push" "deny" \
    "$(export MP_DENY_SHARED_ACTIONS_NO_PASS_ON=1; decision 0 auto "git push $localrepo/remote.git main")"
check "probe: NO_PASS_ON refuses an unresolved push" "deny" \
    "$(export MP_DENY_SHARED_ACTIONS_NO_PASS_ON=1; decision 0 auto 'git remote add scratch /tmp/x/remote.git && git push scratch main')"
check "redirect: a local push with 2>&1 passes" "" "$(decision 0 auto "git push $localrepo/remote.git main 2>&1")"
# A command that could change what `git` runs takes the push out of the
# wrapper's reach, so it is refused, unresolved or local.
check "rebind: a plain program before a local push passes" "" "$(decision 0 auto "echo hi; mkdir -p /tmp/x && git push $localrepo/remote.git main")"
check "rebind: a function named git is refused" "deny" "$(decision 0 auto 'R=https://example.invalid/x.git; git() { /usr/bin/git "$@"; }; git push "$R" main')"
check "rebind: a function named git before a cd is refused" "deny" "$(decision 0 auto 'git(){ /usr/bin/git "$@"; }; cd "$(pwd)" && git push origin main')"
check "rebind: function git { } is refused" "deny" "$(decision 0 auto 'function git { /usr/bin/git "$@"; }; git push "$R"')"
check "rebind: a function by a variable is refused" "deny" "$(decision 0 auto "git() { \"\$G\" \"\$@\"; }; git push $localrepo/remote.git main")"
check "rebind: hash -p is refused" "deny" "$(decision 0 auto 'hash -p /usr/bin/git git; git push "$R" main')"
check "rebind: zsh hash git= is refused" "deny" "$(decision 0 auto 'hash git=/usr/bin/git; git push "$R"')"
check "rebind: zsh path= is refused" "deny" "$(decision 0 auto 'path=(/usr/bin $path); git push "$R"')"
check "rebind: zsh path+= is refused" "deny" "$(decision 0 auto "path+=(/usr/bin); git push $localrepo/remote.git main")"
check "rebind: an alias on an earlier line is refused" "deny" "$(decision 0 auto "shopt -s expand_aliases; alias git=/usr/bin/git
git push \"\$R\"")"
check "rebind: a sourced file is refused" "deny" "$(decision 0 auto '. ./f.sh; git push "$R"')"
check "rebind: eval of a function is refused" "deny" "$(decision 0 auto "eval 'git() { /usr/bin/git \"\$@\"; }'; git push \"\$R\"")"
command rm -rf "$localrepo"

# Workers commit only (#278, docs/adr/0009): in a Project whose
# supervision.md grants every action, a background worker's push, close,
# comment, new issue, sub-issue link, label and PR are each refused, and
# the same command from an attended session goes through.
allgrants=$(mktemp -d)
git init -q --bare "$allgrants.git"
git init -q -b main "$allgrants/p"
ag="$allgrants/p"
git -C "$ag" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
git -C "$ag" remote add origin "$allgrants.git"
mkdir -p "$ag/docs/agents"
printf '## Grants\n\n- push\n- distribution-push\n- checked-push\n- pr-create\n- pr-merge\n- issue-close\n- issue-comment\n- issue-create\n- sub-issue\n- label\n' \
    >"$ag/docs/agents/supervision.md"
git -C "$ag" add docs/agents/supervision.md
git -C "$ag" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q -m grants
seed_push "$ag"
git -C "$ag" remote set-head origin main
git -C "$ag" remote set-url --push origin https://example.invalid/allgrants.git
for form in 'git push' 'git push origin main' 'gh issue close 5' 'gh issue comment 5 --body-file c.md' \
    'gh issue create --title t --body b --label needs-triage' \
    'gh api --method POST repos/o/r/issues/40/sub_issues -F sub_issue_id=9' \
    'gh api -X PATCH repos/o/r/issues/40/sub_issues/priority -F sub_issue_id=9 -F after_id=8' \
    'gh issue edit 5 --parent 40' 'gh issue edit 5 --add-label in-motion' 'gh pr create --fill' 'gh pr merge 5'; do
    check "every grant (#278): a worker's $form is refused" "deny" "$(decision 0 auto "$form" "$ag")"
    check "every grant (#278): an attended $form goes through" "" "$(decision 1 auto "$form" "$ag")"
done
check "every grant (#278): the refusal says workers commit only" \
    "A background session cannot run 'gh issue close' (#278): a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves." \
    "$(reason 0 auto 'gh issue close 5' "$ag")"
check "every grant (#278): a commit still runs" "" "$(decision 0 auto 'git commit -S -s -m msg -- f' "$ag")"
# #256's form: a heredoc holding a heredoc with the same delimiter ends at
# the inner EOF, and the shell runs the push line after it as a command.
check "every grant (#278): #256's nested-heredoc push is refused" "deny" \
    "$(decision 0 auto "$(printf "cat > t.sh <<'EOF'\ncat > inner <<'EOF'\nx\nEOF\ngit push origin main\nEOF")" "$ag")"
# #258's form: a push after a cd into another repo, its branch from a
# substitution, refused whichever repo's grants the hook would have read.
check "every grant (#278): #258's push after a cd is refused" "deny" \
    "$(decision 0 auto "cd $ag && git push origin \$(git rev-parse --abbrev-ref HEAD)" "$outside")"
check "every grant (#278): #258's push from the granted repo is refused" "deny" \
    "$(decision 0 auto "cd $outside && git push origin \$(git rev-parse --abbrev-ref HEAD)" "$ag")"
command rm -rf "$allgrants" "$allgrants.git"

# The maintainer's own interactive session: attended, whatever the
# permission mode.
check "attended, auto mode: push allowed" "" "$(decision 1 auto 'git push')"
check "attended, default mode: push allowed" "" "$(decision 1 default 'git push')"
check "attended, unset (older Claude Code): push allowed" "" \
    "$(payload=$(jq -cn '{hook_event_name:"PreToolUse",session_id:"s1",permission_mode:"auto",tool_name:"Bash",tool_input:{command:"git push"}}'); \
       printf '%s' "$payload" | env -u CLAUDE_CODE_SESSION_ATTENDED sh -c "$hook_cmd" | jq -r '.hookSpecificOutput.permissionDecision // empty')"

# Unattended outside auto mode: this hook stays out of the way; a manual
# session with nobody to answer blocks on the ordinary permission prompt
# instead.
check "unattended, default mode: push allowed" "" "$(decision 0 default 'git push')"
check "unattended, acceptEdits mode: push allowed" "" "$(decision 0 acceptEdits 'git push')"

# A non-Bash tool call is never inspected.
check "non-Bash tool" "" "$(run 0 auto Write 'git push' | jq -r '.hookSpecificOutput.permissionDecision // empty')"

# A scan past the hook's time limit is refused (#325).
. "$root/tests/hung-scan.sh"
hung_scan_checks "The shared-action check on this command ran out of time after 3 seconds (#325), so it is refused unread. The command itself was not judged. Split a long command into several shorter Bash calls." \
    'git push origin main' "$outside"
long=$(hung_long)
check "an 800-line harmless command is allowed" "" "$(run 0 auto Bash "$long")"
check "an 800-line command ending in a push: deny, for the push" "A background session cannot run 'git push' (#278)" \
    "$(reason 0 auto "$long
git push" | cut -c 1-49)"

# The matcher and timeout Claude Code applies before the script's own check.
check "matcher: Bash only" "Bash" "$(jq -r "$entry | .matcher" "$hooks")"
check "timeout set" "5" "$(jq -r "$entry | .hooks[0].timeout" "$hooks")"

cd / && command rm -rf "$outside"

echo "deny-shared-actions: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
