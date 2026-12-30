import SwiftUI

struct FanCurveView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var curve: FanCurve
    var body: some View {
        let temp = monitor.panel.cpuTemp
        let manual = monitor.panel.fans.filter { $0.mode == .manual }.map(\.name)
        let unknown = monitor.panel.fans.contains { $0.mode == .unknown }
        let supported = monitor.curveSensor != nil && temp != nil && monitor.panel.fans.allSatisfy(\.validRange)
        let canStart = supported && monitor.curveAvailable
        let controlling = curve.state == .running && !manual.isEmpty && manual.count == monitor.panel.fans.count
        let status = controlling ? "Curve control" : curve.state == .running ? "Curve armed" : "Preview"
        ModuleCard(title: L("CPU fan curve"), icon: "thermometer", color: Palette.cpu) {
            HStack {
                Text(temp.map { String(format: "CPU  %.1f °C", $0) } ?? "CPU —")
                Spacer()
                Pill(text: L(status), color: controlling ? Palette.mem : Palette.cpu)
            }
            .font(.system(size: 13, weight: .semibold)).foregroundColor(Palette.navy)
            CurvePlot(range: curve.range, temperature: temp)
            VStack(spacing: 5) {
                CurveControl(name: L("Start"), value: $curve.range.low,
                             limits: 40...min(75, curve.range.high - 5))
                CurveControl(name: L("Full speed"), value: $curve.range.high,
                             limits: (curve.range.low + 5)...90)
                CurveControl(name: L("Initial slope"), value: $curve.range.slopeTenths,
                             limits: 5...15, scale: 5...15, slope: true)
            }.disabled(curve.active)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                ForEach(monitor.panel.fans) { fan in
                    let target = temp.flatMap { curve.range.target(temperature: $0, minRPM: fan.min, maxRPM: fan.max) }
                    VStack(alignment: .leading, spacing: 3) {
                        StatColumn(label: fan.name + " · " + L("Actual RPM"),
                                   value: String(format: "%.0f RPM", fan.rpm))
                        let value = target.map { String(format: "%.0f", $0) } ?? (supported ? L("Auto") : "—")
                        Text(L(controlling ? "target" : "Estimated speed") + " " + value)
                            .font(.caption).monospacedDigit().foregroundColor(Palette.subGray)
                            .lineLimit(1).minimumScaleFactor(0.82)
                    }
                }
                Button(L(curve.state == .running ? "Stop curve" : "Enable curve")) {
                    if curve.state == .running { curve.stop() } else { monitor.startFanCurve() }
                }
                .glassAction().controlSize(.small)
                .disabled(monitor.restoringFans || (curve.state != .running && !canStart))
            }
            Text(L("A higher slope speeds up the fans earlier. 1.0× is linear."))
                .font(.caption).foregroundColor(Palette.subGray)
            if !curve.active && !monitor.helperInstalling {
                if monitor.diagnosticActive {
                    Text(L("Diagnostic mode detected")).font(.caption).foregroundColor(Palette.power)
                } else if !manual.isEmpty {
                    Text(String(format: L("Manual fans detected"), manual.joined(separator: ", ")))
                        .font(.caption).foregroundColor(Palette.power)
                } else if let error = curve.error {
                    Text(error).font(.caption).foregroundColor(Palette.tempRed)
                } else if !supported || unknown {
                    Text(L(unknown ? "Fan mode unreadable" : "Missing sensor or RPM limits"))
                        .font(.caption).foregroundColor(Palette.power)
                }
            }
        }
    }
}

// 两个温度控件共用固定刻度。约束只影响可拖动范围，不改变另一行的刻度或滑块位置。
private struct CurveControl: View {
    let name: String
    @Binding var value: Int
    let limits: ClosedRange<Int>
    var scale = 40...90
    var slope = false
    @Environment(\.isEnabled) private var enabled

    private var readout: String {
        slope ? String(format: "%.1f×", Double(value) / 10) : "\(value) °C"
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(name).frame(width: 68, alignment: .leading)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - 14)
                let span = CGFloat(scale.upperBound - scale.lowerBound)
                let offset = CGFloat(value - scale.lowerBound) / span * width
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.subGray.opacity(0.18)).frame(height: 4)
                    Capsule().fill(Palette.cpu).frame(width: offset + 7, height: 4)
                    Circle().fill(Color.white).frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Palette.cpu, lineWidth: 2))
                        .offset(x: offset)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard enabled else { return }
                    let raw = CGFloat(scale.lowerBound) + (drag.location.x - 7) / width * span
                    let next = min(limits.upperBound, max(limits.lowerBound, Int(raw.rounded())))
                    if value != next { value = next }
                })
            }
            .frame(height: 22)
            .opacity(enabled ? 1 : 0.5)
            Text(readout).monospacedDigit().frame(width: 43, alignment: .trailing)
            Stepper(name, value: $value, in: limits)
                .labelsHidden().controlSize(.small)
                .accessibilityLabel(name).accessibilityValue(readout)
        }
        .font(.system(size: 12, weight: .medium)).foregroundColor(Palette.navy)
    }
}

private struct CurvePlot: View {
    let range: FanRange
    let temperature: Double?

    var body: some View {
        Canvas { context, size in
            let left: CGFloat = 44
            let right = size.width - 18
            let bottom = size.height - 18
            func point(_ t: Double) -> CGPoint {
                CGPoint(x: left + (right - left) * (t - 40) / 50,
                        y: bottom - (bottom - 7) * range.fraction(at: t))
            }
            func label(_ s: String, _ x: CGFloat, _ y: CGFloat, _ anchor: UnitPoint) {
                context.draw(Text(s).font(.system(size: 10, weight: .medium)).foregroundColor(Palette.subGray),
                             at: CGPoint(x: x, y: y), anchor: anchor)
            }
            var grid = Path()
            for y in [7, bottom] {
                grid.move(to: CGPoint(x: left, y: y))
                grid.addLine(to: CGPoint(x: right, y: y))
            }
            for t in stride(from: 40, through: 90, by: 10) {
                let x = point(Double(t)).x
                grid.move(to: CGPoint(x: x, y: 7))
                grid.addLine(to: CGPoint(x: x, y: bottom))
                label("\(t)°", x, size.height, .bottom)
            }
            label(L("max"), left - 7, 7, .trailing)
            label(L("min"), left - 7, bottom, .trailing)
            context.stroke(grid, with: .color(Palette.subGray.opacity(0.20)), lineWidth: 0.75)
            var path = Path()
            path.move(to: point(Double(range.low)))
            for t in (range.low + 1)...90 { path.addLine(to: point(Double(t))) }
            context.stroke(path, with: .color(Palette.cpu), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            func dot(_ t: Double, _ radius: CGFloat, _ color: Color) {
                let p = point(t)
                context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius)),
                             with: .color(color))
            }
            dot(Double(range.low), 3, Palette.cpu)
            dot(Double(range.high), 3, Palette.cpu)
            if let t = temperature, t >= Double(range.low + 1), t <= 90 {
                dot(t, 5, .white)
                dot(t, 3.5, Palette.power)
            }
        }
        .frame(height: 72)
        .accessibilityHidden(true)
    }
}
