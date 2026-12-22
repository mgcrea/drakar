import QuartzCore
import RenderKitDiagnostics
import Testing

@Test func presentationAndCompletionCanArriveInEitherOrder() throws {
  for drop in [false, true] {
    let frame = RenderFrame(id: 5, tick: 4, retry: 1)
    frame.acquired()
    frame.beginEncoding()
    frame.geometryReady()
    frame.encoded()
    frame.submitted()
    frame.scheduled()
    if drop {
      frame.presented(at: 0)
      #expect(!frame.sample.settled)
      frame.completed(gpuStart: 10, gpuEnd: 10.001, failed: false)
    } else {
      frame.completed(gpuStart: 10, gpuEnd: 10.001, failed: false)
      #expect(!frame.sample.settled)
      frame.presented(at: CACurrentMediaTime())
    }
    let sample = frame.sample
    #expect(sample.settled && sample.completed && sample.committed)
    #expect(sample.dropped == drop)
    #expect((sample.presentationMS == nil) == drop)
    #expect((sample.presentedTime == nil) == drop)
    #expect(abs(try #require(sample.gpuMS) - 1) < 0.00001)
    #expect(sample.acquireMS != nil && sample.geometryMS != nil)
    #expect(sample.encodeMS != nil && sample.scheduleMS != nil)
  }
}

@Test func failureKeepsFirstReasonAndMissingGPUTime() {
  let frame = RenderFrame(id: 1, tick: 1)
  frame.fail("noDrawable")
  frame.fail("other")
  #expect(frame.sample.settled)
  #expect(frame.sample.failure == "noDrawable")
  #expect(frame.sample.dropped == nil)
  let other = RenderFrame(id: 2, tick: 2)
  other.submitted()
  other.completed(gpuStart: 0, gpuEnd: 0, failed: true)
  #expect(other.sample.failure == "gpuCommand")
  #expect(other.sample.gpuMS == nil)
}

@Test func unavailablePresentationSettlesAtCompletionWithoutInventingADrop() {
  let frame = RenderFrame(id: 1, tick: 1)
  frame.submitted(expectsPresentation: false)
  #expect(!frame.sample.settled)
  frame.completed(gpuStart: 0, gpuEnd: 0, failed: false)
  #expect(frame.sample.settled)
  #expect(frame.sample.dropped == nil)
  #expect(frame.sample.presentedTime == nil)
}
