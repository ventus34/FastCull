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

        let ops = FileOperations()
        let action = try await ops.copyRecordingUndo(sourceURL: src, to: targetDir)
        let dest = action.destinationURL

        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: dest.path))

        try await ops.performUndo(action)
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    @Test(arguments: [false, true])
    func undoCopyPreservesEditedOrReplacedFile(replace: Bool) async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("original image".utf8).write(to: src)

        let ops = FileOperations()
        let action = try await ops.copyRecordingUndo(sourceURL: src, to: targetDir)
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

    @Test
    func moveAndUndoMove() async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("image-data".utf8).write(to: src)

        let ops = FileOperations()
        let dest = try await ops.move(sourceURL: src, to: targetDir)

        #expect(!FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: dest.path))

        try await ops.performUndo(.moved(sourceURL: src, destinationURL: dest))
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: dest.path))
    }

    @Test
    func trashAndUndoTrash() async throws {
        let mockTrashDir = tempDir.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: mockTrashDir, withIntermediateDirectories: true)

        let src = sourceDir.appendingPathComponent("trashme-\(UUID().uuidString).jpg")
        try Data("trash-data".utf8).write(to: src)

        let ops = FileOperations { url in
            let dest = FileOperations.uniqueDestinationURL(for: url, in: mockTrashDir)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let trashedURL = try await ops.trash(sourceURL: src)
        let resolvedTrashed = try #require(trashedURL)

        #expect(!FileManager.default.fileExists(atPath: src.path))
        #expect(FileManager.default.fileExists(atPath: resolvedTrashed.path))

        try await ops.performUndo(.trashed(originalURL: src, trashedURL: resolvedTrashed))
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: resolvedTrashed.path))
    }

    @Test
    func missingTargetDirectoryThrows() async throws {
        let src = sourceDir.appendingPathComponent("photo.jpg")
        try Data("data".utf8).write(to: src)
        let missing = tempDir.appendingPathComponent("DoesNotExist", isDirectory: true)

        let ops = FileOperations()
        await #expect(throws: FileOperationError.self) {
            _ = try await ops.move(sourceURL: src, to: missing)
        }
        #expect(FileManager.default.fileExists(atPath: src.path))
    }

    @Test
    func undoThrowsWhenExternalFileMissing() async throws {
        let missingDest = targetDir.appendingPathComponent("gone.jpg")
        let src = sourceDir.appendingPathComponent("gone.jpg")

        let ops = FileOperations()
        await #expect(throws: FileOperationError.self) {
            try await ops.performUndo(.moved(sourceURL: src, destinationURL: missingDest))
        }
    }

    @Test
    func isSameDirectoryWithSymlink() throws {
        let symlink = tempDir.appendingPathComponent("SourceLink", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: sourceDir)
        #expect(FileOperations.isSameDirectory(sourceDir, symlink))
        #expect(!FileOperations.isSameDirectory(sourceDir, targetDir))
    }
}
