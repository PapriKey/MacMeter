import SwiftUI

extension View {
    func navigationGlass<S: Shape>(_ shape: S) -> some View {
        modifier(InteractiveGlass(shape: shape, persistent: true))
    }

    func dataSurface(radius: CGFloat = 17) -> some View {
        background(DataSurface(radius: radius))
    }
}

// 仅窗口底层采样桌面。内容区不用第二层磨砂，避免滚动时叠出大片灰色。
private struct DataSurface: View {
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // 卡片只绘制高光和细边界。
        let base = dark ? Color(red: 0.02, green: 0.06, blue: 0.14) : Color.white
        let highlight = dark ? Color.white.opacity(0.28) : Color.white.opacity(0.85)
        let edge = dark ? Color.white.opacity(0.09) : Color.blue.opacity(0.12)
        shape.fill(base.opacity(opaque ? 0.94 : (dark ? 0.38 : 0.40)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [highlight, edge],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing),
                                        lineWidth: 0.8))
    }
}

struct PanelBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 27, style: .continuous)
        if opaque {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else {
            // 留出桌面的颜色和明暗变化，纯色背景下用少量冷色保留玻璃边缘。
            let colors = scheme == .dark
                ? [Color(red: 0.02, green: 0.12, blue: 0.26).opacity(0.55),
                   Color(red: 0.08, green: 0.05, blue: 0.20).opacity(0.42),
                   Color(red: 0.01, green: 0.14, blue: 0.20).opacity(0.45)]
                : [Color(red: 0.68, green: 0.89, blue: 1).opacity(0.40),
                   Color(red: 0.84, green: 0.87, blue: 1).opacity(0.24),
                   Color(red: 0.73, green: 0.96, blue: 1).opacity(0.31)]
            shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.08),
                                                                     .white.opacity(0.24)],
                                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                                            lineWidth: 0.8))
        }
    }
}

// 保留卡片原有尺寸与背景。仅指针所在的按钮启用交互玻璃，滚出或切页时重置。
struct GlassHoverStyle<S: Shape>: ButtonStyle {
    let shape: S
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(InteractiveGlass(shape: shape, pressed: configuration.isPressed))
    }
}

// 指针只刷新当前控件背后的反光层，避免连带重绘读数和历史图表。
private struct InteractiveGlass<S: Shape>: ViewModifier {
    let shape: S
    var persistent = false
    var pressed = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var pointer: CGPoint?

    func body(content: Content) -> some View {
        let active = enabled && (pointer != nil || pressed)
        let surface = content
            .contentShape(shape)
            .background {
                if #available(macOS 26, *), !opaque {
                    Color.clear.glassEffect(persistent || active ? .clear.interactive() : .identity, in: shape)
                } else if persistent {
                    shape.fill(.ultraThinMaterial)
                }
                if active {
                    GlassReflection(shape: shape, pointer: pointer)
                        .transition(.opacity)
                }
            }
            .scaleEffect(pressed && !reduceMotion ? 0.985 : 1)
            .opacity(enabled ? 1 : 0.55)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: pressed)
            .onDisappear { pointer = nil }
        if #available(macOS 13, *), !reduceMotion, !opaque {
            surface.onContinuousHover { phase in
                switch phase {
                case .active(let point): pointer = point
                case .ended: pointer = nil
                }
            }
        } else {
            surface.onHover { pointer = $0 ? .zero : nil }
        }
    }
}

private struct GlassReflection<S: Shape>: View {
    let shape: S
    let pointer: CGPoint?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        shape.fill(.white.opacity(dark ? 0.07 : 0.26))
            .shadow(color: .black.opacity(dark ? 0.22 : 0.14), radius: 4, y: 2)
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let path = shape.path(in: bounds)
            let center = pointer ?? CGPoint(x: size.width * 0.35, y: 0)
            let radius = min(135, max(32, size.height * 1.2))
            // 玻璃边缘接近光源处更亮。所有光照都在文字和图表下方。
            context.clip(to: path)
            context.fill(path, with: .radialGradient(
                Gradient(colors: [.white.opacity(dark ? 0.24 : 0.88), .white.opacity(dark ? 0.04 : 0.09)]),
                center: center, startRadius: 0, endRadius: radius))
            context.stroke(path, with: .radialGradient(
                Gradient(colors: [.white, .white.opacity(dark ? 0.14 : 0.42)]),
                center: center, startRadius: 0, endRadius: radius), lineWidth: 2.6)
        }
    }
}

extension View {
    @ViewBuilder
    func glassAction() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
}
