import Foundation

enum SortField: String, CaseIterable, Identifiable, Sendable {
    case name
    case dateModified
    case dateCreated
    case fileSize
    case fileType

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .name: return "Name"
        case .dateModified: return "Modified"
        case .dateCreated: return "Created"
        case .fileSize: return "Size"
        case .fileType: return "Type"
        }
    }
}

enum SortDirection: String, Sendable {
    case ascending
    case descending

    var toggled: SortDirection {
        self == .ascending ? .descending : .ascending
    }
}

struct PhotoSort: Equatable, Sendable {
    var field: SortField = .name
    var direction: SortDirection = .ascending

    private struct SortEntry {
        let url: URL
        let name: String
        let dateModified: Date
        let dateCreated: Date
        let fileSize: Int
        let fileType: String
    }

    func sorted(_ urls: [URL]) -> [URL] {
        let ascending = direction == .ascending

        if field == .name {
            return urls.sorted { lhs, rhs in
                let cmp = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
                return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }.map(\.standardizedFileURL)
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
                url: url.standardizedFileURL,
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
}
