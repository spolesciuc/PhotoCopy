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

@MainActor
private struct LargeBrowser: View {
    @ObservedObject var model: ImportModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var inspection: FileInspection
    private let rust = Color(rgb: 0xA23F25)

    init(model: ImportModel, records: [String: PhoneItem], focus: String?) {
        self.model = model
        _inspection = StateObject(wrappedValue: FileInspection(model: model, records: records, focus: focus))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            filters

            HStack(alignment: .top, spacing: 16) {
                fileList
                selectedFile
            }

            Divider()
            footer
        }
        .padding(20).frame(width: 804, height: 616).background(Color.paper)
        .foregroundStyle(Color.ink).font(.system(size: 13)).tint(Color.pine)
        .environment(\.colorScheme,.light)
        .interactiveDismissDisabled(inspection.working)
        .quickLookPreview($inspection.preview)
        .alert(item: $inspection.action) { alert($0) }
        .onDisappear {
            inspection.close()
        }
    }

    private var header: some View {
        HStack {
            Text(tr("largeFiles")).font(.system(size: 23, weight: .bold, design: .rounded))
            Spacer()
            Text(tr("fileCount", inspection.results.count) + fileSize(inspection.totalBytes))
                .fontWeight(.medium).foregroundStyle(Color.pine)
        }
    }

    private var filters: some View {
        HStack(spacing: 12) {
            TextField(tr("fileName"), text: $inspection.query).textFieldStyle(.roundedBorder)
            Picker(tr("type"), selection: $inspection.type) {
                ForEach(MediaFilter.allCases, id: \.self) { value in Text(value.title).tag(value) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 220)
            Picker(tr("size"), selection: $inspection.minimum) {
                Text(tr("anySize")).tag(Int64(0))
                ForEach([10,50,100,500,1000,2000,4000], id: \.self) { size in
                    Text(tr("minimum") + fileSize(Int64(size) * 1_000_000)).tag(Int64(size) * 1_000_000)
                }
            }.labelsHidden().frame(width: 162)
        }
        .disabled(inspection.working)
        .onChange(of: inspection.query) { inspection.filter() }
        .onChange(of: inspection.type) { inspection.filter() }
        .onChange(of: inspection.minimum) { inspection.filter() }

    }

    private var fileList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(inspection.results, id: \.id) { item in
                        entry(item)
                    }
                }.padding(5)
            }
            .onChange(of: inspection.selected) { _, key in if let key { proxy.scrollTo(key) } }
            .overlay { if inspection.results.isEmpty { Text(tr("noMatches")).foregroundStyle(Color.muted) } }
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
            .frame(width: 309)
            .disabled(inspection.working)
        }
    }

    private var selectedFile: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let record = inspection.current {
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

    private var footer: some View {
        HStack {
            if inspection.working { ProgressView().controlSize(.small) }
            Text(inspection.status.isEmpty ? tr("allMonths") : inspection.status)
                .foregroundStyle(inspection.error ? rust : Color.muted).font(.system(size: 12))
                .lineLimit(3).textSelection(.enabled)
            Spacer()
            if inspection.working {
                if !inspection.deleting { Button(tr("stop"), action: inspection.cancel) }
            } else {
                Button(tr("close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.frame(minHeight: 38)
    }

    private func entry(_ media: Media) -> some View {
        let active = inspection.selected == media.id
        let movie = media.kind == .video || media.kind == .motion
        return Button {
            inspection.select(media.id)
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
        let backup = inspection.backups[item.id]
        let block = record.deletionBlock
        let movie = item.kind != .photo
        let label = item.kind == .motion ? "Live Photo" : movie ? tr("oneVideo") : tr("onePhoto")
        Text(item.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
            .truncationMode(.middle).textSelection(.enabled)
        Text([label, fileSize(item.size ?? 0), record.resolution, record.duration].filter { !$0.isEmpty }
             .joined(separator: "  ·  ")).foregroundStyle(Color.muted).monospacedDigit()
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color(rgb: 0x152E2D))
            if let player = inspection.player {
                VideoPlayer(player: player).clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Button { inspection.open(record) } label: {
                    VStack(spacing: 9) {
                        Image(systemName: movie ? "play.circle" : "photo").font(.system(size: 36))
                        Text(movie ? tr("openVideo") : tr("openPhoto")).fontWeight(.medium)
                    }.foregroundStyle(.white).frame(maxWidth: .infinity,maxHeight: .infinity)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(inspection.working)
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
            Button(tr("saveCopy")) { inspection.save(record) }.buttonStyle(.borderedProminent)
            if let backup {
                Button(tr("finder")) { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) }
            } else if (item.size ?? 0) > Int64(UInt32.max) {
                Text(tr("needsExFAT")).font(.caption).foregroundStyle(rust)
            }
        }.disabled(inspection.working)
        Divider()
        if let block {
            Text(block).font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            if item.kind != .motion && !inspection.hasDeletedFiles {
                if inspection.match?.sourceID == item.id {
                    Button(tr("deletePhotosPrompt"),role: .destructive) { inspection.action = .photos }
                        .disabled(inspection.working || backup == nil)
                } else {
                    Button(tr("checkPhotosPrompt")) { inspection.action = .check }
                        .disabled(inspection.working || backup == nil)
                }
            }
        } else {
            Button(tr("deletePhonePrompt"),role: .destructive) { inspection.action = .phone }
                .disabled(inspection.working || backup == nil)
        }
        if backup == nil {
            Text(tr("backupRequired")).font(.caption).foregroundStyle(Color.muted)
        }
    }

    private func alert(_ request: ReviewAction) -> Alert {
        guard let record = inspection.current, let backup = inspection.backups[record.item.id] else {
            return Alert(title: Text(tr("saveFirst")))
        }
        let item = record.item
        let description = "\(item.name) · \(fileSize(item.size ?? 0))\n\(date(item))"
        if request == .check {
            return Alert(title: Text(tr("matchPhotos")),
                message: Text(description + tr("photosAccess")),
                primaryButton: .default(Text(tr("verify"))) {
                    inspection.checkMatch(record, backup: backup)
                }, secondaryButton: .cancel(Text(tr("cancel"))))
        }
        let photos = request == .photos
        let title = photos ? tr("deletePhotosTitle") : tr("deletePhoneTitle")
        let warning = photos ? tr("deletePhotosWarning") : tr("deletePhoneWarning")
        return Alert(title: Text(title),
            message: Text(description + "\n\n" + warning + tr("icloudDeletion") + backup.url.path),
            primaryButton: .destructive(Text(photos ? tr("deletePhotos") : tr("deletePhone"))) {
                inspection.delete(record, backup: backup, via: request)
            }, secondaryButton: .cancel(Text(tr("cancel"))))
    }
}
