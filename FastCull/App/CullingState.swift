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

    private var cullableImageURL: URL? {
        guard !queue.isTerminating, let url = review.currentImageURL,
              review.currentLoadedImageURL == url || review.currentImageFailed else { return nil }
        return url
    }

    var canCullCurrentImage: Bool { cullableImageURL != nil }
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

        func perform(on sourceURL: URL, using operations: FileOperations) async throws -> UndoAction? {
            switch self {
            case .copy(let folder):
                return try await operations.copyRecordingUndo(sourceURL: sourceURL, to: folder)
            case .move(let folder):
                let destination = try await operations.move(sourceURL: sourceURL, to: folder)
                return .moved(sourceURL: sourceURL, destinationURL: destination)
            case .trash:
                guard let destination = try await operations.trash(sourceURL: sourceURL) else { return nil }
                return .trashed(originalURL: sourceURL, trashedURL: destination)
            }
        }
    }

    func copyCurrentImage() {
        guard let sourceURL = cullableImageURL,
              let targetURL = validatedTargetFolder(for: sourceURL) else { return }
        enqueue(.copy(to: targetURL), for: sourceURL)
    }

    func moveCurrentImage() {
        guard let sourceURL = cullableImageURL,
              let targetURL = validatedTargetFolder(for: sourceURL) else { return }
        enqueue(.move(to: targetURL), for: sourceURL)
    }

    func trashCurrentImage() {
        guard let sourceURL = cullableImageURL else { return }
        enqueue(.trash, for: sourceURL)
    }

    private func validatedTargetFolder(for sourceURL: URL) -> URL? {
        let sessionID = review.folderSessionID
        let targetURL = targets.activeFolderURL ?? targets.setTargetFolder()
        // The folder picker runs a modal event loop, so the selection or quit state may have changed.
        guard let targetURL, review.folderSessionID == sessionID, cullableImageURL == sourceURL else { return nil }

        let sourceDir = sourceURL.deletingLastPathComponent()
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

    private func enqueue(_ operation: CullingOperation, for sourceURL: URL) {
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
                let action = try await operation.perform(on: sourceURL, using: ops)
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
                    if let action, action.canUndo { self.pushUndo(action) }
                    self.toasts.show(operation.successMessage)
                }
            } catch {
                guard let self else { return }
                await FileOperationQueue.onMainRunLoop {
                    self.targets.refreshPhotoCount(
                        affectedFolders: operation.removesSource ? sourceURL.deletingLastPathComponent() : nil,
                        operation.targetFolder
                    )
                    if self.review.folderSessionID == sessionID {
                        let sourceExists = FileManager.default.fileExists(atPath: sourceURL.path)
                        let restoredURL = operation.removesSource && sourceExists ? sourceURL : nil
                        self.review.updateImageList(adding: restoredURL, selecting: sourceURL)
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
