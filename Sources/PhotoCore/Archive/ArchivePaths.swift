import Foundation
import CryptoKit

enum ArchivePaths {
    static func root(_ folder: URL) -> URL {
        folder.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func key(_ id: String, ordinal: Int = 0) -> String {
        Data(SHA256.hash(data: Data("\(ordinal):\(id)".utf8))).base64EncodedString()
    }

    static func safeName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?*<>|\"").union(.controlCharacters)
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !cleaned.isEmpty else { return "IMG" }
        let ext = (cleaned as NSString).pathExtension
        var stem = (cleaned as NSString).deletingPathExtension
        while stem.utf8.count > 180 { stem.removeLast() }
        return (stem.isEmpty ? "IMG" : stem) + (ext.isEmpty || ext.utf8.count > 24 ? "" : "." + ext)
    }

    static func folders(for date: Date?) -> [String] {
        let period = PeriodCatalog.period(date)
        guard period != 0 else { return ["Без даты"] }
        return [String(format: "%04d", period / 100), String(format: "%02d", period % 100)]
    }

    static func savedURL(_ saved: CopyReceipt, root: URL, expected: Int64?) -> URL? {
        guard expected == nil || expected == saved.bytes,
              (2...3).contains(saved.path.count), saved.bytes > 0 else { return nil }
        var url = root
        for part in saved.path {
            guard part == Self.safeName(part) else { return nil }
            url.appendPathComponent(part)
        }
        guard url.resolvingSymlinksInPath().path == url.path,
              (try? ArchiveFile.regularSize(url)) == saved.bytes else { return nil }
        return url
    }
}
