import Foundation
@preconcurrency import ImageCaptureCore
import PhotoCore

@MainActor
final class USBTransfer {
    private var progress: Progress?
    private var continuation: CheckedContinuation<Void, Error>?

    func run(_ file: ICCameraFile, target: URL) async throws {
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let options: [ICDownloadOption: Any] = [
                    .downloadsDirectoryURL: target.deletingLastPathComponent(),
                    .saveAsFilename: target.lastPathComponent,
                    .overwrite: false, .deleteAfterSuccessfulDownload: false, .sidecarFiles: false
                ]
                progress = file.requestDownload(options: options) { [weak self] saved, error in
                    Task { @MainActor in
                        self?.complete(savedName: saved, error: error, target: target)
                    }
                }
            }
        }, onCancel: { Task { @MainActor in self.cancel() } })
    }

    private func complete(savedName: String?, error: Error?, target: URL) {
        guard let pending = continuation else { return }
        continuation = nil
        progress = nil

        do {
            if let error { throw error }
            try moveDownloadIfNeeded(savedName: savedName, target: target)
            pending.resume()
        } catch {
            pending.resume(throwing: error)
        }
    }

    private func moveDownloadIfNeeded(savedName: String?, target: URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: target.path) else { return }
        guard let savedName else { throw CopyProblem(tr("unknownName")) }

        let name = (savedName as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", name != "/" else {
            throw CopyProblem(tr("unknownName"))
        }
        let source = target.deletingLastPathComponent().appendingPathComponent(name)
        try files.moveItem(at: source, to: target)
    }

    func cancel() {
        let pending = continuation
        continuation = nil
        progress?.cancel()
        progress = nil
        pending?.resume(throwing: CancellationError())
    }
}
