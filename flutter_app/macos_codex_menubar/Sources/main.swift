import AppKit
import Foundation
import Network

struct DaemonStatus: Decodable {
    let ok: Bool
    let pid: Int
    let standalone_daemon: Bool
    let port: Int
    let uptime_secs: Int
    let codex_ready: Bool
    let codex_path: String?
    let codex_version: String?
    let effective_default_model: String?
    let lan_urls: [String]
    let tailscale_urls: [String]
    let tailscale_dns_name: String?
    let oss_relay_enabled: Bool
    let oss_relay_configured: Bool
    let last_oss_beacon_ok_ms: Int64
    let last_oss_beacon_age_secs: Int64?
    let last_oss_beacon_error: String?
    let active_jobs: Int
    let completed_jobs: Int
    let failed_jobs: Int
    let last_job_at_ms: Int64
    let last_job_channel: String?
    let db_path: String?
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let bundleId = "ai.qiuyang.readerq.codex"
    private let launchAgentLabel = "ai.qiuyang.readerq.codex"
    private let installedAppPath = "/Applications/ReaderQ Codex.app"
    private let preventSleepDefaultsKey = "preventSleepOnAC"

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var pollTimer: Timer?
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "ai.qiuyang.readerq.codex.net")
    private var lastPathSatisfied: Bool?

    private var daemonProcess: Process?
    private var daemonStdoutPipe: Pipe?
    private var daemonStdoutBuffer = Data()
    private var caffeinateProcess: Process?
    private var isQuitting = false
    private var isRestartingDaemon = false
    private var restartBackoffAttempts = 0
    private var lastDaemonStartDate = Date.distantPast

    private var activePort: Int = 17890
    private var latestStatus: DaemonStatus?
    private var lastPollError: String?
    private var lastHeartbeatFeedback: String?
    private var renderedIconCache: [String: NSImage] = [:]

    private lazy var baseAppIconTrimmed: NSImage? = {
        let sourceImage: NSImage? = {
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               let img = NSImage(contentsOf: url) {
                return img
            }
            return NSApp.applicationIconImage
        }()
        guard let src = sourceImage else { return nil }

        let size = 128
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return src }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        src.draw(
            in: NSRect(x: 0, y: 0, width: size, height: size),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        var minX = size, minY = size, maxX = -1, maxY = -1
        for y in 0..<size {
            for x in 0..<size {
                if let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.06 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY, let cg = rep.cgImage else { return src }
        let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cropped = cg.cropping(to: cropRect) else { return src }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }()

    private lazy var localSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.0
        cfg.timeoutIntervalForResource = 4.0
        cfg.connectionProxyDictionary = [:] // Bypass system HTTP/HTTPS proxy for 127.0.0.1
        return URLSession(configuration: cfg)
    }()

    private lazy var logDirectoryURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Logs/ReaderQCodex", isDirectory: true)
    }()

    private lazy var logFileURL: URL = {
        logDirectoryURL.appendingPathComponent("daemon.log")
    }()

    private lazy var launchAgentPlistURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }()

    private var preventSleepOnAC: Bool {
        get {
            if UserDefaults.standard.object(forKey: preventSleepDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: preventSleepDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: preventSleepDefaultsKey)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Enforce single instance
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        statusItem.menu = menu
        updateStatusIcon(color: .systemOrange, symbol: "bolt.horizontal.circle")
        rebuildMenu()

        startCaffeinateIfNeeded()
        startDaemonProcess()
        registerWakeAndNetworkMonitors()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.fetchStatus()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.fetchStatus()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        pollTimer?.invalidate()
        pathMonitor.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        stopCaffeinate()
        stopDaemonProcess()
    }

    func menuWillOpen(_ menu: NSMenu) {
        fetchStatus()
        rebuildMenu()
    }

    // MARK: - Daemon Lifecycle

    private func daemonExecutableURL() -> URL? {
        if let res = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("readerq-codex-daemon"),
           FileManager.default.isExecutableFile(atPath: res.path) {
            return res
        }
        return nil
    }

    private func prepareLogFileHandle() -> FileHandle? {
        let fm = FileManager.default
        try? fm.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 2 * 1024 * 1024 {
            let rotated = logDirectoryURL.appendingPathComponent("daemon.log.1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: logFileURL, to: rotated)
        }
        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }
        let handle = try? FileHandle(forWritingTo: logFileURL)
        handle?.seekToEndOfFile()
        return handle
    }

    private func appendLog(_ line: String) {
        guard let handle = prepareLogFileHandle() else { return }
        let df = ISO8601DateFormatter()
        let entry = "[\(df.string(from: Date()))] [menubar] \(line)\n"
        if let data = entry.data(using: .utf8) {
            try? handle.write(contentsOf: data)
        }
        try? handle.close()
    }

    private func startDaemonProcess() {
        guard let execURL = daemonExecutableURL() else {
            lastPollError = "未找到内嵌守护引擎 readerq-codex-daemon"
            appendLog(lastPollError ?? "missing daemon")
            updateStatusIcon(color: .systemRed, symbol: "exclamationmark.triangle.fill")
            rebuildMenu()
            return
        }

        if let existing = daemonProcess, existing.isRunning {
            return
        }

        let proc = Process()
        proc.executableURL = execURL
        proc.arguments = []

        var env = ProcessInfo.processInfo.environment
        let basePath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let oldPath = env["PATH"], !oldPath.isEmpty {
            env["PATH"] = "\(basePath):\(oldPath)"
        } else {
            env["PATH"] = basePath
        }
        proc.environment = env

        let stdoutPipe = Pipe()
        proc.standardOutput = stdoutPipe
        daemonStdoutPipe = stdoutPipe
        daemonStdoutBuffer.removeAll()

        if let logHandle = prepareLogFileHandle() {
            proc.standardError = logHandle
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.daemonStdoutBuffer.append(data)
                while let nlRange = self.daemonStdoutBuffer.range(of: Data([0x0A])) {
                    let lineData = self.daemonStdoutBuffer.subdata(in: 0..<nlRange.lowerBound)
                    self.daemonStdoutBuffer.removeSubrange(0...nlRange.lowerBound)
                    if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !line.isEmpty {
                        self.handleDaemonStdoutLine(line)
                    }
                }
            }
        }

        proc.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.daemonStdoutPipe?.fileHandleForReading.readabilityHandler = nil
                self.daemonStdoutPipe = nil
                self.daemonProcess = nil
                if let errHandle = finished.standardError as? FileHandle {
                    try? errHandle.close()
                }
                self.appendLog("daemon exited status=\(finished.terminationStatus) reason=\(finished.terminationReason.rawValue)")
                if self.isQuitting {
                    return
                }
                if self.isRestartingDaemon {
                    self.isRestartingDaemon = false
                    self.restartBackoffAttempts = 0
                    self.startDaemonProcess()
                    return
                }
                let ranLongEnough = Date().timeIntervalSince(self.lastDaemonStartDate) > 30
                if ranLongEnough {
                    self.restartBackoffAttempts = 0
                } else {
                    self.restartBackoffAttempts = min(self.restartBackoffAttempts + 1, 5)
                }
                let delay = Double(2 * max(1, self.restartBackoffAttempts))
                self.latestStatus = nil
                self.lastPollError = "网关引擎已退出 (\(finished.terminationStatus))，\(Int(delay)) 秒后自动重连"
                self.updateStatusIcon(color: .systemOrange, symbol: "arrow.triangle.2.circlepath")
                self.rebuildMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, !self.isQuitting else { return }
                    self.startDaemonProcess()
                }
            }
        }

        do {
            lastDaemonStartDate = Date()
            try proc.run()
            daemonProcess = proc
            appendLog("daemon launched pid=\(proc.processIdentifier)")
        } catch {
            lastPollError = "启动守护进程失败: \(error.localizedDescription)"
            appendLog(lastPollError!)
            updateStatusIcon(color: .systemRed, symbol: "exclamationmark.triangle.fill")
            rebuildMenu()
        }
    }

    private func handleDaemonStdoutLine(_ line: String) {
        appendLog("stdout: \(line)")
        if line.hasPrefix("READERQ_DAEMON_READY ") {
            if let range = line.range(of: "port=") {
                let tail = line[range.upperBound...].split(separator: " ").first.map(String.init) ?? ""
                if let p = Int(tail), p >= 1024 && p <= 65535 {
                    activePort = p
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.fetchStatus()
            }
        }
    }

    private func stopDaemonProcess() {
        guard let proc = daemonProcess, proc.isRunning else {
            daemonProcess = nil
            return
        }
        proc.terminate()
        let deadline = Date().addingTimeInterval(1.5)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
        daemonProcess = nil
    }

    // MARK: - Caffeinate (AC Sleep Prevention)

    private func startCaffeinateIfNeeded() {
        guard preventSleepOnAC else {
            stopCaffeinate()
            return
        }
        if let existing = caffeinateProcess, existing.isRunning {
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        proc.arguments = ["-s", "-w", "\(ProcessInfo.processInfo.processIdentifier)"]
        do {
            try proc.run()
            caffeinateProcess = proc
            appendLog("caffeinate -s started pid=\(proc.processIdentifier)")
        } catch {
            appendLog("failed to start caffeinate: \(error.localizedDescription)")
        }
    }

    private func stopCaffeinate() {
        guard let proc = caffeinateProcess else { return }
        if proc.isRunning {
            proc.terminate()
        }
        caffeinateProcess = nil
    }

    // MARK: - Wake & Network Recovery

    private func registerWakeAndNetworkMonitors() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            DispatchQueue.main.async {
                guard let self = self else { return }
                let prev = self.lastPathSatisfied
                self.lastPathSatisfied = satisfied
                if prev == false && satisfied {
                    self.appendLog("network recovered, scheduling OSS heartbeat")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        self?.triggerHeartbeatNow(silent: true)
                    }
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    @objc private func handleSystemDidWake() {
        appendLog("system woke from sleep, scheduling OSS heartbeat")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.triggerHeartbeatNow(silent: true)
        }
    }

    // MARK: - Local Control API

    private func fetchStatus() {
        guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/daemon/status") else { return }
        let task = localSession.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    self.lastPollError = error.localizedDescription
                    self.refreshIconFromState()
                    self.rebuildMenu()
                    return
                }
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      let data = data else {
                    self.lastPollError = "网关状态接口返回异常"
                    self.refreshIconFromState()
                    self.rebuildMenu()
                    return
                }
                do {
                    let decoded = try JSONDecoder().decode(DaemonStatus.self, from: data)
                    self.latestStatus = decoded
                    self.lastPollError = nil
                    self.activePort = decoded.port
                } catch {
                    self.lastPollError = "状态解析失败: \(error.localizedDescription)"
                }
                self.refreshIconFromState()
                self.rebuildMenu()
            }
        }
        task.resume()
    }

    private func triggerHeartbeatNow(silent: Bool = false) {
        guard let url = URL(string: "http://127.0.0.1:\(activePort)/v1/daemon/heartbeat") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let task = localSession.dataTask(with: req) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let error = error {
                    if !silent {
                        self.lastHeartbeatFeedback = "心跳失败：\(error.localizedDescription)"
                    }
                } else if let http = response as? HTTPURLResponse, http.statusCode == 200,
                          let data = data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let ok = (json["ok"] as? Bool) ?? false
                    if ok {
                        if !silent {
                            self.lastHeartbeatFeedback = "已成功发送 OSS 心跳"
                        }
                    } else {
                        let errMsg = (json["error"] as? String) ?? "未知错误"
                        self.lastHeartbeatFeedback = "心跳异常：\(errMsg)"
                    }
                }
                self.fetchStatus()
                if !silent && self.lastHeartbeatFeedback != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
                        self?.lastHeartbeatFeedback = nil
                        self?.rebuildMenu()
                    }
                }
            }
        }
        task.resume()
    }

    // MARK: - LaunchAgent Management

    private func isLaunchAgentEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
    }

    private func setLaunchAgentEnabled(_ enabled: Bool) {
        let uid = getuid()
        let fm = FileManager.default
        let targetAppExec = "\(installedAppPath)/Contents/MacOS/ReaderQCodex"
        let fallbackExec = Bundle.main.executableURL?.path ?? targetAppExec
        let execPath = fm.isExecutableFile(atPath: targetAppExec) ? targetAppExec : fallbackExec

        if enabled {
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive",
            ]
            do {
                try fm.createDirectory(
                    at: launchAgentPlistURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let data = try PropertyListSerialization.data(
                    fromPropertyList: plist,
                    format: .xml,
                    options: 0
                )
                try data.write(to: launchAgentPlistURL, options: .atomic)
                appendLog("wrote LaunchAgent plist \(launchAgentPlistURL.path)")
            } catch {
                appendLog("failed to write LaunchAgent plist: \(error.localizedDescription)")
            }
        } else {
            _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
            try? fm.removeItem(at: launchAgentPlistURL)
            appendLog("removed LaunchAgent plist")
        }
        rebuildMenu()
    }

    @discardableResult
    private func runLaunchctl(_ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    // MARK: - Status Icon & Menu

    private func refreshIconFromState() {
        guard let s = latestStatus else {
            updateStatusIcon(color: .systemOrange, symbol: "bolt.horizontal.circle")
            return
        }
        if s.active_jobs > 0 {
            updateStatusIcon(color: .systemBlue, symbol: "sparkles")
        } else if !s.codex_ready {
            updateStatusIcon(color: .systemOrange, symbol: "exclamationmark.circle.fill")
        } else if s.oss_relay_enabled && (!s.oss_relay_configured || s.last_oss_beacon_error != nil) {
            updateStatusIcon(color: .systemOrange, symbol: "bolt.horizontal.circle.fill")
        } else {
            updateStatusIcon(color: .systemGreen, symbol: "bolt.horizontal.circle.fill")
        }
    }

    private func makeBrandedMenuBarIcon(badgeColor: NSColor, cacheKey: String) -> NSImage? {
        guard let baseIcon = baseAppIconTrimmed else { return nil }
        if let cached = renderedIconCache[cacheKey] {
            return cached
        }
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            baseIcon.draw(
                in: NSRect(x: 0.5, y: 0.5, width: 17, height: 17),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            let outerDiameter: CGFloat = 7.2
            let outerRect = NSRect(x: 10.6, y: 0.4, width: outerDiameter, height: outerDiameter)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(ovalIn: outerRect).fill()

            let innerDiameter: CGFloat = 5.2
            let inset = (outerDiameter - innerDiameter) / 2.0
            let innerRect = outerRect.insetBy(dx: inset, dy: inset)
            badgeColor.setFill()
            NSBezierPath(ovalIn: innerRect).fill()
            return true
        }
        img.isTemplate = false
        renderedIconCache[cacheKey] = img
        return img
    }

    private func updateStatusIcon(color: NSColor, symbol: String) {
        guard let button = statusItem.button else { return }
        let cacheKey = "\(symbol)-\(color.description)"
        if let branded = makeBrandedMenuBarIcon(badgeColor: color, cacheKey: cacheKey) {
            button.image = branded
        } else {
            let baseCfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            let colorCfg = NSImage.SymbolConfiguration(paletteColors: [color])
            let cfg = baseCfg.applying(colorCfg)
            let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "ReaderQ Codex")?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = false
            button.image = img
        }
        button.toolTip = latestStatus.map {
            "ReaderQ Codex 网关 · 端口 \($0.port) · 已完成 \($0.completed_jobs) 个任务"
        } ?? "ReaderQ Codex 网关"
    }

    private func makeInfoItem(_ title: String, action: Selector? = nil, represented: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = action == nil ? nil : self
        item.representedObject = represented
        if action == nil {
            item.isEnabled = false
        }
        return item
    }

    private func formatAge(_ secs: Int64?) -> String {
        guard let secs = secs else { return "尚未上报" }
        if secs < 5 { return "刚刚" }
        if secs < 60 { return "\(secs) 秒前" }
        if secs < 3600 { return "\(secs / 60) 分钟前" }
        return "\(secs / 3600) 小时前"
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if let s = latestStatus {
            if s.active_jobs > 0 {
                menu.addItem(makeInfoItem("🔵 正在执行 Codex 任务 (\(s.active_jobs)) · 端口 \(s.port)"))
            } else if !s.codex_ready {
                menu.addItem(makeInfoItem("🟠 未检测到 Codex CLI · 端口 \(s.port)"))
            } else if s.oss_relay_enabled && s.last_oss_beacon_error != nil {
                menu.addItem(makeInfoItem("🟠 网关在线（OSS 心跳异常）· 端口 \(s.port)"))
            } else {
                menu.addItem(makeInfoItem("🟢 Codex 网关在线 · 端口 \(s.port)"))
            }

            let ver = s.codex_version ?? (s.codex_ready ? "codex-cli" : "不可用")
            let model = s.effective_default_model ?? "默认"
            menu.addItem(makeInfoItem("Codex CLI：\(ver)（模型：\(model)）"))

            if !s.oss_relay_enabled {
                menu.addItem(makeInfoItem("OSS 5G 中继：已关闭"))
            } else if !s.oss_relay_configured {
                menu.addItem(makeInfoItem("OSS 5G 中继：未配置 OSS 凭证"))
            } else if let err = s.last_oss_beacon_error, !err.isEmpty {
                let shortErr = String(err.prefix(48))
                menu.addItem(makeInfoItem("OSS 5G 中继：异常（\(shortErr)）"))
            } else {
                menu.addItem(makeInfoItem("OSS 5G 中继：正常 · \(formatAge(s.last_oss_beacon_age_secs))心跳"))
            }

            if let lan = s.lan_urls.first {
                let item = makeInfoItem("局域网：\(lan)（点击复制）", action: #selector(copyURLItem(_:)), represented: lan)
                menu.addItem(item)
            }
            if let ts = s.tailscale_urls.first {
                let item = makeInfoItem("Tailscale：\(ts)（点击复制）", action: #selector(copyURLItem(_:)), represented: ts)
                menu.addItem(item)
            }
            menu.addItem(makeInfoItem("任务统计：进行中 \(s.active_jobs) · 已完成 \(s.completed_jobs)"))
        } else {
            let reason = lastPollError ?? "正在连接本地网关引擎…"
            menu.addItem(makeInfoItem("🟠 等待网关就绪：\(String(reason.prefix(42)))"))
        }

        if let feedback = lastHeartbeatFeedback {
            menu.addItem(makeInfoItem("提示：\(feedback)"))
        }

        menu.addItem(NSMenuItem.separator())

        let sleepItem = NSMenuItem(
            title: "插电防休眠（允许息屏）",
            action: #selector(togglePreventSleep(_:)),
            keyEquivalent: ""
        )
        sleepItem.target = self
        sleepItem.state = preventSleepOnAC ? .on : .off
        menu.addItem(sleepItem)

        let autoStartItem = NSMenuItem(
            title: "开机自动启动",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        autoStartItem.target = self
        autoStartItem.state = isLaunchAgentEnabled() ? .on : .off
        menu.addItem(autoStartItem)

        menu.addItem(NSMenuItem.separator())

        let hbItem = NSMenuItem(
            title: "立即发送 OSS 心跳 / 刷新状态",
            action: #selector(onHeartbeatAndRefresh),
            keyEquivalent: "r"
        )
        hbItem.target = self
        menu.addItem(hbItem)

        let restartItem = NSMenuItem(
            title: "重启 Codex 网关引擎",
            action: #selector(onRestartDaemon),
            keyEquivalent: ""
        )
        restartItem.target = self
        menu.addItem(restartItem)

        let logItem = NSMenuItem(
            title: "查看运行日志",
            action: #selector(onOpenLogs),
            keyEquivalent: "l"
        )
        logItem.target = self
        menu.addItem(logItem)

        let openAppItem = NSMenuItem(
            title: "打开 ReaderQ 客户端",
            action: #selector(onOpenReaderQ),
            keyEquivalent: ""
        )
        openAppItem.target = self
        menu.addItem(openAppItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: "退出 ReaderQ Codex",
            action: #selector(onQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func copyURLItem(_ sender: NSMenuItem) {
        guard let str = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(str, forType: .string)
    }

    @objc private func togglePreventSleep(_ sender: NSMenuItem) {
        preventSleepOnAC.toggle()
        startCaffeinateIfNeeded()
        rebuildMenu()
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        setLaunchAgentEnabled(!isLaunchAgentEnabled())
    }

    @objc private func onHeartbeatAndRefresh() {
        triggerHeartbeatNow(silent: false)
    }

    @objc private func onRestartDaemon() {
        lastHeartbeatFeedback = "正在重启网关引擎…"
        rebuildMenu()
        if let proc = daemonProcess, proc.isRunning {
            isRestartingDaemon = true
            proc.terminate()
        } else {
            startDaemonProcess()
        }
    }

    @objc private func onOpenLogs() {
        _ = prepareLogFileHandle()
        NSWorkspace.shared.open(logFileURL)
    }

    @objc private func onOpenReaderQ() {
        let candidates = [
            "/Applications/ReaderQ.app",
            "/Applications/readerq.app",
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: path),
                configuration: NSWorkspace.OpenConfiguration()
            )
            return
        }
        lastHeartbeatFeedback = "未在 /Applications 找到 ReaderQ.app"
        rebuildMenu()
    }

    @objc private func onQuit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
