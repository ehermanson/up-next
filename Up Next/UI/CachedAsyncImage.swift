import SwiftUI
import UIKit

/// Only resize the canonical poster URL. Stored URLs stay usable by the large detail
/// header, and logos, stills, external URLs and legacy artwork keep their own sizing.
nonisolated enum PosterArtwork {
    fileprivate static let prefix = "https://image.tmdb.org/t/p/w500/"
    static let widths = [92, 154, 185, 342, 500]

    static func url(_ original: URL, pixels: CGFloat) -> URL {
        guard pixels > 0, let width = widths.first(where: { CGFloat($0) >= pixels }),
              width < 500, original.absoluteString.hasPrefix(prefix) else { return original }
        let path = original.absoluteString.dropFirst(prefix.count)
        return URL(string: "https://image.tmdb.org/t/p/w\(width)/\(path)") ?? original
    }
}

@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSURL, UIImage>()

    private init() {
        cache.countLimit = 600
        cache.totalCostLimit = 100 * 1024 * 1024 // 100 MB
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func posterPreview(for url: URL) -> UIImage? {
        guard url.absoluteString.hasPrefix(PosterArtwork.prefix) else { return nil }
        for width in PosterArtwork.widths.dropLast().reversed() {
            if let cached = image(for: PosterArtwork.url(url, pixels: CGFloat(width))) {
                return cached
            }
        }
        return nil
    }

    func store(_ image: UIImage, for url: URL) {
        // Pixel dimensions, not points: `size` is in points, so both axes need the scale factor
        // to approximate the actual decoded byte size (4 bytes/pixel, RGBA) the byte limit governs.
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }
}

/// Downloads *and decodes* off the main actor. `UIImage(data:)` alone is lazy — the JPEG is
/// decompressed on the main thread the first time it's drawn, which stacked a frame's worth of
/// poster decodes onto every tab switch and detail open. `byPreparingForDisplay()` does that
/// decompression here instead, so the image handed to SwiftUI draws without further work.
private actor ImageDownloader {
    static let shared = ImageDownloader()
    private var inFlight: [URL: Task<UIImage, any Error>] = [:]

    func image(from url: URL) async throws -> UIImage {
        if let existing = inFlight[url] {
            return try await existing.value
        }
        let task = Task { try await Self.fetchAndDecode(url) }
        inFlight[url] = task
        defer { inFlight.removeValue(forKey: url) }
        return try await task.value
    }

    // TMDB artwork URLs change when the image changes. Reuse compressed bytes across
    // launches, even offline, without competing with the metadata response cache.
    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 200 << 20, diskPath: "Artwork")
        return URLSession(configuration: configuration)
    }()

    @concurrent
    private nonisolated static func fetchAndDecode(_ url: URL) async throws -> UIImage {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
        let (data, response) = try await session.data(for: request)
        // A cached 404 or corrupt response mustn't keep this poster blank forever.
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            session.configuration.urlCache?.removeCachedResponse(for: request)
            throw URLError(.badServerResponse)
        }
        guard let image = UIImage(data: data) else {
            session.configuration.urlCache?.removeCachedResponse(for: request)
            throw URLError(.cannotDecodeContentData)
        }
        return await image.byPreparingForDisplay() ?? image
    }
}

struct CachedAsyncImage<Content: View>: View {
    let url: URL?
    var posterWidth: CGFloat? = nil
    /// Optional hook handed the decoded `UIImage` whenever one loads (cache hit or fresh
    /// download) — lets a caller derive something from the pixels (e.g. a dominant-color tint)
    /// without re-fetching. Existing call sites stay source-compatible since this defaults to nil.
    var onLoad: ((UIImage) -> Void)? = nil
    @ViewBuilder let content: (AsyncImagePhase) -> Content

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: AsyncImagePhase = .empty

    var body: some View {
        let requestURL = url.map { original in
            posterWidth.map { PosterArtwork.url(original, pixels: $0 * displayScale) } ?? original
        }
        content(phase)
            .task(id: requestURL) {
                await load(requestURL)
            }
    }

    private func load(_ requestURL: URL?) async {
        guard !Task.isCancelled else { return }
        guard let url = requestURL else {
            phase = .empty
            return
        }

        // Cache hit: assign instantly with no animation so a populated list scrolls flash-free
        // (a settle on every reused poster would strobe while scrolling).
        if let cached = ImageCache.shared.image(for: url)
            ?? self.url.flatMap({ $0 == url ? nil : ImageCache.shared.image(for: $0) }) {
            phase = .success(Image(uiImage: cached))
            onLoad?(cached)
            return
        }

        // A zoom into details can reuse the tapped thumbnail until the larger image
        // arrives. Never cache the preview under the full-resolution URL.
        let preview = ImageCache.shared.posterPreview(for: url)
        phase = preview.map { .success(Image(uiImage: $0)) } ?? .empty

        do {
            let uiImage = try await ImageDownloader.shared.image(from: url)
            ImageCache.shared.store(uiImage, for: url)
            // Shared downloads outlive individual views. Cache the result, but never let a
            // canceled URL task replace the artwork (or tint) of its newer request.
            guard !Task.isCancelled else { return }
            // Fresh download: animate the swap so callers whose `.success` view carries
            // `Motion.posterAppear` get a soft settle in. Callers without a transition are
            // unaffected — the animated assignment is a no-op for them.
            if reduceMotion {
                phase = .success(Image(uiImage: uiImage))
            } else {
                withAnimation(.easeOut(duration: 0.4)) {
                    phase = .success(Image(uiImage: uiImage))
                }
            }
            onLoad?(uiImage)
        } catch {
            guard !Task.isCancelled else { return }
            if preview == nil { phase = .failure(error) }
        }
    }
}
