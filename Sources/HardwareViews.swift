import SwiftUI

extension RootView {
    var coreBreakdown: some View {
        ModuleCard(title: L("Cores"), icon: MetricIcon.cpu, color: Palette.cpu) {
            ForEach(p.coreGroups) { group in
                let color = group.id == "P" ? Palette.purple : group.id == "E" ? Palette.mem : Palette.cpu
                let label = group.id == "P" ? L("Performance") : group.id == "E" ? L("Efficiency") : "CPU"
                HStack {
                    Text(label + " · " + String(format: L("%d cores"), group.indices.count))
                    Spacer()
                    Text(String(format: "%@ %.0f%%", L("Average"), group.average)).monospacedDigit()
                }
                .font(.system(size: 12, weight: .semibold)).foregroundColor(Palette.navy)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 6), spacing: 9) {
                    ForEach(group.indices, id: \.self) { index in
                        let value = p.cpuCores[index]
                        VStack(spacing: 5) {
                            GaugeRing(progress: value / 100, color: color, icon: "", size: 36)
                                .overlay(Text(String(format: "%.0f%%",value)).font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit().foregroundColor(Palette.navy))
                            Text(group.id + "\(index)").font(.caption).foregroundColor(Palette.subGray)
                        }
                    }
                }
            }
            HStack {
                if !p.loadavg.isEmpty {
                    Text(L("Average load") + "  " + p.loadavg.map { String(format: "%.2f", $0) }.joined(separator: " · "))
                }
                Spacer(minLength: 4)
                Text(L("Uptime") + "  " + uptimeText())
            }.font(.caption).foregroundColor(Palette.subGray)
        }
    }

    var portsCard: some View {
        let connected = p.ports.connected
        return ModuleCard(title: L("Ports & devices"), icon: "cable.connector", color: Palette.cpu,
                          onOpen: { openDetail(.ports) }) {
            if let first = connected.first {
                HStack {
                    Text(first.summary).lineLimit(1).minimumScaleFactor(0.85)
                    if connected.count > 1 { Text("+\(connected.count - 1)") }
                }
                .font(.system(size: 12, weight: .medium)).foregroundColor(Palette.subGray)
            } else {
                Text(L("No connected devices")).font(.caption).foregroundColor(Palette.subGray)
            }
        }
    }

    var portsDetail: some View {
        VStack(spacing: 10) {
            ForEach(Array(p.ports.connected.enumerated()), id: \.offset) { _, port in
                ModuleCard(title: port.name, icon: "cable.connector", color: Palette.cpu) {
                    if let display = port.display {
                        HStack {
                            Label(display, systemImage: "display").font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if let mode = port.videoMode { Text(mode).font(.caption) }
                        }
                        if let link = port.videoLink {
                            Text(link).font(.caption).foregroundColor(Palette.subGray)
                        }
                    }
                    if let watts = port.watts {
                        HStack {
                            Label(L("Negotiated limit"), systemImage: "bolt.fill")
                            Spacer()
                            Pill(text: String(format: "%.0f W", watts), color: Palette.power)
                        }
                    }
                    ForEach(port.transports, id: \.self) { Text($0) }
                    if !port.devices.isEmpty {
                        Divider()
                        HStack {
                            Text(L("USB topology"))
                            Spacer()
                            Text(L("Link speed"))
                        }.font(.caption).foregroundColor(Palette.subGray)
                        VStack(spacing: 8) {
                            ForEach(Array(port.devices.enumerated()), id: \.offset) { _, device in
                                HStack(spacing: 6) {
                                    if device.depth > 0 {
                                        Image(systemName: "arrow.turn.down.right").font(.system(size: 9))
                                            .foregroundColor(Palette.faintGray)
                                    }
                                    Image(systemName: device.hub ? "square.grid.2x2.fill" : "cable.connector")
                                        .frame(width: 14).foregroundColor(device.hub ? Palette.cpu : Palette.subGray)
                                    Text(device.name).lineLimit(1).truncationMode(.middle).help(device.name)
                                    Spacer(minLength: 3)
                                    Text(device.rate ?? "—").monospacedDigit().fixedSize().foregroundColor(Palette.subGray)
                                }
                                .padding(.leading, CGFloat(min(device.depth, 6)) * 12)
                                .font(.system(size: 12, weight: device.hub ? .semibold : .regular))
                            }
                        }
                    }
                }
            }
            let idle = p.ports.ports.filter { !$0.connected }
            if !idle.isEmpty {
                ModuleCard(title: L("Disconnected"), icon: "circle.dotted", color: Palette.subGray) {
                    Text(idle.map(\.name).joined(separator: "  ·  ")).foregroundColor(Palette.subGray)
                }
            } else if p.ports.ports.isEmpty {
                Text(L("No connected devices")).foregroundColor(Palette.subGray)
            }
        }
        .font(.system(size: 12)).foregroundColor(Palette.navy)
    }
}
