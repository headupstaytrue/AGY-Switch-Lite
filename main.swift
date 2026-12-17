import AppKit
import Combine
import SwiftUI

struct Limit: Codable {
  let window: String
  let remaining_fraction: Double?
  let reset_time: String?
  private static let iso = ISO8601DateFormatter()
  var reset: Date? { reset_time.flatMap { Self.iso.date(from: $0) } }
  var fraction: Double? { remaining_fraction.flatMap { (0...1).contains($0) ? $0 : nil } }
  func estimate(at now: Date, sampled: Date?) -> Bool {
    guard let sampled, let reset, fraction != nil,
      window == "weekly" || window == "5h"
    else { return false }
    return sampled < reset && now >= reset
  }
  func countdown(_ now: Date) -> String {
    guard let reset else { return "—" }
    let m = Int(ceil(reset.timeIntervalSince(now) / 60))
    if m <= 0 { return "待刷新" }
    return m >= 1440 ? "\(m/1440)天\(m/60%24)时" : m >= 60 ? "\(m/60)时\(m%60)分" : "\(m)分"
  }
}
struct Group: Codable {
  let name: String
  let buckets: [Limit]
}
struct ResultData: Decodable {
  struct Command: Decodable {
    struct Payload: Decodable { let groups: [Group] }
    let data: Payload
  }
  let command: Command
}
struct Profile: Codable, Identifiable {
  let id: String
  var colorIndex: Int?
  var alias = ""
  var groups: [Group] = []
  var updated: Date?
  var tier: String?
  var tierDate: Date?
  var masked: String {
    let parts = id.split(separator: "@")
    guard parts.count == 2 else { return "未识别账号" }
    return
      "\(parts[0].prefix(1))•••\(parts[0].count > 3 ? String(parts[0].suffix(2)) : "")@\(parts[1])"
  }
}
func identity(_ text: String) -> String? {
  guard let m = text.firstMatch(of: /Signed in as ([^\s@]+@[^\s@]+) \(Google OAuth\)/) else {
    return nil
  }
  return String(m.1).lowercased()
}
if CommandLine.arguments == [CommandLine.arguments[0], "--read-plan"] {
  Subscription.handleInput()
}
typealias Runner = ([String]) async -> (Int32, String)
func official(_ args: [String]) async -> (Int32, String) {
  await withCheckedContinuation { cont in
    DispatchQueue.global().async {
      let p = Process()
      let pipe = Pipe()
      guard let cli = LiteCLI.find() else {
        cont.resume(returning: (-2, ""))
        return
      }
      let environment = QueryRoute.current()
      p.environment = environment
      p.executableURL = cli
      if args == ["subscription"], let url = p.executableURL {
        guard let value = Subscription.lookup(url, environment: environment),
          let data = try? JSONEncoder().encode(value)
        else {
          cont.resume(returning: (1, ""))
          return
        }
        cont.resume(returning: (0, String(decoding: data, as: UTF8.self)))
        return
      }
      p.arguments = args
      p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
      p.standardInput = FileHandle.nullDevice
      let capture = args.count > 1
      let errors = Pipe()
      let reader = CLIErrorReader()
      p.standardError = capture ? errors.fileHandleForWriting : FileHandle.nullDevice
      p.standardOutput = capture ? pipe.fileHandleForWriting : FileHandle.nullDevice
      do { try p.run() } catch {
        cont.resume(returning: (-1, ""))
        return
      }
      if capture {
        pipe.fileHandleForWriting.closeFile()
        errors.fileHandleForWriting.closeFile()
        reader.start(errors)
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + (args == ["login"] ? 180 : 30)) {
        if p.isRunning { p.terminate() }
      }
      let login = args == ["login"] && UserDefaults.standard.bool(forKey: "closeCallback")
      let ports = login ? LoginCallback.observe(p) : []
      let data = capture ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
      p.waitUntilExit()
      if login { LoginCallback.schedule(ports, success: p.terminationStatus == 0) }
      let output = String(decoding: data, as: UTF8.self)
      let network = capture && reader.failed()
      if capture && p.terminationStatus != 0
        && (network || p.terminationReason == .uncaughtSignal || QueryRoute.classify(output))
      {
        cont.resume(returning: (QueryRoute.networkFailure, ""))
      } else {
        cont.resume(returning: (p.terminationStatus, output))
      }
    }
  }
}

@MainActor final class Model: ObservableObject {
  let location = LocationState()
  let ledger: UsageLedger
  let hover = ResetHover()
  @Published var gaugeGroup =
    GaugeGroup(rawValue: UserDefaults.standard.string(forKey: "gaugeGroup") ?? "") ?? .gemini
  {
    didSet { if persist { UserDefaults.standard.set(gaugeGroup.rawValue, forKey: "gaugeGroup") } }
  }
  @Published var autoQuota = UserDefaults.standard.object(forKey: "autoQuota") as? Bool ?? true {
    didSet { if persist { UserDefaults.standard.set(autoQuota, forKey: "autoQuota") } }
  }
  @Published var showIP = UserDefaults.standard.bool(forKey: "showIP") {
    didSet {
      if persist { UserDefaults.standard.set(showIP, forKey: "showIP") }
      if !showIP { location.clear() } else if persist { location.refresh() }
    }
  }
  @Published var closeCallback = UserDefaults.standard.bool(forKey: "closeCallback") {
    didSet { if persist { UserDefaults.standard.set(closeCallback, forKey: "closeCallback") } }
  }
  @Published var profiles: [Profile] = []
  @Published var missingCLI = false
  @Published var active: String?
  @Published var busy = ""
  @Published var note = ""
  @Published var target: String?
  @Published var editing: String?
  @Published var alias = ""
  let run: Runner
  let persist: Bool
  init(_ runner: @escaping Runner = official, persist: Bool = true) {
    ledger = UsageLedger(persist: persist)
    run = runner
    self.persist = persist
    if persist, let bytes = UserDefaults.standard.data(forKey: "profiles"),
      let saved = try? JSONDecoder().decode([Profile].self, from: bytes)
    {
      profiles = saved
      for i in profiles.indices where profiles[i].colorIndex == nil {
        profiles[i].colorIndex = nextColor()
      }
      save()
    }
  }
  func removeRecord(_ profile: Profile) {
    guard busy.isEmpty, active != profile.id else { return }
    if editing == profile.id {
      editing = nil
      alias = ""
    }
    profiles.removeAll { $0.id == profile.id }
    let key = profile.usageKey
    ledger.windows.removeAll { $0.key == key }
    ledger.save()
    save()
  }
  func rename(_ id: String, to name: String) {
    guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
    profiles[i].alias = String(name.prefix(32))
    save()
  }
  func nextColor() -> Int {
    let used = Set(profiles.compactMap(\.colorIndex))
    return Profile.palette.indices.first { !used.contains($0) } ?? profiles.count
      % Profile.palette.count
  }
  func save() {
    if persist {
      UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: "profiles")
    }
  }
  @Published var networkUnavailable = false
  private func query(_ arguments: [String]) async -> (Int32, String) {
    let result = await run(arguments)
    guard result.0 == QueryRoute.networkFailure else { return result }
    try? await Task.sleep(nanoseconds: 650_000_000)
    let retry = await run(arguments)
    if retry.0 == QueryRoute.networkFailure {
      networkUnavailable = true
      note =
        arguments.first == "login" ? "无法连接 Google 认证服务，请检查网络或软路由。仅显示历史额度。" : "额度服务连接失败，仅显示历史记录。"
    }
    return retry
  }
  func status() async -> String? {
    let (code, out) = await query(["login", "--status"])
    missingCLI = code == -2
    return code == 0 ? identity(out) : nil
  }
  func subscription() async -> Subscription? {
    let (code, text) = await run(["subscription"])
    return code == 0 ? Subscription.parse(Data(text.utf8)) : nil
  }
  func update(switching: Bool = false, forcePlan: Bool = false, quotaOnly: Bool = false) async {
    guard busy.isEmpty else { return }
    let expected = target
    editing = nil
    target = nil
    note = ""
    busy = "正在核对账号…"
    defer { busy = "" }
    defer { if active == nil { ledger.observe(nil) } }
    networkUnavailable = false
    var current = await status()
    if networkUnavailable {
      active = nil
      return
    }
    if quotaOnly && current == nil {
      active = nil
      note = "未能核实账号，暂不显示菜单栏额度。"
      return
    }
    if missingCLI {
      active = nil
      return
    }
    if switching {
      guard current == active else {
        active = nil
        note = "登录状态已变，请刷新后再切换。"
        return
      }
      ledger.stop()
      if current != nil {
        busy = "正在退出 Antigravity…"
        guard await run(["logout"]).0 == 0 else {
          active = nil
          note = "AGY 退出失败，请刷新确认。"
          return
        }
        active = nil
      }
      busy = "请在浏览器中选择 Google 账号…"
      let code = await run(["login"]).0
      current = await status()
      if networkUnavailable {
        active = nil
        return
      }
      if code != 0 && current == nil {
        note = "登录未完成，请重新登录 AGY。"
        return
      }
    }
    var plan: Subscription?
    if current == nil && !switching && (forcePlan || profiles.first?.tier == nil) {
      busy = "正在核对订阅…"
      plan = await subscription()
      current = plan?.email
    }
    active = current
    guard let email = current else {
      note = "未能核实 AGY 登录状态，请检查网络后刷新。"
      return
    }
    var account = profiles.first { $0.id == email } ?? Profile(id: email)
    if account.colorIndex == nil { account.colorIndex = nextColor() }
    ledger.observe(account)
    let due = (account.tierDate?.timeIntervalSinceNow ?? -9999) < -1800
    if !quotaOnly && plan == nil && (switching || forcePlan || due) {
      busy = "正在核对订阅…"
      plan = await subscription()
    }
    if let info = plan {
      guard info.email == email else {
        active = nil
        note = "账号已变化，请重新刷新。"
        return
      }
      account.tier = info.label
      account.tierDate = Date()
    } else if !quotaOnly && (switching || forcePlan || due) {
      if account.tier != nil { note = "未能更新订阅，显示上次查询结果。" }
    }
    profiles.removeAll { $0.id == email }
    profiles.insert(account, at: 0)
    save()
    if switching && expected != "" && expected != email { note = "登录的账号与所选账号不同，已显示实际账号。" }
    busy = "正在更新额度…"
    let (code, out) = await query(["usage", "--json"])
    if networkUnavailable {
      active = nil
      return
    }
    var confirmed = await status()
    if networkUnavailable {
      active = nil
      return
    }
    if confirmed == nil && plan != nil { confirmed = await subscription()?.email }
    guard confirmed == email else {
      active = nil
      note = "账号状态有变化，已丢弃本次额度。"
      return
    }
    guard code == 0,
      let groups = try? JSONDecoder().decode(ResultData.self, from: Data(out.utf8)).command.data
        .groups,
      !groups.isEmpty
    else {
      note += " 额度更新失败，仅保留上次记录。"
      return
    }
    ledger.checkpoint()
    account.groups = groups
    account.updated = Date()
    profiles[0] = account
    save()
  }
}

@MainActor final class ResetHover: ObservableObject {
  @Published var tip: (id: String, text: String, y: CGFloat)?
  func enter(_ id: String, reset: Date?, y: CGFloat) {
    guard let reset else {
      tip = nil
      return
    }
    let text = "预计恢复时间 " + Beijing.display(reset)
    if tip?.id != id || tip?.text != text || tip?.y != y { tip = (id, text, y) }
  }
  func leave(_ id: String) { if tip?.id == id { tip = nil } }
}
struct ResetOverlay: View {
  @ObservedObject var hover: ResetHover
  var body: some View {
    if let tip = hover.tip {
      Text(tip.text).font(.system(size: 12, weight: .medium)).monospacedDigit()
        .foregroundStyle(.white).lineLimit(1).fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
        .offset(x: -28, y: max(4, tip.y - 30)).allowsHitTesting(false)
    }
  }
}
struct QuotaRow: View {
  let hover: ResetHover
  let rowID: String
  let limit: Limit
  let now: Date
  let sampled: Date?
  var body: some View {
    let estimated = limit.estimate(at: now, sampled: sampled)
    let f = estimated ? 1 : limit.fraction ?? 0
    HStack(spacing: 5) {
      Text(limit.window == "weekly" ? "每周" : limit.window == "5h" ? "5 小时" : limit.window).frame(
        width: 39, alignment: .leading)
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.secondary.opacity(0.16))
          if estimated {
            Path { line in
              line.move(to: CGPoint(x: 0, y: 3))
              line.addLine(to: CGPoint(x: geo.size.width, y: 3))
            }.stroke(Color.blue, style: StrokeStyle(lineWidth: 6, dash: [6, 2])).clipShape(
              Capsule())
          } else {
            Capsule().fill(f < 0.2 ? Color.red : f < 0.5 ? .orange : .green).frame(
              width: geo.size.width * f)
          }
        }
      }.frame(height: 6)
      if estimated {
        Text("预计 100%").fontWeight(.semibold).foregroundStyle(.blue).frame(
          width: 100, alignment: .trailing)
      } else {
        Text(limit.fraction == nil ? "—" : "\(Int(f*100))%").fontWeight(.semibold).foregroundStyle(
          .primary
        ).frame(width: 37, alignment: .trailing)
        Text(limit.countdown(now)).frame(width: 58, alignment: .trailing)
      }
    }.font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
      .overlay {
        GeometryReader { proxy in
          Color.clear.contentShape(Rectangle())
            .onContinuousHover { phase in
              switch phase {
              case .active:
                hover.enter(rowID, reset: limit.reset, y: proxy.frame(in: .named("panel")).minY)
              case .ended: hover.leave(rowID)
              }
            }
            .onDisappear { hover.leave(rowID) }
        }.padding(.leading, -77).padding(.vertical, -2.5)
      }
  }
}
struct Card: View {
  @ObservedObject var model: Model
  let profile: Profile
  var selected: Bool { model.active == profile.id }
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        let name = profile.alias.isEmpty ? profile.masked : profile.alias
        Text(String(name.prefix(1)).uppercased()).font(.title3.bold()).foregroundStyle(.white)
          .frame(width: 31, height: 31).background(profile.tint.gradient, in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
          if !profile.alias.isEmpty {
            Text(profile.masked).font(.caption).foregroundStyle(.secondary)
          } else {
            Text("Google 账号").font(.caption).foregroundStyle(.secondary)
          }
        }
        Spacer()
        let tier = profile.tier ?? "未知"
        let color: Color =
          tier.hasPrefix("Ultra")
          ? .purple : tier == "Pro" ? .blue : tier == "Plus" ? .orange : .secondary
        Text(!selected && profile.tier != nil ? tier + " · 历史" : tier).font(
          .system(size: 11, weight: .semibold)
        ).lineLimit(1).frame(maxWidth: 72)
          .fixedSize(horizontal: true, vertical: false).padding(.horizontal, 7).padding(
            .vertical, 4
          )
          .foregroundStyle(color).background(color.opacity(0.13), in: Capsule())
          .help(
            (selected ? "订阅等级 · " : "上次订阅等级 · ") + tier
              + (profile.tierDate.map { " · " + $0.formatted() } ?? ""))
        if selected {
          Text("使用中").font(.caption.bold()).padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(.white).background(.blue, in: Capsule())
        } else {
          Button("切换") { model.target = profile.id }.buttonStyle(.bordered)
        }
        Menu {
          Button("修改备注") {
            model.alias = profile.alias
            model.editing = profile.id
          }
          if !selected {
            Button("移除本地记录") {
              model.removeRecord(profile)
            }
          }
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      }.disabled(!model.busy.isEmpty || model.target != nil)
      if model.editing == profile.id {
        HStack {
          TextField("账号备注", text: $model.alias)
          Button("保存") {
            model.rename(profile.id, to: model.alias)
            model.editing = nil
          }
          Button("取消") { model.editing = nil }
        }
      }
      TimelineView(.periodic(from: .now, by: 60)) { time in
        VStack(spacing: 8) {
          ForEach(profile.groups.indices, id: \.self) { i in
            let group = profile.groups[i]
            HStack(alignment: .top, spacing: 5) {
              Text(
                group.name == "Gemini Models"
                  ? "Gemini" : group.name == "Claude and GPT models" ? "Claude/GPT" : group.name
              )
              .font(.system(size: 11.5, weight: .medium)).frame(width: 72, alignment: .leading)
              VStack(spacing: 5) {
                ForEach(group.buckets.indices, id: \.self) { j in
                  QuotaRow(
                    hover: model.hover, rowID: "\(profile.id)-\(i)-\(j)", limit: group.buckets[j],
                    now: time.date, sampled: profile.updated)
                }
              }
            }
          }
        }
      }
      if let stamp = profile.updated {
        Text(
          (selected ? "更新于 " : "历史记录 · ") + stamp.formatted(.dateTime.month().day().hour().minute())
        )
        .font(.caption).foregroundStyle(.secondary)
      }
    }.padding(12)
      .background(
        selected ? Color.blue.opacity(0.09) : Color.secondary.opacity(0.08),
        in: RoundedRectangle(cornerRadius: 14)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.blue.opacity(0.6) : .clear))
  }
}

struct Panel: View {
  @ObservedObject var model: Model
  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(nsImage: mark(33))
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text("Antigravity 账号").font(.system(size: 15, weight: .bold)).fixedSize()
            if model.showIP {
              LocationBadge(state: model.location).frame(maxWidth: 124, alignment: .leading)
            }
          }
          Text("\(model.profiles.count) 个账号 · 剩余额度与重置时间").font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if !model.busy.isEmpty {
          ProgressView().controlSize(.small)
        } else {
          Button {
            if model.showIP { model.location.refresh() }
            Task { await model.ledger.reload() }
            Task { await model.update(forcePlan: true) }
          } label: {
            Image(systemName: "arrow.clockwise")
          }.buttonStyle(.plain).disabled(model.target != nil).help(
            model.showIP ? "刷新订阅、额度和 IP 位置" : "刷新订阅和额度")
        }
        Menu {
          Picker("左右圆弧", selection: $model.gaugeGroup) {
            ForEach(GaugeGroup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          Toggle("通过 IPinfo 查询出口位置", isOn: $model.showIP)
          Toggle("自动关闭 Chrome 登录成功页", isOn: $model.closeCallback).disabled(!model.busy.isEmpty)
          Toggle("AGY 运行时每 5 分钟刷新额度", isOn: $model.autoQuota)
          Divider()
          Button("打开 Antigravity") {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Antigravity.app"))
          }
          Divider()
          Button("退出 AGY Switch") { NSApp.terminate(nil) }.disabled(!model.busy.isEmpty)
        } label: {
          Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      }.padding(.horizontal, 4)
      if let target = model.target {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            target.isEmpty
              ? "登录其他账号" : "切换到 " + (model.profiles.first { $0.id == target }?.masked ?? "")
          ).bold()
          Text(
            model.active == nil
              ? "将在浏览器中打开 AGY 官方登录页。" : "将先退出本机 AGY，再由你在浏览器中选择账号。请先保存工作。若取消登录，原账号不会自动恢复。"
          )
          .font(.callout).fixedSize(horizontal: false, vertical: true)
          HStack {
            Spacer()
            Button("取消") { model.target = nil }
            Button(model.active == nil ? "继续登录" : "退出 AGY 并登录") {
              Task { await model.update(switching: true) }
            }.buttonStyle(.borderedProminent)
          }
        }.padding(12).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
      }
      if !model.busy.isEmpty || !model.note.isEmpty {
        Text(model.busy.isEmpty ? model.note : model.busy).font(.callout).frame(
          maxWidth: .infinity, alignment: .leading
        ).fixedSize(horizontal: false, vertical: true)
      }
      if model.missingCLI {
        VStack(spacing: 10) {
          Text("需要 Antigravity CLI").font(.headline)
          Text("未找到可验证的 Google 官方命令行工具。请安装最新版 CLI，再点右上角刷新。").multilineTextAlignment(.center)
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Link("打开 Google 官方下载页", destination: URL(string: "https://antigravity.google/download/")!)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          VStack(spacing: 9) {
            ForEach(model.profiles) { p in Card(model: model, profile: p) }
            if model.profiles.isEmpty {
              Image(systemName: "person.crop.circle.badge.plus").font(.largeTitle).padding(.top, 35)
              Text("通过官方 AGY 登录后，这里会显示账号和额度。").foregroundStyle(.secondary)
            }
          }.padding(1)
        }
        HStack {
          Button {
            model.target = ""
          } label: {
            Label(model.active == nil ? "登录账号" : "添加账号", systemImage: "plus").fontWeight(.medium)
          }
          .buttonStyle(.plain).disabled(!model.busy.isEmpty || model.target != nil)
          Spacer()
          Text("仅刷新当前账号").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 4)
      }
      UsageFooter(ledger: model.ledger, profiles: model.profiles)
    }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
      .coordinateSpace(name: "panel")
      .overlay(alignment: .topTrailing) { ResetOverlay(hover: model.hover) }
  }
}
func menuFrame(anchor: NSPoint, visible: NSRect, height: CGFloat) -> NSRect {
  let width = min(Layout.width, visible.width - 16)
  let h = min(height, visible.height - 16)
  let x = min(max(anchor.x - width / 2, visible.minX + 8), visible.maxX - width - 8)
  let top = min(visible.maxY - 6, max(visible.minY + h + 8, anchor.y - 6))
  return NSRect(x: x.rounded(), y: top - h, width: width, height: h)
}
final class MenuWindow: NSPanel {
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}
@MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let model = Model()
  let panel = MenuWindow(
    contentRect: NSRect(x: 0, y: 0, width: Layout.width, height: Layout.double),
    styleMask: [.borderless], backing: .buffered, defer: false)
  var item: NSStatusItem!
  var changes: AnyCancellable?
  var appearanceObserver: NSKeyValueObservation?
  var previous: MenuRings?
  var previousDark: Bool?
  var previousTooltip: String?
  var lastPoll = Date()
  func drawGauge() {
    guard let button = item?.button else { return }
    let profile = model.profiles.first { $0.id == model.active }
    let now = Date()
    let gauge = MenuGauge.read(profile, group: model.gaugeGroup, now: now)
    let claude = MenuGauge.read(profile, group: .claude, now: now)
    let rings = MenuRings(sides: gauge, bottom: claude.tighter)
    let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    // Assigning an image can itself emit an effectiveAppearance notification.
    if rings != previous || dark != previousDark {
      previous = rings
      previousDark = dark
      button.image = rings.icon(dark: dark)
    }
    let stamp = profile?.updated.map { " · " + Beijing.display($0) } ?? ""
    let tooltip =
      model.networkUnavailable
      ? "网络连接失败 · 打开面板查看历史记录，点击刷新重试"
      : "\(model.gaugeGroup.rawValue)\(stamp)\n左 · 每周 \(gauge.week.text)　右 · 5 小时 \(gauge.five.text)\n底部 · Claude/GPT 取较低值\n每周 \(claude.week.text)　5 小时 \(claude.five.text)"
    if previousTooltip != tooltip {
      previousTooltip = tooltip
      button.toolTip = tooltip
    }
  }
  var anchor = NSPoint.zero
  var display: NSScreen?
  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    drawGauge()
    appearanceObserver = item.button?.observe(\.effectiveAppearance, options: [.new]) {
      [weak self] _, _ in
      DispatchQueue.main.async {
        guard let self, let button = self.item.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if self.previousDark != dark { self.drawGauge() }
      }
    }
    item.button?.target = self
    item.button?.action = #selector(toggle)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.acceptsMouseMovedEvents = true
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
    panel.delegate = self
    let view = NSHostingView(
      rootView: Panel(model: model).background(
        .regularMaterial, in: RoundedRectangle(cornerRadius: 20)))
    view.sizingOptions = []
    panel.contentView = view
    changes = model.objectWillChange.debounce(for: .milliseconds(40), scheduler: RunLoop.main).sink
    { [weak self] _ in
      self?.drawGauge()
      if self?.panel.isVisible == true { self?.position() }
    }
    let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        self.drawGauge()
        self.model.ledger.checkpoint()
        if self.model.autoQuota && !self.model.missingCLI && self.model.busy.isEmpty
          && self.model.editing == nil && self.model.target == nil
          && Date().timeIntervalSince(self.lastPoll) >= (self.model.networkUnavailable ? 90 : 300)
          && !NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.google.antigravity"
          ).isEmpty
        {
          self.lastPoll = Date()
          await self.model.update(quotaOnly: true)
        }
        if self.panel.isVisible { await self.model.ledger.reload() }
      }
    }
    timer.tolerance = 5
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      if !self.panel.isVisible { self.show() }
    }
  }
  func applicationWillTerminate(_ notification: Notification) { model.ledger.stop() }
  func position() {
    guard let screen = display else { return }
    var h: CGFloat = model.missingCLI || model.profiles.count < 2 ? Layout.single : Layout.double
    h += 100
    if model.target != nil { h += 126 }
    if model.editing != nil { h += 42 }
    if !model.busy.isEmpty || !model.note.isEmpty { h += 48 }
    let frame = menuFrame(anchor: anchor, visible: screen.visibleFrame, height: h)
    if frame != panel.frame { panel.setFrame(frame, display: true) }
  }
  func show() {
    guard let b = item.button, let w = b.window else { return }
    let rect = w.convertToScreen(b.convert(b.bounds, to: nil))
    let mouse = NSEvent.mouseLocation
    let clicked = NSApp.currentEvent?.type == .leftMouseUp
    display =
      (clicked ? NSScreen.screens.first { $0.frame.contains(mouse) } : nil) ?? w.screen
      ?? NSScreen.main
    guard let screen = display else { return }
    let x = clicked && !rect.insetBy(dx: -10, dy: -4).contains(mouse) ? mouse.x : rect.midX
    anchor = NSPoint(
      x: screen.frame.minX...screen.frame.maxX ~= x ? x : screen.frame.midX,
      y: screen.visibleFrame.maxY)
    model.hover.tip = nil
    if model.showIP { model.location.refresh() }
    model.ledger.checkpoint()
    Task { await model.ledger.reload() }
    position()
    NSApp.activate(ignoringOtherApps: true)
    panel.makeKeyAndOrderFront(nil)
    let fresh =
      model.profiles.first(where: { $0.id == model.active })?.updated.map {
        abs($0.timeIntervalSinceNow) < 30
      } ?? false
    if !fresh && model.target == nil && model.editing == nil && model.busy.isEmpty {
      lastPoll = Date()
      Task { await model.update() }
    }
  }
  func windowDidResignKey(_ notification: Notification) {
    model.hover.tip = nil
    panel.orderOut(nil)
  }
  func applicationDidChangeScreenParameters(_ notification: Notification) { panel.orderOut(nil) }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if !panel.isVisible { show() }
    return true
  }
  @objc func toggle() {
    if panel.isVisible { panel.orderOut(nil) } else { show() }
  }
}
MainActor.assumeIsolated {
  let app = NSApplication.shared
  #if CHECKS
    if CommandLine.arguments.contains("--icons") {
      generateIcons()
      exit(0)
    }
    Task {
      await test()
      exit(0)
    }
    app.run()
  #else
    let delegate = App()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  #endif
}
