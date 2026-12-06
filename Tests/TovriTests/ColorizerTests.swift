import AppKit
import XCTest
@testable import Tovri

/// The colorizer colors only the lines an edit touched or whose lexer state changed, so these
/// compare what it leaves on screen with a document colored from scratch.
final class ColorizerTests: XCTestCase {
    /// A layout manager with its own colorizer on a document, as each editor view has.
    private final class View {
        let layoutManager = RecordingLayoutManager()
        let colorizer: Colorizer
        private let document: Document

        init(_ document: Document) {
            self.document = document
            layoutManager.addTextContainer(NSTextContainer(size: NSSize(width: 1e7, height: 1e7)))
            document.textStorage.addLayoutManager(layoutManager)
            colorizer = Colorizer(document: document, layoutManager: layoutManager)
        }

        deinit { document.textStorage.removeLayoutManager(layoutManager) }

        func colorize(lines: ClosedRange<Int>? = nil) {
            let all = NSRange(location: 0, length: document.length)
            guard let lines else { return colorizer.colorize(all) }
            let start = document.lines.start(of: lines.lowerBound)
            let end = NSMaxRange(document.lines.range(of: lines.upperBound, textLength: document.length))
            colorizer.colorize(NSRange(location: start, length: end - start))
        }

        /// The color shown for every UTF-16 unit of the given lines.
        func colors(lines: ClosedRange<Int>? = nil) -> [NSColor?] {
            let lines = lines ?? 0...(document.lines.count - 1)
            let start = document.lines.start(of: lines.lowerBound)
            let end = NSMaxRange(document.lines.range(of: lines.upperBound, textLength: document.length))
            return (start..<end).map { layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: $0, effectiveRange: nil) as? NSColor }
        }
    }

    private final class RecordingLayoutManager: NSLayoutManager {
        var colored: [NSRange] = []

        override func addTemporaryAttribute(_ attrName: NSAttributedString.Key, value: Any, forCharacterRange charRange: NSRange) {
            colored.append(charRange)
            super.addTemporaryAttribute(attrName, value: value, forCharacterRange: charRange)
        }
    }

    private struct Random {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(max(1, bound)))
        }
    }

    private func language(_ id: String) -> Language { LanguageRegistry.shared.language(id: id)! }

    private func source(_ id: String) -> String {
        switch id {
        case "python":
            return (0..<60).map { "def f\($0)(a, b=\"s\($0)\"):\n    return a + \($0)  # c\($0)\n" }.joined()
        case "markdown":
            return (0..<60).map { "# Title \($0)\n\nSome *text* and `code` here.\n\n```js\nconst v\($0) = \"s\";\n```\n" }.joined()
        default:
            return (0..<120).map { "const v\($0) = \"s\($0)\" + `t${\($0)}`; // c\($0)\nfunction f\($0)() { return \($0); }\n" }.joined()
        }
    }

    private func assertMatchesAFreshDocument(_ view: View, _ doc: Document, lines: ClosedRange<Int>? = nil,
                                             _ message: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        let fresh = Document(text: doc.string as String, name: "fresh", language: doc.language)
        let reference = View(fresh)
        reference.colorize()
        let shown = view.colors(lines: lines), expected = reference.colors(lines: lines)
        guard shown != expected else { return }
        let at = (0..<min(shown.count, expected.count)).first { shown[$0] != expected[$0] } ?? min(shown.count, expected.count)
        let base = doc.lines.start(of: lines?.lowerBound ?? 0)
        XCTFail("colors differ from a fresh document on line \(doc.lines.line(containing: base + at) + 1): \(message())", file: file, line: line)
    }

    func testColorsAfterRandomEditsMatchColoringFromScratch() {
        let snippets = ["x", " ", "\n", "/*", "*/", "\"", "'", "`", "${", "}", "// note\n", "\"\"\"", "```\n", "# ", "\n\n", "let a = 1;\n",
                        "/* open\n", "end */\n", "<<EOF\n", "é😀"]
        for (seed, id) in [(1, "javascript"), (2, "javascript"), (3, "python"), (4, "markdown")] {
            var random = Random(state: UInt64(seed))
            let doc = Document(text: source(id), name: "edit", language: language(id))
            let view = View(doc)
            view.colorize()
            for step in 0..<160 {
                let length = doc.length
                let at = random.next(length + 1)
                var range = NSRange(location: at, length: 0)
                var text = ""
                switch random.next(4) {
                case 0: range.length = min(random.next(40), length - at)
                case 1:
                    range.length = min(random.next(6), length - at)
                    text = snippets[random.next(snippets.count)]
                default: text = snippets[random.next(snippets.count)]
                }
                // An edit that starts or ends inside a surrogate pair would leave half a character.
                range = (doc.string as NSString).rangeOfComposedCharacterSequences(for: range)
                doc.textStorage.replaceCharacters(in: range, with: text)
                let message = "\(id), seed \(seed), step \(step): replaced \(range) with \(text.debugDescription)"
                // Mostly a window is colored, as scrolling does; lines outside it catch up when shown.
                if step % 8 == 7 {
                    view.colorize()
                    assertMatchesAFreshDocument(view, doc, message)
                } else {
                    let first = random.next(doc.lines.count)
                    let window = first...min(doc.lines.count - 1, first + random.next(30))
                    view.colorize(lines: window)
                    assertMatchesAFreshDocument(view, doc, lines: window, message)
                }
            }
            view.colorize()
            assertMatchesAFreshDocument(view, doc, "\(id), seed \(seed): at the end")
        }
    }

    func testEveryViewOfADocumentFollowsEditsAndStatesWorkedOutForAnother() {
        var random = Random(state: 7)
        let doc = Document(text: source("javascript"), name: "split", language: language("javascript"))
        let top = View(doc), bottom = View(doc)
        top.colorize()
        bottom.colorize()
        for step in 0..<80 {
            let at = random.next(doc.length + 1)
            let text = ["/*", "*/", "`", "\n", "x", "\"", "// c\n"][random.next(7)]
            let range = NSRange(location: at, length: min(random.next(3), doc.length - at))
            doc.textStorage.replaceCharacters(in: range, with: text)
            let message = "step \(step): replaced \(range) with \(text.debugDescription)"
            // One view colors the start of the file and the other the whole of it, which works out
            // states the first never asked for.
            let window = 0...min(doc.lines.count - 1, 20 + random.next(40))
            top.colorize(lines: window)
            assertMatchesAFreshDocument(top, doc, lines: window, message)
            bottom.colorize()
            assertMatchesAFreshDocument(bottom, doc, message)
            if step % 5 == 4 {
                top.colorize()
                assertMatchesAFreshDocument(top, doc, message)
            }
        }
    }

    func testTypingColorsOnlyTheLinesThatChanged() {
        let doc = Document(text: source("javascript"), name: "typing", language: language("javascript"))
        let view = View(doc)
        view.colorize()
        func recolored(after edit: () -> Void) -> Set<Int> {
            edit()
            view.layoutManager.colored = []
            view.colorize()
            return Set(view.layoutManager.colored.map { doc.lines.line(containing: $0.location) })
        }
        let line100 = doc.lines.start(of: 100)
        XCTAssertEqual(recolored { doc.textStorage.replaceCharacters(in: NSRange(location: line100 + 6, length: 0), with: "x") }, [100])
        XCTAssertEqual(recolored { doc.textStorage.replaceCharacters(in: NSRange(location: line100 + 6, length: 1), with: "") }, [100])
        XCTAssertEqual(recolored {}, [], "nothing changed, so nothing is colored again")
        // A new line splits one in two; the lines below move down with their colors.
        XCTAssertEqual(recolored { doc.textStorage.replaceCharacters(in: NSRange(location: line100 + 6, length: 0), with: "\n") }, [100, 101])
        XCTAssertEqual(recolored { doc.textStorage.replaceCharacters(in: NSRange(location: line100 + 6, length: 1), with: "") }, [100])
        // Opening a comment changes how every line below starts, up to the line that closes it.
        let line110 = doc.lines.start(of: 110)
        doc.textStorage.replaceCharacters(in: NSRange(location: line110, length: 0), with: "*/ ")
        view.colorize()
        XCTAssertEqual(recolored { doc.textStorage.replaceCharacters(in: NSRange(location: line100, length: 0), with: "/* ") }, Set(100...110))
        assertMatchesAFreshDocument(view, doc, "after opening a comment that ends ten lines down")
        XCTAssertEqual(recolored { doc.textStorage.replaceCharacters(in: NSRange(location: line100, length: 3), with: "") }, Set(100...110))
        assertMatchesAFreshDocument(view, doc, "after removing the comment's start")
    }

    func testReloadingAndChangingTheLanguageColorEverythingAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tovri-colors-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("file.js")
        try source("javascript").write(to: url, atomically: true, encoding: .utf8)
        let doc = try Document(contentsOf: url)
        let view = View(doc)
        view.colorize()
        assertMatchesAFreshDocument(view, doc, "as opened")

        // Another program rewrote part of the file: the reload replaces only that part.
        var lines = source("javascript").components(separatedBy: "\n")
        lines[40] = "/* now a comment"
        lines.insert("still a comment */ const added = `yes`;", at: 44)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        try doc.reload()
        view.colorize()
        assertMatchesAFreshDocument(view, doc, "after reloading a changed file")

        doc.setLanguage(language("python"))
        view.colorizer.clearAll()
        view.colorize()
        assertMatchesAFreshDocument(view, doc, "after changing the language")

        doc.replaceAllContent(source("python"))
        view.colorizer.clearAll()
        view.colorize()
        assertMatchesAFreshDocument(view, doc, "after replacing the text")
    }
}
