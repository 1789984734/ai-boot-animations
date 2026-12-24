import Foundation

let logURL = URL(fileURLWithPath: "/dev/null")

@main
struct MediaChecks {
    static let files = FileManager.default

    static func main() async throws {
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let video = root.appendingPathComponent("测试.mp4")
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        try files.copyItem(at: input, to: video)
        let playable = await canPlayLoopVideo(video)
        precondition(playable)
        try checkContainer(video)
        try checkDownloads(in: root, video: video)
        try checkLimits(in: root)
        try await DiagnosticChecks.run(in: root)
        let link = "https://steamcommunity.com/sharedfiles/filedetails/?id=123"
        precondition(SteamWorkshopItem.id(from: link) == 123)
        precondition(SteamWorkshopItem.id(from: link + "&id=456") == nil)
        precondition(SteamWorkshopItem.id(from: link.replacingOccurrences(of: ".com/", with: ".com.invalid/")) == nil)
        print("MP4, paths, permissions, link and size checks passed")
    }

    static func checkContainer(_ url: URL) throws {
        let input = try Data(contentsOf: url)
        defer { try? input.write(to: url) }
        var external = input
        let entry = external.range(of: Data("url \0\0\0\u{1}".utf8))!
        external[entry.upperBound - 1] = 0
        var alias = input
        alias.replaceSubrange(entry.prefix(4), with: "alis".utf8)
        var overflow = input
        overflow.replaceSubrange(0..<4, with: [0, 0, 0, 1])
        overflow.replaceSubrange(8..<16, with: [UInt8](repeating: 255, count: 8))
        for invalid in [external, alias, overflow, Data(input.dropLast()), Data("#EXTM3U\n".utf8)] {
            try invalid.write(to: url)
            precondition(LocalMP4(url) == nil)
        }
        precondition(LocalMP4(URL(string: "https://example.invalid/movie.mp4")!) == nil)
    }

    static func checkDownloads(in root: URL, video: URL) throws {
        let file = root.appendingPathComponent("project.json")
        let metadata = root.appendingPathComponent(".DepotDownloader")
        try files.createDirectory(at: metadata, withIntermediateDirectories: false)
        try Data().write(to: metadata.appendingPathComponent("internal.config"))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: video.path)
        try Data(#"{"type":"video","file":"测试.mp4"}"#.utf8).write(to: file)
        let checked = try SteamWorkshopVideo.file(in: root)
        precondition(checked.lastPathComponent == video.lastPathComponent && !files.isExecutableFile(atPath: checked.path))
        try Data(#"{"type":"video","file":"../测试.mp4"}"#.utf8).write(to: file)
        expectRejection(root)
        try files.removeItem(at: file)
        let alias = root.appendingPathComponent("alias.mp4")
        try files.createSymbolicLink(at: alias, withDestinationURL: video)
        precondition(LocalMP4(alias) == nil)
        expectRejection(root)
        try files.removeItem(at: alias)
        try files.linkItem(at: video, to: alias)
        expectRejection(root)
        try files.removeItem(at: alias)
    }

    static func checkLimits(in root: URL) throws {
        for (name, length) in [("project.json", 1_048_577), ("large.mp4", 2_147_483_649)] {
            let url = root.appendingPathComponent(name)
            try Data().write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(length))
            try handle.close()
            expectRejection(root, limit: true)
            try files.removeItem(at: url)
        }
        for index in 1...16 { try Data().write(to: root.appendingPathComponent("\(index).mp4")) }
        expectRejection(root, limit: true)
    }

    static func expectRejection(_ root: URL, limit: Bool = false) {
        do {
            _ = try SteamWorkshopVideo.file(in: root)
            fatalError("unsafe download accepted")
        } catch SteamWorkshopError.limitExceeded where limit {
        } catch SteamWorkshopError.unsafeFile where !limit {
        } catch { fatalError("unexpected error \(error)") }
    }
}
