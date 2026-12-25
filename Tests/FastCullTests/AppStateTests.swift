import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FastCull

@Suite
@MainActor
final class AppStateTests {
    private let tempDir: URL
    private let sourceDir: URL
    private let targetDir: URL
    private let defaultsSuiteName: String
    private let userDefaults: UserDefaults

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastCullAppStateTests-\(UUID().uuidString)", isDirectory: true)
        sourceDir = tempDir.appendingPathComponent("Source", isDirectory: true)
        targetDir = tempDir.appendingPathComponent("Selects", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        defaultsSuiteName = "FastCullTests-\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: defaultsSuiteName)!
    }

    deinit {
        userDefaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test
    func folderLoadingNaturalSortNonRecursiveAndIgnoresHidden() async throws {
        try writeDummyPNG(named: "img10.png", in: sourceDir)
        try writeDummyPNG(named: "img2.png", in: sourceDir)
        try writeDummyPNG(named: "img1.png", in: sourceDir)
        try writeDummyPNG(named: ".hidden.png", in: sourceDir)
        try Data("ignore".utf8).write(to: sourceDir.appendingPathComponent("notes.txt"))

        let subDir = sourceDir.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try writeDummyPNG(named: "nested.png", in: subDir)

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()

        #expect(state.review.images.map(\.lastPathComponent) == ["img1.png", "img2.png", "img10.png"])
        #expect(state.review.currentIndex == 0)
    }

    @Test
    func droppedImageOpensParentFolderAtDroppedImage() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        let target = try writeDummyPNG(named: "b.png", in: sourceDir)
        try writeDummyPNG(named: "c.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.review.handleDroppedURL(target)
        await state.review.waitForFolderLoad()

        #expect(state.review.currentFolderURL == sourceDir.standardizedFileURL)
        #expect(state.review.currentIndex == 1)
        #expect(state.review.currentImageURL?.lastPathComponent == "b.png")
    }

    @Test
    func resumePrefersSavedFilenameAndPickerStartsAtTheBeginning() async throws {
        try writeDummyPNG(named: "b.png", in: sourceDir)
        let lastViewed = try writeDummyPNG(named: "c.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        state.review.nextImage()
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)

        let restored = AppState(userDefaults: userDefaults) { _, _ in self.sourceDir }
        #expect(restored.review.currentFolderURL == nil)
        #expect(restored.review.resumeFolderURL == sourceDir.standardizedFileURL)
        restored.resumeLastReview()
        await restored.review.waitForFolderLoad()
        #expect(restored.review.currentImageURL == lastViewed.standardizedFileURL)
        #expect(restored.review.currentIndex == 2)

        restored.review.openFolderPicker()
        await restored.review.waitForFolderLoad()
        #expect(restored.review.currentImageURL == first.standardizedFileURL)
    }

    @Test(arguments: [false, true])
    func resumeMissingImageUsesSortedPosition(clampToLast: Bool) async throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let lastViewed = try writeDummyPNG(named: "c.png", in: sourceDir)
        try writeDummyPNG(named: "d.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults)
        state.review.handleDroppedURL(lastViewed)
        await state.review.waitForFolderLoad()
        state.review.toggleSortDirection()
        #expect(state.review.currentIndex == 1)

        try FileManager.default.removeItem(at: lastViewed)
        if clampToLast {
            try FileManager.default.removeItem(at: second)
            try FileManager.default.removeItem(at: sourceDir.appendingPathComponent("d.png"))
        }

        let restored = AppState(userDefaults: userDefaults)
        restored.resumeLastReview()
        await restored.review.waitForFolderLoad()
        #expect(restored.review.currentImageURL == (clampToLast ? first : second).standardizedFileURL)
    }

    @Test
    func resumeCanRetryAnUnavailableFolderAndClearsAnEmptyFolder() async throws {
        let photo = try writeDummyPNG(named: "a.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()

        let relocated = tempDir.appendingPathComponent("Relocated", isDirectory: true)
        try FileManager.default.moveItem(at: sourceDir, to: relocated)
        let restored = AppState(userDefaults: userDefaults)
        restored.resumeLastReview()
        await restored.review.waitForFolderLoad()
        #expect(restored.review.currentFolderURL == nil)
        #expect(restored.toasts.message?.isError == true)
        #expect(restored.review.resumeFolderURL == sourceDir.standardizedFileURL)

        try FileManager.default.moveItem(at: relocated, to: sourceDir)
        restored.resumeLastReview()
        await restored.review.waitForFolderLoad()
        #expect(restored.review.currentImageURL == photo.standardizedFileURL)

        try FileManager.default.removeItem(at: photo)
        let empty = AppState(userDefaults: userDefaults)
        empty.resumeLastReview()
        await empty.review.waitForFolderLoad()
        #expect(empty.review.isEmptyFolder)
        #expect(empty.review.resumeFolderURL == nil)
        #expect(AppState(userDefaults: userDefaults).review.resumeFolderURL == nil)
    }

    @Test
    func copyWithoutTargetPromptsPickerAndExecutesCopy() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)

        var pickerCalls = 0
        let state = AppState(userDefaults: userDefaults) { _, _ in
            pickerCalls += 1
            return self.targetDir
        }
        try await openFolderWithCachedPreviews(state)
        state.culling.copyCurrentImage()

        await state.fileOperations.waitUntilIdle()

        #expect(pickerCalls == 1)
        #expect(state.targets.activeFolderURL == targetDir.standardizedFileURL)
        #expect(state.review.currentIndex == 1)
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("a.png").path))
        #expect(FileManager.default.fileExists(atPath: sourceDir.appendingPathComponent("a.png").path))
    }

    @Test
    func sameSourceAndTargetBlocksCopyAndMove() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults) { _, _ in
            self.sourceDir
        }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        state.culling.copyCurrentImage()
        #expect(state.review.currentIndex == 0)
        #expect(state.toasts.message?.text == "Target folder is the same as source")
        #expect(state.toasts.message?.isError == true)

        state.culling.moveCurrentImage()
        #expect(state.review.images.count == 2)
        #expect(state.toasts.message?.text == "Target folder is the same as source")
        #expect(state.toasts.message?.isError == true)
    }

    @Test
    func deletedTargetFolderAbortsGracefullyWithoutAdvancing() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)

        let ephemeralTarget = tempDir.appendingPathComponent("Ephemeral", isDirectory: true)
        try FileManager.default.createDirectory(at: ephemeralTarget, withIntermediateDirectories: true)

        let state = AppState(userDefaults: userDefaults) { _, _ in
            ephemeralTarget
        }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)
        try FileManager.default.removeItem(at: ephemeralTarget)

        state.culling.moveCurrentImage()

        #expect(state.review.images.count == 2)
        #expect(state.review.currentIndex == 0)
        #expect(state.toasts.message?.isError == true)
    }

    @Test
    func lastImageRemovedClampsAndEmptyState() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults) { _, _ in
            self.targetDir
        }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)
        state.review.nextImage()
        #expect(state.review.currentIndex == 1)

        state.culling.moveCurrentImage()
        #expect(state.review.images.count == 1)
        #expect(state.review.currentIndex == 0)
        #expect(!state.review.isEmptyFolder)

        state.culling.moveCurrentImage()
        #expect(state.review.images.count == 0)
        #expect(state.review.currentIndex == 0)
        #expect(state.review.isEmptyFolder)

        await state.fileOperations.waitUntilIdle()
        #expect(state.culling.undoStack.count == 2)
    }

    @Test
    func rapidMoveSpamAndSerialUndoOrder() async throws {
        for idx in 1...10 {
            try writeDummyPNG(named: "img_\(idx).png", in: sourceDir)
        }

        let state = AppState(userDefaults: userDefaults) { _, _ in
            self.targetDir
        }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        for _ in 0..<10 {
            state.culling.moveCurrentImage()
        }

        #expect(state.review.images.isEmpty)
        await state.fileOperations.waitUntilIdle()

        #expect(state.culling.undoStack.count == 10)
        for idx in 1...10 {
            #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("img_\(idx).png").path))
            #expect(!FileManager.default.fileExists(atPath: sourceDir.appendingPathComponent("img_\(idx).png").path))
        }

        for _ in 0..<10 {
            state.culling.undo()
        }
        await state.fileOperations.waitUntilIdle()

        #expect(state.review.images.count == 10)
        #expect(state.culling.undoStack.isEmpty)
        for idx in 1...10 {
            #expect(FileManager.default.fileExists(atPath: sourceDir.appendingPathComponent("img_\(idx).png").path))
        }
    }

    @Test
    func slotPersistenceAcrossInstances() throws {
        let slot1Dir = tempDir.appendingPathComponent("Slot1", isDirectory: true)
        let slot3Dir = tempDir.appendingPathComponent("Slot3", isDirectory: true)
        try FileManager.default.createDirectory(at: slot1Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: slot3Dir, withIntermediateDirectories: true)

        let pick1 = AppState(userDefaults: userDefaults) { _, _ in slot1Dir }
        pick1.targets.setTargetFolder(for: 1)
        let pick3 = AppState(userDefaults: userDefaults) { _, _ in slot3Dir }
        pick3.targets.selectSlot(3)

        let restored = AppState(userDefaults: userDefaults)
        #expect(restored.targets.activeSlot == 3)
        #expect(restored.targets.folders[1] == slot1Dir.standardizedFileURL)
        #expect(restored.targets.folders[3] == slot3Dir.standardizedFileURL)
    }

    @Test
    func undoStackCapAtFifty() async throws {
        for idx in 1...55 {
            try writeDummyPNG(named: "p\(idx).png", in: sourceDir)
        }

        let state = AppState(userDefaults: userDefaults) { _, _ in
            self.targetDir
        }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        for _ in 0..<55 {
            state.culling.moveCurrentImage()
        }
        await state.fileOperations.waitUntilIdle()

        #expect(state.culling.undoStack.count == CullingState.maxUndoCount)
    }

    @Test(arguments: ["c", "m", "d"])
    func repeatedShortcutOnlyActsOnOnePhoto(command: String) async throws {
        let photoCount = command == "c" ? 1 : 3
        for index in 1...photoCount {
            try writeDummyPNG(named: "photo\(index).png", in: sourceDir)
        }
        let target = targetDir
        let operations = FileOperations { url in
            let destination = target.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let state = AppState(fileOperations: operations, userDefaults: userDefaults,
                             folderPicker: { _, _ in target })
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)
        let monitor = KeyboardMonitor(actions: .init(
            next: {}, previous: {}, copy: { state.culling.copyCurrentImage() },
            move: { state.culling.moveCurrentImage() }, trash: { state.culling.trashCurrentImage() },
            setTarget: {}, selectSlot: { _ in }, undo: {}, toggleZoom: {}, openFolder: {}
        ))

        let codes: [String: UInt16] = ["c": 8, "m": 46, "d": 2]
        func press(repeating: Bool) throws {
            let input = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: command,
                charactersIgnoringModifiers: command, isARepeat: repeating, keyCode: codes[command]!
            ))
            #expect(monitor.handleKeyEvent(input) == nil)
        }

        try press(repeating: false)
        for _ in 0..<4 {
            try press(repeating: true)
        }
        await operations.waitUntilIdle()
        #expect(state.culling.undoStack.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).count == 1)
        #expect(state.review.images.count == (command == "c" ? 1 : 2))

        try press(repeating: false)
        await operations.waitUntilIdle()
        #expect(state.culling.undoStack.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).count == 2)
    }

    @Test
    func symbolicLinksArePreviewOnlyWithExplanation() async throws {
        let fm = FileManager.default
        let image = try writeDummyPNG(named: "original.png", in: sourceDir)
        let names = ["absolute.png", "relative.png"]
        try fm.createSymbolicLink(at: sourceDir.appendingPathComponent(names[0]), withDestinationURL: image)
        try fm.createSymbolicLink(atPath: sourceDir.appendingPathComponent(names[1]).path, withDestinationPath: image.lastPathComponent)
        let bytes = try Data(contentsOf: image)
        var pickerCalls = 0
        let ops = FileOperations { _ in
            Issue.record("Symbolic link reached trash handler")
            return nil
        }
        let state = AppState(fileOperations: ops, userDefaults: userDefaults,
                             folderPicker: { _, _ in pickerCalls += 1; return self.targetDir })

        for name in names {
            let link = sourceDir.appendingPathComponent(name)
            state.review.openFolder(sourceDir, selecting: link)
            await state.review.waitForFolderLoad()
            #expect(state.review.currentImageURL?.lastPathComponent == name)
            #expect(state.review.currentImageIsSymbolicLink)
            for _ in 0..<150 where state.review.currentPreview == nil && !state.review.currentImageFailed {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(state.review.currentPreview?.pixelWidth == 4)
            #expect(!state.culling.canCullCurrentImage)
            state.culling.copyCurrentImage()
            #expect(state.toasts.message?.text.contains("symbolic links") == true)
            state.culling.moveCurrentImage()
            #expect(state.toasts.message?.isError == true)
            state.culling.trashCurrentImage()
            await ops.waitUntilIdle()
            #expect(state.culling.undoStack.isEmpty)
            #expect(FileOperations.isSymbolicLink(at: link))
        }
        // A link may become dangling after the directory scan.
        let temporaryImage = try writeDummyPNG(named: "temporary.png", in: targetDir)
        let broken = sourceDir.appendingPathComponent("broken.png")
        try fm.createSymbolicLink(at: broken, withDestinationURL: temporaryImage)
        state.review.openFolder(sourceDir, selecting: broken)
        await state.review.waitForFolderLoad()
        try #require(state.review.currentImageURL?.lastPathComponent == "broken.png")
        try fm.removeItem(at: temporaryImage)
        state.review.reloadCurrentPreview()
        for _ in 0..<150 where !state.review.currentImageFailed {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.review.currentImageFailed)
        #expect(state.review.currentImageIsSymbolicLink)
        state.culling.trashCurrentImage()
        await ops.waitUntilIdle()
        #expect(state.culling.undoStack.isEmpty)
        #expect(FileOperations.isSymbolicLink(at: broken))
        #expect(state.toasts.message?.isError == true)

        #expect(pickerCalls == 0)
        #expect(try Data(contentsOf: image) == bytes)
        #expect(try fm.contentsOfDirectory(atPath: targetDir.path).isEmpty)
        state.review.openFolder(sourceDir, selecting: image)
        await state.review.waitForFolderLoad()
        #expect(!state.review.currentImageIsSymbolicLink)
        for _ in 0..<150 where !state.culling.canCullCurrentImage {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.culling.canCullCurrentImage)

        let folderLink = tempDir.appendingPathComponent("source-link", isDirectory: true)
        try fm.createSymbolicLink(at: folderLink, withDestinationURL: sourceDir)
        state.review.openFolder(folderLink)
        await state.review.waitForFolderLoad()
        let index = try #require(state.review.images.firstIndex(where: { $0.lastPathComponent == image.lastPathComponent }))
        state.review.jumpToImage(number: index + 1)
        #expect(!state.review.currentImageIsSymbolicLink)
        for _ in 0..<150 where !state.culling.canCullCurrentImage {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.culling.canCullCurrentImage)
    }

    @Test
    func corruptedImageSetsFailureFlagAndAllowsTrash() async throws {
        let mockTrashDir = tempDir.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: mockTrashDir, withIntermediateDirectories: true)

        let brokenURL = sourceDir.appendingPathComponent("broken_\(UUID().uuidString).jpg")
        try Data("corrupted".utf8).write(to: brokenURL)
        try writeDummyPNG(named: "good.png", in: sourceDir)

        let ops = FileOperations { url in
            let dest = FileOperations.uniqueDestinationURL(for: url, in: mockTrashDir)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let state = AppState(fileOperations: ops, userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()

        for _ in 0..<50 where !state.review.currentImageFailed {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(state.review.currentImageFailed)
        state.culling.trashCurrentImage()
        await state.fileOperations.waitUntilIdle()

        #expect(state.review.images.map(\.lastPathComponent) == ["good.png"])
        #expect(state.culling.undoStack.count == 1)
    }

    @Test
    func navigationKeepsPreviousImageUntilNewImageDecodes() async throws {
        let first = try writeDummyPNG(named: "1_first.png", in: sourceDir)
        for index in 2..<8 {
            try writeDummyPNG(named: "\(index)_neighbor.png", in: sourceDir)
        }
        let last = try writeDummyPNG(named: "8_last.png", in: sourceDir)

        let ops = FileOperations { url in
            let destination = self.targetDir.appendingPathComponent("trashed-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let state = AppState(fileOperations: ops, userDefaults: userDefaults, folderPicker: { _, _ in self.targetDir })
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        state.targets.setTargetFolder(for: 1)

        for _ in 0..<50 where state.review.currentLoadedImageURL != first.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let firstLoaded = try #require(state.review.currentLoadedImage)
        #expect(state.review.currentLoadedImageURL == first.standardizedFileURL)

        state.review.jumpToLast()

        // Immediately after navigation (before async decode completes), previous image remains displayed
        #expect(state.review.currentImageURL == last.standardizedFileURL)
        #expect(state.review.currentLoadedImage != nil)
        #expect(state.review.currentLoadedImage?.cgImage === firstLoaded.cgImage)
        #expect(state.review.currentLoadedImageURL == first.standardizedFileURL)
        #expect(!state.culling.canCullCurrentImage)
        state.culling.copyCurrentImage()
        state.culling.moveCurrentImage()
        state.culling.trashCurrentImage()

        await ops.waitUntilIdle()
        #expect(state.review.images.count == 8)
        #expect(state.culling.undoStack.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: targetDir.path).isEmpty)

        for _ in 0..<50 where state.review.currentLoadedImageURL != last.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(state.review.currentLoadedImage != nil)
        #expect(state.review.currentLoadedImageURL == last.standardizedFileURL)
        #expect(state.review.currentLoadedImage?.cgImage !== firstLoaded.cgImage)
        #expect(state.culling.canCullCurrentImage)
        state.culling.moveCurrentImage()
        await ops.waitUntilIdle()
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent(last.lastPathComponent).path))
    }

    @Test
    func openFolderLoadsFirstImageWithoutCacheClearRace() async throws {
        let first = try writeDummyPNG(named: "first.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()

        for _ in 0..<50 where state.review.currentLoadedImageURL != first.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(state.review.currentLoadedImage != nil)
        #expect(state.review.currentLoadedImageURL == first.standardizedFileURL)
        #expect(!state.review.currentImageFailed)
    }

    @Test
    func sortByNameSizeDateModifiedAndType() async throws {
        let smallJPG = sourceDir.appendingPathComponent("b_small.jpg")
        let mediumPNG = sourceDir.appendingPathComponent("a_medium.png")
        let largeTIFF = sourceDir.appendingPathComponent("c_large.tiff")

        try Data(repeating: 1, count: 100).write(to: smallJPG)
        try Data(repeating: 2, count: 500).write(to: mediumPNG)
        try Data(repeating: 3, count: 1000).write(to: largeTIFF)

        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-300)],
            ofItemAtPath: mediumPNG.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-100)],
            ofItemAtPath: largeTIFF.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-200)],
            ofItemAtPath: smallJPG.path
        )

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()

        // Default: Name ascending
        #expect(state.review.images.map(\.lastPathComponent) == ["a_medium.png", "b_small.jpg", "c_large.tiff"])

        // Name descending
        state.review.toggleSortDirection()
        #expect(state.review.images.map(\.lastPathComponent) == ["c_large.tiff", "b_small.jpg", "a_medium.png"])

        // File size ascending / descending
        state.review.setSort(field: .fileSize, direction: .ascending)
        #expect(state.review.images.map(\.lastPathComponent) == ["b_small.jpg", "a_medium.png", "c_large.tiff"])
        state.review.toggleSortDirection()
        #expect(state.review.images.map(\.lastPathComponent) == ["c_large.tiff", "a_medium.png", "b_small.jpg"])

        // Date modified ascending / descending
        state.review.setSort(field: .dateModified, direction: .ascending)
        #expect(state.review.images.map(\.lastPathComponent) == ["a_medium.png", "b_small.jpg", "c_large.tiff"])
        state.review.toggleSortDirection()
        #expect(state.review.images.map(\.lastPathComponent) == ["c_large.tiff", "b_small.jpg", "a_medium.png"])

        // File type (extension) ascending / descending
        state.review.setSort(field: .fileType, direction: .ascending)
        #expect(state.review.images.map(\.lastPathComponent) == ["b_small.jpg", "a_medium.png", "c_large.tiff"])
        state.review.toggleSortDirection()
        #expect(state.review.images.map(\.lastPathComponent) == ["c_large.tiff", "a_medium.png", "b_small.jpg"])
    }

    @Test
    func resortingPreservesCurrentViewedImage() async throws {
        let img1 = try writeDummyPNG(named: "a.png", in: sourceDir)
        let img2 = try writeDummyPNG(named: "b.png", in: sourceDir)
        let img3 = try writeDummyPNG(named: "c.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        state.review.nextImage()
        #expect(state.review.currentIndex == 1)
        #expect(state.review.currentImageURL == img2.standardizedFileURL)

        state.review.toggleSortDirection()
        #expect(state.review.images == [img3.standardizedFileURL, img2.standardizedFileURL, img1.standardizedFileURL])
        #expect(state.review.currentImageURL == img2.standardizedFileURL)
        #expect(state.review.currentIndex == 1)

        state.review.nextImage()
        #expect(state.review.currentImageURL == img1.standardizedFileURL)
        #expect(state.review.currentIndex == 2)

        state.review.toggleSortDirection()
        #expect(state.review.currentImageURL == img1.standardizedFileURL)
        #expect(state.review.currentIndex == 0)
    }

    @Test
    func sortPreferencesPersistAcrossInstances() {
        let state = AppState(userDefaults: userDefaults)
        state.review.setSort(field: .dateModified, direction: .descending)

        let restored = AppState(userDefaults: userDefaults)
        #expect(restored.review.sort.field == .dateModified)
        #expect(restored.review.sort.direction == .descending)
    }

    @Test
    func pageUpDownAndFirstLastNavigation() async throws {
        let sampleURL = try writeDummyPNG(named: "img_001.png", in: sourceDir)
        let sampleData = try Data(contentsOf: sampleURL)
        for idx in 2...250 {
            let name = String(format: "img_%03d.png", idx)
            try sampleData.write(to: sourceDir.appendingPathComponent(name))
        }

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        #expect(state.review.images.count == 250)
        #expect(state.review.currentIndex == 0)

        state.review.jumpBy(100)
        #expect(state.review.currentIndex == 100)

        state.review.jumpBy(100)
        #expect(state.review.currentIndex == 200)

        // Clamps at end
        state.review.jumpBy(100)
        #expect(state.review.currentIndex == 249)

        state.review.jumpBy(-100)
        #expect(state.review.currentIndex == 149)

        state.review.jumpBy(-100)
        #expect(state.review.currentIndex == 49)

        // Clamps at start
        state.review.jumpBy(-100)
        #expect(state.review.currentIndex == 0)

        state.review.jumpToLast()
        #expect(state.review.currentIndex == 249)

        state.review.jumpBy(Int.min)
        #expect(state.review.currentIndex == 0)

        state.review.nextImage()
        state.review.jumpBy(Int.max)
        #expect(state.review.currentIndex == 249)

        state.review.jumpToFirst()
        #expect(state.review.currentIndex == 0)
    }

    @Test
    func jumpToImageAndInlineCommitParsing() async throws {
        for idx in 1...50 {
            try Data().write(to: sourceDir.appendingPathComponent(String(format: "p_%02d.jpg", idx)))
        }

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()

        state.review.beginJumpIndexEditing()
        #expect(state.review.isEditingJumpIndex)

        state.review.commitJumpIndex(" 42 ")
        #expect(!state.review.isEditingJumpIndex)
        #expect(state.review.currentIndex == 41)

        // Clamps below 1 and above count
        state.review.commitJumpIndex("0")
        #expect(state.review.currentIndex == 0)

        state.review.commitJumpIndex("9999")
        #expect(state.review.currentIndex == 49)

        state.review.commitJumpIndex(String(Int.min))
        #expect(state.review.currentIndex == 0)
        state.review.jumpToLast()

        // Invalid input leaves index unchanged
        state.review.commitJumpIndex("abc")
        #expect(state.review.currentIndex == 49)

        // Cancel leaves index unchanged
        state.review.beginJumpIndexEditing()
        state.review.cancelJumpIndexEditing()
        #expect(!state.review.isEditingJumpIndex)
        #expect(state.review.currentIndex == 49)
    }

    @Test
    func clearSlotRemovesPersistedTarget() throws {
        let pick = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        pick.targets.setTargetFolder(for: 2)
        #expect(pick.targets.folders[2] == targetDir.standardizedFileURL)

        pick.targets.clearSlot(2)
        #expect(pick.targets.folders[2] == nil)

        let restored = AppState(userDefaults: userDefaults)
        #expect(restored.targets.folders[2] == nil)
    }

    @Test
    func targetCountUsesTheActiveFolderAndRefreshesAfterExternalChanges() async throws {
        let nested = targetDir.appendingPathComponent("nested.jpg", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try writeDummyPNG(named: "ignored.png", in: nested)
        try writeDummyPNG(named: ".hidden.png", in: targetDir)
        for name in ["pair.NEF", "pair.JPG", "pair.xmp"] {
            try Data().write(to: targetDir.appendingPathComponent(name))
        }
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        state.targets.setTargetFolder(for: 1)
        try await expectTargetCount(.ready(2), in: state.targets)

        try writeDummyPNG(named: "new.png", in: targetDir)
        state.targets.refreshPhotoCount()
        try await expectTargetCount(.ready(3), in: state.targets)

        try FileManager.default.removeItem(at: targetDir)
        state.targets.refreshPhotoCount()
        try await expectTargetCount(.unavailable, in: state.targets)

        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)
        state.targets.refreshPhotoCount()
        try await expectTargetCount(.ready(0), in: state.targets)
    }

    @Test
    func countAndResumeFollowFileOperationsAndUndo() async throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let third = try writeDummyPNG(named: "c.png", in: sourceDir)
        let trash = tempDir.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let operations = FileOperations { source in
            let destination = trash.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        let state = AppState(fileOperations: operations, userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)
        try await expectTargetCount(.ready(0), in: state.targets)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.culling.copyCurrentImage()
        #expect(state.targets.photoCount == .ready(0))
        #expect(state.review.currentImageURL == second.standardizedFileURL)
        gate.finish()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(1), in: state.targets)

        state.culling.moveCurrentImage()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(2), in: state.targets)
        let afterMove = AppState(userDefaults: userDefaults)
        afterMove.resumeLastReview()
        await afterMove.review.waitForFolderLoad()
        #expect(afterMove.review.currentImageURL == third.standardizedFileURL)

        state.culling.undo()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(1), in: state.targets)
        let afterUndo = AppState(userDefaults: userDefaults)
        afterUndo.resumeLastReview()
        await afterUndo.review.waitForFolderLoad()
        #expect(afterUndo.review.currentImageURL == second.standardizedFileURL)

        state.culling.undo()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(0), in: state.targets)
        #expect(state.review.currentImageURL == first.standardizedFileURL)
    }

    @Test
    func assigningTargetSlotOpensPickerOnce() {
        var pickerCalls = 0
        let state = AppState(userDefaults: userDefaults) { _, _ in
            pickerCalls += 1
            return self.targetDir
        }

        state.targets.selectSlot(2, assignFolder: true)
        #expect(pickerCalls == 1)
        #expect(state.targets.activeFolderURL == targetDir.standardizedFileURL)
        state.targets.selectSlot(2, assignFolder: true)
        #expect(pickerCalls == 2)
    }

    @Test(arguments: [false, true])
    func queuedMoveRejectsReplacedSource(replaceWithDirectory: Bool) async throws {
        let source = try writeDummyPNG(named: "a.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.culling.moveCurrentImage()
        try FileManager.default.moveItem(at: source, to: sourceDir.appendingPathComponent("renamed.png"))
        if replaceWithDirectory {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try Data("keep".utf8).write(to: source.appendingPathComponent("notes.txt"))
        } else {
            try writeDummyPNG(named: "a.png", in: sourceDir)
        }
        gate.finish()
        await state.fileOperations.waitUntilIdle()

        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(!FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("a.png").path))
        #expect(state.review.images == (replaceWithDirectory ? [] : [source.standardizedFileURL]))
        #expect(state.toasts.message?.isError == true)
        #expect(state.culling.undoStack.isEmpty)
    }

    @Test
    func targetCountOnlyShowsTheSelectedSlot() async throws {
        try writeDummyPNG(named: "a.png", in: targetDir)
        var target = targetDir
        let state = AppState(userDefaults: userDefaults) { _, _ in target }
        state.targets.setTargetFolder(for: 1)
        target = sourceDir
        state.targets.setTargetFolder(for: 2)

        state.targets.selectSlot(2)
        #expect(state.targets.photoCount == .loading)
        try await expectTargetCount(.ready(0), in: state.targets)
        state.targets.selectSlot(1)
        #expect(state.targets.photoCount == .loading)
        try await expectTargetCount(.ready(1), in: state.targets)

        state.targets.refreshPhotoCount()
        state.targets.clearSlot(1)
        #expect(state.targets.photoCount == nil)
    }

    @Test
    func failedCopyReselectsSourceForRetry() async throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.culling.copyCurrentImage()
        #expect(state.review.currentImageURL == second.standardizedFileURL)
        #expect(state.toasts.message?.text.hasPrefix("Copied") == false)
        try FileManager.default.removeItem(at: targetDir)

        gate.finish()
        await state.fileOperations.waitUntilIdle()
        #expect(state.review.currentImageURL == first.standardizedFileURL)
        #expect(state.toasts.message?.isError == true)
        #expect(state.culling.undoStack.isEmpty)

        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)
        state.culling.copyCurrentImage()
        await state.fileOperations.waitUntilIdle()
        #expect(state.review.currentImageURL == second.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("a.png").path))
        #expect(state.toasts.message?.text.hasPrefix("Copied") == true)
    }

    @Test(arguments: [false, true])
    func pendingMoveKeepsNewFolderIndependent(fail: Bool) async throws {
        let original = try writeDummyPNG(named: "a.png", in: sourceDir)
        let otherFolder = tempDir.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        let otherImage = try writeDummyPNG(named: "b.png", in: otherFolder)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.culling.moveCurrentImage()
        if fail {
            try FileManager.default.removeItem(at: targetDir)
        }
        state.review.openFolder(otherFolder)
        await state.review.waitForFolderLoad()
        gate.finish()
        await state.fileOperations.waitUntilIdle()

        #expect(state.review.currentFolderURL == otherFolder.standardizedFileURL)
        #expect(state.review.images == [otherImage.standardizedFileURL])
        #expect(state.culling.undoStack.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path) == fail)
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("a.png").path) == !fail)
    }

    @Test(arguments: [false, true])
    func pendingMoveUpdatesReopenedSourceOrDestination(openDestination: Bool) async throws {
        let original = try writeDummyPNG(named: "a.png", in: sourceDir)
        let destination = targetDir.appendingPathComponent("a.png")
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.culling.moveCurrentImage()
        state.review.openFolder(openDestination ? targetDir : sourceDir)
        await state.review.waitForFolderLoad()
        #expect(state.review.images == (openDestination ? [] : [original.standardizedFileURL]))
        gate.finish()
        await state.fileOperations.waitUntilIdle()

        #expect(state.review.images == (openDestination ? [destination.standardizedFileURL] : []))
        #expect(state.culling.undoStack.isEmpty)
    }

    @Test
    func undoRestoresCurrentSortOrderAfterNameConflictClears() async throws {
        let original = try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)
        try writeDummyPNG(named: "c.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)
        state.culling.moveCurrentImage()
        await state.fileOperations.waitUntilIdle()
        state.review.toggleSortDirection()

        let conflict = Data("a different file".utf8)
        try conflict.write(to: original)
        state.culling.undo()
        await state.fileOperations.waitUntilIdle()
        #expect(try Data(contentsOf: original) == conflict)
        #expect(state.toasts.message?.isError == true)
        #expect(state.culling.undoStack.count == 1)

        try FileManager.default.removeItem(at: original)
        state.culling.undo()
        await state.fileOperations.waitUntilIdle()
        #expect(state.review.images.map(\.lastPathComponent) == ["c.png", "b.png", "a.png"])
        #expect(state.review.currentImageURL == original.standardizedFileURL)
        #expect(state.culling.undoStack.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test
    func undoHistoryResetsOnlyAfterSuccessfullyOpeningAFolder() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.culling.copyCurrentImage()
        await state.fileOperations.waitUntilIdle()
        try #require(state.culling.canUndo)

        state.review.openFolder(tempDir.appendingPathComponent("Missing"))
        await state.review.waitForFolderLoad()
        #expect(state.review.currentFolderURL == sourceDir.standardizedFileURL)
        #expect(state.culling.canUndo)

        state.review.openFolder(targetDir)
        await state.review.waitForFolderLoad()
        #expect(state.review.currentFolderURL == targetDir.standardizedFileURL)
        #expect(state.culling.undoStack.isEmpty)
    }

    @Test
    func terminationWaitsForAcceptedOperationsAndStopsNewOnes() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let destination = targetDir.appendingPathComponent("a.png")
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.targets.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.culling.moveCurrentImage()
        let (ready, signalReady) = AsyncStream<Bool>.makeStream()
        var terminationAcknowledged = false
        state.prepareToTerminate {
            terminationAcknowledged = true
            signalReady.yield(FileManager.default.fileExists(atPath: destination.path))
            signalReady.finish()
        }
        #expect(!state.culling.canCullCurrentImage)
        state.culling.moveCurrentImage()
        state.culling.undo()
        #expect(state.review.images == [second.standardizedFileURL])
        await Task.yield()
        #expect(!terminationAcknowledged)

        gate.finish()
        var result = ready.makeAsyncIterator()
        #expect(await result.next() == true)
        await state.fileOperations.waitUntilIdle()
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test
    func neighborPreviewsTogglePersistsAndLoadsAdjacentImages() async throws {
        let first = try writeDummyPNG(named: "1.png", in: sourceDir)
        let second = try writeDummyPNG(named: "2.png", in: sourceDir)
        let third = try writeDummyPNG(named: "3.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        #expect(!state.review.showNeighborPreviews)
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        #expect(state.review.previousLoadedImage == nil)
        #expect(state.review.nextLoadedImage == nil)

        state.review.toggleNeighborPreviews()
        #expect(state.review.showNeighborPreviews)
        #expect(AppState(userDefaults: userDefaults).review.showNeighborPreviews)

        // First photo: no previous, next is 2.png
        #expect(state.review.previousImageURL == nil)
        #expect(state.review.nextImageURL == second.standardizedFileURL)
        try await expectNeighborPreviews(previous: nil, next: second.standardizedFileURL, in: state.review)

        // Middle photo: previous is 1.png, next is 3.png
        state.review.nextImage()
        #expect(state.review.previousImageURL == first.standardizedFileURL)
        #expect(state.review.nextImageURL == third.standardizedFileURL)
        try await expectNeighborPreviews(previous: first.standardizedFileURL, next: third.standardizedFileURL, in: state.review)

        // Last photo: previous is 2.png, no next
        state.review.nextImage()
        #expect(state.review.previousImageURL == second.standardizedFileURL)
        #expect(state.review.nextImageURL == nil)
        try await expectNeighborPreviews(previous: second.standardizedFileURL, next: nil, in: state.review)

        // Toggling off clears loaded neighbor previews and persists
        state.review.toggleNeighborPreviews()
        #expect(!state.review.showNeighborPreviews)
        #expect(!AppState(userDefaults: userDefaults).review.showNeighborPreviews)
        #expect(state.review.previousLoadedImage == nil)
        #expect(state.review.nextLoadedImage == nil)
    }

    @Test
    func neighborPreviewsUpdateAfterResort() async throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let third = try writeDummyPNG(named: "c.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.review.toggleNeighborPreviews()
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        state.review.nextImage()
        #expect(state.review.currentImageURL == second.standardizedFileURL)
        try await expectNeighborPreviews(previous: first.standardizedFileURL, next: third.standardizedFileURL, in: state.review)

        state.review.toggleSortDirection()
        #expect(state.review.currentImageURL == second.standardizedFileURL)
        #expect(state.review.previousImageURL == third.standardizedFileURL)
        #expect(state.review.nextImageURL == first.standardizedFileURL)
        try await expectNeighborPreviews(previous: third.standardizedFileURL, next: first.standardizedFileURL, in: state.review)
    }

    @Test
    func rapidFolderOpenCancelsStaleLoadAndShowsLatestFolder() async throws {
        for idx in 1...100 {
            try Data().write(to: sourceDir.appendingPathComponent(String(format: "s_%03d.png", idx)))
        }
        let latest = try writeDummyPNG(named: "latest.png", in: targetDir)

        let state = AppState(userDefaults: userDefaults)
        state.review.openFolder(sourceDir)
        state.review.openFolder(targetDir)
        await state.review.waitForFolderLoad()

        #expect(state.review.currentFolderURL == targetDir.standardizedFileURL)
        #expect(state.review.images == [latest.standardizedFileURL])
    }

    // MARK: - Helpers

    private func expectNeighborPreviews(previous: URL?, next: URL?, in review: ReviewState) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while (review.previousLoadedImageURL != previous || review.nextLoadedImageURL != next), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(review.previousLoadedImageURL == previous)
        try #require(review.nextLoadedImageURL == next)
        #expect((review.previousLoadedImage != nil) == (previous != nil))
        #expect((review.nextLoadedImage != nil) == (next != nil))
    }

    private func expectTargetCount(_ expected: TargetPhotoCount, in targets: TargetSlotsState) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while targets.photoCount != expected, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(targets.photoCount == expected)
    }

    private func openFolderWithCachedPreviews(_ state: AppState) async throws {
        state.review.openFolder(sourceDir)
        await state.review.waitForFolderLoad()
        for url in state.review.images {
            state.review.imageLoader.cache.insert(try ImageLoader.decodeImage(at: url), for: url)
        }
        state.review.loadCurrentImage()
        try #require(state.culling.canCullCurrentImage)
    }

    private func pauseFileOperations(_ operations: FileOperations) -> AsyncStream<Void>.Continuation {
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        operations.enqueue {
            for await _ in gate {}
        }
        return continuation
    }

    @discardableResult
    private func writeDummyPNG(named name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let bytes = [UInt8](repeating: 128, count: 4 * 4 * 4)
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let cgImage = CGImage(
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: 16,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return url
    }
}
