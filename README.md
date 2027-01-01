# Drakar

A native SwiftUI Mac app for Claude Code, Codex, Grok Build and Antigravity, with all your
Claude Code accounts: review one agent's work with another, and move a session to another
account or agent. It runs the `claude` you installed over
its stream-json protocol, the same way the VS Code extension does. The product and technical
plan is [PLAN.md](PLAN.md); the protocol is [docs/claude-stream-json.md](docs/claude-stream-json.md).
A session can run Codex instead, Drakar's second agent, through its `app-server`, mapped in
[docs/codex-app-server.md](docs/codex-app-server.md), or Antigravity (`agy`) through its
ACP stdio server, mapped in [docs/agy-acp.md](docs/agy-acp.md). To use xAI’s Grok Build,
sign in with `grok` in a terminal, then choose Grok in the project’s agent picker. Drakar
launches `grok agent stdio` in the session’s folder; its ACP extensions are in the same doc.

Open source under the [MIT licence](LICENSE), on GitHub at
[mgcrea/drakar](https://github.com/mgcrea/drakar). Distributed directly (Developer ID,
notarized, updated by Sparkle) from [drakar.mgcrea.io](https://drakar.mgcrea.io), never
through the Mac App Store: it spawns processes that work on your files, which App Sandbox
forbids. The signed builds take a licence key, $14.99 (€14.99 with VAT) once for every 1.x
release, with a 30-minute trial and a 30-day refund, under [their own terms](apps/apple/EULA);
the source is free to read and build.

Drakar listens on one network socket, on 127.0.0.1, which answers only a client holding
this launch's token, and, only if you turn on its MCP server, a second one on 127.0.0.1,
which answers only a client holding the token in your Keychain. Its session host listens
on one Unix socket, which only your own Drakar can reach. The only connections Drakar
opens of its own are Sparkle's, to check for and fetch updates, and only once you said yes
to update checks, and, when you open Settings › Agents, one request each to where Claude
Code, Codex and Antigravity publish their newest version number, and, when you press
Download in Settings › Voice, the Parakeet speech model from Hugging Face (huggingface.co
and its download hosts under hf.co), at a pinned commit, with every file checked, and,
once you pair an iPhone in Settings › iPhone, one connection to Drakar's relay, or the one
you name there, which carries what Drakar for iPhone shows end to end encrypted: the relay
cannot read it. Everything else that
reaches the network is the `claude`, `codex`, `agy`, `grok` or, once you name a runner,
`ssh` you installed, and, when you dictate with Apple's recognizer, macOS downloading
Apple's speech model if this Mac lacks it.
[SECURITY.md](SECURITY.md) says how to check that yourself, and how to report a hole.

Settings › Agents picks which `claude` runs when more than one is installed, and the
account (`CLAUDE_CONFIG_DIR`) a new session starts under. The footer names the CLI's
version. What Drakar does about each feature of the extension's UI, and how to review a new
release of it (`make extension-diff`), is [docs/extension-parity.md](docs/extension-parity.md).

## Drakar as the editor of `claude` in a terminal

While Drakar runs, a `claude` started with `claude --ide` in a folder Drakar has open (or
connected with `/ide` in a running session) sends every edit to Drakar's Review Changes
window, and writes the file only if you accept it there. Settings › General picks the
folders: those open in Drakar (the default), any folder in your home folder, or none. How
it works, and what was verified: [docs/claude-ide-bridge.md](docs/claude-ide-bridge.md).

## The editor

A session window shows its folder's files in the sidebar and opens them as tabs beside
the conversation, with line numbers and colours, saved with ⌘S, found by name with ⌘P,
and searched with ⇧⌘F. When the agent changes an open file, its tab reloads; if you had
edited it too, Drakar asks which version to keep, and it asks before a window with
unsaved tabs closes. What you select (or the file you have open) goes with your next
prompt, as in the VS Code extension, and with a terminal `claude --ide`'s too. ⌥K pins a
selection so the next one can be added beside it.

`make audit` checks the network claim against the sources (one loopback listener, on
127.0.0.1 and token-gated, for the IDE bridge; the MCP server's, swift-mcp-kit's, made in
one place, off until you turn it on, its token in the Keychain; one Unix socket for the
session host, that only your own Drakar can reach; nothing outgoing but Settings › Agents'
version check, to three named addresses; one web view, the HTML preview, locked offline
four ways), `make audit-running` against the running app,
and `make audit-release` against the built bundle (every Mach-O swept for URL loading, DNS
and TLS, with three exact allowances, Sparkle's URL loading, Drakar's Network.framework
link for the listener with the version check's URL loading, and the voice framework's
Parakeet download; exactly the five entitlements settings sync and voice need, on the app
alone; the hardened runtime).

## Leading a team

1. Connect the lead agent to Drakar’s MCP server and enable **Allow writes** in
   Settings › MCP Server. Starting a worker requires this even for read-only work.
2. In Settings › Teams, click **+** for a new team or **Duplicate Team** to copy
   the selected team. Changes save automatically. Choose an agent and model for
   research, implementation and review. For example, assign Claude Code with Opus to
   implementation and keep Codex as the lead by using a Codex tab.
3. In the local tab’s composer, open **Solo** and choose your team. Send a normal
   prompt. Drakar remembers the team when it restores the tab and uses the
   current preset. Deleted teams fall back to Solo. Workers start solo.
   Slash commands and broadcasts skip team instructions.

The lead decides when to use `drakar_delegate`. Drakar checks the pending call in
the lead tab, selects the configured worker, and opens it beside the lead. Workers
receive the task prompt and share the lead’s folder. Research and review are
read-only. Implementation workers can edit the same checkout, so assign distinct
files when working in parallel. The lead can collect replies with `drakar_wait`
using `until: "settled"`, including workers that finished before the wait began.
Keep the worker tabs open. The agent map shows the resulting sessions.

Use **Add Agent** to list models for each role, and the arrows to order them: the
first is preferred. Set **Run workers** to **In parallel** to have several work at once,
**At most** 1 to 6 per role. The team limit still applies across roles. For broad research, add agents from
different vendors and ask for independent reports. The lead combines their findings.

For [review panels](docs/mcp.md#review-panels), set Review to **In parallel**. With `drakar_review` the lead can target one
configured choice or ask several reviewers to check the same work in parallel.
Open the team inbox to compare findings, read the original replies and see how
the lead weighed them. Completed reviews stay there after reviewer tabs close.

The lead and workers can use `drakar_team` to see their teammates, ask questions
and share findings. The lead can also broadcast a change. Open the inbox beside
the team picker to see recent exchanges, jump to a member’s tab, answer a blocker
or send a note. Notes wake agents waiting on their inbox and never start a turn. See [team messages](docs/mcp.md#team-messages).

Choose **One at a time** to run a single worker for a role, on the first agent of the
list with enough usage left. Drakar checks usage before launching the worker and skips choices
that report a full or rejected window. Unknown usage stays eligible. Claude account
routing, when enabled, tries the eligible Claude accounts before moving to the next
provider. If every choice is blocked, the lead gets the reasons and no worker starts.
Hover over the branch icon in the agent map to see the decision for an open worker.

### Agents with tight limits

The lead names a role, or how many reviewers it wants, and Drakar picks the agents by the
usage each has left:

- **Ready** agents work in the role's order, spread over different vendors.
- **Sparing** agents have used at least 20% of a weekly or monthly limit and are on pace to run
  out before it resets. They work only when no other choice is ready, or when the lead names one.
- **Blocked** agents are out of usage or down to their reserve. They are never started.

Turn on **Use Spare Usage**, in the toolbar's usage popover or in Settings › Teams › Account
Routing, to spend what a plan would otherwise lose at its reset. A plan has **plenty left** when it
is on pace to reset with at least 25% unused above your reserve, and its 5-hour window has room too.
In its first day, a week counts with at least 75% left. Roles that run in parallel then give it up to two
more workers than the others, panels take the vendors that are not the lead's first, and the lead is
told which roles have usage to spend. A solo session on such a plan is told it can work in
parallel. Roles that run one at a time keep your order, and your own sessions keep their account.

Set how much to keep for yourself on Codex, Antigravity and Grok Build under Settings › Teams ›
Account Routing › **Other agents** (10% by default, as for each Claude account).

### Workers that run out

When a worker's turn ends on a usage limit while its lead is still at work, Drakar goes on with
the task, in this order:

1. The same Claude Code session continues on another account enabled for routing, when automatic
   selection for MCP sessions is on.
2. The role's next choice takes over in the same tab. A review starts again from the original
   request, so that it stays independent, and never with an agent already on its panel. Other work
   goes on from a handover of the conversation. An agent taking over edits also gets the list of
   files they touched, and is told to read their diff first since one may be half written.
   It starts in its own default permission mode, or a stricter one if you had picked one for the
   first agent.
3. With nobody left, the lead is told why, when the limit lifts and which files were edited.

Each choice gets a task once. The worker keeps its place in the team, and the lead goes on waiting
on the session it knows. The team inbox and the review panel say who took over. Drakar leaves a
worker to the lead when you wrote to it, when a question is still open, or when its process does not
stop. Turn this off per team with **Continue limited workers with another agent**. A lead that runs
out itself still waits for you.

## Choosing a Claude account for delegated work

In Settings › Teams › Account Routing, enable the Claude accounts you want to share with MCP clients.
Turn on **Automatically choose for MCP sessions** to route local Claude starts, including
Opus sessions requested by Codex. Reviews have a separate switch. Sessions you start
yourself still use the usual account.

**Soonest reset** weighs unused capacity against time to reset in both the five-hour
and weekly windows, accounting for work already running in open tabs. The reserve
(10% by default) stops new assignments when a reported window reaches it. Usage can
be stale or unknown, and a running session can spend past the reserve.

Even with automatic selection off, MCP clients can call `drakar_list_accounts` to see
enabled accounts and their usage. Pass an account ID or `"auto"` as `account` to
`drakar_start_session` to override the default for one launch. If no eligible account
can take the work, routing returns an error. Existing sessions stay on their account.

## Sessions on another Mac

A second Mac kept on, the runner, can take the work that takes over a screen: a screenshot
run, a `make` target that drives the UI, a session that clicks through apps. File › New
Session on Runner… starts a Claude Code session in a folder there. Its `claude` runs on the
runner, under the runner's own login and Claude Code account, with the runner's MCP servers;
you follow the conversation, answer its prompts and send yours from your Mac, and nothing
moves on your screen. Its window shows the conversation only. Closing it or quitting Drakar
leaves the session running there, and only End Session ends it. Home lists the runner's
sessions, and Open on the Runner hands one to Drakar on the runner, for its editor, over
Screen Sharing.

Drakar reaches the runner with your own `ssh` login, and the runner takes nothing until
"Let my other Macs start sessions here" is on in its Settings › Runner. Setting one up, and
what v1 leaves out: [docs/runner.md](docs/runner.md).

## Layout

| Path                 | What it is                                                                                           |
| -------------------- | ---------------------------------------------------------------------------------------------------- |
| `apps/apple`         | The app: one Xcode project, the macOS target and Drakar for iPhone's, local SPM packages, `make`.    |
| `apps/api`           | The licence Worker (Cloudflare Workers and D1): a Stripe payment in, a key out.                      |
| `apps/relay`         | Drakar for iPhone's relay (Workers, a Durable Object per Mac): [docs/remote.md](docs/remote.md).     |
| `apps/website`       | `drakar.mgcrea.io`: the landing page, privacy, and the update and download links.                    |
| `scripts/`           | The release path's helpers, the network audit, and their tests.                                      |
| `docs/`              | Protocol spike, product documentation, the release runbook; briefs and measurements in `marketing/`. |
| `design/`            | The brand marks: `drakar-icon.svg`, which `make icon` in `apps/apple` builds.                        |
| `.github/workflows/` | CI: tests on every push, the release on an `app-v*` tag, deploys from `main`.                        |

## Building

```sh
make help          # every target, from the root or from apps/apple
make build         # Debug
make test          # every offline suite: the scripts, the licence Worker, DrakarKit
make test-all      # the packages, the app's hosted suite, then the iPhone app's on a Simulator
                   # (iPhone 17 Pro, or MOBILE_DESTINATION='platform=iOS Simulator,name=…')
make run           # build, quit the old copy, launch the app
```

Sparkle is not committed: `apps/apple/Vendor/` is fetched and checked against its pinned
digest by `make -C apps/apple sparkle`, which every `make build` runs first. On a fresh
checkout, run it (or any `make build`) once before building from Xcode.

A test run stopped part way can leave `DrakarTests.xctest` unsigned inside
`apps/apple/.build/Build/Products/Debug/Drakar.app/Contents/PlugIns/`, and every `make build`
after it fails at CodeSign ("code object is not signed at all", in subcomponent
`DrakarTests.xctest`) though everything compiled. Delete that bundle and build again (seen
2026-12-09).

The Swift half has no Node dependencies; the scripts, the Worker and the site need Node 24
and pnpm (`pnpm install`). Formatting is `xcrun swift-format` with the root
`.swift-format`, and oxfmt and oxlint for the rest; `make format-swift-check`,
`pnpm format:check` and `pnpm lint` are the gates CI runs.

Before changing what a view reads or how often the UI updates, read
[docs/performance.md](docs/performance.md): how to measure the main thread
(`make -C apps/apple profile`, `bench`) and what keeps a streamed token from redrawing the app.

When sessions stop, fail to reattach or outlive a quit, read
[docs/session-host.md](docs/session-host.md): the helper that runs them, and what kills it.

The marketing screenshots are captured from fixtures by a second, isolated Drakar beside your
own (`make screenshots-capture`, then `screenshots-check`); how it keeps off your sessions and
preferences is in [docs/screenshots.md](docs/screenshots.md).

To see a change working in the real app, drive a Debug Drakar beside your own, in a home and
preferences of its own, rather than `make run`, which quits yours:
[docs/driving.md](docs/driving.md) is the recipe and its traps.

A release is a commit, a signed `app-v<version>` tag, and CI's `release-app` job, which
builds, signs, notarizes, verifies and publishes it; [docs/releasing.md](docs/releasing.md)
is the runbook. The same targets rehearse it locally:

```sh
make build-release   # build, sign (Developer ID, else Apple Development) and notarize
make audit-release   # the network claim, against the built bundle
make checksum        # Drakar.zip.sha256
make appcast         # the signed one-item Sparkle feed
make install-release # into /Applications; refuses while Drakar is running
make site-build      # the website, deploying nothing
make api-test        # the licence Worker's suite
```
