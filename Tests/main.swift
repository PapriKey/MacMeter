// 用 README 的 swiftc 命令执行。仅读取传感器，不写 SMC 或安装辅助工具。
import AppKit

func L(_ key: String) -> String { key }

let chip = PowerInfo.Chip.read
let bad = [0.0, -1, .nan, .infinity, 0.000001, 65535]
for value in bad {
    assert(chip({ _ in value }) == nil)
    assert(chip({ $0 == "PHPC" ? value : 4.5 })?.watts == 4.5)
}
assert(chip({ $0 == "PHPS" ? 6.25 : nil })?.key == "PHPS")
assert(chip({ $0 == "PHPC" ? 5 : 10 })?.watts == 5)
let load = PowerInfo.systemLoad
assert(load(14, 12000, true, 12, 2) == 14)
assert(load(0, 12000, true, 12, 0) == 12)
assert(load(nil, nil, true, 12, 2) == nil)
assert(load(nil, nil, false, 12, -2) == 24)
assert(load(0, 0, false, 12, 0) == nil)

assert(FanMode(smcValue: 0).managedBySystem)
assert(FanMode(smcValue: 3) == .system && FanMode(smcValue: 3).managedBySystem)
assert(FanMode(smcValue: 1) == .manual && !FanMode.manual.managedBySystem)
for value: Double? in [nil, -1, 0.5, 2, 4, .nan, .infinity] {
    assert(FanMode(smcValue: value) == .unknown && !FanMode.unknown.managedBySystem)
}
let count = SMC.detectedFanCount
assert(count(0, { _ in nil }) == 0)
assert(count(0, { _ in 0 }) == 0)
assert(count(2, { _ in 0 }) == 2)
assert(count(0, { ["F0Ac": 0, "F0Mx": 6000][$0] }) == 1)
assert(count(nil, { ["F0Ac": 0, "F1Ac": 2400][$0] }) == 2)
assert(SMC.decode(("fpe2", 2, [0x9c, 0x40])) == 10000)
assert(SMC.decode(("sp78", 1, [1])) == nil)
assert(SMC.decode(("flt", 4, [0, 0, 0xc0, 0x7f])) == nil)

let monitor = SystemMonitor()
let bar = MenuBar(monitor: monitor, items: ["cpu", "mem", "temp", "pwr"])
assert(bar.columns.map { $0.map(\.symbol) } == [[MetricIcon.cpu, MetricIcon.memory], ["thermometer", "bolt.fill"]])
assert(!bar.summary.contains("0.0W"))
assert(MenuBar(monitor: monitor, items: ["mem", "pwr"]).columns.map(\.count) == [1, 1])
assert(MenuBar(monitor: monitor, items: ["fan"]).columns.isEmpty)
assert(MenuBar(monitor: monitor, items: []).summary == "MacMeter")
print("Power, SMC, fan detection and menu layout checks passed.")

let stats = GPUInfo(stats: ["Device Utilization %": 42, "Tiler Utilization %": 0, "Renderer Utilization %": 101])
assert(stats.usage == 42 && stats.tiler == 0 && stats.renderer == nil && stats.allocated == nil)
var history = History()
for t in stride(from: 0, through: 1200, by: 5) {
    history.record(.init(time: Double(t), interval: 5, values: [.cpu: 13, .gpu: 42]))
}
assert(history.samples.count == 181)
assert(history.window(minutes: 1).count == 13)
assert(history.window(minutes: 5).count == 61)
assert(history.window(minutes: 15).first?.time == 300)
history.record(.init(time: 1201, interval: 1, values: [.gpu: 5]))
assert(history.window(minutes: 1).first?.time == 1145)
history.record(.init(time: 2700, interval: 5, values: [.gpu: 10]))
assert(history.samples.count == 1)
history.record(.init(time: 1, interval: 1, values: [.gpu: 50]))
assert(history.samples.count == 1 && history.samples.first?.values[.gpu] == 50)
print("GPU metrics and history time windows passed.")

assert(History.periods == [1, 5, 10, 15])
var ten = History()
for i in 0...200 { ten.record(.init(time: Double(i * 5), interval: 5, values: [:])) }
assert(ten.window(minutes: 10).count == 121)
let groups = CoreGroup.groups([10, 40, 30, 80], types: [0:"E", 1:"P", 2:"E", 3:"P"])
assert(groups.map(\.id) == ["P","E"])
assert(groups.map(\.indices) == [[1,3],[0,2]])
assert(groups.map(\.average) == [60,20])
assert(CoreGroup.groups([10,20], types: [0:"P"]).map(\.id) == ["CPU"])
assert(CoreGroup.groups([10,20], types: [0:"E",1:"X"]).first?.indices == [0,1])
assert(CoreGroup.groups([], types: [:]).isEmpty)
assert(PortSnapshot.usbRate(4) == "10 Gb/s")
assert(PortSnapshot.usbRate(1) == "12 Mb/s")
assert(PortSnapshot.usbRate(nil) == nil && PortSnapshot.usbRate(99) == nil)
let range = FanRange(low: 50, high: 80)
assert(!FanRange(low: 55, high: 59).valid)
assert(!FanRange(low: 52, high: 91).valid)
func target(_ t: Double) -> Double? { range.target(temperature:t, minRPM:2000, maxRPM:6000) }
assert(target(50) == nil && target(50.5) == nil && target(65) == 4000)
assert(target(80) == 6000 && target(88) == 6000 && target(95) == nil && target(.nan) == nil)
assert(range.target(temperature: 60, minRPM: 0, maxRPM: 0) == nil)
assert(!monitor.curve.active)
print("10-minute window, P/E cores, USB link speeds and fan curve preview passed.")

assert(GPUEnergy.watts(delta: 5000000000, unit: "nJ", seconds: 2) == 2.5)
assert(GPUEnergy.watts(delta: 1000, unit: "mJ", seconds: 2) == 0.5)
assert(GPUEnergy.watts(delta: -1, unit: "mJ", seconds: 2) == nil)
assert(GPUEnergy.watts(delta: 10, unit: "?", seconds: 2) == nil)
assert(GPUEnergy.watts(delta: 10, unit: "nJ", seconds: 0) == nil)
var clients = GPUClients()
func process(_ name: String, _ value: UInt64) -> GPUClients.Sample {
    GPUClients.Sample(name: name, counters: ["Metal": value])
}
assert(clients.update([1:process("A",100), 2:process("B",5), 3:process("A",10)]).isEmpty)
let result = clients.update([1:process("A",130), 2:process("B",15), 3:process("A",20), 4:process("C",100)])
assert(result.count == 2 && result[0].id == "A" && result[0].fraction == 0.8)
assert(clients.update([2:process("B",0), 1:process("C",999)]).isEmpty)
print("GPU energy units, counter resets and per-process shares passed.")

assert(FanRange(saved: [50, 80]) == range)
assert(FanRange(saved: [50, 80, 16]) == FanRange())
assert(FanRange(saved: [Int.max, 80]) == FanRange())
for slope in 5...15 {
    let ramp = FanRange(low: 50, high: 80, slopeTenths: slope)
    assert(FanRange(saved: ramp.saved) == ramp)
    assert(ramp.target(temperature: 65, minRPM: 2000, maxRPM: 6000) == Double(3000 + 100 * slope))
    assert(ramp.fraction(at: 50) == 0 && ramp.fraction(at: 80) == 1)
    for i in 500..<800 {
        assert(ramp.fraction(at: Double(i)/10) < ramp.fraction(at: Double(i+1)/10))
    }
}
print("Saved fan settings, monotonic slope and RPM checks passed.")

// 切换详情不能额外采样或触发已隐藏的总览重绘。
let priorRevision = monitor.dashboardRevision
let priorCount = monitor.panel.history.samples.count
for page in ["cpu", "memory", "network", "disk", "power", "settings"] {
    monitor.navigate(to: page)
    assert(monitor.processDetailActive == (page == "cpu" || page == "memory"))
    assert(monitor.dashboardRevision == priorRevision)
    monitor.navigate(to: nil)
    assert(!monitor.processDetailActive && monitor.activeDetail == nil)
}
assert(monitor.panel.history.samples.count == priorCount)
monitor.panel.cpuTotal = 33
assert(monitor.dashboardRevision == priorRevision + 1)
print("Navigation, sampling cadence and dashboard invalidation checks passed.")

for symbol in [MetricIcon.cpu, MetricIcon.memory, MetricIcon.gpu] {
    assert(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
}
for seconds in [1.0, 2, 5, 10] {
    assert(SettingsStore.samplingInterval(seconds, panelVisible: true, saving: true, alerts: false) == seconds)
    assert(SettingsStore.samplingInterval(seconds, panelVisible: false, saving: true, alerts: false) == 10)
    assert(SettingsStore.samplingInterval(seconds, panelVisible: false, saving: true, alerts: true) == seconds)
    assert(SettingsStore.samplingInterval(seconds, panelVisible: false, saving: false, alerts: false) == seconds)
}
print("SF Symbols and foreground, background and alert intervals passed.")

let fanMonitor = SystemMonitor()
fanMonitor.fanCapability = true
for mode: FanMode in [.system, .automatic, .unknown, .manual] {
    fanMonitor.panel.fans = [FanInfo(name: "Fan 1", rpm: 0, min: 2317, max: 6800, target: nil, mode: mode)]
    assert(fanMonitor.canEditFan(0) == (mode.managedBySystem && fanMonitor.curveSensor != nil))
    assert(!fanMonitor.ownsFan(0))
    assert(!fanMonitor.canEditFan(1))
}
fanMonitor.helperInstalling = true
fanMonitor.panel.fans[0].mode = .system
assert(!fanMonitor.canEditFan(0))
print("System, parked, unknown and external fan control checks passed.")

func sampleFan(_ mode: FanMode, rpm: Double = 2400) -> FanInfo {
    FanInfo(name: "Fan", rpm: rpm, min: 2317, max: 6800, target: nil, mode: mode)
}
let parked = sampleFan(.system, rpm: 0)
let automatic = sampleFan(.automatic)
let ready = FanCurve.ready
let spinning = sampleFan(.system, rpm: 310)
for fans in [[parked, parked], [parked, automatic], [spinning, automatic], [automatic, automatic]] {
    assert(ready(fans, 67.2))
}
assert(!ready([parked, sampleFan(.manual)], 70))
assert(!ready([parked, sampleFan(.unknown)], 70))
assert(!ready([], 70))
for t: Double? in [nil, 0, 95, 105, .nan] {
    assert(!ready([parked, automatic], t))
}

let modes: [FanMode] = [.system, .automatic, .manual, .unknown]
assert(FanRecovery.verify(count: modes.count, mode: { modes[$0] }) == [2,3])
var sequence: [FanMode] = [.automatic, .manual, .system]
assert(FanRecovery.verify(count: 1, mode: { _ in sequence.removeFirst() }) == [0])
let lease = MacFanSession()!
let path = "/private/tmp/macmeter-" + lease.token
assert(lease.write([3000, 0]))
let targetData = try Data(contentsOf: URL(fileURLWithPath: path))
assert(targetData == Data([0x0B, 0xB8, 0, 0]))
lease.cancel()
assert(!FileManager.default.fileExists(atPath: path) && !lease.write([4200, 0]))
print("MacFanControl readiness, manual targets, cancellation and recovery checks passed.")

// 在临时目录验证自启配置，测试不会改动用户的 LaunchAgents。
func checkLoginAgent() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("LaunchAgents/com.healer.macmeter.plist")
    let executable = root.appendingPathComponent("A & B/MacMeter.app/Contents/MacOS/MacMeter")
    let agent = LoginAgent(file: file, executable: executable)
    assert(!agent.enabled)
    try agent.setEnabled(false)
    for _ in 0..<3 {
        try agent.setEnabled(true)
        assert(agent.enabled)
        let data = try Data(contentsOf: file)
        let job = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        assert(job?["Label"] as? String == "com.healer.macmeter")
        assert(job?["ProgramArguments"] as? [String] == [executable.path])
        assert(job?["RunAtLoad"] as? Bool == true && job?["KeepAlive"] as? Bool == false)
        try agent.setEnabled(false)
        assert(!agent.enabled)
    }
}
try checkLoginAgent()
print("Launch at login configuration and repeated toggles passed.")
