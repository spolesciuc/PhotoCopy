import Foundation
import Darwin

struct CopyReceipt: Codable {
    let key: String
    let path: [String]
    let bytes: Int64
    let digest: String
}

final class CopyJournal {
    enum Access {
        case read
        case write
    }

    static let filename = ".photocopy-v1.jsonl"
    private let handle: FileHandle
    private(set) var receipts: [String: CopyReceipt] = [:]

    init(folder: URL, access: Access) throws {
        let url = folder.appendingPathComponent(Self.filename)
        let flags: Int32 = access == .write ? O_RDWR | O_APPEND | O_CREAT : O_RDONLY
        let descriptor = open(url.path, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw CopyProblem(tr(access == .write ? "journalOpenError" : "noJournal"))
        }

        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            throw CopyProblem(tr("invalidJournal"))
        }
        guard flock(descriptor, (access == .write ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            throw CopyProblem(tr("lockedJournal"))
        }

        let decoder = JSONDecoder()
        if let contents = try handle.readToEnd(), !contents.isEmpty {
            for line in contents.split(separator: 10) {
                try Task.checkCancellation()
                if let receipt = try? decoder.decode(CopyReceipt.self, from: line) {
                    receipts[receipt.key] = receipt
                }
            }
            if access == .write && contents.last != 10 {
                try handle.write(contentsOf: Data([10]))
            }
        }
    }

    func append(_ receipt: CopyReceipt) throws {
        var data = try JSONEncoder().encode(receipt)
        data.append(10)
        try handle.write(contentsOf: data)
        receipts[receipt.key] = receipt
    }

    func synchronize() throws {
        try handle.synchronize()
    }
}
