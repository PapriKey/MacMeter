import Foundation
import AppKit
import Combine
import IOKit
import IOKit.ps
import UserNotifications

// MARK: - libproc（macOS 12+ SDK 已向 Swift 导出 proc_listallpids / proc_pidinfo / proc_name）
// 旧版用 @_silgen_name 手写声明，在 Xcode 15+（macOS 14/15 SDK）会与 Darwin 模块里的
// 系统声明重名，编译报 "ambiguous use of proc_listallpids"。直接使用系统声明即可。

let PROC_PIDTASKINFO: Int32 = 4

/// struct proc_taskinfo（libproc.h，76 字节）
struct ProcTaskInfo {
    var pti_virtual_size: UInt64 = 0
    var pti_resident_size: UInt64 = 0
    var pti_total_user: UInt64 = 0
    var pti_total_system: UInt64 = 0
    var pti_threads_user: Int32 = 0
    var pti_threads_system: Int32 = 0
    var pti_threadpolicy: Int32 = 0
    var pti_faults: Int32 = 0
    var pti_cow_faults: Int32 = 0
    var pti_messages_sent: Int32 = 0
    var pti_messages_received: Int32 = 0
    var pti_syscalls_mach: Int32 = 0
    var pti_syscalls_unix: Int32 = 0
    var pti_csw: Int32 = 0
    var pti_pageins: Int32 = 0
}

// MARK: - 数据模型

struct SensorReading: Identifiable, Equatable {
    var id: String { key }
    let key: String
    let label: String
    let value: Double
}

struct FanInfo: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let rpm: Double
    let min: Double
    let max: Double
    /// 当前目标转速（若可读）
    var target: Double?
    var mode: FanMode
    var validRange: Bool { min >= 100 && max > min && max <= 16000 }
}

struct BatteryInfo {
    let percent: Int
    let charging: Bool
    let acPowered: Bool
    let timeToEmptyMinutes: Int?
    let health: Double?        // 最大容量 / 设计容量（%）
    let cycles: Int?           // 循环次数
    let tempC: Double?         // 电池温度 °C
    let maxMah: Int?           // 系统报告最大容量 mAh
    let designMah: Int?        // 设计容量 mAh
}

/// 面板完整状态：仅当面板可见时才更新并发布（关闭时零 SwiftUI 重绘）
struct ProcInfo: Identifiable {
    let id: pid_t
    let name: String
    let cpu: Double
    let memMB: Double
}

struct IfaceRate: Identifiable {
    var id: String { name }
    let name: String
    let down: Double
    let up: Double
}

struct PanelState {
    var cpuTotal: Double = 0
    var coreGroups: [CoreGroup] = []
    var ports = PortSnapshot()
    var cpuCores: [Double] = []
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var loadavg: [Double] = []
    var memUsed: UInt64 = 0
    var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var memApp: UInt64 = 0
    var memWired: UInt64 = 0
    var memCompressed: UInt64 = 0
    var memCached: UInt64 = 0
    var memFree: UInt64 = 0
    var swapTotal: UInt64 = 0
    var swapUsed: UInt64 = 0
    var pageinRate: Double = 0
    var pageoutRate: Double = 0
    var memPressureLevel: Int = 1   // 1 正常 2 警告 3 严重
    var temps: [SensorReading] = []
    var fans: [FanInfo] = []
    var netDown: Double = 0
    var netUp: Double = 0
    var netSessionDown: UInt64 = 0
    var netSessionUp: UInt64 = 0
    var interfaces: [IfaceRate] = []
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var battery: BatteryInfo?
    var power: PowerInfo?
    var history = History()
    var topCPU: [ProcInfo] = []
    var topMem: [ProcInfo] = []
    var gpuWatts: Double?
    var gpuClients: [GPUClients.Share] = []
    var gpu: GPUInfo?
    var gpuUsage: Double? { gpu?.usage }
    var videoEngines: [VideoEngine] = []
    var cpuTemp: Double?
    var gpuTemp: Double?
    var hotZones: [SensorReading] {
        ["CPU", "GPU", "Memory", "Battery"].compactMap { label in
            temps.filter { $0.label == label || (label == "CPU" && $0.label == "CPU Core") }
                .max { $0.value < $1.value }
        }
    }
}

// MARK: - 监控核心（ObservableObject）

final class SystemMonitor: ObservableObject {
    /// 面板状态 —— 唯一的 @Published 数据源
    @Published var panel = PanelState() {
        didSet { if activeDetail == nil { dashboardRevision &+= 1 } }
    }
    private(set) var dashboardRevision: UInt = 0

    /// 风扇写入保护期：root helper 写入 SMC 后读回有 2~3 秒延迟，
    /// 这段时间内 refresh() 读到的是过渡态旧值（forced 仍为 false / target 仍为旧值）。
    /// 若不加保护，过渡帧会把用户刚拖好的草稿覆盖掉，滑块出现"闪回最左端"。
    /// 同时记录期望的手动/自动状态，使调速与恢复自动两条路径都能保持 UI 一致。
    private struct FanWriteGuard {
        let until: TimeInterval
        let forced: Bool
        let target: Double
    }
    private var fanWriteGuards: [String: FanWriteGuard] = [:]

    /// 读取保护状态；过期条目顺手清理，避免字典无限增长。
    private func fanWriteGuard(_ id: String) -> FanWriteGuard? {
        guard let g = fanWriteGuards[id] else { return nil }
        if Date().timeIntervalSince1970 < g.until { return g }
        fanWriteGuards[id] = nil
        return nil
    }

    private func guardFanWrite(_ id: String, forced: Bool, target: Double) {
        fanWriteGuards[id] = FanWriteGuard(
            until: Date().timeIntervalSince1970 + 3.5,
            forced: forced, target: target)
    }

    /// 菜单栏专用数据（非响应式，不触发任何重绘）
    private(set) var barCPU: Double?
    private(set) var barMemFrac: Double = 0
    private(set) var barTemp: Double?
    private(set) var barFanRPM: Double?
    private(set) var barNetDown: Double?
    private(set) var barNetUp: Double?
    private(set) var barDiskRead: Double?
    private(set) var barDiskWrite: Double?
    private(set) var barBattery: BatteryInfo?
    private(set) var barPowerW: Double?
    private lazy var gpuEnergy = GPUEnergy()
    private var clients = GPUClients()
    var uiActive = false {
        didSet {
            if !uiActive {
                clients = GPUClients()
                if !SettingsStore.shared.barItems.contains("bat"), let source = batterySource {
                    CFRunLoopSourceInvalidate(source)
                    batterySource = nil
                    invalidateBattery()
                }
            }
        }
    }
    private var history = History()

    var hasFans: Bool { smc.fanCount() > 0 || !lastGoodFans.isEmpty }
    private let smc = SMC.shared
    private static let zoneLabels: Set<String> = ["CPU", "CPU Core", "GPU", "Memory", "Battery"]
    private var zoneKeys: [(key: String, label: String)] = []
    private var lastZones: [SensorReading] = []
    private var lastZoneScan = Date.distantPast
    private var tempKeys: [(key: String, label: String)] = []
    /// CPU 温度与温控使用同一主传感器。
    private var primaryTempKey: String?
    let curve = FanCurve()
    private var curveActivity: AnyCancellable?
    var curveSensor: String? {
        guard let key = primaryTempKey, ["TCMb", "TCXC"].contains(key) else { return nil }
        return key
    }
    var curveAvailable: Bool {
        fanCapability && helperInstalled && !helperInstalling && !panel.fans.isEmpty &&
            panel.fans.allSatisfy { $0.validRange && $0.mode.managedBySystem } && controlledFans.isEmpty
    }
    private var lastCPULoad: [(used: Int, total: Int)] = []
    private var lastCPUSums: (user: Int, system: Int, total: Int) = (0, 0, 0)
    private var lastNet: (rx: UInt64, tx: UInt64, t: Date)?
    private var lastDisk: (r: UInt64, w: UInt64, t: Date)?
    private var lastVMPage: (pageins: UInt64, pageouts: UInt64, t: Date)?
    private var lastPageinRate: Double = 0
    private var lastPageoutRate: Double = 0
    private var lastMemComp: (app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64) = (0, 0, 0, 0, 0)
    private var lastNetIf: [UInt16: (rx: UInt64, tx: UInt64, t: Date)] = [:]
    private var sessionDown: UInt64 = 0
    private var sessionUp: UInt64 = 0
    private var lastProcSamples: [pid_t: (cpuNS: UInt64, memMB: Double, t: Date)] = [:]
    /// SMC 瞬时读取失败时的粘性数据（保留上次好值，防止 UI 闪断）
    private var lastGoodFans: [FanInfo] = []
    // 可保留转速供显示，不能据此授权新的控制会话。
    private var unavailableFans: [FanInfo] {
        lastGoodFans.map { FanInfo(name: $0.name, rpm: $0.rpm, min: $0.min, max: $0.max,
                                   target: nil, mode: .unknown) }
    }
    private var lastGoodTemps: [SensorReading] = []
    /// 完整温度列表最多每 2 秒扫描一次。
    private var lastFullTempScan: Date = .distantPast
    /// 风扇静态元数据缓存（name/min/max 不会变化，只读一次）
    private var fanStaticCache: [Int: (name: String, min: Double, max: Double)] = [:]

    // Intel Mac 常见温度键（部分为隐藏键，必须直接按名读取）
    private let tempCandidates: [(key: String, label: String)] = [
        ("TC0P", "CPU"), ("TC0D", "CPU"), ("TC0H", "CPU"), ("TC0E", "CPU"), ("TC0F", "CPU"),
        ("TC0C", "CPU Core"), ("TC1C", "CPU Core"), ("TC2C", "CPU Core"), ("TC3C", "CPU Core"),
        ("TC4C", "CPU Core"), ("TC5C", "CPU Core"), ("TC6C", "CPU Core"), ("TC7C", "CPU Core"),
        ("TCXC", "CPU"), ("TCSA", "CPU"), ("TCGC", "GPU"),
        ("TG0P", "GPU"), ("TG0D", "GPU"), ("TG0H", "GPU"),
        ("TM0P", "Memory"), ("TM0S", "Memory"),
        ("TA0P", "Ambient"), ("TA0V", "Ambient"), ("TA1P", "Ambient"),
        ("TB1T", "Battery"), ("TB2T", "Battery"), ("TB0P", "Battery"),
        ("TN0P", "Mainboard"), ("TN0D", "Mainboard"),
        ("TS0P", "Palm Rest"), ("TS1P", "Palm Rest"),
        ("TW0P", "Wireless"), ("TP0P", "Power"),
    ]
    // Apple Silicon（M1/M2/M3/M4）常见温度键
    private let tempCandidatesAS: [(key: String, label: String)] = [
        ("Tp01", "CPU Core"), ("Tp02", "CPU Core"), ("Tp03", "CPU Core"), ("Tp04", "CPU Core"),
        ("Tp05", "CPU Core"), ("Tp06", "CPU Core"), ("Tp07", "CPU Core"), ("Tp08", "CPU Core"),
        ("Tp09", "CPU Core"), ("Tp10", "CPU Core"), ("Tp11", "CPU Core"), ("Tp12", "CPU Core"),
        ("Tp13", "CPU Core"), ("Tp14", "CPU Core"), ("Tp15", "CPU Core"), ("Tp16", "CPU Core"),
        ("Tg05", "GPU"), ("Tg06", "GPU"), ("Tg0D", "GPU"), ("Tg0P", "GPU"),
        ("Ta01", "Ambient"), ("Ta02", "Ambient"), ("Ta03", "Ambient"), ("Ta04", "Ambient"),
        ("Ta05", "Ambient"), ("Ta06", "Ambient"), ("Ta0P", "Ambient"), ("TaLP", "Ambient"),
        ("Ts0S", "System"), ("Ts0P", "System"), ("Ts1S", "System"),
        ("Tm02", "Memory"), ("Tm03", "Memory"), ("Tm04", "Memory"), ("Tm06", "Memory"),
        ("Tm07", "Memory"), ("Tm08", "Memory"), ("Tm09", "Memory"), ("Tm11", "Memory"),
        ("Tm12", "Memory"), ("Tm13", "Memory"), ("Tm14", "Memory"), ("Tm15", "Memory"),
    ]

    init() {
        detectTempKeys()
        // 仅启停时刷新手动控制区，拖动斜率时只更新温控卡片。
        curveActivity = curve.$active.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    private func detectTempKeys() {
        guard smc.opened else { return }
        var found: [(key: String, label: String)] = []
        var seen = Set<String>()
        for c in (tempCandidates + tempCandidatesAS) where smc.temperature(c.key) != nil && !seen.contains(c.key) {
            found.append((c.key, c.label))
            seen.insert(c.key)
        }
        // 枚举可见键补充（有些机型温度键不在候选表里）
        let total = smc.keyCount()
        for i in 0..<total {
            guard let name = smc.keyName(at: i), name.count == 4, !seen.contains(name) else { continue }
            let c = name.first ?? "?"
            if (c == "T" || c == "t"), smc.temperature(name) != nil {
                found.append((name, Self.guessLabel(name)))
                seen.insert(name)
            }
        }
        tempKeys = found
        zoneKeys = found.filter { Self.zoneLabels.contains($0.label) }
        // 菜单栏温度键：TCXC = CPU 封装 PECI 数字温度（实时响应最快最准）
        // > Apple Silicon 芯片平均温度 > 核心温度键 > 其他 CPU 键；TC0P 是散热器近端温度有滞后，仅作最后兜底
        primaryTempKey = ["TCXC", "TCMb", "TC1C", "TC2C"].first(where: seen.contains)
            ?? found.first(where: { $0.label == "CPU Core" })?.key
            ?? found.first(where: { $0.label == "CPU" && $0.key != "TC0P" })?.key
            ?? found.first(where: { $0.label == "CPU" })?.key
    }

    /// 按键名前缀猜测传感器类别（兼容 Apple Silicon 命名）
    static func guessLabel(_ key: String) -> String {
        let p = key.prefix(2).lowercased()
        if p == "tc" { return "CPU" }
        if p == "tp" || p == "te" { return "CPU Core" }
        if p == "tg" { return "GPU" }
        if p == "ta" { return "Ambient" }
        if p == "tm" { return "Memory" }
        if p == "ts" { return "System" }
        if p == "tb" { return "Battery" }
        if p == "tn" { return "Mainboard" }
        if p == "tw" { return "Wireless" }
        if p == "td" { return "Storage" }
        return key
    }

    // MARK: 定时刷新入口
    // 后台保留启用模块的低成本趋势，面板打开时再刷新详情与 SwiftUI。
    func refresh() {
        let settings = SettingsStore.shared
        let bar = settings.barItems
        if !settings.isEnabled(.fans) { curve.stop() }

        if !smc.opened { smc.ensureOpen() }
        if smc.opened && tempKeys.isEmpty && uiActive { detectTempKeys() }

        let gpu = settings.isEnabled(.overview) ? GPUInfo.read() : nil
        let gpuWatts = gpu == nil ? nil : gpuEnergy?.read()
        let hadCPU = !lastCPULoad.isEmpty
        let hadNetwork = lastNet != nil
        let hadDisk = lastDisk != nil
        let cpu = refreshCPU()
        let groups = CoreGroup.groups(cpu.cores)
        let mem = refreshMemory()
        barCPU = hadCPU ? cpu.total : nil
        barMemFrac = mem.total > 0 ? Double(mem.used) / Double(mem.total) : 0

        let dashboard = uiActive && activeDetail == nil
        let showZones = dashboard && settings.isEnabled(.thermals)
        let fullScan = uiActive && (activeDetail == "temps" || settings.tempAlertEnabled)
        if fullScan || showZones { requestTemperatures(full: fullScan) }
        let wantsTemperature = fullScan || activeDetail == "fans" || settings.isEnabled(.thermals) ||
            settings.isEnabled(.overview) || bar.contains("temp") || settings.tempAlertEnabled
        let primaryTemp = wantsTemperature ? primaryTempKey.flatMap(smc.temperature) : nil
        barTemp = bar.contains("temp") ? primaryTemp : nil
        if settings.tempAlertEnabled {
            checkTempAlert(primaryTemp, key: primaryTempKey ?? "CPU", sensor: "CPU")
        }

        var p = panel
        if uiActive {
            p.cpuTotal = cpu.total
            p.cpuCores = cpu.cores
            p.coreGroups = groups
            if settings.isEnabled(.ports) && (dashboard || activeDetail == "ports") {
                p.ports = PortSnapshot.read()
            }
            p.cpuUser = cpu.user
            p.cpuSystem = cpu.system
            if activeDetail == "cpu" { p.loadavg = Self.loadAverage() }
            p.memUsed = mem.used
            p.memTotal = mem.total
            p.memApp = lastMemComp.app
            p.memWired = lastMemComp.wired
            p.memCompressed = lastMemComp.compressed
            p.memCached = lastMemComp.cached
            p.memFree = lastMemComp.free
            p.pageinRate = lastPageinRate
            p.pageoutRate = lastPageoutRate
            let swap = activeDetail == "memory" ? Self.swapUsage() : nil
            p.swapTotal = swap?.total ?? 0
            p.swapUsed = swap?.used ?? 0
            p.memPressureLevel = Self.memoryPressureLevel(usedFrac: mem.total > 0 ? Double(mem.used) / Double(mem.total) : 0)
            if activeDetail == "temps" && !lastGoodTemps.isEmpty { p.temps = lastGoodTemps }
            else if dashboard { p.temps = showZones ? lastZones : [] }
            p.cpuTemp = primaryTemp
            p.gpu = gpu
            p.gpuWatts = gpuWatts
            p.gpuClients = activeDetail == "gpu" ? clients.read() : []
            p.videoEngines = activeDetail == "gpu" ? VideoEngine.read() : []
            if dashboard || activeDetail == "gpu", settings.isEnabled(.overview),
               let key = tempKeys.first(where: { $0.label == "GPU" })?.key {
                p.gpuTemp = smc.temperature(key)
            }
        }

        // 风扇：菜单栏需要 或 面板模块开启
        var fanSpeeds: [Double] = []
        if (bar.contains("fan") || settings.isEnabled(.fans)), hasFans {
            // 性能：面板关闭时只读 RPM（barOnly 跳过 F?Tg / 手动掩码——菜单栏用不到，
            // Intel 取样显示这两个调用占刷新耗时的约 3/4）
            let fans = refreshFans(barOnly: !uiActive || activeDetail != "fans")
            fanSpeeds = fans.map(\.rpm)
            barFanRPM = fanSpeeds.first
            if uiActive { p.fans = fans }
        } else {
            barFanRPM = nil
            if uiActive { p.fans = [] }
        }

        // 网络
        if bar.contains("net") || settings.isEnabled(.network) {
            let net = refreshNet()
            barNetDown = net.down
            barNetUp = net.up
            if uiActive {
                p.netDown = net.down
                p.netUp = net.up
                p.netSessionDown = net.sessionDown
                p.netSessionUp = net.sessionUp
                p.interfaces = net.ifaces
            }
        } else {
            barNetDown = nil
            barNetUp = nil
            if uiActive { p.netDown = 0; p.netUp = 0; p.interfaces = [] }
            lastNet = nil
            lastNetIf = [:]
        }

        // 占用最多的进程（仅 CPU/内存详情页打开时采样）
        if uiActive && processDetailActive {
            let tops = topProcesses()
            p.topCPU = tops.cpu
            p.topMem = tops.mem
        }

        // 磁盘
        if bar.contains("disk") || settings.isEnabled(.disk) {
            let disk = refreshDisk()
            barDiskRead = disk.read
            barDiskWrite = disk.write
            if uiActive { p.diskRead = disk.read; p.diskWrite = disk.write }
        } else {
            barDiskRead = nil
            barDiskWrite = nil
            if uiActive { p.diskRead = 0; p.diskWrite = 0 }
            lastDisk = nil
        }

        let wantsPower = settings.isEnabled(.overview) || settings.isEnabled(.power)
        let panelPower = (dashboard || (uiActive && activeDetail == "power")) && wantsPower
        barBattery = panelPower || bar.contains("bat") ? batterySnapshot() : nil
        let power = panelPower ? PowerInfo.read() : nil
        var chip = power?.chip
        if panelPower {
            barPowerW = power?.systemWatts
            p.battery = barBattery
            p.power = power
        } else {
            barPowerW = wantsPower || bar.contains("pwr")
                ? (PowerInfo.validWatts(smc.fixed("PSTR")) ?? PowerInfo.read()?.systemWatts) : nil
            if wantsPower { chip = PowerInfo.readChip() }
            if dashboard { p.battery = nil; p.power = nil }
        }

        var values: [Metric: Double] = [.memory: barMemFrac * 100]
        if hadCPU {
            values[.cpu] = cpu.total
            for group in groups where group.id != "CPU" { values[.cluster(group.id)] = group.average }
        }
        values[.gpuPower] = gpuWatts
        values[.gpuUsed] = gpu?.inUse.map(Double.init)
        values[.gpuAllocated] = gpu?.allocated.map(Double.init)
        values[.gpu] = gpu?.usage
        values[.renderer] = gpu?.renderer
        values[.tiler] = gpu?.tiler
        values[.temperature] = primaryTemp
        for (index, rpm) in fanSpeeds.enumerated() { values[.fan(index)] = rpm }
        if hadNetwork { values[.down] = barNetDown; values[.up] = barNetUp }
        if hadDisk { values[.read] = barDiskRead; values[.write] = barDiskWrite }
        values[.system] = barPowerW
        values[.chip] = chip?.watts
        history.record(.init(time: Date().timeIntervalSinceReferenceDate, interval: settings.samplingInterval(panelVisible: uiActive), values: values))
        if uiActive {
            dashboardNeedsRefresh = !dashboard
            p.history = history
            panel = p
        }
    }

    // 导航复用已有快照，不打断定时采样的时间间隔，也不在每次返回时重扫所有外设。
    func navigate(to page: String?) {
        activeDetail = page
        switch page {
        case "fans":
            // 允许控制前必须读取真实的手动状态，不能沿用总览的简化读数。
            panel.fans = refreshFans()
        case "temps":
            if !lastGoodTemps.isEmpty { panel.temps = lastGoodTemps }
            requestTemperatures(full: true)
        case "cpu", "memory":
            var snapshot = panel
            if page == "cpu" { snapshot.loadavg = Self.loadAverage() }
            else {
                let swap = Self.swapUsage()
                snapshot.swapTotal = swap?.total ?? 0
                snapshot.swapUsed = swap?.used ?? 0
            }
            let tops = topProcesses()
            snapshot.topCPU = tops.cpu
            snapshot.topMem = tops.mem
            panel = snapshot
        case "gpu":
            var snapshot = panel
            snapshot.gpuClients = clients.read()
            snapshot.videoEngines = VideoEngine.read()
            panel = snapshot
        case nil:
            if uiActive && SettingsStore.shared.isEnabled(.thermals) { requestTemperatures(full: false) }
            if dashboardNeedsRefresh {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
                    guard let self = self, self.uiActive, self.activeDetail == nil, self.dashboardNeedsRefresh else { return }
                    self.refresh()
                }
            }
        default: break
        }
    }

    private var dashboardNeedsRefresh = false
    /// 仅 CPU 和内存详情采集进程排行。
    var processDetailActive: Bool { activeDetail == "cpu" || activeDetail == "memory" }
    /// 当前打开的详情页（控制对应模块按需采集）
    private(set) var activeDetail: String? {
        didSet { if activeDetail != "gpu" { clients = GPUClients() } }
    }

    // MARK: 温度告警（带回滞：超阈值报一次，回落 3°C 重新武装）

    private var alertFired: Set<String> = []

    private func checkTempAlert(_ value: Double?, key: String?, sensor: String) {
        guard let v = value, let k = key else { return }
        let threshold = Double(SettingsStore.shared.tempAlertThreshold)
        if v >= threshold {
            if !alertFired.contains(k) {
                alertFired.insert(k)
                postTempNotification(sensor: sensor, temp: v)
            }
        } else if v < threshold - 3, alertFired.contains(k) {
            alertFired.remove(k)
        }
    }

    private func postTempNotification(sensor: String, temp: Double) {
        // 防御：非打包环境（CLI 探针等）没有 bundle，UNUserNotificationCenter 会抛异常
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "温度告警"
            content.body = String(format: "%@ 温度 %.0f°C，已超过设定阈值", sensor, temp)
            content.sound = .default
            let req = UNNotificationRequest(identifier: "temp-\(sensor)-\(Int(Date().timeIntervalSince1970))",
                                            content: content, trigger: nil)
            center.add(req)
        }
    }

    /// 占用最多的进程（原生 libproc 采样：proc_listallpids + proc_pidinfo，不依赖外部 ps）
    /// CPU% = 两次采样的 CPU 时间差 / 采样间隔
    func topProcesses() -> (cpu: [ProcInfo], mem: [ProcInfo]) {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return ([], []) }
        var pids = [pid_t](repeating: 0, count: Int(count) + 1)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard n > 0 else { return ([], []) }

        let now = Date()
        var samples: [pid_t: (name: String, cpuNS: UInt64, memMB: Double)] = [:]
        for i in 0..<min(Int(n), pids.count) {
            let pid = pids[i]
            if pid <= 0 { continue }
            var ti = ProcTaskInfo()
            let got = withUnsafeMutableBytes(of: &ti) { ptr -> Int32 in
                proc_pidinfo(pid, PROC_PIDTASKINFO, 0, ptr.baseAddress, Int32(MemoryLayout<ProcTaskInfo>.size))
            }
            guard got == MemoryLayout<ProcTaskInfo>.size else { continue }
            var nameBuf = [CChar](repeating: 0, count: 2048)
            proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            let name = String(cString: nameBuf)
            guard !name.isEmpty else { continue }
            let memMB = Double(ti.pti_resident_size) / 1_048_576
            samples[pid] = (name, ti.pti_total_user + ti.pti_total_system, memMB)
        }

        // 与上次快照做差 → CPU%
        var withCPU: [ProcInfo] = []
        for (pid, s) in samples {
            var cpuPct: Double = 0
            if let last = lastProcSamples[pid], now.timeIntervalSince(last.t) > 0 {
                let dNS = s.cpuNS >= last.cpuNS ? s.cpuNS - last.cpuNS : 0
                cpuPct = Double(dNS) / (now.timeIntervalSince(last.t) * 1e7) // 100% = 1e9 ns/s
            }
            if cpuPct > 0.1 || s.memMB > 30 {
                withCPU.append(ProcInfo(id: pid, name: s.name, cpu: cpuPct, memMB: s.memMB))
            }
        }
        lastProcSamples = samples.mapValues { (cpuNS: $0.cpuNS, memMB: $0.memMB, t: now) }
        return (Array(withCPU.filter { $0.cpu > 0.1 }.sorted { $0.cpu > $1.cpu }.prefix(6)),
                Array(withCPU.sorted { $0.memMB > $1.memMB }.prefix(6)))
    }

    // MARK: CPU

    private func refreshCPU() -> (total: Double, cores: [Double], user: Double, system: Double) {
        var numCPU: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPU, &info, &count)
        guard kr == KERN_SUCCESS, let arr = info else { return (0, [], 0, 0) }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: arr),
                          vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        var loads: [Double] = []
        var newLoad: [(used: Int, total: Int)] = []
        var sumUser = 0, sumSys = 0, sumTotal = 0
        for i in 0..<Int(numCPU) {
            let base = i * Int(CPU_STATE_MAX)
            let user = Int(arr[base + Int(CPU_STATE_USER)])
            let sys = Int(arr[base + Int(CPU_STATE_SYSTEM)])
            let nice = Int(arr[base + Int(CPU_STATE_NICE)])
            let idle = Int(arr[base + Int(CPU_STATE_IDLE)])
            sumUser += user + nice
            sumSys += sys
            let used = user + sys + nice
            let total = used + idle
            sumTotal += total
            newLoad.append((used, total))
            if lastCPULoad.count == Int(numCPU) {
                let du = Swift.max(used - lastCPULoad[i].used, 0)
                let dt = Swift.max(total - lastCPULoad[i].total, 0)
                loads.append(dt > 0 ? Double(du) / Double(dt) * 100 : 0)
            } else {
                loads.append(0)
            }
        }
        lastCPULoad = newLoad
        // 用户/系统占比（整体 tick 差值）
        var userPct: Double = 0
        var sysPct: Double = 0
        if lastCPUSums.total > 0 {
            let du = Swift.max(sumUser - lastCPUSums.user, 0)
            let ds = Swift.max(sumSys - lastCPUSums.system, 0)
            let dt = Swift.max(sumTotal - lastCPUSums.total, 0)
            if dt > 0 {
                userPct = Double(du) / Double(dt) * 100
                sysPct = Double(ds) / Double(dt) * 100
            }
        }
        lastCPUSums = (sumUser, sumSys, sumTotal)
        let avg = loads.isEmpty ? 0 : loads.reduce(0, +) / Double(loads.count)
        return (avg, loads, userPct, sysPct)
    }

    static func loadAverage() -> [Double] {
        var avgs = [Double](repeating: 0, count: 3)
        guard getloadavg(&avgs, 3) >= 0 else { return [] }
        return avgs.map { ($0 * 100).rounded() / 100 }
    }

    // MARK: 内存（构成分解 + 交换区 + 分页速率 + 压力等级）

    private func refreshMemory() -> (used: UInt64, total: UInt64) {
        var stat = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stat) { p -> kern_return_t in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, ProcessInfo.processInfo.physicalMemory) }
        let pageSize = UInt64(vm_kernel_page_size)
        let used = (UInt64(stat.active_count) + UInt64(stat.wire_count) + UInt64(stat.compressor_page_count)) * pageSize

        // 构成分解（页 → 字节）
        lastMemComp = (UInt64(stat.active_count) * pageSize,
                       UInt64(stat.wire_count) * pageSize,
                       UInt64(stat.compressor_page_count) * pageSize,
                       (UInt64(stat.inactive_count) + UInt64(stat.speculative_count)) * pageSize,
                       UInt64(stat.free_count) * pageSize)

        // 分页速率（换入/换出，累计计数差值）
        let now = Date()
        let pageins = UInt64(stat.pageins)
        let pageouts = UInt64(stat.pageouts)
        if let last = lastVMPage, now.timeIntervalSince(last.t) > 0 {
            let dt = now.timeIntervalSince(last.t)
            let di = pageins >= last.pageins ? pageins - last.pageins : 0
            let do_ = pageouts >= last.pageouts ? pageouts - last.pageouts : 0
            lastPageinRate = Double(di) * Double(pageSize) / dt
            lastPageoutRate = Double(do_) * Double(pageSize) / dt
        }
        lastVMPage = (pageins, pageouts, now)

        return (used, ProcessInfo.processInfo.physicalMemory)
    }

    // sysctlbyname 返回 xsw_usage 二进制结构，只有命令行工具会格式化为文本。
    static func swapUsage() -> (total: UInt64, used: UInt64)? {
        var swap = xsw_usage()
        var size = MemoryLayout.size(ofValue: swap)
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else { return nil }
        return (swap.xsu_total, swap.xsu_used)
    }

    /// 内存压力等级（1 正常 2 警告 3 严重；读不到时按占用比例推算）
    static func memoryPressureLevel(usedFrac: Double) -> Int {
        var size = 0
        if sysctlbyname("kern.memorystatus_vm_pressure_level", nil, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size {
            var level: Int32 = 0
            sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
            if level >= 1 && level <= 4 { return min(Int(level), 3) }
        }
        if usedFrac < 0.7 { return 1 }
        if usedFrac < 0.85 { return 2 }
        return 3
    }

    // MARK: 温度

    // 串行队列独占第二条只读连接。主线程只收结果，快速切页时最多排队一次全量扫描。
    private let temperatureQueue = DispatchQueue(label: "MacMeter.temperatures", qos: .utility)
    private lazy var temperatureReader = SMC()
    private var scanningZones = false
    private var scanningAll = false

    private func requestTemperatures(full: Bool) {
        let keys = full ? tempKeys : zoneKeys
        guard !keys.isEmpty, !scanningAll else { return }
        let last = full ? lastFullTempScan : lastZoneScan
        guard Date().timeIntervalSince(last) >= 2 else { return }
        if full { scanningAll = true }
        else {
            guard !scanningZones else { return }
            scanningZones = true
        }
        temperatureQueue.async { [weak self] in
            guard let self = self else { return }
            let reader = self.temperatureReader
            reader.ensureOpen()
            let readings = keys.compactMap { c in
                reader.temperature(c.key).map { SensorReading(key: c.key, label: c.label, value: $0) }
            }
            if readings.isEmpty { reader.reconnectIfNeeded() }
            DispatchQueue.main.async {
                if full { self.scanningAll = false } else { self.scanningZones = false }
                guard !readings.isEmpty else { return }
                if full {
                    guard readings.count >= keys.count / 2 || self.lastGoodTemps.isEmpty else { return }
                    self.lastGoodTemps = readings
                    self.lastFullTempScan = Date()
                    if self.uiActive && SettingsStore.shared.tempAlertEnabled {
                        for t in readings where t.key != self.primaryTempKey {
                            self.checkTempAlert(t.value, key: t.key, sensor: t.label)
                        }
                    }
                }
                let zones = full ? readings.filter { Self.zoneLabels.contains($0.label) } : readings
                if !zones.isEmpty {
                    self.lastZones = zones
                    self.lastZoneScan = Date()
                }
                guard self.uiActive else { return }
                if self.activeDetail == "temps", full {
                    if self.panel.temps != readings { self.panel.temps = readings }
                } else if self.activeDetail == nil, SettingsStore.shared.isEnabled(.thermals),
                          self.panel.temps != self.lastZones {
                    self.panel.temps = self.lastZones
                }
            }
        }
    }

    // MARK: 风扇

    /// - Parameter barOnly: 菜单栏模式（面板关闭）——只读转速，跳过目标转速与手动掩码。
    ///   写入保护期覆盖仅在面板 UI 可见时有意义，菜单栏模式无需完整状态。
    private func refreshFans(barOnly: Bool = false) -> [FanInfo] {
        // 首次启动 SMC 偶发打开失败：立即重试打开，而不是直接放弃（否则风扇卡片永远不出现）
        if !smc.opened { smc.ensureOpen() }
        guard smc.opened else { return unavailableFans }
        func readAll() -> [FanInfo] {
            let n = smc.fanCount()
            guard n > 0 else { return [] }
            var result: [FanInfo] = []
            for i in 0..<n {
                // 性能优化：name/min/max 为静态元数据，缓存后每 tick 只读 Ac+Tg 两个键
                let rpm = smc.fanRPM(i)
                // 0 RPM 是 Apple Silicon 风扇停转的真实读数，不是读取失败；
                // 只有 nil（键不存在或读失败）才整体走粘性兜底。
                guard let rpm = rpm, rpm >= 0, rpm < 20000 else { return [] }
                let base: (name: String, min: Double, max: Double)
                if let s = fanStaticCache[i] {
                    base = s
                } else if let f = smc.fan(i) {
                    base = (f.name, f.min, f.max)
                    fanStaticCache[i] = base
                } else {
                    return []
                }
                // 安全防御：过滤手动→自动切换过渡期的畸形低转速（如 348/369）。
                // ⚠️ Apple Silicon 的 flt 读数会有 ±1~2 RPM 抖动（实测 F0Ac=999 / F0Mn=1000），
                //    不能再用严格 >= min，否则 M 系列风扇永远被判无效而不显示。
                //    保留 10% 容差：既能容纳抖动，又能挡住过渡期异常值。
                if rpm > 0, base.min > 0, rpm < base.min * 0.9 { return [] }
                var mode: FanMode = barOnly ? .unknown : smc.fanMode(i)
                var target: Double?
                if !barOnly, let pending = fanWriteGuard(base.name), mode != .unknown {
                    mode = pending.forced ? .manual : .automatic
                    if pending.forced { target = pending.target }
                } else if mode == .manual {
                    if let value = smc.fanTarget(i), value >= base.min, value <= base.max {
                        target = value
                    }
                } else if mode.managedBySystem {
                    controlledFans.remove(i)
                }
                result.append(FanInfo(name: base.name, rpm: rpm, min: base.min, max: base.max,
                                      target: target, mode: mode))
            }
            return result
        }
        var result = readAll()
        if result.isEmpty {
            // 瞬时读取失败：重连 SMC 再试一次
            smc.reconnectIfNeeded()
            result = readAll()
        }
        // 仍失败：保留上次好数据（粘性值），避免菜单栏/卡片闪断消失
        if result.isEmpty && !lastGoodFans.isEmpty {
            return unavailableFans
        }
        // barOnly 模式（target/mode 为占位值）不回写粘性缓存，
        // 避免污染面板重开时的兜底数据
        if !result.isEmpty && !barOnly { lastGoodFans = result }
        return result
    }

    // MARK: 风扇控制辅助工具，实际可写性由固件决定

    static let helperPath = "/usr/local/bin/macmeter-fanctl"

    var helperInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: Self.helperPath)
    }

    // 已安装但版本过低时提供更新，而非重复安装。
    var fanHelperAction: String {
        if !helperInstalled { return L("Install helper") }
        return helperOutdated ? L("Update helper") : L("Reinstall helper")
    }

    @discardableResult
    static func runHelper(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: helperPath)
        p.arguments = args
        // 干净环境：防止继承 WorkBuddy/终端的沙箱代理变量导致 exec 被拦截
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/" + NSUserName()]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return p.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
        } catch { return nil }
    }

    /// 调速需要带有温控会话支持的辅助工具。
    private var _canControlFans: Bool?
    /// 发布给 UI 的能力标志（安装辅助工具后更新）
    @Published var fanCapability: Bool = false
    /// 旧版辅助工具无法区分系统接管、外部手动与未识别的模式。
    @Published var helperOutdated = false

    var canControlFans: Bool {
        guard hasFans else { return false }
        if let c = _canControlFans { return c }
        let isAS = isAppleSilicon
        if helperInstalled, let status = Self.runHelper(["status"]) {
            let flags = status.split(whereSeparator: { $0.isWhitespace })
            helperOutdated = !flags.contains("curve=3")
            guard !helperOutdated else {
                _canControlFans = false
                return false
            }
            NSLog("[MacMeter] 风扇控制: 辅助工具可用\(isAS ? " (Apple Silicon)" : "")")
            _canControlFans = true
            return true
        }
        // 能力探测只读取状态，避免在启动时写入 FS!。
        _canControlFans = false
        return false
    }

    var isAppleSilicon: Bool {
        var flag: Int32 = 0
        var size = MemoryLayout.size(ofValue: flag)
        return sysctlbyname("hw.optional.arm64", &flag, &size, nil, 0) == 0 && flag == 1
    }

    func recheckFanCapability() {
        _canControlFans = nil
        helperOutdated = false
        fanCapability = canControlFans
    }

    /// 内存清理：通过 root 辅助工具执行 /usr/sbin/purge（回收空闲页与文件缓存）
    @Published var purging = false
    @Published var purgeResult: String?

    /// 辅助工具安装/更新（osascript admin 一次性授权）
    @Published var helperInstalling = false
    @Published var helperInstallResult: String?
    /// 从内存清理入口触发更新时，装好自动执行一次清理
    var autoPurgeAfterInstall = false

    func installOrUpdateHelper() {
        guard !helperInstalling, !curve.active else { return }
        guard let src = Bundle.main.path(forResource: "macmeter-fanctl", ofType: nil) else {
            helperInstallResult = "应用包内未找到辅助工具，请重新安装 MacMeter"
            return
        }
        helperInstalling = true
        helperInstallResult = "安装中…（请在弹出的窗口输入开机密码）"
        DispatchQueue.global(qos: .userInitiated).async {
            // 通过 argv 传递应用路径，避免引号等字符进入 AppleScript 或 shell 语法。
            let script = """
            on run argv
                set srcPath to quoted form of (item 1 of argv)
                set cmd to "/bin/mkdir -p /usr/local/bin && /usr/bin/install -o root -g wheel -m 4755 " & srcPath & " /usr/local/bin/macmeter-fanctl"
                do shell script cmd with prompt "MacMeter 需要安装辅助工具（请输入开机密码）" with administrator privileges
            end run
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script, src]
            // 干净环境：防止继承沙箱代理变量导致子进程 exec 被拦截
            p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/" + NSUserName(), "USER": NSUserName()]
            var ok = false
            do {
                try p.run()
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            } catch { }
            DispatchQueue.main.async {
                self.helperInstalling = false
                self.recheckFanCapability()
                self.helperInstallResult = ok ? L("Helper installed") : L("Install cancelled or failed")
                if ok && self.autoPurgeAfterInstall {
                    self.autoPurgeAfterInstall = false
                    self.purgeMemory()
                }
            }
        }
    }

    /// 授权弹窗失败时的备用方案：把等价的安装命令复制到剪贴板，用户可在终端手动执行
    func copyHelperInstallCommand() {
        guard let src = Bundle.main.path(forResource: "macmeter-fanctl", ofType: nil) else { return }
        let path = src.replacingOccurrences(of: "'", with: "'\\''")
        let cmd = "sudo /bin/mkdir -p /usr/local/bin && sudo /usr/bin/install -o root -g wheel -m 4755 '\(path)' /usr/local/bin/macmeter-fanctl"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
    }

    func purgeMemory() {
        guard !purging else { return }
        guard helperInstalled else {
            purgeResult = L("Install the helper first")
            return
        }
        purging = true
        purgeResult = L("Purging…")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = Self.runHelper(["purge"]) != nil
            DispatchQueue.main.async {
                self.purging = false
                self.purgeResult = ok ? L("Purge completed — file caches released")
                    : L("Purge failed")
            }
        }
    }

    func ownsFan(_ index: Int) -> Bool { controlledFans.contains(index) }

    func canEditFan(_ index: Int) -> Bool {
        guard fanCapability, !helperInstalling, !curve.active, panel.fans.indices.contains(index) else { return false }
        let fan = panel.fans[index]
        return fan.validRange && (fan.mode.managedBySystem || (fan.mode == .manual && ownsFan(index)))
    }

    /// 设置风扇目标转速（须在 min~max 区间内）
    @discardableResult
    func setFanTarget(index: Int, rpm: Double) -> Bool {
        guard canEditFan(index), helperInstalled else { return false }
        let info = panel.fans[index]
        guard info.validRange, rpm >= info.min, rpm <= info.max, rpm.isFinite, rpm <= 16000,
              ownsFan(index) || smc.fanMode(index).managedBySystem else { return false }
        let ok = Self.runHelper([ownsFan(index) ? "adjust" : "set", "\(index)", "\(Int(rpm.rounded()))"]) != nil
        if ok {
            // 写入成功后 SMC 读回仍滞后，先钉住期望状态；
            // 紧随的 refresh() 会读到过渡态旧值，由保护期挡在 UI 之外。
            controlledFans.insert(index)
            guardFanWrite(info.name, forced: true, target: rpm)
        }
        refresh()
        return ok
    }

    /// 恢复风扇自动模式
    @discardableResult
    func restoreFanAuto(index: Int) -> Bool {
        guard !curve.active, !helperInstalling, fanCapability, helperInstalled,
              panel.fans.indices.contains(index), ownsFan(index) else { return false }
        let info = panel.fans[index]
        let ok = Self.runHelper(["auto", "\(index)"]) != nil
        if ok {
            // 恢复自动只钉住「自动」徽章（防止过渡帧闪回手动），
            controlledFans.remove(index)
            guardFanWrite(info.name, forced: false, target: info.rpm)
        }
        refresh()
        return ok
    }

    private var controlledFans = Set<Int>()

    /// 仅恢复本次运行中由 MacMeter 手动设置的风扇。
    func restoreAllFansOnExit() {
        curve.stop()
        for index in controlledFans {
            if helperInstalled { _ = Self.runHelper(["auto", "\(index)"]) }
        }
    }

    // MARK: 网络（sysctl NET_RT_IFLIST2）

    private func netBytes() -> (rx: UInt64, tx: UInt64, perIf: [UInt16: (rx: UInt64, tx: UInt64)])? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len: Int = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return nil }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var perIf: [UInt16: (rx: UInt64, tx: UInt64)] = [:]
        var pos = 0
        while pos + 4 <= len {
            let length = Int(buf[pos]) | Int(buf[pos + 1]) << 8
            guard length >= 4, pos + length <= len else { break }
            defer { pos += length }
            guard buf[pos + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size else { continue }
            // 消息可能未对齐。复制到 SDK 结构，避免将 ifm_addrs 误读为 ifm_index。
            var header = if_msghdr2()
            withUnsafeMutableBytes(of: &header) { bytes in
                bytes.copyBytes(from: buf[pos..<(pos + bytes.count)])
            }
            guard header.ifm_flags & IFF_LOOPBACK == 0 else { continue }
            let data = header.ifm_data
            rx += data.ifi_ibytes
            tx += data.ifi_obytes
            perIf[header.ifm_index] = (data.ifi_ibytes, data.ifi_obytes)
        }
        return (rx, tx, perIf)
    }

    /// 接口索引 → 名称（en0 / en1...）
    static func ifaceName(_ idx: UInt16) -> String {
        var buf = [CChar](repeating: 0, count: 128)
        guard if_indextoname(UInt32(idx), &buf) != nil else { return "if\(idx)" }
        return String(cString: buf)
    }

    private func refreshNet() -> (down: Double, up: Double, ifaces: [IfaceRate], sessionDown: UInt64, sessionUp: UInt64) {
        guard let cur = netBytes() else { return (0, 0, [], sessionDown, sessionUp) }
        let now = Date()
        var down: Double = 0
        var up: Double = 0
        if let last = lastNet, now.timeIntervalSince(last.t) > 0 {
            let dt = now.timeIntervalSince(last.t)
            // 计数器在睡眠唤醒/网卡重置后可能归零，必须防下溢（UInt64 减出负数会崩溃）
            let dRx = cur.rx >= last.rx ? cur.rx - last.rx : 0
            let dTx = cur.tx >= last.tx ? cur.tx - last.tx : 0
            down = Double(dRx) / dt
            up = Double(dTx) / dt
            sessionDown += dRx
            sessionUp += dTx
        }
        // 每接口速率
        var ifaces: [IfaceRate] = []
        for (idx, cur2) in cur.perIf {
            var idown: Double = 0
            var iup: Double = 0
            if let lastIf = lastNetIf[idx], now.timeIntervalSince(lastIf.t) > 0 {
                let drx = cur2.rx >= lastIf.rx ? cur2.rx - lastIf.rx : 0
                let dtx = cur2.tx >= lastIf.tx ? cur2.tx - lastIf.tx : 0
                idown = Double(drx) / now.timeIntervalSince(lastIf.t)
                iup = Double(dtx) / now.timeIntervalSince(lastIf.t)
            }
            if uiActive && (idown > 0 || iup > 0) {
                ifaces.append(IfaceRate(name: Self.ifaceName(idx), down: idown, up: iup))
            }
        }
        lastNetIf = cur.perIf.mapValues { (rx: $0.rx, tx: $0.tx, t: now) }
        lastNet = (cur.rx, cur.tx, now)
        ifaces.sort { ($0.down + $0.up) > ($1.down + $1.up) }
        return (down, up, Array(ifaces.prefix(5)), sessionDown, sessionUp)
    }

    // MARK: 磁盘（IOKit IOBlockStorageDriver Statistics）

    private func diskTotals() -> (r: UInt64, w: UInt64)? {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var r: UInt64 = 0
        var w: UInt64 = 0
        var any = false
        var entry = IOIteratorNext(iter)
        while entry != 0 {
            // ⚠️ 必须把当前对象捕获为常量：defer 在作用域结束时执行，而循环末尾会
            //    给 entry 赋下一个对象。直接 defer { IOObjectRelease(entry) } 会释放错对象，
            //    导致后续 IORegistryEntrySearchCFProperty 读到失效对象 → 磁盘速率恒为 0（M 系列必现）。
            let current = entry
            defer { IOObjectRelease(current) }
            if let cf = IORegistryEntrySearchCFProperty(current, kIOServicePlane, "Statistics" as CFString, kCFAllocatorDefault, 0),
               let dict = cf as? [String: Any] {
                r += dict["Bytes (Read)"] as? UInt64 ?? 0
                w += dict["Bytes (Write)"] as? UInt64 ?? 0
                any = true
            }
            entry = IOIteratorNext(iter)
        }
        return any ? (r, w) : nil
    }

    private func refreshDisk() -> (read: Double, write: Double) {
        guard let cur = diskTotals() else { return (0, 0) }
        let now = Date()
        var read: Double = 0
        var write: Double = 0
        if let last = lastDisk, now.timeIntervalSince(last.t) > 0 {
            let dt = now.timeIntervalSince(last.t)
            // 同样防计数器重置导致的 UInt64 下溢
            let dR = cur.r >= last.r ? cur.r - last.r : 0
            let dW = cur.w >= last.w ? cur.w - last.w : 0
            read = Double(dR) / dt
            write = Double(dW) / dt
        }
        lastDisk = (cur.r, cur.w, now)
        return (read, write)
    }

    // MARK: 电源

    // 电源通知只使缓存过期，不额外唤醒整个采样链。温度、健康度等缺少通知的字段定期兜底。
    private var batterySource: CFRunLoopSource?
    private var cachedBattery: BatteryInfo?
    private var batteryReadAt = Date.distantPast

    func invalidateBattery() { batteryReadAt = .distantPast }

    private func batterySnapshot() -> BatteryInfo? {
        if batterySource == nil {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context = context else { return }
                Unmanaged<SystemMonitor>.fromOpaque(context).takeUnretainedValue().invalidateBattery()
            }, context)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                batterySource = source
            }
        }
        if batterySource == nil || Date().timeIntervalSince(batteryReadAt) >= 60 {
            cachedBattery = refreshBattery()
            batteryReadAt = Date()
        }
        return cachedBattery
    }

    deinit {
        if let source = batterySource { CFRunLoopSourceInvalidate(source) }
    }

    private func refreshBattery() -> BatteryInfo? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for ps in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            // ⚠️ 键名在不同 macOS 版本可能是 "Type" 或 "Power Source Type"，两者都接受
            let typeStr = (desc["Type"] as? String) ?? (desc["Power Source Type"] as? String) ?? ""
            guard typeStr == "InternalBattery" else { continue }
            let cur = desc["Current Capacity"] as? Int ?? 0
            let max = desc["Max Capacity"] as? Int ?? 100
            let state = desc["Power Source State"] as? String ?? ""
            let charging = desc["Is Charging"] as? Bool ?? false
            let pct = max > 0 ? Int(Double(cur) / Double(max) * 100) : 0
            var minutes: Int? = nil
            let est = IOPSGetTimeRemainingEstimate()
            if !charging, est > 0, est.isFinite {
                minutes = Int(est / 60)
            }
            // 健康度 / 循环 / 温度 / 容量：AppleSmartBattery 注册表（台式机无此服务）
            var health: Double? = nil
            var cycles: Int? = nil
            var tempC: Double? = nil
            var maxMah: Int? = nil
            var designMah: Int? = nil
            var biter: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"), &biter) == KERN_SUCCESS {
                defer { IOObjectRelease(biter) }
                let bent = IOIteratorNext(biter)
                if bent != 0 {
                    defer { IOObjectRelease(bent) }
                    func propI(_ k: String) -> Int? {
                        guard let cf = IORegistryEntryCreateCFProperty(bent, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
                        return cf as? Int
                    }
                    let data = IORegistryEntryCreateCFProperty(bent, "BatteryData" as CFString, nil, 0)?
                        .takeRetainedValue() as? [String: Any]
                    func batteryValue(_ key: String) -> Int? { propI(key) ?? (data?[key] as? Int) }
                    let rawMax = batteryValue("AppleRawMaxCapacity") ?? batteryValue("NominalChargeCapacity")
                    let design = batteryValue("DesignCapacity")
                    if let r = rawMax, r > 0, let d = design, d > 0 {
                        maxMah = r
                        designMah = d
                        health = Double(r) / Double(d) * 100
                    }
                    cycles = propI("CycleCount")
                    if let t = propI("Temperature"), t > 0 {   // 百分之一摄氏度
                        tempC = Double(t) / 100.0
                    }
                }
            }
            return BatteryInfo(percent: pct,
                               charging: charging,
                               acPowered: state == "AC Power",
                               timeToEmptyMinutes: minutes,
                               health: health,
                               cycles: cycles,
                               tempC: tempC,
                               maxMah: maxMah,
                               designMah: designMah)
        }
        return nil
    }
}

// MARK: - 格式化工具

enum Fmt {
    static func rate(_ bps: Double) -> String {
        if bps >= 1_048_576 { return String(format: "%.1f MB/s", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.1f KB/s", bps / 1024) }
        return String(format: "%.0f B/s", bps)
    }

    /// 菜单栏紧凑速率（↓2.1K ↑340B）
    static func rateShort(_ bps: Double) -> String {
        if bps >= 1_048_576 { return String(format: "%.1fM", bps / 1_048_576) }
        if bps >= 1024 { return String(format: "%.0fK", bps / 1024) }
        return String(format: "%.0fB", bps)
    }

    static func bytes(_ b: UInt64) -> String {
        let v = Double(b)
        if v >= 1_073_741_824 { return String(format: "%.1f GB", v / 1_073_741_824) }
        if v >= 1_048_576 { return String(format: "%.0f MB", v / 1_048_576) }
        if v >= 1024 { return String(format: "%.0f KB", v / 1024) }
        return "\(b) B"
    }

    /// 功率紧凑格式（⚡13.4W / ⚡0.8W）
    static func watts(_ w: Double) -> String {
        w >= 100 ? String(format: "%.0fW", w) : String(format: "%.1fW", w)
    }
}
