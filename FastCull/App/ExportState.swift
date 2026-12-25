import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@Observable
@MainActor
final class ExportState {
    typealias SavePanelPicker = @MainActor (_ directory: URL, _ defaultName: String, _ utType: UTType) -> URL?

    private(set) var sourceURL: URL?
    private(set) var isExporting = false
    private(set) var errorMessage: String?
    let options: ExportOptions

    private let queue: FileOperationQueue
    private let review: ReviewState
    private let targets: TargetSlotsState
    private let toasts: ToastState
    private let savePanelPicker: SavePanelPicker
    @ObservationIgnored private var dimensionProbeTask: Task<Void, Never>?

    var isShowingSheet: Bool { sourceURL != nil }

    init(
        userDefaults: UserDefaults,
        queue: FileOperationQueue,
        review: ReviewState,
        targets: TargetSlotsState,
        toasts: ToastState,
        savePanelPicker: SavePanelPicker?
    ) {
        self.options = ExportOptions(userDefaults: userDefaults)
        self.queue = queue
        self.review = review
        self.targets = targets
        self.toasts = toasts
        self.savePanelPicker = savePanelPicker ?? Self.defaultSavePanelPicker
    }

    func waitForSheetReady() async {
        await dimensionProbeTask?.value
    }

    func openSheet(for url: URL, preview: LoadedImage?) {
        guard !queue.isTerminating, sourceURL == nil, dimensionProbeTask == nil else { return }

        if !ImageFormat.isRAW(url), let loaded = preview {
            options.configure(forWidth: loaded.pixelWidth, height: loaded.pixelHeight)
            errorMessage = nil
            sourceURL = url
            return
        }

        dimensionProbeTask = Task { [weak self] in
            let result: Result<(width: Int, height: Int), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    try Task.checkCancellation()
                    return .success(try ImageLoader.fullResolutionDimensions(at: url))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.dimensionProbeTask = nil
            guard !Task.isCancelled, !self.queue.isTerminating, self.sourceURL == nil else { return }

            switch result {
            case .success(let dimensions):
                self.options.configure(forWidth: dimensions.width, height: dimensions.height)
                self.errorMessage = nil
                self.sourceURL = url
            case .failure(let error):
                if error is CancellationError { return }
                self.toasts.show("Unable to read image size for \(url.lastPathComponent)", isError: true)
            }
        }
    }

    func cancelSheet() {
        guard !isExporting else { return }
        dimensionProbeTask?.cancel()
        dimensionProbeTask = nil
        errorMessage = nil
        sourceURL = nil
    }

    func performExport() {
        guard !queue.isTerminating, let sourceURL = sourceURL, !isExporting,
              options.validationMessage == nil else { return }

        errorMessage = nil
        let format = options.format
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
              !queue.isTerminating, !isExporting, self.sourceURL == sourceURL,
              options.format == format, options.validationMessage == nil,
              let size = options.exportSize else { return }

        let request = ExportRequest(
            sourceURL: sourceURL,
            destinationURL: destinationURL,
            format: format,
            quality: options.quality,
            size: size,
            algorithm: options.algorithm,
            preserveMetadata: options.preserveMetadata
        )

        isExporting = true
        let loader = review.imageLoader
        queue.operations.enqueue { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ImageExporter.export(request)
                }.value
                await loader.evict(url: destinationURL)

                guard let self else { return }
                await FileOperationQueue.onMainRunLoop {
                    self.review.refreshAfterExport(to: destinationURL)
                    self.isExporting = false
                    self.sourceURL = nil
                    self.targets.refreshPhotoCount(affectedFolders: destinationURL.deletingLastPathComponent())
                    self.toasts.show("Saved → \(destinationURL.lastPathComponent) (\(result.width) × \(result.height))")
                }
            } catch {
                guard let self else { return }
                await FileOperationQueue.onMainRunLoop {
                    self.isExporting = false
                    self.errorMessage = error.localizedDescription
                    self.targets.refreshPhotoCount(affectedFolders: destinationURL.deletingLastPathComponent())
                    self.toasts.show("Save failed: \(error.localizedDescription)", isError: true)
                }
            }
        }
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
}
