import XCTest
@testable import FileFoundryCore

final class AppMetadataTests: XCTestCase {
    func testVersionComesFromTheAppBundle() {
        let info = ["CFBundleIdentifier": AppMetadata.bundleIdentifier, "CFBundleShortVersionString": "9.8.7"]
        XCTAssertEqual(AppMetadata.version(info: info), "9.8.7")
        XCTAssertEqual(AppMetadata.version(info: ["CFBundleIdentifier": "com.apple.dt.xctest.tool", "CFBundleShortVersionString": "16.0"]), "0.0.0")
        XCTAssertEqual(AppMetadata.version(info: nil), "0.0.0")
    }
}
