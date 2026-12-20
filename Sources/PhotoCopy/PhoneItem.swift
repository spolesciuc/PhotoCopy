import Foundation
import PhotoCore
@preconcurrency import ImageCaptureCore

// Image Capture callbacks may be late or missing if the phone disconnects.
// A late callback cannot finish a request twice or trigger another request.
@MainActor private final class DeviceReply<Value> {
    private var callback: CheckedContinuation<Value, Error>?
    private var timer: Task<Void,Never>?

    func wait(timeout: String, start: () -> Void) async throws -> Value {
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { completion in
                callback = completion
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    self?.finish(.failure(CopyProblem(timeout)))
                }
                start()
            }
        }, onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } })
    }

    func finish(_ result: Result<Value,Error>) {
        timer?.cancel()
        timer = nil
        let completion = callback
        callback = nil
        completion?.resume(with:result)
    }
}

@MainActor final class PhoneItem {
    let item: Media
    private let file: ICCameraFile
    private weak var camera: ICCameraDevice?
    private let handle: UInt32
    private let changed: Date?
    private let related: String?
    private var requested = false
    var resolution: String {
        file.width > 0 && file.height > 0 ? "\(file.width) × \(file.height)" : ""
    }
    var duration: String {
        guard file.duration.isFinite, file.duration > 0 && file.duration < 1e8 else { return "" }
        let seconds = Int(file.duration.rounded())
        return String(format:"%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }

    init(_ item: Media, file: ICCameraFile, camera: ICCameraDevice) {
        self.item = item
        self.file = file
        self.camera = camera
        handle = file.ptpObjectHandle
        changed = file.fileModificationDate ?? file.modificationDate
        related = file.relatedUUID
    }

    var current: Bool {
        guard let camera, camera.hasOpenSession, !camera.isAccessRestrictedAppleDevice else { return false }
        return handle == file.ptpObjectHandle && (file.name ?? file.originalFilename) == item.name &&
            file.fileSize == item.size && (file.fileModificationDate ?? file.modificationDate) == changed &&
            file.relatedUUID == related
    }

    func read(_ offset: Int64, _ length: Int64) async throws -> Data {
        try Task.checkCancellation()
        guard current, offset >= 0, length > 0, length <= file.fileSize - offset else {
            throw CopyProblem(tr("deviceChanged"))
        }
        let reply = DeviceReply<Data>()
        let data = try await reply.wait(timeout: tr("noReply")) {
            file.requestReadData(atOffset: offset, length: length) { data, error in
                Task { @MainActor in
                    if let error { reply.finish(.failure(error)) }
                    else if let data, !data.isEmpty { reply.finish(.success(data)) }
                    else { reply.finish(.failure(CopyProblem(tr("missingData")))) }
                }
            }
        }
        try Task.checkCancellation()
        return data
    }

    var deletionBlock: String? {
        guard !requested else { return tr("alreadyRequested") }
        guard current, let camera else { return tr("connectUnlock") }
        guard !camera.isLocked, !file.isLocked,
              camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanDeleteOneFile.rawValue) else {
            return tr("deletionUnavailable")
        }
        guard item.kind == .photo || item.kind == .video, file.groupUUID == nil, file.burstUUID == nil,
              (file.sidecarFiles ?? []).isEmpty, file.pairedRawImage == nil, handle != 0 else {
            return tr("deleteTogether")
        }
        let all = (camera.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        let name = (item.name as NSString).deletingPathExtension.lowercased()
        guard all.filter({ $0.ptpObjectHandle == handle }).count == 1, all.contains(where: { $0 === file }),
              !all.contains(where: { other in
                  guard file !== other else { return false }
                  if let related, !related.isEmpty, other.relatedUUID == related { return true }
                  return other.parentFolder === file.parentFolder &&
                    ((other.name ?? "") as NSString).deletingPathExtension.lowercased() == name
              }) else { return tr("ambiguousPhoneFile") }
        return nil
    }

    func removeConfirmed(backup: URL, confirmed: Bool) async throws {
        guard confirmed else { throw CancellationError() }
        if let reason = deletionBlock { throw CopyProblem(reason) }
        _ = try await Archive.compare(item, in: backup, read: read)
        try Task.checkCancellation()
        if let reason = deletionBlock { throw CopyProblem(reason) }
        guard let camera else { throw CopyProblem(tr("disconnected")) }
        let unknown = tr("unknownDeletion")
        let reply = DeviceReply<Void>()
        try await reply.wait(timeout: unknown) {
            requested = true
            _ = camera.requestDeleteFiles([file], deleteFailed: { _ in }) { [file] result, error in
                let ok = result[.successful]
                let success = error == nil && ok?.count == 1 && ok?.first === file && result[.failed]?.isEmpty != false
                Task { @MainActor in
                    reply.finish(success ? .success(()) : .failure(CopyProblem(unknown)))
                }
            }
        }
    }
}
