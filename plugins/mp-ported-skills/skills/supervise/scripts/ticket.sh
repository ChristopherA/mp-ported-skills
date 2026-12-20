#!/bin/sh
# ticket.sh -- sourced by supervise's scripts: a ticket's id, and on a Local
# Markdown tracker its file, read and written (#235). One copy of the id
# forms and of the file edits, so launch.sh, step.sh, record.sh, finish.sh,
# post.sh and close.sh cannot disagree on them.
#
# On GitHub a ticket is an issue number, `56`, written `#56`. On Local
# Markdown (docs/agents/issue-tracker.md, tracker_backend) it is
# `<feature-slug>#<NN>`, the file .scratch/<feature-slug>/issues/<NN>-<slug>.md,
# NN as the file names it (`api#02`). A tracker write there is an edit of
# that file and a commit scoped to it. Each comment under `## Comments`
# opens with a bold date, `**YYYY-MM-DD.**`, and holds no `#`-heading,
# since a `##` heading would end the section (park.sh's park_local_def
# reads them).
#
# Needs tracker.sh sourced first, for ticket_backend_of.

# ticket_kind <id>: prints `github` for an issue number, `local` for a
# `<feature-slug>#<NN>` id; fails on anything else. The slug starts with a
# letter or digit and holds only letters, digits, `.`, `_` and `-`.
ticket_kind() {
    case $1 in
        ('' | *'
'*) return 1 ;;
        (*[!0-9]*) ;;
        (*) echo github; return 0 ;;
    esac
    ticket_kind_slug=${1%%#*} ticket_kind_nn=${1#*#}
    [ "$ticket_kind_slug" != "$1" ] || return 1
    case $ticket_kind_nn in ('' | *[!0-9]*) return 1 ;; esac
    case $ticket_kind_slug in
        ('' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) return 1 ;;
    esac
    echo local
}

# ticket_ref <id>: the id as a step or a message names it, `#56` or `api#02`.
ticket_ref() {
    case $1 in
        (*[!0-9]*) printf '%s\n' "$1" ;;
        (*) printf '#%s\n' "$1" ;;
    esac
}

# ticket_key <id>: the id as a branch name carries it, `56` or `api-02`, so
# a parked branch reads `parked-56` or `parked-api-02`, with no `#` for a
# shell to read as a comment.
ticket_key() { printf '%s\n' "$1" | tr '#' '-'; }

# ticket_backend_of <dir>: the backend DIR's repo names in its working
# tree's docs/agents/issue-tracker.md, as resuming's state.sh reads it.
ticket_backend_of() {
    ticket_backend_top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || { echo none; return 0; }
    tracker_backend "$ticket_backend_top/docs/agents/issue-tracker.md"
}

# ticket_check <backend> <id>: succeeds when the id is the backend's form.
# Prints the reason when it is not, for the caller's error: `other` and
# `none` take no ticket at all.
ticket_check() {
    ticket_check_kind=$(ticket_kind "$2") || ticket_check_kind=bad
    case $1 in
        (github) [ "$ticket_check_kind" = github ] && return 0
            echo "an issue number, not '$2'" ;;
        (local) [ "$ticket_check_kind" = local ] && return 0
            echo "a Local Markdown id, <feature-slug>#<NN>, not '$2'" ;;
        (none) echo "a tracker: docs/agents/issue-tracker.md is missing" ;;
        (*) echo "a GitHub or Local Markdown tracker: docs/agents/issue-tracker.md names another backend ($1)" ;;
    esac
    return 1
}

# ticket_file <top> <id>: the ticket file's path relative to top, the one
# file .scratch/<slug>/issues/<NN>-*.md. Fails, printing why, when there is
# none or more than one.
ticket_file() {
    ticket_file_slug=${2%%#*} ticket_file_nn=${2#*#}
    ticket_file_n=0 ticket_file_path=""
    for ticket_file_f in "$1/.scratch/$ticket_file_slug/issues/$ticket_file_nn"-*.md; do
        [ -f "$ticket_file_f" ] || continue
        ticket_file_n=$((ticket_file_n + 1)) ticket_file_path=${ticket_file_f#"$1"/}
    done
    case $ticket_file_n in
        (1) printf '%s\n' "$ticket_file_path" ;;
        (0) echo "no ticket file .scratch/$ticket_file_slug/issues/$ticket_file_nn-*.md"; return 1 ;;
        (*) echo "$ticket_file_n ticket files match .scratch/$ticket_file_slug/issues/$ticket_file_nn-*.md"; return 1 ;;
    esac
}

# ticket_number_file <top> <slug> <number>: the file of the ticket a
# `Part of:` or `Blocked by:` number names in the folder, relative to top.
# The number is read from its leading digits (`3`, `03` or `03-three`), and
# matched by value, leading zeros dropped, as resuming's state.sh resolves
# it. Fails, printing why, on no number, no file or more than one.
ticket_number_file() {
    ticket_num_n=$(printf '%s' "$3" | sed -n 's/^[[:space:]]*\([0-9][0-9]*\).*/\1/p' | sed 's/^0*//')
    [ -n "$(printf '%s' "$3" | sed -n '/^[[:space:]]*[0-9]/p')" ] || { echo "not a ticket number: $3"; return 1; }
    ticket_num_n=${ticket_num_n:-0} ticket_num_count=0 ticket_num_path=""
    for ticket_num_f in "$1/.scratch/$2/issues/"[0-9]*-*.md; do
        [ -f "$ticket_num_f" ] || continue
        ticket_num_k=${ticket_num_f##*/}; ticket_num_k=${ticket_num_k%%-*}
        case $ticket_num_k in (*[!0-9]*) continue ;; esac
        ticket_num_k=$(printf '%s\n' "$ticket_num_k" | sed 's/^0*//')
        [ "${ticket_num_k:-0}" = "$ticket_num_n" ] || continue
        ticket_num_count=$((ticket_num_count + 1)) ticket_num_path=${ticket_num_f#"$1"/}
    done
    case $ticket_num_count in
        (1) printf '%s\n' "$ticket_num_path" ;;
        (0) echo "no ticket $2#$ticket_num_n in .scratch/$2/issues/"; return 1 ;;
        (*) echo "$ticket_num_count ticket files in .scratch/$2/issues/ are number $ticket_num_n"; return 1 ;;
    esac
}

# ticket_title <file>: the text of its first `# ` line.
ticket_title() { sed -n '/^# /{s/^# *//;s/[[:space:]]*$//;p;q;}' "$1"; }

# ticket_header_keys: the header keys a Local Markdown ticket defines, as an
# alternation for awk and jq (#306). A ticket's header block runs from its
# title to the first non-blank line that is not a header line `Key: value`
# (any key but Priority, the body's line), and blank lines inside it are
# skipped; but past a blank line only one of these keys continues the
# block, so a body paragraph that opens `Word:` is not read as a header.
# ticket_header, ticket_set_header and resuming's state.sh (local_rows_def)
# all read the block by this rule.
ticket_header_keys='Status|Labels|Blocked by|Part of|Closed|Type'

# ticket_header <file> <key>: the value of the header line `<key>: ...` in
# the header block, as state.sh's local_rows_def reads it; prints nothing
# when it has none.
ticket_header() {
    awk -v key="$2" -v keys="$ticket_header_keys" '
        ph == "" { if ($0 ~ /^# /) ph = "pre"; next }
        /^##[[:space:]]+Comments[[:space:]]*$/ { exit }
        match($0, /^[A-Z][A-Za-z -]*:/) {
            k = substr($0, 1, RLENGTH - 1)
            if (k != "Priority" && (ph != "gap" || k ~ ("^(" keys ")$"))) {
                ph = "head"
                if (k == key) { v = substr($0, RLENGTH + 1); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v); print v; exit }
                next
            }
        }
        /^[[:space:]]*$/ { if (ph == "head") ph = "gap"; if (ph == "pre" || ph == "gap") next }
        { exit }' "$1"
}

# ticket_set_header <file> <key> [value]: sets the header line to value,
# where it stands in the header block, or right after the block's last
# header line when it has none; removes it with no value.
ticket_set_header() {
    ticket_set_tmp=$(mktemp) || return 1
    awk -v key="$2" -v val="${3-}" -v set="$#" -v keys="$ticket_header_keys" '
        function put() { if (set == 3 && !done) print key ": " val; done = 1 }
        function flush() { printf "%s", held; held = "" }
        ph == "" { print; if ($0 ~ /^# /) ph = "pre"; next }
        ph == "rest" { print; next }
        match($0, /^[A-Z][A-Za-z -]*:/) && $0 !~ /^##/ {
            k = substr($0, 1, RLENGTH - 1)
            if (k != "Priority" && (ph != "gap" || k ~ ("^(" keys ")$"))) {
                # A removed line past a blank line takes the blank lines
                # after it along, so the ones held before it stand alone.
                if (k == key && set != 3 && held != "") { dropping = 1; next }
                flush(); ph = "head"; dropping = 0
                if (k == key) { put(); next }
                print; next
            }
        }
        /^[[:space:]]*$/ && ph == "pre" { print; next }
        /^[[:space:]]*$/ && (ph == "head" || ph == "gap") { ph = "gap"; if (!dropping) held = held $0 "\n"; next }
        { put(); flush(); ph = "rest"; print }
        END { if (ph != "rest") { put(); flush() } }' "$1" >"$ticket_set_tmp" &&
        cat "$ticket_set_tmp" >"$1"
    ticket_set_rc=$?
    rm -f "$ticket_set_tmp"
    return $ticket_set_rc
}

# ticket_comments <file>: each comment block under `## Comments`, the text
# from one `**YYYY-MM-DD.**` line to the next, one JSON string a line.
ticket_comments() {
    awk '
        /^##[[:space:]]+Comments[[:space:]]*$/ { on = 1; next }
        on' "$1" | jq -Rs '
        split("\n") | reduce .[] as $l ([];
            if ($l | test("^\\*\\*[0-9]{4}-[0-9]{2}-[0-9]{2}\\.\\*\\*")) then . + [$l]
            elif length > 0 then .[-1] += "\n" + $l else . end)
        | map(sub("\\s+$"; "")) | .[]'
}

# ticket_append <file> <block file>: appends the block under `## Comments`,
# which it adds at the end when the file has none, a blank line before it.
ticket_append() {
    [ -z "$(tail -c 1 "$1")" ] || printf '\n' >>"$1"
    grep -q '^##[[:space:]]*Comments[[:space:]]*$' "$1" || printf '\n## Comments\n' >>"$1"
    { printf '\n'; cat "$2"; } >>"$1"
    [ -z "$(tail -c 1 "$1")" ] || printf '\n' >>"$1"
}

# ticket_comment_block <date> <body file> <out file>: the body as a comment,
# its first line opening `**<date>.** `.
ticket_comment_block() {
    { printf '**%s.** ' "$1"; cat "$2"; } >"$3"
}

# ticket_heading_line <body file>: the number of the body's first line that
# is a #-heading, a run of `#` then a space or the line end, which would end
# the `## Comments` section; prints nothing when it has none. A line such as
# `#12 landed` is no heading.
ticket_heading_line() {
    grep -nE '^#+([[:space:]]|$)' "$1" | head -n 1 | cut -d: -f1
}

# ticket_new_path <top> <slug> <title>: the path, relative to top, of a new
# ticket file .scratch/<slug>/issues/<NN>-<title slug>.md at the folder's
# next free NN, two digits at least, numbers restarting at 01 per folder.
ticket_new_path() {
    ticket_new_last=0
    for ticket_new_f in "$1/.scratch/$2/issues/"[0-9]*-*.md; do
        [ -f "$ticket_new_f" ] || continue
        ticket_new_n=${ticket_new_f##*/}; ticket_new_n=${ticket_new_n%%-*}
        case $ticket_new_n in (*[!0-9]*) continue ;; esac
        ticket_new_n=$(printf '%s\n' "$ticket_new_n" | sed 's/^0*//'); ticket_new_n=${ticket_new_n:-0}
        [ "$ticket_new_n" -le "$ticket_new_last" ] || ticket_new_last=$ticket_new_n
    done
    ticket_new_slug=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9][^a-z0-9]*/-/g; s/^-//; s/-$//' | cut -c 1-50 | sed 's/-$//')
    printf '.scratch/%s/issues/%02d-%s.md\n' "$2" $((ticket_new_last + 1)) "${ticket_new_slug:-ticket}"
}

# ticket_commit <top> <path> <message>: commits that one path in top, staged
# first so a new file is taken. The commit signs as the repo's config says
# (commit.gpgsign), with a Signed-off-by line. Prints the commit's short sha.
ticket_commit() {
    git -C "$1" add -- "$2" &&
        git -C "$1" commit -q -s -m "$3" -- "$2" </dev/null &&
        git -C "$1" rev-parse --short HEAD
}
