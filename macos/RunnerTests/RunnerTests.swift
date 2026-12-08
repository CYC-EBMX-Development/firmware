import Cocoa
import CryptoKit
import XCTest
@testable import firmware_tool

class RunnerTests: XCTestCase {
  func testUpdateHandoffRequiresAnUnchangedStagedDiskImage() throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let stage = temporaryDirectory.appendingPathComponent("CYC-FirmwareTool-updates/download-test")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

    let image = stage.appendingPathComponent("FirmwareTool-1.1.0-macos-arm64.dmg")
    let payload = Data("installer fixture".utf8)
    let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    try payload.write(to: image)
    func verify(_ url: URL) throws -> URL? {
      try UpdateHandoff.verifiedImage(
        path: url.path, sha256: digest, temporaryDirectory: temporaryDirectory
      )
    }

    XCTAssertEqual(try verify(image), image.resolvingSymlinksInPath())
    XCTAssertFalse(UpdateHandoff.isTrusted(image: image, team: "TESTTEAM00"))
    try Data("tampered".utf8).write(to: image)
    XCTAssertNil(try verify(image))

    let outside = temporaryDirectory.appendingPathComponent(image.lastPathComponent)
    try payload.write(to: outside)
    XCTAssertNil(try verify(outside))
    try FileManager.default.removeItem(at: image)
    try FileManager.default.createSymbolicLink(at: image, withDestinationURL: outside)
    XCTAssertNil(try verify(image))
  }
}
