#!/bin/sh
# capturing-local-tracker.test.sh -- tests for the capturing skill's
# local-tracker.sh (#236): on a Local Markdown tracker a capture files a new
# ticket, writes a comment, moves a label or the in-motion label and closes
# a ticket by editing ticket files, and commits its edits in one commit,
# with no gh call. Also checks live-check.sh's Local Markdown path, which
# rewrites only the ticket's Status: line.
#
# A fake gh first on PATH exits 99 and logs its arguments, so any gh call
# shows. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/capturing-local-tracker.test.sh

set -u
unset CLAUDE_CODE_SESSION_ATTENDED GIT_DIR GIT_WORK_TREE 2>/dev/null || true

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scripts="$root/plugins/mp-ported-skills/skills/capturing/scripts"
script="$scripts/local-tracker.sh"
live="$scripts/live-check.sh"

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

work=$(mktemp -d)
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
[ -n "$work" ] && [ -d "$work" ] || { echo "no scratch folder"; exit 1; }

# --- fake gh ----------------------------------------------------------------
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >>"$FAKE_GH_LOG"
exit 99
EOF
chmod +x "$work/bin/gh"
PATH="$work/bin:$PATH"
export FAKE_GH_LOG="$work/gh.log"
[ "$(command -v gh)" = "$work/bin/gh" ] || { echo "FAIL fake gh is not first on PATH"; exit 1; }

repo="$work/repo"
today=$(date -u +%Y-%m-%d)
g() { git -C "$repo" "$@"; }

# fixture: a Local Markdown repo with two feature folders. api#01 is the
# parent of api#02 and api#03; web#01 holds in-motion.
fixture() {
    rm -rf "$repo"; : >"$FAKE_GH_LOG"
    git init -q -b main "$repo"
    g config commit.gpgsign false; g config user.name t; g config user.email t@t
    mkdir -p "$repo/docs/agents" "$repo/.scratch/api/issues" "$repo/.scratch/web/issues"
    echo '# Issue tracker: Local Markdown' >"$repo/docs/agents/issue-tracker.md"
    printf '# Parent\n\nStatus: ready-for-human\n\nPriority: Medium.\n' >"$repo/.scratch/api/issues/01-parent.md"
    printf '# Two\n\nStatus: ready-for-agent\nPart of: 01-parent\n\nPriority: Medium.\n' >"$repo/.scratch/api/issues/02-two.md"
    printf '# Three\n\nStatus: ready-for-agent\nPart of: 01-parent\nBlocked by: 02\n\nBody.\n' >"$repo/.scratch/api/issues/03-three.md"
    printf '# Web\n\nStatus: ready-for-agent\nLabels: enhancement, in-motion\n\nBody.\n' >"$repo/.scratch/web/issues/01-web.md"
    printf '# Done\n\nStatus: ready-for-agent\nLabels: in-motion\nClosed: 2026-11-01 -- done\n\nBody.\n' >"$repo/.scratch/web/issues/02-done.md"
    g add -A; g commit -q -m base
}
run() { (cd "$repo" && sh "$script" "$@" </dev/null 2>&1); }
gh_log() { cat "$FAKE_GH_LOG"; }
header() { # <file> <key>: the header line's value
    sed -n "s/^$2: //p" "$repo/$1" | head -n 1
}

# --- two findings, unattended: a comment and a new ticket, one commit --------
fixture
printf 'A finding for api#03: the step it waits on landed.\n' >"$work/c.md"
printf 'Priority: Low.\n\nA defect noticed in passing.\n' >"$work/n.md"
out=$(export CLAUDE_CODE_SESSION_ATTENDED=0; run comment 'api#03' --body-file "$work/c.md"); rc=$?
check "comment: exit 0" 0 "$rc"
check "comment: names the changed file" "changed: .scratch/api/issues/03-three.md (comment)" "$out"
check "comment: appended under ## Comments, dated" \
"## Comments

**$today.** A finding for api#03: the step it waits on landed." \
"$(sed -n '/^## Comments$/,$p' "$repo/.scratch/api/issues/03-three.md")"

out=$(export CLAUDE_CODE_SESSION_ATTENDED=0; run create --folder api --title 'Fix the defect' \
    --status needs-triage --part-of 01 --blocked-by none --body-file "$work/n.md"); rc=$?
check "create: exit 0" 0 "$rc"
check "create: names the new ticket and its file" \
"created: api#04 .scratch/api/issues/04-fix-the-defect.md
changed: .scratch/api/issues/04-fix-the-defect.md (new)" "$out"
check "create: the file's title, headers and body" \
"# Fix the defect

Status: needs-triage
Part of: 01-parent
Blocked by: none

Priority: Low.

A defect noticed in passing." "$(cat "$repo/.scratch/api/issues/04-fix-the-defect.md")"

out=$(run commit --message 'Capture findings' .scratch/api/issues/03-three.md .scratch/api/issues/04-fix-the-defect.md); rc=$?
check "commit: exit 0" 0 "$rc"
check "commit: one commit over both files" \
".scratch/api/issues/03-three.md
.scratch/api/issues/04-fix-the-defect.md" "$(g show --name-only --format= HEAD)"
check "commit: prints its sha and files" \
"committed $(g rev-parse --short HEAD): .scratch/api/issues/03-three.md .scratch/api/issues/04-fix-the-defect.md" "$out"
check "commit: two commits in all, base and capture" 2 "$(g rev-list --count HEAD)"
check "commit: signed off" yes "$(g log -1 --format=%B | grep -q '^Signed-off-by: ' && echo yes || echo no)"
check "commit: tree clean" "" "$(g status --porcelain)"
# Neither finding is listed as ungranted: unattended, before-clear.sh
# answers each with the Local Markdown line, not a grant read.
for a in issue-comment issue-create; do
    out=$(export CLAUDE_CODE_SESSION_ATTENDED=0; cd "$repo" && sh "$scripts/before-clear.sh" --action "$a" </dev/null 2>&1)
    check "two findings: $a is no shared action here" "local: not a shared action on this tracker" "$out"
done
check "two findings: no gh call" "" "$(gh_log)"

# --- create: status, placement and checks -----------------------------------
fixture
printf 'Body.\n' >"$work/n.md"
out=$(export CLAUDE_CODE_SESSION_ATTENDED=0; run create --folder api --title X --status ready-for-agent --body-file "$work/n.md"); rc=$?
check "create unattended: a ready status is refused" 1 "$rc"
check "create unattended: says why" "Error: an unattended capture files needs-triage, not ready-for-agent" "$out"
check "create unattended: no file" "" "$(g status --porcelain)"

out=$(run create --folder api --title 'Own work' --status ready-for-agent --label enhancement \
    --part-of 01 --blocked-by 02 --before 03 --body-file "$work/n.md"); rc=$?
check "create before: exit 0" 0 "$rc"
check "create before: names both files" \
"created: api#04 .scratch/api/issues/04-own-work.md
changed: .scratch/api/issues/04-own-work.md (new)
changed: .scratch/api/issues/03-three.md (Blocked by: 02, 04)" "$out"
check "create before: the later ticket is blocked by the new one" "02, 04" "$(header .scratch/api/issues/03-three.md 'Blocked by')"
check "create before: labels and blockers on the new file" \
"Status: ready-for-agent
Labels: enhancement
Part of: 01-parent
Blocked by: 02" "$(sed -n '3,6p' "$repo/.scratch/api/issues/04-own-work.md")"
check "create before: no file renamed" \
"?? .scratch/api/issues/04-own-work.md
 M .scratch/api/issues/03-three.md" "$(g status --porcelain | sort -r)"

fixture
out=$(run create --folder api --title X --status ready-for-agent --before 02 --body-file "$work/n.md")
check "create before a ticket with no Blocked by: line adds one" "04" "$(header .scratch/api/issues/02-two.md 'Blocked by')"
out=$(run create --folder api --title Y --status ready-for-agent --part-of 09 --body-file "$work/n.md"); rc=$?
check "create: a parent that is no ticket is refused" 1 "$rc"
check "create: names the missing parent" "Error: --part-of: no ticket api#9 in .scratch/api/issues/" "$out"
out=$(run create --folder api --title Y --status ready-for-agent --blocked-by '02, 08' --body-file "$work/n.md"); rc=$?
check "create: a blocker that is no ticket is refused" "1 Error: --blocked-by: no ticket api#8 in .scratch/api/issues/" "$rc $out"
out=$(run create --folder nope --title Y --status ready-for-agent --body-file "$work/n.md"); rc=$?
check "create: a folder that is not there is refused" "1 Error: no folder .scratch/nope/issues" "$rc $out"
out=$(run create --folder api --title Y --status in-motion --body-file "$work/n.md"); rc=$?
check "create: a status that is no triage role is refused" 1 "$rc"

# --- comment checks ---------------------------------------------------------
fixture
printf 'Fine.\n## Heading\n' >"$work/h.md"
out=$(run comment 'api#02' --body-file "$work/h.md"); rc=$?
check "comment: a #-heading is refused" "1 Error: line 2 of the body is a #-heading, which would end the ticket file's ## Comments section" "$rc $out"
printf '#12 landed.\n' >"$work/h.md"
out=$(run comment 'api#02' --body-file "$work/h.md"); rc=$?
check "comment: a line opening #12 is no heading" 0 "$rc"
printf '  \n' >"$work/b.md"
out=$(run comment 'api#02' --body-file "$work/b.md"); rc=$?
check "comment: a blank body is refused" 1 "$rc"
out=$(run comment 2 --body-file "$work/c.md"); rc=$?
check "comment: an issue number is refused" "1 Error: this tracker needs a Local Markdown id, <feature-slug>#<NN>, not '2'" "$rc $out"

# --- in-motion --------------------------------------------------------------
fixture
out=$(run in-motion 'api#02'); rc=$?
check "in-motion: exit 0" 0 "$rc"
check "in-motion: names both files" \
"changed: .scratch/api/issues/02-two.md (Labels: in-motion)
changed: .scratch/web/issues/01-web.md (Labels: enhancement)" "$out"
check "in-motion: exactly one open file holds it" ".scratch/api/issues/02-two.md" \
"$(cd "$repo" && grep -l '^Labels:.*in-motion' .scratch/*/issues/*.md | while read -r f; do grep -q '^Closed:' "$f" || echo "$f"; done)"
check "in-motion: the closed ticket is left alone" "in-motion" "$(header .scratch/web/issues/02-done.md Labels)"
out=$(run in-motion 'api#02')
check "in-motion again: nothing to change" "in-motion: none, api#02 already holds it and no other open ticket does" "$out"

fixture
printf '# Parent\n\nStatus: ready-for-human\nLabels: in-motion\n\nPriority: Medium.\n' >"$repo/.scratch/api/issues/01-parent.md"
g commit -q -am 'parent in motion'
out=$(run in-motion 'api#02')
check "in-motion: an in-motion parent keeps it" "in-motion: none, its parent api#01 holds in-motion and stays the work in flight" "$out"
check "in-motion parent: nothing changed" "" "$(g status --porcelain)"

fixture
out=$(run label 'web#01' --remove in-motion --add parked)
check "label: removes and adds" "changed: .scratch/web/issues/01-web.md (Labels: enhancement, parked)" "$out"
out=$(run label 'web#01' --remove enhancement --remove parked)
check "label: an empty list drops the line" "changed: .scratch/web/issues/01-web.md (Labels: none)" "$out"
check "label: no Labels: line left" "" "$(header .scratch/web/issues/01-web.md Labels)"

# --- close ------------------------------------------------------------------
fixture
out=$(run close 'api#02' --reason 'built in abc1234')
check "close: writes the Closed: line" "changed: .scratch/api/issues/02-two.md (Closed: $today -- built in abc1234)" "$out"
check "close: Status: unchanged" "ready-for-agent" "$(header .scratch/api/issues/02-two.md Status)"
out=$(run close 'web#02' --reason again); rc=$?
check "close: an already closed ticket is refused" 1 "$rc"

# --- commit checks ----------------------------------------------------------
fixture
mkdir -p "$repo/src"; echo x >"$repo/src/a"
out=$(run commit --message m src/a); rc=$?
check "commit: a file outside the tracker is refused" "1 Error: src/a is not a ticket file under .scratch/<feature-slug>/issues/" "$rc $out"
out=$(run commit --message m .scratch/api/issues/02-two.md); rc=$?
check "commit: a ticket file with no change is refused" "1 Error: .scratch/api/issues/02-two.md has no change to commit" "$rc $out"
check "commit checks: no commit made" 1 "$(g rev-list --count HEAD)"
mkdir -p "$repo/.scratch/a/b/issues"; echo x >"$repo/.scratch/a/b/issues/x.md"
out=$(run commit --message m .scratch/a/b/issues/x.md); rc=$?
check "commit: a file in a deeper issues folder is refused" "1 Error: .scratch/a/b/issues/x.md is not a ticket file under .scratch/<feature-slug>/issues/" "$rc $out"

# --- options go with their command ------------------------------------------
fixture
out=$(run close 'api#02' --reason r --body-file "$work/c.md"); rc=$?
check "an option another command reads is refused" "1 Error: --body-file goes with create, comment, not close" "$rc $out"
check "a refused option writes nothing" "" "$(g status --porcelain)"
out=$(run in-motion 'web#02'); rc=$?
check "in-motion: a closed ticket is refused" "1 Error: web#02 is closed, so it cannot be the work in flight" "$rc $out"
out=$(run create --folder api --title Z --status ready-for-agent --blocked-by '2,3' --body-file "$work/c.md")
check "create: blockers written as their files name them" "02, 03" "$(header .scratch/api/issues/04-z.md 'Blocked by')"
out=$(run create --folder api --title G --status ready-for-agent --blocked-by '*' --body-file "$work/c.md"); rc=$?
check "create: a blocker is not globbed" "1 Error: --blocked-by: not a ticket number: *" "$rc $out"

# A blocker in another feature folder is `<feature-slug>#<NN>` (#304).
fixture
out=$(run create --folder api --title Z --status ready-for-agent --blocked-by '2, web#1, api#3' --body-file "$work/c.md"); rc=$?
check "create: another folder's blocker is accepted" 0 "$rc"
check "create: another folder's blocker keeps its slug, its own folder's drops it" "02, web#01, 03" "$(header .scratch/api/issues/04-z.md 'Blocked by')"
out=$(run create --folder api --title Y --status ready-for-agent --blocked-by 'web#09' --body-file "$work/c.md"); rc=$?
check "create: a missing ticket in another folder is refused" "1 Error: --blocked-by: no ticket web#9 in .scratch/web/issues/" "$rc $out"
out=$(run create --folder api --title Y --status ready-for-agent --blocked-by 'nosuch#02' --body-file "$work/c.md"); rc=$?
check "create: a folder that is not there is refused as a blocker" "1 Error: --blocked-by: no ticket nosuch#2 in .scratch/nosuch/issues/" "$rc $out"
out=$(run create --folder api --title Y --status ready-for-agent --blocked-by '../x#02' --body-file "$work/c.md"); rc=$?
check "create: a blocker's slug that is no feature slug is refused" "1 Error: --blocked-by: not a <feature-slug>: ../x" "$rc $out"
check "create: refused blockers write nothing" "?? .scratch/api/issues/04-z.md" "$(g status --porcelain)"
out=$(run create --folder api --title H --status ready-for-agent --blocked-by '#2' --body-file "$work/c.md"); rc=$?
check "create: a bare #NN is in the folder" "0 02" "$rc $(header .scratch/api/issues/05-h.md 'Blocked by')"

# --- not Local Markdown -----------------------------------------------------
fixture
echo '# Issue tracker: GitHub' >"$repo/docs/agents/issue-tracker.md"
out=$(run comment 'api#02' --body-file "$work/c.md"); rc=$?
check "GitHub tracker: refused" "1 Error: local-tracker.sh writes a Local Markdown tracker, and docs/agents/issue-tracker.md names github" "$rc $out"

check "no gh call anywhere" "" "$(gh_log)"

# --- live-check.sh on Local Markdown ----------------------------------------
fixture
live_run() { (cd "$repo" && sh "$live" "$@" </dev/null 2>&1); }
before=$(cat "$repo/.scratch/api/issues/02-two.md")
out=$(live_run 'api#02'); rc=$?
check "live-check local dry run: exit 0" 0 "$rc"
check "live-check local dry run: the Status: edit, the parent, no move" \
"relabel: Status: ready-for-agent -> ready-for-human in .scratch/api/issues/02-two.md
parent: api#01
reorder: none, a Local Markdown tracker keeps no sub-issue order; resuming and /supervise pass over a ready-for-human child" "$out"
check "live-check local dry run: writes nothing" "" "$(g status --porcelain)"
out=$(live_run --apply 'api#02'); rc=$?
check "live-check local apply: exit 0" 0 "$rc"
check "live-check local apply: says what it applied" "applied: relabel" "$(printf '%s\n' "$out" | tail -n 1)"
check "live-check local apply: only that file changed" " M .scratch/api/issues/02-two.md" "$(g status --porcelain)"
check "live-check local apply: only its Status: line" \
"-Status: ready-for-agent
+Status: ready-for-human" "$(g diff -U0 | grep '^[-+][^-+]')"
out=$(live_run 'api#02')
check "live-check local: already ready-for-human" "relabel: none, api#02 is already ready-for-human" "$(printf '%s\n' "$out" | head -n 1)"
out=$(live_run 'api#03' | sed -n 2p)
check "live-check local: the parent from Part of:" "parent: api#01" "$out"
printf '# Lone\n\nStatus: ready-for-agent\n' >"$repo/.scratch/web/issues/03-lone.md"
check "live-check local: none when no Part of: line" "parent: none" "$(live_run 'web#03' | sed -n 2p)"
out=$(live_run 7); rc=$?
check "live-check local: an issue number is refused" 1 "$rc"
check "live-check: no gh call on Local Markdown" "" "$(gh_log)"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
