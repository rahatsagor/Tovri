import AppKit
import XCTest
@testable import Tovri

/// Hot exit must bring back every unsaved buffer exactly as it was, in the format it will be saved
/// in, and must never discard backups it cannot account for.
final class SessionRestoreTests: XCTestCase {
    private var directory: URL!
    private var oldDirectory: URL!
    private var oldBufferDirectory: URL!
    private var oldProvider: (() -> [WindowSession])?
    private var oldDeferredWindows: [WindowSession] = []
    private var oldHotExit: Any?
    private var oldRestoreSession: Any?
    private var store: SessionStore { SessionStore.shared }

    override func setUpWithError() throws {
        _ = NSApplication.shared
        directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("TovriRestore-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        oldDirectory = store.directory
        oldBufferDirectory = store.bufferDirectory
        oldProvider = store.stateProvider
        oldDeferredWindows = store.deferredWindows
        store.deferredWindows = []
        store.directory = directory.appendingPathComponent("Support", isDirectory: true)
        store.bufferDirectory = store.directory.appendingPathComponent("Buffers", isDirectory: true)
        store.stateProvider = nil
        let d = AppRuntime.defaults
        oldHotExit = d.object(forKey: Settings.Key.hotExit)
        oldRestoreSession = d.object(forKey: Settings.Key.restoreSession)
        d.set(true, forKey: Settings.Key.hotExit)
        d.set(true, forKey: Settings.Key.restoreSession)
        Settings.shared.reloadFromDefaults()
    }

    override func tearDownWithError() throws {
        // Drain queued session writes so nothing lands in the real store after it is restored.
        store.deferredWindows = []
        store.stateProvider = { [] }
        _ = store.saveNow(synchronously: true)
        store.stateProvider = oldProvider
        store.deferredWindows = oldDeferredWindows
        store.directory = oldDirectory
        store.bufferDirectory = oldBufferDirectory
        let d = AppRuntime.defaults
        if let oldHotExit { d.set(oldHotExit, forKey: Settings.Key.hotExit) } else { d.removeObject(forKey: Settings.Key.hotExit) }
        if let oldRestoreSession { d.set(oldRestoreSession, forKey: Settings.Key.restoreSession) } else { d.removeObject(forKey: Settings.Key.restoreSession) }
        Settings.shared.reloadFromDefaults()
        try FileManager.default.removeItem(at: directory)
    }

    private func file(_ name: String, _ bytes: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    private func append(_ text: String, to doc: Document) {
        doc.textStorage.replaceCharacters(in: NSRange(location: doc.length, length: 0), with: text)
    }

    private func close(_ controller: MainWindowController) {
        if let sheet = controller.window?.attachedSheet { controller.window?.endSheet(sheet) }
        for group in controller.groups { for tab in group.tabs { tab.close() } }
        controller.teardown()
        controller.window?.delegate = nil
        controller.window?.close()
    }

    /// Runs `before` in one window, quits with hot exit, then restores into a fresh window.
    private func quitAndRelaunch(asynchronousSaveFirst: Bool = false,
                                 before: (MainWindowController) throws -> Void,
                                 betweenLaunches: () throws -> Void = {},
                                 after: (MainWindowController) throws -> Void) throws {
        try autoreleasepool {
            let first = MainWindowController()
            defer { close(first) }
            try before(first)
            store.stateProvider = { [weak first] in first.map { [$0.sessionState()] } ?? [] }
            if asynchronousSaveFirst { store.saveNow(synchronously: false) }
            try store.saveNow(synchronously: true).get()
            store.stateProvider = nil
        }
        // Let deferred editor work that still references the closed window's documents finish.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try betweenLaunches()
        let session = try XCTUnwrap(store.load()?.windows.first)
        let second = MainWindowController()
        defer { close(second) }
        second.restore(session)
        try after(second)
    }

    private func document(in controller: MainWindowController, where match: (Document) -> Bool) throws -> Document {
        try XCTUnwrap(controller.allOpenDocuments().first(where: match))
    }

    func testHotExitRestoresEveryKindOfUnsavedDocument() throws {
        let cp1252URL = try file("latin.txt", try XCTUnwrap(TextEncoding.windows1252.encode("Café\r\n")))
        let utf16URL = try file("wide.txt", try XCTUnwrap(TextEncoding.utf16LE.encode("wide\r\n")))
        let goneURL = try file("gone.txt", Data("gone text\n".utf8))
        let newURL = directory.appendingPathComponent("planned/new.swift")
        var untitledName = ""
        var sjisName = ""

        try quitAndRelaunch(before: { c in
            let untitled = Document()
            c.activeGroup.add(untitled)
            append("untitled work\n", to: untitled)
            untitledName = untitled.displayName

            let sjis = Document()
            sjis.encoding = .shiftJIS
            sjis.lineEnding = .crlf
            c.activeGroup.add(sjis)
            append("日本語\nテキスト\n", to: sjis)
            sjisName = sjis.displayName

            for (url, text) in [(cp1252URL, "Ünïcode\n"), (utf16URL, "🌏\n"), (goneURL, "rescued\n")] {
                let doc = try XCTUnwrap(c.open(url: url))
                append(text, to: doc)
            }
            append("brand new\n", to: c.openNewFile(at: newURL))
        }, betweenLaunches: {
            try FileManager.default.removeItem(at: goneURL)
            for url in [cp1252URL, utf16URL, goneURL, newURL] {
                XCTAssertNil(DocumentRegistry.shared.existing(for: url), "The first window's documents must be gone")
            }
        }, after: { c in
            XCTAssertEqual(c.allOpenDocuments().count, 6)
            XCTAssertTrue(c.allOpenDocuments().allSatisfy { $0.isDirty })

            let untitled = try document(in: c) { $0.displayName == untitledName }
            XCTAssertNil(untitled.url)
            XCTAssertEqual(untitled.string as String, "untitled work\n")

            let sjis = try document(in: c) { $0.displayName == sjisName }
            XCTAssertEqual(sjis.encoding, .shiftJIS)
            XCTAssertEqual(sjis.lineEnding, .crlf)
            XCTAssertEqual(sjis.string as String, "日本語\nテキスト\n")
            let sjisURL = directory.appendingPathComponent("sjis.txt")
            try sjis.save(to: sjisURL)
            XCTAssertEqual(try Data(contentsOf: sjisURL), TextEncoding.shiftJIS.encode("日本語\r\nテキスト\r\n"))

            let latin = try document(in: c) { $0.url == cp1252URL }
            XCTAssertEqual(latin.encoding, .windows1252)
            XCTAssertEqual(latin.lineEnding, .crlf)
            XCTAssertEqual(latin.string as String, "Café\nÜnïcode\n")
            try latin.save()
            XCTAssertEqual(try Data(contentsOf: cp1252URL), TextEncoding.windows1252.encode("Café\r\nÜnïcode\r\n"))

            let wide = try document(in: c) { $0.url == utf16URL }
            XCTAssertEqual(wide.encoding, .utf16LE)
            try wide.save()
            XCTAssertEqual(try Data(contentsOf: utf16URL), TextEncoding.utf16LE.encode("wide\r\n🌏\r\n"))

            let gone = try document(in: c) { $0.url == goneURL }
            XCTAssertEqual(gone.string as String, "gone text\nrescued\n")
            XCTAssertTrue(gone.isNewFile)

            let planned = try document(in: c) { $0.url == newURL }
            XCTAssertTrue(planned.isNewFile)
            XCTAssertEqual(planned.string as String, "brand new\n")
            XCTAssertFalse(FileManager.default.fileExists(atPath: newURL.path))
        })
    }

    func testRestoreKeepsTheDiskFormatOfFilesChangedWhileTheAppWasClosed() throws {
        let dosURL = try file("dos.txt", Data("one\r\ntwo\r\n".utf8))
        let utf8URL = try file("utf8.txt", Data("Café\n".utf8))
        try quitAndRelaunch(before: { c in
            XCTAssertEqual(c.open(url: dosURL)?.lineEnding, .crlf)
            XCTAssertEqual(c.open(url: utf8URL)?.encoding, .utf8)
        }, betweenLaunches: {
            try Data("one\ntwo\n".utf8).write(to: dosURL)
            try XCTUnwrap(TextEncoding.windows1252.encode("Café\n")).write(to: utf8URL)
        }, after: { c in
            let dos = try document(in: c) { $0.url == dosURL }
            XCTAssertEqual(dos.lineEnding, .lf)
            append("three\n", to: dos)
            try dos.save()
            XCTAssertEqual(try String(contentsOf: dosURL, encoding: .utf8), "one\ntwo\nthree\n")

            let latin = try document(in: c) { $0.url == utf8URL }
            XCTAssertEqual(latin.encoding, .windows1252)
            XCTAssertEqual(latin.string as String, "Café\n")
            XCTAssertFalse(latin.isDirty)
        })
    }

    func testBuffersBeyondTheLargeThresholdAreSavedOnQuit() throws {
        let line = "large buffer line\n"
        let count = 4_000_000 / line.utf16.count + 10_000
        let largeURL = try file("large.txt", Data(String(repeating: "disk line\r\n", count: 400_000).utf8))
        var untitledName = ""
        try quitAndRelaunch(asynchronousSaveFirst: true, before: { c in
            let untitled = Document()
            c.activeGroup.add(untitled)
            append(String(repeating: line, count: count), to: untitled)
            XCTAssertGreaterThan(untitled.length, 4_000_000)
            untitledName = untitled.displayName
            let large = try XCTUnwrap(c.open(url: largeURL))
            append(String(repeating: line, count: 100_000), to: large)
            XCTAssertGreaterThan(large.length, 4_000_000)
        }, after: { c in
            let untitled = try document(in: c) { $0.displayName == untitledName }
            XCTAssertEqual(untitled.length, line.utf16.count * count)
            XCTAssertTrue(untitled.isDirty)
            let large = try document(in: c) { $0.url == largeURL }
            XCTAssertEqual(large.lineEnding, .crlf)
            XCTAssertTrue(large.isDirty)
            XCTAssertEqual(large.string as String,
                           String(repeating: "disk line\n", count: 400_000) + String(repeating: line, count: 100_000))
        })
    }

    func testUnreadableBufferSurvivesNextSessionSave() throws {
        try retryUnreadableBuffer(editFallback: false)
    }

    func testRetryKeepsIndependentEditsToTheFallbackDocument() throws {
        try retryUnreadableBuffer(editFallback: true)
    }

    private func retryUnreadableBuffer(editFallback: Bool) throws {
        let url = try file("story.txt", Data("on disk".utf8))
        var backup: URL!
        var original = Data()
        let damaged = Data([0xff, 0x80, 0x41])
        try quitAndRelaunch(before: { c in
            append(" with changes", to: try XCTUnwrap(c.open(url: url)))
        }, betweenLaunches: {
            let name = try XCTUnwrap(store.load()?.windows.first?.groups.first?.tabs.first?.buffer)
            backup = store.bufferDirectory.appendingPathComponent(name)
            original = try Data(contentsOf: backup)
            try damaged.write(to: backup)
        }, after: { c in
            let live = try XCTUnwrap(c.activeDocument)
            XCTAssertEqual(live.string as String, "on disk")
            store.stateProvider = { [c.sessionState()] }
            try store.saveNow(synchronously: true).get()
            XCTAssertEqual(try Data(contentsOf: backup), damaged)
            let held = try XCTUnwrap(store.load()?.windows.first { $0.deferred == true })
            XCTAssertEqual(held.groups.first?.tabs.first?.buffer, backup.lastPathComponent)

            let failed = MainWindowController()
            defer { close(failed) }
            // Exercise both corrupt data and a temporarily absent backup on retry.
            if editFallback { try FileManager.default.removeItem(at: backup) }
            XCTAssertEqual(store.deferredWindows.count, 1)
            failed.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
            try store.saveNow(synchronously: true).get()
            XCTAssertEqual(store.deferredWindows.count, 1)
            if !editFallback { XCTAssertEqual(try Data(contentsOf: backup), damaged) }

            if editFallback { append(" with newer edits", to: live) }
            try original.write(to: backup)
            let retry = MainWindowController()
            defer { close(retry) }
            retry.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
            let recovered = try XCTUnwrap(retry.activeDocument)
            XCTAssertEqual(recovered.string as String, "on disk with changes")
            XCTAssertTrue(recovered.isDirty)
            if editFallback {
                XCTAssertEqual(live.string as String, "on disk with newer edits")
                XCTAssertNil(recovered.url)
            } else {
                XCTAssertTrue(live === recovered)
            }
            XCTAssertTrue(store.deferredWindows.isEmpty)
            store.stateProvider = { [c.sessionState(), retry.sessionState()] }
            try store.saveNow(synchronously: true).get()
            let saved = try XCTUnwrap(store.load())
            let names = saved.windows.flatMap(\.groups).flatMap(\.tabs).compactMap(\.buffer)
            let texts = try Set(names.map { try String(contentsOf: store.bufferDirectory.appendingPathComponent($0), encoding: .utf8) })
            XCTAssertTrue(texts.contains("on disk with changes"))
            if editFallback { XCTAssertTrue(texts.contains("on disk with newer edits")) }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "on disk")
        })
    }

    func testLegacySessionKeepsScrollPositionWhenCaretIsElsewhere() throws {
        let url = try file("reading.txt", Data(String(repeating: "line\n", count: 1000).utf8))
        let controller = MainWindowController()
        defer { close(controller) }
        let tab = TabSession(path: url.path, selection: 5, selectionLength: 0, scrollX: 0, scrollY: 1800)
        let window = WindowSession(frame: "", sidebarVisible: false, sidebarWidth: 200, layout: "single",
                                   groups: [GroupSession(tabs: [tab], selected: 0)], activeGroup: 0, fullScreen: false)
        controller.restore(window)
        let editor = try XCTUnwrap(controller.activeEditor)
        XCTAssertEqual(editor.scrollPosition.y, 1800, accuracy: 1)
        XCTAssertEqual(editor.textView.selectedRange().location, 5)
    }

    func testClosedDraftSurvivesTurningOffBothPreferences() throws {
        try checkClosedDraft(fileBacked: false)
    }

    func testReopenLastWindowAfterAutomaticSaveWithPersistenceOff() throws {
        let oldDelegate = NSApp.delegate
        let app = AppDelegate()
        NSApp.delegate = app
        let defaults = AppRuntime.defaults
        let oldQuit = defaults.object(forKey: Settings.Key.quitWhenLastWindowCloses)
        defaults.set(false, forKey: Settings.Key.quitWhenLastWindowCloses)
        store.stateProvider = { app.sessionSnapshot() }
        defer {
            store.stateProvider = nil
            for c in app.controllers { close(c) }
            NSApp.delegate = oldDelegate
            defaults.set(oldQuit, forKey: Settings.Key.quitWhenLastWindowCloses)
        }
        let first = app.newWindow()
        append("only copy", to: try XCTUnwrap(first.activeDocument))
        let window = try XCTUnwrap(first.window)
        XCTAssertTrue(first.windowShouldClose(window))
        window.close()
        XCTAssertTrue(app.controllers.isEmpty)
        let snapshot = try XCTUnwrap(app.sessionSnapshot().first)
        let name = try XCTUnwrap(snapshot.bufferNames.first)
        let backup = store.bufferDirectory.appendingPathComponent(name)
        defaults.set(false, forKey: Settings.Key.hotExit)
        defaults.set(false, forKey: Settings.Key.restoreSession)
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "only copy")
        XCTAssertEqual(store.load()?.windows.first?.bufferNames, [name])

        let reopened = try XCTUnwrap(app.reopenClosedWindow(nil))
        let draft = try XCTUnwrap(reopened.activeDocument)
        XCTAssertEqual(draft.string as String, "only copy")
        append(" edited after disabling", to: draft)
        let reopenedWindow = try XCTUnwrap(reopened.window)
        XCTAssertFalse(reopened.windowShouldClose(reopenedWindow))
        let prompt = try XCTUnwrap(reopenedWindow.attachedSheet)
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "only copy")
        XCTAssertEqual(store.load()?.windows.flatMap(\.bufferNames), [name])
        reopenedWindow.endSheet(prompt, returnCode: .alertThirdButtonReturn)
        let deadline = Date().addingTimeInterval(2)
        while !app.controllers.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(app.controllers.isEmpty)
        store.queue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.sessionFile.path))
    }

    func testClosedFileEditsSurviveTurningOffBothPreferences() throws {
        try checkClosedDraft(fileBacked: true)
    }

    func testClosedDraftAndDeferredWindowSurviveTurningOffBothPreferences() throws {
        try checkClosedDraft(fileBacked: false, withDeferred: true)
    }

    func testReopenedDraftRetainsTheLatestHotExitBackupAfterTogglingAgain() throws {
        try checkClosedDraft(fileBacked: false, toggleAgain: true)
    }

    private func checkClosedDraft(fileBacked: Bool, withDeferred: Bool = false, toggleAgain: Bool = false) throws {
        let url = try file("story.txt", Data("saved".utf8))
        let clean = try file("clean.txt", Data("clean".utf8))
        let expected = (fileBacked ? "saved" : "") + " only copy of this draft"
        let closed = try autoreleasepool { () throws -> WindowSession in
            let c = MainWindowController()
            defer { close(c) }
            _ = try XCTUnwrap(c.open(url: clean))
            let draft: Document
            if fileBacked {
                draft = try XCTUnwrap(c.open(url: url))
            } else {
                draft = Document()
                c.activeGroup.add(draft)
            }
            append(" only copy of this draft", to: draft)
            store.stateProvider = { [c.sessionState()] }
            try store.saveNow(synchronously: true).get()
            var snapshot = c.sessionState()
            snapshot.closed = true
            store.stateProvider = nil
            return snapshot
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let name = try XCTUnwrap(closed.bufferNames.first)
        let backup = store.bufferDirectory.appendingPathComponent(name)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), expected)
        if withDeferred {
            let other = MainWindowController()
            defer { close(other) }
            other.newTab(nil)
            append("other draft", to: try XCTUnwrap(other.activeDocument))
            store.stateProvider = { [closed, other.sessionState()] }
            try store.saveNow(synchronously: true).get()
            var held = other.sessionState()
            held.deferred = true
            store.deferredWindows = [held]
        }
        let otherNames = store.deferredWindows.flatMap(\.bufferNames)
        let fresh = MainWindowController()
        defer { close(fresh) }
        fresh.newTab(nil)
        store.stateProvider = { AppDelegate.sessionWindows(open: [fresh.sessionState()], closed: [closed]) }
        AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
        AppRuntime.defaults.set(false, forKey: Settings.Key.restoreSession)
        append("must not be persisted", to: try XCTUnwrap(fresh.activeDocument))
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), expected)
        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(Set(saved.windows.flatMap(\.bufferNames)), Set(otherNames + [name]))
        XCTAssertEqual(saved.windows.flatMap(\.groups).flatMap(\.tabs).count, otherNames.count + 1)
        XCTAssertTrue(store.windowsForLaunch(saved.windows, hold: false).isEmpty)
        let index = try XCTUnwrap(store.deferredWindows.firstIndex { $0.bufferNames.contains(name) })
        let reopened = MainWindowController()
        defer { close(reopened) }
        reopened.restoreDeferredWindow(at: index)
        let recovered = try XCTUnwrap(reopened.activeDocument)
        XCTAssertEqual(recovered.string as String, expected)
        XCTAssertTrue(recovered.isDirty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "saved")
        store.stateProvider = { [reopened.sessionState()] }
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), expected)

        if toggleAgain {
            AppRuntime.defaults.set(true, forKey: Settings.Key.hotExit)
            append(" updated", to: recovered)
            try store.saveNow(synchronously: true).get()
            let updated = try XCTUnwrap(store.load()?.windows.first?.bufferNames.first)
            AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
            try store.saveNow(synchronously: true).get()
            XCTAssertEqual(store.load()?.windows.first?.deferred, true)
            XCTAssertEqual(store.load()?.windows.first?.bufferNames, [updated])
            let contents = try String(contentsOf: store.bufferDirectory.appendingPathComponent(updated), encoding: .utf8)
            XCTAssertEqual(contents, expected + " updated")
        }

        if fileBacked {
            try recovered.save()
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), expected)
        } else {
            MainWindowController.discardChanges(of: recovered)
        }
        try store.saveNow(synchronously: true).get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        if withDeferred {
            XCTAssertEqual(store.load()?.windows.flatMap(\.bufferNames), otherNames)
        } else {
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.sessionFile.path))
        }
    }

    private func withRecoveredDraft(_ body: (MainWindowController, Document, URL) throws -> Void) throws {
        try quitAndRelaunch(before: { c in
            c.newTab(nil)
            append("original", to: try XCTUnwrap(c.activeDocument))
        }, after: { c in
            let doc = try XCTUnwrap(c.activeDocument)
            let name = try XCTUnwrap(store.load()?.windows.first?.bufferNames.first)
            let backup = store.bufferDirectory.appendingPathComponent(name)
            store.stateProvider = { [c.sessionState()] }
            try body(c, doc, backup)
        })
    }

    private func disablePersistence() {
        AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
        AppRuntime.defaults.set(false, forKey: Settings.Key.restoreSession)
    }

    private func checkRecovery(_ expected: String, backup: URL) throws {
        let saved = try XCTUnwrap(store.load())
        XCTAssertEqual(saved.windows.flatMap(\.bufferNames), [backup.lastPathComponent])
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), expected)
        XCTAssertTrue(store.windowsForLaunch(saved.windows, hold: false).isEmpty)
        let retry = MainWindowController()
        defer { close(retry) }
        retry.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
        XCTAssertEqual(retry.activeDocument?.string as String?, expected)
    }

    func testDamagedLiveBackupIsRepairedBeforeQuit() throws {
        let text = "live draft \u{1F4DA}"
        try quitAndRelaunch(before: { c in
            c.newTab(nil)
            let doc = try XCTUnwrap(c.activeDocument)
            append(text, to: doc)
            store.stateProvider = { [c.sessionState()] }
            try store.saveNow(synchronously: true).get()
            let name = try XCTUnwrap(store.load()?.windows.first?.bufferNames.first)
            let backup = store.bufferDirectory.appendingPathComponent(name)
            for damaged in [Data(), Data("live".utf8), Data("lost draft \u{1F4DA}".utf8)] {
                try damaged.write(to: backup)
                XCTAssertEqual(doc.string as String, text)
                try store.saveNow(synchronously: true).get()
                XCTAssertEqual(try Data(contentsOf: backup), Data(text.utf8))
            }
        }, after: { c in
            XCTAssertEqual(c.activeDocument?.string as String?, text)
        })
    }

    func testTruncatedCandidateAfterManifestFailureIsRepairedBeforeCommit() throws {
        try withRecoveredDraft { _, doc, backup in
            append(" updated", to: doc)
            let candidate = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(store.bufferName(for: doc)))
            let support = store.directory
            defer { store.directory = support }
            store.directory = try file("blocked", Data([1]))
            XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
            store.directory = support
            XCTAssertEqual(try Data(contentsOf: candidate), Data("original updated".utf8))
            try Data().write(to: candidate)
            XCTAssertEqual(try Data(contentsOf: backup), Data("original".utf8))
            try store.saveNow(synchronously: true).get()
            XCTAssertEqual(try Data(contentsOf: candidate), Data("original updated".utf8))
            let retry = MainWindowController()
            defer { close(retry) }
            retry.restore(try XCTUnwrap(store.load()?.windows.first))
            XCTAssertEqual(retry.activeDocument?.string as String?, "original updated")
        }
    }

    func testCorruptionAfterSnapshotCannotSupersedeCommittedDraft() throws {
        try withRecoveredDraft { _, doc, backup in
            append(" updated", to: doc)
            let candidate = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(store.bufferName(for: doc)))
            let support = store.directory
            defer { store.directory = support }
            store.directory = try file("blocked", Data([1]))
            XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
            store.directory = support
            store.queue.suspend()
            do {
                defer { store.queue.resume() }
                try store.saveNow(synchronously: false).get()
                try Data("original altered".utf8).write(to: candidate)
            }
            store.queue.sync {}
            XCTAssertEqual(store.load()?.windows.first?.bufferNames, [backup.lastPathComponent])
            XCTAssertEqual(try Data(contentsOf: backup), Data("original".utf8))
            XCTAssertEqual(doc.recoveryTab?.buffer, backup.lastPathComponent)
        }
    }

    func testFailedReplacementThenDisableWithObstruction() throws {
        try checkReplacementFailure(removeObstruction: false)
    }

    func testFailedReplacementThenDisableAfterRemovingObstruction() throws {
        try checkReplacementFailure(removeObstruction: true)
    }

    private func checkReplacementFailure(removeObstruction: Bool) throws {
        try withRecoveredDraft { _, doc, backup in
            append(" updated", to: doc)
            let blocked = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(store.bufferName(for: doc)))
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
            try Data([1]).write(to: blocked.appendingPathComponent("block"))
            try store.saveNow(synchronously: false).get()
            store.queue.sync {}
            XCTAssertEqual(store.load()?.windows.first?.bufferNames, [backup.lastPathComponent])
            XCTAssertEqual(doc.recoveryTab?.buffer, backup.lastPathComponent)
            if removeObstruction { try FileManager.default.removeItem(at: blocked) }
            disablePersistence()
            try store.saveNow(synchronously: true).get()
            try checkRecovery("original", backup: backup)
        }
    }

    func testWrittenReplacementDoesNotAdvanceRecoveryOnManifestFailure() throws {
        try withRecoveredDraft { _, doc, backup in
            append(" updated", to: doc)
            let candidate = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(store.bufferName(for: doc)))
            let support = store.directory
            defer { store.directory = support }
            store.directory = try file("not-a-directory", Data([1]))
            XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
            store.directory = support
            XCTAssertEqual(try String(contentsOf: candidate, encoding: .utf8), "original updated")
            XCTAssertEqual(doc.recoveryTab?.buffer, backup.lastPathComponent)
            disablePersistence()
            try store.saveNow(synchronously: true).get()
            try checkRecovery("original", backup: backup)
        }
    }

    func testQueuedPreferenceChangeUsesLastSuccessfulReplacement() throws {
        try withRecoveredDraft { _, doc, backup in
            store.queue.suspend()
            let committed: URL
            do {
                defer { store.queue.resume() }
                append(" first", to: doc)
                try store.saveNow(synchronously: false).get()
                append(" second", to: doc)
                committed = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(store.bufferName(for: doc)))
                try store.saveNow(synchronously: false).get()
                append(" failed", to: doc)
                let blocked = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(store.bufferName(for: doc)))
                try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
                try Data([1]).write(to: blocked.appendingPathComponent("block"))
                try store.saveNow(synchronously: false).get()
                XCTAssertEqual(doc.recoveryTab?.buffer, backup.lastPathComponent)
                disablePersistence()
                try store.saveNow(synchronously: false).get()
            }
            store.queue.sync {}
            XCTAssertEqual(doc.recoveryTab?.buffer, committed.lastPathComponent)
            try checkRecovery("original first second", backup: committed)
        }
    }

    func testMissingRetainedTabAllowsOtherTabsToPersistWithRestoreOn() throws {
        try withRecoveredDraft { c, _, backup in
            AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
            let away = directory.appendingPathComponent("away")
            try FileManager.default.moveItem(at: backup, to: away)
            let url = try file("other.txt", Data("other".utf8))
            _ = try XCTUnwrap(c.open(url: url))
            try store.saveNow(synchronously: true).get()
            let window = try XCTUnwrap(store.load()?.windows.first)
            XCTAssertEqual(window.bufferNames, [backup.lastPathComponent])
            XCTAssertTrue(window.groups.flatMap(\.tabs).contains { $0.path == url.path })
            let nextLaunch = MainWindowController()
            defer { close(nextLaunch) }
            nextLaunch.restore(window)
            XCTAssertEqual(store.deferredWindows.flatMap(\.bufferNames), [backup.lastPathComponent])
            XCTAssertNotNil(nextLaunch.allOpenDocuments().first { $0.url == url })
            store.stateProvider = { [nextLaunch.sessionState()] }
            try FileManager.default.moveItem(at: away, to: backup)
            try store.saveNow(synchronously: true).get()
            let retry = MainWindowController()
            defer { close(retry) }
            retry.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
            let draft = try document(in: retry) { $0.url == nil }
            XCTAssertEqual(draft.string as String, "original")
        }
    }

    func testRetainingOneTabDoesNotWaiveAnotherTabsRequiredBackup() throws {
        try withRecoveredDraft { c, _, backup in
            AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
            let original = try Data(contentsOf: store.sessionFile)
            var mixed = c.sessionState()
            mixed.groups[0].tabs.append(TabSession(path: nil, buffer: "not-written.txt", selection: 0,
                                                   selectionLength: 0, scrollX: 0, scrollY: 0))
            store.stateProvider = { [mixed] }
            XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
            XCTAssertEqual(try Data(contentsOf: store.sessionFile), original)
            XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "original")
        }
    }

    func testValidUTF8CorruptionWithoutLiveDraftIsDeferredUntilRepaired() throws {
        let url = try file("story.txt", Data("on disk".utf8))
        let original = Data("on disk with edits".utf8)
        let damaged = Data("on disk with other".utf8)
        XCTAssertEqual(damaged.count, original.count)
        var backup: URL!
        try quitAndRelaunch(before: { c in
            append(" with edits", to: try XCTUnwrap(c.open(url: url)))
        }, betweenLaunches: {
            let name = try XCTUnwrap(store.load()?.windows.first?.bufferNames.first)
            backup = store.bufferDirectory.appendingPathComponent(name)
            try damaged.write(to: backup)
        }, after: { c in
            XCTAssertEqual(c.activeDocument?.string as String?, "on disk")
            XCTAssertEqual(store.deferredWindows.flatMap(\.bufferNames), [backup.lastPathComponent])
            store.stateProvider = { [c.sessionState()] }
            try store.saveNow(synchronously: true).get()
            XCTAssertEqual(try Data(contentsOf: backup), damaged)
            let session = try XCTUnwrap(store.load())
            _ = store.windowsForLaunch(session.windows, hold: false)
            try Data().write(to: backup)
            let failed = MainWindowController()
            defer { close(failed) }
            failed.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
            XCTAssertEqual(failed.activeDocument?.string as String?, "on disk")
            try original.write(to: backup)
            let retry = MainWindowController()
            defer { close(retry) }
            retry.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
            XCTAssertEqual(retry.activeDocument?.string as String?, "on disk with edits")
            XCTAssertTrue(store.deferredWindows.isEmpty)
        })
    }

    func testEmptyUnsavedEditRestoresAsAnIntentionalDeletion() throws {
        let url = try file("story.txt", Data("on disk".utf8))
        try quitAndRelaunch(before: { c in
            let doc = try XCTUnwrap(c.open(url: url))
            doc.textStorage.replaceCharacters(in: NSRange(location: 0, length: doc.length), with: "")
        }, after: { c in
            let tab = try XCTUnwrap(store.load()?.windows.first?.groups.first?.tabs.first)
            XCTAssertEqual(tab.bufferIntegrity?.byteCount, 0)
            let draft = try XCTUnwrap(c.activeDocument)
            XCTAssertEqual(draft.length, 0)
            XCTAssertTrue(draft.isDirty)
            XCTAssertTrue(store.deferredWindows.isEmpty)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "on disk")
        })
    }

    func testLegacyManifestWithoutIntegrityStillRestoresUTF8() throws {
        let name = "previous.txt"
        let json = """
        {"version":1,"windows":[{"frame":"","sidebarVisible":false,"sidebarWidth":240,
        "layout":"single","activeGroup":0,"fullScreen":false,"groups":[{"selected":0,
        "tabs":[{"buffer":"previous.txt","selection":0,"selectionLength":0,"scrollX":0,"scrollY":0}]}]}]}
        """
        try FileManager.default.createDirectory(at: store.bufferDirectory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: store.sessionFile)
        let text = "previous draft \u{1F4DA}"
        try Data(text.utf8).write(to: store.bufferDirectory.appendingPathComponent(name))
        let c = MainWindowController()
        defer { close(c) }
        c.restore(try XCTUnwrap(store.load()?.windows.first))
        XCTAssertEqual(c.activeDocument?.string as String?, text)
        XCTAssertTrue(store.deferredWindows.isEmpty)
        store.stateProvider = { [c.sessionState()] }
        try store.saveNow(synchronously: true).get()
        let tab = try XCTUnwrap(store.load()?.windows.first?.groups.first?.tabs.first)
        XCTAssertEqual(tab.bufferIntegrity?.byteCount, text.utf8.count)
    }

    func testClosedWindowDetectsSameSizeDamageWithoutReloadingManifest() throws {
        let original = MainWindowController()
        original.newTab(nil)
        append("original", to: try XCTUnwrap(original.activeDocument))
        store.stateProvider = { [original.sessionState()] }
        try store.saveNow(synchronously: true).get()
        var closed = original.sessionState()
        closed.closed = true
        store.stateProvider = { [closed] }
        close(original)
        let backup = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(closed.bufferNames.first))
        try Data("tampered".utf8).write(to: backup)
        let reopened = MainWindowController()
        defer { close(reopened) }
        reopened.restore(closed)
        XCTAssertEqual(reopened.activeDocument?.length, 0)
        XCTAssertEqual(store.deferredWindows.flatMap(\.bufferNames), closed.bufferNames)
    }

    func testBackupMissingOnlyDuringInitialRestoreSurvivesCleanup() throws {
        let url = try file("story.txt", Data("on disk".utf8))
        let away = directory.appendingPathComponent("away")
        var backup: URL!
        try quitAndRelaunch(before: { c in
            append(" with changes", to: try XCTUnwrap(c.open(url: url)))
        }, betweenLaunches: {
            let name = try XCTUnwrap(store.load()?.windows.first?.groups.first?.tabs.first?.buffer)
            backup = store.bufferDirectory.appendingPathComponent(name)
            try FileManager.default.moveItem(at: backup, to: away)
        }, after: { c in
            let live = try XCTUnwrap(c.activeDocument)
            XCTAssertEqual(live.string as String, "on disk")
            XCTAssertFalse(live.isDirty)
            try FileManager.default.moveItem(at: away, to: backup)
            store.stateProvider = { [c.sessionState()] }
            try store.saveNow(synchronously: true).get()
            XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "on disk with changes")
            let held = try XCTUnwrap(store.load()?.windows.first { $0.deferred == true })
            XCTAssertEqual(held.groups.first?.tabs.first?.buffer, backup.lastPathComponent)

            let retry = MainWindowController()
            defer { close(retry) }
            retry.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
            XCTAssertTrue(retry.activeDocument === live)
            XCTAssertEqual(live.string as String, "on disk with changes")
            XCTAssertTrue(live.isDirty)
            XCTAssertTrue(store.deferredWindows.isEmpty)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "on disk")
        })
    }

    func testMissingUntitledBackupCanReturnAfterAnotherLaunch() throws {
        let away = directory.appendingPathComponent("away")
        var backup: URL!
        try quitAndRelaunch(before: { c in
            let draft = Document()
            c.activeGroup.add(draft)
            append("original draft", to: draft)
        }, betweenLaunches: {
            let name = try XCTUnwrap(store.load()?.windows.first?.groups.first?.tabs.first?.buffer)
            backup = store.bufferDirectory.appendingPathComponent(name)
            try FileManager.default.moveItem(at: backup, to: away)
        }, after: { c in
            let fallback = try XCTUnwrap(c.activeDocument)
            XCTAssertEqual(fallback.length, 0)
            append("new draft", to: fallback)
            store.stateProvider = { [c.sessionState()] }
            try store.saveNow(synchronously: true).get()
        })

        let session = try XCTUnwrap(store.load())
        let open = store.windowsForLaunch(session.windows, hold: false)
        let fresh = MainWindowController()
        defer { close(fresh) }
        fresh.restore(try XCTUnwrap(open.first))
        XCTAssertEqual(fresh.activeDocument?.string as String?, "new draft")
        XCTAssertEqual(store.deferredWindows.first?.groups.first?.tabs.first?.buffer, backup.lastPathComponent)
        try FileManager.default.moveItem(at: away, to: backup)
        store.stateProvider = { [fresh.sessionState()] }
        try store.saveNow(synchronously: true).get()
        let retry = MainWindowController()
        defer { close(retry) }
        retry.restoreDeferredWindow(at: try XCTUnwrap(store.deferredWindows.indices.first))
        XCTAssertEqual(retry.activeDocument?.string as String?, "original draft")
        XCTAssertEqual(fresh.activeDocument?.string as String?, "new draft")
        XCTAssertTrue(store.deferredWindows.isEmpty)
    }

    func testMissingBufferFilesRestoreWithoutCrashingOrLosingTheFile() throws {
        let url = try file("backed.txt", Data("on disk\n".utf8))
        var untitledName = ""
        try quitAndRelaunch(before: { c in
            let untitled = Document()
            c.activeGroup.add(untitled)
            append("lost backup\n", to: untitled)
            untitledName = untitled.displayName
            append("edit\n", to: try XCTUnwrap(c.open(url: url)))
        }, betweenLaunches: {
            for name in try FileManager.default.contentsOfDirectory(atPath: store.bufferDirectory.path) {
                try FileManager.default.removeItem(at: store.bufferDirectory.appendingPathComponent(name))
            }
        }, after: { c in
            let backed = try document(in: c) { $0.url == url }
            XCTAssertEqual(backed.string as String, "on disk\n")
            XCTAssertFalse(backed.isDirty)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "on disk\n")
            XCTAssertNotNil(c.allOpenDocuments().first { $0.displayName == untitledName })
            store.stateProvider = { [c.sessionState()] }
            XCTAssertNoThrow(try store.saveNow(synchronously: true).get())
        })
    }
}

/// Uses separate store instances to model one launch writing backups and the next reading them.
final class SessionManifestRecoveryTests: XCTestCase {
    private var directory: URL!
    private var oldHotExit: Any?
    private var oldRestoreSession: Any?

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: "/tmp").appendingPathComponent("TovriManifest-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let d = AppRuntime.defaults
        oldHotExit = d.object(forKey: Settings.Key.hotExit)
        oldRestoreSession = d.object(forKey: Settings.Key.restoreSession)
        d.set(true, forKey: Settings.Key.hotExit)
        d.set(true, forKey: Settings.Key.restoreSession)
        Settings.shared.reloadFromDefaults()
    }

    override func tearDownWithError() throws {
        let d = AppRuntime.defaults
        if let oldHotExit { d.set(oldHotExit, forKey: Settings.Key.hotExit) } else { d.removeObject(forKey: Settings.Key.hotExit) }
        if let oldRestoreSession { d.set(oldRestoreSession, forKey: Settings.Key.restoreSession) } else { d.removeObject(forKey: Settings.Key.restoreSession) }
        Settings.shared.reloadFromDefaults()
        try FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> SessionStore {
        let store = SessionStore()
        store.directory = directory
        store.bufferDirectory = directory.appendingPathComponent("Buffers")
        return store
    }

    private func bind(_ store: SessionStore, _ docs: [Document]) {
        store.stateProvider = { [weak store] in
            let tabs = docs.map { doc in
                TabSession(path: nil, untitledName: doc.displayName, buffer: store?.bufferName(for: doc),
                           selection: 0, selectionLength: 0, scrollX: 0, scrollY: 0,
                           language: nil, encoding: doc.encoding.rawValue, lineEnding: doc.lineEnding.rawValue)
            }
            return [WindowSession(frame: "", folder: nil, sidebarVisible: false, sidebarWidth: 240,
                                  layout: "single", groups: [GroupSession(tabs: tabs, selected: 0)],
                                  activeGroup: 0, fullScreen: false)]
        }
    }

    private func buffers(_ store: SessionStore) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.bufferDirectory.path).sorted()
    }

    private func writePreviousLaunch() throws -> (SessionStore, [String]) {
        let previous = makeStore()
        let doc = Document()
        doc.restoreBuffer("work from the previous launch")
        bind(previous, [doc])
        try previous.saveNow(synchronously: true).get()
        let names = try buffers(previous)
        XCTAssertEqual(names.count, 1)
        return (previous, names)
    }

    func testUnreadableManifestNeverDeletesTheBackupsItReferenced() throws {
        let (_, names) = try writePreviousLaunch()
        let manifest = try Data(contentsOf: makeStore().sessionFile)
        let corruptions: [String: Data] = [
            "truncated": manifest.prefix(manifest.count / 2),
            "empty": Data(),
            "garbage": Data([0xFF, 0x00, 0x7B, 0x22]),
            "unexpected shape": Data(#"{"version":2,"windows":{"main":true}}"#.utf8),
        ]
        for (name, bytes) in corruptions {
            try bytes.write(to: makeStore().sessionFile)
            let next = makeStore()
            XCTAssertNil(next.load(), name)
            let fresh = Document()
            fresh.restoreBuffer("new launch work \(name)")
            bind(next, [fresh])
            try next.saveNow(synchronously: true).get()
            let remaining = try buffers(next)
            for old in names { XCTAssertTrue(remaining.contains(old), "\(name): \(old) was deleted") }
            XCTAssertEqual(try String(contentsOf: next.bufferDirectory.appendingPathComponent(names[0]), encoding: .utf8),
                           "work from the previous launch")
        }
    }

    func testBackupsFromALoadedSessionAreCollectedOnceNoLongerNeeded() throws {
        let (_, names) = try writePreviousLaunch()
        let stray = makeStore().bufferDirectory.appendingPathComponent("not-ours.txt")
        try Data("someone else's file".utf8).write(to: stray)

        let next = makeStore()
        let loaded = try XCTUnwrap(next.load())
        XCTAssertEqual(loaded.windows.first?.groups.first?.tabs.first?.buffer, names[0])
        let doc = Document()
        doc.restoreBuffer("replacement")
        bind(next, [doc])
        try next.saveNow(synchronously: true).get()
        let remaining = try buffers(next)
        XCTAssertFalse(remaining.contains(names[0]), "A buffer the loaded session owned should be collected")
        XCTAssertTrue(remaining.contains("not-ours.txt"))
        XCTAssertEqual(remaining.count, 2)
    }
}
