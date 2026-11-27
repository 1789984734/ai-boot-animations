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

func log(_ msg: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let line = "\(f.string(from: Date())) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: logURL) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.data(using: .utf8)!.write(to: logURL)
    }
}

// MARK: - 找 ChatGPT 的主窗口（只读位置、PID、层级，不读标题，不需要任何授权）

struct TargetWindow { let number: Int; let cocoaFrame: NSRect; let coveredByOtherApp: Bool }

func findTargetWindow(pid: pid_t) -> TargetWindow? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                kCGNullWindowID) as? [[String: Any]] else { return nil }
    var best: (Int, CGRect)?
    for w in list {
        guard (w[kCGWindowOwnerPID as String] as? Int32) == pid,
              (w[kCGWindowLayer as String] as? Int) == 0,
              let num = w[kCGWindowNumber as String] as? Int,
              let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
        if let a = w[kCGWindowAlpha as String] as? Double, a <= 0 { continue }
        let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        if r.width < 300 || r.height < 200 { continue }
        if best == nil || r.width * r.height > best!.1.width * best!.1.height { best = (num, r) }
    }
    guard let (num, r) = best, let primary = NSScreen.screens.first else { return nil }
    // 列表由前到后排；排在 ChatGPT 窗口前面、又和它重叠的别家窗口，代表 ChatGPT 窗口被盖住了
    let me = getpid()
    var covered = false
    for w in list {
        if (w[kCGWindowNumber as String] as? Int) == num { break }
        guard let owner = w[kCGWindowOwnerPID as String] as? Int32, owner != pid, owner != me,
              (w[kCGWindowLayer as String] as? Int) == 0,
              let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
        if let a = w[kCGWindowAlpha as String] as? Double, a <= 0 { continue }
        if CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).intersects(r) {
            covered = true; break
        }
    }
    // CG 坐标原点在主屏左上角，Cocoa 在主屏左下角
    let y = primary.frame.height - r.origin.y - r.height
    return TargetWindow(number: num, cocoaFrame: NSRect(x: r.origin.x, y: y, width: r.width, height: r.height),
                        coveredByOtherApp: covered)
}

// MARK: - 把成片 + 循环拼成一整条（约 8 小时），播放器全程只放一个文件，接缝不会卡；放到头再跳回循环开头

func canPlayLoopVideo(_ url: URL) async -> Bool {
    guard url.pathExtension.lowercased() == "mp4" else { return false }
    let asset = AVURLAsset(url: url)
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
    let playerLayer = AVPlayerLayer()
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

func makeBorderlessWindow(_ frame: NSRect) -> NSWindow {
    let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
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
        case loop(URL)
    }

    let pid: pid_t
    var config: Config
    let onDone: () -> Void
    var phase = Phase.intro

    let overlay: NSWindow
    let skipWin: NSWindow
    let subWin: NSWindow
    let subView: SubtitleView
    let playerView: PlayerView
    let player = AVPlayer()
    private let bundledItem: AVPlayerItem?
    private let loopStart: CMTime
    let videoOut = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    var subObserver: Any?
    var currentSub = -1
    var tick: Timer?
    var rampTimer: Timer?
    var timeObserver: Any?
    var volObserver: Any?
    var readyObs: NSKeyValueObservation?
    var activateObs: NSObjectProtocol?
    var inLoopAudio = false
    private var pausedForFocus = false
    var endObserver: NSObjectProtocol?
    var loopFailureObserver: NSObjectProtocol?
    var loopStatusObserver: NSKeyValueObservation?
    var lastTarget = -1
    var lastFrame = NSRect.zero
    var sysAnim = false          // 窗口在做系统动画（最小化、还原、缩放、分屏）时浮层先藏起来
    var stableSince = Date()

    init(pid: pid_t, target: TargetWindow, config: Config, source: Source,
         targetName: String = "ChatGPT", onDone: @escaping () -> Void) {
        self.pid = pid; self.config = config; self.onDone = onDone
        let withIntro: Bool
        let initialLoopVideo: URL?
        switch source {
        case let .bundled(timeline, playIntro):
            withIntro = playIntro
            initialLoopVideo = nil
            bundledItem = AVPlayerItem(asset: timeline.asset)
            loopStart = timeline.loopStart
        case let .loop(url):
            withIntro = false
            initialLoopVideo = url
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
        let shownAt = Date()
        readyObs = playerView.playerLayer.observe(\.isReadyForDisplay) { l, _ in
            if l.isReadyForDisplay { DispatchQueue.main.async { log("第一帧出画面，用时 \(Int(Date().timeIntervalSince(shownAt) * 1000))ms") } }
        }
        player.replaceCurrentItem(with: bundledItem)
        player.actionAtItemEnd = .none

        // 一整条（约 8 小时）放完后跳回循环段开头继续，背景不会掉
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            guard let self, let playing = note.object as? AVPlayerItem,
                  playing === self.player.currentItem, self.phase == .intro || self.phase == .revealed else { return }
            let isBundled = playing === self.bundledItem
            if isBundled { log("时间线放到头，跳回循环开头继续") }
            let start = isBundled ? self.loopStart : .zero
            self.player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            self.follow(startPlayback: true)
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
                    self.follow()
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
        if !withIntro, let url = initialLoopVideo ?? config.availableLoopVideoURL {
            playLoopVideo(at: url)
        } else {
            follow(startPlayback: true)
        }
        log(withIntro ? "开始播放开屏动画，\(targetName) 窗口 \(target.number) \(target.cocoaFrame)"
                      : "直接开启循环背景，\(targetName) 窗口 \(target.number)")
        if !withIntro {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = config.fadeDurationSeconds
                overlay.animator().alphaValue = config.residualAlpha
            }
        }

        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.follow() }
        RunLoop.main.add(tick!, forMode: .common)   // 拖动菜单、窗口时也继续跟随
        activateObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // 别的 App 到前台：它的窗口可能马上盖到 ChatGPT 上，窗口列表要晚几十毫秒才反映出来，先立刻降回普通层级，免得浮层压在它上面
            if let self, let app, app.processIdentifier != self.pid, app.processIdentifier != getpid() {
                self.lastOtherActivation = Date()
                if self.overlay.isVisible && self.overlay.level != .normal {
                    for w in [self.overlay, self.subWin, self.skipWin] { w.level = .normal }
                    if self.lastTarget >= 0 { self.overlay.order(.above, relativeTo: self.lastTarget) }
                }
            }
            self?.follow()
        }
    }
    var lastOtherActivation = Date.distantPast

    func place(_ t: TargetWindow) {
        if t.cocoaFrame != lastFrame {
            overlay.setFrame(t.cocoaFrame, display: true)
            subWin.setFrame(t.cocoaFrame, display: true)
            let f = t.cocoaFrame
            skipWin.setFrameOrigin(NSPoint(x: f.maxX - 72 - 18, y: f.maxY - 28 - 44))
            lastFrame = f
        }
    }

    /// 跟着 ChatGPT 窗口移动/缩放，并保持正好压在它上面（不会盖到别的 App 的窗口）
    private func follow(startPlayback: Bool = false) {
        guard phase != .done, phase != .ending || overlay.isVisible else { return }
        guard let t = findTargetWindow(pid: pid) else {
            updatePlayback(for: loopBehavior(isFocused: false), start: startPlayback)
            if overlay.isVisible { overlay.orderOut(nil) }
            sysAnim = true; stableSince = Date()   // 再出现时多半是从 Dock 还原的动画，等停稳再露面
            if NSRunningApplication(processIdentifier: pid) == nil { finish(fast: true) }
            return
        }
        // 位置大小变了、鼠标却没按着 = 系统在做动画（最小化、还原、缩放、分屏）。
        // 最小化的神灯效果会把窗口拧成漏斗形，矩形视频怎么跟都对不上，干脆先藏起来；
        // 用户自己拖动、拉伸窗口时鼠标是按着的，照常跟随
        let mouseDown = NSEvent.pressedMouseButtons & 1 != 0
        if t.cocoaFrame != lastFrame {
            if !mouseDown && !sysAnim && overlay.isVisible { log("窗口在做系统动画，浮层先藏起来"); sysAnim = true }
            if sysAnim { stableSince = Date(); lastFrame = t.cocoaFrame }
        }
        if sysAnim {
            if overlay.isVisible { overlay.orderOut(nil) }
            if Date().timeIntervalSince(stableSince) < 0.18 {
                updatePlayback(for: loopBehavior(isFocused: false), start: startPlayback)
                return   // 停稳 0.18 秒再回来
            }
            sysAnim = false
            lastFrame = .zero   // 让 place 一定按最新位置重设一次
            log("窗口停稳，浮层回来")
        }
        presentOverlay(for: t, startPlayback: startPlayback)
    }

    private func presentOverlay(for t: TargetWindow, startPlayback: Bool) {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        let behavior = loopBehavior(isFocused: frontPID == pid)
        if behavior == .pauseAndHide {
            updatePlayback(for: behavior, start: startPlayback)
            if overlay.isVisible { overlay.orderOut(nil) }
            return
        }
        place(t)
        if overlay.isVisible && !overlay.isOnActiveSpace { overlay.orderOut(nil) }   // 目标窗口被挪到别的桌面：重新显示一次，浮层才会跟过去
        // ChatGPT 窗口没被别的 App 压着（不管 ChatGPT 在不在前台）：浮层放到浮动层级，点 ChatGPT 时它把自己窗口提上来也盖不过浮层
        //   （以前只在 ChatGPT 在前台时才升，别的 App 最小化后再点 ChatGPT，ChatGPT 会先盖过浮层一两帧，看着就是闪黑）
        // 被别的 App 压着：降回普通层级，紧贴在 ChatGPT 窗口上方，不会盖住别的 App（这种情况点 ChatGPT 仍可能轻微闪一下：ChatGPT 提窗口比外部程序快，抢不过）
        // 别的 App 刚到前台的 0.3 秒内先不升（它的窗口可能正要盖上来，窗口列表还没反映）；ChatGPT 自己在前台不受限
        let otherJustActivated = frontPID != pid && Date().timeIntervalSince(lastOtherActivation) < 0.3
        let level: NSWindow.Level = !t.coveredByOtherApp && !otherJustActivated ? .floating : .normal
        // 先把层级定好再显示，直接排到最终位置，不经过「先到最前面、再退回 ChatGPT 上方」的中间状态
        if overlay.level != level {
            for w in [overlay, subWin, skipWin] { w.level = level }
        }
        let wasVisible = overlay.isVisible
        if level == .normal { overlay.order(.above, relativeTo: t.number) }
        else if !wasVisible { overlay.orderFront(nil) }
        if t.number != lastTarget { lastTarget = t.number; log("跟随窗口 \(t.number)") }
        updatePlayback(for: overlay.isVisible ? behavior : loopBehavior(isFocused: false), start: startPlayback)
    }

    private func loopBehavior(isFocused: Bool) -> InactiveLoopBehavior {
        if phase == .revealed && inLoopAudio && !isFocused { return config.inactiveLoopBehavior }
        return .continuePlaying
    }

    private func updatePlayback(for behavior: InactiveLoopBehavior, start: Bool) {
        guard phase == .intro || phase == .revealed else { return }
        let shouldPause = behavior != .continuePlaying
        guard start || shouldPause != pausedForFocus else { return }
        pausedForFocus = shouldPause
        if shouldPause {
            player.pause()
        } else {
            player.play()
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
        if phase == .revealed && inLoopAudio { _ = playConfiguredLoopVideo() }
    }

    // 自定义视频单独播放，保留它自己的尺寸和旋转信息。
    private func playConfiguredLoopVideo() -> Bool {
        guard let url = config.availableLoopVideoURL else {
            restoreBundledLoop()
            return false
        }
        playLoopVideo(at: url)
        return true
    }

    private func playLoopVideo(at url: URL) {
        let custom = AVPlayerItem(url: url)
        loopStatusObserver = custom.observe(\.status, options: [.initial, .new]) { [weak self] failed, _ in
            guard failed.status == .failed else { return }
            DispatchQueue.main.async { [weak self] in self?.fallBackFromLoopVideo(failed) }
        }
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }
        if let o = volObserver { player.removeTimeObserver(o); volObserver = nil }
        hideSubtitles()
        rampTimer?.invalidate()
        player.volume = 0
        player.replaceCurrentItem(with: custom)
        follow(startPlayback: true)
    }

    private func fallBackFromLoopVideo(_ failed: AVPlayerItem) {
        guard phase == .revealed, failed === player.currentItem, failed !== bundledItem else { return }
        log("自定义循环视频无法播放")
        restoreBundledLoop()
    }

    private func restoreBundledLoop() {
        guard let bundledItem else {
            teardown()
            return
        }
        guard player.currentItem !== bundledItem else { return }
        loopStatusObserver = nil
        player.pause()
        player.replaceCurrentItem(with: bundledItem)
        player.seek(to: loopStart, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] completed in
            guard completed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.phase == .revealed, self.player.currentItem === self.bundledItem else { return }
                self.follow(startPlayback: true)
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
        follow()
        // 开屏音效（冲击声、闪光）照常放完，等进入循环文件再换音量
    }

    /// 菜单里拖滑块时实时生效
    func apply(_ c: Config) {
        config = c
        guard phase != .ending && phase != .done else { return }
        if phase == .revealed { overlay.alphaValue = c.residualAlpha }
        rampTimer?.invalidate()
        player.volume = inLoopAudio ? 0 : Float(c.introVolume)
        follow()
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
        tick?.invalidate(); rampTimer?.invalidate()
        if let o = timeObserver { player.removeTimeObserver(o) }
        if let o = volObserver { player.removeTimeObserver(o) }
        if let o = subObserver { player.removeTimeObserver(o) }
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        if let o = loopFailureObserver { NotificationCenter.default.removeObserver(o) }
        loopStatusObserver = nil
        if let o = activateObs { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        player.pause(); player.replaceCurrentItem(with: nil)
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
