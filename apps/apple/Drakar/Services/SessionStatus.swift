import DrakarKit
import Observation

/// A session's `Transcript.Status` as views and services follow it: each field on its own.
///
/// As one observed value, a view reading any field ran again when any other changed. The
/// session's id is one of them, and every window's session list, agents pill and menu asks for
/// the id of every session open in the app: a token count from one agent redrew them all, in
/// every window (`docs/performance.md`).
///
/// `session.status.isRunning` reads as it did, computed properties included.
@dynamicMemberLookup
final class SessionStatus {
  /// One field some reader follows.
  private final class Field {
    let revision = Revision()
    let differs: (Transcript.Status, Transcript.Status) -> Bool
    init(differs: @escaping (Transcript.Status, Transcript.Status) -> Bool) {
      self.differs = differs
    }
  }

  @Observable final class Revision { fileprivate(set) var number = 0 }

  /// The whole of it, followed by nobody: for what acts on it once, never for a body.
  private(set) var unobserved = Transcript.Status()
  private var fields: [PartialKeyPath<Transcript.Status>: Field] = [:]

  subscript<Value: Equatable>(
    dynamicMember path: KeyPath<Transcript.Status, Value>
  ) -> Value {
    let field =
      fields[path]
      ?? {
        let field = Field { $0[keyPath: path] != $1[keyPath: path] }
        fields[path] = field
        return field
      }()
    _ = field.revision.number
    return unobserved[keyPath: path]
  }

  /// Takes `status`, telling the readers of the fields that changed; false when none did.
  func take(_ status: Transcript.Status) -> Bool {
    let old = unobserved
    guard status != old else { return false }
    unobserved = status
    for field in fields.values where field.differs(old, status) { field.revision.number &+= 1 }
    return true
  }
}
