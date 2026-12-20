import Foundation
import CryptoKit
import Darwin

// A receipt is appended only after a complete file is in place. A broken or
// missing receipt can cause an extra copy, never deletion of a user's file.
private struct Receipt: Codable {
    let key: String
    let path: [String]
    let bytes: Int64
    let digest: String
}

private let files = FileManager.default

private func regularSize(_ url: URL) throws -> Int64 {
    let values = try files.attributesOfItem(atPath: url.path)
    guard values[.type] as? FileAttributeType == .typeRegular,
          let size = values[.size] as? NSNumber else {
        throw CopyProblem(tr("notRegular"))
    }
    return size.int64Value
}

private func checksum(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var sha = SHA256()
    while let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty {
        try Task.checkCancellation()
        sha.update(data: block)
    }
    return Data(sha.finalize()).base64EncodedString()
}

private func ensureDirectory(_ url: URL) throws {
    if !files.fileExists(atPath: url.path) {
        try files.createDirectory(at: url, withIntermediateDirectories: false)
    }
    guard try files.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory else {
        throw CopyProblem(tr("linkedFolder"))
    }
}

private struct Destination {
    let root: URL
    let log: FileHandle
    var receipts: [String: Receipt] = [:]

    init(folder: URL) throws {
        root = folder.standardizedFileURL.resolvingSymlinksInPath()
        try ensureDirectory(root)
        let url = root.appendingPathComponent(".photocopy-v1.jsonl")
        let fd = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw CopyProblem(tr("journalOpenError")) }
        log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            throw CopyProblem(tr("invalidJournal"))
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw CopyProblem(tr("lockedJournal"))
        }
        let decoder = JSONDecoder()
        if let contents = try log.readToEnd(), !contents.isEmpty {
            for line in contents.split(separator: 10) {
                try Task.checkCancellation()
                if let receipt = try? decoder.decode(Receipt.self, from: line) {
                    receipts[receipt.key] = receipt
                }
            }
            // Separate a torn final record from the next successful transfer.
            if contents.last != 10 { try log.write(contentsOf: Data([10])) }
        }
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
        guard let date else { return [AppLanguage.ru.text("undated")] }
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        return [String(format: "%04d", components.year!), String(format: "%02d", components.month!)]
    }

    static func savedURL(_ saved: Receipt, root: URL, expected: Int64?) -> URL? {
        guard expected == nil || expected == saved.bytes,
              (2...3).contains(saved.path.count), saved.bytes > 0 else { return nil }
        var url = root
        for part in saved.path {
            guard part == Self.safeName(part) else { return nil }
            url.appendPathComponent(part)
        }
        guard url.resolvingSymlinksInPath().path == url.path,
              (try? regularSize(url)) == saved.bytes else { return nil }
        return url
    }

    func verified(_ key: String, expected: Int64?) throws -> Bool {
        guard let saved = receipts[key],
              let url = Self.savedURL(saved, root: root, expected: expected) else { return false }
        return try checksum(url) == saved.digest
    }

    mutating func save(_ file: URL, item: Media, key: String) throws -> Int64 {
        let bytes = try regularSize(file)
        guard bytes > 0, item.size == nil || item.size == bytes else {
            throw CopyProblem(tr("incompleteFile"))
        }
        let digest = try checksum(file)
        let path = Self.folders(for: item.date)
        var directory = root
        for part in path {
            directory.appendPathComponent(part, isDirectory: true)
            try ensureDirectory(directory)
        }
        if let date = item.date {
            try? files.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: file.path)
        }
        let name = Self.safeName(item.name)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var index = 1
        while true {
            try Task.checkCancellation()
            let candidate = index == 1 ? name : "\(stem) (\(index))" + (ext.isEmpty ? "" : "." + ext)
            let target = directory.appendingPathComponent(candidate)
            // The staging folder lives on the destination volume. RENAME_EXCL
            // commits atomically and refuses to replace even a dangling symlink.
            if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                let receipt = Receipt(key: key, path: path + [candidate], bytes: bytes, digest: digest)
                var data = try JSONEncoder().encode(receipt)
                data.append(10)
                try log.write(contentsOf: data)
                receipts[key] = receipt
                return bytes
            }
            let code = errno
            guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            index += 1
        }
    }
}

public enum Archive {
    private static func archiveKey(_ id: String, ordinal: Int) -> String {
        Data(SHA256.hash(data: Data("\(ordinal):\(id)".utf8))).base64EncodedString()
    }

    // Quick estimate for the space meter only. A transfer must still verify
    // the actual bytes before it can skip anything.
    public static func priorCopies(_ items: [Media], folder: URL) async -> Set<String> {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let log = root.appendingPathComponent(".photocopy-v1.jsonl")
        guard (try? regularSize(log)) != nil, let data = try? Data(contentsOf: log) else { return [] }
        let decoder = JSONDecoder()
        var receipts = [String: Receipt]()
        for line in data.split(separator: 10) {
            if Task.isCancelled { return [] }
            if let saved = try? decoder.decode(Receipt.self, from: line) { receipts[saved.key] = saved }
        }
        var result = Set<String>()
        var seen = Set<String>()
        for item in items {
            if Task.isCancelled { return [] }
            guard seen.insert(item.id).inserted else { result.remove(item.id); continue }
            if let saved = receipts[archiveKey(item.id, ordinal: 0)],
               Destination.savedURL(saved, root: root, expected: item.size) != nil { result.insert(item.id) }
        }
        return result
    }

    // Runs off the main actor. Only the source adapter needs to touch the device.
    public static func copy(_ items: [Media], to folder: URL,
                            update: @escaping @MainActor (CopyStatus) -> Void) async -> CopyReport {
        var report = CopyReport(total: items.count)
        var lastUpdate = Date.distantPast
        do {
            try Task.checkCancellation()
            var destination = try Destination(folder: folder)
            defer { try? destination.log.close() }
            var occurrences: [String: Int] = [:]
            for item in items {
                try Task.checkCancellation()
                report.status.name = item.name
                if Date().timeIntervalSince(lastUpdate) > 0.07 {
                    await update(report.status)
                    lastUpdate = Date()
                }
                let ordinal = occurrences[item.id, default: 0]
                occurrences[item.id] = ordinal + 1
                let key = archiveKey(item.id, ordinal: ordinal)
                if try destination.verified(key, expected: item.size) {
                    report.status.skipped += 1
                    continue
                }
                guard let disk = VolumeSpace.read(destination.root) else {
                    throw CopyProblem(tr("unavailableDrive"))
                }
                if disk.tooLarge(item) {
                    report.status.failures += 1
                    report.errors.append(tr("fatFileError", item.name))
                    continue
                }
                if let size = item.size, disk.free < disk.allocation(size) {
                    throw CopyProblem(tr("notEnoughSpace"))
                }
                let stage = destination.root.appendingPathComponent(".photocopy-\(UUID().uuidString)", isDirectory: true)
                try files.createDirectory(at: stage, withIntermediateDirectories: false)
                defer { try? files.removeItem(at: stage) }
                let temp = stage.appendingPathComponent(Destination.safeName(item.name))
                do {
                    try await item.download(temp)
                    try Task.checkCancellation()
                    report.status.bytes += try destination.save(temp, item: item, key: key)
                    report.status.copied += 1
                } catch {
                    if Task.isCancelled || error is CancellationError { throw CancellationError() }
                    let e = error as NSError
                    if (e.domain == NSCocoaErrorDomain && [NSFileWriteOutOfSpaceError, NSFileWriteVolumeReadOnlyError,
                        NSFileWriteNoPermissionError].contains(e.code)) ||
                        (e.domain == NSPOSIXErrorDomain && [ENOSPC, EROFS, EACCES, EIO, ENOTSUP].contains(Int32(e.code))) {
                        throw error
                    }
                    report.status.failures += 1
                    report.errors.append("\(item.name) — \(error.localizedDescription)")
                }
            }
            try destination.log.synchronize()
        } catch is CancellationError {
            report.stopped = true
        } catch {
            report.fatal = error.localizedDescription
        }
        return report
    }
}

extension Archive {
    // Single-item inspection uses only an exact receipt from a successful
    // import. A temporary preview never constitutes a backup.
    public static func checkedCopy(_ media: Media, in folder: URL) async throws -> URL {
        try await checkedReceipt(media, in: folder).0
    }

    public static func verifiedDigest(_ item: Media, folder: URL) async throws -> Data {
        try await checkedReceipt(item, in: folder).1
    }

    private static func checkedReceipt(_ media: Media, in folder: URL) async throws -> (URL,Data) {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let log = root.appendingPathComponent(".photocopy-v1.jsonl")
        guard (try? regularSize(log)) != nil else { throw CopyProblem(tr("noJournal")) }
        let data = try Data(contentsOf: log)
        let key = archiveKey(media.id, ordinal: 0)
        let decoder = JSONDecoder()
        for line in data.split(separator: 10).reversed() {
            try Task.checkCancellation()
            guard let receipt = try? decoder.decode(Receipt.self, from: line), receipt.key == key else { continue }
            guard let url = Destination.savedURL(receipt, root: root, expected: media.size),
                  let bytes = Data(base64Encoded: receipt.digest), try checksum(url) == receipt.digest else {
                throw CopyProblem(tr("invalidCopy"))
            }
            return (url, bytes)
        }
        throw CopyProblem(tr("saveSeparate"))
    }

    public static func compare(_ media: Media, in folder: URL,
                               read: (Int64,Int64) async throws -> Data) async throws -> URL {
        let url = try await checkedCopy(media, in: folder)
        guard let size = media.size, size > 0 else { throw CopyProblem(tr("originalSize")) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while offset < size {
            try Task.checkCancellation()
            let length = min(size - offset, 2 * 1024 * 1024)
            let data = try await read(offset, length)
            guard !data.isEmpty, data.count <= length,
                  try handle.read(upToCount: data.count) == data else {
                throw CopyProblem(tr("mismatch"))
            }
            offset += Int64(data.count)
        }
        try Task.checkCancellation()
        guard try await checkedCopy(media, in: folder) == url else {
            throw CopyProblem(tr("copyPath"))
        }
        return url
    }
}
