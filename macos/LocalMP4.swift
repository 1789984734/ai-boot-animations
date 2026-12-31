import AVFoundation
import Darwin

/// 本地导入、下载、缩略图和实际播放都经过同一道检查。只读取容器头，不扫描整段视频。
struct LocalMP4 {
    let asset: AVURLAsset

    init?(_ url: URL) {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.pathExtension.lowercased() == "mp4",
              (try? MP4Structure.check(url)) != nil else { return nil }
        var options: [String: Any] = [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue),
            AVURLAssetShouldSupportAliasDataReferencesKey: false
        ]
        if #available(macOS 14, *) { options[AVURLAssetOverrideMIMETypeKey] = "video/mp4" }
        asset = AVURLAsset(url: url, options: options)
    }
}

private struct MP4Structure {
    private enum Invalid: Error { case container }
    private struct Box {
        let type: String
        let body: Range<UInt64>
    }

    private let fd: Int32
    private var remainingBoxes = 16_384
    private var moovRange: Range<UInt64> = 0..<0
    private var moovBytes: [UInt8] = []
    private static let maxCachedMoov: UInt64 = 64 * 1024 * 1024
    private static let topLevel: Set<String> = [
        "ftyp", "moov", "mdat", "free", "skip", "wide", "uuid", "moof", "sidx", "styp", "mfra", "prft", "pdin", "emsg"
    ]
    private static let brands: Set<String> = [
        "isom", "iso2", "iso3", "iso4", "iso5", "iso6", "iso7", "iso8", "iso9", "mp41", "mp42",
        "avc1", "hvc1", "hev1", "av01", "M4V ", "dash", "cmfc", "cmfs"
    ]

    static func check(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Invalid.container }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            throw Invalid.container
        }
        var reader = MP4Structure(fd: fd)
        try reader.checkMovie(size: UInt64(info.st_size))
    }

    private mutating func checkMovie(size: UInt64) throws {
        let top = try boxes(in: 0..<size)
        guard top.first?.type == "ftyp", top.allSatisfy({ Self.topLevel.contains($0.type) }),
              top.contains(where: { $0.type == "mdat" && !$0.body.isEmpty }) else { throw Invalid.container }
        let header = try one("ftyp", in: top)
        guard (8...1024).contains(header.count), header.count.isMultiple(of: 4) else { throw Invalid.container }
        let data = try read(at: header.lowerBound, count: header.count)
        guard stride(from: 0, to: data.count, by: 4).contains(where: {
            $0 != 4 && Self.brands.contains(String(decoding: data[$0..<$0 + 4], as: UTF8.self))
        }) else { throw Invalid.container }

        let moov = try one("moov", in: top)
        cacheMoov(moov)
        let movie = try boxes(in: moov)
        let tracks = movie.filter { $0.type == "trak" }
        guard try one("mvhd", in: movie).count >= 100, (1...32).contains(tracks.count),
              !movie.contains(where: { ["rmra", "cmov"].contains($0.type) }) else { throw Invalid.container }
        var hasVideo = false
        for track in tracks {
            if try checkTrack(track.body) { hasVideo = true }
        }
        guard hasVideo else { throw Invalid.container }
    }

    /// 所有轨道（包括静音的音轨）只能使用指向当前文件的 url 条目。
    private mutating func checkTrack(_ range: Range<UInt64>) throws -> Bool {
        let track = try boxes(in: range)
        let media = try boxes(in: one("mdia", in: track))
        let handler = try one("hdlr", in: media)
        guard handler.count >= 12 else { throw Invalid.container }
        let info = try boxes(in: one("minf", in: media))
        let data = try boxes(in: one("dinf", in: info))
        let references = try entries(one("dref", in: data))
        for entry in references {
            guard entry.type == "url ", entry.body.count == 4,
                  try read(at: entry.body.lowerBound, count: 4) == [0, 0, 0, 1] else { throw Invalid.container }
        }
        let samples = try boxes(in: one("stbl", in: info))
        for format in try entries(one("stsd", in: samples)) {
            guard format.body.count >= 8 else { throw Invalid.container }
            let index = try number(at: format.body.lowerBound + 6, count: 2)
            guard index > 0, index <= references.count else { throw Invalid.container }
        }
        return try read(at: handler.lowerBound + 8, count: 4) == Array("vide".utf8)
    }

    private mutating func entries(_ body: Range<UInt64>) throws -> [Box] {
        guard body.count >= 8 else { throw Invalid.container }
        let count = try number(at: body.lowerBound + 4, count: 4)
        guard (1...256).contains(count) else { throw Invalid.container }
        let result = try boxes(in: (body.lowerBound + 8)..<body.upperBound)
        guard result.count == count else { throw Invalid.container }
        return result
    }

    private func one(_ type: String, in boxes: [Box]) throws -> Range<UInt64> {
        let matches = boxes.filter { $0.type == type }
        guard matches.count == 1 else { throw Invalid.container }
        return matches[0].body
    }

    private mutating func boxes(in range: Range<UInt64>) throws -> [Box] {
        var result: [Box] = []
        var offset = range.lowerBound
        while offset < range.upperBound {
            let available = range.upperBound - offset
            guard remainingBoxes > 0, available >= 8 else { throw Invalid.container }
            remainingBoxes -= 1
            let header = try read(at: offset, count: 8)
            let type = String(decoding: header.suffix(4), as: UTF8.self)
            var size = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var length: UInt64 = 8
            if size == 1 {
                guard available >= 16 else { throw Invalid.container }
                size = try number(at: offset + 8, count: 8)
                length = 16
            } else if size == 0 {
                size = available
            }
            guard length <= size, size <= available else { throw Invalid.container }
            result.append(Box(type: type, body: (offset + length)..<(offset + size)))
            offset += size
        }
        return result
    }

    private func number(at offset: UInt64, count: Int) throws -> UInt64 {
        try read(at: offset, count: count).reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// 把整个 moov 一次性读进内存，后面的 box 解析直接切片，避免几十上百次 seek/read 系统调用。
    private mutating func cacheMoov(_ range: Range<UInt64>) {
        guard range.count > 0, range.count <= Self.maxCachedMoov else { return }
        guard let bytes = try? pread(at: range.lowerBound, count: Int(range.count)) else { return }
        moovRange = range
        moovBytes = bytes
    }

    private func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard count >= 0 else { throw Invalid.container }
        if !moovBytes.isEmpty, offset >= moovRange.lowerBound,
           UInt64(count) <= moovRange.upperBound - offset {
            let start = Int(offset - moovRange.lowerBound)
            return Array(moovBytes[start..<(start + count)])
        }
        return try pread(at: offset, count: count)
    }

    private func pread(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        try buffer.withUnsafeMutableBufferPointer { ptr in
            var done = 0
            while done < count {
                let n = Darwin.pread(fd, ptr.baseAddress! + done, count - done, off_t(offset) + off_t(done))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Invalid.container
                }
                guard n > 0 else { throw Invalid.container }
                done += n
            }
        }
        return buffer
    }
}
