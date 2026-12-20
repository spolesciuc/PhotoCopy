import Foundation

public enum MediaFilter: CaseIterable {
    case all, movies, photos

    public var title: String {
        switch self {
        case .all: return tr("all")
        case .movies: return tr("videos")
        case .photos: return tr("photos")
        }
    }
}

public struct LargeFileIndex {
    private let descending: [Media]
    public init(_ items: [Media]) {
        descending = items.filter { $0.kind != .companion && $0.size != nil }.sorted {
            if $0.size != $1.size { return ($0.size ?? 0) > ($1.size ?? 0) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public func results(minimum: Int64, type: MediaFilter, search: String) -> [Media] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return descending.filter { media in
            guard (media.size ?? 0) >= minimum else { return false }
            if type == .photos && media.kind != .photo { return false }
            if type == .movies && media.kind != .video && media.kind != .motion { return false }
            return query.isEmpty || media.name.localizedCaseInsensitiveContains(query)
        }
    }
}
