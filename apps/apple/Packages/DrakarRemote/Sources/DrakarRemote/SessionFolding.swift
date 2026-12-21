import Foundation

/// The session list with the sessions that work for another folded under it, as the Mac's
/// tab strip folds them: reviewers, team workers and read-only or role-tagged starts
/// (`WireSession.parentID`). A child that wants the person (waiting, or `waitingFor` set: an
/// ask its turn ended on, a held message) is never folded, nor one whose parent is not in
/// the list, so nothing that wants an answer is out of sight. A loop of parents (a bug, but
/// a list must still show every session) is cut at a session of the loop, which stands on
/// its own with the rest of the loop and what hangs off it under it.
public struct SessionFolding: Sendable, Equatable {
  /// The sessions at the top of the list, in list order.
  public private(set) var roots: [WireSession] = []
  /// The sessions folded under each one, by its id, in list order.
  public private(set) var children: [String: [WireSession]] = [:]

  public init(_ sessions: [WireSession]) {
    let ids = Set(sessions.map(\.id))
    var folded: [String: [WireSession]] = [:]
    var hasParent = Set<String>()
    for session in sessions {
      guard let parent = session.parentID, parent != session.id, ids.contains(parent),
        session.state != .waiting, session.waitingFor == nil
      else { continue }
      folded[parent, default: []].append(session)
      hasParent.insert(session.id)
    }
    // Every session reached once, from the roots down; one a loop kept out of reach becomes a
    // root of its own, and its fold link is dropped.
    var reached = Set<String>()
    var tree: [String: [WireSession]] = [:]
    func reach(_ id: String) {
      for child in folded[id] ?? [] where reached.insert(child.id).inserted {
        tree[id, default: []].append(child)
        reach(child.id)
      }
    }
    for session in sessions where !hasParent.contains(session.id) {
      reached.insert(session.id)
    }
    for session in sessions where !hasParent.contains(session.id) { reach(session.id) }
    // What is left hangs off a loop: climb from it to the loop, and cut the loop there.
    let parentOf = Dictionary(
      sessions.compactMap { s in hasParent.contains(s.id) ? s.parentID.map { (s.id, $0) } : nil },
      uniquingKeysWith: { first, _ in first })
    for session in sessions where !reached.contains(session.id) {
      var climbed = Set<String>()
      var cut = session.id
      while climbed.insert(cut).inserted, let parent = parentOf[cut] { cut = parent }
      reached.insert(cut)
      hasParent.remove(cut)
      reach(cut)
    }
    children = tree
    roots = sessions.filter { !hasParent.contains($0.id) }
  }

  /// Every session folded under `id`, at any depth, parents before their children.
  public func descendants(of id: String) -> [WireSession] {
    (children[id] ?? []).flatMap { [$0] + descendants(of: $0.id) }
  }
}
