import SwiftUI
import PhotoCore

struct PeriodPicker: View {
    @ObservedObject var model: ImportModel
    @State private var chosen: Set<Int>
    @State private var omitLarge: Bool
    private let warning = Color(rgb: 0x994618)
    private var catalog: PeriodCatalog { model.catalog }
    private var all: Set<Int> { Set(catalog.months) }
    private var years: [Int] { Set(catalog.months.map { $0 / 100 }).sorted(by: >) }
    private var stats: PeriodStats { catalog.summary(chosen, omitLarge: omitLarge) }
    private var tooBig: Bool { stats.required > (catalog.disk?.budget ?? 0) }
    private var largeCount: Int { catalog.summary(chosen, omitLarge: false).oversized }
    private var canApply: Bool { !tooBig && stats.oversized == 0 && stats.files > 0 && catalog.disk != nil }

    init(model: ImportModel) {
        self.model = model
        _chosen = State(initialValue: model.chosen.intersection(model.catalog.months))
        _omitLarge = State(initialValue: model.omitLarge)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("monthsTitle")).font(.system(size: 23, weight: .bold, design: .rounded))
                Spacer()
                Text(tr("freePrefix") + model.available).fontWeight(.medium).foregroundStyle(Color.pine)
            }
            HStack(spacing: 8) {
                if model.previousBatch.isEmpty { LargeFilesButton(model: model) }
                Button(tr("all")) { chosen = all }
                Button(tr("clear")) { chosen.removeAll() }
                if !model.previousBatch.isEmpty {
                    Button(tr("exceptLast")) { chosen = all.subtracting(model.previousBatch) }
                }
                Spacer()
                Button(tr("fit")) { chosen = catalog.fitting(omitLarge: omitLarge) }
                    .help(tr("fitHelp"))
                    .disabled(catalog.disk == nil || catalog.fitting(omitLarge: omitLarge).isEmpty)
            }.controlSize(.large)
            VStack(spacing: 0) {
                columns(tr("period"), tr("photos"), tr("videos"), tr("volume"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.muted)
                    .padding(.horizontal, 16).frame(height: 32)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(years, id: \.self) { year in
                            let ids = catalog.months.filter { $0 / 100 == year }
                            if year > 0 {
                                row(String(year), ids: Set(ids), header: true)
                            }
                            ForEach(ids, id: \.self) { month in
                                row(model.language.month(month % 100), ids: [month], header: false)
                            }
                        }
                    }
                }
            }.background(.white, in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.ink.opacity(0.13)))
            if let file = catalog.oversized.first {
                let count = catalog.oversized.count
                VStack(alignment: .leading, spacing: 6) {
                    Text(count == 1 ? tr("fatOne", file.name, fileSize(file.size ?? 0)) :
                        tr("fatMany", count))
                        .fontWeight(.semibold).lineLimit(1).truncationMode(.middle).foregroundStyle(warning)
                        .help(catalog.oversized.map(\.name).joined(separator: "\n"))
                    Toggle(tr("omitLarge"), isOn: $omitLarge)
                        .toggleStyle(.checkbox)
                    HStack {
                        Text(tr("saveSeparately")).font(.caption).foregroundStyle(Color.muted)
                        Spacer()
                        LargeFilesButton(model: model, focus: file.id)
                    }
                }
                .padding(11).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(rgb: 0xFCF0DF), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(tr("counts", stats.photos, stats.videos, stats.files))
                        .fontWeight(.semibold).monospacedDigit()
                    Text(estimate).foregroundStyle(!chosen.isEmpty && !canApply ? warning : Color.muted)
                        .font(.system(size: 12)).lineLimit(2)
                }
                Spacer()
                Button(tr("cancel")) { model.showPeriods = false }.keyboardShortcut(.cancelAction)
                Button(tr("apply")) { model.pick(chosen, omitting: omitLarge) }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!canApply)
            }.controlSize(.large)
        }
        .padding(22).frame(width: 714, height: 584)
        .font(.system(size: 13)).foregroundStyle(Color.ink).tint(Color.pine)
        .background(Color.paper).environment(\.colorScheme, .light)
    }

    private var estimate: String {
        if catalog.disk == nil { return tr("pickAccessible") }
        if chosen.isEmpty { return tr("selectMonthsOrYear") }
        if stats.oversized > 0 { return tr("leaveLarge") }
        if stats.files == 0 { return tr("noFilesInMonths") }
        if tooBig { return tr("chooseLess", fileSize(stats.required)) }
        if stats.unknown > 0 { return tr("unknownEstimate") }
        return tr("required", fileSize(stats.required)) + (largeCount > 0 ? tr("deferred", largeCount) :
               stats.previous > 0 ? tr("copiesFound", stats.previous) : tr("fits"))
    }

    private func columns(_ title: String, _ photos: String, _ videos: String, _ size: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
            Spacer()
            Text(photos).frame(width: 84, alignment: .trailing)
            Text(videos).frame(width: 84, alignment: .trailing)
            Text(size).frame(width: 118, alignment: .trailing)
        }
    }

    private func row(_ label: String, ids: Set<Int>, header: Bool) -> some View {
        let value = catalog.summary(ids, omitLarge: omitLarge)
        let selected = ids.isSubset(of: chosen)
        let mixed = !selected && !chosen.isDisjoint(with: ids)
        let marked = !header && !ids.isDisjoint(with: model.previousBatch)
        return Button {
            if selected { chosen.subtract(ids) } else { chosen.formUnion(ids) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.square.fill" : mixed ? "minus.square.fill" : "square")
                    .font(.system(size: 16)).foregroundStyle(selected || mixed ? Color.pine : Color.muted)
                    .padding(.leading, header ? 0 : 20)
                columns(label + (marked ? tr("lastBatch") : ""), String(value.photos), String(value.videos),
                        value.unknown > 0 ? "—" : fileSize(value.bytes))
                    .monospacedDigit().fontWeight(header ? .bold : .regular)
                    .foregroundStyle(value.oversized > 0 ? warning : header ? Color.pine : Color.ink)
            }
            .padding(.horizontal, 16).frame(height: header ? 35 : 32)
            .background(header ? Color.mint : selected ? Color.pine.opacity(0.045) : Color.white)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(selected ? tr("selected") : mixed ? tr("partial") : tr("notSelected"))
    }
}
