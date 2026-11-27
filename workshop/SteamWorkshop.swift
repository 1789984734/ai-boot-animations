import Foundation
import Security

enum SteamWorkshopError: LocalizedError {
    case invalidLink, unavailableItem, wrongApp, notVideo, noVideo
    case downloaderUnavailable, loginFailed, sessionExpired, noLicense, downloadFailed
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidLink: return "请输入 Steam 创意工坊作品链接。"
        case .unavailableItem: return "Steam 无法读取该作品。请确认链接有效，且作品仍可访问。"
        case .wrongApp: return "这不是 Wallpaper Engine 的创意工坊作品。"
        case .notVideo: return "请选择 Wallpaper Engine 中类型为「视频」的壁纸。"
        case .noVideo: return "作品里没有找到可播放的原始 MP4。"
        case .downloaderUnavailable: return "找不到 Steam 下载组件，请重新构建或安装应用。"
        case .loginFailed: return "Steam 登录失败。请检查账号与验证码，或改用扫码登录。"
        case .sessionExpired: return "已保存的 Steam 登录已失效，请重新登录。"
        case .noLicense: return "该 Steam 账号无法访问 Wallpaper Engine。请使用已购买它的账号。"
        case .downloadFailed: return "Steam 下载未完成。请检查网络并重试。"
        case .keychain: return "无法访问 macOS 钥匙串中的 Steam 会话。"
        }
    }
}

struct SteamWorkshopItem: Decodable {
    static let appID = 431960

    let publishedfileid: String?
    let consumer_app_id: Int?
    let result: Int
    let time_updated: Int?
    let tags: [Tag]?

    struct Tag: Decodable { let tag: String }
    private struct Response: Decodable {
        let response: Details
        struct Details: Decodable { let publishedfiledetails: [SteamWorkshopItem] }
    }

    static func id(from input: String) -> UInt64? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let link = URLComponents(string: text), link.user == nil, link.password == nil else { return nil }
        let path = link.path.split(separator: "/").map { $0.lowercased() }
        let value: String
        switch (link.scheme?.lowercased(), link.host?.lowercased()) {
        case ("https", "steamcommunity.com"), ("http", "steamcommunity.com"):
            guard path == ["sharedfiles", "filedetails"] || path == ["workshop", "filedetails"] else { return nil }
            let ids = link.queryItems?.filter { $0.name == "id" } ?? []
            guard ids.count == 1, let id = ids[0].value else { return nil }
            value = id
        case ("steam", "url"):
            guard path.count == 2, path[0] == "communityfilepage" else { return nil }
            value = path[1]
        default: return nil
        }
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = UInt64(value), id > 0 else { return nil }
        return id
    }

    static func fetch(_ id: UInt64) async throws -> SteamWorkshopItem {
        let api = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!
        var request = URLRequest(url: api, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("itemcount=1&publishedfileids%5B0%5D=\(id)".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let item = try? JSONDecoder().decode(Response.self, from: data).response.publishedfiledetails.first,
              item.result == 1, item.publishedfileid == String(id) else { throw SteamWorkshopError.unavailableItem }
        guard item.consumer_app_id == appID else { throw SteamWorkshopError.wrongApp }
        guard item.tags?.contains(where: { $0.tag.lowercased() == "video" }) == true else {
            throw SteamWorkshopError.notVideo
        }
        return item
    }
}

struct SteamWorkshopSession: Codable {
    let account: String
    let configuration: Data
}

struct SteamWorkshopKeychain {
    let service: String

    init(bundle: Bundle = .main) {
        service = (bundle.bundleIdentifier ?? "AI Boot Animations") + ".SteamWorkshop"
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: "Steam Workshop"]
    }

    func load() throws -> SteamWorkshopSession? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw SteamWorkshopError.keychain(status) }
        return try JSONDecoder().decode(SteamWorkshopSession.self, from: data)
    }

    func save(_ session: SteamWorkshopSession) throws {
        let data = try JSONEncoder().encode(session)
        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, replacement in replacement } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SteamWorkshopError.keychain(status) }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SteamWorkshopError.keychain(status)
        }
    }
}

enum SteamWorkshopLogin {
    case saved(SteamWorkshopSession), qr, credentials(account: String, password: String)

    var arguments: [String] {
        switch self {
        case .saved(let session): return ["-username", session.account]
        case .qr: return ["-qr"]
        case .credentials(let account, _): return ["-username", account]
        }
    }

    static func validAccount(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && !name.contains("\0")
            && !name.contains(where: { $0.isWhitespace })
    }
}

enum SteamWorkshopProgress {
    case checking, signingIn, qr(URL), approval, code(email: Bool, retry: Bool), downloading
}

@MainActor
final class SteamWorkshopDownloader {
    private var running: Process?
    private var input: FileHandle?

    var canRespond: Bool { running?.isRunning == true }

    func send(_ line: String) throws {
        guard let input, canRespond, !line.contains(where: \.isNewline), !line.contains("\0") else {
            throw SteamWorkshopError.loginFailed
        }
        try input.write(contentsOf: Data((line + "\n").utf8))
    }

    func cancel() {
        try? input?.close()
        if let running, running.isRunning { running.terminate() }
    }

    func run(helper: URL, args: [String], in folder: URL, login: SteamWorkshopLogin,
             progress: (SteamWorkshopProgress) -> Void) async throws -> String {
        let process = Process()
        let output = Pipe()
        let stdin = Pipe()
        let ended = AsyncStream<Int32> { continuation in
            process.terminationHandler = { child in
                continuation.yield(child.terminationStatus)
                continuation.finish()
            }
        }
        process.executableURL = helper
        process.currentDirectoryURL = folder
        process.arguments = args + login.arguments
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = output
        defer {
            cancel()
            running = nil
            input = nil
        }
        try Task.checkCancellation()
        try process.run()
        running = process
        let writer = stdin.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        input = writer
        let account = try await readOutput(output.fileHandleForReading, login: login, progress: progress)
        var exit = ended.makeAsyncIterator()
        let status = await exit.next()
        try Task.checkCancellation()
        guard status == 0 else { throw SteamWorkshopError.downloadFailed }
        guard let account else { throw SteamWorkshopError.loginFailed }
        return account
    }

    private func readOutput(_ output: FileHandle, login: SteamWorkshopLogin,
                            progress: (SteamWorkshopProgress) -> Void) async throws -> String? {
        var account: String?
        var passwordProvided = false
        for try await line in output.bytes.lines {
            try Task.checkCancellation()
            let fields = line.split(separator: " ", maxSplits: 2).map(String.init)
            switch fields.first {
            case "WORKSHOP_PASSWORD":
                guard !passwordProvided, case .credentials(_, let password) = login else {
                    if case .saved = login { throw SteamWorkshopError.sessionExpired }
                    throw SteamWorkshopError.loginFailed
                }
                try send(password)
                passwordProvided = true
            case "WORKSHOP_QR" where account == nil:
                if fields.count == 2, let url = URL(string: fields[1]), url.scheme == "https",
                   url.host == "s.team" || url.host == "steamcommunity.com" {
                    progress(.qr(url))
                }
            case "WORKSHOP_APPROVAL" where account == nil: progress(.approval)
            case "WORKSHOP_CODE" where account == nil:
                progress(.code(email: fields.dropFirst().first == "email", retry: fields.count == 3))
            case "WORKSHOP_SIGNED_IN" where account == nil:
                guard fields.count == 2, SteamWorkshopLogin.validAccount(fields[1]) else {
                    throw SteamWorkshopError.loginFailed
                }
                account = fields[1]
                progress(.downloading)
            case "WORKSHOP_SESSION_EXPIRED": throw SteamWorkshopError.sessionExpired
            case "WORKSHOP_AUTH_FAILED": throw SteamWorkshopError.loginFailed
            case "WORKSHOP_NO_LICENSE": throw SteamWorkshopError.noLicense
            default: break
            }
        }
        return account
    }
}

@MainActor
final class SteamWorkshopImporter {
    let keychain: SteamWorkshopKeychain
    let downloader = SteamWorkshopDownloader()
    private let videoDirectory: URL
    private let helper: URL

    init(appSupport: URL, bundle: Bundle = .main, helper: URL? = nil) {
        keychain = SteamWorkshopKeychain(bundle: bundle)
        videoDirectory = SteamWorkshopVideo.downloadDirectory(in: appSupport)
        #if arch(arm64)
        let executable = "SteamWorkshop-arm64"
        #else
        let executable = "SteamWorkshop-x64"
        #endif
        self.helper = helper ?? bundle.bundleURL.appendingPathComponent("Contents/Helpers/\(executable)")
    }

    func importVideo(link: String, login: SteamWorkshopLogin, progress: (SteamWorkshopProgress) -> Void) async throws
        -> (video: URL, savedSession: Bool) {
        guard let id = SteamWorkshopItem.id(from: link) else { throw SteamWorkshopError.invalidLink }
        progress(.checking)
        let item = try await SteamWorkshopItem.fetch(id)
        let folder = videoDirectory.appendingPathComponent("\(id)-\(item.time_updated ?? 0)", isDirectory: true)
        if let cached = try? SteamWorkshopVideo.file(in: folder), await canPlayLoopVideo(cached) {
            try Task.checkCancellation()
            return (cached, true)
        }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw SteamWorkshopError.downloaderUnavailable
        }
        let job = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: job) }
        let accountFile = job.appendingPathComponent("account.config")
        if case .saved(let session) = login { try session.configuration.write(to: accountFile, options: .atomic) }
        let parts = try await download(id: id, login: login, in: job, progress: progress)
        guard await canPlayLoopVideo(parts.video) else { throw SteamWorkshopError.noVideo }
        try Task.checkCancellation()
        let target = try await SteamWorkshopVideo.install(parts.video, in: folder)
        try Task.checkCancellation()
        var saved = true
        do {
            let data = try Data(contentsOf: accountFile)
            try keychain.save(SteamWorkshopSession(account: parts.account, configuration: data))
        } catch { saved = false }
        return (target, saved)
    }

    private func download(id: UInt64, login: SteamWorkshopLogin, in job: URL,
                          progress: (SteamWorkshopProgress) -> Void) async throws -> (video: URL, account: String) {
        let files = job.appendingPathComponent("files.txt")
        let destination = job.appendingPathComponent("video", isDirectory: true)
        try "regex:(^|[\\\\/])project\\.json$\nregex:\\.mp4$\n".write(to: files, atomically: true, encoding: .utf8)
        let args = ["-app", String(SteamWorkshopItem.appID), "-pubfile", String(id),
                    "-dir", destination.path, "-filelist", files.path, "-remember-password",
                    "-loginid", String(UInt32.random(in: 1...UInt32.max))]
        progress(.signingIn)
        do {
            let account = try await downloader.run(helper: helper, args: args, in: job, login: login, progress: progress)
            return (try SteamWorkshopVideo.file(in: destination), account)
        } catch SteamWorkshopError.sessionExpired {
            if case .saved = login { try? keychain.clear() }
            throw SteamWorkshopError.sessionExpired
        }
    }
}

enum SteamWorkshopVideo {
    private struct Project: Decodable {
        let type: String
        let file: String
    }

    static func downloadDirectory(in appSupport: URL) -> URL {
        appSupport.appendingPathComponent("WorkshopVideos", isDirectory: true)
    }

    static func file(in folder: URL) throws -> URL {
        let project = folder.appendingPathComponent("project.json")
        if FileManager.default.fileExists(atPath: project.path) {
            let data = try Data(contentsOf: project)
            guard let project = try? JSONDecoder().decode(Project.self, from: data),
                  project.type.lowercased() == "video" else { throw SteamWorkshopError.notVideo }
            let relative = project.file.replacingOccurrences(of: "\\", with: "/")
            let root = folder.resolvingSymlinksInPath()
            let candidate = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
            guard candidate.path.hasPrefix(root.path + "/"), isMP4(candidate) else { throw SteamWorkshopError.noVideo }
            return candidate
        }
        let videos = try (FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)).filter(isMP4)
        guard videos.count == 1 else { throw SteamWorkshopError.noVideo }
        return videos[0]
    }

    static func install(_ source: URL, in folder: URL) async throws -> URL {
        try await Task.detached(priority: .utility) {
            let files = FileManager.default
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(source.lastPathComponent)
            if files.fileExists(atPath: target.path) {
                _ = try files.replaceItemAt(target, withItemAt: source)
            } else {
                try files.moveItem(at: source, to: target)
            }
            return target
        }.value
    }

    private static func isMP4(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "mp4"
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
