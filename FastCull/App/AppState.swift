import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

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
public final class ExportOptions {
    public var format: ExportFormat = .jpeg { didSet { persist() } }
    public var quality: Double = 0.90 { didSet { persist() } }
    public var resizeMode: ExportResizeMode = .original { didSet { persist() } }
    public var maxEdge: Int = 2048 { didSet { persist() } }
    public var percent: Int = 50 { didSet { persist() } }
    public var lockAspectRatio: Bool = true { didSet { persist() } }
    public var algorithm: DownsamplingAlgorithm = .lanczos { didSet { persist() } }
    public var preserveMetadata: Bool = true { didSet { persist() } }

    public private(set) var sourceWidth: Int = 1
    public private(set) var sourceHeight: Int = 1
    public var customWidthText: String = "1"
    public var customHeightText: String = "1"
    public var maxEdgeText: String = "2048"
    public var percentText: String = "50"

    private let userDefaults: UserDefaults
    private var isLoadingDefaults = false

    private enum DefaultsKey {
        static let format = "FastCull.export.format"
        static let quality = "FastCull.export.quality"
        static let resizeMode = "FastCull.export.resizeMode"
        static let maxEdge = "FastCull.export.maxEdge"
        static let percent = "FastCull.export.percent"
        static let lockAspectRatio = "FastCull.export.lockAspectRatio"
        static let algorithm = "FastCull.export.algorithm"
        static let preserveMetadata = "FastCull.export.preserveMetadata"
    }

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        loadDefaults()
    }

    private func loadDefaults() {
        isLoadingDefaults = true
        defer { isLoadingDefaults = false }

        if let rawFormat = userDefaults.string(forKey: DefaultsKey.format),
           let f = ExportFormat(rawValue: rawFormat) {
            format = f
        }
        if userDefaults.object(forKey: DefaultsKey.quality) != nil {
            quality = min(max(userDefaults.double(forKey: DefaultsKey.quality), 0.1), 1.0)
        }
        if let rawMode = userDefaults.string(forKey: DefaultsKey.resizeMode),
           let m = ExportResizeMode(rawValue: rawMode) {
            resizeMode = m
        }
        if userDefaults.object(forKey: DefaultsKey.maxEdge) != nil {
            let v = max(16, userDefaults.integer(forKey: DefaultsKey.maxEdge))
            maxEdge = v
            maxEdgeText = String(v)
        }
        if userDefaults.object(forKey: DefaultsKey.percent) != nil {
            let p = min(max(userDefaults.integer(forKey: DefaultsKey.percent), 1), 100)
            percent = p
            percentText = String(p)
        }
        if userDefaults.object(forKey: DefaultsKey.lockAspectRatio) != nil {
            lockAspectRatio = userDefaults.bool(forKey: DefaultsKey.lockAspectRatio)
        }
        if let rawAlgo = userDefaults.string(forKey: DefaultsKey.algorithm),
           let a = DownsamplingAlgorithm(rawValue: rawAlgo) {
            algorithm = a
        }
        if userDefaults.object(forKey: DefaultsKey.preserveMetadata) != nil {
            preserveMetadata = userDefaults.bool(forKey: DefaultsKey.preserveMetadata)
        }
    }

    private func persist() {
        guard !isLoadingDefaults else { return }
        userDefaults.set(format.rawValue, forKey: DefaultsKey.format)
        userDefaults.set(quality, forKey: DefaultsKey.quality)
        userDefaults.set(resizeMode.rawValue, forKey: DefaultsKey.resizeMode)
        userDefaults.set(maxEdge, forKey: DefaultsKey.maxEdge)
        userDefaults.set(percent, forKey: DefaultsKey.percent)
        userDefaults.set(lockAspectRatio, forKey: DefaultsKey.lockAspectRatio)
        userDefaults.set(algorithm.rawValue, forKey: DefaultsKey.algorithm)
        userDefaults.set(preserveMetadata, forKey: DefaultsKey.preserveMetadata)
    }

    public func configure(forWidth width: Int, height: Int) {
        sourceWidth = max(1, width)
        sourceHeight = max(1, height)
        customWidthText = String(sourceWidth)
        customHeightText = String(sourceHeight)
    }

    public func setMaxEdgePreset(_ value: Int) {
        let clamped = max(1, value)
        maxEdge = clamped
        maxEdgeText = String(clamped)
    }

    public func updateMaxEdgeText(_ text: String) {
        maxEdgeText = text
        if let parsed = Int(text.trimmingCharacters(in: .whitespaces)), parsed > 0 {
            maxEdge = parsed
        }
    }

    public func setPercentPreset(_ value: Int) {
        let clamped = min(max(value, 1), 100)
        percent = clamped
        percentText = String(clamped)
    }

    public func updatePercentText(_ text: String) {
        percentText = text
        if let parsed = Int(text.trimmingCharacters(in: .whitespaces)), parsed >= 1 {
            percent = min(parsed, 100)
        }
    }

    public func updateCustomWidth(_ text: String) {
        customWidthText = text
        guard lockAspectRatio,
              let w = Int(text.trimmingCharacters(in: .whitespaces)),
              w > 0,
              sourceWidth > 0 else { return }
        let syncedHeight = max(1, Int((Double(w) * Double(sourceHeight) / Double(sourceWidth)).rounded()))
        customHeightText = String(syncedHeight)
    }

    public func updateCustomHeight(_ text: String) {
        customHeightText = text
        guard lockAspectRatio,
              let h = Int(text.trimmingCharacters(in: .whitespaces)),
              h > 0,
              sourceHeight > 0 else { return }
        let syncedWidth = max(1, Int((Double(h) * Double(sourceWidth) / Double(sourceHeight)).rounded()))
        customWidthText = String(syncedWidth)
    }

    var exportSize: ExportSize {
        switch resizeMode {
        case .original:
            return .original
        case .maxEdge:
            return .maxEdge(maxEdge)
        case .percent:
            return .percent(percent)
        case .custom:
            let w = max(1, Int(customWidthText.trimmingCharacters(in: .whitespaces)) ?? sourceWidth)
            let h = max(1, Int(customHeightText.trimmingCharacters(in: .whitespaces)) ?? sourceHeight)
            return .custom(width: w, height: h)
        }
    }

    public func resolvedDimensions() -> (width: Int, height: Int) {
        exportSize.dimensions(forWidth: sourceWidth, height: sourceHeight)
    }

    public var isResizing: Bool {
        let resolved = resolvedDimensions()
        return resolved.width != sourceWidth || resolved.height != sourceHeight
    }
}

enum TargetPhotoCount: Equatable, Sendable {
    case loading
    case ready(Int)
    case unavailable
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
    private(set) var targetPhotoCount: TargetPhotoCount?
    public private(set) var sortField: SortField = .name
    public private(set) var sortDirection: SortDirection = .ascending
    public private(set) var undoStack: [UndoAction] = []
    public private(set) var toast: ToastMessage?
    public var isDropTargeted: Bool = false
    public var isEditingJumpIndex: Bool = false
    public private(set) var exportSourceURL: URL?
    public private(set) var isExporting: Bool = false
    public let exportOptions: ExportOptions

    public let imageLoader: ImageLoader
    public let fileOperations: FileOperations

    private let userDefaults: UserDefaults
    private var folderPicker: @MainActor (_ title: String, _ message: String?) -> URL?
    private var savePanelPicker: @MainActor (_ directory: URL, _ defaultName: String, _ utType: UTType) -> URL?
    private var keyboardMonitor: KeyboardMonitor?
    private var loadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var targetCountTask: Task<Void, Never>?
    @ObservationIgnored private var targetCountFolder: URL?
    @ObservationIgnored private var targetCountNeedsRefresh = false
    private var reviewPosition: ReviewPosition?
    private var folderSessionID = UUID()
    private var isTerminating = false

    private enum DefaultsKey {
        static let targetSlots = "FastCull.targetSlots"
        static let activeSlot = "FastCull.activeSlot"
        static let sortField = "FastCull.sortField"
        static let sortDirection = "FastCull.sortDirection"
        static let reviewPosition = "FastCull.reviewPosition"
    }

    private struct ReviewPosition: Codable, Equatable {
        let folderURL: URL
        let imageName: String
        let index: Int
    }

    public var currentImageURL: URL? {
        guard images.indices.contains(currentIndex) else { return nil }
        return images[currentIndex]
    }

    private var cullableImageURL: URL? {
        guard !isTerminating, let url = currentImageURL,
              currentLoadedImageURL == url || currentImageFailed else { return nil }
        return url
    }

    public var canCullCurrentImage: Bool { cullableImageURL != nil }
    public var canUndo: Bool { !isTerminating && !undoStack.isEmpty }
    public var isShowingExportSheet: Bool { exportSourceURL != nil }

    public var activeTargetURL: URL? {
        targetSlots[activeSlot]
    }

    var resumeFolderURL: URL? { reviewPosition?.folderURL }

    public var isEmptyFolder: Bool {
        currentFolderURL != nil && images.isEmpty
    }

    public init(
        imageLoader: ImageLoader = ImageLoader(),
        fileOperations: FileOperations = FileOperations(),
        userDefaults: UserDefaults = .standard,
        folderPicker: (@MainActor (_ title: String, _ message: String?) -> URL?)? = nil,
        savePanelPicker: (@MainActor (_ directory: URL, _ defaultName: String, _ utType: UTType) -> URL?)? = nil
    ) {
        self.imageLoader = imageLoader
        self.fileOperations = fileOperations
        self.userDefaults = userDefaults
        self.exportOptions = ExportOptions(userDefaults: userDefaults)
        self.folderPicker = folderPicker ?? Self.defaultFolderPicker
        self.savePanelPicker = savePanelPicker ?? Self.defaultSavePanelPicker
        loadPersistedSlots()
        loadPersistedSort()
        if let data = userDefaults.data(forKey: DefaultsKey.reviewPosition),
           let position = try? JSONDecoder().decode(ReviewPosition.self, from: data), position.folderURL.isFileURL {
            reviewPosition = position
        }
        refreshTargetPhotoCount()
    }

    private static func defaultSavePanelPicker(directory: URL, defaultName: String, utType: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save Converted Image"
        panel.directoryURL = directory
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [utType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let response = panel.runModal()
        return response == .OK ? panel.url : nil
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
        openFolder(folderURL, selecting: targetImageURL, fallbackIndex: 0)
    }

    func resumeLastReview() {
        guard !isTerminating, currentFolderURL == nil, let position = reviewPosition else { return }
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
            showToast("Failed to open folder: \(error.localizedDescription)", isError: true)
            return
        }

        let sorted = sortedURLs(contents.map { $0.standardizedFileURL })

        folderSessionID = UUID()
        undoStack.removeAll()
        loadTask?.cancel()
        loadTask = nil

        isEditingJumpIndex = false
        currentLoadedImage = nil
        currentLoadedImageURL = nil
        currentImageFailed = false
        currentFolderURL = standardizedFolder
        images = sorted

        if let target = targetImageURL?.standardizedFileURL,
           let matchIndex = sorted.firstIndex(where: { $0 == target || $0.path == target.path }) {
            currentIndex = matchIndex
        } else {
            currentIndex = min(max(fallbackIndex, 0), max(0, sorted.count - 1))
        }

        imageLoader.clearCacheSync()
        loadCurrentImage()
    }

    // MARK: - Image Loading & Preloading

    public func loadCurrentImage() {
        persistReviewPosition()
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

    // MARK: - Save / Convert Export

    public func openExportSheet() {
        guard !isTerminating, exportSourceURL == nil, let url = currentImageURL else { return }

        let dimensions: (width: Int, height: Int)
        if !ImageFormat.isRAW(url), let loaded = currentLoadedImage, currentLoadedImageURL == url {
            dimensions = (loaded.pixelWidth, loaded.pixelHeight)
        } else {
            do {
                dimensions = try ImageLoader.fullResolutionDimensions(at: url)
            } catch {
                showToast("Unable to read image size for \(url.lastPathComponent)", isError: true)
                return
            }
        }

        exportOptions.configure(forWidth: dimensions.width, height: dimensions.height)
        exportSourceURL = url
    }

    public func cancelExportSheet() {
        guard !isExporting else { return }
        exportSourceURL = nil
    }

    public func performExport() {
        guard !isTerminating, let sourceURL = exportSourceURL, !isExporting else { return }

        let format = exportOptions.format
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let candidateName = "\(stem).\(format.fileExtension)"
        let defaultName: String
        if candidateName.caseInsensitiveCompare(sourceURL.lastPathComponent) == .orderedSame {
            defaultName = "\(stem)_export.\(format.fileExtension)"
        } else {
            defaultName = candidateName
        }

        let directory = sourceURL.deletingLastPathComponent()
        guard let destinationURL = savePanelPicker(directory, defaultName, format.utType),
              !isTerminating, !isExporting, exportSourceURL == sourceURL else { return }

        let request = ExportRequest(
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            format: format,
            quality: exportOptions.quality,
            size: exportOptions.exportSize,
            algorithm: exportOptions.algorithm,
            preserveMetadata: exportOptions.preserveMetadata
        )

        isExporting = true
        fileOperations.enqueue { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ImageExporter.export(request)
                }.value

                guard let self else { return }
                await Self.onFileOperationRunLoop {
                    self.isExporting = false
                    self.exportSourceURL = nil
                    self.refreshTargetPhotoCount(affectedFolders: destinationURL.deletingLastPathComponent())
                    self.showToast("Saved → \(destinationURL.lastPathComponent) (\(result.width) × \(result.height))")
                }
            } catch {
                guard let self else { return }
                await Self.onFileOperationRunLoop {
                    self.isExporting = false
                    self.refreshTargetPhotoCount(affectedFolders: destinationURL.deletingLastPathComponent())
                    self.showToast("Save failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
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
        persistReviewPosition()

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
        refreshTargetPhotoCount()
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
        if targetSlot == activeSlot { refreshTargetPhotoCount() }
        showToast("Target [\(targetSlot)]: \(standardized.lastPathComponent)/")
        return standardized
    }

    public func clearSlot(_ slot: Int) {
        guard Self.slotRange.contains(slot) else { return }
        guard targetSlots.removeValue(forKey: slot) != nil else { return }
        persistSlots()
        if slot == activeSlot { refreshTargetPhotoCount() }
        showToast("Slot \(slot) cleared")
    }

    func refreshTargetPhotoCount() {
        guard !isTerminating else { return }
        let folder = activeTargetURL
        if targetCountFolder != folder {
            targetCountTask?.cancel()
            targetCountTask = nil
            targetCountNeedsRefresh = false
            targetCountFolder = folder
            targetPhotoCount = folder == nil ? nil : .loading
        }
        guard let folder else { return }
        if targetCountTask != nil {
            targetCountNeedsRefresh = true
            return
        }

        targetCountTask = Task { [weak self] in
            // Batch completions from a rapid sequence of file operations.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, self != nil else { return }
            self?.targetCountNeedsRefresh = false
            let result = await Task.detached(priority: .utility) {
                if let files = try? ImageFormat.files(in: folder) {
                    return TargetPhotoCount.ready(files.count)
                }
                return .unavailable
            }.value
            guard !Task.isCancelled, let self, self.activeTargetURL == folder else { return }
            self.targetPhotoCount = result
            self.targetCountTask = nil
            if self.targetCountNeedsRefresh { self.refreshTargetPhotoCount() }
        }
    }

    private func refreshTargetPhotoCount(affectedFolders: URL?...) {
        guard !isTerminating, let target = activeTargetURL else { return }
        let folders = affectedFolders.compactMap { $0 }
        guard folders.contains(where: { $0.path == target.path })
            || folders.contains(where: { FileOperations.isSameDirectory($0, target) }) else { return }
        refreshTargetPhotoCount()
    }

    // MARK: - Copy, Move, Trash, Undo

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

    public func copyCurrentImage() {
        guard let sourceURL = cullableImageURL,
              let targetURL = validatedTargetFolder(for: sourceURL) else { return }
        enqueue(.copy(to: targetURL), for: sourceURL)
    }

    public func moveCurrentImage() {
        guard let sourceURL = cullableImageURL,
              let targetURL = validatedTargetFolder(for: sourceURL) else { return }
        enqueue(.move(to: targetURL), for: sourceURL)
    }

    public func trashCurrentImage() {
        guard let sourceURL = cullableImageURL else { return }
        enqueue(.trash, for: sourceURL)
    }

    private func validatedTargetFolder(for sourceURL: URL) -> URL? {
        let sessionID = folderSessionID
        let targetURL = activeTargetURL ?? setTargetFolder(for: activeSlot)
        // The folder picker runs a modal event loop, so the selection or quit state may have changed.
        guard let targetURL, folderSessionID == sessionID, cullableImageURL == sourceURL else { return nil }

        let sourceDir = sourceURL.deletingLastPathComponent()
        if FileOperations.isSameDirectory(sourceDir, targetURL) {
            showToast("Target folder is the same as source", isError: true)
            return nil
        }

        guard FileOperations.directoryExists(at: targetURL) else {
            refreshTargetPhotoCount()
            showToast("Target folder not found: \(targetURL.lastPathComponent)", isError: true)
            return nil
        }

        return targetURL
    }

    private func enqueue(_ operation: CullingOperation, for sourceURL: URL) {
        let sessionID = folderSessionID
        if operation.removesSource {
            updateImageList(removing: sourceURL)
        } else {
            nextImage()
        }

        let ops = fileOperations
        let loader = imageLoader
        ops.enqueue { [weak self] in
            do {
                let action = try await operation.perform(on: sourceURL, using: ops)
                if operation.removesSource {
                    await loader.evict(url: sourceURL)
                }
                guard let self else { return }
                await Self.onFileOperationRunLoop {
                    self.refreshTargetPhotoCount(
                        affectedFolders: operation.removesSource ? sourceURL.deletingLastPathComponent() : nil,
                        action?.destinationURL.deletingLastPathComponent()
                    )
                    guard self.folderSessionID == sessionID else {
                        self.reconcileExternalCompletion(
                            removing: operation.removesSource ? sourceURL : nil,
                            adding: action?.destinationURL
                        )
                        return
                    }
                    if let action, action.canUndo { self.pushUndo(action) }
                    self.showToast(operation.successMessage)
                }
            } catch {
                guard let self else { return }
                await Self.onFileOperationRunLoop {
                    self.refreshTargetPhotoCount(
                        affectedFolders: operation.removesSource ? sourceURL.deletingLastPathComponent() : nil,
                        operation.targetFolder
                    )
                    if self.folderSessionID == sessionID {
                        let sourceExists = FileManager.default.fileExists(atPath: sourceURL.path)
                        let restoredURL = operation.removesSource && sourceExists ? sourceURL : nil
                        self.updateImageList(adding: restoredURL, selecting: sourceURL)
                    }
                    self.showToast("\(operation.name) failed for \(sourceURL.lastPathComponent): \(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    public func undo() {
        guard !isTerminating else { return }
        let sessionID = folderSessionID
        let ops = fileOperations
        ops.enqueue { [weak self] in
            guard let self else { return }
            let action: UndoAction? = await Self.onFileOperationRunLoop {
                guard self.folderSessionID == sessionID else { return nil }
                return self.undoStack.last
            }
            guard let action else { return }

            do {
                try await ops.performUndo(action)
                await Self.onFileOperationRunLoop {
                    let restoredURL = action.removedSource ? action.sourceURL : nil
                    self.refreshTargetPhotoCount(
                        affectedFolders: action.destinationURL.deletingLastPathComponent(),
                        restoredURL?.deletingLastPathComponent()
                    )
                    guard self.folderSessionID == sessionID else {
                        self.reconcileExternalCompletion(removing: action.destinationURL, adding: restoredURL)
                        return
                    }
                    self.undoStack.removeLast()
                    self.updateImageList(adding: restoredURL, selecting: action.sourceURL)
                    self.showToast("Undone")
                }
            } catch {
                await Self.onFileOperationRunLoop {
                    self.refreshTargetPhotoCount(
                        affectedFolders: action.destinationURL.deletingLastPathComponent(),
                        action.removedSource ? action.sourceURL.deletingLastPathComponent() : nil
                    )
                    if self.folderSessionID == sessionID,
                       (error as? FileOperationError)?.canRetryUndo == false {
                        self.undoStack.removeLast()
                    }
                    self.showToast(error.localizedDescription, isError: true)
                }
            }
        }
    }

    func prepareToTerminate(onReady: @escaping @MainActor @Sendable () -> Void) {
        guard !isTerminating else { return }
        isTerminating = true
        targetCountTask?.cancel()
        fileOperations.enqueue {
            await Self.onFileOperationRunLoop(onReady)
        }
    }

    private nonisolated static func onFileOperationRunLoop<Value: Sendable>(
        _ action: @escaping @MainActor @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { completion in
            // AppKit runs the modal-panel loop while it waits for the termination reply.
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                completion.resume(returning: MainActor.assumeIsolated(action))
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
                save: { [weak self] in self?.openExportSheet() },
                shouldIgnoreEvents: { [weak self] in
                    guard let self else { return false }
                    return self.isEditingJumpIndex || self.isShowingExportSheet
                }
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

    private func pushUndo(_ action: UndoAction) {
        undoStack.append(action)
        if undoStack.count > Self.maxUndoCount {
            undoStack.removeFirst(undoStack.count - Self.maxUndoCount)
        }
    }

    // A folder opened while an operation is pending may have been scanned before the file changed.
    private func reconcileExternalCompletion(removing source: URL?, adding destination: URL?) {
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

    private func updateImageList(removing removed: URL? = nil, adding added: URL? = nil, selecting selection: URL? = nil) {
        let previous = currentImageURL
        if let removed, let index = previous == removed ? currentIndex : images.firstIndex(of: removed) {
            images.remove(at: index)
        }
        if let added, !images.contains(added) {
            images = sortedURLs(images + [added])
        }
        if let selected = selection ?? previous, selected != removed, let index = images.firstIndex(of: selected) {
            currentIndex = index
        } else {
            currentIndex = min(currentIndex, max(0, images.count - 1))
        }
        if previous != currentImageURL {
            loadCurrentImage()
        } else {
            persistReviewPosition()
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
