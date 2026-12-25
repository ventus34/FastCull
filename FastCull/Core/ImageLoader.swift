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

    static func files(in folder: URL, includingProperties keys: [URLResourceKey] = []) throws -> [URL] {
        let contents = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey] + keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        )
        return contents.filter { url in
            guard !url.lastPathComponent.hasPrefix("."), isSupported(url) else { return false }
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
        }
    }
}

public struct ExifMetadata: Equatable, Sendable {
    public let lensModel: String?
    public let focalLength: Double?
    public let fNumber: Double?
    public let dateTimeOriginal: Date?
    public let exposureTime: Double?
    public let iso: Int?
    public let cameraModel: String?

    public init(
        lensModel: String? = nil,
        focalLength: Double? = nil,
        fNumber: Double? = nil,
        dateTimeOriginal: Date? = nil,
        exposureTime: Double? = nil,
        iso: Int? = nil,
        cameraModel: String? = nil
    ) {
        self.lensModel = lensModel
        self.focalLength = focalLength
        self.fNumber = fNumber
        self.dateTimeOriginal = dateTimeOriginal
        self.exposureTime = exposureTime
        self.iso = iso
        self.cameraModel = cameraModel
    }

    public var lensDisplayText: String? {
        if let lensModel, !lensModel.isEmpty {
            return lensModel
        }
        if let focalLength, focalLength.isFinite, focalLength > 0 {
            return Self.formatFocalLength(focalLength)
        }
        return nil
    }

    public var apertureText: String? {
        guard let fNumber, fNumber.isFinite, fNumber > 0 else { return nil }
        let rounded = fNumber.rounded()
        if abs(rounded - fNumber) < 0.05 {
            return String(format: "f/%.0f", rounded)
        }
        return String(format: "f/%.1f", fNumber)
    }

    public var dateText: String? {
        guard let dateTimeOriginal else { return nil }
        return Self.dateFormatterLock.withLock {
            Self.displayFormatter.string(from: dateTimeOriginal)
        }
    }

    public var shutterText: String? {
        guard let exposureTime, exposureTime.isFinite, exposureTime > 0 else { return nil }
        if exposureTime < 1,
           let denominator = Int(exactly: (1 / exposureTime).rounded()),
           denominator > 1, abs(exposureTime * Double(denominator) - 1) <= 0.01 {
            return "1/\(denominator)s"
        }
        return String(format: "%.4gs", exposureTime)
    }

    public var isoText: String? {
        guard let iso, iso > 0 else { return nil }
        return "ISO \(iso)"
    }

    public var isEmpty: Bool {
        lensDisplayText == nil && apertureText == nil && dateTimeOriginal == nil
            && shutterText == nil && isoText == nil && cameraModel?.isEmpty != false
    }

    public var tooltipSummary: String {
        var lines: [String] = []
        if let cameraModel, !cameraModel.isEmpty {
            lines.append("Camera: \(cameraModel)")
        }
        if let lensModel, !lensModel.isEmpty {
            lines.append("Lens: \(lensModel)")
        }
        if let focalLength, focalLength.isFinite, focalLength > 0 {
            lines.append("Focal Length: \(Self.formatFocalLength(focalLength))")
        }
        if let apertureText {
            lines.append("Aperture: \(apertureText)")
        }
        if let shutterText {
            lines.append("Shutter: \(shutterText)")
        }
        if let iso, iso > 0 {
            lines.append("ISO: \(iso)")
        }
        if let dateText {
            lines.append("Captured: \(dateText)")
        }
        return lines.joined(separator: "\n")
    }

    public static func parse(from properties: [CFString: Any]?) -> ExifMetadata? {
        guard let properties else { return nil }
        let exifDict = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let auxDict = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        let tiffDict = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        let rawLens = (exifDict?[kCGImagePropertyExifLensModel] as? String)
            ?? (auxDict?[kCGImagePropertyExifAuxLensModel] as? String)
        let lensModel = rawLens?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLens = (lensModel?.isEmpty == false) ? lensModel : nil

        let focalLength = (exifDict?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue
        let fNumber = (exifDict?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let exposureTime = (exifDict?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let iso = (exifDict?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue

        let rawCamera = (tiffDict?[kCGImagePropertyTIFFModel] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cameraModel = (rawCamera?.isEmpty == false) ? rawCamera : nil

        let rawDateString = (exifDict?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exifDict?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiffDict?[kCGImagePropertyTIFFDateTime] as? String)
        let dateTimeOriginal = rawDateString.flatMap(parseExifDate)

        let metadata = ExifMetadata(
            lensModel: cleanLens,
            focalLength: focalLength,
            fNumber: fNumber,
            dateTimeOriginal: dateTimeOriginal,
            exposureTime: exposureTime,
            iso: iso,
            cameraModel: cameraModel
        )

        return metadata.isEmpty ? nil : metadata
    }

    private static func formatFocalLength(_ value: Double) -> String {
        let rounded = value.rounded()
        if abs(rounded - value) < 0.05 {
            return String(format: "%.0fmm", rounded)
        }
        return String(format: "%.1fmm", value)
    }

    private static let dateFormatterLock = NSLock()
    private static let parseFormatters: [DateFormatter] = {
        ["yyyy:MM:dd HH:mm:ss", "yyyy:MM:dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss"].map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            return formatter
        }
    }()
    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static func parseExifDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        return dateFormatterLock.withLock {
            for formatter in parseFormatters {
                if let date = formatter.date(from: trimmed) {
                    return date
                }
            }
            return nil
        }
    }
}

public struct LoadedImage: @unchecked Sendable {
    public let cgImage: CGImage
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let fileSize: Int64
    public let exif: ExifMetadata?
    let fileVersion: PhotoFileVersion?

    public init(cgImage: CGImage, fileSize: Int64, exif: ExifMetadata? = nil) {
        self.init(cgImage: cgImage, fileSize: fileSize, exif: exif, fileVersion: nil)
    }

    init(cgImage: CGImage, fileSize: Int64, exif: ExifMetadata?, fileVersion: PhotoFileVersion?) {
        self.cgImage = cgImage
        self.pixelWidth = cgImage.width
        self.pixelHeight = cgImage.height
        self.fileSize = fileSize
        self.exif = exif
        self.fileVersion = fileVersion
    }
}

public enum ImageLoadError: Error, Sendable {
    case failedToCreateSource
    case failedToDecode
    case fileChanged
}

private final class CachedImageBox: NSObject {
    let image: LoadedImage

    init(_ image: LoadedImage) {
        self.image = image
    }
}

public final class ImageCache: @unchecked Sendable {
    // NSCache synchronizes access, including lookups from the main actor during navigation.
    private let storage = NSCache<NSURL, CachedImageBox>()

    public init(memoryLimitBytes: Int = 512 * 1024 * 1024) {
        storage.totalCostLimit = memoryLimitBytes
    }

    public func cachedImage(for url: URL) -> LoadedImage? {
        let key = url.standardizedFileURL
        guard let image = storage.object(forKey: key as NSURL)?.image, let version = image.fileVersion,
              version == PhotoFileVersion(at: key) else { return nil }
        return image
    }

    static func estimatedByteCost(for cgImage: CGImage) -> Int {
        max(1, cgImage.bytesPerRow * cgImage.height)
    }

    public func insert(_ image: LoadedImage, for url: URL) {
        let cost = Self.estimatedByteCost(for: image.cgImage)
        storage.setObject(CachedImageBox(image), forKey: url.standardizedFileURL as NSURL, cost: cost)
    }

    public func remove(for url: URL) {
        storage.removeObject(forKey: url.standardizedFileURL as NSURL)
    }

    public func removeAll() {
        storage.removeAllObjects()
    }
}

public actor ImageLoader {
    public nonisolated let cache: ImageCache
    private var inFlightTasks: [URL: Task<LoadedImage, Error>] = [:]

    public init(cache: ImageCache = ImageCache()) {
        self.cache = cache
    }

    public nonisolated func cachedImage(for url: URL) -> LoadedImage? {
        cache.cachedImage(for: url)
    }

    public nonisolated func clearCacheSync() {
        cache.removeAll()
    }

    public func loadImage(at url: URL) async throws -> LoadedImage {
        let key = url.standardizedFileURL
        if let cached = cache.cachedImage(for: key) {
            return cached
        }

        let task = inFlightTasks[key] ?? startDecode(at: key)
        let result = await task.result
        return try completeDecode(task, at: key, result: result)
    }

    private func startDecode(at url: URL) -> Task<LoadedImage, Error> {
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let image = try Self.decodeImage(at: url)
            try Task.checkCancellation()
            return image
        }
        inFlightTasks[url] = task
        return task
    }

    public func updatePreloadWindow(urls: [URL], currentIndex: Int) {
        guard urls.indices.contains(currentIndex) else {
            cancelAllInFlight()
            return
        }

        let neighbors = [1, 2, 3, -1].map { currentIndex + $0 }
            .filter { urls.indices.contains($0) }
            .map { urls[$0].standardizedFileURL }
        let window = Set(neighbors + [urls[currentIndex].standardizedFileURL])

        for (url, task) in inFlightTasks where !window.contains(url) {
            task.cancel()
            inFlightTasks.removeValue(forKey: url)
        }

        for url in neighbors {
            if cache.cachedImage(for: url) != nil || inFlightTasks[url] != nil {
                continue
            }

            let task = startDecode(at: url)
            Task { [weak self] in
                let result = await task.result
                _ = try? await self?.completeDecode(task, at: url, result: result)
            }
        }
    }

    public func evict(url: URL) {
        let key = url.standardizedFileURL
        inFlightTasks[key]?.cancel()
        inFlightTasks.removeValue(forKey: key)
        cache.remove(for: key)
    }

    public func cancelAllAndClearCache() {
        cancelAllInFlight()
        cache.removeAll()
    }

    private func cancelAllInFlight() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
    }

    private func completeDecode(
        _ task: Task<LoadedImage, Error>,
        at url: URL,
        result: Result<LoadedImage, Error>
    ) throws -> LoadedImage {
        // A waiter may finish after eviction or after another waiter has cached the result.
        let isCurrentTask = inFlightTasks[url] == task
        if isCurrentTask {
            inFlightTasks.removeValue(forKey: url)
        }
        guard !task.isCancelled else { throw CancellationError() }
        let image = try result.get()
        if let version = image.fileVersion {
            guard version == PhotoFileVersion(at: url) else { throw ImageLoadError.fileChanged }
            if isCurrentTask { cache.insert(image, for: url) }
        }
        return image
    }

    public static func decodeImage(at url: URL) throws -> LoadedImage {
        try decodeImage(at: url, allowRAWPreview: true)
    }

    public static func decodeFullResolutionImage(at url: URL) throws -> LoadedImage {
        try decodeImage(at: url, allowRAWPreview: false)
    }

    static func fullResolutionDimensions(at url: URL) throws -> (width: Int, height: Int) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
            throw ImageLoadError.failedToCreateSource
        }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           width > 0, height > 0 {
            return swapsAxes(orientation(from: properties)) ? (height, width) : (width, height)
        }
        let decoded = try decodeFullResolutionImage(at: url)
        return (decoded.pixelWidth, decoded.pixelHeight)
    }

    private static func orientation(from properties: [CFString: Any]?) -> CGImagePropertyOrientation {
        let rawValue = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        return CGImagePropertyOrientation(rawValue: rawValue) ?? .up
    }

    private static func swapsAxes(_ orientation: CGImagePropertyOrientation) -> Bool {
        switch orientation {
        case .leftMirrored, .right, .rightMirrored, .left: return true
        default: return false
        }
    }

    private static func decodeImage(at url: URL, allowRAWPreview: Bool) throws -> LoadedImage {
        let version = PhotoFileVersion(at: url)
        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            throw ImageLoadError.failedToCreateSource
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = ExifMetadata.parse(from: properties)
        let orientation = Self.orientation(from: properties)
        let origWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let origHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0

        if allowRAWPreview && ImageFormat.isRAW(url) {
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
                    return try loadedImage(preview)
                }
            }
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
            throw ImageLoadError.failedToDecode
        }
        if !allowRAWPreview && ImageFormat.isRAW(url) {
            // Some RAW decoders defer pixel reads despite ShouldCacheImmediately.
            guard cgImage.dataProvider?.data != nil else { throw ImageLoadError.failedToDecode }
        }

        let orientedImage = orientation == .up ? cgImage : orientCGImage(cgImage, orientation: orientation)
        return try loadedImage(orientedImage)

        func loadedImage(_ image: CGImage) throws -> LoadedImage {
            if let version, version != PhotoFileVersion(at: url) {
                throw ImageLoadError.fileChanged
            }
            return LoadedImage(cgImage: image, fileSize: fileSize, exif: exif, fileVersion: version)
        }
    }

    static func orientCGImage(_ cgImage: CGImage, orientation: CGImagePropertyOrientation) -> CGImage {
        guard orientation != .up else { return cgImage }

        let width = cgImage.width
        let height = cgImage.height
        let w = CGFloat(width)
        let h = CGFloat(height)

        let transposed = swapsAxes(orientation)
        let targetWidth = transposed ? height : width
        let targetHeight = transposed ? width : height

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
