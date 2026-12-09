import CoreGraphics
import Foundation
import ImageIO

public enum ImageFormat {
    public static let standardExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "tiff", "tif", "bmp", "gif"
    ]

    public static let rawExtensions: Set<String> = [
        "cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2"
    ]

    public static let supportedExtensions: Set<String> = standardExtensions.union(rawExtensions)

    public static func isSupported(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isRAW(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }
}

public struct LoadedImage: @unchecked Sendable {
    public let cgImage: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSize: Int64

    public init(cgImage: CGImage, fileSize: Int64) {
        self.cgImage = cgImage
        self.pixelWidth = cgImage.width
        self.pixelHeight = cgImage.height
        self.fileSize = fileSize
    }
}

public enum ImageLoadError: Error, Sendable {
    case failedToCreateSource
    case failedToDecode
}

private final class CachedImageBox: NSObject {
    let image: LoadedImage

    init(_ image: LoadedImage) {
        self.image = image
    }
}

private final class ThreadSafeImageNSCache: @unchecked Sendable {
    let cache = NSCache<NSURL, CachedImageBox>()

    init(totalCostLimit: Int) {
        cache.totalCostLimit = totalCostLimit
    }

    func get(_ url: URL) -> LoadedImage? {
        cache.object(forKey: url as NSURL)?.image
    }

    func set(_ image: LoadedImage, for url: URL) {
        let cost = max(1, image.pixelWidth * image.pixelHeight * 4)
        cache.setObject(CachedImageBox(image), forKey: url as NSURL, cost: cost)
    }

    func remove(_ url: URL) {
        cache.removeObject(forKey: url as NSURL)
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

public actor ImageCache {
    private let storage: ThreadSafeImageNSCache

    public init(memoryLimitBytes: Int = 512 * 1024 * 1024) {
        self.storage = ThreadSafeImageNSCache(totalCostLimit: memoryLimitBytes)
    }

    public nonisolated func cachedImage(for url: URL) -> LoadedImage? {
        storage.get(url.standardizedFileURL)
    }

    public func insert(_ image: LoadedImage, for url: URL) {
        storage.set(image, for: url.standardizedFileURL)
    }

    public func remove(for url: URL) {
        storage.remove(url.standardizedFileURL)
    }

    public nonisolated func removeAllSync() {
        storage.removeAll()
    }

    public func removeAll() {
        storage.removeAll()
    }
}

public actor ImageLoader {
    public let cache: ImageCache
    private var inFlightTasks: [URL: Task<LoadedImage, Error>] = [:]

    public init(cache: ImageCache = ImageCache()) {
        self.cache = cache
    }

    public nonisolated func cachedImage(for url: URL) -> LoadedImage? {
        cache.cachedImage(for: url)
    }

    public nonisolated func clearCacheSync() {
        cache.removeAllSync()
    }

    public func loadImage(at url: URL) async throws -> LoadedImage {
        let key = url.standardizedFileURL
        if let cached = cache.cachedImage(for: key) {
            return cached
        }

        if let existingTask = inFlightTasks[key] {
            return try await existingTask.value
        }

        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let image = try Self.decodeImage(at: key)
            try Task.checkCancellation()
            return image
        }
        inFlightTasks[key] = task

        do {
            let loaded = try await task.value
            inFlightTasks.removeValue(forKey: key)
            await cache.insert(loaded, for: key)
            return loaded
        } catch {
            inFlightTasks.removeValue(forKey: key)
            throw error
        }
    }

    public func updatePreloadWindow(urls: [URL], currentIndex: Int) async {
        guard !urls.isEmpty, urls.indices.contains(currentIndex) else {
            cancelAllInFlight()
            return
        }

        let candidateIndices = [
            currentIndex,
            currentIndex + 1,
            currentIndex + 2,
            currentIndex + 3,
            currentIndex - 1
        ].filter { urls.indices.contains($0) }
        let windowURLs = candidateIndices.map { urls[$0].standardizedFileURL }
        let windowSet = Set(windowURLs)

        for (url, task) in inFlightTasks where !windowSet.contains(url) {
            task.cancel()
            inFlightTasks.removeValue(forKey: url)
        }

        let preloadOffsets = [currentIndex + 1, currentIndex + 2, currentIndex + 3, currentIndex - 1]
            .filter { urls.indices.contains($0) }

        for index in preloadOffsets {
            let url = urls[index].standardizedFileURL
            if cache.cachedImage(for: url) != nil || inFlightTasks[url] != nil {
                continue
            }

            let cache = self.cache
            let task = Task.detached(priority: .userInitiated) { () -> LoadedImage in
                try Task.checkCancellation()
                let decoded = try Self.decodeImage(at: url)
                try Task.checkCancellation()
                await cache.insert(decoded, for: url)
                return decoded
            }
            inFlightTasks[url] = task

            Task { [weak self] in
                _ = try? await task.value
                await self?.clearTaskIfMatches(url: url, task: task)
            }
        }
    }

    public func evict(url: URL) async {
        let key = url.standardizedFileURL
        inFlightTasks[key]?.cancel()
        inFlightTasks.removeValue(forKey: key)
        await cache.remove(for: key)
    }

    public func cancelAllAndClearCache() async {
        cancelAllInFlight()
        await cache.removeAll()
    }

    private func cancelAllInFlight() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
    }

    private func clearTaskIfMatches(url: URL, task: Task<LoadedImage, Error>) {
        if let current = inFlightTasks[url], current == task {
            inFlightTasks.removeValue(forKey: url)
        }
    }

    public static func decodeImage(at url: URL) throws -> LoadedImage {
        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            throw ImageLoadError.failedToCreateSource
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawOrientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up
        let origWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let origHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0

        if ImageFormat.isRAW(url) {
            let maxPixelSize = max(origWidth, origHeight, 6000)
            let previewOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, previewOptions as CFDictionary) {
                let largeEnough = preview.width >= 1024
                    || preview.height >= 1024
                    || (origWidth > 0 && preview.width >= origWidth)
                if largeEnough {
                    return LoadedImage(cgImage: preview, fileSize: fileSize)
                }
            }
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
            throw ImageLoadError.failedToDecode
        }

        let orientedImage = orientation == .up ? cgImage : orientCGImage(cgImage, orientation: orientation)
        return LoadedImage(cgImage: orientedImage, fileSize: fileSize)
    }

    static func orientCGImage(_ cgImage: CGImage, orientation: CGImagePropertyOrientation) -> CGImage {
        guard orientation != .up else { return cgImage }

        let width = cgImage.width
        let height = cgImage.height
        let w = CGFloat(width)
        let h = CGFloat(height)

        let swapsAxes: Bool
        switch orientation {
        case .leftMirrored, .right, .rightMirrored, .left:
            swapsAxes = true
        default:
            swapsAxes = false
        }

        let targetWidth = swapsAxes ? height : width
        let targetHeight = swapsAxes ? width : height

        let preferredColorSpace: CGColorSpace
        if let cs = cgImage.colorSpace, cs.model == .rgb, cs.supportsOutput {
            preferredColorSpace = cs
        } else {
            preferredColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredColorSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        )

        guard let ctx = context else {
            return cgImage
        }

        ctx.interpolationQuality = .high

        let transform: CGAffineTransform
        switch orientation {
        case .up:
            transform = .identity
        case .upMirrored:
            transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case .down:
            transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case .downMirrored:
            transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case .leftMirrored:
            transform = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case .right:
            transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case .rightMirrored:
            transform = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case .left:
            transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        }

        ctx.concatenate(transform)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        return ctx.makeImage() ?? cgImage
    }
}
