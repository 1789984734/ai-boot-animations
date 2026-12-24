import Foundation
import Security
import Darwin

private enum WorkshopLimits {
    static let files = 16
    static let bytes: Int64 = 2 * 1024 * 1024 * 1024
    static let json = 1024 * 1024
}

private final class WorkshopAPIDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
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
        guard text.utf8.count <= 4096, let link = URLComponents(string: text),
              link.user == nil, link.password == nil, link.port == nil else { return nil }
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

    static func fetch(_ id: UInt64, diagnostics: WorkshopDiagnostics) async throws -> SteamWorkshopItem {
        let api = URL(string: "https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!
        var request = URLRequest(url: api, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("itemcount=1&publishedfileids%5B0%5D=\(id)".utf8)
        let session = URLSession(configuration: .ephemeral, delegate: WorkshopAPIDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == api,
              !(300..<400).contains(http.statusCode) else { throw SteamWorkshopError.blockedSource }
        guard http.statusCode == 200 else { throw await diagnostics.http(http.statusCode) }
        guard http.expectedContentLength <= WorkshopLimits.json else { throw SteamWorkshopError.limitExceeded }
        var data = Data()
        for try await byte in bytes {
            guard data.count < WorkshopLimits.json else { throw SteamWorkshopError.limitExceeded }
            data.append(byte)
        }
        let details = try JSONDecoder().decode(Response.self, from: data).response.publishedfiledetails
        guard let item = details.first,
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
        guard status == errSecSuccess, let data = result as? Data else { throw SteamWorkshopError.keychain }
        return try JSONDecoder().decode(SteamWorkshopSession.self, from: data)
    }

    func save(_ session: SteamWorkshopSession) throws {
        let data = try JSONEncoder().encode(session)
        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, replacement in replacement } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SteamWorkshopError.keychain }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SteamWorkshopError.keychain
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
    case stage(WorkshopStage), qr(URL), approval, code(email: Bool, retry: Bool)
}

@MainActor
final class SteamWorkshopDownloader {
    let diagnostics: WorkshopDiagnostics
    private var running: Process?
    private var input: FileHandle?

    init(diagnostics: WorkshopDiagnostics) { self.diagnostics = diagnostics }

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
        process.standardError = FileHandle.nullDevice
        defer {
            cancel()
            running = nil
            input = nil
        }
        try Task.checkCancellation()
        diagnostics.enter(.launch, progress: progress)
        do { try process.run() }
        catch { throw SteamWorkshopError.downloaderUnavailable }
        running = process
        let writer = stdin.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        input = writer
        let account = try await readOutput(output.fileHandleForReading, login: login, progress: progress)
        var exit = ended.makeAsyncIterator()
        let status = await exit.next()
        try Task.checkCancellation()
        guard let status else { throw SteamWorkshopError.interrupted }
        let signal = process.terminationReason == .uncaughtSignal
        diagnostics.exited(status, signal: signal)
        guard !signal else { throw SteamWorkshopError.interrupted }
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
                    if case .saved = login { throw SteamWorkshopError.sessionRead }
                    throw SteamWorkshopError.loginFailed
                }
                try send(password)
                passwordProvided = true
            case "WORKSHOP_QR" where account == nil:
                guard fields.count == 2, let url = URL(string: fields[1]), url.scheme == "https",
                      url.user == nil, url.password == nil, url.port == nil,
                      url.host == "s.team" || url.host == "steamcommunity.com" else {
                    throw SteamWorkshopError.blockedSource
                }
                progress(.qr(url))
            case "WORKSHOP_APPROVAL" where account == nil: progress(.approval)
            case "WORKSHOP_CODE" where account == nil:
                progress(.code(email: fields.dropFirst().first == "email", retry: fields.count == 3))
            case "WORKSHOP_SIGNED_IN" where account == nil:
                guard fields.count == 2, SteamWorkshopLogin.validAccount(fields[1]) else {
                    throw SteamWorkshopError.loginFailed
                }
                account = fields[1]
                diagnostics.enter(.details, progress: progress)
            default:
                try handleDiagnostic(fields, progress: progress)
            }
        }
        return account
    }

    private func handleDiagnostic(_ fields: [String], progress: (SteamWorkshopProgress) -> Void) throws {
        switch fields.first {
        case "WORKSHOP_STAGE":
            guard fields.count == 2, let stage = WorkshopStage(rawValue: fields[1]) else { return }
            diagnostics.enter(stage, progress: progress)
        case "WORKSHOP_HTTP":
            guard fields.count == 2, let code = Int(fields[1]) else { throw SteamWorkshopError.downloadFailed }
            throw diagnostics.http(code)
        case "WORKSHOP_ERROR": throw diagnostics.helperError(fields)
        case "WORKSHOP_SESSION_EXPIRED" where fields.count == 1: throw SteamWorkshopError.sessionExpired
        case "WORKSHOP_AUTH_FAILED": throw SteamWorkshopError.loginFailed
        case "WORKSHOP_NO_LICENSE": throw SteamWorkshopError.noLicense
        case "WORKSHOP_LIMIT": throw SteamWorkshopError.limitExceeded
        case "WORKSHOP_BLOCKED": throw SteamWorkshopError.blockedSource
        case "WORKSHOP_UNSAFE_FILE": throw SteamWorkshopError.unsafeFile
        default: break
        }
    }
}

@MainActor
final class SteamWorkshopImporter {
    let keychain: SteamWorkshopKeychain
    let diagnostics = WorkshopDiagnostics()
    let downloader: SteamWorkshopDownloader
    private let videoDirectory: URL
    private let helper: URL

    init(appSupport: URL, bundle: Bundle = .main, helper: URL? = nil) {
        keychain = SteamWorkshopKeychain(bundle: bundle)
        downloader = SteamWorkshopDownloader(diagnostics: diagnostics)
        videoDirectory = SteamWorkshopVideo.downloadDirectory(in: appSupport)
        #if arch(arm64)
        let executable = "SteamWorkshop-arm64"
        #else
        let executable = "SteamWorkshop-x64"
        #endif
        self.helper = helper ?? bundle.bundleURL.appendingPathComponent("Contents/Helpers/\(executable)")
    }

    func importVideo(link: String, login: SteamWorkshopLogin, remember: Bool,
                     progress: (SteamWorkshopProgress) -> Void) async throws
        -> (video: URL, savedSession: Bool) {
        if !remember, case .saved = login { throw SteamWorkshopError.loginFailed }
        guard let id = SteamWorkshopItem.id(from: link) else { throw SteamWorkshopError.invalidLink }
        diagnostics.enter(.metadata, progress: progress)
        let item = try await SteamWorkshopItem.fetch(id, diagnostics: diagnostics)
        let folder = videoDirectory.appendingPathComponent("\(id)-\(item.time_updated ?? 0)", isDirectory: true)
        if let cached = try? SteamWorkshopVideo.file(in: folder), await canPlayLoopVideo(cached) {
            try Task.checkCancellation()
            diagnostics.cached()
            return (cached, remember)
        }
        diagnostics.enter(.prepare, progress: progress)
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw SteamWorkshopError.downloaderUnavailable
        }
        let job = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: job) }
        let accountFile = job.appendingPathComponent("account.config")
        if case .saved(let session) = login { try session.configuration.write(to: accountFile, options: .atomic) }
        let parts = try await download(id: id, login: login, remember: remember, in: job, progress: progress)
        guard await canPlayLoopVideo(parts.video) else { throw SteamWorkshopError.unsafeFile }
        try Task.checkCancellation()
        diagnostics.enter(.install, progress: progress)
        let target = try await SteamWorkshopVideo.install(parts.video, in: folder)
        try Task.checkCancellation()
        guard remember else { return (target, false) }
        var saved = true
        do {
            let data = try Data(contentsOf: accountFile)
            try keychain.save(SteamWorkshopSession(account: parts.account, configuration: data))
        } catch {
            diagnostics.sessionSaveFailed()
            saved = false
        }
        return (target, saved)
    }

    private func download(id: UInt64, login: SteamWorkshopLogin, remember: Bool, in job: URL,
                          progress: (SteamWorkshopProgress) -> Void) async throws -> (video: URL, account: String) {
        let files = job.appendingPathComponent("files.txt")
        let destination = job.appendingPathComponent("video", isDirectory: true)
        try "regex:(^|[\\\\/])project\\.json$\nregex:\\.mp4$\n".write(to: files, atomically: true, encoding: .utf8)
        var args = ["-app", String(SteamWorkshopItem.appID), "-pubfile", String(id),
                    "-dir", destination.path, "-filelist", files.path,
                    "-loginid", String(UInt32.random(in: 1...UInt32.max))]
        if remember { args.append("-remember-password") }
        do {
            let account = try await downloader.run(helper: helper, args: args, in: job, login: login, progress: progress)
            diagnostics.enter(.verify, progress: progress)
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

    static func file(in directory: URL) throws -> URL {
        let folder = try checkedDirectory(directory)
        let items = try checkedFiles(in: folder)
        let videos = items.filter { $0.pathExtension.lowercased() == "mp4" }
        if let manifest = items.first(where: { $0.path.lowercased() == folder.path.lowercased() + "/project.json" }) {
            let handle = try openFile(manifest)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: WorkshopLimits.json + 1) ?? Data()
            guard data.count <= WorkshopLimits.json else { throw SteamWorkshopError.limitExceeded }
            guard let project = try? JSONDecoder().decode(Project.self, from: data),
                  project.type.lowercased() == "video" else { throw SteamWorkshopError.notVideo }
            let relative = project.file.replacingOccurrences(of: "\\", with: "/")
            let matches = videos.filter { $0.path.lowercased() == (folder.path + "/" + relative).lowercased() }
            guard matches.count == 1 else { throw SteamWorkshopError.unsafeFile }
            return matches[0]
        }
        guard videos.count == 1 else { throw SteamWorkshopError.noVideo }
        return videos[0]
    }

    private static func checkedFiles(in folder: URL) throws -> [URL] {
        var failed = false
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
            errorHandler: { _, _ in failed = true; return false }) else { throw SteamWorkshopError.unsafeFile }
        var files: [URL] = []
        var remaining = WorkshopLimits.bytes
        for case let url as URL in entries {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw SteamWorkshopError.unsafeFile }
            if info.st_mode & S_IFMT == S_IFDIR {
                if url.path == folder.path + "/.DepotDownloader" { entries.skipDescendants() }
                continue
            }
            let isProject = url.lastPathComponent.lowercased() == "project.json"
            guard info.st_mode & S_IFMT == S_IFREG, isProject || url.pathExtension.lowercased() == "mp4"
                else { throw SteamWorkshopError.unsafeFile }
            let handle = try openFile(url)
            defer { try? handle.close() }
            guard fstat(handle.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1, info.st_size >= 0,
                  fchmod(handle.fileDescriptor, 0o600) == 0 else { throw SteamWorkshopError.unsafeFile }
            guard files.count < WorkshopLimits.files, info.st_size <= remaining,
                  !isProject || info.st_size <= WorkshopLimits.json else { throw SteamWorkshopError.limitExceeded }
            remaining -= info.st_size
            files.append(url)
        }
        guard !failed else { throw SteamWorkshopError.unsafeFile }
        return files
    }

    private static func checkedDirectory(_ folder: URL) throws -> URL {
        for directory in [folder.deletingLastPathComponent(), folder] {
            var info = stat()
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw SteamWorkshopError.unsafeFile
            }
        }
        // 枚举和 O_NOFOLLOW_ANY 都需要真实路径，macOS 的 /var 实际指向 /private/var。
        guard let path = realpath(folder.path, nil) else { throw SteamWorkshopError.unsafeFile }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    private static func openFile(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SteamWorkshopError.unsafeFile }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func install(_ source: URL, in folder: URL) async throws -> URL {
        try await Task.detached(priority: .utility) {
            let files = FileManager.default
            let root = folder.deletingLastPathComponent()
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            _ = try checkedDirectory(root)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = try checkedDirectory(folder).appendingPathComponent(source.lastPathComponent)
            var info = stat()
            if lstat(target.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw SteamWorkshopError.unsafeFile }
                _ = try files.replaceItemAt(target, withItemAt: source, options: .usingNewMetadataOnly)
            } else {
                try files.moveItem(at: source, to: target)
            }
            let handle = try openFile(target)
            defer { try? handle.close() }
            guard fchmod(handle.fileDescriptor, 0o600) == 0 else { throw SteamWorkshopError.unsafeFile }
            return target
        }.value
    }
}
