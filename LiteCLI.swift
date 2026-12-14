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
