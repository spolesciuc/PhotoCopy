import SwiftUI
import AVKit
import QuickLook
import PhotoCore

struct LargeFilesButton: View {
    @ObservedObject var model: ImportModel
    @State private var showing = false
    var focus: String? = nil

    var body: some View {
        Button { showing = true } label: {
            Label(focus == nil ? tr("largeFiles") : tr("findFile"), systemImage: "magnifyingglass")
        }
        .controlSize(.regular)
        .disabled(!model.hasUSBFiles || model.busy)
        .sheet(isPresented: $showing) {
            LargeBrowser(model: model, records: model.phoneRecords, focus: focus)
        }
    }
}

private enum ReviewAction: String, Identifiable {
    case phone, photos, check
    var id: String { rawValue }
}

private struct Backup {
    let folder: URL
    let url: URL
}

@MainActor private struct LargeBrowser: View {
    @ObservedObject var model: ImportModel
    @Environment(\.dismiss) var dismiss
    let records: [String: PhoneItem]
    let index: LargeFileIndex
    @State private var results: [Media]
    @State private var selected: String?
    @State private var minimum: Int64 = 100_000_000
    @State private var type = MediaFilter.all
    @State private var query = ""
    @State private var stream: USBMovie?
    @State private var player: AVPlayer?
    @State private var temporary: URL?
    @State private var preview: URL?
    @State private var backups = [String: Backup]()
    @State private var match: PhotosMatch?
    @State private var action: ReviewAction?
    @State private var operation: Task<Void, Never>?
    @State private var status = ""
    @State private var error = false
    @State private var deleting = false
    @State private var refreshOnExit = false
    private var working: Bool { operation != nil }
    private var current: PhoneItem? { selected.flatMap { records[$0] } }
    private let rust = Color(rgb: 0xA23F25)

    init(model: ImportModel, records: [String: PhoneItem], focus: String?) {
        self.model = model
        self.records = records
        let index = LargeFileIndex(records.values.map(\.item))
        self.index = index
        let results = index.results(minimum: 100_000_000, type: .all, search: "")
        _results = State(initialValue: results)
        _selected = State(initialValue: focus ?? results.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("largeFiles")).font(.system(size: 23, weight: .bold, design: .rounded))
                Spacer()
                Text(tr("fileCount", results.count) + fileSize(results.reduce(0) { $0 + ($1.size ?? 0) }))
                    .fontWeight(.medium).foregroundStyle(Color.pine)
            }
            HStack(spacing: 12) {
                TextField(tr("fileName"), text: $query).textFieldStyle(.roundedBorder)
                Picker(tr("type"), selection: $type) {
                    ForEach(MediaFilter.allCases, id: \.self) { value in Text(value.title).tag(value) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
                Picker(tr("size"), selection: $minimum) {
                    Text(tr("anySize")).tag(Int64(0))
                    ForEach([10,50,100,500,1000,2000,4000], id: \.self) { size in
                        Text(tr("minimum") + fileSize(Int64(size) * 1_000_000)).tag(Int64(size) * 1_000_000)
                    }
                }.labelsHidden().frame(width: 162)
            }.disabled(working)
            .onChange(of: query) { filter() }.onChange(of: type) { filter() }.onChange(of: minimum) { filter() }

            HStack(alignment: .top, spacing: 16) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results, id: \.id) { item in
                                entry(item)
                            }
                        }.padding(5)
                    }
                    .onChange(of: selected) { _, key in if let key { proxy.scrollTo(key) } }
                    .overlay { if results.isEmpty { Text(tr("noMatches")).foregroundStyle(Color.muted) } }
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .frame(width: 309)
                    .disabled(working)
                }
                VStack(alignment: .leading, spacing: 10) {
                    if let record = current {
                        if model.phoneRecords[record.item.id] === record && record.current {
                            details(record)
                        } else {
                            Text(tr("sessionChanged"))
                        }
                    } else {
                        Text(tr("adjustFilter")).foregroundStyle(Color.muted)
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if working { ProgressView().controlSize(.small) }
                Text(status.isEmpty ? tr("allMonths") : status)
                    .foregroundStyle(error ? rust : Color.muted).font(.system(size: 12))
                    .lineLimit(3).textSelection(.enabled)
                Spacer()
                if working {
                    if !deleting { Button(tr("stop")) { operation?.cancel() } }
                } else {
                    Button(tr("close")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }.frame(minHeight: 38)
        }
        .padding(20).frame(width: 804, height: 616).background(Color.paper)
        .foregroundStyle(Color.ink).font(.system(size: 13)).tint(Color.pine)
        .environment(\.colorScheme,.light)
        .interactiveDismissDisabled(working)
        .quickLookPreview($preview)
        .alert(item: $action) { alert($0) }
        .onDisappear {
            operation?.cancel()
            clearPreview()
            if refreshOnExit { model.refresh() }
        }
    }

    private func entry(_ media: Media) -> some View {
        let active = selected == media.id
        let movie = media.kind == .video || media.kind == .motion
        return Button {
            guard !working, selected != media.id else { return }
            clearPreview()
            selected = media.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: movie ? "film" : "photo").foregroundStyle(Color.pine).frame(width: 23)
                VStack(alignment: .leading, spacing: 4) {
                    Text(media.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(date(media)).font(.system(size: 11)).foregroundStyle(Color.muted)
                }
                Spacer()
                Text(fileSize(media.size ?? 0)).monospacedDigit().font(.system(size: 12, weight: .semibold))
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Color.mint : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func date(_ item: Media) -> String {
        guard let date = item.date else { return tr("undated") }
        return date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(model.language.locale))
    }

    @ViewBuilder private func details(_ record: PhoneItem) -> some View {
        let item = record.item
        let backup = backups[item.id]
        let block = record.deletionBlock
        let movie = item.kind != .photo
        let label = item.kind == .motion ? "Live Photo" : movie ? tr("oneVideo") : tr("onePhoto")
        Text(item.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
            .truncationMode(.middle).textSelection(.enabled)
        Text([label, fileSize(item.size ?? 0), record.resolution, record.duration].filter { !$0.isEmpty }
             .joined(separator: "  ·  ")).foregroundStyle(Color.muted).monospacedDigit()
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color(rgb: 0x152E2D))
            if let player {
                VideoPlayer(player: player).clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Button { open(record) } label: {
                    VStack(spacing: 9) {
                        Image(systemName: movie ? "play.circle" : "photo").font(.system(size: 36))
                        Text(movie ? tr("openVideo") : tr("openPhoto")).fontWeight(.medium)
                    }.foregroundStyle(.white).frame(maxWidth: .infinity,maxHeight: .infinity)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(working)
            }
        }.frame(height: 196)
        HStack {
            Text(date(item)).foregroundStyle(Color.muted)
            Spacer()
            Button(tr("copyName")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.name, forType: .string)
            }.buttonStyle(.link)
        }
        HStack {
            Button(tr("saveCopy")) { save(record) }.buttonStyle(.borderedProminent)
            if let backup {
                Button(tr("finder")) { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) }
            } else if (item.size ?? 0) > Int64(UInt32.max) {
                Text(tr("needsExFAT")).font(.caption).foregroundStyle(rust)
            }
        }.disabled(working)
        Divider()
        if let block {
            Text(block).font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            if item.kind != .motion && !refreshOnExit {
                if match?.sourceID == item.id {
                    Button(tr("deletePhotosPrompt"),role: .destructive) { action = .photos }
                        .disabled(working || backup == nil)
                } else {
                    Button(tr("checkPhotosPrompt")) { action = .check }
                        .disabled(working || backup == nil)
                }
            }
        } else {
            Button(tr("deletePhonePrompt"),role: .destructive) { action = .phone }
                .disabled(working || backup == nil)
        }
        if backup == nil {
            Text(tr("backupRequired")).font(.caption).foregroundStyle(Color.muted)
        }
    }

    private func filter() {
        guard !working else { return }
        results = index.results(minimum: minimum, type: type, search: query)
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
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
    }

    private func run(_ text: String, destructive: Bool = false, body: @escaping @MainActor () async throws -> String) {
        guard !working else { return }
        if destructive { deleting = true }
        model.inspectionBusy = true
        status = text
        error = false
        operation = Task { @MainActor in
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated,.idleSystemSleepDisabled],
                                                                  reason: tr("inspectionActivity"))
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                operation = nil
                model.inspectionBusy = false
                deleting = false
            }
            do { status = try await body() }
            catch is CancellationError { status = tr("stopped") }
            catch { self.error = true; status = error.localizedDescription }
        }
    }

    private func open(_ record: PhoneItem) {
        guard record.current, let length = record.item.size else { return }
        clearPreview()
        let item = record.item
        run(tr("opening", item.name)) {
            if let backup = backups[item.id] {
                preview = try await Archive.checkedCopy(item, in: backup.folder)
                return tr("openedBackup")
            }
            if item.kind != .photo {
                let movie = USBMovie(name: item.name, size: length, read: record.read)
                guard try await movie.asset.load(.isPlayable) else {
                    movie.close()
                    throw CopyProblem(tr("unplayable"))
                }
                try Task.checkCancellation()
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

    private func save(_ record: PhoneItem) {
        let item = record.item
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = tr("save")
        picker.message = tr("savePrompt", item.name)
        picker.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard picker.runModal() == .OK, let folder = picker.url else { return }
        guard let disk = VolumeSpace.read(folder), !disk.tooLarge(item) else {
            error = true; status = tr("pickExFAT"); return
        }
        clearPreview()
        run(tr("saving", item.name, fileSize(item.size ?? 0))) {
            let result = await Archive.copy([item], to: folder) { _ in }
            if result.stopped { throw CancellationError() }
            guard result.success else { throw CopyProblem(result.fatal ?? result.errors.first ?? tr("saveFailed")) }
            let url = try await Archive.checkedCopy(item, in: folder)
            backups[item.id] = Backup(folder: folder, url: url)
            return tr("verified")
        }
    }

    private func alert(_ request: ReviewAction) -> Alert {
        guard let record = current, let backup = backups[record.item.id] else {
            return Alert(title: Text(tr("saveFirst")))
        }
        let item = record.item
        let description = "\(item.name) · \(fileSize(item.size ?? 0))\n\(date(item))"
        if request == .check {
            return Alert(title: Text(tr("matchPhotos")),
                message: Text(description + tr("photosAccess")),
                primaryButton: .default(Text(tr("verify"))) {
                    guard current === record else { return }
                    clearPreview()
                    run(tr("checkingMatch")) {
                        _ = try await Archive.compare(item, in: backup.folder, read: record.read)
                        match = try await PhotosMatch.find(item, folder: backup.folder)
                        return tr("matched")
                    }
                }, secondaryButton: .cancel(Text(tr("cancel"))))
        }
        let photos = request == .photos
        let title = photos ? tr("deletePhotosTitle") : tr("deletePhoneTitle")
        let warning = photos ? tr("deletePhotosWarning") : tr("deletePhoneWarning")
        return Alert(title: Text(title),
            message: Text(description + "\n\n" + warning + tr("icloudDeletion") + backup.url.path),
            primaryButton: .destructive(Text(photos ? tr("deletePhotos") : tr("deletePhone"))) {
                guard current === record, record.current, model.phoneRecords[item.id] === record else { return }
                let verifiedMatch = match
                clearPreview()
                run(tr("verifyingDeletion"), destructive: true) {
                    if photos {
                        guard let verifiedMatch else { throw CopyProblem(tr("matchAgain")) }
                        _ = try await Archive.compare(item, in: backup.folder, read: record.read)
                        try await verifiedMatch.removeConfirmed(item, folder: backup.folder, confirmed: true)
                    } else {
                        try await record.removeConfirmed(backup: backup.folder, confirmed: true)
                    }
                    refreshOnExit = true
                    results.removeAll { $0.id == item.id }
                    selected = nil
                    return photos ? tr("deletedPhotos") : tr("deletedPhone")
                }
            }, secondaryButton: .cancel(Text(tr("cancel"))))
    }
}
