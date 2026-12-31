import SwiftUI

struct SettingsView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var settings = SettingsStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var tab = 0

    var body: some View {
        VStack(spacing: 14) {
            Picker(L("Settings"), selection: $tab.animation(reduceMotion ? nil : .easeInOut(duration: 0.16))) {
                Text(L("General")).tag(0)
                Text(L("Menu bar")).tag(1)
                Text(L("Panel")).tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: .infinity)
            ZStack(alignment: .top) {
                switch tab {
                case 1:
                    menuBar
                case 2:
                    group(L("Display modules")) {
                        ForEach(MonitorModule.allCases.filter { $0 != .fans || monitor.hasFans }) { module in
                            row(module.title, module.icon, color: moduleColor(module)) {
                                toggle(module.title, selection(module.rawValue, in: $settings.enabledModules))
                            }
                        }
                    }
                default: general
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(Palette.navy)
    }

    private var general: some View {
        VStack(spacing: 14) {
            group(L("Monitoring")) {
                row(L("Refresh interval"), "timer", color: Palette.cpu) {
                    Picker(L("Refresh interval"), selection: $settings.interval) {
                        ForEach([1, 2, 5, 10], id: \.self) { Text("\($0)s").tag(Double($0)) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 193, alignment: .trailing)
                }
                row(L("Background saving"), "leaf.fill", color: Palette.mem) {
                    toggle(L("Background saving"), $settings.backgroundSaving)
                }
                .help(L("Refresh every 10 seconds when closed unless temperature alerts are on."))
                row(L("Chart range"), "chart.xyaxis.line", color: Palette.purple) {
                    Picker(L("Chart range"), selection: $settings.chartMinutes) {
                        ForEach(History.periods, id: \.self) { Text("\($0)m").tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 193, alignment: .trailing)
                }
            }
            group(L("System")) {
                row(L("Launch at login"), "power", color: Palette.mem) {
                    toggle(L("Launch at login"), Binding(get: { settings.launchAtLogin },
                                                         set: settings.setLaunchAtLogin))
                }
                if settings.loginUpdateFailed {
                    note(L("Login update failed"))
                } else if settings.launchAtLogin && !Bundle.main.bundleURL.path.hasPrefix("/Applications") {
                    note(L("Move the app to /Applications for reliable auto-start"))
                }
                row(L("Temperature alert"), "bell.fill", color: Palette.power) {
                    toggle(L("Temperature alert"), $settings.tempAlertEnabled)
                }
                if settings.tempAlertEnabled {
                    Picker(L("Temperature alert"), selection: $settings.tempAlertThreshold) {
                        ForEach([75,80,85,90,95], id: \.self) { Text("\($0)°C").tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().padding(.vertical, 6)
                }
            }
            group(L("Cache")) {
                row(L("Auto clean caches"), "trash.fill", color: Palette.net) {
                    toggle(L("Auto clean caches"), $settings.autoClean)
                }
                if settings.autoClean {
                    Picker(L("Auto clean caches"), selection: $settings.cleanIntervalHours) {
                        Text(L("Every 6 hours")).tag(6)
                        Text(L("Every 12 hours")).tag(12)
                        Text(L("Daily")).tag(24)
                    }.pickerStyle(.segmented).labelsHidden().padding(.vertical, 6)
                }
                note(L("Scope: cache entries in ~/Library/Caches untouched for 3+ days. Apple system caches are skipped."))
                HStack {
                    if let result = settings.lastCleanResult {
                        Text(result).font(.caption).foregroundColor(Palette.subGray).lineLimit(2)
                    }
                    Spacer()
                    Button(L("Clean now")) {
                        settings.lastCleanResult = L("Cleaning…")
                        CacheCleaner.shared.cleanNow { freed, count in
                            settings.lastCleanAt = Date()
                            settings.lastCleanResult = count > 0
                                ? String(format: L("Freed %@ (%d items)"), Fmt.bytes(freed), count)
                                : L("Nothing to clean")
                        }
                    }.glassAction().controlSize(.small)
                }.padding(.vertical, 6)
            }
        }
    }

    private var menuBar: some View {
        let image = MenuBar(monitor: monitor, items: settings.barItems).image()
        return VStack(spacing: 14) {
            group(L("Live preview")) {
                if let image = image {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Image(nsImage: image).renderingMode(.template)
                            .frame(minWidth: 320).padding(.vertical, 12)
                    }
                }
            }
            group(L("Menu bar items")) {
                ForEach(RootView.barItemOptions.filter { $0.id != "fan" || monitor.hasFans }, id: \.id) { item in
                    row(item.label, item.icon, color: Palette.cpu) {
                        toggle(item.label, selection(item.id, in: $settings.barItems))
                    }
                }
            }
        }
    }

    private func selection(_ id: String, in values: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(id) }, set: { enabled in
            if enabled { values.wrappedValue.insert(id) } else { values.wrappedValue.remove(id) }
        })
    }

    private func moduleColor(_ module: MonitorModule) -> Color {
        switch module {
        case .fans, .network: return Palette.net
        case .disk: return Palette.purple
        case .power: return Palette.power
        case .thermals: return Palette.tempRed
        case .ports: return Palette.mem
        case .overview: return Palette.cpu
        }
    }

    private func toggle(_ label: String, _ value: Binding<Bool>) -> some View {
        Toggle(label, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
    }

    private func group<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.system(size: 12, weight: .semibold)).padding(.leading, 12)
            VStack(spacing: 0, content: content).padding(.horizontal, 14).padding(.vertical, 4)
                .dataSurface()
        }
    }

    private func row<Control: View>(_ label: String, _ icon: String, color: Color,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white).frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7).fill(color))
                .accessibilityHidden(true)
            Text(label).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            control()
        }.frame(minHeight: 42)
    }

    private func note(_ message: String) -> some View {
        Text(message).font(.system(size: 11)).foregroundColor(Palette.subGray)
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
