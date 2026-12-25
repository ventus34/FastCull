import AppKit
import SwiftUI

struct StatusBarView: View {
    let review: ReviewState
    let culling: CullingState
    let targets: TargetSlotsState
    let openExportSheet: () -> Void

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 900
            HStack(spacing: compact ? 6 : 10) {
                leftInfo(compact: compact)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if !review.images.isEmpty {
                    centerNavigator
                        .fixedSize()
                }

                HStack(spacing: compact ? 5 : 8) {
                    quickActions(compact: compact)
                    barDivider
                    sortControl(compact: compact)
                    barDivider
                    slotStrip(compact: compact)
                }
                .fixedSize()
            }
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: geometry.size.height)
        }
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

    private func leftInfo(compact: Bool) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            iconButton(
                systemName: "folder",
                help: "Open Folder (⌘O)"
            ) {
                review.openFolderPicker()
            }

            if let url = review.currentImageURL {
                imageInfo(for: url)
            } else if let folder = review.currentFolderURL {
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

    private func imageInfo(for url: URL) -> some View {
        let filename = url.lastPathComponent
        let loaded = review.currentPreview
        let exif = loaded?.exif
        let lens = exif?.lensDisplayText
        let aperture = exif?.apertureText
        let shutter = exif?.shutterText
        let iso = exif?.isoText
        let dimensions = loaded.map { "\($0.pixelWidth) × \($0.pixelHeight)" }
        let size = review.currentFileSize.flatMap { bytes in
            bytes > 0 ? Self.byteFormatter.string(fromByteCount: bytes) : nil
        }
        let fileDetails = [dimensions, size].compactMap { $0 }
        let cameraDetails = [lens, aperture, shutter, iso].compactMap { $0 }
        let exposure = [aperture, shutter].compactMap { $0 }
        let linkDetails = review.currentImageIsSymbolicLink ? ["Symbolic link"] : []
        let linkHelp = review.currentImageIsSymbolicLink
            ? ["Symbolic link — Copy, Move and Trash are unavailable."] : []
        let tooltip = ([filename] + linkHelp + fileDetails + [exif?.tooltipSummary].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: "\n")

        return ViewThatFits(in: .horizontal) {
            imageInfoRow(filename, details: linkDetails + fileDetails + cameraDetails)
            if review.currentImageIsSymbolicLink {
                imageInfoRow(filename, details: linkDetails)
            } else {
                if !cameraDetails.isEmpty {
                    imageInfoRow(filename, details: cameraDetails, filenameWidth: 160)
                }
                imageInfoRow(
                    filename,
                    details: exposure.isEmpty ? [iso ?? lens].compactMap { $0 } : exposure,
                    fallbackDetail: exposure.count > 1 ? shutter : nil
                )
            }
        }
        .help(tooltip)
    }

    private func imageInfoRow(
        _ filename: String,
        details: [String],
        filenameWidth: CGFloat? = nil,
        fallbackDetail: String? = nil
    ) -> some View {
        HStack(spacing: 5) {
            Text(filename)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: filenameWidth, alignment: .leading)

            if !details.isEmpty {
                ViewThatFits(in: .horizontal) {
                    Text("· \(details.joined(separator: " · "))")
                    if let fallbackDetail { Text("· \(fallbackDetail)") }
                }
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
                .layoutPriority(1)
            }
        }
    }

    // MARK: - Center: Previous / Click-to-Jump Counter / Next

    private var centerNavigator: some View {
        HStack(spacing: 4) {
            iconButton(
                systemName: "chevron.left",
                isDisabled: review.currentIndex <= 0,
                help: "Previous Image (←) · Page Up (-100)"
            ) {
                review.previousImage()
            }

            if review.isEditingJumpIndex {
                HStack(spacing: 3) {
                    JumpIndexField(
                        initialNumber: review.currentIndex + 1,
                        onCommit: { text in
                            review.commitJumpIndex(text)
                        },
                        onCancel: {
                            review.cancelJumpIndexEditing()
                        }
                    )
                    .frame(width: 52, height: 18)

                    Text("/ \(review.images.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            } else {
                Button {
                    review.beginJumpIndexEditing()
                } label: {
                    Text("\(review.currentIndex + 1) / \(review.images.count)")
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
                isDisabled: review.currentIndex >= review.images.count - 1,
                help: "Next Image (→ / Space) · Page Down (+100)"
            ) {
                review.nextImage()
            }
        }
    }

    // MARK: - Right: Quick Actions + Sort + Target Slots

    private func quickActions(compact: Bool) -> some View {
        let hasImage = review.currentImageURL != nil
        let canZoom = review.currentLoadedImage != nil
        let canCull = culling.canCullCurrentImage
        let iconWidth: CGFloat = compact ? 19 : 22

        return HStack(spacing: compact ? 2 : 3) {
            Button {
                review.toggleZoom()
            } label: {
                Text("1:1")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(
                        review.isZoomedToActualSize
                            ? .black
                            : (canZoom ? .white.opacity(0.85) : .white.opacity(0.3))
                    )
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(
                        review.isZoomedToActualSize ? Color.white.opacity(0.9) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canZoom)
            .help("Toggle Fit / 100% Zoom (Z or double-click)")

            Button {
                review.toggleNeighborPreviews()
            } label: {
                Image(systemName: "rectangle.split.3x1")
                    .font(.system(size: 10, weight: review.showNeighborPreviews ? .semibold : .medium))
                    .foregroundStyle(review.showNeighborPreviews ? .black : .white.opacity(0.85))
                    .frame(width: iconWidth, height: 18)
                    .background(
                        review.showNeighborPreviews ? Color.white.opacity(0.9) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
            }
            .buttonStyle(.plain)
            .help("Toggle Previous / Next Previews (P)")
            .accessibilityLabel("Toggle Previous and Next Previews")
            .accessibilityValue(review.showNeighborPreviews ? "On" : "Off")

            iconButton(
                systemName: "doc.on.doc",
                width: iconWidth,
                isDisabled: !canCull,
                help: "Copy to Active Slot (C)"
            ) {
                culling.copyCurrentImage()
            }

            iconButton(
                systemName: "arrow.right.doc.on.clipboard",
                width: iconWidth,
                isDisabled: !canCull,
                help: "Move to Active Slot (M)"
            ) {
                culling.moveCurrentImage()
            }

            iconButton(
                systemName: "trash",
                width: iconWidth,
                isDisabled: !canCull,
                help: "Move to Trash (D / ⌫)"
            ) {
                culling.trashCurrentImage()
            }

            iconButton(
                systemName: "arrow.uturn.backward",
                width: iconWidth,
                isDisabled: !culling.canUndo,
                help: undoHelp
            ) {
                culling.undo()
            }

            iconButton(
                systemName: "square.and.arrow.down",
                width: iconWidth,
                isDisabled: !hasImage,
                help: "Save / Convert Image (S)"
            ) {
                openExportSheet()
            }

            iconButton(
                systemName: "arrow.up.forward.square",
                width: iconWidth,
                isDisabled: !hasImage,
                help: "Reveal in Finder"
            ) {
                review.revealCurrentInFinder()
            }
        }
    }

    private var undoHelp: String {
        guard let action = culling.undoStack.last else { return "Undo Last Action (⌘Z)" }
        let name: String
        switch action {
        case .copied: name = "Copy"
        case .moved: name = "Move"
        case .trashed: name = "Trash"
        }
        return "Undo \(name) · \(action.sourceURL.lastPathComponent) (⌘Z)"
    }

    private func sortControl(compact: Bool) -> some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(SortField.allCases) { field in
                    Button {
                        review.setSortField(field)
                    } label: {
                        if review.sort.field == field {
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
                    if !compact {
                        Text(review.sort.field.displayName)
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort by: \(review.sort.field.displayName)")

            Button {
                review.toggleSortDirection()
            } label: {
                Image(systemName: review.sort.direction == .ascending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 20, height: 18)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(review.sort.direction == .ascending ? "Sort Ascending (click to toggle)" : "Sort Descending (click to toggle)")
        }
    }

    private func slotStrip(compact: Bool) -> some View {
        let count = targetCountLabel
        return HStack(spacing: compact ? 3 : 4) {
            ForEach(TargetSlotsState.slotRange, id: \.self) { slot in
                let targetURL = targets.folders[slot]
                let isActive = targets.activeSlot == slot

                Button {
                    if isActive {
                        targets.setTargetFolder(for: slot)
                    } else {
                        targets.selectSlot(slot)
                    }
                } label: {
                    if isActive {
                        HStack(spacing: 3) {
                            Text("\(slot)")
                            if !compact {
                                Text(targetURL?.lastPathComponent ?? "Unset")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 120)
                            }
                            if let count {
                                Text("· \(count.text)")
                                    .fixedSize()
                            }
                        }
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, compact ? 4 : 6)
                        .frame(height: 18)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    } else {
                        Text("\(slot)")
                            .font(.system(size: 11, weight: .regular).monospacedDigit())
                            .foregroundStyle(targetURL != nil ? .white.opacity(0.75) : .white.opacity(0.35))
                            .padding(.horizontal, compact ? 4 : 5)
                            .frame(height: 18)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(targetURL != nil ? Color.white.opacity(0.06) : Color.clear)
                            )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(isActive ? "Active Slot" : "Slot") \(slot), \(targetURL?.lastPathComponent ?? "Unset")")
                .accessibilityValue(isActive ? count?.description ?? "" : "")
                .contextMenu {
                    Button("Set Target Folder…") {
                        targets.selectSlot(slot, assignFolder: true)
                    }
                    if let targetURL {
                        Button("Reveal Target in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                        }
                        Divider()
                        Button("Clear Slot \(slot)") {
                            targets.clearSlot(slot)
                        }
                    }
                }
                .help(slotHelp(slot, isActive: isActive, folder: targetURL, countDescription: count?.description))
            }
        }
    }

    private var targetCountLabel: (text: String, description: String)? {
        switch targets.photoCount {
        case .loading: return ("…", "Counting photos…")
        case .ready(let count):
            let number = count.formatted()
            return (number, "\(number) \(count == 1 ? "photo" : "photos")")
        case .unavailable: return ("—", "Target folder is unavailable")
        case nil: return nil
        }
    }

    private func slotHelp(_ slot: Int, isActive: Bool, folder: URL?, countDescription: String?) -> String {
        guard let folder else { return "Slot \(slot): Unset (click or press \(slot) to assign)" }
        guard isActive else { return "Slot \(slot): \(folder.path) (click or press \(slot) to activate)" }
        let help = "Active Slot \(slot): \(folder.path) (click to change, right-click for options)"
        return countDescription.map { "\(help)\n\($0)" } ?? help
    }

    private func iconButton(
        systemName: String,
        width: CGFloat = 22,
        isDisabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(isDisabled ? 0.28 : 0.85))
                .frame(width: width, height: 18)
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
