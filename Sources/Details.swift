import SwiftUI

// MARK: - 详情页公共组件（复刻截图：彩点状态头条 + 大数字 + 分段条）

struct StatusHeadline: View {
    let color: Color
    let text: String
    let sub: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(text)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(Palette.navy)
            }
            Text(sub)
                .font(.system(size: 11))
                .foregroundColor(Palette.subGray)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatColumn: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10.5)).foregroundColor(Palette.subGray)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(Palette.navy)
        }
    }
}

struct SensorBarRow: View {
    let label: String
    let key: String
    let value: Double
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 11, weight: .medium)).foregroundColor(Palette.navy)
                Text(key).font(.system(size: 9)).foregroundColor(Palette.faintGray)
            }
            .frame(width: 90, alignment: .leading)
            MeterBar(fraction: min(value / 100, 1), color: tempColor(value))
            Text(String(format: "%.0f°C", value))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(Palette.navy)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

struct TopProcessRow: View {
    let name: String
    let first: String
    let second: String
    let frac: Double
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "app")
                .font(.system(size: 13))
                .foregroundColor(Palette.subGray)
            Text(name)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Palette.navy)
                .lineLimit(1)
            Spacer()
            Text(first).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundColor(Palette.navy)
            Text(second).font(.system(size: 11)).monospacedDigit().foregroundColor(Palette.subGray)
                .frame(width: 64, alignment: .trailing)
            MeterBar(fraction: frac, color: color)
                .frame(width: 34)
        }
    }
}

func uptimeText() -> String {
    let t = ProcessInfo.processInfo.systemUptime
    let d = Int(t) / 86400
    let h = Int(t) % 86400 / 3600
    return d > 0 ? String(format: "%d 天 %d 小时", d, h) : String(format: "%d 小时 %d 分", h, Int(t) % 3600 / 60)
}

struct HotZoneTile: View {
    let label: String
    let key: String
    let value: Double?
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Capsule()
                .fill(color)
                .frame(width: 10, height: 34)
                .opacity(value != nil ? 1 : 0.25)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 11, weight: .medium)).foregroundColor(Palette.navy.opacity(0.72))
                Text(value.map { String(format: "%.0f °C", $0) } ?? "—")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(Palette.navy)
                Text(key).font(.system(size: 9.5)).foregroundColor(Palette.navy.opacity(0.55))
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.tileBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
    }
}

// MARK: - 各模块详情页

extension RootView {

    var gpuDetail: some View {
        let title = p.gpu?.cores.map { "GPU · " + String(format: L("%d cores"), $0) } ?? L("GPU activity")
        return VStack(spacing: 10) {
            ModuleCard(title: title, icon: MetricIcon.gpu, color: Palette.purple) {
                HStack {
                    if let usage = p.gpu?.usage { StatColumn(label: L("Total"), value: String(format: "%.0f%%", usage)) }
                    Spacer()
                    if let value = p.gpu?.renderer { StatColumn(label: L("Renderer"), value: String(format: "%.0f%%", value)) }
                    Spacer()
                    if let value = p.gpu?.tiler { StatColumn(label: L("Tiler"), value: String(format: "%.0f%%", value)) }
                    Spacer()
                    if let temp = p.gpuTemp { StatColumn(label: L("Temperature"), value: String(format: "%.0f°C", temp)) }
                    if let watts = p.gpuWatts {
                        Spacer()
                        StatColumn(label: L("GPU power"), value: String(format: "%.2f W", watts))
                    }
                }
                let memory = p.gpu?.inUse != nil || p.gpu?.allocated != nil
                let energy = p.gpuWatts != nil || p.history.samples.contains { $0.values[.gpuPower] != nil }
                if memory || energy {
                    Picker(L("GPU activity"), selection: $gpuChart.animation(reduceMotion ? nil : .easeInOut(duration: 0.16))) {
                        Text(L("Utilization")).tag(0)
                        if memory { Text(L("GPU memory")).tag(1) }
                        if energy { Text(L("GPU power")).tag(2) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                ZStack {
                    if gpuChart == 1 && memory {
                        trend(.init(.gpuUsed, L("Used"), Palette.mem), .init(.gpuAllocated, L("Allocated"), Palette.cpu))
                    } else if gpuChart == 2 && energy {
                        trend(.init(.gpuPower, L("GPU power"), Palette.power))
                    } else {
                        trend(.init(.gpu, L("Total"), Palette.purple),
                              .init(.renderer, L("Renderer"), Palette.cpu),
                              .init(.tiler, L("Tiler"), Palette.mem))
                    }
                }
                if memory {
                    HStack {
                        if let used = p.gpu?.inUse { Text(L("Used") + "  " + Fmt.bytes(used)) }
                        Spacer()
                        if let allocated = p.gpu?.allocated { Text(L("Allocated") + "  " + Fmt.bytes(allocated)) }
                    }.font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundColor(Palette.subGray)
                }
            }
            if !p.videoEngines.isEmpty {
                ModuleCard(title: L("Video engines"), icon: "film", color: Palette.net) {
                    HStack {
                        ForEach(p.videoEngines) { engine in
                            StatColumn(label: L(engine.id), value: String(engine.connections))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text(L("Driver connections, not utilization."))
                        .font(.system(size: 11)).foregroundColor(Palette.subGray)
                }
            }
            ModuleCard(title: L("GPU time by process"), icon: "chart.bar.fill", color: Palette.purple) {
                if p.gpuClients.isEmpty {
                    Text(L("Waiting for GPU time samples")).font(.caption).foregroundColor(Palette.subGray)
                } else {
                    ForEach(p.gpuClients.prefix(5)) { client in
                        HStack(spacing: 8) {
                            Text(client.id).lineLimit(1).truncationMode(.middle).help(client.id)
                            Spacer(minLength: 0)
                            Text(client.api).foregroundColor(Palette.subGray).font(.caption)
                            MeterBar(fraction: client.fraction, color: Palette.purple).frame(width: 55)
                            Text(String(format: "%.1f%%", client.fraction * 100)).monospacedDigit()
                                .frame(width: 52, alignment: .trailing)
                        }.font(.system(size: 12, weight: .medium)).foregroundColor(Palette.navy)
                    }
                    Text(L("Share of observed GPU time in the last interval."))
                        .font(.caption).foregroundColor(Palette.subGray)
                }
            }
        }
    }

    // 处理器详情
    var cpuDetail: some View {
        let status: (Color, String) = p.cpuTotal < 60 ? (Palette.mem, L("Load normal")) :
            p.cpuTotal < 85 ? (Palette.power, L("Elevated load")) : (Palette.tempRed, L("Busy"))
        return VStack(spacing: 10) {
            ModuleCard(title: status.1, icon: MetricIcon.cpu, color: status.0) {
                HStack {
                    StatColumn(label: L("Total"), value: String(format: "%.0f%%", p.cpuTotal))
                    Spacer()
                    StatColumn(label: L("User"), value: String(format: "%.0f%%", p.cpuUser))
                    Spacer()
                    StatColumn(label: L("System"), value: String(format: "%.0f%%", p.cpuSystem))
                    Spacer()
                    StatColumn(label: L("Temp"), value: p.cpuTemp.map { String(format: "%.0f°C", $0) } ?? "—")
                }
            }
            coreBreakdown
            ModuleCard(title: L("CPU · Live"), icon: "waveform", color: Palette.cpu) {
                trend(.init(.cpu, L("Total"), Palette.cpu),
                      .init(.cluster("P"), L("Performance"), Palette.purple),
                      .init(.cluster("E"), L("Efficiency"), Palette.mem))
                let values = p.history.window(minutes: settings.chartMinutes).compactMap { $0.values[.cpu] }
                if let peak = values.max() {
                    HStack {
                        Pill(text: String(format: "%@ %.0f%%", L("Peak"), peak), color: Palette.cpu)
                        Spacer()
                        Pill(text: String(format: "%@ %.0f%%", L("Average"), values.reduce(0, +) / Double(values.count)), color: Palette.subGray)
                    }
                }
            }
            if !p.topCPU.isEmpty {
                ModuleCard(title: L("Top usage"), icon: "list.bullet", color: Palette.subGray) {
                    VStack(spacing: 8) {
                        ForEach(p.topCPU) { pr in
                            TopProcessRow(name: pr.name,
                                          first: String(format: "%.1f%%", pr.cpu),
                                          second: Fmt.bytes(UInt64(pr.memMB * 1_048_576)),
                                          frac: min(pr.cpu / 100, 1), color: Palette.cpu)
                        }
                    }
                }
            }
        }
    }

    // 内存详情
    var memoryDetail: some View {
        let frac = p.memTotal > 0 ? Double(p.memUsed) / Double(p.memTotal) : 0
        let status: (Color, String) = p.memPressureLevel >= 3 ? (Palette.tempRed, L("Memory tight")) :
            p.memPressureLevel == 2 ? (Palette.power, L("Nearly full")) : (Palette.mem, L("Memory normal"))
        return VStack(spacing: 10) {
            ModuleCard(title: DetailPage.memory.title, icon: MetricIcon.memory, color: Palette.mem) {
                VStack(alignment: .leading, spacing: 10) {
                    StatusHeadline(color: status.0, text: status.1,
                                   sub: L("Memory Pressure") + " · " + pressureLabel)
                    HStack(spacing: 14) {
                        GaugeRing(progress: frac, color: Palette.mem, icon: "", size: 62)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text(String(format: "%.0f", frac * 100))
                                    .font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                                    .foregroundColor(Palette.navy)
                                Text("%").font(.system(size: 12, weight: .semibold)).foregroundColor(Palette.subGray)
                            }
                            Text(L("usage")).font(.system(size: 10)).foregroundColor(Palette.subGray)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(L("Used")).font(.system(size: 10.5)).foregroundColor(Palette.subGray)
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(Fmt.bytes(p.memUsed))
                                    .font(.system(size: 16, weight: .bold, design: .rounded)).monospacedDigit()
                                    .foregroundColor(Palette.navy)
                                Text("/ " + Fmt.bytes(p.memTotal)).font(.system(size: 10)).foregroundColor(Palette.subGray)
                            }
                        }
                    }
                }
            }

            ModuleCard(title: L("Composition"), icon: "chart.bar", color: Palette.mem) {
                trend(.init(.memory, L("Used"), Palette.mem))
                VStack(alignment: .leading, spacing: 10) {
                    GeometryReader { geo in
                        let total = Swift.max(p.memApp + p.memWired + p.memCompressed + p.memCached + p.memFree, 1)
                        HStack(spacing: 2) {
                            Rectangle().fill(Palette.cpu).frame(width: geo.size.width * CGFloat(Double(p.memApp) / Double(total)))
                            Rectangle().fill(Palette.net).frame(width: geo.size.width * CGFloat(Double(p.memWired) / Double(total)))
                            Rectangle().fill(Palette.power).frame(width: geo.size.width * CGFloat(Double(p.memCompressed) / Double(total)))
                            Rectangle().fill(Palette.mem.opacity(0.5)).frame(width: geo.size.width * CGFloat(Double(p.memCached) / Double(total)))
                            Rectangle().fill(Palette.track).frame(width: geo.size.width * CGFloat(Double(p.memFree) / Double(total)))
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 8)
                    VStack(spacing: 5) {
                        compositionRow(color: Palette.cpu, label: L("App memory"), bytes: p.memApp)
                        compositionRow(color: Palette.net, label: L("Wired"), bytes: p.memWired)
                        compositionRow(color: Palette.power, label: L("Compressed"), bytes: p.memCompressed)
                        compositionRow(color: Palette.mem.opacity(0.5), label: L("Cached files"), bytes: p.memCached)
                        compositionRow(color: Palette.subGray, label: L("Available"), bytes: p.memFree)
                    }
                }
            }
            ModuleCard(title: L("Swap"), icon: "arrow.triangle.swap", color: Palette.power) {
                VStack(spacing: 8) {
                    HStack {
                        StatColumn(label: L("Page ins"), value: Fmt.rate(p.pageinRate))
                        StatColumn(label: L("Page outs"), value: Fmt.rate(p.pageoutRate))
                        Spacer()
                    }
                    HStack {
                        Text(L("Swap")).font(.system(size: 11)).foregroundColor(Palette.subGray)
                        Spacer()
                        Text(Fmt.bytes(p.swapUsed) + " / " + Fmt.bytes(p.swapTotal))
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundColor(Palette.navy)
                    }
                    MeterBar(fraction: p.swapTotal > 0 ? Double(p.swapUsed) / Double(p.swapTotal) : 0, color: Palette.power)
                }
            }
            // 内存清理优化（通过 root 辅助工具执行 purge）
            ModuleCard(title: L("Memory Cleaner"), icon: "wand.and.rays", color: Palette.net) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button(action: { monitor.purgeMemory() }) {
                            Label(L("Clean memory"), systemImage: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Capsule().fill(monitor.helperInstalled ? Palette.net : Palette.faintGray))
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.purging || monitor.helperInstalling)
                        // 安装辅助工具（同一 helper 兼管风扇调速与 purge；点击先弹确认提示）
                        Button(action: {
                            helperInstallPurgeAfter = true
                            showHelperInstallPrompt = true
                        }) {
                            Label(L("Install helper"),
                                  systemImage: monitor.helperInstalling ? "arrow.triangle.2.circlepath" : "arrow.down.circle")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(Palette.net)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Capsule().strokeBorder(Palette.net, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.helperInstalling)
                        Spacer()
                    }
                    if monitor.helperInstallResult != nil || monitor.purgeResult != nil {
                        Text(monitor.purgeResult ?? monitor.helperInstallResult ?? "")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(monitor.purgeResult?.hasPrefix(L("Purge completed")) == true ? Palette.mem : Palette.subGray)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(L("Releases file caches and idle memory pages via the privileged helper. Reclaims memory for the active apps."))
                            .font(.system(size: 9.5))
                            .foregroundColor(Palette.faintGray)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !p.topMem.isEmpty {
                ModuleCard(title: L("Top usage"), icon: "list.bullet", color: Palette.subGray) {
                    VStack(spacing: 8) {
                        ForEach(p.topMem) { pr in
                            TopProcessRow(name: pr.name,
                                          first: Fmt.bytes(UInt64(pr.memMB * 1_048_576)),
                                          second: String(format: "%.1f%%", pr.cpu),
                                          frac: min(pr.memMB / Swift.max(Double(p.topMem.first?.memMB ?? 1), 1), 1), color: Palette.mem)
                        }
                    }
                }
            }
        }
    }

    private func compositionRow(color: Color, label: String, bytes: UInt64) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.system(size: 11)).foregroundColor(Palette.subGray)
            Spacer()
            Text(Fmt.bytes(bytes)).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundColor(Palette.navy)
        }
    }

    // 温度详情
    var tempsDetail: some View {
        let maxTemp = p.temps.map { $0.value }.max() ?? 0
        let status: (Color, String) = maxTemp < 75 ? (Palette.mem, L("Temperature normal")) :
            maxTemp < 85 ? (Palette.power, L("Slightly high")) : (Palette.tempRed, L("Overheating"))
        return VStack(spacing: 10) {
            ModuleCard(title: DetailPage.temps.title, icon: "flame", color: Palette.tempRed) {
                VStack(alignment: .leading, spacing: 8) {
                    StatusHeadline(color: status.0, text: status.1, sub: String(format: L("%d sensors detected"), p.temps.count))
                    if p.cpuTemp != nil { trend(.init(.temperature, "CPU", Palette.tempRed)) }
                }
            }

            if !p.hotZones.isEmpty {
                ModuleCard(title: L("Hot Zones"), icon: "thermometer", color: Palette.tempRed) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(p.hotZones) { sensor in
                            HotZoneTile(label: L(sensor.label == "CPU Core" ? "CPU" : sensor.label),
                                        key: sensor.key, value: sensor.value, color: tempColor(sensor.value))
                        }
                    }
                }
            }
            ModuleCard(title: L("All sensors"), icon: "sensor.tag.radiowaves.forward", color: Palette.subGray) {
                // 159 个传感器用 LazyVStack 按需创建视图，避免每次刷新一次性重建全部行
                LazyVStack(spacing: 9) {
                    ForEach(p.temps) { s in
                        SensorBarRow(label: L(s.label), key: s.key, value: s.value)
                    }
                }
            }
        }
    }

    // 风扇详情
    var fansDetail: some View {
        LazyVStack(spacing: 10) {
            if let result = monitor.helperInstallResult, !helperInstallPurgeAfter {
                HStack {
                    Text(result).font(.caption).foregroundColor(Palette.subGray)
                    if !monitor.helperInstalling && (!monitor.fanCapability || monitor.helperOutdated) {
                        Button(L("Copy install command")) { monitor.copyHelperInstallCommand() }
                            .controlSize(.small)
                    }
                }
            }
            if !p.fans.isEmpty {
                ModuleCard(title: L("Current speed"), icon: "waveform", color: Palette.cyan) {
                    let colors = [Palette.cyan, Palette.purple, Palette.mem, Palette.power]
                    let series = p.fans.enumerated().map { index, fan in
                        TrendChart.Series(.fan(index), fan.name, colors[index % colors.count])
                    }
                    TrendChart(history: p.history, minutes: settings.chartMinutes, series: series)
                }
            }
            if !p.fans.isEmpty {
                FanCurveView(monitor: monitor, curve: monitor.curve)
            }
            ModuleCard(title: DetailPage.fans.title, icon: "fanblades", color: Palette.cyan) {
                VStack(spacing: 10) {
                    if monitor.fanCapability {
                        ForEach(Array(p.fans.enumerated()), id: \.element.id) { index, f in
                            FanControlRow(fan: f) { rpm in
                                monitor.setFanTarget(index: index, rpm: rpm)
                            } onAuto: {
                                monitor.restoreFanAuto(index: index)
                            }
                            .disabled(!f.validRange || monitor.curve.active || monitor.externallyControlled(index))
                        }
                    } else {
                        ForEach(p.fans) { f in
                            VStack(spacing: 5) {
                                HStack {
                                    Text(f.name).font(.system(size: 12)).foregroundColor(Palette.navy)
                                    Spacer()
                                    Text(String(format: "%.0f RPM", f.rpm))
                                        .font(.system(size: 16, weight: .bold, design: .rounded)).monospacedDigit()
                                        .foregroundColor(Palette.navy)
                                }
                                if f.validRange {
                                    MeterBar(fraction: f.rpm / max(f.max, 1), color: Palette.cyan)
                                    HStack {
                                        Text(String(format: "%@ %.0f", L("min"), f.min))
                                        Spacer()
                                        if let target = f.target { Text(String(format: "%@ %.0f", L("target"), target)) }
                                        Spacer()
                                        Text(String(format: "%@ %.0f", L("max"), f.max))
                                    }.font(.caption).monospacedDigit().foregroundColor(Palette.subGray)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 网络详情
    var networkDetail: some View {
        let total = p.netDown + p.netUp
        let status: (Color, String) = total > 1_048_576 ? (Palette.cpu, L("High speed")) :
            total > 102_400 ? (Palette.net, L("Active")) : (Palette.mem, L("Idle"))
        return VStack(spacing: 10) {
            ModuleCard(title: DetailPage.network.title, icon: "globe", color: Palette.net) {
                VStack(alignment: .leading, spacing: 10) {
                    StatusHeadline(color: status.0, text: status.1,
                                   sub: String(format: "↓%@ ↑%@", Fmt.rate(p.netDown), Fmt.rate(p.netUp)))
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 1) {
                            Label(L("Down"), systemImage: "arrow.down").font(.system(size: 10.5)).foregroundColor(Palette.subGray)
                            Text(Fmt.rate(p.netDown)).font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit().foregroundColor(Palette.cpu)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Label(L("Up"), systemImage: "arrow.up").font(.system(size: 10.5)).foregroundColor(Palette.subGray)
                            Text(Fmt.rate(p.netUp)).font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit().foregroundColor(Palette.net)
                        }
                        Spacer()
                    }
                    HStack(spacing: 14) {
                        StatColumn(label: L("Peak Down"), value: Fmt.rate(netPeakDown))
                        StatColumn(label: L("Peak Up"), value: Fmt.rate(netPeakUp))
                        Spacer()
                    }
                    trend(.init(.down, L("Down"), Palette.cpu), .init(.up, L("Up"), Palette.net))
                    HStack(spacing: 6) {
                        Pill(text: L("Live"), color: Palette.net)
                        Spacer()
                        Pill(text: String(format: "%@ ↓%@", L("Cumulative"), Fmt.bytes(p.netSessionDown)), color: Palette.subGray)
                        Pill(text: String(format: "%@ ↑%@", L("Cumulative"), Fmt.bytes(p.netSessionUp)), color: Palette.subGray)
                    }
                }
            }
            if !p.interfaces.isEmpty {
                ModuleCard(title: L("Interfaces"), icon: "cable.connector", color: Palette.subGray) {
                    VStack(spacing: 8) {
                        ForEach(p.interfaces) { it in
                            HStack {
                                Text(it.name).font(.system(size: 12, weight: .medium)).foregroundColor(Palette.navy)
                                Spacer()
                                Text(String(format: "⬇%@ ⬆%@", Fmt.rateShort(it.down), Fmt.rateShort(it.up)))
                                    .font(.system(size: 11)).monospacedDigit().foregroundColor(Palette.subGray)
                            }
                        }
                    }
                }
            }
        }
    }

    // 磁盘详情
    var diskDetail: some View {
        let total = p.diskRead + p.diskWrite
        let status: (Color, String) = total > 52_428_800 ? (Palette.power, L("Busy")) :
            total > 1_048_576 ? (Palette.net, L("Active")) : (Palette.mem, L("Idle"))
        return VStack(spacing: 10) {
            ModuleCard(title: DetailPage.disk.title, icon: "internaldrive", color: Palette.navy) {
                VStack(alignment: .leading, spacing: 10) {
                    StatusHeadline(color: status.0, text: status.1,
                                   sub: String(format: "R:%@ W:%@", Fmt.rate(p.diskRead), Fmt.rate(p.diskWrite)))
                    HStack(spacing: 16) {
                        StatColumn(label: L("Read"), value: Fmt.rate(p.diskRead))
                        StatColumn(label: L("Write"), value: Fmt.rate(p.diskWrite))
                        Spacer()
                    }
                    trend(.init(.read, L("Read"), Palette.mem), .init(.write, L("Write"), Palette.power))
                }
            }
        }
    }

    var powerDetail: some View {
        let pw = p.power
        return VStack(spacing: 10) {
            if pw?.systemWatts != nil || pw?.chip != nil {
                ModuleCard(title: L("Power Breakdown"), icon: "bolt.fill", color: Palette.power) {
                    HStack(spacing: 8) {
                        if let w = pw?.systemWatts {
                            powerTile(color: Palette.power, label: L("System Power"), value: w)
                        }
                        if let chip = pw?.chip {
                            powerTile(color: Palette.cpu, label: chip.label, value: chip.watts)
                                .help("SMC · " + chip.key)
                        }
                    }
                    trend(.init(.system, L("System Power"), Palette.power),
                          .init(.chip, pw?.chip?.label ?? L("Chip Power"), Palette.cpu))
                }
            }
            if let b = p.battery {
                batterySupplyCard(b)
            }
            if let pw = pw, pw.batteryVolts != nil || pw.batteryAmps != nil {
                ModuleCard(title: L("Live Voltage & Current"), icon: "waveform.path.ecg", color: Palette.net) {
                    if let v = pw.batteryVolts {
                        kvRow(label: L("Battery voltage"), value: String(format: "%.2f V", v))
                    }
                    if let a = pw.batteryAmps {
                        let current = abs(a) < 0.1 ? String(format: "%.0f mA", abs(a) * 1000)
                                                  : String(format: "%.2f A", abs(a))
                        let mode = a == 0 ? "" : " · " + (a > 0 ? L("charging") : L("discharging"))
                        kvRow(label: L("Battery current"), value: current + mode)
                    }
                }
            }
            if let pw = pw, pw.adapterWatts != nil || pw.adapterVolts != nil || pw.adapterAmps != nil {
                ModuleCard(title: L("Power Adapter"), icon: "powerplug", color: Palette.net) {
                    if let w = pw.adapterWatts { kvRow(label: L("Adapter rating"), value: Fmt.watts(w)) }
                    if let v = pw.adapterVolts { kvRow(label: L("Adapter voltage (rated)"), value: String(format: "%.2f V", v)) }
                    if let a = pw.adapterAmps { kvRow(label: L("Adapter current (rated)"), value: String(format: "%.2f A", a)) }
                }
            }
        }
    }

    func kvRow(label: String, value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 11)).foregroundColor(Palette.subGray)
            Spacer()
            Text(value).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundColor(Palette.navy)
        }
    }

    private func powerTile(color: Color, label: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.system(size: 11, weight: .medium)).foregroundColor(Palette.subGray)
            }
            Text(String(format: "%.1f W", value))
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundColor(Palette.navy)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.tileBg))
    }

    private func batterySupplyCard(_ b: BatteryInfo) -> some View {
        ModuleCard(title: L("Battery & Power"), icon: "battery.100", color: Palette.mem) {
            HStack(spacing: 8) {
                miniRing(progress: Double(b.percent) / 100, icon: "battery.100", color: Palette.mem,
                         label: b.charging ? L("Charging") : b.acPowered ? L("AC Power") : L("On battery"),
                         value: "\(b.percent)%")
                if let health = b.health {
                    miniRing(progress: health / 100, icon: "heart.fill", color: Palette.mem,
                             label: L("Max capacity"), value: String(format: "%.0f%%", health))
                }
                if let temp = b.tempC ?? p.temps.first(where: { $0.label == "Battery" })?.value {
                    miniRing(progress: temp / 60, icon: "thermometer", color: Palette.power,
                             label: L("Temp"), value: String(format: "%.0f °C", temp))
                }
                if let cycles = b.cycles {
                    miniRing(progress: Double(cycles) / 1000, icon: "arrow.triangle.2.circlepath", color: Palette.net,
                             label: L("Cycles"), value: "\(cycles)")
                }
            }
            if let mx = b.maxMah, let d = b.designMah {
                kvRow(label: L("Full / Design"), value: "\(mx) / \(d) mAh")
            }
        }
    }

    private func miniRing(progress: Double, icon: String, color: Color, label: String, value: String) -> some View {
        VStack(spacing: 4) {
            GaugeRing(progress: min(max(progress, 0), 1), color: color, icon: icon, size: 38)
            VStack(spacing: 0) {
                Text(label).font(.system(size: 9.5)).foregroundColor(Palette.subGray)
                Text(value).font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit().foregroundColor(Palette.navy)
            }
        }
        .frame(maxWidth: .infinity)
    }

}
