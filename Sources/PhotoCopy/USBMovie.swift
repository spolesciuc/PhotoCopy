import Foundation
import AVFoundation
import UniformTypeIdentifiers
import PhotoCore

// A private URL scheme lets AVFoundation request just the byte ranges needed
// for playback and seeking. No HTTP server or video file is created.
@MainActor
final class USBMovie: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    let asset: AVURLAsset
    private let size: Int64
    private let uti: String
    private let read: (Int64,Int64) async throws -> Data
    private var requests = [ObjectIdentifier: Task<Void,Never>]()

    init(name: String, size: Int64, read: @escaping (Int64,Int64) async throws -> Data) {
        let ext = (name as NSString).pathExtension
        uti = UTType(filenameExtension: ext)?.identifier ?? UTType.mpeg4Movie.identifier
        self.size = size
        self.read = read
        asset = AVURLAsset(url: URL(string: "photocopy://iphone/")!.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext))
        super.init()
        asset.resourceLoader.setDelegate(self, queue: .main)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = uti
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let target = request.dataRequest else {
            request.finishLoading()
            return true
        }
        let id = ObjectIdentifier(request)
        requests[id] = Task { [weak self, read, size] in
            defer { self?.requests[id] = nil }
            do {
                var offset = max(target.requestedOffset, target.currentOffset)
                let start = target.requestedOffset
                guard start >= 0, start <= size, target.requestedLength >= 0 else {
                    throw CopyProblem(tr("badVideoRange"))
                }
                let end = target.requestsAllDataToEndOfResource ? size :
                    start + min(Int64(target.requestedLength),size - start)
                while offset < end {
                    try Task.checkCancellation()
                    let length = min(1024 * 1024, end - offset)
                    let block = try await read(offset, length)
                    try Task.checkCancellation()
                    guard !block.isEmpty && block.count <= length else { throw CopyProblem(tr("shortVideo")) }
                    guard !request.isCancelled else { return }
                    target.respond(with: block)
                    offset += Int64(block.count)
                }
                if !request.isCancelled { request.finishLoading() }
            } catch {
                if !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    func close() {
        asset.cancelLoading()
        for task in requests.values { task.cancel() }
        requests.removeAll()
        asset.resourceLoader.setDelegate(nil, queue: nil)
    }
}
