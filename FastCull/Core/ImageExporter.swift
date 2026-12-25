import Accelerate
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg
    case png
    case heic
    case tiff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    public var utType: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    public var supportsQuality: Bool {
        switch self {
        case .jpeg, .heic: return true
        case .png, .tiff: return false
        }
    }
}

public enum ExportResizeMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case maxEdge
    case percent
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "Original"
        case .maxEdge: return "Max Edge"
        case .percent: return "Percent"
        case .custom: return "Custom"
        }
    }
}

enum ExportSize: Sendable {
    case original
    case maxEdge(Int)
    case percent(Int)
    case custom(width: Int, height: Int)

    func dimensions(forWidth width: Int, height: Int) -> (width: Int, height: Int) {
        let scale: Double
        switch self {
        case .original:
            return (width, height)
        case .maxEdge(let limit):
            let longest = max(width, height)
            guard limit > 0, longest > limit else { return (width, height) }
            scale = Double(limit) / Double(longest)
        case .percent(let value):
            scale = Double(min(max(value, 1), 100)) / 100.0
        case .custom(let targetWidth, let targetHeight):
            return (targetWidth, targetHeight)
        }
        return (
            max(1, Int(exactly: (Double(width) * scale).rounded()) ?? width),
            max(1, Int(exactly: (Double(height) * scale).rounded()) ?? height)
        )
    }
}

public enum DownsamplingAlgorithm: String, CaseIterable, Identifiable, Sendable {
    case lanczos
    case bicubic
    case cgHigh
    case bilinear
    case nearest

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lanczos: return "Lanczos (Accelerate)"
        case .bicubic: return "Bicubic (Catmull-Rom)"
        case .cgHigh: return "Core Graphics High"
        case .bilinear: return "Bilinear"
        case .nearest: return "Nearest Neighbor"
        }
    }

    public var shortDescription: String {
        switch self {
        case .lanczos: return "Sharpest photographic downsampling (vImage Lanczos-3)"
        case .bicubic: return "Anti-aliased Catmull-Rom bicubic scaling with minimal ringing"
        case .cgHigh: return "Native Quartz high-quality interpolation"
        case .bilinear: return "Fast, soft linear interpolation"
        case .nearest: return "No interpolation (preserves hard pixel edges)"
        }
    }
}

public struct ExportRequest: Sendable {
    public let sourceURL: URL
    public let destinationURL: URL
    public let format: ExportFormat
    public let quality: Double
    public let algorithm: DownsamplingAlgorithm
    public let preserveMetadata: Bool
    let size: ExportSize

    public init(
        sourceURL: URL,
        destinationURL: URL,
        format: ExportFormat,
        quality: Double,
        targetWidth: Int,
        targetHeight: Int,
        algorithm: DownsamplingAlgorithm,
        preserveMetadata: Bool
    ) {
        self.init(
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            format: format,
            quality: quality,
            size: .custom(width: targetWidth, height: targetHeight),
            algorithm: algorithm,
            preserveMetadata: preserveMetadata
        )
    }

    init(
        sourceURL: URL,
        destinationURL: URL,
        format: ExportFormat,
        quality: Double,
        size: ExportSize,
        algorithm: DownsamplingAlgorithm,
        preserveMetadata: Bool
    ) {
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.format = format
        self.quality = quality
        self.size = size
        self.algorithm = algorithm
        self.preserveMetadata = preserveMetadata
    }
}

public struct ExportResult: Sendable {
    public let width: Int
    public let height: Int
    public let fileSize: Int64
}

public enum ImageExportError: LocalizedError, Sendable {
    case invalidDimensions
    case sourceDimensionsExceeded
    case resizeMemoryLimit
    case failedToResize
    case failedToCreateDestination
    case failedToFinalize
    case destinationIsSource
    case cannotVerifyFileIdentity

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions:
            return "Output dimensions must be between 1 and \(ImageExporter.maxOutputEdge) pixels per side"
        case .sourceDimensionsExceeded:
            return "Source image exceeds the maximum supported resize dimension of \(ImageExporter.maxOutputEdge) pixels per side."
        case .resizeMemoryLimit:
            return "This resize exceeds the working memory limit. Choose a smaller size or a different algorithm."
        case .failedToResize:
            return "Failed to resize image"
        case .failedToCreateDestination:
            return "Could not create destination image file"
        case .failedToFinalize:
            return "Failed to write output image"
        case .destinationIsSource:
            return "Choose a different file name or location to preserve the original image."
        case .cannotVerifyFileIdentity:
            return "Could not verify the source or destination file. Choose a different location and try again."
        }
    }
}

public enum ImageExporter {
    static let maxOutputEdge = 65_535
    private static let resizeMemoryLimit: UInt64 = 1_024 * 1_024 * 1_024

    static func validateSize(
        sourceWidth: Int,
        sourceHeight: Int,
        width: Int,
        height: Int,
        algorithm: DownsamplingAlgorithm
    ) throws {
        let outputRange = 1...maxOutputEdge
        guard outputRange.contains(width), outputRange.contains(height) else {
            throw ImageExportError.invalidDimensions
        }
        if width == sourceWidth && height == sourceHeight { return }

        // Bound each factor before multiplying and leave room for aligned rows.
        guard outputRange.contains(sourceWidth), outputRange.contains(sourceHeight) else {
            throw ImageExportError.sourceDimensionsExceeded
        }
        let sourceBytes = UInt64(4 * sourceWidth + 64) * UInt64(sourceHeight)
        let outputBytes = UInt64(4 * width + 64) * UInt64(height)
        let workingBytes: UInt64
        switch algorithm {
        case .bicubic:
            // Float4 RGBA intermediate (16 bytes/px) and a copy of the output image.
            workingBytes = sourceBytes + outputBytes * 2 + UInt64(width) * UInt64(sourceHeight) * 16
        case .lanczos:
            workingBytes = sourceBytes + outputBytes * 2
        case .cgHigh, .bilinear, .nearest:
            workingBytes = outputBytes * 2
        }
        guard workingBytes <= resizeMemoryLimit else { throw ImageExportError.resizeMemoryLimit }
    }

    public static func resize(
        _ cgImage: CGImage,
        toWidth width: Int,
        height: Int,
        algorithm: DownsamplingAlgorithm
    ) throws -> CGImage {
        try validateSize(sourceWidth: cgImage.width, sourceHeight: cgImage.height,
                         width: width, height: height, algorithm: algorithm)
        if cgImage.width == width && cgImage.height == height {
            return cgImage
        }

        let targetColorSpace = preferredRGBColorSpace(for: cgImage)

        switch algorithm {
        case .lanczos:
            return try resizeWithAccelerateLanczos(
                cgImage,
                width: width,
                height: height,
                colorSpace: targetColorSpace
            )
        case .bicubic:
            return try resizeWithBicubic(
                cgImage,
                width: width,
                height: height,
                colorSpace: targetColorSpace
            )
        case .cgHigh:
            return try resizeWithCGContext(
                cgImage,
                width: width,
                height: height,
                colorSpace: targetColorSpace,
                quality: .high
            )
        case .bilinear:
            return try resizeWithCGContext(
                cgImage,
                width: width,
                height: height,
                colorSpace: targetColorSpace,
                quality: .medium
            )
        case .nearest:
            return try resizeWithCGContext(
                cgImage,
                width: width,
                height: height,
                colorSpace: targetColorSpace,
                quality: .none
            )
        }
    }

    private static func fileMetadata(at url: URL) throws -> stat? {
        var metadata = stat()
        return try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw ImageExportError.cannotVerifyFileIdentity }
            if stat(path, &metadata) == 0 { return metadata }
            if errno == ENOENT { return nil }
            throw ImageExportError.cannotVerifyFileIdentity
        }
    }

    private static func verifyDistinctFiles(source: URL, destination: URL) throws {
        // Follow links for this comparison only. Culling still validates the
        // directory entry itself with lstat before moving or trashing it.
        guard source.isFileURL, destination.isFileURL,
              let original = try fileMetadata(at: source) else {
            throw ImageExportError.cannotVerifyFileIdentity
        }

        guard let existing = try fileMetadata(at: destination) else { return }
        guard original.st_dev == existing.st_dev else { return }
        guard original.st_ino != 0, existing.st_ino != 0 else {
            throw ImageExportError.cannotVerifyFileIdentity
        }
        guard original.st_ino != existing.st_ino else {
            throw ImageExportError.destinationIsSource
        }
    }

    public static func export(_ request: ExportRequest) throws -> ExportResult {
        try verifyDistinctFiles(source: request.sourceURL, destination: request.destinationURL)
        let decoded = try ImageLoader.decodeFullResolutionImage(at: request.sourceURL)
        let target = request.size.dimensions(forWidth: decoded.pixelWidth, height: decoded.pixelHeight)
        let outputImage = try resize(
            decoded.cgImage,
            toWidth: target.width,
            height: target.height,
            algorithm: request.algorithm
        )

        var destinationProps: [CFString: Any] = [:]

        if request.preserveMetadata,
           let source = CGImageSourceCreateWithURL(request.sourceURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let sourceProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            destinationProps = sourceProps
            destinationProps[kCGImagePropertyOrientation] = 1
            destinationProps[kCGImagePropertyPixelWidth] = outputImage.width
            destinationProps[kCGImagePropertyPixelHeight] = outputImage.height

            if var tiffDict = destinationProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiffDict[kCGImagePropertyTIFFOrientation] = 1
                destinationProps[kCGImagePropertyTIFFDictionary] = tiffDict
            }
        }

        if request.format.supportsQuality {
            let clampedQuality = min(max(request.quality, 0.1), 1.0)
            destinationProps[kCGImageDestinationLossyCompressionQuality] = clampedQuality
        }

        // Repeat the check immediately before handing the destination to ImageIO,
        // since decoding and resizing can take time.
        try verifyDistinctFiles(source: request.sourceURL, destination: request.destinationURL)
        let uti = request.format.utType.identifier as CFString
        guard let destination = CGImageDestinationCreateWithURL(
            request.destinationURL as CFURL,
            uti,
            1,
            nil
        ) else {
            throw ImageExportError.failedToCreateDestination
        }

        CGImageDestinationAddImage(destination, outputImage, destinationProps as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ImageExportError.failedToFinalize
        }

        let fileSize = Int64((try? request.destinationURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return ExportResult(
            width: outputImage.width,
            height: outputImage.height,
            fileSize: fileSize
        )
    }

    // MARK: - Resizers

    private static func preferredRGBColorSpace(for cgImage: CGImage) -> CGColorSpace {
        if let cs = cgImage.colorSpace, cs.model == .rgb, cs.supportsOutput {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    private static func makeBGRA8888Format(colorSpace: CGColorSpace) -> vImage_CGImageFormat {
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        return vImage_CGImageFormat(
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            colorSpace: Unmanaged.passUnretained(colorSpace),
            bitmapInfo: bitmapInfo,
            version: 0,
            decode: nil,
            renderingIntent: .defaultIntent
        )
    }

    private static func resizeWithAccelerateLanczos(
        _ cgImage: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        var format = makeBGRA8888Format(colorSpace: colorSpace)

        var sourceBuffer = vImage_Buffer()
        let initSourceErr = vImageBuffer_InitWithCGImage(
            &sourceBuffer,
            &format,
            nil,
            cgImage,
            vImage_Flags(kvImageNoFlags)
        )
        guard initSourceErr == kvImageNoError else {
            if sourceBuffer.data != nil { free(sourceBuffer.data) }
            throw ImageExportError.failedToResize
        }
        defer {
            if sourceBuffer.data != nil { free(sourceBuffer.data) }
        }

        var destBuffer = vImage_Buffer()
        let initDestErr = vImageBuffer_Init(
            &destBuffer,
            vImagePixelCount(height),
            vImagePixelCount(width),
            format.bitsPerPixel,
            vImage_Flags(kvImageNoFlags)
        )
        guard initDestErr == kvImageNoError else {
            if destBuffer.data != nil { free(destBuffer.data) }
            throw ImageExportError.failedToResize
        }
        defer {
            if destBuffer.data != nil { free(destBuffer.data) }
        }

        let scaleErr = vImageScale_ARGB8888(
            &sourceBuffer,
            &destBuffer,
            nil,
            vImage_Flags(kvImageHighQualityResampling)
        )
        guard scaleErr == kvImageNoError else {
            throw ImageExportError.failedToResize
        }

        var createErr: vImage_Error = kvImageNoError
        guard let output = vImageCreateCGImageFromBuffer(
            &destBuffer,
            &format,
            nil,
            nil,
            vImage_Flags(kvImageNoFlags),
            &createErr
        )?.takeRetainedValue(), createErr == kvImageNoError else {
            throw ImageExportError.failedToResize
        }
        return output
    }

    private struct ResampleTap: Sendable {
        let startIndex: Int
        let weights: [Float]
    }

    private static func catmullRomWeight(_ x: Double) -> Double {
        let t = abs(x)
        if t < 1.0 {
            return (1.5 * t - 2.5) * t * t + 1.0
        } else if t < 2.0 {
            return ((-0.5 * t + 2.5) * t - 4.0) * t + 2.0
        }
        return 0.0
    }

    private static func buildBicubicTaps(sourceLength: Int, targetLength: Int) -> [ResampleTap] {
        let ratio = Double(sourceLength) / Double(targetLength)
        let filterScale = max(1.0, ratio)
        let radius = 2.0 * filterScale

        return (0..<targetLength).map { dstIdx in
            let center = (Double(dstIdx) + 0.5) * ratio - 0.5
            let minIdx = max(0, Int(floor(center - radius)))
            let maxIdx = min(sourceLength - 1, Int(ceil(center + radius)))

            var weights: [Double] = []
            weights.reserveCapacity(maxIdx - minIdx + 1)
            var sum = 0.0

            for srcIdx in minIdx...maxIdx {
                let w = catmullRomWeight((Double(srcIdx) - center) / filterScale)
                weights.append(w)
                sum += w
            }

            if abs(sum) > 1e-9 {
                let invSum = 1.0 / sum
                return ResampleTap(startIndex: minIdx, weights: weights.map { Float($0 * invSum) })
            } else {
                return ResampleTap(startIndex: min(max(0, Int(center.rounded())), sourceLength - 1), weights: [1.0])
            }
        }
    }

    private static func clampByte(_ value: Float) -> UInt8 {
        if value <= 0.0 { return 0 }
        if value >= 255.0 { return 255 }
        return UInt8(value.rounded())
    }

    private static func resizeWithBicubic(
        _ cgImage: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        var format = makeBGRA8888Format(colorSpace: colorSpace)

        var sourceBuffer = vImage_Buffer()
        let initSourceErr = vImageBuffer_InitWithCGImage(
            &sourceBuffer,
            &format,
            nil,
            cgImage,
            vImage_Flags(kvImageNoFlags)
        )
        guard initSourceErr == kvImageNoError, let srcData = sourceBuffer.data else {
            if sourceBuffer.data != nil { free(sourceBuffer.data) }
            throw ImageExportError.failedToResize
        }
        defer { free(srcData) }

        var destBuffer = vImage_Buffer()
        let initDestErr = vImageBuffer_Init(
            &destBuffer,
            vImagePixelCount(height),
            vImagePixelCount(width),
            format.bitsPerPixel,
            vImage_Flags(kvImageNoFlags)
        )
        guard initDestErr == kvImageNoError, let dstData = destBuffer.data else {
            if destBuffer.data != nil { free(destBuffer.data) }
            throw ImageExportError.failedToResize
        }
        defer { free(dstData) }

        let srcW = Int(sourceBuffer.width)
        let srcH = Int(sourceBuffer.height)
        let srcRowBytes = Int(sourceBuffer.rowBytes)
        let dstRowBytes = Int(destBuffer.rowBytes)

        let xTaps = buildBicubicTaps(sourceLength: srcW, targetLength: width)
        let yTaps = buildBicubicTaps(sourceLength: srcH, targetLength: height)

        let srcBytes = srcData.assumingMemoryBound(to: UInt8.self)
        let dstBytes = dstData.assumingMemoryBound(to: UInt8.self)

        // Pass 1: Horizontal resample (srcW x srcH -> width x srcH) in SIMD4<Float>
        var temp = [SIMD4<Float>](repeating: .zero, count: width * srcH)
        temp.withUnsafeMutableBufferPointer { tempBuf in
            guard let tempBase = tempBuf.baseAddress else { return }
            DispatchQueue.concurrentPerform(iterations: srcH) { y in
                let rowPtr = srcBytes.advanced(by: y * srcRowBytes)
                let tempRow = tempBase.advanced(by: y * width)
                for x in 0..<width {
                    let tap = xTaps[x]
                    var acc = SIMD4<Float>.zero
                    let weights = tap.weights
                    let start = tap.startIndex
                    for offset in 0..<weights.count {
                        let px = (start + offset) * 4
                        let pixel = SIMD4<Float>(
                            Float(rowPtr[px]),
                            Float(rowPtr[px + 1]),
                            Float(rowPtr[px + 2]),
                            Float(rowPtr[px + 3])
                        )
                        acc += pixel * weights[offset]
                    }
                    tempRow[x] = acc
                }
            }

            // Pass 2: Vertical resample (width x srcH -> width x height)
            DispatchQueue.concurrentPerform(iterations: height) { y in
                let tap = yTaps[y]
                let dstRow = dstBytes.advanced(by: y * dstRowBytes)
                let weights = tap.weights
                let start = tap.startIndex
                for x in 0..<width {
                    var acc = SIMD4<Float>.zero
                    for offset in 0..<weights.count {
                        acc += tempBase[(start + offset) * width + x] * weights[offset]
                    }
                    let dstIdx = x * 4
                    dstRow[dstIdx] = clampByte(acc[0])
                    dstRow[dstIdx + 1] = clampByte(acc[1])
                    dstRow[dstIdx + 2] = clampByte(acc[2])
                    dstRow[dstIdx + 3] = clampByte(acc[3])
                }
            }
        }

        var createErr: vImage_Error = kvImageNoError
        guard let output = vImageCreateCGImageFromBuffer(
            &destBuffer,
            &format,
            nil,
            nil,
            vImage_Flags(kvImageNoFlags),
            &createErr
        )?.takeRetainedValue(), createErr == kvImageNoError else {
            throw ImageExportError.failedToResize
        }
        return output
    }

    private static func resizeWithCGContext(
        _ cgImage: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        quality: CGInterpolationQuality
    ) throws -> CGImage {
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo
        )

        guard let ctx = context else {
            throw ImageExportError.failedToResize
        }

        ctx.interpolationQuality = quality
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let output = ctx.makeImage() else {
            throw ImageExportError.failedToResize
        }
        return output
    }
}
