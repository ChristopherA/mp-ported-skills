#!/bin/sh
# capturing-arrivals.test.sh -- tests for the capturing skill's arrivals.sh
# (#93): the commits on the current branch that another session made while
# this one worked.
#
# Builds a scratch repo whose commits carry set committer dates, and a
# scratch config dir holding the session's transcript and a subagent's,
# with only the row shapes the script reads: a first row's timestamp, the
# toolUseResult.gitOperation.commit rows Claude Code writes for a commit a
# Bash call made, a Bash call's output, and the calls themselves. Touches
# nothing outside its own mktemp directory.
#
# Usage: sh tests/capturing-arrivals.test.sh

set -u
unset CLAUDE_CODE_SESSION_ATTENDED

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
script="$root/plugins/mp-ported-skills/skills/capturing/scripts/arrivals.sh"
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

cfg="$work/config"
export CLAUDE_CONFIG_DIR="$cfg"
sid=9a1b2c3d-0000-4000-8000-000000000093

commit_at() { # <folder> <ISO date> <message> -- an empty commit dated then
    (GIT_COMMITTER_DATE=$2 && GIT_AUTHOR_DATE=$2 && export GIT_COMMITTER_DATE GIT_AUTHOR_DATE &&
        git -C "$1" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$3")
    git -C "$1" rev-parse --short HEAD
}
row() { # <time> -- a user row with no git operation
    jq -cn --arg t "$1" '{type: "user", timestamp: $t, message: {role: "user", content: "<prompt>"}}'
}
committed() { # <time> <sha> -- the tool result row of a commit a Bash call made
    jq -cn --arg t "$1" --arg s "$2" '{type: "user", timestamp: $t, message: {role: "user",
        content: [{type: "tool_result", tool_use_id: "b1", content: "<output>"}]},
        toolUseResult: {stdout: "", gitOperation: {commit: {sha: $s, kind: "created", branch: "main"}}}}'
}

repo="$work/repo"
git init -q -b main "$repo"
commit_at "$repo" 2026-09-29T05:00:00Z "before the session" >/dev/null
own=$(commit_at "$repo" 2026-09-29T06:10:00Z "this session's commit")
sub=$(commit_at "$repo" 2026-09-29T06:15:00Z "its subagent's commit")
other=$(commit_at "$repo" 2026-09-29T06:20:00Z "another session's commit")

dir="$cfg/projects/-work-repo"
mkdir -p "$dir/$sid/subagents"
{
    row 2026-09-29T06:00:00.000Z
    committed 2026-09-29T06:10:01.000Z "$own"
} >"$dir/$sid.jsonl"
committed 2026-09-29T06:15:01.000Z "$sub" >"$dir/$sid/subagents/agent-a1.jsonl"

run() { sh "$script" "$@" </dev/null 2>&1; }

check "arrivals: only the commit no transcript recorded" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"

# With the other session's commit recorded too, nothing arrived.
committed 2026-09-29T06:20:01.000Z "$other" >>"$dir/$sid.jsonl"
check "arrivals: none when every commit is recorded" "arrivals: none" "$(run --dir "$repo" --session "$sid")"

# A full sha in the record matches the short one git prints.
full=$(git -C "$repo" rev-parse "$other")
{
    row 2026-09-29T06:00:00.000Z
    committed 2026-09-29T06:10:01.000Z "$own"
    committed 2026-09-29T06:20:01.000Z "$full"
} >"$dir/$sid.jsonl"
check "arrivals: a full sha in the record counts" "arrivals: none" "$(run --dir "$repo" --session "$sid")"

# A commit made with -q prints no `[main <sha>]` line, so Claude Code
# records no gitOperation for it. Its subject in a command the session ran
# (quoted the shell's way) or a file it wrote still marks it as its own.
quiet=$(commit_at "$repo" 2026-09-29T06:25:00Z "Say what the session's quiet commit does")
written=$(commit_at "$repo" 2026-09-29T06:26:00Z "A message written to a file")
ran() { # <time> <tool> <input json> -- an assistant row calling a tool
    jq -cn --arg t "$1" --arg n "$2" --argjson i "$3" '{type: "assistant", timestamp: $t,
        message: {role: "assistant", content: [{type: "tool_use", id: "b2", name: $n, input: $i}]}}'
}
{
    row 2026-09-29T06:00:00.000Z
    committed 2026-09-29T06:10:01.000Z "$own"
    ran 2026-09-29T06:24:59.000Z Bash "$(jq -cn --arg c "git commit -q -m 'Say what the session'\"'\"'s quiet commit does'" '{command: $c}')"
    ran 2026-09-29T06:25:59.000Z Write '{"file_path":"/tmp/m.txt","content":"A message written to a file\n\nIts body."}'
} >"$dir/$sid.jsonl"
check "arrivals: a quiet commit whose subject the session wrote is its own" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"

# Only a commit command, or a file whose first line is the subject, counts:
# another session's subject quoted in a note or another command is still an
# arrival, and so is a bad transcript line, which is skipped, not the end.
{
    row 2026-09-29T06:00:00.000Z
    committed 2026-09-29T06:10:01.000Z "$own"
    ran 2026-09-29T06:24:59.000Z Bash "$(jq -cn --arg c "git commit -q -m 'Say what the session'\"'\"'s quiet commit does'" '{command: $c}')"
    ran 2026-09-29T06:25:59.000Z Write '{"file_path":"/tmp/m.txt","content":"A message written to a file\n\nIts body."}'
    echo '{"type": "assistant", "trunc'
    ran 2026-09-29T06:30:00.000Z Write '{"file_path":"/tmp/n.md","content":"Seen: another session'"'"'s commit, by the remote one."}'
    ran 2026-09-29T06:30:01.000Z Bash '{"command":"git log --grep \"another session'"'"'s commit\""}'
    committed 2026-09-29T06:30:02.000Z "$sub"
} >"$dir/$sid.jsonl"
command rm -f "$dir/$sid/subagents/agent-a1.jsonl"
check "arrivals: a subject quoted elsewhere is still an arrival; a bad line is skipped" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"
committed 2026-09-29T06:15:01.000Z "$sub" >"$dir/$sid/subagents/agent-a1.jsonl"

# A capture on a Local Markdown tracker commits its ticket edits through
# local-tracker.sh, whose commit is quiet (#236): its subject in that
# command marks it as the session's own, as in a git commit command.
tracker=$(commit_at "$repo" 2026-09-29T06:40:00Z "Capture the tracker edits")
{
    row 2026-09-29T06:00:00.000Z
    committed 2026-09-29T06:10:01.000Z "$own"
    ran 2026-09-29T06:24:59.000Z Bash "$(jq -cn --arg c "git commit -q -m 'Say what the session'\"'\"'s quiet commit does'" '{command: $c}')"
    ran 2026-09-29T06:25:59.000Z Write '{"file_path":"/tmp/m.txt","content":"A message written to a file\n\nIts body."}'
    ran 2026-09-29T06:39:59.000Z Bash '{"command":"sh \"/p/capturing/scripts/local-tracker.sh\" commit --message '"'"'Capture the tracker edits'"'"' .scratch/api/issues/02-two.md </dev/null"}'
} >"$dir/$sid.jsonl"
check "arrivals: a local-tracker.sh commit is the session's own" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"
check "arrivals: the tracker commit was made" yes "$([ -n "$tracker" ] && echo yes || echo no)"

# The `committed <sha>: ` line local-tracker.sh prints credits its commit
# however the call was spelled (#324), here through a variable, which no
# match on the command text sees.
printed() { # <time> <stdout> -- a Bash result with no git operation
    jq -cn --arg t "$1" --arg o "$2" '{type: "user", timestamp: $t, message: {role: "user",
        content: [{type: "tool_result", tool_use_id: "b2", content: $o}]},
        toolUseResult: {stdout: $o, stderr: "", interrupted: false}}'
}
variable='{"command":"L=/p/capturing/scripts/local-tracker.sh; sh $L commit --message '"'"'Capture the tracker edits'"'"' .scratch/api/issues/02-two.md </dev/null"}'
known() { # -- the rows crediting every commit but the other session's and the tracker's
    row 2026-09-29T06:00:00.000Z
    for sha in "$own" "$quiet" "$written"; do committed 2026-09-29T06:30:00.000Z "$sha"; done
}
{
    known
    ran 2026-09-29T06:39:59.000Z Bash "$variable"
    printed 2026-09-29T06:40:01.000Z "wrote .scratch/api/issues/02-two.md
committed $tracker: .scratch/api/issues/02-two.md"
} >"$dir/$sid.jsonl"
check "arrivals: a tracker commit called through a variable is the session's own" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"

# The same call made by a subagent, whose rows are in its own transcript.
known >"$dir/$sid.jsonl"
{
    ran 2026-09-29T06:39:59.000Z Bash "$variable"
    printed 2026-09-29T06:40:01.000Z "committed $tracker: .scratch/api/issues/02-two.md"
} >"$dir/$sid/subagents/agent-a2.jsonl"
check "arrivals: a subagent's tracker commit called through a variable is the session's own" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"
command rm -f "$dir/$sid/subagents/agent-a2.jsonl"

# A Bash call that fails after the commit has its output in a plain string,
# not an object with a stdout.
{
    known
    ran 2026-09-29T06:39:59.000Z Bash "$variable"
    jq -cn --arg o "Error: Exit code 1
committed $tracker: .scratch/api/issues/02-two.md" '{type: "user", timestamp: "2026-09-29T06:40:01.000Z",
        message: {role: "user", content: [{type: "tool_result", tool_use_id: "b2", is_error: true, content: $o}]},
        toolUseResult: $o}'
} >"$dir/$sid.jsonl"
check "arrivals: a tracker commit in a call that then failed is the session's own" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"

# A sha the session's output shows anywhere but on such a line credits
# nothing: git log's own lines, and the words later in a line. It guards
# against reading too much, so it passes without the reading of that line.
{
    known
    committed 2026-09-29T06:40:01.000Z "$tracker"
    printed 2026-09-29T06:41:00.000Z "commit $full
$other another session's commit
    committed $other: quoted in a message
seen: committed $other: .scratch/api/issues/02-two.md
committed $other by another session"
} >"$dir/$sid.jsonl"
check "arrivals: a sha shown off a committed line is still an arrival" \
    "arrival $other another session's commit" "$(run --dir "$repo" --session "$sid")"

# A quiet commit whose subject no command text holds beside its git commit
# is the session's own when one Bash call fits it in time and in text
# (#336). Each check has a repo of its own with one commit in it.
call() { # <id> <start> <command> -- an assistant row calling Bash
    jq -cn --arg i "$1" --arg t "$2" --arg c "$3" '{type: "assistant", timestamp: $t,
        message: {role: "assistant", content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}'
}
result() { # <id> <time> -- its result, with no output
    jq -cn --arg i "$1" --arg t "$2" '{type: "user", timestamp: $t, message: {role: "user",
        content: [{type: "tool_result", tool_use_id: $i, content: ""}]},
        toolUseResult: {stdout: "", stderr: "", interrupted: false}}'
}
rows() { # -- the main transcript: a first row, then stdin
    { row 2026-09-29T06:00:00.000Z; cat; } >"$dir/$sid.jsonl"
}
single() { # <subject> [<time>] -- a new repo with that commit, 06:50:00 unless given
    one=$(mktemp -d "$work/one.XXXXXX")
    git init -q -b main "$one"
    sha=$(commit_at "$one" "${2:-2026-09-29T06:50:00Z}" "$1")
}
is_own() { check "arrivals: $1" "arrivals: none" "$(run --dir "$one" --session "$sid")"; }
is_listed() { check "arrivals: $1" "arrival $sha $subject" "$(run --dir "$one" --session "$sid")"; }
at_call() { # <command> -- a transcript with that one call, around 06:50:00
    { call c1 2026-09-29T06:49:58.500Z "$1"; result c1 2026-09-29T06:50:00.200Z; } | rows
}

subject="Correct the texts around a comment (#330)"
single "$subject"
wrote_file='cat > $CLAUDE_JOB_DIR/tmp/msg2 <<'"'X'
$subject

The body, which isn't the subject.
X
sh tests/run.sh"
{
    call c1 2026-09-29T06:45:00.000Z "$wrote_file"
    result c1 2026-09-29T06:46:00.000Z
    call c2 2026-09-29T06:49:59.900Z 'git add a && git commit -q -S -s -F "$CLAUDE_JOB_DIR/tmp/msg2" -- a'
    result c2 2026-09-29T06:50:00.100Z
} | rows
is_own "a message file an earlier call's heredoc wrote"

# The latest heredoc before the commit is the one that counts.
{
    call c1 2026-09-29T06:45:00.000Z "$wrote_file"
    call c3 2026-09-29T06:47:00.000Z 'cat <<E >"$CLAUDE_JOB_DIR/tmp/msg2"
Another message
E'
    call c2 2026-09-29T06:49:59.900Z 'git commit -q -F $CLAUDE_JOB_DIR/tmp/msg2'
    result c2 2026-09-29T06:50:00.100Z
} | rows
is_listed "a message file a later heredoc wrote over"

# A heredoc's text written to another file is no message.
{
    call c1 2026-09-29T06:45:00.000Z "$wrote_file"
    call c2 2026-09-29T06:49:59.900Z 'git commit -q -F $CLAUDE_JOB_DIR/tmp/msg3'
    result c2 2026-09-29T06:50:00.100Z
} | rows
is_listed "a heredoc that wrote another file"

# The heredoc fits in text, and the commit was made after the call.
{
    call c1 2026-09-29T06:45:00.000Z "$wrote_file"
    call c2 2026-09-29T06:48:00.000Z 'git commit -q -F $CLAUDE_JOB_DIR/tmp/msg2'
    result c2 2026-09-29T06:49:59.900Z
} | rows
is_listed "a message file's commit made after the call"

# With no result yet, a call has no end to fit in.
{
    call c1 2026-09-29T06:45:00.000Z "$wrote_file"
    call c2 2026-09-29T06:49:59.900Z 'git commit -q -F $CLAUDE_JOB_DIR/tmp/msg2'
} | rows
is_listed "a call with no result"

# A failed call's result is a string.
{
    call c1 2026-09-29T06:45:00.000Z "$wrote_file"
    call c2 2026-09-29T06:49:59.900Z 'git commit -q --file=$CLAUDE_JOB_DIR/tmp/msg2; false'
    result c2 2026-09-29T06:50:00.100Z | jq -c '.toolUseResult = "Error: Exit code 1"'
} | rows
is_own "a commit in a call that then failed"

# A subject a heredoc only printed, by a call before the one that commits.
{
    call c1 2026-09-29T06:45:00.000Z "cat <<'X'
$subject
X"
    call c2 2026-09-29T06:49:59.900Z 'git commit -q -F $CLAUDE_JOB_DIR/tmp/msg2'
    result c2 2026-09-29T06:50:00.100Z
} | rows
is_listed "a subject a heredoc only printed"

subject="Bump plugin to 0.8.227"
single "$subject"
bump='git commit -q -S -s -m "Bump plugin to $n" -- plugin.json'
at_call "n=0.8.227; $bump"
is_own "a subject built from a variable"

{ call c1 2026-09-29T06:49:00.000Z "$bump"; result c1 2026-09-29T06:49:59.900Z; } | rows
is_listed "a -m text's commit made after the call"
{ call c1 2026-09-29T06:50:01.000Z "$bump"; result c1 2026-09-29T06:50:03.000Z; } | rows
is_listed "a -m text's commit made before the call"

# The same call in a subagent's transcript.
rows </dev/null
{ call c1 2026-09-29T06:49:58.500Z "$bump"; result c1 2026-09-29T06:50:00.200Z; } >"$dir/$sid/subagents/agent-a3.jsonl"
is_own "a subagent's subject built from a variable"
command rm -f "$dir/$sid/subagents/agent-a3.jsonl"

# Forms of the commit the text is read from.
while IFS= read -r form; do
    at_call "$form"
    is_own "read from: $form"
done <<'FORMS'
git -C "$r" commit -qm "Bump plugin to $(cat v)"
git -c a=b commit --message="Bump plugin to ${n}" -m "The $body"
env -u SSH_AUTH_SOCK git commit -q -S --message "Bump $what to 0.8.227"
if out=$(git commit -q -m "Bump plugin to `cat v`" 2>&1); then echo "$out"; fi
echo "it's $((1 + 2))" >&2 && { X=1 command git commit -q -am "$verb plugin to 0.8.227"; }
if [[ a == a ]] then git commit -qm "Bump plugin to $n"; fi
{ true } always { git commit -qm "Bump plugin to $n" }
{ true; } always { git commit -qm "Bump plugin to $n" }
FORMS

# Texts and commands that do not fit, each in a call around the commit.
while IFS= read -r form; do
    at_call "$form"
    is_listed "not read from: $form"
done <<'FORMS'
git commit -q -m "$title"
git commit -q -m "$a $b"
git commit -q -m "Bump plugins to $n"
git commit -q -m "Bump plugin to $n again"
git commit -q -m "Say more" -m "Bump plugin to $n"
git commit -q -m 'Bump plugin to $n'
git commit -q -m "Bump.plugin to $n"
echo git commit -q -m "Bump plugin to $n"
echo 'git commit -q -m "Bump plugin to $n"'
git commit -q -F m # git commit -m "Bump plugin to $n"
git log --grep "Bump plugin to $n"; git commit -q -F m
a=(git commit -q -m "Bump plugin to $n")
FORMS

# A git commit in a heredoc's body is text the call wrote, not one it ran.
at_call "cat >s.sh <<'E'
$bump
E"
is_listed "a commit command a heredoc wrote to a script"

# A script's text after a subshell's closing paren is its heredoc's body too.
at_call "(cat >s.sh <<'E') && echo done
$bump
E"
is_listed "a commit command a subshell's heredoc wrote to a script"

# zsh reads a subscript as part of the expansion.
at_call 'git commit -q -m "Bump plugin to $v[1]"'
is_own "a subject built from a subscripted variable"

# The ways a heredoc writes a file, \n for a newline, each by a call before
# the one that commits the file.
while IFS= read -r form; do
    {
        call c1 2026-09-29T06:45:00.000Z "$(printf '%b' "$form")"
        call c2 2026-09-29T06:49:59.900Z 'git commit -q -F "$f"'
        result c2 2026-09-29T06:50:00.100Z
    } | rows
    is_own "written by: $form"
done <<'FORMS'
cat <<E >"$f" 2>/dev/null; echo done\nBump plugin to 0.8.227\nE
tee "$f" <<E >/dev/null\nBump plugin to 0.8.227\nE
cat <<'E' | tee "$f"\nBump plugin to 0.8.227\nE
cat >"$f" <<E\nBump plugin to 0.8.227\nE\ncat >>"$f" <<E\nIts body.\nE
cat >a <<E; cat >"$f" <<E\nAnother message\nE\nBump plugin to 0.8.227\nE
FORMS

# A heredoc another program read is not what the file holds.
{
    call c1 2026-09-29T06:45:00.000Z "$(printf 'cat <<E | sed s/a/b/ >"$f"\nBump plugin to 0.8.227\nE')"
    call c2 2026-09-29T06:49:59.900Z 'git commit -q -F "$f"'
    result c2 2026-09-29T06:50:00.100Z
} | rows
is_listed "a file a heredoc went to through another program"

# An unquoted heredoc's text is the shell's: its tabs and escapes removed.
# The punctuation is matched as text, not as a pattern.
subject='Bump `x` "$5" \ <a> [b] {c} (d|e) ^f *.g+ ?h '"'i'"' #j ~k é 🎉'
single "$subject"
{
    call c1 2026-09-29T06:45:00.000Z 'cat >"$f" <<-E && echo done
	Bump \`x\` "\$5" \ <a> [b] {c} (d|e) ^f *.g+ ?h '"'i'"' #j ~k é 🎉
	E'
    call c2 2026-09-29T06:49:59.900Z 'git commit -q -F "$f"'
    result c2 2026-09-29T06:50:00.100Z
} | rows
is_own "an unquoted heredoc's text, with punctuation"

# A session that began after the last commit: no commit to read at all.
row 2026-09-29T07:00:00.000Z >"$dir/$sid.jsonl"
check "arrivals: none when no commit is that new" "arrivals: none" "$(run --dir "$repo" --session "$sid")"

# No transcript: said so, nothing listed, no start time guessed.
check "arrivals: no transcript, said and nothing listed" \
    "arrivals: no transcript for session 0000, so commits other sessions made were not listed" \
    "$(run --dir "$repo" --session 0000)"
check "arrivals: no session id, said and nothing listed" \
    "arrivals: no transcript for session (none given), so commits other sessions made were not listed" \
    "$(run --dir "$repo" --session '')"

# A transcript whose rows carry no time gives no start.
printf '%s\n' '{"type":"user","message":{"role":"user","content":"<prompt>"}}' >"$dir/$sid.jsonl"
check "arrivals: a transcript with no time, said and nothing listed" \
    "arrivals: transcript $dir/$sid.jsonl holds no start time, so commits other sessions made were not listed" \
    "$(run --dir "$repo" --session "$sid")"

# Usage errors exit 1.
sh "$script" --dir "$work/nowhere" --session "$sid" </dev/null >/dev/null 2>&1
check "arrivals: a folder that is no repo exits 1" 1 "$?"
sh "$script" --bogus </dev/null >/dev/null 2>&1
check "arrivals: an unknown option exits 1" 1 "$?"

printf 'capturing-arrivals: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
