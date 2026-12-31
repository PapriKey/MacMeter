import AppKit

// 登录任务可能和手动启动同时到达。先原子地取得当前用户的锁，再创建监控和状态栏。
// 文件描述符随进程退出自动关闭，崩溃后留下的空文件不会阻止重新启动。
private func claimInstance() -> Bool {
    let fm = FileManager.default
    if let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true) {
        let file = support.appendingPathComponent(LoginAgent.label + ".lock")
        let fd = open(file.path, O_CREAT | O_WRONLY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd >= 0 { return true } // 保持打开直到进程退出
        if errno == EWOULDBLOCK { return false }
    }
    return !NSRunningApplication.runningApplications(withBundleIdentifier: LoginAgent.label)
        .contains { $0.processIdentifier != getpid() && !$0.isTerminated }
}

guard claimInstance() else { exit(0) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // 菜单栏应用：不占 Dock
app.run()
