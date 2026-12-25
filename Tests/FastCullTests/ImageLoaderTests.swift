import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FastCull

@Suite
final class ImageLoaderTests {
    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastCullImageLoaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test
    func supportedExtensionsCaseInsensitive() {
        let standard = ["a.jpg", "B.JPEG", "c.PNG", "d.heic", "e.HEIF", "f.webp", "g.tiff", "h.TIF", "i.bmp", "j.gif"]
        for name in standard {
            let url = tempDir.appendingPathComponent(name)
            #expect(ImageFormat.isSupported(url))
            #expect(!ImageFormat.isRAW(url))
        }

        let raw = ["a.cr2", "B.CR3", "c.nef", "d.ARW", "e.dng", "f.raf", "g.orf", "h.RW2"]
        for name in raw {
            let url = tempDir.appendingPathComponent(name)
            #expect(ImageFormat.isSupported(url))
            #expect(ImageFormat.isRAW(url))
        }

        for unsupported in ["notes.txt", "movie.mp4", "sidecar.xmp", "archive.zip", "noext"] {
            #expect(!ImageFormat.isSupported(tempDir.appendingPathComponent(unsupported)))
        }
    }

    @Test
    func decodeStandardImagePreservesDimensionsAndFileSize() async throws {
        let url = tempDir.appendingPathComponent("sample.png")
        let cgImage = makeSolidCGImage(width: 120, height: 80, r: 200, g: 100, b: 50)
        try writeImage(cgImage, to: url, type: UTType.png.identifier as CFString)

        let loader = ImageLoader()
        let loaded = try await loader.loadImage(at: url)
        let expectedSize = Int64(try Data(contentsOf: url).count)

        #expect(loaded.pixelWidth == 120)
        #expect(loaded.pixelHeight == 80)
        #expect(loaded.fileSize == expectedSize)
    }

    @Test
    func displayP3ColorSpacePreserved() async throws {
        let url = tempDir.appendingPathComponent("p3.png")
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let cgImage = makeSolidCGImage(width: 40, height: 30, r: 255, g: 0, b: 0, colorSpace: p3)
        try writeImage(cgImage, to: url, type: UTType.png.identifier as CFString)

        let loader = ImageLoader()
        let loaded = try await loader.loadImage(at: url)
        #expect(loaded.cgImage.colorSpace?.name == CGColorSpace.displayP3)
    }

    @Test
    func exifOrientationsOneThroughEight() throws {
        let visualW = 4
        let visualH = 2
        let red: (UInt8, UInt8, UInt8) = (255, 0, 0)
        let green: (UInt8, UInt8, UInt8) = (0, 255, 0)
        let blue: (UInt8, UInt8, UInt8) = (0, 0, 255)
        let white: (UInt8, UInt8, UInt8) = (255, 255, 255)

        func visualColorAt(vx: Int, vy: Int) -> (UInt8, UInt8, UInt8) {
            let isLeft = vx < 2
            let isTop = vy == 0
            switch (isLeft, isTop) {
            case (true, true): return red
            case (false, true): return green
            case (true, false): return blue
            case (false, false): return white
            }
        }

        for rawOrientation in UInt32(1)...UInt32(8) {
            let orientation = try #require(CGImagePropertyOrientation(rawValue: rawOrientation))
            let swapsAxes = [5, 6, 7, 8].contains(Int(rawOrientation))
            let rawW = swapsAxes ? visualH : visualW
            let rawH = swapsAxes ? visualW : visualH

            var rawPixels = [(UInt8, UInt8, UInt8)](repeating: (0, 0, 0), count: rawW * rawH)
            for vy in 0..<visualH {
                for vx in 0..<visualW {
                    let (rx, ry): (Int, Int)
                    switch orientation {
                    case .up:            rx = vx; ry = vy
                    case .upMirrored:    rx = (visualW - 1) - vx; ry = vy
                    case .down:          rx = (visualW - 1) - vx; ry = (visualH - 1) - vy
                    case .downMirrored:  rx = vx; ry = (visualH - 1) - vy
                    case .leftMirrored:  rx = vy; ry = vx
                    case .right:         rx = vy; ry = (visualW - 1) - vx
                    case .rightMirrored: rx = (visualH - 1) - vy; ry = (visualW - 1) - vx
                    case .left:          rx = (visualH - 1) - vy; ry = vx
                    }
                    rawPixels[ry * rawW + rx] = visualColorAt(vx: vx, vy: vy)
                }
            }

            let cgImage = makeCGImageFromTopDownRGB(width: rawW, height: rawH, pixels: rawPixels)
            let url = tempDir.appendingPathComponent("orient_\(rawOrientation).png")
            try writeImage(
                cgImage,
                to: url,
                type: UTType.png.identifier as CFString,
                properties: [kCGImagePropertyOrientation: rawOrientation]
            )

            let loaded = try ImageLoader.decodeImage(at: url)
            #expect(loaded.pixelWidth == visualW)
            #expect(loaded.pixelHeight == visualH)

            let decodedTopLeft = pixelRGB(in: loaded.cgImage, x: 0, y: 0)
            let decodedTopRight = pixelRGB(in: loaded.cgImage, x: 3, y: 0)
            let decodedBottomLeft = pixelRGB(in: loaded.cgImage, x: 0, y: 1)
            let decodedBottomRight = pixelRGB(in: loaded.cgImage, x: 3, y: 1)

            #expect(decodedTopLeft == (255, 0, 0))
            #expect(decodedTopRight == (0, 255, 0))
            #expect(decodedBottomLeft == (0, 0, 255))
            #expect(decodedBottomRight == (255, 255, 255))
        }
    }

    @Test
    func corruptedImageThrowsWithoutCrashing() async throws {
        let brokenURL = tempDir.appendingPathComponent("broken.jpg")
        try Data("not an image".utf8).write(to: brokenURL)

        let loader = ImageLoader()
        await #expect(throws: ImageLoadError.self) {
            _ = try await loader.loadImage(at: brokenURL)
        }
    }

    @Test
    func slidingWindowPreloadCachesNeighbors() async throws {
        var urls: [URL] = []
        for idx in 0..<6 {
            let url = tempDir.appendingPathComponent("img_\(idx).png")
            let img = makeSolidCGImage(width: 24, height: 24, r: UInt8(idx * 40), g: 100, b: 150)
            try writeImage(img, to: url, type: UTType.png.identifier as CFString)
            urls.append(url)
        }

        let loader = ImageLoader()
        _ = try await loader.loadImage(at: urls[1])
        await loader.updatePreloadWindow(urls: urls, currentIndex: 1)

        for _ in 0..<50 {
            if loader.cachedImage(for: urls[0]) != nil
                && loader.cachedImage(for: urls[2]) != nil
                && loader.cachedImage(for: urls[3]) != nil
                && loader.cachedImage(for: urls[4]) != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(loader.cachedImage(for: urls[0]) != nil)
        #expect(loader.cachedImage(for: urls[1]) != nil)
        #expect(loader.cachedImage(for: urls[2]) != nil)
        #expect(loader.cachedImage(for: urls[3]) != nil)
        #expect(loader.cachedImage(for: urls[4]) != nil)
        #expect(loader.cachedImage(for: urls[5]) == nil)
    }

    @Test
    func cacheCostReflectsBitDepthAndBytesPerRow() throws {
        let width = 10
        let height = 6
        let cs = try #require(CGColorSpace(name: CGColorSpace.sRGB))

        let img8 = makeSolidCGImage(width: width, height: height, r: 10, g: 20, b: 30, colorSpace: cs)
        #expect(ImageCache.estimatedByteCost(for: img8) == width * height * 4)

        let bytes16 = Data(repeating: 0, count: width * height * 8)
        let provider16 = try #require(CGDataProvider(data: bytes16 as CFData))
        let img16 = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider16,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        #expect(ImageCache.estimatedByteCost(for: img16) == width * height * 8)
    }

    // MARK: - Helpers

    private func makeSolidCGImage(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    ) -> CGImage {
        let pixels = [(UInt8, UInt8, UInt8)](repeating: (r, g, b), count: width * height)
        return makeCGImageFromTopDownRGB(width: width, height: height, pixels: pixels, colorSpace: colorSpace)
    }

    private func makeCGImageFromTopDownRGB(
        width: Int,
        height: Int,
        pixels: [(UInt8, UInt8, UInt8)],
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    ) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            bytes[i * 4 + 0] = pixels[i].0
            bytes[i * 4 + 1] = pixels[i].1
            bytes[i * 4 + 2] = pixels[i].2
            bytes[i * 4 + 3] = 255
        }
        let data = Data(bytes) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    private func pixelRGB(in cgImage: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        let width = cgImage.width
        let height = cgImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let idx = (y * width + x) * 4
        return (rgba[idx], rgba[idx + 1], rgba[idx + 2])
    }

    private func writeImage(
        _ cgImage: CGImage,
        to url: URL,
        type: CFString,
        properties: [CFString: Any]? = nil
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw NSError(domain: "ImageLoaderTests", code: 1)
        }
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary?)
        if !CGImageDestinationFinalize(dest) {
            throw NSError(domain: "ImageLoaderTests", code: 2)
        }
    }
}
