# Security

Drakar runs the `claude` or `codex` you installed on your files, with your accounts, and
answers the terminal `claude` sessions that ask it for your editor's selection. A hole in it
is a hole in everything those sessions can touch. Reports are welcome and answered.

## Reporting

Email **security@mgcrea.io**. Do not open a public issue for something exploitable.

Include the version (Settings › Updates shows it, with the build number, which is the
commit count of the tree it was built from), what you did, and what you expected to be
refused. A proof of concept against your own machine is ideal; one against somebody
else's is not needed and not wanted.

## What Drakar claims

Drakar listens on one network socket, on 127.0.0.1, which answers only a client holding
this launch's token, and, only if you turn on its MCP server, a second one on 127.0.0.1,
which answers only a client holding the token in your Keychain. Its session host listens
on one Unix socket, which only your own Drakar can reach. The only connections Drakar
opens of its own are Sparkle's, to check for and fetch updates, and only once you said yes
to update checks, and, when you open Settings › Agents, one request each to where Claude
Code, Codex and Antigravity publish their newest version number, and, once you pair an
iPhone in Settings › iPhone, one connection to Drakar's relay, or the one you name there,
which carries what Drakar for iPhone shows end to end encrypted: the relay cannot read it.
Everything else that
reaches the network is the `claude`, `codex`, `agy`, `grok` or, once you name a runner,
`ssh` you installed, and, once you turn on Sync settings with iCloud, macOS carrying your
settings to iCloud.

In detail:

- **The first listener is the IDE bridge**, for `claude --ide` in a terminal. It is bound to
  `127.0.0.1` and refuses non-local clients, and it refuses the WebSocket upgrade to any
  client without the token written, 0600, into the lock file Claude Code reads.
- **The second listener is the MCP server**, for an agent on this Mac
  ([docs/mcp.md](docs/mcp.md)), and it does not exist until you turn it on in Settings ›
  MCP Server. It is swift-mcp-kit's, bound to `127.0.0.1`, and it refuses any request
  without the token Drakar keeps in your Keychain.
- **The relay connection is Drakar for iPhone's**, and it does not exist until you press
  Pair iPhone in Settings › iPhone, and goes when no phone is paired, once the relay has
  heard of any phone you revoked: one WebSocket, from
  `Remote/RelayConnection.swift`, to `relay.drakar.mgcrea.io` or the relay you name there.
  What crosses it is end to end encrypted between your Mac and your phone (HPKE, keys made
  on each and exchanged by the QR code), so the relay reads none of it: not a session, a
  transcript, a title or a folder. It sees that your Mac and a phone talk, when, how much,
  from which addresses, and your phone's push token, which it needs to notify the phone. It keeps
  hashes of the tokens that let each side in, and no frame. The relay is open source, in
  `apps/relay`.
- **The session host's socket** is a Unix socket in a 0700 folder, made 0600 before it
  listens, and it lets in only a peer running as you, signed with Drakar's identifier by
  Drakar's team.
- **The update check is Sparkle's**, and it does not exist until you answer yes on Home or
  in Settings › Updates, or press Check Now there: before that the updater is never
  constructed. A check reads one file, `drakar.mgcrea.io/appcast.xml`, and sends no
  identifier with it: not your licence key, not a machine id. When it finds a release and
  you choose to install it, Sparkle downloads that release's `Drakar.zip` from GitHub
  (`github.com/mgcrea/drakar/releases/download/…`), and installs it only if it carries
  Drakar's own EdDSA signature. It always asks before installing: the shipped Info.plist
  turns automatic installs off and takes away Sparkle's option to turn them on
  (`SUAllowsAutomaticUpdates` is false), and profile reporting is off.
- **The CLI version checks are Settings › Agents'.** When that pane shows a version row for
  Claude Code, Codex or Antigravity, Drakar asks for the newest version its vendor
  publishes, at most once every 15 minutes unless you press the row's refresh button. It
  reads one of three addresses, each a plain GET: Claude Code's
  `downloads.claude.ai/claude-code-releases/<channel>` (`latest`, or `stable` when that
  account's settings.json says so), npm's `registry.npmjs.org/@openai/codex/latest`, and
  Antigravity's updater page, `antigravity-cli-auto-updater-974169037036.us-central1.run.app`.
  It sends no identifier with them: not your licence key, not a machine id, only the
  headers macOS adds to any app's request. Grok's row runs `grok update --check` instead,
  the CLI asking for itself, and Update runs the CLI's own `update` for all four, so the
  download is the CLI's, not Drakar's.
- **Settings sync is iCloud's key-value store, and macOS does the syncing.** It does not
  exist until you turn on Settings › General › Sync settings with iCloud: before that Drakar
  never asks for the store. Once on, Drakar writes its settings that are a matter of taste
  (each agent's default model, mode and effort, the reviewer, shortcuts, colours, the
  transcript's and Attention's switches, idle compaction, the terminal) into the store, and
  macOS's own daemon carries them to your other Macs on the same iCloud account. Drakar opens
  no connection for it. What stays on each Mac: your projects, folders and sessions, account
  folders, the `claude` path, Bypass, the MCP server's switches and token, keep-awake, the
  runner, and the licence ([docs/icloud-sync.md](docs/icloud-sync.md)).
- **A runner is reached through your own `ssh`.** Once you name a runner in Settings ›
  Runner, Drakar spawns `/usr/bin/ssh` as it spawns `claude`, to run
  `<path>/Contents/MacOS/Drakar --relay` on the runner: the connection is ssh's, on your
  keys and your `~/.ssh/config`, and Drakar writes nothing in `~/.ssh`. The relay is
  reached only through that login of yours, and it is Drakar's own signed binary: it
  connects to the runner's session host as the app does, so the host lets it in by the same
  check (running as you, signed with Drakar's identifier by Drakar's team). It first tells
  the Mac what a session there needs, in one line: Drakar's version on the runner, its
  home, user and hostname, the environment of its logged-in desktop, the `claude` it finds
  and its Claude Code account folders; then it copies bytes between ssh and that socket
  without reading them. It does that only once "Let my other Macs start sessions here" is on
  in the runner's Settings › Runner, which is off until someone at the runner turns it on;
  otherwise it says so and exits. It never starts the host itself: if none answers, it asks
  macOS to open Drakar in the runner's logged-in desktop (`/usr/bin/open -g -j -a`), which
  does. With no runner named and that setting off, none of this runs. Setting one up:
  [docs/runner.md](docs/runner.md). The key Drakar uses is a login key for the runner, and
  tying it to the relay in `authorized_keys` does not make it less: the session host starts
  whatever program a client asks for, so whoever holds that key can run any program on the
  runner as you. The forced command takes away the login shell, the terminal and forwarding,
  not that.
- **No licence call.** A licence key is checked on this Mac, against a public key built
  into the app, and the trial is counted on this Mac too.
- **Three entitlements, no sandbox.** Drakar spawns `claude` and `codex`, which work on your
  files and read their own settings in your home folder, and App Sandbox would hand every
  child its container. So it ships with the hardened runtime and no sandbox. The app carries
  exactly three entitlements, all for settings sync: its application identifier, its team,
  and its iCloud key-value store, validated at launch by the Developer ID provisioning
  profile embedded beside them. The session host and every other helper carry none. Before
  settings sync the app carried none either; sync is what that was traded for.

## Checking it yourself

`scripts/audit-network.sh` exists to falsify that claim, and CI runs it on every release.
From a checkout of this repository (it needs Xcode's command-line tools for `nm`, `otool`
and `codesign`):

```sh
scripts/audit-network.sh                          # the sources
scripts/audit-network.sh --app /Applications/Drakar.app
                                                  # and the bundle you downloaded
scripts/audit-network.sh --running                # and the Drakar running now
```

- **The sources** (`make audit`): exactly one `NWListener`, bound to the loopback address
  with non-local clients refused and no wildcard address anywhere; the token check before
  the upgrade; the MCP server's listener, swift-mcp-kit's, made in one place, its switch
  off by default and its token in the Keychain; exactly one Unix socket and no internet
  one; the session host's folder and socket modes and its peer check; outgoing networking
  (`URLSession`, `NWConnection` to a host, `NWBrowser`, `getaddrinfo`) in one file only,
  the CLI version check's, as one GET reading only the three addresses `CLIRelease` names,
  asked for only by Settings › Agents; one entitlements file, holding exactly the three
  keys above, and none named in the Xcode project.
- **The bundle** (`make audit-release` on the release build): every Mach-O in it, found
  rather than listed, swept with `nm -u` and `otool -L` for URL loading, name lookup and
  TLS, and for Network.framework's outgoing API. A binary the tools could not read fails,
  and so does a Mac without the Command Line Tools, rather than reading as clean. The two
  exceptions are named in the script, each matched exactly both ways against the symbols
  it was measured to use: Sparkle's framework, the three URL-loading classes it needs to
  fetch the appcast and the update; and Drakar's own executable, its link to
  Network.framework for the listener and the URL-loading symbols of the CLI version check,
  and no outgoing Network.framework API, name lookup or TLS. A bundle that has lost Sparkle
  or Drakar's executable fails rather than keeping the pardon. Then Sparkle's defaults in
  the shipped Info.plist (no automatic checks, no automatic installs and no option to turn
  them on, no profile, that one feed), its sandbox-only XPC services stripped, exactly the
  three entitlements on Drakar's executable and none in any other signature, and the
  hardened runtime on every binary.
- **The running app** (`make audit-running`): it listens only on `127.0.0.1`, and beyond
  the IDE bridge's port only on the MCP server's; its lock files are 0600 in a folder no
  one else can write; the upgrade is refused without the token or with a wrong one, and
  accepted with it; the session host's socket is 0600, in a 0700 folder, and the session
  host holds no network socket.

A failure in any of them is the claim being false, and worth a report.

## Not in scope

- **What `claude` does.** It talks to Anthropic, and to whatever your MCP servers and
  tools reach, on your own sign-in: that is the program's job. Drakar spawns it unmodified
  and reads its answers. This audits Drakar, not the program it runs.
- **What `codex` does.** The same, for OpenAI: Drakar starts your own `codex app-server`
  for a Codex session, unmodified, and reads its answers. It talks to OpenAI, and to
  whatever your MCP servers and tools reach, on your own sign-in.
- **What `ssh` does.** It is macOS's own `/usr/bin/ssh`, run with your keys and your
  `~/.ssh/config` to the destination you named, and answered by the runner's `sshd`; their
  security is OpenSSH's and your configuration's.
- **Other programs running as you.** They can already read every transcript and rewrite
  every config directly, so nothing in Drakar changes their reach.

## Supported versions

Only the newest release is supported. Fixes ship in the next release rather than being
back-ported, and the update check offers that release to every earlier build that checks.
Report against the newest release or `main`.
