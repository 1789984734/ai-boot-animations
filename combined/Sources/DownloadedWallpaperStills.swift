import AppKit
import AVFoundation

@MainActor
final class DownloadedWallpaperStills {
    enum Kind: Hashable {
        case thumbnail, poster

        var maximumSize: CGSize {
            switch self {
            case .thumbnail: return CGSize(width: 144, height: 80)
            case .poster: return CGSize(width: 700, height: 394)
            }
        }
    }

    private struct Request: Equatable {
        let wallpaper: DownloadedWallpaper
        let kind: Kind
    }

    private enum CachedImage {
        case image(NSImage)
        case unavailable
    }

    private let didLoad: (DownloadedWallpaper, Kind, NSImage) -> Void
    private var thumbnails: [DownloadedWallpaper: CachedImage] = [:]
    private var posterCache: (wallpaper: DownloadedWallpaper, image: CachedImage)?
    private var pending: [Request] = []
    private var current: Request?
    private var worker: Task<Void, Never>?
    private var generator: AVAssetImageGenerator?
    private var isClosed = false

    init(didLoad: @escaping (DownloadedWallpaper, Kind, NSImage) -> Void) {
        self.didLoad = didLoad
    }

    func thumbnail(for wallpaper: DownloadedWallpaper) -> NSImage? {
        image(for: Request(wallpaper: wallpaper, kind: .thumbnail), cached: thumbnails[wallpaper])
    }

    func poster(for wallpaper: DownloadedWallpaper?) -> NSImage? {
        pending.removeAll { $0.kind == .poster }
        guard let wallpaper else { return nil }
        let cached = posterCache?.wallpaper == wallpaper ? posterCache?.image : nil
        return image(for: Request(wallpaper: wallpaper, kind: .poster), cached: cached)
    }

    private func image(for request: Request, cached: CachedImage?) -> NSImage? {
        if let cached {
            if case .image(let image) = cached { return image }
            return nil
        }
        guard !isClosed, current != request, !pending.contains(request) else { return nil }
        if request.kind == .poster { pending.insert(request, at: 0) }
        else { pending.append(request) }
        if worker == nil {
            worker = Task { @MainActor [weak self] in await self?.loadPending() }
        }
        return nil
    }

    func close() {
        isClosed = true
        worker?.cancel()
        generator?.cancelAllCGImageGeneration()
        pending.removeAll()
        thumbnails.removeAll()
        posterCache = nil
    }

    private func loadPending() async {
        defer { worker = nil }
        while !pending.isEmpty, !Task.isCancelled {
            let request = pending.removeFirst()
            current = request
            let asset = await Task.detached(priority: .userInitiated) { LocalMP4(request.wallpaper.url)?.asset }.value
            let image = await makeImage(for: request, asset: asset)
            current = nil
            guard !Task.isCancelled else { return }
            let cached: CachedImage = image.map(CachedImage.image) ?? .unavailable
            switch request.kind {
            case .thumbnail: thumbnails[request.wallpaper] = cached
            case .poster: posterCache = (request.wallpaper, cached)
            }
            if let image { didLoad(request.wallpaper, request.kind, image) }
        }
    }

    private func makeImage(for request: Request, asset: AVURLAsset?) async -> NSImage? {
        guard let asset else { return nil }
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        guard !Task.isCancelled else { return nil }

        let seconds = duration.isFinite && duration > 0 ? min(1, duration * 0.15) : 0
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = request.kind.maximumSize
        let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        self.generator = generator
        defer { self.generator = nil }

        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        guard let frame = try? await generator.image(at: time), !Task.isCancelled else { return nil }
        return NSImage(cgImage: frame.image, size: .zero)
    }
}
