import AppKit
import XCTest
@testable import Tovri

final class DocumentTests: XCTestCase {
    func testCRLFNormalizationWithAndWithoutRawBytes() {
        let source = "first\r\nsecond\r\n"
        for data in [nil, Data(source.utf8)] {
            let (text, ending) = LineEnding.normalize(source, rawData: data)
            XCTAssertEqual(text, "first\nsecond\n")
            XCTAssertEqual(ending, .crlf)
        }
    }

    func testMixedAndClassicLineEndings() {
        let (mixed, mixedEnding) = LineEnding.normalize("a\r\nb\rc\n", rawData: nil)
        XCTAssertEqual(mixed, "a\nb\nc\n")
        XCTAssertEqual(mixedEnding, .crlf)
        let (classic, classicEnding) = LineEnding.normalize("a\rb\r", rawData: nil)
        XCTAssertEqual(classic, "a\nb\n")
        XCTAssertEqual(classicEnding, .cr)
    }

    func testWindowsFileEditPreservesLineEndingsOnSave() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("windows.txt")
        try Data("one\r\ntwo\r\n".utf8).write(to: url)
        let doc = try Document(contentsOf: url)
        XCTAssertEqual(doc.lineEnding, .crlf)
        XCTAssertEqual(doc.string as String, "one\ntwo\n")
        doc.textStorage.replaceCharacters(in: NSRange(location: doc.length, length: 0), with: "three\n")
        try doc.save()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "one\r\ntwo\r\nthree\r\n")
    }

    func testBinaryFileCannotBeOpenedAsEditableText() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("binary.dat")
        let bytes = Data([0x89, 0x50, 0x4e, 0x47, 0, 0xff, 0x0d, 0x0a])
        try bytes.write(to: url)
        XCTAssertThrowsError(try Document(contentsOf: url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testUTF16TextRemainsSupported() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for encoding in [TextEncoding.utf16LE, .utf16BE, .utf8BOM] {
            let url = directory.appendingPathComponent(encoding.rawValue + ".txt")
            try XCTUnwrap(encoding.encode("Hello 🌏\r\n")).write(to: url)
            let doc = try Document(contentsOf: url)
            XCTAssertEqual(doc.encoding, encoding)
            XCTAssertEqual(doc.string as String, "Hello 🌏\n")
            XCTAssertEqual(doc.lineEnding, .crlf)
            try doc.save()
            XCTAssertEqual(try Data(contentsOf: url), encoding.encode("Hello 🌏\r\n"))
        }
    }

    func testPipedTextIsNormalizedLikeAFile() {
        let doc = Document(text: "one\r\ntwo\r\n", name: "Piped", language: LanguageRegistry.shared.plain)
        XCTAssertEqual(doc.string as String, "one\ntwo\n")
        XCTAssertEqual(doc.lineEnding, .crlf)
    }

    func testLargeLegacyEncodingsKeepCombiningCharactersAcrossChunkBoundaries() throws {
        let cases: [(TextEncoding, String)] = [
            (.windows1252, "e\u{301}"), (.latin1, "e\u{301}"), (.macRoman, "a\u{308}"),
            (.shiftJIS, "か\u{3099}"), (.eucKR, "か\u{3099}"),
        ]
        for (encoding, characters) in cases {
            let text = String(repeating: "a", count: 262_143) + characters + "\nend\n"
            for ending in LineEnding.allCases {
                let expected = try XCTUnwrap(encoding.encode(text.replacingOccurrences(of: "\n", with: ending.string)))
                XCTAssertEqual(Document.encode(text as NSString, encoding: encoding, lineEnding: ending), expected,
                               "\(encoding.rawValue), \(ending.rawValue)")
            }
        }
    }

    func testLargeGB18030SavePreservesBOMCharactersAtChunkBoundaries() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for offset in [31, 262_143, 262_144, 262_145] {
            let text = String(repeating: "a", count: offset) + "\u{FEFF}\nend\n"
            // GB 18030 represents U+FEFF as 84 31 95 33; the remaining bytes are ASCII.
            let expected = Data(repeating: 0x61, count: offset) + Data([0x84, 0x31, 0x95, 0x33]) + Data("\nend\n".utf8)
            let url = directory.appendingPathComponent("gb18030-\(offset).txt")
            let doc = Document(text: text, name: "GB 18030", language: LanguageRegistry.shared.plain)
            doc.encoding = .gb18030
            try doc.checkBeforeSaving(to: url)
            try doc.save(to: url)
            XCTAssertEqual(try Data(contentsOf: url), expected)
            XCTAssertEqual(doc.string as String, text)
            XCTAssertEqual(try Document(contentsOf: url, encoding: .gb18030).string as String, text)
        }
    }

    func testGB18030KeepsLeadingTrailingAndRepeatedBOMCharacters() throws {
        let marker = Data([0x84, 0x31, 0x95, 0x33])
        for count in [0, 1, 262_144, 524_288] {
            let text = "\u{FEFF}" + String(repeating: "a", count: count) + "\u{FEFF}\u{FEFF}"
            let expected = marker + Data(repeating: 0x61, count: count) + marker + marker
            XCTAssertEqual(TextEncoding.decode(expected, preferred: .gb18030).text, text)
            for source in [text as NSString, NSMutableString(string: text)] {
                XCTAssertEqual(TextEncoding.gb18030.encode(source as String), expected)
                XCTAssertEqual(Document.encode(source, encoding: .gb18030, lineEnding: .lf), expected)
            }
        }
        XCTAssertEqual(TextEncoding.gb18030.encode(""), Data())
    }

    func testLargeUnicodeEncodingsPreserveSurrogatesBOMsAndLineEndings() throws {
        for encoding in [TextEncoding.utf8, .utf8BOM, .utf16LE, .utf16BE] {
            for offset in [262_143, 262_144] {
                let text = "\u{FEFF}" + String(repeating: "a", count: offset - 1) + "🎉e\u{301}\n\u{FEFF}end\n"
                for ending in LineEnding.allCases {
                    let expected = try XCTUnwrap(encoding.encode(text.replacingOccurrences(of: "\n", with: ending.string)))
                    XCTAssertEqual(Document.encode(text as NSString, encoding: encoding, lineEnding: ending), expected,
                                   "\(encoding.rawValue), \(ending.rawValue), \(offset)")
                }
            }
        }
    }

    func testLargeUnencodableDocumentLeavesDiskAndBufferIntact() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("latin1.txt")
        try Data("original\n".utf8).write(to: url)
        let doc = try Document(contentsOf: url, encoding: .latin1)
        let text = String(repeating: "a", count: 262_143) + "🎉\n"
        doc.textStorage.replaceCharacters(in: NSRange(location: 0, length: doc.length), with: text)
        XCTAssertThrowsError(try doc.save()) { error in
            guard case DocumentError.encodingFailed(.latin1) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: url), Data("original\n".utf8))
        XCTAssertEqual(doc.string as String, text)
        XCTAssertTrue(doc.isDirty)
    }

    func testContentHashFollowsTheTextWhereverItIsStored() {
        // 16 UTF-16 units fill the hash's four lanes once, and it reads 65,536 units at a time.
        let base = String(repeating: "0123456789abcdef", count: 4_100) + "tail of 13 un"
        let units = Array(base.utf16)
        let hash = Document.contentHash(base as NSString)
        XCTAssertEqual(Document.contentHash(NSMutableString(string: base)), hash)
        let doc = Document(text: base, name: "hash", language: LanguageRegistry.shared.plain)
        XCTAssertEqual(Document.contentHash(doc.string), hash, "the text storage's string hashes like any other")

        var seen: Set<UInt64> = [hash]
        func assertNew(_ changed: [UInt16], _ what: String, line: UInt = #line) {
            let h = Document.contentHash(String(utf16CodeUnits: changed, count: changed.count) as NSString)
            XCTAssertTrue(seen.insert(h).inserted, what, line: line)
        }
        for at in [0, 3, 4, 7, 8, 12, 15, 16, 65_531, 65_535, 65_536, 65_540, 65_548, units.count - 14, units.count - 5, units.count - 1] {
            var changed = units
            changed[at] ^= 1
            assertNew(changed, "a change at \(at)")
        }
        // The same words in other places: within a lane, across lanes and across the end of a block.
        for (a, b) in [(0, 16), (0, 4), (4, 12), (65_532, 65_536), (32, 65_552)] {
            var changed = units
            changed.replaceSubrange(a..<a + 4, with: Array("WXYZ".utf16))
            changed.replaceSubrange(b..<b + 4, with: Array("wxyz".utf16))
            assertNew(changed, "WXYZ at \(a), wxyz at \(b)")
            changed.replaceSubrange(a..<a + 4, with: Array("wxyz".utf16))
            changed.replaceSubrange(b..<b + 4, with: Array("WXYZ".utf16))
            assertNew(changed, "wxyz at \(a), WXYZ at \(b)")
        }
        assertNew(Array(units.dropLast()), "one unit shorter")
        assertNew(units + [0], "a trailing NUL")
        assertNew([], "empty")
        assertNew([0], "one NUL")
        assertNew([0, 0], "two NULs")
    }

    func testUndoingBackToTheSavedTextClearsTheUnsavedMark() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("saved.txt")
        try String(repeating: "one line of the saved file\n", count: 3_000).write(to: url, atomically: true, encoding: .utf8)
        let doc = try Document(contentsOf: url)
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.textView.insertText("edit", replacementRange: NSRange(location: 40_000, length: 0))
        XCTAssertTrue(doc.isDirty)
        doc.undoManager.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(doc.isDirty)
        doc.undoManager.redo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(doc.isDirty)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TovriTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
