import AppKit
import UniformTypeIdentifiers

@MainActor
final class CombinedSettingsWindow: NSWindowController {
    private static let inactiveOptions: [(behavior: InactiveLoopBehavior, title: String)] = [
        (.continuePlaying, "继续播放"),
        (.pauseKeepingFrame, "暂停留帧"),
        (.pauseAndHide, "暂停并隐藏浮层"),
    ]

    private weak var app: CombinedAnimationApp?
    private let scope = NSSegmentedControl(labels: ["Codex", "Antigravity", "两者"],
                                           trackingMode: .selectOne, target: nil, action: nil)
    private let loop = NSButton(checkboxWithTitle: "启动时保留循环背景", target: nil, action: nil)
    private let inactivePlayback = NSPopUpButton(frame: .zero, pullsDown: false)
    private let opacity = SliderRow(title: "背景不透明度", value: 0, max: 0.8)
    private let profile = NSStackView()
    private let codexBackground = NSTextField(labelWithString: "")
    private let antigravityBackground = NSTextField(labelWithString: "")
    private let clear = NSButton(title: "清除背景", target: nil, action: nil)
    private let choose = NSButton(title: "选择 MP4…", target: nil, action: nil)
    private let workshop = NSButton(title: "从 Steam 创意工坊导入…", target: nil, action: nil)
    private let downloaded = NSButton(title: "已下载壁纸…", target: nil, action: nil)
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private let content = NSStackView()
    private var checkingVideo = false
    private var importSheet: SteamWorkshopSheet?
    private var wallpaperSheet: DownloadedWallpaperSheet?

    private var targets: [AnimationTarget] {
        switch scope.selectedSegment {
        case 0: return [.codex]
        case 1: return [.antigravity]
        default: return AnimationTarget.allCases
        }
    }

    init(app: CombinedAnimationApp) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 505, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Codex 与 Antigravity 动画"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        bindActions()
        buildLayout()
        refresh()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func bindActions() {
        scope.selectedSegment = 0
        scope.setAccessibilityLabel("设置范围")
        inactivePlayback.addItems(withTitles: Self.inactiveOptions.map(\.title))
        inactivePlayback.setAccessibilityLabel("循环背景失焦时")
        let actions: [(NSControl, Selector)] = [
            (scope, #selector(scopeChanged)), (loop, #selector(loopChanged)),
            (inactivePlayback, #selector(inactivePlaybackChanged)),
            (choose, #selector(chooseMP4)), (workshop, #selector(importFromSteam)), (clear, #selector(clearBackground)),
            (downloaded, #selector(manageDownloadedWallpapers)),
        ]
        for (control, action) in actions {
            control.target = self
            control.action = action
        }
        opacity.onChange = { [weak self] value in self?.update { $0.residualAlpha = value } }
    }

    private func buildLayout() {
        configure(profile, orientation: .vertical, spacing: 10)
        profile.alignment = .leading
        let inactiveRow = NSStackView(views: [NSTextField(labelWithString: "循环背景失焦时"), inactivePlayback])
        configure(inactiveRow, orientation: .horizontal, spacing: 8)
        inactiveRow.alignment = .centerY
        for view in [loop, inactiveRow, opacity] { profile.addArrangedSubview(view) }
        opacity.widthAnchor.constraint(equalToConstant: 280).isActive = true
        opacity.heightAnchor.constraint(equalToConstant: 46).isActive = true
        for label in [codexBackground, antigravityBackground] {
            label.lineBreakMode = .byTruncatingMiddle
            label.widthAnchor.constraint(equalToConstant: 459).isActive = true
        }
        feedback.preferredMaxLayoutWidth = 459
        feedback.textColor = .secondaryLabelColor
        let sources = NSStackView(views: [choose, workshop, downloaded, clear])
        let preview = NSStackView(views: [
            NSButton(title: "开启循环背景", target: self, action: #selector(previewBackground)),
            NSButton(title: "关闭动画", target: self, action: #selector(stopPlayback)),
        ])
        configure(sources, orientation: .horizontal, spacing: 8)
        configure(preview, orientation: .horizontal, spacing: 8)
        configure(content, orientation: .vertical, spacing: 12)
        content.alignment = .leading
        content.edgeInsets = NSEdgeInsets(top: 20, left: 23, bottom: 20, right: 23)
        for view in [scope, profile, codexBackground, antigravityBackground, sources, preview, feedback] {
            content.addArrangedSubview(view)
        }
        content.setCustomSpacing(16, after: profile)
        content.setCustomSpacing(18, after: sources)
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           !version.isEmpty {
            let versionLabel = NSTextField(labelWithString: "版本 \(version)")
            versionLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            versionLabel.textColor = .secondaryLabelColor
            versionLabel.isSelectable = true
            content.addArrangedSubview(versionLabel)
        }
        window?.contentView = content
    }

    private func configure(_ stack: NSStackView, orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat) {
        stack.orientation = orientation
        stack.spacing = spacing
        stack.detachesHiddenViews = true
    }

    func refresh() {
        guard let app else { return }
        let selected = targets
        profile.isHidden = selected.count != 1
        if selected.count == 1 { refreshOptions(app.settings[selected[0]]) }
        displayBackground(.codex, label: codexBackground, settings: app.settings)
        displayBackground(.antigravity, label: antigravityBackground, settings: app.settings)
        scope.isEnabled = !checkingVideo
        choose.isEnabled = !checkingVideo
        workshop.isEnabled = !checkingVideo
        downloaded.isEnabled = !checkingVideo
        clear.isEnabled = !checkingVideo && selected.contains { app.settings[$0].loopVideoPath != nil }
        feedback.isHidden = feedback.stringValue.isEmpty
        content.layoutSubtreeIfNeeded()
        window?.setContentSize(NSSize(width: 505, height: content.fittingSize.height))
    }

    private func refreshOptions(_ config: Config) {
        loop.state = config.loopBackground ? .on : .off
        let inactiveIndex = Self.inactiveOptions.firstIndex { $0.behavior == config.inactiveLoopBehavior } ?? 0
        inactivePlayback.selectItem(at: inactiveIndex)
        opacity.slider.doubleValue = config.residualAlpha
        opacity.refreshLabel()
    }

    private func displayBackground(_ target: AnimationTarget, label: NSTextField, settings: CombinedSettings) {
        label.isHidden = !targets.contains(target)
        let config = settings[target]
        let source = config.availableLoopVideoURL?.lastPathComponent
            ?? (config.loopVideoPath == nil ? "未设置" : "视频无法读取，请重新选择")
        label.stringValue = "\(target.name) 循环背景：\(source)"
        label.toolTip = config.loopVideoPath
    }

    @objc private func scopeChanged() { showMessage("") }

    @objc private func loopChanged() { update { $0.loopBackground = loop.state == .on } }

    @objc private func inactivePlaybackChanged() {
        let index = inactivePlayback.indexOfSelectedItem
        guard Self.inactiveOptions.indices.contains(index) else { return }
        update { $0.inactiveLoopBehavior = Self.inactiveOptions[index].behavior }
    }

    private func update(_ change: (inout Config) -> Void) {
        guard let app, targets.count == 1 else { return }
        showMessage(app.update(targets[0], change: change) ? "" : "无法保存动画设置。")
    }

    @objc private func chooseMP4() {
        guard let window, window.attachedSheet == nil, !checkingVideo else { return }
        let selected = targets
        let picker = NSOpenPanel()
        picker.title = "选择循环背景视频"
        picker.allowedContentTypes = [.mpeg4Movie]
        picker.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = picker.url { self?.checkVideo(url, for: selected) }
        }
    }

    private func checkVideo(_ url: URL, for selected: [AnimationTarget]) {
        checkingVideo = true
        showMessage("正在检查 MP4…")
        Task { @MainActor [weak self] in
            let playable = await canPlayLoopVideo(url)
            guard let self else { return }
            self.checkingVideo = false
            if playable {
                _ = self.setBackground(url.path, for: selected)
            } else {
                self.showMessage("请选择可播放且不引用其他文件或网络资源的独立 MP4。")
            }
        }
    }

    @objc private func importFromSteam() {
        guard let app, let window, window.attachedSheet == nil, !checkingVideo else { return }
        let selected = targets
        let sheet = SteamWorkshopSheet(importer: SteamWorkshopImporter(appSupport: app.settingsDirectory)) { [weak self] url in
            self?.setBackground(url.path, for: selected) == true
        }
        guard let panel = sheet.window else { return }
        importSheet = sheet
        window.beginSheet(panel) { [weak self] _ in self?.importSheet = nil }
    }

    @objc private func manageDownloadedWallpapers() {
        guard let app, let window, window.attachedSheet == nil, !checkingVideo else { return }
        let sheet = DownloadedWallpaperSheet(app: app, scope: scope.selectedSegment)
        guard let panel = sheet.window else { return }
        wallpaperSheet = sheet
        window.beginSheet(panel) { [weak self] _ in
            self?.wallpaperSheet = nil
            self?.showMessage("")
        }
    }

    func closeSheets() {
        importSheet?.closeSheet()
        wallpaperSheet?.closeSheet()
    }

    @objc private func clearBackground() { _ = setBackground(nil, for: targets) }

    private func setBackground(_ path: String?, for selected: [AnimationTarget]) -> Bool {
        guard app?.setLoopVideo(path, for: selected) == true else {
            showMessage("无法保存循环背景设置。")
            return false
        }
        let names = selected.map(\.name).joined(separator: " 和 ")
        showMessage(path == nil ? "已清除 \(names) 的循环背景。" : "已设置 \(names) 的循环背景。")
        return true
    }

    @objc private func previewBackground() {
        guard let app else { return }
        let results = app.preview(targets)
        let withoutVideo = results.filter { $0.result == .missingVideo }.map { $0.target.name }
        let withoutWindow = results.filter { $0.result == .missingWindow }.map { $0.target.name }
        var messages: [String] = []
        if !withoutVideo.isEmpty { messages.append("请先为 \(withoutVideo.joined(separator: " 和 ")) 选择视频。") }
        if !withoutWindow.isEmpty { messages.append("请先打开 \(withoutWindow.joined(separator: " 和 ")) 的主窗口。") }
        showMessage(messages.joined(separator: "\n"))
    }

    @objc private func stopPlayback() {
        app?.stop(targets)
        showMessage("")
    }

    private func showMessage(_ message: String) {
        feedback.stringValue = message
        refresh()
    }
}
