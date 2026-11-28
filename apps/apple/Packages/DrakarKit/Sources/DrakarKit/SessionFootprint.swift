import Foundation

/// The files a conversation changed through its agent's own edit tools (Claude's Edit and
/// Write, Codex's file changes, Antigravity's diffs), read from its transcripts: what a
/// review of the work is scoped to when other sessions share the folder. An edit made by a
/// shell command (`sed`, a formatter, a generator) is not seen.
public struct SessionFootprint: Sendable, Equatable {
  /// Absolute, normalised paths, in the order first edited; a rename's target follows its
  /// source.
  public private(set) var paths: [String] = []
  /// Each path's edits, in the order made; a rename's target has none of its own.
  public private(set) var edits: [String: [FileEdit]] = [:]

  public var isEmpty: Bool { paths.isEmpty }

  public init() {}

  /// The edits in `transcripts`, oldest part first, subagents' included; a call that failed
  /// or was refused changed nothing. Relative paths are read from `folder`.
  public init(transcripts: [Transcript], folder: String) {
    let folder = ProjectPath.normalize(folder)
    for transcript in transcripts {
      for entry in transcript.entries {
        guard case .tool(let call) = entry.kind,
          case .fileChange(let path, let edits) = call.kind,
          call.result?.isError != true
        else { continue }
        if edits.isEmpty {
          note(Self.absolute(path, in: folder), edit: nil)
          continue
        }
        for edit in edits {
          note(Self.absolute(edit.path, in: folder), edit: edit)
          if case .move(let target, _) = edit.change {
            note(Self.absolute(target, in: folder), edit: nil)
          }
        }
      }
    }
  }

  /// The footprint's paths in `keep` only, with their edits.
  public func restricted(to keep: Set<String>) -> SessionFootprint {
    var kept = SessionFootprint()
    kept.paths = paths.filter(keep.contains)
    kept.edits = edits.filter { keep.contains($0.key) }
    return kept
  }

  /// `path` as an absolute, normalised path, a relative one read from `folder`.
  public static func absolute(_ path: String, in folder: String) -> String {
    if path.hasPrefix("/") { return ProjectPath.normalize(path) }
    if path.hasPrefix("~/") {
      return ProjectPath.normalize(NSHomeDirectory() + path.dropFirst())
    }
    return ProjectPath.normalize(folder + "/" + path)
  }

  /// `path` as a reviewer running in `folder` names it: relative below it, else absolute.
  public static func display(_ path: String, in folder: String) -> String {
    let folder = ProjectPath.normalize(folder)
    guard path != folder, ProjectPath.contains(folder, path) else { return path }
    return String(path.dropFirst(folder == "/" ? 1 : folder.count + 1))
  }

  private mutating func note(_ path: String, edit: FileEdit?) {
    if edits[path] == nil {
      paths.append(path)
      edits[path] = []
    }
    if let edit { edits[path, default: []].append(edit) }
  }
}
