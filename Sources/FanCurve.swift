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

enum FanRecovery {
    static func verify(count: Int, mode: (Int) -> FanMode) -> Set<Int> {
        var failed = Set<Int>()
        for pass in 0..<3 {
            if pass > 0 { Thread.sleep(forTimeInterval: 0.06) }
            for i in 0..<count where !mode(i).managedBySystem { failed.insert(i) }
        }
        return failed
    }
}

final class FanCurve: ObservableObject {
    @Published var range: FanRange {
        didSet {
            guard range.valid, range != oldValue else { return }
            UserDefaults.standard.set(range.saved, forKey: "fanRange")
        }
    }
    enum State: Equatable { case idle, running, manual }
    @Published private(set) var state: State = .idle
    var active: Bool { state != .idle }
    @Published private(set) var error: String?
    private var macFan: MacFanSession?
    private var afterStop: (() -> Void)?
    private(set) var targets: [UInt16] = []

    init() {
        range = FanRange(saved: UserDefaults.standard.array(forKey: "fanRange") as? [Int] ?? [])
    }

    static func ready(fans: [FanInfo], temperature: Double?) -> Bool {
        guard let t = temperature, (5..<95).contains(t), (1...8).contains(fans.count) else { return false }
        return fans.allSatisfy { $0.validRange && $0.mode.managedBySystem }
    }

    func setManual(index: Int, rpm: UInt16, count: Int) -> Bool {
        guard (1...8).contains(count), (0..<count).contains(index), state != .running else { return false }
        var next = state == .manual ? targets : [UInt16](repeating: 0, count: count)
        guard next.count == count else { return false }
        next[index] = rpm
        if next.allSatisfy({ $0 == 0 }) {
            stop()
            return true
        }
        if state == .idle { return start(count: count, manual: next) }
        guard macFan?.write(next) == true else { return false }
        targets = next
        objectWillChange.send()
        return true
    }

    @discardableResult
    func start(count: Int, manual: [UInt16]? = nil) -> Bool {
        guard !active, range.valid, (1...8).contains(count) else { return false }
        guard let session = MacFanSession(), manual.map(session.write) ?? true else {
            error = L("Curve stopped")
            return false
        }
        macFan = session
        targets = manual ?? []
        error = nil
        state = manual == nil ? .running : .manual
        let args = [manual == nil ? "curve" : "manual", session.token, "TCMb", String(count)]
            + (manual == nil ? range.saved.map(String.init) : [])
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = MacFanSession.authorized(args)
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.macFan === session else { return }
                self.macFan = nil
                self.targets = []
                self.state = .idle
                switch status {
                case 0, -128: break
                case 3: self.error = L("Check automatic fan control")
                case 4: self.error = L("Fan control rejected")
                case 6: self.error = L("Fan control reclaimed")
                case 7: self.error = L("MacFanControl busy")
                default: self.error = L("Curve stopped")
                }
                let completion = self.afterStop
                self.afterStop = nil
                completion?()
            }
        }
        return true
    }

    func stopAndVerify(_ completion: @escaping () -> Void) {
        stop()
        if macFan == nil { completion() } else { afterStop = completion }
    }

    func clearError() { error = nil }

    func stop() {
        macFan?.cancel()
    }

    deinit { stop() }
}

// Separate, non-setuid binary. macOS authorizes only the requested command.
// The kernel drops our exclusive lock even on SIGKILL. A late authorization
// cannot start a cancelled session because its lease no longer exists.
final class MacFanSession {
    static let bundled = Bundle.main.path(forResource: "macmeter-fanctl", ofType: nil)
    static let installed = "/usr/local/bin/macmeter-fanctl"
    // Never run a previous setuid helper or an unverified replacement as root.
    static var installedIsCurrent: Bool {
        let files = FileManager.default
        guard let bundled = bundled, let info = try? files.attributesOfItem(atPath: installed),
              info[.type] as? FileAttributeType == .typeRegular,
              info[.ownerAccountID] as? Int == 0, info[.posixPermissions] as? Int == 0o755 else { return false }
        return files.contentsEqual(atPath: installed, andPath: bundled)
    }
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var handle: FileHandle?
    private var path: String { "/private/tmp/macmeter-" + token }

    init?() {
        let fd = open(path, O_CREAT | O_EXCL | O_EXLOCK | O_CLOEXEC | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    func write(_ targets: [UInt16]) -> Bool {
        guard let file = handle, (1...8).contains(targets.count) else { return false }
        return targets.map { $0.bigEndian }.withUnsafeBytes {
            pwrite(file.fileDescriptor, $0.baseAddress, $0.count, 0) == $0.count
        }
    }
    func cancel() {
        guard let file = handle else { return }
        unlink(path)
        try? file.close()
        handle = nil
    }
    deinit { cancel() }

    static func authorized(_ arguments: [String]) -> Int {
        guard let bundled = bundled else { return 1 }
        let path = installedIsCurrent ? installed : bundled
        let prompt = L(arguments.first == "restore" ? "Authorize fan recovery" : "Authorize MacFanControl")
        return runAuthorized(path, prompt: prompt, arguments: arguments)
    }

    static func runAuthorized(_ executable: String, prompt: String, arguments: [String] = []) -> Int {
        let script = """
        on run argv
            set cmd to quoted form of (item 1 of argv)
            if (count of argv) > 2 then
                repeat with arg in items 3 thru -1 of argv
                    set cmd to cmd & " " & quoted form of (contents of arg)
                end repeat
            end if
            try
                do shell script cmd with prompt (item 2 of argv) with administrator privileges
                return 0
            on error errText number errNum
                return errNum
            end try
        end run
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        task.arguments = ["-e", script, executable, prompt] + arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return 1 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return 3 }
        return Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 3
    }
}
