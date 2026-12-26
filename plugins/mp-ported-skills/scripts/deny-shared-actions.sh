#!/bin/sh
# deny-shared-actions.sh -- PreToolUse hook: refuse a shared action a
# background worker reaches (#66), whatever docs/agents/supervision.md
# grants (#278, docs/adr/0009).
#
# A Claude Code background session (`claude --bg`) launched in auto mode --
# /supervise's workers, or any other unattended auto-mode session -- must
# not push, open a PR, or close, comment on or open an issue by itself:
# main has no branch protection, and the auto-mode classifier only makes a
# judgment call, not a rule. This hook refuses a Bash command that runs
# `git push`, `gh pr create`, `gh pr merge`, `gh issue close`,
# `gh issue comment`, `gh issue create` (#110), a `gh issue edit` that sets
# any field (a label, #184; a sub-issue link or unlink, or any other field,
# #202), another gh issue write (#218), or a `gh api` write that reaches
# the same actions. A supervised worker commits only: no standing grant
# lets one of these through in a background session, and the supervisor
# lists the worker's work for the maintainer's review when the loop ends
# (#279). A grant still covers an attended session's actions, which this
# hook never reads.
#
# Every shared part of a command is found (#191), so a chained, nested or
# piped part refuses the whole command, and the reason names the first.
#
# Detection: Claude Code sets CLAUDE_CODE_SESSION_ATTENDED=0 in a
# background session's own process env (seen in CLI 2.1.284 by reading
# `env` inside a live `claude --bg` session; undocumented, so this script
# reads its absence as attended -- fails open, not closed). The hook
# input's permission_mode field is documented
# (https://code.claude.com/docs/en/hooks.md). Both conditions -- unattended
# and auto mode -- must hold before this script looks at the command at
# all, so a maintainer's own interactive session, whatever its permission
# mode, is never in scope, and nor is an unattended session outside auto
# mode (it blocks on the first ordinary permission prompt instead, since it
# has nobody to answer).
#
# The scan reads the command as the shell would (command_segments, #104):
# one simple command at a time, quoted text kept as one word, a heredoc's
# body and a comment left out, and each substitution a command of its own.
# It skips a redirection before the program (#341) and words that run what
# follows them: VAR=value, shell keywords, env, command, builtin, exec,
# time, nohup, nice, timeout, xargs, eval and `sh -c` (bash, zsh and the
# rest too), and checks the whole command when it pipes into a shell. It
# matches the program by basename, so `/usr/bin/git push` counts, treats
# `git send-pack` and `git subtree push` as pushes, and resolves a git
# alias given with `-c alias.X=...` or found in git config.
# A `cd <dir>` before the git moves the repo the grant is read from. A push
# in a Project's Distribution repo needs the Project's distribution-push
# grant, not push (classify_distribution, #141). A push to a path on this
# machine, or one whose destination cannot be read from the text yet, is
# passed on to worker-bin's git, which reads it when it runs (#94;
# classify_push_where, docs/adr/0006).
# So `git commit -m "a; git push"` and an edit script written by a quoted
# heredoc that names a push both run. `sh -c`'s argument, a here-string
# into a shell, eval's words and `env -S`'s string are scanned again on
# their own; one built from a substitution, or a shell reading a pipe or
# heredoc, takes the whole-text check. Text the splitter cannot read (an
# unclosed quote or backtick, an empty heredoc delimiter) falls back to the
# quote-blind split, since in an unattended session a false refusal costs a
# detour through the supervisor, where a miss would publish.
#
# Known gaps, with more in ADR 0004: a command built from variables
# (`g=git; $g push`), a wrapper not listed above (`sudo`, `find
# -exec`), a program that runs a quoted string as code of its own (`perl -e
# 'system("git push")'`, `python3 -c`, `awk`), which reads as quoted data,
# and a GraphQL mutation read from a file. The hook sees only the command text, never what a
# script it names goes on to run, so `sh some-script.sh` that pushes gets
# past this hook whatever it contains. Nor does it see an alias or shell
# function the user's shell profile defines: where the profile makes `g`
# run git, `g push` reaches `git push` while the hook reads a program
# named `g`. The git and gh wrappers that worker-path.sh puts first on
# PATH (scripts/worker-bin) cover the script case, a profile alias or
# function that runs git or gh by name, and the variable, `find -exec`
# and interpreter cases, by the real arguments (docs/adr/0006). An alias
# defined in the command itself is no gap: the Bash tool's shell does
# not expand it later in the same command, so `alias g=gh; g pr merge 1`
# fails as an unknown command and runs no gh.
#
# Reads the PreToolUse payload on stdin. Prints a deny decision and exits 0
# when the command matches one of the refused forms; otherwise prints
# nothing and exits 0.
#
# The scan runs within scan_seconds, under the timeout hooks.json gives
# this hook, since Claude Code runs the command when a hook times out
# (#325, scan-limit.sh). Past it the scan is killed and the command refused
# unread. actions.sh passes --check, or --list for the parts (below): with
# either, a scan past the limit prints nothing and exits 124, so a command
# that was not read is not taken for a shared action. --scan, which only
# this script passes to itself, marks the run inside the limit.

scan_seconds=3
scanning=""
[ "${1:-}" != --scan ] || { scanning=yes; shift; }

# Like a missing variable, a missing jq or a payload jq cannot read lets the
# command through: this hook is a backstop, not the deciding layer.
[ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
input=$(cat)

mode=$(printf '%s' "$input" | jq -r '.permission_mode // empty' 2>/dev/null) || mode=""
[ "$mode" = auto ] || exit 0

tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) || tool=""
[ "$tool" = Bash ] || exit 0

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) || cmd=""
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null) || cwd=""
[ -n "$cwd" ] || cwd=$(pwd)
[ -n "$cmd" ] || exit 0

# deny <reason>: prints the deny decision and exits.
deny() {
    jq -cn --arg reason "$1" \
        '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $reason}}'
    exit 0
}

if [ -z "$scanning" ]; then
    . "$(dirname -- "$0")/scan-limit.sh"
    printf '%s' "$input" | scan_limit "$scan_seconds" "$0" "$@"
    case "$?:${1:-}" in
    0:*) exit 0 ;;
    124:) deny "The shared-action check on this command ran out of time after $scan_seconds seconds (#325), so it is refused unread. The command itself was not judged. Split a long command into several shorter Bash calls." ;;
    124:*) exit 124 ;;
    esac
fi

# Read the command as the shell would run it (command_segments, in the
# classifier): one simple command at a time, quoted text kept as words, a
# heredoc's body left out unless a shell reads it, and each substitution a
# command of its own (#104).
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/shared-action-classify.sh"
classify_git_cmd=git
classify_base=$cwd
classify_text=$cmd
classify_session=$cwd
classify_distribution_sh="$here/../skills/supervise/scripts/distribution.sh"
oldIFS=$IFS
nl='
'

# matches holds one line per refused form the scan found, in the order the
# shell runs them (#191): the form, the folder it acts in (classify_dir),
# and the simple command's words as command_segments split them, separated
# by match_fs. --list prints each, for actions.sh's report.
match_fs=$(printf '\034')
matches=""
# scan_collect: adds matched, when set, to matches, with the words of the
# simple command it came from (scan_part), and clears it for the next one.
# A part that differs from one before it only in where its words end is that
# part in another reading of a ${...} (#341), and is not added again.
scan_collect() {
    [ -n "$matched" ] || return 0
    _sc="$matched$match_fs${classify_dir:-}$match_fs$scan_part"
    case "$nl$matches" in
    *"$nl$_sc$nl"*) ;;
    *)
        case "$nl$(printf '%s' "$matches" | tr '\036' ' ')$nl" in
        *"$nl$(printf '%s' "$_sc" | tr '\036' ' ')$nl"*) matched=""; return 0 ;;
        esac
        ;;
    esac
    matches="$matches$matched$match_fs${classify_dir:-}$match_fs$scan_part$nl"
    matched=""
}

# scan_nested <text> [base]: scan text a shell runs as a command of its
# own (`sh -c`'s argument, a here-string into a shell, eval's words), in a
# subshell, so a cd inside it moves only that scan. It adds its matches to
# matches and sets piped from it, and with `base`, for eval, which runs in
# this shell, takes its folder too when the outer scan follows a cd.
scan_nested() {
    _sn=$(matches=""
        scan "$(printf '%s' "$1" | tr '\037' '\n')"
        printf '%s\036%s\036%s.' "$piped" "$classify_base" "$matches")
    # A match's words hold \036 too, so the matches are all that follows
    # the second one, up to the dot that keeps their last newline.
    _sn_piped=${_sn%%"$classify_rs"*}
    _sn=${_sn#*"$classify_rs"}
    _sn_base=${_sn%%"$classify_rs"*}
    _sn=${_sn#*"$classify_rs"}
    [ -z "$_sn_piped" ] || piped=yes
    matches="$matches${_sn%.}"
    [ "${follow_cd:-}" != yes ] || [ "${2:-}" != base ] || classify_base=${_sn_base:-$classify_base}
}

# scan_command <word>...: one simple command of scan's text, as
# each_segment hands it over (each_command_line its line), adding the
# match from the part before it to matches first. Runs with IFS a
# newline, as scan sets it, under each_segment's set -f.
scan_command() {
    # Every part is scanned, not only up to the first match (#191).
    scan_collect
    scan_part=$each_command_line
    # A wrapper that finds the program by a PATH of its own (`env -i`,
    # `command -p`) bypasses worker-bin's git, so a push it runs is
    # never handed on to the wrapper (#94).
    seg_bypass=""
    # What follows a } or a ]] is a line of its own that starts with it, or
    # the rest of a `{ ...; }` (#341). Whether a cd there runs is not known,
    # so the folder is left where it was.
    seg_cut=""
    case "${1:-}" in '}' | ']]') seg_cut=yes; shift ;; esac
    # Skip words that run what follows them: VAR=value assignments,
    # shell keywords, and wrappers such as env, command, xargs and
    # `sh -c`, each past its own flags. Repeats until a word names the
    # program itself.
    while [ $# -gt 0 ]; do
        case "$1" in
        [A-Za-z_]*=*)
            # zsh's path and fpath arrays move where git is found.
            case "${1%%=*}" in path | path+ | fpath | fpath+) push_text_bypass=yes ;; esac
            shift; continue ;;
        '{' | '!' | if | then | else | elif | do | while | until | always) shift; continue ;;
        # A redirection before the program (#341): an operator standing
        # alone takes the next word as its file.
        '<'* | '>'* | '&>'* | [0-9]'<'* | [0-9]'>'*)
            case "${1#[0-9]}" in
            *[!\<\>\&\|\!]*) shift ;;
            *) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
            esac
            continue
            ;;
        esac
        case "${1##*/}" in
        env)
            seg_bypass=yes
            shift
            while [ $# -gt 0 ]; do
                case "$1" in
                -u | -C | -P) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                # -S splits its string into words and runs them, with
                # the words after it, so the string is scanned as a
                # command of its own, joined to them by spaces.
                -S | --split-string) shift; env_split=yes; break ;;
                -S* | --split-string=*)
                    _es=${1#-S}; _es=${_es#--split-string=}; shift
                    set -- "$_es" "$@"; env_split=yes; break ;;
                -*) shift ;;
                [A-Za-z_]*=*) shift ;;
                *) break ;;
                esac
            done
            if [ -n "${env_split:-}" ]; then
                env_split=""
                IFS=' '
                _ev="$*"
                IFS=$nl
                case "$_ev" in *"$classify_sub"*) piped=yes ;; esac
                [ -z "$_ev" ] || scan_nested "$_ev"
                set --
            fi
            ;;
        command | builtin | exec | time | nohup)
            shift
            while [ $# -gt 0 ]; do
                case "$1" in
                -a) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                -*p*) seg_bypass=yes; shift ;;
                -*) shift ;;
                *) break ;;
                esac
            done
            ;;
        eval)
            # eval runs its words, joined by spaces, as a command in
            # this shell. Words built from a substitution are text no
            # scan can read, so the whole command is checked as well.
            # What it defines (a function named git) holds after it,
            # and its scan runs in a subshell, so no later push is
            # handed on to the wrapper (#94).
            push_text_bypass=yes
            shift
            IFS=' '
            _ev="$*"
            IFS=$nl
            case "$_ev" in *"$classify_sub"*) piped=yes ;; esac
            [ -z "$_ev" ] || scan_nested "$_ev" base
            set --
            ;;
        nice | timeout | gtimeout)
            shift
            while [ $# -gt 0 ]; do
                case "$1" in
                -n | -s | -k) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                -*) shift ;;
                [0-9]*) shift ;;
                *) break ;;
                esac
            done
            ;;
        xargs)
            shift
            while [ $# -gt 0 ]; do
                case "$1" in
                -I | -n | -P | -L | -s | -d | -E | -a) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                -*) shift ;;
                *) break ;;
                esac
            done
            ;;
        sh | bash | zsh | dash | ksh)
            # `-c` and a here-string run their argument as a command,
            # scanned on its own; one built from a substitution, or a
            # shell with no argument, which reads its commands from a
            # pipe or a heredoc, is checked below against the whole
            # command; `sh script.sh` runs a file this hook cannot see
            # into.
            shell_c=""
            shift
            while [ $# -gt 0 ]; do
                case "$1" in
                --*) shift ;;
                -*c*) shell_c=yes; shift ;;
                -*) shift ;;
                '<<<') shell_c=yes; shift; break ;;
                *) break ;;
                esac
            done
            if [ -n "$shell_c" ]; then
                case "${1:-}" in *"$classify_sub"*) piped=yes ;; esac
                [ $# -eq 0 ] || scan_nested "$1"
            elif [ $# -eq 0 ]; then
                piped=yes
            fi
            set --
            ;;
        *) break ;;
        esac
    done
    [ $# -gt 0 ] || return 0
    # Any command but these plain programs could change what the word
    # `git` runs later in the text (a function named git, hash, alias,
    # a sourced file, a program by a path of its own), so after one, no
    # push is handed on to the wrapper (#94).
    case "$1" in
    git | cd | mktemp | mkdir | rm | rmdir | touch | echo | printf | ls | cat | pwd | true | false | test | '[' | cp | mv | ln | '}') ;;
    *) push_text_bypass=yes ;;
    esac
    case "${1##*/}" in
    cd)
        [ -z "$seg_cut" ] || return 0
        # A later git runs where cd went (`cd <repo> && git push`), so
        # the grant is read there (#141), when follow_cd says it can
        # be. `cd` alone goes home; `cd -` is not followed.
        shift
        if [ -z "$follow_cd" ]; then
            # A cd not followed, to a folder the shell has yet to
            # expand (`x=$(mktemp -d) && cd "$x"`), leaves a later
            # push's repo unknown (#94).
            case "$*" in *'$'* | *'`'* | *"$classify_sub"*) cd_unread=yes ;; esac
            return 0
        fi
        while [ "${1:-}" = -P ] || [ "${1:-}" = -L ] || [ "${1:-}" = -e ]; do shift; done
        [ "${1:-}" != -- ] || shift
        case "${1:-}" in
        '' | '~') classify_base=$HOME ;;
        -*) ;;
        /*) classify_base=$1 ;;
        '~/'*) classify_base="$HOME/${1#\~/}" ;;
        *) classify_base="$classify_base/$1" ;;
        esac
        ;;
    git-push | git-send-pack)
        matched="git push"
        classify_dir=$classify_base
        ;;
    git)
        _git_word=$1
        shift
        classify_git "$@"
        # A push to a path on this machine is no shared action (#94),
        # and nor, here, is one whose destination cannot be read yet,
        # such as a remote the same command creates: both are handed on
        # to worker-bin's git, which reads the destination again when
        # it runs and refuses anything but a local one. So only a git
        # that reaches that wrapper is passed: named plainly, not by a
        # path, not behind env or `command -p`, not in a command that
        # names PATH or a GIT_ variable, and not after any command but
        # a short list of plain programs (push_text_bypass).
        # MP_DENY_SHARED_ACTIONS_NO_PASS_ON, set by actions.sh's probe
        # of whether a past command was a shared action, skips this:
        # passing a push on is a deferral to the wrapper, not a finding
        # that it was local, and the variable only makes this hook
        # refuse more.
        if [ "$matched" = "git push" ] && [ "$_git_word" = git ] &&
            [ -z "$seg_bypass" ] && [ -z "$push_text_bypass" ] &&
            [ -z "${MP_DENY_SHARED_ACTIONS_NO_PASS_ON:-}" ]; then
            classify_push_where "$@"
            [ -z "$cd_unread" ] || classify_push_where=unresolved
            case "$classify_push_where" in
            local | unresolved) matched="" ;;
            esac
        fi
        ;;
    gh)
        shift
        classify_gh "$@"
        ;;
    esac
}

# scan <text>: adds to matches each refused form a command in text runs,
# and sets piped when a shell in it reads commands this scan cannot see,
# checked below against the whole command.
scan() {
    _segs=$(command_segments "$1")
    # A cd is followed only in a command of plain sequences (`;`, `&&`,
    # `||`, newlines). A cd in a subshell, a pipe, a background job or a
    # substitution leaves the shell's own folder where it was:
    # `(cd ../proj); git push` would read another repo's grant.
    follow_cd=""
    [ "${_segs%%"$nl"*}" != follow ] || follow_cd=yes
    IFS=$nl
    each_segment scan_command "$_segs"
    scan_collect
    IFS=$oldIFS
}

matched=""
piped=""
push_text_bypass=""
cd_unread=""
case "$cmd" in *PATH* | *GIT_*) push_text_bypass=yes ;; esac
scan "$cmd"

# A shell reading commands from a pipe (`echo git push | sh`) runs text
# this scan saw only as another command's arguments, so check the whole
# command for the words of a refused form, beside any part the scan named:
# a granted part cannot vouch for what the piped shell runs (#191).
if [ -n "$piped" ]; then
    words=$(printf '%s' "$cmd" | tr -c 'A-Za-z0-9_-' '\n')
    has() { printf '%s\n' "$words" | grep -qx -- "$1"; }
    # A gh issue edit sets a field with any flag but a repo or help flag
    # (#202), as classify_gh reads it.
    has_field() { printf '%s\n' "$words" | grep -vx -e -R -e --repo -e --help -e -h | grep -q -- '^-'; }
    if has git && has push; then
        matched="git push (piped into a shell)"
    # The eight gh issue writes no grant covers are named too (#218).
    elif has gh && { { has pr && { has create || has merge; }; } || { has issue && { has close || has comment || has create || has new || { has edit && has_field; } ||
        has delete || has transfer || has reopen || has pin || has unpin || has lock || has unlock || has develop; }; }; }; then
        matched="gh (piped into a shell)"
    fi
    classify_dir=$cwd
    scan_part=$(printf '%s' "$cmd" | tr ' \n' '\036\036')
    scan_collect
fi

[ -n "$matches" ] || exit 0

# refine_walk <fn>: runs fn on the words after the first gh of each simple
# command in refine_text (each_command), with IFS a newline as the scan
# reads parts, until fn sets refine_done.
refine_walk() {
    refine_fn=$1
    refine_done=""
    IFS=$nl
    each_command refine_gh_part "$refine_text"
    IFS=$oldIFS
}
refine_gh_part() {
    [ -z "$refine_done" ] || return 0
    while [ $# -gt 0 ] && [ "${1##*/}" != gh ]; do shift; done
    [ $# -gt 0 ] || return 0
    shift
    "$refine_fn" "$@"
}

# refine_edit_part <args after gh>: one gh part for the gh issue edit pass
# below. The first part whose name differs from first stops the walk.
refine_edit_part() {
    matched=""
    classify_gh "$@"
    case "$matched" in
    "$first") ;;
    # The other granted name: labels in one edit and a link in another are
    # the label family beside another, which no one grant covers.
    "gh issue edit (label)" | "gh issue edit (sub-issue link)")
        matched="gh issue edit (label and other fields)"
        refine_done=yes
        ;;
    "gh issue edit"*) refine_done=yes ;;
    esac
}

# refine_create_part <args after gh>: one gh part for the gh issue create
# pass below, keeping in first the form that needs the most.
refine_create_part() {
    matched=""
    classify_gh "$@"
    case "$matched" in
    "gh issue create (blocked-by link)") first=$matched; refine_done=yes ;;
    "gh issue create (sub-issue link)") first=$matched ;;
    esac
}

# refine <text>: names matched, one part's form, as its grant is looked up,
# from what the scan alone could not tell, read in text: the part's own
# words, or the whole command. Sets matched and classify_dir.
refine() {
refine_text=$1
# A push in a Project's Distribution repo is named as one, and granted by
# the Project as distribution-push (#141).
classify_distribution

# A comment's body can hold a separator (`--body "a; b" --edit-last`), and
# the scan above then classified only the words before it. Editing or
# deleting a comment is not the comment grant's (#113), so look for the
# flag anywhere in the text refine was given.
if [ "$matched" = "gh issue comment" ]; then
    words=$(printf '%s' "$refine_text" | tr -c 'A-Za-z0-9_-' '\n')
    if printf '%s\n' "$words" | grep -qx -- --delete-last; then
        matched="gh issue comment (delete)"
    elif printf '%s\n' "$words" | grep -qx -- --edit-last; then
        matched="gh issue comment (edit)"
    fi
fi
# A label or link value can hold a separator too (`--add-label "a;b"
# --title t`). The label grant covers labels only (#184), and the sub-issue
# grant only links (#202), so for either granted name look at each gh issue
# edit's own words: the simple commands the shell would run from the text
# (command_segments, in the classifier, the one splitter the hook and
# actions.sh share; #257). A flag on another command beside it
# (`&& git commit -m`) is that command's. The first gh issue edit part whose
# name differs from the first scan's names the command, and when that is
# the other granted name, a label edit beside a link, it reads as label and
# other fields; the first scan's name stands only when every gh issue edit
# part reads the same.
case "$matched" in
"gh issue edit (label)" | "gh issue edit (sub-issue link)")
    # Each part is read as the scan above reads it, in the shell's words, and
    # classify_gh decides from the words after its gh, so the hook and the
    # wrappers share one rule for another field (`-tT` included).
    first=$matched
    refine_walk refine_edit_part
    case "$matched" in
    "gh issue edit"*) ;;
    *) matched=$first ;;
    esac
    ;;
esac
# A create's link flag can sit after a quoted separator too (`--title "a;b"
# --parent 40`; #218), where the first scan did not read it. Read each gh
# issue create part as above, and name the command by the part that needs
# the most: a blocked-by link, which no grant covers, over a sub-issue link,
# over a plain create.
case "$matched" in
"gh issue create" | "gh issue create (sub-issue link)")
    first=$matched
    refine_walk refine_create_part
    matched=$first
    ;;
esac
}

# Each part is checked on its own (#191), in the order the shell runs them,
# and the first refused part refuses the command, named in the reason. No
# grant lets a part through (#278, docs/adr/0009): a supervised worker
# commits only, and the loop-end review takes its shared actions.
#
# --list, which only actions.sh passes (hooks.json runs the hook with no
# arguments), prints each part's refined form and words, a tab between, one
# line each, and decides nothing, so actions.sh cites each part's grant.
list_mode=""
[ "${1:-}" != --list ] || list_mode=yes

# check_parts <part | whole>: each entry in matches, refined from its own
# words (part) or from the whole command (whole), printed for --list, or
# refused at the first one.
check_parts() {
    IFS=$nl
    set -f
    for entry in $matches; do
        IFS=$oldIFS
        set +f
        matched=${entry%%"$match_fs"*}
        _rest=${entry#*"$match_fs"}
        classify_dir=${_rest%%"$match_fs"*}
        _part=${_rest#*"$match_fs"}
        if [ "$1" = part ]; then refine "$(segment_text "$_part")"; else refine "$cmd"; fi
        if [ -n "$list_mode" ]; then
            printf '%s\t%s\n' "$matched" "$(segment_text "$_part")"
            continue
        fi
        deny "$(classify_worker_refusal "$matched")"
    done
    IFS=$oldIFS
    set +f
}

# Each part is refined from its own words first, so the reason names the
# part refused; any match refuses, so one pass is all a refusal needs.
check_parts part
exit 0
