import AppKit
import CryptoKit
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
            UserDefaults.standard.set(videos, forKey: "includeMovies")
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
    private let usb = USBSource()
    @Published var inspectionBusy = false { didSet { usb.copying = inspectionBusy } }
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
        let prefs = UserDefaults.standard
        let fallback = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoCopy", isDirectory: true)
        // Keep the previous default when upgrading an existing archive.
        let legacy = fallback.deletingLastPathComponent().appendingPathComponent(AppLanguage.ru.text("appTitle"))
        destination = prefs.url(forKey: "targetFolder") ??
            (FileManager.default.fileExists(atPath: legacy.path) ? legacy : fallback)
        videos = prefs.object(forKey: "includeMovies") as? Bool ?? true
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
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        if key != collection {
            collection = key
            chosen = Set(UserDefaults.standard.array(forKey: "months-" + key) as? [Int] ?? [])
            previousBatch = Set(UserDefaults.standard.array(forKey: "last-" + key) as? [Int] ?? [])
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
              FileManager.default.fileExists(atPath: destination.appendingPathComponent(".photocopy-v1.jsonl").path) else { return }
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
        UserDefaults.standard.set(Array(chosen), forKey: "months-" + collection)
        showPeriods = false
    }

    func refresh() {
        guard !busy else { return }
        report = nil
        usb.start()
    }

    func pickDirectory() {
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
            UserDefaults.standard.set(url, forKey: "targetFolder")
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
        if busy { stopCopy(); return }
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
        progress = CopyStatus(total: items.count)
        usb.copying = true
        copyTask = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                  reason: tr("copyActivity"))
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let result = await Archive.copy(items, to: destination) { [weak self] status in
                self?.progress = status
            }
            if result.success {
                previousBatch = periods
                UserDefaults.standard.set(Array(periods), forKey: "last-" + collection)
            }
            report = result
            progress = nil
            stopping = false
            usb.copying = false
            copyTask = nil
            checkReceipts()
        }
    }

    func stopCopy() {
        stopping = true
        copyTask?.cancel()
    }

    func reveal() {
        NSWorkspace.shared.open(destination)
    }
}
