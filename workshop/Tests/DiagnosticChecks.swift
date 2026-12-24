import Foundation

@MainActor
enum DiagnosticChecks {
    static func run(in folder: URL) async throws {
        let log = folder.appendingPathComponent("workshop.log")
        let diagnostics = WorkshopDiagnostics(file: log)
        let downloader = SteamWorkshopDownloader(diagnostics: diagnostics)
        let login = SteamWorkshopLogin.saved(.init(account: "secretUser", configuration: Data("secretToken".utf8)))

        // Only synthetic prompts and pipe content. No Steam requests or Keychain operations.
        func exercise(_ text: String, _ expected: SteamWorkshopError, _ hint: String) async throws {
            diagnostics.begin(login)
            do {
                _ = try await downloader.run(helper: URL(fileURLWithPath: "/bin/sh"),
                    args: ["-c", text], in: folder, login: login, progress: { _ in })
                preconditionFailure("Expected a failure")
            } catch let failure as SteamWorkshopError {
                diagnostics.failed(failure)
                precondition(failure == expected)
                let message = diagnostics.message(failure)
                precondition(message.contains(hint), "unexpected error title for \(failure.rawValue): \(message)")
                precondition(!message.contains("secret") && !diagnostics.report.contains("secret"))
            }
        }
        try await exercise("""
            echo WORKSHOP_STAGE connect
            echo WORKSHOP_STAGE authenticate
            echo WORKSHOP_QR https://s.team/secretQR
            echo WORKSHOP_CODE email retry
            echo WORKSHOP_SIGNED_IN secretUser
            echo "https://example.invalid/secretLink /Users/secretName/file?token=secretToken"
            echo WORKSHOP_STAGE secretStage
            echo WORKSHOP_SESSION_EXPIRED >&2
            echo WORKSHOP_STAGE manifest
            echo WORKSHOP_HTTP 403
            exit 1
            """, .accessDenied, "获取下载清单失败（HTTP 403）")
        precondition(diagnostics.report.contains("stage=details"))
        precondition(diagnostics.report.contains("stage=manifest error=accessDenied status=HTTP-403"))
        try await exercise("echo WORKSHOP_STAGE files; echo WORKSHOP_ERROR timeout", .timeout, "下载壁纸文件失败")
        precondition(!diagnostics.report.contains("manifest"))
        try await exercise("echo WORKSHOP_ERROR rateLimited 84", .rateLimited, "Steam 84")
        try await exercise("echo WORKSHOP_PASSWORD", .sessionRead, "会话已保留")
        try await exercise("echo WORKSHOP_SESSION_EXPIRED", .sessionExpired, "已失效")
        try await exercise("echo WORKSHOP_ERROR secretToken", .downloadFailed, "复制诊断")
        try await exercise("echo WORKSHOP_ERROR sessionExpired", .downloadFailed, "复制诊断")
        try await exercise("echo WORKSHOP_STAGE connect; exit 3", .downloadFailed, "连接 Steam 失败")
        precondition(diagnostics.report.contains("exit=3"))
        try await exercise("kill -TERM $$", .interrupted, "意外退出")
        precondition(diagnostics.report.contains("signal="))
        try await checkSuccess(downloader, folder: folder)
        try checkLog(log, diagnostics: diagnostics)
        print("Stage, HTTP, authentication, exit, redaction and private log checks passed")
    }

    private static func checkSuccess(_ downloader: SteamWorkshopDownloader, folder: URL) async throws {
        let login = SteamWorkshopLogin.credentials(account: "secretUser", password: "secretPassword")
        downloader.diagnostics.begin(login)
        let account = try await downloader.run(helper: URL(fileURLWithPath: "/bin/sh"), args: ["-c", """
            echo WORKSHOP_PASSWORD
            read -r pwd
            test "$pwd" = secretPassword || exit 1
            echo "$pwd"
            echo WORKSHOP_SIGNED_IN secretUser
            echo WORKSHOP_STAGE files
            """], in: folder, login: login, progress: { _ in })
        downloader.diagnostics.completed()
        precondition(account == "secretUser" && downloader.diagnostics.report.contains("success"))
        precondition(!downloader.diagnostics.report.contains("secret"))
    }

    private static func checkLog(_ log: URL, diagnostics: WorkshopDiagnostics) throws {
        let files = FileManager.default
        let history = try String(contentsOf: log, encoding: .utf8)
        precondition(!history.contains("secret") && !history.contains("https:") && !history.contains("/Users/"))
        precondition(history.contains("stage=manifest") && history.hasSuffix(diagnostics.report))
        let permissions = try files.attributesOfItem(atPath: log.path)[.posixPermissions] as? Int
        precondition(permissions == 0o600)
        precondition(SteamWorkshopError.classify(URLError(.timedOut)) == .timeout)
        precondition(SteamWorkshopError.classify(URLError(.cannotFindHost)) == .dns)
        precondition(SteamWorkshopError.classify(URLError(.secureConnectionFailed)) == .tls)
        try Data(count: 256 * 1024).write(to: log)
        diagnostics.begin(.qr)
        let limited = try Data(contentsOf: log)
        precondition(limited == Data(diagnostics.report.utf8))
        let symlink = log.appendingPathExtension("link")
        try files.createSymbolicLink(at: symlink, withDestinationURL: log)
        WorkshopDiagnostics(file: symlink).begin(.qr)
        let unchanged = try Data(contentsOf: log)
        precondition(unchanged == limited)
    }
}
