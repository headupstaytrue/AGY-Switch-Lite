import CryptoKit
import SwiftUI

enum Beijing {
  static let zone = TimeZone(identifier: "Asia/Shanghai")!
  private static let formatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.timeZone = zone
    f.dateFormat = "yyyy.MM.dd HH:mm"
    return f
  }()
  static func display(_ date: Date) -> String { formatter.string(from: date) }
  static func start(_ days: Int, now: Date) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    return days == 0
      ? .distantPast : cal.date(byAdding: .day, value: 1 - days, to: cal.startOfDay(for: now))!
  }
}
struct Counts {
  var input = 0, output = 0, cache = 0
  var total: Int { input + output }
  mutating func add(_ c: Counts) {
    input += c.input
    output += c.output
    cache += c.cache
  }
  var detail: String {
    "输入 \(input.formatted())　输出 \(output.formatted())\n缓存读取 \(cache.formatted())（另计）"
  }
}
struct WindowRecord: Codable {
  let key: String
  let start: Date
  var end: Date
}
struct TokenEvent {
  let date: Date
  let counts: Counts
}
struct TokenLog {
  // Only decode native counters. The compact and full transcripts overlap.
  struct Row: Decodable {
    let created_at: String
    let input_tokens: Int
    let output_tokens: Int
    let cache_read_tokens: Int?
  }
  struct Entry {
    let modified: Date
    let size: Int
    let values: [TokenEvent]
  }
  static func read() -> [TokenEvent] {
    var cache: [URL: Entry] = [:]
    return read(cache: &cache)
  }
  static func read(cache: inout [URL: Entry]) -> [TokenEvent] {
    var current: [URL: Entry] = [:]
    defer { cache = current }
    let fm = FileManager.default
    let decoder = JSONDecoder()
    let fmt = ISO8601DateFormatter()
    let precise = ISO8601DateFormatter()
    precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var events: [TokenEvent] = []
    for name in ["antigravity", "antigravity-cli"] {
      let base = fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/\(name)/brain")
      for dir
        in (try? fm.contentsOfDirectory(
          at: base, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
      {
        let logs = dir.appendingPathComponent(".system_generated/logs")
        var file = logs.appendingPathComponent("transcript.jsonl")
        if !fm.isReadableFile(atPath: file.path) {
          file = logs.appendingPathComponent("transcript_full.jsonl")
        }
        guard
          let meta = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
          let modified = meta.contentModificationDate, let size = meta.fileSize
        else { continue }
        if let entry = cache[file], entry.modified == modified && entry.size == size {
          current[file] = entry
          events.append(contentsOf: entry.values)
          continue
        }
        guard let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
        let first = events.count
        for line in bytes.split(separator: 10) {
          guard let row = try? decoder.decode(Row.self, from: line),
            let date = fmt.date(from: row.created_at) ?? precise.date(from: row.created_at),
            row.input_tokens >= 0, row.output_tokens >= 0
          else { continue }
          events.append(
            TokenEvent(
              date: date,
              counts: Counts(
                input: row.input_tokens, output: row.output_tokens,
                cache: row.cache_read_tokens ?? 0)))
        }
        current[file] = Entry(modified: modified, size: size, values: Array(events[first...]))
      }
    }
    return events
  }
  static func summary(
    _ events: [TokenEvent], windows: [WindowRecord], known: Set<String>, days: Int, now: Date
  ) -> [String: Counts] {
    let first = Beijing.start(days, now: now)
    var totals: [String: Counts] = [:]
    // Clock changes can produce overlapping intervals. Preserve last-match semantics then.
    let ordered = zip(windows, windows.dropFirst()).allSatisfy {
      $0.end <= $1.start && $0.start <= $0.end
    }
    func ownerAt(_ date: Date) -> String {
      guard ordered else { return windows.last { $0.start <= date && date < $0.end }?.key ?? "" }
      var lo = 0
      var hi = windows.count
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        if windows[mid].start <= date { lo = mid + 1 } else { hi = mid }
      }
      guard lo > 0, date < windows[lo - 1].end else { return "" }
      return windows[lo - 1].key
    }
    for e in events where e.date >= first && e.date <= now {
      let owner = ownerAt(e.date)
      totals[known.contains(owner) ? owner : "", default: Counts()].add(e.counts)
    }
    return totals
  }
}
extension Profile {
  var usageKey: String {
    SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
  }
  static let palette: [Color] = [.indigo, .teal, .orange, .pink, .blue, .purple, .brown, .mint]
  var tint: Color { Self.palette[(colorIndex ?? 0) % Self.palette.count] }
}
@MainActor final class UsageLedger: ObservableObject {
  @Published var events: [TokenEvent] = []
  @Published var windows: [WindowRecord] = []
  @Published var days = 1
  @Published var ready = false
  private var live = false
  private var reading = false
  private var cache: [URL: TokenLog.Entry] = [:]
  let persist: Bool
  init(persist: Bool) {
    self.persist = persist
    if persist, let data = UserDefaults.standard.data(forKey: "usageIntervals"),
      let saved = try? JSONDecoder().decode([WindowRecord].self, from: data)
    {
      windows = saved
    }
  }
  func save() {
    if persist {
      UserDefaults.standard.set(try? JSONEncoder().encode(windows), forKey: "usageIntervals")
    }
  }
  func observe(_ profile: Profile?, at date: Date = Date()) {
    if live && windows.last?.key == profile?.usageKey {
      checkpoint(at: date)
      return
    }
    live = false
    if let profile {
      windows.append(WindowRecord(key: profile.usageKey, start: date, end: date))
      live = true
      save()
    }
  }
  func checkpoint(at date: Date = Date()) {
    guard live, let last = windows.last else { return }
    windows[windows.count - 1].end = max(last.start, date)
    save()
  }
  func stop() {
    checkpoint()
    live = false
  }
  func reload() async {
    guard persist && !reading else { return }
    reading = true
    let result = await Task.detached(priority: .utility) { [cache] in
      var next = cache
      let rows = TokenLog.read(cache: &next)
      return (rows, next)
    }.value
    events = result.0
    cache = result.1
    if !ready { ready = true }
    reading = false
  }
}
struct UsageFooter: View {
  @ObservedObject var ledger: UsageLedger
  let profiles: [Profile]
  static func short(_ n: Int) -> String {
    n >= 1_000_000
      ? String(format: "%.2fM", Double(n) / 1e6)
      : n >= 1000 ? String(format: "%.1fK", Double(n) / 1000) : String(n)
  }
  var body: some View {
    let keys = profiles.map(\.usageKey)
    let indexed = Dictionary(zip(keys, profiles), uniquingKeysWith: { first, _ in first })
    let totals = TokenLog.summary(
      ledger.events, windows: ledger.windows, known: Set(keys), days: ledger.days, now: Date())
    let all = totals.values.reduce(into: Counts()) { $0.add($1) }
    let ids = keys + (totals[""] == nil ? [] : [""])
    VStack(spacing: 7) {
      Divider()
      HStack(spacing: 6) {
        Text("Token 用量").fontWeight(.semibold)
        Text(ledger.ready ? all.total.formatted() : "…").fontWeight(.bold).monospacedDigit()
        Spacer()
        Picker("", selection: $ledger.days) {
          Text("今日").tag(1)
          Text("7 天").tag(7)
          Text("全部").tag(0)
        }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 137)
      }.help("按北京时间统计本机 AGY 日志。输入与输出合计，不含缓存读取。\n" + all.detail)
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.secondary.opacity(0.12))
          HStack(spacing: 0) {
            ForEach(ids, id: \.self) { key in
              let amount = totals[key]?.total ?? 0
              Rectangle().fill(indexed[key]?.tint ?? .gray)
                .frame(width: g.size.width * CGFloat(amount) / CGFloat(max(1, all.total)))
            }
          }.clipShape(Capsule())
        }
      }.frame(height: 6)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 14) {
          ForEach(ids, id: \.self) { key in
            let profile = indexed[key]
            let name = profile.map { $0.alias.isEmpty ? $0.masked : $0.alias } ?? "未归属"
            let counts = totals[key] ?? Counts()
            HStack(spacing: 4) {
              Circle().fill(profile?.tint ?? .gray).frame(width: 7, height: 7)
              Text(name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 90)
              Text(Self.short(counts.total)).fontWeight(.semibold)
            }.help(
              name + "\n" + counts.detail + "\n"
                + (profile == nil ? "缺少可核对的登录时段。" : "按本机登录时段估算，跨账号并行会话可能有偏差。"))
          }
        }
      }.frame(height: 16)
      HStack {
        Text(
          "输入 \(Self.short(all.input))  ·  输出 \(Self.short(all.output))  ·  缓存读取 \(Self.short(all.cache))"
        )
        Spacer()
        Text("按时段估算")
      }.foregroundStyle(.secondary).font(.system(size: 10.5)).lineLimit(1).minimumScaleFactor(0.85)
    }.font(.system(size: 11.5))
  }
}
