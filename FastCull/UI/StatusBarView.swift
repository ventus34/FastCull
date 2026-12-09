import AppKit
import SwiftUI

struct StatusBarView: View {
    let appState: AppState

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        HStack(spacing: 10) {
            leftInfo
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if !appState.images.isEmpty {
                centerNavigator
                    .fixedSize()
            }

            HStack(spacing: 8) {
                quickActions

                barDivider

                sortControl

                barDivider

                slotStrip
            }
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Color.black.opacity(0.68))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.12))
            .frame(width: 1, height: 14)
    }

    // MARK: - Left: Open Folder + File Metadata

    private var leftInfo: some View {
        HStack(spacing: 8) {
            iconButton(
                systemName: "folder",
                help: "Open Folder (⌘O)"
            ) {
                appState.openFolderPicker()
            }

            if let url = appState.currentImageURL {
                Text(url.lastPathComponent)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let loaded = appState.currentLoadedImage,
                   appState.currentLoadedImageURL == url {
                    Text("\(loaded.pixelWidth) × \(loaded.pixelHeight)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                        .fixedSize()
                }

                if let fileSize = appState.currentFileSize, fileSize > 0 {
                    Text(Self.byteFormatter.string(fromByteCount: fileSize))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                        .fixedSize()
                }

                if let loaded = appState.currentLoadedImage,
                   appState.currentLoadedImageURL == url,
                   let exif = loaded.exif,
                   !exif.isEmpty {
                    exifStrip(exif)
                }
            } else if let folder = appState.currentFolderURL {
                Text(folder.lastPathComponent)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            } else {
                Text("No folder open")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }

    // MARK: - Center: Previous / Click-to-Jump Counter / Next

    private var centerNavigator: some View {
        HStack(spacing: 4) {
            iconButton(
                systemName: "chevron.left",
                isDisabled: appState.currentIndex <= 0,
                help: "Previous Image (←) · Page Up (-100)"
            ) {
                appState.previousImage()
            }

            if appState.isEditingJumpIndex {
                HStack(spacing: 3) {
                    JumpIndexField(
                        initialNumber: appState.currentIndex + 1,
                        onCommit: { text in
                            appState.commitJumpIndex(text)
                        },
                        onCancel: {
                            appState.cancelJumpIndexEditing()
                        }
                    )
                    .frame(width: 52, height: 18)

                    Text("/ \(appState.images.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            } else {
                Button {
                    appState.beginJumpIndexEditing()
                } label: {
                    Text("\(appState.currentIndex + 1) / \(appState.images.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("Click to jump to image number (Page Up/Down: ±100, Home/End: first/last)")
            }

            iconButton(
                systemName: "chevron.right",
                isDisabled: appState.currentIndex >= appState.images.count - 1,
                help: "Next Image (→ / Space) · Page Down (+100)"
            ) {
                appState.nextImage()
            }
        }
    }

    // MARK: - Right: Quick Actions + Sort + Target Slots

    private var quickActions: some View {
        let hasImage = appState.currentImageURL != nil
        let canZoom = appState.currentLoadedImage != nil
        let canCull = appState.canCullCurrentImage

        return HStack(spacing: 3) {
            Button {
                appState.toggleZoom()
            } label: {
                Text("1:1")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(
                        appState.isZoomedToActualSize
                            ? .black
                            : (canZoom ? .white.opacity(0.85) : .white.opacity(0.3))
                    )
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(
                        appState.isZoomedToActualSize ? Color.white.opacity(0.9) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canZoom)
            .help("Toggle Fit / 100% Zoom (Z or double-click)")

            iconButton(
                systemName: "doc.on.doc",
                isDisabled: !canCull,
                help: "Copy to Active Slot (C)"
            ) {
                appState.copyCurrentImage()
            }

            iconButton(
                systemName: "arrow.right.doc.on.clipboard",
                isDisabled: !canCull,
                help: "Move to Active Slot (M)"
            ) {
                appState.moveCurrentImage()
            }

            iconButton(
                systemName: "trash",
                isDisabled: !canCull,
                help: "Move to Trash (D / ⌫)"
            ) {
                appState.trashCurrentImage()
            }

            iconButton(
                systemName: "arrow.uturn.backward",
                isDisabled: !appState.canUndo,
                help: "Undo Last Action (⌘Z)"
            ) {
                appState.undo()
            }

            iconButton(
                systemName: "square.and.arrow.down",
                isDisabled: !hasImage,
                help: "Save / Convert Image (S)"
            ) {
                appState.openExportSheet()
            }

            iconButton(
                systemName: "arrow.up.forward.square",
                isDisabled: !hasImage,
                help: "Reveal in Finder"
            ) {
                appState.revealCurrentInFinder()
            }
        }
    }

    private var sortControl: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(SortField.allCases) { field in
                    Button {
                        appState.setSortField(field)
                    } label: {
                        if appState.sortField == field {
                            Label(field.displayName, systemImage: "checkmark")
                        } else {
                            Text(field.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 9, weight: .medium))
                    Text(appState.sortField.displayName)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort by: \(appState.sortField.displayName)")

            Button {
                appState.toggleSortDirection()
            } label: {
                Image(systemName: appState.sortDirection == .ascending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 20, height: 18)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(appState.sortDirection == .ascending ? "Sort Ascending (click to toggle)" : "Sort Descending (click to toggle)")
        }
    }

    private var slotStrip: some View {
        HStack(spacing: 4) {
            ForEach(AppState.slotRange, id: \.self) { slot in
                let targetURL = appState.targetSlots[slot]
                let isActive = appState.activeSlot == slot

                Button {
                    if isActive {
                        appState.setTargetFolder(for: slot)
                    } else {
                        appState.selectSlot(slot)
                    }
                } label: {
                    if isActive {
                        let folderLabel = targetURL?.lastPathComponent ?? "Unset"
                        Text("[\(slot): \(folderLabel)]")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    } else {
                        Text("\(slot)")
                            .font(.system(size: 11, weight: .regular).monospacedDigit())
                            .foregroundStyle(targetURL != nil ? .white.opacity(0.75) : .white.opacity(0.35))
                            .padding(.horizontal, 5)
                            .frame(height: 18)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(targetURL != nil ? Color.white.opacity(0.06) : Color.clear)
                            )
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Set Target Folder…") {
                        appState.selectSlot(slot)
                        appState.setTargetFolder(for: slot)
                    }
                    if let targetURL {
                        Button("Reveal Target in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                        }
                        Divider()
                        Button("Clear Slot \(slot)") {
                            appState.clearSlot(slot)
                        }
                    }
                }
                .help(
                    targetURL.map {
                        isActive
                            ? "Active Slot \(slot): \($0.path) (click to change, right-click for options)"
                            : "Slot \(slot): \($0.path) (click or press \(slot) to activate)"
                    } ?? "Slot \(slot): Unset (click or press \(slot) to assign)"
                )
            }
        }
    }

    @ViewBuilder
    private func exifStrip(_ exif: ExifMetadata) -> some View {
        let parts = [exif.lensDisplayText, exif.apertureText, exif.dateText].compactMap { $0 }
        if !parts.isEmpty {
            HStack(spacing: 6) {
                Text("·")
                    .foregroundStyle(.white.opacity(0.32))
                ForEach(Array(parts.enumerated()), id: \.offset) { idx, part in
                    if idx > 0 {
                        Text("·")
                            .foregroundStyle(.white.opacity(0.32))
                    }
                    Text(part)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.white.opacity(0.58))
            .fixedSize(horizontal: false, vertical: true)
            .help(exif.tooltipSummary)
        }
    }

    private func iconButton(
        systemName: String,
        isDisabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(isDisabled ? 0.28 : 0.85))
                .frame(width: 22, height: 18)
                .background(Color.white.opacity(isDisabled ? 0.03 : 0.08), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(help)
    }
}

// MARK: - Inline Jump-to-Number TextField (No @State/@FocusState macros needed)

private struct JumpIndexField: NSViewRepresentable {
    let initialNumber: Int
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCommit: onCommit, onCancel: onCancel)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: String(initialNumber))
        field.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        field.textColor = .white
        field.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        field.drawsBackground = true
        field.isBezeled = false
        field.isBordered = false
        field.focusRingType = .none
        field.alignment = .center
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.delegate = context.coordinator

        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onCommit: (String) -> Void
        var onCancel: () -> Void
        private var didFinish = false

        init(onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                guard !didFinish else { return true }
                didFinish = true
                onCommit(control.stringValue)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                guard !didFinish else { return true }
                didFinish = true
                onCancel()
                return true
            }
            return false
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard !didFinish else { return }
            didFinish = true
            onCancel()
        }
    }
}
