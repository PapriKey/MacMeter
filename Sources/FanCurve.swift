import Foundation
import Combine

struct FanRange: Equatable {
    var low: Int
    var high: Int
    // 起点切线相对于匀速升速的倍率，整数存储，避免拖动时浮点累积误差。
    var slopeTenths: Int
    var valid: Bool {
        (40...75).contains(low) && high >= low + 5 && high <= 90 && (5...15).contains(slopeTenths)
    }

    init(low: Int = 55, high: Int = 80, slopeTenths: Int = 10) {
        self.low = low
        self.high = high
        self.slopeTenths = slopeTenths
    }

    init(saved: [Int]) {
        self.init()
        guard saved.count == 2 || saved.count == 3 else { return }
        let candidate = FanRange(low: saved[0], high: saved[1], slopeTenths: saved.count == 3 ? saved[2] : 10)
        if candidate.valid { self = candidate }
    }

    var saved: [Int] { [low, high, slopeTenths] }

    // 与 Tools/fan_curve.h 保持一致。两端固定、全区间单调，1.0× 为线性。
    func fraction(at temperature: Double) -> Double {
        let x = min(1, max(0, (temperature - Double(low)) / Double(high - low)))
        return x + Double(slopeTenths - 10) / 10 * x * (1 - x)
    }

    func target(temperature: Double, minRPM: Double, maxRPM: Double) -> Double? {
        guard valid, temperature >= Double(low + 1), temperature < 95,
              minRPM >= 100, maxRPM > minRPM, maxRPM <= 16000 else { return nil }
        let fraction = fraction(at: temperature)
        return minRPM + (maxRPM - minRPM) * fraction
    }
}

final class FanCurve: ObservableObject {
    @Published var range: FanRange {
        didSet {
            guard range.valid, range != oldValue else { return }
            UserDefaults.standard.set(range.saved, forKey: "fanRange")
        }
    }
    @Published private(set) var active = false
    @Published private(set) var error: String?
    private var process: Process?
    private var control: Pipe?

    init() {
        let saved = UserDefaults.standard.array(forKey: "fanRange") as? [Int] ?? []
        range = FanRange(saved: saved)
    }

    func start(monitor: SystemMonitor) {
        guard !active, range.valid, monitor.curveAvailable, let key = monitor.curveSensor else { return }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: SystemMonitor.helperPath)
        task.environment = ["PATH": "/usr/bin:/bin"]
        task.arguments = ["curve", key, String(range.low), String(range.high), String(monitor.panel.fans.count)]
        if range.slopeTenths != 10 { task.arguments?.append(String(range.slopeTenths)) }
        task.standardInput = pipe
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] task in
            DispatchQueue.main.async {
                guard let self = self, self.process === task else { return }
                self.active = false
                self.process = nil
                self.control = nil
                if task.terminationStatus != 0 {
                    if task.terminationStatus == 3 || task.terminationReason == .uncaughtSignal {
                        self.error = L("Check automatic fan control")
                    } else {
                        self.error = L(task.terminationStatus == 4 ? "System retained fan control" : "Curve stopped")
                    }
                }
            }
        }
        do {
            try task.run()
            process = task
            control = pipe
            error = nil
            active = true
        } catch {
            self.error = L("Curve stopped")
        }
    }

    func stop() {
        try? control?.fileHandleForWriting.close()
        control = nil
    }

    deinit { stop() }
}
