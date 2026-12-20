@preconcurrency import ImageCaptureCore
import PhotoCore
import Foundation

@MainActor
struct PhoneCatalog {
    private struct Entry {
        let file: ICCameraFile
        let name: String
        let kind: Media.Kind
        let parent: String
        let keys: [String]
    }

    let items: [Media]
    let records: [String: PhoneItem]

    static func read(_ camera: ICCameraDevice,
                     download: @escaping @MainActor (ICCameraFile, URL) async throws -> Void) async throws -> Self {
        var all = (camera.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        var seen = Set<ObjectIdentifier>()
        var entries: [Entry] = []
        var photos = PhotoPairs()
        let deviceID = camera.persistentIDString ?? camera.uuidString ?? camera.name ?? "iPhone"
        var i = 0
        while i < all.count {
            if i % 128 == 0 {
                await Task.yield()
                try Task.checkCancellation()
            }
            let file = all[i]
            i += 1
            guard seen.insert(ObjectIdentifier(file)).inserted else { continue }
            if let raw = file.pairedRawImage { all.append(raw) }
            all.append(contentsOf: (file.sidecarFiles ?? []).compactMap { $0 as? ICCameraFile })
            let name = file.name ?? file.originalFilename ?? "IMG_\(file.ptpObjectHandle)"
            guard let kind = Media.classify(name: name, uti: file.uti, raw: file.isRaw) else { continue }
            let parent = file.parentFolder?.name ?? ""
            let keys = PhotoPairs.identifiers(for: name, in: parent, groups: [file.groupUUID, file.relatedUUID])
            if kind == .photo {
                photos.add(keys, date: file.exifCreationDate ?? file.creationDate ?? file.fileCreationDate)
            }
            entries.append(Entry(file: file, name: name, kind: kind, parent: parent, keys: keys))
        }
        var result: [Media] = []
        var mapped = [String: PhoneItem]()
        var ambiguous = Set<String>()
        for (index, entry) in entries.enumerated() {
            if index % 128 == 0 {
                await Task.yield()
                try Task.checkCancellation()
            }
            let (file, name, kind, parent, keys) = (entry.file, entry.name, entry.kind, entry.parent, entry.keys)
            let capture = file.exifCreationDate ?? file.creationDate ?? file.fileCreationDate
            guard let (resolved, date) = photos.resolve(kind, ids: keys, date: capture) else { continue }
            let modified = file.fileModificationDate ?? file.modificationDate
            let id = ["usb", deviceID, parent, name, file.originatingAssetID ?? "",
                      String(file.fileSize), String(date?.timeIntervalSince1970 ?? 0),
                      String(modified?.timeIntervalSince1970 ?? 0)].joined(separator: "\u{1F}")
            let media = Media(id: id, name: name, date: date, size: file.fileSize,
                                kind: resolved) { url in
                try await download(file, url)
            }
            result.append(media)
            if mapped[id] != nil { ambiguous.insert(id) }
            mapped[id] = PhoneItem(media, file: file, camera: camera)
        }
        for id in ambiguous { mapped.removeValue(forKey: id) }
        return Self(items: result, records: mapped)
    }
}
