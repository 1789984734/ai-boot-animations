import Foundation

struct DownloadedWallpaper: Hashable {
    let url: URL
    let fileSize: Int64
    let modifiedAt: Date

    var name: String { url.deletingPathExtension().lastPathComponent }
}

enum DownloadedWallpaperError: LocalizedError {
    case cannotReadLibrary
    case unavailable
    case settingsWriteFailed
    case trashAndRestoreFailed

    var errorDescription: String? {
        switch self {
        case .cannotReadLibrary: return "无法读取已下载壁纸。"
        case .unavailable: return "这段壁纸已不在下载目录中。"
        case .settingsWriteFailed: return "无法保存循环背景设置。"
        case .trashAndRestoreFailed: return "无法移到废纸篓。受影响的应用已清除循环背景。"
        }
    }
}

struct DownloadedWallpaperLibrary {
    private static let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
    private let directory: URL

    init(appSupport: URL) {
        directory = SteamWorkshopVideo.downloadDirectory(in: appSupport)
    }

    func list() throws -> [DownloadedWallpaper] {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let files = FileManager.default
        guard files.fileExists(atPath: root.path) else { return [] }
        var scanError: Error?
        guard let entries = files.enumerator(at: root, includingPropertiesForKeys: Array(Self.fileKeys),
                                             options: .skipsHiddenFiles, errorHandler: { _, error in
            scanError = error
            return false
        }) else { throw DownloadedWallpaperError.cannotReadLibrary }

        var wallpapers: [DownloadedWallpaper] = []
        for case let url as URL in entries {
            guard url.pathExtension.lowercased() == "mp4",
                  let values = try? url.resourceValues(forKeys: Self.fileKeys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            wallpapers.append(DownloadedWallpaper(url: url.standardizedFileURL, fileSize: Int64(values.fileSize ?? 0),
                                                  modifiedAt: values.contentModificationDate ?? .distantPast))
        }
        if let scanError { throw scanError }
        return wallpapers.sorted {
            if $0.modifiedAt != $1.modifiedAt { return $0.modifiedAt > $1.modifiedAt }
            return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }

    func existingURL(for wallpaper: DownloadedWallpaper) throws -> URL {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let url = URL(fileURLWithPath: wallpaper.url.path).standardizedFileURL
        guard url.pathExtension.lowercased() == "mp4", url.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath().path == url.path,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw DownloadedWallpaperError.unavailable
        }
        return url
    }

    func moveToTrash(_ wallpaper: DownloadedWallpaper) throws {
        try FileManager.default.trashItem(at: existingURL(for: wallpaper), resultingItemURL: nil)
    }
}
