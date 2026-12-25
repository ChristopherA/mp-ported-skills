# Review

Part of `/supervise`. `SKILL.md` and `loop.md`, beside this file, send a run here when it ends. `${CLAUDE_SKILL_DIR}` in the commands below is the folder holding this file and `SKILL.md`: Claude Code fills it in only in `SKILL.md`, so write that folder out when you run them.

A worker commits only (docs/adr/0009), and the supervisor takes no shared action for a ticket while the run goes on: each ticket's push, close, sub-issue links and posts wait, and a loop goes on to the next ticket over the commits its own workers made (#279). When the run ends, for any reason, the review asks the maintainer once about everything held back, then takes what the maintainer approves. A run without `--loop` is a loop of one: it ends with the same review over its one ticket. Nothing is pushed, closed, linked or posted before the question is answered.

The run's tickets are every ticket a worker of this run settled, built or parked, in order, each with its worker's `ID`, its `<start>` (step 1 of `SKILL.md`), and its `<end>`, the Project's HEAD after its `finish.sh` (with a Distribution repo, also its `<dist start>` and that repo's HEAD then, `<dist end>`). A parked ticket's work is on `parked-N`, not the default branch: list it, but it takes no push and no close. A ticket the run ended on whose work did not settle (a worker left live, a refused stop) is listed with its state and is not in the push.

1. **Gather.** Run, in the Project folder, with one `--ticket` per settled built ticket, in order:

   ```sh
   mkdir -p "<scratchpad>/review"; sh "${CLAUDE_SKILL_DIR}/scripts/review.sh" --dir "<project folder>" --out "<scratchpad>/review" --ticket "<N>:<ID>:<start>:<end>[:<dist start>:<dist end>]" ... </dev/null
   ```

   It reads and prints only: each ticket's range (`ticket #N worker ID: A..B, K commits`), each close (`gh issue close N` when the capture wrote it, `closed already` when the ticket is closed, `none` when the capture wrote no close), each post with its body file (`post K comment #N` or `post K ticket "<title>"`), each comment a later worker rewrote (`superseded`), each link of a ticket a capture filed (`link post K under #P`), and every other job as its command (`job (worker ID): <command> -- <note>`), read from the findings file by this run's worker ids only. Exit 1: report the error, and take nothing. The findings file is not cleared: reading by worker id keeps other runs' lines out.

   Read each post's body file, and each superseded comment's text from the findings file, before the question.
2. **Check the push.** With commits to push, check every ticket's range at once, with every worker's id:

   ```sh
   f=$(mktemp); sh "${CLAUDE_SKILL_DIR}/scripts/push.sh" --dir "<project folder>" --id "<ID> <ID> ..." --start <first start> --sweep "<sweep command>" --test "<test command>" --check </dev/null >"$f" 2>&1; echo "exit=$?"; cat "$f"; echo "output: $f"
   ```

   `<first start>` is the first built ticket's `<start>`. The sweep and test commands, the Distribution options (`--dist-start <first dist start>`, `--dist-test`) and what each line means are Push on approval's (read `${CLAUDE_SKILL_DIR}/push-on-approval.md`). Add `--checked` when the Project grants `checked-push` (Push on approval says how to read it). Keep the output for the question. Do not stop on a `fail` line here: the question carries it.
3. **Ask once.** One AskUserQuestion, split only as the last point below says. Claude Code refuses a question text over about 2,000 characters, and an option's label or description over the same, with `InputValidationError`, and the maintainer is shown nothing (#322: a loop of 7 tickets, 22 commits and 5 posts passed it with the subjects and bodies already left out). So count the question's characters before asking, and keep it under 1,800 characters, a margin for the count.
   - The question always carries, however long the run: each ticket's range with its commit count, every `fail` and `skip` check line word for word, each ticket to close, each post's kind with its title or ticket and its target, each link with its parent, and each job's command. A `closed already` or `none` close is a word beside its ticket. Never shorten or drop an item the question always carries to fit the limit: a supervisor that cut on its own could drop a `fail` line the maintainer must see.
   - The rest goes to a file: write it with the Write tool to `<scratchpad>/review/list.md`, the full list with each range's commits and their subjects, each check line with the sweep's or the suite's indented output, each post's body, each superseded comment's text, and each job's note. Name the file's full path in the question. Give the same detail in the message before the question too, but put nothing the answer needs only there: the maintainer may not see that message while the question is open.
   - When those items pass the limit by themselves, ask them in more than one question, still with nothing cut: first the pushes, each ticket's range, check lines and close, split by tickets in order when they alone pass it; then the posts, links and jobs. Each question has the options below over its own items, and says which question of how many it is. A later ticket's question says that its push goes only if every earlier ticket's did, as Pick says. Count each in the review's question count.

   Options:
   - **All** (recommended when every check line is `ok`): push every range, then take every close, post, link and job listed. A `closed already` or `none` close and a superseded comment take nothing.
   - **Pick**: then ask one question per ticket, in order, each under the same limit, push and close it or leave it; then one per post, link and job. A ticket left out keeps its commits local, and so does every ticket after it, since a loop's tickets land one after another on the default branch: say so in that ticket's question. Its close, and each link of a ticket its capture filed, are left too.
   - **None**: take nothing. Every commit stays local and every item waits; list them in the report and the loop summary, with the command that takes each.

   Take only an explicit answer given in this session. With no answer, take nothing.

   Time the review: read `date -u +%Y-%m-%dT%H:%M:%SZ` just before this question, as its `asked`, and again once the maintainer has answered, as its `answered`, and count the questions it puts, this one with each of Pick's and step 4's second one. This is the run's one wait on the maintainer for its shared actions, counted once for the run, not per ticket (#276): each ticket's run record was posted by its `finish.sh` before the review, so its approval waits hold none of it. The final report, and Loop end's summary, give it as `review: asked <asked>, answered <answered>, <span between them> waiting on the maintainer, <K> question(s), <All, Pick or None>` (for a split question, each part's answer in order, such as `All, None`), or `review: not answered, asked <asked>`.
4. **Push.** Push the approved tickets' commits: up to the last approved ticket's `<end>`, which is HEAD when every ticket was approved. Below HEAD add `--to <end>` (with a Distribution repo, `--dist-to <dist end>`): `push.sh` prints an `ok to:` line naming how many commits stay local, and runs the suite in an exported copy of `<end>`, since the working tree holds the commits that stay (#286), so a partial push asks again only when a check fails, as a full one does. Check again with the push's options:
   - Every check line `ok` and the Project grants `checked-push`: push with `--checked`, with no second question.
   - Every check line `ok` without the grant: push, on the maintainer's answer in step 3.
   - Any `fail` line that `push.sh` lets the maintainer pass (version, sweep, test, closes, prose): ask a second question naming those lines, push these anyway or leave them, under the same limit as step 3's, with their output in the list file it names; on a yes, push with `--accept-failed`. A `closes` fail means a commit holds a closing keyword, which GitHub acts on when the push lands, whatever this review decided: say so in the question.
   - Any other `fail` (marker, tree, branch, fetch, fast-forward, start, to): push nothing, and report the lines.

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/push.sh" --dir "<project folder>" --id "<ID> ..." --start <first start> [--to <end>] --sweep "<sweep command>" --test "<test command>" [--checked | --accept-failed] </dev/null
   ```

   Pass only the approved tickets' ids. With a Distribution repo, first hold each approved ticket whose close waits (Push on approval's step 2), after the answer and before the push, and mark each declined one with `close.sh --declined` (its step 3). The exits and a refusal are as Push on approval says. When the push did not land, close nothing and link nothing that depends on it; go on to the posts.
5. **Close.** For each approved ticket whose close its capture wrote, after its commits landed, run with its `<end>`:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/close.sh" --dir "<project folder>" --id <ID> --ticket <N> --pushed --at <end> --approved </dev/null
   ```

   `--at` checks that the upstream holds the ticket's last commit, since after a partial push the branch is ahead of its upstream; with a Distribution repo, `close.sh` reads that repo, so pass `--at <dist end>`. `--approved` stands for the maintainer's answer in step 3. A close the review listed for a ticket the run did not build goes the same way, with the id of the worker whose capture wrote it and `--at <first start>` (with a Distribution repo, `--at <first dist start>`), a commit the upstream already holds, since after a partial push the branch is never even with its upstream. The exits are Push on approval's step 4.
6. **Post.** Each approved post, in its order, with its body file, as Post on approval says (read `${CLAUDE_SKILL_DIR}/post-on-approval.md`), with no question of its own: step 3 asked it. Note each new ticket's number from its `posted issue-create <url>` line.
   Then mark each comment the maintainer left out under **Pick**, and after **All** or **Pick** each `superseded` comment, with the ticket it was for and the id of the worker that wrote it:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/../capturing/scripts/findings.sh" --dir "<project folder>" --session <ID> add --kind dropped --ticket <N> </dev/null
   ```

   Without the mark, `launch.sh` tells that ticket's next worker the comment still waits (#330). `post.sh` records the ones it posts. Mark nothing after **None** or no answer, or for a comment whose post failed: those still wait, and the next worker should read them. For a split question, the answer meant here is the one to the question that held the posts. In the report, give the command for a comment that still waits as its `post.sh` command, which records the post, not as a plain `gh issue comment`, which does not.
7. **Link.** Each approved link, once its ticket exists, with that number:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/post.sh" --dir "<project folder>" --id <ID> --link <number> --parent <P> </dev/null
   ```

   It links the ticket at the end of the parent's order and prints `posted sub-issue <url>`. Placing it elsewhere is #124's. Exit 3: report gh's error.
8. **Jobs.** Each approved job, in the Project folder, as its command is written, one Bash call each, after the last one's result. A job that is a push or a close is the push or close above: do not run it again. A plugin update runs after the push that bumped the version (Push on approval's step 5). A job the permission check refuses is reported, not routed around.

Report the `review:` line from step 3, then each item's outcome: pushed with its range, closed with its URL, posted or linked with its URL, run, declined, or left with the command that takes it. Loop end's summary (`loop.md`) and the final report carry the same line and list.
