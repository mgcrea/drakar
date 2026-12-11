import AppKit
import DrakarKit
import DrakarMCP
import Foundation

/// `drakar_open_file`: a file shown in a window's editor, as a link in the transcript opens
/// it, with what the agent asked for selected.
extension SessionMCPSource {
  func openFile(_ request: OpenFileRequest) async throws -> OpenedFile {
    try await openFileOnMain(request)
  }

  @MainActor private func openFileOnMain(_ request: OpenFileRequest) throws -> OpenedFile {
    let path = request.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
      throw SessionError("There is no file at \(path) on this Mac.")
    }
    guard !isDirectory.boolValue else {
      throw SessionError("\(path) is a folder: name a file in it.")
    }
    guard let workspace = Self.workspace(showing: path) else {
      throw SessionError("No Drakar window is open on this Mac to show \(path) in.")
    }
    guard let document = workspace.open(URL(filePath: path)) else {
      if let problem = workspace.problem {
        workspace.problem = nil
        throw SessionError(problem)
      }
      // A file no text view shows went to its own app.
      return OpenedFile(path: path, window: nil)
    }
    let (range, selected, notFound) = Self.selection(request.selection, in: document)
    if let range { document.select(NSRange(location: range.lowerBound, length: range.count)) }
    if request.bringForward { workspace.window?.orderFrontRegardless() }
    return OpenedFile(
      path: document.path, window: workspace.tree.root, selected: selected, notFound: notFound)
  }

  /// The window of this Mac whose folder holds `path`, the most recently used first, or else
  /// the one used last; a runner's window shows none of this Mac's files.
  @MainActor static func workspace(showing path: String) -> Workspace? {
    let local = Workspace.all.filter { $0.runner == nil }
    return local.first { path.hasPrefix($0.tree.root + "/") } ?? local.first
  }

  /// The range to select, how the answer names it, and what was asked and not found.
  @MainActor private static func selection(
    _ selection: OpenFileRequest.Selection?, in document: EditorDocument
  ) -> (range: Range<Int>?, selected: String?, notFound: String?) {
    let text = document.storage.string
    switch selection {
    case nil:
      return (nil, nil, nil)
    case .lines(let first, let last):
      guard let range = OpenFile.lines(first, through: last, in: text) else {
        let count = OpenFile.lineCount(in: text)
        return (nil, nil, "It has \(count) line\(count == 1 ? "" : "s"): nothing selected.")
      }
      return (range, first == last ? "line \(first)" : "lines \(first)–\(last)", nil)
    case .text(let start, let end):
      let open = OpenFile(filePath: document.path, startText: start, endText: end)
      guard let range = open.selection(in: text).range else {
        return (nil, nil, "\"\(start)\" is not in it: nothing selected.")
      }
      guard let end else { return (range, "\"\(start)\"", nil) }
      guard !range.isEmpty else {
        return (range, nil, "\"\(end)\" is not after \"\(start)\": the caret is at its start.")
      }
      return (range, "from \"\(start)\" through \"\(end)\"", nil)
    }
  }
}
