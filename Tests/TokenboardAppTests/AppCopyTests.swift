import Foundation
import XCTest

final class AppCopyTests: XCTestCase {
    /// The app never uses the middle dot, in any text it shows.
    func testNoSourceFileUsesTheMiddleDot() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardized
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                text.contains("\u{B7}") || text.lowercased().contains(#"\u{b7}"#) || text.lowercased().contains(#"\u{00b7}"#),
                "\(file.lastPathComponent) uses the middle dot; write a comma, a colon or a new sentence"
            )
        }
    }
}
