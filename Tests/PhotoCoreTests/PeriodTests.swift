import XCTest
import Foundation
import PhotoCore

final class PeriodTests: XCTestCase {
    private func entry(_ name: String, _ period: Int, _ size: Int64?, _ kind: Media.Kind = .photo) -> Media {
        let date = period == 0 ? nil : Calendar(identifier: .gregorian)
            .date(from: DateComponents(year: period / 100, month: period % 100, day: 15))
        return Media(id: name, name: name, date: date, size: size, kind: kind) { _ in
            XCTFail("Preview must not open an original")
        }
    }

    func testOnlyPopulatedMonthsAndAttachedFiles() {
        let catalog = PeriodCatalog(items: [
            entry("A.HEIC", 202404, 10), entry("A.mov", 202404, 4, .motion),
            entry("A.aae", 202404, 2, .companion), entry("B.jpg", 202504, 7),
            entry("C.mp4", 202501, 3, .video), entry("D.png", 0, 9)
        ], disk: nil)
        XCTAssertEqual(catalog.months, [202504, 202501, 202404, 0])
        XCTAssertEqual(catalog.stats(202404).photos, 1)
        XCTAssertEqual(catalog.stats(202404).files, 3)
        XCTAssertEqual(catalog.stats(202501).videos, 1)
        let ids: Set<Int> = [202501, 202404]
        XCTAssertEqual(catalog.summary(ids, omitLarge: false).bytes, 19)
        XCTAssertEqual(catalog.select(ids, omitLarge: false).map(\.name), ["A.HEIC","A.mov","A.aae","C.mp4"])
        XCTAssertTrue(catalog.select([], omitLarge: false).isEmpty)
    }

    func testWholeMonthsOnFlash() {
        let disk = VolumeSpace(free: 64_000_000_000, block: 16_384, fat32: true)
        var items = (1...22).map { entry("img\($0)", 202604, 2_000_000_000) }
        items += (1...19).map { entry("img-old\($0)", 202603, 2_000_000_000) }
        items += [entry("small.jpg",202602,44),entry("cloud.jpg",202601,nil)]
        let catalog = PeriodCatalog(items: items, disk: disk)
        let selection = catalog.fitting(omitLarge: false)
        XCTAssertEqual(selection,[202604,202602])
        XCTAssertLessThanOrEqual(catalog.summary(selection,omitLarge: false).required, disk.budget)
        XCTAssertEqual(catalog.stats(202602).required,16384)
        XCTAssertEqual(catalog.stats(202601).unknown,1)
    }

    func testFAT32SingleFileBoundary() {
        let disk = VolumeSpace(free: 64_000_000_000, block: 16_384, fat32: true)
        let items = [entry("large.mov",202510,4_375_572_718,.video),
                     entry("exact.mov",202510,4_294_967_295,.video),entry("photo.heic",202510,1_234)]
        let catalog = PeriodCatalog(items: items, disk: disk)
        XCTAssertEqual(catalog.oversized.map(\.name), ["large.mov"])
        XCTAssertEqual(catalog.stats(202510).oversized,1)
        XCTAssertTrue(catalog.fitting(omitLarge:false).isEmpty)
        XCTAssertEqual(catalog.fitting(omitLarge:true),[202510])
        XCTAssertEqual(catalog.select([202510],omitLarge:true).map(\.name),["exact.mov","photo.heic"])
        let mac = PeriodCatalog(items:items, disk:VolumeSpace(free:disk.free,block:4096,fat32:false))
        XCTAssertEqual(mac.select([202510],omitLarge:true).count,3)
    }

    func testEstimateNeverReplacesVerification() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let first = Media(id:"saved",name:"one.png",date:nil,size:3,kind:.photo) { try Data("abc".utf8).write(to:$0) }
        let b = entry("two.png",202503,4097)
        let initial = await Archive.copy([first],to:dir) { _ in }
        XCTAssertTrue(initial.success)
        let disk = try XCTUnwrap(VolumeSpace.read(dir))
        XCTAssertGreaterThan(disk.free, 0)
        let saved = await Archive.priorCopies([first,b],folder:dir)
        let catalog = PeriodCatalog(items:[first,b],disk:disk,existing:saved)
        XCTAssertEqual(catalog.stats(0).previous,1)
        XCTAssertEqual(catalog.stats(0).required,0)
        XCTAssertEqual(catalog.fitting(omitLarge:false),[202503])
        try Data("xxx".utf8).write(to:dir.appendingPathComponent(AppLanguage.ru.text("undated") + "/one.png"))
        let repaired = await Archive.copy([first],to:dir) { _ in }
        XCTAssertEqual(repaired.status.copied,1)
        XCTAssertEqual(repaired.status.skipped,0)
    }
}
