import Foundation

/// Answers to a question request, as the person picks them on the phone: options chosen, text
/// of their own, joined as the Mac's question panel joins them. The Mac checks them again.
public struct QuestionDraft: Sendable, Equatable {
  public let questions: [WireQuestion]
  /// Each question's chosen option labels.
  public var picked: [String: Set<String>] = [:]
  /// Each question's own text ("Other").
  public var other: [String: String] = [:]

  public init(questions: [WireQuestion]) {
    self.questions = questions
  }

  /// Picks `label` for `question`: alone for a single choice, toggled for a multiSelect. A
  /// single choice picked clears that question's own text.
  public mutating func pick(_ label: String, for question: WireQuestion) {
    if question.multiSelect {
      if picked[question.question, default: []].contains(label) {
        picked[question.question, default: []].remove(label)
      } else {
        picked[question.question, default: []].insert(label)
      }
    } else {
      picked[question.question] = [label]
      other[question.question] = nil
    }
  }

  /// Text of the person's own for `question`; for a single choice it replaces the pick.
  public mutating func write(_ text: String, for question: WireQuestion) {
    other[question.question] = text
    if !question.multiSelect, !text.isEmpty { picked[question.question] = nil }
  }

  /// One question's answer: its picks in the options' order, then its own text, joined with
  /// ", "; nil while it has none.
  public func answer(to question: WireQuestion) -> String? {
    let chosen = question.options.map(\.label).filter {
      picked[question.question]?.contains($0) == true
    }
    let own = (other[question.question] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = chosen + (own.isEmpty ? [] : [own])
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// Every question's answer, once each has one; nil before.
  public var answers: [String: String]? {
    var answers: [String: String] = [:]
    for question in questions {
      guard let answer = answer(to: question) else { return nil }
      answers[question.question] = answer
    }
    return answers
  }
}

/// A form's values as the person fills them on the phone, checked as far as the phone can
/// before sending (required fields, numbers); the Mac checks them again, as its card does.
public struct FormDraft: Sendable, Equatable {
  public let form: WireForm
  public var values: [String: FormValue]

  public init(form: WireForm) {
    self.form = form
    var values: [String: FormValue] = [:]
    for field in form.fields { if let initial = field.initial { values[field.key] = initial } }
    self.values = values
  }

  /// The first field the phone already knows is not ready, and why.
  public var problem: (field: WireFormField, sentence: String)? {
    for field in form.fields {
      let value = values[field.key]
      let empty: Bool =
        switch value {
        case .text(let text)?: text.trimmingCharacters(in: .whitespaces).isEmpty
        case .picks(let picks)?: picks.isEmpty
        case .flag?: false
        case nil: true
        }
      if empty {
        if field.isRequired { return (field, String(localized: "Required.")) }
        continue
      }
      if case .text(let text)? = value, field.kind == .number || field.kind == .integer {
        guard let number = Double(text.trimmingCharacters(in: .whitespaces)) else {
          return (field, String(localized: "Enter a number."))
        }
        if field.kind == .integer, number.rounded() != number {
          return (field, String(localized: "Enter a whole number."))
        }
      }
    }
    return nil
  }

  /// The values to send: empty optional fields left out.
  public var sendable: [String: FormValue] {
    values.filter { _, value in
      switch value {
      case .text(let text): !text.isEmpty
      case .picks(let picks): !picks.isEmpty
      case .flag: true
      }
    }
  }
}
