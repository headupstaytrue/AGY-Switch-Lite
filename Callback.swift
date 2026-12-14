import AppKit

enum LoginCallback {
  static let delay: TimeInterval = 3
  static func ports(_ output: String) -> Set<UInt16> {
    Set(
      output.split(separator: "\n").compactMap { line -> UInt16? in
        guard let m = line.wholeMatch(of: /n(?:127\.0\.0\.1|\[::1\]|\*):([0-9]+)/),
          let port = UInt16(m.1), port > 1023
        else { return nil }
        return port
      })
  }
  static func listeners(_ pid: Int32) -> Set<UInt16> {
    let proc = Process()
    let pipe = Pipe()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    proc.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:LISTEN", "-Fn"]
    proc.standardOutput = pipe
    proc.standardError = FileHandle.nullDevice
    do { try proc.run() } catch { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    return ports(String(decoding: data, as: UTF8.self))
  }
  static func observe(_ process: Process) -> Set<UInt16> {
    let deadline = ProcessInfo.processInfo.systemUptime + 20
    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
      let found = listeners(process.processIdentifier)
      if !found.isEmpty { return found }
      usleep(250000)
    }
    return []
  }
  // Keep browser data inside the script. Return only the success flag.
  static func source(_ port: UInt16, simulated: Bool = false) -> String {
    let start =
      simulated
      ? ""
      : """
      if application id "com.google.Chrome" is not running then return false
      tell application id "com.google.Chrome"
          set candidates to {}
          repeat with w in windows
              set matches to (every tab of w whose URL starts with "http://localhost:\(port)/auth/callback?")
              repeat with t in matches
                  set end of candidates to contents of t
              end repeat
          end repeat
          if (count of candidates) is not 1 then return false
          set chosen to item 1 of candidates
          set tabID to id of chosen
          set addressText to URL of chosen
      """
    let end =
      simulated
      ? "return true"
      : """
          if loading of chosen then return false
          if (id of chosen is not tabID) or (URL of chosen is not addressText) then return false
          close chosen
          return true
      end tell
      """
    return """
      \(start)
      considering case
          if addressText does not start with "http://localhost:\(port)/auth/callback?" then return false
          if addressText does not contain "?state=" and addressText does not contain "&state=" then return false
          if addressText does not contain "&code=" and addressText does not contain "?code=" then return false
          if addressText contains "&error=" or addressText contains "?error=" then return false
      end considering
      \(end)
      """
  }
  static func schedule(_ ports: Set<UInt16>, success: Bool) {
    guard success, ports.count == 1, let port = ports.first else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      guard
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty
      else { return }
      var error: NSDictionary?
      _ = NSAppleScript(source: source(port))?.executeAndReturnError(&error)
    }
  }
}
