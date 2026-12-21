import Foundation

/// What the benchmarks share: the stand-in `claude`, and the main thread's own CPU time.
@MainActor
enum Bench {
  /// Writes a `claude` that answers the first prompt with `history` replies, then, once
  /// `<file>.go` exists, streams one reply in `tokens` tokens `pace` seconds apart. It touches
  /// `<file>.ready` when the history is out and `<file>.done` when the stream is.
  static func writeStandIn(at fake: URL, history: Int, tokens: Int, pace: String) throws {
    var reply =
      "Here is **what changed**, in order:\\n\\n- the `status` split\\n- the sidebar rows\\n\\n```swift\\nlet x = 1\\n```\\n\\nAnd a paragraph of plain prose to read through, long enough to wrap twice in the pane."
    if ProcessInfo.processInfo.environment["DRAKAR_HISTORY_ROUTE"] == "1" {
      // The shell substitutes the numeric row index between single-quoted JSON fragments.
      reply = "Change '$i'. " + reply
    }
    let producer = ProcessInfo.processInfo.environment["DRAKAR_PRODUCER"]
    let turns = producer == "multi" ? 6 : 1
    let fixed = producer == "fixed" || producer == "multi"
    let script = """
      #!/bin/sh
      read -r line
      printf '%s\\n' '{"type":"system","subtype":"init","cwd":"/tmp","session_id":"s-bench","model":"m","permissionMode":"default"}'
      while read -r line; do case "$line" in *'"type":"user"'*) break;; esac; done
      i=0
      while [ $i -lt \(history) ]; do
        printf '%s\\n' '{"type":"assistant","message":{"id":"h'$i'","type":"message","role":"assistant","model":"m","content":[{"type":"text","text":"\(reply)"}],"stop_reason":null},"parent_tool_use_id":null,"session_id":"s-bench"}'
        i=$((i + 1))
        if [ "$i" -lt \(history) ] && [ $((i % \(max(1, history / turns)))) -eq 0 ]; then
          printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"session_id":"s-bench"}'
          while read -r line; do case "$line" in *'"type":"user"'*) break;; esac; done
        fi
      done
      i=0
      if [ \(fixed ? 1 : 0) = 1 ]; then
      /usr/bin/python3 -u - "$0" <<'PYTHON'
      import json, pathlib, sys, time
      pathlib.Path(sys.argv[1] + ".ready").touch()
      go = pathlib.Path(sys.argv[1] + ".go")
      while not go.exists():
          time.sleep(0.02)
      print('{"type":"stream_event","event":{"type":"message_start","message":{"id":"live"}}}')
      print('{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}')
      start = time.monotonic()
      for i in range(\(tokens)):
          word = {0: "\\n\\n**Point** ", 20: "\\n- `item` "}.get(i % 40, "word ")
          print(json.dumps({"type":"stream_event","event":{"type":"content_block_delta","index":0,
                "delta":{"type":"text_delta","text":word}}}, separators=(",",":")))
          time.sleep(max(0, start + (i + 1) * \(pace) - time.monotonic()))
      PYTHON
      else
      touch "$0.ready"
      while [ ! -f "$0.go" ]; do sleep 0.02; done
      printf '%s\\n' '{"type":"stream_event","event":{"type":"message_start","message":{"id":"live"}}}'
      printf '%s\\n' '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}'
      while [ $i -lt \(tokens) ]; do
        case $((i % 40)) in
          0) word='\\n\\n**Point** ';;
          20) word='\\n- `item` ';;
          *) word='word ';;
        esac
        printf '%s\\n' '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"'"$word"'"}}}'
        sleep \(pace)
        i=$((i + 1))
      done
      fi
      touch "$0.done"
      exec cat > /dev/null

      """
    try Data(script.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
  }

  /// CPU time the main thread has used, user and system.
  static func mainThreadCPU() -> Duration {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(
      MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    let port = pthread_mach_thread_np(pthread_self())
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return .zero }
    func duration(_ time: time_value_t) -> Duration {
      .seconds(Int64(time.seconds)) + .microseconds(Int64(time.microseconds))
    }
    return duration(info.user_time) + duration(info.system_time)
  }

  static func wait(for file: URL, timeout: Duration = .seconds(60)) async throws {
    let deadline = ContinuousClock.now + timeout
    while !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
      guard ContinuousClock.now < deadline else { throw CancellationError() }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  static func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
  }

  /// CPU time the window server has used, which is where compositing a window's pixels is
  /// paid: every app's on screen, so only its change between two spans of one run says
  /// anything. Read through `ps`, to a hundredth of a second; nil when it cannot be read.
  static func windowServerCPU() -> Duration? {
    func run(_ arguments: [String]) -> String? {
      let process = Process()
      process.executableURL = URL(filePath: "/bin/ps")
      process.arguments = arguments
      let pipe = Pipe()
      process.standardOutput = pipe
      guard (try? process.run()) != nil else { return nil }
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return String(data: data, encoding: .utf8)
    }
    guard
      let line = run(["-Ao", "pid=,comm="])?.split(separator: "\n")
        .first(where: { $0.hasSuffix("/WindowServer") }),
      let pid = line.split(separator: " ").first,
      let time = run(["-o", "time=", "-p", String(pid)])?
        .trimmingCharacters(in: .whitespacesAndNewlines), !time.isEmpty
    else { return nil }
    // `[[dd-]hh:]mm:ss.cc`
    var seconds = 0.0
    for part in time.replacingOccurrences(of: "-", with: ":").split(separator: ":") {
      seconds = seconds * 60 + (Double(part) ?? 0)
    }
    return .milliseconds(Int64(seconds * 1000))
  }
}
