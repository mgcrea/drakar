import Foundation
import QuartzCore
import os

/// One drawable attempt. The caller owns retention and assigns frame and input IDs.
/// Never reuse a record. GPU completion and presentation may arrive in either order.
public final class RenderFrame: Sendable {
  public struct Sample: Sendable, Encodable {
    public let id: Int
    public let tick: Int
    public let retry: Int
    public fileprivate(set) var acquireMS: Double?
    public fileprivate(set) var geometryMS: Double?
    public fileprivate(set) var encodeMS: Double?
    public fileprivate(set) var scheduleMS: Double?
    public fileprivate(set) var gpuMS: Double?
    public fileprivate(set) var presentedTime: Double?
    public fileprivate(set) var presentationMS: Double?
    public fileprivate(set) var failure: String?
    public fileprivate(set) var committed = false
    public fileprivate(set) var completed = false
    public fileprivate(set) var dropped: Bool?

    public fileprivate(set) var expectsPresentation = true

    public var settled: Bool {
      if !committed { return failure != nil }
      return completed && (!expectsPresentation || dropped != nil || failure != nil)
    }
  }

  private struct State {
    var sample: Sample
    let start: CFTimeInterval
    var encoding: CFTimeInterval?
    var geometry: CFTimeInterval?
    var submission: CFTimeInterval?
  }

  private let state: OSAllocatedUnfairLock<State>

  /// Create immediately before drawable acquisition. Durations use the Core Animation clock.
  public init(id: Int, tick: Int, retry: Int = 0) {
    let sample = Sample(id: id, tick: tick, retry: retry)
    state = OSAllocatedUnfairLock(initialState: State(sample: sample, start: CACurrentMediaTime()))
  }

  public var sample: Sample { state.withLock { $0.sample } }

  public func acquired() {
    state.withLock { $0.sample.acquireMS = (CACurrentMediaTime() - $0.start) * 1000 }
  }

  public func beginEncoding() {
    state.withLock { $0.encoding = CACurrentMediaTime() }
  }

  public func geometryReady() {
    state.withLock {
      let now = CACurrentMediaTime()
      if let start = $0.encoding { $0.sample.geometryMS = (now - start) * 1000 }
      $0.geometry = now
    }
  }

  public func encoded() {
    state.withLock {
      if let start = $0.geometry { $0.sample.encodeMS = (CACurrentMediaTime() - start) * 1000 }
    }
  }

  public func submitted() { submitted(expectsPresentation: true) }

  public func submitted(expectsPresentation: Bool) {
    state.withLock {
      $0.sample.expectsPresentation = expectsPresentation
      $0.submission = CACurrentMediaTime()
      $0.sample.committed = true
    }
  }

  /// Time from immediately before commit through the transaction's scheduling wait.
  public func scheduled() {
    state.withLock {
      if let start = $0.submission { $0.sample.scheduleMS = (CACurrentMediaTime() - start) * 1000 }
    }
  }

  public func completed(gpuStart: Double, gpuEnd: Double, failed: Bool) {
    state.withLock {
      $0.sample.completed = true
      if failed { $0.sample.failure = $0.sample.failure ?? "gpuCommand" }
      if gpuStart > 0, gpuEnd.isFinite, gpuEnd > gpuStart {
        $0.sample.gpuMS = (gpuEnd - gpuStart) * 1000
      }
    }
  }

  /// A presentedTime of zero means the drawable was dropped. Leave its latency absent.
  public func presented(at time: CFTimeInterval) {
    state.withLock {
      $0.sample.dropped = time == 0
      if time.isFinite, time >= $0.start {
        $0.sample.presentedTime = time
        $0.sample.presentationMS = (time - $0.start) * 1000
      }
    }
  }

  public func fail(_ reason: String) {
    state.withLock { $0.sample.failure = $0.sample.failure ?? reason }
  }
}
