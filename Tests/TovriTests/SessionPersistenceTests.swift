import AppKit
import XCTest
@testable import Tovri

final class SessionPersistenceTests: XCTestCase {
    private var directory: URL!
    private var store: SessionStore!
    private var oldHotExit: Any?
    private var oldRestoreSession: Any?

    override func setUpWithError() throws {
        _ = NSApplication.shared
        directory = URL(fileURLWithPath: "/tmp").appendingPathComponent("TovriSession-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = SessionStore()
        store.directory = directory
        store.bufferDirectory = directory.appendingPathComponent("Buffers")
        let d = AppRuntime.defaults
        oldHotExit = d.object(forKey: Settings.Key.hotExit)
        oldRestoreSession = d.object(forKey: Settings.Key.restoreSession)
        d.set(true, forKey: Settings.Key.hotExit)
        d.set(true, forKey: Settings.Key.restoreSession)
        Settings.shared.reloadFromDefaults()
    }

    override func tearDownWithError() throws {
        store.stateProvider = nil
        store = nil
        let d = AppRuntime.defaults
        if let oldHotExit { d.set(oldHotExit, forKey: Settings.Key.hotExit) } else { d.removeObject(forKey: Settings.Key.hotExit) }
        if let oldRestoreSession { d.set(oldRestoreSession, forKey: Settings.Key.restoreSession) } else { d.removeObject(forKey: Settings.Key.restoreSession) }
        Settings.shared.reloadFromDefaults()
        try FileManager.default.removeItem(at: directory)
    }

    private func bind(_ doc: Document) {
        let store = self.store!
        store.stateProvider = { [weak store] in
            let tab = TabSession(path: nil, untitledName: doc.displayName, buffer: store?.bufferName(for: doc),
                                 selection: 0, selectionLength: 0, scrollX: 0, scrollY: 0,
                                 language: nil, encoding: doc.encoding.rawValue, lineEnding: doc.lineEnding.rawValue)
            return [WindowSession(frame: "", folder: nil, sidebarVisible: false, sidebarWidth: 240,
                                  layout: "single", groups: [GroupSession(tabs: [tab], selected: 0)],
                                  activeGroup: 0, fullScreen: false)]
        }
    }

    private func savedBuffer() throws -> URL {
        let name = try XCTUnwrap(store.load()?.windows.first?.groups.first?.tabs.first?.buffer)
        return store.bufferDirectory.appendingPathComponent(name)
    }

    func testTurningOffBothPreferencesBeforeNextSaveDefersOnlyClosedDrafts() throws {
        let draft = Document()
        draft.restoreBuffer("only copy")
        bind(draft)
        try store.saveNow(synchronously: true).get()
        var closed = try XCTUnwrap(store.load()?.windows.first)
        closed.closed = true
        var clean = closed
        clean.groups[0].tabs[0].buffer = nil
        clean.groups[0].tabs[0].path = "/tmp/clean.txt"
        AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
        AppRuntime.defaults.set(false, forKey: Settings.Key.restoreSession)
        XCTAssertTrue(store.windowsForLaunch([closed, clean], hold: false).isEmpty)
        XCTAssertEqual(store.deferredWindows.count, 1)
        XCTAssertEqual(store.deferredWindows.first?.bufferNames, closed.bufferNames)
        store.stateProvider = { [clean] }
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "only copy")

        store.deferredWindows = []
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.sessionFile.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.bufferDirectory.path).isEmpty)
    }

    func testDeferredWindowRetainsUnsavedTextWhenRestoreIsDisabled() throws {
        let doc = Document()
        doc.restoreBuffer("recover me")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let saved = try XCTUnwrap(store.load())
        XCTAssertTrue(store.windowsForLaunch(saved.windows, hold: true).isEmpty)
        store.stateProvider = { [] }
        AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
        AppRuntime.defaults.set(false, forKey: Settings.Key.restoreSession)
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(store.load()?.windows.first?.deferred, true)
        let restarted = try XCTUnwrap(store.load())
        XCTAssertTrue(store.windowsForLaunch(restarted.windows, hold: false).isEmpty)
        XCTAssertEqual(store.deferredWindows.count, 1)
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "recover me")
    }

    func testMissingDeferredBackupDoesNotBlockNewWork() throws {
        let doc = Document()
        doc.restoreBuffer("first")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let saved = try XCTUnwrap(store.load())
        _ = store.windowsForLaunch(saved.windows, hold: true)
        let missing = try savedBuffer()
        try FileManager.default.removeItem(at: missing)
        let fresh = Document()
        fresh.restoreBuffer("new work")
        bind(fresh)
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "new work")
        let restarted = try XCTUnwrap(store.load())
        _ = store.windowsForLaunch(restarted.windows, hold: false)
        XCTAssertEqual(store.deferredWindows.first?.groups.first?.tabs.first?.buffer, missing.lastPathComponent)
    }

    func testUnreadableSessionIsPreservedBeforeNextSave() throws {
        let broken = Data("{\"windows\":[".utf8)
        try broken.write(to: store.sessionFile)
        XCTAssertNil(store.load())
        store.stateProvider = { [] }
        try store.saveNow(synchronously: true).get()
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Unreadable-") }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), broken)
        XCTAssertNotNil(store.load())
    }

    func testFailedBufferWriteIsReportedAndRetriedWithoutAnotherEdit() throws {
        let doc = Document()
        doc.restoreBuffer("unsaved work")
        bind(doc)
        try Data("blocks directory creation".utf8).write(to: store.bufferDirectory)

        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertNil(store.load(), "A manifest must not reference a failed backup")

        try FileManager.default.removeItem(at: store.bufferDirectory)
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "unsaved work")
    }

    func testFailedBufferReplacementPreservesPreviousSessionUntilRetrySucceeds() throws {
        let doc = Document()
        doc.restoreBuffer("previous backup")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let previousManifest = try Data(contentsOf: store.sessionFile)
        let previousBuffer = try savedBuffer()

        doc.restoreBuffer("latest unsaved work")
        let nextName = try XCTUnwrap(store.bufferName(for: doc))
        let blocked = store.bufferDirectory.appendingPathComponent(nextName)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try Data([1]).write(to: blocked.appendingPathComponent("keep-directory-nonempty"))
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try Data(contentsOf: store.sessionFile), previousManifest)
        XCTAssertEqual(try String(contentsOf: previousBuffer, encoding: .utf8), "previous backup")

        try FileManager.default.removeItem(at: blocked)
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "latest unsaved work")
        XCTAssertFalse(FileManager.default.fileExists(atPath: previousBuffer.path))
    }

    func testManifestFailureDoesNotOverwriteOrDeleteThePreviousBuffer() throws {
        let doc = Document()
        doc.restoreBuffer("recoverable version")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let previousManifestURL = store.sessionFile
        let previousManifest = try Data(contentsOf: previousManifestURL)
        let previousBuffer = try savedBuffer()

        let blocked = directory.appendingPathComponent("not-a-directory")
        try Data([1]).write(to: blocked)
        store.directory = blocked // Keep buffer storage writable but make manifest publication fail.
        doc.restoreBuffer("new version")
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try Data(contentsOf: previousManifestURL), previousManifest)
        XCTAssertEqual(try String(contentsOf: previousBuffer, encoding: .utf8), "recoverable version")

        store.directory = directory
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "new version")
    }

    func testUncommittedBufferDoesNotQualifyAsAnUnavailableClosedBackup() throws {
        let doc = Document()
        doc.restoreBuffer("committed")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let original = try savedBuffer()
        doc.restoreBuffer("proposed")
        var closed = try XCTUnwrap(store.stateProvider?().first)
        closed.closed = true
        let proposed = store.bufferDirectory.appendingPathComponent(try XCTUnwrap(closed.bufferNames.first))
        let blocked = directory.appendingPathComponent("not-a-directory")
        try Data([1]).write(to: blocked)
        store.directory = blocked
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        store.directory = directory
        try FileManager.default.moveItem(at: proposed, to: directory.appendingPathComponent("away"))

        store.stateProvider = { [closed] }
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try savedBuffer(), original)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "committed")
    }

    func testSynchronousExitSaveFollowsQueuedSnapshotsAndKeepsTheLatestText() throws {
        let doc = Document()
        bind(doc)
        doc.restoreBuffer("first")
        store.saveNow(synchronously: false)
        doc.restoreBuffer("second")
        store.saveNow(synchronously: false)
        doc.restoreBuffer("last")
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "last")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.bufferDirectory.path).count, 1)
    }

    func testSynchronousExitSaveIncludesLargeUnsavedBuffers() throws {
        let doc = Document()
        doc.restoreBuffer(String(repeating: "large buffer\n", count: 334_000))
        bind(doc)
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), doc.string as String)
    }

    func testLargeBufferGetsItsDeferredBackupEvenIfTypingStops() throws {
        let doc = Document()
        doc.restoreBuffer(String(repeating: "large buffer\n", count: 334_000))
        bind(doc)
        var now: TimeInterval = 1000
        store.nowProvider = { now }
        store.saveNow(synchronously: false)
        store.queue.sync {}
        let original = try savedBuffer()

        now = 1059.95
        doc.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "last edit\n")
        store.saveNow(synchronously: false)
        store.queue.sync {}
        XCTAssertEqual(try savedBuffer(), original)

        now = 1061
        let provider = try XCTUnwrap(store.stateProvider)
        let retried = expectation(description: "Backup resumes when the interval expires")
        store.stateProvider = { retried.fulfill(); return provider() }
        wait(for: [retried], timeout: 2)
        store.queue.sync {}
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8).prefix(10), "last edit\n")
    }

    func testAutosaveRepairsTruncatedLargeBackupWithoutRewritingUnchangedText() throws {
        let doc = Document()
        let text = String(repeating: "large buffer\n", count: 334_000)
        doc.restoreBuffer(text)
        bind(doc)
        store.nowProvider = { 1000 }
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        let backup = try savedBuffer()
        let stamp = try XCTUnwrap(DiskStamp(backup))
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        XCTAssertEqual(DiskStamp(backup), stamp)

        try Data("partial".utf8).write(to: backup)
        try store.saveNow(synchronously: false).get()
        store.queue.sync {}
        XCTAssertEqual(try Data(contentsOf: savedBuffer()), Data(text.utf8))
    }

    func testLargeBufferDoesNotWaitWhenThePreviousBackupIsGone() throws {
        let doc = Document()
        doc.restoreBuffer(String(repeating: "large buffer\n", count: 334_000))
        bind(doc)
        store.saveNow(synchronously: false)
        store.queue.sync {}
        try FileManager.default.removeItem(at: savedBuffer())
        doc.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n")
        store.saveNow(synchronously: false)
        store.queue.sync {}
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8).prefix(4), "new\n")
    }

    func testClosedWindowRetainsMissingBackupAlongsideNewWork() throws {
        let doc = Document()
        doc.restoreBuffer("closed-window work")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        var closed = try XCTUnwrap(store.load()?.windows.first)
        closed.closed = true
        let backup = try savedBuffer()
        let away = directory.appendingPathComponent("away")
        try FileManager.default.moveItem(at: backup, to: away)

        let fresh = Document()
        fresh.restoreBuffer("new work")
        bind(fresh)
        let open = try XCTUnwrap(store.stateProvider)
        store.stateProvider = { open() + [closed] }
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: savedBuffer(), encoding: .utf8), "new work")
        let saved = try XCTUnwrap(store.load()?.windows.last)
        XCTAssertEqual(saved.groups.first?.tabs.first?.buffer, backup.lastPathComponent)
        try FileManager.default.moveItem(at: away, to: backup)
        store.stateProvider = { open() + [saved] }
        try store.saveNow(synchronously: true).get()
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "closed-window work")
    }

    func testOpenWindowSnapshotCannotCommitWithAMissingBuffer() throws {
        let doc = Document()
        doc.restoreBuffer("open-window work")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let saved = try XCTUnwrap(store.load())
        let manifest = try Data(contentsOf: store.sessionFile)
        try FileManager.default.removeItem(at: savedBuffer())
        store.stateProvider = { saved.windows }
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try Data(contentsOf: store.sessionFile), manifest)
    }

    func testFreshStoreCannotPublishDamagedRequiredBackupWithoutLiveText() throws {
        let doc = Document()
        doc.restoreBuffer("original")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let manifest = try Data(contentsOf: store.sessionFile)
        let backup = try savedBuffer()
        let fresh = SessionStore()
        fresh.directory = directory
        fresh.bufferDirectory = store.bufferDirectory
        var window = try XCTUnwrap(fresh.load()?.windows.first)
        window.sidebarVisible.toggle()
        fresh.stateProvider = { [window] }
        try Data("tampered".utf8).write(to: backup)
        XCTAssertThrowsError(try fresh.saveNow(synchronously: true).get())
        XCTAssertEqual(try Data(contentsOf: store.sessionFile), manifest)
        try Data("original".utf8).write(to: backup)
        try fresh.saveNow(synchronously: true).get()
        XCTAssertEqual(fresh.load()?.windows.first?.sidebarVisible, window.sidebarVisible)
    }

    func testDirectoryCannotSatisfyARequiredBackup() throws {
        let doc = Document()
        doc.restoreBuffer("only copy")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let original = try savedBuffer()
        var window = try XCTUnwrap(store.load()?.windows.first)
        window.groups[0].tabs[0].buffer = "blocked.txt"
        let blocked = store.bufferDirectory.appendingPathComponent("blocked.txt")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        store.stateProvider = { [window] }
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try savedBuffer(), original)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "only copy")
    }

    func testFailedManifestPurgeKeepsBackupsAndNeverRemovesDirectories() throws {
        let doc = Document()
        doc.restoreBuffer("original")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let backup = try savedBuffer()
        let file = store.sessionFile
        let away = directory.appendingPathComponent("previous.json")
        try FileManager.default.moveItem(at: file, to: away)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let marker = file.appendingPathComponent("not a session")
        try Data([1]).write(to: marker)
        store.stateProvider = { [] }
        AppRuntime.defaults.set(false, forKey: Settings.Key.hotExit)
        AppRuntime.defaults.set(false, forKey: Settings.Key.restoreSession)
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try Data(contentsOf: marker), Data([1]))
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "original")
    }

    func testClosedWindowCannotPublishAnUnwrittenBackup() throws {
        let doc = Document()
        doc.restoreBuffer("previous work")
        bind(doc)
        try store.saveNow(synchronously: true).get()
        let manifest = try Data(contentsOf: store.sessionFile)
        var closed = try XCTUnwrap(store.load()?.windows.first)
        closed.closed = true
        closed.groups[0].tabs[0].buffer = "never-written.txt"
        store.stateProvider = { [closed] }
        XCTAssertThrowsError(try store.saveNow(synchronously: true).get())
        XCTAssertEqual(try Data(contentsOf: store.sessionFile), manifest)
    }
}
