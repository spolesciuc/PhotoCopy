import Foundation
import Darwin

struct ArchiveDestination {
    let root: URL
    let journal: CopyJournal

    init(folder: URL) throws {
        root = ArchivePaths.root(folder)
        try ArchiveFile.ensureDirectory(root)
        journal = try CopyJournal(folder: root, access: .write)
    }

    func verified(_ key: String, expected: Int64?) throws -> Bool {
        guard let receipt = journal.receipts[key],
              let url = ArchivePaths.savedURL(receipt, root: root, expected: expected) else { return false }
        return try ArchiveFile.checksum(url) == receipt.digest
    }

    func save(_ file: URL, item: Media, key: String) throws -> Int64 {
        let files = FileManager.default
        let bytes = try ArchiveFile.regularSize(file)
        guard bytes > 0, item.size == nil || item.size == bytes else {
            throw CopyProblem(tr("incompleteFile"))
        }
        let digest = try ArchiveFile.checksum(file)
        let path = ArchivePaths.folders(for: item.date)
        var directory = root
        for part in path {
            directory.appendPathComponent(part, isDirectory: true)
            try ArchiveFile.ensureDirectory(directory)
        }
        if let date = item.date {
            try? files.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: file.path)
        }
        let name = ArchivePaths.safeName(item.name)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var index = 1
        while true {
            try Task.checkCancellation()
            let candidate = index == 1 ? name : "\(stem) (\(index))" + (ext.isEmpty ? "" : "." + ext)
            let target = directory.appendingPathComponent(candidate)
            if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                try journal.append(CopyReceipt(key: key, path: path + [candidate], bytes: bytes, digest: digest))
                return bytes
            }
            let code = errno
            guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            index += 1
        }
    }
}
