import SwiftUI

struct PeriodPicker: View {
    @ObservedObject var settings = SettingsStore.shared
    var body: some View {
        Menu {
            Picker(L("Chart range"), selection: $settings.chartMinutes) {
                ForEach(History.periods, id: \.self) { minutes in
                    Text(String(format: L("%d min"), minutes)).tag(minutes)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text(String(format: L("%d min"), settings.chartMinutes))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(Palette.subGray)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 7).frame(height: 30)
        .navigationGlass(Capsule())
        .help(L("Chart range"))
    }
}

struct TrendChart: View {
    struct Series {
        let metric: Metric
        let label: String
        let color: Color

        init(_ metric: Metric, _ label: String, _ color: Color) {
            self.metric = metric
            self.label = label
            self.color = color
        }
    }

    let history: History
    let minutes: Int
    let series: [Series]
    var compact = false
    @State private var selected: Metric?

    private func limit(_ peak: Double) -> Double {
        switch series.first?.metric {
        case .cpu, .cluster, .memory, .gpu, .renderer, .tiler: return 100
        case .temperature: return max(100, ceil(peak / 10) * 10)
        case .fan: return max(1000, ceil(peak / 1000) * 1000)
        case .gpuPower: return max(1, ceil(peak))
        case .gpuUsed, .gpuAllocated: return max(1, ceil(peak / 1073741824)) * 1073741824
        case .chip, .system: return max(5, ceil(peak / 5) * 5)
        default: return pow(2, ceil(log2(max(peak, 1024))))
        }
    }

    private func tick(_ y: Double) -> String {
        switch series.first?.metric {
        case .cpu, .cluster, .memory, .gpu, .renderer, .tiler: return String(format: "%.0f%%", y)
        case .temperature: return String(format: "%.0f°C", y)
        case .fan: return String(format: "%.0f RPM", y)
        case .gpuUsed, .gpuAllocated: return Fmt.bytes(UInt64(y))
        case .gpuPower, .chip, .system: return String(format: "%.1f", y).replacingOccurrences(of: ".0", with: "") + "W"
        default: return Fmt.rate(y).replacingOccurrences(of: ".0 ", with: "").replacingOccurrences(of: " ", with: "")
        }
    }

    var body: some View {
        let samples = history.window(minutes: minutes)
        let metrics = series.filter { line in samples.contains { $0.values[line.metric] != nil } }
        let focused = metrics.filter { $0.metric == selected }
        let visible = focused.isEmpty ? metrics : focused
        let peak = visible.map { line in samples.compactMap { $0.values[line.metric] }.max() ?? 0 }.max() ?? 0
        let top = limit(peak)
        let duration = Double(minutes * 60)
        let end = samples.last?.time ?? 0
        VStack(spacing: 6) {
            if !compact {
                HStack(spacing: 3) {
                    ForEach(metrics, id: \.metric) { line in
                        let legend = HStack(spacing: 4) {
                            Circle().fill(line.color).frame(width: 6, height: 6)
                            Text(line.label)
                        }
                        if metrics.count > 1 {
                            Button {
                                selected = selected == line.metric ? nil : line.metric
                            } label: {
                                legend.opacity(focused.isEmpty || selected == line.metric ? 1 : 0.45)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                            }
                            .buttonStyle(GlassHoverStyle(shape: Capsule()))
                            .help(L("Isolate or compare"))
                        } else {
                            legend
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            Canvas { context, size in
                let left: CGFloat = compact ? 30 : 68
                let right = size.width - 3
                let bottom = size.height - (compact ? 3 : 19)
                let height = bottom - (compact ? 3 : 7)
                let font = Font.system(size: compact ? 8 : 10, weight: .medium).monospacedDigit()
                func label(_ string: String, _ x: CGFloat, _ y: CGFloat, _ anchor: UnitPoint) {
                    context.draw(Text(string).font(font).foregroundColor(Palette.subGray),
                                 at: CGPoint(x: x, y: y), anchor: anchor)
                }
                var grid = Path()
                grid.move(to: CGPoint(x: left, y: bottom - height))
                grid.addLine(to: CGPoint(x: left, y: bottom))
                for fraction: CGFloat in (compact ? [0] : [0, 0.5, 1]) {
                    let y = bottom - height * fraction
                    grid.move(to: CGPoint(x: left, y: y))
                    grid.addLine(to: CGPoint(x: right, y: y))
                    if !compact {
                        label(fraction == 0 ? "0" : tick(top * fraction), left - 5, y, .trailing)
                    }
                }
                context.stroke(grid, with: .color(Palette.subGray.opacity(0.30)), lineWidth: 0.7)
                if compact {
                    label(tick(top), left - 4, 0, .topTrailing)
                    label("−\(minutes)m", left - 4, size.height, .bottomTrailing)
                } else {
                    label("−\(minutes)m", left, size.height, .bottomLeading)
                    let half = minutes * 30
                    label(String(format: "−%d:%02d", half / 60, half % 60), (left + right) / 2, size.height, .bottom)
                    label(L("Now"), right, size.height, .bottomTrailing)
                }
                for line in visible {
                    var path = Path()
                    var previous: History.Sample?
                    var lastPoint: CGPoint?
                    for sample in samples {
                        guard let v = sample.values[line.metric] else { previous = nil; continue }
                        let point = CGPoint(x: right - (right - left) * (end - sample.time) / duration,
                                            y: bottom - height * min(1, max(0, v / top)))
                        if let prev = previous, sample.time - prev.time < max(prev.interval, sample.interval) * 1.8 {
                            path.addLine(to: point)
                        } else {
                            path.move(to: point)
                        }
                        previous = sample
                        lastPoint = point
                    }
                    context.stroke(path, with: .color(line.color), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    if let last = lastPoint {
                        context.fill(Path(ellipseIn: CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)),
                                     with: .color(line.color))
                    }
                }
            }
            .frame(height: compact ? 22 : 98)
            .accessibilityLabel(visible.map(\.label).joined(separator: ", ") + " · " + String(format: L("%d min"), minutes))
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundColor(Palette.subGray)

    }
}

extension RootView {
    func trend(_ series: TrendChart.Series..., compact: Bool = false) -> some View {
        TrendChart(history: p.history, minutes: settings.chartMinutes, series: series, compact: compact)
    }
}
