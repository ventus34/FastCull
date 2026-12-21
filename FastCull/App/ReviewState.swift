import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class ReviewState {
    private(set) var currentFolderURL: URL?
    private(set) var images: [URL] = []
    private(set) var currentIndex = 0
    private(set) var currentImageIsSymbolicLink = false
    private var previewState: PreviewState = .empty
    private(set) var isZoomedToActualSize = false
    private(set) var isEditingJumpIndex = false
    var isDropTargeted = false
    private(set) var sort = PhotoSort()
    private(set) var folderSessionID = UUID()

    let imageLoader: ImageLoader
    private let userDefaults: UserDefaults
    private let folderPicker: FolderPicker
    private let toasts: ToastState
    private var reviewPosition: ReviewPosition?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored var onFolderSessionChanged: (() -> Void)?

    private enum DefaultsKey {
        static let sortField = "FastCull.sortField"
        static let sortDirection = "FastCull.sortDirection"
        static let reviewPosition = "FastCull.reviewPosition"
    }

    private struct ReviewPosition: Codable, Equatable {
        let folderURL: URL
        let imageName: String
        let index: Int
    }

    private struct DisplayedPreview {
        let url: URL
        let image: LoadedImage
    }

    private enum PreviewState {
        case empty
        case loading(previous: DisplayedPreview?, fileSize: Int64)
        case loaded(DisplayedPreview)
        case failed(fileSize: Int64, version: PhotoFileVersion?)

        var displayed: DisplayedPreview? {
            switch self {
            case .loading(let previous, _): return previous
            case .loaded(let preview): return preview
            case .empty, .failed: return nil
            }
        }
    }

    var currentImageURL: URL? {
        guard images.indices.contains(currentIndex) else { return nil }
        return images[currentIndex]
    }

    var currentLoadedImage: LoadedImage? { previewState.displayed?.image }
    var currentLoadedImageURL: URL? { previewState.displayed?.url }

    var currentPreview: LoadedImage? {
        guard let displayed = previewState.displayed, displayed.url == currentImageURL else { return nil }
        return displayed.image
    }

    var currentImageFailed: Bool {
        if case .failed = previewState { return true }
        return false
    }

    var currentFileVersion: PhotoFileVersion? {
        if case .failed(_, let version) = previewState { return version }
        return currentPreview?.fileVersion
    }

    var currentFileSize: Int64? {
        switch previewState {
        case .empty: return nil
        case .loading(_, let size), .failed(let size, _): return size
        case .loaded(let preview): return preview.image.fileSize
        }
    }

    var resumeFolderURL: URL? { reviewPosition?.folderURL }

    var isEmptyFolder: Bool {
        currentFolderURL != nil && images.isEmpty
    }

    init(imageLoader: ImageLoader, userDefaults: UserDefaults, folderPicker: @escaping FolderPicker, toasts: ToastState) {
        self.imageLoader = imageLoader
        self.userDefaults = userDefaults
        self.folderPicker = folderPicker
        self.toasts = toasts
        loadPersistedSort()
        if let data = userDefaults.data(forKey: DefaultsKey.reviewPosition),
           let position = try? JSONDecoder().decode(ReviewPosition.self, from: data), position.folderURL.isFileURL {
            reviewPosition = position
        }
    }

    // MARK: - Persistence

    private func loadPersistedSort() {
        if let rawField = userDefaults.string(forKey: DefaultsKey.sortField),
           let field = SortField(rawValue: rawField) {
            sort.field = field
        }
        if let rawDirection = userDefaults.string(forKey: DefaultsKey.sortDirection),
           let direction = SortDirection(rawValue: rawDirection) {
            sort.direction = direction
        }
    }

    private func persistSort() {
        userDefaults.set(sort.field.rawValue, forKey: DefaultsKey.sortField)
        userDefaults.set(sort.direction.rawValue, forKey: DefaultsKey.sortDirection)
    }

    private func persistReviewPosition() {
        guard let folderURL = currentFolderURL else { return }
        guard let imageURL = currentImageURL else {
            if reviewPosition?.folderURL == folderURL {
                reviewPosition = nil
                userDefaults.removeObject(forKey: DefaultsKey.reviewPosition)
            }
            return
        }

        let position = ReviewPosition(folderURL: folderURL, imageName: imageURL.lastPathComponent, index: currentIndex)
        guard reviewPosition != position, let data = try? JSONEncoder().encode(position) else { return }
        reviewPosition = position
        userDefaults.set(data, forKey: DefaultsKey.reviewPosition)
    }

    // MARK: - Folder Opening & Drag-and-Drop

    func openFolderPicker() {
        guard let url = folderPicker("Open Folder", "Choose a folder of photos to cull.") else {
            return
        }
        openFolder(url)
    }

    func handleDroppedURL(_ url: URL) {
        let standardized = url.standardizedFileURL
        let isDirectory = (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDirectory || standardized.hasDirectoryPath {
            openFolder(standardized)
        } else if ImageFormat.isSupported(standardized) {
            openFolder(standardized.deletingLastPathComponent(), selecting: standardized)
        } else {
            toasts.show("Unsupported file format", isError: true)
        }
    }

    func openFolder(_ folderURL: URL, selecting targetImageURL: URL? = nil) {
        openFolder(folderURL, selecting: targetImageURL, fallbackIndex: 0)
    }

    func resumeLastReview() {
        guard currentFolderURL == nil, let position = reviewPosition else { return }
        openFolder(
            position.folderURL,
            selecting: position.folderURL.appendingPathComponent(position.imageName),
            fallbackIndex: position.index
        )
    }

    private func openFolder(_ folderURL: URL, selecting targetImageURL: URL?, fallbackIndex: Int) {
        let standardizedFolder = folderURL.standardizedFileURL

        let contents: [URL]
        do {
            contents = try ImageFormat.files(
                in: standardizedFolder,
                includingProperties: [
                    .fileSizeKey,
                    .contentModificationDateKey,
                    .creationDateKey
                ]
            )
        } catch {
            toasts.show("Failed to open folder: \(error.localizedDescription)", isError: true)
            return
        }

        let sorted = sort.sorted(contents.map { $0.standardizedFileURL })

        folderSessionID = UUID()
        onFolderSessionChanged?()
        isEditingJumpIndex = false
        previewState = .empty
        currentFolderURL = standardizedFolder
        images = sorted

        if let target = targetImageURL?.standardizedFileURL,
           let matchIndex = sorted.firstIndex(where: { $0 == target || $0.path == target.path }) {
            currentIndex = matchIndex
        } else {
            currentIndex = clampedIndex(fallbackIndex)
        }

        imageLoader.clearCacheSync()
        loadCurrentImage()
    }

    // MARK: - Image Loading & Preloading

    func loadCurrentImage() {
        persistReviewPosition()
        loadTask?.cancel()
        loadTask = nil
        guard let url = currentImageURL else {
            currentImageIsSymbolicLink = false
            isEditingJumpIndex = false
            isZoomedToActualSize = false
            previewState = .empty
            return
        }

        currentImageIsSymbolicLink = FileOperations.isSymbolicLink(at: url)
        let snapshotURLs = images
        let snapshotIndex = currentIndex
        let loader = imageLoader

        if let cached = loader.cachedImage(for: url) {
            showPreview(cached, at: url)
            Task {
                await loader.updatePreloadWindow(urls: snapshotURLs, currentIndex: snapshotIndex)
            }
            return
        }

        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        previewState = .loading(previous: previewState.displayed, fileSize: fileSize)
        let versionBeforeLoad = PhotoFileVersion(at: url)

        loadTask = Task { [weak self] in
            async let preloadTask: Void = loader.updatePreloadWindow(urls: snapshotURLs, currentIndex: snapshotIndex)
            do {
                let loaded = try await loader.loadImage(at: url)
                _ = await preloadTask
                guard !Task.isCancelled, let self, self.currentImageURL == url else { return }
                self.showPreview(loaded, at: url)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.currentImageURL == url else { return }
                let version = versionBeforeLoad == PhotoFileVersion(at: url) ? versionBeforeLoad : nil
                self.isZoomedToActualSize = false
                self.previewState = .failed(fileSize: fileSize, version: version)
            }
        }
    }

    private func showPreview(_ image: LoadedImage, at url: URL) {
        isZoomedToActualSize = false
        previewState = .loaded(DisplayedPreview(url: url, image: image))
    }

    // MARK: - Navigation & Zoom

    func nextImage() {
        jumpBy(1)
    }

    func previousImage() {
        jumpBy(-1)
    }

    func toggleZoom() {
        guard currentLoadedImage != nil else { return }
        isZoomedToActualSize.toggle()
    }

    func jumpBy(_ delta: Int) {
        let remaining = images.count - currentIndex
        selectImage(at: currentIndex + min(delta, remaining))
    }

    func jumpToImage(number: Int) {
        selectImage(at: max(1, number) - 1)
    }

    private func selectImage(at index: Int) {
        let target = clampedIndex(index)
        guard target != currentIndex else { return }
        currentIndex = target
        loadCurrentImage()
    }

    private func clampedIndex(_ index: Int) -> Int {
        min(max(index, 0), max(0, images.count - 1))
    }

    func jumpToFirst() {
        jumpToImage(number: 1)
    }

    func jumpToLast() {
        jumpToImage(number: images.count)
    }

    func beginJumpIndexEditing() {
        guard !images.isEmpty else { return }
        isEditingJumpIndex = true
    }

    func commitJumpIndex(_ rawText: String) {
        isEditingJumpIndex = false
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int(trimmed) else { return }
        jumpToImage(number: number)
    }

    func cancelJumpIndexEditing() {
        isEditingJumpIndex = false
    }

    func revealCurrentInFinder() {
        guard let url = currentImageURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Sorting

    func setSortField(_ field: SortField) {
        setSort(field: field, direction: sort.direction)
    }

    func toggleSortDirection() {
        setSort(field: sort.field, direction: sort.direction.toggled)
    }

    func setSort(field: SortField, direction: SortDirection) {
        let updatedSort = PhotoSort(field: field, direction: direction)
        guard updatedSort != sort else { return }
        sort = updatedSort
        persistSort()
        resortCurrentImages()
    }

    private func resortCurrentImages() {
        guard !images.isEmpty else { return }
        let selectedURL = currentImageURL
        images = sort.sorted(images)
        if let selectedURL,
           let newIndex = images.firstIndex(where: { $0 == selectedURL || $0.path == selectedURL.path }) {
            currentIndex = newIndex
        } else {
            currentIndex = 0
        }
        persistReviewPosition()

        let snapshotURLs = images
        let snapshotIndex = currentIndex
        let loader = imageLoader
        Task {
            await loader.updatePreloadWindow(urls: snapshotURLs, currentIndex: snapshotIndex)
        }
    }

    // MARK: - File Operation Updates

    // A folder opened while an operation is pending may have been scanned before the file changed.
    func reconcileExternalCompletion(removing source: URL?, adding destination: URL?) {
        let removed = source.flatMap(visibleURL(for:)).flatMap {
            FileManager.default.fileExists(atPath: $0.path) ? nil : $0
        }
        let added = destination.flatMap(visibleURL(for:)).flatMap {
            FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
        }
        guard removed != nil || added != nil else { return }
        updateImageList(removing: removed, adding: added)
    }

    private func visibleURL(for file: URL) -> URL? {
        guard let folder = currentFolderURL,
              FileOperations.isSameDirectory(file.deletingLastPathComponent(), folder) else { return nil }
        return folder.appendingPathComponent(file.lastPathComponent).standardizedFileURL
    }

    func refreshAfterExport(to destination: URL) {
        guard let visible = visibleURL(for: destination),
              !visible.lastPathComponent.hasPrefix("."), ImageFormat.isSupported(visible),
              let version = PhotoFileVersion(at: visible) else { return }

        let selected = currentImageURL
        let existing = images.firstIndex {
            $0 == visible || ($0.lastPathComponent.caseInsensitiveCompare(visible.lastPathComponent) == .orderedSame
                && PhotoFileVersion(at: $0) == version)
        }
        let replacesSelection = existing.map { images[$0] == selected } ?? false
        if let existing {
            // Recreate the URL to discard resource values cached during enumeration.
            images[existing] = URL(fileURLWithPath: images[existing].path, isDirectory: false)
        } else {
            images.append(visible)
        }
        images = sort.sorted(images)
        currentIndex = selected.flatMap { images.firstIndex(of: $0) } ?? 0
        if replacesSelection {
            reloadCurrentPreview()
        } else if selected != currentImageURL {
            loadCurrentImage()
        } else {
            persistReviewPosition()
        }
    }

    func reloadCurrentPreview() {
        previewState = .empty
        loadCurrentImage()
    }

    func updateImageList(removing removed: URL? = nil, adding added: URL? = nil, selecting selection: URL? = nil) {
        let previous = currentImageURL
        if let removed, let index = previous == removed ? currentIndex : images.firstIndex(of: removed) {
            images.remove(at: index)
        }
        if let added, !images.contains(added) {
            images = sort.sorted(images + [added])
        }
        if let selected = selection ?? previous, selected != removed, let index = images.firstIndex(of: selected) {
            currentIndex = index
        } else {
            currentIndex = clampedIndex(currentIndex)
        }
        if previous != currentImageURL {
            loadCurrentImage()
        } else {
            persistReviewPosition()
        }
    }
}
