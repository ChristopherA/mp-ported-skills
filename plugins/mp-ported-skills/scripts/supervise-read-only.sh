#!/bin/sh
# supervise-read-only.sh -- PreToolUse hook: keep an attended session
# read-only in a checkout a supervised worker holds (#76).
#
# /supervise's launch.sh writes a marker naming the worker's id in the
# Project's main git folder (marker.sh's marker_path, #287), and its
# release.sh removes it once the worker is stopped or removed. While
# the marker is there, this hook refuses, in an attended session, a file edit
# (Edit, Write, NotebookEdit) whose target lies in that checkout, and a Bash
# command that runs git commit, merge, rebase, checkout, switch, reset or
# stash (other than `stash list` and `stash show`) there. The supervisor and
# the worker share one working tree when /supervise runs from inside the
# Project, and from a parent folder the supervisor could still edit it.
# Reads, gh and the supervise scripts still run.
#
# A Project's Distribution repo (#125) carries the same marker while its
# worker runs, so the hook holds it too; that marker's `project <path>` line
# names the folder the refusal tells the session to release.
#
# The checkout is the one git finds from the edited file's nearest existing
# folder, or, for Bash, from the session's cwd as changed by `cd` and
# `git -C` in the command. Only a repo's main checkout is held. A linked
# worktree of a held Project is not, although marker_path finds the same
# marker from it: a worktree has its own files and its own branch, so the
# maintainer can keep working there during a run, as a Remote Control
# session started with `--spawn worktree` does (#293, #298). So the hook
# asks worktree.sh first and skips a linked worktree on purpose; reading the
# marker through marker_path alone would hold it.
#
# Detection: a background worker has CLAUDE_CODE_SESSION_ATTENDED=0 in its
# own process env (see deny-shared-actions.sh); every other session,
# including one where the variable is unset, is attended, so the worker
# itself is never refused.
#
# The command scan splits on separators, parens, backticks and a `}` or `]]`
# that is a word of its own, but not on the `&` or `|` of a redirection
# (`2>&1`, `&>`, `>|`). It drops quotes and backslashes, and skips VAR=value,
# shell keywords, a redirection before the program with its file (#346), env,
# command, builtin, exec, time, nohup, nice, timeout, xargs, eval and `sh -c`.
# The text is read twice (#352): as split, and with each redirection cut out
# along with its file descriptor and its file, which finds a git command with
# one attached to a word or among its words (`git stash>f`, `git 2> f commit`).
# Quotes are dropped first, so the second reading takes a quoted `>` for a
# redirection (`git -c x="<a>" commit`), and the first still finds the command.
# A command is refused when either reading finds it.
# It guards against a slip, not a determined session: a file written from
# Bash (`>`, `sed -i`, `cp`), a git command that names its checkout with
# `--git-dir` or `--work-tree`, one built from variables, and a script that
# runs git all get through. So does a git command after a redirection whose
# file is a quoted name with a space in it, one after a redirection with a
# named descriptor (`{fd}>f git commit`), one whose words a process
# substitution parts (`git 2> >(cat) commit`), and one where a quoted `<` or
# `>` takes the subcommand from the second reading and a redirection hides it
# from the first (`timeout 5 2> f git -c x="a>" commit`).
#
# Known gap: the split drops quotes, so it reads quoted text as commands.
# Text that only names a git command after a separator, a `}`, a `]]` or a
# redirection, such as `echo "a; git commit"` or a quoted line
# `> The git commit`, is refused.
#
# Reads the PreToolUse payload on stdin. Prints a deny decision and exits 0
# when the call is refused; otherwise prints nothing and exits 0. A missing
# jq or an unreadable payload lets the call through.

[ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0
# marker_path and marker_holder, the one read of the marker's worker id
# (#239), and worktree_linked (#298).
. "$(dirname -- "$0")/../skills/supervise/scripts/marker.sh"
. "$(dirname -- "$0")/../skills/supervise/scripts/worktree.sh"
input=$(cat)

field() { printf '%s' "$input" | jq -r "$1 // empty" 2>/dev/null; }
tool=$(field .tool_name)
cwd=$(field .cwd)
[ -n "$cwd" ] || cwd=$(pwd)

# resolve <path> <base>: the path made absolute against the base folder.
resolve() {
    case $1 in
        /*) printf '%s' "$1" ;;
        '~') printf '%s' "$HOME" ;;
        '~/'*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
        *) printf '%s/%s' "$2" "$1" ;;
    esac
}

# held <folder>: when the folder is in its repo's main checkout and a
# worker's marker is in the repo, set worker and checkout and succeed. A
# folder in a linked worktree, or in no repo, is never held.
held() {
    worktree_linked "$1"
    [ $? = 1 ] || return 1
    marker=$(marker_path "$1" 2>/dev/null) || return 1
    [ -s "$marker" ] || return 1
    worker=$(marker_holder "$marker")
    checkout=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || checkout=$1
    # A Distribution repo's marker names its Project folder, which is where
    # release.sh clears both (#125).
    release_dir=$(sed -n 's/^project //p' "$marker")
    [ -n "$release_dir" ] || release_dir=$checkout
    return 0
}

refuse() {
    jq -cn --arg reason "Background worker $worker holds the checkout $checkout, so this session stays read-only there until it stops (#76): no file edits and no git commit, merge, rebase, checkout, switch, reset or stash. Open the worker with \`claude attach $worker\`. If it has stopped, clear its marker: sh '${CLAUDE_PLUGIN_ROOT:-<plugin>}/skills/supervise/scripts/release.sh' --dir '$release_dir' --id $worker" \
        '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $reason}}'
    exit 0
}

case $tool in
    Edit | Write | NotebookEdit)
        path=$(field '.tool_input.file_path // .tool_input.notebook_path')
        [ -n "$path" ] || exit 0
        dir=$(dirname -- "$(resolve "$path" "$cwd")")
        while [ ! -d "$dir" ] && [ "$dir" != / ]; do dir=$(dirname -- "$dir"); done
        held "$dir" && refuse
        exit 0 ;;
    Bash) ;;
    *) exit 0 ;;
esac

cmd=$(field .tool_input.command)
case $cmd in *git*) ;; *) exit 0 ;; esac

# Drop the `&` and `|` of a redirection operator (`2>&1`, `&>`, `>|`, `<&`),
# which separate nothing, unless a backslash quotes the operator; a `&>` also
# ends the word before it (`git stash&>f`). zsh's number glob (`<->`, `<1-9>`)
# is no redirection. Then split on the separators, and before a `}` or `]]`
# that is a word of its own: twice, since one pass takes the space two of
# them share. Last, drop the quotes and backslashes, and start a line that held
# one, or a `${` or `$[`, whose text may hold spaces, with a `;` word: no other
# is left after the split. This runs over the whole text at once, since a
# process for each line ran past the hook's timeout on a long command (#352).
split=$(printf '%s' "$cmd" | sed -E \
    -e 's/<[0-9]*-[0-9]*>/*/g' \
    -e 's/(^|[^\\])&(>>?)&?\|?/\1 \2/g' \
    -e 's/(^|[^\\])(>>?)&?\|?/\1\2/g' \
    -e 's/(^|[^\\])<&/\1</g' \
    -e 's/(&&|\|\||[;&|()`])/\n/g' \
    -e 's/(^|[[:space:]])([}]|]])([[:space:]]|$)/\1\n\2\3/g' \
    -e 's/(^|[[:space:]])([}]|]])([[:space:]]|$)/\1\n\2\3/g' |
    sed -E -e '/["'\''\\]|[$][{[]/s/^/; /' -e 's/["'\''\\]//g')
# The second reading: digits that stand alone before a redirection are its file
# descriptor, and go with it.
cut=$split
case $split in
    *[\<\>]*)
        cut=$(printf '%s\n' "$split" | sed -E \
            -e 's/(^|[[:space:]])[0-9]+([<>])/\1\2/g' \
            -e 's/(<<-|[<>]+!?)[[:space:]]*[^[:space:]<>]*/ /g') ;;
esac

# The folders already found not held, one a line: a long command names the
# same one on many lines, and held starts several processes.
clear='
'
held_once() { # <folder>: held, asked once for each folder
    case $clear in *"
$1
"*) return 1 ;; esac
    held "$1" && return 0
    clear="$clear$1
"
    return 1
}

# skip_redirection <word> <words left>: when the word starts a redirection,
# after its file descriptor, set skip to the redirection's number of words: two
# when its file is the next word.
skip_redirection() {
    redir=${1#"${1%%[!0-9]*}"}
    case $redir in
        *[\<\>] | *[\<\>]! | '<<-') skip=2 ;;
        *) skip=1 ;;
    esac
    [ "$2" -ge "$skip" ] || skip=1
    case $redir in [\<\>]*) return 0 ;; esac
    return 1
}

# The folder is followed twice: dir takes every `cd`, and plain leaves out one
# after a `}`, a `]]` or a redirection, which may be another command's
# argument (`echo ]] cd /tmp`) or not run. A git command is refused when
# either folder is held. Each reading follows its own, so a `cd` that only the
# second finds cannot move the first away from a held checkout.
scan() { # <text>: refuse when a line of it runs a guarded git command
    dir=$cwd
    plain=$cwd
    IFS='
'
    for seg in $1; do
        IFS=$oldIFS
        # shellcheck disable=SC2086
        set -- $seg
        IFS='
'
        quoted=0
        [ "${1:-}" = ';' ] && { quoted=1; shift; }
        # Skip words that run what follows them.
        sure=1
        while [ $# -gt 0 ]; do
            case $1 in
                [A-Za-z_]*=*) shift; continue ;;
                '}' | ']]') sure=0; shift; continue ;;
                '{' | '!' | if | then | else | elif | do | while | until | always) shift; continue ;;
            esac
            if skip_redirection "$1" $#; then
                sure=0
                shift "$skip"
                continue
            fi
            case ${1##*/} in
                env)
                    shift
                    while [ $# -gt 0 ]; do
                        case $1 in
                            -u | -C | -P) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                            -* | [A-Za-z_]*=*) shift ;;
                            *) break ;;
                        esac
                    done ;;
                command | builtin | exec | time | nohup | eval)
                    shift
                    while [ $# -gt 0 ]; do
                        case $1 in -*) shift ;; *) break ;; esac
                    done ;;
                nice | timeout | gtimeout)
                    shift
                    while [ $# -gt 0 ]; do
                        case $1 in
                            -n | -s | -k) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                            -* | [0-9]*) shift ;;
                            *) break ;;
                        esac
                    done ;;
                xargs)
                    shift
                    while [ $# -gt 0 ]; do
                        case $1 in
                            -I | -n | -P | -L | -s | -d | -E | -a) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                            -*) shift ;;
                            *) break ;;
                        esac
                    done ;;
                sh | bash | zsh | dash | ksh)
                    if [ "${2:-}" = -c ] || [ "${2:-}" = -lc ]; then shift 2; else break; fi ;;
                *) break ;;
            esac
        done
        [ $# -gt 0 ] || continue
        case ${1##*/} in
            cd)
                if [ $# -ge 2 ]; then dir=$(resolve "$2" "$dir"); else dir=$HOME; fi
                [ "$sure" = 1 ] || continue
                if [ $# -ge 2 ]; then plain=$(resolve "$2" "$plain"); else plain=$HOME; fi ;;
            git)
                shift
                at=$dir
                plain_at=$plain
                while [ $# -gt 0 ]; do
                    case $1 in
                        -C) [ $# -ge 2 ] || break; at=$(resolve "$2" "$at"); plain_at=$(resolve "$2" "$plain_at"); shift 2 ;;
                        -c) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                        -*) shift ;;
                        *)
                            skip_redirection "$1" $# || break
                            quoted=0
                            shift "$skip" ;;
                    esac
                done
                # A redirection attached to the subcommand, or to the word after
                # `stash`, is no part of it.
                sub=${1:-}
                case ${sub%%[<>]*} in
                    commit | merge | rebase | checkout | switch | reset) ;;
                    stash)
                        shift
                        # `stash> f`: the next word is the file.
                        case $sub in
                            *[\<\>] | *[\<\>]!) quoted=0; [ $# -gt 0 ] && shift ;;
                            *[\<\>]*) quoted=0 ;;
                        esac
                        # On a line with quotes, a word after the redirection may
                        # be the rest of its file's name (`>"a list"`), so it is
                        # not skipped and the stash is refused, as before #352.
                        # After a redirection earlier in the command, which the
                        # hook did not read then, it is skipped.
                        while [ "$quoted" = 0 ] && [ $# -gt 0 ] && skip_redirection "$1" $#; do
                            shift "$skip"
                        done
                        sub=${1:-}
                        case ${sub%%[<>]*} in list | show) continue ;; esac ;;
                    *) continue ;;
                esac
                { held_once "$at" || { [ "$plain_at" != "$at" ] && held_once "$plain_at"; }; } && { set +f; IFS=$oldIFS; refuse; } ;;
        esac
    done
}
oldIFS=$IFS
set -f
scan "$split"
[ "$cut" = "$split" ] || scan "$cut"
exit 0
