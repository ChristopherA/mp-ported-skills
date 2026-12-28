#!/bin/sh
# public-paths.sh -- sourced by record.sh: rewrite the maintainer's local
# paths in a text that is posted on a ticket (#348), so a reader can place
# each file and none shows the home folder's user name or layout.
#
#   in a repo given label `.`   relative to its root: `docs/x.md`, and the
#                               root itself `.`
#   in a repo given LABEL       LABEL/docs/x.md, such as owner/name
#   in a linked worktree        the same when it sits inside the repo, else
#     of either                 [worktree <folder>]/docs/x.md, after LABEL
#                               when there is one, so no copy of a file
#                               reads as the main checkout's
#   in $CLAUDE_CONFIG_DIR       $CLAUDE_CONFIG_DIR/rules/x.md
#   elsewhere in $HOME          ~/x
# The home path also starts `~` as Claude Code writes it in a folder name
# (projects/-Users-name-Workspace-x), with its slashes escaped (a sed
# script's \/Users\/name) or as %2F, and in any case. The longest path that
# matches wins, so a repo in the home folder reads as the repo. Any other
# absolute path (/usr/bin/git, /tmp/x, another volume) is left as it is: a
# slash command (/implement) looks the same. close.sh's public_text is not
# this: it keeps no part of a path, only a label.
#
# Usage, from a script that has sourced own-repo.sh:
#   roots=$(public_paths_repo . "$PROJECT"; public_paths_repo owner/name "$dist")
#   public_paths "$roots" <text >public

# public_paths_root <kind> <label> <path>: prints a root's rows, `<kind> TAB
# <label> TAB <path>`: the path as given, resolved, without macOS's
# /private, and with a space or the like escaped for the shell. kind is rel,
# dir or home, as the awk below reads them; the first row wins over an equal
# one. A relative path or `/` prints none.
public_paths_root() {
    public_paths_real=$(CDPATH= cd -- "$3" 2>/dev/null && pwd -P)
    for public_paths_p in "${3%/}" "$public_paths_real" "${public_paths_real#/private}"; do
        case $public_paths_p in /?*) ;; *) continue ;; esac
        public_paths_esc=$(printf '%s\n' "$public_paths_p" | sed 's/[][ ()&;!$"*?<>|{}'\'']/\\&/g')
        printf '%s\t%s\t%s\n' "$1" "$2" "$public_paths_p" "$1" "$2" "$public_paths_esc"
    done
}

# public_paths_repo <label> <dir>: the rows of the repo <dir> is in: its
# main checkout, <dir> itself when that is a symlink to it, and each linked
# worktree outside it.
public_paths_repo() {
    public_paths_kind=dir public_paths_lead="$1 "
    [ "$1" != . ] || public_paths_kind=rel public_paths_lead=""
    public_paths_tops=$(git -C "$2" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
    public_paths_main=$(printf '%s\n' "$public_paths_tops" | head -n 1)
    [ -n "$public_paths_main" ] || return 0
    public_paths_root "$public_paths_kind" "$1" "$public_paths_main"
    [ "$(own_repo_top "$2")" != "$public_paths_main" ] || public_paths_root "$public_paths_kind" "$1" "$2"
    while IFS= read -r public_paths_top; do
        case $public_paths_top/ in
            "$public_paths_main"/*) ;;
            *) public_paths_root dir "${public_paths_lead}[worktree ${public_paths_top##*/}]" "$public_paths_top" ;;
        esac
    done <<END
$public_paths_tops
END
}

# public_paths <rows>: stdin with each path in the rows rewritten, and each
# in the profile (CLAUDE_CONFIG_DIR) and the home folder (HOME).
public_paths() (
    PUBLIC_PATHS_ROOTS=$(printf '%s\n' "$1"
        [ -z "${CLAUDE_CONFIG_DIR:-}" ] || public_paths_root dir "\$CLAUDE_CONFIG_DIR" "$CLAUDE_CONFIG_DIR"
        [ -z "${HOME:-}" ] || public_paths_root home "~" "$HOME")
    export PUBLIC_PATHS_ROOTS
    # Bytes, not characters: a cut in the middle of one must not stop awk.
    LC_ALL=C awk '
        function add(k, l, p) { n++; kind[n] = k; label[n] = l; path[n] = p }
        # ends(s): whether a path name ends before s, the text after it. A
        # dot ends it at the end of a sentence, not in `repo.git`.
        function ends(s) { return s !~ /^([A-Za-z0-9_-]|\.[A-Za-z0-9_-])/ }
        # fits(r, before, after): whether root r is a path here, between the
        # text before (its last characters) and the text after. The home
        # folder is taken after any character, as leaving it would show it;
        # another root there reads as the end of a longer path, but for one
        # joined to an option (-C/repo) or a default (${X:-/repo}).
        function fits(r, before, after) {
            if (kind[r] == "folder") return after !~ /^[A-Za-z0-9]/
            if (!ends(after)) return 0
            if (kind[r] == "home") return 1
            if (after ~ /^([@+~]|\\[^"\047`])/) return 0
            return before !~ /[A-Za-z0-9._~\/-]$/ || before ~ /(^|[^A-Za-z0-9._\/-])-[A-Za-z]$/ || before ~ /:-$/
        }
        # here(r, s): whether s starts with the path of root r; the home
        # path in any case, as the file system reads it.
        function here(r, s,    t) {
            t = substr(s, 1, length(path[r]))
            if (kind[r] == "home" || kind[r] == "folder") return tolower(t) == tolower(path[r])
            return t == path[r]
        }
        # cut(r, s): how much of the home path r starts s when the text was
        # cut inside the user name (`/Users/na..."`), else 0.
        function cut(r, s,    k, sep) {
            if (kind[r] != "folder" && (kind[r] != "home" || path[r] !~ /^\//)) return 0
            sep = kind[r] == "home" ? "/" : "-"
            for (k = 0; k < length(path[r]) && substr(s, k + 1, 1) == substr(path[r], k + 1, 1); k++) ;
            if (k == 0 || index(substr(path[r], k + 1), sep) || substr(path[r], k, 1) == sep) return 0
            return substr(s, k + 1) ~ /^[A-Za-z0-9_\/-]/ ? 0 : k
        }
        BEGIN {
            m = split(ENVIRON["PUBLIC_PATHS_ROOTS"], row, "\n")
            for (i = 1; i <= m; i++) {
                if (split(row[i], f, "\t") < 3) continue
                p = substr(row[i], length(f[1]) + length(f[2]) + 3)
                add(f[1], f[2], p)
                # As a folder name, each character but a letter or digit
                # a dash; then with its slashes escaped, and as %2F.
                if (f[1] == "home" && p ~ /^\/.+\//) {
                    q = p; gsub(/[^A-Za-z0-9]/, "-", q); add("folder", f[2], q)
                    q = p; gsub(/\//, "\\/", q); add("home", f[2], q)
                    q = p; gsub(/\//, "%2F", q); add("home", f[2], q)
                }
            }
            # Longest first, equal ones in the order added.
            for (i = 1; i <= n; i++) order[i] = i
            for (i = 2; i <= n; i++) {
                r = order[i]
                for (j = i - 1; j >= 1 && length(path[order[j]]) < length(path[r]); j--) order[j + 1] = order[j]
                order[j + 1] = r
            }
        }
        {
            s = $0; out = ""
            while (match(s, /[\/\\%-]/)) {
                if (RSTART > 1) {
                    out = out substr(s, 1, RSTART - 1)
                    s = substr(s, RSTART)
                }
                before = substr(out, length(out) > 3 ? length(out) - 2 : 1)
                for (i = 1; i <= n; i++) {
                    r = order[i]
                    if (!here(r, s)) continue
                    len = length(path[r])
                    if (fits(r, before, substr(s, len + 1))) break
                }
                if (i > n) {
                    for (i = 1; i <= n; i++) if (len = cut(order[i], s)) break
                }
                if (i > n) {
                    out = out substr(s, 1, 1); s = substr(s, 2)
                    continue
                }
                r = order[i]
                s = substr(s, len + 1)
                if (kind[r] != "rel") {
                    out = out label[r]
                } else if (sub(/^\/+/, "", s)) {
                    # `./` where dropping the root would leave no name.
                    if (s !~ /^[A-Za-z0-9._]/) out = out "./"
                } else {
                    out = out (s ~ /^\./ ? "./" : ".")
                }
            }
            print out s
        }'
)
