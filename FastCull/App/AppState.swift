import AppKit
import Foundation
import Observation

public enum SortField: String, CaseIterable, Identifiable, Sendable {
    case name
    case dateModified
    case dateCreated
    case fileSize
    case fileType

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .name: return "Name"
        case .dateModified: return "Modified"
        case .dateCreated: return "Created"
        case .fileSize: return "Size"
        case .fileType: return "Type"
        }
    }
}

public enum SortDirection: String, Sendable {
    case ascending
    case descending

    public var toggled: SortDirection {
        self == .ascending ? .descending : .ascending
    }
}

public struct ToastMessage: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let isError: Bool

    public init(id: UUID = UUID(), text: String, isError: Bool = false) {
        self.id = id
        self.text = text
        self.isError = isError
    }
}

@Observable
@MainActor
public final class AppState {
    public static let maxUndoCount = 50
    public static let slotRange = 1...5

    public private(set) var currentFolderURL: URL?
    public private(set) var images: [URL] = []
    public private(set) var currentIndex: Int = 0
    public private(set) var currentLoadedImage: LoadedImage?
    public private(set) var currentLoadedImageURL: URL?
    public private(set) var currentImageFailed: Bool = false
    public private(set) var currentFileSize: Int64?
    public var isZoomedToActualSize: Bool = false

    public private(set) var targetSlots: [Int: URL] = [:]
    public private(set) var activeSlot: Int = 1
    public private(set) var sortField: SortField = .name
    public private(set) var sortDirection: SortDirection = .ascending
    public private(set) var undoStack: [UndoAction] = []
    public private(set) var toast: ToastMessage?
    public var isDropTargeted: Bool = false
    public var isEditingJumpIndex: Bool = false

    public let imageLoader: ImageLoader
    public let fileOperations: FileOperations

    private let userDefaults: UserDefaults
    private var folderPicker: @MainActor (_ title: String, _ message: String?) -> URL?
    private var keyboardMonitor: KeyboardMonitor?
    private var loadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    private enum DefaultsKey {
        static let targetSlots = "FastCull.targetSlots"
        static let activeSlot = "FastCull.activeSlot"
        static let sortField = "FastCull.sortField"
        static let sortDirection = "FastCull.sortDirection"
    }

    public var currentImageURL: URL? {
        guard images.indices.contains(currentIndex) else { return nil }
        return images[currentIndex]
    }

    public var activeTargetURL: URL? {
        targetSlots[activeSlot]
    }

    public var isEmptyFolder: Bool {
        currentFolderURL != nil && images.isEmpty
    }

    public init(
        imageLoader: ImageLoader = ImageLoader(),
        fileOperations: FileOperations = FileOperations(),
        userDefaults: UserDefaults = .standard,
        folderPicker: (@MainActor (_ title: String, _ message: String?) -> URL?)? = nil
    ) {
        self.imageLoader = imageLoader
        self.fileOperations = fileOperations
        self.userDefaults = userDefaults
        self.folderPicker = folderPicker ?? Self.defaultFolderPicker
        loadPersistedSlots()
        loadPersistedSort()
    }

    private static func defaultFolderPicker(title: String, message: String?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        if let message {
            panel.message = message
        }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        let response = panel.runModal()
        return response == .OK ? panel.url : nil
    }

    // MARK: - Persistence

    private func loadPersistedSlots() {
        let savedActive = userDefaults.integer(forKey: DefaultsKey.activeSlot)
        if Self.slotRange.contains(savedActive) {
            activeSlot = savedActive
        }

        if let rawDict = userDefaults.dictionary(forKey: DefaultsKey.targetSlots) as? [String: String] {
            var loaded: [Int: URL] = [:]
            for (key, path) in rawDict {
                if let slot = Int(key), Self.slotRange.contains(slot), !path.isEmpty {
                    loaded[slot] = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                }
            }
            targetSlots = loaded
        }
    }

    private func persistSlots() {
        userDefaults.set(activeSlot, forKey: DefaultsKey.activeSlot)
        var rawDict: [String: String] = [:]
        for (slot, url) in targetSlots {
            rawDict[String(slot)] = url.path
        }
        userDefaults.set(rawDict, forKey: DefaultsKey.targetSlots)
    }

    private func loadPersistedSort() {
        if let rawField = userDefaults.string(forKey: DefaultsKey.sortField),
           let field = SortField(rawValue: rawField) {
            sortField = field
        }
        if let rawDirection = userDefaults.string(forKey: DefaultsKey.sortDirection),
           let direction = SortDirection(rawValue: rawDirection) {
            sortDirection = direction
        }
    }

    private func persistSort() {
        userDefaults.set(sortField.rawValue, forKey: DefaultsKey.sortField)
        userDefaults.set(sortDirection.rawValue, forKey: DefaultsKey.sortDirection)
    }

    // MARK: - Folder Opening & Drag-and-Drop

    public func openFolderPicker() {
        guard let url = folderPicker("Open Folder", "Choose a folder of photos to cull.") else {
            return
        }
        openFolder(url)
    }

    public func handleDroppedURL(_ url: URL) {
        let standardized = url.standardizedFileURL
        let isDirectory = (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDirectory || standardized.hasDirectoryPath {
            openFolder(standardized)
        } else if ImageFormat.isSupported(standardized) {
            openFolder(standardized.deletingLastPathComponent(), selecting: standardized)
        } else {
            showToast("Unsupported file format", isError: true)
        }
    }

    public func openFolder(_ folderURL: URL, selecting targetImageURL: URL? = nil) {
        let standardizedFolder = folderURL.standardizedFileURL
        let fm = FileManager.default

        let contents: [URL]
        do {
            contents = try fm.contentsOfDirectory(
                at: standardizedFolder,
                includingPropertiesForKeys: [
                    .isDirectoryKey,
                    .isHiddenKey,
                    .fileSizeKey,
                    .contentModificationDateKey,
                    .creationDateKey
                ],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
            )
        } catch {
            showToast("Failed to open folder: \(error.localizedDescription)", isError: true)
            return
        }

        let filtered = contents.filter { url in
            let name = url.lastPathComponent
            if name.hasPrefix(".") {
                return false
            }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                return false
            }
            return ImageFormat.isSupported(url)
        }

        let sorted = sortedURLs(filtered.map { $0.standardizedFileURL })

        undoStack.removeAll()
        loadTask?.cancel()
        loadTask = nil

        isEditingJumpIndex = false
        currentLoadedImage = nil
        currentLoadedImageURL = nil
        currentImageFailed = false
        currentFolderURL = standardizedFolder
        images = sorted

        if let targetImageURL {
            let targetStd = targetImageURL.standardizedFileURL
            if let matchIndex = sorted.firstIndex(where: { $0 == targetStd || $0.path == targetStd.path }) {
                currentIndex = matchIndex
            } else {
                currentIndex = 0
            }
        } else {
            currentIndex = 0
        }

        imageLoader.clearCacheSync()
        loadCurrentImage()
    }

    // MARK: - Image Loading & Preloading

    public func loadCurrentImage() {
        loadTask?.cancel()
        loadTask = nil

        guard let url = currentImageURL else {
            isEditingJumpIndex = false
            isZoomedToActualSize = false
            currentLoadedImage = nil
            currentLoadedImageURL = nil
            currentImageFailed = false
            currentFileSize = nil
            return
        }

        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        currentFileSize = fileSize

        let snapshotURLs = images
        let snapshotIndex = currentIndex
        let loader = imageLoader

        if let cached = loader.cachedImage(for: url) {
            isZoomedToActualSize = false
            currentLoadedImage = cached
            currentLoadedImageURL = url
            currentImageFailed = false
            Task {
                await loader.updatePreloadWindow(urls: snapshotURLs, currentIndex: snapshotIndex)
            }
            return
        }

        currentImageFailed = false

        loadTask = Task { [weak self] in
            async let preloadTask: Void = loader.updatePreloadWindow(urls: snapshotURLs, currentIndex: snapshotIndex)
            do {
                let loaded = try await loader.loadImage(at: url)
                _ = await preloadTask
                guard !Task.isCancelled, let self, self.currentImageURL == url else { return }
                self.isZoomedToActualSize = false
                self.currentLoadedImage = loaded
                self.currentLoadedImageURL = url
                self.currentImageFailed = false
                self.currentFileSize = loaded.fileSize
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.currentImageURL == url else { return }
                self.isZoomedToActualSize = false
                self.currentLoadedImage = nil
                self.currentLoadedImageURL = nil
                self.currentImageFailed = true
            }
        }
    }

    // MARK: - Navigation & Zoom

    public func nextImage() {
        guard !images.isEmpty else { return }
        let next = min(currentIndex + 1, images.count - 1)
        guard next != currentIndex else { return }
        currentIndex = next
        loadCurrentImage()
    }

    public func previousImage() {
        guard !images.isEmpty else { return }
        let prev = max(currentIndex - 1, 0)
        guard prev != currentIndex else { return }
        currentIndex = prev
        loadCurrentImage()
    }

    public func toggleZoom() {
        guard currentLoadedImage != nil else { return }
        isZoomedToActualSize.toggle()
    }

    public func jumpBy(_ delta: Int) {
        guard !images.isEmpty else { return }
        let target = min(max(currentIndex + delta, 0), images.count - 1)
        guard target != currentIndex else { return }
        currentIndex = target
        loadCurrentImage()
    }

    public func jumpToImage(number: Int) {
        guard !images.isEmpty else { return }
        let clamped = min(max(number - 1, 0), images.count - 1)
        guard clamped != currentIndex else { return }
        currentIndex = clamped
        loadCurrentImage()
    }

    public func jumpToFirst() {
        jumpToImage(number: 1)
    }

    public func jumpToLast() {
        jumpToImage(number: images.count)
    }

    public func beginJumpIndexEditing() {
        guard !images.isEmpty else { return }
        isEditingJumpIndex = true
    }

    public func commitJumpIndex(_ rawText: String) {
        isEditingJumpIndex = false
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int(trimmed) else { return }
        jumpToImage(number: number)
    }

    public func cancelJumpIndexEditing() {
        isEditingJumpIndex = false
    }

    public func revealCurrentInFinder() {
        guard let url = currentImageURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Sorting

    public func setSortField(_ field: SortField) {
        guard field != sortField else { return }
        sortField = field
        persistSort()
        resortCurrentImages()
    }

    public func toggleSortDirection() {
        sortDirection = sortDirection.toggled
        persistSort()
        resortCurrentImages()
    }

    public func setSort(field: SortField, direction: SortDirection) {
        guard field != sortField || direction != sortDirection else { return }
        sortField = field
        sortDirection = direction
        persistSort()
        resortCurrentImages()
    }

    private func resortCurrentImages() {
        guard !images.isEmpty else { return }
        let selectedURL = currentImageURL
        images = sortedURLs(images)
        if let selectedURL,
           let newIndex = images.firstIndex(where: { $0 == selectedURL || $0.path == selectedURL.path }) {
            currentIndex = newIndex
        } else {
            currentIndex = 0
        }

        let snapshotURLs = images
        let snapshotIndex = currentIndex
        let loader = imageLoader
        Task {
            await loader.updatePreloadWindow(urls: snapshotURLs, currentIndex: snapshotIndex)
        }
    }

    private struct SortEntry {
        let url: URL
        let name: String
        let dateModified: Date
        let dateCreated: Date
        let fileSize: Int
        let fileType: String
    }

    private func sortedURLs(_ urls: [URL]) -> [URL] {
        let ascending = sortDirection == .ascending
        let field = sortField

        if field == .name {
            return urls.sorted { lhs, rhs in
                let cmp = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
                return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
        }

        let keys: Set<URLResourceKey> = {
            switch field {
            case .name, .fileType: return []
            case .dateModified: return [.contentModificationDateKey]
            case .dateCreated: return [.creationDateKey]
            case .fileSize: return [.fileSizeKey]
            }
        }()

        let entries: [SortEntry] = urls.map { url in
            let values = keys.isEmpty ? nil : (try? url.resourceValues(forKeys: keys))
            return SortEntry(
                url: url,
                name: url.lastPathComponent,
                dateModified: values?.contentModificationDate ?? .distantPast,
                dateCreated: values?.creationDate ?? .distantPast,
                fileSize: values?.fileSize ?? 0,
                fileType: url.pathExtension.lowercased()
            )
        }

        return entries.sorted { lhs, rhs in
            let primary: ComparisonResult
            switch field {
            case .name:
                primary = lhs.name.localizedStandardCompare(rhs.name)
            case .dateModified:
                if lhs.dateModified == rhs.dateModified {
                    primary = .orderedSame
                } else {
                    primary = lhs.dateModified < rhs.dateModified ? .orderedAscending : .orderedDescending
                }
            case .dateCreated:
                if lhs.dateCreated == rhs.dateCreated {
                    primary = .orderedSame
                } else {
                    primary = lhs.dateCreated < rhs.dateCreated ? .orderedAscending : .orderedDescending
                }
            case .fileSize:
                if lhs.fileSize == rhs.fileSize {
                    primary = .orderedSame
                } else {
                    primary = lhs.fileSize < rhs.fileSize ? .orderedAscending : .orderedDescending
                }
            case .fileType:
                primary = lhs.fileType.localizedStandardCompare(rhs.fileType)
            }

            if primary != .orderedSame {
                return ascending ? (primary == .orderedAscending) : (primary == .orderedDescending)
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.map(\.url)
    }

    // MARK: - Target Slots

    public func selectSlot(_ slot: Int) {
        guard Self.slotRange.contains(slot) else { return }
        activeSlot = slot
        persistSlots()
        if targetSlots[slot] == nil {
            setTargetFolder(for: slot)
        } else if let url = targetSlots[slot] {
            showToast("Slot \(slot): \(url.lastPathComponent)/")
        }
    }

    @discardableResult
    public func setTargetFolder(for slot: Int? = nil) -> URL? {
        let targetSlot = slot ?? activeSlot
        guard Self.slotRange.contains(targetSlot) else { return nil }
        guard let picked = folderPicker(
            "Select Target Folder (Slot \(targetSlot))",
            "Choose a destination folder for Slot \(targetSlot)."
        ) else {
            return nil
        }

        let standardized = picked.standardizedFileURL
        targetSlots[targetSlot] = standardized
        persistSlots()
        showToast("Target [\(targetSlot)]: \(standardized.lastPathComponent)/")
        return standardized
    }

    public func clearSlot(_ slot: Int) {
        guard Self.slotRange.contains(slot) else { return }
        guard targetSlots.removeValue(forKey: slot) != nil else { return }
        persistSlots()
        showToast("Slot \(slot) cleared")
    }

    // MARK: - Copy, Move, Trash, Undo

    public func copyCurrentImage() {
        guard let sourceURL = currentImageURL else { return }
        guard let targetURL = resolveTargetFolderForOperation() else { return }

        let sourceDir = sourceURL.deletingLastPathComponent()
        if FileOperations.isSameDirectory(sourceDir, targetURL) {
            showToast("Target folder is the same as source", isError: true)
            return
        }

        guard FileOperations.directoryExists(at: targetURL) else {
            showToast("Target folder not found: \(targetURL.lastPathComponent)", isError: true)
            return
        }

        let originalIndex = currentIndex
        if currentIndex + 1 < images.count {
            currentIndex += 1
            loadCurrentImage()
        }
        showToast("Copied → \(targetURL.lastPathComponent)/")

        let ops = fileOperations
        ops.enqueue { [weak self] in
            do {
                let destURL = try await ops.copy(sourceURL: sourceURL, to: targetURL)
                guard let self else { return }
                await MainActor.run {
                    self.pushUndo(.copied(destinationURL: destURL, originalIndex: originalIndex))
                }
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.showToast("Copy failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    public func moveCurrentImage() {
        guard let sourceURL = currentImageURL else { return }
        guard let targetURL = resolveTargetFolderForOperation() else { return }

        let sourceDir = sourceURL.deletingLastPathComponent()
        if FileOperations.isSameDirectory(sourceDir, targetURL) {
            showToast("Target folder is the same as source", isError: true)
            return
        }

        guard FileOperations.directoryExists(at: targetURL) else {
            showToast("Target folder not found: \(targetURL.lastPathComponent)", isError: true)
            return
        }

        let originalIndex = currentIndex
        images.remove(at: originalIndex)
        currentIndex = images.isEmpty ? 0 : min(originalIndex, images.count - 1)
        loadCurrentImage()
        showToast("Moved → \(targetURL.lastPathComponent)/")

        let ops = fileOperations
        let loader = imageLoader
        ops.enqueue { [weak self] in
            do {
                let destURL = try await ops.move(sourceURL: sourceURL, to: targetURL)
                await loader.evict(url: sourceURL)
                guard let self else { return }
                await MainActor.run {
                    self.pushUndo(.moved(sourceURL: sourceURL, destinationURL: destURL, originalIndex: originalIndex))
                }
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.restoreFailedRemoval(url: sourceURL, at: originalIndex)
                    self.showToast("Move failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    public func trashCurrentImage() {
        guard let sourceURL = currentImageURL else { return }

        let originalIndex = currentIndex
        images.remove(at: originalIndex)
        currentIndex = images.isEmpty ? 0 : min(originalIndex, images.count - 1)
        loadCurrentImage()
        showToast("Moved to Trash")

        let ops = fileOperations
        let loader = imageLoader
        ops.enqueue { [weak self] in
            do {
                let trashedURL = try await ops.trash(sourceURL: sourceURL)
                await loader.evict(url: sourceURL)
                guard let self else { return }
                await MainActor.run {
                    if let trashedURL {
                        self.pushUndo(.trashed(originalURL: sourceURL, trashedURL: trashedURL, originalIndex: originalIndex))
                    }
                }
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.restoreFailedRemoval(url: sourceURL, at: originalIndex)
                    self.showToast("Trash failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    public func undo() {
        let ops = fileOperations
        ops.enqueue { [weak self] in
            guard let self else { return }
            let action: UndoAction? = await MainActor.run {
                self.undoStack.popLast()
            }
            guard let action else { return }

            do {
                try await ops.performUndo(action)
                await MainActor.run {
                    self.applyUndoUI(action)
                    self.showToast("Undone")
                }
            } catch {
                await MainActor.run {
                    let message = (error as? FileOperationError)?.localizedDescription
                        ?? "Cannot undo: file no longer exists"
                    self.showToast(message, isError: true)
                }
            }
        }
    }

    // MARK: - Keyboard Monitor

    public func startKeyboardMonitoring() {
        guard keyboardMonitor == nil else { return }
        let monitor = KeyboardMonitor(
            actions: KeyboardMonitor.Actions(
                next: { [weak self] in self?.nextImage() },
                previous: { [weak self] in self?.previousImage() },
                pageUp: { [weak self] in self?.jumpBy(-100) },
                pageDown: { [weak self] in self?.jumpBy(100) },
                first: { [weak self] in self?.jumpToFirst() },
                last: { [weak self] in self?.jumpToLast() },
                copy: { [weak self] in self?.copyCurrentImage() },
                move: { [weak self] in self?.moveCurrentImage() },
                trash: { [weak self] in self?.trashCurrentImage() },
                setTarget: { [weak self] in self?.setTargetFolder() },
                selectSlot: { [weak self] slot in self?.selectSlot(slot) },
                undo: { [weak self] in self?.undo() },
                toggleZoom: { [weak self] in self?.toggleZoom() },
                openFolder: { [weak self] in self?.openFolderPicker() },
                shouldIgnoreEvents: { [weak self] in self?.isEditingJumpIndex == true }
            )
        )
        monitor.start()
        keyboardMonitor = monitor
    }

    public func stopKeyboardMonitoring() {
        keyboardMonitor?.stop()
        keyboardMonitor = nil
    }

    // MARK: - Private Helpers

    private func resolveTargetFolderForOperation() -> URL? {
        if let active = activeTargetURL {
            return active
        }
        return setTargetFolder(for: activeSlot)
    }

    private func pushUndo(_ action: UndoAction) {
        undoStack.append(action)
        if undoStack.count > Self.maxUndoCount {
            undoStack.removeFirst(undoStack.count - Self.maxUndoCount)
        }
    }

    private func restoreFailedRemoval(url: URL, at index: Int) {
        let insertIndex = min(index, images.count)
        if !images.contains(url) {
            images.insert(url, at: insertIndex)
        }
        currentIndex = insertIndex
        loadCurrentImage()
    }

    private func applyUndoUI(_ action: UndoAction) {
        switch action {
        case .copied(_, let originalIndex):
            if images.indices.contains(originalIndex) {
                currentIndex = originalIndex
                loadCurrentImage()
            }
        case .moved(let sourceURL, _, let originalIndex),
             .trashed(let sourceURL, _, let originalIndex):
            let insertIndex = min(originalIndex, images.count)
            images.insert(sourceURL, at: insertIndex)
            currentIndex = insertIndex
            loadCurrentImage()
        }
    }

    public func showToast(_ text: String, isError: Bool = false) {
        toastTask?.cancel()
        toast = ToastMessage(text: text, isError: isError)
        let duration: UInt64 = isError ? 2_000_000_000 : 1_200_000_000
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
