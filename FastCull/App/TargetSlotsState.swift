import Foundation
import Observation

enum TargetPhotoCount: Equatable, Sendable {
    case loading
    case ready(Int)
    case unavailable
}

@Observable
@MainActor
final class TargetSlotsState {
    static let slotRange = 1...5

    private(set) var folders: [Int: URL] = [:]
    private(set) var activeSlot = 1
    private(set) var photoCount: TargetPhotoCount?

    private let userDefaults: UserDefaults
    private let folderPicker: FolderPicker
    private let toasts: ToastState
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var countFolder: URL?
    @ObservationIgnored private var countNeedsRefresh = false
    @ObservationIgnored private var isRefreshingEnabled = true

    private enum DefaultsKey {
        static let targetSlots = "FastCull.targetSlots"
        static let activeSlot = "FastCull.activeSlot"
    }

    var activeFolderURL: URL? { folders[activeSlot] }

    init(userDefaults: UserDefaults, folderPicker: @escaping FolderPicker, toasts: ToastState) {
        self.userDefaults = userDefaults
        self.folderPicker = folderPicker
        self.toasts = toasts
        loadPersistedSlots()
        refreshPhotoCount()
    }

    func selectSlot(_ slot: Int, assignFolder: Bool = false) {
        guard Self.slotRange.contains(slot) else { return }
        activeSlot = slot
        persistSlots()
        refreshPhotoCount()
        if assignFolder || folders[slot] == nil {
            setTargetFolder(for: slot)
        } else if let url = folders[slot] {
            toasts.show("Slot \(slot): \(url.lastPathComponent)/")
        }
    }

    @discardableResult
    func setTargetFolder(for slot: Int? = nil) -> URL? {
        let targetSlot = slot ?? activeSlot
        guard Self.slotRange.contains(targetSlot) else { return nil }
        guard let picked = folderPicker(
            "Select Target Folder (Slot \(targetSlot))",
            "Choose a destination folder for Slot \(targetSlot)."
        ) else {
            return nil
        }

        let standardized = picked.standardizedFileURL
        folders[targetSlot] = standardized
        persistSlots()
        if targetSlot == activeSlot { refreshPhotoCount() }
        toasts.show("Target [\(targetSlot)]: \(standardized.lastPathComponent)/")
        return standardized
    }

    func clearSlot(_ slot: Int) {
        guard Self.slotRange.contains(slot) else { return }
        guard folders.removeValue(forKey: slot) != nil else { return }
        persistSlots()
        if slot == activeSlot { refreshPhotoCount() }
        toasts.show("Slot \(slot) cleared")
    }

    func refreshPhotoCount() {
        guard isRefreshingEnabled else { return }
        let folder = activeFolderURL
        if countFolder != folder {
            countTask?.cancel()
            countTask = nil
            countNeedsRefresh = false
            countFolder = folder
            photoCount = folder == nil ? nil : .loading
        }
        guard let folder else { return }
        if countTask != nil {
            countNeedsRefresh = true
            return
        }

        countTask = Task { [weak self] in
            // Batch completions from a rapid sequence of file operations.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, self != nil else { return }
            self?.countNeedsRefresh = false
            let result = await Task.detached(priority: .utility) {
                if let files = try? ImageFormat.files(in: folder) {
                    return TargetPhotoCount.ready(files.count)
                }
                return .unavailable
            }.value
            guard !Task.isCancelled, let self, self.activeFolderURL == folder else { return }
            self.photoCount = result
            self.countTask = nil
            if self.countNeedsRefresh { self.refreshPhotoCount() }
        }
    }

    func refreshPhotoCount(affectedFolders: URL?...) {
        guard isRefreshingEnabled, let target = activeFolderURL else { return }
        let folders = affectedFolders.compactMap { $0 }
        guard folders.contains(where: { $0.path == target.path })
            || folders.contains(where: { FileOperations.isSameDirectory($0, target) }) else { return }
        refreshPhotoCount()
    }

    func stopRefreshing() {
        isRefreshingEnabled = false
        countTask?.cancel()
        countTask = nil
    }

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
            folders = loaded
        }
    }

    private func persistSlots() {
        userDefaults.set(activeSlot, forKey: DefaultsKey.activeSlot)
        var rawDict: [String: String] = [:]
        for (slot, url) in folders {
            rawDict[String(slot)] = url.path
        }
        userDefaults.set(rawDict, forKey: DefaultsKey.targetSlots)
    }
}
