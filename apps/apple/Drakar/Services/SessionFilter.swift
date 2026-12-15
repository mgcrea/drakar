import Foundation

/// The Sessions pane's search: what the person typed, matched as they type against a row's
/// title, its prompts and the subfolder it runs in. Every word has to be found in one of
/// them, case and accents aside, so "auth fix" finds "Fix the auth flow". A word can also be
/// the start of the session id, as Copy Session ID gives it. Past those, `PromptHistoryIndex`
/// looks through every prompt the session was sent, off the main thread.
nonisolated struct SessionFilter: Equatable, Sendable {
  let words: [String]

  init(_ query: String) {
    words = query.split(whereSeparator: \.isWhitespace).map(String.init)
  }

  /// Nothing typed: every row is listed.
  var isEmpty: Bool { words.isEmpty }

  /// Whether a row with these `texts` and `sessionID` is listed.
  func matches(_ texts: [String?], sessionID: String?) -> Bool {
    guard !isEmpty else { return true }
    let texts = texts.compactMap { $0 }
    let id = sessionID?.lowercased()
    return words.allSatisfy { word in
      texts.contains {
        $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      }
        || id?.hasPrefix(word.lowercased()) == true
    }
  }
}
