# Changelog

Notable changes to this repository. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and every published artifact follows
[semantic versioning](https://semver.org/spec/v2.0.0.html).

Releases are tagged `app-v<version>` the way the sibling repos are, `app-v1.31.0` being the newest.
The GitHub release notes, the Sparkle update dialog and the app's What's New pane are all rendered
from this file, which is the curated summary. `### Internal` sections are left out of all three.
Any edit here, `[Unreleased]` included, needs `make changelog` before the commit: it regenerates
`apps/apple/Drakar/Changelog.swift`, and CI's Changelog drift check fails on `main` without it.

## [1.31.0] - 2027-01-02

**Give each group of projects its own window.** Keep client work in one and your own apps in another, and see which group needs you. Teams can also lean on the plans you would otherwise leave unused before they reset.

### Added

- **Project groups.** Put related projects together, all your client work or all your App Store apps, and each group has a window of its own, with its projects as tabs. Right-click a project's tab, or a project on Home, and choose Move to Group. The toolbar then shows the group you are in, with how many sessions need you in the others, and ⌃⌘↑ and ⌃⌘↓ go from one to the next. A project always opens in its group's window, even when an agent opens it. Show Previous and Next Project stay within the group.
- **Use Spare Usage.** When one plan is about to reset with much of its usage unused while another runs short, teams can now lean on the first. Turn it on in the toolbar's usage popover or in Settings › Teams › Account Routing. Roles set to work in parallel then give a plan with plenty left up to two more workers than the others, and reviews go to another provider than the lead's first. The lead is told where there is usage to spend, and so is a session working alone on such a plan. The popover shows how much of each plan you are on pace to use by its reset. It is off until you turn it on, starts no worker on a plan down to its reserve, and never changes the account of your own sessions.

### Fixed

- **Projects reopen in the right window.** If the first project of a window had been deleted since you quit, its other tabs joined another window at the next launch. And with macOS set to always prefer tabs, separate windows came back as one. Each window now comes back with its own tabs.
- **Force quitting another app no longer leaves errors on idle sessions.** When you force quit an app, a test build an agent made for example, macOS can also stop the processes running your sessions. Idle sessions then showed "The session host no longer has this session's process". They now just show as stopped and pick up again with your next message, and a session that was working says so.

## [1.30.1] - 2026-12-29

**Closing a project's tab no longer quits Drakar.** Version 1.30.0 could stop when you closed one. Projects also no longer open twice after a restart, and a team's settings are easier to read and reorder.

### Changed

- **A team's form is easier to read.** In Settings › Teams each role has its own card saying what it does, with its agents as one list, the preferred one first. "Fallback" and "Parallel" are now "One at a time" and "In parallel", each explained where you choose it.

### Fixed

- **Closing a project's tab no longer quits Drakar.** In 1.30.0, the account and usage shown in the toolbar could keep a closed tab's window redrawing until macOS ended the app.
- **The Metal transcript follows the pointer.** The copy button beside a message never showed, and the pointer stayed an arrow over text and links.
- **A project no longer opens in two tabs after your Mac restarts.** macOS and Drakar could each bring your windows back, and the two tabs then kept separate lists of the project's sessions. A second window on the same project now closes itself, and an extra one left from before goes at the next launch.
- **A notification that didn't reach your iPhone is sent again.** One lost to a dropped connection, or to Apple's service being busy, was gone for good. Drakar now sends it again once it can, up to three more times when Apple can't take it, and only while the session still waits for you.
- **An idle compaction's note no longer hides what a session asked you.** When Drakar noted that a session was too small to compact, the question it had ended on left the Inbox.
- **Drakar for iPhone, with its own next update**, no longer sends a message twice when the connection drops before your Mac confirms it: Send again, and it goes once. The same holds for a new session, an answer and a note. A reply reaches only the question you were reading, and is refused if the session has moved on since. When your Mac doesn't confirm a reply from a notification, the phone says so rather than "Not sent".
- **A role's first agent can be reordered and removed** in Settings › Teams. Only the agents under it had the arrows and the remove button, so nothing could take its place.

## [1.30.0] - 2026-12-28

**Teams keep working when an agent runs out of usage.** Drakar carries the task on with another account or agent, and picks who works by the usage each has left. Typing also lags less with many projects open.

### Added

- **Workers that run out of usage carry on.** When a team's worker hits its usage limit, Drakar moves it to another of your Claude accounts, or hands its task to the role's next agent in the same tab. Half-finished edits go along, with a warning to check them first. The lead keeps waiting on the same worker and is told who took over. Turn it off per team with "Continue limited workers with another agent" in Settings › Teams.
- **A reserve for Codex, Antigravity and Grok Build.** Teams start no worker on an agent down to its last 10%, as with your Claude accounts. Change the share for each under Settings › Teams › Account Routing.
- **Teams on your iPhone, with Drakar for iPhone's next update.** See the team a session leads, who is on it and what they wrote. Answer a teammate's question, leave a note, switch teams, or start a session with one. When a phone that may not answer permission prompts starts the work, the lead's workers ask before they edit.

### Changed

- **Teams choose agents by the usage they have left.** The lead used to spread work evenly over every vendor, so one with a tight limit ran out first. Now it asks for a role, or a number of reviewers, and Drakar picks. An agent on pace to run out before its week resets works only when no other can.
- **One reviewer without usage no longer stops a review.** The others start, and the lead is told who was left out and why.
- **The composer's Remote Control button is hidden by default.** Turn it back on in Settings › Appearance. Typing `/remote-control` works either way, and the button shows while a session is connected, for its link and Turn Off. When Remote Control can't be turned on, typing the command now says why.

### Fixed

- **Typing lags less while agents work.** With many projects open, Drakar redrew all of its windows each time it saved something or an agent's numbers moved, on the same thread that handles typing. It now redraws only what shows the change.
- **Project tabs you are not looking at no longer slow the one you are.** Each hidden tab kept updating its sidebar and inspector as if they were on screen. They now pause two seconds after you leave a tab, and are up to date again when you come back.
- **Closing a lead closes its finished workers after a relaunch too.** Drakar had not read what they did yet, so their tabs stayed open. It now finds out first, and keeps any that failed, asked you something, or may have failed without a record of it.
- **The cache timer no longer wraps in a narrow composer.** With many buttons showing, it was squeezed until its minutes stacked one character per line. The team, effort, permission mode and model labels now shrink to their icons in turn instead, and their tooltips say what is picked.
- **A phone that may not answer permission prompts can't start a session that skips them.** Such a session started in your default mode, even Accept Edits. It now starts in Ask before edits, and so does an ended one with no mode of its own that a message from that phone resumes.
- **Ask before edits is what you get when you pick it.** A session set to Ask before its first prompt still followed the `defaultMode` in Claude Code's own settings, if there was one.
- **A message from your iPhone counts as yours.** Sent to a session that leads a team, it left out the team's instructions, so the session worked alone. A reply to a teammate's question also went to the lead instead of the teammate; answering it needs the iPhone app's next update.
- **A permission prompt on your iPhone names what it would act on.** For some tools it showed another argument, such as a new file's text instead of its path. A notification that can't show all of a command no longer offers Allow.
- **Drakar for iPhone, with its own next update**, shows a command to approve whole, and says so when one is too long to send. It keeps what you were writing when you leave a session, and stays where you read while the agent writes, with a button back to the end. A session open in both tabs no longer stops moving, pairing gives up after 30 seconds and can be cancelled, and Retry or a pull to refresh reconnects at once.

## [1.29.1] - 2026-12-27

**Less lag while agents wait on each other.** Drakar does much less work behind your typing and tab switches when a team is running. A session also keeps its team when you move it, fork it or reopen its tab.

### Fixed

- **Agents waiting for one another slow Drakar down less.** Each time an agent checked on the others, Drakar sorted all your sessions again, on the same thread that handles typing and switching tabs. It now keeps the sorted list until a session changes.
- **A session keeps its team when you move it, fork it or reopen its tab.** Moved to another provider, a lead goes on with its workers and their open questions. A fork leads the same team with workers of its own, and so does a session moved or forked into another project. A tab reopened in its window takes its place in the team again, a read-only worker staying read-only.
- **One setting Drakar can't read no longer loses all your teams.** After going back to an older version, an agent or option it does not know now costs that one setting instead of the whole list.
- **A team role moves on when a model is gone.** If an agent no longer offers the model a role names, its next choice starts instead, or the lead is told which others there are.
- **A reviewer that crashes or is closed is no longer shown as awaiting its reply.** The review round says it stopped.

## [1.29.0] - 2026-12-26

**Agent teams stop waiting in silence.** A lead now learns when one of its workers is stuck, and a worker's question reaches you when its lead can't answer it. Conversations drawn with Metal also look and behave more like the standard view.

### Changed

- **A team's lead learns that a worker is stuck.** When a worker stops on a permission prompt or a question for you, the lead waiting for it is told which one and what it waits for, instead of waiting without a word.
- **A worker's question reaches you when its lead can't answer.** If a worker is waiting on an answer and the lead's turn is over, the lead's session is marked as needing you and Drakar notifies you, as for a session's own question.

### Fixed

- **Switching teams no longer cuts off workers already running.** They stay in the lead's team inbox, with their open questions, after you pick another team or Solo.
- **The pointer turns into a hand over the link, not over another line.** In a reply of several lines drawn with Metal, the hand showed over the wrong line. It also follows the text once a scroll ends.
- **Replies drawn with Metal match the standard view.** Links take your accent colour, a one-line reply keeps its height, and Arabic and Hebrew sit where they do in the standard view, so nothing jumps when a search switches between the two.

## [1.28.0] - 2026-12-23

**Long conversations scroll with far less work.** Metal now draws the transcript, and your tool calls, code and images look and work as before. Agent teams also carry on where they were after Drakar restarts.

### Added

- **Dismiss a team's question.** In the lead's team inbox, a question or blocker you do not want to answer can be dismissed, and the agents waiting on it are told not to wait.
- **The session's footer says Metal while Metal draws the conversation.** The mark goes while the standard view is shown: during a search, with VoiceOver or Switch Control, or in a session moved from another agent.

### Changed

- **Metal now draws the transcript.** Scrolling a long session takes a little over half the work it did. Plain replies are drawn with Metal; tool calls, thinking, code, quotes, tables and images look and work as before. A search, VoiceOver, Switch Control and sessions moved from another agent keep the standard view. To go back, turn off Draw the transcript with Metal in Settings › Appearance. It replaces the experimental renderer of 1.27.0 and its Hybrid and Metal viewport choices, and is on even if you had turned that one off.
- **Cards you opened stay open**, and a half-written answer to a question stays written, when you search or scroll far away in a conversation.

### Fixed

- **An agent team survives a restart of Drakar.** Leads and workers still at work keep their links, their roles, their review round and the questions still open between them. Before, an agent calling with the ID it had been given was refused after a restart. Teams already at work when you install this update are not covered: only those this version has saved.
- **Grok Build's plan usage shows again with Grok 2**, which had dropped the request Drakar read it from.
- **Team notes reach the agent that needs them.** Your answer to a worker's question is passed to its lead too, a question whose author has gone is closed instead of waiting forever, and an agent that writes to a teammate no longer at work is told so.
- **A lead's choice of an agent known to be out of usage is refused at once**, naming the team's other choices, instead of starting a worker that fails.
- **Reviewers in a parallel review work alone.** Other workers can no longer write to them, nor they see one another.

## [1.27.0] - 2026-12-22

**Your drafts and queued messages stay safe.** What you typed or attached comes back after a quit or a crash, and messages still waiting when Claude Code stops return to the composer. Agent lists put those at work first and fold away the ended ones.

### Added

- **An experimental transcript renderer**, drawn with Metal, to try in Settings › Appearance. Hybrid caches the history and draws live replies with Metal; Metal viewport draws every visible message with it. Search, tool calls and VoiceOver keep the standard view. Off until you turn it on.

### Changed

- **The iPhone's session list folds reviewers and team workers under the session they work for.** A team round or a parallel review no longer fills the list with a row per worker: the lead's row says "3 child sessions · 1 active", and a tap shows them, a step in. A child waiting for an answer stays in the list on its own, and its questions still reach the Inbox. `drakar_list_sessions` names each one's parent too (`parentID`, `role`). It needs both the Mac and the phone updated; an older Mac's list stays flat.
- **Agents at work come first, and ended ones fold away.** A lead that had closed 250 workers still counted and listed every one. The tab's badge and the sidebar now count only the sessions still open, and the agent map and the Child Sessions popover list those waiting for you first, then those at work, with the ended ones folded at the bottom. Finished subagents fold there too once there are more than five.

### Fixed

- **Soonest reset picks the account whose week runs out first again, at that account's own pace.** Drakar assumed every plan spends at the same rate, so a few sessions on a large plan seemed to fill the rest of its week, and workers went to an account that resets days later. Each account's pace is now learned from its own usage. A model's own weekly limit, such as Fable's, counts too: a Fable session no longer goes to an account whose Fable allowance is nearly gone, and `drakar_list_accounts` shows these limits under `models`.
- **A Codex session leading a team no longer reports Drakar as unavailable when it reaches it through Bastion.** Leads and workers are now told how to find Drakar's tools behind a gateway, and to quote the error when a call really fails.
- **Unsent text and attachments survive a quit or a crash.** What you typed or attached in a session's composer, a new session's included, comes back when the project opens again. Drafts stay on this Mac, in Drakar's Application Support folder, and go once sent or emptied.
- **Queued messages are no longer lost when Claude Code stops.** Messages still waiting behind a turn when its process ends go back to the composer, attachments included.
- **Stop ends the turn, not the background agents.** They run on and report when done; each still has its own Stop.
- **New models show up once an agent's CLI is updated.** The model menus kept the list read when Drakar started, so a model that came with a Claude Code, Codex, Antigravity or Grok update stayed missing until the next launch.
- **A restored tab resumes on the model it ran.** A Fable session brought back when Drakar opened could continue on Claude Code's default model instead.
- **A reviewer's report no longer reads as a question to you.** Code quoted in its findings could mark the reviewer as waiting for an answer and stop its lead from closing it. When a lead may not close a worker, it is now told why.
- **Less work on each redraw with several projects open**, or with a lead that has many child sessions.
- **The context gauge knows which models have a 1M window.** For a session not running, Opus 4.7 and later, Sonnet 5, Haiku 5.5 and Fable were measured against 200K, so the gauge read up to five times too full.

## [1.26.0] - 2026-12-20

**Talk to your agents.** Hold ⌥⇧Space and speak: your words appear in the composer as you say them, and fill a question card or deny a permission prompt too. Turn it on in Settings › Voice.

### Added

- **Voice dictation.** Hold ⌥⇧Space (changeable in Settings › Voice) and speak into the session in front of you. The words are written into your draft as you speak, at the cursor, and Esc puts the draft back as it was. Dictation never sends anything on its own: it fills a question card's answer, and a permission prompt hears only "deny". It runs on your Mac, with Apple's dictation, or with Parakeet, a more accurate model Settings › Voice downloads once (483 MB) and shares with Cadence. Names from your project, such as its files and commands, help it hear what you mean. Off until you turn it on.
- **Fork a Codex session from one of your prompts**, as Claude sessions already could.
- **Fork from a prompt while a turn runs**, from any prompt the turn has finished with, including in a turn woken by a background task or one that was already running when you opened the session.
- **A default team.** Settings › Teams › Lead with this team by default gives every new session you start on this Mac its team. Sessions an agent starts and skill batches lead none.
- **Codex tabs say Codex compacts on its own near the end of its window**, in the context popover, the inspector and the gauge's tooltip, so a tab at 90 % no longer looks stuck.

### Fixed

- **A review still running when Drakar quits or updates comes back to its session.** The reviewer's tab came back without its link, so its findings never returned on their own, and a review by several agents went back with that one missing. A review that finishes while Drakar is closed now goes back when you reopen it.
- **A session keeps its team when its window comes back.** Closing and reopening a project, or relaunching Drakar, brought sessions still running in the background back Solo.
- **A team's worker stays with its lead after an hour idle.** Drakar's own compaction of an idle worker detached it, so it came back as a tab of its own and stayed open when its lead closed.
- **A delegated worker no longer flashes in the tab strip** before it is grouped under its lead.
- **Use for All Projects applies the agent you pick too.** Picking Codex, Grok or Antigravity in the toolbar with it ticked changed only the current project.
- **Fable stays in the model lists** after a session is resumed: the Teams picker, Settings and the model pill lost it.
- **An agent waiting on Drakar gets its answer on time.** A team lead's short waits for its workers could take up to 15 minutes to come back; a wait now answers at most 5 seconds past its limit.
- **Drakar for iPhone, with its own next update**, follows your Mac's look: an Appearance setting, the Mac's dark greys, and a composer and transcript drawn as on the Mac, with larger touch areas for Send and Stop.

## [1.25.2] - 2026-12-17

**Your iPhone keeps up with your Mac.** The phone follows every session in full, even one whose tab is hidden on the Mac, stops showing Working… once a turn ends, and gets its connection back on its own after a drop.

### Fixed

- **Drakar for iPhone sees every session in full.** A session whose tab was not on screen on the Mac reached the phone cut short, or empty, and stopped moving there. The phone now gets its whole transcript and follows it live.
- **The phone's Working… and Stop clear when a turn ends**, even a turn that ended without new output.
- **The phone link recovers on its own.** A phone connection that fails starts again instead of going silent, and your Mac notices within seconds that its connection to Drakar's relay has died, after a wake or a network change, rather than minutes later.
- **Drakar's relay no longer leaves the phone on "Connecting to your Mac…"** after a network change. The relay is fixed on Drakar's side, whichever version you run.
- **Changes stay where they belong on the phone.** An update to an older message no longer shows up again at the bottom of the phone's transcript.
- On the phone, a shortened text ends in "…", and a command waiting for your approval shows up to 500 characters instead of 200.
- **Drakar for iPhone, with its own next update**, notices a dead connection and a stalled first handshake sooner, opens a new session from its notification, keeps the earlier messages you loaded when it reconnects, counts App Lock's grace period across sleep, and clears its badge when you unpair it.
- **Team calls hold up when your Mac is busy.** A lead's or worker's call to Drakar no longer fails because the app was busy for a moment, a delegation call starts its worker only once, and a lead waits for its workers in 50-second turns, so its own client's timeout does not end the wait.
- With several project windows open, Drakar reads each project's sessions once per refresh instead of once per window.

## [1.25.1] - 2026-12-17

**Teams settings fit their window again.** With a role set to Parallel, the team's form ran past both edges of the Settings window and hid most of its controls.

### Fixed

- **Settings › Teams stays inside the window** when a role is set to Parallel. The form was wider than the window, which cut off role names, agents and the Off, Auto or Always menus.

## [1.25.0] - 2026-12-17

**Put several agents on one job.** A team's lead can now run up to six workers of a role at once, and choose which of your agents gets each task. Home is now a page of the project window, so the sidebar and toolbar stay put.

### Added

- **Parallel workers for every role.** In Settings › Teams, each role is either Fallback, one worker at a time trying your agents in order, or Parallel, where the lead runs several at once and picks an agent for each from the ones you list. Max workers sets how many, from 1 to 6, within the team's own limit. A team that preferred a review panel now has Review on Parallel.
- **Keys to change agent.** ⌃⌘1 to ⌃⌘4 move the selected session to Claude Code, Codex, Antigravity or Grok, also in the Session menu under Move to Provider.

### Changed

- **Home keeps the window around it.** The sidebar, the toolbar and the inspector stay where they are when you open a project tab, choose a project or close one; only the page changes. On Home, the sidebar lists the live sessions of every project, the ones that need you first, and Next Session Needing You works from there too.
- A new project tab opens with the same columns as the tab you came from, as wide as you left them.
- **The sidebar panes' keys are now ⌥⌘1 to ⌥⌘5**, instead of ⌃⌘1 to ⌃⌘5, which now change agent.
- **A team's roles are Off, Auto or Always**, instead of Disabled, Optional and Preferred. Always is firmer than Preferred was: the lead is told to delegate whenever the role applies, even if it could do the work itself.
- The lead can ask for a specific reviewer only when Review is on Parallel. On Fallback, it gets the first one with usage left.

### Fixed

- Drakar no longer quits unexpectedly when you confirm closing a tab that has an unsent message or is still working.
- **A session keeps its team when Drakar reopens it.** Restored tabs used to go back to Solo.

## [1.24.0] - 2026-12-16

**Ask several reviewers at once.** The lead can send the same work to one reviewer or a panel of them in parallel, and the team inbox keeps their findings side by side after the reviewers' tabs close.

### Added

- **Review panels.** The lead can ask one reviewer or several in parallel to check the same work. Add alternates under Review in Teams and turn on Prefer a review panel. Open the team inbox to compare findings, read the original replies and see the lead’s conclusions, even after the reviewer tabs close.
- **MCP diagnostics.** `drakar_capabilities` lists the tools Drakar offers, the permission switches and the supported protocol versions.

### Fixed

- Drakar now recognizes team calls wrapped by Antigravity and Grok Build, including those sent through Bastion.

## [1.23.0] - 2026-12-15

**A team can talk to itself.** The lead and its workers leave each other notes, questions and blockers, and you can read and answer them from an inbox beside the team picker. Workers are named by role and sit under the session that leads them.

### Added

- **Team inbox.** The lead and its workers can see who is on the team, ask each other questions, report a blocker and share what they found, and the lead can tell every worker at once. An inbox button beside the team picker shows the pending questions and blockers, who is on the team and the recent exchanges, workers' notes to each other included. Answer a question there, send a note to one worker or to all, or jump to a member's tab. A note wakes an agent waiting on its inbox, but never starts a turn.
- **Workers are named by role**: Reviewer #1, Implementer #2, Tester #1, and so on, numbered per lead.
- **A worker's card shows how it is doing.** In the lead's transcript, the card of the call that started a worker shows that worker's live status, and opens its tab.
- **Subagents show their agent.** In the sidebar, the agents and child sessions under a session show which agent runs each, and so does the list behind a tab's badge.

### Changed

- **Workers sit under their lead.** A worker the lead delegated to, implementation workers included, is grouped behind the badge on the lead's tab, as reviewers already were; Pin Child Tab keeps one in the strip. A tab whose session runs its own subagents has a second badge, which opens its agent map.
- **Waiting for workers no longer misses one that already finished.** An agent waiting on its workers is told at once about those that ended before it started waiting.

### Fixed

- **Closing a lead's tab closes its finished workers too.** Sessions the lead started, through a team or on their own, close with it once their work succeeded and nothing waits on them, unless Close workers is set to Manually or you wrote to one yourself. Reopen Closed Tab brings the lead back first.
- **The composer's team picker shrinks to its icon** when the row is too narrow, instead of pushing the context usage onto a second line.

### Internal

- Usage windows and billing for Claude Code, Codex, Antigravity and Grok Build are read through AgentKit 0.1.0, vendored under `apps/apple/Packages/AgentKit`.

## [1.22.0] - 2026-12-15

**Search every prompt you ever sent.** Sessions an agent starts sit under it, a queued message can be edited, a reply can be quoted, Codex and Antigravity sessions fork, and a team's workers move to another agent when one runs out of usage.

### Added

- **Search finds old prompts.** The Sessions pane's search now also reads every prompt you sent in this project's sessions, ended ones included, and lists the sessions that hold a match; a small spinner shows while older prompts are still being read.
- **Edit a queued message.** A Claude Code message waiting for the turn to end has an Edit button beside Send Now and Cancel: it goes back to the composer with its attachments, ahead of what you were typing. Sent again, it joins the end of the queue.
- **Quote in Reply.** Select text in a reply, right-click, Quote in Reply: it lands in the composer as a quote, under the line you were on, with the caret ready for your answer.
- **Previous Prompt and Next Prompt**, ⇧⌥⌘↑ and ⇧⌥⌘↓, jump through the transcript from one of your prompts to the next.
- **Export a session as Markdown.** The session menu has Copy Session as Markdown and Export Session…, its earlier parts included.
- **Archive ended sessions automatically.** Settings › General can archive ended sessions after 24 hours, 3 days, a week or 30 days without activity. Archived sessions stay searchable and can be resumed.
- **Star a session** from its right-click menu to keep it at the top of the sidebar, in the order you chose. Stars come back with the window.
- **Team workers have alternates.** In Settings › Teams, Add Alternate under a role gives it other agents and models to try, in the order the arrows set. Before starting a worker, Drakar skips the choices whose usage is full, and tells the lead why when none is left. A research or review worker that hits its limit mid-turn is retried once on the next choice.
- **Workers close themselves.** Settings › Teams › Close workers: after the lead reviews a worker's work (the default), when the lead's turn ends, or manually. Workers that failed, hit a limit or asked a question stay open.
- **Fork Codex and Antigravity sessions.** The composer's Fork, and Fork conversation from here or Fork entire session on a prompt, now work for Codex and Antigravity sessions too. Grok Build cannot fork yet.
- **Codex speed.** For a Codex model that offers faster tiers, a pill in the composer picks the speed of the next turn.
- **Two more team roles: fact research and testing.** Fact research checks outside facts and cites its sources; testing reproduces issues and writes and runs tests, editing only test files. Each role in Settings › Teams is now Disabled, Optional or Preferred, and the new two start disabled.
- **The lead knows its team.** When you pick, swap or edit a team, or go back to Solo, the lead is told with your next prompt, and Drakar's MCP server lists each worker's role and model.

### Changed

- **Sessions another session started are grouped.** In the sidebar, a session's agents and child sessions sit under it, behind a disclosure saying how many there are and how many are working. In the tab bar, its read-only children (reviewers, research) sit behind a badge on its tab, which lists them with a preview; Pin Child Tab keeps one in the strip.
- **Settings' panes are grouped** under Sessions and Connections headings.
- **Prompts sent by another agent are marked.** A message a session received through Drakar's MCP server shows "Agent via MCP" with the sending session's name, which a click opens, so it is not mistaken for one you wrote.

### Fixed

- **Sort Project Tabs by Name moves the tabs too.** It reordered the windows and left the tab bar as it was, so clicking a project's tab showed another project's sessions, and adding a tab afterwards could crash Drakar.
- **A composer shortcut no longer types its key too**, once it has run.
- **Typing a team's name no longer lags.** Each letter used to redraw every open project window.
- **VoiceOver names the agent** of a session tab and, on iPhone, of a session row.
- **Drakar for iPhone**: a question's answer scrolls above the keyboard, answers that need the Mac are disabled while it is offline (plans, forms and drafts are kept), and pairing another Mac clears what the previous one showed.

## [1.21.0] - 2026-12-15

**A session can lead a team.** Choose which agents research, implement and review, and the session you prompt hands them work. HTML files open as pages, offline, and a login that ran out is signed in again from its card.

### Added

- **Teams.** In Settings › Teams, choose an agent and a model for research, implementation and review, and how many may work at once. Pick the team in the composer, where it says Solo, and that session leads: it decides what to hand over, and each worker opens in a tab beside it. Research and review only read; implementation edits the same folder. The lead needs Drakar's MCP server, with Allow writes on.
- **Claude Code sessions agents start can choose their account.** In Settings › Teams › Account Routing, turn on the accounts to share and a reserve to keep on each. Drakar can then pick one by what is left of its five-hour and weekly limits, for sessions started through its MCP server, for reviews, or both. An agent can also list those accounts and name one. The sessions you start yourself keep their usual account.
- **Codex's own subagents show as agents.** An agent Codex starts has its card, with its task, its steps and its report, and is listed in the agents pill and the agent map. Its text and its turns used to be mixed into the session's own.
- **HTML files open as a web page.** An `.html` file in the editor shows as its page, with its scripts, styles and pictures from the project, and the edits you have not saved yet. The switch at the right of the editor's tabs, or ⇧⌘V, shows the source. In a project, it loads again when an agent changes the file or a file it uses. A link to another page or text file of the project opens it in a tab, and a web link opens in your browser. Right-click › Inspect Element opens Safari's Web Inspector. The preview loads nothing from the network: what the page tries to fetch is refused and counted in a bar over it.
- **Sign in again from Drakar.** When Claude Code's login runs out ("this login reached its time limit"), its card offers Sign In…, which runs `claude auth login` for that session's account in the window's terminal. Once you are signed in, Retry resumes the session in a new process and sends the refused prompt again, or what the composer holds. The account popover warns a week before a login ends, and every Claude account there has Sign In Again… on its right-click menu.
- **Help › Check for Updates….** The menu checks for a new Drakar at once, as Settings › Updates › Check Now does.

### Changed

- **Answer Last Question works while a turn runs.** Review › Answer Last Question can now be picked mid-turn, even after you have replied: the other agents answer the question the session asked before that turn. Their answers go back once the turn ends.
- **The sidebar marks sessions another session started.** An open session started or used as a reviewer by another has the same arrow there as on its tab, with the other session's name.

### Fixed

- **A session Codex starts through Bastion is linked to it**: its tab names the session that started it, and that session's agents pill lists it.
- **"Drop to attach" no longer stays over a session** once the drag is over.
- **Asking the same agent for a review again works after its tab was closed.** With Send Review Back Automatically off, it was refused as already reviewing.
- **A question followed by a code block reaches the reviewers whole.** A blank line inside the code used to leave the question out of what they were asked.
- **Switching accounts twice in a row no longer moves a session's files twice.**
- **A file that comes back on disk as you saved it loses its deleted or conflict mark** in the editor.
- **`drakar_open_file` finds the passage an agent names exactly**, its indentation and line breaks included.
- **Long sessions and reviews cost less.** A transcript that grows is no longer read whole for its title at each write, and a reviewer at work no longer redraws the session it reviews.

## [1.20.0] - 2026-12-13

**Sessions get real titles, and every agent's usage limit shows.** Claude Code names a session from what you asked, a message held from another session asks you, and Codex and Antigravity limits show their card.

### Added

- **Claude Code sessions get a title.** After your first prompt, Drakar asks Claude Code for a short title, as the VS Code extension does, and shows it in the tab, the sidebar and Home; Claude Code's own resume list shows it too. A name you give with Rename still wins. Turn it off in Settings › Agents › Claude Code › Title sessions.
- **Codex sessions can be titled on this Mac.** The Codex session title model has a new choice, On this Mac: Apple Intelligence writes the title, with no Codex request.
- **Messages held from other sessions ask you.** When one session sends another a message and only one of them bypasses permission prompts, Claude Code holds the message back. Drakar now shows it as a card above the composer, with its sender, the reason and a preview: Deny, Deliver, or Always Deliver in This Session, which a strip lets you turn off again. Before, the message was dropped unseen after five minutes.
- **Codex and Antigravity usage limits show their card.** A Codex turn refused for its usage limit, or Antigravity's "Individual quota reached" warning, now shows the usage-limit card with its reset, marks the session Limited, and offers Continue When It Resets, as Claude Code's limits do.

### Changed

- **The floating cards and the find bar are on glass**, as the rest of macOS's floating controls are.

### Fixed

- **Project windows come back after a quit or a crash.** Every project window is saved at quit, a quit while windows are still reopening keeps the ones not open yet, and a window shows only its own project's sessions after a crash, never another's.
- **Grok Build background tasks hold the session.** A turn that left a monitor or a background command running no longer reads as done, so a shortcut's close-after-turn waits for it instead of closing the tab and killing it, and the turn Grok starts by itself to read a finished task's report is shown as one.
- **The context gauge of a Codex or Antigravity session uses its own window**, the one the agent reports, rather than Claude Code's 200k.
- **Clicking beside a rendered Markdown file's text gives the file the keys**, which the composer used to keep, so ⌘F and scrolling keys reach the file.
- **Committing no longer risks a crash in the Changes and Branches panes**, which keep one list under their status messages.
- **A working session's transcript costs less.** Its spinner and streaming code blocks take a fraction of the CPU they did.

## [1.19.0] - 2026-12-11

**Markdown files open rendered.** A `.md` file in the editor reads like a reply in the transcript, with a switch to its source, and an agent can open a file for you with the lines it means selected.

### Added

- **Agents can show you a file.** A new MCP tool, `drakar_open_file`, opens a file in the editor of the window whose folder holds it, with the lines or the passage the agent names selected: the code a finding is about, or the plan it just wrote. The window comes to the front without taking the keyboard from the app you are in. It needs Allow writes, and changes nothing on disk.
- **Markdown files open rendered.** A `.md` file in the editor shows as the transcript shows a reply: headings, tables, code, its YAML front matter as a block, and its images, a thumbnail for a file beside it and a link for one on the web, which Drakar does not fetch. The switch at the right of the editor's tabs, or ⇧⌘V, shows the source; each tab keeps its own choice. Its links open files in the editor and jump to its headings, ⌘F searches it, and it follows the file as an agent changes it. Opening it at a line, or a change on disk that clashes with your edits, shows the source.

### Fixed

- **An agent starting a Codex, Antigravity or Grok Build session gets the model it names.** `drakar_start_session` now matches the model against the agent's own list: part of one model's name picks that model, and a name that matches none, or several, is refused with the list before anything starts. Codex used to take an unknown name as is and fail the first turn with a misleading ChatGPT-account error. Claude Code models are passed on as given.

## [1.18.0] - 2026-12-11

**Several shells in the terminal pane.** Open more than one terminal in a project's folder, each in its own tab, and copy a project's path from its tab.

### Added

- **Tabs in the terminal pane.** The + in the terminal pane's header, or ⌘T while a shell has the keys, opens another shell in the project's folder, in a tab of its own, named after the shell ("zsh 2"). ⌘W in a shell, or the tab's ×, closes it; closing the last one hides the pane. Outside the terminal, ⌘T and ⌘W still start a session and close a tab.
- **Copy Path and Show in Finder on a project's tab.** Right-click a project window's tab for its folder's path, or to show the folder in Finder, above the tab's own items. A runner project's path can be copied only.

## [1.17.0] - 2026-12-10

**Ask other agents what they would answer.** Send your session's last question, or your draft, to the other agents, and get their advice back. Switch a session's Claude account from its footer, or when it hits its limit.

### Added

- **Ask other agents what they would answer.** When a session ends its turn asking you something, Review › Answer Last Question sends the question to another agent, or to all of them at once, with the conversation for context. Review › Brainstorm the Draft does the same with whatever you typed in the composer, attachments included, even in a session that hasn't started yet. Each agent reads the code and gives its recommendation and the alternatives it weighed, without editing anything. Their answers go back to your session, which says where they agree and where they differ, gives its own recommendation and waits for you.
- **Reconnect an MCP server from the composer.** Type `/mcp reconnect ` and the menu lists the session's MCP servers with their status, failed ones first, narrowed as you type. Return reconnects the highlighted one, at once even while a turn runs, and the transcript says whether it came back. With two or more failed, the first row reconnects them all. Claude Code refuses `/mcp reconnect` outside a terminal, so Drakar does it, as Inspector › Connectors does; `/mcp` alone still goes to Claude Code, which answers with a count of its servers.
- **Switch a session's account from its footer.** Click the account name under the composer, such as "Personal (Max 20x)", for a menu of your Claude accounts. Picking one moves a started session there, as its tab's Move to does; a tab not started yet starts under it, and so do the window's next sessions.
- **Go on under another account when one hits its limit.** With more than one Claude account, the usage-limit card offers Continue on <account> beside Continue When It Resets, or a menu of them when there are several. It moves the session there and sends what the composer holds, or "continue". An account at its own limit is greyed.
- **Skills complete anywhere in a prompt.** Type `/` at the start of a word further into a prompt, or back at the start of one already written, and the menu lists the session's skills, narrowed as you type. Tab or Return writes the name in and keeps the rest of the prompt. Further in, Claude Code's model runs the skill with its Skill tool, and Codex is sent the skill as it is for one at the start; Claude Code's own commands, such as `/compact`, still only run from the start, so the menu leaves them out there. Claude Code and Codex sessions only.
- **Pick a search result on Home with the keys.** While Home's search field has the keys, the first result is highlighted. ↓ or Tab moves the highlight down through the projects, recent folders and sessions, ↑ or ⇧Tab moves it back, and Return opens it. Return used to open the first project only, with nothing showing which.

### Changed

- **Long sessions come back faster.** Reading a session's lines is about 17 times quicker, so a long conversation reopened after a relaunch, a transcript loaded from disk, and the sidebar's scans of your sessions all take less time. A 50,000-line session the session host kept is replayed in 0.8 s instead of 1.8 s, without the app pausing while it does.

### Internal

- `make bench` builds again: the driven-home tests were compiled in Release, where what they test is not. `aLongLogReplaysQuickly` prints a `BENCH replay` line.
- A streaming reply's Markdown restyles only the blocks that changed: 85 µs an update instead of about 1 ms on a 5 KB reply, measured by `MarkdownTextTests/streamingUpdateCost` (`BENCH markdown`).
- What the transcript works out from every row on each update it draws costs 0.6–0.8 ms instead of 3.3 ms on a 5,000-row session (`TranscriptTimelineTests/bodyDerivationCost`, `BENCH body`).
- The composer's Review button no longer draws again on every token of a streaming reply: it counted the conversation's edited files from the whole transcript each time, and now keeps the count until an edit lands. The session view no longer looks for the first prompt in the transcript on every token to decide how Fork works mid-turn.
- A Markdown reply is no longer laid out from scratch several times on each update while it streams: SwiftUI's questions about its size at no width and at zero are answered from layouts of their own (`LinkText.measureSize` went from about a third of the main thread to 0.5% in the streaming bench).

## [1.16.0] - 2026-12-07

**Your iPhone is told when a session needs you.** A permission, a question, a plan, or the end of a turn you sent from the phone notifies it. Allow, Deny and Reply work from the notification. Review work while a turn runs, or drop files to start a session.

### Added

- **Drakar for iPhone notifies you.** When a session asks for a permission, asks a question, wants a plan approved or ends a turn you sent from the phone, your iPhone is notified, by default once you have been away from your Mac for 2 minutes or locked its screen. Allow, Deny and Reply work from the notification, after Face ID, without opening the app; tapping it opens the session, or the Inbox once that session is gone. Nothing shows while the app is in front, and a notification leaves once its item does. What notifies is set in Settings › iPhone › Notifications: when you're away, always or never, the delay, and whether a session's offers count. Each phone's row says how its last notification went. Notifications go from Drakar's relay to Apple with a placeholder, and your phone decrypts the real text.
- **Review the work while its turn runs.** Review Work can start before the turn ends, and so can the guess when the conversation already has uncommitted files. The reviewer is told the turn has not ended, so unfinished work is read as unfinished. Review Last Answer stays refused until the turn ends. With nothing of the conversation uncommitted yet, the guess says so instead of reviewing an older answer.
- **⌥-click Review starts it.** ⌥-click on the composer's Review icon reviews with the ticked reviewer, skipping the menu.
- **Drop files to start a session.** Files dropped on the Sessions header, or on the empty room past the last tab, open a new session with them attached. The drop says "Drop for a new session" where there is room, and ⌥ held at the drop starts the other agent. A tab dragged past the last one still moves there.
- **Keys for the sidebar and its panes.** ⌘B hides or shows the sidebar, as in VS Code, beside the Mac's ⌃⌘S. ⌃⇧G folds Changes away or brings it back, as ⇧⌘E already did Files, and ⌃⌘1 to ⌃⌘5 do the same for Sessions, Branches, Changes, History and Files, from the top (View › Sidebar Panes). A pane brought back in a hidden sidebar shows the sidebar too. ⌥⌘B shows or hides the inspector, beside ⌥⌘0.

### Fixed

- **A subagent's tab opened from its card takes ⌘W.** Opening a subagent from its card gives that tab the keys, so ⌘W closes it. It used to leave the keys in the session, where ⌘W closed the session's own tab.
- **A moved session still tells the agent where it came from.** After Move to Project or Fork into Project, the note naming the folder it came from is kept until a prompt actually goes out with it. A start that failed, a session stopped before its first prompt, or a pending fork restored after a relaunch used to lose it.
- **A shortcut can't take a menu's keys.** Settings › Shortcuts refuses keys a menu item already has, ⌘B say, with "Already used by". It used to save them, and the shortcut never ran.
- **No leftover mode, model or effort once a session's process is gone.** When the session host was lost, a reattach failed or another window took a session over, its pills, the inspector and `drakar_get_session` kept showing what the gone process had applied.
- **An agent can reach an older ended session by its id.** Drakar's MCP tools find a session by its full id even past the 100 most recently ended, so `drakar_send_message` can resume it. A prefix still only names sessions a listing shows.

## [1.15.0] - 2026-12-06

**Carry a session into another project.** Move a Claude Code session to another folder's window, or fork it there, and it carries on where it was. Shortcuts can run with another agent and work during a turn, and a subagent's card names its model.

### Added

- **Move to Project and Fork into Project.** Right-click a session's row or tab to move a Claude Code session to another project's folder, or to fork it there and leave the original as it is. Its conversation, its picks of mode, model and effort, and its draft come along, it opens in that folder's window, and your next prompt tells the agent the folder it came from.
- **A shortcut can run with another agent.** Set Run with on a composer shortcut, Grok for `/commit-task` say. In a new tab it switches the tab to that agent and runs there. In a session that has already started it runs in the session as before, and with ⌥ held (on the button or its keys), or when the session lacks that skill, it opens a tab of that agent beside the session, hands it the conversation so far, and runs there, leaving the session as it was.
- **Archive old ended sessions from the header.** Hover Ended's header for an archive menu: sessions older than 24 hours, older than a week, or all of them, each with its count. It was only in the header's context menu, all or nothing.
- **A subagent's card names its model.** The card shows the model the subagent runs on and the effort its call set, Opus 5.5 · high say, while it runs, not only once it has ended.

### Changed

- **Shortcuts work during a turn.** A shortcut pressed while the agent is working is queued behind the turn, as a prompt typed then is, instead of being greyed out. One bound to another agent still waits for the turn to end before it hands the conversation over.
- **An idle session too small to compact says so.** When its cache is about to expire, a session under the size Drakar compacts from now shows a note saying so, with its size, instead of nothing, which looked like a timer that missed.

### Fixed

- **A started session kept in the background reads Background, not Ended.** A Grok Build or Antigravity session another session started, whose tab was closed mid-turn, shows as Background or Waiting in its parent's agents pill, opens from the agent map, and End Session there ends it.
- **Drakar's MCP tools say where a session runs.** A session running in another folder than its project's, a worktree say, lists that folder, and filtering by folder finds it by either.

## [1.14.0] - 2026-12-05

**See which session started which.** A session another session starts, a reviewer or one started through Drakar's MCP tools, opens as a tab beside the session that started it and is marked as such. Drakar also stays light with many agents writing at once.

### Added

- **A started tab says who started it.** A reviewer, and a session started through `drakar_start_session`, show a mark on their tab, “Review of …” or “Started by …” in its tooltip, and Show Parent Session in its menu. The link survives closing and reopening the tab, and moving either session to another provider.

### Changed

- **A session an agent starts opens beside it.** It opens as a tab in the starting session's window, running in the folder the agent asked for, instead of in a window of its own behind the others. When Drakar cannot tell which session asked, the folder's own window takes it as before.
- **Home's project rows no longer show a context gauge.** It redrew every row each time any agent wrote a line.

### Fixed

- **Drakar no longer holds a core at 100% with many sessions running.** Next Session Needing You, in the toolbar and on ⌘J, re-read every project's sessions on each line any agent wrote, in every window. It now checks once per burst of changes. Home counts its sessions once per change, not on every redraw, the Dock badge waits for the end of a burst of writes, and the banner of a session running elsewhere watches only its own transcript.

## [1.13.2] - 2026-12-04

**A file sent mid-turn reaches the agent.** A text file you attach while a Claude Code turn is running now arrives with the prompt, instead of being dropped on the way.

### Fixed

- **A text file sent while a turn runs reaches the agent.** Claude Code keeps only the text of a prompt that joins a running turn, so a file attached to it was dropped and the agent got your one line without it, such as a review sent back without its `review.md`. Drakar now puts the file's text inline in the prompt, as it already does for Codex and Antigravity, and the history still shows it as the prompt's attachment.

### Internal

- **Screenshots that hold still.** A capture draws while other windows cover it, and pins its message times, its session age and its diff stage, so the goldens stop flipping. The website's title and social card name all four agents.

## [1.13.1] - 2026-12-04

**A transcript you come back to.** It draws as soon as it is shown, and stays at the end while the rows settle. Scrolling through it is left alone. An image you send while a turn is running is saved and named, so the agent can copy or attach the photo.

### Fixed

- **A transcript you open again draws at once.** It lays out on the first pass and stays at its end while row heights settle, instead of a blank pane until you scroll. A scroll you are making is not pulled back to the bottom. A row you had left at is returned to only on the next update, then left alone if you have moved on.
- **An image sent while a turn runs has a file.** For a Claude Code session on this Mac, the image is saved and named the way one that opens a turn is, so the agent can copy or attach the photo. The path stays out of the prompt. A session on the runner is unchanged, because that agent cannot read a file on this Mac.

### Internal

- **A driven copy of Drakar.** A Debug launch with the driving channel re-executes into its own home and preferences, beside the copy you are using, and keeps the app's bundle. Preferences go through a suite of their own.

## [1.13.0] - 2026-12-03

**How long a session has run.** The footer says how long ago the session started, and the date and time when you point at it. A closed tool card shows what an MCP tool returned, and an agent can reload the session's connectors on its own.

### Added

- **How long ago the session started.** The footer shows it, as 5d 3h ago, and the date and time when you point at it. It is read from the first timestamp in the transcript.
- **A closed MCP tool card shows its result.** JSON is shown as key: value lines, in the order it was written. Text shows its first 3 lines, an error its first 8, and a tool that returned nothing says (no output).
- **Agents can reload a session's connectors.** A new MCP tool, `drakar_reload_connectors`, does what Reload Connectors does, so an agent that installs a server through Bastion can start using it without you clicking anything. An agent can reload its own session: the reload waits for its turn to end, then the session resumes in a new process and is told to carry on. It needs Allow writes, works for Claude Code sessions on this Mac, and is refused under Remote Control or within a minute of the last reload.
- **The account picker on the website.** The screenshot gallery shows the toolbar's account picker: your Claude Code accounts, Codex, Grok Build and Antigravity, each with its limits and when they reset.

### Fixed

- **The project sidebar can no longer cover the window.** It stops at 560 points, so its divider stays where you can grab it.
- **Drakar's tools name all four agents.** They say a session can be Claude Code, Codex, Antigravity or Grok Build, and that starting one covers all four, so an agent stops treating Drakar as Claude Code and Codex only.

## [1.12.0] - 2026-12-03

**See what Codex does.** Drakar shows Codex searches, tool calls, image views and work with other agents in the transcript. You can also read the plan Codex proposes.

### Added

- **More Codex activity in the transcript.** Web searches, dynamic tool calls, image views and calls to other agents appear as cards. Proposed plans appear as text.
- **Screenshot gallery on the website.** Browse seven screenshots of Drakar, including review, session moves and the Changes pane.

### Fixed

- **MCP cards identify the tool.** Calls from Antigravity, Grok Build and Codex show the tool name, server and first argument. Drakar reads through Bastion's wrapper to show the underlying tool.

## [1.11.0] - 2026-12-02

**Continue after a usage limit.** When Claude Code hits a usage limit, Drakar shows when it resets and can send your next message when the session can continue. You can also switch Claude accounts across all projects from the toolbar.

### Added

- **Continue When It Resets.** A usage limit appears in the transcript with a countdown when Claude Code supplies a reset time. Choose Continue When It Resets to send the composer's message a minute after the reset, or send “continue” if the composer is empty. You can cancel and get your draft back.
- **Switch Claude accounts across projects.** The toolbar account picker can switch every project at once and offers to move eligible open Claude sessions to the selected account.
- **Sort Project Tabs by Name.** The Window menu sorts the current window's project tabs in Finder order, with Home tabs last.

### Fixed

- **Large media files open in their own apps.** File links to videos and other binary files over 8 MB open in the associated app.
- **File links name a disconnected drive or share.** If the file's volume is disconnected, Drakar tells you which volume to reconnect.
- **Timeline hover labels keep the timestamp visible.** The timestamp stays inside the label when a prompt wraps onto two lines.

## [1.10.0] - 2026-12-02

**Diffs in a tab.** A file in the Changes pane opens its diff in a tab, the whole file with what changed in place. You can fork a conversation while its turn is still running, and sort a window's tabs by name.

### Added

- **A changed file's diff in a tab.** Click a file in the Changes pane to see the whole file in a tab, its removed and added lines in place, on the side of the section you clicked it in: Staged, Working Tree, Untracked or Merge Conflict. The tab keeps up as the file changes. Click a line's number to open the file at that line, or Open File to open it at the first change. Open File in the row's menu opens the file itself, as a click used to.
- **Sort Tabs by Name.** In a tab's context menu, it sorts the window's tabs once, as Finder sorts names ("task 2" before "task 10"), untitled tabs last. A title the agent picks later moves nothing.

### Changed

- **Fork conversation from here works during a turn.** Right-click the running turn's prompt, or an earlier one, to fork without waiting for the turn to end; the fork keeps only the finished turns. A message sent during the turn, and the code rewinds, stay disabled until it ends.

### Fixed

- **A link to a PDF opens it.** A file link to a PDF, an image or another file that isn't text opens in its own app. It used to fail, with no word at all when no file was open in the editor; a file that can't open now says so there too.

## [1.9.0] - 2026-12-01

**Answer from your iPhone.** Drakar for iPhone answers your sessions, sends work and starts new ones. On the Mac, the toolbar counts and lists every live session, ⌘J goes to the next one needing you in any project, and messages show their time.

### Added

- **Drakar for iPhone answers.** From the Inbox, allow or deny a permission prompt (with the session-long rule it offers), answer a question, read and approve a plan or send it back with what to change, fill in an MCP server's form, and reply to a session that asked you something. In a session, a composer sends (queued while a turn runs), with Stop, Send Now and End. Start a session from the phone in a project of your Mac's or the runner's, with its agent and mode. A background session opens in its window on the Mac from the phone, and its questions become answerable. The phone sends what you chose; your Mac builds the answer, as its own window would, and refuses what the window refuses.
- **Per-phone switches.** Settings › iPhone has, for each phone, Send work and Answer permission prompts, both on. Questions and forms are always answerable.
- **App Lock on the phone.** Off by default: Face ID or your passcode when Drakar opens, and when it comes back after 5 minutes.
- **Next Session Needing You goes across projects, on ⌘J.** ⌘J (was ⇧⌥⌘↓), and a new toolbar button that counts the sessions waiting on you in every project window, go to the next session that wants you wherever it is: a permission prompt or a question in another project comes before an unread session here, and that project's window comes forward. Session › After Replying (also in the sidebar's sort menu) replaces Next After Replying: stay on the session, go to the next one in this window, or the next one in any project.
- **Previous and next project.** Window › Show Previous Project (⌃⌘←) and Show Next Project (⌃⌘→) bring the other project windows forward in turn, in their tab and window order.
- **Reload Connectors.** An MCP server you add while a session is open now connects without quitting Drakar. The Connectors tab's new reload button, or Session › Reload Connectors, resumes the session in a new process, which reads your MCP config again. It's available between turns, for a Claude Code session on this Mac. Approvals you gave for that session only don't carry over, just as after End Session.
- **Every live session in the toolbar.** Beside Next Session Needing You, the toolbar counts the agents working and sleeping in every project, on this Mac and the runner, sessions a terminal or VS Code runs included. Click the counts for a list of every live session by Needs You, Working and Sleeping; click one to show it in its window, taken back from the background if it runs there. A runner's background session and a Codex one in the background count as sleeping whatever they do, since they report no turn state to this Mac.
- **Open a tool card's file.** Click the path on a Read, Write or Edit card to open the file in the editor, at the first line read or at the edit's new text.
- **Copy a file's path from the file tree.** Right-click a file or folder in the sidebar's file tree for Copy Path and Copy Relative Path, which counts from the project's folder.
- **Message times and day dividers.** The transcript shows the time under each of your messages and the day above the first message of each day, for live sessions and for Claude Code and Codex history. The timeline's hover label leads with the turn's time and how long it took, and the rail marks where a new day starts. Turn the times off in Settings › Appearance › Show message times.

### Changed

- **The bar over the transcript follows your scroll.** Scrolled back, it shows the message that started the turn you're reading, with the time you sent it, and clicking it goes to the top of that turn. At the bottom it shows your latest message, as before.

### Fixed

- **The timeline's hover label sits beside its turn.** It showed at the top of the rail whatever turn you pointed at; it now sits next to that turn and glides between turns.
- **Grok's allowance reads 0 % after a reset.** Right after a new period started, Grok Build's meter showed no usage reading at all instead of 0 %.
- **Drakar for iPhone is readable in dark mode.** Tool names, their targets and the Thinking label drew in dim purple on black.

## [1.8.0] - 2026-11-30

**Drakar for iPhone.** Pair an iPhone and follow your Mac's sessions from anywhere, live, through an end-to-end encrypted relay. Agents get more from Drakar's MCP server, and the History pane syncs your branch.

### Added

- **Drakar for iPhone, reading.** Pair an iPhone in Settings › iPhone with a QR code, and it sees what your Mac's Drakar holds from anywhere: an Inbox of what your sessions ask you, background sessions included, every session by project with its state, cost and last line, and a session's transcript, live as it streams. Your Mac and your phone talk through Drakar's relay, encrypted end to end: the relay carries what it cannot read. Nothing connects until a phone is paired. Answering and sending from the phone come next.

- **An agent can start a session in a permission mode.** `drakar_start_session` takes `mode`; the modes that let a session do what a prompt would ask need Let agents answer permission prompts. Session rows over the MCP server now carry the conversation's cost and the agent's last line, and `drakar_wait` wakes when a session moves rather than polling every second.

- **The agents pill counts the sessions a session started.** When an agent starts another session through Drakar's MCP server, or you ask for a Review, the composer's agents pill now counts that session while it works, beside the subagents, and its dot turns blue when it waits for your permission or an answer. The agent map lists these sessions in a section of their own, with their agent, title and state (working, waiting for you, idle with a reply ready, in the background, or ended). Click one to go to its tab, Stop to interrupt its turn, or right-click to show the call that started it or to end it. Drakar reads the link from the parent's own transcript, so it is still there after a relaunch. This works for sessions that Claude Code and Antigravity start. Codex sessions don't show their MCP calls yet, so a session that Codex starts isn't counted.

- **Sync your branch from the History pane.** The header counts what to push and to pull (↑3, ↓2, as of the last fetch); click the count to sync: Drakar pulls the upstream's commits if it has any, fast-forward only, then pushes yours. A branch with no upstream gets a cloud button that publishes it to `origin`. A branch that has diverged from its upstream says so and is left for you or an agent to merge or rebase.

- **Read a text attachment in place.** Click a text attachment's chip on a prompt (a `review.md`, a hand-over note) and a sheet shows it, Markdown rendered as the transcript renders it, other text monospaced, with Copy.

### Changed

- **An agent that ends a session over the MCP server can close its tab too.** `drakar_end_session` takes `close_tab`, which closes the tab as Close Tab does, so a session an agent started and is done with leaves your tabs and is listed with the ended ones; ⇧⌘T brings it back. A tab holding a message you typed and have not sent is never closed that way. A session ended but still in its tab is now listed with the state `ended`, where it read `idle` before.

- **The Branches pane tells worktrees from branches.** Worktrees get a header of their own and an icon of their own.

- **Busy background tabs cost less.** A session's transcript is no longer drawn while its tab is out of sight, and catches up when you show it; the sidebar and the Session menu redraw less while agents stream.

### Fixed

- **Drakar opens a project window for an agent even when it started with none.** An agent over the MCP server got "Open a Drakar window once, then try again." from a Drakar reopened with every window closed; the File menu now hands the window opener over at launch.

- **Grok Build sessions load the project's AGENTS.md and skills.** Grok ignores a folder's AGENTS.md, skills, hooks and MCP servers until you trust it, and it never asked Drakar, so a repository's own skills were missing from every Grok session there. Grok now asks the first time it opens a session in a folder you have not trusted, and Drakar shows the question as a sheet, even in Bypass. Trust it and the session starts again with the folder's instructions and skills; Grok remembers the answer. Agents driving Drakar over MCP cannot answer it for you.

## [1.7.0] - 2026-11-29

**Find in files and conversations.** Search and replace in the editor, find past replies and tool results in a transcript, and browse your Git history from the sidebar. Sync Drakar settings across Macs with iCloud and hand tasks to read-only agent sessions.

### Added

- **Find with ⌘F, as in VS Code.** ⌘F searches whatever has the keys. In the editor, a find box opens over the file's top-right corner and marks every match as you type, the current one stronger, with ticks down the edge for the rest of the file. It has Match Case, Whole Word and Regular Expression switches, a count ("3 of 12"), and ⌘G and ⇧⌘G (or Return and ⇧Return) to step through. ⌥⌘F opens it with a replace row: Replace, or Replace All as one step of Undo, with `$1` filled in from a regular expression. From the composer, the tabs or the transcript itself, ⌘F searches the session's transcript: prompts, replies, thinking, and what tool calls ran and returned, including in cards that are closed. Stepping to a match scrolls there and opens the card or the thinking block it is in, and the timeline rail marks the turns with matches. ⌘E searches for the selection, and the query is shared with the system's find pasteboard, so it carries over to and from Safari or Xcode. Esc closes the box.

- **Hand work to another agent over Drakar's MCP server.** An agent can now start a read-only session at another agent with `drakar_start_session`'s `read_only`, set up as a reviewer is: it reads the folder and writes nothing. While Let agents answer permission prompts is on, its reads go unasked, since the calling agent could allow them anyway. `drakar_wait` with `turn_end` now gives what each session's turn said last, as `reply`, so a hand-off is a start and a wait. Rows name a session Drakar only follows `followedOnly`, and `readOnly` now means a session that writes nothing.

- **Sync settings with iCloud.** Turn it on in Settings › General and each agent's default model, mode and effort, the reviewer, your shortcuts, the colours, the transcript's and Attention's switches, idle compaction and the terminal settings follow you to every Mac signed in to your iCloud account. Projects, folders, accounts, the `claude` path, Bypass, the MCP server, keep-awake and the runner stay on each Mac. The first time, a Mac takes the settings already in iCloud and adds its own for the rest. To reach iCloud, the app now carries three entitlements (its identifier, its team and its iCloud key-value store) where it carried none; the session host still carries none.

- **History pane in the project sidebar.** A collapsible History pane, between Changes and Files, lists the latest commits of the folder Changes shows, with their lanes drawn as VS Code's graph draws them: the branch checked out there, its upstream and `main`, so a worktree's branch shows where it left `main`. Each row has the commit's subject, its branches and tags, and how long ago it was made; commits not pushed yet carry an arrow, and the folded pane counts them. Click a commit to open it in an editor tab with its message, author and every file it changed as a diff (a merge against its first parent), or right-click to copy its hash or message or insert it in the composer. Show More loads older commits. The pane only reads: it never checks out, reverts or resets anything.

- **Claude Code Remote Control.** Start Remote Control from a Claude Code session to continue it from another device.

- **Search the Sessions pane.** Filter the project’s sessions from the pane header.

### Changed

- **The inspector's tabs are now Session, Skills and Connectors.** Skills and MCP servers each get a tab of their own, with their own filter, in place of the split Skills & MCP tab, and MCP servers are called connectors. Hover a connector to reconnect it: in a running session, it connects again there; otherwise Drakar checks it again as a new session would connect it. Permission rules moved out of the inspector to a sheet, Session › Permission Rules…, which lists, adds and removes them as the Rules tab did.

- **Grok Build and Antigravity sessions show when they last worked.** Their rows in the sidebar and over the MCP server had no last-activity time until reopened; they now take it when a turn ends. A reopened Codex row also keeps the newer of its two dates rather than the one read when it was restored.

- **Settings › Models is now Settings › Agents.** It holds everything about the agents, so New Sessions Run and Allow Bypass Permissions move there from General, above each agent's command, version, account, model, effort and mode.
- **The context gauges turn amber from 50 %, or the share you choose.** The ring in the composer, the sidebar's gauge and the inspector's bar used to wait for 75 %. Pick 50, 60, 70, 75 or 80 % in Settings › Appearance; red still starts at 90 %.

- **Open a subagent’s transcript in an editor tab.** Its card shows the latest steps, and the tab gives you the full conversation.
- **Fork Claude Code while a turn is running.** The fork starts from before the current turn.
- **Open folders from Home or File › Open Folder.** On Home, project search now sits in the Projects header.

## [1.6.0] - 2026-11-28

**Reviews, worktrees and a terminal.** Have another agent review a session and send its verdict back, see a project's worktrees and branches beside its sessions, open a terminal in its folder, and follow subagents and context use from the composer.

### Added

- **Ask another agent for a review.** The composer's new Review menu lists the agents: pick one and it opens a read-only session there with the conversation attached, asked to review a waiting plan, else the uncommitted changes this session made (other sessions' changes in the same folder are named as out of scope), else the last answer (or pick Work or Last Answer from its submenus). When the reviewer is done, its review goes straight back to your session, which acts on it: a waiting plan is sent back for revision, anything else is sent as a message with the review attached. Turn off Send Review Back Automatically in the menu to get a card with Use instead. A reviewer asks no more than your session does: from a session in Bypass, a Claude Code reviewer runs without prompts inside Claude Code's sandbox, which lets it write nothing in the project; Codex reviewers never ask; Grok Build and Antigravity reviewers read without asking but still ask before running a command.

- **Branches pane in the project sidebar.** A collapsible Branches pane lists every worktree of the project's repository, the main checkout first and then each linked worktree wherever it lives. Each row shows the worktree's branch, how many commits it is ahead of and behind `main` (or how many are unpushed, for `main` itself), its changed files, its last commit and a dot for each session working in it. Below come the local branches with unmerged commits that no worktree has checked out. Click a worktree to see its files in Changes. Its menu starts a session there or removes the worktree, and its merged branch with it. Removal is refused while the worktree has sessions, changes, a lock, an open window or another worktree inside it. The Git pane is now called Changes, and it follows the shown session's folder, so a session in a worktree shows that worktree's changes.

- **A terminal in the project window.** ⌃`, the toolbar or View › Show Terminal opens a terminal in the project's folder, and ⌃` hides it again. Settings › Terminal sets its scrollback and bell.

- **Move a conversation to another agent.** The composer's agent pill and the tab's Move to Provider menu start the conversation again at another agent, with what was said so far handed over as an attachment, and the earlier conversation shown above the new one.

- **Composer shortcuts.** Settings › Composer Shortcuts keeps prompts and skills you send often as buttons beside the effort level, each with an icon, an optional keyboard shortcut, Send Immediately, and Close After the Turn. Up to four can also sit in the toolbar.

- **Subagents in an agent map.** Once a session starts a subagent, the composer counts the agents at work, with a dot for the most urgent, and opens a map of the session, its agents nested by the call that started each, and its other background tasks.

- **A session waiting on background work says so.** A turn that ends with a command or subagent still running no longer reads as idle: the transcript lists what it waits on, with how long each has run and a Stop, and the row and tab show a hollow ring. Until the last task ends, the session counts as working for Home, Keep Awake and closing.

- **Context use in the composer.** A ring beside the prompt cache timer shows how full the context is, amber from 75 % and red from 90 %, and opens a popover with the figures, Compact, and a per-conversation choice to compact before the cache expires. Compact now works for Codex, Antigravity and Grok Build too.

- **A timeline along the transcript.** A rail on the transcript's right edge marks each prompt and each agent turn, with marks for file edits, failures and questions. Click or drag to jump to a turn. View › Hide Timeline turns it off.

- **Claude Code's guess at your next prompt.** With Claude Code 2.1.332 or later, the empty composer shows the prompt it expects you to send next, and Tab writes it in.

- **Agent CLI versions in Settings › Models.** Each agent's row shows the installed version beside the newest its vendor publishes, and Update runs the CLI's own `update`. Reading the newest version is a new connection Drakar opens: only while Settings › Models is open, at most every 15 minutes, to the three addresses [SECURITY.md](https://github.com/mgcrea/drakar/blob/main/SECURITY.md) names, with no identifier. Grok's row asks the `grok` you installed.

- **Images on tool cards.** A picture an MCP tool returns, a screenshot read from disk, or a PDF's pages show as thumbnails on the tool's card, and open in Quick Look.

- **Tool cards say more while closed.** A shell call shows its first lines of output, a search its count, a refused call the reason. Cards show paths relative to the project, +/− counts for file changes, and the line range of a read.

- **Configure MCP clients from Settings.** Settings › MCP Server lists Claude Code (a row per account), Codex, Grok Build, Cursor, VS Code and Antigravity CLI, and Configure writes Drakar's address and token into each one's own config, with Remove to take it back out. Configured clients follow a regenerated token or a new port on their own; copying a configuration by hand stays for any other client.

- **Each conversation's cost.** Sidebar rows, the footer and the inspector show the conversation's running cost.

- **Archive many sessions at once.** ⌘-click and ⇧-click mark rows of Ended or Archived, and ⌘⌫ archives the marked rows, or the previewed one before moving on to the next.

- **More from the keyboard and the toolbar.** ⌥⌘← and ⌥⌘→ show the previous and next session, a project's tab counts its sessions and marks those that need you, a toolbar button opens the Skills window, and the Projects button becomes Tab Overview.

- **Copy a turn.** A copy button appears beside a prompt or a reply under the pointer.

- **Markdown tables** in the transcript.

- **Grok Build and Antigravity catch up.** Grok Build sessions get slash commands, skills and permission modes. Antigravity and Codex questions open the question panel. Antigravity sessions show their cached input tokens. Codex sessions can be titled by a model of your choice (Settings › Models).

### Changed

- **⇧⌘T reopens the last closed tab.** File › Reopen Closed Tab brings back the session tab you closed last in the window, and pressing it again goes further back, as in VS Code and the browsers. A session closed while still working is taken back from the background with its turn. File › New Project Tab moves to ⌥⌘T.

- **Fork moves to the composer**, after Review, with the reason it is unavailable in its tooltip.

- **A cold prompt cache shows in orange** when it expired over 50k tokens or more, since the next message costs more. Smaller or compacted conversations keep the dimmed timer.

- **Clicking a thinking block toggles it and the blocks below**, leaving those above where they were. ⌥-click or the context menu expands or collapses them all.

- **Usage resets show as a clock and a countdown**, with the exact date on hover.

- **Changes lists files in VS Code's sections**, with icons and coloured status letters.

- **A wider conversation column**, from 820 to 960 points.

- **A go-ahead asked in prose counts as a question.** "I'll wait for your go-ahead" marks the session as asking, and a background task's turn no longer clears it.

- **The agents' own icons** in the toolbar, pills and tabs.

- **No more Claude Code version warning.** The footer and Settings no longer flag a `claude` outside a tested range.

### Fixed

- **A crash in the transcript.** Scrolling could make the window lay itself out again and again until macOS stopped Drakar (1.5.0).
- **The sidebar keeps its width across updates**, and starts wider.
- **Selecting text across paragraphs** of a reply works.
- **Codex directives** such as `::browser-complete` show as a status line, not as text.
- **Session history** no longer lists Antigravity's placeholder sessions, and a session without a summary is named by its first prompt.
- **Reopened tabs keep their titles** for every agent.
- **The usage toolbar item** is no longer cropped.

### Internal

- **swift-mcp-kit 1.11.0.** The client rows are the kit's `MCPClientRow` and `MCPClientWiring`, up from 1.6.1. 1.11.0 creates a client config's staged file 0600 and makes an existing one 0600 before the swap, so the token is never readable by another user during a write.
- **The build number comes from Git history**, so every build of a commit gets the same one.

## [1.5.0] - 2026-11-27

**Antigravity, Grok, and a Git pane.** Run Antigravity and Grok Build sessions beside Claude Code and Codex, switch agents with live provider limits from the toolbar, and browse changed files in the sidebar.

### Added

- **Antigravity and Grok Build agents.** Run Antigravity (`agy` over ACP) and Grok Build (`grok agent stdio`) sessions alongside Claude Code and Codex, with model selection, reasoning effort, permissions, session history, and MCP server support.
- **Toolbar agent switcher and live provider limits.** Click the toolbar's account button to switch a folder's agent between Claude Code accounts, Codex, Grok Build, and Antigravity, with live 5h/7d usage meters for Codex, Antigravity model pools, and Grok allowances.
- **Settings › Models.** Configure executables, accounts, default models, effort, and permission modes per provider in one pane.
- **Git pane in the project sidebar.** A collapsible Git section above Files lists modified, staged, and untracked files on the current branch and opens any file on click.
- **Trailing `+` button on the tab strip.** Start a new session right beside the last tab, Option-click for the alternate agent, or right-click to pick any provider.
- **Open window sessions in the sidebar.** The project sidebar's This Window section mirrors the window's open tabs across every agent.
- **Start idle sessions from the footer.** Click `Not started` in the session status bar to launch or restart an idle session.

### Changed

- **⌘T opens a new session.** New Session moves to ⌘T (replacing ⌘N), while File › New Project Tab moves to ⇧⌘T.
- **Agent-specific working indicators.** The working spinner's animation, colour, and rotating verbs adapt to Claude Code, Codex, Antigravity, and Grok.

### Fixed

- **Shift-Return in the composer.** ⇧↩ inserts a newline instead of submitting the prompt.
- **Single-verb working indicators.** Indicators with a single verb no longer repeat a random pick while rotating.

## [1.4.0] - 2026-11-07

**An MCP server.** An AI agent on your Mac, such as Claude Code or Codex, can see your Drakar
sessions, here and on your runner, and, if you allow it, start them, send them work and answer
them.

### Added

- **An MCP server.** Turned on in Settings › MCP Server, it lets an AI agent on your Mac, such
  as Claude Code or Codex, see your sessions, here and on your runner, read their transcripts
  and wait for one to need you. Allow writes lets it also start sessions, send them messages,
  interrupt and end them, and answer their questions; answering their permission prompts is a
  switch of its own. It is off until you turn it on, listens on 127.0.0.1 only, and answers only
  a client holding the token Drakar keeps in your Keychain. The pane sets up Claude Code, Codex
  or Bastion for it.

## [1.3.0] - 2026-11-04

**Sessions in tabs.** A project window's sessions are tabs that switch at once, and closing one
while its agent works lets the turn finish first. A long idle session also compacts before its
prompt cache runs out, and streaming costs your Mac far less.

### Added

- **Session tabs.** A window's sessions are tabs above the conversation, in the order you put
  them: a new one opens right of the tab shown, a drag moves one, and ⌘-click or ⇧-click marks
  tabs for one prompt to all. A session opened from Elsewhere or Ended shows in a single preview
  tab that the next one replaces; a double click keeps it. ⌘W closes the tab shown (the editor's
  file first, while the editor has the keys), ⌘1–⌘9 pick a tab, and ⌃Tab or ⇧⌘] moves to the next.
  A session shown recently comes back at once, its scroll position and draft kept.
- **Closing a tab at work lets the turn finish.** The agent goes on in the background, listed
  under Elsewhere, and ends with its turn unless you open it again. Closing asks first only when
  something would be lost: a draft, or a turn Drakar cannot hand over.
- **Idle compaction.** A session with 200k tokens of context, left idle, compacts six minutes
  before its hour of prompt cache runs out, as Claude Code does in a terminal, so the next prompt
  starts from a summary rather than reading the whole conversation again uncached. Settings ›
  General › Compaction turns it off, or sends a command of yours first, such as `/distill`. The
  Session inspector's Compact does the same on demand.
- **Send a queued message now.** An ↑ beside the first queued message stops the turn, as Esc does,
  and the queue goes at once.

### Changed

- A streaming reply is drawn 20 times a second rather than on every token, and no longer redraws
  the other windows, Home or the sidebar, so several agents at work no longer keep Drakar busy.
- The sidebar keeps Elsewhere and Ended; the sessions it listed under This Window are the tabs.
- A session with a very long log reopens in seconds rather than minutes.

### Fixed

- Scrolling up while an agent writes stays where you scrolled.
- Settings › Runner and a runner window's toolbar draw their icon.

## [1.2.0] - 2026-11-02

**Sessions on another Mac.** A second Mac kept on can run your Claude Code sessions, its screen
and all, while you follow and answer them from yours. And permission rules get a tab, `drakar .`
opens a folder, and the Mac stays awake while an agent works.

### Added

- **Sessions on another Mac.** Name a second Mac in Settings › Runner, reached through your own
  ssh, and a session's `claude` runs there, in a folder there, with that Mac's MCP servers and
  screen, while you follow it, answer its prompts and send yours from your Mac. Home lists the
  runner's sessions and starts new ones there, and closing the window or quitting leaves them
  running. The runner takes nothing until "Let my other Macs start sessions here" is on in its
  own Settings. Setting one up is in
  [docs/runner.md](https://github.com/mgcrea/drakar/blob/main/docs/runner.md).
- **Permission rules.** The inspector's Rules tab lists the rules a session runs under and where
  each comes from, and adds or removes yours, with or without a session running.
- **Open Plan.** Session › Open Plan (⌥⌘P) opens the session's plan file in a tab.
- **The `drakar` command.** `drakar .` opens a folder in Drakar, as `code .` does in VS Code, and
  so do `open -a Drakar` and a folder dropped on the Dock icon. Drakar links the command into
  `~/.local/bin` when your shell's PATH has it; Settings › General installs it elsewhere.
- **The Mac stays awake while an agent works,** even through a quit, and may sleep again once the
  agent finishes or waits for you. Settings › General turns it off.
- **Reconnect a failed MCP server.** While a session runs, the inspector's MCP pane lists that
  session's own servers, and a failed one reconnects without restarting the session: its tools
  are there at the next prompt.

### Changed

- Home and a project's sidebar list sessions without waiting for your login shell, so a slow
  `.zshrc` no longer holds the spinner, and a project window opens faster on a long history.
- Settings groups its panes in three sections: how sessions behave, this build, and the licence.
- The prompt cache timer sits left of the model in the composer, as in the VS Code extension.

## [1.1.0] - 2026-10-30

**Drakar is on sale, and a prompt can rewind.** A licence is $14.99 (€14.99 with VAT), once, for
every 1.x release on every Mac you own, with a 30-minute trial and a 30-day refund. And any prompt
in a Claude Code session can now fork the conversation from there, rewind your files to that
point, or both.

### Added

- **A licence, sold once.** Settings › Licence takes a key, starts a 30-minute trial, and links to
  the store. Without a key or a trial Drakar sends nothing to an agent, and everything else stays:
  your projects, sessions, transcripts and diffs, and a turn already running keeps going. The key
  is checked on your Mac, never by a server. The terms are at drakar.mgcrea.io/terms.
- **Rewind and fork from a prompt.** Hover a prompt, or right-click beside it: fork the
  conversation from there, rewind the files Claude changed since, or both. The rewind shows which
  files it would restore, and how much, before anything changes.
- **Mark All Sessions.** Session › Mark All Sessions (⌥⌘A) marks every session in the window, from
  anywhere, for one prompt to all of them.

### Fixed

- A fork you have not sent yet comes back after a relaunch, with its draft.
- A question's card takes the keyboard when its session is opened from the sidebar.
- A subagent sent to the background says so on its card.
- A rewind overtaken by a turn that starts under it says so, rather than reporting a failure.

## [1.0.0] - 2026-10-30

**Claude Code, in a native Mac window.** The conversation, the tool calls, the permission prompts
and the diffs, in a window as light as Zed, driving the `claude` you already installed.

### Added

- **Claude Code's conversation, natively.** Drakar runs the `claude` you installed over its
  stream-json protocol, the way the VS Code extension does, and shows the conversation, the tool
  calls, the permission prompts and the diffs in a native window.
- **Codex as a second agent.** A session can run Codex instead, through its `app-server`.
- **Which `claude`, and which account.** Settings › General picks the `claude` that runs when more
  than one is installed, and the account (`CLAUDE_CONFIG_DIR`) a new session starts under. The
  footer warns when the CLI is outside the versions Drakar was tested with, since the protocol it
  speaks is undocumented.
- **The editor for `claude` in a terminal.** While Drakar runs, a `claude --ide` started in a
  folder Drakar has open (or connected with `/ide`) sends every edit to Drakar's Review Changes
  window, and the file is written only if you accept it there. Settings › General picks the
  folders.
- **An editor beside the conversation.** A session window shows its folder's files in the sidebar
  and opens them as tabs, with line numbers and colours, saved with ⌘S, found by name with ⌘P and
  searched with ⇧⌘F. A tab the agent changes reloads; if you edited it too, Drakar asks which
  version to keep, and it asks before a window with unsaved tabs closes.
- **Your selection goes with the prompt.** What you select, or the file you have open, goes with
  your next prompt, as in the VS Code extension, and with a terminal `claude --ide`'s too. ⌥K pins
  a selection so the next one can be added beside it.
- **Sessions that outlive the app.** A small helper holds the `claude` and `codex` processes, so a
  quit, a crash or an update leaves them working, and the next launch attaches again and replays
  what they did meanwhile.
- **Many sessions, one window.** The sidebar sorts what needs you first; ⌥⌘↑ and ⌥⌘↓ move between
  sessions, and Next After Replying shows the next one waiting. Mark several with ⌘-click and send
  them one prompt, or run a skill in a session per subfolder, a few at a time.
- **Answered where they are asked.** Permission prompts, the agent's questions and an MCP server's
  questions are answered in their card in the transcript; a yes-or-no question also from the
  toolbar, with ⌥⌘Y or ⌥⌘N.
- **Tasks and subagents.** A subagent's card shows its whole conversation. A running task can be
  stopped, sent to the background, and its output read.
- **Sessions run elsewhere.** A session a terminal or VS Code runs shows its state in the sidebar,
  and can be moved into the window. A folder's sessions can move to another account.
- **A Skills window.** Both agents' skills, commands and plugins in one list, installed from a git
  address or a folder, shared between projects, and deleted without leaving dangling links.
- **Updates, when you ask for them.** Drakar checks for updates only once you said yes. Settings ›
  What's New keeps each release's notes, with a count on its row while some are unread.
