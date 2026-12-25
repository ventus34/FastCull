import Darwin
import Foundation

public struct PhotoFileVersion: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let creationSeconds: time_t
    private let creationNanoseconds: Int
    private let modificationSeconds: time_t
    private let modificationNanoseconds: Int
    private let size: off_t

    init?(at url: URL) {
        var metadata = stat()
        let found = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return lstat(path, &metadata) == 0
        }
        guard found, metadata.st_ino != 0, metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return nil }
        self.device = metadata.st_dev
        self.inode = metadata.st_ino
        self.creationSeconds = metadata.st_birthtimespec.tv_sec
        self.creationNanoseconds = metadata.st_birthtimespec.tv_nsec
        self.modificationSeconds = metadata.st_mtimespec.tv_sec
        self.modificationNanoseconds = metadata.st_mtimespec.tv_nsec
        self.size = metadata.st_size
    }
}

public enum UndoAction: Sendable, Equatable {
    case copied(sourceURL: URL, destinationURL: URL, sourceVersion: PhotoFileVersion, destinationVersion: PhotoFileVersion?)
    case moved(sourceURL: URL, destinationURL: URL, destinationVersion: PhotoFileVersion?)
    case trashed(originalURL: URL, trashedURL: URL, destinationVersion: PhotoFileVersion?)

    var sourceURL: URL {
        switch self {
        case .copied(let url, _, _, _), .moved(let url, _, _), .trashed(let url, _, _):
            return url
        }
    }

    var destinationURL: URL {
        switch self {
        case .copied(_, let url, _, _), .moved(_, let url, _), .trashed(_, let url, _):
            return url
        }
    }

    var removedSource: Bool {
        if case .copied = self { return false }
        return true
    }

    var destinationVersion: PhotoFileVersion? {
        switch self {
        case .copied(_, _, _, let version), .moved(_, _, let version), .trashed(_, _, let version):
            return version
        }
    }
}

public enum FileOperationError: LocalizedError, Sendable {
    case targetFolderMissing(URL)
    case undoSourceMissing(URL)
    case sourceChanged(URL)
    case undoDestinationChanged(URL)
    case undoOriginalChanged(URL)
    case destinationAlreadyExists(URL)

    public var errorDescription: String? {
        switch self {
        case .targetFolderMissing(let url):
            return "Target folder not found: \(url.lastPathComponent)"
        case .undoSourceMissing:
            return "Cannot undo: file no longer exists"
        case .sourceChanged(let url):
            return "\(url.lastPathComponent) changed or is no longer available"
        case .undoDestinationChanged(let url):
            return "Cannot undo: \(url.lastPathComponent) has changed"
        case .undoOriginalChanged(let url):
            return "Cannot undo copy: the original \(url.lastPathComponent) has changed or is missing"
        case .destinationAlreadyExists(let url):
            return "Cannot restore: \(url.lastPathComponent) already exists"
        }
    }

    var canRetryUndo: Bool {
        switch self {
        case .undoSourceMissing, .sourceChanged, .undoDestinationChanged, .undoOriginalChanged:
            return false
        case .targetFolderMissing, .destinationAlreadyExists:
            return true
        }
    }
}

public actor FileOperations {
    private let continuation: AsyncStream<@Sendable () async -> Void>.Continuation
    private let trashHandler: @Sendable (URL) throws -> URL?
    private var workerTask: Task<Void, Never>?

    public init(trashHandler: (@Sendable (URL) throws -> URL?)? = nil) {
        self.trashHandler = trashHandler ?? { sourceURL in
            var resultingURL: NSURL?
            try FileManager.default.trashItem(at: sourceURL, resultingItemURL: &resultingURL)
            return resultingURL as URL?
        }
        let (stream, continuation) = AsyncStream<@Sendable () async -> Void>.makeStream()
        self.continuation = continuation
        self.workerTask = Task {
            for await work in stream {
                await work()
            }
        }
    }

    deinit {
        continuation.finish()
        workerTask?.cancel()
    }

    public nonisolated func enqueue(_ work: @escaping @Sendable () async -> Void) {
        continuation.yield(work)
    }

    public func waitUntilIdle() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            enqueue {
                done.resume()
            }
        }
    }

    public static func uniqueDestinationURL(
        for sourceURL: URL,
        in targetDirectory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let filename = sourceURL.lastPathComponent
        let initial = targetDirectory.appendingPathComponent(filename, isDirectory: false)
        if !fileManager.fileExists(atPath: initial.path) {
            return initial
        }

        let ext = sourceURL.pathExtension
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        var suffix = 1

        while true {
            let candidateName: String
            if ext.isEmpty {
                candidateName = "\(stem)_\(suffix)"
            } else {
                candidateName = "\(stem)_\(suffix).\(ext)"
            }
            let candidate = targetDirectory.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    public static func isSameDirectory(_ a: URL, _ b: URL) -> Bool {
        let resolvedA = a.resolvingSymlinksInPath().standardizedFileURL
        let resolvedB = b.resolvingSymlinksInPath().standardizedFileURL
        let resA = try? resolvedA.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let resB = try? resolvedB.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        if let idA = resA, let idB = resB {
            return idA.isEqual(idB)
        }
        return resolvedA.path == resolvedB.path
    }

    static func isSymbolicLink(at url: URL) -> Bool {
        var metadata = stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path, lstat(path, &metadata) == 0 else { return false }
            return metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK)
        }
    }

    public static func directoryExists(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static let maxTransferAttempts = 64

    func copyRecordingUndo(sourceURL: URL, expectedVersion: PhotoFileVersion, to targetDirectory: URL) throws -> UndoAction {
        let destination = try Self.performTransfer(sourceURL: sourceURL, expectedVersion: expectedVersion, in: targetDirectory) { src, dst in
            try FileManager.default.copyItem(at: src, to: dst)
        }
        return .copied(sourceURL: sourceURL, destinationURL: destination, sourceVersion: expectedVersion,
                       destinationVersion: PhotoFileVersion(at: destination))
    }

    func moveRecordingUndo(sourceURL: URL, expectedVersion: PhotoFileVersion, to targetDirectory: URL) throws -> UndoAction {
        let destination = try Self.performTransfer(sourceURL: sourceURL, expectedVersion: expectedVersion, in: targetDirectory) { src, dst in
            try FileManager.default.moveItem(at: src, to: dst)
        }
        return .moved(sourceURL: sourceURL, destinationURL: destination, destinationVersion: PhotoFileVersion(at: destination))
    }

    private static func performTransfer(
        sourceURL: URL,
        expectedVersion: PhotoFileVersion,
        in targetDirectory: URL,
        operation: (URL, URL) throws -> Void
    ) throws -> URL {
        var attempt = 0
        while true {
            let destination = try transferDestination(for: sourceURL, in: targetDirectory)
            try requireVersion(expectedVersion, at: sourceURL)
            do {
                try operation(sourceURL, destination)
                return destination
            } catch {
                attempt += 1
                guard attempt < maxTransferAttempts, isFileExistsError(error) else {
                    throw error
                }
            }
        }
    }

    private static func isFileExistsError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileWriteFileExists.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EEXIST) {
            return true
        }
        return false
    }

    func trashRecordingUndo(sourceURL: URL, expectedVersion: PhotoFileVersion) throws -> UndoAction? {
        try Self.requireVersion(expectedVersion, at: sourceURL)
        guard let destination = try trashHandler(sourceURL) else { return nil }
        return .trashed(originalURL: sourceURL, trashedURL: destination, destinationVersion: PhotoFileVersion(at: destination))
    }

    private static func transferDestination(for source: URL, in folder: URL) throws -> URL {
        guard directoryExists(at: folder) else {
            throw FileOperationError.targetFolderMissing(folder)
        }
        return uniqueDestinationURL(for: source, in: folder)
    }

    private static func requireVersion(_ expected: PhotoFileVersion, at url: URL) throws {
        guard PhotoFileVersion(at: url) == expected else {
            throw FileOperationError.sourceChanged(url)
        }
    }

    public func performUndo(_ action: UndoAction) throws {
        let source = action.sourceURL
        let destination = action.destinationURL
        let fm = FileManager.default
        if case .copied(_, _, let sourceVersion, _) = action {
            guard PhotoFileVersion(at: source) == sourceVersion else {
                throw FileOperationError.undoOriginalChanged(source)
            }
        } else if fm.fileExists(atPath: source.path) {
            throw FileOperationError.destinationAlreadyExists(source)
        }

        guard let expected = action.destinationVersion, PhotoFileVersion(at: destination) == expected else {
            if !fm.fileExists(atPath: destination.path) {
                throw FileOperationError.undoSourceMissing(destination)
            }
            throw FileOperationError.undoDestinationChanged(destination)
        }

        if action.removedSource {
            try fm.moveItem(at: destination, to: source)
        } else {
            _ = try trashHandler(destination)
        }
    }
}
