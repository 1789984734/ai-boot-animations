import AppKit

let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/CodexAntigravityBootAnimation.log")

@MainActor
final class CombinedAnimationApp: NSObject, NSApplicationDelegate {
    private let file: CombinedSettingsFile
    private var settingsWindow: CombinedSettingsWindow?
    private var statusItem: NSStatusItem?
    private var lockFD: Int32 = -1
    private var showSettingsObserver: NSObjectProtocol?
    private var settingsSaveTimer: Timer?
    private let showSettingsNote = Notification.Name("io.github.wynneceles.codex-antigravity-boot-animation.show-settings")
    private(set) var settings: CombinedSettings
    private(set) var playbacks: [AnimationTarget: TargetPlayback] = [:]
    var settingsDirectory: URL { file.directory }
    var wallpaperLibrary: DownloadedWallpaperLibrary { DownloadedWallpaperLibrary(appSupport: settingsDirectory) }

    init(file: CombinedSettingsFile = CombinedSettingsFile()) {
        self.file = file
        settings = file.load()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try FileManager.default.createDirectory(at: settingsDirectory, withIntermediateDirectories: true)
        } catch {
            failToStart("无法打开动画设置目录。")
            return
        }
        guard acquireLock() else { return }
        if !FileManager.default.fileExists(atPath: file.url.path) {
            _ = persist(settings)
        }
        configurePlayback()
        installMenu()
        observeApplications()
        openSettings()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        flushSettingsSave()
        settingsWindow?.closeSheets()
        playbacks.values.forEach { $0.tearDown() }
        if let showSettingsObserver {
            DistributedNotificationCenter.default().removeObserver(showSettingsObserver)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if lockFD >= 0 { close(lockFD) }
    }

    func update(_ target: AnimationTarget, change: (inout Config) -> Void) -> Bool {
        var proposed = settings
        change(&proposed[target])
        settings = proposed
        playbacks[target]?.updateAppearance(settings[target])
        settingsSaveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushSettingsSave() }
        }
        settingsSaveTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    private func flushSettingsSave() {
        settingsSaveTimer?.invalidate()
        settingsSaveTimer = nil
        do {
            try file.save(settings)
        } catch {
            log("保存设置失败：\(error.localizedDescription)")
        }
    }

    func setLoopVideo(_ path: String?, for targets: [AnimationTarget]) -> Bool {
        var proposed = settings
        for target in targets { proposed[target].loopVideoPath = path }
        guard persist(proposed) else { return false }
        updateLoopVideos(for: targets)
        return true
    }

    func targetsUsingWallpaper(_ wallpaper: DownloadedWallpaper) -> [AnimationTarget] {
        AnimationTarget.allCases.filter { target in
            guard let path = settings[target].loopVideoPath else { return false }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path == wallpaper.url.path
        }
    }

    func applyDownloadedWallpaper(_ wallpaper: DownloadedWallpaper, to targets: [AnimationTarget]) throws {
        let url = try wallpaperLibrary.existingURL(for: wallpaper)
        let changed = targets.filter { settings[$0].loopVideoPath != url.path }
        if !changed.isEmpty && !setLoopVideo(url.path, for: changed) {
            throw DownloadedWallpaperError.settingsWriteFailed
        }
        for target in targets where settings[target].loopBackground {
            if let playback = playbacks[target], playback.show == nil { _ = playback.preview() }
        }
    }

    func removeDownloadedWallpaper(_ wallpaper: DownloadedWallpaper) throws {
        _ = try wallpaperLibrary.existingURL(for: wallpaper)
        let users = targetsUsingWallpaper(wallpaper)
        let previous = settings
        if !users.isEmpty {
            var proposed = settings
            for target in users { proposed[target].loopVideoPath = nil }
            guard persist(proposed) else { throw DownloadedWallpaperError.settingsWriteFailed }
        }
        do {
            try wallpaperLibrary.moveToTrash(wallpaper)
        } catch {
            if !users.isEmpty && !persist(previous) {
                updateLoopVideos(for: users)
                throw DownloadedWallpaperError.trashAndRestoreFailed
            }
            throw error
        }
        updateLoopVideos(for: users)
    }

    private func updateLoopVideos(for targets: [AnimationTarget]) {
        for target in targets { playbacks[target]?.updateVideo(settings[target]) }
    }

    func preview(_ targets: [AnimationTarget]) -> [(target: AnimationTarget, result: TargetPlayback.PreviewResult)] {
        targets.map { ($0, playbacks[$0]?.preview() ?? .missingWindow) }
    }

    func stop(_ targets: [AnimationTarget]) {
        for target in targets { playbacks[target]?.stop() }
    }

    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = CombinedSettingsWindow(app: self) }
        settingsWindow?.refresh()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    private func acquireLock() -> Bool {
        let fd = open(settingsDirectory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { failToStart("无法启动动画工具。"); return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            DistributedNotificationCenter.default().postNotificationName(showSettingsNote, object: nil,
                                                                          userInfo: nil, deliverImmediately: true)
            NSApp.terminate(nil)
            return false
        }
        lockFD = fd
        showSettingsObserver = DistributedNotificationCenter.default().addObserver(forName: showSettingsNote,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.openSettings() }
            }
        return true
    }

    private func configurePlayback() {
        for target in AnimationTarget.allCases {
            playbacks[target] = TargetPlayback(target: target) { [weak self] in
                self?.settings[target] ?? target.defaults
            }
        }
    }

    private func persist(_ proposed: CombinedSettings) -> Bool {
        do {
            settingsSaveTimer?.invalidate()
            settingsSaveTimer = nil
            try file.save(proposed)
            settings = proposed
            return true
        } catch {
            log("保存设置失败：\(error.localizedDescription)")
            return false
        }
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Codex 与 Antigravity 动画")
        let menu = NSMenu()
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出动画工具", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    private func observeApplications() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(applicationLaunched), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationTerminated), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    @objc private func applicationLaunched(_ notification: Notification) {
        guard let (application, playback) = target(of: notification) else { return }
        playback.applicationLaunched(application)
    }

    @objc private func applicationTerminated(_ notification: Notification) {
        guard let (application, playback) = target(of: notification) else { return }
        playback.applicationTerminated(application)
    }

    private func target(of notification: Notification) -> (NSRunningApplication, TargetPlayback)? {
        guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let target = AnimationTarget.allCases.first(where: { $0.bundleIdentifier == application.bundleIdentifier }),
              let playback = playbacks[target] else { return nil }
        return (application, playback)
    }

    private func failToStart(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
        NSApp.terminate(nil)
    }
}

@MainActor
private func runApplication() {
    let app = NSApplication.shared
    let delegate = CombinedAnimationApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

MainActor.assumeIsolated { runApplication() }
