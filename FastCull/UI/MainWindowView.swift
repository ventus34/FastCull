import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    let appState: AppState

    private var review: ReviewState { appState.review }

    private let canvasBackground = Color(red: 26.0 / 255.0, green: 26.0 / 255.0, blue: 26.0 / 255.0)

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                canvasBackground
                    .ignoresSafeArea()

                mainContent

                if review.isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 2)
                        .background(Color.accentColor.opacity(0.08))
                        .padding(8)
                        .allowsHitTesting(false)
                }

                VStack {
                    if let toast = appState.toasts.message {
                        toastPill(toast)
                            .padding(.top, 16)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.16), value: appState.toasts.message?.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            StatusBarView(
                review: review,
                culling: appState.culling,
                targets: appState.targets,
                openExportSheet: appState.openExportSheet
            )
        }
        .background(canvasBackground)
        .onDrop(
            of: [.fileURL],
            isTargeted: Binding(
                get: { review.isDropTargeted },
                set: { review.isDropTargeted = $0 }
            ),
            perform: handleDrop(providers:)
        )
        .onAppear {
            appState.startKeyboardMonitoring()
        }
        .onDisappear {
            appState.stopKeyboardMonitoring()
        }
        .sheet(
            isPresented: Binding(
                get: { appState.export.isShowingSheet },
                set: { if !$0 { appState.export.cancelSheet() } }
            )
        ) {
            ExportSheetView(export: appState.export)
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if review.currentFolderURL == nil {
            VStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.35))
                Text("Drop a folder here or press ⌘O to open")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))

                if let folder = review.resumeFolderURL {
                    Button {
                        appState.resumeLastReview()
                    } label: {
                        Text("Resume “\(folder.lastPathComponent)”")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .keyboardShortcut(.defaultAction)
                    .help(folder.path)
                    .padding(.horizontal, 24)
                }
            }
        } else if review.isEmptyFolder {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                Text("All done! Folder is empty.")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                Text("Press ⌘O or drop another folder to continue")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
            }
        } else if review.currentImageFailed {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                Text("Unable to load image")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                if let name = review.currentImageURL?.lastPathComponent {
                    Text(name)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        } else {
            ImageCanvasView(
                image: review.currentLoadedImage,
                imageIdentity: review.currentLoadedImageURL,
                isZoomed: review.isZoomedToActualSize,
                onToggleZoom: {
                    review.toggleZoom()
                }
            )
        }
    }

    private func toastPill(_ toast: ToastMessage) -> some View {
        Text(toast.text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(toast.isError ? Color.red.opacity(0.86) : Color.black.opacity(0.78))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(toast.isError ? 0.25 : 0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let resolvedURL: URL?
            if let data = item as? Data {
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolvedURL = url
            } else if let nsurl = item as? NSURL {
                resolvedURL = nsurl as URL
            } else if let str = item as? String {
                resolvedURL = URL(string: str)
            } else {
                resolvedURL = nil
            }

            guard let url = resolvedURL else { return }
            Task { @MainActor in
                review.handleDroppedURL(url)
            }
        }
        return true
    }
}
