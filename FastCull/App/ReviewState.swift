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
    private(set) var showNeighborPreviews = false
    var isDropTargeted = false
    private(set) var sort = PhotoSort()
    private(set) var folderSessionID = UUID()

    let imageLoader: ImageLoader
    private let userDefaults: UserDefaults
    private let folderPicker: FolderPicker
    private let toasts: ToastState
    private var reviewPosition: ReviewPosition?
    private var previousPreview: DisplayedPreview?
    private var nextPreview: DisplayedPreview?
    @ObservationIgnored private var folderLoadTask: Task<Void, Never>?
    @ObservationIgnored private var folderLoadGeneration: UInt64 = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var previousLoadTask: Task<Void, Never>?
    @ObservationIgnored private var nextLoadTask: Task<Void, Never>?
    @ObservationIgnored var onFolderSessionChanged: (() -> Void)?

    private enum DefaultsKey {
        static let sortField = "FastCull.sortField"
        static let sortDirection = "FastCull.sortDirection"
        static let reviewPosition = "FastCull.reviewPosition"
        static let showNeighborPreviews = "FastCull.showNeighborPreviews"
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

    var previousImageURL: URL? {
        guard currentIndex > 0, images.indices.contains(currentIndex - 1) else { return nil }
        return images[currentIndex - 1]
    }

    var nextImageURL: URL? {
        guard images.indices.contains(currentIndex + 1) else { return nil }
        return images[currentIndex + 1]
    }

    var currentLoadedImage: LoadedImage? { previewState.displayed?.image }
    var currentLoadedImageURL: URL? { previewState.displayed?.url }

    var previousLoadedImage: LoadedImage? {
        previousPreview?.url == previousImageURL ? previousPreview?.image : nil
    }

    var previousLoadedImageURL: URL? {
        previousPreview?.url == previousImageURL ? previousPreview?.url : nil
    }

    var nextLoadedImage: LoadedImage? {
        nextPreview?.url == nextImageURL ? nextPreview?.image : nil
    }

    var nextLoadedImageURL: URL? {
        nextPreview?.url == nextImageURL ? nextPreview?.url : nil
    }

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
        showNeighborPreviews = userDefaults.bool(forKey: DefaultsKey.showNeighborPreviews)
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

    func waitForFolderLoad() async {
        await folderLoadTask?.value
    }

    private func openFolder(_ folderURL: URL, selecting targetImageURL: URL?, fallbackIndex: Int) {
        folderLoadTask?.cancel()
        folderLoadGeneration &+= 1
        let generation = folderLoadGeneration
        let standardizedFolder = folderURL.standardizedFileURL
        let currentSort = sort
        let target = targetImageURL?.standardizedFileURL

        folderLoadTask = Task { [weak self] in
            let sortedResult: Result<[URL], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try Task.checkCancellation()
                    let contents = try ImageFormat.files(
                        in: standardizedFolder,
                        includingProperties: [
                            .fileSizeKey,
                            .contentModificationDateKey,
                            .creationDateKey
                        ]
                    )
                    try Task.checkCancellation()
                    return .success(currentSort.sorted(contents))
                } catch {
                    return .failure(error)
                }
            }.value

            guard !Task.isCancelled, let self, self.folderLoadGeneration == generation else { return }
            defer {
                if self.folderLoadGeneration == generation {
                    self.folderLoadTask = nil
                }
            }

            let sorted: [URL]
            switch sortedResult {
            case .success(let urls):
                sorted = urls
            case .failure(let error):
                if error is CancellationError { return }
                self.toasts.show("Failed to open folder: \(error.localizedDescription)", isError: true)
                return
            }

            self.folderSessionID = UUID()
            self.onFolderSessionChanged?()
            self.isEditingJumpIndex = false
            self.previewState = .empty
            self.clearNeighborPreviews()
            self.currentFolderURL = standardizedFolder
            self.images = sorted

            if let target,
               let matchIndex = sorted.firstIndex(where: { $0 == target || $0.path == target.path }) {
                self.currentIndex = matchIndex
            } else {
                self.currentIndex = self.clampedIndex(fallbackIndex)
            }

            self.imageLoader.clearCacheSync()
            self.loadCurrentImage()
        }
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
            clearNeighborPreviews()
            return
        }

        currentImageIsSymbolicLink = FileOperations.isSymbolicLink(at: url)
        let snapshotURLs = images
        let snapshotIndex = currentIndex
        let loader = imageLoader

        loadNeighborPreviews()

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

    private func clearNeighborPreviews() {
        previousLoadTask?.cancel()
        previousLoadTask = nil
        nextLoadTask?.cancel()
        nextLoadTask = nil
        previousPreview = nil
        nextPreview = nil
    }

    private func loadNeighborPreviews() {
        previousLoadTask?.cancel()
        previousLoadTask = nil
        nextLoadTask?.cancel()
        nextLoadTask = nil

        guard showNeighborPreviews else {
            previousPreview = nil
            nextPreview = nil
            return
        }

        let loader = imageLoader

        if let prevURL = previousImageURL {
            if let cached = loader.cachedImage(for: prevURL) {
                previousPreview = DisplayedPreview(url: prevURL, image: cached)
            } else {
                if previousPreview?.url != prevURL {
                    previousPreview = nil
                }
                previousLoadTask = Task { [weak self] in
                    guard let loaded = try? await loader.loadImage(at: prevURL) else { return }
                    guard !Task.isCancelled, let self,
                          self.showNeighborPreviews,
                          self.previousImageURL == prevURL else { return }
                    self.previousPreview = DisplayedPreview(url: prevURL, image: loaded)
                }
            }
        } else {
            previousPreview = nil
        }

        if let nextURL = nextImageURL {
            if let cached = loader.cachedImage(for: nextURL) {
                nextPreview = DisplayedPreview(url: nextURL, image: cached)
            } else {
                if nextPreview?.url != nextURL {
                    nextPreview = nil
                }
                nextLoadTask = Task { [weak self] in
                    guard let loaded = try? await loader.loadImage(at: nextURL) else { return }
                    guard !Task.isCancelled, let self,
                          self.showNeighborPreviews,
                          self.nextImageURL == nextURL else { return }
                    self.nextPreview = DisplayedPreview(url: nextURL, image: loaded)
                }
            }
        } else {
            nextPreview = nil
        }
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

    func toggleNeighborPreviews() {
        showNeighborPreviews.toggle()
        userDefaults.set(showNeighborPreviews, forKey: DefaultsKey.showNeighborPreviews)
        if showNeighborPreviews {
            loadNeighborPreviews()
        } else {
            clearNeighborPreviews()
        }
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
        loadNeighborPreviews()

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
            loadNeighborPreviews()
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
            loadNeighborPreviews()
        }
    }
}
