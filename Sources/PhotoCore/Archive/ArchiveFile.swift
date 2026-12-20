import Foundation
import CryptoKit
import Darwin

enum ArchiveFile {
    private static let files = FileManager.default

    static func regularSize(_ url: URL) throws -> Int64 {
        let values = try files.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == .typeRegular,
              let size = values[.size] as? NSNumber else {
            throw CopyProblem(tr("notRegular"))
        }
        return size.int64Value
    }

    static func checksum(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var sha = SHA256()
        while let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            sha.update(data: block)
        }
        return Data(sha.finalize()).base64EncodedString()
    }

    static func ensureDirectory(_ url: URL) throws {
        if !files.fileExists(atPath: url.path) {
            try files.createDirectory(at: url, withIntermediateDirectories: false)
        }
        guard try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CopyProblem(tr("linkedFolder"))
        }
    }
}
