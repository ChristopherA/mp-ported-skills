#!/bin/sh
# run-start.sh -- sourced by resuming's state.sh and supervise's workers.sh:
# whether the unpushed commits on a checkout's branch are a supervised run
# of one ticket, that run's start (#214), and how many workers it had
# (run_workers, #281).
#
# A supervisor can end between a ticket's zone capture and its continuation,
# or after a continuation that was captured too, leaving the run's commits
# unpushed. Only that supervisor knew the run's start. The run record
# finish.sh posts on the ticket carries it, on its `- outcome: K commits
# after <short sha>` line, so a later session reads it there. A Project with
# a Distribution repo adds ` in the Project repo` after the sha, then that
# repo's count, `, D commits after <short sha> in the Distribution repo`
# (record.sh, #216), and its run can leave commits in either repo (#263).

# run_record_def: jq defs shared by run_start and run_workers, so they read
# record.sh's lines alike. run_records($n; $local) lists the ticket's run
# records, supervised or by hand, oldest first, each as {body, supervised};
# run_outcome reads a supervised record's body as {k, s, dk, ds, held,
# worker} from its first `- outcome:` line, or null when it has none.
run_record_def='
    def run_records($n; $local):
        ($n | gsub("\\."; "\\.")) as $id
        | (if $local == "" then "^\\s*## " else "^\\s*\\*\\*[0-9]{4}-[0-9]{2}-[0-9]{2}\\.\\*\\* +\\*\\*" end) as $lead
        | (if $local == "" then "#" + $id + "(\\D|$)" else $id + "\\.\\*\\*" end) as $tail
        | [.[] | (.body // "") | select(test($lead + "(Supervised|Hand) run of " + $tail))
           | {body: ., supervised: test($lead + "Supervised run of ")}];
    def run_outcome:
        [splits("\r?\n")] as $lines
        | (first($lines[] | capture("^- worker: (?<w>[^ ,]+)") | .w) // "-") as $worker
        | [$lines[] | select(startswith("- outcome: "))
           | (test(", held for review$")) as $held
           | capture("^- outcome: (?<k>no|[0-9]+) commits? after (?<s>[0-9a-f]{7,40})( in the Project repo(, (?<dk>no|[0-9]+) commits? after (?<ds>[0-9a-f]{7,40}) in the Distribution repo)?)?(,|$)")
           | . + {held: $held, worker: $worker}]
        | first // null;'

# run_start <dir> <ticket> <comments json> [<distribution repo>]: the full
# sha of the run's start when the newest run record on the ticket (comments
# json, oldest first, as gh api lists them) is a supervised run of that
# ticket with commits, and the commits on <dir>'s HEAD that no remote holds
# are exactly the K commits after its start. Prints nothing and exits 1
# otherwise: a hand run's record, a `no commits` record, a record of another
# ticket, a start not in the repo, or a commit made after the record or
# outside its range.
#
# A record whose outcome line ends `, held for review` (record.sh, #280) is
# of a ticket that finished: its capture wrote the close, which waits for the
# loop-end review. Its commits are held for that review, not left to
# continue, so a second line follows the start: `review <worker> <end>`,
# the worker id from the record's `- worker:` line (`-` when it has none)
# and the full sha of the run's last commit; with a Distribution repo, that
# repo's after it. A loop holds every ticket's commits for one review, so a
# held run's K commits may be only the first of the unpushed ones, with a
# later held ticket's after them: its end is then the K-th commit after its
# start, not HEAD (run_start_repo).
#
# With a Distribution repo, prints `<start> <distribution start>`, both full
# shas, and the record must account for the unpushed commits in both repos,
# each by its own range, with commits in at least one: the Project's count
# may be `no commits`. A record that names no Distribution start (one that
# did not count that repo) accounts for it only when it holds no unpushed
# commits, and its start is then the repo's HEAD.
#
# On a Local Markdown tracker (#235) the ticket is `<feature-slug>#<NN>`, and
# its comments are the ticket file's comment blocks, a record opening
# `**YYYY-MM-DD.** **Supervised run of <id>.**` (park.sh's local_run_record).
# There finish.sh commits each record to the ticket file, and the
# supervisor's posts and closes are commits too, so newer commits that
# change only .scratch/ may follow the K in the Project repo.
run_start() {
    case $2 in
        (*'#'*) run_start_local=1 ;;
        (*) run_start_local= ;;
    esac
    run_start_out=$(printf '%s' "$3" | jq -r --arg n "$2" --arg local "$run_start_local" "$run_record_def"'
        run_records($n; $local) | last // empty | select(.supervised)
        | .body | run_outcome // empty
        | "\(.k) \(.s) \(.dk // "-") \(.ds // "-") \(if .held then "held" else "-" end) \(.worker)"' 2>/dev/null) || return 1
    [ -n "$run_start_out" ] || return 1
    set -- "$1" "$2" "$3" "${4:-}" $run_start_out
    run_start_held=$9 run_start_worker=${10}
    [ "$5" = no ] && run_start_k=0 || run_start_k=$5
    if [ -z "$4" ]; then
        [ "$run_start_k" -gt 0 ] || return 1
        run_start_repo "$1" "$6" "$run_start_k" "$run_start_local" || return 1
        if [ "$run_start_held" = - ]; then
            printf '%s\n' "$run_start_sha"
        else
            printf '%s\nreview %s %s\n' "$run_start_sha" "$run_start_worker" "$run_start_end"
        fi
        return 0
    fi
    run_start_repo "$1" "$6" "$run_start_k" "$run_start_local" || return 1
    run_start_psha=$run_start_sha run_start_pend=$run_start_end
    if [ "$8" = - ]; then
        run_start_dk=0
        run_start_repo "$4" HEAD 0 || return 1
    else
        [ "$7" = no ] && run_start_dk=0 || run_start_dk=$7
        run_start_repo "$4" "$8" "$run_start_dk" || return 1
    fi
    [ $((run_start_k + run_start_dk)) -gt 0 ] || return 1
    printf '%s %s\n' "$run_start_psha" "$run_start_sha"
    [ "$run_start_held" = - ] ||
        printf 'review %s %s %s\n' "$run_start_worker" "$run_start_pend" "$run_start_end"
}

# run_start_repo <dir> <start> <count> [local]: sets run_start_sha, the full
# sha of <start>, and run_start_end, the run's last commit, for one repo.
# Unheld, the run's <count> commits must be all the unpushed ones
# (run_start_exact), and the end is HEAD. Held (run_start_held), they may be
# only the first <count> of them (run_start_prefix): a loop holds every
# ticket's commits for one review, so a later held ticket's may follow (#280).
run_start_repo() {
    if run_start_sha=$(run_start_exact "$@"); then
        run_start_end=$(git -C "$1" rev-parse HEAD) || return 1
    elif [ "$run_start_held" != - ] && run_start_sha=$(run_start_prefix "$1" "$2" "$3"); then
        run_start_end=$(git -C "$1" rev-list --reverse --first-parent "$run_start_sha..HEAD" | sed -n "${3}p")
        [ "$3" -gt 0 ] || run_start_end=$run_start_sha
        [ -n "$run_start_end" ] || return 1
    else
        return 1
    fi
}

# run_start_prefix <dir> <start> <count>: the full sha of <start> in <dir>
# when the commits after it on HEAD are exactly the ones no remote holds,
# more than <count> of them, in one line of first parents; exits 1
# otherwise.
run_start_prefix() {
    run_start_full=$(git -C "$1" rev-parse -q --verify "$2^{commit}" 2>/dev/null) || return 1
    run_start_range=$(git -C "$1" rev-list "$run_start_full..HEAD" 2>/dev/null | sort) || return 1
    run_start_unpushed=$(git -C "$1" rev-list HEAD --not --remotes 2>/dev/null | sort) || return 1
    [ "$run_start_range" = "$run_start_unpushed" ] || return 1
    run_start_line=$(git -C "$1" rev-list --first-parent "$run_start_full..HEAD" 2>/dev/null | sort) || return 1
    [ "$run_start_range" = "$run_start_line" ] || return 1
    [ "$(printf '%s' "$run_start_range" | grep -c '^')" -gt "$3" ] || return 1
    printf '%s\n' "$run_start_full"
}

# run_start_exact <dir> <start> <count> [local]: the full sha of <start> in
# <dir> when the commits after it on HEAD are exactly the <count> that no
# remote holds; exits 1 otherwise. With `local` set, newer commits that
# change only .scratch/ may follow the <count>.
run_start_exact() {
    run_start_full=$(git -C "$1" rev-parse -q --verify "$2^{commit}" 2>/dev/null) || return 1
    run_start_range=$(git -C "$1" rev-list "$run_start_full..HEAD" 2>/dev/null | sort) || return 1
    run_start_unpushed=$(git -C "$1" rev-list HEAD --not --remotes 2>/dev/null | sort) || return 1
    [ "$run_start_range" = "$run_start_unpushed" ] || return 1
    run_start_n=$(printf '%s' "$run_start_range" | grep -c '^')
    [ "$run_start_n" -ge "$3" ] || return 1
    if [ "$run_start_n" -gt "$3" ]; then
        [ -n "${4:-}" ] || return 1
        for run_start_c in $(git -C "$1" rev-list --max-count=$((run_start_n - $3)) HEAD 2>/dev/null); do
            run_start_paths=$(git -C "$1" diff-tree --no-commit-id --name-only -r "$run_start_c" 2>/dev/null) || return 1
            [ -n "$run_start_paths" ] || return 1
            ! printf '%s\n' "$run_start_paths" | grep -qv '^\.scratch/' || return 1
        done
    fi
    printf '%s\n' "$run_start_full"
}

# The most workers a ticket's run gets (#281): a ticket continues while each
# worker adds commits, and the fourth worker's capture ends its run.
RUN_WORKERS_MAX=4

# run_workers <ticket> <comments json>: the ticket's newest run as one of
# `continue W`, `stalled W` or `capped W`, W the workers it had (#281). Its
# workers are the newest supervised run records on the ticket (comments
# json, oldest first) whose outcome line names the newest one's start, back
# to a hand run's record, a record with another start or none. Each record
# counts the commits since that start, the Distribution repo's added in, so
# the newest worker added commits when its count is above the record's
# before it (the first worker's: above none). On a Local Markdown tracker
# finish.sh commits each record to the ticket file after record.sh counted,
# so the count after it is one higher with no work: there the newest worker
# added commits when its count is above the one before plus one. `capped`
# when W reached RUN_WORKERS_MAX, else `stalled` when the newest worker
# added none, else `continue`. Prints nothing and exits 1 when the newest
# run record on the ticket is no supervised run with a start.
run_workers() {
    case $1 in
        (*'#'*) run_workers_local=1 ;;
        (*) run_workers_local= ;;
    esac
    run_workers_out=$(printf '%s' "$2" | jq -r --arg n "$1" --arg local "$run_workers_local" \
        --argjson max "$RUN_WORKERS_MAX" "$run_record_def"'
        def commits: if . == null or . == "no" then 0 else tonumber end;
        [run_records($n; $local) | reverse[]
         | (if .supervised then .body | run_outcome else null end) as $o
         | if $o == null then {start: null}
           else {start: $o.s, count: (($o.k | commits) + ($o.dk | commits))} end]
        | select(length > 0 and .[0].start != null)
        | .[0].start as $start
        | (first(range(length) as $i | select(.[$i].start != $start) | $i) // length) as $w
        | (if $w > 1 then .[1].count + (if $local == "" then 0 else 1 end) else 0 end) as $before
        | if $w >= $max then "capped \($w)"
          elif .[0].count > $before then "continue \($w)"
          else "stalled \($w)" end' 2>/dev/null) || return 1
    [ -n "$run_workers_out" ] || return 1
    printf '%s\n' "$run_workers_out"
}
