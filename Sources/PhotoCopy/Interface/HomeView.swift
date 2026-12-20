import SwiftUI
import PhotoCore

struct HomeView: View {
    @ObservedObject var model: ImportModel
    private var frozen: Bool { model.busy || model.report != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr("appTitle"))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text(tr("subtitle"))
                        .font(.system(size: 15)).foregroundStyle(Color.muted)
                    HStack(spacing: 10) {
                        LargeFilesButton(model: model).disabled(frozen)
                        HStack(spacing: 5) {
                            Image(systemName: "globe").foregroundStyle(Color.pine)
                            Picker(tr("language"), selection: $model.language) {
                                ForEach(AppLanguage.allCases, id: \.self) { language in
                                    Text(verbatim: language.name).tag(language)
                                }
                            }
                            .labelsHidden().frame(width: 110).disabled(frozen)
                        }
                    }.padding(.top, 5)
                }
                Spacer()
                TransferArt()
            }
            .padding(.horizontal, 36).padding(.top, 13).padding(.bottom, 10)
            .background(LinearGradient(colors: [Color(rgb: 0xEBF6F0), Color(rgb: 0xD5EEE6)], startPoint: .leading, endPoint: .trailing).ignoresSafeArea())

            VStack(spacing: 0) {
                Group {
                    if let status = model.progress {
                        copying(status)
                    } else if let report = model.report {
                        summary(report)
                    } else {
                        sourceDetails
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 126, alignment: .leading)
                options
                footer.padding(.top, 17)
            }.padding(.horizontal, 30).padding(.top, 18).padding(.bottom, 22)
        }
        .frame(width: 624)
        .background(Color.paper.ignoresSafeArea())
        .foregroundStyle(Color.ink)
        .font(.system(size: 14))
        .tint(Color.pine)
        .environment(\.locale, model.language.locale)
        .environment(\.colorScheme, .light)
        .sheet(isPresented: $model.showPeriods) { PeriodPicker(model: model) }
        .sheet(isPresented: $model.showErrors) { errors }
    }

    @ViewBuilder private var sourceDetails: some View {
        switch model.state {
        case .waiting:
            details(tr("connect"), "iphone", tr("connectHint"))
        case .locked:
            details(tr("unlock"), "lock",
                    tr("trust"))
        case .scanning(let percent):
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text(tr("scanning")).font(.system(size: 18, weight: .semibold))
                    Spacer()
                    if percent > 0 && percent < 100 { Text("\(percent) %").monospacedDigit() }
                    reload
                }
                if percent > 0 && percent < 100 { ProgressView(value: Double(percent), total: 100) }
                else { ProgressView().progressViewStyle(.linear) }
                Text(tr("stayConnected"))
                    .foregroundStyle(Color.muted)
            }
        case .failed(let message):
            details(tr("scanError"), "exclamationmark.triangle", message ?? tr("reconnect"))
        case .ready(let items, let cloud):
            let size = model.sizeText.isEmpty ? "" : "  ·  " + model.sizeText
            let counts = tr("catalog", model.photoCount, model.videoCount, model.catalog.months.count)
            details(items.isEmpty ? tr("noFiles") : model.deviceName, "iphone",
                    items.isEmpty ? tr("checkAccess") : counts + size,
                    note: cloud ? tr("cloudNote") : nil)
        }
    }

    private var reload: some View {
        Button(action: model.refresh) {
            Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.pine).frame(width: 31, height: 31)
                .background(.white, in: Circle())
                .overlay(Circle().stroke(Color.ink.opacity(0.1)))
        }.buttonStyle(.plain).help(tr("refresh")).accessibilityLabel(tr("refresh"))
    }

    private func details(_ title: String, _ icon: String, _ text: String, note: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 24, weight: .medium)).foregroundStyle(Color.pine)
                .frame(width: 46, height: 46).background(Color.mint, in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                Text(text).foregroundStyle(Color.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note).font(.system(size: 12)).foregroundStyle(Color.pine).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            reload
        }.padding(.vertical, 14)
    }

    private var options: some View {
        VStack(spacing: 0) {
            HStack(spacing: 15) {
                Image(systemName: "folder.fill").font(.system(size: 23)).foregroundStyle(Color(rgb: 0x429F8D)).frame(width: 29)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("destination")).fontWeight(.semibold)
                    Text(model.folderPath).font(.system(size: 13)).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
                        .help(model.folderPath)
                }
                Spacer()
                if model.report != nil && FileManager.default.fileExists(atPath: model.destination.path) {
                    Button(tr("openFolder"), action: model.reveal).buttonStyle(SoftButton())
                } else {
                    Button(tr("chooseFolder"), action: model.pickDirectory).buttonStyle(SoftButton()).disabled(frozen)
                }
            }.padding(.horizontal, 19).frame(height: 77)
            Divider().padding(.leading, 63)
            HStack(spacing: 15) {
                Image(systemName: "video.fill").font(.system(size: 19)).foregroundStyle(Color(rgb: 0x429F8D)).frame(width: 29)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("includeVideos")).fontWeight(.semibold)
                    Text(tr("liveClips")).font(.system(size: 13)).foregroundStyle(Color.muted)
                }
                Spacer()
                Toggle(tr("copyVideos"), isOn: $model.videos).labelsHidden().toggleStyle(.switch).disabled(frozen)
            }.padding(.horizontal, 19).frame(minHeight: 68)
            Divider().padding(.leading, 63)
            HStack(spacing: 15) {
                Image(systemName: "calendar").font(.system(size: 21)).foregroundStyle(Color.pine).frame(width: 29)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("range")).fontWeight(.semibold)
                    Text(periodCaption).font(.system(size: 13))
                        .foregroundStyle(model.selected.files > 0 && model.needsChoice ? Color.orange : Color.muted)
                        .lineLimit(2)
                }
                Spacer()
                Button(tr("chooseMonths"), action: model.editPeriods).buttonStyle(SoftButton())
                    .disabled(frozen || model.catalog.months.isEmpty || model.checking)
            }.padding(.horizontal, 19).frame(minHeight: 72)
        }.background(.white, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.ink.opacity(0.10)))
    }

    private var periodCaption: String {
        if model.checking { return tr("checking") }
        if model.catalog.months.isEmpty { return tr("chooseAfterConnect") }
        let n = model.selected
        if n.files == 0 { return tr("chooseOrFit") }
        if n.oversized > 0 { return tr("fatNotice") }
        if let disk = model.disk, n.required > disk.budget { return tr("chooseLess", fileSize(n.required)) }
        let amount = n.unknown > 0 ? tr("unknownSize") : fileSize(n.bytes)
        return tr("selection", model.chosen.intersection(model.catalog.months).count, amount) +
            (model.omitLarge && model.blocked > 0 ? tr("deferred", model.blocked) : "")
    }

    private var action: String {
        if model.busy { return model.stopping ? tr("stopping") : tr("stop") }
        if let report = model.report { return report.success ? tr("nextBatch") : tr("back") }
        if model.disk == nil { return tr("selectFolder") }
        if model.needsChoice { return tr("selectRange") }
        return tr("copy")
    }

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Label(tr("keepOriginals"), systemImage: "checkmark.shield")
                    .font(.system(size: 13, weight: .medium))
                if !model.available.isEmpty {
                    Text(tr("free", model.available)).font(.system(size: 12)).foregroundStyle(Color.muted)
                } else {
                    Text(tr("unavailable")).font(.system(size: 12)).foregroundStyle(Color.orange)
                }
            }
            Spacer()
            Button(action: model.mainAction) {
                Label(action, systemImage: model.busy ? "stop.fill" : model.report != nil ? "arrow.backward" :
                        model.needsChoice ? "calendar" : "arrow.down.to.line")
            }.buttonStyle(MainButton(danger: model.busy))
                .disabled(model.stopping || (!frozen && (model.catalog.months.isEmpty || model.checking)))
        }
    }

    private func copying(_ status: CopyStatus) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(model.stopping ? tr("stoppingCopy") : tr("copying")).font(.system(size: 18, weight: .semibold))
                Spacer()
                Text(tr("progress", status.done, status.total)).monospacedDigit()
            }
            ProgressView(value: Double(status.done), total: Double(max(1, status.total)))
            Text(status.name.isEmpty ? tr("preparing") : status.name)
                .foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
        }
    }

    private func summary(_ report: CopyReport) -> some View {
        let status = report.status
        let title = report.success ? tr("complete") : report.stopped ? tr("stoppedCopy") : tr("incomplete")
        return VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: report.success ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(report.success ? Color.pine : Color(rgb: 0xA25413))
            Text(tr("summary", status.copied, status.skipped, status.total - status.copied - status.skipped))
            if report.fatal != nil || !report.errors.isEmpty {
                Button(tr("showErrors")) { model.showErrors = true }.buttonStyle(.link)
            } else {
                Text(report.stopped ? tr("resume") :
                        model.omitLarge && model.blocked > 0 ? tr("deferredFAT", model.blocked) :
                        tr("organized")).foregroundStyle(Color.muted)
            }
        }
    }

    private var errors: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("errors")).font(.title2.bold())
            Text(tr("retry"))
            if let report = model.report {
                ScrollView {
                    Text(([report.fatal].compactMap { $0 } + report.errors).joined(separator: "\n\n"))
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
            HStack { Spacer(); Button(tr("close")) { model.showErrors = false }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 480, height: 340)
    }
}

private struct SoftButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).foregroundStyle(Color.pine)
            .padding(.horizontal, 14).frame(height: 32)
            .background(Color.mint.opacity(configuration.isPressed ? 1 : 0.68), in: RoundedRectangle(cornerRadius: 9))
            .opacity(enabled ? 1 : 0.5)
    }
}

private struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    let danger: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white).padding(.horizontal, 20).frame(minWidth: 208, minHeight: 47)
            .background(enabled ? (danger ? Color(rgb: 0x9D4E38) : Color.pine) : Color(rgb: 0x79958C),
                        in: RoundedRectangle(cornerRadius: 13))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}
