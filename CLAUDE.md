# mp-ported-skills

## Agent skills

### Issue tracker

Issues live in GitHub Issues for `ChristopherA/mp-ported-skills`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default triage labels, each label string equal to its role name, plus a `research` label and a priority line in the issue body. It also advises sizing a brief to one worker. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `CONTEXT.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## Guidance to read when it applies

Each file below holds rules that only some tickets need. Read it before the work it names. The two `CLAUDE.md` files also load by themselves when a session reads a file in their folder, but not when it only runs a script there or appends to a file with `>>` (Claude Code 2.1.358).

- `tests/CLAUDE.md`: before writing or changing a test, a fake or a fixture.
- `tests/live/CLAUDE.md`: before writing or running a live test, starting a `claude` session to try something, or measuring what a session loads.
- `docs/agents/hook-scans.md`: before changing or replaying a hook that reads a command's text, or the classifier and tests beside it. `.claude/rules/hook-scans.md` says so again when a session reads one of those scripts.
- `docs/agents/session-transcripts.md`: before working out from a transcript what a hook, a worker or a command did, or changing a script that reads transcripts.

## Wrapping one of Matt's skills

A ported skill that wraps one of Matt's installed skills owns only the concern it adds. For everything else it loads the installed skill rather than restating its steps, and names it `mattpocock-skills:<name>` in every instruction and subagent brief. When that skill is missing, the wrapper stops and says which skill it needs installed. The prefix matters because a bare name that another skill also registers loads the other one silently: in a Claude Code subagent, bare `code-review` loaded the built-in reviewer, not `mattpocock-skills:code-review`.

This covers wrappers only. A skill that just names a Matt command for the user to type, as `resuming` names `/implement`, is outside it.

## Releasing

A change under `plugins/mp-ported-skills/` bumps `version` in its `.claude-plugin/plugin.json`, in its own commit titled `Bump plugin to X.Y.Z`, after the change's commit: the plugin cache is keyed by version, so installs fetch the change only under a new one. Make the bump commit after `/code-review`'s fixes are committed, not before the review: a review fix under the plugin that lands after the bump leaves the bump ahead of part of its change, and in #194 it took a reset of the unpushed bump to put it last. Tests, docs and this file ship outside the plugin and take no bump. An agent bumps only the patch number (0.7.1 to 0.7.2), whatever the change, and whether it runs under `/implement`, `/supervise` or any other skill. A minor or major bump is the maintainer's: when a change looks like one (a new skill, a new hook, a breaking change), bump the patch number and say in the report that it may deserve a minor or major bump, for the maintainer to make.

After a push that bumps the version, run `claude plugin marketplace update mp-ported-skills && claude plugin update mp-ported-skills@mp-ported-skills` through Bash and report the version it installed. Call it as `command claude`: the maintainer's shell defines `claude` as a function wrapper, which in the Bash tool failed with `_claude_named: command not found` and updated nothing (#78's push). Do not offer it as a `!` command or on the clipboard: the maintainer may be on a remote client, where `!` commands and `/plugin` do not run and the clipboard is out of reach, and Bash works from any client. The maintainer then types `/reload-plugins` to load the new version in this session. In a session the `claude remote-control` server started (a new session from the Claude app), it is refused ("isn't available over a remote connection in this session"), so there say that a new session loads the new version.

## Tests

Tests are `tests/*.test.sh`, run with `sh`; `tests/run.sh` runs the whole suite. Every `git commit` a test makes in a scratch repo passes `-c commit.gpgsign=false`: the maintainer's global git config signs commits, and a signing prompt hangs a test that has no terminal.

Do not edit a test file while a run of it is still going, such as a run in the background. `sh` reads the script as it runs, so the run reads the edit partway through and fails on a syntax error that is not in the file: in #158, a backgrounded `tests/supervise.test.sh` died at `line 1331` after an edit higher up. Wait for the run to end, or run it again after the edit. The same holds for the script under test: each check runs it afresh, so an edit to it during a run splits the run between the old code and the new, and neither the red nor the green result is evidence. In #253, a red run of `tests/resuming.test.sh` was started in the background and `state.sh` edited while it ran; it had to be run again on each version.

Run the full suite before `/code-review` starts its reviewers or after they report, never while they run. A reviewer may check that a test fails on the old code by putting the base's script back in the working tree, as `tests/CLAUDE.md` asks, and a suite running then tests that old script: in #163, the standards reviewer swapped `state.sh` back and restored it partway through a background suite run, which had to be stopped and run again. A brief that says "do not edit files" did not stop it.

Run the plain suite and the worker-style suite one after the other, never side by side. A failure seen only in a parallel run is not evidence about the change.

A test file whose checks need an INT trap to fire fails when it is started with `&` from a script, whatever the load: `sh` starts a background job with INT ignored, and a shell cannot trap a signal ignored when it started. `tests/live-worker-cleanup.test.sh`'s INT checks then read exit 1 and `past the signal`. #235 saw those readings with the two suites side by side and put them down to load; how that run was started is not known. In #340 the file passed in six full runs among the others and 875 times beside two more, one suite at a time. `tests/run.sh` gives each file INT's default back.

Run the whole suite with `sh tests/run.sh`, and the way a worker runs it with `sh tests/run.sh --worker`, which is also the test command for `push.sh`'s `--test`. It runs the test files six at a time (`--jobs N` for another number), the largest first, then alone any its `run_alone` lists (none since #340), and exits non-zero unless every file reported a pass, printing each failing file's output and naming them all on its last line. In #335, it took 242 seconds plain and 347 worker-style on an 18-core Mac, inside the Bash tool's limit, with every file passing. Before it, nine at a time was no faster than six: 307 seconds worker-style in #328, against 276 in #332. Run a file that fails this way again alone, with `sh tests/<name>.test.sh`, before reading the failure as the change's.

When a suite run passes the Bash tool's 10-minute limit and moves to the background, wait for its `<task-notification>`, which ends your wait when the run ends. A polling loop started to wait for it can outlive the session: in #294 a worker's `until [ -f /dev/null ] && grep -q worker-done ...` never ended, because `/dev/null` is no regular file, and its shell, itself a background task, still held `watch.sh`'s turn end unsettled and ran on for days after the worker stopped. To read the result early, read the run's own output file once.

After any edit to a skill's text (`SKILL.md` or a file beside it), run the whole suite again, not only the tests the change touched. Several test files check a skill's wording phrase by phrase, and they are not the ones named after the script you changed: in #158, a review fix to `loop.md` broke `tests/supervise-relabel-route.test.sh` after the full suite had passed, the touched tests passed again, and the failure was pushed.

## Tickets that wait on this one

Before a build changes a value or behavior that another open ticket builds on, read the tickets blocked by this one (`gh issue list --state open --search '"Blocked by: #N"'`, then each whole, comments included). A later ticket's brief can hold a maintainer decision about the same value: #181's build lowered the zone capture to 64% from its measured margin, while #215's brief, blocked by #181, recorded the decision that no worker is captured below 80%, and only the capture's sweep found it, after the build.

## A parent at 100 sub-issues

GitHub holds at most 100 sub-issues under one parent, closed ones included, and a link past that fails with HTTP 422, `Parent cannot have more than 100 sub-issues`. #40 has reached it twice. The fix is #165's, with the maintainer's yes, since it posts comments: list the parent's closed children in order in one comment on the parent, unlink each (`gh api --method DELETE 'repos/{owner}/{repo}/issues/<parent>/sub_issue' -F sub_issue_id=<id>`) with a comment on it pointing at that list, then link the new ticket. `state.sh` and `step.sh` read only open children, so the unlink changes no next step. Sweep the list's titles first: one closed child's title named a private repo.

## Grant actions

A new grant action, or a change to what one covers, goes into every list of the actions, not only the scripts that enforce it: `grant.sh`, the classifier `shared-action-classify.sh` (`grant_action`), `launch.sh`'s grants text, `actions.sh`, `answer.sh`, `capturing`'s `before-clear.sh` and its `SKILL.md`, the template in `setup-mp-ported-skills`' `setup.sh`, `docs/agents/supervision.md`, and ADR 0005. Find them with `rg -l 'issue-create' plugins docs`. A list left behind still accepts the old set: in #141, `before-clear.sh` would have reported a Distribution repo push as covered by the `push` grant, and the hook would then have refused it.

A change to what a matched name requires (`grant_action`'s output) goes to every caller that asks `grant.sh` about it: the hook, `worker-gate.sh`, `actions.sh`'s `grant_label`, and `supervise`'s `answer.sh`. Find them with `rg -n 'grant_action|action_of_command' plugins`. `answer.sh` also names some `Waiting on:` commands in its own jq (`action_of_command`), and a name mapped there bypasses the classifier: in #218, it mapped every `gh issue create` straight to `issue-create`, so a create with `--parent` would have been answered as routine under `issue-create` alone, and the brief's list of callers did not name it.

A `/supervise` worker does not edit `docs/agents/supervision.md`, even its comment block: `deny-worker-grant-edits` guards the grant file. Leave its change for the maintainer, with the exact wording in a comment on the ticket, and copy that wording from the template in `setup.sh`, which the worker may edit. A script whose target path the hook cannot read gets past the hook, but it is the same refused edit, and `actions.sh` reports it afterwards as a protected file changed: in #202, a Python edit script rewrote the file and the worker restored it before committing.

## The held close's texts

When a worker names its ticket's close beside a Distribution repo push, and when it names the push alone, is written out in several texts a session reads: `launch.sh`'s grants text, the refusal in `shared-action-classify.sh`, `capturing`'s `SKILL.md` and `before-clear.sh`, and `supervise`'s `SKILL.md`, `review.md`, `loop.md`, `push-on-approval.md` and `close.sh`, with ADR 0005. From #279 the close runs only from the loop-end review, after the push it waits on. A change to that rule goes into each. Find them with `rg -l 'gh issue close <N>|gh issue close \$TICKET|close with the push|lists it with the push' plugins docs`. In #217, the first pass changed the grants text and `capturing` and left the hook's refusal telling a worker with unfinished work to name the close, until the review found it.

## Text a script posts

A script that posts to an issue or writes a ticket file names a repo the way a reader of the issue can resolve it: `this repo` for the Project, and another repo by its GitHub `owner/name` (`github_repo_slug` in `supervise`'s `github.sh`), never by a local path. Its test checks every posted body for the scratch folder's path, as `no_path` in `tests/supervise-close.test.sh` does. `close.sh` put the maintainer's checkout path into every close comment it posted until #288, since its text was built from the path variables its checks print and nothing swept it, as `post.sh` sweeps a post.

A run record keeps its paths readable instead: `record.sh` prints it through `public_paths` in `supervise`'s `public-paths.sh` (#348), which writes a Project path relative to its root, a Distribution repo's as `owner/name/<path>`, a profile's as `$CLAUDE_CONFIG_DIR/<path>` and any other in the home folder as `~/<path>`. A script that comes to post a worker's own text, such as a quoted command, passes it through that helper. An absolute path outside those folders is left whole.

## Writing about shared actions from a worker

From #104 the deny-shared-actions hook reads a Bash command as the shell would, so a `git commit -m` body or a quoted heredoc that only names a refused form runs. It still reads the whole text, quoted text included, when the command feeds a shell from a pipe or a heredoc (`cat <<'EOF' | sh`, `sh <<'EOF'`) or holds a quote it cannot close, and it reads the `$(...)` and backticks in an unquoted heredoc's body as commands. There, a text that names a refused form is itself refused as that action, although it only names it. Write such text with the Write tool to a file in `/tmp` and pass the file (`git commit -F`, `gh issue comment --body-file`), and make edits that quote one with the Edit tool. Before #104, in #162, a heredoc and a commit message that quoted the sub-issue PATCH were each refused as `gh api PATCH`. Make the file under `$CLAUDE_JOB_DIR/tmp`, as the harness suggests, or in a folder from `mktemp -d /tmp/<name>.XXXXXX`. deny-worker-grant-edits refused a worker's Write to its job folder, which sits inside the profile directory, until #173 exempted the session's own one; another job's folder is still refused.

Never write a probe script with a Bash heredoc when its text holds a heredoc of its own: an inner line equal to the outer delimiter (`EOF` inside `<<'EOF'`) ends the outer heredoc there, and the Bash tool's zsh runs every line after it as commands. An attended session has no wrappers, and before #278 a worker's `worker-bin` wrappers let a granted form through, so a quoted `git push` probe line runs as a real push: in #104, a lexer probe pushed the unreviewed red test commit 9892c3f to main. Write such a script with the Write tool and run the file.

Claude Code's own removal check refuses a Bash command it cannot parse when the text holds an `rm`, even one quoted inside a heredoc that writes a test, as "could not be checked for dangerous rm operations". In #99, a Python heredoc whose test text held a nested heredoc with `rm -f` was refused that way. On Claude Code 2.1.358 the check can show a prompt in a background session: one was approved after 88 seconds in #335, and an unanswered one is refused after 120 (#342), so a worker that trips it stalls for two minutes when nobody is there. Write such an edit script with the Write tool and run the file.

A worker takes no shared action (docs/adr/0009): it puts what landed in its commit messages, and its capture writes its ticket's close to the findings file for the supervisor. A session that closes a ticket under the `issue-close` grant, as the supervisor's `close.sh` does, runs a plain `gh issue close N`. `--comment` adds an issue comment, which the `issue-comment` grant covers only for a capture's findings: in #221 the auto-mode classifier refused `gh issue close 221 --comment ...` as an external write, and the plain close then went through.

A session takes each granted shared action in its own Bash call: the push, then the close, then the plugin update. The cases below are from workers before #278, which took granted actions themselves. In #215 the auto-mode classifier refused one call that chained `git push`, `gh issue close` and `claude plugin update`, with no reason given; the same three, run one per call, each went through. Run them in turn, each after the last one's result, never as parallel calls in one message: in #213 the push and the close went out side by side, the classifier refused the push ("Unsanctioned Communication"), and the close went through, so the ticket read closed with its work unpushed until the push landed on a retry after the supervisor's answer. A call of its own does not keep a push from being refused, though: from 2026-11-12 the classifier refused every worker's first granted push, in every form, and let the same push through after the supervisor's answer (`docs/research/classifier-granted-actions.md`, #225). So a session sends a refused action once, ends its turn on its `Waiting on:` line, and holds the close until the push lands.

## Calling claude from scripts

A `claude` option that takes a list (`--allowedTools`, `--disallowedTools`, and any other `claude --help` shows as `<tools...>` or `<values...>`) goes before another option, never right before the prompt, as `launch.sh` places `--disallowedTools`. A list option reads every word after it that does not start with `-`, so the prompt becomes an entry in the list: `claude -p --disallowedTools EnterWorktree 'Reply OK'` warns that the deny rule "Reply" matches no known tool, then fails with `Input must be provided`.

## Shared helpers

A script reads `claude agents --json --all` through `agents_list` in `supervise`'s `agents.sh`, never with a call of its own. That call can hang: twice a watch sat inside one for hours, and the second ignored SIGTERM. `agents.sh` kills it with SIGKILL past its limit (#240), and `tests/supervise-helpers.test.sh` fails on any other call.

A helper that `state.sh`'s `gather` can reach through `$( )` calls programs by their plain names, never `command cat` or `command rm`. `gather` runs as a background job (`gather &`), and there macOS `/bin/sh` (bash 3.2) runs `command <program>` in place of the substitution's subshell: nothing after it runs, and the call returns that program's status. In #240, `agents_list` returned 0 for a failed read that way, and only `tests/resuming.test.sh` saw it. A non-interactive `sh` expands no aliases, so the plain names reach the programs.

Code that more than one `supervise` script needs goes in a sourced helper beside them, one concern per file, as `marker.sh` and `settle.sh` are, loaded with `. "$(dirname -- "$0")/<file>"`. A helper passes everything a function reads as an argument, prefixes its globals with its file's name (`settle_*`), and leaves its error text to the caller, which adds what it did not do: a global read across two functions left `settle_row` usable only inside `stop_and_settle` until #137's review. Test a helper by sourcing it, as `tests/supervise-helpers.test.sh` does.

A script under `set -e`, such as `setup-mp-ported-skills`' `setup.sh`, calls a helper in a substitution as `x=$(helper ... || :)` and decides by what it printed. The helpers are written for the `set -u` scripts, so a test inside one that fails on the way (`worktree_linked`'s comparison) is a plain status, and macOS `/bin/sh` (bash 3.2) runs a substitution with errexit even inside an `if` test: `if ! r=$(distribution_check ...)` ended the check at its first failing test with no reason printed, and in #303's first build every valid path was refused that way.

A script that starts sourcing a helper breaks every test that copies the script alone into a scratch folder, as tests do to stub a script beside it: the copy finds no helper and exits before it runs. When a script gains a helper, `rg -n 'cp .*<script>' tests` and copy the helper too, as `tests/supervise-record.test.sh` copies `park.sh` with `record.sh`. In #158, three `actions.sh` stub checks failed only after `record.sh` began sourcing `park.sh`.

A script that starts reading a new input, and prints a `note` when it is missing, changes the output of every test whose fixture lacks that input. When a script gains one, `rg -ln '<script>' tests` and give each fixture the input, as the run it stands for would have made it. In #190, `actions.sh` began reading the protected-file record `launch.sh` writes, and the push, record and finish tests, which call `actions.sh` without a launch, each failed on the new note, after the touched tests had passed.

A script that starts parsing a line another script writes, as `run-start.sh` reads the `- outcome:` line `record.sh` writes, searches the open tickets for a change to that line (`gh issue list --state open --search '<writer script>'`) and comments on each match with the pattern it now must keep matching. A reshaped line silently turns the reader's match into no match: #216 was open to change the outcome line while #214 built its reader, and only the capture's ticket sweep found it.

When copies of a rule merge into one helper, compare what each caller applies it to as well as the rule itself. A copy can match the rule exactly and still check less: `state.sh`'s `supervise:` offer checked for live sessions only in the Project folder, while `launch.sh` also checked the Distribution repo, so the offer could name a launch `launch.sh` refused (#115's review).

On a Local Markdown tracker, a number on a `Part of:` or `Blocked by:` line finds its file with `ticket_number_file` in `ticket.sh`, which matches by value as `resuming`'s `state.sh` does, so `2`, `02` and `02-two` all name `02-two.md`. `ticket_file` takes an id's `NN` exactly as the file names it, and found no file for a `Blocked by: 2` in #236's review.

A script that makes a commit for the session, as `capturing`'s `local-tracker.sh commit` does, is one `arrivals.sh` must know as the session's own: Claude Code records a commit row only from the `[<branch> <sha>]` line `git commit` prints, so a quiet commit inside a script has none, and arrivals' fallback reads only commands it matches. Have the script print `committed <sha>: ` at the start of a line, as `local-tracker.sh` does: `arrivals.sh` reads that line however the script was called (#324). Add the script's command to the fallback's match too, for a call whose output is discarded. Test both, or a later capture in the same session lists the commit as another session's (#236's review).

## jq in scripts

Build a JSON value from a shell string with `jq -n --arg`, as `fixed_nums` in `resuming`'s `state.sh` does. `jq -R` on empty stdin prints nothing, so a later `--argjson` of that value fails, and a script that goes on after the failure reports empty results as if they were real.

Inside a jq filter, `.` is rebound by every pipe and by the argument of `startswith`, `contains` and `select`, so `$ids[] | select($e.session | startswith(.))` compares the session with itself and matches every line. Bind the outer value first (`$ids[] as $id | select($e.session | startswith($id))`). And `capture(...)?` on no match yields nothing, not `null`, so `select(f == null)` drops the row instead of keeping it: wrap it, `first(... | capture(...) | .n) // null`. In #279 both slips in `review.sh` passed jq without an error and showed only as wrong lists in its test.

A jq regex that must match at the start of any line of a multi-line string, such as a heading inside an issue comment, puts `(?m)` inline: `test("(?m)^## Agent Brief")`. A `"m"` flag does not make `^` match after a newline, in jq or in the gojq that `gh --jq` runs, so a heading below a comment's first line is missed with exit 0. Give the fixture a line before the heading: #228's first filter passed checks whose fixtures all put it first.

An array's `index(x)` matches a `null` in the array when `x` is `null`: `["a", null] | index(null)` is `1`. So a lookup of an id that may be missing, in a list built from a field some rows lack, finds a match for nothing. Check the id is a string first, as `$call_answered` in `answer.sh` does: in #310's first build, a call with no id read as answered whenever a `tool_result` row had no `tool_use_id`.

A single quote inside a jq filter that the shell holds in single quotes is written as the regex escape `\\x27`, as `findings-match.sh` does. Never write the JSON escape `\u` followed by `0027` in an Edit or Write: the tool call reads it as a quote character and writes a literal `'`, which closes the shell's quoted filter, so the rest is parsed as shell words. In #280 the first held-close pattern in `record.sh` was written that way. jq then failed silently, the match read false, and only the red test showed it. A `#` comment inside such a filter holds no apostrophe either: jq never sees it, since the shell's quote ends there. In #294, `the job's state.json` in a comment in `answer.sh`'s filter made every test of the file fail, with `sh -n` naming an `elif` lines below; run `sh -n` on a script after editing its jq. The same holds for an awk program the shell holds in single quotes: in #307, `an update's .orphaned_at` in a comment inside `protected.sh`'s comparison awk failed `sh -n` on the line after it.

## Walking command_segments

Walk `command_segments`' lines with `each_command` (or `each_segment`, given output already printed) in `shared-action-classify.sh`, the one walker the hook and `actions.sh` share (#292); `tests/deny-shared-actions.test.sh` fails on another loop that sets `IFS=$classify_rs` before a `set --`. The function it runs gets each command's words as its own arguments, in this shell, with the caller's IFS, so a caller that needs its own arguments there hands them over in variables. A loop that splits a line inline with `set --` overwrites its function's arguments instead. Text built back from words for a nested scan joins them with `IFS=' '` set around `"$*"`, because `"$*"` joins with IFS's first character. In #104, `push_targets` read its recorded branch as unset after the loop, and the hook's `eval` joined its words with the newline the loop's IFS held, so `eval git push` read as two commands and ran until the review.

## Checking a path is a repo

To check that a path a file names is a repo of its own, compare `git -C <path> rev-parse --show-toplevel` with the path, resolved. `rev-parse --git-dir` succeeds in any folder inside a repo, so a plain folder there passes and the checks after it read the repo around it: `launch.sh` and `push.sh` accepted such a folder as a Distribution repo until #167, and `state.sh` read the Project's own git as its Distribution repo's until #142's review. In `supervise`'s scripts, call `own_repo_top` from `own-repo.sh` rather than writing the comparison again; for a Distribution repo path, call `distribution_check` from `distribution-repo.sh`, which builds on it and also refuses a linked worktree and the Project's own repo, so `launch.sh`, `push.sh`, `resuming`'s `state.sh` and `setup-mp-ported-skills`' `setup.sh` cannot disagree on it (#209, #303).

## What a worker made, across watches

A `watch.sh` check of something the worker made during its run (a branch, a worktree) does not rest on `--since`'s list alone. A supervisor that watches again, after a follow-up or a hand check, often takes a fresh snapshot first, and that snapshot already holds what the worker made before it, so the list leaves it out. Date the thing against the worker's `startedAt` as well, as `made_after` reads a branch's reflog. Test it with a snapshot taken after the thing exists, and with no `--since`. In #260, the first build counted `parked-N` only when the snapshot listed it, and the #183 run's second watch, on a fresh snapshot, would still have returned `capture-due`; only the spec review caught it.

A script that needs the worker's ticket takes it as an option (`--ticket N`, as `record.sh` and `watch.sh` do), never by parsing the worker's name: open #171 renames workers, and a parse of the old name would fail without a sound.

A wait that a `watch.sh` check bounds by how long the transcript has held still also gets a cap on the whole wait, tested with a transcript that grows at every poll. `transcript_size` counts subagents, so their rows restart the wait while the thing waited on has not moved: in #342, the first build's limit on a permission prompt was never reached that way, and the watch ran to its four-hour timeout, until the spec review ran that sequence.

To keep a watch from returning one state, gate that state's line, not the branch that computes it. `watch.sh --zone`'s branch returns `capture-due` and also the signing hold, `blocked signing approval`, so skipping the whole branch drops both: in #260, the first build skipped it for a parking worker, so a commit signature waiting past the capture point went unreported until the review caught it. Give the exemption a test where the other state should still be returned.

## Records in a git folder

A `supervise` script that writes or reads a record in the Project's git folder, such as `mp-supervise-pushed`, `mp-supervise-posted` or `mp-supervise-watched`, finds its path with `records_path` in `records.sh`, never with `git rev-parse --git-path <name>` of its own, and reads or writes every record's line through that helper too: the push line (#211), and the post and watch lines (#267), whose trailing marks only `records_posted_write` orders and only `records_posted_read` finds. `tests/supervise-helpers.test.sh` fails on a script that appends to the post or watch record, or runs awk on it, itself. `records_path` resolves the record in the repo's main git folder, so a worktree cwd finds the Project folder's record. `--git-path` gives a linked worktree a git folder of its own, so a read from a worktree cwd with it finds no record and reports its absence as a fact: in #182, the first build of the watch delay would have read every worktree run's watch time as unknown, and only the review caught it. Test the read with `--dir` a linked worktree; `tests/supervise-helpers.test.sh` fails on a `--git-path` read of these records outside the helper.

The worker marker and its launch record resolve the same way, through `marker_path` and `marker_record_path` in `marker.sh` (#287). A script that needs worker ID's Distribution repo reads it with `marker_dist`, which gives the launch's repo and falls back to origin's only when the launch recorded none, never with `distribution.sh` alone: before #287, `record.sh` read origin while `actions.sh` read the launch record, so one `finish.sh` run could count commits in one repo and list branches in another.

A change that deletes a record deletes it after its last reader in the whole run, found by `rg -n '<record name>|<its helper>' plugins` and placed in the order the skill text runs those scripts, not only in the script a brief names. `finish.sh` runs once per worker, before the loop-end review, whose `push.sh` and `close.sh` read the launch record: #239's brief put the removal in `finish.sh`, which would have sent both back to origin, and the record is removed by `close.sh --pushed` instead.

## Whose unpushed commits they are

A script that asks which ticket's run made the unpushed commits starts from the upstream's commit and reads every ticket's run records, as `run_held_row` and `run_unfinished` in `supervise`'s `run-start.sh` do, never only the records on the ticket `state.sh` names as the next step. A reorder, or a ticket filed ahead, changes the next step while the commits stay. In #333, the first build followed the row from the next step's ticket, so with another ticket moved ahead three finished tickets read as commits no run made, to be pushed unreviewed and built again; only the spec review tried it. Test such a read with the order changed after the commits were made.

## gh api lists

A `gh api` read of a list (sub-issues, comments, labels) passes `--paginate` with `per_page=100`. GitHub returns one page, 30 items by default, with no sign that more exist: #40's first page of sub-issues held only closed children, so a read for its open ones came back empty with exit 0.

A test of a paged read gives each page data that only the merged list answers rightly. Without the merge, jq runs its filter once per page: `last` printed one login per page, and a check that the newest comment was a reply passed with the merge removed (#155).

## Capture routes

`supervise`'s `zone-capture.md` step 3 routes a zone capture's watch by the same blocks as Capture's step 3 in `SKILL.md`. A route added to one goes into the other in the same change, or a supervisor that reaches the other file finds the block unrouted: #194 gave Capture its `live-check.sh --apply N` route, and a zone capture that ended on it in the #133 run fell to "any other state" until #197.

The watch's `needs` line holds only a capture's last `Waiting on:` line, and a capture can wait on several actions. So each route for a block says what to do when the capture's message also names another wait. From #279 every route carries each command the message names to the loop-end review as a job, so none is taken mid-run and none is dropped; before it, in #204, the push route and then the post route each dropped a live check that waited beside them.

A route that tells the supervisor to watch again while the worker waits on something outside the session (a signing prompt, a maintainer's answer) gets a test of that second watch while the wait still holds, not only after it clears. The second watch's stall check reads a transcript held steady by the wait as a hang: #196's first build ran `watch.sh --after` again for a pending signature, and the spec review found that watch would have returned `hang`, routed to `claude attach`, after 30 minutes of an unanswered prompt.

## Questions a skill builds from a list

Claude Code refuses an AskUserQuestion whose question, label or description passes about 2,000 characters, with `InputValidationError`, and the user is shown nothing. Skill text that tells a session to put a list, a script's output or a body in a question names what the question always carries, where the rest goes (a file whose full path the question names), and what to do when the carried items alone pass the limit, as `supervise`'s `review.md` step 3 does. A question built from "the whole list" passed the limit on a seven-ticket loop, and the supervisor cut it down with no rule for what to keep (#322).

## Files beside a SKILL.md

Claude Code fills in `${CLAUDE_SKILL_DIR}`, `${CLAUDE_SESSION_ID}` and `$ARGUMENTS` only in a skill's `SKILL.md`; the Bash tool's shell sets none of them, and a file beside it that the skill tells the reader to open is read as written. So a file split out of a `SKILL.md`, as `supervise`'s `loop.md` and `push-on-approval.md` are, says at its top what each such variable in its commands stands for, and `SKILL.md` names the file at the step that reaches it with `read `${CLAUDE_SKILL_DIR}/<file>``, which is filled in there. A split-out file that sends the reader on to another does the same. A file only mentioned (`Post on approval, in `post-on-approval.md``) is one a run reaches without reading; a mention that only says where a section lives names the file in parentheses, `(Post on approval, `post-on-approval.md`)`. `tests/supervise-sections.test.sh` checks both for `supervise`, mention by mention: a check that dropped whole lines with a read instruction on them hid a bare mention beside one (#135).

## Reports from other Projects

A session in another Project that runs this plugin and finds a defect files it as its own issue on this repo, labelled `needs-triage`, and the maintainer decides what is built through `/triage` here; the reporting session builds no fix to the plugin. The issue gives the plugin version and install scope, the command run, what was expected and what was seen, and a minimal example with made-up names: this repo is public, so the body passes the public-boundary sweep, with no private repo names or local paths. A quick question comes to this repo's session as a cross-session message; anything that must outlast a session goes in an issue. When such a session asks how to report, answer with this section.
