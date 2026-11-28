import Foundation

/// The command line Drakar starts `claude` with: the arguments the VS Code extension passes
/// to its bundled binary (`docs/claude-stream-json.md`, "Spawning").
public struct ClaudeCommand: Sendable, Equatable {
  /// Continue an existing session instead of starting one.
  public var resumeSessionID: String?
  /// A model id or alias; nil leaves the user's configured default.
  public var model: String?
  /// `default`, `acceptEdits`, `plan` or `bypassPermissions`; nil leaves the default.
  public var permissionMode: String?
  /// `low` to `max`, as the model's `supportedEffortLevels` list them; nil leaves the user's
  /// `effortLevel`, else the model's own.
  public var effort: String?
  /// `--allow-dangerously-skip-permissions`: Bypass permissions can be switched to later,
  /// without the session starting in it.
  public var allowsBypass = false
  /// Stream text as it is written rather than block by block.
  public var includesPartialMessages = true
  /// `summarized` makes thinking arrive as text; without it the CLI sends thinking blocks
  /// with the text withheld (checked against 2.1.288). The extension passes `summarized`.
  public var thinkingDisplay: String? = "summarized"
  /// With `resumeSessionID`: continue a copy under a new id, leaving the original to
  /// whoever has it open.
  public var forksSession = false
  /// With `resumeSessionID` and `forksSession`: the fork keeps the conversation up to and
  /// including this message uuid (`ResumePoint.after`) and drops the rest.
  public var resumeSessionAt: String?
  /// The session's name (`custom-title`), for a new session or a fork: the CLI records it
  /// as `/rename` would.
  public var name: String?
  /// `--disallowedTools`: tools the model may not call at all (a reviewer's write tools).
  public var disallowedTools: [String] = []
  /// `--settings`: a JSON object laid over the user's settings for this process alone (a
  /// reviewer's sandbox, `reviewerSettings(folder:)`).
  public var settings: String?
  /// Appended as given, after everything else.
  public var extraArguments: [String] = []

  public init(
    resumeSessionID: String? = nil, model: String? = nil, permissionMode: String? = nil,
    includesPartialMessages: Bool = true, extraArguments: [String] = []
  ) {
    self.resumeSessionID = resumeSessionID
    self.model = model
    self.permissionMode = permissionMode
    self.includesPartialMessages = includesPartialMessages
    self.extraArguments = extraArguments
  }

  /// A reviewer's sandbox: its Bash commands run unasked inside Claude Code's sandbox, which
  /// lets them write nowhere in `folder` (the sandbox's only writable place besides the
  /// temporary directory) and never runs one outside it. Read-only whatever its permission
  /// mode, so the reviewer can take its origin's (keys read from 2.1.332's settings schema:
  /// `sandbox.filesystem.denyWrite`, `allowUnsandboxedCommands`, `autoAllowBashIfSandboxed`).
  public static func reviewerSettings(folder: String) -> String {
    let settings: [String: Any] = [
      "sandbox": [
        "enabled": true,
        "autoAllowBashIfSandboxed": true,
        "allowUnsandboxedCommands": false,
        "filesystem": ["denyWrite": [folder]],
      ]
    ]
    let data = try? JSONSerialization.data(
      withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
  }

  /// What a reviewer may not call: every tool that writes a file.
  public static let writeTools = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

  public var arguments: [String] {
    // `--verbose` is required with stream-json output; `--permission-prompt-tool stdio`
    // turns permission prompts into `can_use_tool` requests Drakar answers.
    var arguments = [
      "--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
      "--permission-prompt-tool", "stdio",
    ]
    if includesPartialMessages { arguments.append("--include-partial-messages") }
    if let thinkingDisplay { arguments += ["--thinking-display", thinkingDisplay] }
    if let model { arguments += ["--model", model] }
    if let permissionMode { arguments += ["--permission-mode", permissionMode] }
    if let effort { arguments += ["--effort", effort] }
    if allowsBypass { arguments.append("--allow-dangerously-skip-permissions") }
    // One argument, comma-separated: a lone `--disallowedTools` takes every word after it.
    if !disallowedTools.isEmpty {
      arguments.append("--disallowedTools=\(disallowedTools.joined(separator: ","))")
    }
    // Two arguments: an object always starts with a brace, never read as a flag.
    if let settings { arguments += ["--settings", settings] }
    // One argument, `--resume=<id>`, as the extension passes it, so an id can never be
    // read as a flag.
    if let resumeSessionID {
      arguments.append("--resume=\(resumeSessionID)")
      if forksSession {
        arguments.append("--fork-session")
        // One argument, as the SDK passes it (both forms checked on 2.1.312).
        if let resumeSessionAt { arguments.append("--resume-session-at=\(resumeSessionAt)") }
      }
    }
    // One argument too: a name can start with a dash.
    if let name { arguments.append("--name=\(name)") }
    return arguments + extraArguments
  }
}
