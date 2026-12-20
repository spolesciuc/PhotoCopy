import AppKit
import AVKit
import Combine
import PhotoCore

enum ReviewAction: String, Identifiable {
    case phone, photos, check
    var id: String { rawValue }
}

struct Backup {
    let folder: URL
    let url: URL
}

@MainActor
final class FileInspection: ObservableObject {
    private let model: ImportModel
    private let records: [String: PhoneItem]
    private let index: LargeFileIndex
    @Published private(set) var results: [Media]
    @Published private(set) var selected: String?
    @Published var minimum: Int64 = 100_000_000
    @Published var type = MediaFilter.all
    @Published var query = ""
    private var stream: USBMovie?
    @Published private(set) var player: AVPlayer?
    private var temporary: URL?
    @Published var preview: URL?
    @Published private(set) var backups = [String: Backup]()
    @Published private(set) var match: PhotosMatch?
    @Published var action: ReviewAction?
    @Published private var operation: Task<Void, Never>?
    @Published private(set) var status = ""
    @Published private(set) var error = false
    @Published private(set) var deleting = false
    private var removed = Set<String>()
    private var closing = false
    var totalBytes: Int64 { results.reduce(0) { $0 + ($1.size ?? 0) } }
    var working: Bool { operation != nil }
    var current: PhoneItem? { selected.flatMap { records[$0] } }

    init(model: ImportModel, records: [String: PhoneItem], focus: String?) {
        self.model = model
        self.records = records
        let index = LargeFileIndex(records.values.map(\.item))
        self.index = index
        let visibleMinimum: Int64 = focus == nil ? 100_000_000 : 0
        minimum = visibleMinimum
        let results = index.results(minimum: visibleMinimum, type: .all, search: "")
        self.results = results
        selected = focus ?? results.first?.id
    }

    func filter() {
        guard !working else { return }
        results = index.results(minimum: minimum, type: type, search: query).filter { !removed.contains($0.id) }
        if !results.contains(where: { $0.id == selected }) {
            clearPreview()
            selected = results.first?.id
        }
    }

    private func clearPreview() {
        player?.pause()
        player?.replaceCurrentItem(with:nil)
        player = nil
        stream?.close()
        stream = nil
        preview = nil
        match = nil
        status = ""
        error = false
        if let temporary {
            try? FileManager.default.removeItem(at: temporary)
        }
        temporary = nil
    }

    private func run(_ text: String, destructive: Bool = false, body: @escaping @MainActor () async throws -> String) {
        guard !working, !closing, model.beginInspection() else { return }
        if destructive { deleting = true }
        status = text
        error = false
        operation = Task { @MainActor [self] in
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated,.idleSystemSleepDisabled],
                                                                  reason: tr("inspectionActivity"))
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                operation = nil
                model.finishInspection()
                deleting = false
                if closing { finishClosing() }
            }
            do { status = try await body() }
            catch is CancellationError { status = tr("stopped") }
            catch { self.error = true; status = error.localizedDescription }
        }
    }

    func open(_ record: PhoneItem) {
        guard !working, record.current, let length = record.item.size else { return }
        clearPreview()
        let item = record.item
        run(tr("opening", item.name)) { [self] in
            if let backup = backups[item.id] {
                preview = try await Archive.checkedCopy(item, in: backup.folder)
                return tr("openedBackup")
            }
            if item.kind != .photo {
                let movie = USBMovie(name: item.name, size: length, read: record.read)
                do {
                    guard try await movie.asset.load(.isPlayable) else {
                        throw CopyProblem(tr("unplayable"))
                    }
                    try Task.checkCancellation()
                } catch {
                    movie.close()
                    throw error
                }
                stream = movie
                player = AVPlayer(playerItem: AVPlayerItem(asset: movie.asset))
                return tr("playUSB")
            }
            let base = FileManager.default.temporaryDirectory
            guard let disk = VolumeSpace.read(base), length <= disk.budget else {
                throw CopyProblem(tr("previewSpace"))
            }
            let temp = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false,
                                                    attributes:[.posixPermissions: 0o700])
            let destination = temp.appendingPathComponent("preview").appendingPathExtension((item.name as NSString).pathExtension)
            do {
                try await item.download(destination)
                try Task.checkCancellation()
                temporary = temp
                preview = destination
            } catch {
                try? FileManager.default.removeItem(at: temp)
                throw error
            }
            return tr("temporaryPreview")
        }
    }

    func save(_ record: PhoneItem) {
        guard !working, record.current else { return }
        let item = record.item
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = tr("save")
        picker.message = tr("savePrompt", item.name)
        picker.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard picker.runModal() == .OK, let folder = picker.url, record.current else { return }
        guard let disk = VolumeSpace.read(folder), !disk.tooLarge(item) else {
            error = true
            status = tr("pickExFAT")
            return
        }
        clearPreview()
        run(tr("saving", item.name, fileSize(item.size ?? 0))) { [self] in
            let result = await Archive.copy([item], to: folder) { _ in }
            if result.stopped { throw CancellationError() }
            guard result.success else { throw CopyProblem(result.fatal ?? result.errors.first ?? tr("saveFailed")) }
            let url = try await Archive.checkedCopy(item, in: folder)
            backups[item.id] = Backup(folder: folder, url: url)
            return tr("verified")
        }
    }

    func select(_ id: String) {
        guard !working, selected != id else { return }
        clearPreview()
        selected = id
    }

    func cancel() {
        guard !deleting else { return }
        operation?.cancel()
    }

    func close() {
        closing = true
        if working {
            cancel()
        } else {
            finishClosing()
        }
    }

    private func finishClosing() {
        clearPreview()
        if !removed.isEmpty { model.refresh() }
    }

    func checkMatch(_ record: PhoneItem, backup: Backup) {
        guard current === record, record.current else { return }
        let item = record.item
        clearPreview()
        run(tr("checkingMatch")) {
            _ = try await Archive.compare(item, in: backup.folder, read: record.read)
            self.match = try await PhotosMatch.find(item, folder: backup.folder)
            return tr("matched")
        }
    }

    func delete(_ record: PhoneItem, backup: Backup, via request: ReviewAction) {
        guard request != .check, current === record, record.current,
              model.phoneRecords[record.item.id] === record else { return }

        let item = record.item
        let verifiedMatch = match
        clearPreview()
        run(tr("verifyingDeletion"), destructive: true) {
            switch request {
            case .photos:
                guard let verifiedMatch else { throw CopyProblem(tr("matchAgain")) }
                _ = try await Archive.compare(item, in: backup.folder, read: record.read)
                try await verifiedMatch.removeConfirmed(item, folder: backup.folder, confirmed: true)
            case .phone:
                try await record.removeConfirmed(backup: backup.folder, confirmed: true)
            case .check:
                throw CancellationError()
            }
            self.removed.insert(item.id)
            self.results.removeAll { $0.id == item.id }
            self.selected = nil
            return tr(request == .photos ? "deletedPhotos" : "deletedPhone")
        }
    }

    var hasDeletedFiles: Bool { !removed.isEmpty }
}
