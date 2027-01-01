import Foundation
import Testing

@testable import DrakarKit

@Suite("Bytes held in a file")
struct FileBackedDataTests {
  /// `count` bytes unlike their neighbours, so that a slice off by one shows.
  private static func bytes(_ count: Int, seed: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 &* 31) ^ ($0 >> 8) ^ seed) })
  }

  @Test func eachPartReadsBackOnItsOwn() {
    let parts = [Self.bytes(70_001, seed: 1), Data(), Self.bytes(200_003, seed: 2)]
    var kept = FileBackedData.parts(parts)
    #expect(kept == parts)
    #expect(kept.allSatisfy { $0.startIndex == 0 })
    // In one mapping, end to end, and none of it the app's own memory.
    let first = Self.place(kept[0])
    #expect(!first.isAllocated && !Self.place(kept[2]).isAllocated)
    #expect(Self.place(kept[2]).address == first.address + 70_001)
    // One part outlives the others, and the array they came in.
    let last = kept[2]
    kept = []
    #expect(last == parts[2])
    // A copy is the caller's to change.
    var changed = last
    changed[0] ^= 0xFF
    #expect(changed != last && last == parts[2])
  }

  /// Held by nobody else, it is changed where it is.
  @Test func aPartHeldAloneCanBeChanged() {
    var alone = FileBackedData.parts([Self.bytes(70_000, seed: 4)])[0]
    alone[1] = 7
    alone.append(9)
    #expect(alone.count == 70_001 && alone[1] == 7 && alone.last == 9)
  }

  @Test func aSmallPartStaysInMemory() {
    let small = [Self.bytes(100, seed: 3)]
    let kept = FileBackedData.parts(small)
    #expect(kept == small)
    #expect(Self.place(kept[0]).isAllocated)
    #expect(FileBackedData.parts([]).isEmpty)
  }

  /// Where a part's bytes are, and whether that is memory the app allocated. One process runs
  /// every suite at once, so its footprint would say nothing about these.
  private static func place(_ data: Data) -> (address: UInt, isAllocated: Bool) {
    data.withUnsafeBytes { bytes in
      (UInt(bitPattern: bytes.baseAddress), malloc_size(bytes.baseAddress!) > 0)
    }
  }
}
