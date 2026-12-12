import Foundation
import Testing
@testable import FastCull

@Suite
final class FileOperationsTests {
    private let tempDir: URL
    private let sourceDir: URL
    private let targetDir: URL

    init() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FastCullFileOpsTests-\(UUID().uuidString)", isDirectory: true)
        sourceDir = tempDir.appendingPathComponent("Source", isDirectory: true)
        targetDir = tempDir.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDir)
    }

    @Test
    func uniqueDestinationURLCollisionSuffixing() throws {
        let src = sourceDir.appendingPathComponent("IMG_1234.jpg")
        try Data("a".utf8).write(to: src)

        let first = FileOperations.uniqueDestinationURL(for: src, in: targetDir)
        #expect(first.lastPathComponent == "IMG_1234.jpg")
        try Data("1".utf8).write(to: first)

        let second = FileOperations.uniqueDestinationURL(for: src, in: targetDir)
        #expect(second.lastPathComponent == "IMG_1234_1.jpg")
        try Data("2".utf8).write(to: second)

        let third = FileOperations.uniqueDestinationURL(for: src, in: targetDir)
        #expect(third.lastPathComponent == "IMG_1234_2.jpg")
    }

    @Test
    func copyAndUndoCopy() async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("image-data".utf8).write(to: src)

        let trash = tempDir.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: false)
        let ops = makeOperations(trash: trash)
        let version = try #require(PhotoFileVersion(at: src))
        let action = try await ops.copyRecordingUndo(sourceURL: src, expectedVersion: version, to: targetDir)
        let dest = action.destinationURL

        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: dest.path))

        try await ops.performUndo(action)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(try Data(contentsOf: trash.appendingPathComponent(dest.lastPathComponent)) == Data(contentsOf: src))
    }

    @Test(arguments: [false, true])
    func undoCopyPreservesEditedOrReplacedFile(replace: Bool) async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("original image".utf8).write(to: src)

        let ops = FileOperations()
        let version = try #require(PhotoFileVersion(at: src))
        let action = try await ops.copyRecordingUndo(sourceURL: src, expectedVersion: version, to: targetDir)
        let destination = action.destinationURL
        let movedCopy = targetDir.appendingPathComponent("original-copy.jpg")
        if replace {
            try FileManager.default.moveItem(at: destination, to: movedCopy)
        }
        let changedImage = Data("a different version of the image".utf8)
        try changedImage.write(to: destination)

        await #expect(throws: FileOperationError.self) {
            try await ops.performUndo(action)
        }
        #expect(try Data(contentsOf: destination) == changedImage)
        if replace {
            #expect(try Data(contentsOf: movedCopy) == Data(contentsOf: src))
        }
    }

    @Test(arguments: [false, true])
    func undoCopyPreservesCopyAfterOriginalIsLost(replace: Bool) async throws {
        let source = sourceDir.appendingPathComponent("photo.jpg")
        let original = Data("original".utf8)
        try original.write(to: source)
        let version = try #require(PhotoFileVersion(at: source))
        let ops = makeOperations(trash: tempDir)
        let action = try await ops.copyRecordingUndo(sourceURL: source, expectedVersion: version, to: targetDir)
        try FileManager.default.removeItem(at: source)
        if replace { try Data("replacement".utf8).write(to: source) }

        await #expect(throws: FileOperationError.self) { try await ops.performUndo(action) }
        #expect(try Data(contentsOf: action.destinationURL) == original)
    }

    @Test
    func moveAndUndoMove() async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("image-data".utf8).write(to: src)

        let ops = FileOperations()
        let version = try #require(PhotoFileVersion(at: src))
        let action = try await ops.moveRecordingUndo(sourceURL: src, expectedVersion: version, to: targetDir)
        let dest = action.destinationURL

        #expect(!FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: dest.path))

        try await ops.performUndo(action)
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    @Test
    func trashAndUndoTrash() async throws {
        let mockTrashDir = tempDir.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: mockTrashDir, withIntermediateDirectories: true)

        let src = sourceDir.appendingPathComponent("trashme-\(UUID().uuidString).jpg")
        try Data("trash-data".utf8).write(to: src)

        let ops = makeOperations(trash: mockTrashDir)
        let version = try #require(PhotoFileVersion(at: src))
        let undo = try await ops.trashRecordingUndo(sourceURL: src, expectedVersion: version)
        let action = try #require(undo)
        let resolvedTrashed = action.destinationURL

        #expect(!FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: resolvedTrashed.path))

        try await ops.performUndo(action)
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: resolvedTrashed.path))
    }

    @Test(arguments: [false, true])
    func undoDoesNotRestoreReplacementFromMoveOrTrash(useTrash: Bool) async throws {
        let source = sourceDir.appendingPathComponent("photo.jpg")
        try Data("original".utf8).write(to: source)
        let version = try #require(PhotoFileVersion(at: source))
        let ops = makeOperations(trash: targetDir)
        let action: UndoAction
        if useTrash {
            let undo = try await ops.trashRecordingUndo(sourceURL: source, expectedVersion: version)
            action = try #require(undo)
        } else {
            action = try await ops.moveRecordingUndo(sourceURL: source, expectedVersion: version, to: targetDir)
        }
        try FileManager.default.moveItem(at: action.destinationURL, to: targetDir.appendingPathComponent("renamed.jpg"))
        let replacement = Data("replacement".utf8)
        try replacement.write(to: action.destinationURL)

        await #expect(throws: FileOperationError.self) { try await ops.performUndo(action) }
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: action.destinationURL) == replacement)
    }

    @Test
    func missingTargetDirectoryThrows() async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("data".utf8).write(to: src)
        let missing = tempDir.appendingPathComponent("DoesNotExist", isDirectory: true)

        let ops = FileOperations()
        let version = try #require(PhotoFileVersion(at: src))
        await #expect(throws: FileOperationError.self) {
            _ = try await ops.moveRecordingUndo(sourceURL: src, expectedVersion: version, to: missing)
        }
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    @Test
    func undoThrowsWhenExternalFileMissing() async throws {
        let missingDest = targetDir.appendingPathComponent("gone.jpg")
        let src = sourceDir.appendingPathComponent("gone.jpg")

        let ops = FileOperations()
        await #expect(throws: FileOperationError.self) {
            try await ops.performUndo(.moved(sourceURL: src, destinationURL: missingDest, destinationVersion: nil))
        }
    }

    @Test
    func isSameDirectoryWithSymlink() throws {
        let symlink = tempDir.appendingPathComponent("SourceLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: sourceDir)
        #expect(FileOperations.isSameDirectory(sourceDir, symlink))
        #expect(!FileOperations.isSameDirectory(sourceDir, targetDir))
    }

    private func makeOperations(trash: URL) -> FileOperations {
        FileOperations { url in
            let destination = FileOperations.uniqueDestinationURL(for: url, in: trash)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
    }
}
