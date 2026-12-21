import XCTest
@testable import PelicanReader

final class VersionTests: XCTestCase {
    func testHostAppHasFreshBuildMetadata() throws {
        let info = try XCTUnwrap(BuildInfo.read(from: .main))
        XCTAssertLessThanOrEqual(info.built, Date().addingTimeInterval(60))
        XCTAssertGreaterThan(info.built.timeIntervalSince1970, 1_700_000_000)
        if let revision = info.revision {
            XCTAssertEqual(revision.count, 40)
            XCTAssertNotNil(info.published)
        }
    }

    func testEarlierProfileWinsAndBothAreRequired() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let ext = root.appending(path: "PlugIns/PelicanShare.appex")
        try FileManager.default.createDirectory(at: ext, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Date(timeIntervalSince1970: 1_800_000_000)
        let later = first.addingTimeInterval(3600)
        func write(_ date: Date, to folder: URL) throws {
            let xml = try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": date], format: .xml, options: 0)
            try (Data([0xff, 0]) + xml + Data([0xfe])).write(to: folder.appending(path: "embedded.mobileprovision"))
        }
        try write(later, to: root)
        XCTAssertNil(SigningLifetime.earliestExpiration(in: root))
        try write(first, to: ext)
        XCTAssertEqual(SigningLifetime.earliestExpiration(in: root), first)
        try write(later.addingTimeInterval(1), to: ext)
        XCTAssertEqual(SigningLifetime.earliestExpiration(in: root), later)
        try Data("<?xml".utf8).write(to: ext.appending(path: "embedded.mobileprovision"))
        XCTAssertNil(SigningLifetime.earliestExpiration(in: root))
    }

    func testCountdownBoundaries() {
        XCTAssertEqual(SigningLifetime.remaining(-1), "Expired")
        XCTAssertEqual(SigningLifetime.remaining(0), "Expired")
        XCTAssertEqual(SigningLifetime.remaining(59), "< 1 min")
        XCTAssertFalse(SigningLifetime.remaining(86400 * 6 + 7200).isEmpty)
    }
}
