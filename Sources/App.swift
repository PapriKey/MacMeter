import AppKit
import SwiftUI
import Combine

func L(_ s: String) -> String { NSLocalizedString(s, comment: "") }

private final class MeterPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(sender) }
    var didHide: (() -> Void)?
    var canDismiss: () -> Bool = { true }
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?

    func watchOutsideClicks(excluding statusWindow: NSWindow?) {
        stopWatchingClicks()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        // 另一个应用或桌面收到点击时，面板不一定收到失焦通知。
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            self?.dismissIfPossible()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self, weak statusWindow] event in
            guard let self = self, let target = event.window,
                  target !== self, target !== statusWindow, target.parent !== self,
                  target.level.rawValue < NSWindow.Level.popUpMenu.rawValue else { return event }
            self.dismissIfPossible()
            return event
        }
    }

    func dismissIfPossible() {
        guard isVisible, attachedSheet == nil, NSApp.modalWindow == nil, canDismiss() else { return }
        orderOut(nil)
    }

    private func stopWatchingClicks() {
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        outsideClickMonitor = nil
        localClickMonitor = nil
    }

    deinit { stopWatchingClicks() }

    override func orderOut(_ sender: Any?) {
        stopWatchingClicks()
        super.orderOut(sender)
        didHide?()
    }
}

// 桌面模糊由独立的 AppKit 视图持续承担。导航内容和交互玻璃不改变背景采样层。
final class PanelSurface: NSView {
    private let blur = NSVisualEffectView()

    init(host: NSView) {
        super.init(frame: host.frame)
        blur.frame = bounds
        blur.autoresizingMask = [.width, .height]
        blur.blendingMode = .behindWindow
        blur.material = .popover
        blur.state = .active
        let mask = NSImage(size: NSSize(width: 56, height: 56), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 27, yRadius: 27).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: 27, left: 27, bottom: 27, right: 27)
        mask.resizingMode = .stretch
        blur.maskImage = mask
        addSubview(blur)
        addSubview(host)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private let monitor = SystemMonitor()
    private let panel = MeterPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 620),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = Bundle.main.path(forResource: "AppIcon", ofType: "icns"), let icon = NSImage(contentsOfFile: path) {
            NSApp.applicationIconImage = icon
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.action = #selector(togglePanel(_:))
            button.target = self
            button.imagePosition = .imageOnly
        }

        panel.acceptsMouseMovedEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.canDismiss = { [weak self] in self?.monitor.helperInstalling != true }
        panel.didHide = { [weak self] in
            self?.monitor.uiActive = false
            self?.rescheduleSampling()
            self?.statusItem?.button?.highlight(false)
        }
        // 刷新定时器（tolerance 允许系统合并定时器唤醒，降低功耗）；频率由控制台设置驱动
        let settings = SettingsStore.shared
        settings.$barItems.combineLatest(settings.$enabledModules).dropFirst()
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.monitor.refresh()
                self?.updateBarTitle()
            }.store(in: &cancellables)
        settings.$interval.combineLatest(settings.$backgroundSaving, settings.$tempAlertEnabled)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.rescheduleSampling() }
            .store(in: &cancellables)
        monitor.refresh()
        updateBarTitle()
        monitor.fanCapability = monitor.canControlFans   // 风扇能力初始探测
        settings.$autoClean.removeDuplicates().receive(on: RunLoop.main).sink { enabled in
            CacheCleaner.shared.schedule(enabled: enabled)
        }.store(in: &cancellables)

        // 休眠唤醒后 SMC 连接会失效：监听系统唤醒事件自动重连
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.monitor.curve.stop()
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleSystemWake()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleSystemWake()
        }
        NSLog("[MacMeter] 启动完成")
    }

    private func handleSystemWake() {
        NSLog("[MacMeter] 系统唤醒 → 重连 SMC 并刷新")
        SMC.shared.reconnectIfNeeded(force: true)
        monitor.invalidateBattery()
        monitor.refresh()
        updateBarTitle()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func applicationDidResignActive(_ notification: Notification) {
        panel.dismissIfPossible()
    }

    func windowDidResignKey(_ notification: Notification) {
        // 菜单、确认弹窗和系统权限对话框可能暂时获得焦点。
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.panel.isVisible, !self.panel.isKeyWindow,
                  NSApp.keyWindow == nil else { return }
            self.panel.dismissIfPossible()
        }
    }

    /// 双击 / Applications 里的 MacMeter.app（或重复 open 命令）也能打开控制台
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSLog("[MacMeter] reopen 事件 → 打开面板")
        showPanel()
        return true
    }

    /// 退出时把风扇交还给系统自动控制（若曾手动调速）
    func applicationWillTerminate(_ notification: Notification) {
        monitor.restoreAllFansOnExit()
    }

    private func rescheduleSampling() {
        let interval = SettingsStore.shared.samplingInterval(panelVisible: monitor.uiActive)
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.monitor.refresh()
            self.updateBarTitle()
        }
        t.tolerance = min(0.2, interval * 0.1)  // 定时器合并，省电
        timer = t
    }

    private var lastBar: MenuBar?

    private func updateBarTitle() {
        guard let button = statusItem?.button else { return }
        let bar = MenuBar(monitor: monitor, items: SettingsStore.shared.barItems)
        guard bar != lastBar else { return }
        lastBar = bar
        button.image = bar.image()
        button.toolTip = bar.summary
        button.setAccessibilityLabel(bar.summary)
    }

    // 窗口持有唯一的玻璃底层，SwiftUI 切页时只替换其中的内容。
    private lazy var panelSurface: NSView = {
        let frame = panel.contentRect(forFrameRect: panel.frame)
        let host = NSHostingView(rootView: RootView(monitor: monitor))
        if #available(macOS 13, *) { host.sizingOptions = [] }
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        return PanelSurface(host: host)
    }()

    private func showPanel() {
        guard let button = statusItem?.button, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let frame = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let width = min(380, frame.width)
        let top = min(frame.maxY, anchor.minY - 5)
        let height = min(620, max(100, top - frame.minY))
        let x = min(max(anchor.midX - width / 2, frame.minX), frame.maxX - width)
        panel.setFrame(NSRect(x: x.rounded(), y: top - height, width: width, height: height), display: false)
        if panel.contentView !== panelSurface { panel.contentView = panelSurface }
        monitor.uiActive = true
        rescheduleSampling()
        monitor.refresh()
        updateBarTitle()
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        panel.animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
        panel.makeKeyAndOrderFront(nil)
        panel.watchOutsideClicks(excluding: window)
        button.highlight(true)
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel.isVisible { panel.orderOut(sender) }
        else { showPanel() }
    }
}
