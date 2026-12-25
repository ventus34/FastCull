import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FastCull

@Suite
final class ImageExporterTests {
    private let tempDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastCullExporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test
    func exifMetadataParsingAndFormatting() async throws {
        let url = tempDir.appendingPathComponent("exif.jpg")
        let cgImage = makeTestCGImage(width: 80, height: 60)

        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFModel: "Sony ILCE-7M4"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "FE 35mm F1.4 GM",
                kCGImagePropertyExifFocalLength: 35.0,
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifExposureTime: 0.004,
                kCGImagePropertyExifISOSpeedRatings: [100],
                kCGImagePropertyExifDateTimeOriginal: "2026:08:14 17:32:10"
            ]
        ]

        try writeImage(cgImage, to: url, type: UTType.jpeg.identifier as CFString, properties: props)

        let loaded = try await ImageLoader().loadImage(at: url)
        let exif = try #require(loaded.exif)

        #expect(exif.lensDisplayText == "FE 35mm F1.4 GM")
        #expect(exif.apertureText == "f/2.8")
        #expect(exif.dateText == "2026-08-14 17:32")
        #expect(exif.shutterText == "1/250s")
        #expect(exif.iso == 100)
        #expect(exif.isoText == "ISO 100")
        #expect(exif.cameraModel == "Sony ILCE-7M4")
        #expect(!exif.isEmpty)
        #expect(exif.tooltipSummary.contains("FE 35mm F1.4 GM"))
        #expect(exif.tooltipSummary.contains("f/2.8"))
    }

    @Test
    func integerApertureFormatsWithoutDecimal() {
        let exif = ExifMetadata(focalLength: 50.0, fNumber: 8.0)
        #expect(exif.lensDisplayText == "50mm")
        #expect(exif.apertureText == "f/8")
    }

    @Test
    func exposureAloneIsVisibleAndFormatsFractionalSeconds() throws {
        let exif = try #require(ExifMetadata.parse(from: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureTime: 0.8]
        ]))
        #expect(!exif.isEmpty)
        #expect(exif.shutterText == "0.8s")
        #expect(exif.tooltipSummary.contains("0.8s"))
        #expect(ExifMetadata(exposureTime: 2.5).shutterText == "2.5s")
        #expect(ExifMetadata(exposureTime: .infinity).isEmpty)
        #expect(ExifMetadata(exposureTime: .leastNonzeroMagnitude).shutterText != nil)
    }

    @Test
    func exportAllFormats() throws {
        let sourceURL = tempDir.appendingPathComponent("src.png")
        let cgImage = makeTestCGImage(width: 64, height: 48)
        try writeImage(cgImage, to: sourceURL, type: UTType.png.identifier as CFString)

        for format in ExportFormat.allCases {
            let destURL = tempDir.appendingPathComponent("out.\(format.fileExtension)")
            let request = ExportRequest(
                sourceURL: sourceURL,
                destinationURL: destURL,
                format: format,
                quality: 0.85,
                targetWidth: 64,
                targetHeight: 48,
                algorithm: .lanczos,
                preserveMetadata: true
            )
            do {
                let result = try ImageExporter.export(request)
                #expect(result.width == 64)
                #expect(result.height == 48)
                #expect(result.fileSize > 0)
                #expect(FileManager.default.fileExists(atPath: destURL.path))

                let decoded = try ImageLoader.decodeImage(at: destURL)
                #expect(decoded.pixelWidth == 64)
                #expect(decoded.pixelHeight == 48)
            } catch ImageExportError.failedToFinalize where format == .heic {
                // HEIC encoding uses VideoToolbox XPC, which is unavailable in headless VMs / sandboxed tests
                continue
            }
        }
    }

    @Test
    func downsampleAllAlgorithmsPreserveColorSpaceAndDimensions() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let sourceURL = tempDir.appendingPathComponent("big_p3.png")
        let cgImage = makeTestCGImage(width: 200, height: 100, colorSpace: p3)
        try writeImage(cgImage, to: sourceURL, type: UTType.png.identifier as CFString)

        for algo in DownsamplingAlgorithm.allCases {
            let destURL = tempDir.appendingPathComponent("out_\(algo.rawValue).png")
            let request = ExportRequest(
                sourceURL: sourceURL,
                destinationURL: destURL,
                format: .png,
                quality: 0.9,
                targetWidth: 100,
                targetHeight: 50,
                algorithm: algo,
                preserveMetadata: true
            )
            let result = try ImageExporter.export(request)
            #expect(result.width == 100)
            #expect(result.height == 50)

            let decoded = try ImageLoader.decodeImage(at: destURL)
            #expect(decoded.pixelWidth == 100)
            #expect(decoded.pixelHeight == 50)
            #expect(decoded.cgImage.colorSpace?.name == CGColorSpace.displayP3)
        }
    }

    @Test
    func exportPreservesMetadataAndNormalizesExifOrientation() throws {
        // Source stored as 60x120 with EXIF orientation 6 (.right) -> visual 120x60
        let sourceURL = tempDir.appendingPathComponent("rotated.jpg")
        let cgImage = makeTestCGImage(width: 60, height: 120)
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFOrientation: 6,
                kCGImagePropertyTIFFModel: "Fujifilm X-T5"
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "XF 23mm F1.4",
                kCGImagePropertyExifFNumber: 2.0
            ]
        ]
        try writeImage(cgImage, to: sourceURL, type: UTType.jpeg.identifier as CFString, properties: props)

        let preservedURL = tempDir.appendingPathComponent("preserved.jpg")
        _ = try ImageExporter.export(
            ExportRequest(
                sourceURL: sourceURL,
                destinationURL: preservedURL,
                format: .jpeg,
                quality: 0.9,
                targetWidth: 60,
                targetHeight: 30,
                algorithm: .lanczos,
                preserveMetadata: true
            )
        )

        let source = try #require(CGImageSourceCreateWithURL(preservedURL as CFURL, nil))
        let outProps = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((outProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 1)
        let decoded = try ImageLoader.decodeImage(at: preservedURL)
        #expect(decoded.pixelWidth == 60)
        #expect(decoded.pixelHeight == 30)
        #expect(decoded.exif?.lensDisplayText == "XF 23mm F1.4")
        #expect(decoded.exif?.apertureText == "f/2")

        // With preserveMetadata = false, EXIF is stripped
        let strippedURL = tempDir.appendingPathComponent("stripped.jpg")
        _ = try ImageExporter.export(
            ExportRequest(
                sourceURL: sourceURL,
                destinationURL: strippedURL,
                format: .jpeg,
                quality: 0.9,
                targetWidth: 60,
                targetHeight: 30,
                algorithm: .bicubic,
                preserveMetadata: false
            )
        )
        let strippedDecoded = try ImageLoader.decodeImage(at: strippedURL)
        #expect(strippedDecoded.exif?.lensDisplayText == nil)
    }

    @Test
    @MainActor
    func exportOptionsModesAndPersistence() {
        let suiteName = "FastCullExportOptions-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let opts = ExportOptions(userDefaults: defaults)
        opts.configure(forWidth: 4000, height: 2000)
        #expect(opts.resolvedDimensions().width == 4000)
        #expect(opts.resolvedDimensions().height == 2000)
        #expect(!opts.isResizing)

        opts.resizeMode = .maxEdge
        opts.setMaxEdgePreset(2000)
        #expect(opts.resolvedDimensions().width == 2000)
        #expect(opts.resolvedDimensions().height == 1000)
        #expect(opts.isResizing)

        // Never upscales in maxEdge mode
        opts.setMaxEdgePreset(8000)
        #expect(opts.resolvedDimensions().width == 4000)
        #expect(opts.resolvedDimensions().height == 2000)

        opts.resizeMode = .percent
        opts.setPercentPreset(25)
        #expect(opts.resolvedDimensions().width == 1000)
        #expect(opts.resolvedDimensions().height == 500)

        opts.resizeMode = .custom
        opts.lockAspectRatio = true
        opts.updateCustomWidth("1200")
        #expect(opts.customHeightText == "600")
        #expect(opts.resolvedDimensions().width == 1200)
        #expect(opts.resolvedDimensions().height == 600)

        opts.format = .heic
        opts.algorithm = .bicubic
        opts.preserveMetadata = false

        let restored = ExportOptions(userDefaults: defaults)
        #expect(restored.format == .heic)
        #expect(restored.algorithm == .bicubic)
        #expect(!restored.preserveMetadata)
        #expect(restored.resizeMode == .custom)
    }

    @Test
    @MainActor
    func exportInputValidationAndPersistence() {
        let suiteName = "FastCullValidatedExport-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let options = ExportOptions(userDefaults: defaults)
        options.configure(forWidth: 4000, height: 3000)
        options.resizeMode = .maxEdge

        for value in [1, 8, 15, 16, ImageExporter.maxOutputEdge] {
            options.updateMaxEdgeText(String(value))
            #expect(options.validationMessage == nil)
            #expect(options.maxEdge == value)
            let restored = ExportOptions(userDefaults: defaults)
            #expect(restored.maxEdge == value)
            #expect(restored.maxEdgeText == String(value))
        }

        let invalid = ["", "  ", "abc", "0", "-5", String(Int.max) + "0"]
        for text in invalid + [String(ImageExporter.maxOutputEdge + 1)] {
            options.updateMaxEdgeText(text)
            #expect(options.maxEdgeText == text)
            #expect(options.validationMessage != nil)
            #expect(options.exportSize == nil)
            #expect(ExportOptions(userDefaults: defaults).maxEdge == ImageExporter.maxOutputEdge)
        }
        options.setMaxEdgePreset(8)
        #expect(options.validationMessage == nil)
        #expect(options.resolvedDimensions().width == 8)
        #expect(options.resolvedDimensions().height == 6)
        options.updateMaxEdgeText("0")

        options.resizeMode = .percent
        for value in [1, 100, 25] {
            options.updatePercentText(String(value))
            #expect(options.validationMessage == nil)
            #expect(ExportOptions(userDefaults: defaults).percent == value)
        }
        for text in invalid + ["101", "150"] {
            options.updatePercentText(text)
            #expect(options.percentText == text)
            #expect(options.validationMessage != nil)
            #expect(options.exportSize == nil)
            #expect(ExportOptions(userDefaults: defaults).percent == 25)
        }
        options.resizeMode = .original
        #expect(options.validationMessage == nil)
        options.configure(forWidth: 4000, height: 3000)
        #expect(options.maxEdgeText == "8")
        #expect(options.percentText == "25")
        options.resizeMode = .percent
        #expect(options.validationMessage == nil)
        #expect(options.resolvedDimensions().width == 1000)
    }

    @Test
    @MainActor
    func invalidExportTextBlocksPickerAndAllowsCorrectedExport() async throws {
        let suiteName = "FastCullInvalidExport-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = tempDir.appendingPathComponent("source.png")
        let destination = tempDir.appendingPathComponent("output.png")
        try writeImage(makeTestCGImage(width: 100, height: 50), to: source, type: UTType.png.identifier as CFString)
        var pickerCalls = 0
        let state = AppState(userDefaults: defaults, savePanelPicker: { _, _, _ in
            pickerCalls += 1
            return destination
        })
        state.review.openFolder(tempDir)
        await state.review.waitForFolderLoad()
        state.openExportSheet()
        await state.export.waitForSheetReady()
        state.export.options.format = .png
        state.export.options.resizeMode = .percent
        for text in ["0", "", "abc", "150"] {
            state.export.options.updatePercentText(text)
            state.export.performExport()
        }
        state.export.options.resizeMode = .maxEdge
        state.export.options.updateMaxEdgeText("0")
        state.export.performExport()
        #expect(pickerCalls == 0)
        #expect(!state.export.isExporting)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        state.export.options.updateMaxEdgeText("8")
        state.export.performExport()
        await state.fileOperations.waitUntilIdle()
        #expect(pickerCalls == 1)
        let actual = try ImageLoader.decodeImage(at: destination)
        #expect(actual.pixelWidth == 8)
        #expect(actual.pixelHeight == 4)
    }

    @Test
    @MainActor
    func exportRechecksDraftAfterSavePickerReturns() async throws {
        let suiteName = "FastCullModalExport-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = tempDir.appendingPathComponent("source.png")
        let destination = tempDir.appendingPathComponent("output.png")
        try writeImage(makeTestCGImage(width: 100, height: 50), to: source, type: UTType.png.identifier as CFString)
        var options: ExportOptions?
        let state = AppState(userDefaults: defaults, savePanelPicker: { _, _, _ in
            options?.updatePercentText("150")
            return destination
        })
        options = state.export.options
        state.review.openFolder(tempDir)
        await state.review.waitForFolderLoad()
        state.openExportSheet()
        await state.export.waitForSheetReady()
        state.export.options.format = .png
        state.export.options.resizeMode = .percent
        state.export.options.setPercentPreset(50)
        state.export.performExport()
        await state.fileOperations.waitUntilIdle()
        #expect(state.export.options.validationMessage != nil)
        #expect(!state.export.isExporting)
        #expect(state.export.isShowingSheet)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test
    func exportRejectsSourceAndFileAliases() throws {
        let source = tempDir.appendingPathComponent("original.png")
        try writeImage(makeTestCGImage(width: 100, height: 50), to: source, type: UTType.png.identifier as CFString)
        let original = try Data(contentsOf: source)
        let symlink = tempDir.appendingPathComponent("symbolic.png")
        let hardlink = tempDir.appendingPathComponent("hard.png")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: source)
        try FileManager.default.linkItem(at: source, to: hardlink)
        let subdirectory = tempDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        let normalizedAlias = subdirectory.appendingPathComponent("../original.png")
        for (input, output) in [(source, source), (source, symlink), (source, hardlink),
                                (symlink, source), (source, normalizedAlias)] {
            let request = ExportRequest(sourceURL: input, destinationURL: output, format: .png,
                                        quality: 1, targetWidth: 20, targetHeight: 10,
                                        algorithm: .lanczos, preserveMetadata: true)
            do {
                _ = try ImageExporter.export(request)
                Issue.record("Export unexpectedly accepted identical source and destination")
            } catch ImageExportError.destinationIsSource {
                // Expected.
            }
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test
    @MainActor
    func rejectedSelfExportLeavesSheetOpenForRetry() async throws {
        let suiteName = "FastCullSelfExport-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = tempDir.appendingPathComponent("original.png")
        let output = tempDir.appendingPathComponent("converted.png")
        try writeImage(makeTestCGImage(width: 100, height: 50), to: source, type: UTType.png.identifier as CFString)
        let original = try Data(contentsOf: source)
        var destination = source
        let state = AppState(userDefaults: defaults, savePanelPicker: { _, _, _ in destination })
        state.review.openFolder(tempDir)
        await state.review.waitForFolderLoad()
        state.openExportSheet()
        await state.export.waitForSheetReady()
        state.export.options.format = .png
        state.export.options.resizeMode = .percent
        state.export.options.setPercentPreset(50)
        let initialImages = state.review.images
        state.export.performExport()
        await state.fileOperations.waitUntilIdle()
        #expect(try Data(contentsOf: source) == original)
        #expect(state.export.isShowingSheet)
        #expect(!state.export.isExporting)
        #expect(state.export.errorMessage != nil)
        #expect(state.review.images == initialImages)
        #expect(state.culling.undoStack.isEmpty)

        destination = output
        state.export.performExport()
        await state.fileOperations.waitUntilIdle()
        #expect(!state.export.isShowingSheet)
        #expect(state.export.errorMessage == nil)
        #expect(try Data(contentsOf: source) == original)
        #expect(try ImageLoader.decodeImage(at: output).pixelWidth == 50)
    }

    @Test
    @MainActor
    func customResizeRelocksToLastEditedAxisAndRejectsOversizedInput() {
        let suiteName = "FastCullCustomResize-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let options = ExportOptions(userDefaults: defaults)
        options.configure(forWidth: 4000, height: 3000)
        options.resizeMode = .custom
        options.lockAspectRatio = false
        options.updateCustomWidth("1200")
        options.updateCustomHeight("1200")
        options.lockAspectRatio = true
        #expect(options.resolvedDimensions().width == 1600)
        #expect(options.resolvedDimensions().height == 1200)
        #expect(options.validationMessage == nil)

        options.updateCustomHeight(String(Int.max))
        #expect(options.validationMessage != nil)
        options.lockAspectRatio = false
        options.updateCustomWidth("50000")
        options.updateCustomHeight("50000")
        #expect(options.validationMessage != nil)
    }

    @Test
    func resizeRejectsHugeBuffersBeforeAllocating() {
        let image = makeTestCGImage(width: 4, height: 4)
        #expect(throws: ImageExportError.self) {
            _ = try ImageExporter.resize(image, toWidth: Int.max, height: 1, algorithm: .lanczos)
        }
        #expect(throws: ImageExportError.self) {
            _ = try ImageExporter.resize(image, toWidth: 50_000, height: 50_000, algorithm: .bicubic)
        }
    }

    @Test
    func validateSizeReportsOversizedSourceDistinctly() {
        #expect(throws: ImageExportError.sourceDimensionsExceeded) {
            try ImageExporter.validateSize(
                sourceWidth: ImageExporter.maxOutputEdge + 1,
                sourceHeight: 1000,
                width: 1000,
                height: 100,
                algorithm: .lanczos
            )
        }
        #expect(throws: ImageExportError.sourceDimensionsExceeded) {
            try ImageExporter.validateSize(
                sourceWidth: 1000,
                sourceHeight: ImageExporter.maxOutputEdge + 1,
                width: 100,
                height: 1000,
                algorithm: .bicubic
            )
        }
    }

    @Test(arguments: [false, true])
    @MainActor
    func exportRefreshesReviewAndCachedPreview(overwrite: Bool) async throws {
        let suiteName = "FastCullExportReview-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = tempDir.appendingPathComponent("a.png")
        let destination = tempDir.appendingPathComponent("b.png")
        let type = UTType.png.identifier as CFString
        try writeImage(makeTestCGImage(width: 100, height: 50), to: source, type: type)
        if overwrite {
            try writeImage(makeTestCGImage(width: 200, height: 50), to: destination, type: type)
        }
        let state = AppState(userDefaults: defaults, savePanelPicker: { _, _, _ in destination })
        state.review.openFolder(tempDir)
        await state.review.waitForFolderLoad()
        state.openExportSheet()
        await state.export.waitForSheetReady()
        state.export.options.format = .png
        if overwrite {
            state.review.nextImage()
            for _ in 0..<100 where state.review.currentPreview == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(state.review.currentPreview?.pixelWidth == 200)
        }

        state.export.performExport()
        await state.fileOperations.waitUntilIdle()

        #expect(state.review.images == [source.standardizedFileURL, destination.standardizedFileURL])
        if !overwrite { state.review.nextImage() }
        for _ in 0..<100 where state.review.currentPreview == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.review.currentImageURL == destination.standardizedFileURL)
        #expect(state.review.currentPreview?.pixelWidth == 100)
        #expect(state.culling.canCullCurrentImage)
    }

    @Test
    @MainActor
    func appStatePerformExportWritesConvertedFile() async throws {
        let suiteName = "FastCullExportAppState-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let srcURL = tempDir.appendingPathComponent("photo.png")
        try writeImage(makeTestCGImage(width: 100, height: 50), to: srcURL, type: UTType.png.identifier as CFString)
        let destURL = tempDir.appendingPathComponent("photo_converted.jpg")

        let state = AppState(
            userDefaults: defaults,
            savePanelPicker: { _, _, _ in destURL }
        )
        state.review.openFolder(tempDir)
        await state.review.waitForFolderLoad()
        state.openExportSheet()
        await state.export.waitForSheetReady()
        #expect(state.export.isShowingSheet)

        state.export.options.format = .jpeg
        state.export.options.resizeMode = .percent
        state.export.options.setPercentPreset(50)
        state.export.options.algorithm = .lanczos
        state.export.performExport()

        for _ in 0..<100 where state.export.isExporting || state.export.isShowingSheet {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(!state.export.isExporting)
        #expect(!state.export.isShowingSheet)
        #expect(FileManager.default.fileExists(atPath: destURL.path))
        let decoded = try ImageLoader.decodeImage(at: destURL)
        #expect(decoded.pixelWidth == 50)
        #expect(decoded.pixelHeight == 25)
    }

    @Test(arguments: [ExportResizeMode.original, .percent])
    @MainActor
    func rawExportUsesFullResolutionWhenPreviewIsLoaded(mode: ExportResizeMode) async throws {
        let suiteName = "FastCullRawExport-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let source = tempDir.appendingPathComponent("a.dng")
        let other = tempDir.appendingPathComponent("b.png")
        let destination = tempDir.appendingPathComponent("export.png")
        // Generated DNG with a 1104 × 80 RAW image and a 1024 × 72 embedded JPEG.
        let fixture = try #require(Bundle.module.url(forResource: "SyntheticPreview", withExtension: "dng"))
        try FileManager.default.copyItem(at: fixture, to: source)
        try writeImage(makeTestCGImage(width: 32, height: 32), to: other, type: UTType.png.identifier as CFString)

        let state = AppState(userDefaults: defaults, savePanelPicker: { _, _, _ in destination })
        state.review.openFolder(tempDir)
        await state.review.waitForFolderLoad()
        for _ in 0..<100 where state.review.currentLoadedImageURL != source.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try #require(state.review.currentLoadedImageURL == source.standardizedFileURL)

        try #require(state.review.currentLoadedImage?.pixelWidth == 1024)

        state.openExportSheet()
        await state.export.waitForSheetReady()
        #expect(state.export.options.sourceWidth == 1104)
        #expect(state.export.options.sourceHeight == 80)
        state.export.options.format = .png
        state.export.options.resizeMode = mode
        state.export.options.setPercentPreset(50)
        state.review.nextImage()
        #expect(state.export.sourceURL == source.standardizedFileURL)
        state.export.performExport()
        await state.fileOperations.waitUntilIdle()

        let exported = try ImageLoader.decodeImage(at: destination)
        #expect(exported.pixelWidth == (mode == .original ? 1104 : 552))
        #expect(exported.pixelHeight == (mode == .original ? 80 : 40))
    }

    // MARK: - Helpers

    private func makeTestCGImage(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    ) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                bytes[idx + 0] = UInt8((x * 255) / max(1, width - 1))
                bytes[idx + 1] = UInt8((y * 255) / max(1, height - 1))
                bytes[idx + 2] = 120
                bytes[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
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

    private func writeImage(
        _ cgImage: CGImage,
        to url: URL,
        type: CFString,
        properties: [CFString: Any]? = nil
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            throw NSError(domain: "ImageExporterTests", code: 1)
        }
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary?)
        if !CGImageDestinationFinalize(dest) {
            throw NSError(domain: "ImageExporterTests", code: 2)
        }
    }
}
