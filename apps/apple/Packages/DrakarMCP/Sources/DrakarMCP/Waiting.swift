import Foundation

/// What `drakar_wait` waits for.
enum WaitUntil: String, CaseIterable {
  /// A session newly in `drakar_needs_attention`'s set, whatever the kind.
  case attention
  /// A session's turn ended: it was working, or waiting on the person mid-turn, and is now
  /// neither. Going from working to waiting is not an end; losing the connection is counted.
  case turnEnd = "turn_end"
  /// A named session is idle or ended, already or once its turn ends: `turnEnd` without the
  /// turn that ended just before the call being missed.
  case settled
  /// A session's state changed, or a session appeared or went.
  case change
}

extension WaitUntil {
  /// Whether each session returned carries what its turn said last.
  var givesReplies: Bool { self == .turnEnd || self == .settled }
}

/// Telling what moved between two looks at the sessions. Pure, so each `until` can be argued
/// about without a clock.
enum Waiting {

  /// What moved between two snapshots, for `until`, restricted to `watched` (nil = all). Each
  /// session as it is now, in the new snapshot's order; a session gone from the live ones
  /// follows, as it was last seen with its state `ended`. For `settled`, one idle or ended in
  /// `new` counts whatever it was in `old`, so a first look is compared with nothing.
  static func moved(
    from old: [SessionRow], attention oldAttention: Set<String>,
    to new: [SessionRow], attention newAttention: Set<String>,
    until: WaitUntil, watched: Set<String>?
  ) -> [SessionRow] {
    let before = Dictionary(old.map { ($0.id, $0) }) { first, _ in first }
    let nowIDs = Set(new.map(\.id))
    // One whose place another session took is not gone: that one is it now.
    let replaced = Set(new.flatMap(\.replaces))
    var gone = old.filter { !nowIDs.contains($0.id) && !replaced.contains($0.id) }
    for index in gone.indices { gone[index].state = .ended }

    // Waiting on the person is a turn paused, on either side: a turn that waits and then ends
    // without working again (denied with an interrupt) ends when it leaves waiting.
    let inTurn: Set<SessionState> = [.working, .waiting]
    func was(_ row: SessionRow) -> SessionState? {
      (before[row.id] ?? row.replaces.lazy.compactMap { before[$0] }.last)?.state
    }
    func endedTurn(_ row: SessionRow) -> Bool {
      was(row).map(inTurn.contains) == true && !inTurn.contains(row.state)
    }

    let candidates: [SessionRow]
    switch until {
    case .attention:
      candidates = new.filter { newAttention.contains($0.id) && !oldAttention.contains($0.id) }
    case .turnEnd:
      candidates = (new + gone).filter(endedTurn)
    case .settled:
      candidates = (new + gone).filter { row in
        // Hosts without live activity data also report idle. Wait for a tab or an end.
        (row.state == .idle && row.place != .background) || row.state == .ended
      }
    case .change:
      candidates = new.filter { was($0) != $0.state } + gone
    }
    guard let watched else { return candidates }
    return candidates.filter { $0.isNamed(in: watched) }
  }

  /// The `watched` sessions stopped on the person, for `settled`, which none of them is.
  static func stuck(in rows: [SessionRow], watched: Set<String>?, until: WaitUntil) -> [SessionRow]
  {
    guard until == .settled, let watched else { return [] }
    return rows.filter { $0.state == .waiting && $0.isNamed(in: watched) }
  }

  /// Whether `new` holds a session, or something a session waits for, that `old` lacks: news
  /// ends the wait once, so that waiting again on a session still stuck waits its time out.
  static func isNews(_ new: [SessionRow], since old: [SessionRow]) -> Bool {
    new.contains { row in !old.contains { $0.id == row.id && $0.waitingFor == row.waitingFor } }
  }
}
