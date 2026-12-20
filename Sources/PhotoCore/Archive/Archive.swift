import Foundation
import Darwin

public enum Archive {
    public static func hasJournal(in folder: URL) -> Bool {
        let path = folder.appendingPathComponent(CopyJournal.filename).path
        return FileManager.default.fileExists(atPath: path)
    }

    public static func priorCopies(_ items: [Media], folder: URL) async -> Set<String> {
        let root = ArchivePaths.root(folder)
        guard let journal = try? CopyJournal(folder: root, access: .read) else { return [] }
        var result = Set<String>()
        var seen = Set<String>()
        for item in items {
            if Task.isCancelled { return [] }
            guard seen.insert(item.id).inserted else {
                result.remove(item.id)
                continue
            }
            if let receipt = journal.receipts[ArchivePaths.key(item.id)],
               ArchivePaths.savedURL(receipt, root: root, expected: item.size) != nil {
                result.insert(item.id)
            }
        }
        return result
    }

    public static func copy(_ items: [Media], to folder: URL,
                            update: @escaping @MainActor (CopyStatus) -> Void) async -> CopyReport {
        var report = CopyReport(total: items.count)
        var lastUpdate = Date.distantPast
        do {
            try Task.checkCancellation()
            let destination = try ArchiveDestination(folder: folder)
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
                let key = ArchivePaths.key(item.id, ordinal: ordinal)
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
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: stage) }
                let temp = stage.appendingPathComponent(ArchivePaths.safeName(item.name))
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
            try destination.journal.synchronize()
        } catch is CancellationError {
            report.stopped = true
        } catch {
            report.fatal = error.localizedDescription
        }
        return report
    }
}
