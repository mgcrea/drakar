#if DEBUG

  import DrakarKit
  import Foundation

  /// The home folder a screenshot capture runs in: projects, their git history, every
  /// agent's sessions and the account's usage, written afresh at each launch.
  ///
  /// **A fact the screen shows must be fixed, never merely plausible.** Two runs a week
  /// apart have to draw the same picture, or the golden gate is decorative. So every id is
  /// spelled out, every date is an offset from `now` (the launch) chosen away from a
  /// rounding boundary, and the git history carries fixed dates, so its hashes never move.
  ///
  /// The names are invented: no project, person or organisation here is anybody's.
  nonisolated struct DemoFixture {
    let home: URL
    let now: Date

    /// The project every project stage opens.
    static let heroProject = "lumen"

    /// The projects Home lists, in the order they are tracked: oldest first.
    static let trackedProjects = [
      "handbook", "infra", "pinwheel-ios", "fieldnotes", "atlas-api", heroProject,
    ]

    static func projectFolder(_ name: String, in home: URL) -> URL {
      home.appending(path: "Projects/\(name)", directoryHint: .isDirectory)
    }

    // MARK: Sessions

    /// Ids spelled out, so a stage names its tabs and a capture's tabs never reorder.
    enum ID {
      static let flakyTest = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a01"
      static let darkTheme = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a02"
      static let webhook = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a03"
      static let migration = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a04"
      static let atlasPagination = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a05"
      static let atlasRateLimit = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a06"
      static let fieldnotesSync = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a07"
      static let pinwheel = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a09"
      static let infra = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a10"
      static let handbook = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a11"
      /// The attention stage's live session, started by the stage and asking to run a command.
      static let migrate = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a08"
      /// The hero's edit of total.ts, the card the session stage opens.
      static let totalEdit = "toolu_01DemoTotalEdit"
      /// The hero's test run, the card the accounts stage scrolls to: a long resumed
      /// transcript shown without a scroll request is drawn empty in a capture.
      static let testRun = "toolu_01DemoTestRun"
      /// The Codex thread the review stages open to review the hero's work.
      static let reviewThread = "019a7c2e-5d41-7b20-9c3e-6f1a2b3c4d5e"
      /// The Grok Build session the moved stage hands the dark theme session to.
      static let movedTheme = "5c0f2a1e-7b3d-4e8a-9f61-2d4c8b0e1a12"
      /// Claude Code's fix of the refund once Codex's review came back: the reviewed stage's
      /// sign that the turn landed.
      static let refundEdit = "toolu_01DemoRefundEdit"
      /// Grok Build's palette after the move: the moved stage's sign that its turn landed.
      static let themeWrite = "call_demo_theme_1"
    }

    /// The tabs a stage opens, left to right.
    static func tabOrder(for stage: DemoSeed.Stage) -> [String] {
      switch stage {
      case .home: []
      case .session, .changes, .attention, .review, .reviewed, .moved, .accounts:
        [ID.flakyTest, ID.darkTheme]
      case .agents: [ID.flakyTest, ID.webhook, ID.migration]
      }
    }

    /// The prompt the attention stage sends to a new Claude Code session, which the fake
    /// `claude` answers by asking to run a command (`.demo/claude-reply.jsonl`).
    static let attentionPrompt = "Run the new orders migration against staging."

    /// The file a stage opens in the editor beside the session, relative to the hero project.
    static func openedFile(for stage: DemoSeed.Stage) -> String? {
      stage == .changes ? "src/checkout/total.ts" : nil
    }

    /// The tool card a stage opens in the shown tab, if any.
    static func openedCall(for stage: DemoSeed.Stage) -> String? {
      switch stage {
      case .session: ID.totalEdit
      case .accounts: ID.testRun
      default: nil
      }
    }

    /// The tab a stage shows.
    static func shownSession(for stage: DemoSeed.Stage) -> String {
      switch stage {
      case .home, .session, .changes, .attention, .review, .reviewed, .accounts: ID.flakyTest
      case .agents: ID.webhook
      case .moved: ID.darkTheme
      }
    }

    // MARK: Writing

    func write() throws {
      let files = FileManager.default
      if files.fileExists(atPath: home.path(percentEncoded: false)) {
        try files.removeItem(at: home)
      }
      try files.createDirectory(at: home, withIntermediateDirectories: true)
      try writeAccount()
      try writeLumen()
      try writeAtlas()
      try writeFieldnotes()
      try writeSmallProjects()
      try writeCodex()
      try writeGrok()
      try writeAttentionReply()
      try writeReview()
      try writeMove()
      try writeFakeCLIs()
    }

    private func date(_ offset: TimeInterval) -> Date { now.addingTimeInterval(offset) }

    private func write(_ text: String, to path: String, in folder: URL) throws {
      let url = folder.appending(path: path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: url)
    }

    /// `.claude.json`: who the account is, and the plan usage Claude Code last cached.
    private func writeAccount() throws {
      let account: [String: Any] = [
        "oauthAccount": [
          "emailAddress": "sam@northwind.dev",
          "organizationName": "Northwind",
          "organizationType": "claude_team",
          "organizationRateLimitTier": "default_claude_max_20x",
        ],
        "cachedUsageUtilization": [
          "fetchedAtMs": date(-90).timeIntervalSince1970 * 1000,
          "utilization": [
            "five_hour": [
              "utilization": 38, "resets_at": iso(date(2 * 3600 + 14 * 60 + 30)),
            ],
            "seven_day": [
              "utilization": 61, "resets_at": iso(date(3 * 86400 + 5 * 3600 + 30 * 60)),
            ],
          ],
        ],
        "hasCompletedOnboarding": true,
      ]
      try write(json(account), to: ".claude.json", in: home)
      try FileManager.default.createDirectory(
        at: home.appending(path: ".claude/projects"), withIntermediateDirectories: true)

      // A second account, the person's own Pro plan beside the team's: `~/.claude-personal`,
      // listed because it holds a `projects` folder, named Personal from the organization
      // Claude generates from the email.
      let personal: [String: Any] = [
        "oauthAccount": [
          "emailAddress": "sam.rivera@hey.com",
          "organizationName": "sam.rivera@hey.com's Organization",
          "organizationType": "claude_pro",
        ],
        "cachedUsageUtilization": [
          "fetchedAtMs": date(-150).timeIntervalSince1970 * 1000,
          "utilization": [
            "five_hour": [
              "utilization": 12, "resets_at": iso(date(4 * 3600 + 41 * 60 + 30)),
            ],
            "seven_day": [
              "utilization": 27, "resets_at": iso(date(5 * 86400 + 2 * 3600 + 30 * 60)),
            ],
          ],
        ],
        "hasCompletedOnboarding": true,
      ]
      try write(json(personal), to: ".claude-personal/.claude.json", in: home)
      try FileManager.default.createDirectory(
        at: home.appending(path: ".claude-personal/projects"), withIntermediateDirectories: true)
    }

    /// Grok Build's allowance, as its live probe would read it: the accounts stage's row.
    static func grokUsage(at now: Date) -> GrokUsage {
      GrokUsage(
        window: UsageWindow(
          percent: 9, resetsAt: now.addingTimeInterval(4 * 86400 + 6 * 3600 + 30 * 60)),
        periodName: "weekly", plan: "SuperGrok", readAt: now.addingTimeInterval(-40))
    }

    /// Antigravity's quota buckets, as its live probe would read them.
    static func agyUsage(at now: Date) -> AgyUsage {
      func window(_ percent: Int, _ offset: TimeInterval) -> UsageWindow {
        UsageWindow(percent: percent, resetsAt: now.addingTimeInterval(offset))
      }
      return AgyUsage(
        buckets: [
          .init(id: "gemini-5h", window: window(31, 3 * 3600 + 7 * 60 + 30)),
          .init(id: "gemini-weekly", window: window(18, 6 * 86400 + 30 * 60)),
        ],
        plan: "Google AI Pro", readAt: now.addingTimeInterval(-40))
    }

    // MARK: lumen, the hero project

    private func writeLumen() throws {
      let folder = Self.projectFolder(Self.heroProject, in: home)
      try write(Lumen.packageJSON, to: "package.json", in: folder)
      try write(Lumen.readme, to: "README.md", in: folder)
      try write(Lumen.totalBefore, to: "src/checkout/total.ts", in: folder)
      try write(Lumen.totalTestBefore, to: "src/checkout/total.test.ts", in: folder)
      try write(Lumen.discounts, to: "src/checkout/discounts.ts", in: folder)
      try write(Lumen.cart, to: "src/cart/cart.ts", in: folder)
      try write(Lumen.settings, to: "src/settings/SettingsPage.tsx", in: folder)
      try write(Lumen.webhook, to: "src/payments/webhook.ts", in: folder)
      try write(Lumen.refund, to: "src/checkout/refund.ts", in: folder)
      try git(["init", "-q", "-b", "main"], in: folder)
      try commit("Add checkout totals and spring discounts", in: folder, at: "2026-11-18T16:20:00Z")
      // What the hero session changed, left uncommitted for the Changes pane.
      try write(Lumen.totalAfter, to: "src/checkout/total.ts", in: folder)
      try write(Lumen.totalTestAfter, to: "src/checkout/total.test.ts", in: folder)
      try write(Lumen.clock, to: "src/checkout/clock.ts", in: folder)

      let cwd = ProjectPath.normalize(folder)
      var hero = ClaudeLog(id: ID.flakyTest, cwd: cwd, branch: "main")
      hero.title("Fix the flaky checkout total test")
      hero.user(
        "The checkout total test fails about one run in five on CI. Find out why and fix it.",
        at: date(-11 * 60 - 20))
      hero.text(
        "I'll read the test and the code it covers first.", at: date(-11 * 60 - 14),
        tokens: (2_410, 38_200, 96))
      hero.tool(
        "Read", ["file_path": "\(cwd)/src/checkout/total.test.ts"],
        result: Lumen.numbered(Lumen.totalTestBefore), at: date(-11 * 60 - 10))
      hero.tool(
        "Grep", ["pattern": "Date.now\\(\\)", "path": "\(cwd)/src", "output_mode": "content"],
        result:
          "src/checkout/discounts.ts:15:export function springDiscount(cart: Cart, sale: Sale, today = new Date(Date.now())): number {",
        at: date(-11 * 60 - 2))
      hero.text(
        """
        Found it. `springDiscount` decides whether the sale applies from `Date.now()`, and the \
        test builds its cart with a fixed `endsAt` of today at 23:59:59. A run that crosses \
        a second boundary while the cart is built sees the sale as already over, and the \
        total comes out 10% too high.

        I'll pass the clock in, so the test can pin it.
        """, at: date(-10 * 60 - 40), tokens: (3_120, 41_900, 214))
      hero.tool(
        "Write", ["file_path": "\(cwd)/src/checkout/clock.ts", "content": Lumen.clock],
        result: "File created successfully at: src/checkout/clock.ts",
        at: date(-10 * 60 - 21))
      hero.tool(
        "Edit",
        [
          "file_path": "\(cwd)/src/checkout/total.ts",
          "old_string": Lumen.totalEditOld, "new_string": Lumen.totalEditNew,
        ],
        result: "The file src/checkout/total.ts has been updated successfully.",
        at: date(-10 * 60 - 4), id: ID.totalEdit)
      hero.tool(
        "Edit",
        [
          "file_path": "\(cwd)/src/checkout/total.test.ts",
          "old_string": Lumen.testEditOld, "new_string": Lumen.testEditNew,
        ],
        result: "The file src/checkout/total.test.ts has been updated successfully.",
        at: date(-9 * 60 - 48))
      hero.tool(
        "Bash",
        [
          "command": "pnpm vitest run src/checkout --repeat 50",
          "description": "Run the checkout tests 50 times",
        ],
        result: Lumen.testRun, at: date(-8 * 60 - 30), id: ID.testRun)
      hero.text(
        """
        **Fixed.** The test was racing the clock, not the checkout.

        - `totalFor` takes a `Clock` (`src/checkout/clock.ts`), defaulting to the system one, \
        so nothing that calls it changes.
        - The test pins the clock at 12:00 on the sale's last day, well inside the window.
        - 50 runs in a row pass, where about 10 used to fail.

        The discount code itself was right, so I left it alone.
        """, at: date(-8 * 60 - 2), tokens: (4_050, 46_300, 268), cost: 0.4187)
      try hero.write(in: home, modified: date(-8 * 60 - 2))

      var theme = ClaudeLog(id: ID.darkTheme, cwd: cwd, branch: "main")
      theme.title("Add a dark theme to Settings")
      theme.user(
        "Add a Theme picker to the Settings page: System, Light, Dark.",
        // Twenty seconds inside the minute. The file keeps milliseconds, and an offset
        // that lands on one draws the minute before.
        at: date(-2 * 3600 - 40 * 60 - 20))
      theme.tool(
        "Read", ["file_path": "\(cwd)/src/settings/SettingsPage.tsx"],
        result: Lumen.numbered(Lumen.settings), at: date(-2 * 3600 - 39 * 60))
      theme.text(
        "Added the picker under Appearance. It stores the choice and follows the system by default.",
        at: date(-2 * 3600 - 31 * 60), tokens: (1_980, 22_400, 120), cost: 0.1532)
      try theme.write(in: home, modified: date(-2 * 3600 - 31 * 60))
    }

    // MARK: Two more projects, for Home

    private func writeAtlas() throws {
      let folder = Self.projectFolder("atlas-api", in: home)
      try write("# atlas-api\n\nThe Atlas public API.\n", to: "README.md", in: folder)
      try write("module northwind.dev/atlas\n\ngo 1.25\n", to: "go.mod", in: folder)
      try git(["init", "-q", "-b", "main"], in: folder)
      try commit("Start the API", in: folder, at: "2026-11-02T09:00:00Z")
      let cwd = ProjectPath.normalize(folder)
      var pagination = ClaudeLog(id: ID.atlasPagination, cwd: cwd, branch: "main")
      pagination.title("Cursor pagination for /v2/orders")
      pagination.user("Switch /v2/orders to cursor pagination.", at: date(-26 * 60 - 10))
      pagination.text(
        "Done: `next_cursor` replaces `page`, and the old parameter still works for a release.",
        at: date(-24 * 60 - 30), tokens: (2_200, 30_100, 150), cost: 0.2911)
      try pagination.write(in: home, modified: date(-24 * 60 - 30))

      var rateLimit = ClaudeLog(id: ID.atlasRateLimit, cwd: cwd, branch: "main")
      rateLimit.title("Per-key rate limits")
      rateLimit.user(
        "Add per-key rate limits to the public endpoints.", at: date(-5 * 3600 - 20 * 60))
      rateLimit.text(
        "Each key now gets a token bucket of 600 requests a minute.",
        at: date(-5 * 3600 - 2 * 60), tokens: (1_700, 18_900, 90), cost: 0.1176)
      try rateLimit.write(in: home, modified: date(-5 * 3600 - 2 * 60))
    }

    private func writeFieldnotes() throws {
      let folder = Self.projectFolder("fieldnotes", in: home)
      try write(
        "# Fieldnotes\n\nNotes for the field, offline first.\n", to: "README.md", in: folder)
      try git(["init", "-q", "-b", "main"], in: folder)
      try commit("Start Fieldnotes", in: folder, at: "2026-10-21T14:00:00Z")
      let cwd = ProjectPath.normalize(folder)
      var sync = ClaudeLog(id: ID.fieldnotesSync, cwd: cwd, branch: "main")
      sync.title("Retry sync after the connection drops")
      sync.user("Sync gives up when the connection drops. Make it retry.", at: date(-50 * 60 - 30))
      sync.text(
        "Sync now retries with backoff, up to five minutes, and says so in the status bar.",
        at: date(-47 * 60 - 30), tokens: (2_600, 27_300, 140), cost: 0.2245)
      try sync.write(in: home, modified: date(-47 * 60 - 30))
    }

    /// Three quieter projects, one session each, so Home reads as somebody's week.
    private func writeSmallProjects() throws {
      let projects:
        [(
          name: String, id: String, title: String, prompt: String, answer: String,
          ago: TimeInterval, cost: Double
        )] = [
          (
            "pinwheel-ios", ID.pinwheel, "Haptics on the timer wheel",
            "Add a light haptic tick as the timer wheel passes each minute.",
            "Each minute mark now plays a light impact, off when Reduce Motion is on.",
            3 * 3600 + 25 * 60, 0.3318
          ),
          (
            "infra", ID.infra, "Bump the staging database to 17",
            "Upgrade the staging Postgres to 17 in the Terraform.",
            "The module now pins 17.2 and the plan replaces nothing but the parameter group.",
            26 * 3600 + 40 * 60, 0.1894
          ),
          (
            "handbook", ID.handbook, "Rewrite the onboarding page",
            "Rewrite docs/onboarding.md for people joining in their first week.",
            "Rewritten around the first three days, with the setup steps moved into a checklist.",
            3 * 86400 + 2 * 3600, 0.2763
          ),
        ]
      for project in projects {
        let folder = Self.projectFolder(project.name, in: home)
        try write("# \(project.name)\n", to: "README.md", in: folder)
        try git(["init", "-q", "-b", "main"], in: folder)
        try commit("Start \(project.name)", in: folder, at: "2026-10-01T10:00:00Z")
        var log = ClaudeLog(id: project.id, cwd: ProjectPath.normalize(folder), branch: "main")
        log.title(project.title)
        log.user(project.prompt, at: date(-project.ago - 4 * 60))
        log.text(
          project.answer, at: date(-project.ago), tokens: (2_100, 21_000, 110), cost: project.cost)
        try log.write(in: home, modified: date(-project.ago))
      }
    }

    // MARK: Agents

    /// The agents' CLIs, none of which reaches a model. `claude` answers every control
    /// request and otherwise waits, so a project's capabilities load and a resumed tab has
    /// something to talk to. `codex`, `grok` and `agy` speak JSON-RPC: each request gets the
    /// reply file named for its method (and thread or session, when there is one) under
    /// `.demo/rpc/<cli>/`, every line of it, else an empty result. A reply file can hold
    /// notifications before its response, as `session/load` sends a history.
    ///
    /// Perl, as every Mac has it with JSON::PP: `/usr/bin/sed` has no alternation, and
    /// `/usr/bin/python3` is only a shim until the command line tools are installed.
    private func writeFakeCLIs() throws {
      let claude = #"""
        #!/usr/bin/perl
        # Drakar's screenshot fixture: answers control requests, sends nothing else.
        use strict; use warnings; use JSON::PP;
        $| = 1;
        if (grep { $_ eq '--version' } @ARGV) { print "2.1.332 (Claude Code)\n"; exit 0 }
        # A resumed session answers from its own reply file, else the attention stage's.
        my ($resumed) = map { /^--resume=(.+)$/ ? $1 : () } @ARGV;
        my $script = "$ENV{HOME}/.demo/claude-reply.jsonl";
        if (defined $resumed && -f "$ENV{HOME}/.demo/claude-reply-$resumed.jsonl") {
          $script = "$ENV{HOME}/.demo/claude-reply-$resumed.jsonl";
        }
        my $replied = 0;
        while (my $line = <STDIN>) {
          my $message = eval { decode_json($line) } or next;
          if (($message->{type} // '') eq 'user' && !$replied++) {
            # The scripted turn, once: what the stage's session shows.
            if (open my $reply, '<', $script) { print while <$reply> }
            next;
          }
          next unless ($message->{type} // '') eq 'control_request';
          print encode_json({ type => 'control_response', response => {
            subtype => 'success', request_id => $message->{request_id}, response => {} } }), "\n";
        }

        """#
      let rpc = #"""
        #!/usr/bin/perl
        # Drakar's screenshot fixture: answers JSON-RPC requests from reply files.
        use strict; use warnings; use JSON::PP; use File::Basename;
        $| = 1;
        my $dir = "$ENV{HOME}/.demo/rpc/" . basename($0);
        while (my $line = <STDIN>) {
          my $message = eval { decode_json($line) } or next;
          next unless defined $message->{id} && defined $message->{method};
          (my $method = $message->{method}) =~ s{/}{_}g;
          my $params = ref $message->{params} eq 'HASH' ? $message->{params} : {};
          my $key = $params->{threadId} // $params->{sessionId} // '';
          my $id = JSON::PP->new->allow_nonref->encode($message->{id});
          my ($file) = grep { -f $_ } ("$dir/$method-$key.jsonl", "$dir/$method.jsonl");
          if ($file) {
            open my $reply, '<', $file or next;
            while (<$reply>) { s/__ID__/$id/g; print }
          } else {
            print qq({"jsonrpc":"2.0","id":$id,"result":{}}\n);
          }
        }

        """#
      for (name, script) in [("claude", claude), ("codex", rpc), ("grok", rpc), ("agy", rpc)] {
        try write(script, to: "bin/\(name)", in: home)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: home.appending(path: "bin/\(name)").path)
      }
    }

    /// What the fake `codex` or `grok` answers to `method`, for one thread or session, or for
    /// any (`key` nil) when the request names neither.
    private func reply(_ cli: String, _ method: String, key: String?, lines: [String]) throws {
      let name = method.replacingOccurrences(of: "/", with: "_") + (key.map { "-\($0)" } ?? "")
      try write(
        lines.joined(separator: "\n") + "\n", to: ".demo/rpc/\(cli)/\(name).jsonl", in: home)
    }

    /// A JSON-RPC answer line, its id filled in by the fake CLI. `jsonrpc` for Grok's ACP;
    /// Codex's app-server leaves it out.
    private func response(_ result: [String: Any], jsonrpc: Bool = false) -> String {
      var line: [String: Any] = ["id": "__ID__", "result": result]
      if jsonrpc { line["jsonrpc"] = "2.0" }
      return json(line).replacingOccurrences(of: "\"__ID__\"", with: "__ID__")
    }

    /// The turn the fake `claude` streams when the attention stage's prompt arrives: a word,
    /// a migration command, and the permission request for it, left unanswered.
    private func writeAttentionReply() throws {
      let cwd = ProjectPath.normalize(Self.projectFolder(Self.heroProject, in: home))
      let session = ID.migrate
      let command = "pnpm db:migrate --env staging"
      let toolID = "toolu_01DemoMigrate"
      let lines: [[String: Any]] = [
        [
          "type": "system", "subtype": "init", "cwd": cwd, "session_id": session,
          "model": "claude-opus-5-5", "permissionMode": "default",
          "claude_code_version": "2.1.332", "tools": ["Bash", "Edit", "Read"],
          "mcp_servers": [] as [Any], "uuid": "\(session.dropLast(12))000000000901",
        ],
        [
          "type": "assistant", "parent_tool_use_id": NSNull(), "session_id": session,
          "uuid": "\(session.dropLast(12))000000000902",
          "message": [
            "model": "claude-opus-5-5", "id": "msg_demo_migrate_1", "type": "message",
            "role": "assistant", "stop_reason": NSNull(),
            "content": [
              [
                "type": "text",
                "text": """
                The migration adds `orders.fulfilled_at` and backfills it from the shipment log, \
                about 40,000 rows. It is reversible with `db:rollback`. Running it against staging now.
                """,
              ]
            ],
            "usage": [
              "input_tokens": 1_850, "cache_read_input_tokens": 24_100,
              "cache_creation_input_tokens": 0, "output_tokens": 120,
            ],
          ],
        ],
        [
          "type": "assistant", "parent_tool_use_id": NSNull(), "session_id": session,
          "uuid": "\(session.dropLast(12))000000000903",
          "message": [
            "model": "claude-opus-5-5", "id": "msg_demo_migrate_1", "type": "message",
            "role": "assistant", "stop_reason": NSNull(),
            "content": [
              [
                "type": "tool_use", "id": toolID, "name": "Bash",
                "input": [
                  "command": command, "description": "Run the orders migration on staging",
                ],
              ]
            ],
          ],
        ],
        [
          "type": "control_request", "request_id": "demo-permission-1",
          "request": [
            "subtype": "can_use_tool", "tool_name": "Bash", "display_name": "Bash",
            "input": ["command": command, "description": "Run the orders migration on staging"],
            "description": "Run the orders migration on staging", "tool_use_id": toolID,
            "permission_suggestions": [
              [
                "type": "addRules", "behavior": "allow", "destination": "localSettings",
                "rules": [["toolName": "Bash", "ruleContent": "pnpm db:migrate:*"]],
              ]
            ],
          ],
        ],
      ]
      try write(
        lines.map(json).joined(separator: "\n") + "\n", to: ".demo/claude-reply.jsonl", in: home)
    }

    // MARK: Review and move

    /// The review stages: Codex, asked to review the hero's work, opens a thread, reads the
    /// diff, searches for the function the fix changed and finds a caller it missed. Sent
    /// back (the reviewed stage), Claude Code takes the finding and fixes it.
    private func writeReview() throws {
      let cwd = ProjectPath.normalize(Self.projectFolder(Self.heroProject, in: home))
      let thread = ID.reviewThread
      let turn = "019a7c2e-6a10-7c31-8d4f-0b2c3d4e5f60"
      // Signed in, or the session says Codex is not and never opens a thread.
      try reply(
        "codex", "account/read", key: nil,
        lines: [
          response([
            "account": ["type": "chatgpt", "email": "sam@northwind.dev", "planType": "pro"],
            "requiresOpenaiAuth": true,
          ])
        ])
      try reply(
        "codex", "thread/start", key: nil,
        lines: [response(["thread": ["id": thread, "cwd": cwd, "name": ""]])])
      func notification(_ method: String, _ params: [String: Any]) -> String {
        var params = params
        params["threadId"] = thread
        params["turnId"] = turn
        return json(["method": method, "params": params])
      }
      func completed(_ item: [String: Any]) -> String {
        notification("item/completed", ["item": item])
      }
      try reply(
        "codex", "turn/start", key: thread,
        lines: [
          response(["turn": ["id": turn, "status": "inProgress", "items": [] as [Any]]]),
          notification("turn/started", ["turn": ["id": turn, "status": "inProgress"]]),
          completed([
            "type": "agentMessage", "id": "review-msg-1", "phase": "commentary",
            "text":
              "I'll check the fix, then every other caller of `springDiscount` for the same race.",
          ]),
          completed([
            "type": "commandExecution", "id": "review-exec-1",
            "command": "/bin/zsh -lc 'rg -n \"springDiscount\\(\" src'",
            "cwd": cwd, "source": "agent", "status": "completed", "exitCode": 0,
            "commandActions": [
              [
                "type": "search", "command": "rg -n \"springDiscount\\(\" src",
                "query": "springDiscount(", "path": "src",
              ]
            ],
            "aggregatedOutput": """
            src/checkout/discounts.ts:15:export function springDiscount(cart: Cart, sale: Sale, today = new Date(Date.now())): number {
            src/checkout/total.ts:11:  const discount = springDiscount(cart, sale, clock.now());
            src/checkout/refund.ts:12:  const discount = springDiscount(order.cart, order.sale);

            """,
          ]),
          completed([
            "type": "agentMessage", "id": "review-msg-2", "phase": "final_answer",
            "text": """
            Verdict: sound with changes. The clock fix is right, and the test is now \
            deterministic, but one caller still reads the time itself.

            1. [medium] `refundFor` calls `springDiscount` without a time, at \
            `src/checkout/refund.ts:12`, so it reads `Date.now()`. A refund issued after \
            the sale ends takes back the full price, not what the customer paid. Fix: pass \
            `order.placedAt`.
            """,
          ]),
          notification(
            "turn/completed", ["turn": ["id": turn, "status": "completed", "durationMs": 41_200]]),
        ])

      // Claude Code's turn when the review comes back: it agrees and fixes the refund.
      let session = ID.flakyTest
      let prefix = String(session.dropLast(12))
      let toolID = ID.refundEdit
      func assistant(_ n: Int, _ content: [String: Any], stop: Any = NSNull()) -> [String: Any] {
        [
          "type": "assistant", "parent_tool_use_id": NSNull(), "session_id": session,
          "uuid": "\(prefix)00000000091\(n)",
          "message": [
            "model": "claude-opus-5-5", "id": "msg_demo_review_\(n)", "type": "message",
            "role": "assistant", "stop_reason": stop, "content": [content],
            "usage": [
              "input_tokens": 1_240, "cache_read_input_tokens": 48_900,
              "cache_creation_input_tokens": 0, "output_tokens": 140,
            ],
          ],
        ]
      }
      let lines: [[String: Any]] = [
        [
          "type": "system", "subtype": "init", "cwd": cwd, "session_id": session,
          "model": "claude-opus-5-5", "permissionMode": "default",
          "claude_code_version": "2.1.332", "tools": ["Bash", "Edit", "Read"],
          "mcp_servers": [] as [Any], "uuid": "\(prefix)000000000910",
        ],
        assistant(
          1,
          [
            "type": "text",
            "text": """
            Codex is right: a refund should price the discount when the order was placed, \
            not when it is refunded. I'll pass `order.placedAt`.
            """,
          ]),
        assistant(
          2,
          [
            "type": "tool_use", "id": toolID, "name": "Edit",
            "input": [
              "file_path": "\(cwd)/src/checkout/refund.ts",
              "old_string": Lumen.refundEditOld, "new_string": Lumen.refundEditNew,
            ],
          ], stop: "tool_use"),
        [
          "type": "user", "parent_tool_use_id": NSNull(), "session_id": session,
          "uuid": "\(prefix)000000000913",
          "message": [
            "role": "user",
            "content": [
              [
                "tool_use_id": toolID, "type": "tool_result", "is_error": false,
                "content": "The file src/checkout/refund.ts has been updated successfully.",
              ]
            ],
          ],
        ],
        assistant(
          4,
          [
            "type": "text",
            "text": """
            **Done.** Refunds now use the discount the order was charged at, and the 50 runs \
            still pass.
            """,
          ], stop: "end_turn"),
        [
          "type": "result", "subtype": "success", "is_error": false, "session_id": session,
          "duration_ms": 18_400, "duration_api_ms": 15_900, "num_turns": 2,
          "result": "Done. Refunds now use the discount the order was charged at.",
          "total_cost_usd": 0.0911, "uuid": "\(prefix)000000000915",
          "usage": [
            "input_tokens": 1_240, "cache_read_input_tokens": 48_900,
            "cache_creation_input_tokens": 0, "output_tokens": 310,
          ],
        ],
      ]
      try write(
        lines.map(json).joined(separator: "\n") + "\n",
        to: ".demo/claude-reply-\(session).jsonl", in: home)
    }

    /// The moved stage: Grok Build, handed the dark theme session, opens a session, reads the
    /// hand-over and writes the dark palette the picker switches to.
    private func writeMove() throws {
      let cwd = ProjectPath.normalize(Self.projectFolder(Self.heroProject, in: home))
      let session = ID.movedTheme
      try reply(
        "grok", "session/new", key: nil,
        lines: [response(["sessionId": session], jsonrpc: true)])
      func update(_ update: [String: Any]) -> String {
        json([
          "jsonrpc": "2.0", "method": "session/update",
          "params": ["sessionId": session, "update": update],
        ])
      }
      let path = "\(cwd)/src/settings/theme.css"
      try reply(
        "grok", "session/prompt", key: session,
        lines: [
          update([
            "sessionUpdate": "agent_message_chunk",
            "content": [
              "type": "text",
              "text": """
              Picking up from Claude Code: the Theme picker is in and stores the choice. \
              What is missing is the dark palette it switches to.
              """,
            ],
          ]),
          update([
            "sessionUpdate": "tool_call", "toolCallId": ID.themeWrite,
            "title": "src/settings/theme.css", "kind": "edit", "status": "completed",
            "_meta": ["x.ai/tool": ["name": "write_file"]],
            "rawInput": ["Path": path, "Content": Lumen.themeCSS],
            "locations": [["path": path]],
            "content": [["type": "diff", "path": path, "newText": Lumen.themeCSS]],
          ]),
          update([
            "sessionUpdate": "agent_message_chunk",
            "content": [
              "type": "text",
              "text": """


              **Dark is wired up.** The palette lives in `src/settings/theme.css`; Dark applies \
              it, and System follows the Mac's appearance.
              """,
            ],
          ]),
          response(["stopReason": "end_turn"], jsonrpc: true),
        ])
    }

    // MARK: Codex and Grok Build

    /// A Codex review of the webhook handler, in lumen: its thread in Codex's state
    /// database (which lists it), a rollout file (which must exist), and what the fake
    /// `codex app-server` answers when the tab reads its history.
    private func writeCodex() throws {
      let codex = home.appending(path: ".codex")
      let cwd = ProjectPath.normalize(Self.projectFolder(Self.heroProject, in: home))
      let rollout = codex.appending(
        path: "sessions/2026/11/29/rollout-2026-11-29T09-00-00-\(ID.webhook).jsonl")
      // The limits Codex logged with the review's last turn: the account picker's Codex row.
      let limits: [String: Any] = [
        "timestamp": iso(date(-33 * 60 - 50)), "type": "event_msg",
        "payload": [
          "type": "token_count",
          "rate_limits": [
            "primary": [
              "used_percent": 23, "window_minutes": 300,
              "resets_at": date(3 * 3600 + 26 * 60 + 30).timeIntervalSince1970.rounded(),
            ],
            "secondary": [
              "used_percent": 47, "window_minutes": 10080,
              "resets_at": date(2 * 86400 + 9 * 3600 + 30 * 60).timeIntervalSince1970.rounded(),
            ],
            "plan_type": "pro",
          ],
        ],
      ]
      try write(
        json(["type": "session_meta", "payload": ["id": ID.webhook, "cwd": cwd]]) + "\n"
          + json(limits) + "\n",
        to: String(
          rollout.path(percentEncoded: false).dropFirst(home.path(percentEncoded: false).count)),
        in: home)
      let updated = date(-34 * 60 - 20).timeIntervalSince1970
      let sql = """
        CREATE TABLE threads (id TEXT PRIMARY KEY, cwd TEXT, rollout_path TEXT, name TEXT,
          title TEXT, updated_at REAL, archived INTEGER DEFAULT 0, source TEXT);
        INSERT INTO threads VALUES ('\(ID.webhook)', '\(cwd)', '\(rollout.path(percentEncoded: false))',
          '', 'Review the payment webhook', \(updated), 0, '"cli"');
        """
      try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
      try run(
        "/usr/bin/sqlite3",
        [codex.appending(path: "state_5.sqlite").path(percentEncoded: false), sql])

      // Twenty seconds inside the minute. `startedAtMs` keeps milliseconds, and an offset
      // that lands on one draws 1:23 one run and 1:24 the next.
      let start = Int(date(-36 * 60 - 20).timeIntervalSince1970 * 1000)
      func item(_ offset: Int, _ item: [String: Any]) -> [String: Any] {
        [
          "turnId": "turn-1", "startedAtMs": start + offset * 1000,
          "completedAtMs": start + offset * 1000 + 800, "item": item,
        ]
      }
      let items: [[String: Any]] = [
        item(
          0,
          [
            "type": "userMessage", "id": "user-1",
            "content": [
              [
                "type": "text", "text_elements": [] as [Any],
                "text":
                  "Review src/payments/webhook.ts. Could a retried event charge a customer twice?",
              ]
            ],
          ]),
        item(
          4,
          [
            "type": "agentMessage", "id": "msg-1", "phase": "commentary",
            "text": "I'll read the handler and how it records the events it has seen.",
          ]),
        item(
          9,
          [
            "type": "commandExecution", "id": "exec-1",
            "command": "/bin/zsh -lc 'rg -n \"event.id\" src/payments'",
            "cwd": cwd, "source": "agent", "status": "completed", "exitCode": 0,
            "commandActions": [
              [
                "type": "search", "command": "rg -n \"event.id\" src/payments", "query": "event.id",
                "path": "src/payments",
              ]
            ],
            "aggregatedOutput":
              "src/payments/webhook.ts:18:  if (await wasSeen(event.id)) return ok();\nsrc/payments/webhook.ts:28:  await markSeen(event.id);\n",
          ]),
        item(
          14,
          [
            "type": "commandExecution", "id": "exec-2",
            "command": "/bin/zsh -lc \"sed -n '17,30p' src/payments/webhook.ts\"",
            "cwd": cwd, "source": "agent", "status": "completed", "exitCode": 0,
            "commandActions": [
              [
                "type": "read", "command": "sed -n '17,30p' src/payments/webhook.ts",
                "name": "webhook.ts", "path": "src/payments/webhook.ts",
              ]
            ],
            "aggregatedOutput": Lumen.webhookExcerpt,
          ]),
        item(
          21,
          [
            "type": "agentMessage", "id": "msg-2", "phase": "final_answer",
            "text": """
            **Yes, one path can double-charge.** `handle()` checks `wasSeen(event.id)` on line 18 \
            but only calls `markSeen` on line 28, after `capturePayment`. Two deliveries of the same \
            event that arrive together both pass the check.

            1. Record the event first, in the same transaction, with a unique key on `event.id`.
            2. Pass `event.id` as Stripe's idempotency key to `capturePayment`, so a second capture \
            is refused by Stripe even if the first guard is bypassed.
            3. Return 200 for a duplicate, or Stripe keeps retrying it.

            Nothing else in the handler writes money. The refund path already does both.
            """,
          ]),
      ]
      try reply(
        "codex", "thread/read", key: ID.webhook,
        lines: [
          json([
            "id": "__ID__",
            "result": ["thread": ["id": ID.webhook, "name": "Review the payment webhook"]],
          ])
          .replacingOccurrences(of: "\"__ID__\"", with: "__ID__")
        ])
      try reply(
        "codex", "thread/items/list", key: ID.webhook,
        lines: [
          json([
            "id": "__ID__",
            "result": ["data": items, "nextCursor": NSNull(), "backwardsCursor": NSNull()],
          ])
          .replacingOccurrences(of: "\"__ID__\"", with: "__ID__")
        ])
    }

    /// A Grok Build session migrating date helpers, in lumen: its summary file (which lists
    /// it) and the history the fake `grok agent stdio` sends on `session/load`.
    private func writeGrok() throws {
      let cwd = ProjectPath.normalize(Self.projectFolder(Self.heroProject, in: home))
      let summary: [String: Any] = [
        "info": ["id": ID.migration, "cwd": cwd],
        "generated_title": "Move date helpers to Temporal",
        "last_active_at": iso(date(-1 * 3600 - 12 * 60)),
      ]
      try write(json(summary), to: ".grok/sessions/lumen/\(ID.migration)/summary.json", in: home)
      func update(_ update: [String: Any]) -> String {
        json([
          "jsonrpc": "2.0", "method": "session/update",
          "params": ["sessionId": ID.migration, "update": update],
        ])
      }
      try reply(
        "grok", "session/load", key: ID.migration,
        lines: [
          update(["sessionUpdate": "session_info_update", "title": "Move date helpers to Temporal"]
          ),
          update([
            "sessionUpdate": "user_message_chunk",
            "content": [
              "type": "text",
              "text": "Move src/dates to Temporal and keep the formatting tests passing.",
            ],
          ]),
          update([
            "sessionUpdate": "agent_message_chunk",
            "content": [
              "type": "text",
              "text":
                "Moved the three helpers to `Temporal.PlainDate`. The formatting tests pass unchanged.",
            ],
          ]),
          json(["jsonrpc": "2.0", "id": "__ID__", "result": [:] as [String: Any]])
            .replacingOccurrences(of: "\"__ID__\"", with: "__ID__"),
        ])
    }

    // MARK: Git

    private func git(_ arguments: [String], in folder: URL, date: String? = nil) throws {
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/git")
      process.arguments = arguments
      process.currentDirectoryURL = folder
      var environment = [
        "HOME": home.path(percentEncoded: false), "GIT_CONFIG_NOSYSTEM": "1",
        "PATH": "/usr/bin:/bin",
        "GIT_AUTHOR_NAME": "Sam Rivera", "GIT_AUTHOR_EMAIL": "sam@northwind.dev",
        "GIT_COMMITTER_NAME": "Sam Rivera", "GIT_COMMITTER_EMAIL": "sam@northwind.dev",
      ]
      if let date {
        environment["GIT_AUTHOR_DATE"] = date
        environment["GIT_COMMITTER_DATE"] = date
      }
      process.environment = environment
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw CocoaError(
          .executableLoad,
          userInfo: [NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " ")) failed"])
      }
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(filePath: executable)
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw CocoaError(
          .executableLoad, userInfo: [NSLocalizedDescriptionKey: "\(executable) failed"])
      }
    }

    private func commit(_ message: String, in folder: URL, at date: String) throws {
      try git(["add", "-A"], in: folder)
      try git(["commit", "-q", "-m", message], in: folder, date: date)
    }

    // MARK: Claude Code transcripts

    /// One Claude Code transcript, in the lines Claude Code writes to its JSONL file.
    struct ClaudeLog {
      let id: String
      let cwd: String
      let branch: String
      private(set) var lines: [[String: Any]] = []
      private var counter = 0
      private var parent: String?
      private var cost = 0.0

      init(id: String, cwd: String, branch: String) {
        self.id = id
        self.cwd = cwd
        self.branch = branch
      }

      private mutating func uuid() -> String {
        counter += 1
        // The session's own prefix, so two transcripts never share a message id.
        return String(id.dropLast(12)) + String(format: "%012d", counter)
      }

      private mutating func append(_ type: String, _ fields: [String: Any], at date: Date) {
        let uuid = uuid()
        var line = fields
        line["type"] = type
        line["uuid"] = uuid
        line["parentUuid"] = parent ?? NSNull()
        line["isSidechain"] = false
        line["timestamp"] = iso(date)
        line["cwd"] = cwd
        line["sessionId"] = id
        line["version"] = "2.1.332"
        line["gitBranch"] = branch
        lines.append(line)
        parent = uuid
      }

      mutating func title(_ title: String) {
        lines.append(["type": "ai-title", "aiTitle": title, "sessionId": id])
      }

      mutating func user(_ text: String, at date: Date) {
        append("user", ["message": ["role": "user", "content": text]], at: date)
        lines.append(["type": "last-prompt", "lastPrompt": text, "sessionId": id])
      }

      /// `tokens`: input, cache read, output.
      mutating func text(
        _ text: String, at date: Date, tokens: (Int, Int, Int), cost: Double? = nil
      ) {
        let message: [String: Any] = [
          "model": "claude-opus-5-5", "id": "msg_\(uuid())", "type": "message",
          "role": "assistant", "content": [["type": "text", "text": text]],
          "stop_reason": "end_turn",
          "usage": [
            "input_tokens": tokens.0, "cache_read_input_tokens": tokens.1,
            "cache_creation_input_tokens": 0, "output_tokens": tokens.2,
          ],
        ]
        append("assistant", ["message": message], at: date)
        if let cost {
          lines.append(["type": "cost-state", "sessionId": id, "totalCostUSD": cost])
        }
      }

      mutating func tool(
        _ name: String, _ input: [String: Any], result: String, at date: Date, id: String? = nil
      ) {
        let generated = "toolu_" + uuid().replacingOccurrences(of: "-", with: "")
        let toolID = id ?? generated
        let message: [String: Any] = [
          "model": "claude-opus-5-5", "id": "msg_\(uuid())", "type": "message",
          "role": "assistant",
          "content": [["type": "tool_use", "id": toolID, "name": name, "input": input]],
          "stop_reason": "tool_use",
        ]
        append("assistant", ["message": message], at: date)
        var user: [String: Any] = [
          "message": [
            "role": "user",
            "content": [
              ["tool_use_id": toolID, "type": "tool_result", "content": result, "is_error": false]
            ],
          ]
        ]
        if name == "Bash" {
          user["toolUseResult"] = [
            "stdout": result, "stderr": "", "interrupted": false, "isImage": false,
          ]
        }
        append("user", user, at: date.addingTimeInterval(2))
      }

      /// Into Claude Code's folder for `cwd` under `home`, dated `modified`.
      func write(in home: URL, modified: Date) throws {
        let folderName = String(
          cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let folder = home.appending(path: ".claude/projects/\(folderName)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(id).jsonl")
        let text = lines.map(json).joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes(
          [.modificationDate: modified], ofItemAtPath: file.path(percentEncoded: false))
      }
    }
  }

  nonisolated private func iso(_ date: Date) -> String {
    Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
  }

  nonisolated private func json(_ object: Any) -> String {
    let data = try? JSONSerialization.data(
      withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
  }

#endif
