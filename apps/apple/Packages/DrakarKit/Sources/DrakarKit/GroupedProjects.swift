import Foundation

/// The groups the person puts projects in ("RGIS", "App Store"), and which project is in
/// which. A group belongs to its projects and not to a window: a window holding them is where
/// Drakar puts them, and they keep their group wherever a tab is dragged.
///
/// Stored apart from `TrackedProjects`, and by path: on this Mac only.
public struct GroupedProjects: Codable, Equatable, Sendable {
  public struct Group: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var tint: Tint
  }

  public enum Tint: String, Codable, CaseIterable, Sendable {
    case blue, purple, pink, red, orange, yellow, green, gray

    /// A colour a later version adds reads as grey: one unknown must not lose every group.
    public init(from decoder: any Decoder) throws {
      self = Tint(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .gray
    }
  }

  /// A project as windows tell them apart: its folder, and the runner it is on, nil for this
  /// Mac's.
  public struct Member: Codable, Hashable, Sendable {
    public let folder: String
    public let runner: String?

    public init(folder: String, runner: String? = nil) {
      self.folder = ProjectPath.normalize(folder)
      self.runner = runner
    }
  }

  /// In the order the menus list them: as they were made.
  public private(set) var groups: [Group] = []
  private var assignments: [Member: UUID] = [:]

  public init() {}

  public var isEmpty: Bool { groups.isEmpty }

  public func group(of member: Member) -> Group? {
    assignments[member].flatMap(group(withID:))
  }

  public func group(withID id: UUID) -> Group? { groups.first { $0.id == id } }

  /// The projects put in a group, by folder name.
  public func members(of id: UUID) -> [Member] {
    assignments.filter { $0.value == id }.keys.sorted {
      let (left, right) = ($0.folder as NSString, $1.folder as NSString)
      let order = left.lastPathComponent.localizedStandardCompare(right.lastPathComponent)
      return order == .orderedSame
        ? ($0.folder, $0.runner ?? "") < ($1.folder, $1.runner ?? "") : order == .orderedAscending
    }
  }

  /// A new group named `name`, in the first colour no other has; nil for a blank name.
  @discardableResult public mutating func add(named name: String) -> Group? {
    guard let name = Self.clean(name) else { return nil }
    let used = Set(groups.map(\.tint))
    let tint =
      Tint.allCases.first { !used.contains($0) }
      ?? Tint.allCases[groups.count % Tint.allCases.count]
    let group = Group(id: UUID(), name: name, tint: tint)
    groups.append(group)
    return group
  }

  public mutating func rename(_ id: UUID, to name: String) {
    guard let name = Self.clean(name), let index = groups.firstIndex(where: { $0.id == id })
    else { return }
    groups[index].name = name
  }

  public mutating func setTint(_ tint: Tint, of id: UUID) {
    guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
    groups[index].tint = tint
  }

  /// The group goes, and its projects are in none.
  public mutating func delete(_ id: UUID) {
    groups.removeAll { $0.id == id }
    assignments = assignments.filter { $0.value != id }
  }

  /// `member` in the group `id`, or in none.
  public mutating func assign(_ member: Member, to id: UUID?) {
    guard let id else {
      assignments[member] = nil
      return
    }
    guard group(withID: id) != nil else { return }
    assignments[member] = id
  }

  private static func clean(_ name: String) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }

  /// The stored value, nil when it does not decode.
  public static func decode(_ data: Data) -> GroupedProjects? {
    try? JSONDecoder().decode(Self.self, from: data)
  }

  public var encoded: Data? { try? JSONEncoder().encode(self) }
}
