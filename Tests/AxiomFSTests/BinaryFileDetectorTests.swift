import AxiomFS
import Foundation
import XCTest

final class BinaryFileDetectorTests: XCTestCase {
    func testRejectsNULAndBinaryHeaders() {
        XCTAssertTrue(BinaryFileDetector.isBinaryData(Data([0x61, 0x00, 0x62])))
        XCTAssertTrue(BinaryFileDetector.isBinaryData(Data([0xCF, 0xFA, 0xED, 0xFE])))
        XCTAssertTrue(BinaryFileDetector.isBinaryData(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
    }

    func testAcceptsEmptyASCIIAndMultibyteText() {
        XCTAssertFalse(BinaryFileDetector.isBinaryData(Data()))
        XCTAssertFalse(BinaryFileDetector.isBinaryData(Data("let value = 42\n".utf8)))
        XCTAssertFalse(BinaryFileDetector.isBinaryData(Data("┌─漢字🙂─┐\n".utf8)))
    }

    func testAcceptsUTF8ScalarsSplitAtSampleBoundary() {
        for scalar in ["🙂", "漢", "┐", "é"] {
            for sampledBytes in 1..<scalar.utf8.count {
                let leadingText = String(repeating: "a", count: 8_192 - sampledBytes)
                let data = Data((leadingText + scalar + "\n").utf8)
                XCTAssertFalse(BinaryFileDetector.isBinaryData(data))
                XCTAssertTrue(BinaryFileDetector.isBinaryData(Data(data.prefix(8_192))))
            }
        }
    }

    func testRejectsMalformedUTF8BeforeSampleBoundary() {
        for bytes: [UInt8] in [[0xC0, 0xAF], [0xE0, 0x80], [0xED, 0xA0], [0xF0, 0x80], [0xF4, 0x90]] {
            XCTAssertTrue(BinaryFileDetector.isBinaryData(Data(bytes + [0x80]), sampleByteLimit: 2))
        }
        let slice = Data([0xFF, 0x61, 0xF0, 0x9F, 0x99, 0x82]).dropFirst()
        XCTAssertFalse(BinaryFileDetector.isBinaryData(slice, sampleByteLimit: 3))
        XCTAssertTrue(BinaryFileDetector.isBinaryData(Data([0xFF, 0xF0, 0x9F, 0x99, 0x82]), sampleByteLimit: 3))
    }

    func testFileHandleReadsOnlyLeadingPrefix() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data().write(to: url)
        XCTAssertFalse(try BinaryFileDetector.isBinaryFile(at: url))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: url)
        XCTAssertTrue(try BinaryFileDetector.isBinaryFile(at: url))

        let text = String(repeating: "a", count: 8_191) + "🙂"
        try Data(text.utf8).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 3 * 1_024 * 1_024 * 1_024)

        XCTAssertFalse(try BinaryFileDetector.isBinaryFile(at: url))
        XCTAssertTrue(try BinaryFileDetector.isBinaryFile(at: url, sampleByteLimit: text.utf8.count + 1))
    }
}
