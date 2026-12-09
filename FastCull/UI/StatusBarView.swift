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
        ZStack {
            // Center: Counter
            if !appState.images.isEmpty {
                Text("\(appState.currentIndex + 1) / \(appState.images.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
            }

            HStack(spacing: 12) {
                // Left: Filename, dimensions, file size
                leftInfo
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 80)

                // Right: Sort controls + Target folder slots 1-5
                HStack(spacing: 8) {
                    sortControl

                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 1, height: 14)

                    slotStrip
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 28)
        .background(Color.black.opacity(0.68))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private var leftInfo: some View {
        if let url = appState.currentImageURL {
            HStack(spacing: 8) {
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
                }

                if let fileSize = appState.currentFileSize, fileSize > 0 {
                    Text(Self.byteFormatter.string(fromByteCount: fileSize))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }

                if appState.isZoomedToActualSize {
                    Text("100%")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
                }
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
                .padding(.vertical, 2)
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
                    appState.selectSlot(slot)
                } label: {
                    if isActive {
                        let folderLabel = targetURL?.lastPathComponent ?? "Unset"
                        Text("[\(slot): \(folderLabel)]")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    } else {
                        Text("\(slot)")
                            .font(.system(size: 11, weight: .regular).monospacedDigit())
                            .foregroundStyle(targetURL != nil ? .white.opacity(0.75) : .white.opacity(0.35))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(targetURL != nil ? Color.white.opacity(0.06) : Color.clear)
                            )
                    }
                }
                .buttonStyle(.plain)
                .help(targetURL.map { "Slot \(slot): \($0.path)" } ?? "Slot \(slot): Unset (click or press \(slot) to assign)")
            }
        }
    }
}
