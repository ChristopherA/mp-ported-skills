#!/bin/sh
# setup.sh -- report, and turn on or off, each profile feature this plugin
# offers: Remote Control at startup, the status line, and session titles.
#
# Usage: setup.sh [--config-dir DIR] [--project-dir DIR] report
#        setup.sh [--config-dir DIR] <feature> on|off [--force] [--replace-statusline]
#        setup.sh [--project-dir DIR] supervision-doc write
#        setup.sh [--project-dir DIR] distribution-repo write PATH | remove
#   <feature>  remote-control  remoteControlAtStartup in settings.json
#              status-line     statusLine in settings.json, plus the profile's
#                              copy of the status line and its install stamp
#              titles          env.MP_SESSION_TITLE=1 in settings.json, which
#                              the title hook and status line 1 both follow
#   --force               replace or remove a status line copy edited since
#                         it was installed, or replace one stamped with a
#                         release that cannot be ordered against this
#                         plugin's (a pre-release, say)
#   --replace-statusline  replace a statusLine that runs another command
#
# Two more write files in the Project (--project-dir, else the current
# directory), not the profile: supervision-doc writes docs/agents/
# supervision.md, and distribution-repo writes or removes docs/agents/
# distribution-repo.md at the Project repo's top, naming the separate repo
# its code is committed to (#143). PATH is relative to that top or
# absolute, and must be a git checkout of its own.
#
# The profile is --config-dir, else $CLAUDE_CONFIG_DIR, else ~/.claude. The
# report prints one line per feature, "on", "off" or "modified" (the status
# line copy has local edits), with indented detail lines beneath. Before
# each change, settings.json is copied to
# settings.json.pre-setup-mp-ported-skills-<UTC time>, and an existing
# backup is never overwritten, so the earliest state survives several
# changes. The status line is copied and stamped through the plugin's
# scripts/status-line-copy.sh; after that, the plugin's SessionStart hook
# keeps the copy current (docs/adr/0001). A copy
# the stamp says is from a later release than this plugin is never replaced,
# so a session started before an update never downgrades it; one from a
# release that cannot be ordered against this plugin's is replaced only with
# --force.
#
# Exit: 0 reported, changed, or already so; 1 refused, with the flag it
# needs, and nothing written; 2 usage or environment error.

set -eu

usage() {
    echo "usage: setup.sh [--config-dir DIR] [--project-dir DIR] report" >&2
    echo "       setup.sh [--config-dir DIR] <remote-control|status-line|titles> <on|off> [--force] [--replace-statusline]" >&2
    echo "       setup.sh [--project-dir DIR] supervision-doc write" >&2
    echo "       setup.sh [--project-dir DIR] distribution-repo write PATH | remove" >&2
    exit 2
}

force=0 replace=0 cfg="" proj="" feature="" want="" dist_arg=""
while [ $# -gt 0 ]; do
    case $1 in
        --config-dir) [ $# -ge 2 ] || usage; cfg=$2; shift ;;
        --project-dir) [ $# -ge 2 ] || usage; proj=$2; shift ;;
        --force) force=1 ;;
        --replace-statusline) replace=1 ;;
        report | remote-control | status-line | titles | supervision-doc | distribution-repo) [ -z "$feature" ] || usage; feature=$1 ;;
        on | off) case $feature in remote-control | status-line | titles) [ -z "$want" ] || usage ;; *) usage ;; esac; want=$1 ;;
        write) case $feature in supervision-doc | distribution-repo) [ -z "$want" ] || usage ;; *) usage ;; esac; want=$1 ;;
        remove) [ "$feature" = distribution-repo ] && [ -z "$want" ] || usage; want=$1 ;;
        *) [ "$feature" = distribution-repo ] && [ "$want" = write ] && [ -z "$dist_arg" ] || usage; dist_arg=$1 ;;
    esac
    shift
done
case $feature in
    report) [ -z "$want" ] || usage ;;
    supervision-doc) [ "$want" = write ] || usage ;;
    distribution-repo) [ "$want" = remove ] || [ -n "$dist_arg" ] || usage ;;
    '') usage ;;
    *) [ -n "$want" ] || usage ;;
esac
# The flags only ever apply to the status line; elsewhere they are a mistake.
if [ "$feature" != status-line ] && { [ "$force" -eq 1 ] || [ "$replace" -eq 1 ]; }; then usage; fi
cfg=${cfg:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}
cfg=${cfg%/}
proj=${proj:-$(pwd)}
proj=${proj%/}

command -v jq >/dev/null 2>&1 || { echo "ERROR: jq is required" >&2; exit 2; }
[ -d "$cfg" ] || { echo "ERROR: no profile directory at $cfg" >&2; exit 2; }
[ -d "$proj" ] || { echo "ERROR: no project directory at $proj" >&2; exit 2; }
settings="$cfg/settings.json"
if [ -f "$settings" ]; then
    jq -e . "$settings" >/dev/null 2>&1 || { echo "ERROR: $settings is not valid JSON" >&2; exit 2; }
fi

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
plugin_root=$(CDPATH= cd -- "$here/../../.." && pwd)
. "$plugin_root/scripts/status-line-copy.sh"
sl_init "$plugin_root" "$cfg" || exit 2
# Expanded when the status line runs, not now: whichever profile loads these
# settings runs its own copy, so a settings.json copied to another profile or
# machine still finds the right script.
sl_cmd='sh "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/scripts/status-line.sh"'

# get <jq filter>: a value from settings.json, empty when it has none.
get() {
    [ -f "$settings" ] || return 0
    jq -r "$1 // empty" "$settings"
}
# put <jq filter> [<jq args>...]: rewrite settings.json through the filter,
# backing it up first. Lands whole or not at all.
put() {
    _filter=$1; shift
    if [ -f "$settings" ]; then
        _backup="$settings.pre-setup-mp-ported-skills-$(date -u +%Y%m%dT%H%M%SZ)"
        if [ ! -e "$_backup" ]; then
            command cp "$settings" "$_backup"
            echo "  = settings.json  backed up to $_backup"
        fi
        jq "$@" "$_filter" "$settings" > "$settings.tmp"
    else
        jq -n "$@" "{} | $_filter" > "$settings.tmp"
    fi
    command mv -f "$settings.tmp" "$settings"
}

remote_state() { [ "$(get .remoteControlAtStartup)" = true ] && echo on || echo off; }
titles_state() { [ "$(get .env.MP_SESSION_TITLE)" = 1 ] && echo on || echo off; }

# supervision_doc: $proj/docs/agents/supervision.md (#58), the file
# /supervise's grant.sh reads from the default branch as committed. This
# feature has no off: the file, once written, is the maintainer's to keep
# or remove by hand, and an empty one already grants nothing.
supervision_doc="$proj/docs/agents/supervision.md"
supervision_doc_state() { [ -f "$supervision_doc" ] && echo present || echo absent; }

# distribution-repo (#143): docs/agents/distribution-repo.md at the Project
# repo's top, which /supervise's distribution.sh reads from origin/<default>
# (#125). Empty dist_top when the Project is not a git checkout: the file is
# read only through git, so there is nothing to write.
dist_top=$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null) || dist_top=""
dist_doc="$dist_top/docs/agents/distribution-repo.md"
dist_read="$plugin_root/skills/supervise/scripts/distribution.sh"
# dist_main: the top folder of the Project's main checkout, resolved, which
# a relative path is read, written and suggested from, as distribution.sh
# reads it (#301), whatever folder the Project folder is: from a linked
# worktree away from the Project, dist_top would name other folders (#302).
# Empty when the main checkout cannot be found (moved or deleted), where
# distribution.sh cannot read a relative path either: a relative write is
# refused and the report suggests nothing. The file itself, and the
# CLAUDE.md a suggestion reads, stay dist_top's: the working tree changed.
# A Distribution repo answer is checked by supervise's distribution_check,
# the one launch.sh, push.sh and resuming's state.sh call (#303), so setup
# cannot write a path the launch refuses.
. "$plugin_root/skills/supervise/scripts/worktree.sh"
. "$plugin_root/skills/supervise/scripts/own-repo.sh"
. "$plugin_root/skills/supervise/scripts/distribution-repo.sh"
dist_main=""
if [ -n "$dist_top" ]; then
    dist_main=$(worktree_main "$dist_top" 2>/dev/null) && dist_main=$(CDPATH= cd -- "$dist_main" 2>/dev/null && pwd -P) ||
        dist_main=""
fi
# dist_own: the Project's own repo, its main checkout, or this checkout
# when that cannot be found (then only an absolute path is checked).
dist_own=""
[ -z "$dist_top" ] || dist_own=${dist_main:-$(CDPATH= cd -- "$dist_top" && pwd -P)} || dist_own=""
distribution_repo_state() { [ -n "$dist_top" ] && [ -f "$dist_doc" ] && echo present || echo absent; }
# dist_named: the path the working tree's file names, resolved, or nothing.
dist_named() { sh "$dist_read" --dir "$dist_top" --working-tree 2>/dev/null || true; }

# dist_path <path>: the path as given when absolute, else under the main
# checkout's top; nothing when that top is unknown.
dist_path() { case $1 in /*) printf '%s\n' "$1" ;; *) [ -z "$dist_main" ] || printf '%s\n' "$dist_main/$1" ;; esac; }
# dist_reason <path>: the reason distribution_check refuses the path,
# relative to the main checkout's top or absolute, against the Project's
# own repo, as the write step checks it (#314); nothing when it passes.
# Under set -e, macOS sh runs a substitution with errexit even in an if
# test, and the check's own tests (worktree_linked's false) would end it
# with no reason, so the || keeps it running and the reason decides.
dist_reason() {
    _p=$(dist_path "$1")
    [ -n "$_p" ] || { echo missing; return 0; }
    distribution_check "$_p" "$dist_own" || :
}
# dist_refusal <reason>: the words after a refused path, the same in the
# write step's refusal and the report.
dist_refusal() {
    case $1 in
        missing) echo "does not exist" ;;
        not-top) echo "is not a git checkout of its own" ;;
        linked-worktree) echo "is a linked worktree; name its repo's main checkout, as /supervise's launch refuses a linked worktree" ;;
        own-repo) echo "is this Project's own repo; with no file, the code lives here" ;;
        *) echo "was refused by the Distribution repo check: $1" ;;
    esac
}
# dist_resolve <path>: the path, relative to the main checkout's top or
# absolute, resolved, when distribution_check accepts it; else prints
# nothing.
dist_resolve() {
    [ -z "$(dist_reason "$1")" ] || return 0
    own_repo_top "$(dist_path "$1")" || true
}

# dist_relative <resolved path>: as the file writes it, relative to the
# main checkout's top when it is beside or below it, else absolute.
dist_relative() {
    [ -n "$dist_main" ] || { printf '%s\n' "$1"; return 0; }
    _parent=$(dirname -- "$dist_main")
    case $1 in
        "$dist_main"/*) printf '%s\n' "${1#"$dist_main"/}" ;;
        "$_parent"/*) printf '../%s\n' "${1#"$_parent"/}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# dist_suggest: the Distribution repo the layout suggests, as
# "<relative path>  (<why>)", or nothing. A -dev folder's sibling without
# the suffix comes first, then the first `../name` on a CLAUDE.md line that
# says the code is cloned there or names a distribution repo. Either must
# pass distribution_check, as the write step does (#314). The -dev name is
# the main checkout's, since a linked worktree's folder has a name of its
# own.
dist_suggest() {
    [ -n "$dist_main" ] || return 0
    _base=$(basename -- "$dist_main")
    case $_base in
        ?*-dev)
            _r=$(dist_resolve "../${_base%-dev}")
            [ -z "$_r" ] || { echo "$(dist_relative "$_r")  (a git checkout beside this -dev folder)"; return 0; } ;;
    esac
    [ -f "$dist_top/CLAUDE.md" ] || return 0
    grep -i -e 'cloned' -e 'distribution repo' "$dist_top/CLAUDE.md" | grep -o '`\.\./[^` ]*`' | tr -d '`' |
        while IFS= read -r _c; do
            _r=$(dist_resolve "$_c")
            [ -z "$_r" ] || { echo "$(dist_relative "$_r")  (named in CLAUDE.md)"; break; }
        done
}

# The status line's state, and what the report says beneath it. Sets
#   sl_status    on | off | modified
#   sl_detail    indented lines for the report
#   sl_copy      files turning it on copies: absent or behind, unless a
#                later release owns the copies
#   sl_modified  stamped files edited since they were installed
#   sl_foreign   files present with no stamp, so of unknown origin
#   sl_later     1 when the stamp names a later release than this plugin
#   sl_unordered stamped, unedited files from a release that cannot be
#                ordered against this plugin's, replaced only with --force
#   sl_current   the statusLine command settings.json runs, or empty
sl_read() {
    sl_current=$(get .statusLine.command)
    sl_copy="" sl_modified="" sl_foreign="" sl_unordered="" sl_later=0 sl_detail=""
    [ "$(sl_order)" = later ] && sl_later=1
    for f in $SL_FILES; do
        _state=$(sl_state "$f")
        [ -f "$SL_STAMP" ] || [ "$_state" != modified ] || _state=foreign
        case $_state in
        modified) sl_modified="$sl_modified $f"
            sl_detail="$sl_detail    scripts/$f  edited since it was installed
" ;;
        foreign) sl_foreign="$sl_foreign $f"
            sl_detail="$sl_detail    scripts/$f  present with no install stamp, of unknown origin
" ;;
        absent)
            [ "$sl_later" -eq 1 ] || sl_copy="$sl_copy $f"
            [ -f "$SL_STAMP" ] && sl_detail="$sl_detail    scripts/$f  missing
" ;;
        behind) sl_copy="$sl_copy $f"
            sl_detail="$sl_detail    scripts/$f  behind this plugin's $SL_VERSION; the next session start that loads the plugin updates it, for every project in the profile
" ;;
        newer)
            sl_detail="$sl_detail    scripts/$f  from $SL_S_VERSION, later than this plugin's $SL_VERSION
" ;;
        unordered) sl_unordered="$sl_unordered $f"
            sl_detail="$sl_detail    scripts/$f  from $SL_S_VERSION, which cannot be ordered against this plugin's $SL_VERSION
" ;;
        esac
    done
    if [ -n "$sl_current" ] && [ "$sl_current" != "$sl_cmd" ]; then
        sl_detail="$sl_detail    statusLine runs another command: $sl_current
"
    elif [ -z "$sl_current" ] && [ -f "$SL_STAMP" ]; then
        sl_detail="$sl_detail    statusLine not set
"
    fi
    if [ -n "$sl_modified" ]; then sl_status=modified
    elif [ -f "$SL_STAMP" ] && [ "$sl_current" = "$sl_cmd" ]; then sl_status=on
    else sl_status=off; fi
}

report() {
    echo "setup-mp-ported-skills: mp-ported-skills $SL_VERSION ($SL_COMMIT), profile $cfg"
    printf '  %-15s %s\n' remote-control "$(remote_state)"
    sl_read
    printf '  %-15s %s\n' status-line "$sl_status"
    printf '%s' "$sl_detail"
    printf '  %-15s %s\n' titles "$(titles_state)"
    printf '  %-15s %s\n' supervision-doc "$(supervision_doc_state)"
    if [ "$(supervision_doc_state)" = absent ]; then
        echo "    docs/agents/supervision.md  missing, in project $proj; a /supervise worker stops for approval on every shared action until one is written"
    fi
    printf '  %-15s %s\n' distribution-repo "$(distribution_repo_state)"
    if [ -z "$dist_top" ]; then
        echo "    project $proj is not a git checkout"
    elif [ -f "$dist_doc" ]; then
        _named=$(dist_named)
        if [ -z "$_named" ]; then echo "    docs/agents/distribution-repo.md  names no path"
        else
            _why=$(dist_reason "$_named")
            if [ -n "$_why" ]; then echo "    names $_named, which $(dist_refusal "$_why")"
            else echo "    names $(dist_relative "$_named")"; fi
        fi
    else
        _s=$(dist_suggest)
        [ -z "$_s" ] || echo "    suggested: $_s"
    fi
}

refuse() { # <lines>: print them, and write nothing
    printf '%s' "$1"
    echo "Refused: nothing written."
    exit 1
}

status_line_on() {
    sl_read
    blocked=""
    if [ -n "$sl_current" ] && [ "$sl_current" != "$sl_cmd" ] && [ "$replace" -eq 0 ]; then
        blocked="$blocked  ! statusLine runs another command: $sl_current; needs --replace-statusline to replace it
"
    fi
    # A later release owns the copies: leave them, edited or not.
    if [ "$sl_later" -eq 0 ]; then
        for f in $sl_modified $sl_foreign; do
            if [ "$force" -eq 1 ]; then sl_copy="$sl_copy $f"
            else blocked="$blocked  ! scripts/$f  edited since it was installed, or of unknown origin; needs --force to replace it
"; fi
        done
    fi
    # A stamp that cannot be ordered against this plugin guards every file,
    # the absent ones included: writing restamps the lot.
    if [ "$(sl_order)" = unordered ]; then
        if [ "$force" -eq 1 ]; then sl_copy="$sl_copy $sl_unordered"
        elif [ -n "$sl_unordered$sl_copy" ]; then
            blocked="$blocked  ! scripts/  from $SL_S_VERSION, which cannot be ordered against this plugin's $SL_VERSION; needs --force to replace it
"; fi
    fi
    [ -z "$blocked" ] || refuse "$blocked"

    if [ -z "$sl_copy" ] && [ -f "$SL_STAMP" ] && [ "$sl_current" = "$sl_cmd" ]; then
        echo "status-line: already on"; return
    fi
    if [ "$sl_later" -eq 1 ]; then
        echo "  = scripts/  from $SL_S_VERSION, later than this plugin's $SL_VERSION; left as they are"
    elif [ -n "$sl_copy" ] || [ ! -f "$SL_STAMP" ]; then
        _write=sl_write; [ "$force" -eq 1 ] && _write="sl_write --force"
        # The checks above leave the library nothing to refuse, so a failure
        # here is the write itself.
        $_write $sl_copy || { echo "ERROR: could not write the status line copy into $SL_DEST" >&2; exit 2; }
        for f in $sl_copy; do echo "  + scripts/$f  copied from $SL_VERSION"; done
        echo "  + scripts/status-line.source  stamped $SL_VERSION ($SL_COMMIT)"
    fi
    if [ "$sl_current" != "$sl_cmd" ]; then
        put '.statusLine = {"type": "command", "command": $c}' --arg c "$sl_cmd"
        echo "  + statusLine  set to: $sl_cmd"
    fi
    echo "status-line: on. Sessions started from now on show it; the plugin's SessionStart hook keeps the copy current."
}

status_line_off() {
    sl_read
    if [ -n "$sl_modified" ] && [ "$force" -eq 0 ]; then
        blocked=""
        for f in $sl_modified; do
            blocked="$blocked  ! scripts/$f  edited since it was installed; needs --force to remove it
"
        done
        refuse "$blocked"
    fi
    if [ ! -f "$SL_STAMP" ] && [ "$sl_current" != "$sl_cmd" ]; then
        echo "status-line: already off"; return
    fi
    if [ "$sl_current" = "$sl_cmd" ]; then
        put 'del(.statusLine)'
        echo "  - statusLine  removed"
    elif [ -n "$sl_current" ]; then
        echo "  = statusLine  runs another command, left as it is: $sl_current"
    fi
    if [ -f "$SL_STAMP" ]; then
        for f in $SL_FILES; do
            [ -f "$SL_DEST/$f" ] && command rm -f "$SL_DEST/$f" && echo "  - scripts/$f  removed"
        done
        command rm -f "$SL_STAMP"
        echo "  - scripts/status-line.source  removed"
        rmdir "$SL_DEST" 2>/dev/null || true
    fi
    echo "status-line: off. Sessions started from now on show none."
}

case $feature in
report) report ;;
remote-control)
    if [ "$(remote_state)" = "$want" ]; then echo "remote-control: already $want"; exit 0; fi
    if [ "$want" = on ]; then put '.remoteControlAtStartup = true'
    else put 'del(.remoteControlAtStartup)'; fi
    echo "remote-control: $want. Sessions started from now on $([ "$want" = on ] && echo start || echo "do not start") with Remote Control." ;;
titles)
    if [ "$(titles_state)" = "$want" ]; then echo "titles: already $want"; exit 0; fi
    if [ "$want" = on ]; then put '.env.MP_SESSION_TITLE = "1"'
    else put 'del(.env.MP_SESSION_TITLE) | if .env == {} then del(.env) else . end'; fi
    echo "titles: $want. Sessions started from now on $([ "$want" = on ] && echo "are titled [branch » ][workstream » ]<repo> (<tag>) » <host>, and status line 1 shows only what is unusual" || echo "get no title, and status line 1 shows host · <tag> » project » branch")." ;;
status-line)
    if [ "$want" = on ]; then status_line_on; else status_line_off; fi ;;
supervision-doc)
    if [ "$(supervision_doc_state)" = present ]; then echo "supervision-doc: already present"; exit 0; fi
    mkdir -p "$(dirname "$supervision_doc")"
    cat >"$supervision_doc" <<'DOC'
# Supervision

Grants recorded here, once committed on the default branch, let the
/supervise supervisor take the action without stopping for approval. An
attended session needs none: no hook gates it, and a capture there asks
its own jobs. An absent file, or no matching line under
"## Grants", means every shared action still stops for approval -- an
empty file grants nothing.

A supervised worker commits only (docs/adr/0009 in mp-ported-skills):
its push, PR, close, comment, new issue, link and label are refused
whatever this file grants, and an unattended capture writes what it
would have posted to a findings file. The supervisor lists both for the
maintainer's review when the loop ends.

Grants are read only from the default branch as committed on its remote
(origin/<default>), never the working tree or an uncommitted branch: a
grant has to be pushed before it takes effect, so a worker cannot grant
itself one by editing this file.

## Grants

<!-- One grant per line, as `- <action>` or `- <action>: <note>`.
     <action> is one of:
       push           git push (also git subtree push, git send-pack)
                      in this repo
       distribution-push
                      the same, in the Distribution repo that
                      docs/agents/distribution-repo.md names
       checked-push   the supervisor's own push of what the maintainer
                      approved in the review at a run's end, with no
                      second question: only when every push.sh --check
                      line is ok, the test suite's included, and no
                      README*, CHANGELOG*, docs/ or .md file changed in
                      either repo. Never a worker's own push.
       pr-create      gh pr create
       pr-merge       gh pr merge
       issue-close    gh issue close. Held while the Distribution repo
                      holds commits its upstream lacks: the close waits
                      for that push.
       issue-comment  a new comment: gh issue comment, or a gh api POST
                      to repos/<o>/<r>/issues/<n>/comments. Not editing
                      or deleting one (--edit-last, --delete-last, a
                      PATCH or DELETE), which no grant covers.
       issue-create   a new issue: gh issue create, or a gh api POST to
                      repos/<o>/<r>/issues. A create with --parent
                      needs sub-issue too, and no grant covers one
                      with --blocked-by or --blocking: write a
                      Blocked by: #N line in its body instead.
       sub-issue      linking an issue under a parent, a gh api POST to
                      repos/<o>/<r>/issues/<n>/sub_issues, or reordering
                      a parent's sub-issues, a gh api PATCH to
                      repos/<o>/<r>/issues/<n>/sub_issues/priority, or
                      gh issue edit with only --parent or
                      --add-sub-issue. Not removing one (a DELETE,
                      --remove-parent, --remove-sub-issue), which no
                      grant covers.
       label          gh issue edit with only --add-label or
                      --remove-label. Not an edit that also changes another field
                      (--title, --body, ...), which no grant covers.
     No grant covers any other gh issue edit: --title, --body, an
     assignee, a milestone or a blocked-by link.
     On a Local Markdown tracker (docs/agents/issue-tracker.md opening
     `# Issue tracker: Local Markdown`), issue-close, issue-comment,
     issue-create, sub-issue and label are not shared actions: a
     tracker write there is an edit to a ticket file, committed and
     seen by nobody until git push, so push and distribution-push are
     the grants that gate it, and a gh issue or gh api tracker command
     is refused under every grant (#234).
     No grant covers any other gh api write or a GraphQL mutation,
     addComment, createIssue, addSubIssue and a label write included.
     Example: `- push: release branches only` -->
DOC
    echo "  + docs/agents/supervision.md  written, in project $proj"
    echo "supervision-doc: written. It grants nothing until a line is added under \"## Grants\" and pushed." ;;
distribution-repo)
    [ -n "$dist_top" ] || { echo "ERROR: project $proj is not a git checkout" >&2; exit 2; }
    if [ "$want" = remove ]; then
        if [ ! -f "$dist_doc" ]; then echo "distribution-repo: already absent; with no file, this Project's code lives in this repo"; exit 0; fi
        command rm -f "$dist_doc"
        echo "  - docs/agents/distribution-repo.md  removed, in project $dist_top"
        echo "distribution-repo: removed. With no file, this Project's code lives in this repo, once the removal is committed and pushed."
        exit 0
    fi
    case $dist_arg in /*) ;; *) [ -n "$dist_main" ] || refuse "  ! the main checkout of $dist_top could not be found, so $dist_arg  cannot be read as a path relative to it; give an absolute path
" ;; esac
    # The check prints a reason only when it refuses; the report words it
    # the same way.
    reason=$(dist_reason "$dist_arg")
    if [ -n "$reason" ]; then
        where=""
        case $reason in missing | not-top) case $dist_arg in /*) ;; *) where=", relative to $dist_main" ;; esac ;; esac
        refuse "  ! $dist_arg  $(dist_refusal "$reason")$where
"
    fi
    target=$(own_repo_top "$(dist_path "$dist_arg")")
    rel=$(dist_relative "$target")
    if [ -f "$dist_doc" ] && [ "$(dist_named)" = "$target" ]; then
        echo "distribution-repo: already names $rel"; exit 0
    fi
    mkdir -p "$(dirname "$dist_doc")"
    cat >"$dist_doc" <<DOC
# Distribution repo

<!-- This Project's code is committed to the repo at the path below,
     relative to this repo's top or absolute; its tracker and planning
     stay here. /supervise reads this file only from the default branch
     as committed on its remote (origin/<default>), so a change takes
     effect once committed and pushed. With no file, the code lives in
     this repo. -->

$rel
DOC
    echo "  + docs/agents/distribution-repo.md  names $rel, a git checkout, in project $dist_top"
    echo "distribution-repo: written. /supervise reads it only once it is committed and pushed to the default branch." ;;
esac
