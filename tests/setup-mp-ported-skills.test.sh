#!/bin/sh
# setup-mp-ported-skills.test.sh -- tests for /setup-mp-ported-skills' script, which reports
# and turns on or off each profile feature: Remote Control, the status line
# and session titles, and writes a Project's supervision doc and Distribution
# repo file.
#
# Runs setup.sh against scratch profile directories: the report for a fresh
# profile, each feature on and off, and an existing settings.json kept and
# backed up, its earliest state kept across several changes. The status line
# cases: the statusLine written renders and follows CLAUDE_CONFIG_DIR, another
# command's statusLine (replaced alone when the copy is in sync), an edited
# copy (on and off), a copy with no stamp, a behind copy, a newer copy left
# alone, and an off that leaves another command's statusLine in place. Also no jq, invalid JSON and
# bad usage, flags on a feature they do not apply to included. Touches nothing outside its own mktemp directory.
#
# Usage: sh tests/setup-mp-ported-skills.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
plugin="$root/plugins/mp-ported-skills"
work=$(mktemp -d)
trap 'command rm -rf "$work"' EXIT
# Plugin copies below sit outside any checkout, so their commit is unknown.
GIT_CEILING_DIRECTORIES="$work"
export GIT_CEILING_DIRECTORIES
export CLAUDE_CONFIG_DIR="$work/.claude-running"
mkdir -p "$CLAUDE_CONFIG_DIR"
# The status line reads these; a session that sets them must not change what renders.
unset MP_SMART_ZONE_K MP_SESSION_TITLE CLAUDE_AUTOCOMPACT_PCT_OVERRIDE 2>/dev/null || true
# The distribution-repo cases run git in scratch repos.
unset CLAUDE_CODE_SESSION_ATTENDED GIT_DIR GIT_WORK_TREE 2>/dev/null || true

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
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi; }

plugin_at() { # <version>: a plugin copy at that version; prints its root
    p="$work/plugin-$1"
    if [ ! -d "$p" ]; then
        command cp -R "$plugin" "$p"
        jq --arg v "$1" '.version = $v' "$plugin/.claude-plugin/plugin.json" > "$p/.claude-plugin/plugin.json"
    fi
    echo "$p"
}
v1=$(plugin_at 1.0.0)
v2=$(plugin_at 1.1.0)
printf '# changed in 1.1.0\n' >> "$v2/scripts/status-line.sh"

# setup <plugin-root> <profile> <args...>: run setup.sh; stdout and stderr in
# $out, exit status in $rc.
setup() {
    _p=$1 _c=$2; shift 2
    out=$(sh "$_p/skills/setup-mp-ported-skills/scripts/setup.sh" --config-dir "$_c" "$@" </dev/null 2>&1); rc=$?
}
feature() { # <name>: that feature's line from $out, its leading spaces cut
    printf '%s\n' "$out" | sed -n "s/^  $1  *//p"
}
sl_cmd='sh "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/scripts/status-line.sh"'
settings() { jq -c "$2" "$1/settings.json"; }
first_backup() { ls "$1"/settings.json.pre-setup-mp-ported-skills-* | head -1; }
backups() { ls "$1" | grep -c '^settings\.json\.pre-setup-mp-ported-skills-'; }

# --- report: a fresh profile ------------------------------------------------
p="$work/fresh"; mkdir -p "$p"
setup "$v1" "$p" report
check "fresh: exit 0" "0" "$rc"
check "fresh: remote-control off" "off" "$(feature remote-control)"
check "fresh: status-line off" "off" "$(feature status-line)"
check "fresh: titles off" "off" "$(feature titles)"
check "fresh: report writes nothing" "" "$(ls -A "$p")"

# --- remote control -----------------------------------------------------------
setup "$v1" "$p" remote-control on
check "remote-control on: exit 0" "0" "$rc"
check "remote-control on: set" "true" "$(settings "$p" .remoteControlAtStartup)"
setup "$v1" "$p" report
check "remote-control on: reported" "on" "$(feature remote-control)"
setup "$v1" "$p" remote-control on
check "remote-control on again: exit 0" "0" "$rc"
has "remote-control on again: already" "already on" "$out"
setup "$v1" "$p" remote-control off
check "remote-control off: exit 0" "0" "$rc"
check "remote-control off: key removed" "false" "$(settings "$p" 'has("remoteControlAtStartup")')"

# --- titles -------------------------------------------------------------------
setup "$v1" "$p" titles on
check "titles on: exit 0" "0" "$rc"
check "titles on: env set" '"1"' "$(settings "$p" .env.MP_SESSION_TITLE)"
setup "$v1" "$p" report
check "titles on: reported" "on" "$(feature titles)"
setup "$v1" "$p" titles off
check "titles off: exit 0" "0" "$rc"
check "titles off: env emptied away" "false" "$(settings "$p" 'has("env")')"

# An existing settings.json keeps its other keys, and is backed up first.
p="$work/existing"; mkdir -p "$p"
printf '{"model":"opus","env":{"FOO":"bar"}}\n' > "$p/settings.json"
before=$(sha < "$p/settings.json")
setup "$v1" "$p" titles on
check "existing: other keys kept" '{"model":"opus","env":{"FOO":"bar","MP_SESSION_TITLE":"1"}}' "$(settings "$p" .)"
check "existing: backed up" "$before" "$(sha < "$(first_backup "$p")")"
has "existing: says where" "backed up to $p/settings.json.pre-setup-mp-ported-skills-" "$out"
setup "$v1" "$p" titles off
check "existing: off keeps other env" '{"model":"opus","env":{"FOO":"bar"}}' "$(settings "$p" .)"
# Several changes in a row keep the state before the first.
setup "$v1" "$p" remote-control on
check "backups: the earliest survives" "$before" "$(sha < "$(first_backup "$p")")"
jq '.env.MP_SESSION_TITLE = "0"' "$p/settings.json" > "$p/s" && command mv -f "$p/s" "$p/settings.json"
setup "$v1" "$p" report
check "existing: titles set to 0 reads off" "off" "$(feature titles)"

# --- status line ----------------------------------------------------------------
p="$work/sl"; mkdir -p "$p"
setup "$v1" "$p" status-line on
check "sl on: exit 0" "0" "$rc"
check "sl on: statusLine set" "$sl_cmd" "$(jq -r .statusLine.command "$p/settings.json")"
check "sl on: copy made" "" "$(cmp "$v1/scripts/status-line.sh" "$p/scripts/status-line.sh" 2>&1)"
check "sl on: base copied" "" "$(cmp "$v1/scripts/status-line-base.sh" "$p/scripts/status-line-base.sh" 2>&1)"
check "sl on: tag helper copied" "" "$(cmp "$v1/scripts/session-tag.sh" "$p/scripts/session-tag.sh" 2>&1)"
check "sl on: stamped" "plugin: mp-ported-skills 1.0.0" "$(sed -n 1p "$p/scripts/status-line.source")"
setup "$v1" "$p" report
check "sl on: reported" "on" "$(feature status-line)"
setup "$v1" "$p" status-line on
check "sl on again: exit 0" "0" "$rc"
has "sl on again: already" "already on" "$out"

# The statusLine written runs the profile's copy, and follows CLAUDE_CONFIG_DIR
# at run time: settings copied into another profile run that profile's copy.
sl_payload='{"model":{"display_name":"Opus"},"workspace":{"project_dir":"/nowhere"},"session_id":"s1","context_window":{"used_percentage":7,"remaining_percentage":93,"context_window_size":1000000}}'
run_sl() { # <profile>: render through the statusLine command in its settings
    printf '%s' "$sl_payload" | WORKSTREAM_KIT_CONTEXT_DIR="$work/ctx" CLAUDE_CONFIG_DIR="$1" \
        sh -c "$(jq -r .statusLine.command "$1/settings.json")" | sed 's/\x1b\[[0-9;]*m//g'
}
mkdir -p "$work/ctx"
check "sl on: the command renders" "[Opus] 46% of zone" "$(run_sl "$p" | sed -n 2p)"
p2="$work/sl-copied"; mkdir -p "$p2/scripts"
command cp -f "$p/settings.json" "$p2/settings.json"
printf 'echo copied-profile-script\n' > "$p2/scripts/status-line.sh"
check "sl on: the command follows CLAUDE_CONFIG_DIR" "copied-profile-script" "$(run_sl "$p2")"

# Only statusLine differs: --replace-statusline sets it and leaves the in-sync
# copy and its stamp alone.
p3="$work/sl-only"; mkdir -p "$p3"
setup "$v1" "$p3" status-line on
jq '.statusLine.command = "my-line.sh"' "$p3/settings.json" > "$p3/s" && command mv -f "$p3/s" "$p3/settings.json"
stamp_before=$(cat "$p3/scripts/status-line.source")
copy_before=$(ls -i "$p3/scripts/status-line.sh")
setup "$v1" "$p3" status-line on --replace-statusline
check "sl only statusLine: exit 0" "0" "$rc"
check "sl only statusLine: set" "$sl_cmd" "$(jq -r .statusLine.command "$p3/settings.json")"
check "sl only statusLine: stamp untouched" "$stamp_before" "$(cat "$p3/scripts/status-line.source")"
check "sl only statusLine: copy not rewritten" "$copy_before" "$(ls -i "$p3/scripts/status-line.sh")"
check "sl only statusLine: reports no copy" "0" "$(printf '%s\n' "$out" | grep -c 'copied from')"

# A behind copy is reported as on, and turning on again updates it.
setup "$v2" "$p" report
check "sl behind: reported on" "on" "$(feature status-line)"
has "sl behind: says the hook updates it" "behind" "$out"
has "sl behind: says the update reaches every project" "behind this plugin's 1.1.0; the next session start that loads the plugin updates it, for every project in the profile" "$out"
setup "$v2" "$p" status-line on
check "sl behind on: updated" "" "$(cmp "$v2/scripts/status-line.sh" "$p/scripts/status-line.sh" 2>&1)"
check "sl behind on: restamped" "plugin: mp-ported-skills 1.1.0" "$(sed -n 1p "$p/scripts/status-line.source")"

# A newer copy is on, and an older plugin never downgrades it.
setup "$v1" "$p" status-line on
check "sl newer: exit 0" "0" "$rc"
check "sl newer: not downgraded" "" "$(cmp "$v2/scripts/status-line.sh" "$p/scripts/status-line.sh" 2>&1)"
check "sl newer: stamp kept" "plugin: mp-ported-skills 1.1.0" "$(sed -n 1p "$p/scripts/status-line.source")"

# A pre-release copy read by a later plain release: neither is known to be
# older, so it is reported, and replaced only with --force.
vrc=$(plugin_at 1.2.0-rc1)
printf '# changed in 1.2.0-rc1\n' >> "$vrc/scripts/status-line.sh"
v3=$(plugin_at 2.0.0)
printf '# changed in 2.0.0\n' >> "$v3/scripts/status-line.sh"
pu="$work/sl-unordered"; mkdir -p "$pu"
setup "$vrc" "$pu" status-line on
setup "$v3" "$pu" report
check "sl unordered: reported on" "on" "$(feature status-line)"
has "sl unordered: says it cannot be ordered" "cannot be ordered" "$out"
setup "$v3" "$pu" status-line on
check "sl unordered on: refused" "1" "$rc"
has "sl unordered on: needs --force" "--force" "$out"
check "sl unordered on: copy kept" "" "$(cmp "$vrc/scripts/status-line.sh" "$pu/scripts/status-line.sh" 2>&1)"
setup "$v3" "$pu" status-line on --force
check "sl unordered --force: exit 0" "0" "$rc"
check "sl unordered --force: replaced" "" "$(cmp "$v3/scripts/status-line.sh" "$pu/scripts/status-line.sh" 2>&1)"
check "sl unordered --force: restamped" "plugin: mp-ported-skills 2.0.0" "$(sed -n 1p "$pu/scripts/status-line.source")"

# An edited copy reads as modified; on and off both refuse without --force.
printf '# local edit\n' >> "$p/scripts/status-line.sh"
edited=$(sha < "$p/scripts/status-line.sh")
setup "$v2" "$p" report
check "sl modified: reported" "modified" "$(feature status-line)"
has "sl modified: names the file" "scripts/status-line.sh" "$out"
setup "$v2" "$p" status-line on
check "sl modified on: refused" "1" "$rc"
has "sl modified on: needs --force" "--force" "$out"
check "sl modified on: edit kept" "$edited" "$(sha < "$p/scripts/status-line.sh")"
setup "$v2" "$p" status-line off
check "sl modified off: refused" "1" "$rc"
check "sl modified off: edit kept" "$edited" "$(sha < "$p/scripts/status-line.sh")"
check "sl modified off: statusLine kept" "$sl_cmd" "$(jq -r .statusLine.command "$p/settings.json")"
setup "$v2" "$p" status-line on --force
check "sl modified on --force: exit 0" "0" "$rc"
check "sl modified on --force: replaced" "" "$(cmp "$v2/scripts/status-line.sh" "$p/scripts/status-line.sh" 2>&1)"

# Off removes statusLine, the copies and the stamp.
setup "$v2" "$p" status-line off
check "sl off: exit 0" "0" "$rc"
check "sl off: statusLine removed" "false" "$(settings "$p" 'has("statusLine")')"
check "sl off: copies and stamp removed" "" "$(ls -A "$p/scripts" 2>/dev/null)"
setup "$v2" "$p" report
check "sl off: reported" "off" "$(feature status-line)"
setup "$v2" "$p" status-line off
check "sl off again: exit 0" "0" "$rc"
has "sl off again: already" "already off" "$out"

# Another command's statusLine is replaced only with --replace-statusline.
p="$work/other"; mkdir -p "$p"
printf '{"statusLine":{"type":"command","command":"my-line.sh"}}\n' > "$p/settings.json"
setup "$v1" "$p" report
has "sl other: reported" "my-line.sh" "$out"
setup "$v1" "$p" status-line on
check "sl other on: refused" "1" "$rc"
has "sl other on: needs --replace-statusline" "--replace-statusline" "$out"
check "sl other on: nothing copied" "no" "$([ -e "$p/scripts" ] && echo yes || echo no)"
check "sl other on: statusLine kept" "my-line.sh" "$(jq -r .statusLine.command "$p/settings.json")"
setup "$v1" "$p" status-line on --replace-statusline
check "sl other --replace: exit 0" "0" "$rc"
check "sl other --replace: replaced" "$sl_cmd" "$(jq -r .statusLine.command "$p/settings.json")"
check "sl other --replace: backup holds the old one" "my-line.sh" \
    "$(jq -r .statusLine.command "$(first_backup "$p")")"

# A copy with no stamp is of unknown origin: the report shows it, and on
# replaces it only with --force.
p="$work/foreign"; mkdir -p "$p/scripts"; printf '# mine\n' > "$p/scripts/status-line.sh"
setup "$v1" "$p" report
check "sl foreign: reported off" "off" "$(feature status-line)"
has "sl foreign: named" "scripts/status-line.sh  present with no install stamp" "$out"
setup "$v1" "$p" status-line on
check "sl foreign on: refused" "1" "$rc"
check "sl foreign on: kept" "# mine" "$(cat "$p/scripts/status-line.sh")"
check "sl foreign on: no settings written" "no" "$([ -f "$p/settings.json" ] && echo yes || echo no)"
setup "$v1" "$p" status-line on --force
check "sl foreign --force: exit 0" "0" "$rc"
check "sl foreign --force: replaced" "" "$(cmp "$v1/scripts/status-line.sh" "$p/scripts/status-line.sh" 2>&1)"

# Off with another command's statusLine removes our copy and leaves theirs.
p="$work/otheroff"; mkdir -p "$p"
setup "$v1" "$p" status-line on
jq '.statusLine.command = "my-line.sh"' "$p/settings.json" > "$p/s" && command mv -f "$p/s" "$p/settings.json"
setup "$v1" "$p" status-line off
check "sl off, other command: exit 0" "0" "$rc"
check "sl off, other command: kept" "my-line.sh" "$(jq -r .statusLine.command "$p/settings.json")"
check "sl off, other command: copy removed" "no" "$([ -f "$p/scripts/status-line.source" ] && echo yes || echo no)"

# --- supervision-doc (#58) --------------------------------------------------
p="$work/fresh"
proj="$work/project"; mkdir -p "$proj"
setup "$v1" "$p" --project-dir "$proj" report
check "supervision-doc: absent in a fresh project" "absent" "$(feature supervision-doc)"
has "supervision-doc: report names the project" "$proj" "$out"
check "supervision-doc: report writes nothing in the project" "" "$(ls -A "$proj")"

setup "$v1" "$p" --project-dir "$proj" supervision-doc write
check "supervision-doc write: exit 0" "0" "$rc"
check "supervision-doc write: file created" "./docs/agents/supervision.md" "$(cd "$proj" && find . -type f)"
has "supervision-doc write: has a Grants heading" "## Grants" "$(cat "$proj/docs/agents/supervision.md")"
has "supervision-doc write: says an empty file grants nothing" "grants nothing" "$(cat "$proj/docs/agents/supervision.md")"
has "supervision-doc write: lists distribution-push" "       distribution-push" "$(cat "$proj/docs/agents/supervision.md")"
has "supervision-doc write: lists checked-push" "       checked-push   the supervisor's own push" "$(cat "$proj/docs/agents/supervision.md")"
has "supervision-doc write: a worker commits only, whatever is granted (#278)" "A supervised worker commits only" "$(cat "$proj/docs/agents/supervision.md")"
has "supervision-doc write: a grant covers the supervisor" "let the
/supervise supervisor take the action" "$(cat "$proj/docs/agents/supervision.md")"
has "supervision-doc write: lists label" "       label          gh issue edit with only --add-label or" "$(cat "$proj/docs/agents/supervision.md")"
check "supervision-doc write: no label example, since no worker relabels (#278)" no "$(grep -qF -- '- label: ' "$proj/docs/agents/supervision.md" && echo yes || echo no)"
has "supervision-doc write: says what it did" "written, in project $proj" "$out"

setup "$v1" "$p" --project-dir "$proj" report
check "supervision-doc: present after writing" "present" "$(feature supervision-doc)"

content_before=$(cat "$proj/docs/agents/supervision.md")
setup "$v1" "$p" --project-dir "$proj" supervision-doc write
check "supervision-doc write again: exit 0" "0" "$rc"
has "supervision-doc write again: already present" "already present" "$out"
check "supervision-doc write again: untouched" "$content_before" "$(cat "$proj/docs/agents/supervision.md")"

setup "$v1" "$p" --project-dir "$work/nonexistent-project" supervision-doc write
check "supervision-doc write: no project dir exits 2" "2" "$rc"

# --- distribution-repo (#143) -----------------------------------------------
p="$work/fresh"
dist="$work/dist"; mkdir -p "$dist"
# Each -dev folder name is built from this suffix: a literal one reads as a
# private project to the public-artifact sweep (tests/fixture-names.test.sh).
sfx=-dev
mkrepo() { mkdir -p "$1" && git -C "$1" init -q; }
dist_file() { printf '%s' "$1/docs/agents/distribution-repo.md"; }
exists() { [ -e "$1" ] && echo yes || echo no; }
mkrepo "$dist/app$sfx"; mkrepo "$dist/app"
real_dist=$(cd "$dist" && pwd -P)

setup "$v1" "$p" --project-dir "$proj" report
check "distribution-repo: not a checkout reads absent" "absent" "$(feature distribution-repo)"

setup "$v1" "$p" --project-dir "$dist/app$sfx" report
check "distribution-repo: absent in a -dev project" "absent" "$(feature distribution-repo)"
has "distribution-repo: suggests the -dev folder's sibling" "suggested: ../app  (a git checkout beside this -dev folder)" "$out"
check "distribution-repo: report writes nothing" "no" "$(exists "$(dist_file "$dist/app$sfx")")"

# A -dev folder whose sibling is a plain folder, not a checkout, gets no suggestion.
mkrepo "$dist/plain$sfx"; mkdir -p "$dist/plain"
setup "$v1" "$p" --project-dir "$dist/plain$sfx" report
check "distribution-repo: plain sibling, no suggestion" "" "$(printf '%s\n' "$out" | grep 'suggested:')"
# Nor one that sits inside another repo: a folder in a checkout is not a repo of its own.
mkrepo "$dist/outer"; mkrepo "$dist/outer/in$sfx"; mkdir -p "$dist/outer/in"
setup "$v1" "$p" --project-dir "$dist/outer/in$sfx" report
check "distribution-repo: sibling inside another repo, no suggestion" "" "$(printf '%s\n' "$out" | grep 'suggested:')"

# A Project not named -dev gets its suggestion from a CLAUDE.md line.
mkrepo "$dist/planning"; mkrepo "$dist/code"
printf '# Planning\n\nCode lives in the public repo, cloned at `../code`; this repo holds planning.\n' > "$dist/planning/CLAUDE.md"
setup "$v1" "$p" --project-dir "$dist/planning" report
has "distribution-repo: suggests from CLAUDE.md" "suggested: ../code  (named in CLAUDE.md)" "$out"
# A CLAUDE.md path that is not a checkout is no suggestion.
printf 'Cloned at `../nowhere`.\n' > "$dist/planning/CLAUDE.md"
setup "$v1" "$p" --project-dir "$dist/planning" report
check "distribution-repo: CLAUDE.md path not a checkout, no suggestion" "" "$(printf '%s\n' "$out" | grep 'suggested:')"

# On yes: write the suggested sibling, relative to the Project.
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write ../app
check "distribution-repo write: exit 0" "0" "$rc"
has "distribution-repo write: says what it wrote" "names ../app" "$out"
has "distribution-repo write: says it needs a push" "committed and pushed" "$out"
check "distribution-repo write: supervise reads the path" "$real_dist/app" \
    "$(sh "$plugin/skills/supervise/scripts/distribution.sh" --dir "$dist/app$sfx" --working-tree)"
has "distribution-repo write: path line is relative" "
../app" "$(cat "$(dist_file "$dist/app$sfx")")"
setup "$v1" "$p" --project-dir "$dist/app$sfx" report
check "distribution-repo: present after writing" "present" "$(feature distribution-repo)"
check "distribution-repo: report names the path" "    names ../app" "$(printf '%s\n' "$out" | grep '^    names ')"

# Rerun with the same answer, absolute or relative: the file is left as it is.
before=$(cat "$(dist_file "$dist/app$sfx")")
touch -t 202001010000 "$(dist_file "$dist/app$sfx")"; touch -t 202001010001 "$work/stamp"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write "$dist/app"
check "distribution-repo write same: exit 0" "0" "$rc"
check "distribution-repo write same: already" "distribution-repo: already names ../app" "$out"
check "distribution-repo write same: untouched" "$before" "$(cat "$(dist_file "$dist/app$sfx")")"
check "distribution-repo write same: not rewritten" "no" "$([ "$(dist_file "$dist/app$sfx")" -nt "$work/stamp" ] && echo yes || echo no)"

# A path that is not a git checkout is refused, and nothing is written.
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write ../plain
check "distribution-repo write plain folder: exit 1" "1" "$rc"
has "distribution-repo write plain folder: says why" "not a git checkout" "$out"
check "distribution-repo write plain folder: file unchanged" "$before" "$(cat "$(dist_file "$dist/app$sfx")")"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write ../outer/in
check "distribution-repo write folder inside a repo: exit 1" "1" "$rc"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write ../missing
check "distribution-repo write missing: exit 1" "1" "$rc"
has "distribution-repo write missing: says why" "../missing  does not exist, relative to" "$out"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write "$dist/missing"
check "distribution-repo write missing absolute: no relative-to" "  ! $dist/missing  does not exist" "$(printf '%s\n' "$out" | grep '^  ! ')"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write .
check "distribution-repo write the Project itself: exit 1" "1" "$rc"
has "distribution-repo write the Project itself: says why" "this Project's own repo" "$out"
check "distribution-repo refusals: file unchanged" "$before" "$(cat "$(dist_file "$dist/app$sfx")")"
mkrepo "$dist/fresh$sfx"
setup "$v1" "$p" --project-dir "$dist/fresh$sfx" distribution-repo write ../plain
check "distribution-repo write refused: no file written" "no" "$(exists "$(dist_file "$dist/fresh$sfx")")"
# A linked worktree of another repo is refused, as distribution_check
# refuses it at the launch (#303).
mkrepo "$dist/other"
git -C "$dist/other" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$dist/other" worktree add -q "$dist/other-linked" -b linked
setup "$v1" "$p" --project-dir "$dist/fresh$sfx" distribution-repo write ../other-linked
check "distribution-repo write linked worktree: exit 1" "1" "$rc"
has "distribution-repo write linked worktree: says why" "a linked worktree" "$out"
check "distribution-repo write linked worktree: no file written" "no" "$(exists "$(dist_file "$dist/fresh$sfx")")"

# The report checks a path as the write step does (#314): a -dev folder
# whose sibling is a linked worktree of another repo gets no suggestion,
# nor does a CLAUDE.md line naming one.
mkrepo "$dist/other-linked2$sfx"
git -C "$dist/other" worktree add -q "$dist/other-linked2" -b linked2
setup "$v1" "$p" --project-dir "$dist/other-linked2$sfx" report
check "distribution-repo: linked worktree sibling, report exit 0" "0" "$rc"
check "distribution-repo: linked worktree sibling, reads absent" "absent" "$(feature distribution-repo)"
check "distribution-repo: linked worktree sibling, no suggestion" "" "$(printf '%s\n' "$out" | grep 'suggested:')"
mkrepo "$dist/plan2"
printf 'Cloned at `../other-linked`.\n' > "$dist/plan2/CLAUDE.md"
setup "$v1" "$p" --project-dir "$dist/plan2" report
check "distribution-repo: CLAUDE.md linked worktree, reads absent" "absent" "$(feature distribution-repo)"
check "distribution-repo: CLAUDE.md names a linked worktree, no suggestion" "" "$(printf '%s\n' "$out" | grep 'suggested:')"
# A written file the check refuses reads as refused, with the write step's reason.
mkdir -p "$(dirname "$(dist_file "$dist/fresh$sfx")")"
printf '../other-linked\n' > "$(dist_file "$dist/fresh$sfx")"
setup "$v1" "$p" --project-dir "$dist/fresh$sfx" report
check "distribution-repo report: file names a linked worktree" \
    "    names $real_dist/other-linked, which is a linked worktree; name its repo's main checkout, as /supervise's launch refuses a linked worktree" \
    "$(printf '%s\n' "$out" | grep '^    names ')"
printf '.\n' > "$(dist_file "$dist/fresh$sfx")"
setup "$v1" "$p" --project-dir "$dist/fresh$sfx" report
check "distribution-repo report: file names the Project's own repo" \
    "    names $real_dist/fresh$sfx, which is this Project's own repo; with no file, the code lives here" \
    "$(printf '%s\n' "$out" | grep '^    names ')"
printf '../plain\n' > "$(dist_file "$dist/fresh$sfx")"
setup "$v1" "$p" --project-dir "$dist/fresh$sfx" report
check "distribution-repo report: file names a plain folder" \
    "    names $real_dist/plain, which is not a git checkout of its own" \
    "$(printf '%s\n' "$out" | grep '^    names ')"
printf '../missing\n' > "$(dist_file "$dist/fresh$sfx")"
setup "$v1" "$p" --project-dir "$dist/fresh$sfx" report
check "distribution-repo report: file names a missing path" \
    "    names $real_dist/fresh$sfx/../missing, which does not exist" \
    "$(printf '%s\n' "$out" | grep '^    names ')"
command rm -f "$(dist_file "$dist/fresh$sfx")"

# A changed answer rewrites it; a path outside the parent is kept absolute.
mkrepo "$dist/elsewhere/other"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write ../elsewhere/other
check "distribution-repo write changed: exit 0" "0" "$rc"
check "distribution-repo write changed: supervise reads the new path" "$real_dist/elsewhere/other" \
    "$(sh "$plugin/skills/supervise/scripts/distribution.sh" --dir "$dist/app$sfx" --working-tree)"

# Changing the answer to no removes it; with no file, remove writes nothing.
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo remove
check "distribution-repo remove: exit 0" "0" "$rc"
check "distribution-repo remove: file gone" "no" "$(exists "$(dist_file "$dist/app$sfx")")"
has "distribution-repo remove: says the code lives here" "code lives in this repo" "$out"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo remove
check "distribution-repo remove again: exit 0" "0" "$rc"
has "distribution-repo remove again: already absent" "already absent" "$out"

setup "$v1" "$p" --project-dir "$proj" distribution-repo write ../app
check "distribution-repo write: project not a checkout exits 2" "2" "$rc"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo write
check "distribution-repo write with no path: exit 2" "2" "$rc"
setup "$v1" "$p" --project-dir "$dist/app$sfx" distribution-repo on
check "distribution-repo on: exit 2" "2" "$rc"
setup "$v1" "$p" --project-dir "$dist/app$sfx" supervision-doc write ../app
check "supervision-doc write with a path: exit 2" "2" "$rc"

# From a linked worktree outside the Project's parent folder (#302), a
# relative path is read, written and suggested from the main checkout, as
# distribution.sh reads it: the same suggestion, file and refusals as there.
mkrepo "$dist/wt$sfx"; mkrepo "$dist/wt"
git -C "$dist/wt$sfx" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
mkdir -p "$work/away"
git -C "$dist/wt$sfx" worktree add -q "$work/away/linked" -b linked
wt="$work/away/linked"
setup "$v1" "$p" --project-dir "$dist/wt$sfx" report
main_suggest=$(printf '%s\n' "$out" | grep 'suggested:')
has "distribution-repo: main checkout suggests its sibling" "suggested: ../wt  (a git checkout beside this -dev folder)" "$main_suggest"
setup "$v1" "$p" --project-dir "$wt" report
check "distribution-repo worktree: same suggestion as the main checkout" "$main_suggest" "$(printf '%s\n' "$out" | grep 'suggested:')"
setup "$v1" "$p" --project-dir "$dist/wt$sfx" distribution-repo write ../wt
main_file=$(cat "$(dist_file "$dist/wt$sfx")")
setup "$v1" "$p" --project-dir "$wt" distribution-repo write ../wt
check "distribution-repo worktree write: exit 0" "0" "$rc"
check "distribution-repo worktree write: same file as the main checkout" "$main_file" "$(cat "$(dist_file "$wt")" 2>/dev/null)"
check "distribution-repo worktree write: supervise reads the path" "$real_dist/wt" \
    "$(sh "$plugin/skills/supervise/scripts/distribution.sh" --dir "$wt" --working-tree)"
# A file the main checkout wrote, already in the worktree, names the repo:
# a relative answer from the worktree is the same one.
printf '%s\n' "$main_file" > "$(dist_file "$wt")"
setup "$v1" "$p" --project-dir "$wt" distribution-repo write ../wt
check "distribution-repo worktree write same: already" "distribution-repo: already names ../wt" "$out"
setup "$v1" "$p" --project-dir "$wt" report
check "distribution-repo worktree: report names the path" "    names ../wt" "$(printf '%s\n' "$out" | grep '^    names ')"
setup "$v1" "$p" --project-dir "$wt" distribution-repo write .
check "distribution-repo worktree write the Project itself: exit 1" "1" "$rc"
has "distribution-repo worktree write the Project itself: says why" "this Project's own repo" "$out"

# --- errors -------------------------------------------------------------------
p="$work/badjson"; mkdir -p "$p"; printf '{not json\n' > "$p/settings.json"
setup "$v1" "$p" titles on
check "invalid JSON: exit 2" "2" "$rc"
check "invalid JSON: untouched" "{not json" "$(cat "$p/settings.json")"
setup "$v1" "$p" frobnicate on
check "unknown feature: exit 2" "2" "$rc"
setup "$v1" "$p" titles maybe
check "bad state: exit 2" "2" "$rc"
setup "$v1" "$work/fresh" titles on --force
check "--force on titles: exit 2" "2" "$rc"
setup "$v1" "$work/fresh" supervision-doc on
check "supervision-doc on (not write): exit 2" "2" "$rc"
setup "$v1" "$work/fresh" supervision-doc
check "supervision-doc with no verb: exit 2" "2" "$rc"
setup "$v1" "$work/fresh" titles write
check "write on a feature that is not supervision-doc: exit 2" "2" "$rc"
setup "$v1" "$work/fresh" report --replace-statusline
check "--replace-statusline on report: exit 2" "2" "$rc"
setup "$v1" "$work/nonexistent" report
check "no profile dir: exit 2" "2" "$rc"
bin="$work/bin"; mkdir -p "$bin"; for c in sh dirname; do ln -s "$(command -v $c)" "$bin/$c"; done
out=$(PATH="$bin" sh "$v1/skills/setup-mp-ported-skills/scripts/setup.sh" --config-dir "$work/fresh" report </dev/null 2>&1); rc=$?
check "no jq: exit 2" "2" "$rc"
has "no jq: says so" "jq is required" "$out"

# The docs say a project-scope install still updates the profile's copy,
# which every project runs, and name the opt-out (#305).
skill_text=$(tr '\n' ' ' < "$plugin/skills/setup-mp-ported-skills/SKILL.md")
has "skill: project scope too" "from any session that loads the plugin, a project-scope install included" "$skill_text"
has "skill: every project" "an update reaches every project in the profile" "$skill_text"
has "skill: opt-out" "turning the status line off removes the copy and its stamp, and with no stamp the hook changes nothing" "$skill_text"
readme_text=$(tr '\n' ' ' < "$root/README.md")
has "readme: project scope too" "It runs in any session that loads the plugin, a project-scope install included." "$readme_text"
has "readme: every project" "The copy it updates is the profile's, which every project in the profile runs" "$readme_text"
has "readme: opt-out" "with no stamp the hook changes nothing" "$readme_text"

echo "setup-mp-ported-skills: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
