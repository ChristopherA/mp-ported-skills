#!/bin/sh
# resuming.test.sh -- tests for the resuming skill's state.sh.
#
# Runs state.sh against a scratch repo with a bare origin and a fake `gh` on
# PATH that serves fixture JSON: no issue-tracker config, `gh` failing (report
# says unreached), a hung `gh` (report says timed out within its budget), each
# of the seven weighing cases, a ticket labelled in-motion or parked, the next
# child of an in-motion parent, the queue a /supervise --loop would run and a
# reorder that would lengthen it, the /supervise --loop offer beside
# /implement (with a fake `claude` serving `claude agents`), what each ready
# ticket unblocks, a Distribution repo's git work and one that cannot be
# read, and label strings read from triage-labels.md. Also checks that no
# plugin hook runs state.sh. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/resuming.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
state="$root/plugins/mp-ported-skills/skills/resuming/scripts/state.sh"
hooks="$root/plugins/mp-ported-skills/hooks/hooks.json"
work=$(mktemp -d)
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
has() { # <name> <needle> <haystack>
    case $3 in *"$2"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  missing: %s\n  in: %s\n' "$1" "$2" "$3" ;; esac
}
next() { printf '%s\n' "$1" | sed -n 's/^next: //p'; }
runner() { printf '%s\n' "$1" | sed -n 's/^runner-up: //p'; }
line_of() { printf '%s\n' "$1" | sed -n "s/^$2: //p"; }
ideas="/grill-with-docs on a new idea, or /improve-codebase-architecture (you type these; they are user-invoked)"
case7_later="7 nothing else in motion: $ideas"

# --- fake gh ----------------------------------------------------------------
mkdir -p "$work/bin" "$work/gh"
cat >"$work/bin/gh" <<'EOF'
#!/bin/sh
[ -n "${FAKE_GH_SLEEP:-}" ] && sleep "$FAKE_GH_SLEEP"
[ -n "${FAKE_GH_FAIL:-}" ] && { echo "gh: not logged in" >&2; exit 1; }
[ -n "${FAKE_GH_LOG:-}" ] && printf '%s\n' "$*" >>"$FAKE_GH_LOG"
case "$1 $2" in
    "api user") echo '{"login":"me"}' ;;
    "api "*/issues/comments*)
        # Every ticket's comments, one page per ticket; page 2 on only with
        # --paginate, printed as gh prints pages.
        [ -f "$FAKE_GH/all-comments.fail" ] && exit 1
        case $2 in *since=20[0-9][0-9]-*T*Z*) ;; *) exit 1 ;; esac
        for f in "$FAKE_GH"/comments-[0-9]*.json; do
            [ -f "$f" ] || continue
            n=${f##*/comments-}; n=${n%%.*}
            jq -c --arg n "$n" 'map(. + {issue_url: "https://api.github.com/repos/me/proj/issues/\($n)"})' "$f"
            case " $* " in *" --paginate "*) ;; *) break ;; esac
        done ;;
    "api "*/comments*) n=${2%/comments*}; n=${n##*/}
        [ -f "$FAKE_GH/comments-$n.fail" ] && exit 1
        cat "$FAKE_GH/comments-$n.json"
        case " $* " in *" --paginate "*)
            if [ -f "$FAKE_GH/comments-$n.page2.json" ]; then cat "$FAKE_GH/comments-$n.page2.json"; fi ;; esac ;;
    "api "*/sub_issues*) n=${2%/sub_issues*}; n=${n##*/}
        [ -f "$FAKE_GH/sub-$n.fail" ] && exit 1
        if [ -f "$FAKE_GH/sub-$n.json" ]; then cat "$FAKE_GH/sub-$n.json"; else echo '[]'; fi
        # A second page, served only with --paginate, printed as gh prints
        # pages: one array after another.
        case " $* " in *" --paginate "*)
            if [ -f "$FAKE_GH/sub-$n.page2.json" ]; then cat "$FAKE_GH/sub-$n.page2.json"; fi ;; esac ;;
    "api "*/dependencies/blocked_by*) n=${2%/dependencies*}; n=${n##*/}; cat "$FAKE_GH/deps-$n.json"
        case " $* " in *" --paginate "*)
            if [ -f "$FAKE_GH/deps-$n.page2.json" ]; then cat "$FAKE_GH/deps-$n.page2.json"; fi ;; esac ;;
    "api "*/events*) n=${2%/events*}; n=${n##*/}
        [ -f "$FAKE_GH/events-$n.fail" ] && exit 1
        if [ -f "$FAKE_GH/events-$n.json" ]; then cat "$FAKE_GH/events-$n.json"; else echo '[]'; fi ;;
    "api repos/"*/issues/[0-9]*) r=${2#repos/}; f="$FAKE_GH/ext-$(printf '%s' "$r" | tr / -).json"
        [ -f "$f" ] || exit 1
        cat "$f" ;;
    "api "*/issues*) cat "$FAKE_GH/issues.json"
        case " $* " in *" --paginate "*)
            if [ -f "$FAKE_GH/issues.page2.json" ]; then cat "$FAKE_GH/issues.page2.json"; fi ;; esac ;;
    "pr list") cat "$FAKE_GH/prs.json" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"
cat >"$work/bin/claude" <<'EOF'
#!/bin/sh
# Serves `claude agents --json --all` from a fixture; anything else fails.
[ "$*" = "agents --json --all" ] || exit 1
[ -n "${FAKE_CLAUDE_FAIL:-}" ] && { echo "claude: failed" >&2; exit 1; }
cat "$FAKE_GH/agents.json"
EOF
chmod +x "$work/bin/claude"
PATH="$work/bin:$PATH"
export FAKE_GH="$work/gh"
printf '[]' >"$FAKE_GH/agents.json"
# state.sh reads `claude agents`; never let it reach the real one.
[ "$(command -v claude)" = "$work/bin/claude" ] || { echo "FAIL fake claude is not first on PATH"; exit 1; }
unset FAKE_GH_FAIL FAKE_GH_LOG FAKE_CLAUDE_FAIL FAKE_GH_SLEEP MP_RESUME_BUDGET CLAUDE_PROJECT_DIR CLAUDE_CODE_SESSION_ATTENDED 2>/dev/null || true
# The profile state.sh reads a Distribution repo's trust from (#270); its
# .claude.json is written once that repo exists.
rcfg="$work/rcfg"
mkdir -p "$rcfg"
rcfg=$(CDPATH= cd -- "$rcfg" && pwd -P)
CLAUDE_CONFIG_DIR=$rcfg
export CLAUDE_CONFIG_DIR

issues() { printf '%s' "$1" >"$FAKE_GH/issues.json"; }
prs() { printf '%s' "$1" >"$FAKE_GH/prs.json"; }
# issue <n> <labels csv> [blocked_by] [body]; every issue is in me/proj, and a
# blocker fixture names other/lib for a ticket in another repo. Its id, which
# a sub-issue reorder names, is 1000 + n.
issue() {
    jq -nc --argjson n "$1" --arg l "$2" --argjson d "${3:-0}" --arg b "${4:-}" \
        '{id: (1000 + $n), number: $n, title: "t\($n)", body: $b, comments: 0, state: "open",
          repository_url: "https://api.github.com/repos/me/proj",
          labels: ($l | split(",") | map(select(. != "") | {name: .})),
          issue_dependencies_summary: {blocked_by: $d}}'
}
list() { printf '%s\n' "$@" | jq -sc .; }

# --- scratch repo -----------------------------------------------------------
git init -q --bare "$work/origin.git"
proj="$work/proj"
git init -q -b main "$proj"
mkdir -p "$proj/docs/agents"
cp "$root/docs/agents/issue-tracker.md" "$root/docs/agents/triage-labels.md" "$proj/docs/agents/"
g() { git -C "$proj" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
g add -A
g commit -qm init
g remote add origin "$work/origin.git"
g push -qu origin main
g remote set-head origin main
run() { sh "$state" "$@" "$proj" </dev/null 2>&1; }

# --- no session-start hook --------------------------------------------------
check "no hook runs state.sh" "0" \
    "$(jq '[.hooks[][].hooks[].command | select(test("state\\.sh"))] | length' "$hooks")"

# --- the frontier rule, written once (#208) --------------------------------
# Every single-quoted string in state.sh (its jq programs and defs), with the
# line it starts on, one per record, newlines as spaces. Tracks the shell's
# quoting: comments, double quotes and $( ) inside them, so an apostrophe in
# a comment or in double quotes opens no string.
jq_texts() {
    awk '
    { text = text $0 "\n" }
    END {
        n = length(text); line = 1; top = 0; st[0] = "N"; depth[0] = 0; prev = "\n"
        for (i = 1; i <= n; i++) {
            c = substr(text, i, 1); s = st[top]
            if (s == "S") {
                if (c == "\047") { top--; gsub(/\n/, " ", buf); print start "\t" buf; buf = "" }
                else buf = buf c
            } else if (c == "\\") { i++; if (substr(text, i, 1) == "\n") line++; c = "x" }
            else if (s == "D") {
                if (c == "\"") top--
                else if (c == "$" && substr(text, i + 1, 1) == "(") { i++; st[++top] = "N"; depth[top] = 0 }
            } else {
                if (c == "\047") { st[++top] = "S"; start = line; buf = "" }
                else if (c == "\"") st[++top] = "D"
                else if (c == "#" && (prev == " " || prev == "\n" || prev == "\t" || prev == ";")) {
                    while (i < n && substr(text, i + 1, 1) != "\n") i++
                }
                else if (c == "$" && substr(text, i + 1, 1) == "(") { i++; st[++top] = "N"; depth[top] = 0 }
                else if (c == "(") depth[top]++
                else if (c == ")") { if (depth[top] > 0) depth[top]--; else if (top > 0) top-- }
            }
            if (c == "\n") line++
            prev = c
        }
    }' "$1"
}
# The strings that test both blockers (.dep, body blockers or links) and the
# parked label, by the variable each is assigned to (or its def). Only the
# shared def may; the unblocks targets and the hand-work list each add a
# filter of their own and are not copies of the rule.
frontier_copies() {
    jq_texts "$1" | while IFS="$(printf '\t')" read -r at body; do
        case $body in *parked*) ;; *) continue ;; esac
        case $body in *.dep*|*.line*|*links*|*.by*) ;; *) continue ;; esac
        name=$(sed -n "${at}p" "$1" | sed -n 's/^[[:space:]]*\([a-z_]*\)=.*/\1/p')
        case $body in *"def frontier("*) name=frontier_def ;; esac
        printf '%s\n' "${name:-line $at}"
    done | sort -u | tr '\n' ' ' | sed 's/ $//'
}
check "frontier: state.sh writes the rule only in its shared def" \
    "frontier_def hand_rows targets" "$(frontier_copies "$state")"
# The scan finds a copy: one added beside the def fails the check above.
sed 's/^\( *\)ready=\$(printf/\1extra=$(printf "%s" "$rows" | jq -c '\''[.[] | select(.dep == 0 and (.l | index("parked") | not))]'\'')\
&/' "$state" >"$work/state-copy.sh"
check "frontier: a second copy is found" \
    "extra frontier_def hand_rows targets" "$(frontier_copies "$work/state-copy.sh")"

# --- no tracker, unreached, timed out --------------------------------------
issues '[]'
prs '[]'
bare="$work/bare"
git init -q "$bare"
has "no config: report names setup" "no docs/agents/issue-tracker.md; run /setup-matt-pocock-skills (you type it; user-invoked)" "$(sh "$state" "$bare" </dev/null 2>&1)"

out=$(FAKE_GH_FAIL=1 run)
has "gh failing: report says unreached" "tracker: GitHub, UNREACHED" "$out"
has "gh failing: no confident case" "undecided" "$(next "$out")"
check "gh failing: no runner-up known" "none known: the tracker was not read" "$(runner "$out")"

start=$(date +%s)
out=$(FAKE_GH_SLEEP=5 MP_RESUME_BUDGET=1 run)
took=$(($(date +%s) - start))
has "gh hung: report says timed out" "timed out after 1s; the lines above are all that was read" "$out"
[ "$took" -lt 4 ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL gh hung: took ${took}s"; }

# --- the seven cases --------------------------------------------------------
out=$(run)
check "case 7: nothing in motion" "7 nothing in motion" "$(next "$out")"
check "case 7: runner-up names the suggestions" "$ideas" "$(runner "$out")"
# With no dir, state.sh reads the folder it runs in.
check "case 7: dir defaults to the current folder" "7 nothing in motion" \
    "$(next "$(cd "$proj" && sh "$state" </dev/null 2>&1)")"

issues "$(list "$(issue 20 wayfinder:map)" "$(issue 21 wayfinder:task)")"
out=$(run)
check "case 5: wayfinder map" "5 /wayfinder (you type it; user-invoked): #20 t20" "$(next "$out")"
check "case 5: runner-up falls to case 7" "$case7_later" "$(runner "$out")"

# No commit on main closes a ticket yet, so the closed-by-commit list is empty.
issues "$(list "$(issue 31 ready-for-agent)")"
out=$(run)
has "no closing commits: ready ticket still found" "ready, blockers closed: #31 t31" "$out"
# jq's own error lines start `jq: `. A bare `jq` also matched the scratch
# path in the supervise: line whenever mktemp's random name held "jq" (#128).
check "no closing commits: no jq error" "" "$(printf '%s\n' "$out" | grep '^jq: ')"
# Past 100 open issues, a ticket only on the second page is still read.
list "$(issue 32 ready-for-agent)" >"$FAKE_GH/issues.page2.json"
check "open issues: a ready ticket on the second page" "#31 t31; #32 t32" "$(line_of "$(run)" "ready, blockers closed")"
command rm -f "$FAKE_GH/issues.page2.json"
issues 'not json'
has "open issues unreadable: report says unreached" "tracker: GitHub, UNREACHED: gh api failed (offline, unauthenticated, or no GitHub remote)" "$(run)"
issues "$(list "$(issue 31 ready-for-agent)")"

g commit -q --allow-empty -m 'Fix the thing' -m 'Closes #30'
g push -q
issues "$(list "$(issue 20 wayfinder:map)" "$(issue 30 ready-for-agent)")"
out=$(run)
check "case 4: open but closed on main" "4 tracker and repo disagree: close #30 t30 (as of the last read: confirm with gh issue view first)" "$(next "$out")"
check "case 4: runner-up is case 5" "5 /wayfinder (you type it; user-invoked): #20 t20" "$(runner "$out")"
has "case 4: not offered as ready" "ready, blockers closed: none" "$out"

# A ticket reopened after its closing commit was reopened on purpose (to wait
# for a live check): not a disagreement, and it counts as open work again.
printf '[{"event":"closed","created_at":"2999-01-01T00:00:00Z"},{"event":"reopened","created_at":"2999-01-01T00:05:00Z"}]' >"$FAKE_GH/events-30.json"
out=$(run)
check "case 4: reopened after the commit not listed" "none" "$(line_of "$out" "open but closed by a commit on main")"
check "case 4: reopened ticket is a step again" "2 /implement #30 (you type it; user-invoked): #30 t30" "$(next "$out")"
check "case 4: reopened ticket is ready again" "#30 t30" "$(line_of "$out" "ready, blockers closed")"
# Reopened as ready-for-human to wait for a live check: hand work again.
issues "$(list "$(issue 30 ready-for-human)")"
check "case 4: reopened hand ticket is case 6" "6 by hand: #30 t30" "$(next "$(run)")"
issues "$(list "$(issue 20 wayfinder:map)" "$(issue 30 ready-for-agent)")"
# Reopened before the closing commit: that commit's close never reached GitHub.
printf '[{"event":"closed","created_at":"2000-01-01T00:00:00Z"},{"event":"reopened","created_at":"2000-01-01T00:05:00Z"}]' >"$FAKE_GH/events-30.json"
check "case 4: reopened before the commit still listed" "#30 t30" "$(line_of "$(run)" "open but closed by a commit on main")"
# Events unread: kept in the list, which already says to confirm first.
command rm -f "$FAKE_GH/events-30.json"; : >"$FAKE_GH/events-30.fail"
check "case 4: events unread still listed" "#30 t30" "$(line_of "$(run)" "open but closed by a commit on main")"
command rm -f "$FAKE_GH/events-30.fail"

issues "$(list "$(issue 30 enhancement)" "$(issue 31 needs-triage)")"
out=$(run)
check "case 3: needs-triage" "3 /triage (you type it; user-invoked): 1 unlabelled, 1 needs-triage, replied needs-info: none" "$(next "$out")"
check "case 3: runner-up is case 4" "4 tracker and repo disagree: close #30 t30 (as of the last read: confirm with gh issue view first)" "$(runner "$out")"

printf '[{"user":{"login":"me"}},{"user":{"login":"reporter"}}]' >"$FAKE_GH/comments-40.json"
printf '[{"user":{"login":"reporter"}},{"user":{"login":"me"}}]' >"$FAKE_GH/comments-41.json"
issues "$(list "$(issue 40 needs-info | jq -c '.comments = 2')" "$(issue 41 needs-info | jq -c '.comments = 2')")"
check "case 3: needs-info replied" "3 /triage (you type it; user-invoked): 0 unlabelled, 0 needs-triage, replied needs-info: #40" "$(next "$(run)")"
issues "$(list "$(issue 41 needs-info | jq -c '.comments = 2')")"
check "case 7: needs-info awaiting reporter" "7 nothing in motion" "$(next "$(run)")"
# Past 100 comments, the newest is the second page's last.
printf '[{"user":{"login":"me"}},{"user":{"login":"reporter"}}]' >"$FAKE_GH/comments-41.page2.json"
check "case 3: needs-info replied on the second page" "3 /triage (you type it; user-invoked): 0 unlabelled, 0 needs-triage, replied needs-info: #41" "$(next "$(run)")"
# And the pages are read as one list, not each page's last on its own.
printf '[{"user":{"login":"me"}},{"user":{"login":"reporter"}}]' >"$FAKE_GH/comments-41.json"
printf '[{"user":{"login":"reporter"}},{"user":{"login":"me"}}]' >"$FAKE_GH/comments-41.page2.json"
check "case 7: needs-info answered on the second page" "7 nothing in motion" "$(next "$(run)")"
command rm -f "$FAKE_GH/comments-41.page2.json"
printf 'not json' >"$FAKE_GH/comments-41.json"
check "case 7: comments unreadable, not replied" "7 nothing in motion" "$(next "$(run)")"
printf '[{"user":{"login":"reporter"}},{"user":{"login":"me"}}]' >"$FAKE_GH/comments-41.json"

# A parked ticket is never incoming work (#145): not counted as unlabelled,
# needs-triage or needs-info, not a replied needs-info, and never case 3. One
# parked without a ready state label is named on a line of its own.
printf '[{"user":{"login":"me"}},{"user":{"login":"reporter"}}]' >"$FAKE_GH/comments-42.json"
issues "$(list "$(issue 42 needs-info,parked | jq -c '.comments = 2')" "$(issue 43 enhancement,needs-triage,parked)" \
    "$(issue 44 needs-triage,parked)" "$(issue 45 parked)")"
out=$(run)
check "case 3: parked tickets not counted" "0 unlabelled, 0 needs-triage, 0 needs-info (replied: none), 0 ready-for-agent, 0 ready-for-human, 0 wayfinder:map" "$(line_of "$out" issues)"
check "case 3: parked tickets alone are not the step" "7 nothing in motion" "$(next "$out")"
check "parked without a state label: each one named" "#42, #43, #44, #45" "$(line_of "$out" "parked without a state label")"
issues "$(list "$(issue 43 needs-triage,parked)" "$(issue 45 parked)" "$(issue 51 ready-for-agent)")"
check "case 3: parked tickets alone are not the runner-up" "$case7_later" "$(runner "$(run)")"
issues "$(list "$(issue 43 needs-triage,parked)" "$(issue 46 needs-triage)" "$(issue 47 needs-triage)" "$(issue 48 parked)")"
out=$(run)
check "case 3: only the unparked tickets counted" "3 /triage (you type it; user-invoked): 0 unlabelled, 2 needs-triage, replied needs-info: none" "$(next "$out")"
check "parked without a state label: beside unparked work" "#43, #48" "$(line_of "$out" "parked without a state label")"
issues "$(list "$(issue 49 ready-for-agent,parked)" "$(issue 50 ready-for-human,parked)" "$(issue 43 wontfix,parked)")"
check "parked without a state label: ready ones left out" "#43" "$(line_of "$(run)" "parked without a state label")"
issues "$(list "$(issue 49 ready-for-agent,parked)" "$(issue 50 ready-for-human,parked)")"
check "parked without a state label: no line when every parked one is ready" "" \
    "$(run | grep '^parked without a state label')"
command rm -f "$FAKE_GH/comments-42.json"

# Hand work: unblocked, unparked ready-for-human tickets, by the body's
# priority line (High, Medium, none, Low), lowest number first within one.
issues "$(list "$(issue 80 ready-for-human 0 'No priority line here.' | jq -c '.title = "t80 (x)"')" \
    "$(issue 81 ready-for-human 0 '**Priority: Low.** Later.')" \
    "$(issue 82 ready-for-human 0 '**Priority: Medium.** Soon.')" \
    "$(issue 83 ready-for-human,parked 0 '**Priority: High.** Waits on a trigger.')" \
    "$(issue 84 ready-for-human 1 '**Priority: High.** Blocked natively.')" \
    "$(issue 85 ready-for-human 0 '**Priority: High.** Blocked in the body.
Blocked by: #80')")"
out=$(run)
check "case 6: highest-priority hand ticket" "6 by hand (Medium): #82 t82" "$(next "$out")"
has "case 6: ranked, parked and blocked left out" "by hand, blockers closed: #82 t82 (Medium); #80 t80 (x); #81 t81 (Low)" "$out"
check "case 6: runner-up is the second hand ticket" "6 by hand: #80 t80 (x)" "$(runner "$out")"
issues "$(list "$(issue 80 ready-for-human 0 'No priority line here.' | jq -c '.title = "t80 (x)"')")"
out=$(run)
check "case 6: no priority, title in parentheses" "6 by hand: #80 t80 (x)" "$(next "$out")"
check "case 6: one hand ticket, runner-up falls to case 7" "$case7_later" "$(runner "$out")"
# A plain priority line anywhere in the body counts too (#199): any case, an
# optional bold and trailing period, the first match taken. A line that only
# starts with the word, as prose, does not.
issues "$(list "$(issue 80 ready-for-human 0 'No priority line here.' | jq -c '.title = "t80 (x)"')" \
    "$(issue 81 ready-for-human 0 'Do it later.

Priority: Low')" \
    "$(issue 82 ready-for-human 0 'Some notes.
priority: medium.
Priority: High')" \
    "$(issue 83 ready-for-human 0 'Notes.
**Priority: High**
Trailing note.')" \
    "$(issue 86 ready-for-human 0 'Priority: High is what the reporter asked for.
```
Priority: High
```
**Priority: Highly** a word, not a rating.')")"
out=$(run)
check "case 6: plain priority lines ranked" "6 by hand (High): #83 t83" "$(next "$out")"
check "case 6: plain priority, runner-up" "6 by hand (Medium): #82 t82" "$(runner "$out")"
check "case 6: plain lines anywhere, prose and fences left out" "#83 t83 (High); #82 t82 (Medium); #80 t80 (x); #86 t86; #81 t81 (Low)" "$(line_of "$out" 'by hand, blockers closed')"
issues "$(list "$(issue 81 ready-for-human 0 'Do it later.
Priority: Low')" "$(issue 80 ready-for-human 0 'No priority line here.')")"
out=$(run)
check "case 6: end-of-body Low ranks after none" "6 by hand: #80 t80" "$(next "$out")"
check "case 6: end-of-body Low is the runner-up" "6 by hand (Low): #81 t81" "$(runner "$out")"
issues "$(list "$(issue 81 ready-for-human 0 '**Priority: Low.** Later.')" "$(issue 87 ready-for-agent)")"
out=$(run)
check "case 6: runner-up to case 2" "6 by hand (Low): #81 t81" "$(runner "$out")"
issues "$(list "$(issue 81 ready-for-human 0 '**Priority: Low.** Later.')" "$(issue 87 ready-for-agent,parked)")"
out=$(run)
check "case 2: skips a parked ticket" "6 by hand (Low): #81 t81" "$(next "$out")"
has "case 2: parked is not ready" "ready, blockers closed: none" "$out"

# A ticket whose newest comment is a worker's park question (#158) is passed
# over until someone replies, read from every page of its comments.
printf '[{"user":{"login":"me"},"body":"## Agent Brief"},{"user":{"login":"me"},"body":"\\n## Parked\\n\\nWhich name?"}]' >"$FAKE_GH/comments-88.json"
issues "$(list "$(issue 87 ready-for-agent)" "$(issue 88 ready-for-agent | jq -c '.comments = 2')")"
out=$(run)
check "park comment: not ready" "#87 t87" "$(line_of "$out" "ready, blockers closed")"
check "park comment: reported as awaiting a reply" "#88 t88" "$(line_of "$out" "parked, awaiting reply")"
check "park comment: the other ticket is the step" "2 /implement #87 (you type it; user-invoked): #87 t87" "$(next "$out")"
printf '[{"user":{"login":"me"},"body":"## Parked: which name?"}]' >"$FAKE_GH/comments-88.json"
check "park comment: heading with its question on the line" "#87 t87" "$(line_of "$(run)" "ready, blockers closed")"
printf '[{"user":{"login":"me"},"body":"Not ## Parked"},{"user":{"login":"me"},"body":"## Parkedness"}]' >"$FAKE_GH/comments-88.json"
check "park comment: only the heading opening a comment" "#87 t87; #88 t88" "$(line_of "$(run)" "ready, blockers closed")"
printf '[{"user":{"login":"me"},"body":"## Parked\\nWhich name?"},{"user":{"login":"reporter"},"body":"Use foo."}]' >"$FAKE_GH/comments-88.json"
out=$(run)
check "park comment: a reply re-arms it" "#87 t87; #88 t88" "$(line_of "$out" "ready, blockers closed")"
check "park comment: no line with none parked" "" "$(printf '%s\n' "$out" | grep '^parked, awaiting reply')"
printf '[{"user":{"login":"me"},"body":"## Parked\\nWhich name?"}]' >"$FAKE_GH/comments-88.page2.json"
check "park comment: the newest on the second page" "#87 t87" "$(line_of "$(run)" "ready, blockers closed")"
command rm -f "$FAKE_GH/comments-88.page2.json"
# The run record finish.sh posts after a park is not a reply to it.
printf '[{"user":{"login":"me"},"body":"## Parked\\nWhich name?"},{"user":{"login":"me"},"body":"## Supervised run of #88\\n\\n- worker: abc"}]' >"$FAKE_GH/comments-88.json"
check "park comment: a run record after it is not a reply" "#87 t87" "$(line_of "$(run)" "ready, blockers closed")"
printf '[{"user":{"login":"me"},"body":"## Parked\\nWhich name?"},{"user":{"login":"me"},"body":"## Hand run of #88\\n\\n- worker: abc"},{"user":{"login":"me"},"body":"Use foo."}]' >"$FAKE_GH/comments-88.json"
check "park comment: a reply after a run record re-arms it" "#87 t87; #88 t88" "$(line_of "$(run)" "ready, blockers closed")"
printf 'not json' >"$FAKE_GH/comments-88.json"
check "park comment: comments unreadable, not parked" "#87 t87; #88 t88" "$(line_of "$(run)" "ready, blockers closed")"
command rm -f "$FAKE_GH/comments-88.json"

# Blockers as bullets under a Blocked by heading, any level or case, up to the
# next heading.
issues "$(list "$(issue 31 needs-triage)" \
    "$(issue 54 ready-for-agent 0 '## Blocked by

- #31')" \
    "$(issue 55 ready-for-agent 0 '### blocked BY
* #31')" \
    "$(issue 56 ready-for-agent 0 '## Blocked by

- #9

## Notes

- #31 is related')" \
    "$(issue 57 ready-for-agent 0 '## Blocked by

None - can start immediately')" \
    "$(issue 58 ready-for-agent 0 'Quotes the forms in a code block:

```
## Blocked by

- #31
Blocked by: #31
```')" \
    "$(issue 59 ready-for-agent 0 '```
~~~
```

## Blocked by

- #31')" \
    "$(issue 60 ready-for-agent 0 '## Blocked by: #31')")"
check "heading blockers: bullets under the heading block, up to the next heading, outside code blocks" "#56 t56; #57 t57; #58 t58" "$(run | sed -n 's/^ready, blockers closed: //p')"

# A body blocker in another repo (owner/repo#N) is that repo's ticket, read
# for its state, never the local ticket with its number; this repo's own name
# is local. An unread one counts as open.
printf '{"number":26,"state":"open"}' >"$FAKE_GH/ext-other-lib-issues-26.json"
printf '{"number":31,"state":"closed"}' >"$FAKE_GH/ext-other-lib-issues-31.json"
issues "$(list "$(issue 26 needs-triage)" "$(issue 31 needs-triage)" \
    "$(issue 61 ready-for-agent 0 'Blocked by: other/lib#26')" \
    "$(issue 62 ready-for-agent 0 'Blocked by: other/lib#31')" \
    "$(issue 63 ready-for-agent 0 '## Blocked by

- other/lib#31')" \
    "$(issue 64 ready-for-agent 0 'Blocked by: Me/Proj#31')" \
    "$(issue 65 ready-for-agent 0 'Blocked by: gone/away#5')" \
    "$(issue 66 ready-for-agent 0 'Blocked by: other/lib#26, #31')" \
    "$(issue 67 ready-for-agent 0 'Blocked by: other/lib#26x')")"
check "other-repo body blockers: read in their repo, unread blocks" "#62 t62; #63 t63; #67 t67" "$(run | sed -n 's/^ready, blockers closed: //p')"
# With local #31 closed, this repo's own name reads as local, not as unread.
issues "$(list "$(issue 64 ready-for-agent 0 'Blocked by: Me/Proj#31')")"
check "other-repo body blockers: own repo is local" "#64 t64" "$(run | sed -n 's/^ready, blockers closed: //p')"
kid61=$(issue 61 ready-for-agent 0 'Blocked by: other/lib#26')
kid66=$(issue 66 ready-for-agent 0 'Blocked by: other/lib#26, #26')
list "$kid61" "$kid66" >"$FAKE_GH/sub-24.json"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 26 needs-triage)" "$kid61" "$kid66")"
check "other-repo body blockers: named with their repo" "1 work in flight: in motion #24 t24; every open child blocked: #61 by other/lib#26, #66 by #26 other/lib#26" "$(next "$(run)")"
# One whose read fails still blocks, and is named as unread (#163).
kid65=$(issue 65 ready-for-agent 0 'Blocked by: gone/away#5')
list "$kid61" "$kid65" >"$FAKE_GH/sub-24.json"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$kid61" "$kid65")"
out=$(run)
check "other-repo body blockers: an unread one is named unread" "1 work in flight: in motion #24 t24; every open child blocked: #61 by other/lib#26, #65 by gone/away#5 (unread)" "$(next "$out")"
check "other-repo body blockers: an unread one still blocks" "none" "$(line_of "$out" 'ready, blockers closed')"
# A link that reads the same ticket as open is a read: not named unread.
kid65=$(issue 65 ready-for-agent 1 'Blocked by: gone/away#5')
list "$kid65" >"$FAKE_GH/sub-24.json"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$kid65")"
printf '[{"number":5,"state":"open","repository_url":"https://api.github.com/repos/gone/away"}]' >"$FAKE_GH/deps-65.json"
check "other-repo body blockers: one a link read is not unread" "1 work in flight: in motion #24 t24; every open child blocked: #65 by gone/away#5" "$(next "$(run)")"
command rm -f "$FAKE_GH/deps-65.json"
# Repo names compare without case (#163): a body's Other/Lib#26 and a link's
# other/lib#26 are one blocker, read once, named once.
kid68=$(issue 68 ready-for-agent 1 'Blocked by: Other/Lib#26')
kid69=$(issue 69 ready-for-agent 0 'Blocked by: other/lib#26')
list "$kid68" "$kid69" >"$FAKE_GH/sub-24.json"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$kid68" "$kid69")"
printf '[{"number":26,"state":"open","repository_url":"https://api.github.com/repos/OTHER/lib"}]' >"$FAKE_GH/deps-68.json"
: >"$work/gh.log"
out=$(FAKE_GH_LOG="$work/gh.log" run)
check "other-repo blockers: one blocker whatever the case" "1 work in flight: in motion #24 t24; every open child blocked: #68 by other/lib#26, #69 by other/lib#26" "$(next "$out")"
check "other-repo blockers: read once whatever the case" "1" "$(grep -ci '^api repos/other/lib/issues/26$' "$work/gh.log")"
command rm -f "$FAKE_GH/sub-24.json" "$FAKE_GH"/ext-*.json "$FAKE_GH/deps-68.json"

issues "$(list "$(issue 31 needs-triage)" "$(issue 50 ready-for-agent 1)" \
    "$(issue 51 ready-for-agent 0 'Blocked by: #31')" "$(issue 52 ready-for-agent 0 'Blocked by: #9')" \
    "$(issue 53 ready-for-agent)")"
out=$(run)
check "case 2: first unblocked ready" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(next "$out")"
has "case 2: skips native and body blockers" "ready, blockers closed: #52 t52; #53 t53" "$out"
check "case 2: runner-up is case 3" "3 /triage (you type it; user-invoked): 0 unlabelled, 1 needs-triage, replied needs-info: none" "$(runner "$out")"

# A ready-for-human ticket a session left in motion, in a clean repo.
saved_issues=$(cat "$FAKE_GH/issues.json")
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 25 ready-for-human)" "$(issue 52 ready-for-agent)")"
out=$(run)
check "case 1: ticket in motion" "1 work in flight: in motion #24 t24" "$(next "$out")"
check "case 1: in motion, runner-up is case 2" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(runner "$out")"
has "in motion: its own line" "in motion: #24 t24" "$out"
issues "$(list "$(issue 25 ready-for-human)" "$(issue 52 ready-for-agent)")"
check "unmarked ready-for-human is not in motion" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(next "$(run)")"
issues "$(list "$(issue 30 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)")"
has "in motion: skips a ticket main already closes" "in motion: none" "$(run)"
issues "$(list "$(issue 26 ready-for-agent,in-motion)" "$(issue 52 ready-for-agent)")"
check "in motion: only on a ready-for-human ticket" "2 /implement #26 (you type it; user-invoked): #26 t26" "$(next "$(run)")"

# An in-motion parent with sub-issues: its next child is the step.
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)")"
closed() { issue "$@" | jq -c '.state = "closed"'; }
list "$(closed 26 ready-for-human)" "$(issue 27 ready-for-agent 1)" \
    "$(issue 28 ready-for-agent 0 'Blocked by: #9')" "$(issue 29 ready-for-human)" >"$FAKE_GH/sub-24.json"
out=$(run)
check "in-motion parent: next child ready-for-agent" "1 work in flight: in motion #24 t24; next child #28 (ready-for-agent, /implement #28, you type it; user-invoked): t28" "$(next "$out")"
check "in-motion parent: runner-up unchanged" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(runner "$out")"
list "$(issue 26 ready-for-human)" "$(issue 28 ready-for-agent)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: next child ready-for-human" "1 work in flight: in motion #24 t24; next child #26 (ready-for-human, by hand): t26" "$(next "$(run)")"
list "$(issue 26 ready-for-human,parked)" "$(issue 28 ready-for-agent)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: skips a parked child" "1 work in flight: in motion #24 t24; next child #28 (ready-for-agent, /implement #28, you type it; user-invoked): t28" "$(next "$(run)")"
list "$(issue 26 ready-for-human,parked)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: only a parked child" "1 work in flight: in motion #24 t24; every open child blocked: #26 parked" "$(next "$(run)")"
# A child whose newest comment is a park question (#158) is passed over too.
printf '[{"user":{"login":"me"},"body":"## Parked\\nWhich name?"}]' >"$FAKE_GH/comments-27.json"
list "$(issue 27 ready-for-agent | jq -c '.comments = 1')" "$(issue 28 ready-for-agent)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: skips a child awaiting a reply" "1 work in flight: in motion #24 t24; next child #28 (ready-for-agent, /implement #28, you type it; user-invoked): t28" "$(next "$(run)")"
list "$(issue 27 ready-for-agent | jq -c '.comments = 1')" >"$FAKE_GH/sub-24.json"
check "in-motion parent: only a child awaiting a reply" "1 work in flight: in motion #24 t24; every open child blocked: #27 parked: awaiting reply" "$(next "$(run)")"
command rm -f "$FAKE_GH/comments-27.json"
list "$(closed 26 ready-for-human)" "$(closed 28 ready-for-agent)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: children all closed" "1 work in flight: in motion #24 t24" "$(next "$(run)")"
command rm -f "$FAKE_GH/sub-24.json"
check "in-motion ticket: no sub-issues" "1 work in flight: in motion #24 t24" "$(next "$(run)")"
list "$(issue 27 ready-for-agent 1)" "$(issue 28 ready-for-agent 0 'Blocked by: #52')" >"$FAKE_GH/sub-24.json"
printf '[{"number":26,"state":"open"},{"number":9,"state":"closed"}]' >"$FAKE_GH/deps-27.json"
check "in-motion parent: open children all blocked" "1 work in flight: in motion #24 t24; every open child blocked: #27 by #26, #28 by #52" "$(next "$(run)")"
# A linked blocker in another repo is named with its repo, never as the
# local ticket with the same number (#147).
printf '[{"number":26,"state":"open","repository_url":"https://api.github.com/repos/other/lib"},{"number":52,"state":"open","repository_url":"https://api.github.com/repos/me/proj"}]' >"$FAKE_GH/deps-27.json"
check "in-motion parent: a blocker in another repo" "1 work in flight: in motion #24 t24; every open child blocked: #27 by #52 other/lib#26, #28 by #52" "$(next "$(run)")"
printf '[{"number":9,"state":"closed"}]' >"$FAKE_GH/deps-27.json"
printf '[{"number":26,"state":"open"}]' >"$FAKE_GH/deps-27.page2.json"
check "in-motion parent: a blocker on the second page" "1 work in flight: in motion #24 t24; every open child blocked: #27 by #26, #28 by #52" "$(next "$(run)")"
command rm -f "$FAKE_GH/deps-27.page2.json"
printf 'not json' >"$FAKE_GH/deps-27.json"
check "in-motion parent: blocker list unread" "1 work in flight: in motion #24 t24; every open child blocked: #27 by an unread blocker, #28 by #52" "$(next "$(run)")"
list "$(issue 28 ready-for-agent 0 '## Blocked by

- #52')" "$(issue 29 ready-for-human)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: skips a child blocked under a heading" "1 work in flight: in motion #24 t24; next child #29 (ready-for-human, by hand): t29" "$(next "$(run)")"
list "$(issue 27 enhancement)" >"$FAKE_GH/sub-24.json"
check "in-motion parent: next child not ready" "1 work in flight: in motion #24 t24; next child #27 (not ready): t27" "$(next "$(run)")"
list "$(closed 26 ready-for-human)" "$(issue 27 ready-for-agent 1)" >"$FAKE_GH/sub-24.json"
list "$(issue 28 ready-for-agent)" >"$FAKE_GH/sub-24.page2.json"
check "in-motion parent: next child on the second page" "1 work in flight: in motion #24 t24; next child #28 (ready-for-agent, /implement #28, you type it; user-invoked): t28" "$(next "$(run)")"
command rm -f "$FAKE_GH/sub-24.page2.json"
touch "$FAKE_GH/sub-24.fail"
check "in-motion parent: sub-issues unread" "1 work in flight: in motion #24 t24; sub-issues not read" "$(next "$(run)")"
command rm -f "$FAKE_GH/sub-24.fail" "$FAKE_GH/sub-24.json" "$FAKE_GH/deps-27.json"

# The next child is also the lowest ready ticket: case 2 names the next one.
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
list "$(issue 52 ready-for-agent)" >"$FAKE_GH/sub-24.json"
out=$(run)
check "next child also ready: next is the child" "1 work in flight: in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
check "next child also ready: runner-up is the next ready ticket" "2 /implement #53 (you type it; user-invoked): #53 t53" "$(runner "$out")"
has "next child also ready: still listed as ready" "ready, blockers closed: #52 t52; #53 t53" "$out"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)")"
out=$(run)
check "next child the only ready ticket: runner-up falls to case 7" "$case7_later" "$(runner "$out")"
command rm -f "$FAKE_GH/sub-24.json"
issues "$saved_issues"

# --- what each ready ticket unblocks (#123) ---------------------------------
# A ticket is unblocked by #90 when #90 is its last open blocker, whether the
# blocker is a GitHub link, a Blocked by: line or a bullet under a heading.
# Parked, wontfix and already-fixed tickets are never listed, and a ticket
# with two open links has them left unread (#99's fixture would list it).
# #87's one open link is #90 of another repo, not this one's (#147).
issues "$(list "$(issue 30 needs-info 0 'Blocked by: #90')" "$(issue 88 wontfix 0 'Blocked by: #90')" \
    "$(issue 89 needs-info,parked 0 'Blocked by: #90')" "$(issue 99 ready-for-agent 2)" \
    "$(issue 87 ready-for-agent 1)" \
    "$(issue 90 ready-for-agent)" \
    "$(issue 91 ready-for-human 1 '**Priority: High.** Linked.')" \
    "$(issue 92 needs-triage 0 '**Priority: Medium.** On a line.

Blocked by: #90')" \
    "$(issue 93 ready-for-agent 0 '## Blocked by

- #90')" \
    "$(issue 94 ready-for-agent 0 '**Priority: High.** Two open.

Blocked by: #90, #92')" \
    "$(issue 95 ready-for-agent 1 '**Priority: High.** Linked and in the body.

Blocked by: #92')" \
    "$(issue 96 ready-for-agent 1 '**Priority: Low.** A closed link too.')" \
    "$(issue 97 ready-for-agent 1 'Unread links.

Blocked by: #90')" \
    "$(issue 98 ready-for-agent 0 'Quotes the form:

```
Blocked by: #90
```')")"
printf '[{"number":90,"state":"open","repository_url":"https://api.github.com/repos/other/lib"}]' >"$FAKE_GH/deps-87.json"
printf '[{"number":90,"state":"open"}]' >"$FAKE_GH/deps-91.json"
printf '[{"number":90,"state":"open"}]' >"$FAKE_GH/deps-95.json"
printf '[{"number":90,"state":"open"},{"number":9,"state":"closed"}]' >"$FAKE_GH/deps-96.json"
printf 'not json' >"$FAKE_GH/deps-97.json"
printf '[{"number":90,"state":"open"}]' >"$FAKE_GH/deps-99.json"
out=$(run)
check "unblocks: last open blocker, every form, other open blockers and fences left out" \
    "#90 unblocks #91 (High), #92 (Medium), #93, #96 (Low)" "$(line_of "$out" unblocks)"
check "unblocks: next line unchanged" "2 /implement #90 (you type it; user-invoked): #90 t90" "$(next "$out")"
check "unblocks: runner-up line unchanged" "3 /triage (you type it; user-invoked): 0 unlabelled, 1 needs-triage, replied needs-info: none" "$(runner "$out")"
check "unblocks: for the next ticket" "#91 (High), #92 (Medium), #93, #96 (Low)" "$(line_of "$out" 'next unblocks')"
check "unblocks: none for a runner-up that names no ticket" "" "$(line_of "$out" 'runner-up unblocks')"
command rm -f "$FAKE_GH"/deps-9[1-9].json "$FAKE_GH/deps-87.json"

# The next child and the runner-up each carry what they unblock.
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)" \
    "$(issue 54 needs-info 0 '**Priority: High.**

Blocked by: #53')" "$(issue 55 needs-info 0 'Blocked by: #52')")"
list "$(issue 52 ready-for-agent)" >"$FAKE_GH/sub-24.json"
out=$(run)
check "unblocks: next child" "#55" "$(line_of "$out" 'next unblocks')"
check "unblocks: runner-up" "#54 (High)" "$(line_of "$out" 'runner-up unblocks')"
check "unblocks: the ready list" "#52 unblocks #55; #53 unblocks #54 (High)" "$(line_of "$out" unblocks)"
command rm -f "$FAKE_GH/sub-24.json"
issues "$(list "$(issue 80 ready-for-human 0 '**Priority: Medium.**')" "$(issue 81 needs-info 0 'Blocked by: #80')")"
out=$(run)
check "unblocks: a by-hand next step" "#81" "$(line_of "$out" 'next unblocks')"
check "unblocks: none in the ready list" "none" "$(line_of "$out" unblocks)"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 56 needs-info 0 'Blocked by: #24')")"
check "unblocks: an in-motion ticket with no sub-issues" "#56" "$(line_of "$(run)" 'next unblocks')"
issues "$saved_issues"

prs '[{"number":60,"title":"fork pr","headRefName":"x","isCrossRepository":true}]'
check "fork PR is not work in flight" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(next "$(run)")"
prs '[{"number":61,"title":"own pr","headRefName":"y","isCrossRepository":false}]'
out=$(run)
has "case 1: own open PR" "1 work in flight: open PR #61 own pr [y]" "$(next "$out")"
check "case 1: runner-up is case 2" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(runner "$out")"
prs '[]'

echo x >"$proj/scratch"
check "case 1: uncommitted" "1 work in flight: 1 uncommitted paths" "$(next "$(run)")"
check "case 1: git-only runner-up when gh fails" "none known: the tracker was not read" "$(runner "$(FAKE_GH_FAIL=1 run)")"
command rm -f "$proj/scratch"
g commit -q --allow-empty -m wip
check "case 1: unpushed" "1 work in flight: 1 unpushed commits" "$(next "$(run)")"
# The state a capture ends in (#108): unpushed work, an in-motion parent whose
# ready-for-human child waits on a live check behind a ready-for-agent child,
# and a lower-numbered ready ticket outside the parent. Capturing's first next
# step reads these lines, so the parent's next child must lead, not #67.
issues "$(list "$(issue 40 ready-for-human,in-motion)" "$(issue 67 ready-for-agent)" \
    "$(issue 98 ready-for-agent)" "$(issue 102 ready-for-human)")"
list "$(issue 98 ready-for-agent)" "$(issue 102 ready-for-human)" >"$FAKE_GH/sub-40.json"
out=$(run)
check "capture state: next is the parent's next child" "1 work in flight: 1 unpushed commits, in motion #40 t40; next child #98 (ready-for-agent, /implement #98, you type it; user-invoked): t98" "$(next "$out")"
check "capture state: runner-up is the lowest ready ticket" "2 /implement #67 (you type it; user-invoked): #67 t67" "$(runner "$out")"
command rm -f "$FAKE_GH/sub-40.json"
issues "$saved_issues"
g push -q
g checkout -q -b feature
check "case 1: off the default branch" "1 work in flight: on feature not main" "$(next "$(run)")"
g checkout -q main

# --- the /supervise offer (#111, #129) ---------------------------------------
# When the next step is /implement #N, state.sh replays the pick a
# /supervise --loop makes after each ticket to find its queue, and offers the
# loop only for a queue of two or more, when launch.sh's entry checks
# (default branch, clean tree, no other live background session) and
# step.sh's (nothing else in flight) pass. Under an in-motion parent, a ready
# child behind the child that ends the queue is offered as a reorder.
sup() { printf '%s\n' "$1" | sed -n 's/^supervise: //p'; }
queue() { line_of "$1" queue; }
reorder() { line_of "$1" reorder; }
real=$(cd "$proj" && pwd -P)
offer="/mp-ported-skills:supervise $proj --loop --model claude-opus-5-6 --effort medium (you type it; user-invoked)"
one() { printf 'not offered: a queue of one (#%s); /supervise is worth running only for two or more tickets' "$1"; }
move() { # <parent> <ticket> <ahead of>
    printf "gh api --method PATCH 'repos/{owner}/{repo}/issues/%s/sub_issues/priority' -F sub_issue_id=%s -F before_id=%s" \
        "$1" "$((1000 + $2))" "$((1000 + $3))"
}
agents() { printf '%s' "$1" >"$FAKE_GH/agents.json"; }
row() { # <id> <state> <pid or null> [cwd] [kind]
    jq -nc --arg id "$1" --arg s "$2" --argjson pid "$3" --arg cwd "${4:-$real}" --arg k "${5:-background}" \
        '{id: $id, kind: $k, cwd: $cwd, state: $s, pid: $pid}'
}

# Case 2: the queue is the ready tickets, lowest number first.
issues "$(list "$(issue 52 ready-for-agent)")"
out=$(run)
check "queue: case 2, one ready ticket" "#52" "$(queue "$out")"
check "supervise: not offered for a queue of one" "$(one 52)" "$(sup "$out")"
agents "$(list "$(row ee55 working 14)")"
check "supervise: a queue of one beside a live session still names the queue" "$(one 52)" "$(sup "$(run)")"
agents '[]'
check "supervise: a queue of one when claude agents fails still names the queue" "$(one 52)" "$(sup "$(FAKE_CLAUDE_FAIL=1 run)")"
check "supervise: next line unchanged" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(next "$out")"
issues "$(list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
out=$(run)
check "queue: case 2, two ready tickets" "#52 #53" "$(queue "$out")"
check "supervise: the loop offered for a queue of two" "$offer" "$(sup "$out")"
check "supervise: no reorder outside an in-motion parent" "" "$(reorder "$out")"
check "supervise: the folder as given, . by default" \
    "/mp-ported-skills:supervise . --loop --model claude-opus-5-6 --effort medium (you type it; user-invoked)" \
    "$(sup "$(cd "$proj" && sh "$state" </dev/null 2>&1)")"
# A ticket blocked only by queued tickets, by body or GitHub link, joins the
# queue where the loop would reach it; one with another open blocker, a
# parked one and a ready-for-human one do not.
issues "$(list "$(issue 9 needs-triage)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent 0 'Blocked by: #52')" \
    "$(issue 54 ready-for-agent 1)" "$(issue 55 ready-for-agent 0 'Blocked by: #52, #9')" \
    "$(issue 56 ready-for-agent,parked)" "$(issue 57 ready-for-human)")"
printf '[{"number":53,"state":"open"}]' >"$FAKE_GH/deps-54.json"
check "queue: case 2, tickets blocked only by queued ones join" "#52 #53 #54" "$(queue "$(run)")"
printf 'not json' >"$FAKE_GH/deps-54.json"
check "queue: case 2, unread links keep a ticket out" "#52 #53" "$(queue "$(run)")"
command rm -f "$FAKE_GH/deps-54.json"
# A parked ticket's links are never read for the queue: each read spends the
# time budget on a ticket the replay always skips.
issues "$(list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)" "$(issue 54 ready-for-agent,parked 1)")"
printf '[{"number":52,"state":"open"}]' >"$FAKE_GH/deps-54.json"
command rm -f "$work/gh.log"
(FAKE_GH_LOG="$work/gh.log" run) >/dev/null
check "queue: case 2, a parked ticket's links are not read" "" "$(grep 'issues/54/dependencies' "$work/gh.log")"
command rm -f "$FAKE_GH/deps-54.json" "$work/gh.log"
# That check's FAKE_GH_LOG is set for its own run only: a later run logs nothing.
run >/dev/null
check "queue: case 2, the parked check's gh log does not reach later runs" "absent" \
    "$([ -e "$work/gh.log" ] && echo present || echo absent)"

issues "$(list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
agents "$(list "$(row aa11 stopped null)" "$(row bb22 done null)" "$(row cc33 working 12 /elsewhere)" \
    "$(row dd44 working 13 "$real" interactive)")"
check "supervise: stopped, finished, elsewhere and interactive sessions do not count" "$offer" "$(sup "$(run)")"
agents "$(list "$(row aa11 stopped null)" "$(row ee55 working 14)" "$(row ff66 done 15)")"
check "supervise: not offered beside a live background session" \
    "not offered: another live background session in $real: ee55 (working), ff66 (done)" "$(sup "$(run)")"
agents '[]'
check "supervise: not offered when claude agents fails" \
    "not offered: claude agents --json --all failed, so other sessions in $real are unknown" \
    "$(sup "$(FAKE_CLAUDE_FAIL=1 run)")"
agents 'not json'
check "supervise: not offered when claude agents prints no list" \
    "not offered: claude agents --json --all printed no list jq could read, so other sessions in $real are unknown" \
    "$(sup "$(run)")"
agents '[]'

# An in-motion parent: the queue follows the parent's order, and a child
# blocked only by a queued child counts.
kids() { list "$@" >"$FAKE_GH/sub-24.json"; issues "$(list "$(issue 9 needs-triage)" "$(issue 24 ready-for-human,in-motion)" "$@")"; }
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent 0 'Blocked by: #52')" "$(issue 54 ready-for-human)"
out=$(run)
check "queue: a child blocked only by a queued child counts" "#52 #53" "$(queue "$out")"
check "supervise: offered for an in-motion parent's queue" "$offer" "$(sup "$out")"
check "supervise: no reorder with nothing behind the child that ends it" "" "$(reorder "$out")"
kids "$(issue 52 ready-for-agent)" "$(issue 58 ready-for-agent 0 'Blocked by: #9')" "$(issue 53 ready-for-agent)" \
    "$(issue 59 ready-for-agent 1)"
printf '[{"number":53,"state":"open"}]' >"$FAKE_GH/deps-59.json"
check "queue: blocked children are skipped, and a linked blocker that is queued counts" "#52 #53 #59" "$(queue "$(run)")"
command rm -f "$FAKE_GH/deps-59.json"
# A ready child behind the ready-for-human child that ends the queue.
kids "$(issue 52 ready-for-agent)" "$(issue 54 ready-for-human)" "$(issue 55 ready-for-agent)"
out=$(run)
check "reorder: the queue ends at a by-hand child" "#52" "$(queue "$out")"
check "reorder: names the move, its command and the longer queue" \
    "#55 (open child 3 of #24) ahead of #54 (open child 2): $(move 24 55 54); queue after: #52 #55" "$(reorder "$out")"
check "reorder: the loop offered over the longer queue" "$offer" "$(sup "$out")"
check "reorder: next line unchanged" "1 work in flight: in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
# Every ready child behind it is moved in one reading (#253).
kids "$(issue 52 ready-for-agent)" "$(issue 54 ready-for-human)" "$(issue 55 ready-for-agent)" "$(issue 56 ready-for-agent)"
check "reorder: every ready child behind the by-hand child is moved" \
    "#55 (open child 3 of #24) ahead of #54 (open child 2): $(move 24 55 54)
#56 (open child 4 of #24) ahead of #54 (open child 2): $(move 24 56 54); queue after: #52 #55 #56" "$(reorder "$(run)")"
# A parked child is never queued or moved.
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent,parked)" "$(issue 54 ready-for-human)" \
    "$(issue 55 ready-for-agent,parked)" "$(issue 56 ready-for-agent)"
out=$(run)
check "reorder: a parked child is not queued" "#52" "$(queue "$out")"
check "reorder: a parked child is not moved" \
    "#56 (open child 5 of #24) ahead of #54 (open child 3): $(move 24 56 54); queue after: #52 #56" "$(reorder "$out")"
# Nor is a child awaiting a reply to its park question (#158).
printf '[{"user":{"login":"me"},"body":"## Parked\\nWhich name?"}]' >"$FAKE_GH/comments-53.json"
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent | jq -c '.comments = 1')" "$(issue 56 ready-for-agent)"
check "queue: a child awaiting a reply is not queued" "#52 #56" "$(queue "$(run)")"
command rm -f "$FAKE_GH/comments-53.json"
# A not-ready child ends the queue as a by-hand one does. The child moved
# ahead of it also frees a child waiting on it ahead in the order.
kids "$(issue 52 ready-for-agent)" "$(issue 56 ready-for-agent 0 'Blocked by: #55')" "$(issue 57 enhancement)" \
    "$(issue 55 ready-for-agent)"
check "reorder: behind a not-ready child, the queue after counts every ticket it frees" \
    "#55 (open child 4 of #24) ahead of #57 (open child 3): $(move 24 55 57); queue after: #52 #55 #56" "$(reorder "$(run)")"
# A child blocked by the one that ends the queue cannot go ahead of it.
kids "$(issue 52 ready-for-agent)" "$(issue 54 ready-for-human)" "$(issue 55 ready-for-agent 0 'Blocked by: #54')"
out=$(run)
check "reorder: none for a child blocked by the one ending the queue" "" "$(reorder "$out")"
check "reorder: none, so a queue of one" "$(one 52)" "$(sup "$out")"

# One set of tickets through case 2's ready list, the next-child pick and the
# queue replay (#208): the queue's first ticket is the one next: names, under
# an in-motion parent and without one. #52 is parked, #53 has an open body
# blocker, #54 an open GitHub link, so #55 is the first free ticket.
f52=$(issue 52 ready-for-agent,parked) f53=$(issue 53 ready-for-agent 0 'Blocked by: #9')
f54=$(issue 54 ready-for-agent 1) f55=$(issue 55 ready-for-agent) f56=$(issue 56 ready-for-agent)
printf '[{"number":9,"state":"open"}]' >"$FAKE_GH/deps-54.json"
issues "$(list "$(issue 9 needs-triage)" "$f52" "$f53" "$f54" "$f55" "$f56")"
out=$(run)
check "frontier: case 2's ready list" "#55 t55; #56 t56" "$(line_of "$out" "ready, blockers closed")"
check "frontier: case 2's next step" "2 /implement #55 (you type it; user-invoked): #55 t55" "$(next "$out")"
check "frontier: case 2's queue starts at its next step" "#55 #56" "$(queue "$out")"
kids "$f52" "$f53" "$f54" "$f55" "$f56"
out=$(run)
check "frontier: the next child" \
    "1 work in flight: in motion #24 t24; next child #55 (ready-for-agent, /implement #55, you type it; user-invoked): t55" \
    "$(next "$out")"
check "frontier: the parent's queue starts at its next child" "#55 #56" "$(queue "$out")"
command rm -f "$FAKE_GH/deps-54.json"

kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
echo x >"$proj/scratch"
out=$(run)
check "supervise: dirty tree, next is still the child" "1 work in flight: 1 uncommitted paths, in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
check "supervise: not offered on a dirty tree" "not offered: 1 uncommitted paths; commit or clear them first" "$(sup "$out")"
check "queue: none when step.sh would not take the step" "" "$(queue "$out")"
command rm -f "$proj/scratch"
g checkout -q -b side
check "supervise: not offered off the default branch" "not offered: on side, not the default branch main" "$(sup "$(run)")"
# A linked worktree holding the default branch passes every other check, but
# launch.sh refuses it (#79), so it is not offered.
g worktree add -q "$real-wt" main
check "supervise: not offered in a linked worktree on the default branch" \
    "not offered: $real-wt is a linked git worktree on branch main, not the main checkout $real; a worker there would commit to a branch nobody pushes, so run /supervise from $real" \
    "$(sup "$(sh "$state" "$real-wt" </dev/null 2>&1)")"
g worktree remove --force "$real-wt"
g checkout -q main
g commit -q --allow-empty -m wip2
check "supervise: offered with unpushed commits only, after a push" "$offer" "$(sup "$(run)")"
# Unpushed commits a supervised run of the next ticket accounts for (#214):
# its run record's outcome line names the run's start, and when the commits
# after it are exactly the unpushed ones, the loop is offered and step.sh
# reads a continue: line. Commits it does not account for still refuse, and
# when they are the only refusal, the loop is offered and a push: line names
# the push /supervise asks for before its first launch (#223).
cont() { line_of "$1" continue; }
pushfirst() { line_of "$1" push-first; }
pushl() { line_of "$1" push; }
push52="#52 after 1 unpushed commits; /supervise asks to push them with git push origin main before its first launch"
unpushed1="not offered: 1 unpushed commits; push them first"
pushed=$(g rev-parse origin/main)
record() { # <ticket> <heading> <outcome> [<after the ticket state>]
    jq -nc --arg b "## $2

- worker: aa11, claude-opus-5-5
- outcome: $3, ticket #$1 OPEN${4:-}" '[{user: {login: "me"}, body: "## Zone capture\nleft to build"}, {user: {login: "me"}, body: $b}]' \
        >"$FAKE_GH/comments-$1.json"
}
out=$(run)
check "unpushed only: the loop offered" "$offer" "$(sup "$out")"
check "unpushed only: a push line names the push" "$push52" "$(pushl "$out")"
check "unpushed only: no push-first line" "" "$(pushfirst "$out")"
check "unpushed only: the queue under the parent" "#52 #53" "$(queue "$out")"
check "unpushed only: no continue line" "" "$(cont "$out")"
check "unpushed only: next line unchanged" "1 work in flight: 1 unpushed commits, in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
# A read of the run records that fails is not a ticket no run accounts for
# (#222): no push offered, since a read that worked might continue it.
unread52="not offered: the run records on #52 could not be read"
: >"$FAKE_GH/comments-52.fail"
out=$(run)
check "unpushed, run records read fails: refused" "$unread52" "$(sup "$out")"
check "unpushed, run records read fails: no push line" "" "$(pushl "$out")"
check "unpushed, run records read fails: no continue line" "" "$(cont "$out")"
check "unpushed, run records read fails: the queue under the parent" "#52 #53" "$(queue "$out")"
command rm -f "$FAKE_GH/comments-52.fail"
printf 'not json' >"$FAKE_GH/comments-52.json"
out=$(run)
check "unpushed, run records merge fails: refused" "$unread52" "$(sup "$out")"
check "unpushed, run records merge fails: no push line" "" "$(pushl "$out")"
check "unpushed, run records merge fails: no continue line" "" "$(cont "$out")"
command rm -f "$FAKE_GH/comments-52.json"
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
out=$(run)
check "run accounts for the commits: the loop offered" "$offer" "$(sup "$out")"
check "run accounts for the commits: continue from its full start" "#52 from $pushed" "$(cont "$out")"
check "run accounts for the commits: no push line" "" "$(pushl "$out")"
check "run accounts for the commits: the queue under the parent" "#52 #53" "$(queue "$out")"
check "run accounts for the commits: next line unchanged" "1 work in flight: 1 unpushed commits, in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
# A record on a later page counts; the newest record wins.
command mv "$FAKE_GH/comments-52.json" "$FAKE_GH/comments-52.page2.json"
printf '[]' >"$FAKE_GH/comments-52.json"
check "run accounts for the commits: a record on page two" "#52 from $pushed" "$(cont "$(run)")"
command rm -f "$FAKE_GH/comments-52.page2.json"
# A record from a Project with a Distribution repo names each repo's count
# apart (#216); the Project's count still gives the start.
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed") in the Project repo, no commits after abc1234 in the Distribution repo"
check "run accounts for the commits: a record naming the Distribution repo" "#52 from $pushed" "$(cont "$(run)")"
# A record whose ticket finished, its close held for the loop-end review
# (#280): the commits are held for review, not a run to continue, and
# step.sh reads a review line, with the worker whose findings hold the rest.
review() { line_of "$1" review; }
held_head=$(g rev-parse HEAD)
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")" ', held for review'
out=$(run)
check "held for review: a review line" "#52 $pushed..$held_head, worker aa11" "$(review "$out")"
check "held for review: no continue line" "" "$(cont "$out")"
check "held for review: no push line" "" "$(pushl "$out")"
check "held for review: the loop offered" "$offer" "$(sup "$out")"
check "held for review: next line unchanged" "1 work in flight: 1 unpushed commits, in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "held for review: step.sh reads it" "review #52 $pushed..$held_head, worker aa11" \
    "$(sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/state-out" </dev/null)"
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed") in the Project repo, no commits after abc1234 in the Distribution repo" ', held for review'
check "held for review: a record naming the Distribution repo" "#52 $pushed..$held_head, worker aa11" "$(review "$(run)")"
# A ticket that did not finish still continues; a record from before #280,
# with no such part, reads as one.
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")" ', PR #9'
out=$(run)
check "not held: no review line" "" "$(review "$out")"
check "not held: continue line" "#52 from $pushed" "$(cont "$out")"
# Held work the record does not account for exactly is not reviewed as it.
record 52 'Supervised run of #52' "2 commits after $(g rev-parse --short "$pushed")" ', held for review'
out=$(run)
check "held, a count that does not match: no review line" "" "$(review "$out")"
check "held, a count that does not match: a push line" "$push52" "$(pushl "$out")"
# A loop holds every ticket's commits for one review: a later held ticket's
# commit after #52's is not #52's, and the review ends at #52's last commit.
g commit -q --allow-empty -m 'held53'
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")" ', held for review'
out=$(run)
check "held, a later ticket's commits after it: review to its own end" "#52 $pushed..$held_head, worker aa11" "$(review "$out")"
check "held, a later ticket's commits after it: no push line" "" "$(pushl "$out")"
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
check "not held, a later commit after it: no continue line" "" "$(cont "$(run)")"
# Every finished ticket held in a row is named on the one review line,
# oldest first (#333), up to the first commit no held record accounts for.
h53=$(g rev-parse HEAD)
g commit -q --allow-empty -m 'held54 one'
g commit -q --allow-empty -m 'held54 two'
h54=$(g rev-parse HEAD)
s0=$(g rev-parse --short "$pushed") s52=$(g rev-parse --short "$held_head") s53=$(g rev-parse --short "$h53")
rec_held() { record "$1" "Supervised run of #$1" "$2" ', held for review'; }
rec_held 52 "1 commit after $s0"
rec_held 53 "1 commit after $s52"
rec_held 54 "2 commits after $s53"
three="#52 $pushed..$held_head, worker aa11; #53 $held_head..$h53, worker aa11; #54 $h53..$h54, worker aa11"
out=$(run)
check "three held: all named in order" "$three" "$(review "$out")"
check "three held: no continue line" "" "$(cont "$out")"
check "three held: no push line" "" "$(pushl "$out")"
check "three held: the loop offered" "$offer" "$(sup "$out")"
printf '%s\n' "$out" >"$work/state-out"
step3() { sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/state-out" </dev/null; }
check "three held: step.sh names all three" "review $three" "$(step3)"
# The order is the commits', not the tickets' numbers.
rec_held 53 "2 commits after $s53"
rec_held 54 "1 commit after $s52"
check "three held: the commits' order" \
    "#52 $pushed..$held_head, worker aa11; #54 $held_head..$h53, worker aa11; #53 $h53..$h54, worker aa11" "$(review "$(run)")"
# A held ticket with no commits of its own waits for its close all the same.
rec_held 53 "no commits after $s52"
rec_held 54 "1 commit after $s52"
check "held with no commits: named in its place" \
    "#52 $pushed..$held_head, worker aa11; #53 $held_head..$held_head, worker aa11; #54 $held_head..$h53, worker aa11" "$(review "$(run)")"
# The list stops at the first commit no finished run accounts for.
rec_held 53 "1 commit after $s52"
command rm -f "$FAKE_GH/comments-54.json"
two="#52 $pushed..$held_head, worker aa11; #53 $held_head..$h53, worker aa11"
check "held, then unaccounted commits: only the held" "$two" "$(review "$(run)")"
record 54 'Supervised run of #54' "2 commits after $s53"
check "held, then a run left to continue: only the held" "$two" "$(review "$(run)")"
rec_held 54 "3 commits after $s53"
check "held, then a count past HEAD: only the held" "$two" "$(review "$(run)")"
rec_held 54 "2 commits after $s53"
record 53 'Supervised run of #53' "1 commit after $s52"
check "an unfinished ticket between: only the ones before it" "#52 $pushed..$held_head, worker aa11" "$(review "$(run)")"
# A newer record on a ticket replaces its held one.
rec_held 53 "1 commit after $s52"
jq -c '. + [{user: {login: "me"}, body: "## Hand run of #53\n\n- outcome: 1 commit"}]' "$FAKE_GH/comments-53.json" >"$work/c53" &&
    cp "$work/c53" "$FAKE_GH/comments-53.json"
check "a hand run after a held record: only the ones before it" "#52 $pushed..$held_head, worker aa11" "$(review "$(run)")"
# A record with no worker line cannot be reviewed, so it ends the list.
rec_held 53 "1 commit after $s52"
jq -c 'map(.body |= sub("- worker: [^\n]*\n"; ""))' "$FAKE_GH/comments-53.json" >"$work/c53" &&
    cp "$work/c53" "$FAKE_GH/comments-53.json"
check "a held record with no worker: only the ones before it" "#52 $pushed..$held_head, worker aa11" "$(review "$(run)")"
# The row starts at the upstream's commit, whichever ticket is the next step:
# one held later, or one never built that was moved ahead.
rec_held 53 "1 commit after $s52"
kids "$(issue 53 ready-for-agent)" "$(issue 52 ready-for-agent)" "$(issue 54 ready-for-agent)"
out=$(run)
check "held, the order changed since: all named" "$three" "$(review "$out")"
check "held, the order changed since: no push line" "" "$(pushl "$out")"
kids "$(issue 51 ready-for-agent)" "$(issue 52 ready-for-agent)"
printf '[]' >"$FAKE_GH/comments-51.json"
out=$(run)
check "held, an unbuilt ticket moved ahead: all named" "$three" "$(review "$out")"
check "held, an unbuilt ticket moved ahead: no push line" "" "$(pushl "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "held, an unbuilt ticket moved ahead: step.sh" "review $three" "$(step3)"
: >"$FAKE_GH/all-comments.fail"
out=$(run)
check "held, an unbuilt ticket moved ahead, records unread: refused" "not offered: the tickets' run records could not be read" "$(sup "$out")"
check "held, an unbuilt ticket moved ahead, records unread: no push line" "" "$(pushl "$out")"
command rm -f "$FAKE_GH/all-comments.fail" "$FAKE_GH/comments-51.json"
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
# A run with no commits that starts at the upstream's commit may have been
# reviewed long ago, so it is not in the row.
rec_held 50 "no commits after $s0"
check "an old held record with no commits: left out" "$three" "$(review "$(run)")"
command rm -f "$FAKE_GH/comments-50.json"
# When the other tickets' records cannot be read, the first is still named.
rec_held 53 "1 commit after $s52"
: >"$FAKE_GH/all-comments.fail"
out=$(run)
check "later held records unread: the first is named" "#52 $pushed..$held_head, worker aa11" "$(review "$out")"
has "later held records unread: said so" "review note: the other tickets' run records could not be read, so only #52 is named" "$out"
command rm -f "$FAKE_GH/all-comments.fail" "$FAKE_GH/comments-53.json" "$FAKE_GH/comments-54.json"
g reset -q --soft HEAD~3
# A ticket continues while each worker adds commits, up to four workers
# (#281). Each worker's record counts the commits since the run's first
# start, so a worker added commits when its count is above the one before.
# The workers are the newest records on the ticket with the run's start, back
# to a hand run's record or another start.
records() { # <ticket> <outcome or "hand">... -- the ticket's records, oldest first
    rt=$1; shift; rj='[]'
    for o in "$@"; do
        if [ "$o" = hand ]; then rb="## Hand run of #$rt

- outcome: 1 commit"
        else rb="## Supervised run of #$rt

- worker: aa11, claude-opus-5-5
- outcome: $o, ticket #$rt OPEN"; fi
        rj=$(printf '%s' "$rj" | jq -c --arg b "$rb" '. + [{user: {login: "me"}, body: $b}]')
    done
    printf '%s\n' "$rj" >"$FAKE_GH/comments-$rt.json"
}
g commit -q --allow-empty -m wip3
g commit -q --allow-empty -m wip4
ps=$(g rev-parse --short "$pushed")
step_of() { printf '%s\n' "$1" >"$work/state-out"; sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/state-out" </dev/null; }
records 52 "1 commit after $ps" "3 commits after $ps"
out=$(run)
check "workers: two that each added commits, a third continues" "#52 from $pushed" "$(cont "$out")"
check "workers: two that each added commits, step.sh reads it" "continue #52 from $pushed" "$(step_of "$out")"
records 52 "1 commit after $ps" "2 commits after $ps" "3 commits after $ps"
out=$(run)
check "workers: three that each added commits, a fourth continues" "#52 from $pushed" "$(cont "$out")"
check "workers: three that each added commits, step.sh reads it" "continue #52 from $pushed" "$(step_of "$out")"
check "workers: three that each added commits, the loop offered" "$offer" "$(sup "$out")"
capped52="not offered: #52's run ended at 4 workers, the most a ticket gets; its 3 unpushed commits wait for the maintainer"
records 52 "1 commit after $ps" "2 commits after $ps" "2 commits after $ps" "3 commits after $ps"
out=$(run)
check "workers: four ran, no fifth" "" "$(cont "$out")"
check "workers: four ran, refused" "$capped52" "$(sup "$out")"
check "workers: four ran, no push line" "" "$(pushl "$out")"
check "workers: four ran, step.sh stops" "stop: next: 1 work in flight: 3 unpushed commits, in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(step_of "$out")"
stalled52="not offered: #52's run stalled: worker 3 added no commits; its 3 unpushed commits wait for the maintainer"
records 52 "1 commit after $ps" "3 commits after $ps" "3 commits after $ps"
out=$(run)
check "workers: the last added no commits, no continue line" "" "$(cont "$out")"
check "workers: the last added no commits, stalled" "$stalled52" "$(sup "$out")"
check "workers: the last added no commits, no push line" "" "$(pushl "$out")"
# Records before a hand run, or with another start, are another run's.
records 52 "1 commit after $ps" "2 commits after $ps" hand "2 commits after $ps" "3 commits after $ps"
check "workers: a hand run ends the count" "#52 from $pushed" "$(cont "$(run)")"
records 52 "1 commit after abc1234" "2 commits after abc1234" "3 commits after abc1234" "2 commits after $ps" "3 commits after $ps"
check "workers: another start ends the count" "#52 from $pushed" "$(cont "$(run)")"
records 52 "3 commits after $ps"
check "workers: one worker continues" "#52 from $pushed" "$(cont "$(run)")"
# Another ticket moved ahead of #52 since (#338): the run is found from the
# upstream's commit, whichever ticket is the next step, so it still continues.
kids "$(issue 51 ready-for-agent)" "$(issue 52 ready-for-agent)"
printf '[]' >"$FAKE_GH/comments-51.json"
records 52 "1 commit after $ps" "3 commits after $ps"
out=$(run)
check "run behind the next step: next is the ticket moved ahead" "1 work in flight: 3 unpushed commits, in motion #24 t24; next child #51 (ready-for-agent, /implement #51, you type it; user-invoked): t51" "$(next "$out")"
check "run behind the next step: continue line" "#52 from $pushed" "$(cont "$out")"
check "run behind the next step: no push line" "" "$(pushl "$out")"
check "run behind the next step: first in the queue" "#52 #51" "$(queue "$out")"
check "run behind the next step: the loop offered" "$offer" "$(sup "$out")"
check "run behind the next step: step.sh continues it" "continue #52 from $pushed" "$(step_of "$out")"
records 52 "1 commit after $ps" "3 commits after $ps" "3 commits after $ps"
out=$(run)
check "run behind the next step, stalled: refused" "$stalled52" "$(sup "$out")"
check "run behind the next step, stalled: no continue line" "" "$(cont "$out")"
check "run behind the next step, stalled: no push line" "" "$(pushl "$out")"
records 52 "1 commit after $ps" "2 commits after $ps" "2 commits after $ps" "3 commits after $ps"
out=$(run)
check "run behind the next step, capped: refused" "$capped52" "$(sup "$out")"
check "run behind the next step, capped: no continue line" "" "$(cont "$out")"
check "run behind the next step, capped: no push line" "" "$(pushl "$out")"
check "run behind the next step, capped: step.sh stops" "stop: next: $(next "$out")" "$(step_of "$out")"
# Another ticket's record with the same start and count, its commits set
# aside since, does not hide the run that can continue.
records 52 "3 commits after $ps"
records 50 "3 commits after $ps"
check "two runs account, one of a closed ticket: continue line" "#52 from $pushed" "$(cont "$(run)")"
kids "$(issue 51 ready-for-agent)" "$(issue 50 ready-for-agent,parked)" "$(issue 52 ready-for-agent)"
check "two runs account, one of a parked ticket: continue line" "#52 from $pushed" "$(cont "$(run)")"
kids "$(issue 51 ready-for-agent)" "$(issue 50 ready-for-agent)" "$(issue 52 ready-for-agent)"
records 50 "3 commits after $ps" "3 commits after $ps"
check "two runs account, one stalled: continue line" "#52 from $pushed" "$(cont "$(run)")"
command rm -f "$FAKE_GH/comments-50.json"
kids "$(issue 51 ready-for-agent)" "$(issue 52 ready-for-agent)"
# The next step's own older record, of a run already pushed, hides nothing.
records 51 "1 commit after abc1234"
records 52 "3 commits after $ps"
check "run behind the next step, which has a record of its own" "#52 from $pushed" "$(cont "$(run)")"
printf '[]' >"$FAKE_GH/comments-51.json"
# Records that do not account for the commits exactly leave the push.
push51="#51 after 3 unpushed commits; /supervise asks to push them with git push origin main before its first launch"
records 52 "2 commits after $ps"
out=$(run)
check "run behind the next step, a count that does not match: no continue line" "" "$(cont "$out")"
check "run behind the next step, a count that does not match: a push line" "$push51" "$(pushl "$out")"
records 52 "3 commits after $ps" hand
out=$(run)
check "run behind the next step, a newer hand run: no continue line" "" "$(cont "$out")"
check "run behind the next step, a newer hand run: a push line" "$push51" "$(pushl "$out")"
# A run of an open ticket /supervise may not launch is refused, not continued
# and not pushed: one now blocked by the ticket moved ahead of it, or by hand.
notfree52="not offered: the 3 unpushed commits are an unfinished run of #52, which is not a ready-for-agent ticket free to start; they wait for the maintainer"
records 52 "3 commits after $ps"
for row in "blocked|$(issue 52 ready-for-agent 0 'Blocked by: #51')" "by hand|$(issue 52 ready-for-human)" "parked|$(issue 52 ready-for-agent,parked)"; do
    what=${row%%|*}
    kids "$(issue 51 ready-for-agent)" "${row#*|}" "$(issue 53 ready-for-agent)"
    out=$(run)
    check "run behind the next step, $what: refused" "$notfree52" "$(sup "$out")"
    check "run behind the next step, $what: no continue line" "" "$(cont "$out")"
    check "run behind the next step, $what: no push line" "" "$(pushl "$out")"
done
# A closed ticket's commits are nobody's to continue.
kids "$(issue 51 ready-for-agent)" "$(issue 53 ready-for-agent)"
out=$(run)
check "run of a closed ticket: no continue line" "" "$(cont "$out")"
check "run of a closed ticket: a push line" "$push51" "$(pushl "$out")"
# One ready ticket ahead of it: a run to continue is worth the loop.
issues "$(list "$(issue 51 ready-for-agent)" "$(issue 52 ready-for-agent)")"
check "case 2, run behind the next step: continue line" "#52 from $pushed" "$(cont "$(run)")"
# A run whose commits hold a merge is not one line of first parents.
kids "$(issue 51 ready-for-agent)" "$(issue 52 ready-for-agent)"
g checkout -q -b topic HEAD~1
g commit -q --allow-empty -m topic
g checkout -q main
g merge -q --no-ff --no-edit topic
records 52 "5 commits after $ps"
out=$(run)
check "run behind the next step, a merge in it: continue line" "#52 from $pushed" "$(cont "$out")"
check "run behind the next step, a merge in it: no push line" "" "$(pushl "$out")"
g reset -q --hard HEAD~1
g branch -q -D topic
command rm -f "$FAKE_GH/comments-51.json"
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
g reset -q --soft HEAD~2
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
# A queue of one is offered the loop when a run is there to continue (#221).
kids "$(issue 52 ready-for-agent)"
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
out=$(run)
check "run accounts, queue of one: the loop offered" "$offer" "$(sup "$out")"
check "run accounts, queue of one: continue line" "#52 from $pushed" "$(cont "$out")"
agents "$(list "$(row ee55 working 14)")"
out=$(run)
check "run accounts, queue of one, live session: refused" \
    "not offered: another live background session in $real: ee55 (working)" "$(sup "$out")"
check "run accounts, queue of one, live session: continue line" "#52 from $pushed" "$(cont "$out")"
agents '[]'
command rm -f "$FAKE_GH/comments-52.json"
check "unpushed and a queue of one: unchanged" "$unpushed1" "$(sup "$(run)")"
check "unpushed and a queue of one: no push line" "" "$(pushl "$(run)")"
# A read that worked might have found a run to continue, so the queue of one
# does not stand when the read fails.
: >"$FAKE_GH/comments-52.fail"
out=$(run)
check "queue of one, run records read fails: refused" "$unread52" "$(sup "$out")"
check "queue of one, run records read fails: no push line" "" "$(pushl "$out")"
check "queue of one, run records read fails: no continue line" "" "$(cont "$out")"
command rm -f "$FAKE_GH/comments-52.fail"
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
for bad in "Supervised run of #53|1 commit after $(g rev-parse --short "$pushed")|another ticket's record" \
    "Hand run of #52|1 commit after $(g rev-parse --short "$pushed")|a hand run's record" \
    "Supervised run of #52|no commits after $(g rev-parse --short "$pushed")|a no-commits record" \
    "Supervised run of #52|1 commit after 0000000|a start not in the repo" \
    "Supervised run of #52|2 commits after $(g rev-parse --short "$pushed")|a count that does not match"; do
    what=${bad##*|} rest=${bad%|*}
    record 52 "${rest%%|*}" "${rest#*|}"
    out=$(run)
    check "unpushed, $what: the loop offered after a push" "$offer" "$(sup "$out")"
    check "unpushed, $what: no continue line" "" "$(cont "$out")"
    check "unpushed, $what: a push line" "$push52" "$(pushl "$out")"
done
# A newer hand run after the supervised one: refused.
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
jq -c '. + [{user: {login: "me"}, body: "## Hand run of #52\n\n- outcome: 1 commit after abc1234"}]' \
    "$FAKE_GH/comments-52.json" >"$work/c.json"
command mv "$work/c.json" "$FAKE_GH/comments-52.json"
out=$(run)
check "unpushed, a newer hand run: the loop offered after a push" "$offer" "$(sup "$out")"
check "unpushed, a newer hand run: no continue line" "" "$(cont "$out")"
check "unpushed, a newer hand run: a push line" "$push52" "$(pushl "$out")"
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
# A commit made after the record, outside its range.
g commit -q --allow-empty -m stray
out=$(run)
check "unpushed, a stray commit: the loop offered after a push" "$offer" "$(sup "$out")"
check "unpushed, a stray commit: a push line counts both" "#52 after 2 unpushed commits; /supervise asks to push them with git push origin main before its first launch" "$(pushl "$out")"
check "unpushed, a stray commit: no continue line" "" "$(cont "$out")"
g reset -q --soft HEAD~1
# With an open PR as well, the PR is the refusal named, record or not: it
# comes first in launch.sh's order, and a push would not lift it (#313).
prs '[{"number":61,"title":"own pr","headRefName":"y","isCrossRepository":false}]'
out=$(run)
check "unpushed and an open PR: the PR named" "not offered: open PR #61 own pr [y]; settle it first" "$(sup "$out")"
check "unpushed and an open PR: no continue line" "" "$(cont "$out")"
check "unpushed and an open PR: no push line" "" "$(pushl "$out")"
prs '[]'
# A live session in the folder as well: unchanged, with no push to ask for.
command rm -f "$FAKE_GH/comments-52.json"
agents "$(list "$(row ee55 working 14)")"
out=$(run)
check "unpushed and a live session: unchanged" "$unpushed1" "$(sup "$out")"
check "unpushed and a live session: no push line" "" "$(pushl "$out")"
agents '[]'
# Case 2, no parent: the offer reads the case 2 ticket.
command rm -f "$FAKE_GH/sub-24.json" "$FAKE_GH/comments-52.json"
issues "$(list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
record 52 'Supervised run of #52' "1 commit after $(g rev-parse --short "$pushed")"
out=$(run)
check "case 2, run accounts: next line unchanged" "1 work in flight: 1 unpushed commits" "$(next "$out")"
check "case 2, run accounts: the loop offered" "$offer" "$(sup "$out")"
check "case 2, run accounts: continue line" "#52 from $pushed" "$(cont "$out")"
command rm -f "$FAKE_GH/comments-52.json"
out=$(run)
check "case 2, unpushed only: the loop offered" "$offer" "$(sup "$out")"
check "case 2, unpushed only: a push line" "$push52" "$(pushl "$out")"
check "case 2, unpushed only: no push-first line" "" "$(pushfirst "$out")"
: >"$FAKE_GH/comments-52.fail"
out=$(run)
check "case 2, run records read fails: refused" "$unread52" "$(sup "$out")"
check "case 2, run records read fails: no push line" "" "$(pushl "$out")"
check "case 2, run records read fails: next line unchanged" "1 work in flight: 1 unpushed commits" "$(next "$out")"
command rm -f "$FAKE_GH/comments-52.fail"
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
g push -q
prs '[{"number":61,"title":"own pr","headRefName":"y","isCrossRepository":false}]'
check "supervise: not offered with an open PR" "not offered: open PR #61 own pr [y]; settle it first" "$(sup "$(run)")"
prs '[]'

# step.sh takes only the first in-motion ticket's child.
issues "$(list "$(issue 23 ready-for-human,in-motion)" "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)")"
list "$(issue 52 ready-for-agent)" >"$FAKE_GH/sub-24.json"
check "supervise: not offered for a second in-motion ticket's child" \
    "not offered: other work in flight: in motion #23 t23; #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" \
    "$(sup "$(run)")"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)")"

# A by-hand next child with a ready child behind it (#207): the queue is
# empty, the reorder moving the ready child ahead of it is offered, and the
# loop over the queue after when it holds two or more. next: is unchanged, so
# step.sh still stops on the by-hand child.
. "$root/plugins/mp-ported-skills/skills/supervise/scripts/accept.sh"
hand26="1 work in flight: in motion #24 t24; next child #26 (ready-for-human, by hand): t26"
kids "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)"
out=$(run)
check "by hand: next line unchanged" "$hand26" "$(next "$out")"
check "by hand: step.sh still stops on the by-hand child" "" "$(accept_step "$(next "$out")")"
check "queue: empty when the next child is by hand" "" "$(queue "$out")"
check "queue: the line is printed when the next child is by hand" "queue: " "$(printf '%s\n' "$out" | grep '^queue:')"
check "by hand: the reorder ahead of the by-hand child" \
    "#52 (open child 2 of #24) ahead of #26 (open child 1): $(move 24 52 26); queue after: #52" "$(reorder "$out")"
check "supervise: by hand, a queue of one after the move" "$(one 52)" "$(sup "$out")"
# Every ready child behind the by-hand one is moved ahead of it in one
# reading (#253), in the parent's order, one reorder: line per move with the
# queue after on the last, and the loop is offered over them.
kids "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
out=$(run)
check "by hand: every ready child behind it is moved, the queue after on the last move" \
    "#52 (open child 2 of #24) ahead of #26 (open child 1): $(move 24 52 26)
#53 (open child 3 of #24) ahead of #26 (open child 1): $(move 24 53 26); queue after: #52 #53" "$(reorder "$out")"
check "supervise: by hand, two ready children behind it, the loop over them" "$offer" "$(sup "$out")"
check "by hand, two moved: next line unchanged" "$hand26" "$(next "$out")"
# Another by-hand child between the ready ones does not stop the moves.
kids "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" "$(issue 27 ready-for-human)" "$(issue 53 ready-for-agent)"
out=$(run)
check "by hand: a by-hand child between the ready ones does not stop the moves" \
    "#52 (open child 2 of #24) ahead of #26 (open child 1): $(move 24 52 26)
#53 (open child 4 of #24) ahead of #26 (open child 1): $(move 24 53 26); queue after: #52 #53" "$(reorder "$out")"
check "supervise: by hand, a by-hand child between, the loop over them" "$offer" "$(sup "$out")"
# A child blocked by an open ticket outside the queue is not moved.
kids "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent 0 'Blocked by: #9')"
out=$(run)
check "by hand: a child blocked outside the queue is not moved" \
    "#52 (open child 2 of #24) ahead of #26 (open child 1): $(move 24 52 26); queue after: #52" "$(reorder "$out")"
check "supervise: by hand, one moved, a queue of one" "$(one 52)" "$(sup "$out")"
# A child blocked only by a child moved before it is moved too.
kids "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent 0 'Blocked by: #52')" \
    "$(issue 54 ready-for-agent 0 'Blocked by: #53')"
check "by hand: a child freed by the moves before it is moved" \
    "#52 (open child 2 of #24) ahead of #26 (open child 1): $(move 24 52 26)
#53 (open child 3 of #24) ahead of #26 (open child 1): $(move 24 53 26)
#54 (open child 4 of #24) ahead of #26 (open child 1): $(move 24 54 26); queue after: #52 #53 #54" "$(reorder "$(run)")"
# A by-hand child ahead, freed by a move, ends the queue there, so no child
# is moved past the first by-hand child once it would no longer lengthen it.
kids "$(issue 27 ready-for-human 0 'Blocked by: #52')" "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" \
    "$(issue 53 ready-for-agent)"
check "by hand: no move once a by-hand child freed by a move ends the queue" \
    "#52 (open child 3 of #24) ahead of #26 (open child 2): $(move 24 52 26); queue after: #52" "$(reorder "$(run)")"
# One blocked by a child behind it in the order is not: the moves keep the
# parent's order, so it would still wait when the loop reached it.
kids "$(issue 26 ready-for-human)" "$(issue 53 ready-for-agent 0 'Blocked by: #52')" "$(issue 52 ready-for-agent)"
check "by hand: a child blocked by one behind it is not moved" \
    "#52 (open child 3 of #24) ahead of #26 (open child 1): $(move 24 52 26); queue after: #52" "$(reorder "$(run)")"
# A second ready child waiting on the moved one joins the queue after.
kids "$(issue 53 ready-for-agent 0 'Blocked by: #52')" "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)"
out=$(run)
check "by hand: the queue after holds both ready children" \
    "#52 (open child 3 of #24) ahead of #26 (open child 2): $(move 24 52 26); queue after: #52 #53" "$(reorder "$out")"
check "supervise: by hand, the loop over the queue after" "$offer" "$(sup "$out")"
check "by hand, two in the queue after: next line unchanged" "$hand26" "$(next "$out")"
check "by hand, two in the queue after: queue empty" "" "$(queue "$out")"
kids "$(issue 53 ready-for-agent 0 'Blocked by: #52')" "$(issue 26 enhancement)" "$(issue 52 ready-for-agent)"
out=$(run)
check "not ready: next line unchanged" "1 work in flight: in motion #24 t24; next child #26 (not ready): t26" "$(next "$out")"
check "not ready: queue empty" "" "$(queue "$out")"
check "not ready: the queue line is printed" "queue: " "$(printf '%s\n' "$out" | grep '^queue:')"
check "not ready: the reorder ahead of the not-ready child" \
    "#52 (open child 3 of #24) ahead of #26 (open child 2): $(move 24 52 26); queue after: #52 #53" "$(reorder "$out")"
check "not ready: the loop over the queue after" "$offer" "$(sup "$out")"
# No ready child that could go ahead: nothing printed beyond next:, as before.
for behind in "parked|$(issue 52 ready-for-agent,parked)" "blocked|$(issue 52 ready-for-agent 0 'Blocked by: #9')" \
    "not ready-for-agent|$(issue 52 ready-for-human)"; do
    kids "$(issue 26 ready-for-human)" "${behind#*|}"
    out=$(run)
    check "by hand, a ${behind%%|*} child behind: no reorder" "" "$(reorder "$out")"
    check "by hand, a ${behind%%|*} child behind: no queue line" "" "$(printf '%s\n' "$out" | grep '^queue:')"
    check "by hand, a ${behind%%|*} child behind: no supervise line" "" "$(sup "$out")"
    check "by hand, a ${behind%%|*} child behind: next line unchanged" "$hand26" "$(next "$out")"
done
# A tree step.sh would refuse, or other work in flight: no queue or reorder.
kids "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)"
echo x >"$proj/scratch"
out=$(run)
check "by hand, dirty tree: no queue line" "" "$(printf '%s\n' "$out" | grep '^queue:')"
check "by hand, dirty tree: no reorder" "" "$(reorder "$out")"
command rm -f "$proj/scratch"
# A queue of two after the move, which /implement's unpushed path would offer
# with a push: line.
kids "$(issue 53 ready-for-agent 0 'Blocked by: #52')" "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)"
g commit -q --allow-empty -m wip3
out=$(run)
check "by hand, unpushed commits: no queue line" "" "$(printf '%s\n' "$out" | grep '^queue:')"
check "by hand, unpushed commits: no reorder" "" "$(reorder "$out")"
check "by hand, unpushed commits: no supervise line" "" "$(sup "$out")"
g reset -q --hard HEAD~1
issues "$(list "$(issue 23 ready-for-human,in-motion)" "$(issue 24 ready-for-human,in-motion)" \
    "$(issue 26 ready-for-human)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
out=$(run)
check "by hand, other work in flight: no queue line" "" "$(printf '%s\n' "$out" | grep '^queue:')"
check "by hand, other work in flight: no reorder" "" "$(reorder "$out")"
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)")"
command rm -f "$FAKE_GH/sub-24.json"
check "supervise: no offer for an in-motion ticket" "" "$(sup "$(run)")"
issues "$(list "$(issue 31 needs-triage)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
out=$(run)
check "supervise: still offered when the runner-up is not /implement" "$offer" "$(sup "$out")"
issues "$(list "$(issue 81 ready-for-human)" "$(issue 31 needs-triage)")"
check "supervise: no offer for triage" "" "$(sup "$(run)")"
issues '[]'
check "supervise: no offer when nothing is in motion" "" "$(sup "$(run)")"
check "supervise: no offer when the tracker is unreached" "" "$(sup "$(FAKE_GH_FAIL=1 run)")"
issues "$saved_issues"

# --- tickets a /supervise loop holds (#279) -----------------------------------
# Between a loop's tickets, next.sh runs state.sh with MP_SUPERVISE_HELD
# naming the tickets whose work it holds for its loop-end review: they read
# as closed, and the unpushed commits next.sh checked are not in flight.
kept_held=$(command cat "$FAKE_GH/issues.json")
hrun() { (MP_SUPERVISE_HELD=$1 && export MP_SUPERVISE_HELD && run); }
kids "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent 0 'Blocked by: #52')" "$(issue 54 ready-for-agent)"
g commit -q --allow-empty -m "Work of #52, held"
out=$(hrun "52")
check "held: the next child after a held one, blocked only by it" \
    "1 work in flight: in motion #24 t24; next child #53 (ready-for-agent, /implement #53, you type it; user-invoked): t53" "$(next "$out")"
check "held: the unpushed commits are named as held" "0; unpushed commits: 1, held for this loop's review" \
    "$(line_of "$out" "uncommitted paths")"
check "held: the queue leaves the held ticket out" "#53 #54" "$(queue "$out")"
out=$(run)
check "held: unset, the same commits are work in flight" \
    "1 work in flight: 1 unpushed commits, in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52" "$(next "$out")"
# A ticket held without a parent, and one linked as a blocker.
issues "$(list "$(issue 61 ready-for-agent)" "$(issue 62 ready-for-agent 1)")"
printf '[{"number":61,"state":"open","repository_url":"https://api.github.com/repos/me/proj"}]' >"$FAKE_GH/deps-62.json"
check "held: a ticket a held one blocks by link is ready" "2 /implement #62 (you type it; user-invoked): #62 t62" "$(next "$(hrun "#61")")"
command rm -f "$FAKE_GH/deps-62.json"
g reset -q --hard origin/main
issues "$kept_held"

# --- a Distribution repo (#142) ---------------------------------------------
# A Project naming a Distribution repo in docs/agents/distribution-repo.md has
# that repo's git read too, and its work in flight is case 1. An in-motion
# parent's ready child is the step, so the /supervise line shows.
issues "$(list "$(issue 24 ready-for-human,in-motion)" "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)" >"$FAKE_GH/sub-24.json"
child="in motion #24 t24; next child #52 (ready-for-agent, /implement #52, you type it; user-invoked): t52"
before=$(run)
git init -q --bare "$work/dist.git"
dist="$work/dist"
git init -q -b main "$dist"
dg() { git -C "$dist" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
dg commit -q --allow-empty -m init
dg remote add origin "$work/dist.git"
dg push -qu origin main
dg remote set-head origin main
dist=$(CDPATH= cd -- "$dist" && pwd -P)
trust_dist() { # write rcfg's .claude.json trusting the Distribution repo
    jq -n --arg p "$dist" '{projects: {($p): {hasTrustDialogAccepted: true}}}' >"$rcfg/.claude.json"
}
trust_dist
printf '# Distribution repo\n\n../dist\n' >"$proj/docs/agents/distribution-repo.md"
g add docs
g commit -qm 'Name the Distribution repo'
g push -q
out=$(run)
check "dist: lines beside the Project's" "branch: main (default main), in sync with origin/main, as of last fetch
uncommitted paths: 0; unpushed commits: 0
distribution repo: $dist
distribution repo branch: main (default main), in sync with origin/main, as of last fetch
distribution repo uncommitted paths: 0; unpushed commits: 0" "$(printf '%s\n' "$out" | sed -n '1,5p')"
check "dist: clean, next is the child" "1 work in flight: $child" "$(next "$out")"
check "dist: clean, supervise offered" "$offer" "$(sup "$out")"
kept=$(command cat "$FAKE_GH/issues.json")
issues "$(list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
check "dist: clean, a ready ticket is case 2" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(next "$(run)")"
issues "$kept"
# launch.sh refuses a live background session in the Distribution repo too.
agents "$(list "$(row dd77 working 21 "$dist")")"
check "dist: a live session there, supervise not offered" \
    "not offered: another live background session in distribution repo $dist: dd77 (working)" "$(sup "$(run)")"
agents "$(list "$(row dd77 stopped null "$dist")")"
check "dist: a stopped session there, supervise offered" "$offer" "$(sup "$(run)")"
agents '[]'

echo x >"$dist/scratch"
out=$(run)
check "dist: uncommitted is case 1" "1 work in flight: 1 uncommitted paths in distribution repo $dist, $child" "$(next "$out")"
check "dist: uncommitted counted" "1; unpushed commits: 0" "$(line_of "$out" 'distribution repo uncommitted paths')"
check "dist: uncommitted, supervise not offered" "not offered: work in flight in distribution repo $dist: 1 uncommitted paths in distribution repo $dist" "$(sup "$out")"
command rm -f "$dist/scratch"

dg commit -q --allow-empty -m wip
out=$(run)
check "dist: unpushed, ahead of its upstream" "main (default main), ahead 1, behind 0 of origin/main, as of last fetch" "$(line_of "$out" 'distribution repo branch')"
check "dist: unpushed is case 1" "1 work in flight: 1 unpushed commits in distribution repo $dist, $child" "$(next "$out")"
check "dist: unpushed, supervise not offered" "not offered: work in flight in distribution repo $dist: 1 unpushed commits in distribution repo $dist" "$(sup "$out")"
check "dist: unpushed, no run record, no continue line" "" "$(cont "$out")"
# Unpushed commits only in the Distribution repo that the newest run record
# on the ticket accounts for exactly, by its Distribution range (#263): the
# loop is offered, and the continue: line names both starts, the Project's
# with no commits after it.
step_sh="$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh"
pstart=$(g rev-parse HEAD) dstart=$(dg rev-parse origin/main)
pshort=$(g rev-parse --short HEAD) dshort=$(dg rev-parse --short origin/main)
dist_unpushed1="not offered: work in flight in distribution repo $dist: 1 unpushed commits in distribution repo $dist"
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo"
out=$(run)
check "dist only, run accounts: next line unchanged" "1 work in flight: 1 unpushed commits in distribution repo $dist, $child" "$(next "$out")"
check "dist only, run accounts: the loop offered" "$offer" "$(sup "$out")"
check "dist only, run accounts: continue from both starts" "#52 from $pstart, dist start $dstart" "$(cont "$out")"
check "dist only, run accounts: no push line" "" "$(pushl "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "dist only, run accounts: step.sh continues it" "continue #52 from $pstart, dist start $dstart" "$(sh "$step_sh" --from "$work/state-out")"
# A finished run's held work names both ranges (#280).
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo" ', held for review'
out=$(run)
dhead=$(dg rev-parse HEAD)
check "dist only, held for review: both ranges" "#52 $pstart..$pstart, dist $dstart..$dhead, worker aa11" "$(review "$out")"
check "dist only, held for review: no continue line" "" "$(cont "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "dist only, held for review: step.sh reads it" "review #52 $pstart..$pstart, dist $dstart..$dhead, worker aa11" "$(sh "$step_sh" --from "$work/state-out")"
# A second held ticket (#333), with commits in both repos: its ranges follow
# the first's in each. A Distribution commit it does not name ends the list.
g commit -q --allow-empty -m 'held53'
dg commit -q --allow-empty -m 'held53'
p2=$(g rev-parse HEAD) d2=$(dg rev-parse HEAD) d1short=$(dg rev-parse --short "$dhead")
first52="#52 $pstart..$pstart, dist $dstart..$dhead, worker aa11"
record 53 'Supervised run of #53' "1 commit after $pshort in the Project repo, 1 commit after $d1short in the Distribution repo" ', held for review'
out=$(run)
check "dist, two held: both ranges of each" "$first52; #53 $pstart..$p2, dist $dhead..$d2, worker aa11" "$(review "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "dist, two held: step.sh reads it" "review $first52; #53 $pstart..$p2, dist $dhead..$d2, worker aa11" "$(sh "$step_sh" --from "$work/state-out")"
record 53 'Supervised run of #53' "1 commit after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo" ', held for review'
check "dist, two held: another Distribution start ends the list" "$first52" "$(review "$(run)")"
record 53 'Supervised run of #53' "1 commit after $pshort in the Project repo, commits unknown in the Distribution repo" ', held for review'
check "dist, two held: an uncounted Distribution commit ends the list" "$first52" "$(review "$(run)")"
command rm -f "$FAKE_GH/comments-53.json"
g reset -q --hard HEAD~1
dg reset -q --hard HEAD~1
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo"
# Commits in either repo that the record does not account for stop as work
# in flight.
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, 2 commits after $dshort in the Distribution repo"
out=$(run)
check "dist only, a count that does not match: refused" "$dist_unpushed1" "$(sup "$out")"
check "dist only, a count that does not match: no continue line" "" "$(cont "$out")"
check "dist only, a count that does not match: no push line" "" "$(pushl "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "dist only, a count that does not match: step.sh stops" "stop: next: 1 work in flight: 1 unpushed commits in distribution repo $dist, $child" "$(sh "$step_sh" --from "$work/state-out")"
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, Distribution repo commits not counted (no --dist-start)"
out=$(run)
check "dist only, a record that did not count the repo: refused" "$dist_unpushed1" "$(sup "$out")"
check "dist only, a record that did not count the repo: no continue line" "" "$(cont "$out")"
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, commits unknown in the Distribution repo"
out=$(run)
check "dist only, a record whose count there is unknown: refused" "$dist_unpushed1" "$(sup "$out")"
check "dist only, a record whose count there is unknown: no continue line" "" "$(cont "$out")"
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo"
g commit -q --allow-empty -m stray
out=$(run)
check "dist only, a stray Project commit: refused" "$unpushed1" "$(sup "$out")"
check "dist only, a stray Project commit: no continue line" "" "$(cont "$out")"
check "dist only, a stray Project commit: no push line" "" "$(pushl "$out")"
# Commits in both repos that the record accounts for.
record 52 'Supervised run of #52' "1 commit after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo"
out=$(run)
check "both repos, run accounts: the loop offered" "$offer" "$(sup "$out")"
check "both repos, run accounts: continue from both starts" "#52 from $pstart, dist start $dstart" "$(cont "$out")"
record 52 'Supervised run of #52' "1 commit after $pshort in the Project repo, no commits after $dshort in the Distribution repo"
out=$(run)
check "both repos, a Distribution commit the record lacks: refused" "$unpushed1" "$(sup "$out")"
check "both repos, a Distribution commit the record lacks: no continue line" "" "$(cont "$out")"
# The same run with another ticket moved ahead of it (#338).
record 52 'Supervised run of #52' "1 commit after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo"
dist_issues=$(command cat "$FAKE_GH/issues.json") dist_kids=$(command cat "$FAKE_GH/sub-24.json")
kids "$(issue 51 ready-for-agent)" "$(issue 52 ready-for-agent)"
printf '[]' >"$FAKE_GH/comments-51.json"
out=$(run)
check "both repos, run behind the next step: continue from both starts" "#52 from $pstart, dist start $dstart" "$(cont "$out")"
check "both repos, run behind the next step: the loop offered" "$offer" "$(sup "$out")"
check "both repos, run behind the next step: no push line" "" "$(pushl "$out")"
g reset -q --hard "$pstart"
record 52 'Supervised run of #52' "no commits after $pshort in the Project repo, 1 commit after $dshort in the Distribution repo"
out=$(run)
check "dist only, run behind the next step: continue from both starts" "#52 from $pstart, dist start $dstart" "$(cont "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "dist only, run behind the next step: step.sh continues it" "continue #52 from $pstart, dist start $dstart" "$(sh "$step_sh" --from "$work/state-out")"
command rm -f "$FAKE_GH/comments-51.json"
issues "$dist_issues"
printf '%s\n' "$dist_kids" >"$FAKE_GH/sub-24.json"
g reset -q --hard "$pstart"
command rm -f "$FAKE_GH/comments-52.json"
dg push -q
# Project commits only, with the Distribution repo clean: the Distribution
# start is the record's, or with none recorded, the repo's HEAD.
g commit -q --allow-empty -m wip
record 52 'Supervised run of #52' "1 commit after $pshort in the Project repo, no commits after $(dg rev-parse --short HEAD) in the Distribution repo"
out=$(run)
check "project only, the record names the Distribution start: continue" "#52 from $pstart, dist start $(dg rev-parse HEAD)" "$(cont "$out")"
record 52 'Supervised run of #52' "1 commit after $pshort in the Project repo, Distribution repo commits not counted (no --dist-start)"
out=$(run)
check "project only, no Distribution start recorded: continue from its HEAD" "#52 from $pstart, dist start $(dg rev-parse HEAD)" "$(cont "$out")"
record 52 'Supervised run of #52' "1 commit after $pshort in the Project repo, commits unknown in the Distribution repo"
check "project only, a Distribution count unknown: continue from its HEAD" "#52 from $pstart, dist start $(dg rev-parse HEAD)" "$(cont "$(run)")"
g reset -q --hard "$pstart"
command rm -f "$FAKE_GH/comments-52.json"

dg checkout -q -b feature
out=$(run)
check "dist: off its default branch is case 1" "1 work in flight: on feature not main in distribution repo $dist, $child" "$(next "$out")"
check "dist: off its default branch, supervise not offered" "not offered: work in flight in distribution repo $dist: on feature not main in distribution repo $dist" "$(sup "$out")"
dg checkout -q main

# The Project's own work comes first, then the Distribution repo's.
echo x >"$dist/scratch"
echo x >"$proj/scratch"
check "dist: the Project's items first" "1 work in flight: 1 uncommitted paths, 1 uncommitted paths in distribution repo $dist, $child" "$(next "$(run)")"
command rm -f "$dist/scratch" "$proj/scratch"

# unread_case2 <name> <not-read words>: with no in-motion parent and a ready
# ticket that would otherwise be case 2, the unread Distribution repo is
# case 1, the ticket the runner-up, and the offer still held back (#168).
unread_case2() {
    kept=$(command cat "$FAKE_GH/issues.json")
    issues "$(list "$(issue 52 ready-for-agent)" "$(issue 53 ready-for-agent)")"
    u_out=$(run)
    check "case 2 $1: next is case 1" "1 work in flight: distribution repo $2" "$(next "$u_out")"
    check "case 2 $1: runner-up is the ticket" "2 /implement #52 (you type it; user-invoked): #52 t52" "$(runner "$u_out")"
    check "case 2 $1: supervise not offered" "not offered: distribution repo $2" "$(sup "$u_out")"
    printf '%s\n' "$u_out" >"$work/state-out"
    check "case 2 $1: step.sh stops" "stop: next: 1 work in flight: distribution repo $2" "$(sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/state-out")"
    issues "$kept"
}

# The working tree's copy is read, as the other docs/agents files are.
printf '../gone\n' >"$proj/docs/agents/distribution-repo.md"
out=$(run)
check "dist: a missing path is not read" "$real/../gone not read: no such folder" "$(line_of "$out" 'distribution repo')"
check "dist: a missing path has no branch line" "" "$(line_of "$out" 'distribution repo branch')"
check "dist: a missing path, supervise not offered" "not offered: 1 uncommitted paths; commit or clear them first" "$(sup "$out")"
g stash -q
mkdir "$work/plain"
printf '../plain\n' >"$proj/docs/agents/distribution-repo.md"
g add docs
g commit -qm 'Point at a plain folder'
g push -q
plain=$(CDPATH= cd -- "$work/plain" && pwd -P)
out=$(run)
check "dist: not a git checkout is not read" "$plain not read: not a git checkout" "$(line_of "$out" 'distribution repo')"
# One that cannot be read is case 1 work in flight (#168), after git's items
# and before the in-motion ticket, so step.sh stops on it.
check "dist: not read is case 1" "1 work in flight: distribution repo $plain not read: not a git checkout, $child" "$(next "$out")"
check "dist: not read is never clean" "not offered: distribution repo $plain not read: not a git checkout" "$(sup "$out")"
printf '%s\n' "$out" >"$work/state-out"
check "dist: not read, step.sh stops" "stop: next: 1 work in flight: distribution repo $plain not read: not a git checkout, $child" "$(sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/state-out")"
check "dist: not read, tracker unreached, still case 1" "1 work in flight: distribution repo $plain not read: not a git checkout" "$(next "$(FAKE_GH_FAIL=1 run)")"
check "dist: not read, tracker unreached, runner-up" "none known: the tracker was not read" "$(runner "$(FAKE_GH_FAIL=1 run)")"
# A folder inside the Project is no repo of its own, and the Project is not
# its own Distribution repo.
printf 'docs\n' >"$proj/docs/agents/distribution-repo.md"
g commit -qam 'Point at a folder inside the Project'
g push -q
out=$(run)
check "dist: a folder inside the Project is not read" "$real/docs not read: not a git checkout" "$(line_of "$out" 'distribution repo')"
check "dist: a folder inside the Project, supervise not offered" "not offered: distribution repo $real/docs not read: not a git checkout" "$(sup "$out")"
unread_case2 inside "$real/docs not read: not a git checkout"
printf '.\n' >"$proj/docs/agents/distribution-repo.md"
g commit -qam 'Point at the Project'
g push -q
check "dist: the Project itself is not read" "$real not read: the Project's own repo" "$(line_of "$(run)" 'distribution repo')"
unread_case2 own-repo "$real not read: the Project's own repo"

# The path checks are launch.sh's (distribution-repo.sh, #209): for each
# reason the launch refuses a Distribution repo, the readout does not read
# it and holds its /supervise offer back. The launch runs against a profile
# holding only an implement skill, and is refused before it starts anything.
launch="$root/plugins/mp-ported-skills/skills/supervise/scripts/launch.sh"
push="$root/plugins/mp-ported-skills/skills/supervise/scripts/push.sh"
lcfg="$work/lcfg"
mkdir -p "$lcfg/plugins/cache/m/mattpocock-skills/1/skills/e/implement"
lcfg_real=$(CDPATH= cd -- "$lcfg" && pwd -P)
: >"$lcfg/plugins/cache/m/mattpocock-skills/1/skills/e/implement/SKILL.md"
launch_err() { # launch.sh's stderr less its setup: lines, and its status
    CLAUDE_CONFIG_DIR="$lcfg" sh "$launch" --dir "$proj" --ticket 52 </dev/null >/dev/null 2>"$work/launch-err"
    printf '%s %s' "$?" "$(grep -v '^setup: ' "$work/launch-err")"
}
name_dist() { # <path> -- name it in distribution-repo.md, committed and pushed
    printf '# Distribution repo\n\n%s\n' "$1" >"$proj/docs/agents/distribution-repo.md"
    g commit -qam "Name $1"
    g push -q
}
parity() { # <name> <path> <launch's words> <readout's words>
    out=$(run)
    check "parity $1: the launch refuses" "1 Error: Distribution repo $3; not launched" "$(launch_err)"
    check "parity $1: the readout does not read it" "$4" "$(line_of "$out" 'distribution repo')"
    check "parity $1: the readout holds its offer back" "not offered: distribution repo $4" "$(sup "$out")"
    unread_case2 "$1" "$4"
}
check "parity own-repo: the launch refuses" "1 Error: Distribution repo $real is the Project's own repo; name another repo in docs/agents/distribution-repo.md, or remove it; not launched" "$(launch_err)"
check "parity own-repo: the readout holds its offer back" "not offered: distribution repo $real not read: the Project's own repo" "$(sup "$(run)")"
name_dist ../gone
parity missing ../gone "$real/../gone, named in docs/agents/distribution-repo.md, is missing" "$real/../gone not read: no such folder"
name_dist ../plain
parity not-top ../plain "$plain is not a git checkout" "$plain not read: not a git checkout"
dg worktree add -q "$work/dist-linked" -b linked
linked=$(CDPATH= cd -- "$work/dist-linked" && pwd -P)
name_dist ../dist-linked
parity linked-worktree ../dist-linked "$linked is a linked git worktree, not its repo's main checkout; name the main checkout in docs/agents/distribution-repo.md" "$linked not read: a linked git worktree"

# Where each reads the path stays as it was: with origin's copy naming the
# linked worktree and a later commit, not yet pushed, naming the clean
# repo, the launch and the push act on origin's, and the readout names the
# working tree's.
printf '# Distribution repo\n\n../dist\n' >"$proj/docs/agents/distribution-repo.md"
g commit -qam 'Name the clean repo, unpushed'
check "two copies: the launch refuses origin's repo" "1 Error: Distribution repo $linked is a linked git worktree, not its repo's main checkout; name the main checkout in docs/agents/distribution-repo.md; not launched" "$(launch_err)"
out=$(sh "$push" --dir "$proj" --id 3fb49286 --start HEAD --dist-start HEAD --no-sweep --check </dev/null 2>&1)
check "two copies: the push checks origin's repo" "1 note no Distribution repo was recorded at 3fb49286's launch, so it was read from origin: $linked
Error: Distribution repo $linked is a linked git worktree, not its repo's main checkout" "$? $out"
check "two copies: the readout names the working tree's" "$dist" "$(line_of "$(run)" 'distribution repo')"
g reset -q --hard origin/main
dg worktree remove --force "$work/dist-linked"
dg branch -q -D linked
name_dist .
printf '# Distribution repo\n' >"$proj/docs/agents/distribution-repo.md"
g commit -qam 'No path'
g push -q
out=$(run)
check "dist: no path line is not read" "not read: Error: docs/agents/distribution-repo.md in the working tree names no path" "$(line_of "$out" 'distribution repo')"
check "dist: no path line, supervise not offered" "not offered: distribution repo not read: Error: docs/agents/distribution-repo.md in the working tree names no path" "$(sup "$out")"
unread_case2 no-path "not read: Error: docs/agents/distribution-repo.md in the working tree names no path"

# The trust check is launch.sh's too (distribution_trusted, #270): a
# Distribution repo this profile has not trusted gets no offer, and the
# reason names the one-time step; one whose trust cannot be read gets none.
name_dist ../dist
out=$(run)
check "trust: a trusted repo is offered" "$offer" "$(sup "$out")"
trusted_next=$(next "$out")
jq -n '{projects: {}}' >"$rcfg/.claude.json"
out=$(run)
check "trust: an untrusted repo is not offered" "not offered: distribution repo $dist is not trusted under this profile ($rcfg), so the launch refuses it; start \`claude\` there once with CLAUDE_CONFIG_DIR=$rcfg and choose \"Yes, I trust this folder\"" "$(sup "$out")"
check "trust: an untrusted repo is still read" "$dist" "$(line_of "$out" 'distribution repo')"
check "trust: an untrusted repo is not work in flight" "$trusted_next" "$(next "$out")"
# Unpushed commits as well: the untrusted repo is still the reason named,
# since a push would not lift it, and no push: or continue: line (#313).
g commit -q --allow-empty -m 'Unpushed beside an untrusted repo'
out=$(run)
check "trust: unpushed and untrusted, the repo named" "not offered: distribution repo $dist is not trusted under this profile ($rcfg), so the launch refuses it; start \`claude\` there once with CLAUDE_CONFIG_DIR=$rcfg and choose \"Yes, I trust this folder\"" "$(sup "$out")"
check "trust: unpushed and untrusted, no push line" "" "$(pushl "$out")"
check "trust: unpushed and untrusted, no continue line" "" "$(cont "$out")"
g reset -q --soft HEAD~1
check "trust: the launch refuses it too" "1 Error: Distribution repo $dist is not trusted under this profile ($lcfg_real), so claude --bg refuses its --add-dir; start \`claude\` there once with CLAUDE_CONFIG_DIR=$lcfg_real and choose \"Yes, I trust this folder\", then launch again; not launched" "$(launch_err)"
command rm -f "$rcfg/.claude.json"
check "trust: no .claude.json trusts nothing" "not offered: distribution repo $dist is not trusted under this profile ($rcfg), so the launch refuses it; start \`claude\` there once with CLAUDE_CONFIG_DIR=$rcfg and choose \"Yes, I trust this folder\"" "$(sup "$(run)")"
printf 'not json' >"$rcfg/.claude.json"
check "trust: an unreadable .claude.json is not offered" "not offered: whether distribution repo $dist is trusted could not be read: jq could not read $rcfg/.claude.json" "$(sup "$(run)")"
check "trust: no CLAUDE_CONFIG_DIR is not offered" "not offered: whether distribution repo $dist is trusted could not be read: CLAUDE_CONFIG_DIR is not set" "$(sup "$( (unset CLAUDE_CONFIG_DIR && run) )")"
check "trust: a CLAUDE_CONFIG_DIR that is no folder is not offered" "not offered: whether distribution repo $dist is trusted could not be read: CLAUDE_CONFIG_DIR $work/nocfg is not a directory" "$(sup "$( (CLAUDE_CONFIG_DIR=$work/nocfg && export CLAUDE_CONFIG_DIR && run) )")"
# Checked in the launch's order: an earlier refusal is the one named.
echo x >"$dist/scratch"
check "trust: the repo's own work in flight is named first" "not offered: work in flight in distribution repo $dist: 1 uncommitted paths in distribution repo $dist" "$(sup "$(run)")"
command rm -f "$dist/scratch"
trust_dist

g rm -q docs/agents/distribution-repo.md
g commit -qm 'No Distribution repo'
g push -q
check "dist: none named, output byte-identical" "$before" "$(run)"
command rm -f "$FAKE_GH/sub-24.json"
issues "$saved_issues"

# --- the tracker backend, from the doc's title (#233) ------------------------
tracker_sh="$root/plugins/mp-ported-skills/skills/supervise/scripts/tracker.sh"
backend() { (. "$tracker_sh" && tracker_backend "$1"); }
mkdir -p "$work/docs"
printf '# Issue tracker: Local Markdown\n\nThere are no GitHub Issues for this repo.\n' >"$work/docs/local.md"
printf '# Issue tracker: GitLab\n\nIssues live in GitLab.\n' >"$work/docs/gitlab.md"
printf '# Issues\n\nThey live as GitHub issues.\n' >"$work/docs/untitled.md"
printf '# Issues\n\nThey live in a spreadsheet.\n' >"$work/docs/plain.md"
check "backend: Local Markdown that mentions GitHub reads local" local "$(backend "$work/docs/local.md")"
check "backend: a GitLab title reads other" other "$(backend "$work/docs/gitlab.md")"
check "backend: this repo's own doc reads github" github "$(backend "$root/docs/agents/issue-tracker.md")"
check "backend: an untitled doc naming GitHub reads github" github "$(backend "$work/docs/untitled.md")"
check "backend: an untitled doc naming none reads other" other "$(backend "$work/docs/plain.md")"
check "backend: no doc reads none" none "$(backend "$work/docs/missing.md")"

# --- a Local Markdown tracker (#233) ----------------------------------------
# A scratch repo whose doc opens `# Issue tracker: Local Markdown`, run with a
# fake gh first on PATH that logs its call and exits 99: a Local Markdown
# read calls no gh.
lproj="$work/lproj"
git init -q -b main "$lproj"
mkdir -p "$lproj/docs/agents" "$work/gh99"
printf '# Issue tracker: Local Markdown\n\nIssues live in .scratch/. There are no GitHub Issues: never run gh issue against origin.\n' \
    >"$lproj/docs/agents/issue-tracker.md"
cp "$root/docs/agents/triage-labels.md" "$lproj/docs/agents/"
cat >"$work/gh99/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$GH99_LOG"
exit 99
EOF
chmod +x "$work/gh99/gh"
: >"$work/gh99.log"
lg() { git -C "$lproj" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
# ticket <slug> <NN> <header lines> [body] [comments]: .scratch/<slug>/issues/<NN>-t.md,
# titled t<NN without zeros>.
ticket() {
    mkdir -p "$lproj/.scratch/$1/issues"
    {
        printf '# t%s\n\n%s\n\n%s\n' "${2#0}" "$3" "${4:-Body.}"
        [ -z "${5:-}" ] || printf '\n## Comments\n\n%s\n' "$5"
    } >"$lproj/.scratch/$1/issues/$2-t.md"
}
fresh() { command rm -rf "$lproj/.scratch"; }
save() { lg add -A; lg commit -qm "${1:-Tickets}" --allow-empty; }
lrun() {
    (PATH="$work/gh99:$PATH" && GH99_LOG="$work/gh99.log" && export PATH GH99_LOG &&
        [ "$(command -v gh)" = "$work/gh99/gh" ] && sh "$state" "$lproj" </dev/null 2>&1)
}
save Init

out=$(lrun)
check "local: no .scratch is an empty tracker, read" "Local Markdown, read" "$(line_of "$out" tracker)"
check "local: no .scratch, nothing in motion" "7 nothing in motion" "$(next "$out")"

# Two feature folders, ranked by priority line, then folder, then NN.
ticket api 01 'Status: ready-for-agent' 'Priority: Low'
ticket api 02 'Status: ready-for-agent' '**Priority: High.** First.'
ticket api 03 'Status: ready-for-human' '**Priority: Medium.** Hand.'
ticket web 01 'Status: ready-for-agent' '**Priority: High.** Second.'
ticket web 02 'Status: ready-for-human'
ticket web 03 'Status: needs-triage'
ticket web 04 'Status: ready-for-agent
Blocked by: 02'
printf 'A loose note, no Status line.\n' >"$lproj/.scratch/note.md"
save
out=$(lrun)
check "local: tracker read" "Local Markdown, read" "$(line_of "$out" tracker)"
check "local: issues line" "0 unlabelled, 1 needs-triage, 0 needs-info (replied: not read), 4 ready-for-agent, 2 ready-for-human, 0 wayfinder:map" "$(line_of "$out" issues)"
check "local: ready in priority, folder, NN order" "api#02 t2; web#01 t1; api#01 t1" "$(line_of "$out" 'ready, blockers closed')"
check "local: by hand in priority, folder, NN order" "api#03 t3 (Medium); web#02 t2" "$(line_of "$out" 'by hand, blockers closed')"
check "local: next" "2 /implement api#02 (you type it; user-invoked): api#02 t2" "$(next "$out")"
check "local: runner-up, with no reply read" "3 /triage (you type it; user-invoked): 0 unlabelled, 1 needs-triage, replied needs-info: not read" "$(runner "$out")"
check "local: the needs-info reply read is skipped with a note" "needs-info replies are not read on Local Markdown, since its comments record no author" "$(line_of "$out" note)"
check "local: what a ready ticket unblocks" "none" "$(line_of "$out" unblocks)"
check "local: the queue names the ids" "api#02 web#01 api#01" "$(line_of "$out" queue)"
check "local: the loop is offered" "/mp-ported-skills:supervise $lproj --loop --model claude-opus-5-6 --effort medium (you type it; user-invoked)" "$(sup "$out")"
check "local: no unread line when all is read" "" "$(line_of "$out" unread)"
check "local: no PR line" "" "$(line_of "$out" 'open PRs from this repo')"

# One folder and a GitHub tracker holding the same tickets print the same
# case lines, ids aside, and the parked-without-a-state line on both (#145).
fresh
ticket solo 01 'Status: ready-for-agent' '**Priority: High.** First.'
ticket solo 02 'Status: ready-for-agent
Blocked by: 01'
ticket solo 03 'Status: ready-for-human' '**Priority: Medium.** Hand.'
ticket solo 04 'Status: ready-for-human' 'Priority: Low'
ticket solo 05 'Status: needs-triage
Labels: parked'
ticket solo 06 'Status: needs-triage'
save
# Ids aside, and the reply read, which Local Markdown skips by design.
local_out=$(lrun | sed -e 's/solo#0\([0-9]\)/#\1/g' -e 's/replied: not read/replied: none/' -e 's/replied needs-info: not read/replied needs-info: none/')
saved_gh_issues=$(cat "$FAKE_GH/issues.json")
issues "$(list "$(issue 1 ready-for-agent 0 '**Priority: High.** First.')" \
    "$(issue 2 ready-for-agent 0 'Blocked by: #1')" \
    "$(issue 3 ready-for-human 0 '**Priority: Medium.** Hand.')" \
    "$(issue 4 ready-for-human 0 'Priority: Low')" \
    "$(issue 5 needs-triage,parked)" "$(issue 6 needs-triage)")"
prs '[]'
gh_out=$(run)
issues "$saved_gh_issues"
check "parity: the GitHub side reads GitHub" "GitHub, reached" "$(line_of "$gh_out" tracker)"
for l in issues next runner-up 'ready, blockers closed' 'by hand, blockers closed' unblocks 'parked without a state label'; do
    check "parity: $l" "$(line_of "$gh_out" "$l")" "$(line_of "$local_out" "$l")"
done
check "parity: the parked ticket is named" "#5" "$(line_of "$local_out" 'parked without a state label')"

# Case 6 names a Local Markdown id as the other cases do.
fresh
ticket hand 01 'Status: ready-for-human' '**Priority: High.** Now.'
ticket hand 02 'Status: ready-for-human'
save
out=$(lrun)
check "local: case 6 names the id" "6 by hand (High): hand#01 t1" "$(next "$out")"
check "local: case 6's runner-up" "6 by hand: hand#02 t2" "$(runner "$out")"

# A Blocked by number resolves in the ticket's own folder: a closed blocker
# clears it, an open one does not, and two folders' 03s are told apart.
fresh
ticket dep 01 'Status: ready-for-agent
Blocked by: 03'
ticket dep 03 'Status: ready-for-human'
ticket dep2 01 'Status: ready-for-agent
Blocked by: 03'
ticket dep2 03 'Status: ready-for-human
Closed: 2026-11-01 -- done'
save
out=$(lrun)
check "blocked: an open blocker holds, a closed one in another folder clears" "dep2#01 t1" "$(line_of "$out" 'ready, blockers closed')"
check "blocked: the open blocker unblocks its ticket" "none" "$(line_of "$out" unblocks)"
ticket dep 03 'Status: ready-for-human
Closed: 2026-11-02 -- done'
save
out=$(lrun)
check "blocked: closing the blocker clears it" "dep#01 t1; dep2#01 t1" "$(line_of "$out" 'ready, blockers closed')"
# A number with no file stays a blocker, named on the unread line.
ticket dep 01 'Status: ready-for-agent
Blocked by: 09'
save
out=$(lrun)
check "blocked: a missing blocker holds" "dep2#01 t1" "$(line_of "$out" 'ready, blockers closed')"
check "blocked: a missing blocker is unread" "dep#09 (named on the Blocked by: line of .scratch/dep/issues/01-t.md, no such ticket)" "$(line_of "$out" unread)"

# A `<feature-slug>#<NN>` entry names that folder's ticket (#304): it holds
# while open and clears once closed, NN matched by value; a bare number on
# the same line still names the ticket's own folder.
fresh
ticket demo 01 'Status: ready-for-agent
Blocked by: other#2'
ticket demo 03 'Status: ready-for-human'
ticket demo 04 'Status: ready-for-agent
Blocked by: 03, other#02'
ticket other 02 'Status: ready-for-human'
save
out=$(lrun)
check "cross-folder: an open blocker in another folder holds" "none" "$(line_of "$out" 'ready, blockers closed')"
check "cross-folder: nothing unread" "" "$(line_of "$out" unread)"
check "cross-folder: the blocker unblocks nothing ready" "none" "$(line_of "$out" unblocks)"
ticket other 02 'Status: ready-for-human
Closed: 2026-12-01 -- done'
save
out=$(lrun)
check "cross-folder: closing it clears its ticket" "demo#01 t1" "$(line_of "$out" 'ready, blockers closed')"
check "cross-folder: a mixed line still holds on its own folder's blocker" "demo#03 t3" "$(line_of "$out" 'by hand, blockers closed')"
ticket demo 03 'Status: ready-for-human
Closed: 2026-12-02 -- done'
save
out=$(lrun)
check "cross-folder: a mixed line clears once both close" "demo#01 t1; demo#04 t4" "$(line_of "$out" 'ready, blockers closed')"
check "cross-folder: the queue names both" "demo#01 demo#04" "$(line_of "$out" queue)"
# A number with no file in the named folder, or a slug naming no folder,
# stays a blocker, named unread as written.
fresh
ticket demo 01 'Status: ready-for-agent
Blocked by: other#09'
ticket demo 02 'Status: ready-for-agent
Blocked by: nosuch#02'
ticket demo 03 'Status: ready-for-agent'
ticket other 02 'Status: ready-for-human'
save
out=$(lrun)
check "cross-folder: missing blockers hold" "demo#03 t3" "$(line_of "$out" 'ready, blockers closed')"
check "cross-folder: missing blockers are unread as written" \
    "nosuch#02 (named on the Blocked by: line of .scratch/demo/issues/02-t.md, no such ticket); other#09 (named on the Blocked by: line of .scratch/demo/issues/01-t.md, no such ticket)" \
    "$(line_of "$out" unread)"
# A ready ticket in one folder unblocks a ticket in another; digits inside a
# word after the entry (`-v2`) name no blocker of their own.
fresh
ticket demo 01 'Status: ready-for-agent
Blocked by: other#02-v2'
ticket demo 02 'Status: ready-for-human'
ticket other 02 'Status: ready-for-agent'
save
out=$(lrun)
check "cross-folder: a ready ticket unblocks another folder's" "other#02 unblocks demo#01" "$(line_of "$out" unblocks)"
check "cross-folder: no blocker read from inside a word" "" "$(line_of "$out" unread)"
ticket other 02 'Status: ready-for-agent
Closed: 2026-12-01 -- done'
save
out=$(lrun)
check "cross-folder: inside a word names no own-folder blocker" "demo#01 t1" "$(line_of "$out" 'ready, blockers closed')"

# Wayfinder tickets: resolved clears a blocker, claimed is open and never a
# step, and a Status that is no triage role is unread.
fresh
ticket way 01 'Type: task
Status: resolved'
ticket way 02 'Type: task
Status: claimed'
ticket way 03 'Status: ready-for-agent
Blocked by: 01'
ticket way 04 'Status: ready-for-agent
Blocked by: 02'
ticket way 05 'Status: someword'
save
out=$(lrun)
check "wayfinder: resolved clears, claimed blocks" "way#03 t3" "$(line_of "$out" 'ready, blockers closed')"
check "wayfinder: the step is the unblocked ticket" "2 /implement way#03 (you type it; user-invoked): way#03 t3" "$(next "$out")"
check "wayfinder: claimed is never the runner-up" "7 nothing else in motion: $ideas" "$(runner "$out")"
check "wayfinder: an unknown Status is unread with its path" ".scratch/way/issues/05-t.md (Status: someword)" "$(line_of "$out" unread)"

# An in-motion parent's next child passes over a ready-for-human child when a
# ready-for-agent one follows it, which stays on the by hand line.
fresh
ticket par 01 'Status: ready-for-human
Labels: in-motion'
ticket par 02 'Status: ready-for-human
Part of: 01-t'
ticket par 03 'Status: ready-for-agent
Part of: 01-t'
save
out=$(lrun)
check "parent: the ready-for-agent child goes first" \
    "1 work in flight: in motion par#01 t1; next child par#03 (ready-for-agent, /implement par#03, you type it; user-invoked): t3" "$(next "$out")"
check "parent: the passed-over child stays by hand" "par#02 t2" "$(line_of "$out" 'by hand, blockers closed')"
ticket par 03 'Status: ready-for-agent
Part of: 01-t
Blocked by: 02'
save
out=$(lrun)
check "parent: with no free ready-for-agent child after it, the hand child is next" \
    "1 work in flight: in motion par#01 t1; next child par#02 (ready-for-human, by hand): t2" "$(next "$out")"
# A child blocked by another folder's ticket waits on that ticket (#304).
ticket par 03 'Status: ready-for-agent
Part of: 01-t
Blocked by: other#01'
ticket other 01 'Status: ready-for-human'
save
out=$(lrun)
check "parent: a child blocked in another folder waits" \
    "1 work in flight: in motion par#01 t1; next child par#02 (ready-for-human, by hand): t2" "$(next "$out")"
ticket other 01 'Status: ready-for-human
Closed: 2026-12-01 -- done'
save
out=$(lrun)
check "parent: closing the other folder's blocker frees the child" \
    "1 work in flight: in motion par#01 t1; next child par#03 (ready-for-agent, /implement par#03, you type it; user-invoked): t3" "$(next "$out")"

# A park comment skips its ticket until a later comment that is not a run
# record follows it.
fresh
park='**2026-11-01.** **Parked.** A or B?'
record='**2026-11-02.** **Supervised run of pk#01.**

- outcome: no commits after abc1234'
ticket pk 01 'Status: ready-for-agent' 'Body.' "$park"
save
out=$(lrun)
check "park: a park comment skips the ticket" "none" "$(line_of "$out" 'ready, blockers closed')"
check "park: named as awaiting reply" "pk#01 t1" "$(line_of "$out" 'parked, awaiting reply')"
ticket pk 01 'Status: ready-for-agent' 'Body.' "$park

$record"
save
out=$(lrun)
check "park: a run record after it keeps it skipped" "none" "$(line_of "$out" 'ready, blockers closed')"
ticket pk 01 'Status: ready-for-agent' 'Body.' "$park

$record

**2026-11-03.** A."
save
out=$(lrun)
check "park: a plain comment after it brings it back" "pk#01 t1" "$(line_of "$out" 'ready, blockers closed')"

# Case 4: an open ticket a commit message closes, NN's zeros optional.
fresh
ticket fix 01 'Status: ready-for-agent'
save
lg commit -q --allow-empty -m 'Mend it' -m 'Closes fix#1'
out=$(lrun)
check "closed by a commit: case 4" "4 tracker and repo disagree: close fix#01 t1 (a commit message closes it, and its file has no Closed: line)" "$(next "$out")"

# A ticket file that cannot be read leaves the tracker unreached.
fresh
ticket bad 01 'Status: ready-for-agent'
save
chmod 000 "$lproj/.scratch/bad/issues/01-t.md"
if [ -r "$lproj/.scratch/bad/issues/01-t.md" ]; then
    pass=$((pass + 1)) # running as root: nothing is unreadable
else
    out=$(lrun)
    check "unreadable: tracker unreached" "Local Markdown, UNREACHED: .scratch/bad/issues/01-t.md could not be read" "$(line_of "$out" tracker)"
fi
chmod 644 "$lproj/.scratch/bad/issues/01-t.md"

# Header lines past a blank line (#306): a known key there is still a header,
# so its blocker holds, its Closed: line closes and its Labels: parked parks;
# an unknown key there starts the body.
fresh
ticket gap 01 'Status: ready-for-agent

Blocked by: 02'
ticket gap 02 'Status: ready-for-human'
ticket gap 03 'Status: ready-for-agent'
ticket gap 04 'Status: ready-for-human

Closed: 2026-12-01 -- done'
ticket gap 05 'Status: ready-for-agent

Labels: parked'
ticket gap 06 'Status: ready-for-agent

Note: a body paragraph
Blocked by: 02'
save
out=$(lrun)
check "gap: a blocker past a blank line holds, an unknown key starts the body" "gap#03 t3; gap#06 t6" "$(line_of "$out" 'ready, blockers closed')"
check "gap: a Closed: past a blank line closes" "gap#02 t2" "$(line_of "$out" 'by hand, blockers closed')"
check "gap: the queue leaves the blocked and parked tickets out" "gap#03 gap#06" "$(line_of "$out" queue)"
check "gap: nothing unread" "" "$(line_of "$out" unread)"

# A header key named twice (#312): the readout reads the first line, as
# ticket.sh's ticket_header does, names the repeat on the unread: line, and
# still weighs the ticket. A key named again below the header, in its
# Comments, is no repeat.
fresh
ticket rep 01 'Status: ready-for-agent

Status: ready-for-human'
ticket rep 02 'Status: ready-for-human
Status: ready-for-agent
Closed: 2026-12-01 -- done'
ticket rep 03 'Status: ready-for-human'
ticket rep 04 'Status: ready-for-agent
Blocked by: 02
Blocked by: 03'
ticket rep 05 'Status: ready-for-agent
Labels: a
Labels: b

Labels: c'
ticket rep 06 'Status: ready-for-agent' 'Body.' '**2026-12-01.** Moved.

Status: ready-for-human'
save
out=$(lrun)
ticket_sh="$root/plugins/mp-ported-skills/skills/supervise/scripts/ticket.sh"
check "repeat: ticket_header reads the first Status" "ready-for-agent" "$(. "$ticket_sh" && ticket_header "$lproj/.scratch/rep/issues/01-t.md" Status)"
check "repeat: the readout weighs the same file from its first Status, not by hand" "rep#03 t3" "$(line_of "$out" 'by hand, blockers closed')"
check "repeat: a repeated Blocked by: reads the first line's blockers" "rep#01 t1; rep#04 t4; rep#05 t5; rep#06 t6" "$(line_of "$out" 'ready, blockers closed')"
check "repeat: named on the unread: line, once per key, a Comments key and a closed ticket not" ".scratch/rep/issues/01-t.md (Status: named twice); .scratch/rep/issues/04-t.md (Blocked by: named twice); .scratch/rep/issues/05-t.md (Labels: named 3 times)" "$(line_of "$out" unread)"

# --- the supervise: offer on Local Markdown (#235) ---------------------------
# A queue of one refuses with the id; under an in-motion parent the queue is
# its children in NN order, and no reorder is offered past a by-hand child.
fresh
ticket one 01 'Status: ready-for-agent'
save
out=$(lrun)
check "local offer: a queue of one" "not offered: a queue of one (one#01); /supervise is worth running only for two or more tickets" "$(sup "$out")"
fresh
ticket mo 01 'Status: ready-for-human
Labels: in-motion'
ticket mo 02 'Status: ready-for-agent
Part of: 01-t'
ticket mo 03 'Status: ready-for-agent
Part of: 01-t'
ticket mo 04 'Status: ready-for-human
Part of: 01-t'
ticket mo 05 'Status: ready-for-agent
Part of: 01-t'
save
out=$(lrun)
check "local offer: a parent's children in NN order" "mo#02 mo#03 mo#05" "$(line_of "$out" queue)"
check "local offer: a parent's queue is offered" "/mp-ported-skills:supervise $lproj --loop --model claude-opus-5-6 --effort medium (you type it; user-invoked)" "$(sup "$out")"
check "local offer: no reorder line" "" "$(line_of "$out" reorder)"
ticket mo 02 'Status: ready-for-human
Part of: 01-t'
ticket mo 03 'Status: ready-for-human
Part of: 01-t'
ticket mo 05 'Status: ready-for-agent
Part of: 01-t
Blocked by: 04'
save
out=$(lrun)
check "local offer: a by-hand child, no reorder past it" "" "$(line_of "$out" reorder)"
check "local offer: a by-hand child, nothing offered" "" "$(sup "$out")"

# Unpushed commits a supervised run accounts for continue it: the record is
# the ticket file's comment, and the commits finish.sh and the supervisor
# made to .scratch/ after the run's are allowed.
fresh
ticket cr 01 'Status: ready-for-agent'
ticket cr 02 'Status: ready-for-agent'
save
git init -q --bare "$work/lorigin.git"
lg remote add origin "$work/lorigin.git"
lg push -q -u origin main 2>/dev/null
cstart=$(lg rev-parse HEAD)
cshort=$(lg rev-parse --short HEAD)
printf 'a\n' >"$lproj/a"; lg add a; lg commit -qm 'Work one'
printf 'b\n' >"$lproj/b"; lg add b; lg commit -qm 'Work two'
crec() { # <title> <outcome>: the run record finish.sh appends and commits
    printf '\n## Comments\n\n**2026-11-28.** **%s.**\n\n- worker: w1\n- outcome: %s\n' "$1" "$2" >>"$lproj/.scratch/cr/issues/01-t.md"
    lg commit -qam "Record a run of cr#01"
}
crec 'Supervised run of cr#01' "2 commits after $cshort, ticket cr#01 open"
out=$(lrun)
check "local continue: the run is continued" "cr#01 from $cstart" "$(line_of "$out" continue)"
check "local continue: the loop is offered" "/mp-ported-skills:supervise $lproj --loop --model claude-opus-5-6 --effort medium (you type it; user-invoked)" "$(sup "$out")"
check "local continue: step.sh reads it" "continue cr#01 from $cstart" \
    "$(printf '%s\n' "$out" >"$work/lstate.txt"; sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/lstate.txt" </dev/null)"
# A supervisor's later post on another ticket file is .scratch/ only too.
printf '\n## Comments\n\n**2026-11-28.** A summary.\n' >>"$lproj/.scratch/cr/issues/02-t.md"
lg commit -qam 'Post a loop summary'
out=$(lrun)
check "local continue: a later .scratch/ commit is allowed" "cr#01 from $cstart" "$(line_of "$out" continue)"
# Another ticket ahead of it in the order since (#338).
printf '# t0\n\nStatus: ready-for-agent\n' >"$lproj/.scratch/cr/issues/00-t.md"
lg add -A; lg commit -qm 'File cr#00'
out=$(lrun)
check "local continue: a run behind the next step" "cr#01 from $cstart" "$(line_of "$out" continue)"
check "local continue: a run behind the next step, no push line" "" "$(line_of "$out" push)"
crec 'Supervised run of cr#01' "3 commits after $cshort, ticket cr#01 open"
out=$(lrun)
check "local continue: a stalled run behind the next step" "" "$(line_of "$out" continue)$(line_of "$out" push)"
has "local continue: a stalled run behind the next step, refused" "cr#01's run stalled: worker 2 added no commits" "$(sup "$out")"
lg reset -q --hard HEAD~2
# A finished run's record (#280): held for review, to HEAD, the later
# .scratch/ commits included.
lg reset -q --hard HEAD~2
crec 'Supervised run of cr#01' "2 commits after $cshort, ticket cr#01 open, held for review"
out=$(lrun)
check "local held: a review line" "cr#01 $cstart..$(lg rev-parse HEAD), worker w1" "$(line_of "$out" review)"
check "local held: no continue line" "" "$(line_of "$out" continue)"
check "local held: step.sh reads it" "review cr#01 $cstart..$(lg rev-parse HEAD), worker w1" \
    "$(printf '%s\n' "$out" >"$work/lstate.txt"; sh "$root/plugins/mp-ported-skills/skills/supervise/scripts/step.sh" --from "$work/lstate.txt" </dev/null)"
# A second held ticket after it (#333): the commits that carry the records
# touch only .scratch/, and may stand between two tickets' ranges.
cend=$(lg rev-parse HEAD~1) c2start=$(lg rev-parse HEAD)
printf 'd\n' >"$lproj/d"; lg add d; lg commit -qm 'Work of cr#02'
printf '\n## Comments\n\n**2026-11-28.** **Supervised run of cr#02.**\n\n- worker: w2\n- outcome: 1 commit after %s, ticket cr#02 open, held for review\n' \
    "$(lg rev-parse --short "$c2start")" >>"$lproj/.scratch/cr/issues/02-t.md"
lg commit -qam 'Record a run of cr#02'
check "local held: two in a row, the last to HEAD" \
    "cr#01 $cstart..$cend, worker w1; cr#02 $c2start..$(lg rev-parse HEAD), worker w2" "$(line_of "$(lrun)" review)"
printf 'c\n' >"$lproj/c"; lg add c; lg commit -qm 'Hand work'
check "local held: two in a row, then hand work" \
    "cr#01 $cstart..$cend, worker w1; cr#02 $c2start..$(lg rev-parse HEAD~2), worker w2" "$(line_of "$(lrun)" review)"
lg reset -q --hard "$c2start"
# A second ticket whose own commit changes only .scratch/ keeps its range: the
# first ends at its own last commit, so declining the second pushes none of it.
printf 'note\n' >>"$lproj/.scratch/cr/issues/02-t.md"; lg commit -qam 'Work of cr#02'
printf '\n## Comments\n\n**2026-11-28.** **Supervised run of cr#02.**\n\n- worker: w2\n- outcome: 1 commit after %s, ticket cr#02 open, held for review\n' \
    "$(lg rev-parse --short "$c2start")" >>"$lproj/.scratch/cr/issues/02-t.md"
lg commit -qam 'Record a run of cr#02'
check "local held: a second run of .scratch/ commits only" \
    "cr#01 $cstart..$cend, worker w1; cr#02 $c2start..$(lg rev-parse HEAD), worker w2" "$(line_of "$(lrun)" review)"
lg reset -q --hard "$c2start"
lg reset -q --hard HEAD~1
crec 'Supervised run of cr#01' "2 commits after $cshort, ticket cr#01 open"
printf '\n## Comments\n\n**2026-11-28.** A summary.\n' >>"$lproj/.scratch/cr/issues/02-t.md"
lg commit -qam 'Post a loop summary'
# A commit outside .scratch/ after the record is no part of the run.
printf 'c\n' >"$lproj/c"; lg add c; lg commit -qm 'Hand work'
out=$(lrun)
check "local continue: a later code commit is not the run's" "" "$(line_of "$out" continue)"
check "local continue: it is offered as a push" "cr#01 after 5 unpushed commits; /supervise asks to push them with git push origin main before its first launch" "$(line_of "$out" push)"
lg reset -q --hard HEAD~1
# A hand run's record, or one naming another ticket, continues nothing.
lg reset -q --hard HEAD~2
crec 'Hand run of cr#01' "2 commits after $cshort, ticket cr#01 open"
out=$(lrun)
check "local continue: a hand run's record continues nothing" "" "$(line_of "$out" continue)"
lg reset -q --hard HEAD~1
crec 'Supervised run of cr#011' "2 commits after $cshort, ticket cr#011 open"
out=$(lrun)
check "local continue: another ticket's record continues nothing" "" "$(line_of "$out" continue)"
lg reset -q --hard HEAD~1
# The worker's own last commit may change only .scratch/ as well.
printf 'note\n' >>"$lproj/.scratch/cr/issues/02-t.md"; lg commit -qam 'Note on cr#02'
crec 'Supervised run of cr#01' "3 commits after $cshort, ticket cr#01 open"
out=$(lrun)
check "local continue: the run's last commit in .scratch/" "cr#01 from $cstart" "$(line_of "$out" continue)"
# A record that undercounts the run's code commits continues nothing.
lg reset -q --hard HEAD~1
crec 'Supervised run of cr#01' "1 commits after $cshort, ticket cr#01 open"
out=$(lrun)
check "local continue: an undercount continues nothing" "" "$(line_of "$out" continue)"
lg reset -q --hard "$cstart"
lg remote remove origin

check "local: gh is never called" "" "$(command cat "$work/gh99.log")"

# --- another tracker (#237) ---------------------------------------------------
# A doc titled for GitLab reads as neither backend, even when it names GitHub
# and .scratch/ holds ticket-shaped files: the readout says to weigh by hand,
# reads no ticket, and calls no gh.
printf '# Issue tracker: GitLab\n\nIssues live on GitLab; the GitHub repo is a mirror.\n' \
    >"$lproj/docs/agents/issue-tracker.md"
fresh
ticket api 01 'Status: ready-for-agent'
save 'GitLab tracker'
out=$(lrun)
check "other tracker: read it by hand" "not GitHub; read it per docs/agents/issue-tracker.md" "$(line_of "$out" tracker)"
check "other tracker: no ticket read from .scratch/" "" "$(printf '%s\n' "$out" | grep -e 'api#01' -e '\.scratch/api' -e ' t1$' -e ' t1 ')"
check "other tracker: the step says the tracker was not read" "undecided: git shows nothing in flight; the tracker was not read" "$(next "$out")"
check "other tracker: no supervise offer" "" "$(sup "$out" | grep '^/')"
check "other tracker: gh is never called" "" "$(command cat "$work/gh99.log")"
printf '# Issue tracker: Local Markdown\n' >"$lproj/docs/agents/issue-tracker.md"
save 'Local Markdown again'

# --- label strings from triage-labels.md ------------------------------------
sed 's/^\(| `ready-for-agent` *| \)`ready-for-agent`/\1`AFK`/' "$root/docs/agents/triage-labels.md" >"$proj/docs/agents/triage-labels.md"
g commit -qam 'Map ready-for-agent to AFK'
g push -q
issues "$(list "$(issue 70 AFK)" "$(issue 71 ready-for-agent)")"
out=$(run)
check "mapped label: ready by its string" "2 /implement #70 (you type it; user-invoked): #70 t70" "$(next "$out")"
has "mapped label: counted under its string" "1 AFK" "$out"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
