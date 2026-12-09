import Darwin
import Foundation

public struct CopiedFileVersion: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let creationSeconds: time_t
    private let creationNanoseconds: Int
    private let modificationSeconds: time_t
    private let modificationNanoseconds: Int
    private let size: off_t

    fileprivate init?(at url: URL) {
        var metadata = stat()
        let found = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return lstat(path, &metadata) == 0
        }
        guard found, metadata.st_ino != 0 else { return nil }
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
    case copied(sourceURL: URL, destinationURL: URL, version: CopiedFileVersion?)
    case moved(sourceURL: URL, destinationURL: URL)
    case trashed(originalURL: URL, trashedURL: URL)

    var sourceURL: URL {
        switch self {
        case .copied(let url, _, _), .moved(let url, _), .trashed(let url, _):
            return url
        }
    }

    var destinationURL: URL {
        switch self {
        case .copied(_, let url, _), .moved(_, let url), .trashed(_, let url):
            return url
        }
    }

    var removedSource: Bool {
        if case .copied = self { return false }
        return true
    }

    var canUndo: Bool {
        if case .copied(_, _, let version) = self { return version != nil }
        return true
    }
}

public enum FileOperationError: LocalizedError, Sendable {
    case targetFolderMissing(URL)
    case undoSourceMissing(URL)
    case undoCopyChanged(URL)
    case destinationAlreadyExists(URL)

    public var errorDescription: String? {
        switch self {
        case .targetFolderMissing(let url):
            return "Target folder not found: \(url.lastPathComponent)"
        case .undoSourceMissing:
            return "Cannot undo: file no longer exists"
        case .undoCopyChanged(let url):
            return "Cannot undo: \(url.lastPathComponent) has changed"
        case .destinationAlreadyExists(let url):
            return "Cannot restore: \(url.lastPathComponent) already exists"
        }
    }

    var canRetryUndo: Bool {
        switch self {
        case .undoSourceMissing, .undoCopyChanged:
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

    public static func directoryExists(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public func copy(sourceURL: URL, to targetDirectory: URL) throws -> URL {
        guard Self.directoryExists(at: targetDirectory) else {
            throw FileOperationError.targetFolderMissing(targetDirectory)
        }
        let fm = FileManager.default
        let destinationURL = Self.uniqueDestinationURL(for: sourceURL, in: targetDirectory, fileManager: fm)
        try fm.copyItem(at: sourceURL, to: destinationURL)
        return destinationURL
    }

    func copyRecordingUndo(sourceURL: URL, to targetDirectory: URL) throws -> UndoAction {
        let destinationURL = try copy(sourceURL: sourceURL, to: targetDirectory)
        return .copied(sourceURL: sourceURL, destinationURL: destinationURL, version: CopiedFileVersion(at: destinationURL))
    }

    public func move(sourceURL: URL, to targetDirectory: URL) throws -> URL {
        guard Self.directoryExists(at: targetDirectory) else {
            throw FileOperationError.targetFolderMissing(targetDirectory)
        }
        let fm = FileManager.default
        let destinationURL = Self.uniqueDestinationURL(for: sourceURL, in: targetDirectory, fileManager: fm)
        try fm.moveItem(at: sourceURL, to: destinationURL)
        return destinationURL
    }

    public func trash(sourceURL: URL) throws -> URL? {
        try trashHandler(sourceURL)
    }

    public func performUndo(_ action: UndoAction) throws {
        let fm = FileManager.default
        switch action {
        case .copied(_, let destinationURL, let version):
            guard let currentVersion = CopiedFileVersion(at: destinationURL) else {
                throw FileOperationError.undoSourceMissing(destinationURL)
            }
            guard currentVersion == version else {
                throw FileOperationError.undoCopyChanged(destinationURL)
            }
            try fm.removeItem(at: destinationURL)

        case .moved(let sourceURL, let destinationURL):
            guard fm.fileExists(atPath: destinationURL.path) else {
                throw FileOperationError.undoSourceMissing(destinationURL)
            }
            guard !fm.fileExists(atPath: sourceURL.path) else {
                throw FileOperationError.destinationAlreadyExists(sourceURL)
            }
            try fm.moveItem(at: destinationURL, to: sourceURL)

        case .trashed(let originalURL, let trashedURL):
            guard fm.fileExists(atPath: trashedURL.path) else {
                throw FileOperationError.undoSourceMissing(trashedURL)
            }
            guard !fm.fileExists(atPath: originalURL.path) else {
                throw FileOperationError.destinationAlreadyExists(originalURL)
            }
            try fm.moveItem(at: trashedURL, to: originalURL)
        }
    }
}
