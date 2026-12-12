import Foundation
import Observation

@Observable
@MainActor
public final class ExportOptions {
    public var format: ExportFormat = .jpeg { didSet { persist() } }
    public var quality: Double = 0.90 { didSet { persist() } }
    public var resizeMode: ExportResizeMode = .original { didSet { persist() } }
    public var maxEdge: Int = 2048 { didSet { persist() } }
    public var percent: Int = 50 { didSet { persist() } }
    public var lockAspectRatio: Bool = true {
        didSet {
            if lockAspectRatio && !oldValue { syncCustomDimensions() }
            persist()
        }
    }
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
    @ObservationIgnored private var lastEditedCustomAxis: CustomAxis = .width

    private enum CustomAxis {
        case width, height
    }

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
        lastEditedCustomAxis = .width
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
        lastEditedCustomAxis = .width
        if lockAspectRatio { syncCustomDimensions() }
    }

    public func updateCustomHeight(_ text: String) {
        customHeightText = text
        lastEditedCustomAxis = .height
        if lockAspectRatio { syncCustomDimensions() }
    }

    private func syncCustomDimensions() {
        switch lastEditedCustomAxis {
        case .width:
            customHeightText = scaledDimension(customWidthText, from: sourceWidth, to: sourceHeight)
        case .height:
            customWidthText = scaledDimension(customHeightText, from: sourceHeight, to: sourceWidth)
        }
    }

    private func scaledDimension(_ text: String, from source: Int, to target: Int) -> String {
        guard let input = Int(text.trimmingCharacters(in: .whitespaces)),
              (1...ImageExporter.maxOutputEdge).contains(input) else { return "" }
        let scaled = (Double(input) * Double(target) / Double(source)).rounded()
        guard let value = Int(exactly: scaled) else { return "" }
        return String(max(1, value))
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
            let w = Int(customWidthText.trimmingCharacters(in: .whitespaces)) ?? 0
            let h = Int(customHeightText.trimmingCharacters(in: .whitespaces)) ?? 0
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

    var validationMessage: String? {
        let size = resolvedDimensions()
        do {
            try ImageExporter.validateSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight,
                                           width: size.width, height: size.height, algorithm: algorithm)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
