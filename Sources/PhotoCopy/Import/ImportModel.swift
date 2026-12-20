import AppKit
import PhotoCore

func fileSize(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .decimal, spellsOutZero: false).locale(AppLanguage.current.locale))
}

@MainActor
final class ImportModel: ObservableObject {
    @Published var language = AppLanguage.current {
        didSet { language.save() }
    }
    @Published private(set) var state: SourceState = .waiting
    @Published private(set) var destination: URL
    @Published var videos = true {
        didSet {
            preferences.saveVideoPreference(videos)
            refreshCatalog()
        }
    }
    @Published var progress: CopyStatus?
    @Published var report: CopyReport?
    @Published var stopping = false
    @Published var showErrors = false
    @Published var showPeriods = false
    @Published private(set) var checking = false
    @Published private(set) var disk: VolumeSpace?
    @Published private(set) var catalog = PeriodCatalog(items: [], disk: nil)
    @Published private(set) var chosen = Set<Int>()
    @Published private(set) var omitLarge = false
    @Published private(set) var previousBatch = Set<Int>()
    private var known = Set<String>()
    private var collection = ""
    private(set) var photoCount = 0
    private(set) var videoCount = 0
    private var totalBytes: Int64?
    var sizeText: String { totalBytes.map(fileSize) ?? "" }

    private let preferences = ImportPreferences()
    private let usb = USBSource()
    private var started = false
    @Published private(set) var inspectionBusy = false
    private var transferring: Bool { busy || inspectionBusy }
    var hasUSBFiles: Bool {
        if case .ready = state { return !usb.records.isEmpty }
        return false
    }
    var phoneRecords: [String:PhoneItem] { hasUSBFiles ? usb.records : [:] }
    private var receiptTask: Task<Void, Never>?
    private var copyTask: Task<Void, Never>?
    var deviceName: String { usb.phone?.name ?? "iPhone" }
    var busy: Bool { progress != nil }
    var available: String { disk.map { fileSize($0.free) + ($0.fat32 ? " · FAT32" : "") } ?? "" }
    var selected: PeriodStats { catalog.summary(chosen, omitLarge: omitLarge) }
    var blocked: Int { catalog.summary(chosen, omitLarge: false).oversized }
    var needsChoice: Bool {
        selected.files == 0 || selected.oversized > 0 || selected.required > (disk?.budget ?? 0)
    }
    var folderPath: String {
        (destination.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
    init() {
        destination = preferences.destination
        videos = preferences.videos
        usb.changed = { [weak self] next in
            guard let self else { return }
            if self.busy {
                switch next {
                case .waiting, .locked, .failed: self.stopCopy()
                default: return
                }
            }
            self.receive(next)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        checkSpace()
        usb.start()
    }

    private func receive(_ newState: SourceState) {
        state = newState
        receiptTask?.cancel()
        checking = false
        known.removeAll()
        guard case let .ready(items, _) = state else {
            showPeriods = false
            catalog = PeriodCatalog(items: [], disk: disk)
            return
        }
        let identity = usb.phone?.persistentIDString ?? usb.phone?.uuidString ?? deviceName
        let key = preferences.collectionKey(for: identity)
        if key != collection {
            collection = key
            chosen = preferences.selectedMonths(for: key)
            previousBatch = preferences.lastBatch(for: key)
            omitLarge = false
        }
        photoCount = items.lazy.filter { $0.kind == .photo }.count
        videoCount = items.lazy.filter { $0.kind == .video }.count
        checkReceipts()
    }

    private func checkReceipts() {
        receiptTask?.cancel()
        checking = false
        known.removeAll()
        checkSpace()
        refreshCatalog()
        guard case let .ready(items, _) = state,
              Archive.hasJournal(in: destination) else { return }
        checking = true
        receiptTask = Task {
            let existing = await Archive.priorCopies(items, folder: destination)
            guard !Task.isCancelled else { return }
            known = existing
            refreshCatalog()
            checking = false
        }
    }

    private func refreshCatalog() {
        guard case let .ready(items, _) = state else { return }
        let all = videos ? items : items.filter { $0.kind != .video }
        catalog = PeriodCatalog(items: all, disk: disk, existing: known)
        let total = catalog.summary(Set(catalog.months), omitLarge: false)
        totalBytes = total.unknown == 0 && total.files > 0 ? total.bytes : nil
        if disk?.fat32 != true { omitLarge = false }
    }

    func editPeriods() {
        checkSpace()
        refreshCatalog()
        showPeriods = true
    }

    func pick(_ months: Set<Int>, omitting: Bool) {
        chosen = months.intersection(catalog.months)
        omitLarge = omitting && disk?.fat32 == true
        preferences.saveSelection(chosen, for: collection)
        showPeriods = false
    }

    func refresh() {
        guard !transferring else { return }
        report = nil
        usb.start()
    }

    func pickDirectory() {
        guard !transferring else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = tr("choose")
        panel.message = tr("folderPrompt")
        panel.directoryURL = FileManager.default.fileExists(atPath: destination.path)
            ? destination : destination.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            destination = url
            preferences.saveDestination(url)
            omitLarge = false
            checkReceipts()
        }
    }

    private func checkSpace() {
        var url = destination
        if !FileManager.default.fileExists(atPath: url.path) {
            let parts = url.pathComponents
            if parts.starts(with: ["/", "Volumes"]) && parts.count <= 3 { disk = nil; return }
            url = url.deletingLastPathComponent()
        }
        disk = VolumeSpace.read(url)
    }

    func mainAction() {
        guard !inspectionBusy else { return }
        if busy {
            stopCopy()
            return
        }
        if let result = report {
            report = nil
            if result.success && !catalog.months.isEmpty {
                chosen = Set(catalog.months).subtracting(previousBatch)
                editPeriods()
            }
            return
        }
        guard !checking, !catalog.months.isEmpty else { return }
        checkSpace()
        refreshCatalog()
        guard disk != nil else { pickDirectory(); return }
        guard !needsChoice else { editPeriods(); return }
        let items = catalog.select(chosen, omitLarge: omitLarge)
        guard !items.isEmpty else { return }
        let periods = chosen.intersection(catalog.months)
        let batchCollection = collection
        let target = destination
        progress = CopyStatus(total: items.count)
        usb.copying = true
        copyTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                  reason: tr("copyActivity"))
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let result = await Archive.copy(items, to: target) { [weak self] status in
                self?.progress = status
            }
            if result.success {
                previousBatch = periods
                preferences.saveBatch(periods, for: batchCollection)
            }
            report = result
            progress = nil
            stopping = false
            usb.copying = false
            copyTask = nil
            checkReceipts()
        }
    }

    func beginInspection() -> Bool {
        guard !transferring else { return false }
        inspectionBusy = true
        usb.copying = true
        return true
    }

    func finishInspection() {
        inspectionBusy = false
        usb.copying = false
    }

    func stopCopy() {
        guard busy else { return }
        stopping = true
        copyTask?.cancel()
    }

    func reveal() {
        NSWorkspace.shared.open(destination)
    }
}
