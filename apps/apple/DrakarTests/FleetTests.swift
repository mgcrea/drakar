import DrakarMCP
import Foundation
import Testing

@testable import Drakar

@MainActor
struct FleetTests {
  private func row(_ state: SessionState, waitingFor: String? = nil) -> SessionRow {
    SessionRow(
      id: UUID().uuidString, agent: .claude, folder: "/w/drakar", state: state,
      waitingFor: waitingFor, place: .background)
  }

  @Test func aWindowsSessionGoesByItsRowState() {
    let idle = row(.idle)
    let expected: [(RowState, Fleet.Bucket?)] = [
      (.waiting, .needsYou), (.choosing, .needsYou), (.asked, .needsYou),
      (.offered, .needsYou), (.working, .working), (.runningTool, .working),
      (.background, .working), (.idle, .sleeping), (.notStarted, nil), (.stopped, nil),
      (.ended, nil),
    ]
    for (state, bucket) in expected {
      #expect(Fleet.Bucket.of(state, row: idle) == bucket, "\(state)")
    }
  }

  /// A tab restored with the question its last turn ended on has no process: it is none.
  @Test func aTabWithNoProcessIsNone() {
    #expect(Fleet.Bucket.of(.asked, row: row(.ended)) == nil)
  }

  /// A level Settings › Attention does not count leaves the session sleeping.
  @Test func aLevelThatDoesNotCountSleeps() {
    #expect(Fleet.Bucket.of(.offered, row: row(.idle), counts: false) == .sleeping)
  }

  /// The list compares what it shows, not what streams.
  @Test func anEntryIgnoresItsLastLine() {
    var streaming = row(.working)
    let before = Fleet.Entry(bucket: .working, row: streaming)
    streaming.lastLine = "Reading the file"
    streaming.costUSD = 0.12
    #expect(Fleet.Entry(bucket: .working, row: streaming) == before)
  }

  /// A tab that only follows a session another process runs reads as that process does.
  @Test func aFollowedTabGoesByWhatItFollows() {
    #expect(Fleet.Bucket.of(.elsewhere, row: row(.working)) == .working)
    #expect(Fleet.Bucket.of(.elsewhere, row: row(.idle)) == .sleeping)
    #expect(Fleet.Bucket.of(.elsewhere, row: row(.ended)) == nil)
  }

  @Test func aSessionWithNoWindowGoesByItsState() {
    #expect(Fleet.Bucket.of(row(.waiting)) == .needsYou)
    #expect(Fleet.Bucket.of(row(.working)) == .working)
    #expect(Fleet.Bucket.of(row(.idle)) == .sleeping)
    #expect(Fleet.Bucket.of(row(.reconnecting)) == .sleeping)
    #expect(Fleet.Bucket.of(row(.unreachable)) == .sleeping)
    #expect(Fleet.Bucket.of(row(.ended)) == nil)
  }

  /// A turn that ended on a question leaves the session idle, wanting an answer.
  @Test func anIdleSessionThatAskedNeedsThePerson() {
    #expect(Fleet.Bucket.of(row(.idle, waitingFor: "Should I land it?")) == .needsYou)
  }

  @Test func countsAddUpEachBucket() {
    let entries = [Fleet.Bucket.working, .sleeping, .working, .needsYou].map {
      Fleet.Entry(bucket: $0, row: row(.idle))
    }
    let counts = Fleet.Counts(entries)
    #expect(counts.needsYou == 1)
    #expect(counts.working == 2)
    #expect(counts.sleeping == 1)
    #expect(counts.total == 4)
  }

  @Test func theSummaryNamesTheCountsThatAreNotZero() {
    var counts = Fleet.Counts()
    #expect(FleetButton.summary(counts) == "No agent is running")
    counts.needsYou = 2
    counts.working = 3
    counts.sleeping = 5
    #expect(FleetButton.summary(counts) == "2 need you, 3 working, 5 sleeping")
    counts.needsYou = 1
    counts.working = 0
    #expect(FleetButton.summary(counts) == "1 needs you, 5 sleeping")
  }
}
