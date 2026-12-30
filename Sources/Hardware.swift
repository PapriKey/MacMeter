import AppKit
import IOKit

private struct Entry {
    let handle: io_registry_entry_t

    subscript(key: String) -> Any? {
        IORegistryEntryCreateCFProperty(handle, key as CFString, nil, 0)?.takeRetainedValue()
    }

    func children<T>(_ plane: String, _ body: (Entry) -> T?) -> [T] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(handle, plane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result = [T]()
        while true {
            let child = IOIteratorNext(iterator)
            guard child != 0 else { break }
            defer { IOObjectRelease(child) }
            if let item = body(Entry(handle: child)) { result.append(item) }
        }
        return result
    }
}

struct CoreGroup: Identifiable {
    let id: String
    let indices: [Int]
    let average: Double

    // perflevel 的顺序和逻辑核编号并不相同。
    static let types: [Int: String] = {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return [:] }
        defer { IOObjectRelease(root) }
        let pairs: [(Int, String)] = Entry(handle: root).children("IODeviceTree") { node in
            guard let id = node["logical-cpu-id"] as? Int, let data = node["cluster-type"] as? Data,
                  let code = data.first, code == 80 || code == 69 else { return nil }
            return (id, String(UnicodeScalar(code)))
        }
        return Dictionary(pairs, uniquingKeysWith: { a, _ in a })
    }()

    static func groups(_ loads: [Double], types: [Int: String] = types) -> [CoreGroup] {
        guard !loads.isEmpty else { return [] }
        let known = loads.indices.allSatisfy { types[$0] == "P" || types[$0] == "E" }
        return (known ? ["P","E"] : ["CPU"]).compactMap { code in
            let ids = loads.indices.filter { !known || types[$0] == code }
            guard !ids.isEmpty else { return nil }
            return CoreGroup(id: code, indices: ids, average: ids.map { loads[$0] }.reduce(0,+) / Double(ids.count))
        }
    }
}

struct PortSnapshot {
    struct Device {
        let name: String
        let rate: String?
        let hub: Bool
        let depth: Int
    }
    struct Port {
        let name: String
        var connected: Bool
        var display: String?
        var videoLink: String?
        var videoMode: String?
        var watts: Double?
        var transports: [String] = []
        var devices: [Device] = []

        var summary: String {
            var parts = [name]
            if let display = display { parts.append(display) }
            if let w = watts { parts.append(String(format: "%.0f W", w)) }
            if let link = devices.first?.rate { parts.append("USB " + link) }
            else if !devices.isEmpty { parts.append(String(format: L("%d USB devices"), devices.count)) }
            return parts.joined(separator: "  ·  ")
        }
    }
    var ports: [Port] = []
    var connected: [Port] { ports.filter(\.connected) }

    static func usbRate(_ speed: Int?) -> String? {
        guard let code = speed else { return nil }
        return [0:"1.5 Mb/s", 1:"12 Mb/s", 2:"480 Mb/s", 3:"5 Gb/s", 4:"10 Gb/s"][code]
    }

    private static func usbTree(_ node: Entry, depth: Int = 0) -> [Device] {
        let name = node["USB Product Name"] as? String
        let isDevice = name != nil || IOObjectConformsTo(node.handle, "IOUSBHostDevice") != 0
        var devices: [Device] = []
        if isDevice {
            devices.append(Device(name: name ?? L("USB device"), rate: usbRate(node["Device Speed"] as? Int),
                                  hub: node["bDeviceClass"] as? Int == 9, depth: depth))
        }
        let children = node.children("IOUSB") { usbTree($0, depth: depth + (isDevice ? 1 : 0)) }
        return devices + children.flatMap { $0 }
    }

    private static func port(_ node: Entry) -> Port? {
        guard let type = node["PortTypeDescription"] as? String else { return nil }
        let number = node["PortNumber"] as? Int ?? 0
        var item = Port(name: type + (number > 0 && (type == "USB-C" || number > 1) ? " \(number)" : ""), connected: node["ConnectionActive"] as? Bool == true)
        // Power In 的 Active 可为 false，即使已协商 PD。只使用实际选中的档位。
        let _: [Void] = node.children("IOPort") { transport in
            if transport["FeatureTypeDescription"] as? String == "Power In" {
                let watts: [Double] = transport.children("IOPort") {
                    guard let option = $0["WinningPowerSourceOption"] as? [String:Any],
                          let mw = option["Max Power (mW)"] as? Double else { return nil }
                    return PowerInfo.validWatts(mw / 1000)
                }
                item.watts = watts.max()
                return ()
            }
            guard transport["Active"] as? Bool == true,
                  let kind = transport["TransportTypeDescription"] as? String else { return nil }
            switch kind {
            case "DisplayPort", "HDMI":
                item.display = transport["ProductName"] as? String ?? kind
                item.videoLink = kind
                if let rate = transport["LinkRateDescription"] as? String, let lanes = transport["LaneCount"] as? Int, lanes > 0 {
                    item.videoLink = "\(kind) · \(lanes) × " + rate.components(separatedBy: " (")[0]
                }
            case "CC": break
            default:
                let trees = transport.children("IOPort") { usbTree($0) }
                let devices = trees.flatMap { $0 }
                item.devices += devices
                if devices.isEmpty {
                    let speed = transport["DataRateDescription"] as? String
                    item.transports.append([kind, speed].compactMap { $0 }.joined(separator: " · "))
                }
            }
            return ()
        }
        item.connected = item.connected || item.display != nil || item.watts != nil || !item.devices.isEmpty || !item.transports.isEmpty
        return item
    }

    static func read() -> PortSnapshot {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return PortSnapshot() }
        defer { IOObjectRelease(root) }
        let entry = Entry(handle: root)
        var ports = entry.children("IOPort", port).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !ports.contains(where: { !$0.devices.isEmpty }) {
            let devices = usbTree(entry)
            if !devices.isEmpty { ports.append(Port(name: "USB", connected: true, devices: devices)) }
        }
        let displays = NSScreen.screens.compactMap { screen -> (String,String)? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  CGDisplayIsBuiltin(id) == 0, let mode = CGDisplayCopyDisplayMode(id) else { return nil }
            let hz = mode.refreshRate > 0 ? String(format: " · %.0f Hz", mode.refreshRate) : ""
            return (screen.localizedName, "\(mode.pixelWidth) × \(mode.pixelHeight)" + hz)
        }
        let video = ports.indices.filter { ports[$0].display != nil }
        for (name, mode) in displays {
            let matches = video.filter { ports[$0].display == name }
            if video.count == 1 && displays.count == 1 {
                ports[video[0]].videoMode = mode
            } else if matches.count == 1 && displays.filter({ $0.0 == name }).count == 1 {
                ports[matches[0]].videoMode = mode
            } else {
                ports.append(Port(name: L("External display"), connected: true, display: name, videoMode: mode))
            }
        }
        return PortSnapshot(ports: ports)
    }
}
