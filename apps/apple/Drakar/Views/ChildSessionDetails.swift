import Foundation

extension ChildSession {
  /// Short lines naming who the child is and where it runs (its team role, model, account
  /// and routing), each left out when empty: for the sidebar row's help and the tab popover.
  var detailLines: [String] {
    func line(_ label: String, _ value: String?) -> String? {
      guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
      else { return nil }
      return label.isEmpty ? value : "\(label): \(value)"
    }
    return [
      line(String(localized: "Role"), role),
      line(String(localized: "Model"), model),
      line(String(localized: "Account"), accountName),
      line("", routingNote),
    ].compactMap { $0 }
  }
}
