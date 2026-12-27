import SwiftUI

/// The lead's local review history survives the reviewer tabs.
struct ReviewPanelView: View {
  let lead: ProjectSession
  @State private var history: [ReviewPanel.Record] = []
  @State private var problem: String?

  var body: some View {
    let current = lead.pendingPanels
    let ids = Set(current.map(\.id))
    let records = current.reversed().map(\.record) + history.filter { !ids.contains($0.id) }
    VStack(alignment: .leading, spacing: 8) {
      if !records.isEmpty {
        Text("Review Panels").font(.headline)
        ForEach(records) { record in
          DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
              Text(verbatim: record.prompt).foregroundStyle(.secondary)
              ForEach(record.workers.indices, id: \.self) { index in
                reviewer(
                  record.workers[index], start: record.started, live: ids.contains(record.id))
              }
              if let reply = record.consolidation {
                Divider()
                DisclosureGroup("Lead’s reply") { MarkdownView(text: reply) }
              }
            }.textSelection(.enabled).padding(.vertical, 6)
          } label: {
            VStack(alignment: .leading) {
              Text(verbatim: record.prompt).lineLimit(1)
              let completed = record.workers.filter { $0.reply != nil }.count
              Text("\(record.started.formatted()) · \(completed)/\(record.workers.count) replies")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      if let message = problem ?? current.compactMap(\.saveError).first {
        Text(verbatim: message).foregroundStyle(.orange)
      }
    }
    .task(id: [lead.sessionID ?? ""] + current.map { $0.id.uuidString }) {
      guard let id = lead.sessionID else { return }
      do {
        let saved = try await ReviewPanel.history(for: id)
        guard !Task.isCancelled else { return }
        history = saved.records
        problem = saved.skipped == 0 ? nil : "Some saved review panels could not be read."
      } catch { problem = error.localizedDescription }
    }
  }

  private func reviewer(_ worker: ReviewPanel.Worker, start: Date, live: Bool) -> some View {
    let findings = worker.findings
    return VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: worker.requested).fontWeight(.semibold)
      if let other = worker.ranAs {
        Text("Usage limit reached. \(other) did this review.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if let model = worker.model {
        Text("Reported model: \(model)").font(.caption).foregroundStyle(.secondary)
      }
      if let error = worker.error {
        Text(verbatim: error).foregroundStyle(.orange)
      } else if let reply = worker.reply {
        if let end = worker.finished {
          Text(
            Duration.seconds(end.timeIntervalSince(start)).formatted(.time(pattern: .minuteSecond))
          )
          .font(.caption).monospacedDigit()
        }
        if let cost = worker.costUSD {
          Text(cost, format: .currency(code: "USD")).font(.caption).monospacedDigit()
        }
        if let findings {
          DisclosureGroup("\(findings.count) findings") {
            ForEach(findings.indices, id: \.self) { index in
              let finding = findings[index]
              VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: finding.severity.rawValue.uppercased() + " · " + finding.observation)
                  .bold()
                if let file = finding.file { Text(verbatim: file).font(.caption) }
                if let page = finding.page { Text("Page \(page)").font(.caption) }
                Text(verbatim: finding.justification)
                Text(verbatim: finding.sources.joined(separator: "\n")).foregroundStyle(.secondary)
                Text("Proposed change: \(finding.correction)")
                Text("Confidence: \(finding.confidence.rawValue)").font(.caption)
              }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            }
          }
        }
        DisclosureGroup("Original reply") { Text(verbatim: reply) }
      } else {
        Text(live ? "Awaiting reply" : "No reply recorded").foregroundStyle(.secondary)
      }
    }
  }
}
