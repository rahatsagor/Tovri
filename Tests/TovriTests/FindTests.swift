import AppKit
import XCTest
@testable import Tovri

final class FindTests: XCTestCase {
    func testReloadReplacesCachedMatchesAndFindNextUsesTheNewBuffer() {
        withFind("foo 123 foo", query: "foo", replacement: "") { editor, bar in
            XCTAssertEqual(editor.textView.findMatches.count, 2)
            editor.document.replaceAllContent("xfoo")
            XCTAssertEqual(editor.textView.findMatches, [NSRange(location: 1, length: 3)])
            bar.step(forward: true)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 1, length: 3))
            editor.document.replaceAllContent("x")
            XCTAssertTrue(editor.textView.findMatches.isEmpty)
        }
    }

    func testReloadInvalidatesAnOutstandingBackgroundSearch() {
        withFind(String(repeating: "foo ", count: 100_000), query: "foo", replacement: "") { editor, bar in
            bar.selectAllMatches()
            editor.document.replaceAllContent("xfoo")
            let completed = expectation(description: "Allow the older background result to return")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { completed.fulfill() }
            wait(for: [completed], timeout: 2)
            XCTAssertFalse(bar.isHidden)
            XCTAssertEqual(editor.textView.findMatches, [NSRange(location: 1, length: 3)])
        }
    }

    private func withFind(_ text: String, query: String, replacement: String,
                          _ body: (EditorView, FindBar) -> Void) {
        _ = NSApplication.shared
        let state = FindState.shared
        let saved = (state.query, state.replacement, state.regex, state.caseSensitive, state.wholeWord)
        defer {
            (state.query, state.replacement, state.regex, state.caseSensitive, state.wholeWord) = saved
        }
        state.query = query
        state.replacement = replacement
        state.regex = true
        state.caseSensitive = true
        state.wholeWord = false
        let doc = Document(text: text, name: "Find", language: LanguageRegistry.shared.plain)
        let editor = EditorView(document: doc)
        defer { editor.close() }
        editor.showFindBar(replace: true)
        body(editor, editor.findBar!)
    }

    private func type(_ value: String, in bar: FindBar) {
        bar.findField.stringValue = value
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.findField.field))
    }

    func testReplaceAllUsesTheVisibleBarsQueryOptionsAndReplacement() {
        withFind("cat CAT dog", query: "(cat)", replacement: "$1s") { editor, bar in
            withFind("dog", query: "dog", replacement: "wolf") { _, other in
                FindState.shared.regex = false
                FindState.shared.caseSensitive = false
                other.queryDidChange()
                XCTAssertEqual(bar.findField.stringValue, "(cat)")
                XCTAssertEqual(bar.replaceField.stringValue, "$1s")
                bar.replaceAll()
                XCTAssertEqual(editor.document.string as String, "cats CAT dog")
                other.replaceAll()
                XCTAssertEqual(other.editor.document.string as String, "wolf")
            }
        }
    }

    func testSelectAllImmediatelyAfterTypingUsesTheNewQuery() {
        withFind("cat dog cat dog", query: "cat", replacement: "") { editor, bar in
            type("dog", in: bar)
            bar.selectAllMatches()
            XCTAssertEqual(editor.textView.allSelections, [NSRange(location: 4, length: 3), NSRange(location: 12, length: 3)])
        }
    }

    func testPreviousImmediatelyAfterTypingWrapsToTheLastNewMatch() {
        withFind("cat dog cat dog", query: "cat", replacement: "") { editor, bar in
            type("dog", in: bar)
            bar.step(forward: false)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 12, length: 3))
        }
    }

    func testSelectAllWaitsForBackgroundMatches() {
        withFind(String(repeating: "line\n", count: 65_000) + "end", query: "end", replacement: "") { editor, bar in
            bar.selectAllMatches()
            let selected = NSPredicate { _, _ in bar.isHidden }
            expectation(for: selected, evaluatedWith: nil)
            waitForExpectations(timeout: 3)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 325_000, length: 3))
        }
    }

    func testReplaceDoesNotTreatAPartialSelectionAsAFullRegexMatch() {
        withFind("cat dog", query: "\\w+", replacement: "fox") { editor, bar in
            editor.textView.setAllSelections([NSRange(location: 0, length: 2)], scroll: false)
            bar.replaceCurrent()
            XCTAssertEqual(editor.document.string as String, "cat dog")
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 4, length: 3))
        }
    }

    func testWholeWordRefreshesWhenTheDocumentLanguageChanges() {
        withFind("$el el", query: "el", replacement: "item") { editor, bar in
            FindState.shared.wholeWord = true
            bar.queryDidChange()
            XCTAssertEqual(editor.textView.findMatches.count, 2)
            editor.textView.setAllSelections([NSRange(location: 1, length: 2)], scroll: false)
            editor.document.setLanguage(LanguageRegistry.shared.language(id: "javascript")!)
            XCTAssertEqual(editor.textView.findMatches, [NSRange(location: 4, length: 2)])
            bar.replaceCurrent()
            XCTAssertEqual(editor.document.string as String, "$el el")
        }
    }

    func testRepeatedReplaceAllKeepsSeparateSelectionsSeparate() {
        withFind("foo\nfoo\nfoo\n", query: "foo", replacement: "food") { editor, bar in
            let original = [NSRange(location: 0, length: 4), NSRange(location: 8, length: 4)]
            let updated = [NSRange(location: 0, length: 5), NSRange(location: 9, length: 5)]
            editor.textView.setAllSelections(original)
            editor.showFindBar(replace: true)
            bar.replaceAll()
            XCTAssertEqual(bar.scope, updated)
            editor.document.undoManager.undo()
            XCTAssertEqual(bar.scope, original)
            editor.document.undoManager.redo()
            XCTAssertEqual(bar.scope, updated)
            bar.replaceAll()
            XCTAssertEqual(editor.document.string as String, "foodd\nfoo\nfoodd\n")
        }
    }

    func testDeletingAllScopedTextDoesNotExposeTheGapToReplaceAll() {
        withFind("foo\nfoo\nfoo\n", query: "foo\\n", replacement: "") { editor, bar in
            editor.textView.setAllSelections([NSRange(location: 0, length: 4), NSRange(location: 8, length: 4)])
            editor.showFindBar(replace: true)
            bar.replaceAll()
            XCTAssertEqual(editor.document.string as String, "foo\n")
            XCTAssertFalse(bar.scope.isEmpty)
            XCTAssertTrue(editor.textView.findMatches.isEmpty)
            bar.dismiss()
            editor.document.undoManager.undo()
            XCTAssertTrue(bar.scope.isEmpty)
        }
    }

    func testZeroWidthMatchesCanBeFoundAndSteppedThrough() {
        withFind("a\nb", query: "^", replacement: "> ") { editor, bar in
            XCTAssertEqual(editor.textView.findMatches, [NSRange(location: 0, length: 0), NSRange(location: 2, length: 0)])
            bar.step(forward: true)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 2, length: 0))
            bar.step(forward: true)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 0, length: 0))
        }
    }

    func testReplaceAllCanInsertAtLineStarts() {
        withFind("a\nb", query: "^", replacement: "> ") { editor, bar in
            bar.replaceAll()
            XCTAssertEqual(editor.document.string as String, "> a\n> b")
        }
    }

    func testReplaceCurrentHonorsLookbehindOutsideTheSelection() {
        withFind("foobar", query: "(?<=foo)bar", replacement: "qux") { editor, bar in
            editor.textView.setAllSelections([NSRange(location: 3, length: 3)], scroll: false)
            bar.replaceCurrent()
            XCTAssertEqual(editor.document.string as String, "fooqux")
        }
    }

    func testSelectionBoundaryIsNotAnArtificialLineStart() {
        withFind("a cat\ncat", query: "^cat", replacement: "dog") { editor, bar in
            editor.textView.setAllSelections([NSRange(location: 2, length: 3)], scroll: false)
            bar.replaceCurrent()
            XCTAssertEqual(editor.document.string as String, "a cat\ncat")
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 6, length: 3))
        }
    }

    func testReplacingZeroWidthMatchAdvancesPastTheOriginalCharacter() {
        withFind("aa", query: "(?=a)", replacement: "x") { editor, bar in
            bar.replaceCurrent()
            XCTAssertEqual(editor.document.string as String, "xaa")
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 2, length: 0))
            bar.replaceCurrent()
            XCTAssertEqual(editor.document.string as String, "xaxa")
        }
    }

    func testZeroWidthNavigationAlsoWorksWithTheFindBarClosed() {
        withFind("a\nb", query: "^", replacement: "") { editor, bar in
            bar.dismiss()
            editor.findNext(forward: true)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 2, length: 0))
            editor.findNext(forward: true)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 0, length: 0))
            editor.findNext(forward: false)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 2, length: 0))
        }
    }

    func testHiddenFindBarDoesNotTurnTheCaretIntoALineStart() {
        withFind("a cat\ncat", query: "^cat", replacement: "") { editor, bar in
            bar.dismiss()
            editor.textView.setAllSelections([NSRange(location: 2, length: 0)], scroll: false)
            editor.findNext(forward: true)
            XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 6, length: 3))
        }
    }
}
