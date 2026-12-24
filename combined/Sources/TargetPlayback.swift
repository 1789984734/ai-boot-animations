import AppKit

@MainActor
final class TargetPlayback {
    enum PreviewResult { case started, missingVideo, missingWindow }

    let target: AnimationTarget
    private let settings: () -> Config
    private var pending: (pid: pid_t, timer: Timer)?
    private(set) var show: Show?

    init(target: AnimationTarget, settings: @escaping () -> Config) {
        self.target = target
        self.settings = settings
    }

    func applicationLaunched(_ application: NSRunningApplication) {
        let config = settings()
        guard config.loopBackground, config.availableLoopVideoURL != nil else { return }
        cancelPending()
        show?.teardown()
        let pid = application.processIdentifier
        let deadline = Date().addingTimeInterval(30)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.waitForWindow(application, pid: pid, deadline: deadline)
            }
        }
        pending = (pid, timer)
    }

    func applicationTerminated(_ application: NSRunningApplication) {
        let pid = application.processIdentifier
        if pending?.pid == pid { cancelPending() }
        if show?.pid == pid { show?.teardown() }
    }

    func preview() -> PreviewResult {
        let config = settings()
        guard let video = config.availableLoopVideoURL.flatMap(LocalMP4.init) else { return .missingVideo }
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: target.bundleIdentifier)
        for application in applications {
            let pid = application.processIdentifier
            if let window = findTargetWindow(pid: pid) {
                start(pid: pid, window: window, config: config, video: video)
                return .started
            }
        }
        return .missingWindow
    }

    func updateAppearance(_ config: Config) { show?.apply(config) }

    func updateVideo(_ config: Config) {
        if config.availableLoopVideoURL == nil { cancelPending() }
        show?.updateLoopVideo(config)
    }

    func stop() {
        cancelPending()
        show?.finish(fast: true)
    }

    func tearDown() {
        cancelPending()
        show?.teardown()
    }

    private func start(pid: pid_t, window: TargetWindow, config: Config, video: LocalMP4) {
        cancelPending()
        show?.teardown()
        show = Show(pid: pid, target: window, config: config, source: .loop(video),
                    targetName: target.name) { [weak self] in
            self?.show = nil
        }
    }

    private func waitForWindow(_ application: NSRunningApplication, pid: pid_t, deadline: Date) {
        guard !application.isTerminated, Date() < deadline else {
            cancelPending()
            return
        }
        guard let window = findTargetWindow(pid: pid) else { return }
        let config = settings()
        guard config.loopBackground, let video = config.availableLoopVideoURL.flatMap(LocalMP4.init) else {
            cancelPending()
            return
        }
        start(pid: pid, window: window, config: config, video: video)
    }

    private func cancelPending() {
        pending?.timer.invalidate()
        pending = nil
    }
}
