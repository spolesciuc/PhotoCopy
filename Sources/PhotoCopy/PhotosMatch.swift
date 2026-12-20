import Foundation
import Photos
import CryptoKit
import PhotoCore

// A Photos match is an independent, explicit action. A USB pathname or a
// matching filename alone is never enough to select an asset for deletion.
struct PhotosMatch {
    let localID: String
    let modified: Date
    let sourceID: String
    let digest: Data

    private static func candidate(for item: Media) throws -> (PHAsset, PHAssetResource) {
        guard let date = item.date, item.kind == .video || item.kind == .photo else {
            throw CopyProblem(tr("candidateDate"))
        }
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = .typeUserLibrary
        options.includeAllBurstAssets = true
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@ AND mediaType == %d",
            date.addingTimeInterval(-2) as NSDate, date.addingTimeInterval(2) as NSDate,
            item.kind == .video ? PHAssetMediaType.video.rawValue : PHAssetMediaType.image.rawValue)
        let assets = PHAsset.fetchAssets(with: options)
        var matches = [(PHAsset, PHAssetResource)]()
        for i in 0..<assets.count {
            let asset = assets.object(at: i)
            let resources = PHAssetResource.assetResources(for: asset)
            guard asset.burstIdentifier == nil, !asset.mediaSubtypes.contains(.photoLive),
                  resources.count == 1, let resource = resources.first,
                  resource.type == (item.kind == .video ? .video : .photo),
                  resource.originalFilename == item.name else { continue }
            matches.append((asset,resource))
        }
        guard matches.count == 1, let match = matches.first, match.0.canPerform(.delete) else {
            throw CopyProblem(tr("noPhotosCandidate"))
        }
        return match
    }

    static func find(_ item: Media, folder: URL) async throws -> PhotosMatch {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard access == .authorized || access == .limited else { throw CopyProblem(tr("libraryDenied")) }
        let (asset, resource) = try candidate(for: item)
        guard let modified = asset.modificationDate else { throw CopyProblem(tr("unknownModified")) }
        let expected = try await Archive.verifiedDigest(item, folder: folder)
        let actual = try await ResourceDigest().run(resource)
        guard actual == expected else { throw CopyProblem(tr("photosContentMismatch")) }
        return PhotosMatch(localID: asset.localIdentifier, modified: modified, sourceID: item.id, digest: expected)
    }

    func removeConfirmed(_ item: Media, folder: URL, confirmed: Bool) async throws {
        guard confirmed, item.id == sourceID else { throw CancellationError() }
        let (asset,resource) = try Self.candidate(for: item)
        guard asset.localIdentifier == localID, asset.modificationDate == modified,
              try await ResourceDigest().run(resource) == digest,
              try await Archive.verifiedDigest(item, folder: folder) == digest else {
            throw CopyProblem(tr("copyChanged"))
        }
        try Task.checkCancellation()
        let (current,_) = try Self.candidate(for: item)
        guard current.localIdentifier == localID, current.modificationDate == modified else {
            throw CopyProblem(tr("libraryChanged"))
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets([current] as NSArray)
        }
    }
}

// PhotoKit delivers one resource's chunks serially. Stream the digest rather
// than allocating the entire movie or creating another multi-GB file.
private final class ResourceDigest: @unchecked Sendable {
    private var hasher = SHA256()
    private let lock = NSLock()
    private var request: PHAssetResourceDataRequestID?
    private var cancelled = false
    private let manager = PHAssetResourceManager.default()
    private func stop() {
        let token = lock.withLock { cancelled = true; return request }
        if let token { manager.cancelDataRequest(token) }
    }
    func run(_ resource: PHAssetResource) async throws -> Data {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        return try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let token = manager.requestData(for: resource, options: options) { [self] chunk in
                    hasher.update(data: chunk)
                } completionHandler: { [self] error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: Data(hasher.finalize())) }
                }
                if lock.withLock({ request = token; return cancelled }) { manager.cancelDataRequest(token) }
            }
        }, onCancel: { self.stop() })
    }
}
