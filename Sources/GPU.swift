import Foundation
import IOKit

struct GPUInfo {
    let cores: Int?
    let usage: Double?
    let renderer: Double?
    let tiler: Double?
    let inUse: UInt64?
    let allocated: UInt64?

    init(stats: [String: Any], cores: Int? = nil) {
        self.cores = cores.flatMap { $0 > 0 ? $0 : nil }
        func percent(_ name: String) -> Double? {
            guard let value = (stats[name] as? NSNumber)?.doubleValue,
                  (0...100).contains(value) else { return nil }
            return value
        }
        usage = percent("Device Utilization %")
        renderer = percent("Renderer Utilization %")
        tiler = percent("Tiler Utilization %")
        inUse = stats["In use system memory"] as? UInt64
        allocated = stats["Alloc system memory"] as? UInt64
    }

    static func read() -> GPUInfo? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, nil, 0)?
            .takeRetainedValue() as? [String: Any] else { return nil }
        let cores = IORegistryEntryCreateCFProperty(entry, "gpu-core-count" as CFString, nil, 0)?.takeRetainedValue() as? Int
        return GPUInfo(stats: stats, cores: cores)
    }
}

/// 媒体引擎独立于 GPU。IOUserClient 表示驱动连接，不等于正在工作的引擎数或占用率。
struct VideoEngine: Identifiable {
    let id: String
    let connections: Int

    static func read() -> [VideoEngine] {
        let drivers = [("Video decode", "AppleAVD"), ("Video encode", "AppleAVE2Driver"), ("ProRes", "AppleProResHW")]
        return drivers.compactMap { name, driver in
            var services: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(driver), &services) == KERN_SUCCESS else { return nil }
            defer { IOObjectRelease(services) }
            var available = false
            var count = 0
            while case let entry = IOIteratorNext(services), entry != 0 {
                defer { IOObjectRelease(entry) }
                var children: io_iterator_t = 0
                guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
                defer { IOObjectRelease(children) }
                available = true
                while case let child = IOIteratorNext(children), child != 0 {
                    defer { IOObjectRelease(child) }
                    if IOObjectConformsTo(child, "IOUserClient") != 0 { count += 1 }
                }
            }
            return available ? VideoEngine(id: name, connections: count) : nil
        }
    }
}

/// 同一驱动连接的累积 GPU 时间差。只比较相邻两次采样中均存在的连接。
struct GPUClients {
    struct Sample {
        let name: String
        let counters: [String: UInt64]
    }
    struct Share: Identifiable {
        let id: String
        let api: String
        let fraction: Double
    }
    private var previous: [UInt64: Sample] = [:]

    mutating func update(_ samples: [UInt64: Sample]) -> [Share] {
        defer { previous = samples }
        var byClient = [String: [String: Double]]()
        for (id, sample) in samples {
            guard let last = previous[id], last.name == sample.name else { continue }
            for (api, time) in sample.counters {
                guard let old = last.counters[api], time > old else { continue }
                byClient[sample.name, default: [:]][api, default: 0] += Double(time - old)
            }
        }
        let total = byClient.values.reduce(0) { $0 + $1.values.reduce(0, +) }
        guard total > 0 else { return [] }
        return byClient.map { name, counts in
            Share(id: name, api: counts.keys.sorted().joined(separator: " + "),
                  fraction: counts.values.reduce(0, +) / total)
        }.sorted { $0.fraction > $1.fraction }
    }

    mutating func read() -> [Share] {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard entry != 0 else { return update([:]) }
        defer { IOObjectRelease(entry) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { return update([:]) }
        defer { IOObjectRelease(iterator) }
        var samples = [UInt64: Sample]()
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS,
                  let usage = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, nil, 0)?
                    .takeRetainedValue() as? [[String: Any]], !usage.isEmpty,
                  let owner = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, nil, 0)?
                    .takeRetainedValue() as? String, let sep = owner.range(of: ", ") else { continue }
            var counters = [String: UInt64]()
            for item in usage {
                guard let api = item["API"] as? String, let time = item["accumulatedGPUTime"] as? UInt64 else { continue }
                counters[api, default: 0] &+= time
            }
            samples[id] = Sample(name: String(owner[sep.upperBound...]), counters: counters)
        }
        return update(samples)
    }
}

/// GPU Energy 是累积能量。仅在系统提供 IOReport 及明确单位时显示区间平均功率。
final class GPUEnergy {
    private typealias Channels = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias Subscribe = @convention(c) (CFTypeRef?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Samples = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64
    private static let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY | RTLD_LOCAL)
    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private let samples: Samples
    private let name, unit: Label
    private let value: Value
    private var cachedWatts: Double?
    private var previous: (energy: Int64, unit: String, time: Double)?

    init?() {
        guard let lib = Self.library else { return nil }
        func lookup<T>(_ symbol: String, _ type: T.Type) -> T? {
            dlsym(lib, symbol).map { unsafeBitCast($0, to: T.self) }
        }
        guard let copy = lookup("IOReportCopyChannelsInGroup", Channels.self),
              let subscribe = lookup("IOReportCreateSubscription", Subscribe.self),
              let sample = lookup("IOReportCreateSamples", Samples.self),
              let name = lookup("IOReportChannelGetChannelName", Label.self),
              let unit = lookup("IOReportChannelGetUnitLabel", Label.self),
              let value = lookup("IOReportSimpleGetIntegerValue", Value.self),
              let group = copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              var config = group as? [String: Any],
              let all = config["IOReportChannels"] as? [CFDictionary],
              let channel = all.first(where: { name($0)?.takeUnretainedValue() as String? == "GPU Energy" })
        else { return nil }
        // 订阅前过滤，避免定时收集整组 CPU、内存等无关能耗。
        config["IOReportChannels"] = [channel]
        guard let dict = CFDictionaryCreateMutableCopy(nil, 0, config as CFDictionary) else { return nil }
        var active: Unmanaged<CFMutableDictionary>?
        guard let sub = subscribe(nil, dict, &active, 0, nil)?.takeRetainedValue(),
              let selected = active?.takeRetainedValue() else { return nil }
        self.subscription = sub
        self.channels = selected
        self.samples = sample
        self.name = name
        self.unit = unit
        self.value = value
    }

    static func watts(delta: Int64, unit: String, seconds: Double) -> Double? {
        guard let scale = ["nJ": 1e-9, "uJ": 1e-6, "µJ": 1e-6, "mJ": 1e-3, "J": 1.0][unit],
              delta >= 0, (0.25...20).contains(seconds) else { return nil }
        let watts = Double(delta) * scale / seconds
        return watts < 1000 ? watts : nil
    }

    func read() -> Double? {
        let now = Date.timeIntervalSinceReferenceDate
        if let last = previous, (0..<0.25).contains(now - last.time) { return cachedWatts }
        guard let data = samples(subscription, channels, nil)?.takeRetainedValue() as NSDictionary?,
              let list = data["IOReportChannels"] as? [CFDictionary],
              let gpu = list.first(where: { name($0)?.takeUnretainedValue() as String? == "GPU Energy" }),
              let label = unit(gpu)?.takeUnretainedValue() as String? else { previous = nil; return nil }
        let energy = value(gpu, 0)
        cachedWatts = nil
        guard energy >= 0 else { previous = nil; return nil }
        defer { previous = (energy, label, now) }
        guard let last = previous, last.unit == label else { return nil }
        cachedWatts = Self.watts(delta: energy - last.energy, unit: label, seconds: now - last.time)
        return cachedWatts
    }
}
