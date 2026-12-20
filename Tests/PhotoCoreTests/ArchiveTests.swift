import XCTest
import Foundation
import PhotoCore

final class ArchiveTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default
    private var undated: URL { folder.appendingPathComponent(AppLanguage.ru.text("undated")) }
    private var log: URL { folder.appendingPathComponent(".photocopy-v1.jsonl") }

    override func setUpWithError() throws {
        folder = fm.temporaryDirectory.appendingPathComponent("PhotoCopyTests-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: folder) }

    private func photo(_ id: String, _ contents: String, _ name: String = "IMG_0001.HEIC", date: Date? = nil) -> Media {
        let data = Data(contents.utf8)
        return Media(id: id, name: name, date: date, size: Int64(data.count), kind: .photo) {
            try data.write(to: $0)
        }
    }

    private func copy(_ items: [Media]) async -> CopyReport {
        await Archive.copy(items, to: folder) { _ in }
    }

    func testPhotosRawVideoAndSidecars() {
        for ext in ["HEIC", "heif", "JPG", "png", "tiff", "GIF", "webp", "DNG", "avif", "jxl"] {
            XCTAssertEqual(Media.classify(name: "img." + ext, uti: nil), .photo)
        }
        XCTAssertEqual(Media.classify(name: "IMG.MOV", uti: nil), .video)
        XCTAssertEqual(Media.classify(name: "IMG.aae", uti: nil), .companion)
        XCTAssertEqual(Media.classify(name: "IMG", uti: "public.jpeg"), .photo)
        XCTAssertNil(Media.classify(name: "hello.txt", uti: nil))
    }

    func testDateFoldersAndNoOverwrite() async throws {
        let date = ISO8601DateFormatter().date(from: "2024-08-18T12:00:00Z")!
        let month = folder.appendingPathComponent("2024/08")
        try fm.createDirectory(at: month, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: month.appendingPathComponent("IMG_0001.HEIC"))
        let items = [photo("a","aaa",date:date), photo("b","bbb",date:date), photo("b","ccc",date:date)]
        let first = await copy(items)
        XCTAssertTrue(first.success, first.fatal ?? first.errors.joined())
        XCTAssertEqual(first.status.copied, 3)
        let paths = try fm.contentsOfDirectory(at: month, includingPropertiesForKeys: nil)
        let data = try paths.map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(data.sorted(), ["aaa","bbb","ccc","existing"])
        let second = await copy(items)
        XCTAssertEqual(second.status.skipped, 3)
        XCTAssertEqual(second.status.copied, 0)
    }

    func testResumeDoesNotRequestFileAgain() async throws {
        let first = await copy([photo("a", "abc")])
        XCTAssertTrue(first.success)
        let again = Media(id: "a", name: "IMG_0001.HEIC", date: nil, size: 3, kind: .photo) { _ in
            XCTFail("Requested an already verified item")
        }
        let second = await copy([again])
        XCTAssertEqual(second.status.skipped, 1)
    }

    func testModifiedAndMissingCopies() async throws {
        let items = [photo("a", "abc")]
        _ = await copy(items)
        let path = undated.appendingPathComponent("IMG_0001.HEIC")
        try Data("new".utf8).write(to: path)
        let second = await copy(items)
        XCTAssertEqual(second.status.copied, 1)
        XCTAssertEqual(try Data(contentsOf: path), Data("new".utf8))
        let replacement = undated.appendingPathComponent("IMG_0001 (2).HEIC")
        XCTAssertEqual(try Data(contentsOf: replacement), Data("abc".utf8))
        try fm.removeItem(at: replacement)
        let third = await copy(items)
        XCTAssertEqual(third.status.copied, 1)
        XCTAssertEqual(try Data(contentsOf: replacement), Data("abc".utf8))
    }

    func testErrorsAreReportedWithoutPartialFiles() async throws {
        let short = Media(id: "a", name: "partial.jpg", date: nil, size: 99, kind: .photo) {
            try Data([1,2]).write(to: $0)
        }
        let fail = Media(id: "b", name: "broken.jpg", date: nil, size: nil, kind: .photo) {
            try Data([1,2]).write(to: $0)
            throw CopyProblem("Обрыв")
        }
        let report = await copy([short, fail, photo("c", ""), photo("d", "ok")])
        XCTAssertFalse(report.success)
        XCTAssertEqual(report.status.failures, 3)
        XCTAssertEqual(report.errors.count, 3)
        XCTAssertEqual(report.status.copied, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: undated.path), ["IMG_0001.HEIC"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    func testCancelMidFileThenResume() async throws {
        let started = expectation(description: "Второй файл")
        let slow = Media(id: "b", name: "slow.mov", date: nil, size: nil, kind: .motion) { url in
            try Data([1]).write(to: url)
            started.fulfill()
            try await Task.sleep(for: .seconds(10))
        }
        let task = Task { await copy([photo("a","ok"), slow]) }
        await fulfillment(of: [started], timeout: 3)
        task.cancel()
        let first = await task.value
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(first.status.copied, 1)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: undated.path), ["IMG_0001.HEIC"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path).count, 2)
        let second = await copy([photo("a","ok"), photo("b","movie","slow.mov")])
        XCTAssertTrue(second.success)
        XCTAssertEqual(second.status.skipped, 1)
        XCTAssertEqual(second.status.copied, 1)
    }

    func testDamagedLastLogEntryDoesNotLoseGoodEntries() async throws {
        let items = [photo("a", "abc"), photo("b", "def")]
        _ = await copy([items[0]])
        let logHandle = try FileHandle(forWritingTo: log)
        try logHandle.seekToEnd()
        try logHandle.write(contentsOf: Data("partial".utf8))
        try logHandle.close()
        let result = await copy(items)
        XCTAssertEqual(result.status.skipped, 1)
        let repeatResult = await copy(items)
        XCTAssertEqual(repeatResult.status.skipped, 2)
    }

    func testPathTraversalAndSymlinkProtection() async throws {
        let result = await copy([photo("x","x","../../sample.jpg")])
        XCTAssertTrue(result.success)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("sample.jpg").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: undated.path).count, 1)
        try fm.removeItem(at: undated)
        try fm.createSymbolicLink(at: undated, withDestinationURL: folder)
        let link = await copy([photo("b","unsafe")])
        XCTAssertFalse(link.success)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("IMG_0001.HEIC").path))
    }
}

extension ArchiveTests {
    func testLivePhotoFallbackAndGroupIdentifier() {
        var pairs = PhotoPairs()
        let date = Date(timeIntervalSince1970: 1800000000)
        func keys(_ name: String, _ folder: String, _ group: String? = nil) -> [String] {
            PhotoPairs.identifiers(for: name, in: folder, groups: [group, nil, ""])
        }
        pairs.add(keys("IMG_0042.heic", "100APPLE", "A"), date: date)
        let motion = pairs.resolve(.video, ids: keys("img_0042.mov", "100APPLE"), date: nil)
        XCTAssertEqual(motion?.0, .motion)
        XCTAssertEqual(motion?.1, date)
        XCTAssertEqual(pairs.resolve(.video, ids: keys("IMG_0042.MOV", "101APPLE"), date: nil)?.0, .video)
        XCTAssertEqual(pairs.resolve(.video, ids: keys("live.mov", "100APPLE", "A"), date: nil)?.0, .motion)
        XCTAssertEqual(pairs.resolve(.companion, ids: keys("IMG_0042.AAE", "100APPLE"), date: nil)?.1, date)
        XCTAssertNil(pairs.resolve(.companion, ids: keys("unrelated.aae", "100APPLE"), date: nil))
    }

    func testFullImageFileByteForByte() async throws {
        // A 1x1 PNG with an actual image payload.
        let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let source = folder.appendingPathComponent("sample.png")
        try data.write(to: source)
        let item = Media(id: "png", name: "sample.png", date: nil, size: nil, kind: .photo) { url in
            try FileManager.default.copyItem(at: source, to: url)
        }
        let result = await copy([item])
        XCTAssertTrue(result.success)
        XCTAssertEqual(try Data(contentsOf: source), data)
        XCTAssertEqual(try Data(contentsOf: undated.appendingPathComponent("sample.png")), data)
    }
}
