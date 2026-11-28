# Changelog

Notable changes to this repository. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and every published artifact follows
[semantic versioning](https://semver.org/spec/v2.0.0.html).

Releases are tagged `app-v<version>` the way the sibling repos are, `app-v1.5.0` being the newest.
The GitHub release notes, the Sparkle update dialog and the app's What's New pane are all rendered
from this file, which is the curated summary. `### Internal` sections are left out of all three.

## [Unreleased]

### Added

- **Branches pane in the project sidebar.** A collapsible Branches pane lists every worktree of the project's repository, the main checkout first and then each linked worktree wherever it lives. Each row shows the worktree's branch, how many commits it is ahead of and behind `main` (or how many are unpushed, for `main` itself), its changed files, its last commit and a dot for each session working in it. Below come the local branches with unmerged commits that no worktree has checked out. Click a worktree to see its files in Changes. Its menu starts a session there or removes the worktree, and its merged branch with it. Removal is refused while the worktree has sessions, changes, a lock, an open window or another worktree inside it. The Git pane is now called Changes, and it follows the shown session's folder, so a session in a worktree shows that worktree's changes.

- **Ask another agent for a review.** The composer's new Review menu lists the agents: pick one and it opens a read-only session there with the conversation attached, asked to review a waiting plan, else the uncommitted changes, else the last answer (or pick Work or Last Answer from its submenus). When the reviewer is done, its review goes straight back to your session, which acts on it: a waiting plan is sent back for revision, anything else is sent as a message with the review attached. Turn off Send Review Back Automatically in the menu to get a card with Use instead. A reviewer asks no more than your session does: from a session in Bypass, a Claude Code reviewer runs without prompts inside Claude Code's sandbox, which lets it write nothing in the project; Codex reviewers never ask; Grok Build and Antigravity reviewers read without asking but still ask before running a command.

- **Configure MCP clients from Settings.** Settings › MCP Server lists Claude Code (a row per account), Codex, Grok Build, Cursor, VS Code and Antigravity CLI, and Configure writes Drakar's address and token into each one's own config, with Remove to take it back out. Configured clients follow a regenerated token or a new port on their own; copying a configuration by hand stays for any other client.

### Changed

- **⇧⌘T reopens the last closed tab.** File › Reopen Closed Tab brings back the session tab you closed last in the window, and pressing it again goes further back, as in VS Code and the browsers. A session closed while still working is taken back from the background with its turn. File › New Project Tab moves to ⌥⌘T.

### Internal

- **swift-mcp-kit 1.11.0.** The client rows are the kit's `MCPClientRow` and `MCPClientWiring`, up from 1.6.1. 1.11.0 creates a client config's staged file 0600 and makes an existing one 0600 before the swap, so the token is never readable by another user during a write.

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
