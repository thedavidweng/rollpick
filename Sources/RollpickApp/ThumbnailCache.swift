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
        cache.countLimit = 1_200
    }

    func image(for url: URL, maximumPixelSize: Int = 512) async -> NSImage? {
        let key = "\(maximumPixelSize):\(url.path)" as NSString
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
        cache.setObject(image, forKey: key)
        return image
    }
}
