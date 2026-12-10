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
    func folderLoadingNaturalSortNonRecursiveAndIgnoresHidden() throws {
        try writeDummyPNG(named: "img10.png", in: sourceDir)
        try writeDummyPNG(named: "img2.png", in: sourceDir)
        try writeDummyPNG(named: "img1.png", in: sourceDir)
        try writeDummyPNG(named: ".hidden.png", in: sourceDir)
        try Data("ignore".utf8).write(to: sourceDir.appendingPathComponent("notes.txt"))

        let subDir = sourceDir.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try writeDummyPNG(named: "nested.png", in: subDir)

        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)

        #expect(state.images.map(\.lastPathComponent) == ["img1.png", "img2.png", "img10.png"])
        #expect(state.currentIndex == 0)
    }

    @Test
    func droppedImageOpensParentFolderAtDroppedImage() throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        let target = try writeDummyPNG(named: "b.png", in: sourceDir)
        try writeDummyPNG(named: "c.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.handleDroppedURL(target)

        #expect(state.currentFolderURL == sourceDir.standardizedFileURL)
        #expect(state.currentIndex == 1)
        #expect(state.currentImageURL?.lastPathComponent == "b.png")
    }

    @Test
    func resumePrefersSavedFilenameAndPickerStartsAtTheBeginning() throws {
        try writeDummyPNG(named: "b.png", in: sourceDir)
        let lastViewed = try writeDummyPNG(named: "c.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)
        state.nextImage()
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)

        let restored = AppState(userDefaults: userDefaults) { _, _ in self.sourceDir }
        #expect(restored.currentFolderURL == nil)
        #expect(restored.resumeFolderURL == sourceDir.standardizedFileURL)
        restored.resumeLastReview()
        #expect(restored.currentImageURL == lastViewed.standardizedFileURL)
        #expect(restored.currentIndex == 2)

        restored.openFolderPicker()
        #expect(restored.currentImageURL == first.standardizedFileURL)
    }

    @Test(arguments: [false, true])
    func resumeMissingImageUsesSortedPosition(clampToLast: Bool) throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let lastViewed = try writeDummyPNG(named: "c.png", in: sourceDir)
        try writeDummyPNG(named: "d.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults)
        state.handleDroppedURL(lastViewed)
        state.toggleSortDirection()
        #expect(state.currentIndex == 1)

        try FileManager.default.removeItem(at: lastViewed)
        if clampToLast {
            try FileManager.default.removeItem(at: second)
            try FileManager.default.removeItem(at: sourceDir.appendingPathComponent("d.png"))
        }

        let restored = AppState(userDefaults: userDefaults)
        restored.resumeLastReview()
        #expect(restored.currentImageURL == (clampToLast ? first : second).standardizedFileURL)
    }

    @Test
    func resumeCanRetryAnUnavailableFolderAndClearsAnEmptyFolder() throws {
        let photo = try writeDummyPNG(named: "a.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)

        let relocated = tempDir.appendingPathComponent("Relocated", isDirectory: true)
        try FileManager.default.moveItem(at: sourceDir, to: relocated)
        let restored = AppState(userDefaults: userDefaults)
        restored.resumeLastReview()
        #expect(restored.currentFolderURL == nil)
        #expect(restored.toast?.isError == true)
        #expect(restored.resumeFolderURL == sourceDir.standardizedFileURL)

        try FileManager.default.moveItem(at: relocated, to: sourceDir)
        restored.resumeLastReview()
        #expect(restored.currentImageURL == photo.standardizedFileURL)

        try FileManager.default.removeItem(at: photo)
        let empty = AppState(userDefaults: userDefaults)
        empty.resumeLastReview()
        #expect(empty.isEmptyFolder)
        #expect(empty.resumeFolderURL == nil)
        #expect(AppState(userDefaults: userDefaults).resumeFolderURL == nil)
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
        state.copyCurrentImage()

        await state.fileOperations.waitUntilIdle()

        #expect(pickerCalls == 1)
        #expect(state.activeTargetURL == targetDir.standardizedFileURL)
        #expect(state.currentIndex == 1)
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
        state.setTargetFolder(for: 1)

        state.copyCurrentImage()
        #expect(state.currentIndex == 0)
        #expect(state.toast?.text == "Target folder is the same as source")
        #expect(state.toast?.isError == true)

        state.moveCurrentImage()
        #expect(state.images.count == 2)
        #expect(state.toast?.text == "Target folder is the same as source")
        #expect(state.toast?.isError == true)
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
        state.setTargetFolder(for: 1)
        try FileManager.default.removeItem(at: ephemeralTarget)

        state.moveCurrentImage()

        #expect(state.images.count == 2)
        #expect(state.currentIndex == 0)
        #expect(state.toast?.isError == true)
    }

    @Test
    func lastImageRemovedClampsAndEmptyState() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults) { _, _ in
            self.targetDir
        }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)
        state.nextImage()
        #expect(state.currentIndex == 1)

        state.moveCurrentImage()
        #expect(state.images.count == 1)
        #expect(state.currentIndex == 0)
        #expect(!state.isEmptyFolder)

        state.moveCurrentImage()
        #expect(state.images.count == 0)
        #expect(state.currentIndex == 0)
        #expect(state.isEmptyFolder)

        await state.fileOperations.waitUntilIdle()
        #expect(state.undoStack.count == 2)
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
        state.setTargetFolder(for: 1)

        for _ in 0..<10 {
            state.moveCurrentImage()
        }

        #expect(state.images.isEmpty)
        await state.fileOperations.waitUntilIdle()

        #expect(state.undoStack.count == 10)
        for idx in 1...10 {
            #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("img_\(idx).png").path))
            #expect(!FileManager.default.fileExists(atPath: sourceDir.appendingPathComponent("img_\(idx).png").path))
        }

        for _ in 0..<10 {
            state.undo()
        }
        await state.fileOperations.waitUntilIdle()

        #expect(state.images.count == 10)
        #expect(state.undoStack.isEmpty)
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
        pick1.setTargetFolder(for: 1)
        let pick3 = AppState(userDefaults: userDefaults) { _, _ in slot3Dir }
        pick3.selectSlot(3)

        let restored = AppState(userDefaults: userDefaults)
        #expect(restored.activeSlot == 3)
        #expect(restored.targetSlots[1] == slot1Dir.standardizedFileURL)
        #expect(restored.targetSlots[3] == slot3Dir.standardizedFileURL)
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
        state.setTargetFolder(for: 1)

        for _ in 0..<55 {
            state.moveCurrentImage()
        }
        await state.fileOperations.waitUntilIdle()

        #expect(state.undoStack.count == AppState.maxUndoCount)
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
        state.openFolder(sourceDir)

        for _ in 0..<50 where !state.currentImageFailed {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(state.currentImageFailed)
        state.trashCurrentImage()
        await state.fileOperations.waitUntilIdle()

        #expect(state.images.map(\.lastPathComponent) == ["good.png"])
        #expect(state.undoStack.count == 1)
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
        state.openFolder(sourceDir)
        state.setTargetFolder(for: 1)

        for _ in 0..<50 where state.currentLoadedImageURL != first.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let firstLoaded = try #require(state.currentLoadedImage)
        #expect(state.currentLoadedImageURL == first.standardizedFileURL)

        state.jumpToLast()

        // Immediately after navigation (before async decode completes), previous image remains displayed
        #expect(state.currentImageURL == last.standardizedFileURL)
        #expect(state.currentLoadedImage != nil)
        #expect(state.currentLoadedImage?.cgImage === firstLoaded.cgImage)
        #expect(state.currentLoadedImageURL == first.standardizedFileURL)
        #expect(!state.canCullCurrentImage)
        state.copyCurrentImage()
        state.moveCurrentImage()
        state.trashCurrentImage()

        await ops.waitUntilIdle()
        #expect(state.images.count == 8)
        #expect(state.undoStack.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: targetDir.path).isEmpty)

        for _ in 0..<50 where state.currentLoadedImageURL != last.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(state.currentLoadedImage != nil)
        #expect(state.currentLoadedImageURL == last.standardizedFileURL)
        #expect(state.currentLoadedImage?.cgImage !== firstLoaded.cgImage)
        #expect(state.canCullCurrentImage)
        state.moveCurrentImage()
        await ops.waitUntilIdle()
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent(last.lastPathComponent).path))
    }

    @Test
    func openFolderLoadsFirstImageWithoutCacheClearRace() async throws {
        let first = try writeDummyPNG(named: "first.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)

        for _ in 0..<50 where state.currentLoadedImageURL != first.standardizedFileURL {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        #expect(state.currentLoadedImage != nil)
        #expect(state.currentLoadedImageURL == first.standardizedFileURL)
        #expect(!state.currentImageFailed)
    }

    @Test
    func sortByNameSizeDateModifiedAndType() throws {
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
        state.openFolder(sourceDir)

        // Default: Name ascending
        #expect(state.images.map(\.lastPathComponent) == ["a_medium.png", "b_small.jpg", "c_large.tiff"])

        // Name descending
        state.toggleSortDirection()
        #expect(state.images.map(\.lastPathComponent) == ["c_large.tiff", "b_small.jpg", "a_medium.png"])

        // File size ascending / descending
        state.setSort(field: .fileSize, direction: .ascending)
        #expect(state.images.map(\.lastPathComponent) == ["b_small.jpg", "a_medium.png", "c_large.tiff"])
        state.toggleSortDirection()
        #expect(state.images.map(\.lastPathComponent) == ["c_large.tiff", "a_medium.png", "b_small.jpg"])

        // Date modified ascending / descending
        state.setSort(field: .dateModified, direction: .ascending)
        #expect(state.images.map(\.lastPathComponent) == ["a_medium.png", "b_small.jpg", "c_large.tiff"])
        state.toggleSortDirection()
        #expect(state.images.map(\.lastPathComponent) == ["c_large.tiff", "b_small.jpg", "a_medium.png"])

        // File type (extension) ascending / descending
        state.setSort(field: .fileType, direction: .ascending)
        #expect(state.images.map(\.lastPathComponent) == ["b_small.jpg", "a_medium.png", "c_large.tiff"])
        state.toggleSortDirection()
        #expect(state.images.map(\.lastPathComponent) == ["c_large.tiff", "a_medium.png", "b_small.jpg"])
    }

    @Test
    func resortingPreservesCurrentViewedImage() throws {
        let img1 = try writeDummyPNG(named: "a.png", in: sourceDir)
        let img2 = try writeDummyPNG(named: "b.png", in: sourceDir)
        let img3 = try writeDummyPNG(named: "c.png", in: sourceDir)

        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)
        state.nextImage()
        #expect(state.currentIndex == 1)
        #expect(state.currentImageURL == img2.standardizedFileURL)

        state.toggleSortDirection()
        #expect(state.images == [img3.standardizedFileURL, img2.standardizedFileURL, img1.standardizedFileURL])
        #expect(state.currentImageURL == img2.standardizedFileURL)
        #expect(state.currentIndex == 1)

        state.nextImage()
        #expect(state.currentImageURL == img1.standardizedFileURL)
        #expect(state.currentIndex == 2)

        state.toggleSortDirection()
        #expect(state.currentImageURL == img1.standardizedFileURL)
        #expect(state.currentIndex == 0)
    }

    @Test
    func sortPreferencesPersistAcrossInstances() {
        let state = AppState(userDefaults: userDefaults)
        state.setSort(field: .dateModified, direction: .descending)

        let restored = AppState(userDefaults: userDefaults)
        #expect(restored.sortField == .dateModified)
        #expect(restored.sortDirection == .descending)
    }

    @Test
    func pageUpDownAndFirstLastNavigation() throws {
        let sampleURL = try writeDummyPNG(named: "img_001.png", in: sourceDir)
        let sampleData = try Data(contentsOf: sampleURL)
        for idx in 2...250 {
            let name = String(format: "img_%03d.png", idx)
            try sampleData.write(to: sourceDir.appendingPathComponent(name))
        }

        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)
        #expect(state.images.count == 250)
        #expect(state.currentIndex == 0)

        state.jumpBy(100)
        #expect(state.currentIndex == 100)

        state.jumpBy(100)
        #expect(state.currentIndex == 200)

        // Clamps at end
        state.jumpBy(100)
        #expect(state.currentIndex == 249)

        state.jumpBy(-100)
        #expect(state.currentIndex == 149)

        state.jumpBy(-100)
        #expect(state.currentIndex == 49)

        // Clamps at start
        state.jumpBy(-100)
        #expect(state.currentIndex == 0)

        state.jumpToLast()
        #expect(state.currentIndex == 249)

        state.jumpToFirst()
        #expect(state.currentIndex == 0)
    }

    @Test
    func jumpToImageAndInlineCommitParsing() throws {
        for idx in 1...50 {
            try Data().write(to: sourceDir.appendingPathComponent(String(format: "p_%02d.jpg", idx)))
        }

        let state = AppState(userDefaults: userDefaults)
        state.openFolder(sourceDir)

        state.beginJumpIndexEditing()
        #expect(state.isEditingJumpIndex)

        state.commitJumpIndex(" 42 ")
        #expect(!state.isEditingJumpIndex)
        #expect(state.currentIndex == 41)

        // Clamps below 1 and above count
        state.commitJumpIndex("0")
        #expect(state.currentIndex == 0)

        state.commitJumpIndex("9999")
        #expect(state.currentIndex == 49)

        // Invalid input leaves index unchanged
        state.commitJumpIndex("abc")
        #expect(state.currentIndex == 49)

        // Cancel leaves index unchanged
        state.beginJumpIndexEditing()
        state.cancelJumpIndexEditing()
        #expect(!state.isEditingJumpIndex)
        #expect(state.currentIndex == 49)
    }

    @Test
    func clearSlotRemovesPersistedTarget() throws {
        let pick = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        pick.setTargetFolder(for: 2)
        #expect(pick.targetSlots[2] == targetDir.standardizedFileURL)

        pick.clearSlot(2)
        #expect(pick.targetSlots[2] == nil)

        let restored = AppState(userDefaults: userDefaults)
        #expect(restored.targetSlots[2] == nil)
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
        state.setTargetFolder(for: 1)
        try await expectTargetCount(.ready(2), in: state)

        try writeDummyPNG(named: "new.png", in: targetDir)
        state.refreshTargetPhotoCount()
        try await expectTargetCount(.ready(3), in: state)

        try FileManager.default.removeItem(at: targetDir)
        state.refreshTargetPhotoCount()
        try await expectTargetCount(.unavailable, in: state)

        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)
        state.refreshTargetPhotoCount()
        try await expectTargetCount(.ready(0), in: state)
    }

    @Test
    func countAndResumeFollowFileOperationsAndUndo() async throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let third = try writeDummyPNG(named: "c.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)
        try await expectTargetCount(.ready(0), in: state)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.copyCurrentImage()
        #expect(state.targetPhotoCount == .ready(0))
        #expect(state.currentImageURL == second.standardizedFileURL)
        gate.finish()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(1), in: state)

        state.moveCurrentImage()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(2), in: state)
        let afterMove = AppState(userDefaults: userDefaults)
        afterMove.resumeLastReview()
        #expect(afterMove.currentImageURL == third.standardizedFileURL)

        state.undo()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(1), in: state)
        let afterUndo = AppState(userDefaults: userDefaults)
        afterUndo.resumeLastReview()
        #expect(afterUndo.currentImageURL == second.standardizedFileURL)

        state.undo()
        await state.fileOperations.waitUntilIdle()
        try await expectTargetCount(.ready(0), in: state)
        #expect(state.currentImageURL == first.standardizedFileURL)
    }

    @Test
    func targetCountOnlyShowsTheSelectedSlot() async throws {
        try writeDummyPNG(named: "a.png", in: targetDir)
        var target = targetDir
        let state = AppState(userDefaults: userDefaults) { _, _ in target }
        state.setTargetFolder(for: 1)
        target = sourceDir
        state.setTargetFolder(for: 2)

        state.selectSlot(2)
        #expect(state.targetPhotoCount == .loading)
        try await expectTargetCount(.ready(0), in: state)
        state.selectSlot(1)
        #expect(state.targetPhotoCount == .loading)
        try await expectTargetCount(.ready(1), in: state)

        state.refreshTargetPhotoCount()
        state.clearSlot(1)
        #expect(state.targetPhotoCount == nil)
    }

    @Test
    func failedCopyReselectsSourceForRetry() async throws {
        let first = try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.copyCurrentImage()
        #expect(state.currentImageURL == second.standardizedFileURL)
        #expect(state.toast?.text.hasPrefix("Copied") == false)
        try FileManager.default.removeItem(at: targetDir)

        gate.finish()
        await state.fileOperations.waitUntilIdle()
        #expect(state.currentImageURL == first.standardizedFileURL)
        #expect(state.toast?.isError == true)
        #expect(state.undoStack.isEmpty)

        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)
        state.copyCurrentImage()
        await state.fileOperations.waitUntilIdle()
        #expect(state.currentImageURL == second.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("a.png").path))
        #expect(state.toast?.text.hasPrefix("Copied") == true)
    }

    @Test(arguments: [false, true])
    func pendingMoveKeepsNewFolderIndependent(fail: Bool) async throws {
        let original = try writeDummyPNG(named: "a.png", in: sourceDir)
        let otherFolder = tempDir.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        let otherImage = try writeDummyPNG(named: "b.png", in: otherFolder)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.moveCurrentImage()
        if fail {
            try FileManager.default.removeItem(at: targetDir)
        }
        state.openFolder(otherFolder)
        gate.finish()
        await state.fileOperations.waitUntilIdle()

        #expect(state.currentFolderURL == otherFolder.standardizedFileURL)
        #expect(state.images == [otherImage.standardizedFileURL])
        #expect(state.undoStack.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path) == fail)
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("a.png").path) == !fail)
    }

    @Test(arguments: [false, true])
    func pendingMoveUpdatesReopenedSourceOrDestination(openDestination: Bool) async throws {
        let original = try writeDummyPNG(named: "a.png", in: sourceDir)
        let destination = targetDir.appendingPathComponent("a.png")
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.moveCurrentImage()
        state.openFolder(openDestination ? targetDir : sourceDir)
        #expect(state.images == (openDestination ? [] : [original.standardizedFileURL]))
        gate.finish()
        await state.fileOperations.waitUntilIdle()

        #expect(state.images == (openDestination ? [destination.standardizedFileURL] : []))
        #expect(state.undoStack.isEmpty)
    }

    @Test
    func undoRestoresCurrentSortOrderAfterNameConflictClears() async throws {
        let original = try writeDummyPNG(named: "a.png", in: sourceDir)
        try writeDummyPNG(named: "b.png", in: sourceDir)
        try writeDummyPNG(named: "c.png", in: sourceDir)
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)
        state.moveCurrentImage()
        await state.fileOperations.waitUntilIdle()
        state.toggleSortDirection()

        let conflict = Data("a different file".utf8)
        try conflict.write(to: original)
        state.undo()
        await state.fileOperations.waitUntilIdle()
        #expect(try Data(contentsOf: original) == conflict)
        #expect(state.toast?.isError == true)
        #expect(state.undoStack.count == 1)

        try FileManager.default.removeItem(at: original)
        state.undo()
        await state.fileOperations.waitUntilIdle()
        #expect(state.images.map(\.lastPathComponent) == ["c.png", "b.png", "a.png"])
        #expect(state.currentImageURL == original.standardizedFileURL)
        #expect(state.undoStack.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test
    func terminationWaitsForAcceptedOperationsAndStopsNewOnes() async throws {
        try writeDummyPNG(named: "a.png", in: sourceDir)
        let second = try writeDummyPNG(named: "b.png", in: sourceDir)
        let destination = targetDir.appendingPathComponent("a.png")
        let state = AppState(userDefaults: userDefaults) { _, _ in self.targetDir }
        try await openFolderWithCachedPreviews(state)
        state.setTargetFolder(for: 1)

        let gate = pauseFileOperations(state.fileOperations)
        defer { gate.finish() }
        state.moveCurrentImage()
        let (ready, signalReady) = AsyncStream<Bool>.makeStream()
        var terminationAcknowledged = false
        state.prepareToTerminate {
            terminationAcknowledged = true
            signalReady.yield(FileManager.default.fileExists(atPath: destination.path))
            signalReady.finish()
        }
        #expect(!state.canCullCurrentImage)
        state.moveCurrentImage()
        state.undo()
        #expect(state.images == [second.standardizedFileURL])
        await Task.yield()
        #expect(!terminationAcknowledged)

        gate.finish()
        var result = ready.makeAsyncIterator()
        #expect(await result.next() == true)
        await state.fileOperations.waitUntilIdle()
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    // MARK: - Helpers

    private func expectTargetCount(_ expected: TargetPhotoCount, in state: AppState) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while state.targetPhotoCount != expected, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(state.targetPhotoCount == expected)
    }

    private func openFolderWithCachedPreviews(_ state: AppState) async throws {
        state.openFolder(sourceDir)
        for url in state.images {
            await state.imageLoader.cache.insert(try ImageLoader.decodeImage(at: url), for: url)
        }
        state.loadCurrentImage()
        try #require(state.canCullCurrentImage)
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
