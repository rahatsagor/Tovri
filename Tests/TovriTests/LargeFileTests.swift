import AppKit
import CryptoKit
import XCTest
@testable import Tovri

final class LargeFileTests: XCTestCase {
    func testASCIILineIndexMatchesTheGeneralScan() {
        for text in ["", "one", "one\n", "\n\nthree\n", "a\nbb\nccc\ndddd", String(repeating: "x = 1\n", count: 5_000) + "tail"] {
            let fast = LineIndex(), slow = LineIndex()
            XCTAssertTrue(fast.rebuild(fromASCII: text))
            slow.rebuild(from: text as NSString)
            XCTAssertEqual(fast.starts, slow.starts, text.prefix(20).debugDescription)
        }
        let index = LineIndex()
        index.rebuild(from: "keep\nme" as NSString)
        XCTAssertFalse(index.rebuild(fromASCII: "café\nnaïve\n"), "text beyond ASCII uses the general scan")
        XCTAssertFalse(index.rebuild(fromASCII: "emoji 😀\n"))
        XCTAssertEqual(index.starts, [0, 5], "a refused rebuild leaves the index alone")
    }

    func testALargeFilesFingerprintIsTheHashOfItsBytesEvenWhenComputedInTheBackground() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tovri-fp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (name, bytes) in [("big.log", PendingFingerprint.backgroundThreshold + 4096), ("small.log", 4096)] {
            let url = dir.appendingPathComponent(name)
            let data = Data(String(repeating: "14:00:01 INFO line\n", count: bytes / 19 + 1).utf8)
            try data.write(to: url)
            let doc = try Document(contentsOf: url)
            XCTAssertEqual(doc.lastReadDiskFingerprint, Data(SHA256.hash(data: data)), name)
            XCTAssertEqual(doc.lines.count, bytes / 19 + 2, name)
            XCTAssertTrue(doc.matchesBackupDiskVersion(doc.lastReadDiskStamp, fingerprint: Data(SHA256.hash(data: data))), name)
        }
    }

    func testSharedPrefixAndSuffixMatchACharacterByCharacterScan() {
        func slowPrefix(_ a: NSString, _ b: NSString) -> Int {
            var p = 0
            while p < min(a.length, b.length) && a.character(at: p) == b.character(at: p) { p += 1 }
            return p
        }
        func slowSuffix(_ a: NSString, _ b: NSString, limit: Int) -> Int {
            var s = 0
            while s < min(limit, a.length, b.length) && a.character(at: a.length - 1 - s) == b.character(at: b.length - 1 - s) { s += 1 }
            return s
        }
        // Blocks are 65,536 units long, so the differences sit before, on and after a block's edge.
        let base = String(repeating: "0123456789abcdef", count: 9_000)
        var cases: [(String, String)] = [("", ""), ("", "a"), ("same", "same"), ("abc", "abd"), ("xbc", "abc"), ("ab", "abab"), (base, base)]
        for at in [0, 1, 65_535, 65_536, 65_537, 131_071, 131_072, 143_999] {
            var changed = Array(base.utf16)
            changed[at] = 0x7A
            cases.append((base, String(utf16CodeUnits: changed, count: changed.count)))
            cases.append((base, String(base.prefix(at)) + "é😀" + String(base.dropFirst(at))))
            cases.append((String(base.dropFirst(at)), base))
        }
        cases.append((base, base + "appended\n"))
        for (a, b) in cases {
            for (x, y) in [(a as NSString, b as NSString), (b as NSString, a as NSString)] {
                XCTAssertEqual(Document.commonPrefixLength(x, y), slowPrefix(x, y))
                for limit in [0, 1, 70_000, Int.max] {
                    XCTAssertEqual(Document.commonSuffixLength(x, y, limit: limit), slowSuffix(x, y, limit: limit), "limit \(limit)")
                }
            }
        }
    }

    func testReloadingAChangedLargeFileKeepsEverythingAroundTheChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tovri-reload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("app.log")
        let lines = (0..<12_000).map { "14:00:\($0 % 60) INFO request \($0) handled 😀" }
        var text = lines.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let doc = try Document(contentsOf: url)
        let editor = EditorView(document: doc)
        defer { editor.close() }
        // An emoji replaced by another shares its first UTF-16 unit, so the difference starts mid-character.
        var edited = lines
        edited[7_000] = "14:00:00 WARN request 7000 handled 😁"
        for next in [text + "tail one\ntail two\n", edited.joined(separator: "\n") + "\n", String(text.dropLast(40_000)), text] {
            text = next
            try text.write(to: url, atomically: true, encoding: .utf8)
            try doc.reload()
            XCTAssertTrue(doc.string.isEqual(to: text))
            let fresh = LineIndex()
            fresh.rebuild(from: doc.string)
            XCTAssertEqual(doc.lines.starts, fresh.starts)
            XCTAssertFalse(doc.isDirty)
        }
    }

    private func withLargeEditor(_ text: String, _ body: (EditorView) throws -> Void) rethrows {
        _ = NSApplication.shared
        let doc = Document(text: text, name: "Large.d.ts", language: LanguageRegistry.shared.plain)
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.textView.scrollPastEnd = true
        editor.setWordWrap(false)
        editor.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
        editor.needsLayout = true
        editor.layoutSubtreeIfNeeded()
        editor.minimap.frame = NSRect(x: 0, y: 0, width: 100, height: 700)
        try body(editor)
    }

    func testEndOfLargeFileDoesNotHaveAnEmptyScrollableTail() {
        let lines = String(repeating: "export interface Example { value: string }\n", count: 16_364)
        for suffix in ["", "last line without a newline"] {
            withLargeEditor(lines + suffix) { editor in
                editor.goTo(line: editor.document.lines.count)
                editor.scrollPosition = CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude)
                let last = editor.textView.caretRect(at: editor.document.length)
                XCTAssertTrue(editor.textView.visibleRect.intersects(last), "EOF must remain visible at maximum scroll")
                XCTAssertLessThanOrEqual(editor.textView.frame.height - last.maxY, 700)
            }
        }
    }

    func testMinimapShowsEOFAsSoonAsTheLastSourceLineIsVisible() throws {
        try withLargeEditor(String(repeating: "line\n", count: 16_364)) { editor in
            editor.goTo(line: editor.document.lines.count)
            let geometry = try XCTUnwrap(editor.minimap.geometry())
            XCTAssertEqual(geometry.start + geometry.visibleRows, editor.document.lines.count)
            XCTAssertEqual(geometry.viewportY + geometry.viewportHeight, geometry.contentHeight, accuracy: 0.5)
            editor.scrollPosition = CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude)
            let atLimit = try XCTUnwrap(editor.minimap.geometry())
            XCTAssertEqual(atLimit.viewportY + atLimit.viewportHeight, atLimit.contentHeight, accuracy: 0.5)
        }
    }

    func testMinimapViewportExcludesEstimatedOffscreenLines() throws {
        try withLargeEditor(String(repeating: "line\n", count: 16_364)) { editor in
            let geometry = try XCTUnwrap(editor.minimap.geometry())
            let maximumVisibleLines = Int(ceil(editor.textView.visibleRect.height / editor.textView.lineHeight)) + 2
            XCTAssertLessThanOrEqual(geometry.visibleLineCount, maximumVisibleLines)
            XCTAssertLessThan(geometry.viewportHeight, geometry.contentHeight)
        }
    }

    func testMinimapClickTargetsTheSourceLineUnderThePointer() throws {
        try withLargeEditor(String(repeating: "line\n", count: 20_000)) { editor in
            editor.scrollLineToTop(8000)
            let geometry = try XCTUnwrap(editor.minimap.geometry())
            let target = geometry.start + 30
            let rowHeight = geometry.contentHeight / CGFloat(geometry.visibleRows)
            editor.minimap.scroll(toMinimapY: 30.5 * rowHeight)
            let location = editor.document.lines.start(of: target)
            XCTAssertTrue(editor.textView.visibleRect.intersects(editor.textView.caretRect(at: location)),
                          "Clicking the minimap must show that source line instead of jumping by a global pixel fraction")
        }
    }

    func testFullLayoutUpdatesTheEOFScrollLimit() {
        withLargeEditor(String(repeating: "line\n", count: 16_364)) { editor in
            editor.goTo(line: editor.document.lines.count)
            editor.layoutManager.ensureLayout(for: editor.textContainer)
            editor.textView.sizeToFit()
            editor.scrollPosition = CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude)
            XCTAssertTrue(editor.textView.visibleRect.intersects(editor.textView.caretRect(at: editor.document.length)))
        }
    }

    func testMinimapDragReachesTheTrueEndOfTheFile() throws {
        try withLargeEditor(String(repeating: "line\n", count: 16_364)) { editor in
            let geometry = try XCTUnwrap(editor.minimap.geometry())
            editor.minimap.dragViewport(toMinimapY: geometry.contentHeight, grabOffset: 0)
            let last = editor.textView.caretRect(at: editor.document.length)
            XCTAssertTrue(editor.textView.visibleRect.intersects(last), "minimap=\(geometry), visible=\(editor.textView.visibleRect), EOF=\(last), frame=\(editor.textView.frame)")
            let atEnd = try XCTUnwrap(editor.minimap.geometry())
            XCTAssertEqual(atEnd.viewportY + atEnd.viewportHeight, atEnd.contentHeight, accuracy: 0.5)
        }
    }

    func testWrappedLargeFileStopsAtItsVisualEndAfterResizing() {
        let paragraph = String(repeating: "long wrapped text ", count: 40) + "\n"
        withLargeEditor(String(repeating: paragraph, count: 2000)) { editor in
            editor.setWordWrap(true)
            for width: CGFloat in [700, 1100] {
                editor.frame.size.width = width
                editor.needsLayout = true
                editor.layoutSubtreeIfNeeded()
                editor.goTo(line: editor.document.lines.count)
                editor.scrollPosition = CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude)
                XCTAssertTrue(editor.textView.visibleRect.intersects(editor.textView.caretRect(at: editor.document.length)))
            }
        }
    }

    func testLargeFileWithoutScrollPastEndStopsAtTheLastLine() {
        withLargeEditor(String(repeating: "line\n", count: 16_364)) { editor in
            editor.textView.scrollPastEnd = false
            editor.goTo(line: editor.document.lines.count)
            editor.scrollPosition = CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude)
            let last = editor.textView.caretRect(at: editor.document.length)
            XCTAssertEqual(editor.textView.visibleRect.maxY, last.maxY + editor.textView.textContainerInset.height, accuracy: 1)
        }
    }

    func testPaintingMultipleCursorsLeavesDistantLinesUnlaid() throws {
        try withLargeEditor(String(repeating: "item = 42\n", count: 20_000)) { editor in
            let tv = editor.textView
            let lm = editor.layoutManager
            let offscreen = editor.document.lines.start(of: 400)
            XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), offscreen)
            let bitmap = try XCTUnwrap(tv.bitmapImageRepForCachingDisplay(in: tv.visibleRect))
            for length in [0, 4] {
                let ranges = (0..<500).map { NSRange(location: editor.document.lines.start(of: $0), length: length) }
                tv.setAllSelections(ranges, primaryLocation: 0, scroll: false)
                tv.cacheDisplay(in: tv.visibleRect, to: bitmap)
                XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), offscreen)
            }
        }
    }

    func testRestoringWrappedProseLeavesMostOfTheParagraphUnlaid() throws {
        _ = NSApplication.shared
        let text = String(repeating: "At the river, বাংলা লেখা, café and 📚. ", count: 30_000)
        let doc = Document(text: text, name: "Novel.txt", language: LanguageRegistry.shared.plain)
        let controller = MainWindowController()
        defer {
            controller.teardown()
            controller.window?.delegate = nil
            controller.window?.close()
        }
        let group = controller.activeGroup
        let tab = group.add(doc, select: false)
        tab.pendingSelection = NSRange(location: 0, length: 0)
        tab.pendingScroll = .zero
        controller.rootView.layoutSubtreeIfNeeded()
        group.select(0, focus: false)
        let editor = try XCTUnwrap(tab.editor)
        defer { tab.close() }
        XCTAssertTrue(editor.wordWrap)
        let tv = editor.textView
        let lm = editor.layoutManager
        XCTAssertGreaterThan(tv.visibleCharacterRange.length, 0)
        XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), doc.length / 4)
        _ = tv.lineRect(forCharacter: doc.length - 1)
        XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), doc.length / 4)
        XCTAssertEqual(doc.lines.count, 1)
        XCTAssertEqual(tv.string, text)
    }

    func testDistantWrappedRestoreSkipsPrefixAndKeepsReadingPosition() throws {
        _ = NSApplication.shared
        let text = String(repeating: "At the river, বাংলা লেখা, café and 📚. ", count: 30_000)
        let doc = Document(text: text, name: "Novel.txt", language: LanguageRegistry.shared.plain)
        let controller = MainWindowController()
        defer {
            controller.teardown()
            controller.window?.delegate = nil
            controller.window?.close()
        }
        let group = controller.activeGroup
        controller.rootView.layoutSubtreeIfNeeded()
        let tab = group.add(doc, select: false)
        let caret = doc.length - 1
        let anchor = doc.length - 1_000
        tab.pendingSelection = NSRange(location: caret, length: 0)
        tab.pendingAnchor = .init(index: anchor, offset: .zero)
        tab.pendingScroll = CGPoint(x: 0, y: 100_000)
        group.select(0, focus: false)
        defer { tab.close() }
        let editor = try XCTUnwrap(tab.editor)
        let tv = editor.textView
        XCTAssertEqual(tv.selectedRange().location, caret)
        XCTAssertTrue(NSLocationInRange(anchor, tv.visibleCharacterRange))
        XCTAssertTrue(tv.visibleRect.intersects(tv.caretRect(at: caret)))
        XCTAssertLessThan(editor.layoutManager.firstUnlaidCharacterIndex(), doc.length / 4)
        tv.setAllSelections([NSRange(location: caret, length: 1)])
        tv.deleteBackward(nil)
        XCTAssertEqual(doc.length, caret)
        doc.undoManager.undo()
        XCTAssertTrue(tv.string == text)
        tv.moveToBeginningOfDocument(nil)
        XCTAssertEqual(tv.visibleCharacterRange.location, 0)
    }

    func testLaunchPreparesDistantTabWithoutLosingPendingSessionOrUndo() throws {
        _ = NSApplication.shared
        let text = String(repeating: "At the river, বাংলা লেখা, café and 📚. ", count: 30_000)
        let doc = Document(text: text, name: "Novel.txt", language: LanguageRegistry.shared.plain)
        let controller = MainWindowController()
        defer {
            controller.teardown()
            controller.window?.delegate = nil
            controller.window?.close()
        }
        let group = controller.activeGroup
        controller.rootView.layoutSubtreeIfNeeded()
        let tab = group.add(doc, select: false)
        let caret = doc.length - 1
        tab.pendingSelection = NSRange(location: caret, length: 0)
        tab.pendingAnchor = .init(index: caret - 500, offset: .zero)
        tab.pendingScroll = .zero
        let original = doc.textStorage
        group.restoreSelection(0)
        XCTAssertNil(tab.editor)
        XCTAssertTrue(group.activeTab === tab)
        XCTAssertEqual(tab.pendingSelection?.location, caret)
        XCTAssertEqual(tab.pendingAnchor?.index, caret - 500)
        let deadline = Date().addingTimeInterval(5)
        while tab.editor == nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let editor = try XCTUnwrap(tab.editor)
        XCTAssertFalse(doc.textStorage === original)
        XCTAssertTrue(editor.layoutManager.textStorage === doc.textStorage)
        XCTAssertTrue(editor.textView.textStorage === doc.textStorage)
        let tv = editor.textView
        XCTAssertEqual(tv.selectedRange().location, caret)
        XCTAssertTrue(tv.visibleRect.intersects(tv.caretRect(at: caret)))
        XCTAssertLessThan(editor.layoutManager.firstUnlaidCharacterIndex(), doc.length / 4)
        XCTAssertTrue(tv.string == text)
        tv.setAllSelections([NSRange(location: caret, length: 1)])
        tv.deleteBackward(nil)
        XCTAssertEqual(doc.length, caret)
        doc.undoManager.undo()
        XCTAssertTrue(tv.string == text)
    }

    func testTypingBeforeFontPreparationCommitsImmediatelyAndSurvivesHandoff() throws {
        _ = NSApplication.shared
        let text = String(repeating: "At the river, বাংলা লেখা, café and 📚. ", count: 30_000)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try text.write(to: file, atomically: true, encoding: .utf8)
        let controller = MainWindowController()
        defer {
            controller.teardown()
            controller.window?.delegate = nil
            controller.window?.close()
        }
        let caret = text.utf16.count - 1
        let tab = TabSession(path: file.path, untitledName: nil, buffer: nil, selection: caret,
                             selectionLength: 0, scrollX: 0, scrollY: 0, language: nil,
                             encoding: nil, lineEnding: nil)
        let window = WindowSession(frame: "", folder: nil, sidebarVisible: false, sidebarWidth: 240,
                                   layout: "single", groups: [GroupSession(tabs: [tab], selected: 0)],
                                   activeGroup: 0, fullScreen: false)
        controller.restore(window, preparingLargeTabs: true)
        let group = controller.activeGroup
        let input = try XCTUnwrap(group.restoringView)
        let doc = try XCTUnwrap(group.activeTab?.document)
        XCTAssertTrue(controller.window?.firstResponder === input)
        let original = doc.textStorage
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: controller.window!.windowNumber,
                                                context: nil, characters: "a", charactersIgnoringModifiers: "a",
                                                isARepeat: false, keyCode: 0))
        input.keyDown(with: key)
        XCTAssertEqual(group.activeTab?.pendingSelection?.location, caret + 1)
        let typed = "aহ্যালো📚"
        input.insertText("হ্যালো📚", replacementRange: NSRange(location: NSNotFound, length: 0))
        let expected = (text as NSString).replacingCharacters(in: NSRange(location: caret, length: 0), with: typed)
        XCTAssertTrue(doc.string.isEqual(to: expected))
        XCTAssertTrue(doc.isDirty)
        XCTAssertNil(group.activeEditor)
        XCTAssertEqual(group.activeTab?.pendingSelection?.location, caret + typed.utf16.count)
        let deadline = Date().addingTimeInterval(5)
        while group.activeEditor == nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let editor = try XCTUnwrap(group.activeEditor)
        XCTAssertTrue(controller.window?.firstResponder === editor.textView)
        XCTAssertFalse(doc.textStorage === original)
        XCTAssertEqual(editor.textView.selectedRange().location, caret + typed.utf16.count)
        XCTAssertTrue(editor.textView.visibleRect.intersects(editor.textView.caretRect(at: caret + typed.utf16.count)))
        XCTAssertTrue(editor.textView.string == expected)
        try doc.save()
        XCTAssertTrue(try Data(contentsOf: file) == Data(expected.utf8))
        doc.undoManager.undo()
        XCTAssertTrue(editor.textView.string == text)
        doc.undoManager.redo()
        XCTAssertTrue(editor.textView.string == expected)
    }

    func testPreparedFontsCannotReplaceANewerDocumentOrAnAttachedEditor() {
        _ = NSApplication.shared
        let changed = Document()
        let shared = Document()
        let done = expectation(description: "Both obsolete results discarded")
        done.expectedFulfillmentCount = 2
        for doc in [changed, shared] {
            doc.restoreBuffer("Original 📚")
            let storage = doc.textStorage
            doc.prepareRestoreFonts(stillNeeded: { true }) {
                XCTAssertTrue(doc.textStorage === storage)
                done.fulfill()
            }
        }
        changed.restoreBuffer("New independent edits")
        let editor = EditorView(document: shared)
        defer { editor.close() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(changed.string as String, "New independent edits")
        XCTAssertTrue(shared.textStorage === editor.textView.textStorage)
    }

    func testSwitchingTabsCancelsPendingLaunchWithoutStealingFocus() {
        _ = NSApplication.shared
        let controller = MainWindowController()
        defer {
            controller.teardown()
            controller.window?.delegate = nil
            controller.window?.close()
        }
        let group = controller.activeGroup
        let doc = Document(text: String(repeating: "café ", count: 220_000), name: "Novel.txt",
                           language: LanguageRegistry.shared.plain)
        let storage = doc.textStorage
        let first = group.add(doc, select: false)
        first.pendingSelection = NSRange(location: 900_000, length: 0)
        group.restoreSelection(0)
        let second = group.add(Document())
        // A second preparation on the serial queue lets the cancelled one finish first.
        let drained = expectation(description: "Background preparation completed")
        second.document.prepareRestoreFonts(stillNeeded: { true }) { drained.fulfill() }
        wait(for: [drained], timeout: 5)
        XCTAssertTrue(group.activeTab === second)
        XCTAssertNil(first.editor)
        XCTAssertEqual(first.pendingSelection?.location, 900_000)
        XCTAssertTrue(doc.textStorage === storage)
    }

    func testPastingLongProseUsesBoundedLayoutAndKeepsUndo() {
        _ = NSApplication.shared
        let doc = Document()
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.setWordWrap(false)
        editor.layoutSubtreeIfNeeded()
        let tv = editor.textView
        // Simulate distinct keyboard events even though the test runs in one turn.
        let undo = doc.undoManager
        undo.groupsByEvent = false
        let shortLines = String(repeating: "ordinary line\n", count: 2_000)
        undo.beginUndoGrouping()
        tv.insertPastedText(shortLines)
        undo.endUndoGrouping()
        XCTAssertFalse(editor.wordWrap)
        XCTAssertFalse(editor.layoutManager.usesLongLineLayout)
        let long = String(repeating: "At the river, বাংলা লেখা, café and 📚. ", count: 4_000)
        undo.beginUndoGrouping()
        tv.insertPastedText(long)
        undo.endUndoGrouping()
        XCTAssertTrue(editor.wordWrap)
        XCTAssertTrue(editor.layoutManager.usesLongLineLayout)
        XCTAssertEqual(tv.string, shortLines + long)
        tv.selectAll(nil)
        undo.beginUndoGrouping()
        tv.deleteBackward(nil)
        undo.endUndoGrouping()
        XCTAssertEqual(doc.length, 0)
        undo.undo()
        XCTAssertEqual(tv.string, shortLines + long)
        undo.undo()
        XCTAssertEqual(tv.string, shortLines)
    }

    func testWrappedParagraphBreaksPreserveTextSelectionAndUndo() {
        _ = NSApplication.shared
        for unit in ["a", "বাংলা ", "👩🏽‍💻", "e\u{301}"] {
            let text = String(repeating: unit, count: 42_000) + "\nlast"
            let doc = Document(text: text, name: "Long.txt", language: LanguageRegistry.shared.plain)
            let editor = EditorView(document: doc)
            defer { editor.close() }
            editor.frame.size = NSSize(width: 900, height: 600)
            editor.layoutSubtreeIfNeeded()
            let tv = editor.textView
            let middle = (text as NSString).rangeOfComposedCharacterSequence(at: doc.length / 2)
            for position in [0, middle.location, doc.length] {
                tv.setAllSelections([NSRange(location: position, length: 0)])
                XCTAssertTrue(tv.visibleRect.intersects(tv.caretRect(at: position)))
            }
            // Every glyph, including the real newline, must appear exactly once.
            let lm = editor.layoutManager
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: 0, length: doc.length),
                                       actualCharacterRange: nil)
            var next = 0
            var bottom: CGFloat = 0
            lm.enumerateLineFragments(forGlyphRange: glyphs) { row, _, _, range, _ in
                XCTAssertEqual(range.location, next)
                XCTAssertEqual(row.minY, bottom, accuracy: 0.5)
                next = NSMaxRange(range)
                bottom = row.maxY
            }
            XCTAssertEqual(next, NSMaxRange(glyphs))
            tv.setAllSelections([middle])
            tv.deleteBackward(nil)
            XCTAssertEqual(tv.string, (text as NSString).replacingCharacters(in: middle, with: ""))
            doc.undoManager.undo()
            XCTAssertEqual(tv.string, text)
            XCTAssertEqual(doc.lines.count, 2)
        }
    }

    func testOpeningALargeFileDoesNotLayOutTheWholeBuffer() {
        _ = NSApplication.shared
        let text = String(repeating: "let value = 42 // large-file fixture\n", count: 200_000)
        let started = Date.timeIntervalSinceReferenceDate
        let doc = Document(text: text, name: "Large.swift", language: LanguageRegistry.shared.language(forFileName: "Large.swift"))
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.setWordWrap(false)
        editor.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        editor.needsLayout = true
        editor.layoutSubtreeIfNeeded()
        editor.colorizeVisible()
        XCTAssertTrue(editor.layoutManager.allowsNonContiguousLayout)
        XCTAssertLessThan(editor.layoutManager.firstUnlaidCharacterIndex(), doc.length / 10)
        XCTAssertEqual(doc.lines.count, 200_001)
        XCTAssertGreaterThan(editor.textView.frame.height, 1_000_000)
        print("Large-file fixture: \(text.utf8.count) bytes, 200,001 lines; open + viewport \(Date.timeIntervalSinceReferenceDate - started)s")
    }
}

final class LargeFileBenchmarkTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        TestIsolationObserver.install()
    }

    func testRepeatedWrappedProseEdits() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TOVRI_RUN_BENCHMARKS"] == "1")
        _ = NSApplication.shared
        let text = String(repeating: "Caf\u{e9} \u{1F4DA} \u{09AC}\u{09BE}\u{0982}\u{09B2}\u{09BE} writing. ", count: 400) + "\n"
        let doc = Document()
        doc.restoreBuffer(String(repeating: text, count: 100))
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        editor.setWordWrap(true)
        editor.layoutSubtreeIfNeeded()
        let tv = editor.textView
        tv.isContinuousSpellCheckingEnabled = true
        let length = doc.length
        let chunk = text.utf16.count
        var samples: [Double] = []
        for i in 0..<40 {
            autoreleasepool {
                let range = NSRange(location: (i * 17 % 90) * chunk, length: chunk * 5)
                tv.setAllSelections([range])
                let start = ProcessInfo.processInfo.systemUptime
                tv.deleteBackward(nil)
                XCTAssertEqual(doc.length, length - range.length)
                doc.undoManager.undo()
                XCTAssertEqual(doc.length, length)
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
        }
        XCTAssertEqual(tv.string, String(repeating: text, count: 100))
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("BENCHMARK prose_edit_undo median_ms=\(samples.sorted()[20]) peak_process_mb=\(usage.ru_maxrss / 1_048_576)")
    }

    func testManySelections() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TOVRI_RUN_BENCHMARKS"] == "1",
                          "Set TOVRI_RUN_BENCHMARKS=1 to run the multi-selection benchmark")
        _ = NSApplication.shared
        let doc = Document(text: String(repeating: "item = 42\n", count: 100_000), name: "data.txt",
                           language: LanguageRegistry.shared.plain)
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        editor.setWordWrap(false)
        editor.layoutSubtreeIfNeeded()
        let tv = editor.textView
        let selections = stride(from: 0, to: 100_000, by: 10).map { NSRange(location: doc.lines.start(of: $0), length: 4) }
        tv.setAllSelections(selections, primaryLocation: 0, scroll: false)
        let bitmap = try XCTUnwrap(tv.bitmapImageRepForCachingDisplay(in: tv.visibleRect))
        let start = CACurrentMediaTime()
        tv.cacheDisplay(in: tv.visibleRect, to: bitmap)
        let painted = CACurrentMediaTime()
        tv.indentLines(nil)
        let edited = CACurrentMediaTime()
        XCTAssertEqual(tv.allSelections.count, selections.count)
        XCTAssertEqual(tv.allSelections.last?.location, doc.lines.start(of: 99_990) + tv.indentUnit.utf16.count)
        print(String(format: "BENCHMARK 10k_selections_100k_lines viewport_ms=%.2f indent_ms=%.2f",
                     (painted - start) * 1000, (edited - painted) * 1000))
    }

    func testLargeFileEntryPointBenchmarks() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TOVRI_RUN_BENCHMARKS"] == "1",
                          "Set TOVRI_RUN_BENCHMARKS=1 to run large-file entry-point benchmarks")
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tovri-bench-" + UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        AppRuntime.defaults.set(false, forKey: Settings.Key.gitEnabled)
        defer {
            AppRuntime.defaults.removeObject(forKey: Settings.Key.gitEnabled)
            Settings.shared.reloadFromDefaults()
        }

        // Prepare a 200,000-line (~10.4 MB) Swift source file on disk beside an .editorconfig.
        try "root = true\n\n[*.swift]\nindent_style = space\nindent_size = 4\n"
            .write(to: dir.appendingPathComponent(".editorconfig"), atomically: true, encoding: .utf8)
        let lineTemplate = "let computedItemValue = computeScore(offset: 42) // sample source line\n"
        var largeText = ""
        largeText.reserveCapacity(200_000 * lineTemplate.utf8.count)
        for _ in 0..<200_000 { largeText.append(lineTemplate) }
        let largeURL = dir.appendingPathComponent("LargeFixture.swift")
        try largeText.write(to: largeURL, atomically: true, encoding: .utf8)
        let bytesCount = largeText.utf8.count

        let c = MainWindowController()
        defer {
            for g in c.groups { for t in g.tabs { t.close() } }
            c.teardown()
            c.window?.delegate = nil
            c.window?.close()
        }
        c.rootView.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)

        // 1. Real disk open -> DocumentRegistry + EditorConfig + EditorView + first viewport layout & colorize.
        let tOpen0 = CACurrentMediaTime()
        let doc = try XCTUnwrap(c.open(url: largeURL))
        let editor = try XCTUnwrap(c.activeEditor)
        editor.setWordWrap(false)
        c.rootView.layoutSubtreeIfNeeded()
        editor.colorizeVisible()
        let openMs = (CACurrentMediaTime() - tOpen0) * 1000
        let firstUnlaid = editor.layoutManager.firstUnlaidCharacterIndex()
        XCTAssertLessThan(firstUnlaid, doc.length / 10, "Open laid out too much of the 200k-line document")

        // 2. Interactive top-of-file keystroke latency (50 edits at line 1).
        editor.textView.setAllSelections([NSRange(location: 0, length: 0)], scroll: false)
        var keySamples: [Double] = []
        keySamples.reserveCapacity(50)
        for _ in 0..<50 {
            let k0 = CACurrentMediaTime()
            editor.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.layoutManager.ensureLayout(for: editor.textContainer)
            editor.colorizeVisible()
            keySamples.append((CACurrentMediaTime() - k0) * 1000)
        }
        let sortedKeys = keySamples.sorted()
        let keyMedianMs = sortedKeys[sortedKeys.count / 2]
        let keyP95Ms = sortedKeys[Int(Double(sortedKeys.count - 1) * 0.95)]

        // Undo back to clean before tail reload test later.
        doc.undoManager.removeAllActions()
        try doc.reload()

        // 3. Jump to EOF + layout at line 200,000.
        let tEof0 = CACurrentMediaTime()
        editor.goTo(line: doc.lines.count)
        editor.layoutSubtreeIfNeeded()
        let eofMs = (CACurrentMediaTime() - tEof0) * 1000

        // 4. Incremental log tail reload (append 200 lines at EOF & reloadPreservingViews).
        let fh = try FileHandle(forUpdating: largeURL)
        try fh.seekToEnd()
        let tailAppend = String(repeating: "let appendedTailEntry = true // tail-append line\n", count: 200)
        try fh.write(contentsOf: Data(tailAppend.utf8))
        try fh.close()
        let tReload0 = CACurrentMediaTime()
        XCTAssertTrue(c.reloadPreservingViews(doc))
        let tailReloadMs = (CACurrentMediaTime() - tReload0) * 1000

        // 5. 100,000-line Patience + Myers line diff.
        var oldDiffLines: [String] = []
        oldDiffLines.reserveCapacity(100_000)
        for i in 0..<100_000 { oldDiffLines.append("let row_\(i % 997) = value_\(i) // row \(i)") }
        var newDiffLines = oldDiffLines
        for idx in stride(from: 500, to: 100_000, by: 5_000) {
            newDiffLines[idx] = "let modified_\(idx) = true"
            if idx + 1 < newDiffLines.count { newDiffLines[idx + 1] = "let extra_\(idx) = false" }
        }
        let oldStr = oldDiffLines.joined(separator: "\n") + "\n"
        let newStr = newDiffLines.joined(separator: "\n") + "\n"
        let tDiff0 = CACurrentMediaTime()
        let diff = GitRepository.diff(oldText: oldStr, newText: newStr)
        let diffMs = (CACurrentMediaTime() - tDiff0) * 1000
        XCTAssertEqual(diff.hunks.count, 20)

        // 6. Workspace FileSearcher across 500 files (~20 MB total).
        let wsDir = dir.appendingPathComponent("ws")
        try FileManager.default.createDirectory(at: wsDir, withIntermediateDirectories: true)
        let chunkBody = String(repeating: "func sampleWork() { let item = 1 }\n", count: 1100) + "// uniqueNeedleToken\n"
        for i in 0..<500 {
            let sub = wsDir.appendingPathComponent("mod\(i % 10)")
            if i < 10 { try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true) }
            try chunkBody.write(to: sub.appendingPathComponent("file_\(i).swift"), atomically: true, encoding: .utf8)
        }
        let searchOpts = FileSearcher.Options(query: "uniqueNeedleToken", regex: false, caseSensitive: true,
                                              wholeWord: true, root: wsDir, include: [], exclude: [])
        let tSearch0 = CACurrentMediaTime()
        let searchRes = try XCTUnwrap(FileSearcher().run(searchOpts))
        let searchMs = (CACurrentMediaTime() - tSearch0) * 1000
        XCTAssertEqual(searchRes.files, 500)
        XCTAssertEqual(searchRes.matches, 500)

        // 7. Typing in a wrapped 10,000-paragraph file with the minimap showing, and scrolling it.
        func median(_ samples: [Double]) -> Double { samples.sorted()[samples.count / 2] }
        func typing(in editor: EditorView, keys: Int) -> Double {
            median((0..<keys).map { _ in
                let t = CACurrentMediaTime()
                editor.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                return (CACurrentMediaTime() - t) * 1000
            })
        }
        let paragraph = "The quick brown fox jumps over the lazy dog and keeps running through the long meadow until the sentence wraps around the editor at least once.\n\n"
        let prose = EditorView(document: Document(text: String(repeating: paragraph, count: 10_000), name: "prose.md",
                                                  language: LanguageRegistry.shared.language(forFileName: "prose.md")))
        defer { prose.close() }
        prose.setWordWrap(true)
        prose.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        prose.layoutSubtreeIfNeeded()
        prose.goTo(line: 9_000)
        prose.layoutSubtreeIfNeeded()
        XCTAssertTrue(prose.showMinimap)
        let wrappedKeyMs = typing(in: prose, keys: 30)
        let proseClip = prose.scrollView.contentView
        let wrappedScrollMs = median((1...30).map { _ in
            let t = CACurrentMediaTime()
            proseClip.scroll(to: NSPoint(x: 0, y: proseClip.bounds.minY - 40))
            prose.scrollView.reflectScrolledClipView(proseClip)
            return (CACurrentMediaTime() - t) * 1000
        })

        // 8. Typing at the end of a single 2 MB line, as in a minified file.
        let minified = EditorView(document: Document(text: String(repeating: "abcdefghij", count: 200_000), name: "app.min.js",
                                                     language: LanguageRegistry.shared.plain))
        defer { minified.close() }
        minified.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        minified.layoutSubtreeIfNeeded()
        minified.goTo(line: 1, column: minified.document.length)
        minified.layoutSubtreeIfNeeded()
        let longLineKeyMs = typing(in: minified, keys: 10)

        print(String(format: "BENCHMARK disk_open_200k_lines bytes=%d open_ms=%.2f firstUnlaid=%d docLen=%d", bytesCount, openMs, firstUnlaid, doc.length))
        print(String(format: "BENCHMARK keystroke_top_200k_lines median_ms=%.2f p95_ms=%.2f", keyMedianMs, keyP95Ms))
        print(String(format: "BENCHMARK jump_eof_200k_lines eof_ms=%.2f", eofMs))
        print(String(format: "BENCHMARK tail_reload_200_lines_on_200k reload_ms=%.2f", tailReloadMs))
        print(String(format: "BENCHMARK patience_diff_100k_lines diff_ms=%.2f hunks=%d", diffMs, diff.hunks.count))
        print(String(format: "BENCHMARK workspace_search_500_files_20mb search_ms=%.2f matches=%d", searchMs, searchRes.matches))
        print(String(format: "BENCHMARK wrapped_10k_paragraphs key_median_ms=%.2f scroll_step_median_ms=%.3f", wrappedKeyMs, wrappedScrollMs))
        print(String(format: "BENCHMARK keystroke_end_of_2mb_line median_ms=%.2f", longLineKeyMs))
    }
}
