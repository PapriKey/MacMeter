import Foundation
import IOKit

/// 各读数独立。充电功率和适配器额定功率都不能代替整机负载。
struct PowerInfo {
    struct Chip {
        let watts: Double
        let key: String
        var estimated: Bool { key != "PCPC" }
        var label: String { estimated ? L("Chip power (est.)") : L("Chip Power") }

        static func read(appleSilicon: Bool, sensor: (String) -> Double?) -> Chip? {
            // Apple Silicon 的热功率为估算值。部分固件会返回常零键，每次都重新判断。
            let keys = appleSilicon ? ["PHPC", "PZC0", "PHPS"] : ["PCPC"]
            for key in keys {
                if let w = PowerInfo.validWatts(sensor(key)) { return Chip(watts: w, key: key) }
            }
            return nil
        }
    }

    var chip: Chip?
    var systemWatts: Double?
    var adapterWatts: Double?
    var adapterVolts: Double?
    var adapterAmps: Double?
    var batteryVolts: Double?
    var batteryAmps: Double?
    var onAC = false

    static func validWatts(_ value: Double?) -> Double? {
        guard let value = value, value.isFinite, value >= 0.05, value < 2000 else { return nil }
        return value
    }

    static func systemLoad(smc: Double?, telemetryMW: Double?, onAC: Bool,
                           volts: Double?, amps: Double?) -> Double? {
        if let w = validWatts(smc) { return w }
        if let mw = telemetryMW, let w = validWatts(mw / 1000) { return w }
        guard !onAC, let v = volts, let a = amps, a < 0 else { return nil }
        return validWatts(-v * a)
    }

    static func readChip() -> Chip? {
        #if arch(arm64)
        return Chip.read(appleSilicon: true, sensor: SMC.shared.fixed)
        #else
        return Chip.read(appleSilicon: false, sensor: SMC.shared.fixed)
        #endif
    }

    static func read() -> PowerInfo? {
        var result = PowerInfo()
        result.chip = readChip()
        let smc = SMC.shared.fixed("PSTR")
        var telemetryMW: Double?
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if entry != 0 {
            defer { IOObjectRelease(entry) }
            func prop(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, nil, 0)?.takeRetainedValue()
            }
            result.onAC = prop("ExternalConnected") as? Bool ?? false
            if let mv = prop("Voltage") as? Int, mv > 0 {
                result.batteryVolts = Double(mv) / 1000
                // 放电时注册表可能以无符号数返回带符号电流。
                if let ma = (prop("Amperage") as? NSNumber)?.int32Value {
                    result.batteryAmps = Double(ma) / 1000
                }
            }
            if result.onAC, let adapter = prop("AdapterDetails") as? [String: Any] {
                result.adapterWatts = validWatts((adapter["Watts"] as? NSNumber)?.doubleValue)
                if let v = (adapter["AdapterVoltage"] ?? adapter["Voltage"]) as? Double, v > 0 { result.adapterVolts = v / 1000 }
                if let a = adapter["Current"] as? Double, a > 0 { result.adapterAmps = a / 1000 }
            }
            if validWatts(smc) == nil, let data = prop("PowerTelemetryData") as? [String: Any] {
                telemetryMW = (data["SystemLoad"] as? NSNumber)?.doubleValue
            }
        }
        result.systemWatts = systemLoad(smc: smc, telemetryMW: telemetryMW, onAC: result.onAC,
                                        volts: result.batteryVolts, amps: result.batteryAmps)
        if result.systemWatts == nil && result.chip == nil && result.batteryVolts == nil && result.adapterWatts == nil {
            return nil
        }
        return result
    }
}
