# Triage Labels

The skills speak in terms of five canonical triage roles. This file maps those roles to the actual label strings used in this repo's issue tracker.

| Label in mattpocock/skills | Label in our tracker | Meaning                                  |
| -------------------------- | -------------------- | ---------------------------------------- |
| `needs-triage`             | `needs-triage`       | Maintainer needs to evaluate this issue  |
| `needs-info`               | `needs-info`         | Waiting on reporter for more information |
| `ready-for-agent`          | `ready-for-agent`    | Fully specified, ready for an AFK agent  |
| `ready-for-human`          | `ready-for-human`    | Requires human implementation            |
| `wontfix`                  | `wontfix`            | Will not be actioned                     |

When a skill mentions a role (e.g. "apply the AFK-ready triage label"), use the corresponding label string from this table.

Edit the right-hand column to match whatever vocabulary you actually use.

## Other labels

`setup-matt-pocock-skills` writes the table above but not this section or the next, so keep both when re-running that skill. Neither uses the pipe character, because `resuming` reads label strings from any pipe-delimited line in this file.

- **`research`**: the issue evaluates an outside skill, repo or idea for adoption; it is not committed work. It sits alongside a triage label, so a research issue starts at `needs-triage` like any other. A research issue parked for later moves to `ready-for-human` with `parked`, which takes it out of the `/triage` queue and out of every `resuming` case. Distinct from `wayfinder:research`, which marks a research ticket on a wayfinder map.
- **`in-motion`**: the one `ready-for-human` ticket a session was working on and left open. `capturing` sets it and moves it; `resuming` reads it as work in flight, since that work often leaves git clean. It sits alongside `ready-for-human`.
- **`parked`**: the ticket is not actionable until something outside it happens, such as a trigger its body names. It sits alongside the state label, `ready-for-agent` or `ready-for-human`, and `resuming` never makes it a step. Remove it when the trigger arrives. Low priority is not parking: a Low ticket that can be done now stays unparked and ranks last.
- **Priority line**: this repo has no priority labels. Priority goes in the issue body as its first line: a bold rating of High, Medium or Low, then the reason, as in `**Priority: Medium.** No ported skill wraps one yet ...`. The reason stays next to the rating, so triage can revise both.

## Sizing a brief

When the work allows, write a brief that one `/supervise` worker can build within its context zone. The zone is a token budget (`MP_SMART_ZONE_K`, in thousands); a worker that passes 100% of it is captured and the ticket continues in a fresh worker. That second worker loads the session, the ticket and the code again, and the loop waits on it. On #277's measurement, a ticket that took two workers cost 1.8 times as much as a ticket one worker finished.

This is advice, not a gate: there is no reliable way yet to estimate a brief's size before it runs. On #277's measurement, 21 of the 46 workers with a recorded peak passed 100% of a 225k zone. The workers cited on #277, #232 and #282 passed it after 63 to 85 of their API calls.

A hint for when to consider a split: the brief names several scripts plus docs and fixtures. #236 and #278 had briefs like that. #236's one worker peaked at 103% of zone, and #278 took three workers, the first two each passing 100%. If you split a ticket, give each later part a `Blocked by:` line and its place in the parent's sub-issue order.

The percentages above are of a 225k zone. This repo's workers run with a 300k zone (`MP_SMART_ZONE_K=300`), set after those readings. Read against 300k, #236's 103% is 77%, #164's 130% is 98%, and #60's 152% is 114%, so a ticket one worker finished has passed even the larger zone. #235 took four workers and #278 three, each worker but the last passing 225k; that they would still need more than one worker at 300k is an estimate, since each continuation reloads its fixed load.
