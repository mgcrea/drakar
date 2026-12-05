import Foundation

/// Why a session was not moved.
public enum SkipReason: Sendable, Equatable {
  /// The target account already holds a transcript with this id.
  case alreadyThere
  /// A Drakar window is running a turn in it or waiting on a permission.
  case busy
  /// Open in another process: "VS Code", "a terminal", "the Claude app", "another app".
  case runningElsewhere(String)
}

public enum MoveOutcome: Sendable, Equatable {
  case moved
  case skipped(SkipReason)
  case failed(String)
}

/// Moves one session's files from one account's directory to another's
/// (`docs/superpowers/specs/2026-10-04-move-sessions-design.md`). A session belongs to the
/// account whose `projects` holds its transcript, so the transcript goes last: a move cut
/// short leaves the session where it was, and moving it again finishes.
public enum SessionMover {
  /// Where `transcript` lands under `target`: the same `projects/<folder name>/<id>.jsonl`,
  /// the folder name reused as the source has it, never encoded again from a path.
  public static func destination(of transcript: URL, to target: ClaudeAccount) -> URL {
    target.directory.appending(path: "projects", directoryHint: .isDirectory)
      .appending(
        path: transcript.deletingLastPathComponent().lastPathComponent, directoryHint: .isDirectory
      )
      .appending(path: transcript.lastPathComponent)
  }

  /// Nothing is overwritten: a transcript already at the target skips the session, and a
  /// sidecar already there is left beside the source's.
  public static func move(
    transcript: URL, from source: ClaudeAccount, to target: ClaudeAccount,
    fileManager: FileManager = .default
  ) -> MoveOutcome {
    func exists(_ url: URL) -> Bool {
      fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }
    guard exists(target.directory) else {
      return .failed(
        String(localized: "\(target.directory.path(percentEncoded: false)) no longer exists."))
    }
    let destination = destination(of: transcript, to: target)
    guard !exists(destination) else { return .skipped(.alreadyThere) }
    let id = transcript.deletingPathExtension().lastPathComponent
    let sidecars = [
      (transcript.deletingPathExtension(), destination.deletingPathExtension()),
      (
        source.directory.appending(path: "file-history").appending(path: id),
        target.directory.appending(path: "file-history").appending(path: id)
      ),
      (
        source.directory.appending(path: "session-env").appending(path: id),
        target.directory.appending(path: "session-env").appending(path: id)
      ),
    ]
    do {
      for (from, to) in sidecars where exists(from) && !exists(to) {
        try fileManager.createDirectory(
          at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: from, to: to)
      }
      try fileManager.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fileManager.moveItem(at: transcript, to: destination)
      return .moved
    } catch {
      return .failed(error.localizedDescription)
    }
  }
}

/// Moves one Claude Code session's files to another folder's, on the same account: its
/// transcript and its `<id>/` sidecar (subagents, tool results) from
/// `projects/<old folder name>/` to `projects/<new folder name>/`, with every `"cwd"` that
/// named `from` naming `to`, as `--fork-session` started there writes its copy (checked on
/// 2.1.335). `file-history` and `session-env` are kept by id under the account, so they
/// stay. The CLI finds a session by id in any folder; Drakar lists it by the folder and by
/// the first `cwd` in it, which is why both change.
public enum SessionFolderMover {
  /// Where `transcript` lands for a session working in `cwd` from now on.
  public static func destination(of transcript: URL, in account: ClaudeAccount, cwd: String)
    -> URL
  {
    account.directory.appending(path: "projects", directoryHint: .isDirectory)
      .appending(
        path: ProjectPath.transcriptFolderName(for: cwd), directoryHint: .isDirectory
      )
      .appending(path: transcript.lastPathComponent)
  }

  /// Nothing is overwritten: a transcript already there skips the session. The transcript
  /// goes last, written whole before its source goes, and a sidecar moved before a failure
  /// goes back, so a move cut short leaves the session where it was. Paths into the sidecar
  /// (a large output saved to `<id>/tool-results/`, which the agent may read again) follow
  /// it.
  public static func move(
    transcript: URL, in account: ClaudeAccount, from oldCwd: String, to newCwd: String,
    fileManager: FileManager = .default
  ) -> MoveOutcome {
    func exists(_ url: URL) -> Bool {
      fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }
    let destination = destination(of: transcript, in: account, cwd: newCwd)
    guard destination.standardizedFileURL != transcript.standardizedFileURL else {
      return .skipped(.alreadyThere)
    }
    guard !exists(destination) else { return .skipped(.alreadyThere) }
    guard exists(transcript) else {
      return .failed(
        String(localized: "\(transcript.path(percentEncoded: false)) no longer exists."))
    }
    let sidecar = transcript.deletingPathExtension()
    let sidecarDestination = destination.deletingPathExtension()
    let replacements = [
      (field(oldCwd), field(newCwd)),
      (
        sidecar.path(percentEncoded: false) + "/",
        sidecarDestination.path(percentEncoded: false) + "/"
      ),
    ]
    // The sidecar is rewritten as a copy and swapped in only once whole.
    let staging = destination.deletingLastPathComponent()
      .appending(path: ".\(sidecar.lastPathComponent).moving", directoryHint: .isDirectory)
    var sidecarMoved = false
    do {
      try fileManager.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      if exists(sidecar), !exists(sidecarDestination) {
        try? fileManager.removeItem(at: staging)
        try fileManager.copyItem(at: sidecar, to: staging)
        let files = fileManager.enumerator(at: staging, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
          if file.pathExtension == "jsonl" {
            try rewrite(file, to: file, replacing: replacements)
          }
        }
        try fileManager.moveItem(at: staging, to: sidecarDestination)
        sidecarMoved = true
      }
      try rewrite(transcript, to: destination, replacing: replacements)
      try fileManager.removeItem(at: transcript)
      if sidecarMoved { try? fileManager.removeItem(at: sidecar) }
      return .moved
    } catch {
      try? fileManager.removeItem(at: staging)
      if sidecarMoved { try? fileManager.removeItem(at: sidecarDestination) }
      // Still in place: any copy written at the destination goes.
      if exists(transcript) { try? fileManager.removeItem(at: destination) }
      return .failed(error.localizedDescription)
    }
  }

  private static func rewrite(_ source: URL, to target: URL, replacing pairs: [(String, String)])
    throws
  {
    var data = try Data(contentsOf: source)
    for (old, new) in pairs { data = replacing(old, with: new, in: data) }
    try data.write(to: target, options: .atomic)
  }

  /// `data` with each `"cwd":"<from>"` a `"cwd":"<to>"`, the paths written as the CLI's JSON
  /// writes them. Any other `cwd` (a worktree the session went into) stays.
  public static func replacingCwd(in data: Data, from oldCwd: String, to newCwd: String) -> Data {
    replacing(field(oldCwd), with: field(newCwd), in: data)
  }

  static func replacing(_ oldText: String, with newText: String, in data: Data) -> Data {
    let old = Data(oldText.utf8)
    let new = Data(newText.utf8)
    guard old != new, !old.isEmpty else { return data }
    var result = Data()
    result.reserveCapacity(data.count)
    var start = data.startIndex
    while let found = data.range(of: old, in: start..<data.endIndex) {
      result.append(data[start..<found.lowerBound])
      result.append(new)
      start = found.upperBound
    }
    result.append(data[start..<data.endIndex])
    return result
  }

  /// `"cwd":"<path>"`, escaped as `JSON.stringify` escapes: quotes and backslashes, control
  /// characters, and nothing else (no `\/`, no `\u` for letters).
  static func field(_ path: String) -> String {
    var escaped = ""
    for scalar in path.unicodeScalars {
      switch scalar {
      case "\"": escaped += "\\\""
      case "\\": escaped += "\\\\"
      case "\n": escaped += "\\n"
      case "\r": escaped += "\\r"
      case "\t": escaped += "\\t"
      case "\u{08}": escaped += "\\b"
      case "\u{0C}": escaped += "\\f"
      case _ where scalar.value < 0x20:
        escaped += String(format: "\\u%04x", scalar.value)
      default: escaped.unicodeScalars.append(scalar)
      }
    }
    return "\"cwd\":\"\(escaped)\""
  }
}
