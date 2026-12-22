import Foundation

/// The switches a benchmark sets in the environment: `RENDERKIT_BENCH`, `RENDERKIT_PRESENT`
/// and so on. Without `BENCH` they change nothing.
public enum ScrollBenchmark {
  /// An app whose own benchmark scripts name the switches sets this before its first canvas:
  /// they are read once.
  public nonisolated(unsafe) static var prefix = "RENDERKIT_"

  static subscript(_ name: String) -> String? {
    ProcessInfo.processInfo.environment[prefix + name]
  }
}
