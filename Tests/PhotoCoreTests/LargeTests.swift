import XCTest
import Foundation
import PhotoCore

final class LargeTests: XCTestCase {
    func media(_ name: String, _ size: Int64?, _ kind: Media.Kind = .video) -> Media {
        Media(id:name, name:name, date:nil, size:size, kind:kind) { _ in XCTFail("Unexpected download") }
    }

    func testThresholdTypeAndCaseInsensitiveFilename() {
        let index = LargeFileIndex([media("large.mp4",4_500_000_000),media("Screenshot.HEIC",100_000_000,.photo),
            media("short.mov",50_000_000,.motion),media("side.aae",120_000_000,.companion),media("unknown",nil)])
        XCTAssertEqual(index.results(minimum:100_000_000,type:.all,search:"").map(\.name),["large.mp4","Screenshot.HEIC"])
        XCTAssertEqual(index.results(minimum:0,type:.photos,search:"  sCrEEn ").count,1)
        XCTAssertEqual(index.results(minimum:0,type:.movies,search:"").map(\.name),["large.mp4","short.mov"])
        XCTAssertEqual(index.results(minimum:4_000_000_000,type:.movies,search:"LARGE").count,1)
        XCTAssertTrue(index.results(minimum:0,type:.photos,search:"mov").isEmpty)
    }

    func testComparisonRejectsMissingShortModifiedAndWrongCopies() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let payload=Data("original movie".utf8)
        let item=Media(id:"movie",name:"sample.mp4",date:nil,size:Int64(payload.count),kind:.video) {
            try payload.write(to:$0)
        }
        do { _ = try await Archive.checkedCopy(item,in:root); XCTFail("Missing receipt accepted") } catch {}
        let result=await Archive.copy([item],to:root) { _ in }
        XCTAssertTrue(result.success)
        let url=try await Archive.checkedCopy(item,in:root)
        let digest=try await Archive.verifiedDigest(item,folder:root)
        XCTAssertEqual(digest.count,32)
        let compared=try await Archive.compare(item,in:root) { offset, length in
            Data(payload.dropFirst(Int(offset)).prefix(Int(min(length,3))))
        }
        XCTAssertEqual(compared,url)
        for bad in [Data(), Data("ORIGINAL MOVIE".utf8),Data("original".utf8)] {
            do {
                _ = try await Archive.compare(item,in:root) { offset,_ in Data(bad.dropFirst(Int(offset))) }
                XCTFail("Accepted a changed or partial source")
            } catch {}
        }
        do { _ = try await Archive.checkedCopy(media("other.mp4", Int64(payload.count)),in:root); XCTFail() } catch {}
        try Data("ORIGINAL MOVIE".utf8).write(to:url)
        do { _ = try await Archive.verifiedDigest(item,folder:root); XCTFail("Modified backup accepted") } catch {}
    }

    func testComparisonRejectsChangesDuringRead() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let payload=Data([4,5,6])
        let item=Media(id:"single",name:"image.png",date:nil,size:3,kind:.photo) { try payload.write(to:$0) }
        _ = await Archive.copy([item],to:root) { _ in }
        let url=try await Archive.checkedCopy(item,in:root)
        do {
            _ = try await Archive.compare(item,in:root) { _,_ in
                try FileManager.default.removeItem(at:url)
                return payload
            }
            XCTFail("Vanished backup accepted")
        } catch {}
    }

    func testComparisonRejectsCopyChangedAndRestoredWhileReading() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Data("abcd".utf8)
        let media = Media(id: "movie", name: "example.mp4", date: nil, size: 4, kind: .video) {
            try original.write(to: $0)
        }
        let report = await Archive.copy([media], to: folder) { _ in }
        XCTAssertTrue(report.success)
        let copy = try await Archive.checkedCopy(media, in: folder)
        let writer = try FileHandle(forWritingTo: copy)
        defer { try? writer.close() }

        do {
            _ = try await Archive.compare(media, in: folder) { offset, _ in
                try writer.seek(toOffset: 0)
                if offset == 0 {
                    let changed = Data("AB".utf8)
                    try writer.write(contentsOf: changed)
                    return changed
                }
                try writer.write(contentsOf: original.prefix(2))
                return Data(original.suffix(2))
            }
            XCTFail("Accepted bytes that did not match the original receipt")
        } catch {
            XCTAssertEqual(error.localizedDescription, tr("mismatch"))
        }
        XCTAssertEqual(try Data(contentsOf: copy), original)
    }
}
