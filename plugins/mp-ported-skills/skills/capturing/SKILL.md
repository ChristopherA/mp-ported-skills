---
name: capturing
description: Capture a session at a phase boundary so nothing decided, learned or promised is lost across /clear or /compact. Use when a phase ends, before /clear or /compact, or when the user wants to wrap up, close, or end the session.
---

A **phase boundary** is where the user picks Continue, `/clear`, `/handoff`, a subagent or `/compact`. Every move but Continue turns this session, the **primary source**, into a lossy secondary one, and the work is only safe if what it produced already landed in its durable home. Capture is that check. The session is the input. Arguments, when any follow here, name the next phase: $ARGUMENTS

**This repo** is the working directory, and its tracker is the one its `docs/agents/issue-tracker.md` names. When that file is absent, this repo has no tracker: say so once and name `/setup-matt-pocock-skills` (you type it; user-invoked). Unfinished work with no ticket then has no home and stays unfiled. A ticket this session filed or touched in another repo belongs to that repo: moves 1 and 4 act on it there, per that repo's `docs/agents/issue-tracker.md`.

**User-invoked commands**: `/setup-matt-pocock-skills`, `/to-questionnaire`, `/handoff` and `/setup-mp-ported-skills`, wherever this skill names them, are left out of your skill list and are for the user to type. Tell the user to type the one you name, and give the full command on its own in a fenced code block, so it can be copied from a remote client.

**A Local Markdown tracker.** When `docs/agents/issue-tracker.md` opens `# Issue tracker: Local Markdown`, a ticket is the file `.scratch/<feature-slug>/issues/<NN>-<slug>.md`, named `<feature-slug>#<NN>` wherever this skill or its report names a ticket, and every move below that writes to the tracker is an edit of ticket files, made with this script and no `gh` call:

```sh
sh "${CLAUDE_SKILL_DIR}/scripts/local-tracker.sh" <create|comment|label|in-motion|close|commit> ... </dev/null
```

- `create --folder <feature-slug> --title T --status <role> [--label L]... [--part-of NN] [--blocked-by 'NN, NN'|none] [--before NN] --body-file F` files a ticket at the folder's next free `NN`. Its `Status:` is the role the route gives it (an unattended capture's is `needs-triage`, and the script refuses another), and `--part-of` names the parent the session's work sits under. A `--blocked-by` entry for a ticket in another feature folder is written `<feature-slug>#<NN>`; a bare `NN` is in the same folder. A placement "before #X" is `--before X`, which adds the new ticket to X's `Blocked by:` line; nothing is renamed and no order is moved.
- `comment ID --body-file F` appends a comment dated today under `## Comments`, and refuses a body holding a `#`-heading.
- `label ID --add L --remove L` moves a label, `parked` among them.
- `in-motion ID` is move 1's in-motion move: it reads the parent from the `Part of:` line, changes nothing when the parent holds `in-motion`, and otherwise adds the label to ID and removes it from every other open ticket file. A ticket the session finished or set aside loses it with `label ID --remove in-motion`.
- `close ID --reason R` writes the `Closed:` line, except when `before-clear.sh` notes that the close waits (move 6).
- `commit --message M <path>...` commits ticket files in one commit.

Write each body to a file with the Write tool first. Each edit prints a `changed: <path> (<what>)` line per file it changed; keep them for move 6's report. `before-clear.sh` answers `local: not a shared action on this tracker` for these moves, attended or not: make the write and go on, and list none of them as granted, ungranted or waiting on anyone. Exit 1 is a refused or failed write: report its error with the move it stopped, and go on.

**The findings file.** When nobody can answer (`before-clear.sh` reads `ungranted`, such as a `/supervise` worker resumed with `/mp-ported-skills:capturing`), the capture takes no shared action, whatever `docs/agents/supervision.md` grants: a supervised worker commits only (docs/adr/0009), and the hook and the wrappers refuse its comments, new tickets, links, labels, closes and pushes. Every such action this skill would have taken goes to the findings file instead, one entry each, for the maintainer's review when the loop ends:

```sh
sh "${CLAUDE_SKILL_DIR}/scripts/findings.sh" --session "${CLAUDE_SESSION_ID}" add --kind comment --ticket N --body-file F </dev/null
sh "${CLAUDE_SKILL_DIR}/scripts/findings.sh" --session "${CLAUDE_SESSION_ID}" add --kind ticket --title T [--label L]... --body-file F </dev/null
sh "${CLAUDE_SKILL_DIR}/scripts/findings.sh" --session "${CLAUDE_SESSION_ID}" add --kind job --command C [--note T] </dev/null
```

A `comment` is a finding for an open ticket, which keeps its number; a `ticket` is a new one, drafted whole, its body holding its `Blocked by:` line; a `job` is any other action (a link or reorder, a relabel, a live check, a close, a push, a plugin update), as the command that would take it, with ids and folders written out and its reason in `--note`. Write each body to a file with the Write tool first. Each entry prints `finding: <kind> -> <path>`; keep it for move 6's report. Exit 1 writes nothing: list the item in the report with its command and the error. Post nothing and end the turn with no `Waiting on:` line for any of them.

## 1. Sweep

Walk the whole session for what was decided, learned or promised and is not yet durable. Route each item to its home now, as you find it, except findings, below:

- **Settled decision or term**: an ADR or `CONTEXT.md`, through `domain-modeling`. A decision too small for an ADR keeps its reason in the body of the commit that carries it, or in a comment on its ticket when no commit does. It is durable only when one of those holds the reason; when neither does, it is unfinished work and takes that route.
- **Unfinished work** of this session's own: a ticket, published to this repo's tracker per `docs/agents/issue-tracker.md`, or none when this repo has no tracker. This session originated it, so it lands ready: `ready-for-agent`, or `ready-for-human` when it needs human judgment or access. `needs-triage` is the on-ramp for work arriving from others, and for a ticket an unattended capture drafts (**Unattended** below), which no one has read yet. When this session's work sits under a parent, link it as a sub-issue of that parent, placed per **A new ticket under a parent** below.
- **A ticket of this session's own left open for a live check**: its build landed, and a criterion waits on a check only the user can run (a live `/supervise` run, a phone test). It moves to `ready-for-human` and, in the same step, after its parent's last open `ready-for-agent` child: left ahead of them, `resuming` names it as the parent's next child, and `/supervise` stops on it as `by hand` with buildable children behind it. See what that takes, which writes nothing:

  ```sh
  sh "${CLAUDE_SKILL_DIR}/scripts/live-check.sh" N </dev/null
  ```

  It prints the relabel, the parent, and the reorder with its `after:` ticket, or why none is needed; exit 1 is a read that failed, so change nothing and report its error. On a Local Markdown tracker, N is `<feature-slug>#<NN>`, the relabel rewrites only the file's `Status:` line, and nothing moves, since the tracker keeps no order and `resuming` passes over a `ready-for-human` child: run it again with `--apply` before the id without asking, attended or not, and commit its edit with the capture's other tracker edits. Otherwise, by `before-clear.sh --action other`: `attended`: both are tracker changes others see, so ask once, one AskUserQuestion with those lines in the question, and on a yes run it again with `--apply` before `N` and report its lines; on a no change neither and say the ticket keeps its place. `ungranted`: change neither, and write the step to the findings file as a `job`, its command `sh <this skill's folder>/scripts/live-check.sh --apply N`, the folder written out, and its lines as the `--note`, so the maintainer's review runs both. Do this before the bullet below, which reads the label: when the relabel went to the findings file, that bullet treats the ticket as already `ready-for-human`; when the user declined it, the ticket is not `ready-for-human` and that bullet does not apply.
- **A `ready-for-human` ticket this session worked on and left open**: When this session deferred the ticket (the user said to do it later, took it off a release or blocker path, or set it aside), do not label it `in-motion`: `resuming` would name it as the next step, the opposite of the user's decision. When it already holds `in-motion`, removing that label is a move like those below, under the same check. By `before-clear.sh --action other`: on `attended`, offer `parked` with a trigger comment in one AskUserQuestion, recommended. The comment names what must happen before the ticket is picked up again, since `docs/agents/triage-labels.md`'s `parked` is removed only when its trigger arrives; draft it in the question. On a yes, write the comment to a file with the Write tool and run `gh issue edit N --add-label parked`, then `gh issue comment N --body-file <file>`; on a no, change no label and say the ticket stays as it is. Unattended, write the park to the findings file: the label edit as a `job`, and the trigger comment as a `comment` on the ticket. A ticket left mid-work, not deferred, takes the route below. For it, first read its parent's labels, `gh api 'repos/{owner}/{repo}/issues/N/parent' --jq '[.labels[].name]'` (a 404, `No parent issue found`, means it has none). When the read fails any other way, change no label, and report the error with the label move left for the user. When the parent is labelled `in-motion`, change no label, and say why in the report: the parent stays the work in flight and `resuming` names its next child, while moving the label onto this child would hide the parent's other children. Otherwise label it `in-motion` and remove that label from every other open ticket, so `resuming` names it first and git's silence cannot hide it. Create the label per `docs/agents/issue-tracker.md` when the tracker lacks it. When the session finished or set aside the ticket that holds the label, remove it. These moves are tracker changes others see: when `before-clear.sh --action other` reads `ungranted`, check them first:

  ```sh
  sh "${CLAUDE_SKILL_DIR}/scripts/before-clear.sh" --action label </dev/null
  ```

  On `ungranted`, change no label, and write each label edit to the findings file as a `job`, its command `gh issue edit <n> --add-label <label>` or `--remove-label`. Exit 1 is a usage error or a tracker read that failed: change no label, and list each label edit and its command in the report with the error. On `local: not a shared action on this tracker` (a Local Markdown tracker, #234), run no `gh`: the move is an edit to the ticket file, committed with the capture's other work, neither granted nor ungranted. There, attended or not, the in-motion move is `local-tracker.sh in-motion <feature-slug>#<NN>`, which reads the parent's labels from its `Part of:` file in place of the `gh api` read, and a park is `label <id> --add parked` with its trigger as a `comment`, made rather than listed.
- **Open decision**: `clarifying`.
- **Something only another person knows**: name it and suggest the user run `/to-questionnaire` (you type it; user-invoked).
- **Already durable** (a commit, a ticket, an ADR, a research file, a `prototype/` branch): point at it and move on.
- **Finding for an open ticket**: something this session learned that bears on an open ticket other than its own work, such as evidence or a data point for it, or that ticket's scope, narrowed by this session's change. A comment on that ticket, not an edit to its body in move 2: the fact, its evidence (a run, a commit, a transcript line), and what it changes for that ticket.
- **Defect or idea noticed in passing**, outside this session's own work: a new ticket that lands ready, as unfinished work does (`needs-triage` when an unattended capture drafts it), linked as a sub-issue of the parent this session's work sits under when there is one, placed per **A new ticket under a parent** below, with a `Blocked by:` line (`Blocked by: none` when nothing blocks it).

**A new ticket under a parent.** The session that files a ticket knows why it exists, what it must follow and what it should precede; a ticket linked with nothing more lands last in the parent's sub-issue order, which `/supervise` follows, with blockers `resuming`'s `state.sh` cannot see. So, for either new-ticket route, with attended and unattended as `before-clear.sh --action other` reads them below (run it first when unfinished work comes before any finding):

- **Blockers**: write its `Blocked by:` line from what this session knows, an ordering it reasoned out in prose included: "land #N first" becomes `Blocked by: #N`, never `Blocked by: none`. When the line names a ticket, add one sentence below it saying why.
- **Placement**: read the parent's open sub-issues in order (`gh api --paginate 'repos/{owner}/{repo}/issues/<parent>/sub_issues?per_page=100' --jq '.[] | select(.state=="open") | [.number, .title] | @tsv'`); the first page can hold only closed children, so page through all of them. Propose a place as "before #X", with a one-line reason drawn from the session: what the ticket risks, what it unblocks. Last in the order is a placement too, and needs its reason like any other. On a Local Markdown tracker the parent's open children are the open files whose `Part of:` names it; "before #X" becomes `--before X` on `local-tracker.sh create`, a `Blocked by:` line on X, and last needs nothing.
- **Attended**: put the placement in the same AskUserQuestion that confirms the filing (for unfinished work, which is otherwise filed unasked, that question is asked just for this). Each new-ticket option carries its place, so the question stays within four options: `New ticket, before #X` and `New ticket, last`, then comment and skip for a finding, or only the two for unfinished work. After linking, apply the answer with the sub-issue priority API, with the `before_id` of the place the user chose, #X or one they named in free text; last needs no call, since linking puts the ticket there; both ids are database ids (`gh api repos/{owner}/{repo}/issues/<n> --jq .id`), not `#` numbers:

  ```sh
  gh api --method PATCH 'repos/{owner}/{repo}/issues/<parent>/sub_issues/priority' -F sub_issue_id=<new ticket id> -F before_id=<#X id>
  ```

- **Unattended**: draft the ticket labelled `needs-triage` whichever route it came from: nobody has read it, and a ready ticket filed overnight could be built the next night. Write it to the findings file as a `ticket` (the `issue-create` check below), with a dependency in the body as a `Blocked by: #N` line. Then check the link and the reorder, which are one shared action:

  ```sh
  sh "${CLAUDE_SKILL_DIR}/scripts/before-clear.sh" --action sub-issue </dev/null
  ```

  On `ungranted`, link nothing and leave the order alone, and write a `job` whose command is the link below, with `<parent>` filled in and `<new ticket id>` left as written, for the review to fill once the ticket exists; its note carries the drafted ticket's whole title, exactly as written in the ticket entry, since the review matches the link to its ticket by that title and lists a shortened one as a plain job. Propose no place in the parent's order: carrying it to the review is #124's, so skip **Placement** for an unattended ticket.

  ```sh
  gh api --method POST 'repos/{owner}/{repo}/issues/<parent>/sub_issues' -F sub_issue_id=<new ticket id>
  ```

  Exit 1 is a usage error or a tracker read that failed: link nothing, and list the placement and the error in the report. On `local: not a shared action on this tracker` (a Local Markdown tracker, #234), run no `gh`: the ticket's parent is its file's `Part of:` line, written and committed with the capture's other work, neither granted nor ungranted.

The last two routes in the list above are **findings**. Gather them before writing any, over the whole session, including the results of any worker it supervised, by asking: what did this session learn that bears on an open ticket, or that no ticket holds yet? Unfinished work, a decision, a stale claim (move 2) and a rule (move 3) each have their own route; a finding is none of these, and is lost at `/clear` when nothing catches it. Then find out whether anyone can answer:

```sh
sh "${CLAUDE_SKILL_DIR}/scripts/before-clear.sh" --action other </dev/null
```

- `attended`: confirm each finding on its own, one AskUserQuestion per finding, with the fact and its intended target in the question and the options comment, new ticket and skip, the recommended route first and marked `(Recommended)`. Write each as it is confirmed, before asking the next.
- `ungranted` (nobody can answer, such as a `/supervise` worker resumed with `/mp-ported-skills:capturing`): ask nothing. Check each finding by the shared action that posts it, `issue-comment` for a comment on an open ticket and `issue-create` for a new ticket:

  ```sh
  sh "${CLAUDE_SKILL_DIR}/scripts/before-clear.sh" --action <issue-comment|issue-create> </dev/null
  ```

  Write each that comes back `ungranted` to the findings file, a `comment` with its ticket number or a `ticket` with its title, labels and body, and post nothing. Exit 1 is a usage error or a tracker read that failed: post nothing, and list the finding with its command and the error in the report. A finding for a ticket in another repo is listed in the report, never written to this repo's file. On `local: not a shared action on this tracker` (a Local Markdown tracker, #234), run no `gh`: the finding is an edit to a ticket file, a `local-tracker.sh comment` or `create`, committed with the capture's other work, neither granted nor ungranted.

Done when every item has a home or a named reason it has none. If nothing needs capturing, say so plainly.

## 2. Stale claims

For each thing the session changed, search the `CONTEXT.md`, ADRs, docs and open tickets of the repo whose files it changed for statements the change made wrong, and fix them. Include what this session wrote earlier: its author is the reader least likely to reopen it. Done when every change has been searched for once.

## 3. Synthesis

Ask a separate question from the sweep: would anything here change how a *different* piece of work is done? Detection done more carefully finds more instances, never a rule. If something would, write it as one rule, with `writing-for-agents`. A rule, never a memory: memory is keyed per directory and other repos never see it. If nothing would, say so.

- **Place.** Put it in the narrowest place that loads when it is needed. A rule that matters only with certain files goes beside them: in the `CLAUDE.md` or `AGENTS.md` of their folder, whichever the repo uses, in a file the repo already names for the subject, or in the skill it concerns, when this repo holds that skill. The root `CLAUDE.md` or `AGENTS.md` takes only a rule that any ticket could need, since every session loads it. In a repo with one instruction file and no size check, every repo rule goes in that file. A rule that reaches beyond this repo is a user-level rule, and one that matters only with certain files gets a `paths:` header naming them.
- **Length.** Write the rule and one clause of reason. The incident that taught it goes in the message of the commit that adds the rule, or in the report when no commit holds the rule.
- **Size.** When the repo has a size check for its instruction files, run it before the commit, first adding any instruction file this capture made that it does not cover. Over the limit, move or shorten something in the same commit rather than raise the limit, and name what moved in the report.

An unattended capture does the same and asks nothing. When the write is refused, as it is to a supervised worker for a user-level rule, put the rule's text, its place and its incident in the report.

## 4. Waiting on others

Record everything this session sent out (an issue, a PR, a message) on its related ticket: what, to whom, when. The tracker stays the one resume point.

## 5. Commit

First, list what arrived while this session worked: commits on the current branch that another session made, such as a remote client's session beside a local terminal's. `git status` sees only uncommitted changes, so it never shows them:

```sh
sh "${CLAUDE_SKILL_DIR}/scripts/arrivals.sh" --session "${CLAUDE_SESSION_ID}" </dev/null
```

Each `arrival <sha> <subject>` line is a commit since this session began that it did not make, read from its transcript. Read each (`git show --stat <sha>`) and triage it now: when it bears on this session's work, route it as move 1 would; otherwise name it as open in move 6's report. `arrivals: none` lists nothing. A line saying there is no transcript or no start time lists nothing either: report that line, and do not guess a start. Exit 1 is a usage error: report its error and go on.

Then run `git status` and compare it with what this session changed, and check the changes for files that look like they hold a credential before offering any for a commit:

```sh
sh "${CLAUDE_SKILL_DIR}/scripts/secrets.sh" </dev/null
```

Each `flagged <path>: <why>` line is such a file; `secrets: none` flags nothing, which does not show a file to be clean. By `before-clear.sh --action other`: `attended`: point out each flagged file and its reason where you show the changes, and commit it only on the user's yes for that file. `ungranted` (an unattended capture): never commit a flagged file, whatever a grant covers, and list it in move 6's report with its path and why it was flagged. Exit 1 is a usage error: treat every changed file as flagged.

Show the user anything you don't recognise as this session's work; on their yes, commit it separately, first. On a Local Markdown tracker, commit every ticket file this capture changed (new files, comments, header edits, `live-check.sh --apply`'s edit) in one commit scoped to them, with `local-tracker.sh commit --message <M> <path>...`, before this session's other work. Then commit this session's work scoped to its files, per the repo's commit conventions, leaving out any flagged file the user did not approve.

## 6. Report

- What was routed where, what stays open, and what has no home. Name each finding with the comment or ticket it became, or, when nobody could confirm it, its intended target and the `finding:` line that wrote it to the findings file; and each finding the user skipped. For each ticket filed under a parent, the place it took in the order, or, unattended, its link written to the findings file. For a ticket left open for a live check, `live-check.sh`'s lines, applied, or, unattended, written to the findings file. For the `in-motion` label, the moves made, or, unattended, the label edits written to the findings file. Each deferred ticket, parked with its trigger comment, declined, or written to the findings file. Unattended, the findings file's path (`findings.sh path`), so the review finds it. On a Local Markdown tracker, every ticket file the capture changed, from `local-tracker.sh`'s and `live-check.sh`'s lines, and the commit that holds them. Move 5's arrivals, each with where it was routed or named as open, or its no-transcript line; and each flagged file, committed on the user's yes or left uncommitted, with its path and why it was flagged. Move 3's rule with the file it went in, or that there was none; what moved to keep a file under its size limit; and a refused rule's text, place and incident.
- Before listing an unposted item whose command reads its body from a file (`--body-file`, `-F`), check that the file exists and is not empty (`test -s <file>`). This covers a before-clear job's command too. The `-F` here is `gh issue`'s and `git commit`'s body file, not `gh api`'s field. A refused Bash call can leave the file unwritten, as a heredoc and the post that read it were refused together in one call. When it is missing or empty, write the body to it again with the Write tool rather than a heredoc, or list the text inline with the command. If you list the text inline, change the command to post that text, not the missing file: a supervisor's review rebuilds the body from the listed command.
- **One first next step**, from this repo's tracker only, read after move 5 from `resuming`'s script rather than worked out by hand:

  ```sh
  sh "${CLAUDE_SKILL_DIR}/../resuming/scripts/state.sh" </dev/null
  ```

  capturing's one first next step is the in-motion ticket `state.sh`'s `next:` line names, or that ticket's next child when the line names one; otherwise the ticket on its `2 /implement` line, in `next:` or `runner-up:`. When the line names every open child of that ticket blocked, the step is the blockers it names. A `plugin:` line means this session runs an installed version of this plugin older than the checkout's remote default branch (#238): name the update command it gives, and `/reload-plugins`, in the report, as a step for after the clear, not the next step. The line's git items (uncommitted paths, unpushed commits, in this repo or `in distribution repo <path>`) are before-clear jobs, not the step. Give the reason the line gives. On a Local Markdown tracker, name each ticket by its `<feature-slug>#<NN>` id, as `state.sh` prints it. When the step's ticket is the last open blocker of a High ticket, `state.sh`'s `next unblocks:` or `runner-up unblocks:` line names it with `(High)`; say in the reason that the step unblocks it. `resuming`'s cases 1 and 2 define this rule, so an edit to one is made to both. When neither line names an `in-motion` ticket or a `2 /implement` one, there is no next ticket, and say so. When this repo has no tracker, or the script's `tracker:` line reads `UNREACHED`, there is no next ticket; list tickets this session left open in other repos as work for a session started in that repo.
- **Safe to clear**, only when moves 1-5 actually happened. Otherwise say what is missing.

Then gather the **before-clear jobs**: small actions that finish this session's work, such as a push, closing a ticket, or a plugin update after a version bump. A push, a ticket close or a PR maps to a shared action `supervise`'s `grant.sh` knows: push, pr-create, pr-merge or issue-close; a push in a Project's Distribution repo (`git -C <repo> push`) maps to distribution-push, never push. A plugin update maps to none. No job maps to checked-push: that grant covers only `/supervise`'s own push after the worker's turn ends. A ticket close is a before-clear job only when this capture's report says nothing is left on the ticket for an agent (#217). When the report records work left on the ticket (a step to build, a test run, a review), do not run, offer or list its close, attended or not, under any grant; a push of the work so far stays a job as before.

Find out whether anyone can answer a question here, from the first job:

```sh
sh "${CLAUDE_SKILL_DIR}/scripts/before-clear.sh" --action <push|distribution-push|pr-create|pr-merge|issue-close|other> [--dir DIR] </dev/null
```

DIR defaults to the working directory. It prints `attended` when someone can: ask every job below as before, this session's own answer deciding all of them, and read no further job through the script. On a Local Markdown tracker it prints `local: not a shared action on this tracker` for issue-close, issue-comment, issue-create, label and sub-issue, attended or not (#234): that job is an edit to a ticket file, committed with the capture's other work, so run it without asking and list it neither as granted nor as waiting. The one exception is an issue-close (the ticket file's `Closed:` line) with a `note:` on stderr that the close waits: the Project's Distribution repo holds commits its upstream lacks (#186, #235), so do not add the line; without the note, write it with `local-tracker.sh close`. Attended, a finished ticket's close that waits is listed beside the push, as `Waiting on: git -C <repo> push origin <branch>; gh issue close <feature-slug>#<NN>`, and `/supervise` writes the line after the push lands; unattended, write the close alone, `gh issue close <feature-slug>#<NN>`, to the findings file as a `job`. It prints `ungranted` when nobody can, such as a `/supervise` worker resumed with `/mp-ported-skills:capturing`, where the question would block at `input needed` the way resuming's SessionStart question once did (#69, #89): ask nothing, and run no job, whatever `docs/agents/supervision.md` grants (docs/adr/0009). Call the script again for each remaining job, by the shared action it maps to (`other` for one that maps to none, a plugin update among them), and write every job that comes back `ungranted` to the findings file as a `job`, its command written out, and leave it undone. Exit 1 is a usage error or a tracker read that failed (its stderr starts `Error:`), never a silent ungranted: do not run the job, but do not block on it either -- write it to the findings file all the same, with the error in its note, since nothing here can act on the error and the capture still has to reach `done`.

**Attended.** Ask the before-clear jobs as one self-contained multi-select AskUserQuestion, each job an option whose description says what it does and whom it reaches. Run the ones ticked. More than four jobs take a second question. With no jobs, skip the question. With one job, the choice is yes or no, so ask it single-select: the job first, marked `(Recommended)`, and leaving it undone last. A multi-select makes the user tick, move to Submit and confirm, and a "don't" option among checkboxes contradicts the job beside it.

A plugin update runs through Bash, which works from any client, so it is one option with the full command in its description: `claude plugin marketplace update <marketplace> && claude plugin update <plugin>@<marketplace>`. On a permission denial, say so and stop. Do not offer it as a `!` command or copy it to the clipboard: `!` commands and `/plugin` run only in the local terminal, and a remote client cannot reach this machine's clipboard. After the update, tell the user to type `/reload-plugins` to load it in this session. A session the `claude remote-control` server started refuses `/reload-plugins`, so there tell the user that a new session loads it.

**Unattended.** A plugin update is `ungranted` like every other job: write its command to the findings file and leave it for the maintainer's review. Write a ticket's close as exactly `gh issue close N`, with no flags and nothing chained to it (N is `<feature-slug>#<NN>` on a Local Markdown tracker): the review closes the ticket itself, with its own comment.

End with this session's context reading, from:

```sh
"${CLAUDE_CONFIG_DIR:-$HOME/.claude}/scripts/status-line.sh" --context "$PWD" "${CLAUDE_SESSION_ID}" </dev/null
```

When it prints nothing, report no number; say once that `/setup-mp-ported-skills` turns one on (you type it; user-invoked). Then walk the five boundary questions in order (continue, `/clear`, `/handoff`, subagent, `/compact`) against the next phase, and recommend one. The reading decides question 1: continue only when the next phase needs this session as a primary source, or will finish inside the smart zone (100%). Between 100% and 200% (yellow), continue only for a phase short enough to finish before 200%, where the status line turns red. The choice is the user's.
