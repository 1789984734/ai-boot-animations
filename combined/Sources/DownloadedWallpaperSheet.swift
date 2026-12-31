import AppKit
import AVKit

@MainActor
final class DownloadedWallpaperSheet: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private static let nameColumn = NSUserInterfaceItemIdentifier("name")

    private weak var app: CombinedAnimationApp?
    private let table = NSTableView()
    private let posterView = NSImageView()
    private let playerView = AVPlayerView()
    private let previewButton = NSButton(title: "播放预览", target: nil, action: nil)
    private let applyScope = NSPopUpButton(frame: .zero, pullsDown: false)
    private let applyButton = NSButton(title: "应用", target: nil, action: nil)
    private let trashButton = NSButton(title: "移到废纸篓", target: nil, action: nil)
    private let feedback = NSTextField(labelWithString: "")
    private var wallpapers: [DownloadedWallpaper] = []
    private var previewStatus: NSKeyValueObservation?
    private var validation: Task<Void, Never>?
    private lazy var stills = DownloadedWallpaperStills { [weak self] wallpaper, kind, image in
        self?.showStill(image, for: wallpaper, kind: kind)
    }

    private var selectedWallpaper: DownloadedWallpaper? {
        let row = table.selectedRow
        return wallpapers.indices.contains(row) ? wallpapers[row] : nil
    }

    private var selectedTargets: [AnimationTarget] {
        let targets = AnimationTarget.allCases
        let index = applyScope.indexOfSelectedItem
        return targets.indices.contains(index) ? [targets[index]] : targets
    }

    init(app: CombinedAnimationApp, scope: Int) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 950, height: 350),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.title = "已下载壁纸"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        bindActions(scope: scope)
        buildLayout()
        reloadWallpapers(preferred: selectedTargets.compactMap { app.settings[$0].availableLoopVideoURL }.first)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func bindActions(scope: Int) {
        for (button, action) in [(previewButton, #selector(playPreview)), (applyButton, #selector(applyWallpaper)),
                                 (trashButton, #selector(trashWallpaper))] {
            button.target = self
            button.action = action
        }
        applyScope.addItems(withTitles: AnimationTarget.allCases.map(\.name) + ["两者"])
        applyScope.selectItem(at: scope)
        applyScope.setAccessibilityLabel("应用到")
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false
        playerView.setAccessibilityLabel("壁纸视频预览")
    }

    private func buildLayout() {
        let previewArea = makePreviewArea()
        let preview = NSStackView(views: [previewArea, previewButton])
        preview.orientation = .vertical
        preview.alignment = .leading
        preview.spacing = 8
        previewArea.widthAnchor.constraint(equalToConstant: 350).isActive = true
        previewArea.heightAnchor.constraint(equalToConstant: 197).isActive = true

        let body = NSStackView(views: [makeVideoList(), preview])
        body.orientation = .horizontal
        body.alignment = .top
        body.spacing = 16
        let done = NSButton(title: "完成", target: self, action: #selector(closeSheet))
        done.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [trashButton, NSView(), NSTextField(labelWithString: "应用到"), applyScope, applyButton, done])
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 8

        feedback.textColor = .secondaryLabelColor
        feedback.lineBreakMode = .byTruncatingTail
        let content = NSStackView(views: [body, buttons, feedback])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        NSLayoutConstraint.activate([
            buttons.widthAnchor.constraint(equalTo: body.widthAnchor),
            feedback.widthAnchor.constraint(equalTo: body.widthAnchor),
        ])
        window?.contentView = content
        window?.setContentSize(content.fittingSize)
    }

    private func makePreviewArea() -> NSView {
        let area = NSView()
        area.wantsLayer = true
        area.layer?.backgroundColor = NSColor.black.cgColor
        posterView.imageScaling = .scaleProportionallyUpOrDown
        posterView.setAccessibilityLabel("壁纸静态预览")
        for view in [posterView, playerView] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            area.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: area.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: area.trailingAnchor),
                view.topAnchor.constraint(equalTo: area.topAnchor),
                view.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            ])
        }
        updatePreviewVisibility()
        return area
    }

    private func makeVideoList() -> NSScrollView {
        table.dataSource = self
        table.delegate = self
        table.autoresizingMask = [.width]
        table.rowHeight = 50
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("已下载壁纸列表")
        for (identifier, title, width) in [("name", "壁纸", 358.0), ("usage", "使用中", 100.0), ("size", "大小", 70.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.widthAnchor.constraint(equalToConstant: 544).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 250).isActive = true
        return scroll
    }

    func numberOfRows(in tableView: NSTableView) -> Int { wallpapers.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let wallpaper = wallpapers[row]
        let identifier = tableColumn?.identifier ?? Self.nameColumn
        let text: String
        switch identifier.rawValue {
        case "usage":
            let users = app?.targetsUsingWallpaper(wallpaper) ?? []
            text = users.count == 2 ? "两者" : users.first?.name ?? "—"
        case "size":
            text = ByteCountFormatter.string(fromByteCount: wallpaper.fileSize, countStyle: .file)
        default:
            let cell = tableView.makeView(withIdentifier: Self.nameColumn, owner: nil) as? DownloadedWallpaperNameCell
                ?? DownloadedWallpaperNameCell(identifier: Self.nameColumn)
            cell.display(wallpaper, image: stills.thumbnail(for: wallpaper))
            return cell
        }

        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
            ?? makeTextCell(identifier: identifier)
        cell.textField?.stringValue = text
        cell.textField?.toolTip = text
        return cell
    }

    private func makeTextCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func showThumbnail(_ image: NSImage, for wallpaper: DownloadedWallpaper) {
        guard let row = wallpapers.firstIndex(of: wallpaper) else { return }
        let column = table.column(withIdentifier: Self.nameColumn)
        let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) as? DownloadedWallpaperNameCell
        cell?.updateThumbnail(image, for: wallpaper)
    }

    private func showStill(_ image: NSImage, for wallpaper: DownloadedWallpaper, kind: DownloadedWallpaperStills.Kind) {
        if kind == .thumbnail { showThumbnail(image, for: wallpaper) }
        if selectedWallpaper == wallpaper, kind == .poster || posterView.image == nil {
            posterView.image = image
        }
    }

    private func updatePoster() {
        let wallpaper = selectedWallpaper
        posterView.image = stills.poster(for: wallpaper) ?? wallpaper.flatMap { stills.thumbnail(for: $0) }
    }

    private func updatePreviewVisibility() {
        let hasVideo = playerView.player != nil
        playerView.isHidden = !hasVideo
        posterView.isHidden = hasVideo
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        stopPreview()
        updatePoster()
        refreshControls()
    }

    func windowDidResignKey(_ notification: Notification) { playerView.player?.pause() }

    private func reloadWallpapers(preferred: URL? = nil) {
        let selection = (preferred ?? selectedWallpaper?.url)?.resolvingSymlinksInPath().standardizedFileURL
        stopPreview()
        do {
            wallpapers = try app?.wallpaperLibrary.list() ?? []
            if wallpapers.isEmpty {
                feedback.stringValue = "还没有下载壁纸。可从设置中的「从 Steam 创意工坊导入…」下载。"
            } else {
                let size = ByteCountFormatter.string(fromByteCount: wallpapers.reduce(0) { $0 + $1.fileSize }, countStyle: .file)
                feedback.stringValue = "\(wallpapers.count) 段 · \(size)"
            }
        } catch {
            wallpapers = []
            feedback.stringValue = "无法读取已下载壁纸。"
            log("读取已下载壁纸失败：\(error.localizedDescription)")
        }
        table.reloadData()
        if !wallpapers.isEmpty {
            let row = wallpapers.firstIndex { $0.url == selection } ?? 0
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        updatePoster()
        refreshControls()
    }

    private func refreshControls() {
        let ready = selectedWallpaper != nil && validation == nil
        table.isEnabled = validation == nil
        previewButton.isEnabled = ready
        applyScope.isEnabled = ready
        applyButton.isEnabled = ready
        trashButton.isEnabled = ready
    }

    @objc private func playPreview() {
        guard let wallpaper = selectedWallpaper, let app, validation == nil else { return }
        do {
            let url = try app.wallpaperLibrary.existingURL(for: wallpaper)
            stopPreview()
            guard let video = LocalMP4(url) else {
                feedback.stringValue = "未通过本地 MP4 安全检查，无法预览。"
                return
            }
            let item = AVPlayerItem(asset: video.asset)
            let scale = playerView.window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            item.preferredMaximumResolution = CGSize(width: max(64, playerView.bounds.width * scale),
                                                     height: max(64, playerView.bounds.height * scale))
            for track in item.tracks where track.assetTrack?.mediaType == .audio { track.isEnabled = false }
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            playerView.player = player
            updatePreviewVisibility()
            previewStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.playerView.player?.currentItem === item else { return }
                    self.stopPreview()
                    self.feedback.stringValue = "无法预览这段壁纸。"
                }
            }
            player.play()
        } catch {
            reloadWallpapers()
            feedback.stringValue = error.localizedDescription
        }
    }

    private func stopPreview() {
        previewStatus = nil
        playerView.player?.pause()
        playerView.player = nil
        updatePreviewVisibility()
    }

    @objc private func applyWallpaper() {
        guard let wallpaper = selectedWallpaper, let app, validation == nil else { return }
        let targets = selectedTargets
        feedback.stringValue = "正在检查视频…"
        validation = Task { @MainActor [weak self, weak app] in
            let playable = await canPlayLoopVideo(wallpaper.url)
            guard let self, let app, !Task.isCancelled else { return }
            self.validation = nil
            defer { self.refreshControls() }
            guard playable else {
                self.reloadWallpapers()
                self.feedback.stringValue = "这段壁纸无法播放。"
                return
            }
            do {
                try app.applyDownloadedWallpaper(wallpaper, to: targets)
                let usageColumn = self.table.column(withIdentifier: NSUserInterfaceItemIdentifier("usage"))
                self.table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<self.wallpapers.count),
                                      columnIndexes: IndexSet(integer: usageColumn))
                self.feedback.stringValue = "已应用到 \(targets.map(\.name).joined(separator: " 和 "))。"
            } catch {
                self.reloadWallpapers()
                self.feedback.stringValue = error.localizedDescription
            }
        }
        refreshControls()
    }

    @objc private func trashWallpaper() {
        guard let wallpaper = selectedWallpaper, let app, let window, validation == nil else { return }
        let users = app.targetsUsingWallpaper(wallpaper)
        guard !users.isEmpty else { moveToTrash(wallpaper); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "将这段壁纸移到废纸篓？"
        alert.informativeText = "\(users.map(\.name).joined(separator: " 和 ")) 正在使用这段壁纸。移除后会清除对应的循环背景。"
        alert.addButton(withTitle: "移到废纸篓").keyEquivalent = ""
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.moveToTrash(wallpaper) }
        }
    }

    private func moveToTrash(_ wallpaper: DownloadedWallpaper) {
        guard let app else { return }
        stopPreview()
        do {
            try app.removeDownloadedWallpaper(wallpaper)
            reloadWallpapers()
            feedback.stringValue = "已移到废纸篓。"
        } catch {
            reloadWallpapers()
            feedback.stringValue = error.localizedDescription
        }
    }

    @objc func closeSheet() {
        validation?.cancel()
        validation = nil
        stills.close()
        stopPreview()
        if let window { window.sheetParent?.endSheet(window) }
    }
}

@MainActor
private final class DownloadedWallpaperNameCell: NSTableCellView {
    private static let placeholder = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
    private let thumbnail = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private var wallpaper: DownloadedWallpaper?

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        imageView = thumbnail
        textField = title
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        thumbnail.contentTintColor = .tertiaryLabelColor
        thumbnail.setAccessibilityElement(false)
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.masksToBounds = true
        title.translatesAutoresizingMaskIntoConstraints = false
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(thumbnail)
        addSubview(title)
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: 72),
            thumbnail.heightAnchor.constraint(equalToConstant: 40),
            title.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(_ wallpaper: DownloadedWallpaper, image: NSImage?) {
        self.wallpaper = wallpaper
        title.stringValue = wallpaper.name
        title.toolTip = wallpaper.name
        thumbnail.imageScaling = image == nil ? .scaleNone : .scaleProportionallyUpOrDown
        thumbnail.image = image ?? Self.placeholder
    }

    func updateThumbnail(_ image: NSImage, for wallpaper: DownloadedWallpaper) {
        guard self.wallpaper == wallpaper else { return }
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.image = image
    }
}
