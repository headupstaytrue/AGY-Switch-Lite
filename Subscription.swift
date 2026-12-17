import Darwin
import Foundation

struct Subscription: Codable {
  let email: String
  let plan_tier: String

  var label: String {
    let name = plan_tier.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.hasPrefix("Google AI ") ? String(name.dropFirst(10)) : name
  }
  static func parse(_ data: Data) -> Subscription? {
    guard let value = try? JSONDecoder().decode(Self.self, from: data),
      value.email.wholeMatch(of: /[^\s@]+@[^\s@]+/) != nil,
      !value.label.isEmpty, value.label.count <= 60,
      !value.label.contains("@"), !value.label.contains(where: { $0.isNewline })
    else { return nil }
    return Subscription(email: value.email.lowercased(), plan_tier: value.plan_tier)
  }

  // The short-lived status line helper discards all other session data.
  static func handleInput() {
    guard let value = parse(FileHandle.standardInput.readDataToEndOfFile()),
      let output = try? JSONEncoder().encode(value)
    else { exit(1) }
    FileHandle.standardOutput.write(output)
    exit(0)
  }
  static func quote(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  static func lookup(_ cli: URL, environment: [String: String]) -> Subscription? {
    guard let executable = Bundle.main.executableURL else { return nil }
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    } catch { return nil }
    defer { try? fm.removeItem(at: dir) }
    let result = dir.appendingPathComponent("result")
    let target = quote(result.path)
    let cmd =
      "\(quote(executable.path)) --read-plan > \(target).part && /bin/mv \(target).part \(target)"
    let config = ["statusLine": ["command": cmd, "enabled": true] as [String: Any]]
    guard let settings = try? JSONSerialization.data(withJSONObject: config) else { return nil }
    var master: Int32 = -1
    var slave: Int32 = -1
    var size = winsize(ws_row: 40, ws_col: 140, ws_xpixel: 0, ws_ypixel: 0)
    guard openpty(&master, &slave, nil, nil, &size) == 0 else { return nil }
    defer {
      close(master)
      close(slave)
    }
    _ = fcntl(master, F_SETFL, O_NONBLOCK)
    let tty = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
    let process = Process()
    process.executableURL = cli
    process.currentDirectoryURL = fm.temporaryDirectory
    process.arguments = ["--settings", String(decoding: settings, as: UTF8.self)]
    process.environment = environment.merging(["TERM": "xterm-256color"]) {
      _, v in v
    }
    process.standardInput = tty
    process.standardOutput = tty
    process.standardError = tty
    do { try process.run() } catch { return nil }
    defer {
      if process.isRunning { process.terminate() }
      for _ in 0..<20 where process.isRunning { usleep(50000) }
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      process.waitUntilExit()
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    var buffer = [UInt8](repeating: 0, count: 16384)
    repeat {
      let count = read(master, &buffer, buffer.count)
      if count > 0
        && String(decoding: buffer.prefix(count), as: UTF8.self).contains("Select login method:")
      {
        return nil
      }
      if let data = try? Data(contentsOf: result), let tier = parse(data) { return tier }
      usleep(100000)
    } while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline
    return nil
  }
}
