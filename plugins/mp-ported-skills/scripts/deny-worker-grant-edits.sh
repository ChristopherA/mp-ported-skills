#!/bin/sh
# deny-worker-grant-edits.sh -- PreToolUse hook: refuse a background
# worker's own edit to the grant file or the profile directory (#58), by
# the Edit tools or by a Bash command it can read (#173).
#
# A standing grant is only trustworthy if a worker cannot grant itself one:
# deny-shared-actions.sh reads docs/agents/supervision.md from the default
# branch as committed on origin, never the working tree, which keeps an
# uncommitted or unpushed edit from taking effect, but a worker could still
# edit the committed copy heading into its next commit, or edit the
# profile's own files under $CLAUDE_CONFIG_DIR (rules, settings, hooks, and
# the plugin cache holding these gates) that this session, or a future one,
# reads. This hook refuses an Edit, Write or NotebookEdit whose target is
# docs/agents/supervision.md, or docs/agents/distribution-repo.md, which
# names the Project's Distribution repo (#125), in the checkout the session
# is working in, or any path under $CLAUDE_CONFIG_DIR, in an unattended,
# auto-mode session -- a /supervise worker, or any other background session
# launched the same way. The maintainer's own interactive session, whatever
# its permission mode, is never in scope.
#
# The session's own job folder, $CLAUDE_CONFIG_DIR/jobs/<first 8 of the
# session id> (where Claude Code tells a background session to keep its
# temp files, $CLAUDE_JOB_DIR), is not protected; another job's folder is.
# A path is compared after `..` and symlinks are resolved, so one that only
# looks like it is inside the job folder is not.
#
# For Bash (#173), the hook reads the command text, quotes and heredocs
# included, and refuses a write it can see to a protected path: `>`, `>>`
# and `&>` redirection, tee, sed/perl/ruby -i, cp, ln and install onto one,
# mv, rm, rmdir, unlink, touch, truncate, mkdir and chmod on one, dd of=,
# gawk -i inplace, and the same inside `sh -c`, eval, a subshell, a
# process substitution and a command substitution, inside double quotes
# or an unquoted heredoc's body too (#255). It also refuses an interpreter, a sourced script,
# an awk program that can write (-f, or >, | or system in it), or a script
# run while the command's working directory, after any cd, cd -, pushd or
# popd, is in the profile directory outside the job folder: the shape a
# worker used to rewrite a profile rule, `cd <profile>/rules && python3
# <job>/tmp/r.py`. A path is resolved against the session cwd and any cd
# before it, with $CLAUDE_CONFIG_DIR, $CLAUDE_JOB_DIR, $HOME and ~ written
# in the command expanded, ${VAR:-default} and ${VAR%suffix} forms
# included, and matched in any case. Reads are never refused, nor is
# `claude plugin update`, which writes the plugin cache through Claude
# Code itself.
#
# Detection is CLAUDE_CODE_SESSION_ATTENDED and permission_mode, the same
# two signals deny-shared-actions.sh uses (docs/adr/0004): both must hold.
#
# Known gap: a write this text scan cannot see gets through -- a path built
# at run time (`d=$CLAUDE_CONFIG_DIR; ... > "$d/x"`), a program that writes
# on its own (`python3 -c` with an absolute path, a script run from
# elsewhere), sed's w command, find -exec, xargs, rsync, patch, git
# checkout, and the forms ADR 0004 lists for both hooks, such as one after
# `repeat 1`. The supervisor's after-run comparison (protected.sh) reports a
# change those make to the grant file, the Distribution-repo file, or the
# profile's CLAUDE.md, settings, rules, hooks, skills, agents, commands and
# plugin cache (#190).
#
# Reads the PreToolUse payload on stdin. Prints a deny decision and exits 0
# when the call is refused; otherwise prints nothing and exits 0. A missing
# jq or an unreadable payload lets the call through, and so does a missing
# protected.sh, whose removal from the plugin cache the after-run comparison
# reports.
#
# The scan runs within scan_seconds, under the timeout hooks.json gives
# this hook, since Claude Code lets the call through when a hook times out
# (#325, scan-limit.sh). Past it the scan is killed and the call refused
# unread. --scan, which only this script passes to itself, marks the run
# inside the limit.

scan_seconds=12
scanning=""
[ "${1:-}" != --scan ] || scanning=yes

[ "${CLAUDE_CODE_SESSION_ATTENDED:-1}" = 0 ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
# The protected Project files are named once, in supervise's protected.sh,
# which also reports after the run what this hook did not see (#190).
. "$(dirname -- "$0")/../skills/supervise/scripts/protected.sh"
input=$(cat)

field() { printf '%s' "$input" | jq -r "$1 // empty" 2>/dev/null; }

mode=$(field .permission_mode)
[ "$mode" = auto ] || exit 0

tool=$(field .tool_name)
case "$tool" in
    Edit | Write | NotebookEdit | Bash) ;;
    *) exit 0 ;;
esac

refuse() {
    jq -cn --arg reason "$1" \
        '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $reason}}'
    exit 0
}

if [ -z "$scanning" ]; then
    . "$(dirname -- "$0")/scan-limit.sh"
    printf '%s' "$input" | scan_limit "$scan_seconds" "$0"
    case "$?" in
        0) exit 0 ;;
        124)
            advice="Try the call again."
            [ "$tool" != Bash ] || advice="Split a long command into several shorter Bash calls."
            refuse "The protected-file check on this call ran out of time after $scan_seconds seconds (#325), so it is refused unread. The call itself was not judged. $advice"
            ;;
    esac
fi

cwd=$(field .cwd)
[ -n "$cwd" ] || cwd=$(pwd)
set -f
oldIFS=$IFS nl='
'

# resolve <path> <base>: the path made absolute against the base folder.
resolve() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        '~') printf '%s' "$HOME" ;;
        '~/'*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
        *) printf '%s/%s' "$2" "$1" ;;
    esac
}

# norm <absolute path>: `.`, `..` and repeated slashes removed, lexically.
norm() {
    _n=""
    IFS=/
    for _c in $1; do
        case "$_c" in
            '' | .) ;;
            ..) _n=${_n%/*} ;;
            *) _n="$_n/$_c" ;;
        esac
    done
    IFS=$oldIFS
    printf '%s' "${_n:-/}"
}

# existing <normalized absolute path>: sets existing_dir to the deepest
# folder of the path that exists, the path itself included.
existing() {
    existing_dir=$1
    while [ ! -d "$existing_dir" ] && [ "$existing_dir" != / ]; do
        existing_dir=${existing_dir%/*}
        existing_dir=${existing_dir:-/}
    done
}

# physical <absolute path>: the path with symlinks resolved -- the path
# itself while it is a link, then the deepest folder of it that exists --
# so a link out of the job folder is judged by where it points.
physical() {
    _p=$(norm "$1")
    _i=0
    while [ -L "$_p" ] && [ "$_i" -lt 20 ]; do
        _t=$(readlink -- "$_p") || break
        case "$_t" in /*) ;; *) _t="$(dirname -- "$_p")/$_t" ;; esac
        _p=$(norm "$_t")
        _i=$((_i + 1))
    done
    existing "$_p"
    _d=$existing_dir _r=${_p#"${existing_dir%/}"}
    _d=$(CDPATH= cd -P -- "$_d" 2>/dev/null && pwd) || _d=$(dirname -- "$_p")
    _d="${_d%/}$_r"
    printf '%s' "${_d:-/}"
}

# The profile directory as CLAUDE_CONFIG_DIR names it (cfg_shown, for the
# refusal text) and resolved (cfg), so a trailing slash, a relative value or
# a symlinked folder does not defeat the prefix check.
cfg_shown=${CLAUDE_CONFIG_DIR:-} cfg=""
if [ -n "$cfg_shown" ]; then
    cfg_shown=$(resolve "$cfg_shown" "$HOME")
    cfg_shown=${cfg_shown%/}
    cfg=$(physical "$cfg_shown")
fi

# The session's own job folder: Claude Code names it from the first 8
# characters of the session id. CLAUDE_JOB_DIR, when the hook has it, is
# taken only if it is a job folder of this profile.
job="" job_raw=""
if [ -n "$cfg" ]; then
    sid=$(field .session_id)
    sid=${sid%%-*}
    sid=$(printf '%.8s' "$sid")
    case "$sid" in '' | . | .. | */*) ;; *) job_raw="$cfg_shown/jobs/$sid" job="$cfg/jobs/$sid" ;; esac
    if [ -n "${CLAUDE_JOB_DIR:-}" ]; then
        _j=$(physical "$(resolve "$CLAUDE_JOB_DIR" "$HOME")")
        case "$_j" in "$cfg"/jobs/*/*) ;; "$cfg"/jobs/?*) job_raw=$CLAUDE_JOB_DIR job=$_j ;; esac
    fi
fi

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
cfg_l=$(lower "$cfg")

# protected <absolute path>: sets kind to grant, dist or profile when the
# path is one this hook guards, or to empty. A macOS folder ignores case, so
# a protected path is matched in lower case; the job folder is matched
# exactly, so a differently cased one is not taken for it.
protected() {
    kind=""
    _a=$(physical "$1")
    _l=$(lower "$_a")
    # The grant file and the Distribution-repo file, named in protected.sh,
    # found from the checkout the path lands in (its own folder, walked up
    # to one that exists, since a write may create it). Only a path ending
    # in one of the two names asks git, which is most of a call's cost.
    case "$_l" in
        */docs/agents/*)
            if protected_project_kind "docs/agents/${_l##*/docs/agents/}" >/dev/null; then
                existing "${_a%/*}"
                if _top=$(git -C "$existing_dir" rev-parse --show-toplevel 2>/dev/null); then
                    _top=$(lower "$_top")
                    case "$_l" in
                        "$_top"/*) kind=$(protected_project_kind "${_l#"$_top"/}") && return; kind="" ;;
                    esac
                fi
            fi
            ;;
    esac
    [ -n "$cfg" ] || return
    if [ -n "$job" ]; then
        case "$_a" in "$job" | "$job"/*) return ;; esac
    fi
    case "$_l" in "$cfg_l" | "$cfg_l"/*) kind=profile ;; esac
}

# What each kind is, and why a worker may not change it.
what() {
    case "$kind" in
        grant) printf 'docs/agents/supervision.md' ;;
        dist) printf 'docs/agents/distribution-repo.md' ;;
        profile) printf 'its own profile directory (%s)' "$cfg_shown" ;;
    esac
}
why() {
    case "$kind" in
        grant) printf 'a worker that could grant itself a standing grant would make the grant meaningless.' ;;
        dist) printf 'it names the repo /supervise checks and holds read-only for the worker, and a worker that could repoint it could move its work out of that hold.' ;;
        profile) printf "that is where this session's rules, settings and hooks live, and a worker that could change them could change what gates it." ;;
    esac
}
issue() { if [ "$kind" = dist ]; then printf '#125'; else printf '#58'; fi; }

if [ "$tool" != Bash ]; then
    path=$(field '.tool_input.file_path // .tool_input.notebook_path')
    [ -n "$path" ] || exit 0
    protected "$(resolve "$path" "$cwd")"
    [ -n "$kind" ] &&
        refuse "A background session in auto mode cannot edit $(what) on its own ($(issue)): $(why) Leave this to the maintainer's own interactive session."
    exit 0
fi

cmd=$(field .tool_input.command)
[ -n "$cmd" ] || exit 0

# tokens <text>: the command's words, one per line, each prefixed by its
# type: `w` a word (quotes removed, a newline inside one written as \037),
# `s` the end of a simple command (`;`, `&`, `|`, parens, backticks, a
# newline), `r` an output redirection (`>`, `>>`, `>|`, `&>`), `d` a
# `>&` duplication, `i` an input redirection, `b` the text of a process
# substitution, or of a `$(...)` or backtick substitution inside double
# quotes, in an unquoted heredoc's body (#255) or in arithmetic (#327),
# newlines written as \037, `h` the same for one in an unquoted `$[...]`,
# which runs in the folder it stands in, `c` a place where a command may
# start after a word with no separator (cmd_word, #341), `p` the place of a
# process substitution, the file of a redirection before it. A heredoc's
# body is otherwise left out: it is data for the command, not commands, and
# a script written into the job folder may well name a protected path. A
# comment is left out too. Where the text leaves a (( open to two readings
# (bal_arith, #326), or a ( before a # (bal_single, #334), the tokens of
# each further reading follow those of the one before it after an `a` line.
# The readings are those of $pass, narrow or wide (take_wide), and `x` ends
# a narrow pass over a text that a wide one reads differently.
tokens() {
    printf '%s' "$1" | awk -v only="$pass" '
        function flush() {
            if (inw) {
                if (wanth) { gsub(nl, "\n", w); hq[++nh] = w; hdash[nh] = dash; hquoted[nh] = hqf; wanth = 0; hqf = 0 }
                else { print "w" w; if (cmd_word(w, wq)) print "c" }
            }
            w = ""; inw = 0; wq = 0
        }
        function seps() { print "s"; cw_cmd = 1; cw_red = 0 }
        # redir: the redirection whose operator ends at i. zsh allows a !, a |
        # or a & more after some, which a wide reading takes (#341).
        function redir(k) {
            while (k != "i" && i < n && index("!|&", substr(s, i + 1, 1)) && take_wide()) i++
            print k; cw_red = 1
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
        # balanced: the text from i, an opening paren, to its closing one,
        # with i left on the closing one. A paren inside quotes or after a
        # backslash does not count, nor one that opens or ends a case
        # pattern, nor one bal_step steps over. A (( inside that follows $
        # or stands where a command starts is stepped over whole when
        # bal_arith reads it as arithmetic, and read as two parens
        # otherwise. $[...] is stepped over whole too, and so is a group in
        # parens that starts a case pattern and does not end it
        # (bal_casepat). In an ANSI-C quote, opened by a $ and a single
        # quote, a backslash escapes the next character (#319).
        function balanced(   b, depth, bq, k, x, pat) {
            b = ""; depth = 0; pat = 0; ba_ispat = 0; bq = ""; case_reset()
            for (; i <= n; i++) {
                c = substr(s, i, 1); b = b (c == "\n" ? nl : c)
                if (bq == sq) { if (c == sq) bq = ""; continue }
                if (bq == "ansi") {
                    if (c == "\\" && i < n) { i++; c = substr(s, i, 1); b = b (c == "\n" ? nl : c) }
                    else if (c == sq) bq = ""
                    continue
                }
                if (c == "\\" && i < n && bq != sq) {
                    i++; c = substr(s, i, 1); b = b (c == "\n" ? nl : c)
                    if (bq == "" && c != "\n") cp_wq = 1
                    continue
                }
                if (bq == "\"") {
                    if (c == "\"") bq = ""
                    else if (c == "$" && ((k = bal_dollar(s, i)) || (k = bal_dqsub(s, i)) || (k = bal_qparam(s, i)))) { x = substr(s, i + 1, k - i); gsub("\n", nl, x); b = b x; i = k }
                    continue
                }
                if (c == "$" && substr(s, i + 1, 1) == sq) { i++; b = b sq; bq = "ansi"; cp_wq = 1; continue }
                if (c == sq || c == "\"") { bq = c; cp_wq = 1; continue }
                if (c == "$" && !cp_bt && substr(s, i + 1, 1) == "[" && (k = bal_dollar(s, i))) { cp_w = cp_w "$[]"; x = substr(s, i + 1, k - i); gsub("\n", nl, x); b = b x; i = k; continue }
                # A substitution in a pattern has comments of its own.
                if (c == "$" && i <= pat && !cp_bt && substr(s, i + 1, 1) == "(" && !bal_dollar(s, i)) { k = bal_csub(s, i + 1); cp_w = cp_w "$()"; x = substr(s, i + 1, k - i); gsub("\n", nl, x); b = b x; i = k; continue }
                if (!(c == "#" && i <= pat) && (k = bal_step(s, i, depth))) { x = substr(s, i + 1, k - i); gsub("\n", nl, x); b = b x; i = k; continue }
                if (depth && c == "(" && substr(s, i + 1, 1) == "(" && index("$ \t\n;&|(", substr(s, i - 1, 1)) && (k = bal_arith(s, i))) {
                    # A command starts after a ((...)) that is one (#334).
                    cp_w = cp_w "(())"
                    if (substr(s, i - 1, 1) != "$") { case_word(depth); cp_cmd = 1 }
                    x = substr(s, i + 1, k - i); gsub("\n", nl, x); b = b x; i = k; continue
                }
                if (depth && c == "(" && i > pat) {
                    if (ba_ispat) pat = bal_patrest(s, i)
                    else if (k = bal_single(s, i)) pat = k
                }
                ba_ispat = 0
                # The { of a case ends as a word at the paren of its first
                # pattern (#341).
                if (depth && c == "(" && cp_w == "{" && !cp_wq && cp_n && cp_d[cp_n] == depth && cp_s[cp_n] == "in") case_word(depth)
                if (depth && c == "(" && cp_ps && cp_w == "" && !cp_wq && cp_n && cp_d[cp_n] == depth && cp_s[cp_n] == "pat" && (k = bal_casepat(s, i))) {
                    cp_w = "()"; x = substr(s, i + 1, k - i); gsub("\n", nl, x); b = b x; i = k; continue
                }
                if (depth && case_char(c, substr(s, i + 1, 1), depth)) continue
                if (c == "(") depth++
                else if (c == ")" && --depth == 0) break
            }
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
        # paren scan reads it. balanced() scans s from i, so i and c are
        # kept around it.
        function bal_csub(t, j,   k, si, sc) {
            k = bal_key(t, j)
            if (!(k in bc_memo)) {
                si = i; sc = c; bs_save(); i = j; balanced(); bc_memo[k] = (i > n ? n : i); bs_restore(); i = si; c = sc
            }
            return bc_memo[k]
        }
        # body_out: a body to scan, once: a further reading finds most of
        # those of the first again. One in an unquoted $[...] (here) is
        # printed as an h line, wherever it stands, since it is scanned from
        # the folder it stands in.
        function body_out(x) {
            if (here) print "h" x
            else if (!(x in bodies)) { bodies[x] = 1; print "b" x }
        }
        # sub_at: when a $(...) or backtick substitution starts at i (c its
        # first character), print its text as a body, set sw to its text as
        # written, leave i on its last character and return 1. Arithmetic,
        # $((...)), is not a substitution, though it may hold some
        # (arith_at).
        function sub_at(   j, e) {
            if (c == "$" && substr(s, i + 1, 1) == "(") {
                if (substr(s, i + 2, 1) == "(" && bal_arith(s, i + 1)) return 0
                i++; b = balanced()
                body_out(substr(b, 2, length(b) - 2))
                sw = "$" b; return 1
            }
            if (c != "`") return 0
            b = ""; sw = c
            for (j = i + 1; j <= n; j++) {
                e = substr(s, j, 1); sw = sw (e == "\n" ? nl : e)
                if (e == "`") break
                if (e == "\\" && j < n && index("\"\\$`", substr(s, j + 1, 1))) { j++; e = substr(s, j, 1); sw = sw e }
                b = b (e == "\n" ? nl : e)
            }
            body_out(b)
            i = j; return 1
        }
        # arith_at: when arithmetic, $((...)), ((...)) or $[...], starts at
        # i, print each substitution in it as a body (#327), set aw to its text as
        # written, leave i on its last paren or bracket and return 1. A quote does not
        # stop a substitution there, and a backslash does, as in a heredoc
        # body. Nested arithmetic is walked through. None runs past the
        # backtick that closes the substitution it is in (btend).
        function arith_at(   j, k, x) {
            j = i
            if (c == "$") k = bal_dollar(s, j++)
            else k = (substr(s, j, 2) == "((" ? bal_arith(s, j) : 0)
            if (!k || (i < btend && k > btend)) return 0
            here = (q == "" && substr(s, j, 1) == "[")
            x = substr(s, i, k - i + 1); gsub("\n", nl, x)
            subs_in(j, k)
            here = 0; aw = x; return 1
        }
        # subs_in: print each substitution from j to k as a body, and leave i
        # on k.
        function subs_in(j, k) {
            for (i = j; i <= k; i++) {
                c = substr(s, i, 1)
                if (c == "\\") i++
                else sub_at()
            }
            i = k
        }
        # read_text: s as tokens, in the current reading (next_reading).
        function read_text() {
            q = ""; w = ""; inw = 0; nh = 0; wanth = 0; hqf = 0; glue = 0; pat = 0; btend = 0; split("", subst_close); split("", pat_after)
            # wq is whether any of the word was quoted or stood in a ${...},
            # brc where the ${...} around i ends, set aside in a
            # substitution to its end (brc_after), as pat is.
            wq = 0; cw_cond = 0; cw_cmd = 1; cw_red = 0; brc = 0; split("", brc_after)
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                # glued: whether the character before closed a substitution
                # or a process substitution (#318). The word goes on past
                # it, so a # right after is part of the word, no comment.
                glued = glue; glue = 0
                if (q == sq) { if (c == sq) q = ""; else w = w (c == "\n" ? nl : c); continue }
                # An ANSI-C quote (#319): a backslash escapes the next
                # character, so a quote after one does not end it.
                if (q == "ansi") {
                    if (c == "\\" && i < n) { i++; c = substr(s, i, 1); w = w (c == "\n" ? nl : c); continue }
                    if (c == sq) q = ""; else w = w (c == "\n" ? nl : c)
                    continue
                }
                if (q == "\"") {
                    if (c == "\\" && i < n && index("\"\\$`", substr(s, i + 1, 1))) { w = w substr(s, i + 1, 1); i++; continue }
                    # A $(...) or backtick substitution inside double quotes
                    # runs as a command (#255): its text goes out as a body
                    # to scan and stays in the word, and the scan goes on
                    # past it, so a quote inside it does not end the word.
                    # Arithmetic is stepped over the same way, a quote in
                    # it too, since zsh gives one no meaning there (#326).
                    if (c == "$" && arith_at()) { w = w aw; continue }
                    if (c == "$" && (k = bal_qparam(s, i))) { x = substr(s, i, k - i + 1); gsub("\n", nl, x); w = w x; subs_in(i, k); continue }
                    if (sub_at()) { w = w sw; continue }
                    if (c == "\"") q = ""; else w = w (c == "\n" ? nl : c)
                    continue
                }
                if (c == "\\" && i < n) { if (wanth) hqf = 1; d = substr(s, i + 1, 1); i++; if (d != "\n") { w = w d; inw = 1; wq = 1 }; continue }
                if (c == "$" && substr(s, i + 1, 1) == sq) { if (wanth) hqf = 1; q = "ansi"; inw = 1; wq = 1; i++; continue }
                if (c == sq || c == "\"") { if (wanth) hqf = 1; q = c; inw = 1; wq = 1; continue }
                # Arithmetic, $((...)), ((...)) or $[...], is one word: its
                # << and > are operators, not a heredoc or a redirection, and
                # only a substitution in it is a command. Only when bal_arith
                # reads it so: `((cd x; y) )` is a subshell in a subshell,
                # and the shell runs it as one. A ((...)) is a command by
                # itself: zsh needs no separator after it (#334).
                if (c == "$" && arith_at()) { w = w aw; inw = 1; wq = 1; continue }
                if (c == "$" && substr(s, i + 1, 1) == "{" && i > brc) brc = bal_param(s, i + 1)
                if (c == "(") {
                    if (!inw && arith_at()) { w = w aw; inw = 1; flush(); seps(); continue }
                    if (i > pat) {
                        if (!inw && substr(s, i + 1, 1) == "(" && ba_ispat) pat = bal_patrest(s, i)
                        else if (k = bal_single(s, i)) pat = k
                    }
                }
                if (i <= brc && index(" \t\n#;&|()<>", c) && !subst_close[i] && take_wide() && !(c == "(" && w ~ /\$$/ && substr(s, i - 1, 1) == "$" && !bal_escaped(s, i - 1))) { w = w (c == "\n" ? nl : c); inw = 1; wq = 1; continue }
                if (c == "#" && !inw && !glued && i > pat) { while (i < n && substr(s, i + 1, 1) != "\n") i++; continue }
                if (c == " " || c == "\t") { flush(); continue }
                if (c == "<" && (k = bal_range(s, i))) { w = w substr(s, i, k - i + 1); inw = 1; i = k; continue }
                if (c == "\n") {
                    flush(); seps()
                    for (h = 1; h <= nh; h++) {
                        hs = i + 1; he = n
                        while (i < n) {
                            j = index(substr(s, i + 1), "\n")
                            line = j ? substr(s, i + 1, j - 1) : substr(s, i + 1)
                            ls = i + 1
                            i = j ? i + j : n
                            if (hdash[h]) sub(/^\t+/, "", line)
                            if (line == hq[h]) { he = ls - 1; break }
                        }
                        # An unquoted delimiter leaves the body open to
                        # substitution (#255): each $(...) or backtick in it
                        # is a command, scanned as a body.
                        if (!hquoted[h]) {
                            i1 = i
                            for (k = hs; k <= he; k++) {
                                i = k; c = substr(s, k, 1)
                                if (c == "\\") { k++; continue }
                                if (sub_at()) k = i
                            }
                            i = i1
                        }
                    }
                    nh = 0
                    continue
                }
                if (c == "&" && substr(s, i + 1, 1) == ">") {
                    flush(); i++
                    if (substr(s, i + 1, 1) == ">") i++
                    redir("r"); continue
                }
                # A process substitution, >(...) or <(...), is a command of
                # its own: its text goes out as a body to scan.
                if ((c == ">" || c == "<") && substr(s, i + 1, 1) == "(") {
                    flush(); i++; b = balanced()
                    body_out(substr(b, 2, length(b) - 2)); print "p"; cw_red = 0; glue = 1; continue
                }
                if (c == ">") {
                    if (w ~ /^[0-9]+$/) { w = ""; inw = 0 } else flush()
                    d = substr(s, i + 1, 1)
                    if (d == "&") { i++; redir("d"); continue }
                    if (d == ">" || d == "|") i++
                    redir("r"); continue
                }
                if (c == "<") {
                    if (w ~ /^[0-9]+$/) { w = ""; inw = 0 } else flush()
                    if (substr(s, i + 1, 2) == "<<") { i += 2; redir("i"); continue }
                    if (substr(s, i + 1, 1) == "<") {
                        i++; dash = 0
                        if (substr(s, i + 1, 1) == "-") { i++; dash = 1 }
                        wanth = 1; continue
                    }
                    if (substr(s, i + 1, 1) == "&") i++
                    redir("i"); continue
                }
                # An unquoted $( or opening backtick is read as a separator,
                # and its text as a command of its own. Its closing ) or
                # backtick is found first and marked in subst_close, so that
                # a # right after the close reads as part of the word (#318).
                # balanced() finds the ) as a paren scan does, case
                # patterns included. The ) of a plain subshell is not marked.
                # A comment can start in a substitution that stands in a
                # pattern, so the pattern is set aside to its end (pat_after).
                if (index(";&|()`", c)) {
                    if (c == "(" && w ~ /\$$/ && substr(s, i - 1, 1) == "$" && !bal_escaped(s, i - 1)) {
                        w = substr(w, 1, length(w) - 1)
                        i0 = i; balanced(); subst_close[i] = 1
                        if (i0 <= pat) { pat_after[i] = pat; pat = 0 }
                        if (i0 <= brc) { brc_after[i] = brc; brc = 0 }
                        i = i0; c = "("
                    } else if (c == "`" && !subst_close[i]) {
                        for (j = i + 1; j <= n; j++) {
                            e = substr(s, j, 1)
                            if (e == "`") break
                            if (e == "\\" && j < n) j++
                        }
                        subst_close[j] = 1; btend = j
                        if (i <= pat) { pat_after[j] = pat; pat = 0 }
                        if (i <= brc) { brc_after[j] = brc; brc = 0 }
                    } else if (subst_close[i]) {
                        glue = 1
                        if (i in pat_after) pat = pat_after[i]
                        if (i in brc_after) brc = brc_after[i]
                    }
                    flush(); seps(); continue
                }
                w = w c; inw = 1
                if (i <= brc) wq = 1
            }
            flush()
        }
        { s = s (NR > 1 ? "\n" : "") $0 }
        END {
            sq = sprintf("%c", 39); nl = sprintf("%c", 31); n = length(s)
            while ((reading = next_reading()) >= 0) {
                if (again++) print "a"
                read_text()
            }
            if (only == "narrow" && wide_open) print "x"
        }'
}

# expand <word>: $CLAUDE_CONFIG_DIR, $CLAUDE_JOB_DIR and $HOME (bare,
# braced, braced with a default, or with a prefix or suffix cut by # or %)
# and ~ at the start of a word, as the shell would.
expand() {
    _w=$1
    for _v in CLAUDE_CONFIG_DIR CLAUDE_JOB_DIR HOME; do
        case "$_v" in
            CLAUDE_CONFIG_DIR) _val=$cfg_shown ;;
            CLAUDE_JOB_DIR) _val=$job_raw ;;
            HOME) _val=$HOME ;;
        esac
        [ -n "$_val" ] || continue
        case "$_w" in
            "\${$_v}"*) _w="$_val${_w#"\${$_v}"}" ;;
            "\${$_v:+"* | "\${$_v+"*) ;;
            # A cut: the pattern is matched, never run, as the shell does.
            "\${$_v%%"*'}'* | "\${$_v%"*'}'* | "\${$_v##"*'}'* | "\${$_v#"*'}'*)
                _r=${_w#"\${$_v"}
                case "$_r" in %%* | '##'*) _op=${_r%"${_r#??}"} ;; *) _op=${_r%"${_r#?}"} ;; esac
                _r=${_r#"$_op"} _pat=${_r%%\}*} _r=${_r#*\}}
                case "$_op" in
                    %%) _w="${_val%%$_pat}$_r" ;;
                    %) _w="${_val%$_pat}$_r" ;;
                    \#\#) _w="${_val##$_pat}$_r" ;;
                    \#) _w="${_val#$_pat}$_r" ;;
                esac
                ;;
            # A default (:-, -, :=, =) or a check (:?, ?) gives the
            # value itself, since the variable is set.
            "\${$_v"[-=?:]*'}'*) _w="$_val${_w#*\}}" ;;
            "\$$_v"/* | "\$$_v") _w="$_val${_w#"\$$_v"}" ;;
        esac
    done
    printf '%s' "$_w"
}

# check <form> <word>: refuse when the word, as a path, is protected.
check() {
    [ -n "$2" ] || return 0
    _abs=$(resolve "$(expand "$2")" "$base")
    protected "$_abs"
    [ -n "$kind" ] || return 0
    refuse "A background session in auto mode cannot write $(what) from Bash on its own ($(issue), #173; '$1' writes $(norm "$_abs")): $(why) Leave this to the maintainer's own interactive session."
}

# check_args <form> <args...>: check each argument that is not a flag.
check_args() {
    _form=$1
    shift
    for _a in "$@"; do case "$_a" in -*) ;; *) check "$_form" "$_a" ;; esac; done
}

# run_check <program>: refuse an interpreter or a script run while the
# working directory is in the profile directory outside the job folder.
run_check() {
    protected "$base/."
    [ "$kind" = profile ] || return 0
    refuse "A background session in auto mode cannot run '$1' with its working directory in $(what) on its own (#173): a script run there can write the rules, settings and hooks beside it, and a worker that could change them could change what gates it. Run it from the job folder or the checkout, or leave this to the maintainer's own interactive session."
}

# inplace <program> <args...>: true when a flag edits files in place. A
# perl or ruby flag such as -M, -I or -r takes the rest of its cluster as a
# value, so an i after one is not a flag (-MFile::Find). A flag that takes
# no value, or only digits, does not (-0pi, -lpi).
inplace() {
    _p=$1
    shift
    for _a in "$@"; do
        case "$_a" in
            --in-place*) return 0 ;;
            --* | -) ;;
            -*)
                _f=${_a#-}
                case "$_p" in
                    perl) _f=${_f%%[MmIxDCF]*} _f=${_f%%d:*} ;;
                    ruby) _f=${_f%%[IrCEKFx]*} ;;
                esac
                case "$_f" in *i*) return 0 ;; esac
                ;;
        esac
    done
    return 1
}

# add_body <folder> <text>: keep a text to scan once the command is done,
# from the folder, or from the one the last cd left when that is empty.
add_body() {
    case "$1" in *"$rs"* | *"$nl"*) set -- "" "$2" ;; esac
    bodies="$bodies$nl$1$rs$2"
}
rs=$(printf '\036')

# add_word <word>: add a word to the simple command being read. Each word is
# in a variable of its own, word_1 to word_$word_n, and the list command_done
# judges is made from quoted references to them, so a word's text is never
# split or read as shell: an empty one (`sed -i ''`) keeps its place, and one
# holding any character stays one word. The references are gathered in
# $word_tail and moved to $word_refs a hundred at a time. Adding each to one
# long string copies the string for every word, which takes seconds at 6,000
# words, as rebuilding the list for each word did (#351).
add_word() {
    word_n=$((word_n + 1))
    eval "word_$word_n=\$1"
    word_tail="$word_tail \"\$word_$word_n\""
    case "$word_n" in *00) word_refs=$word_refs$word_tail word_tail="" ;; esac
}

# reset_words: forget the words gathered, to start the next simple command.
reset_words() { word_n=0 word_refs="" word_tail=""; }

# command_done: judge the simple command add_word gathered, if it has words.
command_done() {
    [ "$word_n" -gt 0 ] || return 0
    eval "set -- $word_refs$word_tail"
    reset_words
    # Skip words that run what follows them, each past its own flags.
    while [ $# -gt 0 ]; do
        case "$1" in
            [A-Za-z_]*=*) shift; continue ;;
            '{' | '}' | '!' | if | then | else | elif | do | while | until | always) shift; continue ;;
        esac
        case "${1##*/}" in
            env | command | builtin | exec | time | nohup | nice | timeout | gtimeout | sudo)
                shift
                while [ $# -gt 0 ]; do
                    case "$1" in
                        -u | -C | -P | -n | -s | -k | -a) if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
                        -* | [0-9]* | [A-Za-z_]*=*) shift ;;
                        *) break ;;
                    esac
                done
                ;;
            *) break ;;
        esac
    done
    [ $# -gt 0 ] || return 0
    prog=$1
    name=${1##*/}
    shift
    case "$name" in
        cd | pushd | popd)
            # The folder stack is followed too: cd - goes back, pushd saves
            # the folder it leaves and popd returns to it. -n keeps the
            # folder where it is.
            _n=""
            while :; do
                case "${1:-}" in -P | -L | -e) shift ;; -n) _n=yes; shift ;; *) break ;; esac
            done
            [ "${1:-}" != -- ] || shift
            _to=""
            case "$name:${1:-}" in
                popd:) [ -n "$_n" ] || [ -z "$dirs" ] || { _to=${dirs%%"$nl"*}; dirs=${dirs#*"$nl"}; } ;;
                cd:) _to=$HOME ;;
                cd:-) _to=$oldbase ;;
                *:-* | *:+* | popd:* | pushd:) ;;
                *)
                    _to=$(norm "$(resolve "$(expand "$1")" "$base")")
                    if [ "$name" = pushd ]; then
                        [ -z "$_n" ] || _to=""
                        [ -n "$_to" ] && dirs="$base$nl$dirs"
                    fi
                    ;;
            esac
            [ -z "$_to" ] || { oldbase=$base; base=$_to; }
            return 0
            ;;
        tee | rm | rmdir | unlink | touch | truncate | mkdir | chmod | mv)
            check_args "$name" "$@"
            ;;
        sed)
            ! inplace sed "$@" || check_args "sed -i" "$@"
            ;;
        perl | ruby)
            ! inplace "$name" "$@" || check_args "$name -i" "$@"
            run_check "$name"
            ;;
        cp | ln | install)
            _last="" _t=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    -t) _t=${2:-}; if [ $# -ge 2 ]; then shift 2; else shift; fi; continue ;;
                    --target-directory=*) _t=${1#*=} ;;
                    -*) ;;
                    *) _last=$1 ;;
                esac
                shift
            done
            check "$name" "${_t:-$_last}"
            ;;
        dd)
            for _a in "$@"; do case "$_a" in of=*) check dd "${_a#of=}" ;; esac; done
            ;;
        eval)
            add_body "" "$*"
            ;;
        sh | bash | zsh | dash | ksh)
            _c=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    --*) shift ;;
                    -*c*) _c=yes; shift; break ;;
                    -*) shift ;;
                    *) break ;;
                esac
            done
            if [ -n "$_c" ]; then
                add_body "" "${1:-}"
            else
                run_check "$name"
            fi
            ;;
        awk | gawk | nawk)
            # A read, unless its program can write: -f, or >, | or system
            # in the program text. gawk's inplace library edits its files.
            for _a in "$@"; do
                case "$_a" in
                    inplace | -iinplace | --include=inplace) check_args "$name -i inplace" "$@"; break ;;
                esac
            done
            _w=""
            while [ $# -gt 0 ]; do
                case "$1" in
                    -F | -v) shift ;;
                    -F* | -v*) ;;
                    -f* | *'>'* | *'|'* | *system*) _w=yes ;;
                esac
                [ $# -eq 0 ] || shift
            done
            [ -z "$_w" ] || run_check "$name"
            ;;
        . | source | python | python[0-9]* | node | deno | bun | php | lua | osascript | swift | fish)
            run_check "$name" ;;
        *) case "$prog" in */*) run_check "$prog" ;; esac ;;
    esac
}

# scan <text>: judge each command in the text, in order, following cd.
scan() {
    reset_words
    cut="" expect="" was_base=$base was_oldbase=$oldbase was_dirs=$dirs
    IFS='
'
    for tok in $(tokens "$1"; echo s); do
        IFS=$oldIFS
        t=${tok#?}
        case "$tok" in
            s*) cut="" expect=""; command_done ;;
            # A narrow pass reads on through these, and asks for a wide one.
            c*) if [ "$pass" = narrow ]; then cut=yes; else command_done; fi ;;
            x*) more=yes ;;
            # Each further reading starts from the folder the first did.
            a*)
                cut="" expect=""; command_done
                base=$was_base oldbase=$was_oldbase dirs=$was_dirs
                ;;
            r* | d* | i*) expect=${tok%"$t"} ;;
            b*) add_body "" "$t" ;;
            p*) if [ "$pass" = wide ]; then expect=""; elif [ -n "$expect" ]; then more=yes; fi ;;
            w*)
                [ -z "$cut" ] || more=yes
                case "$expect" in
                    r) check '>' "$t" ;;
                    d) case "$t" in '' | - | *[!0-9]*) [ "$t" = - ] || check '>&' "$t" ;; esac ;;
                    i) ;;
                    # Kept in this shell: a $( ) here starts a process for
                    # each word, and a long command ran past the limit (#343).
                    *) add_word "$t" ;;
                esac
                expect=""
                ;;
            h*) add_body "$base" "$t" ;;
        esac
        IFS='
'
    done
    IFS=$oldIFS
}

# scan_all <pass>: judge the whole command, and then the texts in it that
# run as commands of their own: a shell's -c text, eval's arguments, a
# process substitution and a command substitution in double quotes,
# arithmetic or a heredoc's body. Those run where the command that ran them
# was, and are scanned after it, from the folder the last cd left, or for
# one in an unquoted $[...] from its own (add_body).
scan_all() {
    pass=$1 base=$cwd oldbase="" dirs="" bodies=""
    scan "$cmd"
    while [ -n "$bodies" ]; do
        b=$bodies bodies=""
        IFS='
'
        for body in $b; do
            IFS=$oldIFS
            at=${body%%"$rs"*} body=${body#*"$rs"} last=$base
            [ -z "$at" ] || base=$at
            [ -z "$body" ] || scan "$(printf '%s' "$body" | tr '\037' '\n')"
            [ -z "$at" ] || base=$last
            IFS='
'
        done
        IFS=$oldIFS
    done
}

# The narrow pass reads the command as this hook did before #341. When the
# text holds a shape zsh reads otherwise (take_wide), or a command after a }
# or a ]] with no separator, the wide pass then reads it as zsh does. Each
# follows its own cd: in one pass, a cd that only the wide reading finds
# would move the folder from under a write the narrow one refuses.
more=""
scan_all narrow
[ -z "$more" ] || scan_all wide
exit 0
