import AppKit

typealias FolderPicker = @MainActor (_ title: String, _ message: String?) -> URL?

@MainActor
final class AppState {
    let review: ReviewState
    let targets: TargetSlotsState
    let culling: CullingState
    let export: ExportState
    let toasts: ToastState

    private let queue: FileOperationQueue
    private var keyboardMonitor: KeyboardMonitor?

    var fileOperations: FileOperations { queue.operations }

    init(
        imageLoader: ImageLoader = ImageLoader(),
        fileOperations: FileOperations = FileOperations(),
        userDefaults: UserDefaults = .standard,
        folderPicker: FolderPicker? = nil,
        savePanelPicker: ExportState.SavePanelPicker? = nil
    ) {
        let pickFolder = folderPicker ?? Self.defaultFolderPicker
        let toasts = ToastState()
        let queue = FileOperationQueue(operations: fileOperations)
        let review = ReviewState(
            imageLoader: imageLoader,
            userDefaults: userDefaults,
            folderPicker: pickFolder,
            toasts: toasts
        )
        let targets = TargetSlotsState(userDefaults: userDefaults, folderPicker: pickFolder, toasts: toasts)
        let culling = CullingState(review: review, targets: targets, queue: queue, toasts: toasts)
        self.review = review
        self.targets = targets
        self.culling = culling
        self.export = ExportState(
            userDefaults: userDefaults,
            queue: queue,
            review: review,
            targets: targets,
            toasts: toasts,
            savePanelPicker: savePanelPicker
        )
        self.toasts = toasts
        self.queue = queue

        review.onFolderSessionChanged = { [weak culling] in
            culling?.resetUndoHistory()
        }
    }

    func resumeLastReview() {
        guard !queue.isTerminating else { return }
        review.resumeLastReview()
    }

    func openExportSheet() {
        guard let url = review.currentImageURL else { return }
        export.openSheet(for: url, preview: review.currentPreview)
    }

    func prepareToTerminate(onReady: @escaping @MainActor @Sendable () -> Void) {
        targets.stopRefreshing()
        queue.prepareToTerminate(onReady: onReady)
    }

    func startKeyboardMonitoring() {
        guard keyboardMonitor == nil else { return }
        let monitor = KeyboardMonitor(
            actions: KeyboardMonitor.Actions(
                next: { [weak review] in review?.nextImage() },
                previous: { [weak review] in review?.previousImage() },
                pageUp: { [weak review] in review?.jumpBy(-100) },
                pageDown: { [weak review] in review?.jumpBy(100) },
                first: { [weak review] in review?.jumpToFirst() },
                last: { [weak review] in review?.jumpToLast() },
                copy: { [weak culling] in culling?.copyCurrentImage() },
                move: { [weak culling] in culling?.moveCurrentImage() },
                trash: { [weak culling] in culling?.trashCurrentImage() },
                setTarget: { [weak targets] in targets?.setTargetFolder() },
                selectSlot: { [weak targets] slot in targets?.selectSlot(slot) },
                undo: { [weak culling] in culling?.undo() },
                toggleZoom: { [weak review] in review?.toggleZoom() },
                toggleNeighborPreviews: { [weak review] in review?.toggleNeighborPreviews() },
                openFolder: { [weak review] in review?.openFolderPicker() },
                save: { [weak self] in self?.openExportSheet() },
                shouldIgnoreEvents: { [weak review, weak export] in
                    review?.isEditingJumpIndex == true || export?.isShowingSheet == true
                }
            )
        )
        monitor.start()
        keyboardMonitor = monitor
    }

    func stopKeyboardMonitoring() {
        keyboardMonitor?.stop()
        keyboardMonitor = nil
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
}
