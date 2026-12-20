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
        guard browser === self.browser else { return }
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
            do {
                let catalog = try await PhoneCatalog.read(camera) { [weak self, weak camera] file, target in
                    guard let self, let camera else { throw CancellationError() }
                    try await self.fetch(file, camera: camera, target: target)
                }
                guard !Task.isCancelled, camera === phone else { return }
                records = catalog.records
                changed(.ready(catalog.items, camera.iCloudPhotosEnabled))
            } catch is CancellationError {
                return
            } catch {
                if camera === phone { changed(.failed(error.localizedDescription)) }
            }
        }
    }

    private func fetch(_ file: ICCameraFile, camera: ICCameraDevice, target: URL) async throws {
        guard camera === phone, camera.hasOpenSession, !camera.isAccessRestrictedAppleDevice else {
            throw CancellationError()
        }
        guard transfer == nil else { throw CopyProblem(tr("transferInProgress")) }
        let request = USBTransfer()
        transfer = request
        defer { transfer = nil }
        try await request.run(file, target: target)
    }
}
