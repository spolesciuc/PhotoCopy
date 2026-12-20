import Foundation
import CryptoKit

extension Archive {
    public static func checkedCopy(_ item: Media, in folder: URL) async throws -> URL {
        try checkedReceipt(item, folder: folder).url
    }

    public static func verifiedDigest(_ item: Media, folder: URL) async throws -> Data {
        try checkedReceipt(item, folder: folder).digest
    }

    private static func checkedReceipt(_ item: Media, folder: URL) throws -> (url: URL, digest: Data) {
        try Task.checkCancellation()
        let root = ArchivePaths.root(folder)
        let journal = try CopyJournal(folder: root, access: .read)
        guard let receipt = journal.receipts[ArchivePaths.key(item.id)] else {
            throw CopyProblem(tr("saveSeparate"))
        }
        guard let url = ArchivePaths.savedURL(receipt, root: root, expected: item.size),
              let digest = Data(base64Encoded: receipt.digest),
              try ArchiveFile.checksum(url) == receipt.digest else {
            throw CopyProblem(tr("invalidCopy"))
        }
        return (url, digest)
    }

    public static func compare(_ item: Media, in folder: URL,
                               read: (Int64, Int64) async throws -> Data) async throws -> URL {
        let originalReceipt = try checkedReceipt(item, folder: folder)
        guard let size = item.size, size > 0 else { throw CopyProblem(tr("originalSize")) }
        let handle = try FileHandle(forReadingFrom: originalReceipt.url)
        defer { try? handle.close() }

        var offset: Int64 = 0
        var sourceDigest = SHA256()
        while offset < size {
            try Task.checkCancellation()
            let length = min(size - offset, 2 * 1024 * 1024)
            let data = try await read(offset, length)
            guard !data.isEmpty, data.count <= length,
                  try handle.read(upToCount: data.count) == data else {
                throw CopyProblem(tr("mismatch"))
            }
            sourceDigest.update(data: data)
            offset += Int64(data.count)
        }
        guard Data(sourceDigest.finalize()) == originalReceipt.digest else {
            throw CopyProblem(tr("mismatch"))
        }

        let finalReceipt = try checkedReceipt(item, folder: folder)
        guard finalReceipt.url == originalReceipt.url else { throw CopyProblem(tr("copyPath")) }
        guard finalReceipt.digest == originalReceipt.digest else { throw CopyProblem(tr("invalidCopy")) }
        return finalReceipt.url
    }
}
