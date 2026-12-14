import AppKit
import Network
import SwiftUI

enum Layout {
  static let width: CGFloat = 390
  static let single: CGFloat = 265
  static let double: CGFloat = 442
}

// Origin at bottom left. Use the same silhouette at status-item and application sizes.
func mark(_ size: CGFloat, template: Bool = false, ink: NSColor = .black) -> NSImage {
  let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { bounds in
    guard let c = NSGraphicsContext.current?.cgContext else { return false }
    c.saveGState()
    defer { c.restoreGState() }
    c.scaleBy(x: bounds.width / 100, y: bounds.height / 100)
    if !template {
      NSBezierPath(
        roundedRect: NSRect(x: 0, y: 0, width: 100, height: 100), xRadius: 26, yRadius: 26
      ).addClip()
      NSGradient(colors: [
        NSColor(srgbRed: 0.20, green: 0.82, blue: 0.96, alpha: 1),
        NSColor(srgbRed: 0.14, green: 0.38, blue: 0.96, alpha: 1),
        NSColor(srgbRed: 0.44, green: 0.20, blue: 0.86, alpha: 1),
      ])!.draw(
        from: .init(x: 8, y: 100), to: .init(x: 87, y: 0),
        options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    } else {
      c.translateBy(x: 3, y: 4.5)
      c.scaleBy(x: 0.94, y: 0.94)
    }
    c.setFillColor((template ? ink : NSColor.white).cgColor)
    c.move(to: .init(x: 14, y: 20))
    c.addCurve(
      to: .init(x: 41, y: 75), control1: .init(x: 30, y: 39), control2: .init(x: 32, y: 57))
    c.addCurve(
      to: .init(x: 59, y: 75), control1: .init(x: 45, y: 84), control2: .init(x: 55, y: 84))
    c.addCurve(
      to: .init(x: 86, y: 20), control1: .init(x: 68, y: 57), control2: .init(x: 70, y: 39))
    c.addCurve(
      to: .init(x: 50, y: 58), control1: .init(x: 65, y: 23), control2: .init(x: 58, y: 39))
    c.addCurve(
      to: .init(x: 14, y: 20), control1: .init(x: 42, y: 39), control2: .init(x: 35, y: 23))
    c.fillPath()
    c.move(to: .init(x: 50, y: 41))
    for (x, y) in [(54, 32), (63, 28), (54, 24), (50, 15), (46, 24), (37, 28), (46, 32)] {
      c.addLine(to: .init(x: x, y: y))
    }
    c.fillPath()
    return true
  }
  image.isTemplate = template
  image.accessibilityDescription = "AGY Switch"
  return image
}

struct ExitLocation: Decodable {
  let country: String
  let city: String?
  let ip: String
  var region: String {
    Locale(identifier: "zh_CN").localizedString(forRegionCode: country) ?? country
  }
  var label: String {
    guard let city, !city.isEmpty, city != region else { return region }
    return region + " · " + city
  }
  static func decode(_ data: Data) throws -> ExitLocation {
    let value = try JSONDecoder().decode(Self.self, from: data)
    guard value.country.wholeMatch(of: /[A-Z]{2}/) != nil,
      IPv4Address(value.ip) != nil || IPv6Address(value.ip) != nil
    else { throw URLError(.cannotParseResponse) }
    return value
  }
}
@MainActor final class LocationState: ObservableObject {
  @Published var place: ExitLocation?
  @Published var loading = false
  @Published var timestamp: Date?
  private var task: Task<Void, Never>?
  func clear() {
    task?.cancel()
    place = nil
    timestamp = nil
    loading = false
  }
  func refresh() {
    task?.cancel()
    loading = true
    place = nil
    timestamp = nil
    task = Task {
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForResource = 7
      config.httpShouldSetCookies = false
      config.urlCache = nil
      let session = URLSession(configuration: config)
      defer { session.finishTasksAndInvalidate() }
      do {
        let (data, response) = try await session.data(from: URL(string: "https://ipinfo.io/json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
          throw URLError(.badServerResponse)
        }
        let result = try ExitLocation.decode(data)
        guard !Task.isCancelled else { return }
        place = result
        timestamp = Date()
      } catch { if Task.isCancelled { return } }
      loading = false
    }
  }
}
struct LocationBadge: View {
  @ObservedObject var state: LocationState
  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { t in
      let stale = state.timestamp.map { t.date.timeIntervalSince($0) > 120 } ?? false
      let label = stale ? "位置待刷新" : state.place?.label ?? (state.loading ? "IP 查询中" : "IP 未知")
      Button {
        state.refresh()
      } label: {
        HStack(spacing: 3) {
          Image(systemName: "globe.asia.australia.fill")
          ViewThatFits(in: .horizontal) {
            Text(label).fixedSize()
            Text(state.place?.region ?? label).lineLimit(1)
          }
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(
          state.place == nil || stale ? Color.secondary : .blue
        )
        .padding(.horizontal, 6).padding(.vertical, 3).background(
          Color.blue.opacity(0.09), in: Capsule())
      }.buttonStyle(.plain).disabled(state.loading)
        .help(
          stale
            ? "点击重新查询出口位置"
            : state.place.map { "\($0.label)  \($0.ip)\nIPinfo 查询出口，分流时可能与 AGY 不同。点击刷新。" }
              ?? "点击重试 IPinfo 查询")
    }
  }
}

enum GaugeGroup: String, CaseIterable {
  case gemini = "Gemini"
  case claude = "Claude/GPT"
  func includes(_ name: String) -> Bool {
    let text = name.lowercased()
    return self == .gemini
      ? text.contains("gemini") : text.contains("claude") || text.contains("gpt")
  }
}

struct QuotaArc: Equatable {
  let fraction: Double?
  let estimate: Bool
  init(_ value: Double?, estimate: Bool = false) {
    self.fraction = value.flatMap { (0...1).contains($0) ? $0 : nil }
    self.estimate = estimate && fraction != nil
  }
  var text: String {
    guard let fraction else { return "未知" }
    return estimate ? "预计 100%" : "\(Int(100*fraction))%"
  }
  var ink: NSColor {
    guard let fraction else { return .systemGray }
    if estimate { return .systemBlue }
    return fraction < 0.2 ? .systemRed : fraction < 0.5 ? .systemOrange : .systemGreen
  }
  func draw(_ c: CGContext, startDegrees: CGFloat, sweep: CGFloat, foreground: NSColor) {
    let center = CGPoint(x: 10, y: 10)
    // Inset the short arc slightly to keep clear gaps after rounding the caps.
    let short = abs(sweep) <= 30
    let inset: CGFloat = short ? 3 : 0
    let start = (startDegrees + inset) * CGFloat.pi / 180
    let span = (sweep - 2 * inset) * CGFloat.pi / 180
    func stroke(_ portion: Double, _ color: NSColor, _ width: CGFloat) {
      c.setLineWidth(width)
      c.setStrokeColor(color.cgColor)
      c.addArc(
        center: center, radius: 8, startAngle: start, endAngle: start + span * portion,
        clockwise: sweep < 0)
      c.strokePath()
    }
    c.saveGState()
    defer { c.restoreGState() }
    c.setLineCap(.round)
    stroke(1, foreground.withAlphaComponent(0.30), 2.1)
    guard let fraction else { return }
    if short && estimate {
      c.setLineDash(phase: 0, lengths: [0.12, 3.1])
      stroke(1, ink, 2.05)
      return
    }
    if estimate {
      c.setLineDash(phase: 0, lengths: [1.8, 1.4])
      c.setLineCap(.butt)
    }
    if fraction == 0 {
      stroke(1, ink.withAlphaComponent(0.35), 2.1)
    }
    stroke(estimate ? 1 : max(0.005, fraction), ink, 2.15)
  }
}
struct MenuGauge: Equatable {
  let week: QuotaArc
  let five: QuotaArc
  static func read(_ profile: Profile?, group: GaugeGroup, now: Date) -> Self {
    let data = profile?.groups.first { group.includes($0.name) }
    func arc(_ window: String) -> QuotaArc {
      guard let limit = data?.buckets.first(where: { $0.window == window }) else {
        return QuotaArc(nil)
      }
      return QuotaArc(limit.fraction, estimate: limit.estimate(at: now, sampled: profile?.updated))
    }
    return Self(week: arc("weekly"), five: arc("5h"))
  }
  var tighter: QuotaArc {
    guard let a = week.fraction, let b = five.fraction else { return QuotaArc(nil) }
    let x = week.estimate ? 1 : a
    let y = five.estimate ? 1 : b
    if x == y && (week.estimate || five.estimate) { return QuotaArc(1, estimate: true) }
    return x < y ? week : five
  }
}
struct MenuRings: Equatable {
  let sides: MenuGauge
  let bottom: QuotaArc
  func icon(dark: Bool) -> NSImage {
    let ink: NSColor = dark ? .white : .black
    let image = NSImage(size: .init(width: 20, height: 20), flipped: false) { _ in
      guard let c = NSGraphicsContext.current?.cgContext else { return false }
      sides.week.draw(c, startDegrees: 112, sweep: 123, foreground: ink)
      sides.five.draw(c, startDegrees: 68, sweep: -123, foreground: ink)
      bottom.draw(c, startDegrees: 255, sweep: 30, foreground: ink)
      let glyph = mark(14, template: true, ink: ink)
      glyph.isTemplate = false
      glyph.draw(in: NSRect(x: 3, y: 3, width: 14, height: 14))
      return true
    }
    image.isTemplate = false
    image.accessibilityDescription =
      "AGY Switch，左侧每周 \(sides.week.text)，右侧 5 小时 \(sides.five.text)，底部 Claude/GPT \(bottom.text)"
    return image
  }
}
