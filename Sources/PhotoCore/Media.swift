import Foundation
import UniformTypeIdentifiers

public struct Media {
    public enum Kind { case photo, motion, companion, video }

    public let id: String
    public let name: String
    public let date: Date?
    public let size: Int64?
    public let kind: Kind
    public let download: (URL) async throws -> Void

    public init(id: String, name: String, date: Date?, size: Int64?, kind: Kind,
                download: @escaping (URL) async throws -> Void) {
        self.id = id
        self.name = name
        self.date = date
        self.size = size.flatMap { $0 > 0 ? $0 : nil }
        self.kind = kind
        self.download = download
    }

    public static func classify(name: String, uti: String?, raw: Bool = false) -> Kind? {
        let ext = (name as NSString).pathExtension.lowercased()
        let types = [uti.flatMap { UTType($0) }, UTType(filenameExtension: ext)].compactMap { $0 }
        if raw || types.contains(where: { $0.conforms(to: .image) }) ||
            ["heic", "heif", "hif", "avif", "dng", "jxl", "webp", "mpo"].contains(ext) {
            return .photo
        }
        if types.contains(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) }) ||
            ["mov", "mp4", "m4v", "avi", "3gp"].contains(ext) {
            return .video
        }
        if ["aae", "xmp"].contains(ext) { return .companion }
        return nil
    }
}

public struct CopyProblem: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public struct CopyStatus {
    public let total: Int
    public var name = ""
    public var copied = 0
    public var skipped = 0
    public var failures = 0
    public var bytes: Int64 = 0
    public var done: Int { copied + skipped + failures }
    public init(total: Int) { self.total = total }
}

public struct CopyReport {
    public var status: CopyStatus
    public var errors: [String] = []
    public var stopped = false
    public var fatal: String?
    public var success: Bool {
        !stopped && fatal == nil && errors.isEmpty && status.done == status.total
    }
    public init(total: Int) { status = CopyStatus(total: total) }
}

// Image Capture can present Live Photos as two independent files. Prefer the
// device's group identifier and fall back to a matching name in the same folder.
public struct PhotoPairs {
    private var dates: [String: Date] = [:]
    private var keys: Set<String> = []
    public init() {}

    public static func identifiers(for name: String, in folder: String, groups: [String?]) -> [String] {
        let base = (name as NSString).deletingPathExtension.lowercased()
        let ids = groups.compactMap { $0 }.filter { !$0.isEmpty }.map { "id:" + $0 }
        return ids + ["name:" + folder + "/" + base]
    }

    public mutating func add(_ ids: [String], date: Date?) {
        keys.formUnion(ids)
        if let date { for id in ids { dates[id] = date } }
    }

    public func resolve(_ kind: Media.Kind, ids: [String], date: Date?) -> (Media.Kind, Date?)? {
        if kind == .photo { return (.photo, date) }
        guard let key = ids.first(where: keys.contains) else {
            return kind == .companion ? nil : (kind, date)
        }
        return (kind == .video ? .motion : kind, dates[key] ?? date)
    }
}
