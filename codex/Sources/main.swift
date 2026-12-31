// GPT 开机动画 —— 外置浮层小程序（Claude 开机动画的姊妹版）
// 检测 ChatGPT 桌面端（含 Codex，bundle id com.openai.codex）启动 → 盖在它的主窗口上播放开屏动画 → 进入循环帧后半透明、点击穿透，作为循环背景一直播放，点「跳过」关掉。
// 不修改 ChatGPT.app 的任何文件。
//
// Copyright (C) 2026 wynneceles
// 本程序以 GNU GPL v3 发布，见仓库根目录 LICENSE。
// This program is free software under the GNU General Public License v3.

import AppKit
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

let targetBundleID = "com.openai.codex"   // ChatGPT 桌面端（和 Codex 是同一个应用）
let showSettingsNote = Notification.Name("io.github.celestewynne0506-pixel.gpt-boot-animation.show-settings")

// MARK: - 配置

extension Config {
    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GPTBootAnimation")
    }
    static var file: URL { dir.appendingPathComponent("config.json") }

    static func load() -> Config {
        guard let data = try? Data(contentsOf: file),
              let c = try? JSONDecoder().decode(Config.self, from: data) else {
            let c = Config(); c.save(); return c
        }
        c.save()   // 补齐新字段
        return c
    }
    @discardableResult
    func save() -> Bool {
        do {
            try FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(self).write(to: Config.file, options: .atomic)
            return true
        } catch {
            log("保存设置失败：\(error.localizedDescription)")
            return false
        }
    }
}

let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/GPTBootAnimation.log")

// MARK: - 设置窗口（菜单栏图标被系统藏起来时也能调）

final class SettingsWindow: NSWindowController {
    let intro = NSButton(checkboxWithTitle: "打开 ChatGPT 时播放开屏动画", target: nil, action: nil)
    let loop = NSButton(checkboxWithTitle: "保留循环背景", target: nil, action: nil)
    let loopVideoLabel = NSTextField(labelWithString: "")
    let chooseLoopVideoButton = NSButton(title: "选择 MP4…", target: nil, action: nil)
    let resetLoopVideoButton = NSButton(title: "恢复默认", target: nil, action: nil)
    let importWorkshopButton = NSButton(title: "从 Steam 创意工坊导入…", target: nil, action: nil)
    private var workshopSheet: SteamWorkshopSheet?
    var checkingLoopVideo = false
    var rows: [SliderRow] = []
    weak var app: AppDelegate?

    init(app: AppDelegate) {
        self.app = app
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 457),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "GPT 开机动画"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        intro.target = self; intro.action = #selector(toggled)
        loop.target = self; loop.action = #selector(toggled)
        chooseLoopVideoButton.target = self; chooseLoopVideoButton.action = #selector(chooseLoopVideo)
        resetLoopVideoButton.target = self; resetLoopVideoButton.action = #selector(resetLoopVideo)
        importWorkshopButton.target = self; importWorkshopButton.action = #selector(importWorkshopVideo)
        let c = app.config
        let r1 = SliderRow(title: "背景不透明度", value: c.residualAlpha, max: 0.8)
        r1.onChange = { [weak app] v in app?.update { $0.residualAlpha = v } }
        let r2 = SliderRow(title: "开屏音量", value: c.introVolume, max: 1)
        r2.onChange = { [weak app] v in app?.update { $0.introVolume = v } }
        rows = [r1, r2]
        let b1 = NSButton(title: "播放一次开屏动画", target: app, action: #selector(AppDelegate.previewIntro))
        let b2 = NSButton(title: "开启循环背景", target: app, action: #selector(AppDelegate.previewLoop))
        let b3 = NSButton(title: "关掉动画 / 背景", target: app, action: #selector(AppDelegate.stopShow))
        let tip = NSTextField(wrappingLabelWithString: "以后想打开这个窗口：在聚焦搜索（⌘空格）里搜 GPTBootAnimation 打开。")
        tip.font = .systemFont(ofSize: 11); tip.textColor = .secondaryLabelColor
        for r in rows { r.widthAnchor.constraint(equalToConstant: 260).isActive = true
                        r.heightAnchor.constraint(equalToConstant: 46).isActive = true }
        loopVideoLabel.lineBreakMode = .byTruncatingMiddle
        loopVideoLabel.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let videoButtons = NSStackView(views: [chooseLoopVideoButton, resetLoopVideoButton])
        videoButtons.spacing = 8
        let stack = NSStackView(views: [intro, loop, loopVideoLabel, videoButtons, importWorkshopButton] + rows + [b1, b2, b3, tip])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.setCustomSpacing(16, after: importWorkshopButton); stack.setCustomSpacing(16, after: r2)
        tip.preferredMaxLayoutWidth = 260
        w.contentView = stack
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        guard let c = app?.config else { return }
        intro.state = c.playIntro ? .on : .off
        loop.state = c.loopBackground ? .on : .off
        rows[0].slider.doubleValue = c.residualAlpha
        rows[1].slider.doubleValue = c.introVolume
        rows.forEach { $0.refreshLabel() }
        chooseLoopVideoButton.isEnabled = !checkingLoopVideo
        importWorkshopButton.isEnabled = !checkingLoopVideo
        resetLoopVideoButton.isEnabled = !checkingLoopVideo && c.loopVideoPath != nil
        loopVideoLabel.toolTip = c.loopVideoPath
        if checkingLoopVideo {
            loopVideoLabel.stringValue = "正在检查 MP4…"
        } else if let url = c.availableLoopVideoURL {
            loopVideoLabel.stringValue = "循环背景：\(url.lastPathComponent)"
        } else {
            loopVideoLabel.stringValue = c.loopVideoPath == nil
                ? "循环背景：内置动画" : "视频文件不可用，将使用内置背景"
        }
    }

    @objc private func chooseLoopVideo() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择循环背景视频"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.checkLoopVideo(url)
        }
    }

    @objc private func importWorkshopVideo() {
        guard let window, window.attachedSheet == nil else { return }
        let sheet = SteamWorkshopSheet(importer: SteamWorkshopImporter(appSupport: Config.dir)) { [weak app] url in
            app?.setLoopVideo(url.path) == true
        }
        guard let panel = sheet.window else { return }
        workshopSheet = sheet
        window.beginSheet(panel) { [weak self] _ in self?.workshopSheet = nil }
    }

    private func checkLoopVideo(_ url: URL) {
        checkingLoopVideo = true
        refresh()
        Task { @MainActor [weak self] in
            let playable = await canPlayLoopVideo(url)
            guard let self else { return }
            self.checkingLoopVideo = false
            self.refresh()
            guard self.window?.isVisible == true else { return }
            if playable {
                self.setLoopVideo(url.path)
            } else {
                self.showLoopVideoError("请选择包含视频画面且可播放的 MP4 文件。")
            }
        }
    }

    @objc private func resetLoopVideo() { setLoopVideo(nil) }

    private func setLoopVideo(_ path: String?) {
        if app?.setLoopVideo(path) == false {
            showLoopVideoError("无法保存循环背景设置。")
        }
    }

    private func showLoopVideoError(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }

    @objc func toggled() {
        app?.update { $0.playIntro = intro.state == .on; $0.loopBackground = loop.state == .on }
        app?.refreshMenu()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var config = Config.load()
    var statusItem: NSStatusItem!
    var introItem: NSMenuItem!
    var loopItem: NSMenuItem!
    var stopItem: NSMenuItem!
    var alphaRow: SliderRow!
    var introVolRow: SliderRow!
    var show: Show?
    var waiting: Timer?
    var settings: SettingsWindow?
    var cache: TimelineCache?
    private var configSaveTimer: Timer?
    /// 只拼这次要放的那一条（开屏+循环 或 只循环），另一条用到时再现场拼短的
    func ensureCache(withIntro: Bool) -> TimelineCache {
        if let c = cache { return c }
        let args = CommandLine.arguments   // 测试用：--repeats N 缩短时间线
        let reps = args.firstIndex(of: "--repeats").flatMap { i in i + 1 < args.count ? Int(args[i + 1]) : nil } ?? 5000
        let c = TimelineCache(introURL: introURL, loopURL: loopURL, repeats: reps, variants: [withIntro])
        cache = c; log("开始在后台准备视频")
        return c
    }
    var targetRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).isEmpty }
    /// 没在播（播完、跳过关掉、或目标应用已关）→ 放掉视频时间线，不占内存
    func releaseIfIdle() {
        guard show == nil, waiting == nil || waiting?.isValid == false, cache != nil else { return }
        cache = nil; log("没在播放，释放视频")
        // 拼时间线用掉的几百 MB 释放后，分配器默认先攒着；1 秒后（播放器收尾完）主动还给系统
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { malloc_zone_pressure_relief(nil, 0) }
    }
    /// 菜单栏图标只在目标应用开着时出现
    func syncIcon() {
        let v = targetRunning || show != nil
        guard let si = statusItem, si.isVisible != v else { return }
        log("菜单栏图标 → \(v ? "显示" : "隐藏")")
        // macOS 在图标隐藏时会把记住的位置删掉，再显示就被排到最左边（刘海后面）。
        // 所以隐藏前先把位置抄一份，显示前再写回去。
        let d = UserDefaults.standard
        if !v, let pos = d.object(forKey: Self.posKey) { d.set(pos, forKey: Self.savedPosKey) }
        if v { d.set(d.object(forKey: Self.savedPosKey) ?? Self.defaultPos, forKey: Self.posKey) }
        si.isVisible = v
        if v { logIconFrame() }
    }
    static let posKey = "NSStatusItem Preferred Position main"
    static let savedPosKey = "iconPosition"   // 我们自己存的副本，系统不会删
    static let defaultPos = 262   // 比 Claude 版（230）往左错开一格，两个都装时不抢位置
    let previewOnly = CommandLine.arguments.contains("--preview")
    let loopOnlyPreview = CommandLine.arguments.contains("--loop-only")

    var introURL: URL { Bundle.main.url(forResource: "intro", withExtension: "mp4")! }
    var loopURL: URL { Bundle.main.url(forResource: "loop", withExtension: "mp4")! }

    func applicationDidFinishLaunching(_ n: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--render-subtitle"), i + 3 < CommandLine.arguments.count {
            // 测试用：离屏把字幕画到一张背景图上（不需要亮屏）：--render-subtitle 背景.png 输出.png 第几句
            let args = CommandLine.arguments
            let bg = NSImage(contentsOfFile: args[i + 1])!
            let size = NSSize(width: 1512, height: 876)
            let root = NSView(frame: NSRect(origin: .zero, size: size))
            let iv = NSImageView(frame: root.bounds); iv.image = bg; iv.imageScaling = .scaleAxesIndependently
            root.addSubview(iv)
            let sv = SubtitleView(frame: root.bounds); sv.widthRatio = config.subtitleWidthRatio; root.addSubview(sv)
            sv.setText(config.subtitles[Int(args[i + 3])! - 1].text); sv.label.alphaValue = 1
            root.layoutSubtreeIfNeeded()
            let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
            root.cacheDisplay(in: root.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[i + 2]))
            exit(0)
        }
        if CommandLine.arguments.contains("--wait-cache") {
            // 测试用：等后台时间线拼好再开始，量出跟点菜单一样的响应速度
            _ = ensureCache(withIntro: !loopOnlyPreview)
            Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] t in
                guard let self, self.cache?.isReady == true else { return }
                t.invalidate()
                if !self.startOnCurrentWindow(withIntro: !self.loopOnlyPreview, exitWhenDone: true) { exit(1) }
            }
            return
        }
        if previewOnly || loopOnlyPreview {
            log(loopOnlyPreview ? "预览模式（只循环背景）" : "预览模式")
            guard startOnCurrentWindow(withIntro: !loopOnlyPreview, exitWhenDone: true) else {
                log("没找到正在运行的 ChatGPT 窗口"); exit(1)
            }
            return
        }
        // 只留一个常驻：用文件锁判断，抢不到锁说明已经有一个在跑，通知它弹设置窗口后退出（避免菜单栏出现两个图标）
        try? FileManager.default.createDirectory(at: Config.dir, withIntermediateDirectories: true)
        let lockFD = open(Config.dir.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o644)
        if lockFD < 0 || flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            log("已经有一个在运行，通知它弹出设置窗口后退出")
            DistributedNotificationCenter.default().postNotificationName(showSettingsNote, object: nil, userInfo: nil, deliverImmediately: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
            return
        }
        DistributedNotificationCenter.default().addObserver(forName: showSettingsNote, object: nil, queue: .main) { [weak self] _ in
            self?.openSettings()
        }
        setupMenu()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appLaunched(_:)),
            name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        syncIcon()
        log("常驻启动，开屏=\(config.playIntro) 循环背景=\(config.loopBackground)")
        if CommandLine.arguments.contains("--settings") { openSettings() }
        if CommandLine.arguments.contains("--show-menu") {   // 测试/截图用：自动弹出菜单
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.statusItem.button?.performClick(nil) }
        }
    }

    func setupMenu() {
        // 带刘海的 MacBook 上，新图标默认会被排到刘海后面看不见。
        // 第一次启动时把它的位置固定到电池图标左边（数值 = 离屏幕右边的距离）；以后按住 ⌘ 拖动会自己记住新位置。
        let d = UserDefaults.standard
        if CommandLine.arguments.contains("--reset-icon") { d.removeObject(forKey: Self.savedPosKey) }
        if d.object(forKey: Self.savedPosKey) == nil { d.set(d.object(forKey: Self.posKey) ?? Self.defaultPos, forKey: Self.savedPosKey) }
        d.set(d.object(forKey: Self.savedPosKey)!, forKey: Self.posKey)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "main"
        statusItem.behavior = []   // 不允许被拖出菜单栏删掉
        statusItem.isVisible = targetRunning
        statusItem.button?.image = NSImage(systemSymbolName: "moon.stars", accessibilityDescription: "GPT 开机动画")   // 不用 ✨，和 Claude 版区分开
        let m = NSMenu(); m.delegate = self

        let h1 = NSMenuItem(title: "打开 ChatGPT 时", action: nil, keyEquivalent: ""); h1.isEnabled = false
        m.addItem(h1)
        introItem = item("播放开屏动画", #selector(toggleIntro), m)
        loopItem = item("保留循环背景", #selector(toggleLoop), m)
        m.addItem(.separator())

        alphaRow = SliderRow(title: "背景不透明度", value: config.residualAlpha, max: 0.8)
        alphaRow.onChange = { [weak self] v in self?.update { $0.residualAlpha = v } }
        addView(alphaRow, m)
        introVolRow = SliderRow(title: "开屏音量", value: config.introVolume, max: 1)
        introVolRow.onChange = { [weak self] v in self?.update { $0.introVolume = v } }
        addView(introVolRow, m)
        m.addItem(.separator())

        let h2 = NSMenuItem(title: "现在，在 ChatGPT 窗口上", action: nil, keyEquivalent: ""); h2.isEnabled = false
        m.addItem(h2)
        item("播放一次开屏动画", #selector(previewIntro), m)
        item("开启循环背景", #selector(previewLoop), m)
        stopItem = item("关掉动画 / 背景", #selector(stopShow), m)
        m.addItem(.separator())
        item("设置窗口…", #selector(openSettings), m)
        item("打开设置文件…", #selector(openConfig), m)
        item("卸载 GPT 开机动画…", #selector(uninstall), m)
        statusItem.menu = m
        refreshMenu()
        logIconFrame()
    }
    func logIconFrame() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let si = self?.statusItem, si.isVisible else { return }
            let w = si.button?.window
            log("菜单栏图标诊断：isVisible=\(si.isVisible) 窗口=\(w.map { "\($0.frame)" } ?? "无") 可见=\(w?.occlusionState.contains(.visible) ?? false) 屏幕=\(w?.screen?.localizedName ?? "无")")
        }
    }

    @discardableResult
    func item(_ title: String, _ sel: Selector, _ m: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: ""); i.target = self; m.addItem(i); return i
    }
    func addView(_ v: NSView, _ m: NSMenu) { let i = NSMenuItem(); i.view = v; m.addItem(i) }

    func menuWillOpen(_ menu: NSMenu) { config = Config.load(); refreshMenu() }

    func refreshMenu() {
        settings?.refresh()
        introItem.state = config.playIntro ? .on : .off
        loopItem.state = config.loopBackground ? .on : .off
        stopItem.isEnabled = show != nil
        alphaRow.slider.doubleValue = config.residualAlpha; alphaRow.refreshLabel()
        introVolRow.slider.doubleValue = config.introVolume; introVolRow.refreshLabel()
    }

    func update(_ change: (inout Config) -> Void) {
        change(&config)
        show?.apply(config)
        configSaveTimer?.invalidate()
        let t = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in self?.flushConfigSave() }
        configSaveTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func flushConfigSave() {
        configSaveTimer?.invalidate()
        configSaveTimer = nil
        config.save()
    }

    func applicationWillTerminate(_ n: Notification) {
        flushConfigSave()
    }

    func setLoopVideo(_ path: String?) -> Bool {
        configSaveTimer?.invalidate()
        configSaveTimer = nil
        var updated = config
        updated.loopVideoPath = path
        guard updated.save() else { return false }
        config = updated
        show?.updateLoopVideo(config)
        refreshMenu()
        return true
    }

    @objc func toggleIntro() { update { $0.playIntro.toggle() }; refreshMenu(); log("开屏动画 → \(config.playIntro)") }
    @objc func toggleLoop() { update { $0.loopBackground.toggle() }; refreshMenu(); log("循环背景 → \(config.loopBackground)") }
    @objc func previewIntro() { show?.teardown(); _ = startOnCurrentWindow(withIntro: true, exitWhenDone: false) }
    @objc func previewLoop() { show?.teardown(); _ = startOnCurrentWindow(withIntro: false, exitWhenDone: false) }
    @objc func stopShow() { show?.finish(fast: true) }
    @objc func openConfig() { NSWorkspace.shared.open(Config.file) }

    /// 彻底卸载：删登录项、小程序、设置、日志，然后退出。ChatGPT.app 从来没被改过，不用还原。
    @objc func uninstall() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "卸载 GPT 开机动画？"
        a.informativeText = "会删除这个小程序、开机自启、设置和日志。ChatGPT 本身没有被改过，卸载后就是原装的样子。"
        a.addButton(withTitle: "卸载"); a.addButton(withTitle: "取消")
        a.buttons[0].hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        show?.teardown()
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let label = "io.github.celestewynne0506-pixel.gpt-boot-animation"
        try? fm.removeItem(at: home.appendingPathComponent("Library/LaunchAgents/\(label).plist"))
        try? SteamWorkshopKeychain().clear()
        try? fm.removeItem(at: Config.dir)
        try? fm.removeItem(at: logURL)
        try? fm.removeItem(at: home.appendingPathComponent("Library/Preferences/\(label).plist"))
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" { try? fm.removeItem(at: bundle) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["bootout", "gui/\(getuid())/\(label)"]
        try? p.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }
    }
    @objc func openSettings() {
        config = Config.load()
        if settings == nil { settings = SettingsWindow(app: self) }
        settings!.refresh()
        settings!.window?.center()
        NSApp.activate(ignoringOtherApps: true)
        settings!.showWindow(nil)
        settings!.window?.makeKeyAndOrderFront(nil)
    }
    /// 已经在后台运行时再次打开 App（启动台 / 聚焦搜索 / 双击）→ 弹出设置窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(); return false
    }

    @discardableResult
    func startOnCurrentWindow(withIntro: Bool, exitWhenDone: Bool) -> Bool {
        guard show == nil,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).first,
              let t = findTargetWindow(pid: app.processIdentifier) else { return false }
        start(pid: app.processIdentifier, target: t, withIntro: withIntro, exitWhenDone: exitWhenDone)
        return true
    }

    @objc func appLaunched(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == targetBundleID else { return }
        syncIcon()
        config = Config.load()
        log("检测到 ChatGPT 启动 pid=\(app.processIdentifier)，开屏=\(config.playIntro) 循环背景=\(config.loopBackground)")
        guard config.playIntro || config.loopBackground else { return }
        show?.teardown()
        let withIntro = config.playIntro
        _ = ensureCache(withIntro: withIntro)   // 趁等窗口的这几秒在后台拼
        // 等主窗口出现，最多 30 秒
        let pid = app.processIdentifier, deadline = Date().addingTimeInterval(30)
        waiting?.invalidate()
        scheduleWindowWait(app, pid: pid, withIntro: withIntro, deadline: deadline, delay: 0.1)
    }

    private func scheduleWindowWait(_ app: NSRunningApplication, pid: pid_t, withIntro: Bool, deadline: Date, delay: TimeInterval) {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            if let t = findTargetWindow(pid: pid) {
                self.waiting = nil
                self.start(pid: pid, target: t, withIntro: withIntro, exitWhenDone: false)
            } else if Date() > deadline || app.isTerminated {
                self.waiting = nil
                self.releaseIfIdle(); log("等不到 ChatGPT 主窗口，放弃这次")
            } else {
                self.scheduleWindowWait(app, pid: pid, withIntro: withIntro, deadline: deadline, delay: min(0.5, delay * 1.5))
            }
        }
        timer.tolerance = min(0.1, delay * 0.1)
        waiting = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc func appTerminated(_ n: Notification) {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == targetBundleID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.targetRunning else { return }
            self.waiting?.invalidate()
            self.show?.teardown()
            self.syncIcon(); self.releaseIfIdle()
        }
    }

    func start(pid: pid_t, target: TargetWindow, withIntro: Bool, exitWhenDone: Bool) {
        var s: Show!
        let t0 = Date()
        let timeline = ensureCache(withIntro: withIntro).get(withIntro: withIntro)
        s = Show(pid: pid, target: target, config: config, source: .bundled(timeline, withIntro: withIntro)) { [weak self] in
            if self?.show === s { self?.show = nil }
            self?.refreshMenu(); self?.syncIcon(); self?.releaseIfIdle()
            if exitWhenDone { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) } }
        }
        show = s
        if let i = CommandLine.arguments.firstIndex(of: "--test-skip"), i + 1 < CommandLine.arguments.count,
           let sec = Double(CommandLine.arguments[i + 1]) {   // 测试用：N 秒后模拟点「跳过」
            DispatchQueue.main.asyncAfter(deadline: .now() + sec) { [weak s] in s?.skipIntro() }
        }
        log("从点击到浮层出现 \(Int(Date().timeIntervalSince(t0) * 1000))ms")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
