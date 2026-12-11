import AppKit
import RollpickCore

private struct SendableCGImage: @unchecked Sendable {
    let image: CGImage
}

private actor ThumbnailFetchLimiter {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(permits: Int) {
        self.permits = max(1, permits)
    }

    func fetch(url: URL, maximumPixelSize: Int, extractor: ImageIORenditionExtractor) async -> SendableCGImage? {
        await acquire()
        if Task.isCancelled {
            release()
            return nil
        }
        let result = await Task.detached(priority: .utility) {
            try? extractor.extractCGImageThumbnail(url: url, maximumPixelSize: maximumPixelSize)
        }.value
        release()
        guard !Task.isCancelled, let result else {
            return nil
        }
        return SendableCGImage(image: result)
    }

    private func acquire() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume()
        } else {
            permits += 1
        }
    }
}

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()
    private let extractor = ImageIORenditionExtractor()
    private let limiter = ThumbnailFetchLimiter(permits: 4)

    init() {
        // Decoded bytes, so a few full-size viewer renditions cannot crowd out every grid thumbnail.
        cache.totalCostLimit = 600 * 1_024 * 1_024
    }

    func cachedImage(for url: URL, maximumPixelSize: Int) -> NSImage? {
        cache.object(forKey: Self.key(url, maximumPixelSize))
    }

    func image(for url: URL, maximumPixelSize: Int = 512) async -> NSImage? {
        let key = Self.key(url, maximumPixelSize)
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let fetched = await limiter.fetch(
            url: url,
            maximumPixelSize: maximumPixelSize,
            extractor: extractor
        ) else {
            return nil
        }
        let size = NSSize(width: fetched.image.width, height: fetched.image.height)
        let image = NSImage(cgImage: fetched.image, size: size)
        cache.setObject(image, forKey: key, cost: fetched.image.bytesPerRow * fetched.image.height)
        return image
    }

    private static func key(_ url: URL, _ maximumPixelSize: Int) -> NSString {
        "\(maximumPixelSize):\(url.path)" as NSString
    }
}
