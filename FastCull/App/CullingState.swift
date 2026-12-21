import Foundation
import Observation

@Observable
@MainActor
final class CullingState {
    static let maxUndoCount = 50

    private(set) var undoStack: [UndoAction] = []

    private let review: ReviewState
    private let targets: TargetSlotsState
    private let queue: FileOperationQueue
    private let toasts: ToastState

    private struct CullableImage: Equatable, Sendable {
        let url: URL
        let version: PhotoFileVersion
    }

    private var cullableImage: CullableImage? {
        guard !queue.isTerminating, !review.currentImageIsSymbolicLink, let url = review.currentImageURL,
              let version = review.currentFileVersion else { return nil }
        return CullableImage(url: url, version: version)
    }

    var canCullCurrentImage: Bool { cullableImage != nil }
    var canUndo: Bool { !queue.isTerminating && !undoStack.isEmpty }

    init(review: ReviewState, targets: TargetSlotsState, queue: FileOperationQueue, toasts: ToastState) {
        self.review = review
        self.targets = targets
        self.queue = queue
        self.toasts = toasts
    }

    func resetUndoHistory() {
        undoStack.removeAll()
    }

    private enum CullingOperation: Sendable {
        case copy(to: URL)
        case move(to: URL)
        case trash

        var removesSource: Bool {
            if case .copy = self { return false }
            return true
        }

        var targetFolder: URL? {
            switch self {
            case .copy(let folder), .move(let folder): return folder
            case .trash: return nil
            }
        }

        var name: String {
            switch self {
            case .copy: return "Copy"
            case .move: return "Move"
            case .trash: return "Trash"
            }
        }

        var successMessage: String {
            switch self {
            case .copy(let folder): return "Copied → \(folder.lastPathComponent)/"
            case .move(let folder): return "Moved → \(folder.lastPathComponent)/"
            case .trash: return "Moved to Trash"
            }
        }

        func perform(on image: CullableImage, using operations: FileOperations) async throws -> UndoAction? {
            switch self {
            case .copy(let folder):
                return try await operations.copyRecordingUndo(sourceURL: image.url, expectedVersion: image.version, to: folder)
            case .move(let folder):
                return try await operations.moveRecordingUndo(sourceURL: image.url, expectedVersion: image.version, to: folder)
            case .trash:
                return try await operations.trashRecordingUndo(sourceURL: image.url, expectedVersion: image.version)
            }
        }
    }

    private func imageForCulling() -> CullableImage? {
        if !queue.isTerminating, review.currentImageIsSymbolicLink {
            toasts.show("Copy, Move and Trash are unavailable for symbolic links.", isError: true)
            return nil
        }
        return cullableImage
    }

    func copyCurrentImage() {
        guard let image = imageForCulling(),
              let targetURL = validatedTargetFolder(for: image) else { return }
        enqueue(.copy(to: targetURL), for: image)
    }

    func moveCurrentImage() {
        guard let image = imageForCulling(),
              let targetURL = validatedTargetFolder(for: image) else { return }
        enqueue(.move(to: targetURL), for: image)
    }

    func trashCurrentImage() {
        guard let image = imageForCulling() else { return }
        enqueue(.trash, for: image)
    }

    private func validatedTargetFolder(for image: CullableImage) -> URL? {
        let sessionID = review.folderSessionID
        let targetURL = targets.activeFolderURL ?? targets.setTargetFolder()
        // The folder picker runs a modal event loop, so the selection or quit state may have changed.
        guard let targetURL, review.folderSessionID == sessionID, cullableImage == image else { return nil }

        let sourceDir = image.url.deletingLastPathComponent()
        if FileOperations.isSameDirectory(sourceDir, targetURL) {
            toasts.show("Target folder is the same as source", isError: true)
            return nil
        }

        guard FileOperations.directoryExists(at: targetURL) else {
            targets.refreshPhotoCount()
            toasts.show("Target folder not found: \(targetURL.lastPathComponent)", isError: true)
            return nil
        }

        return targetURL
    }

    private func enqueue(_ operation: CullingOperation, for image: CullableImage) {
        let sourceURL = image.url
        let sessionID = review.folderSessionID
        if operation.removesSource {
            review.updateImageList(removing: sourceURL)
        } else {
            review.nextImage()
        }

        let ops = queue.operations
        let loader = review.imageLoader
        ops.enqueue { [weak self] in
            do {
                let action = try await operation.perform(on: image, using: ops)
                if operation.removesSource {
                    await loader.evict(url: sourceURL)
                }
                guard let self else { return }
                await FileOperationQueue.onMainRunLoop {
                    self.targets.refreshPhotoCount(
                        affectedFolders: operation.removesSource ? sourceURL.deletingLastPathComponent() : nil,
                        action?.destinationURL.deletingLastPathComponent()
                    )
                    guard self.review.folderSessionID == sessionID else {
                        self.review.reconcileExternalCompletion(
                            removing: operation.removesSource ? sourceURL : nil,
                            adding: action?.destinationURL
                        )
                        return
                    }
                    if let action, action.destinationVersion != nil { self.pushUndo(action) }
                    self.toasts.show(operation.successMessage)
                }
            } catch {
                let sourceChanged: Bool
                if case .sourceChanged = error as? FileOperationError {
                    sourceChanged = true
                    await loader.evict(url: sourceURL)
                } else {
                    sourceChanged = false
                }
                guard let self else { return }
                await FileOperationQueue.onMainRunLoop {
                    self.targets.refreshPhotoCount(
                        affectedFolders: operation.removesSource ? sourceURL.deletingLastPathComponent() : nil,
                        operation.targetFolder
                    )
                    if self.review.folderSessionID == sessionID {
                        let sourceExists = PhotoFileVersion(at: sourceURL) != nil
                        let removedURL = sourceChanged && !sourceExists ? sourceURL : nil
                        let restoredURL = operation.removesSource && sourceExists ? sourceURL : nil
                        self.review.updateImageList(removing: removedURL, adding: restoredURL, selecting: sourceURL)
                        if sourceChanged && self.review.currentImageURL == sourceURL {
                            self.review.reloadCurrentPreview()
                        }
                    }
                    self.toasts.show("\(operation.name) failed for \(sourceURL.lastPathComponent): \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func undo() {
        guard !queue.isTerminating else { return }
        let sessionID = review.folderSessionID
        let ops = queue.operations
        ops.enqueue { [weak self] in
            guard let self else { return }
            let action: UndoAction? = await FileOperationQueue.onMainRunLoop {
                guard self.review.folderSessionID == sessionID else { return nil }
                return self.undoStack.last
            }
            guard let action else { return }

            do {
                try await ops.performUndo(action)
                await FileOperationQueue.onMainRunLoop {
                    let restoredURL = action.removedSource ? action.sourceURL : nil
                    self.targets.refreshPhotoCount(
                        affectedFolders: action.destinationURL.deletingLastPathComponent(),
                        restoredURL?.deletingLastPathComponent()
                    )
                    guard self.review.folderSessionID == sessionID else {
                        self.review.reconcileExternalCompletion(removing: action.destinationURL, adding: restoredURL)
                        return
                    }
                    self.undoStack.removeLast()
                    self.review.updateImageList(adding: restoredURL, selecting: action.sourceURL)
                    self.toasts.show("Undone")
                }
            } catch {
                await FileOperationQueue.onMainRunLoop {
                    self.targets.refreshPhotoCount(
                        affectedFolders: action.destinationURL.deletingLastPathComponent(),
                        action.removedSource ? action.sourceURL.deletingLastPathComponent() : nil
                    )
                    if self.review.folderSessionID == sessionID,
                       (error as? FileOperationError)?.canRetryUndo == false {
                        self.undoStack.removeLast()
                    }
                    self.toasts.show(error.localizedDescription, isError: true)
                }
            }
        }
    }

    private func pushUndo(_ action: UndoAction) {
        undoStack.append(action)
        if undoStack.count > Self.maxUndoCount {
            undoStack.removeFirst(undoStack.count - Self.maxUndoCount)
        }
    }
}
