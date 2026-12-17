import CFNetwork
import Foundation

enum LiteCLI {
  static func find(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
    let directories = [
      home.appendingPathComponent(".local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"),
      URL(fileURLWithPath: "/usr/local/bin"),
    ]
    return verified(
      directories.flatMap { dir in ["agy", "antigravity"].map { dir.appendingPathComponent($0) } })
  }

  static func verified(_ paths: [URL]) -> URL? {
    for candidate in paths {
      let url = candidate.resolvingSymlinksInPath()
      guard FileManager.default.isExecutableFile(atPath: url.path) else { continue }
      let check = Process()
      check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
      check.arguments = [
        "--verify", "--strict",
        "-R=anchor apple generic and certificate leaf[subject.OU] = \"EQHXZ8M8AV\" and identifier \"cli\"",
        url.path,
      ]
      check.standardOutput = FileHandle.nullDevice
      check.standardError = FileHandle.nullDevice
      do {
        try check.run()
        check.waitUntilExit()
      } catch { continue }
      if check.terminationStatus == 0 { return url }
    }
    return nil
  }
}

enum QueryRoute {
  static let networkFailure: Int32 = -3
  static func classify(_ message: String) -> Bool {
    let text = message.lowercased()
    return [
      "eof", "connection reset", "connection refused", "no such host", "network is unreachable",
      "timeout", "timed out", "deadline exceeded", "proxyconnect tcp", "broken pipe",
      "could not resolve host", "no route to host",
    ].contains { text.contains($0) }
  }
  static func environment(settings: [String: Any], base: [String: String]) -> [String: String] {
    var env = base
    // Go CLI clients do not automatically inherit macOS proxy changes.
    for (prefix, scheme) in [("HTTPS", "http"), ("SOCKS", "socks5")] {
      guard (settings[prefix + "Enable"] as? NSNumber)?.boolValue == true,
        let host = settings[prefix + "Proxy"] as? String, !host.isEmpty,
        let port = settings[prefix + "Port"] as? Int, (1...65535).contains(port),
        !host.contains(where: { "/?#@ %".contains($0) })
      else { continue }
      var url = URLComponents()
      url.scheme = scheme
      url.host = host
      url.port = port
      guard let endpoint = url.string else { continue }
      env["HTTPS_PROXY"] = endpoint
      env["https_proxy"] = endpoint
      if let excluded = settings["ExceptionsList"] as? [String], !excluded.isEmpty {
        let previous = env["NO_PROXY"] ?? env["no_proxy"] ?? ""
        let exceptions = excluded.map { $0.hasPrefix("*.") ? String($0.dropFirst()) : $0 }
        env["NO_PROXY"] = ([previous, "localhost", "127.0.0.1", "::1"] + exceptions).filter {
          !$0.isEmpty
        }.joined(separator: ",")
      }
      break
    }
    return env
  }
  static func current() -> [String: String] {
    let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
    return environment(settings: settings, base: ProcessInfo.processInfo.environment)
  }
}

// Drain the two streams independently so warnings cannot corrupt the JSON or fill a pipe.
final class CLIErrorReader: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var network = false
  func start(_ pipe: Pipe) {
    DispatchQueue.global(qos: .utility).async {
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      self.network = QueryRoute.classify(String(decoding: data.suffix(4096), as: UTF8.self))
      self.done.signal()
    }
  }
  func failed() -> Bool {
    done.wait()
    return network
  }
}
