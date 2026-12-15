import AppKit
import XCTest
@testable import Tovri

final class EditorCoreRegressionTests: XCTestCase {
    private func makeEditor(_ text: String, lang: Language? = nil) -> EditorView {
        _ = NSApplication.shared
        let doc = Document(text: text, name: "Probe", language: lang ?? LanguageRegistry.shared.plain)
        let editor = EditorView(document: doc)
        editor.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        editor.layoutSubtreeIfNeeded()
        return editor
    }

    private func withController(_ body: (MainWindowController) throws -> Void) rethrows {
        _ = NSApplication.shared
        let controller = MainWindowController()
        defer {
            controller.teardown()
            controller.window?.delegate = nil
            controller.window?.close()
        }
        try body(controller)
    }

    private func temporaryDirectory() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("tovri-core-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testANewEditorShowsAndEditsItsDocument() {
        // The document's text is attached after the views are built, so check nothing was left unconnected.
        let e = makeEditor("first line\nsecond line\n", lang: LanguageRegistry.shared.language(id: "swift"))
        defer { e.close() }
        let doc = e.document
        XCTAssertTrue(e.textView.textStorage === doc.textStorage)
        XCTAssertTrue(e.layoutManager.textStorage === doc.textStorage)
        XCTAssertTrue(e.textView.layoutManager === e.layoutManager)
        XCTAssertEqual(e.textView.string, "first line\nsecond line\n")
        XCTAssertEqual(e.textView.selectedRange(), NSRange(location: 0, length: 0))
        XCTAssertFalse(e.textView.isRichText)
        XCTAssertEqual(e.textView.typingAttributes[.font] as? NSFont, doc.font)
        XCTAssertGreaterThan(e.layoutManager.numberOfGlyphs, 0)
        XCTAssertGreaterThan(e.textView.caretRect(at: doc.lines.start(of: 1)).minY, e.textView.caretRect(at: 0).minY)

        e.textView.insertText("let x = 1\n", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(doc.string as String, "let x = 1\nfirst line\nsecond line\n")
        XCTAssertEqual(doc.lines.count, 4)
        XCTAssertEqual(e.textView.selectedRange(), NSRange(location: 10, length: 0))
        XCTAssertNotNil(e.layoutManager.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil), "let is colored")
        doc.undoManager.undo()
        XCTAssertEqual(doc.string as String, "first line\nsecond line\n")

        // A second view of the same document follows the first.
        let other = EditorView(document: doc)
        defer { other.close() }
        e.textView.insertText("shared ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(other.textView.string, "shared first line\nsecond line\n")
    }

    func testCaretColumnExpandsTabsOnLinesOfAnyLength() {
        // 4-wide tabs: a tab moves to the next multiple of 4. The line is read 4,096 units at a time.
        let long = String(repeating: "ab\tc", count: 3_000) + "\té😀\tend"
        let e = makeEditor("x\ty\n" + long + "\nlast")
        defer { e.close() }
        let tv = e.textView
        XCTAssertEqual(e.document.indentWidth, 4)
        XCTAssertEqual([0, 1, 2, 3].map { tv.visualColumn(of: $0, lineStart: 0) }, [0, 1, 4, 5])
        let units = Array(long.utf16)
        let start = e.document.lines.start(of: 1)
        var expected = [0]
        for u in units { expected.append(u == 9 ? expected.last! + 4 - expected.last! % 4 : expected.last! + 1) }
        for at in [0, 1, 3, 4, 4_095, 4_096, 4_097, 8_192, 11_999, units.count - 1, units.count] {
            XCTAssertEqual(tv.visualColumn(of: start + at, lineStart: start), expected[at], "column \(at)")
        }
        XCTAssertEqual(tv.visualColumn(of: e.document.length, lineStart: e.document.lines.start(of: 2)), 4)
        XCTAssertEqual(tv.visualColumn(of: start, lineStart: start + 5), 0)
    }

    func testSwapCaseHandlesCharactersThatChangeLength() {
        let e = makeEditor("straße Ǆ")
        defer { e.close() }
        e.textView.setSelectedRange(NSRange(location: 0, length: e.document.length))
        e.textView.swapCase(nil)
        XCTAssertEqual(e.document.string as String, "STRASSE ǆ")
    }

    func testSnakeAndCamelCaseSplitWordsOnceAndKeepAcronyms() {
        func convert(_ text: String, _ command: (EditorTextView) -> Void) -> String {
            let e = makeEditor(text)
            defer { e.close() }
            e.textView.setSelectedRange(NSRange(location: 0, length: e.document.length))
            command(e.textView)
            return e.document.string as String
        }
        let snake: [(String, String)] = [
            ("Hello World", "hello_world"), ("fooBar", "foo_bar"), ("foo-Bar", "foo_bar"),
            ("parseHTTPResponse", "parse_http_response"), ("_privateValue", "_private_value"),
            ("already_snake", "already_snake"), ("md5Hash\nTwoLines", "md5_hash\ntwo_lines"),
            ("    fooBar\n\tbazQux  ", "    foo_bar\n\tbaz_qux  "), ("  _privateValue", "  _private_value"),
        ]
        for (input, expected) in snake { XCTAssertEqual(convert(input) { $0.snakeCase(nil) }, expected, input) }
        let camel: [(String, String)] = [
            ("hello_world", "helloWorld"), ("FooBar", "fooBar"), ("fooBar", "fooBar"),
            ("HTTP_SERVER", "httpServer"), ("parseHTTPResponse", "parseHttpResponse"), ("__init_value__", "__initValue__"),
        ]
        for (input, expected) in camel { XCTAssertEqual(convert(input) { $0.camelCase(nil) }, expected, input) }
    }

    func testTitleCaseKeepsCapitalsInsideWords() {
        let cases: [(String, String)] = [
            ("hello world", "Hello World"), ("NASA and McDonald", "NASA And McDonald"),
            ("don't stop", "Don't Stop"), ("'quoted' text", "'Quoted' Text"),
            ("3d-model v2", "3d-Model V2"), ("ǆungla straße", "ǅungla Straße"),
        ]
        for (input, expected) in cases { XCTAssertEqual(EditorTextView.titleCased(input), expected, input) }
    }

    func testWindowCommandsAreNotTakenByAppKitClassesEarlierInTheResponderChain() {
        _ = NSApplication.shared
        var actions: [Selector] = []
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let sub = item.submenu { walk(sub) } else if let a = item.action { actions.append(a) }
            }
        }
        walk(MainMenu.build(recentMenu: NSMenu()))
        let controllerActions = actions.filter {
            class_respondsToSelector(MainWindowController.self, $0) && !class_respondsToSelector(NSWindowController.self, $0)
        }
        XCTAssertTrue(controllerActions.contains(#selector(MainWindowController.toggleSidebarCommand(_:))))
        let earlier: [AnyClass] = [NSWindow.self, NSTextView.self, NSScrollView.self, NSClipView.self, NSView.self]
        for action in controllerActions {
            for cls in earlier where class_respondsToSelector(cls, action) {
                XCTFail("\(NSStringFromClass(cls)) handles \(NSStringFromSelector(action)) before the window controller")
            }
        }
    }

    func testReadOnlyDocumentsDisableEveryEditingCommand() {
        let e = makeEditor("    a\n")
        defer { e.close() }
        e.document.isReadOnly = true
        for action in EditorTextView.editingActions {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            XCTAssertFalse(e.textView.validateUserInterfaceItem(item), NSStringFromSelector(action))
        }
        let tabs = e.document.indentUsesTabs
        e.textView.convertIndentationToTabs(nil)
        e.textView.convertIndentationToSpaces(nil)
        XCTAssertEqual(e.document.indentUsesTabs, tabs)
        XCTAssertEqual(e.document.string as String, "    a\n")
    }

    func testSaveAsRunsTheCleanupsOfTheFolderItSavesInto() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("a.txt")
        try "one  \ntwo".write(to: source, atomically: true, encoding: .utf8)
        let project = dir.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "root = true\n[*]\ntrim_trailing_whitespace = true\ninsert_final_newline = true\n"
            .write(to: project.appendingPathComponent(".editorconfig"), atomically: true, encoding: .utf8)
        try withController { controller in
            let doc = try XCTUnwrap(controller.open(url: source))
            controller.rootView.layoutSubtreeIfNeeded()
            let target = project.appendingPathComponent("b.txt")
            var saved: Bool?
            controller.write(doc, to: target) { saved = $0 }
            XCTAssertEqual(saved, true)
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "one\ntwo\n")
            XCTAssertEqual(doc.url, target)
        }
    }

    func testOverlappingMultiCaretDeletionsMerge() {
        let words = makeEditor("foo bar")
        defer { words.close() }
        words.textView.setAllSelections([NSRange(location: 5, length: 0), NSRange(location: 7, length: 0)])
        words.textView.doCommand(by: #selector(NSResponder.deleteWordBackward(_:)))
        XCTAssertEqual(words.document.string as String, "foo ")

        let line = makeEditor("abcdef")
        defer { line.close() }
        line.textView.setAllSelections([NSRange(location: 3, length: 0), NSRange(location: 6, length: 0)])
        line.textView.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:)))
        XCTAssertEqual(line.document.string as String, "")
    }

    func testDeleteLineOnTheEmptyLastLine() {
        let e = makeEditor("a\nb\n")
        defer { e.close() }
        e.textView.setAllSelections([NSRange(location: 4, length: 0)])
        e.textView.deleteLine(nil)
        XCTAssertEqual(e.document.string as String, "a\nb")
    }

    func testDuplicateLineKeepsSelectionsOnTheirText() {
        let e = makeEditor("abcdef\nxyz\n")
        defer { e.close() }
        e.textView.setAllSelections([NSRange(location: 1, length: 0), NSRange(location: 3, length: 2)])
        e.textView.duplicateLine(nil)
        let s = e.document.string
        for r in e.textView.allSelections where r.length > 0 { XCTAssertEqual(s.substring(with: r), "de") }
    }

    func testPreservedSelectionsInsideAndBetweenEditsSurviveUndoAndRedo() {
        let e = makeEditor("0123456789abc")
        defer { e.close() }
        let tv = e.textView
        let before = [NSRange(location: 0, length: 1), NSRange(location: 2, length: 2), NSRange(location: 6, length: 0),
                      NSRange(location: 8, length: 2), NSRange(location: 12, length: 0)]
        let after = [NSRange(location: 1, length: 1), NSRange(location: 3, length: 1), NSRange(location: 6, length: 0),
                     NSRange(location: 8, length: 4), NSRange(location: 13, length: 0)]
        tv.setAllSelections(before)
        tv.performEdits([
            TextEdit(NSRange(location: 0, length: 0), "_"),
            TextEdit(NSRange(location: 2, length: 4), "x"),
            TextEdit(NSRange(location: 6, length: 0), "\u{1F600}"),
            TextEdit(NSRange(location: 8, length: 1), "abc"),
            TextEdit(NSRange(location: 10, length: 1), ""),
        ], selection: .preserve)
        XCTAssertEqual(tv.allSelections, after)
        e.document.undoManager.undo()
        XCTAssertEqual(tv.allSelections, before)
        e.document.undoManager.redo()
        XCTAssertEqual(tv.allSelections, after)
    }

    func testInsertLineBeforeKeepsEveryCaretWhenInsertionsShareAnOffset() {
        let e = makeEditor("abc\n")
        defer { e.close() }
        let tv = e.textView
        let undo = e.document.undoManager
        undo.groupsByEvent = false
        let originalCarets = [NSRange(location: 0, length: 0), NSRange(location: 2, length: 0)]
        tv.setAllSelections(originalCarets)
        undo.beginUndoGrouping()
        tv.insertLineBefore(nil)
        undo.endUndoGrouping()
        let insertedCarets = [NSRange(location: 0, length: 0), NSRange(location: 1, length: 0)]
        XCTAssertEqual(e.document.string as String, "\n\nabc\n")
        XCTAssertEqual(tv.allSelections, insertedCarets)
        undo.undo()
        XCTAssertEqual(e.document.string as String, "abc\n")
        XCTAssertEqual(tv.allSelections, originalCarets)
        undo.redo()
        XCTAssertEqual(tv.allSelections, insertedCarets)
        undo.beginUndoGrouping()
        tv.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        undo.endUndoGrouping()
        XCTAssertEqual(e.document.string as String, "X\nX\nabc\n")
    }

    func testCoalescedInsertionsKeepCustomSelections() {
        let e = makeEditor("end")
        defer { e.close() }
        e.textView.performEdits([
            TextEdit(NSRange(location: 0, length: 0), "ab", selection: NSRange(location: 0, length: 1)),
            TextEdit(NSRange(location: 0, length: 0), "cd", selection: NSRange(location: 1, length: 0)),
        ])
        XCTAssertEqual(e.document.string as String, "abcdend")
        XCTAssertEqual(e.textView.allSelections, [NSRange(location: 0, length: 1), NSRange(location: 3, length: 0)])
    }

    func testDroppedWindowsTextIsNormalized() {
        let e = makeEditor("x\n")
        defer { e.close() }
        let pb = NSPasteboard(name: NSPasteboard.Name("tovri-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.declareTypes([.string], owner: nil)
        pb.setString("a\r\nb", forType: .string)
        e.textView.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(e.textView.readSelection(from: pb, type: .string))
        XCTAssertEqual(e.document.string.range(of: "\r").location, NSNotFound)
    }

    func testReplaceAllWithManyMatchesIsFastAndUndoable() {
        let state = FindState.shared
        let saved = (state.query, state.replacement, state.regex, state.caseSensitive, state.wholeWord)
        defer { (state.query, state.replacement, state.regex, state.caseSensitive, state.wholeWord) = saved }
        state.query = "foo"; state.replacement = "barx"; state.regex = false; state.caseSensitive = true; state.wholeWord = false
        let n = 40_000
        let e = makeEditor(String(repeating: "foo ", count: n))
        defer { e.close() }
        e.showFindBar(replace: true)
        let start = Date()
        e.findBar!.replaceAll()
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(e.document.length, n * 5)
        e.document.undoManager.undo()
        XCTAssertEqual(e.document.string as String, String(repeating: "foo ", count: n))
    }

    func testLayoutWithThousandsOfFoldsStaysFast() {
        var s = ""
        for i in 0..<2000 { s += "def f\(i)():\n    a = \(i)\n    b = a + 1\n    return b\n\n" }
        let e = makeEditor(s, lang: LanguageRegistry.shared.language(id: "python"))
        defer { e.close() }
        e.foldAll()
        XCTAssertGreaterThan(e.folds.count, 1000)
        let start = Date()
        e.layoutManager.ensureLayout(for: e.textContainer)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        // The gutter asks for every line it draws whether a fold starts at the line's end.
        let starts = Set(e.folds.map(\.location))
        for line in 0..<e.document.lines.count {
            let end = NSMaxRange(e.document.lines.range(of: line, textLength: e.document.length))
            XCTAssertEqual(e.layoutManager.hasFold(startingAt: end), starts.contains(end), "line \(line)")
        }
        e.unfoldAll()
        XCTAssertFalse(e.layoutManager.hasFold(startingAt: starts.min() ?? 0))
    }

    func testLineNumbersAreAsWideAsTheirDigits() {
        // The gutter right-aligns each number from its digit count instead of measuring it.
        for size in [9.0, 11, 12, 13, 14.5, 18, 24] as [CGFloat] {
            for weight in [NSFont.Weight.regular, .medium] {
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)]
                let digit = ("8" as NSString).size(withAttributes: attrs).width
                for number in ["1", "7", "10", "11", "147", "1000", "2047", "99999", "1234567", "20000000"] {
                    XCTAssertEqual((number as NSString).size(withAttributes: attrs).width, CGFloat(number.count) * digit, accuracy: 0.01,
                                   "\(number) at \(size) pt")
                }
            }
        }
    }

    func testReopeningADiscardedDocumentReadsTheFile() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.txt")
        let b = dir.appendingPathComponent("b.txt")
        try Data("disk a\n".utf8).write(to: a)
        try Data("disk b\n".utf8).write(to: b)
        try withController { c in
            try autoreleasepool {
                let docA = try XCTUnwrap(c.open(url: a))
                let tv = try XCTUnwrap(c.activeEditor?.textView)
                tv.insertText("UNSAVED ", replacementRange: NSRange(location: 0, length: 0))
                _ = c.open(url: b)
                let g = c.activeGroup
                if let i = g.index(of: docA) { g.removeTab(at: i) }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let reopened = try XCTUnwrap(c.open(url: a))
            XCTAssertEqual(reopened.string as String, "disk a\n")
            XCTAssertFalse(reopened.isDirty)
        }
    }

    func testRenamingAFolderMovesOpenFilesInside() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sub = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f = sub.appendingPathComponent("main.txt")
        try Data("hello\n".utf8).write(to: f)
        try withController { c in
            let doc = try XCTUnwrap(c.open(url: f))
            let dest = dir.appendingPathComponent("lib")
            try FileManager.default.moveItem(at: sub, to: dest)
            c.sidebar(c.sidebar, didMove: sub, to: dest)
            XCTAssertEqual(doc.url?.standardizedFileURL.path, dest.appendingPathComponent("main.txt").standardizedFileURL.path)
            XCTAssertNoThrow(try doc.save())
        }
    }
}
