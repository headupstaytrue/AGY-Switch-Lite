import AppKit
import SwiftUI

@MainActor func test() async {
  precondition(LoginCallback.ports("p123\nn127.0.0.1:49152\nn[::1]:49152\nn*:80") == [49152])
  var scriptError: NSDictionary?
  if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil {
    let script = NSAppleScript(source: LoginCallback.source(49152))!
    let compiled = script.compileAndReturnError(&scriptError)
    if !compiled { print(scriptError ?? [:]) }
    precondition(compiled)
  }
  for (url, ok) in [
    ("http://localhost:49152/auth/callback?state=test&code=demo", true),
    ("http://localhost:49151/auth/callback?state=test&code=demo", false),
    ("http://localhost:49152/auth/callback?state=test&error=denied", false),
    ("https://example.org/", false),
  ] {
    let check = NSAppleScript(
      source: "set addressText to \"" + url + "\"\n" + LoginCallback.source(49152, simulated: true))!
    let result = check.executeAndReturnError(&scriptError)
    precondition(scriptError == nil && result.booleanValue == ok)
  }
  precondition(LoginCallback.delay == 3)
  let midnight = ISO8601DateFormatter().date(from: "2026-12-13T16:00:00Z")!
  precondition(Beijing.display(midnight) == "2026.12.14 00:00")
  let hover = ResetHover()
  hover.enter("a", reset: midnight, y: 70)
  hover.enter("b", reset: ISO8601DateFormatter().date(from: "2026-12-16T06:20:05Z"), y: 90)
  hover.leave("a")
  precondition(hover.tip?.text == "预计恢复时间 2026.12.16 14:20")
  hover.leave("b")
  precondition(hover.tip == nil)
  hover.enter("c", reset: nil, y: 70)
  precondition(hover.tip == nil)
  let windows = [
    WindowRecord(key: "a", start: midnight, end: midnight.addingTimeInterval(10)),
    WindowRecord(
      key: "b", start: midnight.addingTimeInterval(10), end: midnight.addingTimeInterval(20)),
  ]
  let events = [-1, 0, 9, 10, 20].map {
    TokenEvent(
      date: midnight.addingTimeInterval(Double($0)), counts: Counts(input: 1, output: 2, cache: 5))
  }
  for d in [1, 7, 0] {
    let byID = TokenLog.summary(
      events, windows: windows, known: ["a", "b"], days: d, now: midnight.addingTimeInterval(30))
    precondition(byID["a"]?.total == 6 && byID["b"]?.total == 3 && byID["a"]?.cache == 10)
    precondition(byID[""]?.total == (d == 1 ? 3 : 6))
  }
  precondition(
    QuotaArc(0.5).ink == NSColor.systemGreen && QuotaArc(0.2).ink == NSColor.systemOrange)
  precondition(QuotaArc(0.19).ink == NSColor.systemRed && QuotaArc(nil).text == "未知")
  precondition(MenuGauge(week: QuotaArc(0.32), five: QuotaArc(0.8)).tighter.fraction == 0.32)
  precondition(MenuGauge(week: QuotaArc(0.8), five: QuotaArc(0.1)).tighter.fraction == 0.1)
  precondition(MenuGauge(week: QuotaArc(nil), five: QuotaArc(0.7)).tighter.fraction == nil)
  precondition(
    MenuGauge(week: QuotaArc(0.1, estimate: true), five: QuotaArc(0.6)).tighter.fraction == 0.6)
  let overlap = WindowRecord(key: "b", start: midnight, end: midnight.addingTimeInterval(1))
  for intervals in [[], windows, Array(windows.reversed()), windows + [overlap], [windows[1]]] {
    for event in events {
      let reference = intervals.last { $0.start <= event.date && event.date < $0.end }?.key ?? ""
      let got = TokenLog.summary(
        [event], windows: intervals, known: ["a", "b"], days: 0,
        now: midnight.addingTimeInterval(30))
      precondition(got[reference]?.total == 3)
    }
  }
  let samples = [(1.0, 1.0), (0.28, 0.98), (0.09, 0.4), (0, 0.05), (0.4, 0.86)]
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 500, pixelsHigh: 180, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  for y in [0, 90] {
    (y == 0 ? NSColor.white : NSColor.darkGray).setFill()
    NSRect(x: 0, y: y, width: 500, height: 90).fill()
    for (i, pair) in samples.enumerated() {
      let g = MenuGauge(week: QuotaArc(pair.0, estimate: i == 4), five: QuotaArc(pair.1))
      let bottom = QuotaArc([1.0, 0.68, 0.35, 0.12, 1.0][i], estimate: i == 4)
      MenuRings(sides: g, bottom: bottom).icon(dark: y != 0).draw(
        in: NSRect(x: i * 100 + 20, y: y + 15, width: 60, height: 60))
    }
  }
  NSGraphicsContext.restoreGraphicsState()
  try! bitmap.representation(using: .png, properties: [:])!.write(
    to: URL(fileURLWithPath: "gauges.png"))
  let boundary = Date(timeIntervalSince1970: 1_800_000_000)
  let sample = boundary.addingTimeInterval(-1000)
  for window in ["5h", "weekly"] {
    let stamp = ISO8601DateFormatter().string(from: boundary)
    let row = Limit(window: window, remaining_fraction: 0.26, reset_time: stamp)
    precondition(!row.estimate(at: boundary.addingTimeInterval(-1), sampled: sample))
    precondition(row.estimate(at: boundary, sampled: sample))
    precondition(row.estimate(at: boundary.addingTimeInterval(1), sampled: sample))
    precondition(!row.estimate(at: boundary, sampled: boundary))
    precondition(!row.estimate(at: boundary, sampled: nil))
    precondition(row.fraction == 0.26)
    precondition(
      !Limit(window: window, remaining_fraction: nil, reset_time: stamp).estimate(
        at: boundary, sampled: sample))
    precondition(
      !Limit(window: window, remaining_fraction: 0.25, reset_time: nil).estimate(
        at: boundary, sampled: sample))
  }

  for visible in [
    NSRect(x: 0, y: 74, width: 1440, height: 796),
    NSRect(x: -1200, y: -400, width: 1200, height: 540),
  ] {
    for x in [visible.minX, visible.midX, visible.maxX] {
      for h in [Layout.single, Layout.double, 721] {
        let frame = menuFrame(anchor: NSPoint(x: x, y: visible.maxY), visible: visible, height: h)
        precondition(visible.contains(frame) && frame.maxY == visible.maxY - 6)
      }
    }
  }
  let missing = Model(
    { args in
      precondition(args == ["login", "--status"])
      return (-2, "")
    }, persist: false)
  await missing.update(switching: true)
  precondition(missing.missingCLI && missing.active == nil && missing.busy.isEmpty)
  let a = "alpha@example.org"
  let b = "beta@example.org"
  let mismatch = Model(
    { args in
      if args == ["login", "--status"] {
        return (0, "Signed in as alpha@example.org (Google OAuth).")
      }
      precondition(args == ["subscription"])
      return (0, #"{"email":"beta@example.org","plan_tier":"Google AI Ultra"}"#)
    }, persist: false)
  await mismatch.update()
  precondition(mismatch.active == nil && mismatch.profiles.isEmpty)
  let legacy = try! JSONDecoder().decode(
    Profile.self, from: Data(#"{"id":"alpha@example.org","alias":"","groups":[]}"#.utf8))
  precondition(legacy.tier == nil)
  var current = a
  var fail = false
  var cancel = false
  var quotaError = false
  var calls = [[String]]()
  let usage =
    #"{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.46},{"window":"5h","remaining_fraction":0.92}]}]}}}"#
  precondition(QueryRoute.classify("could not verify saved credentials: Post: EOF"))
  precondition(!QueryRoute.classify("invalid_grant"))
  let disabled = QueryRoute.environment(
    settings: ["HTTPSEnable": 0, "HTTPSProxy": "localhost", "HTTPSPort": 8080], base: [:])
  precondition(disabled.isEmpty)
  let enabled = QueryRoute.environment(
    settings: [
      "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 8080,
      "ExceptionsList": ["*.example.org"],
    ], base: [:])
  precondition(
    enabled["HTTPS_PROXY"] == "http://127.0.0.1:8080"
      && enabled["NO_PROXY"]?.contains(".example.org") == true)
  let socks = QueryRoute.environment(
    settings: ["SOCKSEnable": 1, "SOCKSProxy": "localhost", "SOCKSPort": 1080], base: [:])
  precondition(socks["HTTPS_PROXY"] == "socks5://localhost:1080")
  var attempts = 0
  let transient = Model(
    { args in
      attempts += 1
      if attempts == 1 { return (QueryRoute.networkFailure, "") }
      if args == ["usage", "--json"] { return (0, usage) }
      precondition(args == ["login", "--status"])
      return (0, "Signed in as alpha@example.org (Google OAuth).")
    }, persist: false)
  await transient.update(quotaOnly: true)
  precondition(
    attempts == 4 && transient.active == a && !transient.networkUnavailable
      && transient.profiles.first?.groups.count == 1)
  var failedCalls = 0
  let failed = Model(
    { args in
      failedCalls += 1
      precondition(args == ["login", "--status"])
      return (QueryRoute.networkFailure, "")
    }, persist: false)
  failed.profiles = transient.profiles
  let savedDate = failed.profiles.first?.updated
  await failed.update(switching: true)
  precondition(
    failedCalls == 2 && failed.networkUnavailable && failed.active == nil
      && failed.note.contains("网络") && failed.profiles.first?.updated == savedDate)
  let model = Model(
    { args in
      calls.append(args)
      switch args {
      case ["login", "--status"]: return (0, "Signed in as \(current) (Google OAuth).")
      case ["subscription"]:
        return (
          0, #"{"email":"\#(current)","plan_tier":"Google AI \#(current == a ? "Pro" : "Ultra")"}"#
        )
      case ["logout"]:
        if fail { return (1, "") }
        current = ""
        return (0, "")
      case ["login"]:
        if cancel { return (1, "") }
        current = b
        return (0, "")
      case ["usage", "--json"]: return quotaError ? (1, "") : (0, usage)
      default: fatalError()
      }
    }, persist: false)
  await model.update()
  precondition(model.active == a && model.profiles[0].groups.count == 1)
  calls = []
  await model.update(quotaOnly: true)
  precondition(calls == [["login", "--status"], ["usage", "--json"], ["login", "--status"]])
  model.target = ""
  await model.update(switching: true)
  precondition(model.active == b && model.profiles.count == 2)
  precondition(model.profiles[0].tier == "Ultra" && model.profiles[1].tier == "Pro")
  precondition(Subscription.parse(Data(#"{"email":"a@example.org"}"#.utf8)) == nil)
  fail = true
  model.target = a
  await model.update(switching: true)
  precondition(calls.last == ["logout"] && model.active == nil)
  fail = false
  await model.update()
  model.target = a
  await model.update(switching: true)
  precondition(model.active == b && model.note.contains("不同"))
  let previous = model.profiles[0].updated
  model.rename(b, to: "Demo")
  precondition(model.profiles[0].alias == "Demo" && model.profiles[0].updated == previous)
  quotaError = true
  await model.update()
  precondition(model.profiles[0].updated == previous && model.note.contains("失败"))
  quotaError = false
  cancel = true
  model.target = a
  await model.update(switching: true)
  precondition(model.active == nil && model.note.contains("未完成"))
  current = b
  await model.update()
  for i in 0...1 {
    func bucket(_ w: String, _ f: Double, _ h: Double) -> Limit {
      Limit(
        window: w, remaining_fraction: f,
        reset_time: h == 0
          ? nil : ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600 * h)))
    }
    model.profiles[i].updated = Date().addingTimeInterval(i == 0 ? 0 : -7200)
    model.profiles[i].alias = i == 0 ? "个人账号" : "工作账号"
    model.profiles[i].groups = [
      Group(
        name: "Gemini Models",
        buckets: [
          bucket("weekly", i == 0 ? 0.96 : 0.46, 87),
          bucket("5h", i == 0 ? 0.92 : 0.26, i == 0 ? 3.5 : -1),
        ]),
      Group(name: "Claude and GPT models", buckets: [bucket("weekly", 1, 0), bucket("5h", 1, 0)]),
    ]
  }
  let stamp = Date()
  model.ledger.windows = model.profiles.enumerated().map { i, p in
    WindowRecord(
      key: p.usageKey, start: stamp.addingTimeInterval(-Double(2 * i + 2)),
      end: stamp.addingTimeInterval(-Double(2 * i)))
  }
  model.ledger.events = [
    TokenEvent(
      date: stamp.addingTimeInterval(-1), counts: Counts(input: 75012, output: 12114, cache: 300987)
    ),
    TokenEvent(
      date: stamp.addingTimeInterval(-3), counts: Counts(input: 22880, output: 4200, cache: 123456)),
  ]
  model.ledger.ready = true
  let reading = MenuGauge.read(model.profiles[1], group: .gemini, now: Date())
  precondition(reading.week.fraction == 0.46 && reading.five.estimate)
  let other = MenuGauge.read(model.profiles[1], group: .claude, now: Date())
  precondition(other.week.fraction == 1 && !other.five.estimate)
  let fake = Data(#"{"country":"JP","city":"Tokyo","ip":"192.0.2.1"}"#.utf8)
  model.showIP = true
  model.location.place = try! ExitLocation.decode(fake)
  precondition(model.location.place?.label == "日本 · Tokyo")
  precondition((try? ExitLocation.decode(Data("{}".utf8))) == nil)
  model.note = ""
  if CommandLine.arguments.contains("--hover-preview") {
    model.hover.enter(
      "demo", reset: ISO8601DateFormatter().date(from: "2026-12-16T06:20:05Z"), y: 108)
  }
  let view = NSHostingView(
    rootView: Panel(model: model).background(Color(nsColor: .windowBackgroundColor)))
  view.frame = NSRect(x: 0, y: 0, width: Layout.width, height: Layout.double + 100)
  let window = NSWindow(
    contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
  window.contentView = view
  view.layoutSubtreeIfNeeded()
  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
  view.cacheDisplay(in: view.bounds, to: rep)
  try! rep.representation(using: .png, properties: [:])!.write(
    to: URL(fileURLWithPath: "preview.png"))
  model.showIP = false
  precondition(model.location.place == nil)
  let activeProfile = model.profiles[0]
  let inactiveProfile = model.profiles[1]
  model.removeRecord(activeProfile)
  precondition(model.profiles.count == 2)
  model.removeRecord(inactiveProfile)
  precondition(model.profiles.count == 1 && model.profiles.first?.id == activeProfile.id)
  precondition(model.ledger.windows.map(\.key) == [activeProfile.usageKey])
  print("Mock checks passed")
}

@MainActor func generateIcons() {
  for n in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
      let length = n * scale
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: length, pixelsHigh: length, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      let dim = CGFloat(length)
      mark(dim).draw(
        in: NSRect(x: 0, y: 0, width: dim, height: dim).insetBy(dx: dim * 0.09, dy: dim * 0.09))
      NSGraphicsContext.restoreGraphicsState()
      let path = "Switch.iconset/icon_\(n)x\(n)" + (scale == 1 ? "" : "@2x") + ".png"
      try! bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: path))
    }
  }
}
