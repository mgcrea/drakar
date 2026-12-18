import Foundation
import Synchronization
import os

private let waitLog = Logger(subsystem: "io.mgcrea.Drakar", category: "MCP")

/// Where a `drakar_wait` is in its work, kept so that one answering late can say where the
/// time went. Each step is timed as it ends; the slowest is kept with the one under way.
///
/// Logged with fixed labels and durations only: a wait's arguments name sessions and its
/// answers carry what they said.
final class WaitTrace: Sendable {
  /// A step of the wait, as the log names it.
  enum Step: String, Sendable {
    case starting = "starting"
    case naming = "naming sessions"
    case caller = "caller check"
    case firstLook = "first look"
    case unlisted = "ended sessions"
    case inbox = "inbox"
    case waiting = "waiting for a change"
    case look = "look"
    case answer = "answer"
  }

  private struct State {
    var step = Step.starting
    var since = ContinuousClock.now
    var looks = 0
    var slowest: (step: Step, took: Duration)?
  }

  private let state = Mutex(State())
  let started = ContinuousClock.now

  /// Ends the step under way and starts `step`.
  func enter(_ step: Step) {
    state.withLock { state in
      let now = ContinuousClock.now
      let took = state.since.duration(to: now)
      if state.slowest.map({ took > $0.took }) ?? true { state.slowest = (state.step, took) }
      if step == .look { state.looks += 1 }
      state.step = step
      state.since = now
    }
  }

  /// One line on where a wait of `timeout` seconds was when `outcome` happened.
  func report(_ outcome: String, timeout: Int) {
    let (step, inStep, looks, slowest) = state.withLock { state in
      (state.step, state.since.duration(to: .now), state.looks, state.slowest)
    }
    let elapsed = started.duration(to: .now)
    let slowestLabel = slowest.map { "\($0.step.rawValue) \($0.took)" } ?? "none"
    waitLog.notice(
      "Wait \(outcome, privacy: .public): timeout=\(timeout)s, elapsed=\(elapsed.description, privacy: .public), step=\(step.rawValue, privacy: .public) for \(inStep.description, privacy: .public), looks=\(looks), slowest=\(slowestLabel, privacy: .public)"
    )
  }
}

enum WaitDeadline {
  /// How long past its timeout a wait may take to answer before it is answered for.
  static let grace = Duration.seconds(5)
  /// Past its timeout by this much, an answer that came is still logged as late.
  static let lateAfter = Duration.seconds(2)

  /// `body`'s answer, or `late()`'s once `limit` passes without one.
  ///
  /// The body runs in a task of its own, which is cancelled at the limit and whose answer is
  /// dropped if it comes after. A task group would not do: it waits for every child before
  /// returning, so a body stuck where cancellation cannot reach (a look at the windows behind
  /// a busy main thread, a host slow to list) would hold the answer as long as before.
  static func answer<T: Sendable>(
    within limit: Duration,
    _ body: @escaping @Sendable () async throws -> T,
    late: @escaping @Sendable () -> T,
    abandoned: @escaping @Sendable () -> Void = {}
  ) async throws -> T {
    let gate = Mutex<CheckedContinuation<T, any Error>?>(nil)
    let finish: @Sendable (Result<T, any Error>) -> Bool = { result in
      guard let continuation = gate.withLock({ $0.take() }) else { return false }
      continuation.resume(with: result)
      return true
    }
    let work = Mutex<Task<Void, Never>?>(nil)
    let timer = Mutex<Task<Void, Never>?>(nil)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        gate.withLock { $0 = continuation }
        work.withLock {
          $0 = Task {
            let result: Result<T, any Error>
            do { result = .success(try await body()) } catch { result = .failure(error) }
            if finish(result) {
              timer.withLock { $0?.cancel() }
            } else {
              abandoned()
            }
          }
        }
        timer.withLock {
          $0 = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            if finish(.success(late())) { work.withLock { $0?.cancel() } }
          }
        }
      }
    } onCancel: {
      work.withLock { $0?.cancel() }
      timer.withLock { $0?.cancel() }
      _ = finish(.failure(CancellationError()))
    }
  }
}
