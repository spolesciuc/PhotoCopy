import Foundation
import Darwin

public struct VolumeSpace {
    public let free: Int64
    public let block: Int64
    public let fat32: Bool
    // Allow room for the journal, folders and other writes during import.
    public var budget: Int64 { max(0, free - min(64_000_000, free / 50)) }
    public init(free: Int64, block: Int64, fat32: Bool) {
        self.free = free
        self.block = max(1, block)
        self.fat32 = fat32
    }

    public static func read(_ folder: URL) -> VolumeSpace? {
        var details = statfs()
        guard statfs(folder.path, &details) == 0 else { return nil }
        let type = withUnsafeBytes(of: details.f_fstypename) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let block = Int64(details.f_bsize)
        return VolumeSpace(free: block * Int64(details.f_bavail), block: block, fat32: type == "msdos")
    }

    public func allocation(_ size: Int64) -> Int64 {
        ((size + block - 1) / block) * block
    }
    public func tooLarge(_ item: Media) -> Bool { fat32 && (item.size ?? 0) > Int64(UInt32.max) }
}

public struct PeriodStats {
    public private(set) var photos = 0, videos = 0, files = 0, unknown = 0, oversized = 0, previous = 0
    public private(set) var bytes: Int64 = 0, required: Int64 = 0
    public init() {}

    fileprivate mutating func add(_ item: Media, disk: VolumeSpace?, existing: Bool) {
        files += 1
        if item.kind == .photo { photos += 1 }
        if item.kind == .video { videos += 1 }
        if existing { previous += 1 }
        guard let size = item.size else { if !existing { unknown += 1 }; return }
        bytes += size
        if !existing {
            required += disk?.allocation(size) ?? size
            if disk?.tooLarge(item) == true { oversized += 1 }
        }
    }
    public mutating func include(_ other: PeriodStats) {
        photos += other.photos
        videos += other.videos
        files += other.files
        unknown += other.unknown
        oversized += other.oversized
        previous += other.previous
        bytes += other.bytes
        required += other.required
    }
}

public struct PeriodCatalog {
    public let months: [Int]
    public let oversized: [Media]
    public let disk: VolumeSpace?
    private let entries: [(Media, Int, Bool)]
    private var totals = [Int: PeriodStats]()
    private var compatible = [Int: PeriodStats]()
    public static func period(_ date: Date?) -> Int {
        guard let date else { return 0 }
        let components = Calendar(identifier: .gregorian).dateComponents([.year,.month], from: date)
        guard let year = components.year, let month = components.month, (1900...9999).contains(year) else { return 0 }
        return year * 100 + month
    }

    public init(items: [Media], disk: VolumeSpace?, existing: Set<String> = []) {
        self.disk = disk
        var rows = [(Media,Int,Bool)]()
        var large = [Media]()
        for item in items {
            let period = Self.period(item.date)
            let saved = existing.contains(item.id)
            let blocked = !saved && disk?.tooLarge(item) == true
            rows.append((item,period,blocked))
            totals[period, default: PeriodStats()].add(item, disk: disk, existing: saved)
            if blocked { large.append(item) }
            else { compatible[period, default: PeriodStats()].add(item, disk: disk, existing: saved) }
        }
        months = totals.keys.sorted(by: >)
        self.entries = rows
        self.oversized = large
    }

    public func stats(_ period: Int, omitLarge: Bool = false) -> PeriodStats {
        (omitLarge ? compatible[period] : totals[period]) ?? PeriodStats()
    }

    public func summary(_ periods: Set<Int>, omitLarge: Bool) -> PeriodStats {
        var result = PeriodStats()
        for id in periods { result.include(stats(id, omitLarge: omitLarge)) }
        return result
    }

    public func select(_ periods: Set<Int>, omitLarge: Bool) -> [Media] {
        entries.compactMap { item, id, blocked in
            periods.contains(id) && (!omitLarge || !blocked) ? item : nil
        }
    }

    // Take whole months, newest first. Skip months with unknown sizes.
    public func fitting(omitLarge: Bool) -> Set<Int> {
        guard var remaining = disk?.budget else { return [] }
        var chosen = Set<Int>()
        for id in months {
            let group = stats(id, omitLarge: omitLarge)
            guard group.files > group.previous, group.unknown == 0, group.oversized == 0,
                  group.required <= remaining else { continue }
            remaining -= group.required
            chosen.insert(id)
        }
        return chosen
    }
}
