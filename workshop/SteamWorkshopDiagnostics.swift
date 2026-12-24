import Foundation
import Darwin

enum WorkshopStage: String {
    case metadata, prepare, launch, connect, authenticate, details, license, servers, manifest, files, verify, install, apply

    var title: String {
        switch self {
        case .metadata: return "读取创意工坊作品"
        case .prepare: return "准备下载目录"
        case .launch: return "启动下载器"
        case .connect: return "连接 Steam"
        case .authenticate: return "验证 Steam 登录"
        case .details: return "获取作品下载信息"
        case .license: return "检查 Wallpaper Engine 授权"
        case .servers: return "获取 Steam 下载服务器"
        case .manifest: return "获取下载清单"
        case .files: return "下载壁纸文件"
        case .verify: return "检查 MP4"
        case .install: return "保存壁纸"
        case .apply: return "应用壁纸"
        }
    }
}

enum SteamWorkshopError: String, LocalizedError {
    case invalidLink, unavailableItem, wrongApp, notVideo, noVideo
    case downloaderUnavailable, loginFailed, sessionExpired, sessionRead, noLicense, downloadFailed
    case limitExceeded, blockedSource, unsafeFile, keychain, settings
    case timeout, connection, dns, tls, service, rateLimited, accessDenied, missing, noManifest
    case invalidCode, invalidCredentials, steamRejected, invalidData, runtime, storage, interrupted

    var errorDescription: String? {
        switch self {
        case .invalidLink: return "请输入 Steam 创意工坊作品链接。"
        case .unavailableItem: return "请确认链接有效，且作品仍可访问。"
        case .wrongApp: return "这不是 Wallpaper Engine 的创意工坊作品。"
        case .notVideo: return "请选择 Wallpaper Engine 中类型为「视频」的壁纸。"
        case .noVideo: return "作品里没有找到可播放的原始 MP4。"
        case .downloaderUnavailable: return "无法启动 Steam 下载组件，请重新安装应用。"
        case .loginFailed: return "未能完成登录。请重试或改用扫码登录。"
        case .sessionExpired: return "已保存的 Steam 登录已失效，请重新登录。"
        case .sessionRead: return "下载器无法读取本机保存的登录，会话已保留。可勾选「不保存 Steam 登录」临时扫码。"
        case .noLicense: return "该 Steam 账号无法访问 Wallpaper Engine。请使用已购买它的账号。"
        case .downloadFailed: return "下载器未提供具体原因。请复制诊断信息以便排查。"
        case .limitExceeded: return "超过安全限制。每次最多 16 个匹配文件、合计 2 GiB，每份 JSON 最多 1 MiB。"
        case .blockedSource: return "未找到允许的 Steam 下载来源，或请求被重定向。"
        case .unsafeFile: return "文件未通过安全检查。请选择不引用其他文件或网络资源的独立 MP4。"
        case .keychain: return "无法访问 macOS 钥匙串中的 Steam 会话。"
        case .settings: return "MP4 已下载，但无法保存循环背景设置。"
        case .timeout: return "请求超时，请稍后重试。"
        case .connection: return "无法连接或连接已中断，请检查网络和代理设置。"
        case .dns: return "无法解析 Steam 服务器地址，请检查 DNS 或代理设置。"
        case .tls: return "无法建立安全连接，请检查系统时间和网络代理。"
        case .service: return "Steam 服务暂时不可用，请稍后重试。"
        case .rateLimited: return "Steam 限制了请求频率，请稍后再试。"
        case .accessDenied: return "Steam 拒绝了请求，请确认账号有权访问该作品。"
        case .missing: return "Steam 找不到此资源。请确认作品仍可下载。"
        case .noManifest: return "Steam 未提供可用的文件清单或下载授权，请稍后重试。"
        case .invalidCode: return "Steam Guard 验证码无效，请使用最新验证码重试。"
        case .invalidCredentials: return "Steam 拒绝了登录凭据，请检查账号和密码或改用扫码。"
        case .steamRejected: return "Steam 未接受本次请求，请稍后重试。"
        case .invalidData: return "下载器无法解析数据，请重试。若仍失败，请复制诊断信息。"
        case .runtime: return "下载组件运行异常，可能存在兼容性问题。请复制诊断信息。"
        case .storage: return "无法读写本地文件，请检查磁盘空间和文件权限。"
        case .interrupted: return "下载组件意外退出。请复制诊断信息以便排查。"
        }
    }

    static func classify(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return .timeout
            case .cannotFindHost, .dnsLookupFailed: return .dns
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: return .tls
            default: return .connection
            }
        }
        if error is DecodingError { return .invalidData }
        if error is CocoaError || error is POSIXError { return .storage }
        return .downloadFailed
    }
}

// Only fixed labels, enum values and bounded status codes may cross into a diagnostic.
// The helper pipe carries QR URLs and account names. Never log it or an Error's description.
@MainActor
final class WorkshopDiagnostics {
    private let file: URL
    private var start = ContinuousClock.now
    private var stage = WorkshopStage.metadata
    private var status = ""
    private var lines: [String] = []
    var report: String { lines.joined() }

    init(file: URL = logURL.deletingPathExtension().appendingPathExtension("SteamWorkshop.log")) {
        self.file = file
    }

    func begin(_ login: SteamWorkshopLogin) {
        lines.removeAll()
        start = .now
        stage = .metadata
        status = ""
        let method: String
        switch login {
        case .saved: method = "saved"
        case .qr: method = "qr"
        case .credentials: method = "credentials"
        }
        record("start=\(Date().ISO8601Format()) login=\(method)")
    }

    func enter(_ next: WorkshopStage, progress: (SteamWorkshopProgress) -> Void) {
        if stage != next {
            stage = next
            record("begin")
        }
        progress(.stage(stage))
    }

    func http(_ code: Int) -> SteamWorkshopError {
        guard (100...599).contains(code) else { return .downloadFailed }
        status = "HTTP \(code)"
        switch code {
        case 401, 403: return .accessDenied
        case 404, 410: return .missing
        case 408, 504: return .timeout
        case 429: return .rateLimited
        case 500...599: return .service
        default: return .steamRejected
        }
    }

    func helperError(_ fields: [String]) -> SteamWorkshopError {
        guard (2...3).contains(fields.count), let reason = SteamWorkshopError(rawValue: fields[1]),
              reason != .sessionExpired else { return .downloadFailed }
        if fields.count == 3, let code = Int(fields[2]), (1...999).contains(code) {
            status = "Steam \(code)"
        }
        return reason
    }

    func exited(_ code: Int32, signal: Bool) {
        record(signal ? "signal=\(code)" : "exit=\(code)")
    }

    func message(_ failure: SteamWorkshopError) -> String {
        let detail = status.isEmpty ? "" : "（\(status)）"
        let space = stage.title.last?.isASCII == true ? " " : ""
        return "\(stage.title)\(space)失败\(detail)。\(failure.localizedDescription)"
    }

    func failed(_ failure: SteamWorkshopError) {
        let detail = status.isEmpty ? "" : " status=\(status.replacingOccurrences(of: " ", with: "-"))"
        record("error=\(failure.rawValue)\(detail)")
    }

    func cancelled() { record("cancelled") }
    func cached() { record("cache=hit") }
    func sessionSaveFailed() { record("warning=sessionSave") }
    func completed() { record("success") }

    private func record(_ event: String) {
        let elapsed = start.duration(to: .now).components
        let ms = elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000
        let line = "+\(ms)ms stage=\(stage.rawValue) \(event)\n"
        if lines.count >= 64 { lines.removeFirst() }
        lines.append(line)
        appendToLog(Data(line.utf8))
    }

    private func appendToLog(_ data: Data) {
        let fd = open(file.path, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid(), fchmod(fd, 0o600) == 0 else { return }
        if info.st_size + Int64(data.count) > 256 * 1024, ftruncate(fd, 0) != 0 { return }
        try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
    }
}
