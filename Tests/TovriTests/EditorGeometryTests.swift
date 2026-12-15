import AppKit
import XCTest
@testable import Tovri

final class EditorGeometryTests: XCTestCase {
    private func withEditor(_ text: String, _ body: (EditorView) -> Void) {
        _ = NSApplication.shared
        let doc = Document(text: text, name: "Geometry", language: LanguageRegistry.shared.plain)
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.textView.scrollPastEnd = true
        editor.setWordWrap(false)
        editor.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        editor.needsLayout = true
        editor.layoutSubtreeIfNeeded()
        editor.textView.layoutManager?.ensureLayout(for: editor.textContainer)
        editor.textView.sizeToFit()
        editor.textView.setFrameSize(editor.textView.frame.size)
        body(editor)
    }

    func testReadingAnchorSurvivesRewrappingAwayFromTheCaret() {
        let text = String(repeating: String(repeating: "story ", count: 60) + "\n", count: 200)
        withEditor(text) { editor in
            let tv = editor.textView
            editor.setWordWrap(true)
            editor.layoutSubtreeIfNeeded()
            editor.scrollLineToTop(75)
            guard let anchor = tv.readingAnchor() else { return XCTFail("Missing visible anchor") }
            XCTAssertGreaterThan(anchor.index, 0)
            editor.frame.size.width = 560
            editor.needsLayout = true
            editor.layoutSubtreeIfNeeded()
            tv.restoreReadingAnchor(anchor)
            XCTAssertEqual(tv.caretRect(at: anchor.index).minY - tv.visibleRect.minY, anchor.offset.y, accuracy: 2)
            XCTAssertEqual(tv.selectedRange().location, 0)
        }
    }

    func testShortDocumentsHaveNoVerticalScrollRange() {
        for text in ["", "hello", String(repeating: "line\n", count: 12)] {
            withEditor(text) { editor in
                XCTAssertLessThanOrEqual(editor.textView.frame.height,
                                         editor.scrollView.contentView.bounds.height + 1)
            }
        }
    }

    func testExtraSelectionsIncludeSpanningTextAndCaretsAtBothViewportEdges() {
        withEditor(String(repeating: "line\n", count: 200)) { editor in
            let tv = editor.textView
            let spanning = NSRange(location: 25, length: 50)
            let caret = NSRange(location: 90, length: 0)
            let final = NSRange(location: editor.document.length, length: 0)
            tv.setAllSelections([NSRange(location: 0, length: 0), NSRange(location: 5, length: 2),
                                 spanning, caret, final], primaryLocation: 0, scroll: false)
            XCTAssertEqual(Array(tv.extraSelections(touching: NSRange(location: 40, length: 10))), [spanning])
            XCTAssertEqual(Array(tv.extraSelections(touching: NSRange(location: 80, length: 10))), [caret])
            XCTAssertEqual(Array(tv.extraSelections(touching: NSRange(location: 90, length: 10))), [caret])
            XCTAssertEqual(Array(tv.extraSelections(touching: final)), [final])
        }
    }

    func testDeletingLongDocumentRemovesStaleScrollSpace() {
        withEditor(String(repeating: "line\n", count: 200)) { editor in
            XCTAssertGreaterThan(editor.textView.frame.height, 700)
            editor.scrollPosition = CGPoint(x: 0, y: 2500)
            editor.document.replaceAllContent("short\nfile\n")
            editor.layoutSubtreeIfNeeded()
            editor.textView.sizeToFit()
            XCTAssertLessThanOrEqual(editor.textView.frame.height,
                                     editor.scrollView.contentView.bounds.height + 1)
            XCTAssertEqual(editor.scrollPosition.y, 0, accuracy: 1)
        }
    }

    func testRestoredScrollPositionIsClampedForShortFile() {
        withEditor("short\nfile\n") { editor in
            editor.scrollPosition = CGPoint(x: 0, y: 500)
            XCTAssertEqual(editor.scrollPosition.y, 0, accuracy: 1)
        }
    }

    func testLongDocumentStillAllowsScrollPastEnd() {
        withEditor(String(repeating: "line\n", count: 200)) { editor in
            let content = max(editor.layoutManager.usedRect(for: editor.textContainer).maxY,
                              editor.layoutManager.extraLineFragmentRect.maxY)
                + editor.textView.textContainerInset.height * 2
            XCTAssertGreaterThan(editor.textView.frame.height, content + 100)
        }
    }

    func testDisablingScrollPastEndRemovesOnlyThePadding() {
        withEditor(String(repeating: "line\n", count: 200)) { editor in
            let padded = editor.textView.frame.height
            editor.textView.scrollPastEnd = false
            editor.textView.setFrameSize(editor.textView.frame.size)
            let natural = CGFloat(editor.document.lines.count) * editor.textView.lineHeight + 12
            XCTAssertEqual(editor.textView.frame.height, natural, accuracy: 1)
            XCTAssertGreaterThan(padded, natural)
        }
    }

    func testGrowingWindowToFitContentRemovesScrollRange() {
        withEditor(String(repeating: "line\n", count: 40)) { editor in
            editor.frame.size.height = 1600
            editor.needsLayout = true
            editor.layoutSubtreeIfNeeded()
            XCTAssertEqual(editor.textView.frame.height, 1600, accuracy: 1)
        }
    }

    func testWrappedContentUsesItsVisualHeight() {
        withEditor(String(repeating: "long text ", count: 1200)) { editor in
            editor.setWordWrap(true)
            editor.layoutManager.ensureLayout(for: editor.textContainer)
            editor.textView.sizeToFit()
            editor.textView.setFrameSize(editor.textView.frame.size)
            XCTAssertGreaterThan(editor.textView.frame.height, 700)
            editor.document.replaceAllContent("short wrapped file")
            editor.layoutManager.ensureLayout(for: editor.textContainer)
            editor.textView.sizeToFit()
            editor.textView.setFrameSize(editor.textView.frame.size)
            XCTAssertEqual(editor.textView.frame.height, 700, accuracy: 1)
        }
    }

    func testTilingAroundTheMinimapKeepsAWrappedDocumentsLayout() {
        let paragraph = "A paragraph long enough to wrap around the editor a few times once the text has to make room for the minimap beside it.\n\n"
        withEditor(String(repeating: paragraph, count: 400)) { editor in
            editor.setWordWrap(true)
            editor.needsLayout = true
            editor.layoutSubtreeIfNeeded()
            XCTAssertTrue(editor.showMinimap)
            let lm = editor.layoutManager
            let clip = editor.scrollView.contentView
            let inset = editor.textView.textContainerInset.width * 2
            func assertTextFillsTheViewport(line: UInt = #line) {
                XCTAssertEqual(clip.frame.maxX, editor.minimap.frame.minX, accuracy: 0.5, line: line)
                XCTAssertEqual(editor.textView.frame.width, clip.frame.width, accuracy: 0.5, line: line)
                XCTAssertEqual(editor.textContainer.size.width, clip.frame.width - inset, accuracy: 0.5, line: line)
            }
            assertTextFillsTheViewport()

            // Typing and scrolling tile the scroll view constantly; that must not throw away the layout.
            lm.ensureLayout(for: editor.textContainer)
            XCTAssertEqual(lm.firstUnlaidCharacterIndex(), editor.document.length)
            let width = editor.textContainer.size.width
            var widths: [CGFloat] = []
            let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: editor.textView, queue: nil) { _ in
                widths.append(editor.textView.frame.width)
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            editor.textView.postsFrameChangedNotifications = true
            editor.scrollView.tile()
            editor.scrollView.reflectScrolledClipView(clip)
            XCTAssertEqual(lm.firstUnlaidCharacterIndex(), editor.document.length, "tiling laid the text out again")
            XCTAssertEqual(editor.textContainer.size.width, width)
            XCTAssertTrue(widths.allSatisfy { abs($0 - clip.frame.width) < 0.5 }, "the text was briefly as wide as the minimap's space: \(widths)")
            assertTextFillsTheViewport()

            // A real change of width still reaches the text, once.
            editor.frame.size.width = 700
            editor.needsLayout = true
            editor.layoutSubtreeIfNeeded()
            XCTAssertLessThan(editor.textContainer.size.width, width)
            assertTextFillsTheViewport()

            // Without the minimap the text takes its space.
            editor.frame.size.width = 480
            editor.needsLayout = true
            editor.layoutSubtreeIfNeeded()
            XCTAssertFalse(editor.showMinimap)
            XCTAssertTrue(editor.minimap.isHidden)
            XCTAssertEqual(clip.frame.maxX, editor.scrollView.bounds.width, accuracy: 0.5)
            XCTAssertEqual(editor.textView.frame.width, clip.frame.width, accuracy: 0.5)
            XCTAssertEqual(editor.textContainer.size.width, clip.frame.width - inset, accuracy: 0.5)
        }
    }

    func testFoldingAFileDownToOneBlockRemovesExtraScrollSpace() {
        withEditor("block {\n" + String(repeating: "    line\n", count: 200) + "}\n") { editor in
            editor.fold(line: 0)
            editor.layoutManager.ensureLayout(for: editor.textContainer)
            editor.textView.sizeToFit()
            editor.textView.setFrameSize(editor.textView.frame.size)
            XCTAssertEqual(editor.textView.frame.height, 700, accuracy: 1)
            editor.unfoldAll()
            editor.layoutManager.ensureLayout(for: editor.textContainer)
            editor.textView.sizeToFit()
            XCTAssertGreaterThan(editor.textView.frame.height, 700)
        }
    }
}
