import SwiftUI

// MARK: - 配色（复刻 MacMonitor 设计语言，跟随系统深浅色自动切换）

enum Palette {
    /// 深浅色动态颜色：随系统外观实时切换
    private static func dyn(_ light: Color, _ dark: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(dark) : NSColor(light)
        })
    }

    // 主文字（浅色=藏青，深色=近白）
    static let navy = dyn(Color(red: 0.08, green: 0.15, blue: 0.23),
                          Color(red: 0.92, green: 0.94, blue: 0.97))
    // 次要文字
    static let subGray = dyn(Color(red: 0.19, green: 0.26, blue: 0.34), Color(white: 0.89))
    // 弱化文字
    static let faintGray = dyn(Color(red: 0.24, green: 0.31, blue: 0.39), Color(white: 0.83))
    // 温度瓦片背景
    static let tileBg = dyn(Color(white: 1.0).opacity(0.75), Color(white: 0.22).opacity(0.55))
    // 描边/分隔线
    static let line = dyn(Color(red: 0.08, green: 0.15, blue: 0.23).opacity(0.05),
                          Color.white.opacity(0.09))
    // 进度条/圆环轨道
    static let track = dyn(Color(red: 0.08, green: 0.15, blue: 0.23).opacity(0.07),
                           Color.white.opacity(0.11))
    // 强调色（深浅色通用）
    static let cpu = Color(red: 0.03, green: 0.52, blue: 0.99)
    static let mem = Color(red: 0.10, green: 0.75, blue: 0.38)
    static let net = Color(red: 0.00, green: 0.66, blue: 0.93)
    static let power = dyn(Color(red: 0.82, green: 0.46, blue: 0.02), Color.orange)
    static let purple = Color(red: 0.48, green: 0.36, blue: 0.88)
    static let cyan = Color(red: 0.00, green: 0.78, blue: 0.87)
    static let tempRed = Color(red: 0.94, green: 0.30, blue: 0.28)
}

// MARK: - 圆环仪表（复刻 MacMonitor 卡片左上的圆环+图标）

struct GaugeRing: View {
    let progress: Double
    let color: Color
    let icon: String
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            Circle()
                .stroke(Palette.track, style: StrokeStyle(lineWidth: 5, lineCap: .round))
            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0), 1)))
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if !icon.isEmpty {
                Image(systemName: icon)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundColor(color)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 胶囊徽章（复刻 MacMonitor 的彩色 pill）

struct Pill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.13)))
    }
}

// MARK: - 模块卡片容器（白色圆角 + 彩色小图标标题，复刻 "Temperature Overview" 卡样式）

struct ModuleCard<Content: View>: View {
    let title: String
    let icon: String
    let color: Color
    var onOpen: (() -> Void)? = nil
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        let card = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(color)
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Palette.navy)
                Spacer()
                if onOpen != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(hovering ? color : Palette.subGray)
                }
            }
            content
        }
        .padding(14)
        .dataSurface()
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous)
            .strokeBorder(hovering && onOpen != nil ? color.opacity(0.55) : .clear, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 17))
        .onHover { if onOpen != nil { hovering = $0 } }

        if let onOpen = onOpen {
            Button(action: onOpen) { card }
                .buttonStyle(PressScaleStyle())
        } else {
            card
        }
    }
}

// MARK: - 详情页定义

enum DetailPage: String {
    case settings, ports, cpu, gpu, memory, temps, fans, network, disk, power

    var title: String {
        switch self {
        case .settings: return L("Settings")
        case .ports: return L("Ports & devices")
        case .gpu: return "GPU"
        case .cpu: return L("Processor")
        case .memory: return L("Memory")
        case .temps: return L("Temperature")
        case .fans: return L("Fans")
        case .network: return L("Network")
        case .disk: return L("Disk")
        case .power: return L("Power")
        }
    }
}

// MARK: - 主控制台

// 滑出屏幕时冻结总览，切页和详情采样不应重新创建总览里的图表。
private struct Dashboard<Content: View>: View, Equatable {
    let revision: UInt
    let minutes: Int
    let modules: Set<String>
    let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && lhs.minutes == rhs.minutes && lhs.modules == rhs.modules
    }

    var body: some View { content() }
}

struct RootView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var settings = SettingsStore.shared
    var onQuit: () -> Void = { NSApp.terminate(nil) }
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var gpuChart = 0
    @State private var detail: DetailPage?
    /// 安装风扇辅助工具前的确认提示（详情页扩展中也使用，不能 private）
    @State var showHelperInstallPrompt = false
    /// 从内存清理页发起的安装：装完后自动执行一次 purge
    @State var helperInstallPurgeAfter = false

    var p: PanelState { monitor.panel }

    // 保留总览和滚动位置，返回时无需重建所有图表。窗口玻璃不参与移动。
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Dashboard(revision: monitor.dashboardRevision, minutes: settings.chartMinutes,
                          modules: settings.enabledModules) { consolePage }
                    .equatable()
                    .offset(x: detail == nil ? 0 : -geometry.size.width)
                    .allowsHitTesting(detail == nil)
                    .accessibilityHidden(detail != nil)
                if let d = detail {
                    detailPage(d)
                        .transition(reduceMotion ? .identity : .move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipped()
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PanelBackdrop())
        // 安装风扇辅助工具统一确认提示（主界面与详情页共用）
        .confirmationDialog(helperAction,
                            isPresented: $showHelperInstallPrompt,
                            titleVisibility: .visible) {
            Button(helperAction) {
                monitor.autoPurgeAfterInstall = helperInstallPurgeAfter
                monitor.installOrUpdateHelper()
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(helperInstallPurgeAfter ? L("Install the privileged helper and clear memory caches now?")
                                         : L("Fan control requires administrator approval. Continue?"))
        }
    }

    private var helperAction: String {
        helperInstallPurgeAfter ? L("Install helper") : monitor.fanHelperAction
    }

    private var consolePage: some View {
        VStack(spacing: 10) {
            header
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    if !MonitorModule.allCases.contains(where: { settings.isEnabled($0) && ($0 != .fans || monitor.hasFans) }) {
                        Button(L("Display modules")) { openDetail(.settings) }
                            .padding(.top, 24)
                    }
                    if settings.isEnabled(.overview) { overviewGrid }
                    if settings.isEnabled(.ports) { portsCard }
                    if settings.isEnabled(.thermals), !p.temps.isEmpty { thermalsCard }
                    if settings.isEnabled(.fans), !p.fans.isEmpty { fansCard }
                    if settings.isEnabled(.network) { networkCard }
                    if settings.isEnabled(.disk) { diskCard }
                    if settings.isEnabled(.power), p.power != nil || p.battery != nil { powerCard }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }
        }
    }

    // 详情页
    private func detailPage(_ d: DetailPage) -> some View {
        VStack(spacing: 10) {
            detailHeader(d)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) { detailContent(d) }
                    .padding(.horizontal, 2)
            }
        }
    }

    private func detailHeader(_ d: DetailPage) -> some View {
        HStack(spacing: 9) {
            Button(action: { openDetail(nil) }) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(Palette.navy)
                    .frame(width: 32, height: 32)
                    .navigationGlass(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .help(L("Back") + " (Esc)")
            Text(d.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(Palette.navy)
            Spacer()
            if d == .fans {
                Button {
                    helperInstallPurgeAfter = false
                    showHelperInstallPrompt = true
                } label: {
                    Label(monitor.helperInstalling ? L("Installing…") : monitor.fanHelperAction,
                          systemImage: monitor.helperOutdated ? "arrow.triangle.2.circlepath" : "arrow.down.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(monitor.helperOutdated || !monitor.fanCapability ? Palette.navy : Palette.subGray)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, 10).frame(height: 30)
                        .navigationGlass(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(monitor.helperInstalling || monitor.curve.active)
                .help(monitor.curve.active ? L("Stop the curve before changing the helper.") : monitor.fanHelperAction)
            }
            if d != .ports && d != .settings { PeriodPicker() }
        }
    }

    @ViewBuilder
    private func detailContent(_ d: DetailPage) -> some View {
        switch d {
        case .settings: SettingsView(monitor: monitor)
        case .ports: portsDetail
        case .gpu: gpuDetail
        case .cpu: cpuDetail
        case .memory: memoryDetail
        case .temps: tempsDetail
        case .fans: fansDetail
        case .network: networkDetail
        case .disk: diskDetail
        case .power: powerDetail
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 37, height: 37)
                .accessibilityHidden(true)
            Text("MacMeter").font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.87).foregroundColor(Palette.navy)
            Spacer()
            PeriodPicker()
            HStack(spacing: 3) {
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "waveform.path.ecg.rectangle").frame(width: 26, height: 26)
                }
                .help(L("Open Activity Monitor"))
                Button { openDetail(.settings) } label: {
                    Image(systemName: "gearshape")
                        .foregroundColor(Palette.subGray)
                        .frame(width: 26, height: 26)
                }
                .help(L("Console Settings"))
                Button(action: onQuit) {
                    Image(systemName: "power").frame(width: 26, height: 26)
                }
                .help(L("Quit MacMeter"))
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .navigationGlass(Capsule(), interactive: false)
        }
        .buttonStyle(.plain)
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(Palette.subGray)
        .padding(.horizontal, 3)
    }

    static let barItemOptions: [(id: String, icon: String, label: String)] = [
        ("cpu", MetricIcon.cpu, "CPU"), ("temp", "thermometer", L("Temperature")),
        ("mem", MetricIcon.memory, L("Memory")), ("pwr", "bolt.fill", L("System Power")),
        ("net", "arrow.up.arrow.down", L("Network")), ("disk", "internaldrive", L("Disk")),
        ("bat", "battery.100", L("Battery")), ("fan", "fanblades", L("Fans"))
    ]

    private var overviewGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            overviewButton(.cpu) {
                overviewTile(label: "CPU", color: Palette.cpu, icon: MetricIcon.cpu, progress: p.cpuTotal / 100,
                             big: String(format: "%.0f%%", p.cpuTotal), sub: cpuSub) {
                    trend(.init(.cpu, "CPU", Palette.cpu), compact: true)
                    Text(String(format: "%@ %.0f%%", L("System"), p.cpuSystem))
                }
            }
            overviewButton(.memory) {
                overviewTile(label: L("Memory"), color: Palette.mem, icon: MetricIcon.memory, progress: memFrac,
                             big: String(format: "%.0f%%", memFrac * 100),
                             sub: "\(Fmt.bytes(p.memUsed)) / \(Fmt.bytes(p.memTotal))") {
                    Text(L("Memory Pressure"))
                    Spacer()
                    Circle().fill(pressureColor).frame(width: 6, height: 6)
                    Text(pressureLabel)
                }
            }
            if p.gpuUsage != nil || p.gpuTemp != nil {
                overviewButton(.gpu) {
                    overviewTile(label: "GPU", color: Palette.purple, icon: MetricIcon.gpu,
                                 progress: (p.gpuUsage ?? p.gpuTemp ?? 0) / 100,
                                 big: p.gpuUsage.map { String(format: "%.0f%%", $0) }
                                     ?? p.gpuTemp.map { String(format: "%.0f °C", $0) } ?? "—",
                                 sub: [p.gpuTemp.map { String(format: "%.0f °C", $0) }, p.gpuWatts.map(Fmt.watts)].compactMap { $0 }.joined(separator: " · ")) {
                        trend(.init(.gpu, "GPU", Palette.purple), compact: true)
                    }
                }
            }
            if p.power != nil || p.battery != nil {
                overviewButton(.power) {
                    overviewTile(label: L("Power"), color: Palette.power, icon: "bolt.fill",
                                 progress: batteryProgress,
                                 big: p.power?.systemWatts.map { String(format: "%.1f W", $0) } ?? batteryText,
                                 sub: p.power?.chip.map { "\($0.label)  \(Fmt.watts($0.watts))" } ?? batterySub) {
                        trend(.init(.system, L("System Power"), Palette.power), compact: true)
                        if p.battery != nil {
                            Image(systemName: "battery.100")
                            Text(batteryText)
                        }
                    }
                }
            }
        }
    }

    private var pressureColor: Color {
        p.memPressureLevel == 1 ? Palette.mem : p.memPressureLevel == 2 ? Palette.power : Palette.tempRed
    }

    var pressureLabel: String {
        p.memPressureLevel == 1 ? L("Low") : p.memPressureLevel == 2 ? L("Medium") : L("High")
    }

    func openDetail(_ page: DetailPage?) {
        monitor.navigate(to: page?.rawValue)
        withAnimation(reduceMotion ? nil : .timingCurve(0.25, 0.75, 0.30, 1, duration: 0.24)) {
            detail = page
        }
    }

    private func overviewButton(_ page: DetailPage, @ViewBuilder content: () -> some View) -> some View {
        Button(action: { openDetail(page) }) { content() }
            .buttonStyle(PressScaleStyle())
    }

    private func overviewTile<Bottom: View>(label: String, color: Color, icon: String,
                              progress: Double, big: String, sub: String,
                              @ViewBuilder bottom: () -> Bottom) -> some View {
        // MacMonitor 版式：圆环+图标 左上，标签右上，大数字右对齐，副信息右对齐
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 9) {
                GaugeRing(progress: progress, color: color, icon: icon, size: 40)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(label).font(.system(size: 11)).foregroundColor(Palette.subGray)
                    Text(big)
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Palette.navy)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            HStack(spacing: 0) {
                Spacer()
                Text(sub)
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundColor(Palette.faintGray)
                    .lineLimit(1)
            }
            HStack(spacing: 5) { bottom() }
                .font(.system(size: 10, weight: .medium)).monospacedDigit()
                .foregroundColor(Palette.subGray)
                .lineLimit(1)
                .frame(height: 22)
        }
        .padding(10)
        .dataSurface(radius: 18)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }

    private var cpuSub: String {
        var parts: [String] = []
        if let t = p.cpuTemp {
            parts.append(String(format: "%.0f °C", t))
        }
        if p.coreGroups.count > 1 {
            parts.append(p.coreGroups.map { "\($0.indices.count)\($0.id)" }.joined(separator: " + "))
        } else if !p.cpuCores.isEmpty { parts.append(String(format: L("%d cores"), p.cpuCores.count)) }
        return parts.joined(separator: " · ")
    }

    private var memFrac: Double {
        p.memTotal > 0 ? Double(p.memUsed) / Double(p.memTotal) : 0
    }

    var batteryProgress: Double {
        p.battery.map { Double($0.percent) / 100 } ?? 0
    }
    var batteryText: String {
        p.battery.map { "\($0.percent)%" } ?? "—"
    }
    private var batterySub: String {
        guard let b = p.battery else { return "" }
        if b.charging { return L("Charging") }
        if let m = b.timeToEmptyMinutes { return String(format: "%dh %02dm", m / 60, m % 60) }
        return b.acPowered ? L("AC Power") : L("On battery")
    }

    private var thermalsCard: some View {
        ModuleCard(title: L("Temperature Overview"), icon: "thermometer", color: Palette.tempRed,
                   onOpen: { openDetail(.temps) }) {
            let zones = p.hotZones
            HStack(spacing: 6) {
                ForEach(zones.isEmpty ? Array(p.temps.prefix(4)) : zones) { sensor in
                    VStack(spacing: 3) {
                        Text(L(sensor.label == "CPU Core" ? "CPU" : sensor.label))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Palette.subGray)
                        Text(String(format: "%.0f°", sensor.value))
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(sensor.value >= 75 ? Palette.tempRed : Palette.navy)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .help(sensor.key)
                }
            }
        }
    }

    private var fansCard: some View {
        ModuleCard(title: L("Fans & Cooling"), icon: "fanblades", color: Palette.cyan,
                   onOpen: { openDetail(.fans) }) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(p.fans) { fan in
                    VStack(spacing: 6) {
                        HStack {
                            Text(fan.name).font(.system(size: 11)).foregroundColor(Palette.subGray)
                            Spacer(minLength: 2)
                            Text(String(format: "%.0f RPM", fan.rpm))
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .monospacedDigit().foregroundColor(Palette.navy)
                        }
                        MeterBar(fraction: fan.rpm / max(fan.max, 1), color: Palette.cyan)
                    }
                }
            }
        }
    }

    var netPeakDown: Double { p.history.window(minutes: settings.chartMinutes).compactMap { $0.values[.down] }.max() ?? p.netDown }
    var netPeakUp: Double { p.history.window(minutes: settings.chartMinutes).compactMap { $0.values[.up] }.max() ?? p.netUp }

    private var networkCard: some View {
        ModuleCard(title: L("Network"), icon: "globe", color: Palette.net, onOpen: { openDetail(.network) }) {
            HStack(spacing: 8) {
                rateSubCard(label: L("Down"), value: Fmt.rate(p.netDown),
                            frac: p.netDown / max(netPeakDown, 1), color: Palette.cpu)
                rateSubCard(label: L("Up"), value: Fmt.rate(p.netUp),
                            frac: p.netUp / max(netPeakUp, 1), color: Palette.net)
            }
        }
    }

    private func rateSubCard(label: String, value: String, frac: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 5, height: 5)
                Text(label).font(.system(size: 11)).foregroundColor(Palette.subGray)
            }
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(Palette.navy)
            MeterBar(fraction: frac, color: color)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(color.opacity(0.07)))
    }

    // 磁盘
    private var diskCard: some View {
        ModuleCard(title: L("Disk Activity"), icon: "internaldrive", color: Palette.navy, onOpen: { openDetail(.disk) }) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                rateSubCard(label: L("Read"), value: Fmt.rate(p.diskRead),
                            frac: min(p.diskRead / 104_857_600, 1), color: Palette.mem)
                rateSubCard(label: L("Write"), value: Fmt.rate(p.diskWrite),
                            frac: min(p.diskWrite / 104_857_600, 1), color: Palette.power)
            }
        }
    }

    private var powerCard: some View {
        ModuleCard(title: L("Power"), icon: "bolt.fill", color: Palette.power, onOpen: { openDetail(.power) }) {
            if p.battery != nil {
                HStack {
                    Label(batteryText, systemImage: "battery.100")
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundColor(Palette.navy)
                    Spacer()
                    Pill(text: batterySub, color: Palette.mem)
                }
            }
            if let watts = p.power?.systemWatts {
                kvRow(label: L("System Power"), value: Fmt.watts(watts))
                trend(.init(.system, L("System Power"), Palette.power))
            }
            if let chip = p.power?.chip {
                kvRow(label: chip.label, value: Fmt.watts(chip.watts))
            }
            if let rated = p.power?.adapterWatts {
                kvRow(label: L("Adapter rating"), value: Fmt.watts(rated))
            }
        }
    }
}

// MARK: - 按压缩放按钮样式（点击动画）

struct PressScaleStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 纯 SwiftUI 自绘滑杆（截图青色粗轨道版式）——替代 NSSlider，规避 NSView 布局 NaN 陷阱
struct FanSlider: View {
    let min: Double
    let max: Double
    @Binding var value: Double
    var onCommit: () -> Void

    var body: some View {
        GeometryReader { geo in
            let span = (max - min) > 1 ? (max - min) : 1
            let frac = Swift.min(Swift.max((value - min) / span, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule()
                    .fill(LinearGradient(colors: [Palette.cyan.opacity(0.7), Palette.cyan],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * CGFloat(frac))
                Circle()
                    .fill(Color.white)
                    .frame(width: 22, height: 22)
                    .shadow(color: Palette.navy.opacity(0.25), radius: 3, y: 1)
                    .overlay(Circle().strokeBorder(Palette.cyan, lineWidth: 3))
                    .offset(x: geo.size.width * CGFloat(frac) - 11)
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = Swift.min(Swift.max(v.location.x / Swift.max(geo.size.width, 1), 0), 1)
                value = min + span * f
            }.onEnded { _ in
                onCommit()
            })
        }
        .frame(height: 22)
    }
}

// MARK: - 单风扇控制行（滑杆调速 + 自动按钮）

struct FanControlRow: View {
    let fan: FanInfo
    var onApply: (Double) -> Bool
    var onAuto: () -> Bool
    // 拖动只更新本行。提交后由 monitor 的写入保护期处理硬件回读延迟。
    @State private var pendingRPM: Double?
    @State private var applyFailed = false

    private var displayedRPM: Double {
        pendingRPM ?? (fan.forced ? fan.target ?? fan.rpm : fan.rpm)
    }

    var body: some View {
        VStack(spacing: 8) {
            // 状态行：风扇名 + 徽章 + 当前转速
            HStack(alignment: .firstTextBaseline) {
                Text(fan.name).font(.system(size: 11)).foregroundColor(Palette.subGray)
                if fan.forced {
                    Pill(text: L("Manual"), color: Palette.power)
                } else {
                    Pill(text: L("Auto"), color: Palette.mem)
                }
                if applyFailed {
                    Pill(text: L("Write failed"), color: Palette.tempRed)
                }
                Spacer()
                Text(String(format: "%.0f RPM", fan.rpm))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(Palette.navy)
            }
            // 目标大数字 + 恢复自动按钮
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(pendingRPM != nil || fan.forced ? L("Manual target") : L("Current speed"))
                        .font(.system(size: 10.5)).foregroundColor(Palette.subGray)
                    Text(String(format: "%.0f RPM", displayedRPM))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(Palette.navy)
                }
                Spacer()
                Button(action: {
                    applyFailed = !onAuto()
                }) {
                    Label(L("Restore auto"), systemImage: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Capsule().fill(fan.forced ? Palette.power : Palette.mem))
                }
                .buttonStyle(PressScaleStyle())
            }
            FanSlider(min: fan.min, max: max(fan.max, fan.min + 4),
                      value: Binding(get: { displayedRPM }, set: { pendingRPM = $0.rounded() })) {
                guard let rpm = pendingRPM else { return }
                applyFailed = !onApply(rpm)
                pendingRPM = nil
            }
            // 三胶囊：最低 / 目标（高亮）/ 最高
            HStack(spacing: 6) {
                Pill(text: String(format: "%@ %.0f", L("min"), fan.min), color: Palette.subGray)
                Spacer()
                Text(String(format: "%@ %.0f RPM", L(pendingRPM != nil || fan.forced ? "target" : "Current speed"), displayedRPM))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(Palette.cyan)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Palette.cyan.opacity(0.14)))
                Spacer()
                Pill(text: String(format: "%@ %.0f", L("max"), fan.max), color: Palette.subGray)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.track))
    }
}

// MARK: - 进度条

struct MeterBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.75), color],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * CGFloat(min(Swift.max(fraction, 0), 1)))
            }
        }
        .frame(height: 5)
    }
}

// MARK: - 温度颜色

func tempColor(_ v: Double) -> Color {
    if v < 50 { return Palette.mem }
    if v < 75 { return Palette.power }
    return Palette.tempRed
}
