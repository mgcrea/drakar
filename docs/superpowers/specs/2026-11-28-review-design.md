# Review: a second opinion from another agent

Approved 2026-11-28. Move to Provider replaces a session with one at another agent; Review
starts a separate session beside it, at the agent picked, gives it the context, keeps it
read-only, and brings its answer back to the session that asked.

## The button

- A pill on the composer's toolbar after the model cluster (`composer.review`,
  `checkmark.seal`), a menu as the provider pill is (changed 2026-11-28): "Review with" lists
  every agent, the last picked ticked, each reviewing the guessed subject at its default
  model; submenus Review Work and Review Last Answer list them again; a toggle, Send Review
  Back Automatically (`drakar.reviewSendsBack`, on by default).
- The default reviewer is another agent than the session's: Codex for Claude Code, Claude
  Code for the others. The last pick is kept app-wide (`drakar.reviewerAgent`).
- Offered where Move to Provider is: this Mac's sessions, not a runner's, not one open in
  another app, not in broadcast mode, never on a reviewer. Refused while a request waits,
  before any conversation, while a review of it runs, and without a licence.
- While a turn runs the work can be reviewed as it stands: the brief tells the reviewer the
  turn has not ended, its changes may be incomplete and may move under it. Review Last
  Answer is refused (the answer is still being written); the guess takes the work, and
  refuses, said in the conversation, when nothing of the conversation's is uncommitted yet.

## The subject

`ReviewSubject.guess`: a plan waiting for approval (`ExitPlanMode`) first, reviewed from the
plan panel's own Review Plan button; else the conversation's uncommitted changes, which the
reviewer reads itself with `git diff`; else the last answer.

The work is scoped to the conversation (added 2026-11-28), since sessions sharing a folder
share its working tree. `SessionFootprint` reads the files it edited from its transcripts
(earlier parts and subagents included, failed or refused calls left out); `WorkScope.resolve`
keeps those still uncommitted (`GitStatus`, untracked included) and names the files the
window's other sessions edited, which the brief lists as not part of the review. The brief
lists the conversation's files, asks for `git diff -- <file>`, and attaches its edits as
diffs under "Changes made in this conversation" (half the conversation's cap), so that hunks
another session made in the same file can be told apart. A conversation with no edit seen
(shell-only changes) gets the whole tree, with a caveat; the guess picks the work then only
when some uncommitted file is not another session's. Review Work shows the file count.
Edits made by shell commands are not seen, and other sessions' histories count only once
read.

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
  Code is passed `--permission-mode` outright so no `defaultMode` in settings.json applies.
  No mode pill (a fixed "Read only" one), no ⇧Tab, no provider move.
- It asks no more than its origin (added 2026-11-28): a Claude Code reviewer always runs with
  Claude Code's sandbox (`ClaudeCommand.reviewerSettings`: `sandbox.enabled`,
  `autoAllowBashIfSandboxed`, `allowUnsandboxedCommands: false`, `filesystem.denyWrite` on
  the folder), so its Bash runs unasked and writes nothing there in any mode. From an origin
  in Bypass (`AgentSession.reviewerBypass`, `AgentStart.reviewerBypass`, stored with the
  review) it starts in Bypass, Settings still allowing it, and the pill reads "Read only ·
  Bypass". Grok Build and Antigravity from Bypass let read, search, fetch and think requests
  through; a command (`execute`) still asks, since nothing sandboxes it. Codex is unchanged:
  `never` × `read-only` asks nothing.
- Read-only is kept per reviewer session id (`StoredReview`, its origin optional), so a
  reviewer whose origin closed or moved on stays read-only across a relaunch; the link moves
  with a tab replaced by a provider move or taken back from the host (`carryReview`).
- A reviewer quit in its first turn has no saved target, so no row until the session host
  gives it back (fixed 2026-12-17): it is stored by its session id, and its link waits for the
  tab (`waitingReviews`, `linkWaitingReviews`). A round that settled while no app ran goes
  back once the window has its sessions again (`settleReviewsTakenBack`).

## The answer

- `ReviewState` is read from the reviewer each time: running, needs you, ready
  (`ReviewResult`, the last turn's last text), failed.
- Sent back by itself (added 2026-11-28, `reviewerTurnEnded`): when the reviewer's turn ends
  with a review, a plan it reviewed that still waits gets Keep Planning with the review as
  feedback; otherwise the origin is sent `ReviewResult.prompt` with `review.md` attached,
  (several reviewers: see below)
  queued behind a running turn. The reviewer's tab then closes, as Dismiss. An origin waiting
  on the person for something else, or one that cannot be sent to, keeps the card.
- A card above the session's composer shows it. Ready: the verdict and the finding count,
  with Use, Open, Dismiss. Use fills the composer with a short prompt and the review attached
  as `review.md`, never sending it; for a plan still waiting, it fills the plan's feedback
  field instead. Use and Dismiss close the reviewer's tab (stopped first if at work), unless
  something was typed there.
- The link is kept between launches by session id (`StoredProject.reviews`), so a resumed
  reviewer is still read-only and its card comes back.

## Several reviewers (added 2026-12-07)

- A session's `reviews: [ReviewLink]` are one round, all on one subject. With none still at
  work, a new review starts a round of its own: the last round's links go first, their tabs
  closed unless something was typed there. While one works, another agent joins on the
  round's subject (a guess takes it); the same agent again, or another subject, is refused.
- Review with All Agents, in the composer's menu and its submenus and in the plan panel's
  Review Plan menu, asks every agent installed (`InstalledAgents`, found as a launch finds
  it) but the session's own, built from one brief (`review(_:with: [AgentKind])`), without
  changing the remembered agent. It shows only with two or more such agents; an agent not
  installed is disabled in the menus.
- Sent back by itself only once the whole round has settled (`sendBackIfSettled`), checked
  on a reviewer's turn end, failed start, stop, End Session, tab closing, and a card's
  Cancel/Dismiss/Use. A process gone with no turn ended counts as failed. One message: one
  document each (`review-codex.md`…), the failed reviewers named; for a waiting plan, one
  Keep Planning with every review under its agent's name. A round with no review ready keeps
  its cards. A reviewer held for its round raises no unread mark nor Finished.
- One card per reviewer; over two or more, "N of M reviews done" and Use All. A plan's Use
  adds to its feedback field rather than replacing it.

## Ideas from other agents (added 2026-12-10)

Two subjects ask other agents for their own answer rather than for findings
(`ReviewSubject.asksForIdeas`), through the same rounds, cards and send-back:

- **Answer Last Question** (`.question`): the question the last turn ended asking the person
  (`ProjectSession.lastQuestion`, from `ClosingAsk`, whether or not the person dismissed the
  mark or has asks marked; an offer is no question). Refused when the last turn asked nothing.
  While a turn runs (since 2026-12-15) it is the question the turn before it ended on, whether
  the person replied or a background task started the turn; the brief says the conversation
  has gone on since. The guess mid-turn still takes the work. Between turns, the guess takes a question a bare "Yes" does not answer before the
  work, and a yes-or-no one after it, before the last answer.
- **Brainstorm the Draft** (`.brainstorm`): what the composer holds, its attachments going
  to each agent too, both leaving the composer as a sent prompt would. Needs no conversation
  (no `review-context.md` then), and is offered mid-turn and while a request waits.
- The brief quotes the question or idea, tells the agent it is not the person and must not
  answer for them, and asks for `Recommendation:` / `Why:` / `Alternatives:` / `Missed:`. The
  card shows the recommendation. The text is kept on the round (`ReviewLink.idea`, stored),
  so an agent joining is asked the same, and it goes back with the answers.
- The question is quoted as the agent wrote it: the closing paragraphs that ask it
  (`ClosingAsk.askingParagraphs`), not the row's shortened sentence.
- The round goes back to the session as ideas to weigh: say where the agents agree and
  differ, give its own recommendation, then wait for the person, not act on it. A brainstorm's
  message quotes what the person asked, which the session may never have seen.
- Ideas go back only between turns: while the session's turn runs they wait, and go back
  when it ends (`Project.turnEnded`). A question round remembers the closing message it
  answers (`ReviewLink.askID`); once the session moved past it (the person answered), the
  answers stay on their cards for Use. Asked for mid-turn after the person had replied, they
  go back when the turn ends, the question quoted, to say whether they change anything; a
  turn that ends on a question of its own keeps them on their cards.
- A PDF in a brainstorm's draft goes only to agents that read one; the others are told it
  was left out.
- The tab is named "Ideas · <title>".
- Not yet: a pending `AskUserQuestion` card (a request waits, so the round keeps its cards;
  showing each agent's pick on the card's options is the next step); lenses per agent.

## Not in v1

A model picker for the reviewer; reviewing after every turn; the
reviewer in the agent map; a reviewer resumed from Ended after its link went is an ordinary
session.

## Live checks pending

Grok Build's and Antigravity's plan modes answering with plain text rather than a plan to
approve; Codex's read-only sandbox running `git diff`; Claude Code refusing the denied tools;
Claude Code's sandbox refusing a Bash write in the folder unasked, and `git status` and
`git diff` working with the folder read-only; the review sent back starting the origin's turn.
MCP tool calls are outside both sandboxes: a writing MCP server could still write from a
Codex reviewer under `never`, or a Claude Code reviewer in Bypass (unverified).
