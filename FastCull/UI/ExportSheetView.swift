import SwiftUI

struct ExportSheetView: View {
    let export: ExportState

    private var options: ExportOptions {
        export.options
    }

    private var resolvedDimensions: (width: Int, height: Int) {
        options.resolvedDimensions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                formatSection

                if options.format.supportsQuality {
                    qualitySection
                }

                resizeSection

                if options.isResizing {
                    downsamplingSection
                }

                Toggle(
                    "Preserve EXIF metadata",
                    isOn: Binding(
                        get: { options.preserveMetadata },
                        set: { options.preserveMetadata = $0 }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            }

            if let error = export.errorMessage {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            footer
        }
        .padding(20)
        .frame(width: 430)
        .preferredColorScheme(.dark)
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Save / Convert Image")
                .font(.system(size: 15, weight: .semibold))

            if let url = export.sourceURL {
                Text("\(url.lastPathComponent) · \(options.sourceWidth) × \(options.sourceHeight)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Format")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            Picker(
                "Format",
                selection: Binding(
                    get: { options.format },
                    set: { options.format = $0 }
                )
            ) {
                ForEach(ExportFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Quality")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((options.quality * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
            }

            Slider(
                value: Binding(
                    get: { options.quality },
                    set: { options.quality = $0 }
                ),
                in: 0.1...1.0,
                step: 0.05
            )
        }
    }

    private var resizeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Resolution")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            Picker(
                "Resolution",
                selection: Binding(
                    get: { options.resizeMode },
                    set: { options.resizeMode = $0 }
                )
            ) {
                ForEach(ExportResizeMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch options.resizeMode {
            case .original:
                EmptyView()

            case .maxEdge:
                HStack(spacing: 8) {
                    Text("Long edge:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    TextField(
                        "2048",
                        text: Binding(
                            get: { options.maxEdgeText },
                            set: { options.updateMaxEdgeText($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .font(.system(size: 12).monospacedDigit())

                    Text("px")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Spacer()

                    ForEach([3840, 2048, 1920, 1200], id: \.self) { preset in
                        Button("\(preset)") {
                            options.setMaxEdgePreset(preset)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

            case .percent:
                HStack(spacing: 8) {
                    Text("Scale:")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    TextField(
                        "50",
                        text: Binding(
                            get: { options.percentText },
                            set: { options.updatePercentText($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                    .font(.system(size: 12).monospacedDigit())

                    Text("%")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Spacer()

                    ForEach([75, 50, 25], id: \.self) { preset in
                        Button("\(preset)%") {
                            options.setPercentPreset(preset)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

            case .custom:
                HStack(spacing: 8) {
                    TextField(
                        "Width",
                        text: Binding(
                            get: { options.customWidthText },
                            set: { options.updateCustomWidth($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 78)
                    .font(.system(size: 12).monospacedDigit())

                    Text("×")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    TextField(
                        "Height",
                        text: Binding(
                            get: { options.customHeightText },
                            set: { options.updateCustomHeight($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 78)
                    .font(.system(size: 12).monospacedDigit())

                    Text("px")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Toggle(
                        "Lock aspect",
                        isOn: Binding(
                            get: { options.lockAspectRatio },
                            set: { options.lockAspectRatio = $0 }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                }
            }

            HStack {
                if let message = options.validationMessage {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                } else if options.isResizing {
                    Text("Output: \(options.sourceWidth) × \(options.sourceHeight) → \(resolvedDimensions.width) × \(resolvedDimensions.height) px")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                } else {
                    Text("Output: Original (\(options.sourceWidth) × \(options.sourceHeight) px)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private var downsamplingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Downsampling")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker(
                    "Downsampling",
                    selection: Binding(
                        get: { options.algorithm },
                        set: { options.algorithm = $0 }
                    )
                ) {
                    ForEach(DownsamplingAlgorithm.allCases) { algo in
                        Text(algo.displayName).tag(algo)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
            }

            Text(options.algorithm.shortDescription)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack {
            if export.isExporting {
                ProgressView()
                    .controlSize(.small)
                Text("Exporting…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Cancel") {
                export.cancelSheet()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(export.isExporting)

            Button("Save As…") {
                export.performExport()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(export.isExporting || options.validationMessage != nil)
        }
    }
}
