#!/bin/sh
# review.sh -- the loop-end review's list (#279): everything a /supervise
# run held back for the maintainer, gathered into one list for one
# question. It reads and prints; it pushes, closes, links and posts
# nothing.
#
# A worker commits only (docs/adr/0009), and from #279 a loop goes on over
# its own workers' unpushed commits, so each ticket's push, close, links and
# posts wait until the run ends. This lists them, in this order:
#   ticket #N worker ID: START..END, K commits
#   ticket #N distribution: START..END, K commits   (with :DSTART:DEND)
#   close #N: gh issue close N                       (its capture wrote it)
#   close #N: closed already                         (GitHub reads it closed)
#   close #N: none, its capture wrote no close
#   post K comment #N (worker ID): FILE
#   post K ticket "TITLE" labels L,M (worker ID): FILE
#   superseded comment #N (worker ID): a later worker's comment replaces it
#   link post K under #P (worker ID): post.sh --link <post K's number> --parent P
#   job (worker ID): COMMAND -- NOTE
#
# The findings come from capturing's findings file (mp-capture-findings,
# records.sh), only the lines whose session starts with one of the run's
# worker ids, since the file collects every worker's lines and nothing
# clears it. Each post's body is written to OUT/post-K.md, for post.sh's
# --body-file. Rules:
#   - Comments on one ticket from more than one worker: the comments of
#     the worker that wrote last are offered, the earlier workers' are
#     listed as superseded (a continuation rewrites its first worker's).
#   - A job written twice, by command, is listed once.
#   - A job `gh issue close N` is the close of #N; one for a ticket the run
#     did not build is listed among the closes too. Its state is read
#     (GitHub only), and one already closed reads `closed already`.
#   - A job that links `<new ticket id>` under a parent (capturing's
#     unattended link) is the link of the ticket post whose title its note
#     holds, written by the same worker; without one it is a plain job.
#
# Usage:
#   review.sh --dir DIR --out DIR --ticket N:ID:START:END[:DSTART:DEND]...
#
# --ticket is given once per ticket the run built, in order. Exits 0 with
# the list, 1 on a usage error or a findings line that is not JSON.

set -u
. "$(dirname -- "$0")/records.sh"
. "$(dirname -- "$0")/tracker.sh"
. "$(dirname -- "$0")/ticket.sh"

fail() { printf 'Error: %s\n' "$1" >&2; exit 1; }
need_value() { [ $# -ge 2 ] || fail "$1 needs a value"; }

DIR=""
OUT=""
TICKETS=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dir) need_value "$@"; DIR=$2; shift 2 ;;
        --out) need_value "$@"; OUT=$2; shift 2 ;;
        --ticket) need_value "$@"; TICKETS="$TICKETS$2
"; shift 2 ;;
        --help)
            printf 'Usage: review.sh --dir DIR --out DIR --ticket N:ID:START:END[:DSTART:DEND]...\n'
            exit 0 ;;
        *) fail "unknown option: $1" ;;
    esac
done
[ -n "$DIR" ] || fail "--dir is required"
[ -n "$OUT" ] || fail "--out is required"
[ -n "$TICKETS" ] || fail "--ticket is required, once per ticket the run built"
[ -d "$DIR" ] || fail "not a directory: $DIR"
[ -d "$OUT" ] || fail "not a directory: $OUT"
git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "not a git checkout: $DIR"
backend=$(ticket_backend_of "$DIR")

# The run's tickets, checked before anything prints.
ids=""
nums=""
dist=$(sh "$(dirname -- "$0")/distribution.sh" --dir "$DIR" </dev/null 2>/dev/null) || dist=""
oldIFS=$IFS
IFS='
'
for t in $TICKETS; do
    IFS=:
    set -f
    # shellcheck disable=SC2086
    set -- $t
    set +f
    IFS='
'
    { [ $# = 4 ] || [ $# = 6 ]; } && [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] ||
        fail "--ticket needs N:ID:START:END or N:ID:START:END:DSTART:DEND, not '$t'"
    git -C "$DIR" rev-parse -q --verify "$3^{commit}" >/dev/null && git -C "$DIR" rev-parse -q --verify "$4^{commit}" >/dev/null ||
        fail "--ticket '$t': START and END must be commits in $DIR"
    ids="$ids$2 "
    nums="$nums$1 "
done
IFS=$oldIFS

# The findings, this run's only, as one JSON array.
file=$(records_path "$DIR" mp-capture-findings)
if [ -f "$file" ]; then
    entries=$(jq -c -s --arg ids "$ids" '
        ($ids | split(" ") | map(select(. != ""))) as $ids
        | [to_entries[] | .value + {index: .key}
           | . as $e
           | (first($ids[] as $id | select(($e.session // "") | startswith($id)) | $id) // null) as $w
           | select($w != null) | . + {worker: $w}]' "$file" 2>/dev/null) ||
        fail "the findings file $file holds a line that is not JSON"
else
    entries='[]'
fi

# The ranges.
range_line() { # <label> <repo> <start> <end>
    k=$(git -C "$2" rev-list --count "$3..$4" 2>/dev/null) || k="?"
    if [ "$k" = 1 ]; then w=commit; else w=commits; fi
    printf '%s: %s..%s, %s %s\n' "$1" "$(git -C "$2" rev-parse --short "$3")" "$(git -C "$2" rev-parse --short "$4")" "$k" "$w"
}
IFS='
'
for t in $TICKETS; do
    IFS=:
    set -f
    # shellcheck disable=SC2086
    set -- $t
    set +f
    IFS='
'
    range_line "ticket #$1 worker $2" "$DIR" "$3" "$4"
    if [ $# = 6 ]; then
        if [ -n "$dist" ] && git -C "$dist" rev-parse -q --verify "$5^{commit}" >/dev/null 2>&1; then
            range_line "ticket #$1 distribution" "$dist" "$5" "$6"
        else
            printf 'ticket #%s distribution: %s..%s\n' "$1" "$5" "$6"
        fi
    fi
done
IFS=$oldIFS

# The list, built in jq: closes, posts, superseded comments, links, jobs.
list=$(printf '%s' "$entries" | jq -c --arg nums "$nums" '
    ($nums | split(" ") | map(select(. != ""))) as $nums
    | def close_of: first((.command // "") | capture("^gh issue close \\x27?(?<n>[^ \\x27]+)\\x27?$") | .n) // null;
    def link_of: first((.command // "") | capture("issues/(?<p>[0-9]+)/sub_issues\\x27? +-F +sub_issue_id=<new ticket id>") | .p) // null;
    . as $all
    # Comments: per ticket, the last writing worker wins.
    | ([.[] | select(.kind == "comment")] | group_by(.ticket)
       | map((max_by(.index).worker) as $w | map(. + {superseded: (.worker != $w)}))
       | add // [] | sort_by(.index)) as $comments
    | ([.[] | select(.kind == "ticket")]) as $tickets
    | ([$comments[] | select(.superseded | not)] + $tickets | sort_by(.index)
       | to_entries | map(.value + {post: (.key + 1)})) as $posts
    | ([.[] | select(.kind == "job")] | unique_by(.command) | sort_by(.index)) as $jobs
    | [$jobs[] | select(close_of != null) | {n: close_of}] as $closes
    | ([$nums[] as $n | {kind: "close", n: $n, written: any($closes[]; .n == $n)}]
       + [$closes[] | select(.n as $c | $nums | index($c) | not) | {kind: "close", n: .n, written: true}]
      ) as $closelist
    | $closelist
      + [$posts[] | {kind: "post", post, type: .kind, ticket, title, labels, worker, index}]
      + [$comments[] | select(.superseded) | {kind: "superseded", ticket, worker}]
      + [$jobs[] | select(close_of == null)
         | . as $j | (link_of) as $p
         | (if $p == null then null else
              (first($posts[] | select(.kind == "ticket" and .worker == $j.worker
                                       and (.title as $tt | ($j.note // "") | contains($tt)))) // null)
            end) as $t
         | if $t != null then {kind: "link", post: $t.post, parent: $p, worker}
           else {kind: "job", command, note, worker} end]
    | .[]') || fail "could not read the findings into the list"

printf '%s\n' "$list" | while IFS= read -r row; do
    [ -n "$row" ] || continue
    kind=$(printf '%s' "$row" | jq -r .kind)
    case $kind in
        (close)
            n=$(printf '%s' "$row" | jq -r .n)
            written=$(printf '%s' "$row" | jq -r .written)
            state=""
            if [ "$backend" != local ]; then
                case $n in
                    (*[!0-9]*) ;;
                    (*) state=$(cd "$DIR" && gh issue view "$n" --json state --jq .state </dev/null 2>/dev/null) ;;
                esac
            fi
            if [ "$state" = CLOSED ]; then
                printf 'close #%s: closed already\n' "$n"
            elif [ "$written" = true ]; then
                printf 'close #%s: gh issue close %s\n' "$n" "$n"
            else
                printf 'close #%s: none, its capture wrote no close\n' "$n"
            fi ;;
        (post)
            k=$(printf '%s' "$row" | jq -r .post)
            i=$(printf '%s' "$row" | jq -r .index)
            f="$OUT/post-$k.md"
            printf '%s' "$entries" | jq -j --argjson i "$i" '.[] | select(.index == $i) | .body' >"$f"
            [ -z "$(tail -c 1 "$f")" ] || echo >>"$f"
            printf '%s' "$row" | jq -r --arg f "$f" '
                if .type == "comment" then "post \(.post) comment #\(.ticket) (worker \(.worker)): \($f)"
                else "post \(.post) ticket \(.title | tojson) labels \((.labels // []) | join(",")) (worker \(.worker)): \($f)" end' ;;
        (superseded)
            printf '%s' "$row" | jq -r '"superseded comment #\(.ticket) (worker \(.worker)): a later worker'"'"'s comment replaces it"' ;;
        (link)
            printf '%s' "$row" | jq -r '"link post \(.post) under #\(.parent) (worker \(.worker)): post.sh --link <post \(.post)'"'"'s number> --parent \(.parent)"' ;;
        (job)
            printf '%s' "$row" | jq -r '"job (worker \(.worker)): \(.command)" + (if (.note // "") != "" then " -- \(.note)" else "" end)' ;;
    esac
done
