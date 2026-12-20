import Foundation
@preconcurrency import ImageCaptureCore
import PhotoCore

enum SourceState {
    case waiting, locked, scanning(Int), ready([Media], Bool), failed(String?)
}

@MainActor
final class USBSource: NSObject, @preconcurrency ICDeviceBrowserDelegate, @preconcurrency ICCameraDeviceDelegate {
    var changed: (SourceState) -> Void = { _ in }
    private var browser: ICDeviceBrowser?
    private(set) var phone: ICCameraDevice?
    private var scan: Task<Void, Never>?
    private var transfer: USBTransfer?
    private var hasCatalog = false
    private var reload: Task<Void, Never>?
    var copying = false
    private(set) var records = [String: PhoneItem]()

    func start() {
        stop()
        changed(.waiting)
        let browser = ICDeviceBrowser()
        self.browser = browser
        browser.delegate = self
        let raw = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        if let mask = ICDeviceTypeMask(rawValue: raw) { browser.browsedDeviceTypeMask = mask }
        browser.start()
    }

    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        detach()
    }

    private func detach() {
        records.removeAll()
        scan?.cancel()
        reload?.cancel()
        transfer?.cancel()
        hasCatalog = false
        phone?.delegate = nil
        if phone?.hasOpenSession == true { phone?.requestCloseSession() }
        phone = nil
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard browser === self.browser, phone == nil, let camera = device as? ICCameraDevice,
              !camera.isRemote, camera.mountPoint == nil,
              camera.productKind == "iPhone" || camera.name?.localizedCaseInsensitiveContains("iphone") == true ||
              (camera.usbVendorID == 0x05ac && camera.productKind != "iPad" && camera.productKind != "iPod")
        else { return }
        phone = camera
        camera.delegate = self
        preferOriginals(camera)
        changed(camera.isAccessRestrictedAppleDevice ? .locked : .scanning(0))
        camera.requestOpenSession()
    }

    private func preferOriginals(_ camera: ICCameraDevice) {
        if camera.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue),
           camera.mediaPresentation != .originalAssets {
            camera.mediaPresentation = .originalAssets
        }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        didRemove(device)
    }

    func didRemove(_ device: ICDevice) {
        guard device === phone else { return }
        detach()
        changed(.waiting)
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        guard let camera = phone, camera === device else { return }
        if camera.isAccessRestrictedAppleDevice {
            changed(.locked)
        } else if let error {
            changed(.failed(error.localizedDescription))
        } else {
            preferOriginals(camera)
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        guard device === phone else { return }
        detach()
        changed(.failed(error?.localizedDescription))
    }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        guard device === phone else { return }
        hasCatalog = false
        records.removeAll()
        scan?.cancel()
        reload?.cancel()
        transfer?.cancel()
        changed(.locked)
    }

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        guard device === phone else { return }
        changed(.scanning(0))
        if !device.hasOpenSession { device.requestOpenSession() }
        else if phone?.contentCatalogPercentCompleted == 100, let phone { refreshCatalog(phone) }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        guard device === phone else { return }
        if device.isAccessRestrictedAppleDevice { changed(.locked); return }
        refreshCatalog(device)
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        guard camera === phone, !camera.isAccessRestrictedAppleDevice, !copying else { return }
        if hasCatalog { scheduleRefresh(camera) }
        else { changed(.scanning(Int(camera.contentCatalogPercentCompleted))) }
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) { scheduleRefresh(camera) }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) { scheduleRefresh(camera) }
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        if camera === phone && !copying { preferOriginals(camera) }
    }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool { false }
    func cameraDevice(_ camera: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool { false }

    private func scheduleRefresh(_ camera: ICCameraDevice) {
        guard camera === phone, hasCatalog, !copying else { return }
        reload?.cancel()
        reload = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !copying, camera === phone else { return }
            refreshCatalog(camera)
        }
    }

    private func refreshCatalog(_ camera: ICCameraDevice) {
        guard !copying else { return }
        hasCatalog = true
        scan?.cancel()
        scan = Task {
            changed(.scanning(100))
            var all = (camera.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
            var seen = Set<ObjectIdentifier>()
            var entries: [(ICCameraFile, String, Media.Kind, String, [String])] = []
            var photos = PhotoPairs()
            let deviceID = camera.persistentIDString ?? camera.uuidString ?? camera.name ?? "iPhone"
            var i = 0
            while i < all.count {
                if i % 128 == 0 {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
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
                entries.append((file, name, kind, parent, keys))
            }
            var result: [Media] = []
            var mapped = [String: PhoneItem]()
            var ambiguous = Set<String>()
            for (index, entry) in entries.enumerated() {
                if index % 128 == 0 {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                }
                let (file, name, kind, parent, keys) = entry
                let capture = file.exifCreationDate ?? file.creationDate ?? file.fileCreationDate
                guard let (resolved, date) = photos.resolve(kind, ids: keys, date: capture) else { continue }
                let modified = file.fileModificationDate ?? file.modificationDate
                let id = ["usb", deviceID, parent, name, file.originatingAssetID ?? "",
                          String(file.fileSize), String(date?.timeIntervalSince1970 ?? 0),
                          String(modified?.timeIntervalSince1970 ?? 0)].joined(separator: "\u{1F}")
                let media = Media(id: id, name: name, date: date, size: file.fileSize,
                                    kind: resolved) { [weak self] url in
                    guard let self else { throw CancellationError() }
                    try await self.fetch(file, camera: camera, target: url)
                }
                result.append(media)
                if mapped[id] != nil { ambiguous.insert(id) }
                mapped[id] = PhoneItem(media, file: file, camera: camera)
            }
            guard !Task.isCancelled, camera === phone else { return }
            for id in ambiguous { mapped.removeValue(forKey: id) }
            records = mapped
            changed(.ready(result, camera.iCloudPhotosEnabled))
        }
    }

    private func fetch(_ file: ICCameraFile, camera: ICCameraDevice, target: URL) async throws {
        guard camera === phone, camera.hasOpenSession else { throw CancellationError() }
        let request = USBTransfer()
        transfer = request
        defer { transfer = nil }
        try await request.run(file, target: target)
    }
}

// The phone may be disconnected before Image Capture sends its completion.
// Take the continuation only once, including when a callback arrives late.
@MainActor
private final class USBTransfer {
    var progress: Progress?
    var continuation: CheckedContinuation<Void, Error>?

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
                        guard let self, let continuation = self.continuation else { return }
                        self.continuation = nil
                        do {
                            if let error { throw error }
                            if !FileManager.default.fileExists(atPath: target.path), let saved {
                                let name = (saved as NSString).lastPathComponent
                                guard !name.isEmpty && name != "." && name != ".." else {
                                    throw CopyProblem(tr("unknownName"))
                                }
                                let actual = target.deletingLastPathComponent().appendingPathComponent(name)
                                try FileManager.default.moveItem(at: actual, to: target)
                            }
                            continuation.resume()
                        } catch { continuation.resume(throwing: error) }
                    }
                }
            }
        }, onCancel: { Task { @MainActor in self.cancel() } })
    }

    func cancel() {
        progress?.cancel()
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }
}
