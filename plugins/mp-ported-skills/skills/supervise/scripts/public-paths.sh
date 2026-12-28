#!/bin/sh
# public-paths.sh -- sourced by record.sh: rewrite the maintainer's local
# paths in a text that is posted on a ticket (#348), so a reader can place
# each file and none shows the home folder's user name or layout.
#
#   in a repo added with label `.`   relative to its root: `docs/x.md`, and
#                                    the root itself `.`
#   in a repo added with LABEL       LABEL/docs/x.md, such as owner/name
#   in $CLAUDE_CONFIG_DIR            $CLAUDE_CONFIG_DIR/rules/x.md
#   elsewhere in $HOME               ~/x
# and the home path as Claude Code writes it in a folder name
# (projects/-Users-name-Workspace-x) starts `~` too. The longest path that
# matches wins, so a repo in the home folder reads as the repo. Any other
# absolute path (/usr/bin/git, /tmp/x) is left as it is: it names nobody, and
# a slash command (/implement) looks the same. close.sh's public_text is not
# this: it keeps no part of a path, only a label.
#
# Usage, from a script that has sourced own-repo.sh:
#   public_paths_repo . "$PROJECT"
#   public_paths_repo owner/name "$dist"
#   public_paths <text >public

public_paths_roots=""

# public_paths_add <kind> <label> <path>: one more root, as given, resolved,
# without macOS's /private, and with a space or the like escaped for the
# shell. kind is rel, dir or home, as the awk below reads them; the first
# root added wins over an equal one. A relative path or `/` is no root.
public_paths_add() {
    public_paths_real=$(CDPATH= cd -- "$3" 2>/dev/null && pwd -P)
    for public_paths_p in "${3%/}" "$public_paths_real" "${public_paths_real#/private}"; do
        case $public_paths_p in /?*) ;; *) continue ;; esac
        public_paths_esc=$(printf '%s\n' "$public_paths_p" | sed 's/[][ ()&;!$"*?<>|{}'\'']/\\&/g')
        public_paths_roots="$public_paths_roots$1	$2	$public_paths_p
$1	$2	$public_paths_esc
"
    done
}

# public_paths_repo <label> <dir>: the repo <dir> is in, by its top, by each
# of its worktrees, and by <dir> itself when that is a symlink to its top.
public_paths_repo() {
    public_paths_kind=dir
    [ "$1" != . ] || public_paths_kind=rel
    ! own_repo_top "$2" >/dev/null || public_paths_add "$public_paths_kind" "$1" "$2"
    public_paths_tops=$(git -C "$2" rev-parse --show-toplevel 2>/dev/null
        git -C "$2" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
    while IFS= read -r public_paths_top; do
        [ -z "$public_paths_top" ] || public_paths_add "$public_paths_kind" "$1" "$public_paths_top"
    done <<END
$public_paths_tops
END
}

# public_paths: stdin with each such path rewritten. Reads the roots added,
# CLAUDE_CONFIG_DIR and HOME. A subshell, so the last two are added once
# however often it is called.
public_paths() (
    [ -z "${CLAUDE_CONFIG_DIR:-}" ] || public_paths_add dir "\$CLAUDE_CONFIG_DIR" "$CLAUDE_CONFIG_DIR"
    [ -z "${HOME:-}" ] || public_paths_add home "~" "$HOME"
    PUBLIC_PATHS_ROOTS=$public_paths_roots
    export PUBLIC_PATHS_ROOTS
    # Bytes, not characters: a cut in the middle of one must not stop awk.
    LC_ALL=C awk '
        function add(k, l, p) { n++; kind[n] = k; label[n] = l; path[n] = p }
        # ends(s): whether a path name ends before s, the text after it. A
        # dot ends it at the end of a sentence, not in `repo.git`.
        function ends(s) { return s !~ /^([A-Za-z0-9_-]|\.[A-Za-z0-9_-])/ }
        # fits(r, before, after): whether root r is a path here, between the
        # character before and the text after. The home folder is taken
        # after any character (-I/Users/name/x), as leaving it would show
        # it; for another root those read as the end of a longer path.
        function fits(r, before, after) {
            if (kind[r] == "folder") return after !~ /^[A-Za-z0-9]/
            if (!ends(after)) return 0
            if (kind[r] == "home") return 1
            return before !~ /[A-Za-z0-9._~\/-]/ && after !~ /^[\\@+~]/
        }
        # cut(r, s): how much of the home path r starts s when the text was
        # cut inside the user name (`/Users/na..."`), else 0.
        function cut(r, s,    k, sep) {
            if (kind[r] != "home" && kind[r] != "folder") return 0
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
                # As a folder name: every other character a dash.
                if (f[1] == "home" && p ~ /^\/.+\//) {
                    gsub(/[^A-Za-z0-9]/, "-", p)
                    add("folder", f[2], p)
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
            s = $0; out = ""; before = ""
            while (match(s, /[\/-]/)) {
                if (RSTART > 1) {
                    before = substr(s, RSTART - 1, 1)
                    out = out substr(s, 1, RSTART - 1)
                    s = substr(s, RSTART)
                }
                for (i = 1; i <= n; i++) {
                    r = order[i]
                    len = length(path[r])
                    if (substr(s, 1, len) == path[r] && fits(r, before, substr(s, len + 1))) break
                }
                if (i > n) {
                    for (i = 1; i <= n; i++) if (len = cut(order[i], s)) break
                }
                if (i > n) {
                    before = substr(s, 1, 1); out = out before; s = substr(s, 2)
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
                before = "x"
            }
            print out s
        }'
)
