# Review: a second opinion from another agent

Approved 2026-11-28. Move to Provider replaces a session with one at another agent; Review
starts a separate session beside it, at the agent picked, gives it the context, keeps it
read-only, and brings its answer back to the session that asked.

## The button

- A pill on the composer's toolbar after the model cluster (`composer.review`,
  `checkmark.seal`). A click reviews with the reviewer last picked; its menu picks the
  reviewer (each agent, its default model) or reviews Work or Last Answer at once.
- The default reviewer is another agent than the session's: Codex for Claude Code, Claude
  Code for the others. The last pick is kept app-wide (`drakar.reviewerAgent`).
- Offered where Move to Provider is: this Mac's sessions, not a runner's, not one open in
  another app, not in broadcast mode, never on a reviewer. Refused while a turn runs or a
  request waits, before any conversation, while a review of it runs, and without a licence.

## The subject

`ReviewSubject.guess`: a plan waiting for approval (`ExitPlanMode`) first, reviewed from the
plan panel's own Review Plan button; else the folder's uncommitted changes (`GitStatus`,
untracked files included), which the reviewer reads itself with `git diff`; else the last
answer.

## The reviewer

- A tab right of the session, not shown, named "Review · <title>", linked both ways
  (`ProjectSession.review`, `.reviewOf`).
- Its first prompt is `ReviewBrief`: what to review, "do not edit any file", and the answer's
  shape (`Verdict:` then numbered findings with severity, `file:line` and a fix), with the
  conversation attached as `review-context.md` (the handover's formatter, capped at 60k).
- Read-only (`AgentSession.readsOnly`, `AgentStart.readsOnly`, kept in the host's meta):
  Codex `never` × `read-only` sandbox whatever its mode; Claude Code under Ask with
  `--disallowedTools=Edit,Write,MultiEdit,NotebookEdit`; Grok Build and Antigravity in their
  plan mode, put back in it if it leaves, its edit, delete and move requests refused unasked.
  Its starting mode is forced whatever was picked or adopted (`startingMode`), and Claude
  Code is passed `--permission-mode default` outright so no `defaultMode` in settings.json
  applies. No Bypass, no mode pill (a fixed "Read only" one), no ⇧Tab, no provider move.
- Read-only is kept per reviewer session id (`StoredReview`, its origin optional), so a
  reviewer whose origin closed or moved on stays read-only across a relaunch; the link moves
  with a tab replaced by a provider move or taken back from the host (`carryReview`).

## The answer

- `ReviewState` is read from the reviewer each time: running, needs you, ready
  (`ReviewResult`, the last turn's last text), failed.
- A card above the session's composer shows it. Ready: the verdict and the finding count,
  with Use, Open, Dismiss. Use fills the composer with a short prompt and the review attached
  as `review.md`, never sending it; for a plan still waiting, it fills the plan's feedback
  field instead. Use and Dismiss close the reviewer's tab (stopped first if at work), unless
  something was typed there.
- The link is kept between launches by session id (`StoredProject.reviews`), so a resumed
  reviewer is still read-only and its card comes back.

## Not in v1

A model picker for the reviewer; several reviewers at once; reviewing after every turn; the
reviewer in the agent map; a reviewer resumed from Ended after its link went is an ordinary
session.

## Live checks pending

Grok Build's and Antigravity's plan modes answering with plain text rather than a plan to
approve; Codex's read-only sandbox running `git diff`; Claude Code refusing the denied tools.
Codex's MCP tool calls are outside its sandbox: under `never` a writing MCP server configured
in Codex could still write (unverified).
