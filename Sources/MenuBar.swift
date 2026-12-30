import AppKit

enum MetricIcon {
    static let cpu = "cpu.fill"
    static let memory = "memorychip.fill"
    static let gpu = "square.stack.3d.up.fill"
}

/// NSStatusBarButton 使用同一张模板图，随菜单栏明暗和选中状态着色。
struct MenuBar: Equatable {
    struct Row: Equatable {
        let symbol: String
        let label: String
        let text: String
    }

    let columns: [[Row]]

    init(monitor: SystemMonitor, items: Set<String>) {
        var groups: [[Row]] = []
        func row(_ key: String, _ symbol: String, _ label: String, _ value: String?) -> Row? {
            guard items.contains(key), let text = value else { return nil }
            return Row(symbol: symbol, label: label, text: text)
        }
        func pair(_ top: Row?, _ bottom: Row?) {
            let rows = [top, bottom].compactMap { $0 }
            if !rows.isEmpty { groups.append(rows) }
        }
        pair(row("cpu", MetricIcon.cpu, "CPU", monitor.barCPU.map { String(format: "%.0f%%", $0) } ?? "—"),
             row("mem", MetricIcon.memory, L("Memory"), String(format: "%.0f%%", monitor.barMemFrac * 100)))
        pair(row("temp", "thermometer", L("Temperature"), monitor.barTemp.map { String(format: "%.0f°C", $0) } ?? "—"),
             row("pwr", "bolt.fill", L("System Power"), monitor.barPowerW.map(Fmt.watts) ?? "—"))
        pair(row("fan", "fanblades", L("Fans"), monitor.barFanRPM.map { String(format: "%.0f", $0) }),
             row("bat", monitor.barBattery?.charging == true ? "battery.100.bolt" : "battery.100",
                 L("Battery"), monitor.barBattery.map { "\($0.percent)%" }))
        pair(row("net", "arrow.down", L("Down"), monitor.barNetDown.map(Fmt.rateShort)),
             row("net", "arrow.up", L("Up"), monitor.barNetUp.map(Fmt.rateShort)))
        pair(row("disk", "arrow.up.doc", L("Read"), monitor.barDiskRead.map(Fmt.rateShort)),
             row("disk", "arrow.down.doc", L("Write"), monitor.barDiskWrite.map(Fmt.rateShort)))
        columns = groups
    }

    var summary: String {
        let rows = columns.flatMap { $0 }.map { "\($0.label)  \($0.text)" }
        return rows.isEmpty ? "MacMeter" : rows.joined(separator: "\n")
    }

    private static let icons: [String: NSImage] = {
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let names = [MetricIcon.cpu, MetricIcon.memory, "thermometer", "bolt.fill", "fanblades", "battery.100.bolt",
                     "battery.100", "arrow.up", "arrow.down", "arrow.up.doc", "arrow.down.doc"]
        var icons: [String: NSImage] = [:]
        for name in names {
            icons[name] = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        }
        return icons
    }()

    func image() -> NSImage? {
        guard !columns.isEmpty else {
            return NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "MacMeter")
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let gap: CGFloat = 6
        let widths = columns.map { rows -> CGFloat in
            let reserve = rows.contains { $0.symbol == "bolt.fill" } ? "99.9W" : "100%"
            let widest = (rows.map(\.text) + [reserve]).map { ($0 as NSString).size(withAttributes: style).width }.max() ?? 0
            return 14 + ceil(widest)
        }
        let size = NSSize(width: widths.reduce(0, +) + gap * CGFloat(columns.count - 1), height: 22)
        let image = NSImage(size: size, flipped: false) { _ in
            var x: CGFloat = 0
            for (rows, width) in zip(columns, widths) {
                for (index, row) in rows.enumerated() {
                    let midY: CGFloat = rows.count == 1 ? 11 : (index == 0 ? 16.5 : 5.5)
                    if let icon = Self.icons[row.symbol] {
                        let scale = min(13 / icon.size.width, 11.5 / icon.size.height)
                        let w = icon.size.width * scale, h = icon.size.height * scale
                        icon.draw(in: NSRect(x: x + (13 - w) / 2, y: midY - h / 2, width: w, height: h))
                    }
                    let text = row.text as NSString
                    let extent = text.size(withAttributes: style)
                    text.draw(at: NSPoint(x: x + width - ceil(extent.width), y: midY - extent.height / 2),
                              withAttributes: style)
                }
                x += width + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
