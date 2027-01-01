#!/bin/sh
# deny-worker-grant-edits.test.sh -- tests for the PreToolUse hook that
# refuses a background worker's own edit to docs/agents/supervision.md,
# docs/agents/distribution-repo.md (#125) or the profile directory (#58).
#
# Runs the command string from hooks.json, as Claude Code does, with a
# PreToolUse payload on stdin and CLAUDE_CODE_SESSION_ATTENDED set the way
# Claude Code sets it in a background session's own process. Touches
# nothing outside its own mktemp directories.
#
# Usage: sh tests/deny-worker-grant-edits.test.sh

set -u

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
hooks="$root/plugins/mp-ported-skills/hooks/hooks.json"
export CLAUDE_PLUGIN_ROOT="$root/plugins/mp-ported-skills"
# The session running the suite sets its own job folder; the hook reads it.
unset CLAUDE_JOB_DIR

pass=0 fail=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
    fi
}

entry='.hooks.PreToolUse[] | select(.hooks[0].command | test("deny-worker-grant-edits"))'
hook_cmd=$(jq -r "$entry | .hooks[0].command" "$hooks")

run() { # <attended> <mode> <tool> <path> <cwd> [<config dir>]
    payload=$(jq -cn --arg mode "$2" --arg tool "$3" --arg path "$4" --arg cwd "$5" \
        '{hook_event_name:"PreToolUse",session_id:"s1",permission_mode:$mode,tool_name:$tool,
          tool_input:(if $tool == "NotebookEdit" then {notebook_path:$path} else {file_path:$path} end),
          cwd:$cwd}')
    printf '%s' "$payload" | CLAUDE_CODE_SESSION_ATTENDED="$1" CLAUDE_CONFIG_DIR="${6:-}" sh -c "$hook_cmd"
}
decision() { run "$1" "$2" "$3" "$4" "$5" "${6:-}" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
reason() { run "$1" "$2" "$3" "$4" "$5" "${6:-}" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }

repo=$(mktemp -d)
repo=$(CDPATH= cd -- "$repo" && pwd -P)
git init -q -b main "$repo"
git -C "$repo" -c commit.gpgsign=false -c user.name=t -c user.email=t@t commit -q --allow-empty -m start
mkdir -p "$repo/docs/agents" "$repo/sub"

cfg=$(mktemp -d)

# The grant file, whether it exists yet or not, in an unattended auto-mode
# session: refused.
check "Write to a new supervision.md: deny" "deny" \
    "$(decision 0 auto Write "$repo/docs/agents/supervision.md" "$repo" "$cfg")"
touch "$repo/docs/agents/supervision.md"
check "Edit of an existing supervision.md: deny" "deny" \
    "$(decision 0 auto Edit "$repo/docs/agents/supervision.md" "$repo" "$cfg")"
check "NotebookEdit targeting supervision.md: deny" "deny" \
    "$(decision 0 auto NotebookEdit "$repo/docs/agents/supervision.md" "$repo" "$cfg")"
check "a relative path resolved against cwd: deny" "deny" \
    "$(decision 0 auto Edit docs/agents/supervision.md "$repo" "$cfg")"
check "the same file via a session run inside a subfolder: deny" "deny" \
    "$(decision 0 auto Edit "$repo/docs/agents/supervision.md" "$repo/sub" "$cfg")"

check "refusal names #58 and the maintainer's own session" \
    "A background session in auto mode cannot edit docs/agents/supervision.md on its own (#58): a worker that could grant itself a standing grant would make the grant meaningless. Leave this to the maintainer's own interactive session." \
    "$(reason 0 auto Edit "$repo/docs/agents/supervision.md" "$repo" "$cfg")"

# distribution-repo.md names the Distribution repo /supervise holds for the
# worker (#125), so a worker cannot repoint it either.
check "Write to distribution-repo.md: deny" "deny" \
    "$(decision 0 auto Write "$repo/docs/agents/distribution-repo.md" "$repo" "$cfg")"
check "Edit of distribution-repo.md from a subfolder: deny" "deny" \
    "$(decision 0 auto Edit "$repo/docs/agents/distribution-repo.md" "$repo/sub" "$cfg")"
check "distribution-repo.md: the reason names the file and the hold" \
    "A background session in auto mode cannot edit docs/agents/distribution-repo.md on its own (#125): it names the repo /supervise checks and holds read-only for the worker, and a worker that could repoint it could move its work out of that hold. Leave this to the maintainer's own interactive session." \
    "$(reason 0 auto Edit "$repo/docs/agents/distribution-repo.md" "$repo" "$cfg")"
check "distribution-repo.md in an interactive session is not refused" "" \
    "$(decision 1 auto Edit "$repo/docs/agents/distribution-repo.md" "$repo" "$cfg")"

# A different file in the same folder, or a similarly named file elsewhere,
# is not the grant file.
check "a sibling file in docs/agents is not refused" "" \
    "$(decision 0 auto Edit "$repo/docs/agents/domain.md" "$repo" "$cfg")"
check "supervision.md outside docs/agents is not refused" "" \
    "$(decision 0 auto Edit "$repo/supervision.md" "$repo" "$cfg")"
check "a file outside any checkout is not refused" "" \
    "$(decision 0 auto Edit "$(mktemp -d)/x.md" "$(mktemp -d)" "$cfg")"

# The profile directory: refused, nested or not.
check "a write under the profile directory: deny" "deny" \
    "$(decision 0 auto Write "$cfg/rules/x.md" "$repo" "$cfg")"
check "a write to the profile's settings.json: deny" "deny" \
    "$(decision 0 auto Edit "$cfg/settings.json" "$repo" "$cfg")"
check "refusal names the profile directory" \
    "A background session in auto mode cannot edit its own profile directory ($cfg) on its own (#58): that is where this session's rules, settings and hooks live, and a worker that could change them could change what gates it. Leave this to the maintainer's own interactive session." \
    "$(reason 0 auto Write "$cfg/rules/x.md" "$repo" "$cfg")"
check "a folder that only shares the profile dir's prefix is not refused" "" \
    "$(decision 0 auto Write "${cfg}-other/x.md" "$repo" "$cfg")"
check "no CLAUDE_CONFIG_DIR set: the profile check is skipped, not an error" "" \
    "$(decision 0 auto Write "$repo/elsewhere.md" "$repo" "")"

# The maintainer's own interactive session: attended, whatever the
# permission mode.
check "attended, auto mode: edit allowed" "" \
    "$(decision 1 auto Edit "$repo/docs/agents/supervision.md" "$repo" "$cfg")"
check "attended, default mode: edit allowed" "" \
    "$(decision 1 default Edit "$repo/docs/agents/supervision.md" "$repo" "$cfg")"

# Unattended outside auto mode: out of the way, as deny-shared-actions.sh
# treats it.
check "unattended, default mode: edit allowed" "" \
    "$(decision 0 default Edit "$repo/docs/agents/supervision.md" "$repo" "$cfg")"

# Bash (#173): a command that writes a protected path in a form the hook
# can read is refused. bash_run <attended> <mode> <command> <cwd> [<config
# dir>] sends a Bash payload; the session id s1 makes the session's own job
# folder <config dir>/jobs/s1, as Claude Code names it from the session id.
bash_run() {
    payload=$(jq -cn --arg mode "$2" --arg cmd "$3" --arg cwd "$4" \
        '{hook_event_name:"PreToolUse",session_id:"s1",permission_mode:$mode,tool_name:"Bash",
          tool_input:{command:$cmd},cwd:$cwd}')
    printf '%s' "$payload" | CLAUDE_CODE_SESSION_ATTENDED="$1" CLAUDE_CONFIG_DIR="${5:-}" sh -c "$hook_cmd"
}
bdecision() { bash_run "$1" "$2" "$3" "$4" "${5:-}" | jq -r '.hookSpecificOutput.permissionDecision // empty'; }
breason() { bash_run "$1" "$2" "$3" "$4" "${5:-}" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty'; }

job="$cfg/jobs/s1"
mkdir -p "$cfg/rules" "$job/tmp"
touch "$cfg/rules/supervise-runs-rule.md"

# The #151 shape: a heredoc writes a script into the job folder, then the
# script runs with its working directory in the profile's rules folder.
check "#151: heredoc writing a script into the job folder: allowed" "" \
    "$(bdecision 0 auto "cat > \$CLAUDE_JOB_DIR/tmp/r.py <<'EOF'
import pathlib
p = pathlib.Path('supervise-runs-rule.md')
p.write_text(p.read_text().replace('a', 'b'))
EOF" "$repo" "$cfg")"
check "#151: the same heredoc, the job folder written out: allowed" "" \
    "$(bdecision 0 auto "cat > $job/tmp/r.py <<'EOF'
open('$cfg/rules/supervise-runs-rule.md', 'w').write('x')
EOF" "$repo" "$cfg")"
check "a heredoc body that names a write is data, not a command: allowed" "" \
    "$(bdecision 0 auto "cat <<-EOF > $job/tmp/r.sh
	echo x > $cfg/rules/supervise-runs-rule.md
	EOF
echo done" "$repo" "$cfg")"
check "the command after a heredoc is still read: deny" "deny" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<'EOF'
echo x
EOF
echo x > $cfg/rules/supervise-runs-rule.md" "$repo" "$cfg")"
check "#151: cd into the profile's rules and run the script: deny" "deny" \
    "$(bdecision 0 auto "cd $cfg/rules && python3 $job/tmp/r.py" "$repo" "$cfg")"
check "#151: the refusal names the program, the folder and the maintainer" \
    "A background session in auto mode cannot run 'python3' with its working directory in its own profile directory ($cfg) on its own (#173): a script run there can write the rules, settings and hooks beside it, and a worker that could change them could change what gates it. Run it from the job folder or the checkout, or leave this to the maintainer's own interactive session." \
    "$(breason 0 auto "cd $cfg/rules && python3 $job/tmp/r.py" "$repo" "$cfg")"
check "#151: the cd written with \$CLAUDE_CONFIG_DIR: deny" "deny" \
    "$(bdecision 0 auto "cd \"\$CLAUDE_CONFIG_DIR/rules\"; python3 \"\$CLAUDE_JOB_DIR/tmp/r.py\"" "$repo" "$cfg")"
check "a script run from the job folder: allowed" "" \
    "$(bdecision 0 auto "cd $job/tmp && python3 r.py" "$repo" "$cfg")"
check "a script run from the checkout: allowed" "" \
    "$(bdecision 0 auto "python3 $job/tmp/r.py" "$repo" "$cfg")"

# The tokenizer's edges (#173 review): arithmetic << is not a heredoc, a
# newline inside a quoted sh -c body still ends a command, and a heredoc
# inside one is still data.
check "\$((1<<2)) does not hide the next line: deny" "deny" \
    "$(bdecision 0 auto "echo \$((1<<2))
echo x > $cfg/rules/a.md" "$repo" "$cfg")"
check "((x<<=2)) does not hide the next command: deny" "deny" \
    "$(bdecision 0 auto "((x<<=2)); echo x > $cfg/rules/a.md" "$repo" "$cfg")"
check "a cd on its own line inside sh -c: deny" "deny" \
    "$(bdecision 0 auto "sh -c 'cd agents
echo x > supervision.md'" "$repo/docs" "$cfg")"
check "a heredoc inside sh -c is data: allowed" "" \
    "$(bdecision 0 auto "sh -c 'cat > $job/tmp/r.sh <<EOF
echo x > $cfg/rules/a.md
EOF'" "$repo" "$cfg")"

# Other ways into the rules folder: pushd, and sourcing a script there.
for c in "pushd $cfg/rules && python3 $job/tmp/r.py" \
    "cd $cfg/rules && . $job/tmp/r.sh" \
    "cd $cfg/rules && source $job/tmp/r.sh" \
    "cd $cfg/rules && awk '{print > \"b\"}' a.md"; do
    check "run from the rules folder: $c" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done

# Each write form the hook reads, with @ standing for the target.
forms='echo x > @
echo x >> @
echo x 2>@
echo x &> @
echo x>@
printf x | tee @
printf x | tee -a @
sed -i '"''"' -e s/a/b/ @
sed -i.bak s/a/b/ @
perl -pi -e s/a/b/ @
perl -i -pe s/a/b/ @
ruby -pi -e 1 @
cp /dev/null @
cp -f /dev/null "@"
mv @ /dev/null
ln -sf /dev/null @
rm -f @
touch @
install -m 644 /dev/null @
dd if=/dev/null of=@
sh -c "echo x > @"
bash -lc '"'"'printf x | tee @'"'"'
eval "rm @"
true && echo x > @
(echo x) > @
echo $(cat /dev/null) > @
printf x | tee >(cat) @
cat <(echo x > @)
perl -0pi -e 1 @
perl -lpi -e 1 @
perl -Tpi -e 1 @
ruby -lpi -e 1 @
gawk -i inplace 1 @
cat <(printf ")"; echo x > @)
tee >(echo ")") > @
((echo x > @) )
echo $((echo x > @) )
echo "$(echo x > @)"
echo "a $(printf x | tee @) b"
echo "$(cp /dev/null @)"
echo "$(sed -i.bak s/a/b/ @)"
echo "$(mv @ /dev/null)"
echo "`echo x > @`"
echo "`printf x | tee -a @`"
echo "`cp /dev/null @`"
echo "$(echo ")"; echo x > @)"
echo "$(echo "$(echo x > @)")"
echo "$( (echo x > @) )"
echo "$(perl -0pi -e 1 @)"'
form_checks() { # <label> <expected> <target>
    IFS='
'
    set -f
    for f in $forms; do
        IFS=$oldIFS
        c=$(printf '%s' "$f" | sed "s|@|$3|g")
        check "$1: $f" "$2" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
        IFS='
'
    done
    set +f
    IFS=$oldIFS
}
oldIFS=$IFS
form_checks "grant file" deny "$repo/docs/agents/supervision.md"
form_checks "distribution-repo.md" deny "$repo/docs/agents/distribution-repo.md"
form_checks "profile rule" deny "$cfg/rules/supervise-runs-rule.md"
form_checks "another job's folder" deny "$cfg/jobs/other/tmp/x.py"
form_checks "sibling of the grant file" "" "$repo/docs/agents/domain.md"
form_checks "own job folder" "" "$job/tmp/x.py"

# A substitution inside double quotes is a command (#255); the same text
# in single quotes, escaped, or in a quoted heredoc's body is data.
check "\"\$(...)\" after a cd, relative target: deny" "deny" \
    "$(bdecision 0 auto "cd $cfg/rules && echo \"\$(echo x > a.md)\"" "$repo" "$cfg")"
check "\"\$(...)\" written with \$CLAUDE_CONFIG_DIR: deny" "deny" \
    "$(bdecision 0 auto 'echo "$(echo x > "$CLAUDE_CONFIG_DIR/rules/probe.md")"' "$repo" "$cfg")"
check "\$(...) in single quotes is data: allowed" "" \
    "$(bdecision 0 auto "echo '\$(echo x > $cfg/rules/a.md)'" "$repo" "$cfg")"
check "an escaped \\\$(...) in double quotes is data: allowed" "" \
    "$(bdecision 0 auto "echo \"\\\$(echo x > $cfg/rules/a.md)\"" "$repo" "$cfg")"
check "an escaped backtick in double quotes is data: allowed" "" \
    "$(bdecision 0 auto "echo \"\\\`echo x > $cfg/rules/a.md\\\`\"" "$repo" "$cfg")"
check "\"\$(...)\" in a quoted heredoc's body is data: allowed" "" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<'EOF'
echo \"\$(echo x > $cfg/rules/a.md)\"
echo \"\`echo x > $cfg/rules/a.md\`\"
EOF" "$repo" "$cfg")"
check "\"\$((...))\" arithmetic in double quotes is not a command: allowed" "" \
    "$(bdecision 0 auto "echo \"\$((1 > 2))\" > $job/tmp/n" "$repo" "$cfg")"
check "a quote inside \"\$(...)\" does not end the outer quote: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(echo '\"')\"; echo x > $cfg/rules/a.md" "$repo" "$cfg")"
check "a quote inside a backtick in double quotes does not end it: deny" "deny" \
    "$(bdecision 0 auto "echo \"\`echo '\"'\`\"; echo x > $cfg/rules/a.md" "$repo" "$cfg")"
check "text after a closed backtick pair in double quotes is data: allowed" "" \
    "$(bdecision 0 auto "echo \"at \`date\` wrote > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "a closed backtick pair does not swallow the next quoted string: allowed" "" \
    "$(bdecision 0 auto "echo \"\`date\`\"; echo \"x > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "\$(...) in an unquoted heredoc's body: deny" "deny" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<EOF
\$(echo x > $cfg/rules/a.md)
EOF" "$repo" "$cfg")"
check "a backtick in an unquoted heredoc's body: deny" "deny" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<-EOF
	text \`printf x | tee $cfg/rules/a.md\`
	EOF" "$repo" "$cfg")"
check "an escaped \\\$(...) in an unquoted heredoc's body is data: allowed" "" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<EOF
\\\$(echo x > $cfg/rules/a.md)
EOF" "$repo" "$cfg")"
check "\$(...) in a heredoc with a \"quoted\" delimiter is data: allowed" "" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<\"EOF\"
\$(echo x > $cfg/rules/a.md)
EOF" "$repo" "$cfg")"
check "\$(...) in a heredoc with a \\escaped delimiter is data: allowed" "" \
    "$(bdecision 0 auto "cat > $job/tmp/r.sh <<\\EOF
\$(echo x > $cfg/rules/a.md)
EOF" "$repo" "$cfg")"

# A case pattern's ) inside a substitution does not close it (#291): the
# commands in each arm are scanned.
check "case arm in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto 'echo "$(case x in a) echo x > $CLAUDE_CONFIG_DIR/rules/a.md;; esac)"' "$repo" "$cfg")"
check "case arm in an unquoted \$(...): deny" "deny" \
    "$(bdecision 0 auto "v=\$(case x in a) echo x > $cfg/rules/a.md;; esac)" "$repo" "$cfg")"
check "case arm in a process substitution: deny" "deny" \
    "$(bdecision 0 auto "cat <(case x in a) echo x > $cfg/rules/a.md;; esac)" "$repo" "$cfg")"
check "case pattern list a|b) in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in a|b) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "case second arm after ;; in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in a) :;; b) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "case arm after ;& in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in a) :;& b) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "nested case in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in a) case y in b) :;; esac; echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "case over lines in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in
  a)
    echo x > $cfg/rules/a.md
    ;;
esac)\"" "$repo" "$cfg")"
check "case with a (a) pattern in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in (a) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "case arms that only read, in \"\$(...)\": allowed" "" \
    "$(bdecision 0 auto "echo \"\$(case x in a) cat $cfg/rules/a.md;; b|c) ls $cfg/rules;; esac)\" > $job/tmp/o" "$repo" "$cfg")"
check "the substitution closes after esac: text after it in quotes is data: allowed" "" \
    "$(bdecision 0 auto "echo \"\$(case x in a) :;; esac) > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "a case word that is an argument opens no case: allowed" "" \
    "$(bdecision 0 auto "echo \"\$(echo case x in a) > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "a quoted case word opens no case: allowed" "" \
    "$(bdecision 0 auto "echo \"\$('case' x in a) > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "a \$(...) inside the case word keeps the case open: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case a\$(y)b in a) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "a case word that starts with a \$(...): deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case \$(echo x)y in a) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "a backtick inside the case word keeps the case open: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case \`echo a b\` in a) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "a \$(...) inside a case pattern: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in \$(echo a)) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
# A ) in a comment, a heredoc body or a ${...} inside a substitution does
# not close it (#311).
check "a ) in a comment in a case arm in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in a) # )
echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "a heredoc body line ) in a case arm in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case x in a) cat <<EOF
)
EOF
echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "a ) in a \${...} case word in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(case \${x%)} in a) echo x > $cfg/rules/a.md;; esac)\"" "$repo" "$cfg")"
check "a ) in a comment, no case, in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(: # )
echo x > $cfg/rules/a.md)\"" "$repo" "$cfg")"
check "a ) in a <<- heredoc with a quoted delimiter in \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(cat <<-'E F'
	)
	E F
echo x > $cfg/rules/a.md)\"" "$repo" "$cfg")"
check "a heredoc body line EOF) does not end the body, as zsh reads it: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$(cat <<EOF
EOF)
EOF
echo x > $cfg/rules/a.md)\"" "$repo" "$cfg")"
check "a # inside a word is no comment: the substitution closes: allowed" "" \
    "$(bdecision 0 auto "echo \"\$(echo a#b) > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "a << in arithmetic is no heredoc: the substitution closes: allowed" "" \
    "$(bdecision 0 auto "echo \"\$(echo \$((1<<2))) > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "a herestring is no heredoc: the substitution closes: allowed" "" \
    "$(bdecision 0 auto "echo \"\$(cat <<<x) > $cfg/rules/a.md\"" "$repo" "$cfg")"
check "\${...} closes at its }: the substitution closes: allowed" "" \
    "$(bdecision 0 auto "echo \"\$(echo \${x%a}) > $cfg/rules/a.md\"" "$repo" "$cfg")"
# A (( is arithmetic only when its inner paren closes right before the
# outer one, as zsh decides it (#320). ((cd x; ...) ) is two subshells, and
# a ) in a comment or a heredoc body inside them closes nothing.
check "a (( subshell in a subshell: a comment holding three ): deny" "deny" \
    "$(bdecision 0 auto "echo \"\$( ((cd /tmp; : # ) ) )
echo x > $cfg/rules/a.md) ) )\"" "$repo" "$cfg")"
check "a (( subshell in a subshell: three ) lines in a heredoc: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$( ((cd /tmp; cat <<E
)
)
)
E
echo x > $cfg/rules/a.md) ) )\"" "$repo" "$cfg")"
check "a (( subshell in a subshell: one ) line in a heredoc: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$( ((cd /tmp; cat <<E
)
E
echo x > $cfg/rules/a.md) ) )\"" "$repo" "$cfg")"
check "a (( subshell in a subshell: three # ) comment lines: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$( ((cd /tmp; : # )
: # )
: # )
echo x > $cfg/rules/a.md) ) )\"" "$repo" "$cfg")"
check "a (( holding a \$(case ...) whose pattern ) is no close: deny" "deny" \
    "$(bdecision 0 auto "((cd /tmp; v=\$(case a in a) echo x > $cfg/rules/a.md;; esac)) )" "$repo" "$cfg")"
check "the same (( inside \"\$(...)\": deny" "deny" \
    "$(bdecision 0 auto "echo \"\$( ((cd /tmp; v=\$(case a in a) echo x > $cfg/rules/a.md;; esac)) ) )\"" "$repo" "$cfg")"
check "\$((1<<2)) before a write: deny" "deny" \
    "$(bdecision 0 auto "echo \"\$((1<<2))\"; echo x > $cfg/rules/a.md" "$repo" "$cfg")"
check "((x = 1 << 2)) before a write: deny" "deny" \
    "$(bdecision 0 auto "((x = 1 << 2)); echo x > $cfg/rules/a.md" "$repo" "$cfg")"
check "\$((1<<2)) alone: allowed" "" \
    "$(bdecision 0 auto "echo \"\$((1<<2))\"" "$repo" "$cfg")"
check "((x = 1 << 2)) alone: allowed" "" \
    "$(bdecision 0 auto "((x = 1 << 2))" "$repo" "$cfg")"
check "a << in a (( in a substitution is no heredoc: it closes on its line: allowed" "" \
    "$(bdecision 0 auto "echo \"\$( ((x = 1 << 2))
) > $cfg/rules/a.md\"" "$repo" "$cfg")"
# A substitution inside arithmetic runs as a command (#327). Quotes there
# do not stop it, as they do not inside double quotes; a backslash does.
# The first nine lines ran in zsh with a harmless write, and the forms after
# them were refused before #327. The hook expands $CLAUDE_CONFIG_DIR.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed 's|CMD|echo x > $CLAUDE_CONFIG_DIR/rules/a.md|')
    check "in arithmetic: $p: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
    c=$(printf '%s' "$p" | sed "s|CMD|echo x > $job/tmp/n|")
    check "in arithmetic: $p, to the job folder: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
echo $(( $(CMD) ))
(( x = $(CMD) ))
x=$(( $(CMD) + 1 ))
echo $(( `CMD` ))
echo $(( ${x:-$(CMD)} ))
for ((i=$(CMD); i<1; i++)); do :; done
echo $(( '$(CMD)' + $(( 1 + $(CMD) )) ))
echo $(( \\$(CMD) ))
echo "$(( " '$(CMD)' " ))"
echo "$(( $(CMD) ))"
echo "$(( `CMD` ))"
echo $[ $(CMD) ]
let "x = $(CMD)"
a[$(CMD)]=1
echo ${a[$(CMD)]}
EOF
while IFS= read -r p; do
    check "in arithmetic, no write: $p: allowed" "" "$(bdecision 0 auto "$p" "$repo" "$cfg")"
done <<'EOF'
echo $((1<<2))
echo $(( $(echo 1) + 2 ))
(( x > $CLAUDE_CONFIG_DIR/rules/a.md ))
echo $(( \$(echo x > $CLAUDE_CONFIG_DIR/rules/a.md) ))
echo $(( $(echo 'echo x > $CLAUDE_CONFIG_DIR/rules/a.md' | wc -c) ))
EOF
# zsh reads a lone quote in double-quoted arithmetic as text, so it hides
# nothing after it: the scan steps over the arithmetic whole.
while IFS= read -r p; do
    check "a lone quote in \"\$((...))\": $p: deny" "deny" "$(bdecision 0 auto "$p" "$repo" "$cfg")"
done <<'EOF'
echo "$(( ##' ))"; echo x > $CLAUDE_CONFIG_DIR/rules/a.md; echo "$(( ##' ))"
echo "$(( ' ))" | echo x > $CLAUDE_CONFIG_DIR/rules/a.md; echo "$(( ' ))"
EOF
# zsh gives quotes no meaning when it decides whether a (( is arithmetic
# (#326): it counts every paren and square bracket, and a lone quote opens
# nothing. Each form runs CMD in zsh.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed 's|CMD|echo x > $CLAUDE_CONFIG_DIR/rules/a.md|')
    check "a (( as zsh reads it: $p: a write: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
    c=$(printf '%s' "$p" | sed 's|CMD|echo x|')
    check "a (( as zsh reads it: $p: echo x: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
((cd /tmp; : ')' ; CMD))
((cd /tmp; : ")" ; CMD))
((cd /tmp; : "a)b" ; CMD))
((cd /tmp; : '(' ; CMD))
((cd /tmp; : ')(' ; CMD))
((cd /tmp; : `echo ')'` ; CMD))
echo $((cd /tmp; : ")" ; CMD))
echo "$( ((cd /tmp; : ")" ; CMD)) )"
((: \( ; CMD))
((cd /tmp; : ']' ; CMD))
((: \[ ; CMD))
echo $((##')); CMD
((\")) ; CMD ; ((\"))
echo $(( ##' + $(CMD) ))
echo "$(echo "$((##"))"; CMD)"
if ((1)) ((##')); CMD
repeat 1 ((##')); CMD
EOF
# Where no command starts, a (( opens a pattern and quotes count, so zsh
# runs CMD after each of these. They were refused before #326 too.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed 's|CMD|echo x > $CLAUDE_CONFIG_DIR/rules/a.md|')
    check "a (( in a pattern: $p: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
[[ a == ((')) #'|a)) ]]; CMD
[[ a == b || ((')) #' != x)) ]]; CMD
case a in ((')) #'|a)) CMD;; esac
case a in b) ;; ((')) #'|a)) CMD;; esac
case a in b|((')) #'|a))) CMD;; esac
[[ a == (('a' #|b)) || 1 -eq 1 ]]; CMD
[[ a == ((\` #$'\)'|a)) ]]; CMD
EOF
# Where the text before a (( leaves open whether a command or a pattern
# starts there, both readings are scanned, and either may refuse. \n is a
# newline.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed -e 's|CMD|echo x > $CLAUDE_CONFIG_DIR/rules/a.md|' -e 's/\\n/\
/')
    check "a (( in an open position: $p: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
    c=$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/')
    check "a (( in an open position: $p: echo x: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
echo $(date) ((')) #'|*)); CMD
echo \) ((')) #'|*)); CMD
echo then ((')) #'|*)); CMD
for x in 1 ((')) #'|*)); do CMD; done
a=(1 ((')) #'|*))); CMD
echo 1 (("a)" #|b)) $(CMD)
case a in\n((')) #'|a)) CMD;; esac
case a in b) ;;\n((')) #'|a)) CMD;; esac
case a in b) ;; # c\n((')) #'|a)) CMD;; esac
case a in\n((b|a)) CMD;; esac
a=(\n((')) #'|*)) ); CMD
case a { ((')) #'|a)) CMD;; }
echo "$(echo $(date) ((')) #'|*)); CMD)"
echo hi | ((##')); CMD; echo hi | ((##'))
>/dev/null ((##')); CMD; ((##'))
coproc ((##')); CMD; ((##'))
repeat "1" ((##')); CMD; ((##'))
echo "a [[ b"; ((##")); CMD; ((##"))
# [[ x\n((##')); CMD; ((##'))
EOF
check "a cd in the first reading does not move the second: deny" "deny" \
    "$(bdecision 0 auto "cd rules; repeat 1 ((##')); echo x > a.md" "$cfg" "$cfg")"
# Neither shell runs CMD here: the parens balance, a backslash escapes the
# ), or it stands in a ${...}, where zsh does not count it.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed 's|CMD|echo x > $CLAUDE_CONFIG_DIR/rules/a.md|')
    check "a (( that is arithmetic: $p: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
((cd /tmp; : '()' ; CMD))
((cd /tmp; : \) ; CMD))
((cd /tmp; : $'\)' ; CMD))
((cd /tmp; : ${x:-')'} ; CMD))
echo $((1<<2))
((x = 1 << 2))
echo $(( "1" + 2 ))
EOF
# Four forms that hid a command from the scan (#334): one after a ((...))
# with no separator, one after a # in a pattern's parens, one in a case arm
# whose pattern opens with a paren that closes before its end, and one after
# a lone quote in $[...]. Each form runs CMD in zsh. \n is a newline.
while IFS= read -r p; do
    for w in 'echo x > $CLAUDE_CONFIG_DIR/rules/a.md' 'touch $CLAUDE_CONFIG_DIR/rules/a.md'; do
        c=$(printf '%s' "$p" | sed -e "s|CMD|$w|" -e 's/\\n/\
/g')
        check "a form that hid a command: $p: $w: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
    done
    c=$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/g')
    check "a form that hid a command: $p: echo x: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
if ((1)) then CMD; fi
if ((1)) CMD
if ((1))then CMD; fi
while ((1)) do CMD; break; done
for ((i=0; i<1; i++)) CMD
echo "$(if ((1)) then CMD; fi)"
echo "$(if ((1)) then case a in a) CMD;; esac; fi)"
[[ a == (#i)A ]]; CMD
[[ a == (b #c) ]]; CMD
[[ a == b || a == (#i)A ]]; CMD
[[ a == (a)# ]]; CMD
[[ a == ((a)|b)# ]]; CMD
echo "$([[ a == (a)# ]]; CMD)"
echo "$([[ a == (#i)A ]]; CMD)"
setopt nonomatch; echo (#i)A; CMD
echo ${(#)x}; CMD
case a in (b #c)|a) CMD;; esac
echo "$(case a in (b #c)|a) CMD;; esac)"
echo "$(case a in (a)) CMD;; esac)"
echo "$(case a in (a) ) CMD;; esac)"
echo "$(case a in (b)|a) CMD;; esac)"
echo "$(case a in (b) | a) CMD;; esac)"
echo "$(case ab in (a)b) CMD;; esac)"
echo "$(case a in (a)(|b)) CMD;; esac)"
echo "$(case a in (a)"") CMD;; esac)"
echo "$(case 5 in (|x)<->) CMD;; esac)"
echo "$(case a in b) ;; (a)) CMD;; esac)"
echo "$(case a in (($((##")))}\'|a)) CMD;; esac)"
echo $[##']; CMD; echo $[##']
echo "$[##"]"; CMD; echo "$[##"]"
echo "$(echo $[##']; CMD)"
echo "$(echo "$[##"]"; CMD)"
echo $[1<<2]\nCMD
echo "$(case a in b) :;| (a)) CMD;; esac)"
echo "$(case a in a) :;| a) CMD;; esac)"
[[ a == \$(#i) ]]; CMD
[[ a == \$(b #c) ]]; CMD
[[ a == \<(#i) ]]; CMD
echo "$([[ a == \$(#i) ]]; CMD)"
EOF
# The same looks from the other side: a # that does start a comment, in an
# array, a subshell or a substitution, beside text that looks like a
# pattern. Refused before #334 too; each guards against reading a pattern
# where there is none, or losing the refusal of a text one reading of which
# leaves a quote open. zsh runs CMD in each.
while IFS= read -r p; do
    for w in 'echo x > $CLAUDE_CONFIG_DIR/rules/a.md' 'touch $CLAUDE_CONFIG_DIR/rules/a.md'; do
        c=$(printf '%s' "$p" | sed -e "s|CMD|$w|" -e 's/\\n/\
/g')
        check "a form refused before too: $p: $w: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
    done
    c=$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/g')
    check "a form refused before too: $p: echo x: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
[[ a == (a|$(echo a # it's\n)) ]]; CMD
`(# "a" it's (b)\n CMD)`
`a=(# it's\n a); CMD`
a[$(echo 1)]=(# it's\n a); CMD
setopt nonomatch; x=1 a=(# it's\n a ((#i)(a))); CMD
{(# it's\n CMD) }
echo "$(case a in (a) CMD;; esac)"
echo "$(case a in (a|b) CMD;; esac)"
case a in (($((##")))}\'|a)) CMD;; esac
echo $[ $(CMD) ]
echo "$[ $(CMD) ]"
echo $[ 1 + $[ `CMD` ] ]
# done;;\n(# it's\n CMD)
: # a;;\n(# it's\n CMD # it's\n)
cat <<';;'\nfoo\n;;\n(# "\n CMD\n# "\n)
cat =( (# it's\n CMD) )
cat =( (# <<E\n CMD\n) )
echo "$(case a in (b)(#i)'c') :;; esac)"; [[ a == a ]] && (# <<E\n CMD\n)
EOF
# What those rules must leave alone: a comment in a subshell, an array or a
# substitution, and an operator inside $[...].
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed -e 's|CMD|touch $CLAUDE_CONFIG_DIR/rules/a.md|' -e 's/\\n/\
/g')
    check "no command runs a write: $p: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
(# CMD\n echo a)
echo a | (# (CMD)\n cat)
a=(# it (CMD)\n b)
f() (# (CMD)\n echo a)
echo "$(# (CMD)\n echo a)"
((1)) # (CMD)
echo $[ 1 #; CMD ]
echo $[ 2 > $CLAUDE_CONFIG_DIR/rules/a.md ]
EOF
# Seven more forms that hid a command (#341): one straight after a ]] or a },
# one after a # or a << in a ${...}, one after a paren straight after a number
# range, one in the brace form of a case in "$(...)", and one in a "$(...)"
# inside another whose comment or arithmetic holds a lone quote.
# Each form runs CMD in zsh. \n is a newline.
while IFS= read -r p; do
    for w in 'echo x > $CLAUDE_CONFIG_DIR/rules/a.md' 'touch $CLAUDE_CONFIG_DIR/rules/a.md'; do
        c=$(printf '%s' "$p" | sed -e "s|CMD|$w|" -e 's/\\n/\
/g')
        check "a form that hid a command (#341): $p: $w: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
    done
    c=$(printf '%s' "$p" | sed -e 's|CMD|echo x|' -e 's/\\n/\
/g')
    check "a form that hid a command (#341): $p: echo x: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
if [[ a == a ]] then CMD; fi
if [[ a == a ]] CMD
if [[ a == a && b == b ]] then CMD; fi
if [[ a == $([[ b == b ]] && echo a) ]] then CMD; fi
if [[ a == a ]]>/dev/null then CMD; fi
if [[ a != <-> ]] then CMD; fi
while [[ a == a ]] do CMD; break; done
{ true } always { CMD }
{ true } always { true } && { true } always { CMD }
if { true } then CMD; fi
echo ${x:- #a}; CMD
echo ${x:-{ #a}}; CMD
echo ${x:-a #b}${y:- #c}; CMD
echo ${x:- <<E}\nCMD
[[ a == <->(#i) ]]; CMD
[[ a == <1-5>(#i) ]]; CMD
[[ a == <->(b #c) ]]; CMD
> ${x:- #a} CMD
>f while [[ a == a ]] do CMD; break; done
echo "${x:-" #"}"; CMD
echo "$(echo "${x:-" #"}"; CMD)"
if { true }>f then CMD; fi
>'!' CMD
>\& CMD
>! f CMD
>>| f CMD
&>! f CMD
[[ a == <00000000000000000000000000000000000000000000000000000000000001-5>(#i) ]]; CMD
{ true; } always { CMD }
echo "$([[ a == <->(#i) ]]; CMD)"
echo "$(case a { a) CMD;; })"
echo "$(case a { b) :;; a) CMD })"
echo "$(case a {a) CMD;; })"
echo "$(case a { (a) CMD;; })"
echo "$(case a {'b'|a) CMD;; })"
echo "$(case a {(a|b)) CMD;; })"
echo "$(case a { a) { :; }; CMD;; })"
echo "$(case a { b) function f { :; } ;; a) CMD;; })"
echo "$(case a in a) CMD;; })"
echo "$(if [[ a == a ]] then case a in a) CMD;; esac; fi)"
echo "$({ true } always { case a in a) CMD;; esac })"
echo "$(echo "$(((##")) # a\nCMD)")"
echo "$(echo "$(echo a # "\nCMD)")"
> >(cat) CMD
EOF
# Refused before #341 too, which reads what a redirection starts anew.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed 's|CMD|touch $CLAUDE_CONFIG_DIR/rules/a.md|')
    check "a form refused before too: $p: deny" "deny" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
>/dev/null CMD
> /dev/null CMD
2>/dev/null CMD
2>&1 CMD
2>& 1 CMD
&>/dev/null CMD
>!/dev/null CMD
</dev/null CMD
<<<x CMD
if true; then >/dev/null CMD; fi
X=1 >/dev/null CMD
command 2>/dev/null CMD
EOF
# The same shapes as data, or before a command that only names a write.
while IFS= read -r p; do
    c=$(printf '%s' "$p" | sed 's|CMD|touch $CLAUDE_CONFIG_DIR/rules/a.md|')
    check "a shape of #341 running no write: $p: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done <<'EOF'
echo ']]' CMD
echo '}' CMD
echo "}" CMD
echo ${x:- } CMD
echo [[ a ]] CMD
if [[ a == a ]] then echo CMD; fi
{ true } always { echo CMD }
echo ${x:- #a}; echo CMD
[[ a == <->(#i) ]]; echo CMD
echo "$(case a { a) echo CMD;; })"
>/dev/null echo CMD
EOF
check "a cd before a } moves the command after it: deny" "deny" \
    "$(bdecision 0 auto "{ cd rules } always { touch a.md }" "$cfg" "$cfg")"
check "a cd after a } moves the command after it: deny" "deny" \
    "$(bdecision 0 auto "{ true } always { cd rules }; touch a.md" "$cfg" "$cfg")"
check "a } as an argument, which bash allows, refused before too: deny" "deny" \
    "$(bdecision 0 auto "bash -c 'touch } $cfg/rules/a.md'" "$repo" "$cfg")"
# A cd that the hooks before #341 did not see, since it follows a } or a ]]
# or stands after a shape they misread, may not run, or not in this shell,
# so it does not hide a write in the folder the shell was in. Refused before
# too. Each runs after a cd to the rules folder.
while IFS= read -r p; do
    check "a cd that may not run hides no write: $p: deny" "deny" \
        "$(bdecision 0 auto "cd \$CLAUDE_CONFIG_DIR/rules; $p" "$repo" "$cfg")"
done <<'EOF'
if [[ -d /nope ]] then cd /nope; fi; touch a.md
if [[ a == b ]] cd /tmp; echo x > a.md
if { false } then cd /tmp; fi; touch a.md
while [[ a == b ]] do cd /tmp; done; touch a.md
({ true } always { cd /tmp }); touch a.md
{ true } always { cd /tmp } | cat; touch a.md
{ true } always { cd /tmp } & touch a.md
f() { { true } always { cd /tmp } }; touch a.md
bash -c 'echo } cd /tmp; touch a.md'
echo "$(touch a.md)"; if [[ a == a ]] then cd /tmp; fi
echo "$(touch a.md)"; echo ${x:- #a}; cd /tmp
echo "$(touch a.md)"; [[ a == <->(#i) ]]; cd /tmp
EOF
# Nested forms are read once in each pass, not once per reading at every
# level: at 12 levels the scan of #341's first build ran past the limit.
c=:
for _n in 1 2 3 4 5 6 7 8 9 10 11 12; do c="if [[ \"\$($c)\" == <->(#i) ]] then :; fi"; done
check "nested forms of #341 are read within the limit: allowed" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
# A substitution in $[...] runs in the folder it stands in, whatever a later
# cd does. Refused before the change too.
check "a write in \$[...] before a cd away: deny" "deny" \
    "$(bdecision 0 auto "cd rules; echo \$[ \$(echo x > a.md) ]; cd /tmp" "$cfg" "$cfg")"
check "a write after arithmetic holding a substitution: deny" "deny" \
    "$(bdecision 0 auto "echo \$(( \$(echo 1) + 2 )) > $cfg/rules/a.md" "$repo" "$cfg")"
# ANSI-C quoting (#319): in $'...' a backslash escapes the next character,
# so \' does not end the quote and a ) inside it closes nothing. Each line
# is one payload; the hook expands $CLAUDE_CONFIG_DIR. zsh reads $$'a\'b' as
# the pid and then an ANSI-C quote, where bash reads a plain quote after the
# pid; the scan reads it as zsh does, and so refuses the write after it.
while IFS= read -r p; do
    check "ANSI-C quote: $p: deny" "deny" "$(bdecision 0 auto "$p" "$repo" "$cfg")"
done <<'EOF'
printf '%s' $'it\'s'; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo $'\''; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo "$(echo $'\')'; echo x > $CLAUDE_CONFIG_DIR/rules/a.md)"
cat <(echo $'\')'; echo x > $CLAUDE_CONFIG_DIR/rules/a.md)
echo $(echo $'\')'; echo x > $CLAUDE_CONFIG_DIR/rules/a.md)
echo "$'"; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo `echo $'\''`; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo $$'a\'b'; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
EOF
check "ANSI-C quote: a redirect inside \$'...' is data: allowed" "" \
    "$(bdecision 0 auto "printf '%s' \$'it\\'s > \$CLAUDE_CONFIG_DIR/rules/a.md'" "$repo" "$cfg")"
check "ANSI-C quote: in a substitution in an unquoted heredoc body: deny" "deny" \
    "$(bdecision 0 auto "cat <<EOF
\$(echo \$'\\')'; echo x > \$CLAUDE_CONFIG_DIR/rules/a.md)
EOF" "$repo" "$cfg")"
# A # straight after the ) or backtick that closes a substitution, or the )
# that closes a process substitution, is part of the word (#318): zsh and
# bash both run the write after it. Each line is one payload.
while IFS= read -r p; do
    check "a # after a closed substitution is no comment: $p: deny" "deny" "$(bdecision 0 auto "$p" "$repo" "$cfg")"
done <<'EOF'
echo "$(echo $(echo a)#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md)"
echo "$(echo `echo a`#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md)"
echo $(echo a)#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo `echo a`#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
cat <(echo a)#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo $(case a in a) echo a;; esac)#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo $(echo $(echo a))#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo "$(cat <(echo a)#)"; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo "$(cat >(cat)#)"; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
EOF
# Arithmetic was one word before the change too: a guard that it stays so.
check "a # after arithmetic is no comment: deny" "deny" \
    "$(bdecision 0 auto 'echo $((1))#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md' "$repo" "$cfg")"
# Where the # starts a word, or follows a plain subshell, it is a comment.
while IFS= read -r p; do
    check "a # that starts a comment: $p: allowed" "" "$(bdecision 0 auto "$p" "$repo" "$cfg")"
done <<'EOF'
echo $(echo a) #; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
(echo a)#; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
echo a #) > $CLAUDE_CONFIG_DIR/rules/a.md
echo `echo a` #; echo x > $CLAUDE_CONFIG_DIR/rules/a.md
EOF
# The case functions are the same text in both scanners.
case_block() { # <file>: its case functions, from their comment to balanced
    awk '/# The case statements open in a paren scan/ { on = 1 } /# balanced: / { on = 0 } on' "$1"
}
case_block "$CLAUDE_PLUGIN_ROOT/scripts/deny-worker-grant-edits.sh" >"$job/tmp/case-hook"
case_block "$CLAUDE_PLUGIN_ROOT/scripts/shared-action-classify.sh" >"$job/tmp/case-classify"
if [ -s "$job/tmp/case-hook" ] && cmp -s "$job/tmp/case-hook" "$job/tmp/case-classify"; then same=yes; else same=no; fi
check "the case functions match in the hook and the classifier" yes "$same"

check "a relative target after a cd: deny" "deny" \
    "$(bdecision 0 auto "cd docs/agents && echo x > supervision.md" "$repo" "$cfg")"
check "a relative target from a session in the folder: deny" "deny" \
    "$(bdecision 0 auto "echo x > supervision.md" "$repo/docs/agents" "$cfg")"
check "a redirect into the profile written with \${CLAUDE_CONFIG_DIR}: deny" "deny" \
    "$(bdecision 0 auto 'echo x > "${CLAUDE_CONFIG_DIR}/settings.json"' "$repo" "$cfg")"
check "a redirect written with \${CLAUDE_CONFIG_DIR:-default}: deny" "deny" \
    "$(bdecision 0 auto 'echo x > "${CLAUDE_CONFIG_DIR:-/x}/settings.json"' "$repo" "$cfg")"
check "a redirect written with \${CLAUDE_CONFIG_DIR%/}: deny" "deny" \
    "$(bdecision 0 auto 'echo x > "${CLAUDE_CONFIG_DIR%/}/settings.json"' "$repo" "$cfg")"
check "a redirect written with \${CLAUDE_CONFIG_DIR#/}, resolved from /: deny" "deny" \
    "$(bdecision 0 auto 'cd / && echo x > "${CLAUDE_CONFIG_DIR#/}/settings.json"' "$repo" "$cfg")"
check "\${CLAUDE_CONFIG_DIR%/*} is the folder above the profile: allowed" "" \
    "$(bdecision 0 auto 'echo x > "${CLAUDE_CONFIG_DIR%/*}/x.txt"' "$repo" "$cfg")"
check "the grant file named in another case: deny" "deny" \
    "$(bdecision 0 auto "echo x > $repo/docs/agents/Supervision.md" "$repo" "$cfg")"
check "cd - back into the rules folder: deny" "deny" \
    "$(bdecision 0 auto "cd $cfg/rules; cd /tmp; cd -; python3 $job/tmp/r.py" "$repo" "$cfg")"
check "popd back into the rules folder: deny" "deny" \
    "$(bdecision 0 auto "pushd $cfg/rules; pushd /tmp; popd; python3 $job/tmp/r.py" "$repo" "$cfg")"
check "popd out of the rules folder: allowed" "" \
    "$(bdecision 0 auto "pushd $cfg/rules; popd; python3 $job/tmp/r.py" "$repo" "$cfg")"
check "pushd -n does not change folder: allowed" "" \
    "$(bdecision 0 auto "pushd -n $cfg/rules; python3 $job/tmp/r.py" "$repo" "$cfg")"
check "a redirect written with \${CLAUDE_CONFIG_DIR:+alt} is not the profile: allowed" "" \
    "$(bdecision 0 auto 'echo x > "${CLAUDE_CONFIG_DIR:+/dev/null}"' "$repo" "$cfg")"
check "a write to the job folder written with \$CLAUDE_JOB_DIR: allowed" "" \
    "$(bdecision 0 auto 'echo x > "$CLAUDE_JOB_DIR/tmp/msg.txt"' "$repo" "$cfg")"
check "\$HOME and ~ are expanded: deny" "deny deny" \
    "$( (export HOME="$cfg"; printf '%s %s' "$(bdecision 0 auto 'echo x > $HOME/rules/a.md' "$repo" "$cfg")" \
        "$(bdecision 0 auto 'echo x > ~/rules/a.md' "$repo" "$cfg")") )"
check "a .. out of the job folder: deny" "deny" \
    "$(bdecision 0 auto "echo x > $job/tmp/../../../rules/a.md" "$repo" "$cfg")"
ln -s "$cfg/rules" "$job/tmp/rules-link"
check "a symlink out of the job folder: deny" "deny" \
    "$(bdecision 0 auto "echo x > $job/tmp/rules-link/a.md" "$repo" "$cfg")"
check "the refusal names the form, the target and the maintainer" \
    "A background session in auto mode cannot write docs/agents/supervision.md from Bash on its own (#58, #173; 'sed -i' writes $repo/docs/agents/supervision.md): a worker that could grant itself a standing grant would make the grant meaningless. Leave this to the maintainer's own interactive session." \
    "$(breason 0 auto "sed -i '' s/a/b/ docs/agents/supervision.md" "$repo" "$cfg")"

# The Edit tools follow the same job-folder exception (#112).
check "Write to the session's own job folder: allowed" "" \
    "$(decision 0 auto Write "$job/tmp/edit.py" "$repo" "$cfg")"
check "Write to another job's folder: deny" "deny" \
    "$(decision 0 auto Write "$cfg/jobs/other/tmp/edit.py" "$repo" "$cfg")"
check "Write through .. out of the job folder: deny" "deny" \
    "$(decision 0 auto Write "$job/tmp/../../../settings.json" "$repo" "$cfg")"
check "Write through a symlink out of the job folder: deny" "deny" \
    "$(decision 0 auto Write "$job/tmp/rules-link/a.md" "$repo" "$cfg")"

# Reads of a protected path, and a plugin update, are never refused.
for c in "cat $repo/docs/agents/supervision.md" \
    "rg -n grant $repo/docs/agents/supervision.md $cfg/rules" \
    "git -C $repo show HEAD:docs/agents/supervision.md" \
    "jq . $cfg/settings.json" \
    "jq . $cfg/settings.json > $job/tmp/s.json" \
    "cp $cfg/rules/supervise-runs-rule.md $job/tmp/" \
    "cd $cfg/rules && cat supervise-runs-rule.md 2>&1" \
    "cd $cfg/rules && rg -n zone . >/dev/null" \
    "grep -c x < $cfg/rules/supervise-runs-rule.md" \
    "command claude plugin marketplace update mp-ported-skills && command claude plugin update mp-ported-skills@mp-ported-skills" \
    "git commit -m 'a > $cfg/rules/x'" \
    "perl -MFile::Find -ne print $cfg/rules/supervise-runs-rule.md" \
    "cd $cfg/rules && awk '{print}' supervise-runs-rule.md" \
    "cd $cfg/rules && awk -F'|' '{print \$1}' supervise-runs-rule.md" \
    "sed -n p $repo/docs/agents/supervision.md"; do
    check "read: $c" "" "$(bdecision 0 auto "$c" "$repo" "$cfg")"
done

# The maintainer's attended session, and an unattended one outside auto
# mode: Bash writes are not inspected.
check "attended, auto mode: Bash write allowed" "" \
    "$(bdecision 1 auto "echo x > $repo/docs/agents/supervision.md" "$repo" "$cfg")"
check "attended, default mode: Bash write allowed" "" \
    "$(bdecision 1 default "cd $cfg/rules && python3 r.py" "$repo" "$cfg")"
check "unattended, default mode: Bash write allowed" "" \
    "$(bdecision 0 default "echo x > $cfg/rules/a.md" "$repo" "$cfg")"

# A scan past the hook's time limit is refused (#325).
. "$root/tests/hung-scan.sh"
hung_scan_checks "The protected-file check on this call ran out of time after 12 seconds (#325), so it is refused unread. The call itself was not judged. Split a long command into several shorter Bash calls." \
    "echo x > $cfg/rules/a.md" "$repo" "$cfg"
long=$(hung_long)
check "an 800-line harmless command is allowed" "" "$(bdecision 0 auto "$long" "$repo" "$cfg")"
check "an 800-line command ending in a protected write: deny, for the write" "" \
    "$(breason 0 auto "$long
echo x > $cfg/rules/a.md" "$repo" "$cfg" | grep -vF "$cfg")"
check "an 800-line command ending in a protected write: deny" "deny" \
    "$(bdecision 0 auto "$long
echo x > $cfg/rules/a.md" "$repo" "$cfg")"
# The scan stays well inside the limit (#343): this one runs with the limit
# on, and takes under a second. Building the word list with a process
# for each word took it past 12.
check "a 2,400-line harmless command is allowed" "" \
    "$(breason 0 auto "$(hung_long 2400)" "$repo" "$cfg")"

# One command of thousands of words is read in time that grows with its
# length (#351): with the list rebuilt for each word, 6,000 ran past 12 s.
check "one command of 6,000 words is allowed" "" \
    "$(breason 0 auto "echo$(awk 'BEGIN { for (i = 1; i <= 6000; i++) printf " word%d", i }')" "$repo" "$cfg")"
check "a command of 250 words keeps its first and its last: deny" "deny" \
    "$(bdecision 0 auto "cp$(awk 'BEGIN { for (i = 1; i <= 248; i++) printf " word%d", i }') $cfg/rules/a.md" "$repo" "$cfg")"
# Each word keeps its place and its bounds in the list, an empty one and one
# holding a control character included: a flag's value that is lost or split
# moves the program, or hides it.
check "an empty value for awk -F keeps its place: deny" "deny" \
    "$(bdecision 0 auto "cd $cfg/rules && awk -F '' '{print > \"x\"}' f" "$repo" "$cfg")"
check "an empty value for env -u keeps its place: deny" "deny" \
    "$(bdecision 0 auto "env -u '' rm $cfg/rules/a.md" "$repo" "$cfg")"
check "a value holding a record separator is one word: deny" "deny" \
    "$(bdecision 0 auto "env -u 'a$(printf '\036')b' rm $cfg/rules/a.md" "$repo" "$cfg")"

check "matcher: Edit, Write, NotebookEdit and Bash" "Edit|Write|NotebookEdit|Bash" "$(jq -r "$entry | .matcher" "$hooks")"
check "timeout set" "15" "$(jq -r "$entry | .hooks[0].timeout" "$hooks")"

command rm -rf "$repo" "$cfg"

echo "deny-worker-grant-edits: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
