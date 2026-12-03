import Testing

@testable import DrakarKit

struct SessionAgeTests {
  @Test func keepsTheTwoLargestUnits() {
    #expect(SessionAge.compact(30) == "<1m")
    #expect(SessionAge.compact(-5) == "<1m")
    #expect(SessionAge.compact(12 * 60 + 59) == "12m")
    #expect(SessionAge.compact(3 * 3600) == "3h")
    #expect(SessionAge.compact(3 * 3600 + 12 * 60) == "3h 12m")
    #expect(SessionAge.compact(5 * 86400 + 3 * 3600 + 40 * 60) == "5d 3h")
    #expect(SessionAge.compact(2 * 86400 + 20 * 60) == "2d")
  }
}
