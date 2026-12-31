// macOS 动画设置与播放
// Copyright (C) 2026 wynneceles
// 本程序以 GNU GPL v3 发布，见仓库根目录 LICENSE。

import AppKit
import AVFoundation
import CoreImage

enum InactiveLoopBehavior: String, Codable {
    case continuePlaying
    case pauseKeepingFrame
    case pauseAndHide
}

struct Config: Codable {
    /// 目标应用启动时播放开屏动画
    var playIntro = true
    /// 开屏后（或不放开屏时直接）保留半透明的循环背景
    var loopBackground = true
    var inactiveLoopBehavior: InactiveLoopBehavior = .continuePlaying
    var loopVideoPath: String?
    /// 成片里进入循环帧的时间点（秒）：甩牌落定（第 335 帧 11.17s）后，第 342 帧 ≈ 11.4s 开始透出
    var fadeStartSeconds = 11.4
    /// 从不透明淡到半透明用多久
    var fadeDurationSeconds = 1.2
    /// 循环背景的不透明度（0 = 看不见，1 = 完全挡住）
    var residualAlpha = 0.25
    /// 开屏动画音量 0~1
    var introVolume = 1.0
    /// 开屏字幕（时间是成片里的秒数）
    var showSubtitles = true
    /// 字幕入场、出场各渐变多久
    var subtitleFadeSeconds = 0.5
    /// 字幕大小：第一句大约占窗口宽度的比例（0.6 = 60%）
    var subtitleWidthRatio = 0.6
    var subtitles: [Subtitle] = [
        Subtitle(text: "Every answer... is already in my hand.", start: 3.2, end: 7.2),
        Subtitle(text: "All I lack... is your question.", start: 8.65, end: 11.6),
    ]

    init() {}
    static let defaultsKey = CodingUserInfoKey(rawValue: "animationConfigDefaults")!

    // 老版本的设置文件缺字段时，用对应应用的默认值补上。
    init(from decoder: Decoder) throws {
        let customDefaults = decoder.userInfo[Self.defaultsKey] as? Config
        try self.init(from: decoder, defaults: customDefaults ?? Config(),
                      updateCodexSubtitles: customDefaults == nil)
    }

    init(from d: Decoder, defaults def: Config, updateCodexSubtitles: Bool) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? fallback
        }
        let legacy = try? d.container(keyedBy: Legacy.self)
        let legacyEnabled = try? legacy?.decodeIfPresent(Bool.self, forKey: .enabled)
        let legacyPause = try? legacy?.decodeIfPresent(Bool.self, forKey: .pauseWhenInactive)
        playIntro = get(.playIntro, legacyEnabled ?? def.playIntro)
        loopBackground = get(.loopBackground, def.loopBackground)
        let fallbackBehavior: InactiveLoopBehavior = legacyPause.map { $0 ? .pauseKeepingFrame : .continuePlaying }
            ?? def.inactiveLoopBehavior
        inactiveLoopBehavior = get(.inactiveLoopBehavior, fallbackBehavior)
        loopVideoPath = try? c.decodeIfPresent(String.self, forKey: .loopVideoPath)
        fadeStartSeconds = get(.fadeStartSeconds, def.fadeStartSeconds)
        fadeDurationSeconds = get(.fadeDurationSeconds, def.fadeDurationSeconds)
        residualAlpha = get(.residualAlpha, def.residualAlpha)
        introVolume = get(.introVolume, def.introVolume)
        showSubtitles = get(.showSubtitles, def.showSubtitles)
        subtitleFadeSeconds = get(.subtitleFadeSeconds, def.subtitleFadeSeconds)
        subtitleWidthRatio = get(.subtitleWidthRatio, def.subtitleWidthRatio)
        subtitles = get(.subtitles, def.subtitles)
        // 1.0.0 的第二句是 "Now tell me yours."（8.9–11.3s），1.1.0 换了台词和配音；没被用户改过的就跟着换
        if updateCodexSubtitles, let i = subtitles.firstIndex(where: { $0.text == "Now tell me yours." && $0.start == 8.9 && $0.end == 11.3 }) {
            subtitles[i] = def.subtitles[1]
        }
    }
    private enum Legacy: String, CodingKey { case enabled, pauseWhenInactive }

    var availableLoopVideoURL: URL? {
        guard let path = loopVideoPath, path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        let files = FileManager.default
        guard url.pathExtension.lowercased() == "mp4",
              files.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
              files.isReadableFile(atPath: path) else { return nil }
        return url
    }
}

struct Subtitle: Codable { var text: String; var start: Double; var end: Double }

// MARK: - 日志

private enum PlaybackLogWriter {
    static let queue = DispatchQueue(label: "animation.playback.log", qos: .utility)
    static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()
}

func log(_ msg: String) {
    PlaybackLogWriter.queue.async {
        let line = "\(PlaybackLogWriter.formatter.string(from: Date())) \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fd = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.write(fd, base + written, data.count - written)
                if n < 0 { if errno == EINTR { continue }; break }
                if n == 0 { break }
                written += n
            }
        }
    }
}

// MARK: - 窗口跟踪（读取窗口位置、PID 和层级）

struct TargetWindow {
    struct Dialog: Equatable {
        let number: Int
        let anchor: Int
    }

    let number: Int
    let cocoaFrame: NSRect
    let covered: Bool
    let fullyCovered: Bool
    let overlayOccluded: Bool
    let overlayAboveTarget: Bool
    let overlayNeedsOrdering: Bool
    let overlayFrame: NSRect?
    let dialog: Dialog?
}

private struct OnScreenWindow {
    let number: Int
    let owner: pid_t
    let layer: Int
    let bounds: CGRect
    let alpha: Double

    init?(_ info: [String: Any]) {
        guard let number = info[kCGWindowNumber as String] as? Int,
              let owner = info[kCGWindowOwnerPID as String] as? pid_t,
              let layer = info[kCGWindowLayer as String] as? Int, layer >= 0,
              let dimensions = info[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
        guard alpha > 0 else { return nil }
        self.number = number
        self.owner = owner
        self.layer = layer
        self.alpha = alpha
        bounds = CGRect(x: dimensions["X"] ?? 0, y: dimensions["Y"] ?? 0,
                        width: dimensions["Width"] ?? 0, height: dimensions["Height"] ?? 0)
    }

    var area: CGFloat { bounds.width * bounds.height }
    var canBeMainWindow: Bool { layer == 0 && bounds.width >= 300 && bounds.height >= 200 }

    func overlapsAsDialog(_ target: OnScreenWindow) -> Bool {
        let intersection = bounds.intersection(target.bounds)
        return alpha >= 0.98 && bounds.width >= 80 && bounds.height >= 40
            && intersection.width >= 20 && intersection.height >= 20
    }

    func resemblesDialog(on target: OnScreenWindow) -> Bool {
        let alignedWithTop = abs(bounds.midX - target.bounds.midX) <= 4
            && bounds.minY >= target.bounds.minY - 2 && bounds.minY <= target.bounds.minY + 80
        let smallerPanel = bounds.width <= target.bounds.width && bounds.height <= target.bounds.height
            && area <= target.area * 0.7
        return alignedWithTop || smallerPanel
    }
}

private func mainWindow(in windows: [OnScreenWindow], pid: pid_t, preferred: Int?) -> OnScreenWindow? {
    let candidates = windows.lazy.filter { $0.owner == pid && $0.canBeMainWindow }
    guard let main = candidates.first(where: { $0.number == preferred })
        ?? candidates.max(by: { $0.area < $1.area }) else { return nil }
    // 同一进程的另一扇主窗口可以接管浮层，贴在顶部的 sheet 和较小的面板不参与切换。
    return candidates.prefix(while: { $0.number != main.number }).first {
        $0.overlapsAsDialog(main) && !$0.resemblesDialog(on: main)
    } ?? main
}

func findTargetWindow(pid: pid_t, preferred: Int? = nil, overlayNumber: Int? = nil) -> TargetWindow? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                               kCGNullWindowID) as? [[String: Any]],
          let primary = NSScreen.screens.first else { return nil }
    let windows = list.compactMap(OnScreenWindow.init)
    // 两路背景都可能出现在窗口列表里。设置和导入面板仍参与遮挡判断。
    let playbackWindows = Set(NSApp.windows.lazy.filter { $0 is OverlayWindow }.map(\.windowNumber))
    guard let target = mainWindow(in: windows.filter { !playbackWindows.contains($0.number) },
                                  pid: pid, preferred: preferred) else { return nil }

    var overlayAboveTarget = false
    var coverBelowOverlay = false
    var lowestCover: Int?
    var lowestDialog: Int?
    var fullyCovered = false
    for window in windows.prefix(while: { $0.number != target.number }) {
        if window.number == overlayNumber {
            overlayAboveTarget = true
            continue
        }
        guard window.layer == 0, !playbackWindows.contains(window.number),
              window.bounds.intersects(target.bounds) else { continue }
        if window.owner == pid {
            guard window.overlapsAsDialog(target) else { continue }
            lowestDialog = window.number
        }
        lowestCover = window.number
        coverBelowOverlay = coverBelowOverlay || overlayAboveTarget
        fullyCovered = fullyCovered || (window.alpha >= 1 && window.bounds.contains(target.bounds))
    }
    // 部分系统版本 NSWindow.occlusionState 恒不含 .visible（实测恒为 8192），改用同一份快照判断浮层是否被不透明窗口盖住。
    var overlayOccluded = false
    if let overlayIndex = windows.firstIndex(where: { $0.number == overlayNumber }) {
        let overlayBounds = windows[overlayIndex].bounds
        for window in windows.prefix(overlayIndex) {
            if window.layer == 0, !playbackWindows.contains(window.number),
               window.alpha >= 0.98, window.bounds.contains(overlayBounds) {
                overlayOccluded = true
                break
            }
        }
    }
    let dialog = lowestDialog.flatMap { number in lowestCover.map { TargetWindow.Dialog(number: number, anchor: $0) } }
    func cocoaFrame(_ bounds: CGRect) -> NSRect {
        NSRect(x: bounds.minX, y: primary.frame.height - bounds.maxY, width: bounds.width, height: bounds.height)
    }
    // 目标与浮层必须在同一份快照里比较，切桌面时分别取样会看到不同帧。
    let overlayFrame = windows.first { $0.number == overlayNumber }.map { cocoaFrame($0.bounds) }
    return TargetWindow(number: target.number, cocoaFrame: cocoaFrame(target.bounds), covered: lowestCover != nil,
                        fullyCovered: fullyCovered, overlayOccluded: overlayOccluded, overlayAboveTarget: overlayAboveTarget,
                        overlayNeedsOrdering: !overlayAboveTarget || coverBelowOverlay,
                        overlayFrame: overlayFrame, dialog: dialog)
}

// MARK: - 把成片 + 循环拼成一整条（约 8 小时），播放器全程只放一个文件，接缝不会卡；放到头再跳回循环开头

func canPlayLoopVideo(_ url: URL) async -> Bool {
    guard let asset = LocalMP4(url)?.asset else { return false }
    do {
        let (playable, duration) = try await asset.load(.isPlayable, .duration)
        guard playable, duration.seconds.isFinite, duration.seconds > 0 else { return false }
        return try await !asset.loadTracks(withMediaType: .video).isEmpty
    } catch {
        return false
    }
}

struct Timeline { let asset: AVAsset; let loopStart: CMTime }

func buildTimeline(intro: URL?, loop: URL, repeats: Int = 5000) -> Timeline {   // 5000 段 ≈ 8 小时
    let comp = AVMutableComposition()
    let vT = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
    let aT = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
    var cursor = CMTime.zero

    func append(_ url: URL) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let sv = asset.tracks(withMediaType: .video).first else { return }
        let vDur = sv.timeRange.duration
        try? vT.insertTimeRange(CMTimeRange(start: sv.timeRange.start, duration: vDur), of: sv, at: cursor)
        if vT.preferredTransform != sv.preferredTransform { vT.preferredTransform = sv.preferredTransform }
        if let sa = asset.tracks(withMediaType: .audio).first {
            let aDur = CMTimeMinimum(sa.timeRange.duration, vDur)
            try? aT.insertTimeRange(CMTimeRange(start: sa.timeRange.start, duration: aDur), of: sa, at: cursor)
        }
        cursor = cursor + vDur
    }

    if let intro { append(intro) }
    let loopStart = cursor
    for _ in 0..<repeats { append(loop) }
    return Timeline(asset: comp.copy() as! AVComposition, loopStart: loopStart)
}

/// 8 小时的时间线拼起来要好几秒，所以目标应用一启动就在后台拼（应用没开时不拼、不占内存，关掉后就释放）。
/// 先拼一条短的（300 段，不到 1 秒）应急，再拼长的；放到头照样跳回循环开头继续。
final class TimelineCache {
    let introURL: URL, loopURL: URL, repeats: Int
    private var ready: [Bool: Timeline] = [:]
    private var short: [Bool: Timeline] = [:]
    init(introURL: URL, loopURL: URL, repeats: Int, variants: [Bool]) {
        self.introURL = introURL; self.loopURL = loopURL; self.repeats = repeats
        for withIntro in variants {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let s = buildTimeline(intro: withIntro ? introURL : nil, loop: loopURL, repeats: min(repeats, 300))
                DispatchQueue.main.async { self?.short[withIntro] = s }
                guard self != nil else { return }
                let t0 = Date()
                let t = buildTimeline(intro: withIntro ? introURL : nil, loop: loopURL, repeats: repeats)
                DispatchQueue.main.async {
                    guard let self else { return }   // 中途已经释放（应用关了）就丢掉
                    self.ready[withIntro] = t; self.short[withIntro] = nil
                    log("后台时间线准备好（\(withIntro ? "开屏+循环" : "只循环")，\(repeats) 段，\(Int(Date().timeIntervalSince(t0) * 1000))ms）")
                }
            }
        }
    }
    var isReady: Bool { !ready.isEmpty }
    func get(withIntro: Bool) -> Timeline {
        if let t = ready[withIntro] { return t }
        if let t = short[withIntro] { log("长时间线还没好，先用短的"); return t }
        log("后台时间线还没好，现场拼短的顶上")
        return buildTimeline(intro: withIntro ? introURL : nil, loop: loopURL, repeats: min(repeats, 300))
    }
}

// MARK: - 视图

final class PlayerView: NSView {
    var playerLayer = AVPlayerLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer!.backgroundColor = NSColor.black.cgColor
        layer!.cornerRadius = 17          // 跟 ChatGPT 窗口圆角对齐（macOS 26 上实测约 17pt）
        layer!.masksToBounds = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.frame = bounds
        playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer!.addSublayer(playerLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class SkipButtonView: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "跳过 ›")
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer!.cornerRadius = frame.height / 2
        layer!.backgroundColor = NSColor(white: 0, alpha: 0.45).cgColor
        layer!.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        layer!.borderWidth = 1
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: (frame.height - 17) / 2, width: frame.width, height: 17)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// 英文花体字幕：Bodoni 72 Book Italic（macOS 自带），白字 + 细黑描边 + 柔和阴影，背景再亮也看得清
final class SubtitleView: NSView {
    /// 两层叠起来：底层只画黑色描边 + 柔和阴影，上层是纯白字。黑边只露在字外圈一点点，白字不会被吃成灰色
    let outline = NSTextField(labelWithString: "")
    let fill = NSTextField(labelWithString: "")
    /// 外部统一用它控制渐显渐隐
    let label = NSView()
    var widthRatio = 0.6
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        label.wantsLayer = true
        label.alphaValue = 0
        for f in [outline, fill] { f.alignment = .center; label.addSubview(f) }
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setText(_ text: String) {
        // 字号按窗口宽度算，比例在设置文件 subtitleWidthRatio 里改；窗口特别扁时再按高度限一下
        // 实测 Bodoni 72 斜体下，第一句宽度 ≈ 字号 × 15.5，所以 字号 = 窗口宽 × 比例 ÷ 15.5
        let size = max(18, min(bounds.width * widthRatio / 15.5, bounds.height * 0.09))
        let font = NSFont(name: "BodoniSvtyTwoITCTT-BookIta", size: size)
            ?? NSFontManager.shared.convert(NSFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size), toHaveTrait: .italicFontMask)
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.75)
        shadow.shadowBlurRadius = size * 0.25
        shadow.shadowOffset = .zero
        outline.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: para, .foregroundColor: NSColor.clear,
            .strokeColor: NSColor(white: 0, alpha: 0.9), .strokeWidth: 5.0,   // 正数 = 只描边
            .shadow: shadow,
        ])
        fill.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: para, .foregroundColor: NSColor.white,
        ])
        layoutLabel()
    }
    func layoutLabel() {
        fill.sizeToFit()
        let w = min(fill.frame.width + 24, bounds.width - 40), h = fill.frame.height + 12
        label.frame = NSRect(x: (bounds.width - w) / 2, y: bounds.height * 0.15 - h / 2, width: w, height: h)   // 字的中线在离底边 15% 处
        outline.frame = label.bounds; fill.frame = label.bounds
    }
    override func layout() { super.layout(); layoutLabel() }
}

private final class OverlayWindow: NSWindow {}

func makeBorderlessWindow(_ frame: NSRect) -> NSWindow {
    let w = OverlayWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.hasShadow = false
    w.isReleasedWhenClosed = false
    w.level = .normal
    // 让 AppKit 在调度中心暂时隐藏浮层，避免它和目标窗口被分开排列。
    // 只待在目标窗口所在的桌面：切桌面时不会被带到别的桌面闪一下；每次重新显示时搬到当前桌面
    w.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenAuxiliary, .ignoresCycle]
    return w
}

// MARK: - 一次播放

final class Show {
    enum Phase { case intro, revealed, ending, done }
    enum Source {
        case bundled(Timeline, withIntro: Bool)
        case loop(LocalMP4)
    }

    private struct DialogOrdering {
        let target: Int
        let dialog: TargetWindow.Dialog
        var attempts = 0
        var lastAttempt: TimeInterval?
    }

    private enum SpaceState { case stable, sliding, away }

    private static let idleTrackingInterval: TimeInterval = 0.1
    private static let coveredTrackingInterval: TimeInterval = 0.5
    private static let dragReleaseGrace: TimeInterval = 0.06
    private static let spaceSnapshotGrace: TimeInterval = 1

    let pid: pid_t
    var config: Config
    let onDone: () -> Void
    var phase = Phase.intro

    let overlay: NSWindow
    let skipWin: NSWindow
    let subWin: NSWindow
    let subView: SubtitleView
    let playerView: PlayerView
    var player = AVPlayer()
    private var bundledItem: AVPlayerItem?
    private let loopStart: CMTime
    let videoOut = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    var subObserver: Any?
    var currentSub = -1
    var tick: Timer?
    var rampTimer: Timer?
    var timeObserver: Any?
    var volObserver: Any?
    var readyObs: NSKeyValueObservation?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var mouseMonitor: Any?
    private var dragTrackingUntil: TimeInterval = 0
    private var dialogOrdering: DialogOrdering?
    private var spaceState = SpaceState.stable
    private var overlayMissingSince: TimeInterval?
    private var lastCovered = false
    var inLoopAudio = false
    private var pausedForFocus = false
    private var playbackPaused = true
    private var occludedSince: TimeInterval?
    private var targetOccluded = false
    var endObserver: NSObjectProtocol?
    var loopFailureObserver: NSObjectProtocol?
    var loopStatusObserver: NSKeyValueObservation?
    // 换循环壁纸时先把新播放器叠在旧画面上，首帧出来后再交接。
    private var playingLoopURL: URL?
    private var loopLooper: AVPlayerLooper?
    private var swapLooper: AVPlayerLooper?
    private var swapPlayer: AVPlayer?
    private var swapLayer: AVPlayerLayer?
    private var swapURL: URL?
    private var swapReadyObserver: NSKeyValueObservation?
    private var swapStatusObserver: NSKeyValueObservation?
    private var swapToken = 0
    private var swapFading = false
    private var swapStale = false
    private var lastTarget: Int
    var lastFrame = NSRect.zero
    var sysAnim = false          // 窗口在做系统动画（最小化、还原、缩放、分屏）时浮层先藏起来
    var stableSince = Date()

    init(pid: pid_t, target: TargetWindow, config: Config, source: Source,
         targetName: String = "ChatGPT", onDone: @escaping () -> Void) {
        self.pid = pid; self.config = config; self.onDone = onDone
        lastTarget = target.number
        let withIntro: Bool
        let initialLoopVideo: LocalMP4?
        switch source {
        case let .bundled(timeline, playIntro):
            withIntro = playIntro
            initialLoopVideo = nil
            bundledItem = AVPlayerItem(asset: timeline.asset)
            loopStart = timeline.loopStart
        case let .loop(video):
            withIntro = false
            initialLoopVideo = video
            bundledItem = nil
            loopStart = .zero
        }
        if withIntro { bundledItem?.add(videoOut) }   // 点「跳过」时截当前帧做淡出

        overlay = makeBorderlessWindow(target.cocoaFrame)
        playerView = PlayerView(frame: NSRect(origin: .zero, size: target.cocoaFrame.size))
        playerView.autoresizingMask = [.width, .height]
        overlay.contentView = playerView

        skipWin = makeBorderlessWindow(NSRect(x: 0, y: 0, width: 72, height: 28))
        let btn = SkipButtonView(frame: NSRect(x: 0, y: 0, width: 72, height: 28))
        skipWin.contentView = btn

        subWin = makeBorderlessWindow(target.cocoaFrame)
        subWin.ignoresMouseEvents = true
        subView = SubtitleView(frame: NSRect(origin: .zero, size: target.cocoaFrame.size))
        subView.autoresizingMask = [.width, .height]
        subWin.contentView = subView
        btn.onClick = { [weak self] in self?.skipIntro() }

        playerView.playerLayer.player = player
        observeReady(for: playerView.playerLayer)
        player.replaceCurrentItem(with: bundledItem)
        player.actionAtItemEnd = .none

        // 内置时间线放到头（约 8 小时）后跳回循环段开头；自定义循环由 AVPlayerLooper 接管，不会走到这里
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            guard let self, let playing = note.object as? AVPlayerItem,
                  playing === self.bundledItem, playing === self.player.currentItem,
                  self.phase == .intro || self.phase == .revealed else { return }
            log("时间线放到头，跳回循环开头继续")
            self.player.seek(to: self.loopStart, toleranceBefore: .zero, toleranceAfter: .zero)
            self.refreshTracking(startPlayback: true)
        }
        loopFailureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            if let failed = note.object as? AVPlayerItem { self?.fallBackFromLoopVideo(failed) }
        }

        if withIntro {
            overlay.ignoresMouseEvents = false   // 开屏阶段拦住点击
            player.volume = Float(config.introVolume)
            let fadeAt = CMTimeMinimum(CMTime(seconds: config.fadeStartSeconds, preferredTimescale: 600), loopStart)
            timeObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: fadeAt)], queue: .main) { [weak self] in
                self?.reveal()
            }
            if config.showSubtitles && !config.subtitles.isEmpty {
                subObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                    self?.updateSubtitle(at: t.seconds)
                }
            }
            // 开屏音轨放完（成片结束、进入循环文件）时，音量换成循环背景音量
            volObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: loopStart)], queue: .main) { [weak self] in
                guard let self, !self.inLoopAudio else { return }
                self.reveal()
                guard self.phase == .revealed else { return }
                self.inLoopAudio = true
                if !self.playConfiguredLoopVideo() {
                    self.rampVolume(to: 0, over: 1.5)
                    self.refreshTracking()
                }
            }
        } else {
            phase = .revealed
            inLoopAudio = true
            overlay.ignoresMouseEvents = true
            playerView.layer?.backgroundColor = NSColor.clear.cgColor
            overlay.alphaValue = 0
            player.volume = 0
        }

        place(target)
        if withIntro {
            overlay.addChildWindow(subWin, ordered: .above)    // 字幕单独一层，不跟着背景变半透明
            overlay.addChildWindow(skipWin, ordered: .above)   // 「跳过」只用来跳过开屏；循环背景在菜单栏关
        }
        if !withIntro, let video = initialLoopVideo ?? config.availableLoopVideoURL.flatMap(LocalMP4.init) {
            playLoopVideo(video)
        } else {
            refreshTracking(startPlayback: true)
        }
        log(withIntro ? "开始播放开屏动画，\(targetName) 窗口 \(target.number) \(target.cocoaFrame)"
                      : "直接开启循环背景，\(targetName) 窗口 \(target.number)")
        if !withIntro {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = config.fadeDurationSeconds
                overlay.animator().alphaValue = config.residualAlpha
            }
        }

        observeTrackingEvents()
    }

    private var lastOtherActivation = Date.distantPast

    private func observeTrackingEvents() {
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, self.phase != .done else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if event.type == .leftMouseDown {
                guard self.overlay.isVisible, self.overlay.isOnActiveSpace,
                      self.lastFrame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) else { return }
                self.refreshTracking()
            } else {
                guard now <= self.dragTrackingUntil else { return }
                self.dragTrackingUntil = now + Self.dragReleaseGrace
                self.refreshTracking()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // 激活通知可能早于窗口列表更新，短暂保持普通层级，按最新快照排序。
            if let app, app.processIdentifier != self.pid {
                self.lastOtherActivation = Date()
            }
            self.refreshTracking()
        })
        workspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshTracking()
        })
    }

    private func refreshTracking(startPlayback: Bool = false) {
        guard phase != .done, phase != .ending || overlay.isVisible else { return }
        let interval = follow(startPlayback: startPlayback)
        guard phase != .done else { return }
        if let tick, tick.isValid, tick.timeInterval == interval { return }
        tick?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.refreshTracking()
        }
        timer.tolerance = interval >= Self.idleTrackingInterval ? interval / 10 : 0
        tick = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func place(_ t: TargetWindow) {
        if t.cocoaFrame != lastFrame {
            overlay.setFrame(t.cocoaFrame, display: true)
            subWin.setFrame(t.cocoaFrame, display: false)
            let f = t.cocoaFrame
            skipWin.setFrameOrigin(NSPoint(x: f.maxX - 72 - 18, y: f.maxY - 28 - 44))
            lastFrame = f
            updatePreferredResolution()
        }
    }

    private func preferredLoopResolution() -> CGSize {
        let scale = overlay.screen?.backingScaleFactor ?? NSScreen.screens.first?.backingScaleFactor ?? 2
        let size = overlay.frame.size
        return CGSize(width: max(64, size.width * scale), height: max(64, size.height * scale))
    }

    private func updatePreferredResolution() {
        let maxSize = preferredLoopResolution()
        if playingLoopURL != nil { player.currentItem?.preferredMaximumResolution = maxSize }
        swapPlayer?.currentItem?.preferredMaximumResolution = maxSize
    }

    /// 跟随目标窗口并返回下一次检查的间隔。
    private func follow(startPlayback: Bool) -> TimeInterval {
        guard let t = findTargetWindow(pid: pid, preferred: lastTarget, overlayNumber: overlay.windowNumber) else {
            targetOccluded = false
            return followOffscreen(startPlayback: startPlayback)
        }
        targetOccluded = t.overlayOccluded
        let focused = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let behavior = loopBehavior(isFocused: focused)
        if behavior == .pauseAndHide {
            updatePlayback(for: behavior, start: startPlayback)
            if overlay.isVisible { overlay.orderOut(nil) }
            resetSpaceTracking()
            dialogOrdering = nil
            return Self.coveredTrackingInterval
        }

        let now = ProcessInfo.processInfo.systemUptime
        let frameChanged = t.number == lastTarget && t.cocoaFrame != lastFrame
        if NSEvent.pressedMouseButtons & 1 != 0 && (frameChanged || now <= dragTrackingUntil) {
            dragTrackingUntil = now + Self.dragReleaseGrace
        }
        let dragging = now <= dragTrackingUntil
        if followsSpace(t, frameChanged: frameChanged, dragging: dragging, now: now) {
            followSpaceSlide(t, behavior: behavior, startPlayback: startPlayback)
            return Self.idleTrackingInterval
        }
        let returnedWithOverlay = spaceState != .stable && t.number == lastTarget
            && t.overlayFrame.map { framesMatch($0, t.cocoaFrame) } == true
        resetSpaceTracking()
        if waitForWindowAnimation(t, frameChanged: frameChanged, dragging: dragging, returnedWithOverlay: returnedWithOverlay) {
            updatePlayback(for: loopBehavior(isFocused: false), start: startPlayback)
            return Self.idleTrackingInterval
        }
        if t.number != lastTarget { lastTarget = t.number; log("跟随窗口 \(t.number)") }
        let interval = presentOverlay(for: t, focused: focused, returnedWithOverlay: returnedWithOverlay, startPlayback: startPlayback)
        guard dragging, frameChanged, interval == Self.idleTrackingInterval, overlay.isVisible else { return interval }
        let refreshRate = overlay.screen?.maximumFramesPerSecond ?? 60
        return 1.0 / Double(min(120, max(60, refreshRate)))
    }

    private func followOffscreen(startPlayback: Bool) -> TimeInterval {
        targetOccluded = false
        let behavior = loopBehavior(isFocused: false)
        updatePlayback(for: behavior, start: startPlayback)
        let targetRunning = NSRunningApplication(processIdentifier: pid) != nil
        let onActiveSpace = overlay.isOnActiveSpace
        let returnedWithoutTarget = spaceState == .away && onActiveSpace && overlay.occlusionState.contains(.visible)
        if targetRunning && behavior != .pauseAndHide && overlay.isVisible && !returnedWithoutTarget
            && (spaceState != .stable || !onActiveSpace) {
            if spaceState != .away { log("浮层留在目标窗口所在的桌面") }
            spaceState = .away
            overlayMissingSince = nil
            setOverlayLevel(lastCovered ? .normal : .floating)
        } else {
            if overlay.isVisible { overlay.orderOut(nil) }
            resetSpaceTracking()
            sysAnim = true
            stableSince = Date()
            dialogOrdering = nil
            if !targetRunning { finish(fast: true) }
        }
        return Self.idleTrackingInterval
    }

    private func followsSpace(_ target: TargetWindow, frameChanged: Bool, dragging: Bool, now: TimeInterval) -> Bool {
        guard target.number == lastTarget, !dragging, !sysAnim, overlay.isVisible,
              sizesMatch(target.cocoaFrame, lastFrame) else {
            overlayMissingSince = nil
            return false
        }
        if let frame = target.overlayFrame {
            overlayMissingSince = nil
            return frameChanged && !framesMatch(frame, lastFrame) && framesMatch(frame, target.cocoaFrame)
        }
        // 滑出去时浮层可能先从窗口列表消失。限时等待同一扇主窗口，便于真正挪窗时重新定位。
        guard frameChanged || spaceState != .stable else {
            overlayMissingSince = nil
            return false
        }
        let missingSince = overlayMissingSince ?? now
        overlayMissingSince = missingSince
        return now - missingSince < Self.spaceSnapshotGrace
    }

    private func followSpaceSlide(_ target: TargetWindow, behavior: InactiveLoopBehavior, startPlayback: Bool) {
        if spaceState != .sliding { log("切桌面：浮层跟着目标窗口平移") }
        spaceState = .sliding
        lastCovered = lastCovered || target.covered
        // 滑动中重新排序会把浮层带到当前桌面。无法确认对话框在上方时，暂时隐藏浮层。
        if target.covered && (overlay.level != .normal || target.overlayNeedsOrdering) {
            overlay.orderOut(nil)
            resetSpaceTracking()
            sysAnim = true
            stableSince = Date()
            lastFrame = target.cocoaFrame
            updatePlayback(for: loopBehavior(isFocused: false), start: startPlayback)
        } else {
            setOverlayLevel(lastCovered ? .normal : .floating)
            updatePlayback(for: behavior, start: startPlayback)
        }
    }

    private func framesMatch(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && sizesMatch(a, b)
    }

    private func sizesMatch(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    private func resetSpaceTracking() {
        spaceState = .stable
        overlayMissingSince = nil
    }

    private func waitForWindowAnimation(_ t: TargetWindow, frameChanged: Bool, dragging: Bool, returnedWithOverlay: Bool) -> Bool {
        if returnedWithOverlay {
            sysAnim = false
            lastFrame = t.cocoaFrame
        } else if t.number != lastTarget {
            sysAnim = false
        } else if frameChanged {
            if !dragging && !sysAnim && overlay.isVisible { log("窗口在做系统动画，浮层先藏起来"); sysAnim = true }
            if sysAnim { stableSince = Date(); lastFrame = t.cocoaFrame }
        }
        guard sysAnim else { return false }
        if overlay.isVisible { overlay.orderOut(nil) }
        if Date().timeIntervalSince(stableSince) < 0.18 { return true }
        sysAnim = false
        lastFrame = .zero   // 用最新位置重新贴合窗口
        log("窗口停稳，浮层回来")
        return false
    }

    private func presentOverlay(for t: TargetWindow, focused: Bool, returnedWithOverlay: Bool, startPlayback: Bool) -> TimeInterval {
        let behavior = loopBehavior(isFocused: focused)
        let baseInterval = t.fullyCovered ? Self.coveredTrackingInterval : Self.idleTrackingInterval
        lastCovered = t.covered
        place(t)
        if overlay.isVisible && !returnedWithOverlay && !overlay.isOnActiveSpace { overlay.orderOut(nil) }
        if let dialog = t.dialog {
            let orderingInterval = placeBelowDialog(dialog, for: t)
            updatePlayback(for: behavior, start: startPlayback)
            return orderingInterval
        }
        dialogOrdering = nil
        let otherJustActivated = !focused && Date().timeIntervalSince(lastOtherActivation) < 0.3
        let level: NSWindow.Level = t.covered || otherJustActivated ? .normal : .floating
        let changedLevel = overlay.level != level
        setOverlayLevel(level)
        if level == .normal {
            if changedLevel || !overlay.isVisible || t.overlayNeedsOrdering { overlay.order(.above, relativeTo: t.number) }
        } else if !overlay.isVisible { overlay.orderFront(nil) }
        updatePlayback(for: overlay.isVisible ? behavior : loopBehavior(isFocused: false), start: startPlayback)
        return playbackPaused ? Self.coveredTrackingInterval : baseInterval
    }

    private func placeBelowDialog(_ dialog: TargetWindow.Dialog, for target: TargetWindow) -> TimeInterval {
        if overlay.level == .normal && overlay.isVisible && !target.overlayNeedsOrdering {
            dialogOrdering = nil
            return Self.idleTrackingInterval
        }
        let previous = dialogOrdering
        var ordering = previous.flatMap { $0.target == target.number && $0.dialog == dialog ? $0 : nil }
            ?? DialogOrdering(target: target.number, dialog: dialog)
        let now = ProcessInfo.processInfo.systemUptime
        if let lastAttempt = ordering.lastAttempt {
            let delay = target.overlayAboveTarget ? 0.05 : 0.25
            if now - lastAttempt < delay { return 1.0 / 60 }
        }
        // 部分 sheet 与主窗口属于同一组，无法把外部浮层插到中间。失败后等对话框关闭再显示。
        guard ordering.attempts < 2 else {
            if overlay.isVisible { overlay.orderOut(nil) }
            return Self.idleTrackingInterval
        }
        ordering.attempts += 1
        ordering.lastAttempt = now
        dialogOrdering = ordering
        setOverlayLevel(.normal)
        overlay.order(.below, relativeTo: dialog.anchor)
        return 1.0 / 60
    }

    private func setOverlayLevel(_ level: NSWindow.Level) {
        guard overlay.level != level else { return }
        for window in [overlay, subWin, skipWin] { window.level = level }
    }

    private func loopBehavior(isFocused: Bool) -> InactiveLoopBehavior {
        if phase == .revealed && inLoopAudio && !isFocused { return config.inactiveLoopBehavior }
        return .continuePlaying
    }

    private func updatePlayback(for behavior: InactiveLoopBehavior, start: Bool) {
        guard phase == .intro || phase == .revealed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let hiddenNow = !overlay.isVisible || targetOccluded
        if hiddenNow {
            if occludedSince == nil { occludedSince = now }
        } else {
            occludedSince = nil
        }
        // 刚排到目标上方时遮挡快照可能还没稳定，持续遮挡确认后再暂停；orderOut 隐藏则立即暂停
        let occluded = hiddenNow && (now - (occludedSince ?? now) >= 0.25 || !overlay.isVisible)
        pausedForFocus = behavior != .continuePlaying
        let shouldPause = pausedForFocus || occluded
        guard start || shouldPause != playbackPaused else { return }
        playbackPaused = shouldPause
        if shouldPause {
            log(!overlay.isVisible ? "暂停循环播放（浮层已隐藏）" : (pausedForFocus ? "暂停循环播放（窗口不在前台）" : "暂停循环播放（浮层被其他窗口遮挡）"))
        } else {
            log("恢复循环播放")
        }
        if shouldPause {
            player.pause()
            swapPlayer?.pause()
        } else {
            player.play()
            swapPlayer?.play()
        }
    }

    /// 点「跳过」：跳过开屏。开着循环背景就直接跳到循环段并透出界面，否则整个关掉
    func skipIntro() {
        guard phase == .intro else { return }
        log("点了跳过开屏")
        guard config.loopBackground else { finish(fast: true); return }
        hideSubtitles()
        // 先把当前这一帧截下来盖在上面，跳到循环段后再让它慢慢淡出，不会硬切
        let snap = CALayer()
        if let img = currentFrameImage() {
            snap.contents = img
            snap.contentsGravity = .resizeAspectFill
            snap.frame = playerView.bounds
            snap.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            playerView.layer!.addSublayer(snap)
        }
        let fadeSnapshot = {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.9)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            CATransaction.setCompletionBlock { snap.removeFromSuperlayer() }
            snap.opacity = 0
            CATransaction.commit()
        }
        inLoopAudio = true
        if playConfiguredLoopVideo() {
            fadeSnapshot()
        } else {
            player.seek(to: loopStart, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                DispatchQueue.main.async { fadeSnapshot() }
            }
            rampVolume(to: 0, over: 0.9)
        }
        reveal(quick: true)
    }

    func updateLoopVideo(_ c: Config) {
        config = c
        guard phase == .revealed && inLoopAudio else { return }
        guard let url = c.availableLoopVideoURL else {
            cancelSwap()
            restoreBundledLoop()
            return
        }
        if url == playingLoopURL {
            cancelSwap()
            return
        }
        startLoopSwap(to: url)
    }

    // 自定义视频单独播放，保留它自己的尺寸和旋转信息。
    private func playConfiguredLoopVideo() -> Bool {
        guard let video = config.availableLoopVideoURL.flatMap(LocalMP4.init) else {
            restoreBundledLoop()
            return false
        }
        playLoopVideo(video)
        return true
    }

    private func playLoopVideo(_ video: LocalMP4) {
        cancelSwap()
        let item = makeLoopItem(video)
        let (nextPlayer, looper) = makeLoopQueuePlayer(for: item)
        hideSubtitles()
        releaseMainPlayer()
        rampTimer?.invalidate()
        player = nextPlayer
        loopLooper = looper
        playerView.playerLayer.player = nextPlayer
        playingLoopURL = video.asset.url
        playbackPaused = true
        observeLoopStatus(of: nextPlayer)
        if !pausedForFocus { playbackPaused = false; nextPlayer.play() }
        refreshTracking(startPlayback: true)
    }

    /// 循环模板只保留视频轨：既省去静音下的音轨解码，也避免 AVPlayerLooper 内部复制的 item 重新启用音轨。
    private func makeLoopItem(_ video: LocalMP4) -> AVPlayerItem {
        let asset = video.asset
        let comp = AVMutableComposition()
        if let vt = asset.tracks(withMediaType: .video).first,
           let cvt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
           (try? cvt.insertTimeRange(vt.timeRange, of: vt, at: .zero)) != nil {
            cvt.preferredTransform = vt.preferredTransform
        }
        let itemAsset: AVAsset = comp.tracks(withMediaType: .video).isEmpty ? asset : (comp.copy() as! AVComposition)
        let item = AVPlayerItem(asset: itemAsset)
        item.preferredMaximumResolution = preferredLoopResolution()
        return item
    }

    private func makeLoopQueuePlayer(for item: AVPlayerItem) -> (AVQueuePlayer, AVPlayerLooper) {
        let queue = AVQueuePlayer()
        queue.automaticallyWaitsToMinimizeStalling = false
        queue.volume = 0
        let looper = AVPlayerLooper(player: queue, templateItem: item)
        return (queue, looper)
    }

    private func releaseMainPlayer() {
        loopLooper?.disableLooping()
        loopLooper = nil
        removeTimeObservers(from: player)
        player.pause()
        if let queue = player as? AVQueuePlayer {
            queue.removeAllItems()
        } else {
            player.replaceCurrentItem(with: nil)
        }
    }

    private func removeTimeObservers(from target: AVPlayer) {
        if let o = timeObserver { target.removeTimeObserver(o); timeObserver = nil }
        if let o = volObserver { target.removeTimeObserver(o); volObserver = nil }
        if let o = subObserver { target.removeTimeObserver(o); subObserver = nil }
    }

    /// 新壁纸先用独立播放器准备首帧，避免替换当前项目时出现黑帧。首帧出来后叠化 0.5 秒。
    private func startLoopSwap(to url: URL) {
        guard phase == .revealed, inLoopAudio else { return }
        if url == playingLoopURL {
            cancelSwap()
            return
        }
        if url == swapURL && !swapStale { return }
        cancelSwap()
        guard let video = LocalMP4(url) else {
            log("新壁纸未通过 MP4 安全检查，继续播放原壁纸")
            return
        }

        let nextItem = makeLoopItem(video)
        let (queuePlayer, looper) = makeLoopQueuePlayer(for: nextItem)
        let nextPlayer: AVPlayer = queuePlayer
        swapLooper = looper
        swapToken += 1
        let token = swapToken
        swapStatusObserver = queuePlayer.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] player, _ in
            guard let item = player.currentItem, item.status == .failed else { return }
            DispatchQueue.main.async {
                guard let self, token == self.swapToken else { return }
                log("新循环壁纸加载失败：\(item.error?.localizedDescription ?? "未知错误")，继续播放原壁纸")
                self.cancelSwap()
            }
        }

        let nextLayer = AVPlayerLayer(player: nextPlayer)
        nextLayer.videoGravity = .resizeAspectFill
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nextLayer.frame = playerView.bounds
        nextLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        nextLayer.opacity = 0
        playerView.layer!.insertSublayer(nextLayer, above: playerView.playerLayer)
        CATransaction.commit()

        swapPlayer = nextPlayer
        swapLayer = nextLayer
        swapURL = url
        swapFading = false
        swapStale = false
        if !playbackPaused { nextPlayer.play() }
        log("切换循环壁纸 → \(url.lastPathComponent)，等待新视频首帧")

        swapReadyObserver = nextLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { [weak self] in
                self?.fadeInSwap(token, item: nextItem, url: url)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, token == self.swapToken, !self.swapFading else { return }
            self.swapStale = true
            log("新循环壁纸 3 秒还没出画面，继续保留原壁纸")
        }
    }

    private func fadeInSwap(_ token: Int, item: AVPlayerItem, url: URL) {
        guard token == swapToken, !swapFading, let layer = swapLayer, let nextPlayer = swapPlayer,
              phase == .revealed else { return }
        swapFading = true
        swapReadyObserver?.invalidate()
        swapReadyObserver = nil
        if playbackPaused { nextPlayer.pause() }
        log("新循环壁纸出首帧，0.5 秒叠化")
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.5)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setCompletionBlock { [weak self] in
            self?.completeLoopSwap(token, item: item, url: url)
        }
        layer.opacity = 1
        CATransaction.commit()
    }

    private func completeLoopSwap(_ token: Int, item: AVPlayerItem, url: URL) {
        guard token == swapToken, let layer = swapLayer, let nextPlayer = swapPlayer,
              phase == .revealed else { return }
        if item.status == .failed {
            cancelSwap()
            return
        }

        let oldPlayer = player
        let oldLayer = playerView.playerLayer
        loopLooper?.disableLooping()
        readyObs?.invalidate()
        swapReadyObserver?.invalidate()
        swapStatusObserver?.invalidate()
        swapToken += 1
        loopLooper = swapLooper
        swapLooper = nil
        swapPlayer = nil
        swapLayer = nil
        swapURL = nil
        swapFading = false
        swapStale = false

        player = nextPlayer
        playerView.playerLayer = layer
        playingLoopURL = url
        loopStatusObserver?.invalidate()
        observeLoopStatus(of: player)
        observeReady(for: layer)
        player.volume = 0
        if playbackPaused { player.pause() } else { player.play() }

        oldLayer.removeFromSuperlayer()
        oldLayer.player = nil
        oldPlayer.pause()
        removeTimeObservers(from: oldPlayer)
        if let oldQueue = oldPlayer as? AVQueuePlayer {
            oldQueue.removeAllItems()
        } else {
            oldPlayer.replaceCurrentItem(with: nil)
        }
        log("循环壁纸已切换为 \(url.lastPathComponent)")
    }

    private func cancelSwap() {
        swapToken += 1
        swapLooper?.disableLooping()
        swapLooper = nil
        swapReadyObserver?.invalidate()
        swapStatusObserver?.invalidate()
        swapReadyObserver = nil
        swapStatusObserver = nil
        let layer = swapLayer
        let nextPlayer = swapPlayer
        swapLayer = nil
        swapPlayer = nil
        swapURL = nil
        swapFading = false
        swapStale = false
        layer?.removeAllAnimations()
        layer?.removeFromSuperlayer()
        layer?.player = nil
        nextPlayer?.pause()
        if let nextQueue = nextPlayer as? AVQueuePlayer {
            nextQueue.removeAllItems()
        } else {
            nextPlayer?.replaceCurrentItem(with: nil)
        }
    }

    private func observeReady(for layer: AVPlayerLayer) {
        readyObs?.invalidate()
        let shownAt = Date()
        readyObs = layer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
            if layer.isReadyForDisplay {
                DispatchQueue.main.async {
                    log("第一帧出画面，用时 \(Int(Date().timeIntervalSince(shownAt) * 1000))ms")
                }
            }
        }
    }

    private func observeLoopStatus(of player: AVPlayer) {
        loopStatusObserver?.invalidate()
        loopStatusObserver = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] player, _ in
            guard let failed = player.currentItem, failed.status == .failed else { return }
            DispatchQueue.main.async { [weak self] in self?.fallBackFromLoopVideo(failed) }
        }
    }

    private func fallBackFromLoopVideo(_ failed: AVPlayerItem) {
        guard phase == .revealed, failed === player.currentItem, failed !== bundledItem else { return }
        log("自定义循环视频无法播放")
        restoreBundledLoop()
    }

    private func restoreBundledLoop() {
        cancelSwap()
        guard let bundledItem else {
            teardown()
            return
        }
        if player.currentItem !== bundledItem {
            let asset = bundledItem.asset
            let hadVideoOut = bundledItem.outputs.contains(where: { $0 === videoOut })
            hideSubtitles()
            releaseMainPlayer()
            if hadVideoOut { bundledItem.remove(videoOut) }
            let item = AVPlayerItem(asset: asset)
            if hadVideoOut { item.add(videoOut) }
            self.bundledItem = item
            let bundledPlayer = AVPlayer()
            bundledPlayer.actionAtItemEnd = .none
            player = bundledPlayer
            playerView.playerLayer.player = bundledPlayer
            bundledPlayer.replaceCurrentItem(with: item)
        }
        loopStatusObserver?.invalidate()
        loopStatusObserver = nil
        playingLoopURL = nil
        playbackPaused = true
        player.pause()
        player.volume = inLoopAudio ? 0 : Float(config.introVolume)
        player.seek(to: loopStart, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] completed in
            guard completed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.phase == .revealed, self.player.currentItem === self.bundledItem else { return }
                self.refreshTracking(startPlayback: true)
            }
        }
    }

    func currentFrameImage() -> CGImage? {
        guard let bundledItem else { return nil }
        let t = bundledItem.currentTime()
        guard let pb = videoOut.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        return CIContext(options: nil).createCGImage(ci, from: ci.extent)
    }

    // 字幕：按播放时间算透明度，入场、出场按 subtitleFadeSeconds 渐显渐隐（默认 0.5 秒）
    func updateSubtitle(at t: Double) {
        guard phase == .intro || phase == .revealed, config.showSubtitles else { return }
        let fade = config.subtitleFadeSeconds
        guard let i = config.subtitles.firstIndex(where: { t >= $0.start && t <= $0.end }) else {
            if currentSub >= 0 && subView.label.alphaValue > 0 { log(String(format: "字幕 %d 消失，视频时间 %.3fs", currentSub + 1, t)) }
            subView.label.alphaValue = 0; return
        }
        let sub = config.subtitles[i]
        if i != currentSub { currentSub = i; subView.widthRatio = config.subtitleWidthRatio; subView.setText(sub.text); log(String(format: "字幕 %d 出现，视频时间 %.3fs", i + 1, t)) }
        let a = min(1, (t - sub.start) / fade, (sub.end - t) / fade)
        subView.label.alphaValue = CGFloat(max(0, a))
    }

    func hideSubtitles() {
        if let o = subObserver { player.removeTimeObserver(o); subObserver = nil }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.4
            subView.label.animator().alphaValue = 0
        }
    }

    func reveal(quick: Bool = false) {
        guard phase == .intro else { return }
        phase = .revealed
        overlay.ignoresMouseEvents = true   // 透出后点击直接落到 ChatGPT 上
        playerView.layer?.backgroundColor = NSColor.clear.cgColor   // 万一视频层某帧没画出来，露出的是 ChatGPT 而不是黑块
        overlay.removeChildWindow(skipWin); skipWin.orderOut(nil)   // 进入循环背景后不再显示「跳过」
        if !config.loopBackground {
            log("进入循环帧，循环背景已关，淡出")
            finish(fast: false); return
        }
        log("进入循环帧，透出界面")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = quick ? 0.9 : config.fadeDurationSeconds
            overlay.animator().alphaValue = config.residualAlpha
        }
        refreshTracking()
        // 开屏音效（冲击声、闪光）照常放完，等进入循环文件再换音量
    }

    /// 菜单里拖滑块时实时生效（不触发窗口列表扫描；跟踪定时器照常按原节奏运行）
    func apply(_ c: Config) {
        config = c
        guard phase != .ending && phase != .done else { return }
        if phase == .revealed { overlay.alphaValue = c.residualAlpha }
        rampTimer?.invalidate()
        player.volume = inLoopAudio ? 0 : Float(c.introVolume)
        swapPlayer?.volume = 0
        let focused = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        updatePlayback(for: loopBehavior(isFocused: focused), start: false)
    }

    func rampVolume(to target: Float, over seconds: Double, then: (() -> Void)? = nil) {
        rampTimer?.invalidate()
        let start = player.volume, t0 = Date()
        rampTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let k = min(1, Date().timeIntervalSince(t0) / max(seconds, 0.01))
            self.player.volume = start + (target - start) * Float(k)
            if k >= 1 { timer.invalidate(); then?() }
        }
    }

    func finish(fast: Bool) {
        guard phase != .ending && phase != .done else { return }
        phase = .ending
        overlay.ignoresMouseEvents = true
        let d = fast ? 0.4 : 1.2
        log(fast ? "关闭（跳过）" : "淡出")
        skipWin.orderOut(nil)
        hideSubtitles()
        rampVolume(to: 0, over: d)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = d
            overlay.animator().alphaValue = 0
        }, completionHandler: { [weak self] in self?.teardown() })
    }

    func teardown() {
        guard phase != .done else { return }
        phase = .done
        cancelSwap()
        tick?.invalidate(); rampTimer?.invalidate()
        releaseMainPlayer()
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        if let o = loopFailureObserver { NotificationCenter.default.removeObserver(o) }
        readyObs?.invalidate()
        readyObs = nil
        loopStatusObserver?.invalidate()
        loopStatusObserver = nil
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        overlay.removeChildWindow(skipWin); overlay.removeChildWindow(subWin)
        skipWin.orderOut(nil); subWin.orderOut(nil); overlay.orderOut(nil)
        log("播放结束")
        onDone()
    }
}

// MARK: - 菜单里的滑块

final class SliderRow: NSView {
    let slider: NSSlider
    let valueLabel = NSTextField(labelWithString: "")
    var onChange: ((Double) -> Void)?

    init(title: String, value: Double, max: Double) {
        slider = NSSlider(value: value, minValue: 0, maxValue: max, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 46))
        let t = NSTextField(labelWithString: title)
        t.font = .menuFont(ofSize: 13)
        t.frame = NSRect(x: 20, y: 24, width: 170, height: 17)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.frame = NSRect(x: 190, y: 24, width: 50, height: 17)
        slider.frame = NSRect(x: 18, y: 4, width: 224, height: 20)
        slider.isContinuous = true
        slider.target = self; slider.action = #selector(changed)
        addSubview(t); addSubview(valueLabel); addSubview(slider)
        refreshLabel()
    }
    required init?(coder: NSCoder) { fatalError() }
    func refreshLabel() { valueLabel.stringValue = "\(Int((slider.doubleValue * 100).rounded()))%" }
    @objc func changed() { refreshLabel(); onChange?(slider.doubleValue) }
}
