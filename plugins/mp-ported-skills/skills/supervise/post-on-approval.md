# Post on approval

Part of `/supervise`. `SKILL.md`, beside this file, sends a run here at the step that needs it. `${CLAUDE_SKILL_DIR}` in the commands below is the folder holding this file and `SKILL.md`: Claude Code fills it in only in `SKILL.md`, so write that folder out when you run them.

A worker's capture can find something for the tracker that it may not post: a comment on another ticket, or a new ticket. It writes the finding to the findings file (`capturing`'s `findings.sh`), or, from a worker launched before #278, lists it with the `gh` command that would post it. The supervisor posts none of them while the run goes on: the review lists them when the run ends (read `${CLAUDE_SKILL_DIR}/review.md`), with each body in the file `review.sh` wrote, asks once, and on a yes posts each itself, as it pushes (docs/adr/0007). This file says how a post is checked and made.

1. Every worker of the run is already stopped and released, by its `finish.sh` (Finishing, in `SKILL.md`).
2. For each finding, take the body file `review.sh` wrote (`<scratchpad>/review/post-K.md`). For a finding a pre-#278 capture listed only as a command, take the worker's exact command from its capture report and write the body, exactly as the command would post it with its shell quoting undone, to `<scratchpad>/review/post-K.md`. Check, without posting:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/post.sh" --dir "<project folder>" --id ID --comment N --body-file "<scratchpad>/review/post-K.md" --sweep "<sweep command>" --check </dev/null
   ```

   `ID` is the id of the worker whose capture wrote the finding. For a new issue, pass `--create --title "<title>"` in place of `--comment N`, and a `--label <name>` for each label it names; add `--repo <owner/repo>` when it names one. `<sweep command>` is the one Push on approval uses; `post.sh` runs it in the folder with a file holding the title and body appended. With none, pass `--no-sweep` and say in the review's question that the text was not swept. It prints `post <action>: <command>`, the command it will run, built from these options and never from the worker's text; the body, indented; and an `ok` or `fail` line for each check: no worker marker in the checkout, a body that is not empty, and the sweep. Exit 2: a check failed. Put each `fail` line in the review's question and the sweep's indented output in the review's list file, which the question names (step 3 of Review, `review.md`), and post nothing for that finding. Exit 1: report the error. Run the checks before the review's question, so it carries their lines.
3. The question is the review's (step 3 there). A no, or no answer, posts nothing; report the finding as unposted, with the command that posts it.
4. On the review's yes, post, with the same options as the check:

   ```sh
   sh "${CLAUDE_SKILL_DIR}/scripts/post.sh" --dir "<project folder>" --id ID --comment N --body-file "<scratchpad>/review/post-K.md" --sweep "<sweep command>" </dev/null
   ```

   It runs every check again, runs the command, and prints `posted <action> <url>`. It records the post in the checkout, so `actions.sh` lists it as `<action> posted by the supervisor on the maintainer's approval: <url>`. Exit 2: a check failed since the question; report it and post nothing. Exit 3: `gh` failed; report its error. If a permission check refuses the post, report the refusal and stop. Do not route around it.
