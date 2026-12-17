import DrakarKit
import DrakarMCP
import Foundation

/// A main-actor value, read now and again after each change to what it read, as a stream of
/// its distinct values. Each change waits `coalescing` before the next read, so a burst (a
/// turn streaming tokens) is one element. Ends when its reader stops.
///
/// Not `Observations`: Xcode 26.6's Swift 6.3.3 crashes emitting its closure's thunk
/// (`KeepAwake`).
@MainActor enum Observed {
  nonisolated static func stream<Value: Equatable & Sendable>(
    coalescing: Duration, _ read: @escaping @MainActor () -> Value
  ) -> AsyncStream<Value> {
    let (pings, ping) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let (values, out) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let task = Task<Void, Never> { @MainActor in
      let arm: @MainActor () -> Value = {
        withObservationTracking(read) { ping.yield() }
      }
      var last = arm()
      out.yield(last)
      for await _ in pings {
        try? await Task.sleep(for: coalescing)
        if Task.isCancelled { break }
        let value = arm()
        if value != last {
          last = value
          out.yield(value)
        }
      }
      out.finish()
    }
    out.onTermination = { _ in
      task.cancel()
      ping.finish()
    }
    return values
  }
}

/// What `SessionMCPSource.changes()` watches: everything a row or an attention item of a
/// window's session or a followed one is made from, read as plain values. A host's
/// background processes are listed by asking the host, which nothing observes: a reader's
/// recheck finds those.
nonisolated struct ObservedSessions: Equatable, Sendable {
  var rows: [SessionRow]
  var attention: [String]
  var registry: [String]
  var inboxes: [Int] = []
}

extension SessionMCPSource {
  /// How long a burst of changes settles before `changes()` tells it: a session streaming
  /// moves its last line many times a second.
  static let changeCoalescing = Duration.seconds(1)
  /// How often a followed transcript is sent again while it streams.
  static let followCoalescing = Duration.milliseconds(250)

  @MainActor func observedSessions() -> ObservedSessions {
    let summaries = summariesByID()
    let windows = windowEntries(summaries: summaries)
    let attention = windows.flatMap { entry in
      Self.attentionItems(of: entry.item, row: entry.row).map {
        "\(entry.row.id) \($0.kind.rawValue) \($0.pending?.requestID ?? $0.text ?? "")"
      }
    }
    let registry = monitor.all.map { summary in
      [
        summary.sessionID, "\(summary.modified.timeIntervalSinceReferenceDate)",
        summary.live?.status ?? "-", summary.live?.waitingFor ?? "-",
      ].joined(separator: " ")
    }
    return ObservedSessions(
      rows: windows.map(\.row), attention: attention, registry: registry,
      inboxes: windows.map { $0.item.teamInbox.cursor })
  }
}

/// `SessionMCPSource.changes()`: one `.sessions` per settled change, after the first read.
nonisolated enum SourceChanges {
  static func stream(of source: SessionMCPSource) -> AsyncStream<SourceChange> {
    let observed = Observed.stream(coalescing: SessionMCPSource.changeCoalescing) {
      source.observedSessions()
    }
    let (changes, out) = AsyncStream.makeStream(
      of: SourceChange.self, bufferingPolicy: .bufferingNewest(1))
    let task = Task<Void, Never> {
      var first = true
      for await _ in observed {
        if first {
          first = false
          continue
        }
        out.yield(.sessions)
      }
      out.finish()
    }
    out.onTermination = { _ in task.cancel() }
    return changes
  }
}

/// `SessionMCPSource.follow(_:)`: a window's transcript as it changes; a transcript read from
/// disk again each time its file moves; the refusal `transcript(of:)` gives otherwise.
nonisolated enum TranscriptFollow {
  static func stream(of id: String, in source: SessionMCPSource)
    -> AsyncThrowingStream<Transcript, Error>
  {
    let (transcripts, out) = AsyncThrowingStream.makeStream(of: Transcript.self)
    let task = Task<Void, Never> {
      do {
        try await follow(id, in: source, into: out)
        out.finish()
      } catch {
        out.finish(throwing: error)
      }
    }
    out.onTermination = { _ in task.cancel() }
    return transcripts
  }

  private static func follow(
    _ id: String, in source: SessionMCPSource,
    into out: AsyncThrowingStream<Transcript, Error>.Continuation
  ) async throws {
    if case .window(_, let item, _) = await source.find(id) {
      let session = await MainActor.run { item.session }
      if await !session.hasLoadedHistory { await session.loadHistory() }
      // Not `displayedTranscript`: a session out of sight draws nothing until shown, and a
      // phone mostly follows one while nobody looks at the Mac.
      let live = Observed.stream(coalescing: SessionMCPSource.followCoalescing) {
        session.transcript
      }
      for await transcript in live { out.yield(transcript) }
      return
    }
    switch await source.transcriptSource(of: id) {
    case .refused(let error):
      throw error
    case .live(let transcript):
      out.yield(transcript)
    case .file(let file):
      // Read again each time the monitor sees the file move.
      let moves = Observed.stream(coalescing: SessionMCPSource.followCoalescing) {
        source.summariesByID()[id]?.modified
      }
      for await _ in moves {
        out.yield(try await SessionMCPSource.history(of: file))
      }
    }
  }
}
