# shared-action-classify.sh -- sourced, not run: name the shared action a
# git or gh argument list reaches (#66).
#
# deny-shared-actions.sh calls these on the words it scanned out of a Bash
# command's text; worker-bin/git and worker-bin/gh call them on the real
# argv a process was started with, which reaches inside scripts the hook
# cannot see. One parser for both keeps the refused forms the same.
#
#   classify_git <args after "git">   sets matched to "git push", ...
#   classify_gh <args after "gh">     sets matched to "gh pr create", ...
#
# Both leave matched empty when the arguments reach no shared action. The
# caller sets three variables first: classify_git_cmd, the git that
# resolves an alias from git config (a wrapper passes the real git here, so
# the lookup does not run the wrapper again); classify_base, the directory
# the command runs in; and classify_text, the text a GraphQL mutation is
# looked for in. classify_git also sets classify_dir, the repo the command
# acts on: classify_base, moved by each `-C <dir>` as git moves. A caller
# that cites a grant (actions.sh, answer.sh) looks it up there, so a grant
# in one checkout does not cover a push from another; the hook and the
# wrappers refuse a background worker's every match, granted or not
# (#278). Scratch variables start with _c so they do not clobber the
# caller's.

classify_git() {
    classify_dir=${classify_base:-.}
    while [ $# -gt 0 ]; do
        case "$1" in
        -c)
            # An alias defined inline: `git -c alias.p=push p`.
            case "${2:-}" in alias.*push*) matched="git push (alias)"; return 0 ;; esac
            if [ $# -ge 2 ]; then shift 2; else shift; fi
            ;;
        -C)
            case "${2:-}" in
            /*) classify_dir=$2 ;;
            '') ;;
            *) classify_dir="$classify_dir/$2" ;;
            esac
            if [ $# -ge 2 ]; then shift 2; else shift; fi
            ;;
        -*) shift ;;
        *) break ;;
        esac
    done
    _csub=${1:-}
    if [ "$_csub" = push ] || [ "$_csub" = send-pack ]; then
        matched="git push"
    elif [ "$_csub" = subtree ] && [ "${2:-}" = push ]; then
        matched="git subtree push"
    elif [ -n "$_csub" ]; then
        # An alias from git config, read in the repo the command acts on.
        case "$("${classify_git_cmd:-git}" -C "$classify_dir" config --get "alias.$_csub" 2>/dev/null)" in
        *push*) matched="git push (alias $_csub)" ;;
        esac
    fi
}

# classify_push_where <args after "git">: after classify_git matched a
# plain `git push`, where it sends commits (#94). Sets classify_push_where:
#   local       every URL it pushes to is a path on this machine (a plain
#               path or file://), which nobody else sees
#   shared      a network URL, or a form whose destination this cannot
#               trust: a `-c` or --config-env setting, --git-dir or
#               --work-tree, --receive-pack or --exec (a command run for
#               the push), a submodule push, or a URL an insteadOf or
#               pushInsteadOf rule rewrites
#   unresolved  the destination cannot be read now: classify_dir is not a
#               repo yet, the remote is not configured there, or the word
#               holds text the shell has yet to expand ($, a backtick, a
#               substitution, a glob or ~)
# A remote name is read through `git remote get-url --push --all` in
# classify_dir, which applies insteadOf and pushInsteadOf; a word that is
# not a configured remote is a URL when it holds a slash or a colon. The
# default destination is git's own: branch.<b>.pushRemote,
# remote.pushDefault, branch.<b>.remote, then origin. Uses
# classify_git_cmd, as classify_git does.
classify_push_where() {
    classify_push_where=unresolved
    _cpg=${classify_git_cmd:-git}
    while [ $# -gt 0 ]; do
        case "$1" in
        -c | --config-env | --config-env=* | --git-dir | --git-dir=* | --work-tree | --work-tree=*)
            classify_push_where=shared
            return 0
            ;;
        -C) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
        -*) shift ;;
        *) break ;;
        esac
    done
    [ "${1:-}" = push ] || { classify_push_where=shared; return 0; }
    shift
    _cpd="" _cprepo=""
    while [ $# -gt 0 ]; do
        case "$1" in
        --) shift; _cpd=${1:-}; break ;;
        --repo=*) _cprepo=${1#--repo=} ;;
        --repo) [ $# -lt 2 ] || { _cprepo=$2; shift; } ;;
        --receive-pack* | --exec*) classify_push_where=shared; return 0 ;;
        --recurse-submodules=no | --recurse-submodules=check | --no-recurse-submodules) ;;
        --recurse-submodules*) classify_push_where=shared; return 0 ;;
        --push-option) [ $# -lt 2 ] || shift ;;
        # A redirection, which the hook's scan keeps as words (`2>&1`,
        # `> out`): an operator standing alone takes the next word.
        '>'* | '<'* | '&>'* | [0-9]'>'* | [0-9]'<'*)
            case "$1" in *'>' | *'<' | *'>|' | *'>>') [ $# -lt 2 ] || shift ;; esac
            ;;
        --*) ;;
        # A short cluster ending in o (`-o`, `-fo`) takes the next word as
        # its push option.
        -*o) [ $# -lt 2 ] || shift ;;
        -*) ;;
        *) _cpd=$1; break ;;
        esac
        shift
    done
    [ -n "$_cpd" ] || _cpd=$_cprepo
    "$_cpg" -C "$classify_dir" rev-parse --git-dir >/dev/null 2>&1 || return 0
    if [ -z "$_cpd" ]; then
        _cpb=$("$_cpg" -C "$classify_dir" symbolic-ref --short -q HEAD 2>/dev/null)
        for _cpk in ${_cpb:+"branch.$_cpb.pushRemote"} remote.pushDefault ${_cpb:+"branch.$_cpb.remote"}; do
            _cpd=$("$_cpg" -C "$classify_dir" config --get "$_cpk" 2>/dev/null) && [ -n "$_cpd" ] && break
            _cpd=""
        done
        [ -n "$_cpd" ] || _cpd=origin
    fi
    case "$_cpd" in *'$'* | *'`'* | *"$classify_sub"* | *'*'* | *'?'* | *'['* | '~'*) return 0 ;; esac
    if _cpurls=$("$_cpg" -C "$classify_dir" remote get-url --push --all "$_cpd" 2>/dev/null); then
        :
    else
        case "$_cpd" in
        */* | *:*) ;;
        *) return 0 ;;
        esac
        # git rewrites a URL given on the command line by the same rules.
        _cprules=$("$_cpg" -C "$classify_dir" config --get-regexp '^url\..*\.(push)?insteadof$' 2>/dev/null | sed 's/^[^ ]* //')
        _cpifs=$IFS
        IFS='
'
        for _cpr in $_cprules; do
            case "$_cpd" in "$_cpr"*) IFS=$_cpifs; classify_push_where=shared; return 0 ;; esac
        done
        IFS=$_cpifs
        _cpurls=$_cpd
    fi
    [ -n "$_cpurls" ] || return 0
    _cpifs=$IFS
    IFS='
'
    for _cpu in $_cpurls; do
        classify_url_local "$_cpu" || { IFS=$_cpifs; classify_push_where=shared; return 0; }
    done
    IFS=$_cpifs
    classify_push_where=local
}

# classify_url_local <url>: succeeds when git reads the URL as a path on
# this machine: file://, or no scheme and no colon before the first slash
# (`host:path` is ssh's form, `<transport>::<address>` a helper's).
classify_url_local() {
    case "$1" in
    '') return 1 ;;
    file://*) return 0 ;;
    *://*) return 1 ;;
    esac
    case "${1%%/*}" in *:*) return 1 ;; esac
}

# classify_helper <file> <function> [<arg>...]: runs <function> from the
# supervise helper <file> (marker.sh, worktree.sh) beside
# classify_distribution_sh, with the caller's git (classify_git_cmd) as
# the helpers' marker_git and worktree_git, so a wrapper is not called back
# through itself. It runs in a subshell, so the helpers' globals stay out
# of the caller's, and with stderr dropped; its status is <function>'s
# (#298).
classify_helper() {
    (
        _chf=$1
        shift
        . "${classify_distribution_sh%/*}/$_chf" &&
            marker_git=${classify_git_cmd:-git} worktree_git=${classify_git_cmd:-git} &&
            "$@"
    ) 2>/dev/null
}

# classify_main_top <dir>: the top folder of <dir>'s repo's main checkout,
# resolved, by worktree.sh's worktree_main; fails when <dir> is in no repo.
# It names a repo as distribution.sh prints it, and finds the marker's repo.
# distribution.sh reads a relative path from the main checkout itself
# (#301), whatever folder it is given.
classify_main_top() {
    _cmt=$(classify_helper worktree.sh worktree_main "$1") || return 1
    CDPATH= cd -- "$_cmt" 2>/dev/null && pwd -P
}

# classify_distribution: after classify_git matched a push, name it as a
# push in a Project's Distribution repo when classify_dir is one (#141).
# Such a push is the Project's to grant, as `distribution-push`, never
# `push`, and never by the Distribution repo's own supervision.md: matched
# gains ` in Distribution repo <path>` and classify_dir becomes the
# Project, where the caller looks the grant up. A repo is a Project's
# Distribution repo when distribution.sh, run on the Project, names it; the
# Project is looked for in the repo's worker marker (`project <path>`, which
# launch.sh writes) and in classify_session, the session's own folder. A
# marker only says where to look: distribution.sh reads the Project's
# origin, so a marker a worker rewrote cannot make another repo one. The
# repo is named by its main checkout's top folder, which is what
# distribution.sh prints, so a push from a linked worktree of the
# Distribution repo is one too, the marker is read from the repo's main
# git folder, where launch.sh writes it, and distribution.sh reads a
# relative path from the Project's main checkout, so a session in a linked
# worktree of the Project finds a relative Distribution path too (#298,
# #301). The caller sets
# classify_distribution_sh to distribution.sh's path, with marker.sh and
# worktree.sh beside it, and classify_session; with no distribution.sh
# this does nothing.
classify_distribution() {
    [ -f "${classify_distribution_sh:-}" ] || return 0
    case "$matched" in "git push"* | "git subtree push"*) ;; *) return 0 ;; esac
    _ctop=$(classify_main_top "$classify_dir") || return 0
    _cmarker=$(classify_helper marker.sh marker_path "$_ctop")
    _cproj=""
    [ ! -f "$_cmarker" ] || _cproj=$(sed -n 's/^project //p' "$_cmarker" | head -n 1)
    for _cp in "$_cproj" "${classify_session:-}"; do
        [ -n "$_cp" ] && [ -d "$_cp" ] || continue
        _cp=$(CDPATH= cd -- "$_cp" && pwd -P) || continue
        _cptop=$(classify_main_top "$_cp") || continue
        [ "$_cptop" != "$_ctop" ] || continue
        if [ "$(sh "$classify_distribution_sh" --dir "$_cptop" </dev/null 2>/dev/null)" = "$_ctop" ]; then
            matched="$matched in Distribution repo $_ctop"
            classify_dir=$_cp
            return 0
        fi
    done
}

# classify_close_held <dir> [<id>]: a ticket's close waits until its work is
# pushed (#186), for the supervisor's answer and an attended capture's job
# (a worker's close is refused outright, #278). Sets classify_held to why a
# close in <dir> waits, or empty: a Distribution repo of the Project holds
# commits its upstream lacks, or has no upstream to compare with; and
# classify_held_repo to that repo's path. A path that is not a repo of its
# own (a plain folder inside another repo) is passed over. The
# Project is the main checkout of <dir>'s repo, or the one its worker
# marker names (`project <path>`, from a session in the Distribution
# repo); its Distribution repos
# are the one distribution.sh reads from origin and the one the Project's
# marker records (`distribution <path>`). A marker can only add a repo to
# check, never remove the committed one. With <id>, the worker whose close
# it is, a Project whose marker names that worker or that holds its launch
# record (`mp-supervise-launch-<id>`, #164) is read by marker.sh's
# marker_launch_dist alone, so a doc changed on origin after the launch
# neither holds nor lets through the close (#239); origin and the marker
# are read as above only when the launch left no `distribution` line.
# Every marker is read from its repo's main git folder through marker.sh,
# and distribution.sh reads a relative path from the main checkout, so a
# close is held from a linked worktree of the Project as from its main
# checkout (#298, #301). The
# caller sets classify_distribution_sh, with marker.sh and worktree.sh
# beside it; with no distribution.sh nothing is held.
classify_close_held() {
    classify_held=""
    classify_held_repo=""
    [ -f "${classify_distribution_sh:-}" ] || return 0
    _cg=${classify_git_cmd:-git}
    _ctop=$(classify_main_top "$1") || return 0
    _cmarker=$(classify_helper marker.sh marker_path "$_ctop")
    _cprojects=$_ctop
    [ ! -f "$_cmarker" ] || _cprojects="$_cprojects
$(sed -n 's/^project //p' "$_cmarker" | head -n 1)"
    _cdists=""
    _cifs=$IFS
    IFS='
'
    for _cp in $_cprojects; do
        [ -d "$_cp" ] || continue
        if [ -n "${2:-}" ] && _cl=$(classify_helper marker.sh marker_launch_dist "$_cp" "$2"); then
            _cdists="$_cdists
$_cl"
            continue
        fi
        _cdists="$_cdists
$(sh "$classify_distribution_sh" --dir "$_cp" </dev/null 2>/dev/null)"
        _cpm=$(classify_helper marker.sh marker_path "$_cp")
        [ ! -f "$_cpm" ] || _cdists="$_cdists
$(sed -n 's/^distribution //p' "$_cpm" | head -n 1)"
    done
    for _cd in $_cdists; do
        [ -d "$_cd" ] || continue
        _cd=$(CDPATH= cd -- "$_cd" && pwd -P) || continue
        [ "$("$_cg" -C "$_cd" rev-parse --show-toplevel 2>/dev/null)" = "$_cd" ] || continue
        if ! _cn=$("$_cg" -C "$_cd" rev-list --count '@{upstream}..HEAD' 2>/dev/null); then
            classify_held="Distribution repo $_cd has no upstream to compare with"
            classify_held_repo=$_cd
            break
        fi
        if [ "$_cn" != 0 ]; then
            _cs=s
            [ "$_cn" != 1 ] || _cs=""
            classify_held="Distribution repo $_cd holds $_cn commit$_cs its upstream lacks"
            classify_held_repo=$_cd
            break
        fi
    done
    IFS=$_cifs
}

# command_segments <command>: the simple commands the shell would run from
# the command's text, for a scan that must read a command only where it
# runs, never inside quoted text or a heredoc's body (#104). The first line
# says whether a `cd` in the text may be followed: `follow` when the text
# is only plain sequences (`;`, `&&`, `||`, newlines), `nofollow` when a
# subshell, a pipe, a background job or a substitution stands anywhere in
# it, since the split cannot say where a cd in one of those ends. Each line
# after it is one simple command, its words joined by $classify_rs, a
# newline inside a word written as \037, and $classify_sub standing where a
# substitution's output goes into a word, so a caller can tell a word whose
# text no scan can know (`sh -c "$(cat f)"`). Quotes and backslashes are
# removed as the shell removes them. A `$(...)`, a backtick or a process
# substitution, outside quotes or inside double quotes, and one in an
# unquoted heredoc's body, is a command of its own, printed as its own
# lines; a heredoc's body is otherwise left out, as is a comment. `<<<` is
# a word of its own, the here-string after it the next word. `>&`, `<&`,
# `&>` and `>|` are redirections, kept in their words, not separators.
# Arithmetic, `$((...))` or `((...))`, is one word when its inner paren
# closes right before the last one, quoted parens counted, as zsh decides
# it (#326), so `1<<2` is not read as a heredoc. `$[...]` is one too. A
# substitution in it is a command of its own too, quoted or not (#327). A
# `((...))` that stands where a command starts is a command by itself, with
# or without a separator after it (#334). A # in a pattern's parens starts no
# comment. Where the text leaves open whether a `((`, or a `(` with such a #
# after it, stands where a command starts, the commands of each further
# reading, as a pattern, follow those of the first, and so do those of the
# readings that take the shapes of #341 as zsh does (wide). zsh needs no
# separator after a } or the ]] of a [[ either, so a simple command that
# holds one is printed again from it on, that word first.
# An unclosed quote or backtick, or an empty heredoc delimiter, falls back
# to the quote-blind split: each separator, paren or backtick ends a
# command, quotes and backslashes are dropped, and the follow line is read
# from the whole text. That refuses more, except that a refused form in a
# quoted argument, such as the one of `sh -c`, is no longer seen. The
# commands of a reading as a pattern that closes its quotes follow (#334).
# The split too gives what follows a } or a ]] again (#341).
classify_rs=$(printf '\036')
classify_sub=$(printf '\035')
command_segments() {
    _cs_out=$(printf '%s' "$1" | awk '
        # wq is whether any of the word was quoted or stood in a ${...}, wr
        # whether it starts with a redirection operator, and cuts where each
        # word starts in seg that a command may follow with no separator, a }
        # or a ]] (cmd_word). ends prints the command from each on, that word
        # first, after the whole.
        function endw() {
            if (inw) {
                seg = seg (nseg ? rs : "") w; nseg++
                # A redirection (wr): an operator alone has its file next.
                # A file of quoted operator characters gets the mark of a
                # substitution, so that no caller reads it as one.
                if (wr && !cw_red) { if (w ~ /^[0-9]?[<>&|!]+$/) { if (wq) seg = seg mk; else cw_red = 1 } }
                else if (cmd_word(w, wq)) cuts = cuts (length(seg) - length(w) + 1) " "
            }
            w = ""; inw = 0; wq = 0; wr = 0
        }
        function ends(   k, n, at) {
            endw()
            if (nseg) out = out seg "\n"
            n = split(cuts, at, " ")
            for (k = 1; k <= n; k++) if (at[k] > 1 && index(substr(seg, at[k]), rs)) out = out substr(seg, at[k]) "\n"
            seg = ""; nseg = 0; cuts = ""; cw_cmd = 1; cw_red = 0
        }
        # sublex: lex a substitution body as commands of its own, keeping
        # the word and command being built around it.
        function sublex(t, d,   sw, sinw, sseg, snseg, scuts, scond, scmd, sred, swr) {
            sw = w; sinw = inw; sseg = seg; snseg = nseg; scuts = cuts
            scond = cw_cond; scmd = cw_cmd; sred = cw_red; swr = wr; cw_red = 0; wr = 0
            w = ""; inw = 0; wq = 0; seg = ""; nseg = 0; cuts = ""; cw_cond = 0; cw_cmd = 1
            lex(t, d)
            # The word around it holds a substitution, so it is no keyword.
            w = sw; inw = sinw; wq = 1; seg = sseg; nseg = snseg; cuts = scuts
            cw_cond = scond; cw_cmd = scmd; cw_red = sred; wr = swr
            nofollow = 1
        }
        # The case statements open in a paren scan (#291), so that the )
        # ending a case pattern is not read as a closing paren. The same
        # functions sit in deny-worker-grant-edits.sh and
        # shared-action-classify.sh. A stack: cp_d[k] the depth case k
        # opened at, cp_s[k] where it is: subj (its word next), in (the
        # word in next), pat (a pattern list), body (the commands of an
        # arm). cp_w is the unquoted word being read and cp_wq whether any
        # of it was quoted, cp_cmd whether it stands where a command
        # starts, cp_ps whether a pattern list starts there, cp_bt whether
        # a backtick is open in the word, cp_sv[k] whether the $( or the
        # process substitution, <( or >(, that opened depth k sits inside
        # a word, which goes on after its ) (#318), and cp_lc the last
        # character case_char was given. cp_b[k] counts the { groups open in
        # an arm of case k, cp_cond whether a [[ is open, and cp_fn whether a
        # { may follow the words of a function or a repeat. A cp_cmd of 2 is
        # the place after a } or a ]], where a command may start with no
        # separator (#341). A field added here goes into bs_save and
        # bs_restore too, which keep it around a nested scan.
        function case_reset() { cp_n = 0; cp_w = ""; cp_wq = 0; cp_cmd = 1; cp_ps = 0; cp_bt = 0; cp_lc = ""; cp_cond = 0; cp_fn = 0; bal_hn = 0; split("", cp_sv) }
        # case_word: the word just ended, at depth dep. A quoted word is
        # never a reserved word. zsh also takes { for in and } for esac, in
        # any mix (#341).
        function case_word(dep,   top, kw) {
            if (cp_w == "" && !cp_wq) return
            top = (cp_n && cp_d[cp_n] == dep); kw = (cp_wq ? "" : cp_w)
            if (cp_cmd == 2 && kw ~ /^(case|esac)$/ && !take_wide()) cp_cmd = 0
            if (top && cp_s[cp_n] == "subj") cp_s[cp_n] = "in"
            else if (top && cp_s[cp_n] == "in") { if (kw == "in" || (cp_w ~ /^[{]/ && take_wide())) { cp_s[cp_n] = "pat"; cp_ps = (kw == "in" || kw == "{") } else cp_n-- }
            else if (top && cp_s[cp_n] == "pat") { if (cp_ps && (kw == "esac" || (kw == "}" && take_wide()))) cp_n--; cp_ps = 0 }
            else if (cp_cmd && kw == "case") { cp_d[++cp_n] = dep; cp_s[cp_n] = "subj"; cp_b[cp_n] = 0 }
            else if (cp_cmd && kw == "esac" && top && cp_s[cp_n] == "body") cp_n--
            else if (top && cp_s[cp_n] == "body" && kw == "{" && (cp_cmd || cp_fn)) cp_b[cp_n]++
            else if (top && cp_s[cp_n] == "body" && kw == "}") { if (cp_b[cp_n]) cp_b[cp_n]--; else if (take_wide()) cp_n-- }
            if (cp_cmd && kw ~ /^(function|repeat)$/) cp_fn = 1
            if (kw == "[[" && cp_cmd) cp_cond = 1
            if (kw == "}" || (kw == "]]" && cp_cond) || (kw == "{" && cp_fn && !cp_cmd)) cp_cmd = 2
            else if (!cmd_lead(kw)) cp_cmd = 0
            if (kw == "]]") cp_cond = 0
            if (kw == "{") cp_fn = 0
            cp_w = ""; cp_wq = 0
        }
        # case_char: whether c, an unquoted character at depth dep with nx
        # after it, is a paren that opens or ends a case pattern, and so
        # does not count. Any other character adds to the word or ends it.
        function case_char(c, nx, dep,   top, pv) {
            pv = cp_lc; cp_lc = c
            if (cp_bt) { cp_w = cp_w c; if (c == "`") cp_bt = 0; return 0 }
            if (c == "`") { cp_w = cp_w c; cp_bt = 1; return 0 }
            if (!index(" \t\n;&|()<>", c)) { cp_w = cp_w c; return 0 }
            if (c == "(" && (cp_w ~ /[$]$/ || pv == "<" || pv == ">")) { cp_sv[dep + 1] = 1; cp_w = ""; cp_wq = 0; cp_cmd = 1; return 0 }
            case_word(dep)
            top = (cp_n && cp_d[cp_n] == dep)
            if (top && cp_s[cp_n] == "pat") {
                if (c == ")") { cp_s[cp_n] = "body"; cp_cmd = 1; return 1 }
                if (c == "(" && cp_ps) { cp_ps = 0; return 1 }
                return 0
            }
            if (c == ";" && top && cp_s[cp_n] == "body" && (nx == ";" || nx == "&" || nx == "|")) { cp_s[cp_n] = "pat"; cp_ps = 1; cp_cmd = 0; return 0 }
            if (c == ")") {
                while (cp_n && cp_d[cp_n] >= dep) cp_n--
                if (cp_sv[dep]) { delete cp_sv[dep]; cp_w = "$"; cp_wq = 1; cp_cmd = 0; return 0 }
            }
            if (index(";&|()\n", c)) { cp_cmd = 1; cp_fn = 0 }
            return 0
        }
        # The pieces a paren scan steps over (#311): inside a substitution,
        # a ) in a ${...} expansion, a comment or a heredoc body does not
        # close it. bal_step: when t at j, unquoted at depth dep, starts
        # such a piece, the index where it ends, else 0. Arithmetic is
        # stepped over whole first (bal_arith), so # and << here are never
        # its operators. bal_hn heredocs wait for their bodies, after the
        # next newline: bal_hq[k] the delimiter, bal_ht[k] whether it was
        # <<-.
        function bal_step(t, j, dep,   c, nx, e) {
            if (!dep || cp_bt) return 0
            c = substr(t, j, 1); nx = substr(t, j + 1, 1)
            if (c == "$" && nx == "{") { cp_w = cp_w "${}"; return bal_param(t, j + 1) }
            if (c == "#" && cp_w == "" && !cp_wq) return bal_comment(t, j)
            if (c == "<" && (e = bal_range(t, j))) { cp_w = cp_w "<->"; cp_lc = ""; return e }
            if (c == "<" && nx == "<") {
                case_char(c, nx, dep)
                if (substr(t, j + 2, 1) == "<") return j + 2
                return bal_hdoc(t, j)
            }
            if (c == "\n" && bal_hn) { case_char(c, nx, dep); return bal_bodies(t, j) }
            return 0
        }
        # take_wide: whether this reading, 4 to 7, takes the shapes of #341 as
        # zsh does: a ${...} is one word, with any blank, #, << or separator
        # in it text, a number range <N-M> is one word, a case may use { and
        # }, and a "$(...)" in another is stepped over whole. A reading that
        # meets one and does not take it so sets wide_open, and next_reading
        # then adds those that do: they stand beside the narrow ones, never
        # in their place.
        function take_wide() { if (reading < 4) wide_open = 1; return (reading >= 4) }
        # bal_range: t at j is a <: where the number range it opens ends, a
        # pattern that a ( may follow, or 0.
        # rg_end holds where each ended, for bal_single.
        function bal_range(t, j,   e) {
            if (substr(t, j + 1, 1) !~ /[0-9-]/ || !match(substr(t, j), /^<[0-9]*-[0-9]*>/)) return 0
            e = j + RLENGTH - 1
            if (!take_wide()) return 0
            rg_end[bal_key(t, e)] = 1
            return e
        }
        # cmd_lead: whether a command follows the word x, itself one that
        # stands where a command starts.
        function cmd_lead(x) { return x ~ /^(then|do|else|elif|if|while|until|!|[{]|time|always)$/ }
        # cmd_word: whether a command may start right after x, a word of a
        # simple command, quoted or not, with no separator between (#341):
        # after a } and after the ]] that closes a [[. cw_cond counts the [[
        # open, and cw_cmd is whether the next word stands where a command
        # starts, which a separator sets. cw_red is whether x is the file of
        # a redirection, which leaves that as it was.
        function cmd_word(x, quoted) {
            if (cw_red) { cw_red = 0; return 0 }
            if (quoted) { cw_cmd = 0; return 0 }
            if (x == "}" || (x == "]]" && cw_cond)) { if (x == "]]") cw_cond--; cw_cmd = 1; return 1 }
            if (x == "[[" && cw_cmd) cw_cond++
            cw_cmd = (cw_cmd && cmd_lead(x))
            return 0
        }
        # bal_param: t at j is the { of a ${: to its closing }, quotes,
        # backslashes and nested ${...} respected. zsh also counts a plain {
        # in it, and reads a substitution in it as commands (#341): where
        # that ends elsewhere, a wide reading takes it.
        function bal_param(t, j,   k, e) {
            k = bal_key(t, j)
            if (!(k in bw_memo)) { e = bal_parend(t, j, 0); bw_memo[k] = bal_parend(t, j, 1); if (e != bw_memo[k] && !take_wide()) bw_memo[k] = e }
            return bw_memo[k]
        }
        function bal_parend(t, j, full,   m, c, e, q, dep) {
            m = length(t); q = ""; dep = 0
            for (; j <= m; j++) {
                c = substr(t, j, 1)
                if (q == sq) { if (c == sq) q = ""; continue }
                if (c == "\\") { j++; continue }
                if (q == "ansi") { if (c == sq) q = ""; continue }
                if (full && c == "$" && ((e = bal_dollar(t, j)) || (substr(t, j + 1, 1) == "(" && (e = bal_csub(t, j + 1))))) { j = e; continue }
                if (q == "\"") { if (c == "\"") q = ""; continue }
                if (full && c == "$" && substr(t, j + 1, 1) == sq) { j++; q = "ansi"; continue }
                if (c == sq || c == "\"") { q = c; continue }
                if (c == "{" && (full || dep == 0 || substr(t, j - 1, 1) == "$")) dep++
                else if (c == "}" && --dep == 0) return j
            }
            return m
        }
        # bal_comment: t at j is a # that starts a word: to the end of its
        # line, the newline left out.
        function bal_comment(t, j,   m) {
            m = length(t)
            while (j < m && substr(t, j + 1, 1) != "\n") j++
            return j
        }
        # bal_hdoc: t at j is a << that is no <<<: its delimiter, quotes
        # removed, joins the heredocs waiting for a body. Returns where the
        # delimiter ends.
        function bal_hdoc(t, j,   m, x, dl, dash) {
            m = length(t); j++; dash = 0
            if (substr(t, j + 1, 1) == "-") { j++; dash = 1 }
            while (j < m && index(" \t", substr(t, j + 1, 1))) j++
            dl = ""
            while (j < m) {
                x = substr(t, j + 1, 1)
                if (index(" \t\n;&|()<>", x)) break
                j++
                if (x == sq || x == "\"") {
                    while (j < m && substr(t, j + 1, 1) != x) { j++; dl = dl substr(t, j, 1) }
                    if (j < m) j++
                    continue
                }
                if (x == "\\") { if (j < m) { j++; dl = dl substr(t, j, 1) }; continue }
                dl = dl x
            }
            if (dl != "") { bal_hq[++bal_hn] = dl; bal_ht[bal_hn] = dash }
            return j
        }
        # bal_bodies: t at j is the newline the waiting heredocs start
        # after: to the end of the last delimiter line. Only the delimiter
        # alone ends a body: bash also ends one at the delimiter and a ),
        # but zsh reads on, and runs what follows.
        function bal_bodies(t, j,   m, h, k, line) {
            m = length(t)
            for (h = 1; h <= bal_hn; h++)
                while (j < m) {
                    k = index(substr(t, j + 1), "\n")
                    line = k ? substr(t, j + 1, k - 1) : substr(t, j + 1)
                    j = k ? j + k : m
                    if (bal_ht[h]) sub(/^\t+/, "", line)
                    if (line == bal_hq[h]) break
                }
            bal_hn = 0
            return j
        }
        # bs_save and bs_restore keep the case and heredoc state of a
        # paren scan on a stack around a nested balanced(), which resets it.
        function bs_save(   k, v) {
            bs_lv++
            bs_st[bs_lv, "n"] = cp_n
            for (k = 1; k <= cp_n; k++) { bs_st[bs_lv, "d", k] = cp_d[k]; bs_st[bs_lv, "s", k] = cp_s[k]; bs_st[bs_lv, "b", k] = cp_b[k] }
            bs_st[bs_lv, "w"] = cp_w; bs_st[bs_lv, "wq"] = cp_wq; bs_st[bs_lv, "cmd"] = cp_cmd
            bs_st[bs_lv, "ps"] = cp_ps; bs_st[bs_lv, "bt"] = cp_bt; bs_st[bs_lv, "lc"] = cp_lc
            bs_st[bs_lv, "cond"] = cp_cond; bs_st[bs_lv, "fn"] = cp_fn; bs_st[bs_lv, "hn"] = bal_hn
            for (k = 1; k <= bal_hn; k++) { bs_st[bs_lv, "hq", k] = bal_hq[k]; bs_st[bs_lv, "ht", k] = bal_ht[k] }
            v = ""; for (k in cp_sv) { v = v (v == "" ? "" : " ") k; bs_st[bs_lv, "v", k] = cp_sv[k] }
            bs_st[bs_lv, "vk"] = v; bs_st[bs_lv, "bc"] = bclosed
        }
        function bs_restore(   k, nv, vk) {
            cp_n = bs_st[bs_lv, "n"]
            for (k = 1; k <= cp_n; k++) { cp_d[k] = bs_st[bs_lv, "d", k]; cp_s[k] = bs_st[bs_lv, "s", k]; cp_b[k] = bs_st[bs_lv, "b", k] }
            cp_w = bs_st[bs_lv, "w"]; cp_wq = bs_st[bs_lv, "wq"]; cp_cmd = bs_st[bs_lv, "cmd"]
            cp_ps = bs_st[bs_lv, "ps"]; cp_bt = bs_st[bs_lv, "bt"]; cp_lc = bs_st[bs_lv, "lc"]
            cp_cond = bs_st[bs_lv, "cond"]; cp_fn = bs_st[bs_lv, "fn"]; bal_hn = bs_st[bs_lv, "hn"]
            for (k = 1; k <= bal_hn; k++) { bal_hq[k] = bs_st[bs_lv, "hq", k]; bal_ht[k] = bs_st[bs_lv, "ht", k] }
            split("", cp_sv); nv = split(bs_st[bs_lv, "vk"], vk, " ")
            for (k = 1; k <= nv; k++) cp_sv[vk[k]] = bs_st[bs_lv, "v", vk[k]]
            bclosed = bs_st[bs_lv, "bc"]
            bs_lv--
        }
        # bal_arith: whether t at j, a ((, is arithmetic, as zsh decides
        # it: bal_math finds the inner paren that closes it, and the outer
        # one follows at once, so ((cd x; y) ) is two subshells (#320).
        # Returns where the outer paren closes, else 0. zsh asks this only
        # after a $ or where a command starts. Elsewhere a (( opens a
        # pattern, where quotes count and a # starts no comment, and
        # ba_ispat is then 1. Where bal_cmdpos cannot tell, ba_open is
        # set, and an even reading takes the command position, an odd one
        # the pattern: the whole text is scanned once in each.
        # ba_memo keeps each answer, since a nested (( is asked about once
        # per level around it.
        function bal_arith(t, j,   e, k, p) {
            k = bal_key(t, j)
            if (!(k in ba_memo)) {
                e = bal_math(t, j + 2, ")")
                e = (e && substr(t, e + 1, 1) == ")" ? e + 1 : 0)
                p = (substr(t, j - 1, 1) == "$" ? "command" : bal_cmdpos(t, j))
                if (p == "open") {
                    ba_open = 1
                    if (reading % 2) p = "pattern"
                }
                ba_memo[k] = (p == "pattern" ? 0 : e); ba_pat[k] = (p == "pattern")
            }
            ba_ispat = ba_pat[k]
            return ba_memo[k]
        }
        # bal_cmdpos: what may start at j in t, read from the text before
        # it: "command", "pattern", or "open" where that text does not
        # settle it. An open paren and a word a command follows, such as
        # then, are looked behind.
        function bal_cmdpos(t, j,   x) {
            x = substr(t, 1, j - 1)
            for (;;) {
                sub(/[ \t]+$/, "", x)
                if (x == "" || x ~ /[$<>][(]$/) return "command"
                if (x ~ /\\.$/) return "open"
                if (x ~ /=[(]$/ || x ~ /(;;|;&|;[|]|[ \t\n]in)$/ || x ~ /;;[ \t\n]+$/) return "pattern"
                if (x ~ /[(]$/) { sub(/[(]$/, "", x); continue }
                if (x ~ /(^|[ \t\n;&|(])(then|do|else|elif|if|while|until|time|for|repeat[ \t]+[0-9]+|coproc|!|[{])$/) {
                    sub(/(then|do|else|elif|if|while|until|time|for|repeat[ \t]+[0-9]+|coproc|!|[{])$/, "", x); continue
                }
                if (x ~ /;$/) return "command"
                if (x ~ /(&&|[|][|])$/) return (x ~ /\[\[/ ? "open" : "command")
                if (x ~ /\n$/) return (x ~ /case|\[\[|=[(]/ ? "open" : "command")
                return "open"
            }
        }
        # bal_pat: t at j is the ( of a pattern: where its ) is, quotes
        # and backslashes respected, or past the end of t. No # in it
        # starts a comment.
        function bal_pat(t, j,   k) {
            k = bal_key(t, j)
            if (!(k in bp_memo)) bp_memo[k] = bal_patend(t, j)
            return bp_memo[k]
        }
        function bal_patend(t, j,   m, c, e, q, dep) {
            m = length(t); q = ""; dep = 0
            for (; j <= m; j++) {
                c = substr(t, j, 1)
                if (q == sq) { if (c == sq) q = ""; continue }
                if (c == "\\") { j++; continue }
                if (c == "$" && (q == "" || q == "\"") && (e = bal_dollar(t, j))) { j = e; continue }
                if (q != "") { if (c == (q == "ansi" ? sq : q)) q = ""; continue }
                if (c == "$" && substr(t, j + 1, 1) == sq) { j++; q = "ansi"; continue }
                if (c == "$" && substr(t, j + 1, 1) == "(") { j = bal_csub(t, j + 1); continue }
                if (c == "$" && substr(t, j + 1, 1) == "{") { j = bal_param(t, j + 1); continue }
                if (c == sq || c == "\"" || c == "`") { q = c; continue }
                if (c == "(") dep++
                else if (c == ")" && --dep == 0) return j
            }
            return m + 1
        }
        # bal_patrest: where the pattern whose ( is at j ends: at its ), or
        # one further when a # follows at once, which is part of the word.
        function bal_patrest(t, j,   e) {
            e = bal_pat(t, j)
            return e + (substr(t, e + 1, 1) == "#")
        }
        # bal_key: the key a memo keeps an answer about t at j under. Each
        # scan that looks ahead is asked again at every level around it, so
        # without a memo nested forms take exponential time.
        function bal_key(t, j) {
            if (!(t in ba_id)) ba_id[t] = ++ba_ids
            return reading SUBSEP ba_id[t] SUBSEP j
        }
        # bal_dollar: t at j is a $: where the arithmetic it opens,
        # $((...)) or $[...], ends, or 0 when it opens none. zsh gives a
        # quote no meaning in either (#334).
        function bal_dollar(t, j,   k) {
            if (substr(t, j + 1, 2) == "((") return bal_arith(t, j + 1)
            if (substr(t, j + 1, 1) != "[") return 0
            k = bal_key(t, j)
            if (!(k in bd_memo)) bd_memo[k] = bal_math(t, j + 2, "]")
            return bd_memo[k]
        }
        # bal_escaped: whether a backslash escapes the character of t at j.
        function bal_escaped(t, j,   k) {
            for (k = j - 1; k > 0 && substr(t, k, 1) == "\\"; k--) ;
            return (j - k) % 2 == 0
        }
        # bal_single: t at j is a ( that opens no arithmetic. When it opens
        # a pattern with a # where a comment could start, in its parens or
        # right after them, where the pattern ends, else 0 (#334). A (
        # inside a word does, unless it opens a substitution or an array.
        # Any other is judged by the text before it. That text can say that
        # a command starts there, but not that a pattern does, since it may
        # itself be a comment or a heredoc (# done;;), so one it does not
        # settle sets bp_open: readings 0 and 1 take the command
        # position, 2 and 3 the pattern (next_reading). So does one after a
        # backtick, which may open a substitution or close one. One after a
        # number range opens a pattern in a wide reading (#341).
        function bal_single(t, j,   e, p, pv, x) {
            pv = substr(t, j - 1, 1)
            if ((j > 1 && index("$<>", pv) && !bal_escaped(t, j - 1) && !(bal_key(t, j - 1) in rg_end)) || substr(t, j + 1, 1) == ")" || !index(t, "#")) return 0
            e = bal_patrest(t, j)
            if (substr(t, j, e - j + 1) !~ /[ \t\n;&|()<>]#/) return 0
            x = substr(t, 1, j - 1)
            if (pv == "=") {
                sub(/[^ \t\n;&|()`]*$/, "", x); p = length(x) + 1
                x = substr(t, p, j - p)
                if (x == "=") return 0
                p = (x ~ /^[A-Za-z_][A-Za-z0-9_]*([[].*[]])?[+]?=$/ && bal_cmdpos(t, p) == "command" ? "command" : "open")
            } else if (pv == "{" && substr(t, j - 2, 1) != "$") p = "open"
            else if (j > 1 && !index(" \t\n;&|()`", pv)) p = "pattern"
            else {
                sub(/[ \t]+$/, "", x)
                if (pv == "`") p = "open"
                else if (x ~ /([^&]&|[(][)])$/ || (x ~ /[^|][|]$/ && x !~ /case|\[\[/)) p = "command"
                else p = (bal_cmdpos(t, j) == "command" ? "command" : "open")
            }
            if (p == "open") {
                bp_open = 1
                if (reading % 4 >= 2) p = "pattern"
            }
            return (p == "pattern" ? e : 0)
        }
        # next_reading: the next reading of the text to scan, or -1. A ((
        # and a single ( before a # are judged apart (#334), since one may
        # open a command where the other opens a pattern: 1 and 3 only when
        # a (( was open, 2 and 3 only when a single ( was. 4 to 7 are 0 to 3
        # again, wide, only when a narrow one met a shape of #341, or, when
        # only is set, the ones it names and no others. A reading may find
        # one that those before it did not.
        function next_reading(   r) {
            for (r = 0; r < 8; r++)
                if (!(r in was_read) && (r % 2 == 0 || ba_open) && (r % 4 < 2 || bp_open) && (only == "" ? r < 4 || wide_open : (r >= 4) == (only == "wide"))) { was_read[r] = 1; return r }
            return -1
        }
        # bal_casepat: t at j is a ( where a case pattern starts. zsh ends
        # the pattern at the ) of that ( unless a ), a | or more of the word
        # follows it (#334). Then where that ) is, a group inside the
        # pattern, else 0: the ( only opens the pattern.
        function bal_casepat(t, j,   e, k, c) {
            e = bal_pat(t, j); k = e + 1
            while (index(" \t", c = substr(t, k, 1)) && c != "" || substr(t, k, 2) == "\\\n") k += (c == "\\" ? 2 : 1)
            if (c == "") return 0
            if (c == ")" || (c == "|" && substr(t, k + 1, 1) != "|")) return e
            if (k > e + 1 || index("\n;&|", c)) return 0
            if (c == "<" || c == ">") return (substr(t, k, 40) ~ /^<[0-9]*-[0-9]*>/ ? e : 0)
            return e
        }
        # bal_math: t at j is inside arithmetic: where end, unnested, closes
        # it, else 0, as the lexer of zsh reads it (dquote_parse, 5.9). Every
        # paren and square bracket counts, in quotes or backticks too
        # (#326); quotes, # and << have no meaning. A backslash escapes $,
        # a backtick, another one, a newline and end, so \( still counts,
        # and in $[...] parens and brackets too. A ${...} is read to its },
        # and in it parens and brackets do not count, while double quotes,
        # read with end a double quote, do nest. A $(...) is a command,
        # stepped over whole, so a ) ending a case pattern in it closes
        # nothing.
        function bal_math(t, j, end,   m, c, e, nx, paren, sqr, param, tick) {
            m = length(t); paren = 0; sqr = 0; param = 0; tick = 0
            for (; j <= m; j++) {
                c = substr(t, j, 1)
                if (c == end && !param && !tick && (end == "\"" || (!paren && !sqr))) return j
                if (c == "\\") {
                    c = substr(t, ++j, 1)
                    if (index("$\\`\n" end, c) || (c == "}" && param && !tick) || (end == "]" && index("[](){}", c))) continue
                }
                if (c == "`") { tick = !tick; continue }
                if (c == "$" && !tick) {
                    nx = substr(t, j + 1, 1)
                    if (nx == "(") j = (substr(t, j + 2, 1) == "(" && (e = bal_arith(t, j + 1))) ? e : bal_csub(t, j + 1)
                    else if (nx == "[") { if (!(j = bal_math(t, j + 2, "]"))) return 0 }
                    else if (nx == "{") { param++; j++ }
                    else if (nx == "$") j++
                    continue
                }
                if (param) {
                    if (tick) continue
                    if (c == "}") param--
                    else if (c == "\"" && !(j = bal_math(t, j + 1, "\""))) return 0
                    continue
                }
                if (end == "\"") continue
                if (c == "(") paren++
                else if (c == "[") sqr++
                else if (c == ")" && --paren < 0) return 0
                else if (c == "]" && --sqr < 0) return 0
            }
            return 0
        }
        # balanced: the text of t from j, an opening paren, to its closing
        # one, quotes and backslashes respected; bend is where it ended and
        # bclosed whether it closed. A paren that opens or ends a case
        # pattern does not count, nor one bal_step steps over. A (( inside
        # that follows $ or stands where a command starts is stepped over
        # whole when bal_arith reads it as arithmetic, and read as two
        # parens otherwise. $[...] is stepped over whole too, and so is a
        # group in parens that starts a case pattern and does not end it
        # (bal_casepat). In an ANSI-C quote, opened by a $ and a single
        # quote, a backslash escapes the next character, as the ansi state
        # in lex reads it (#319).
        function balanced(t, j,   b, depth, bq, c, m, k, pat) {
            m = length(t); b = ""; depth = 0; pat = 0; ba_ispat = 0; bq = ""; bclosed = 0; case_reset()
            for (; j <= m; j++) {
                c = substr(t, j, 1); b = b c
                if (bq == sq) { if (c == sq) bq = ""; continue }
                if (bq == "ansi") {
                    if (c == "\\" && j < m) { j++; b = b substr(t, j, 1) }
                    else if (c == sq) bq = ""
                    continue
                }
                if (c == "\\" && j < m) {
                    j++; b = b substr(t, j, 1)
                    if (bq == "" && substr(t, j, 1) != "\n") cp_wq = 1
                    continue
                }
                if (bq == "\"") {
                    if (c == "\"") bq = ""
                    else if (c == "$" && ((k = bal_dollar(t, j)) || (k = bal_dqsub(t, j)) || (k = bal_qparam(t, j)))) { b = b substr(t, j + 1, k - j); j = k }
                    continue
                }
                if (c == "$" && substr(t, j + 1, 1) == sq) { j++; b = b sq; bq = "ansi"; cp_wq = 1; continue }
                if (c == sq || c == "\"") { bq = c; cp_wq = 1; continue }
                if (c == "$" && !cp_bt && substr(t, j + 1, 1) == "[" && (k = bal_dollar(t, j))) { cp_w = cp_w "$[]"; b = b substr(t, j + 1, k - j); j = k; continue }
                # A substitution in a pattern has comments of its own.
                if (c == "$" && j <= pat && !cp_bt && substr(t, j + 1, 1) == "(" && !bal_dollar(t, j)) { k = bal_csub(t, j + 1); cp_w = cp_w "$()"; b = b substr(t, j + 1, k - j); j = k; continue }
                if (!(c == "#" && j <= pat) && (k = bal_step(t, j, depth))) { b = b substr(t, j + 1, k - j); j = k; continue }
                if (depth && c == "(" && substr(t, j + 1, 1) == "(" && index("$ \t\n;&|(", substr(t, j - 1, 1)) && (k = bal_arith(t, j))) {
                    # A command starts after a ((...)) that is one (#334).
                    cp_w = cp_w "(())"
                    if (substr(t, j - 1, 1) != "$") { case_word(depth); cp_cmd = 1 }
                    b = b substr(t, j + 1, k - j); j = k; continue
                }
                if (depth && c == "(" && j > pat) {
                    if (ba_ispat) pat = bal_patrest(t, j)
                    else if (k = bal_single(t, j)) pat = k
                }
                ba_ispat = 0
                # The { of a case ends as a word at the paren of its first
                # pattern (#341).
                if (depth && c == "(" && cp_w == "{" && !cp_wq && cp_n && cp_d[cp_n] == depth && cp_s[cp_n] == "in") case_word(depth)
                if (depth && c == "(" && cp_ps && cp_w == "" && !cp_wq && cp_n && cp_d[cp_n] == depth && cp_s[cp_n] == "pat" && (k = bal_casepat(t, j))) {
                    cp_w = "()"; b = b substr(t, j + 1, k - j); j = k; continue
                }
                if (depth && case_char(c, substr(t, j + 1, 1), depth)) continue
                if (c == "(") depth++
                else if (c == ")" && --depth == 0) { bclosed = 1; break }
            }
            bend = (j > m ? m : j)
            return b
        }
        # bal_qparam: t at j is the $ of a ${ in double quotes: where it ends
        # when it holds a double quote, which nests there and does not end
        # the quotes around it (#341), else 0.
        function bal_qparam(t, j,   m, c, k, e, dep, tick) {
            if (substr(t, j + 1, 1) != "{") return 0
            m = length(t); dep = 1; tick = 0
            for (k = j + 2; k <= m; k++) {
                c = substr(t, k, 1)
                if (c == "\\") { k++; continue }
                if (c == "`") { tick = !tick; continue }
                if (tick) continue
                if (c == "$" && ((e = bal_dollar(t, k)) || (substr(t, k + 1, 1) == "(" && (e = bal_csub(t, k + 1))))) { k = e; continue }
                if (c == "$" && substr(t, k + 1, 1) == "{") { dep++; k++; continue }
                if (c == "}" && --dep == 0) break
                if (c == "\"" && !(k = bal_math(t, k + 1, "\""))) return 0
            }
            return (k <= m && index(substr(t, j, k - j + 1), "\"") && take_wide() ? k : 0)
        }
        # bal_dqsub: t at j is the $ of a $( in double quotes, in a paren
        # scan: where it ends when it holds a double quote, which the scan
        # would else take for the end of the quotes around it (#341).
        function bal_dqsub(t, j,   k) {
            if (substr(t, j + 1, 1) != "(") return 0
            k = bal_csub(t, j + 1)
            return (index(substr(t, j, k - j + 1), "\"") && take_wide() ? k : 0)
        }
        # bal_csub: t at j is the ( of a $(: where its ) is, read as a
        # paren scan reads it.
        function bal_csub(t, j,   k) {
            k = bal_key(t, j)
            if (!(k in bc_memo)) { bs_save(); balanced(t, j); bc_memo[k] = bend; bs_restore() }
            return bc_memo[k]
        }
        # arith: whether t at j, a "((" or the $ of a "$[", is arithmetic; atext is its text
        # and aend where it ended, both set after bodysubs, which calls
        # arith again for arithmetic nested in it. Each substitution in the
        # text is lexed as a command (#327): a quote does not stop one
        # there, and a backslash does, as in a heredoc body.
        function arith(t, j, d,   b, e) {
            if (!(e = (substr(t, j, 1) == "$" ? bal_dollar(t, j) : bal_arith(t, j)))) return 0
            b = substr(t, j, e - j + 1)
            bodysubs(b, d)
            atext = b; aend = e
            return 1
        }
        # subst: t at j is "$(": lex a command substitution, or take
        # arithmetic as text, its substitutions lexed. Returns where it
        # ended; sets sarith, after sublexbal, since a substitution in the
        # body calls subst again.
        function subst(t, j, d,   e) {
            if (substr(t, j + 2, 1) == "(" && arith(t, j + 1, d)) { sarith = 1; return aend }
            e = sublexbal(t, j + 1, d)
            sarith = 0
            return e
        }
        # sublexbal: t at j is the ( of a substitution: lex its body and
        # return where the substitution ended. The end is kept before
        # sublex, because a substitution in the body calls balanced again,
        # which moves bend to a position inside the body (#317).
        function sublexbal(t, j, d,   b, e) {
            b = balanced(t, j); e = bend
            sublex(substr(b, 2, length(b) - (bclosed ? 2 : 1)), d + 1)
            return e
        }
        # btick: t at j is a backtick: lex up to the next unescaped one.
        function btick(t, j, d,   k, m, b, c) {
            m = length(t); b = ""
            for (k = j + 1; k <= m; k++) {
                c = substr(t, k, 1)
                if (c == "\\" && k < m) { k++; c = substr(t, k, 1); b = b (c == "`" || c == "\\" || c == "$" ? "" : "\\") c; continue }
                if (c == "`") break
                b = b c
            }
            if (k > m) { fallback = 1; k = m }
            sublex(b, d + 1)
            return k
        }
        # bodysubs: the substitutions in an unquoted heredoc body or in
        # arithmetic.
        function bodysubs(b, d,   j, m, c) {
            m = length(b)
            for (j = 1; j <= m; j++) {
                c = substr(b, j, 1)
                if (c == "\\") { j++; continue }
                if (c == "$" && substr(b, j + 1, 1) == "(") { j = subst(b, j, d); continue }
                if (c == "`") j = btick(b, j, d)
            }
        }
        function lex(t, d,   i, n, c, q, x, dl, quo, dash, h, line, body, k, pat, dbl, brc, rend) {
            # brc is where the ${...} around i ends, and rend where the last
            # number range did.
            n = length(t); q = ""; nh[d] = 0; pat = 0; brc = 0; rend = 0
            for (i = 1; i <= n; i++) {
                c = substr(t, i, 1)
                if (q == sq) { if (c == sq) q = ""; else w = w (c == "\n" ? nl : c); continue }
                if (q == "ansi") {
                    if (c == "\\" && i < n) { i++; w = w substr(t, i, 1); continue }
                    if (c == sq) q = ""; else w = w (c == "\n" ? nl : c)
                    continue
                }
                if (q == "\"") {
                    if (c == "\\" && i < n && index("\"\\$`\n", substr(t, i + 1, 1))) { i++; c = substr(t, i, 1); if (c != "\n") w = w c; continue }
                    if (c == "\"") { q = ""; continue }
                    if (c == "$") {
                        x = substr(t, i + 1, 1)
                        if (x == "(") {
                            i = subst(t, i, d)
                            if (sarith) { x = "$" atext; gsub("\n", nl, x); w = w x } else w = w mk
                            continue
                        }
                        if (x == "[" && arith(t, i, d)) { x = atext; gsub("\n", nl, x); w = w x; i = aend; continue }
                        if (k = bal_qparam(t, i)) { x = substr(t, i, k - i + 1); bodysubs(x, d); gsub("\n", nl, x); w = w x; i = k; continue }
                    }
                    if (c == "`") { i = btick(t, i, d); w = w mk; continue }
                    w = w (c == "\n" ? nl : c); continue
                }
                if (c == "\\") {
                    if (i < n) { i++; c = substr(t, i, 1); if (c != "\n") { w = w c; inw = 1; wq = 1 } }
                    continue
                }
                if (c == sq || c == "\"") { q = c; inw = 1; wq = 1; continue }
                if (c == "$") {
                    x = substr(t, i + 1, 1); wq = 1
                    if (x == sq) { q = "ansi"; inw = 1; i++; continue }
                    if (x == "{" && i > brc) brc = bal_param(t, i + 1)
                    if (x == "(") {
                        i = subst(t, i, d)
                        if (sarith) { x = "$" atext; gsub("\n", nl, x); w = w x } else w = w mk
                        inw = 1; continue
                    }
                    if (x == "[" && arith(t, i, d)) { x = atext; gsub("\n", nl, x); w = w x; inw = 1; i = aend; continue }
                }
                if (c == "(") {
                    # Arithmetic in place of a command is one whole: zsh
                    # needs no separator after it (#334).
                    dbl = (!inw && substr(t, i + 1, 1) == "(")
                    if (dbl && arith(t, i, d)) {
                        x = atext; gsub("\n", nl, x); w = w x; inw = 1; i = aend; ends(); continue
                    }
                    if (i > pat) {
                        if (dbl && ba_ispat) pat = bal_patrest(t, i)
                        else if (k = bal_single(t, i)) pat = k
                    }
                }
                if (c == "`") { i = btick(t, i, d); w = w mk; inw = 1; continue }
                if (c == "<" && (k = bal_range(t, i))) { w = w substr(t, i, k - i + 1); inw = 1; i = rend = k; continue }
                # A process substitution, >(...) or <(...).
                if (c == "(" && w ~ /[<>]$/ && i - 1 != rend && !bal_escaped(t, i - 1)) {
                    i = sublexbal(t, i, d); w = w mk; continue
                }
                if (i <= brc && index(" \t\n#;&|()<>", c) && take_wide()) { w = w (c == "\n" ? nl : c); inw = 1; wq = 1; continue }
                if (c == "#" && !inw && i > pat) { while (i < n && substr(t, i + 1, 1) != "\n") i++; continue }
                if (c == " " || c == "\t") { endw(); continue }
                # A redirection right after a } or a ]] ends that word.
                if ((c == "<" || c == ">") && !wq && (w == "}" || (w == "]]" && cw_cond))) endw()
                if ((c == "<" || c == ">") && !wq && w ~ /^[0-9]?$/) wr = 1
                if (c == "<" && substr(t, i + 1, 2) == "<<") { endw(); w = "<<<"; inw = 1; wr = 1; endw(); i += 2; continue }
                if (c == "<" && substr(t, i + 1, 1) == "<") {
                    # A heredoc: its delimiter, and whether any of it was
                    # quoted, which makes the body pure data.
                    if (w ~ /^[0-9]+$/) { w = ""; inw = 0 }
                    endw(); i++; dash = 0
                    if (substr(t, i + 1, 1) == "-") { i++; dash = 1 }
                    while (i < n && index(" \t", substr(t, i + 1, 1))) i++
                    dl = ""; quo = 0
                    while (i < n) {
                        x = substr(t, i + 1, 1)
                        if (index(" \t\n;&|()<>", x)) break
                        i++
                        if (x == sq || x == "\"") {
                            quo = 1
                            while (i < n && substr(t, i + 1, 1) != x) { i++; dl = dl substr(t, i, 1) }
                            if (i >= n) fallback = 1
                            i++; continue
                        }
                        if (x == "\\") { quo = 1; if (i < n) { i++; dl = dl substr(t, i, 1) }; continue }
                        dl = dl x
                    }
                    if (dl == "") fallback = 1
                    k = ++nh[d]; hq[d, k] = dl; hdash[d, k] = dash; hquo[d, k] = quo
                    continue
                }
                if (c == "&") {
                    if (substr(t, i + 1, 1) == "&") { ends(); i++; continue }
                    if (substr(t, i + 1, 1) == ">") { if (w == "") wr = 1; w = w "&>"; i++; inw = 1; continue }
                    if (w ~ /[<>]$/ && i - 1 != rend) { w = w c; continue }
                    ends(); nofollow = 1; continue
                }
                if (c == "|") {
                    if (substr(t, i + 1, 1) == "|") { ends(); i++; continue }
                    if (w ~ />$/ && i - 1 != rend) { w = w c; continue }
                    ends(); nofollow = 1; continue
                }
                if (c == ";") { ends(); continue }
                if (c == "(" || c == ")") { ends(); nofollow = 1; continue }
                if (c == "\n") {
                    ends()
                    for (h = 1; h <= nh[d]; h++) {
                        body = ""
                        while (i < n) {
                            k = index(substr(t, i + 1), "\n")
                            line = k ? substr(t, i + 1, k - 1) : substr(t, i + 1)
                            i = k ? i + k : n
                            if (hdash[d, h]) sub(/^\t+/, "", line)
                            if (line == hq[d, h]) break
                            body = body line "\n"
                        }
                        if (!hquo[d, h]) bodysubs(body, d)
                    }
                    nh[d] = 0
                    continue
                }
                w = w c; inw = 1
                if (i <= brc) wq = 1
            }
            if (q != "") fallback = 1
            ends()
        }
        # read_text: s as commands in out, in the current reading
        # (next_reading). added: the lines of b that a does not hold.
        function read_text() {
            out = ""; w = ""; inw = 0; wq = 0; seg = ""; nseg = 0; cuts = ""; cw_cond = 0; cw_cmd = 1; cw_red = 0; wr = 0; fallback = 0
            lex(s, 0)
        }
        function added(a, b,   k, n, ln, r, seen) {
            n = split(a, ln, "\n"); for (k = 1; k <= n; k++) seen[ln[k]] = 1
            n = split(b, ln, "\n"); r = ""
            for (k = 1; k <= n; k++) if (!(ln[k] in seen)) r = r ln[k] "\n"
            return r
        }
        { s = s (NR > 1 ? "\n" : "") $0 }
        END {
            sq = sprintf("%c", 39); nl = sprintf("%c", 31); rs = sprintf("%c", 30); mk = sprintf("%c", 29)
            # Every reading, each command once. One that leaves a quote
            # open is no reading zsh could run, so the others stand. When
            # 0 and 1 both do, though, the pattern in 2 or 3 may hold the
            # quote only because it reads a comment as text, so the split
            # is used too, with what the others found after it (#334). A
            # wide reading does not stand in for 0 and 1 there either.
            ok = 0; all = ""
            while ((reading = next_reading()) >= 0) {
                read_text()
                if (!fallback) { all = all (all == "" ? out : added(all, out)); if (reading < 2) ok = 1 }
            }
            if (!ok) printf "fallback\n%s", all
            else printf "%s\n%s", (nofollow ? "nofollow" : "follow"), all
        }')
    case "$_cs_out" in
    fallback*) _cs_out=${_cs_out#fallback} ;;
    *) printf '%s\n' "$_cs_out"; return 0 ;;
    esac
    case "$(printf '%s' "$1" | sed -E 's/&&|\|\|//g')" in
    *[\(\)\|\&\`]*) echo nofollow ;;
    *) echo follow ;;
    esac
    printf '%s\n' "$1" | sed -E 's/(&&|\|\||[;&|()`])/\n/g' | tr -d "\"'\\\\" |
        awk -v rs="$classify_rs" '
            # The words from f on, then those from each } or ]] on (#341).
            function put(f,   k, o) { o = $f; for (k = f + 1; k <= NF; k++) o = o rs $k; print o }
            NF { put(1); for (j = 2; j < NF; j++) if ($j == "}" || $j == "]]") put(j) }'
    [ -z "$_cs_out" ] || printf '%s\n' "${_cs_out#?}"
}

# each_command <fn> <command>: runs fn on the words of each simple command
# the shell would run from the command (command_segments), in order,
# printing what each run prints, so a command named only in a heredoc's
# body or a quoted argument is not read as one (#104). The one walker of
# command_segments' lines, for the hook and actions.sh (#292).
# each_segment <fn> <segments> does the same over output command_segments
# already printed, for a caller that reads its follow line too. fn runs in
# this shell, with the caller's IFS, under set -f, and each_command_line
# holding the line as printed (its words joined by $classify_rs, an empty last word
# kept). fn returns to go on to the next command; a caller that must stop
# early sets a flag fn checks. Its globals hold one walk at a time, so fn
# walks again only in a subshell. The walk ends with set +f, whatever the
# caller had.
each_command() {
    each_segment "$1" "$(command_segments "$2")"
}
each_segment() {
    _ec_fn=$1
    _ec=$2
    case "$_ec" in
        *"$classify_nl"*) _ec=${_ec#*"$classify_nl"} ;;
        *) return 0 ;;
    esac
    _ec_ifs=$IFS
    IFS=$classify_nl
    set -f
    for each_command_line in $_ec; do
        IFS=$classify_rs
        # shellcheck disable=SC2086
        set -- $each_command_line
        IFS=$_ec_ifs
        "$_ec_fn" "$@"
    done
    set +f
    IFS=$_ec_ifs
}
classify_nl='
'

# segment_text <segment>: one of command_segments' lines as one line of
# text, its words joined by spaces, a word holding anything but plain word
# characters in single quotes, a newline or tab inside a word shown as a
# space and a substitution as $(...), so the hook's --list and actions.sh
# print a part the same way (#191), and a quoted `;` reads as quoted.
segment_text() {
    printf '%s' "$1" | tr '\036\037\t' '\n  ' | awk -v mk="$classify_sub" '
        {
            w = $0
            if (w == "" || (w != mk && w ~ /[^A-Za-z0-9_.\/:=@%+,-]/)) {
                gsub(/\047/, "\047\\\047\047", w)
                w = "\047" w "\047"
            }
            out = out (NR > 1 ? " " : "") w
        }
        END { gsub(mk, "$(...)", out); printf "%s", out }'
}

# gh_words <args after "gh">: sets gh_sub and gh_act to the subcommand and
# its action, passing over a repo flag (-R <repo>, -R=<repo>, -R<repo>,
# --repo <repo>, --repo=<repo>) wherever gh takes one: before the
# subcommand, between it and its action, or after the action (#119).
# gh_pre is the count of words before the subcommand. actions.sh reads gh
# commands with it too.
gh_words() {
    gh_sub="" gh_act="" gh_pre=0
    while [ $# -gt 0 ] && [ -z "$gh_act" ]; do
        case "$1" in
        -R | --repo)
            [ -n "$gh_sub" ] || gh_pre=$((gh_pre + ($# >= 2 ? 2 : 1)))
            if [ $# -ge 2 ]; then shift 2; else shift; fi
            continue
            ;;
        --repo=* | -R?*) [ -n "$gh_sub" ] || gh_pre=$((gh_pre + 1)); shift; continue ;;
        esac
        if [ -z "$gh_sub" ]; then gh_sub=$1; else gh_act=$1; fi
        shift
    done
}

# classify_api_word <word>: succeeds when the word names an endpoint a gh
# api write is refused on: the targets classify_gh's api case reads, or
# graphql. A redirect word that does is counted as an endpoint (#227).
classify_api_word() {
    case "$1" in
    *pulls* | *issues* | *merges* | *contents* | */git/* | *graphql*) return 0 ;;
    esac
    return 1
}

classify_gh() {
    gh_words "$@"
    case "$gh_sub/$gh_act" in
    pr/create | pr/new) matched="gh pr create" ;;
    pr/merge) matched="gh pr merge" ;;
    issue/close) matched="gh issue close" ;;
    issue/comment)
        # The comment grant posts a new comment only (#113). Editing or
        # deleting the last one is named apart, so no grant covers it. Any
        # word that is the flag counts, even one gh would read as a body;
        # the first one found names the form, and both are refused. Every
        # word is looked at, the ones before the action included, since a
        # repo flag may stand between the subcommand and its action.
        matched="gh issue comment"
        for _carg in "$@"; do
            case "$_carg" in
            --edit-last | --edit-last=*) matched="gh issue comment (edit)"; break ;;
            --delete-last | --delete-last=*) matched="gh issue comment (delete)"; break ;;
            esac
        done
        ;;
    issue/create | issue/new)
        # A create's link flags are named apart (#218): --blocked-by or
        # --blocking as a blocked-by link, which no grant covers, and
        # --parent as a sub-issue link, which needs issue-create and
        # sub-issue together. Any word that is the flag counts, even one gh
        # would read as another flag's value; every other word is ignored.
        _cparent="" _cblocked=""
        for _carg in "$@"; do
            case "$_carg" in
            --blocked-by | --blocked-by=* | --blocking | --blocking=*) _cblocked=yes ;;
            --parent | --parent=*) _cparent=yes ;;
            esac
        done
        if [ -n "$_cblocked" ]; then
            matched="gh issue create (blocked-by link)"
        elif [ -n "$_cparent" ]; then
            matched="gh issue create (sub-issue link)"
        else
            matched="gh issue create"
        fi
        ;;
    issue/delete | issue/transfer | issue/reopen | issue/pin | issue/unpin | issue/lock | issue/unlock | issue/develop)
        # Writes no grant covers (#218). A help flag prints help and runs
        # nothing when no other flag stands beside it (beside one it may be
        # that flag's value: `reopen 23 -c --help`), and develop's --list
        # or -l is a read on the same terms.
        _chelp="" _clist="" _cother=""
        for _carg in "$@"; do
            case "$_carg" in
            -R | --repo | --repo=* | -R?*) ;;
            --help | -h) _chelp=yes ;;
            --list | -l) _clist=yes ;;
            -*) _cother=yes ;;
            esac
        done
        [ "$gh_act" = develop ] || { [ -z "$_clist" ] || _cother=yes; }
        if [ -z "$_cother" ] && { [ -n "$_chelp" ] || [ -n "$_clist" ]; }; then
            :
        else
            matched="gh issue $gh_act"
        fi
        ;;
    issue/edit)
        # Every field a gh issue edit sets is named, by the families of its
        # flags: label (--add-label, --remove-label) for the label grant
        # (#184), link (--parent, --add-sub-issue) for the sub-issue grant,
        # unlink (--remove-parent, --remove-sub-issue), and other, any other
        # flag (#202). Every word is looked at, the ones before the action
        # included; a repo flag is passed over, and words that are not flags
        # (issue numbers, label values) are ignored, so a flag value that
        # starts with - counts as other and refuses. A help flag alone
        # prints help and sets nothing; beside a field it may be that
        # field's value, so it counts as other there. An edit with no field
        # flag is left unmatched.
        _clabel="" _clink="" _cunlink="" _cother="" _chelp=""
        for _carg in "$@"; do
            case "$_carg" in
            --add-label | --remove-label | --add-label=* | --remove-label=*) _clabel=yes ;;
            --parent | --add-sub-issue | --parent=* | --add-sub-issue=*) _clink=yes ;;
            --remove-parent | --remove-sub-issue | --remove-parent=* | --remove-sub-issue=*) _cunlink=yes ;;
            -R | --repo | --repo=* | -R?*) ;;
            --help | -h) _chelp=yes ;;
            -*) _cother=yes ;;
            esac
        done
        # Each family set adds one "yes", so "$_cfams" = yes means exactly
        # one family is present.
        _cfams=$_clabel$_clink$_cunlink$_cother
        [ -z "$_chelp" ] || [ -z "$_cfams" ] || { _cother=yes; _cfams=${_cfams}yes; }
        if [ -n "$_clabel" ] && [ "$_cfams" = yes ]; then
            matched="gh issue edit (label)"
        elif [ -n "$_clabel" ]; then
            matched="gh issue edit (label and other fields)"
        elif [ -n "$_clink" ] && [ "$_cfams" = yes ]; then
            matched="gh issue edit (sub-issue link)"
        elif [ -n "$_cunlink" ] && [ "$_cfams" = yes ]; then
            matched="gh issue edit (sub-issue unlink)"
        elif [ -n "$_cfams" ]; then
            matched="gh issue edit (other fields)"
        fi
        ;;
    api/*)
        # A write through the REST or GraphQL API reaches the same
        # actions: a POST, PUT, PATCH or DELETE on pulls, issues, merges,
        # contents or the git data API, or a GraphQL mutation. gh sends POST
        # by default once a field or input is given. A POST to an issue's
        # comments, or to a repo's issues, is named as the issue comment or
        # new issue it makes, so the grant for that action covers it (#110),
        # and so are a POST to an issue's sub_issues (linking a child) and a
        # PATCH to its sub_issues/priority (a reorder), for the sub-issue
        # grant (#162): only when that path, matched whole, is the one word
        # not taken by a method, field or output flag (--jq, -q, --template,
        # -t, --cache) or a redirect (#227). Any other word -- a second
        # path, a header's value (-H, --header), a --hostname or a
        # --preview -- leaves it a plain gh api write, never granted, as is a
        # PATCH or DELETE of a comment (#113) or of a sub-issue. A GraphQL
        # mutation is never granted either, addComment,
        # createIssue and addSubIssue included; ADR 0005 says why. The words
        # after `api` are the request.
        shift $((gh_pre + 1))
        _cmethod="" _cfields="" _ctarget="" _cgraphql="" _cissue="" _cwords=0 _cdashdash=""
        while [ $# -gt 0 ]; do
            # After --, gh reads every word as an argument, flags included,
            # so none is passed over as a flag: the prefix matches no flag.
            case "${_cdashdash:+end:}$1" in
            --) _cdashdash=yes; shift; continue ;;
            -X | --method) _cmethod=${2:-}; if [ $# -ge 2 ]; then shift 2; else shift; fi; continue ;;
            -X* ) _cmethod=${1#-X}; shift; continue ;;
            --method=*) _cmethod=${1#--method=}; shift; continue ;;
            -f | -F | --field | --raw-field | --input) _cfields=yes; if [ $# -ge 2 ]; then shift 2; else shift; fi; continue ;;
            -f* | -F* | --field=* | --raw-field=* | --input=*) _cfields=yes; shift; continue ;;
            # Output flags shape only what gh prints, so their values are
            # no endpoint words (#227).
            -q | --jq | -t | --template | --cache) if [ $# -ge 2 ]; then shift 2; else shift; fi; continue ;;
            -q?* | --jq=* | -t?* | --template=* | --cache=*) shift; continue ;;
            # A header, another host or a preview is never granted: its
            # value counts as an endpoint word, joined or not. A separate
            # value is taken here, so a quoted '>' given as one is not read
            # as a redirect below that would pass over the next word.
            -H | --header | --hostname | -p | --preview) _cwords=$((_cwords + 1)); if [ $# -ge 2 ]; then shift 2; else shift; fi; continue ;;
            -H?* | --header=* | --hostname=*) _cwords=$((_cwords + 1)); shift; continue ;;
            -*) shift; continue ;;
            esac
            # A redirect the scan hands on as a word (>/dev/null, 2>&1,
            # <file, or a bare > and its target) is no endpoint word either
            # (#227), unless its text names an API target: quotes are gone
            # by here, so a quoted '>' that gh would read as its endpoint
            # still counts, and the form stays refused. So does a redirect
            # to a file whose name holds one (>issues.json), and one from an
            # fd above 9: both refuse, as before.
            case "$1" in
            '>' | '>>' | '>|' | [0-9]'>' | [0-9]'>>' | [0-9]'>|' | '&>' | '&>>' | '<' | [0-9]'<' | '<>')
                if ! classify_api_word "${2:-}"; then
                    if [ $# -ge 2 ]; then shift 2; else shift; fi
                    continue
                fi
                ;;
            '>'* | [0-9]'>'* | '&>'* | '<'* | [0-9]'<'*)
                classify_api_word "$1" || { shift; continue; }
                ;;
            esac
            _cwords=$((_cwords + 1))
            case "$1" in
            graphql) _cgraphql=yes ;;
            *pulls* | *issues* | *merges* | *contents* | */git/*)
                # Keep in step with classify_api_word below.
                _ctarget=yes
                # Owner and repo are GitHub's name characters, or gh's
                # {owner} and {repo}: a ? or # there would hide another
                # endpoint behind a granted form, and a . or .. segment could
                # step out of it.
                if printf '%s\n' "$1" | grep -Eq '(^|/)\.\.?(/|$)'; then
                    :
                elif printf '%s\n' "$1" | grep -Eqx '/?repos/[A-Za-z0-9._{}-]+/[A-Za-z0-9._{}-]+/issues/[0-9]+/comments/?'; then
                    _cissue=comment
                elif printf '%s\n' "$1" | grep -Eqx '/?repos/[A-Za-z0-9._{}-]+/[A-Za-z0-9._{}-]+/issues/?'; then
                    _cissue=create
                elif printf '%s\n' "$1" | grep -Eqx '/?repos/[A-Za-z0-9._{}-]+/[A-Za-z0-9._{}-]+/issues/[0-9]+/sub_issues/?'; then
                    _cissue=sub-link
                elif printf '%s\n' "$1" | grep -Eqx '/?repos/[A-Za-z0-9._{}-]+/[A-Za-z0-9._{}-]+/issues/[0-9]+/sub_issues/priority/?'; then
                    _cissue=sub-reorder
                fi
                ;;
            esac
            shift
        done
        [ "$_cwords" -eq 1 ] || _cissue=""
        _cmethod=$(printf '%s' "$_cmethod" | tr '[:lower:]' '[:upper:]')
        [ -n "$_cmethod" ] || { [ -n "$_cfields" ] && _cmethod=POST; } || _cmethod=GET
        if [ -n "$_cgraphql" ]; then
            case "${classify_text:-}" in *mutation*) matched="gh api graphql mutation" ;; esac
        elif [ -n "$_ctarget" ] && [ "$_cmethod" = POST ] && { [ "$_cissue" = comment ] || [ "$_cissue" = create ]; }; then
            matched="gh api POST (issue $_cissue)"
        elif [ -n "$_ctarget" ] && [ "$_cmethod" = POST ] && [ "$_cissue" = sub-link ]; then
            matched="gh api POST (sub-issue link)"
        elif [ -n "$_ctarget" ] && [ "$_cmethod" = PATCH ] && [ "$_cissue" = sub-reorder ]; then
            matched="gh api PATCH (sub-issue reorder)"
        elif [ -n "$_ctarget" ] && [ "$_cmethod" != GET ]; then
            matched="gh api $_cmethod"
        fi
        ;;
    esac
}

# classify_worker_refusal <matched> [<where>]: the reason the hook and the
# wrappers give a background worker for any shared action (#278,
# docs/adr/0009). <where> follows the issue number, as the wrappers'
# ", from a script or otherwise".
classify_worker_refusal() {
    printf '%s\n' "A background session cannot run '$1' (#278)${2-}: a supervised worker commits only, whatever docs/agents/supervision.md grants (docs/adr/0009). Commit your work and end your turn; /supervise lists it for the maintainer's review when the loop ends, and pushes, closes and posts what the maintainer approves."
}

# The action a grant names for a matched form, or nothing for a form no
# grant covers. A grant covers the supervisor's own actions only
# (#278, docs/adr/0009): the hook and the wrappers refuse a background
# worker's every match whatever this prints, and the supervisor's scripts
# (actions.sh, answer.sh) read it to cite a grant. The forms no grant
# covers are the piped-into-a-shell fallback and the other gh api forms,
# which do not say which action they reach, and an issue comment's edit or
# delete (#113), a gh issue edit that changes more than labels (#184), and
# a gh issue edit that unlinks a sub-issue or sets any field but labels or
# a link (#202). The two gh api POSTs above that name an issue comment or a
# new issue map to that action (#110), the sub-issue link and reorder map to
# sub-issue (#162), as does a gh issue edit that only links (--parent,
# --add-sub-issue; #202), and a label-only gh issue edit maps to label
# (#184). A gh issue create with --parent needs two actions, issue-create
# and sub-issue (#218), printed space-separated: a caller lets it through
# only when every action printed is granted. No grant covers a create with
# --blocked-by or --blocking, nor gh issue delete, transfer, reopen, pin,
# unpin, lock, unlock or develop (#218). No form maps
# to checked-push (#188): it covers only the supervisor's own push.sh push,
# so a worker's push under it alone is refused as with no grant.
grant_action() { # <matched>
    case "$1" in
    "git push (piped"* | "gh (piped"*) ;;
    *" in Distribution repo "*) echo distribution-push ;;
    "git push"* | "git subtree push"* | "git send-pack"*) echo push ;;
    "gh pr create"*) echo pr-create ;;
    "gh pr merge"*) echo pr-merge ;;
    "gh issue close"*) echo issue-close ;;
    "gh issue comment" | "gh api POST (issue comment)") echo issue-comment ;;
    "gh issue create" | "gh api POST (issue create)") echo issue-create ;;
    "gh issue create (sub-issue link)") echo issue-create sub-issue ;;
    "gh api POST (sub-issue link)" | "gh api PATCH (sub-issue reorder)" | "gh issue edit (sub-issue link)") echo sub-issue ;;
    "gh issue edit (label)") echo label ;;
    esac
}
