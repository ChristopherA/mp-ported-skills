# Zone capture

Part of `/supervise`. `SKILL.md`, beside this file, sends a run here at the step that needs it. `${CLAUDE_SKILL_DIR}` in the commands below is the folder holding this file and `SKILL.md`: Claude Code fills it in only in `SKILL.md`, so write that folder out when you run them.

A worker whose zone reading passes the threshold while it is still building gets the maintainer's own treatment from the status line: capture, then go on in a fresh session (#60). Workers went on building, reviewing and committing past their zone without one: 129%, 174%, and 166% in the #141 run, which crossed 100% at call 34 of 109.

`zone.sh` reads the reading as the status line records it after a call, from the context of the worker's last call on its main chain, and calls it due at or past its capture point, and only at a safe point: every tool call has its result and every background command or agent the worker started has reported back or been ended by a `TaskStop` that succeeded, so the stop below cuts no command mid-run. From the force point, 8 points later, a background task still running no longer holds it, and the due line reads `due: background task <id> is cut`: review agents can run for minutes, the stop ends them, and the continuation runs them again; say so in the report. A running tool call holds it at any reading. Both points must sit below the worker's auto-compact point by more than its context can grow between two polls: 50k tokens, the largest 30-second growth measured over 107 worker transcripts (`docs/research/zone-poll-margin.md`). The compact point depends on the worker's model, so `watch.sh --zone` works it out before its first poll, from the model's context window and `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` (default 80), and refuses, exit 1, naming both points, when the force point plus the margin reaches it (#181). The same compact point sets the capture point, which each poll's `zone.sh --due --model` reads (#215): where the compact point is at least 150% of zone, 100% plus 50 points of room for the capture to run past it, the capture is due at 100% (`ZONE_CAPTURE_WIDE`) and forced at 108%, as long as 108% plus the margin also stays below it, which only a zone set smaller than 150k can fail; otherwise at 64% (`ZONE_CAPTURE`) and 72% (`ZONE_FORCE`). The zone protects the build, so a capture may spend the room above 100%. A 1M window at 80 compacts at about 533% of zone and takes 100%; a 200k window compacts at 160k tokens, about 106%, and keeps 64%. A model whose window is not known is read as 200k, with a `note:` line saying so, and keeps 64%. The not-due line names the capture point that applied (`not due: below 100% of zone`). The worker runs on between the watch's return and `resume.sh`'s stop, so run step 2 at once.

A commit signing helper waiting for the worker (`ssh-sk-helper`, `ssh-keygen -Y sign`) holds the capture at any reading, past the force point too: the stop would cut a `git commit -S` at its Secure Enclave or Touch ID prompt, could leave `.git/index.lock` behind, and the capture's own commit would raise the same prompt (#206). `zone.sh --due` reads it with the worker's pid, which `watch.sh --zone` passes, and its not-due line names the helper. From the capture point, the watch returns `blocked signing approval` while the worker still works, with its `reading`, `needs biometric approval at the Mac` and `helper <pid>` lines, in place of `capture-due`. Below the capture point the watch returns nothing for a waiting signature while the worker works: the capture is not due there anyway, and the worker is reported only if its turn ends while the helper waits, as `blocked signing approval` from the turn end (#196). Do not send the capture or stop the worker: tell the maintainer to approve the prompt at the Mac, and say the zone capture waits on it. Then watch again, as `SKILL.md`'s Report step for `blocked signing approval` says, with `--zone`, `--ticket N`, `--after <epoch>` from the `after` line and `--held <pid>` from the `helper` line: that watch goes on while the same helper waits, returns `blocked signing approval` again for any other helper, and once it is gone returns by the rules above, `capture-due` when the reading is still due, and comes back here.

1. Take a fresh snapshot, as Capture's step 1 in `SKILL.md` does, to `<scratchpad>/snapshot-zone.txt`.
2. Send the capture, naming the next phase, so the capture commits the work so far and records what is left on the ticket rather than in a new one:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/resume.sh" --id ID --dir "<project folder>" --prompt "/mp-ported-skills:capturing next: a fresh worker continues #N from this session's commits; commit the work so far, and record what is left on #N, not in a new ticket" </dev/null
   ```

3. Watch it as Capture's step 3 in `SKILL.md` does, with `--since "<scratchpad>/snapshot-zone.txt"`, `--after`, `--capture` and `--detail`, and no `--zone`, and go on by its first line. The ticket's work has **landed** when nothing is left on it for an agent, pushed or not, since a worker commits only (docs/adr/0009; before #278 a worker under a `push` grant pushed it in its build turn): the capture ended on `live-check.sh`, the ticket is closed (`gh issue view N --json state`, or on Local Markdown a `Closed:` line in its file), or the capture's report says nothing is left for an agent. In the #133 run the reading fired at 84% after the worker's granted push, and the zone capture found nothing left to build (#197).
   - **`done`**: go on to step 4. Work that has landed is held for the review when the run ends (read `${CLAUDE_SKILL_DIR}/review.md` then), as Capture's step 3 in `SKILL.md` holds a `done` run's: push nothing now. Work not landed is the continuation's to finish.
   - **`blocked input needed`** on a `git push`, a `gh issue comment` or `gh issue create`, or `live-check.sh --apply N`, from a worker launched before #278: as Capture's step 3 in `SKILL.md` says, carry every command the capture's message names to the review as a job waiting on the maintainer, and go on to step 4. A capture that names `live-check.sh --apply N` has landed the work.
   - **`blocked signing approval`**: `SKILL.md`'s Report step for it, whose second watch keeps this step's options and comes back to this step.
   - **`blocked input needed`** on any other shared action no grant covers, one no bullet above takes: when `git -C "<project folder>" status --porcelain` prints nothing (with a Distribution repo, that repo's too), carry the command, and any other the capture's message names, to the review as a job, and go on to step 4, as Capture's step 3 in `SKILL.md` does (#244). Otherwise `SKILL.md`'s Report step for `blocked input needed`, with `claude attach ID` and no continuation.
   - **`blocked permission prompt`**: `SKILL.md`'s Report step for it, whose second watch keeps this step's options and comes back to this step; one still waiting after it gets no continuation.
   - **Any other state**: `SKILL.md`'s Report step for that state, with no continuation.
4. End the first worker's run with `finish.sh` (Finishing, in `SKILL.md`), with the viewer flag when a viewer is open: it stops the worker, releases its marker, reads its shared actions, takes the glance, and writes and posts its run record, as for any worker. A `stop failed:` line goes to `stop-refused.md` as there, and launches nothing until the stop goes through. When `git -C "<project folder>" status --porcelain` prints anything, the capture left work uncommitted: report it and the worker's id, and launch nothing.
5. When the work has landed (step 3), launch no continuation: the run is settled, as a `done` run is, and its commits are held for the review, with the Project's HEAD now as the ticket's `<end>`. Report it with the reading that set off the capture and the ticket's state, and with `--loop` go on to the next ticket (Loop, `loop.md`). Otherwise ask whether the ticket gets another worker: it continues while each of its workers adds commits, up to four workers (#281). `workers.sh` reads the ticket's run records, the one step 4 just posted the newest, and counts the workers of its run:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/workers.sh" --dir "<project folder>" --ticket N </dev/null
   ```

   - **`continue: worker W of 4`**: continue the ticket in worker W, below.
   - **`stalled: worker W added no commits`**: the ticket's run ends as stalled. Launch nothing, run the wrap-up below, then report the ticket as stalled, naming worker W, with every worker's id and reading; with `--loop`, the loop ends there (Loop end, `loop.md`).
   - **`capped: 4 workers ran, the most a ticket gets`**: the ticket's run ends. Launch no fifth worker, run the wrap-up below, then report it with every worker's id and reading; with `--loop`, the loop ends there.
   - Exit 1: report the error, launch nothing, and run the wrap-up below; with `--loop`, the loop ends there.

   Ask it only when step 4's `finish.sh` printed a `record <url>` or `clean <url>` line, so the worker's record is posted. Without one, `workers.sh` would read the record of the worker before as the newest, one worker short: launch nothing, run the wrap-up below, and report `finish.sh`'s line; with `--loop`, the loop ends there.

   To continue the ticket in a fresh worker: `SKILL.md`'s step 1 snapshot command again, to `<scratchpad>/snapshot.txt`, then Launch with `--continue <start>`, the same `--model` and `--effort`, and with a Distribution repo `--dist-start <dist start>` from step 1, so the prompt names that repo's commits and a parked worker resets it there (#263):

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/launch.sh" --dir "<project folder>" --ticket N --continue <start> </dev/null
   ```

   With a Distribution repo:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/launch.sh" --dir "<project folder>" --ticket N --continue <start> --dist-start <dist start> </dev/null
   ```

   Its prompt tells `/implement` that the commits since `<start>` and the capture's notes are the work so far, the notes being the ticket's comments and the findings file's comment lines for it, where an unattended capture writes them (#279), and its name ends `#N (continued)`. Tell the maintainer the ticket continues, with the new id, its number from `workers.sh` and the reading that set it off, then Watch and Report it as any worker, keeping the first worker's `<start>` for `actions.sh`, `push.sh` and `record.sh`, so its push and record cover every worker's commits, and each record counts them since the same start, as `workers.sh` reads them. A continuation that returns `capture-due` comes back to this section, as the first worker did. With a Distribution repo, keep step 1's `<dist start>` the same way for `--dist-start`, not the new snapshot's `dist head`.

A ticket's workers count across supervisor sessions, since `workers.sh` reads them from the run records: a worker this session launched from `step.sh`'s `continue #N from <sha>` (step 1 in `SKILL.md`) is one more worker of the run those records began, and its `capture-due` comes to step 5 like any other. A later supervisor session may continue the ticket again from the same `<start>`: while the newest run record on #N accounts for the unpushed commits exactly, `step.sh` reads them as `continue #N from <start>` (#214), whichever ticket is the next step (#338), and with a Distribution repo, whose unpushed commits the record must account for too, as `continue #N from <start>, dist start <dist start>` (#263). `state.sh` offers it on the same rule as `workers.sh` (#281): a run whose last worker added no commits, or that had four workers, gets no `continue:` line, its `supervise:` line says why, and its commits wait for the maintainer.

## Wrap-up before a continuation

A supervisor that ends while a zone-captured ticket still has work to build leaves the commits since `<start>` on the default branch, unpushed, and only this session knows `<start>` (#214). That holds on every path between a capture and the continuation's launch: a run that ended stalled or at four workers, or on an error from `workers.sh` (step 5), this session's own zone stop or the maintainer's stop before step 5 launched, or a failed launch at step 5. Before the report:

1. The review (read `${CLAUDE_SKILL_DIR}/review.md`) lists the commits from `<start>` to HEAD as this ticket's, unfinished, with no close, beside the run's other tickets, with the last worker's id; they are pushed only on the maintainer's answer there, as the others are.
2. Pushed or not, the report gives the command a later session runs to continue the ticket, in a fenced code block, with the first worker's `<start>` in full and the `--model` and `--effort` this run launched with, and with a Distribution repo `--dist-start <dist start>`, step 1's, in full:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/launch.sh" --dir "<project folder>" --ticket N --continue <start> --model <model> --effort <effort> </dev/null
   ```

   With a Distribution repo:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/launch.sh" --dir "<project folder>" --ticket N --continue <start> --dist-start <dist start> --model <model> --effort <effort> </dev/null
   ```

   On a no, a failed check or a failed push, the report also lists the unpushed commits, `git -C "<project folder>" log --oneline <start>..HEAD`, and with a Distribution repo that repo's too, under its own name, `git -C "<dist>" log --oneline <dist start>..HEAD` (the Report step's `done` item in `SKILL.md`, #219), and says that a later `/supervise` continues the ticket from them on its own, as long as nothing is committed on top of them.
