import AppKit

/// One recovery lifetime. Only the serial session writer advances it, after
/// publishing the manifest. A saved/discarded document drops its reference.
final class RecoveryReference {
    private let lock = NSLock()
    private var tab: TabSession

    init(_ tab: TabSession) {
        self.tab = tab
        self.tab.recovery = nil
    }

    var committed: TabSession { lock.withLock { tab } }

    fileprivate func commit(_ replacement: TabSession) {
        lock.withLock {
            tab = replacement
            tab.recovery = nil
        }
    }
}

struct TabSession: Codable {
    struct BufferIntegrity: Codable, Equatable {
        let byteCount: Int
        let sha256: Data
    }

    var path: String?
    var untitledName: String?
    var buffer: String?
    /// UTF-8 backup bytes, independent of the file's original encoding and disk fingerprint.
    var bufferIntegrity: BufferIntegrity? = nil
    var selection: Int
    var selectionLength: Int
    var scrollX: Double
    var scrollY: Double
    var readingAnchor: Int? = nil
    var anchorOffset: Double? = nil
    var language: String?
    var encoding: String?
    var lineEnding: String?
    var isNewFile: Bool? = nil
    /// The file as it was when the backup was taken, so a file changed since then is noticed
    /// before the backup is saved over it.
    var diskStamp: DiskStamp? = nil
    /// Fingerprint of the original on-disk bytes, not of the unsaved buffer.
    var diskFingerprint: Data? = nil
    /// The document and edit version the tab showed, so an older backup of the same buffer from
    /// another window never replaces newer text.
    var documentID: String? = nil
    var editVersion: Int? = nil
    /// The encoding was detected rather than chosen, so the file is detected again on restore.
    var encodingDetected: Bool? = nil
    /// Bookmarked lines, counted from 0.
    var bookmarks: [Int]? = nil

    // Runtime only: queued snapshots can outlive the document that created them.
    enum Recovery {
        case replace(RecoveryReference)
        case retain(RecoveryReference)
    }
    var recovery: Recovery?

    private enum CodingKeys: String, CodingKey {
        case path, untitledName, buffer, selection, selectionLength, scrollX, scrollY, readingAnchor, anchorOffset
        case language, encoding, lineEnding, isNewFile, diskStamp, diskFingerprint, documentID, editVersion
        case encodingDetected, bookmarks, bufferIntegrity
    }

    var backupSource: Document.BackupSource? {
        if let id = documentID.flatMap(UUID.init(uuidString:)), let editVersion {
            return Document.BackupSource(id: id, version: editVersion)
        }
        return buffer.flatMap(SessionStore.backupSource(ofBufferNamed:))
    }
}

struct GroupSession: Codable {
    var tabs: [TabSession]
    var selected: Int
}

struct WindowSession: Codable {
    var frame: String
    var folder: String?
    var sidebarVisible: Bool
    var sidebarWidth: Double
    var layout: String
    var groups: [GroupSession]
    var activeGroup: Int
    var fullScreen: Bool
    /// Closed with the close button and kept only so it can be reopened.
    var closed: Bool? = nil
    /// Held for manual recovery after a skipped restore or a failed backup read.
    var deferred: Bool? = nil

    /// Hot exit stores a buffer only for edits that aren't saved to disk.
    var hasUnsavedChanges: Bool { groups.contains { $0.tabs.contains { $0.buffer != nil } } }
    var isRecoverySnapshot: Bool { closed == true || deferred == true }
    var bufferNames: [String] { groups.flatMap { $0.tabs.compactMap(\.buffer) } }
}

struct AppSession: Codable {
    var version = 1
    var windows: [WindowSession]
}

/// Persists open windows, tabs and (with hot exit) unsaved buffers. Saves are debounced and
/// incremental: a buffer file is rewritten only when its document changed since the last write,
/// and file I/O happens off the main thread except when the app quits.
final class SessionStore {
    static let shared = SessionStore()

    /// Supplies the windows to persist; set by the app delegate.
    var stateProvider: (() -> [WindowSession])?

    let queue = DispatchQueue(label: "app.tovri.session", qos: .utility)
    private var scheduled = false
    private struct BufferWrite {
        let documentID: UUID
        let version: Int
        let name: String
        let text: NSString
    }
    private struct WrittenBuffer {
        let version: Int
        let name: String
        let stamp: BufferStamp
        let integrity: TabSession.BufferIntegrity
    }
    /// Include ctime so an in-place edit with a restored modification date
    /// still invalidates the cache. Unchanged autosaves need only lstat.
    private struct BufferStamp: Equatable {
        let file: DiskStamp
        let changeSeconds: Int
        let changeNanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            file = DiskStamp(info: info)
            changeSeconds = info.st_ctimespec.tv_sec
            changeNanoseconds = info.st_ctimespec.tv_nsec
        }
    }
    private let writtenLock = NSLock()
    private var writtenVersions: [UUID: WrittenBuffer] = [:]
    private var inFlightBuffers: [UUID: String] = [:]
    /// Buffer files garbage collection may delete: ones this store wrote or found in the session it
    /// loaded. Anything else, such as backups listed in an unreadable Session.json, is left alone.
    private var ownedBuffers: Set<String> = []
    /// Files written before a failed manifest update are owned, but not committed.
    private var committedBuffers: Set<String> = []
    private var generation = 0
    private var pendingWrites: [String: BufferWrite] = [:]
    private var allowLarge = false
    private static let largeBuffer = 4_000_000
    private var lastLargeWrite: [UUID: TimeInterval] = [:]
    private var deferredBackupDelay: TimeInterval?
    var deferredWindows: [WindowSession] = []
    private var needsManifestBackup = false
    var nowProvider: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    func windowsForLaunch(_ windows: [WindowSession], hold: Bool) -> [WindowSession] {
        deferredWindows = windows.filter { $0.deferred == true }
        var open = windows.filter { $0.deferred != true }
        let restore = Settings.shared.restoreSession
        if !restore { open = Self.hotExitOnlyWindows(from: open) }
        // A launch may follow a preference change before the next session save.
        // Existing backups are recoverable, not permission to reopen windows.
        guard hold || (!restore && !Settings.shared.hotExit) else { return open }
        for var window in open {
            window.deferred = true
            deferredWindows.append(window)
        }
        return []
    }

    lazy var directory: URL = AppRuntime.supportDirectory

    lazy var bufferDirectory: URL = {
        directory.appendingPathComponent("Buffers", isDirectory: true)
    }()

    var sessionFile: URL { directory.appendingPathComponent("Session.json") }

    func setNeedsSave() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.saveNow(synchronously: false)
        }
    }

    private func collectBuffers(in dir: URL, keeping keep: Set<String>, pass: Int) {
        let fm = FileManager.default
        let existing = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        writtenLock.lock()
        defer { writtenLock.unlock() }
        guard generation == pass else { return }
        for name in existing where !keep.contains(name) && ownedBuffers.contains(name) {
            let url = dir.appendingPathComponent(name)
            // A directory substituted for a buffer must never be removed recursively.
            if BufferStamp(url) != nil, unlink(url.path) == 0 { ownedBuffers.remove(name) }
        }
        writtenVersions = writtenVersions.filter { keep.contains($0.value.name) }
        lastLargeWrite = lastLargeWrite.filter { writtenVersions[$0.key] != nil }
    }

    /// Returns the buffer file name that holds `doc`'s contents, queueing a write if it changed.
    func bufferName(for doc: Document) -> String? {
        writtenLock.lock()
        let written = writtenVersions[doc.id]
        let inFlight = inFlightBuffers[doc.id]
        writtenLock.unlock()
        let available = written.flatMap { buffer in
            BufferStamp(bufferDirectory.appendingPathComponent(buffer.name)) == buffer.stamp ? buffer : nil
        }
        if let available, available.version == doc.editVersion { return available.name }
        // A new version must not overwrite a buffer referenced by the last committed session.
        let name = "\(doc.id.uuidString)-\(doc.editVersion).txt"
        if pendingWrites[name] != nil { return name }
        if inFlight == name { return name }
        if doc.length > SessionStore.largeBuffer && !allowLarge {
            // Copying a huge buffer stalls typing, so between quits it is backed up less often,
            // reusing the buffer currently being written on `queue` or already on disk.
            let now = nowProvider()
            let interval = max(60, Double(doc.length) / 1_000_000 * 3)
            writtenLock.lock()
            let fallback = inFlight ?? available?.name
            if let last = lastLargeWrite[doc.id], now - last < interval,
               fallback != nil || pendingWrites.values.contains(where: { $0.documentID == doc.id }) {
                writtenLock.unlock()
                deferredBackupDelay = min(deferredBackupDelay ?? interval, interval - (now - last))
                return fallback
            }
            lastLargeWrite[doc.id] = now
            writtenLock.unlock()
        }
        pendingWrites[name] = BufferWrite(documentID: doc.id, version: doc.editVersion, name: name,
                                          text: doc.string.copy() as! NSString)
        return name
    }

    /// Also covers windows reopened in memory, without decoding a new manifest.
    func bufferIntegrity(for id: UUID, named name: String) -> TabSession.BufferIntegrity? {
        guard let cached = writtenLock.withLock({ writtenVersions[id] }),
              cached.name == name else { return nil }
        return cached.integrity
    }

    func readBuffer(named name: String, expected: TabSession.BufferIntegrity?) throws -> String {
        try Self.readBuffer(at: bufferDirectory.appendingPathComponent(name), expected: expected)
    }

    private static func readBuffer(at url: URL, expected: TabSession.BufferIntegrity?) throws -> String {
        let corrupt = CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
        guard let stamp = BufferStamp(url) else { throw CocoaError(.fileReadNoSuchFile) }
        if let expected, stamp.file.size != expected.byteCount { throw corrupt }
        let bytes = try Document.readFile(url, maxBytes: expected?.byteCount ?? Int.max)
        // Hash on the worker while decoding. Legacy manifests have no checksum.
        let digest = expected.map { _ in PendingFingerprint(bytes) }
        guard let text = String(data: bytes, encoding: .utf8) else { throw corrupt }
        if let expected, bytes.count != expected.byteCount || digest?.value != expected.sha256 { throw corrupt }
        return text
    }

    /// Reads the document and version back out of a buffer name, for sessions saved before tabs
    /// recorded them.
    static func backupSource(ofBufferNamed name: String) -> Document.BackupSource? {
        guard name.hasSuffix(".txt"), name.count > 41 else { return nil }
        let base = name.dropLast(4)
        guard let id = UUID(uuidString: String(base.prefix(36))), base.dropFirst(36).first == "-",
              let version = Int(base.dropFirst(37)) else { return nil }
        return Document.BackupSource(id: id, version: version)
    }

    /// Keep only tabs carrying unsaved hot-exit buffers.
    static func hotExitOnlyWindows(from windows: [WindowSession]) -> [WindowSession] {
        windows.compactMap { w in
            var copy = w
            copy.folder = nil
            var groups: [GroupSession] = []
            var active = 0
            for (index, g) in w.groups.enumerated() {
                let dirtyTabs = g.tabs.filter { $0.buffer != nil }
                guard !dirtyTabs.isEmpty else { continue }
                if index < w.activeGroup { active += 1 }
                let oldSel = (g.selected >= 0 && g.selected < g.tabs.count) ? g.tabs[g.selected] : nil
                let newSel = oldSel.flatMap { s in
                    dirtyTabs.firstIndex { $0.buffer == s.buffer && $0.path == s.path && $0.untitledName == s.untitledName }
                } ?? 0
                groups.append(GroupSession(tabs: dirtyTabs, selected: newSel))
            }
            guard !groups.isEmpty else { return nil }
            copy.groups = groups
            copy.activeGroup = min(active, groups.count - 1)
            if groups.count == 1 { copy.layout = LayoutMode.single.rawValue }
            if groups.count == 2 && w.layout == LayoutMode.columns3.rawValue { copy.layout = LayoutMode.columns2.rawValue }
            return copy
        }
    }

    private struct SavePlan {
        var session: AppSession
        var keep: Set<String> = []
        var required: Set<String> = []
        var checksums: [String: TabSession.BufferIntegrity] = [:]
        var replacements: [(RecoveryReference, TabSession)] = []

        // Resolve on the writer queue, after all earlier attempts have finished.
        // A single active window can mix retained drafts and required new writes.
        init(_ snapshot: AppSession, committed: Set<String>, written: [String: WrittenBuffer]) {
            session = snapshot
            for (wi, window) in snapshot.windows.enumerated() {
                for (gi, group) in window.groups.enumerated() {
                    for (ti, var tab) in group.tabs.enumerated() {
                        if case .retain(let reference) = tab.recovery {
                            let original = reference.committed
                            session.windows[wi].groups[gi].tabs[ti] = original
                            if let name = original.buffer { keep.insert(name) }
                            continue
                        }
                        guard let name = tab.buffer else { continue }
                        if let record = written[name], tab.bufferIntegrity == nil {
                            tab.bufferIntegrity = record.integrity
                            session.windows[wi].groups[gi].tabs[ti] = tab
                        }
                        keep.insert(name)
                        if window.isRecoverySnapshot && committed.contains(name) { continue }
                        required.insert(name)
                        if let integrity = tab.bufferIntegrity { checksums[name] = integrity }
                        if case .replace(let reference) = tab.recovery {
                            replacements.append((reference, tab))
                        }
                    }
                }
            }
        }
    }

    /// Synchronous callers must check the result before discarding any open documents.
    /// Asynchronous calls report successful scheduling; failed writes are retried on the next save.
    @discardableResult
    func saveNow(synchronously: Bool) -> Result<Void, Error> {
        let dir = bufferDirectory
        let file = sessionFile
        guard let provider = stateProvider else { return .success(()) }
        if needsManifestBackup {
            // Retry on the next save if the volume was full or temporarily read-only.
            do {
                let backup = directory.appendingPathComponent("Unreadable-\(UUID().uuidString).json")
                try FileManager.default.copyItem(at: file, to: backup)
                needsManifestBackup = false
            } catch CocoaError.fileReadNoSuchFile {
                needsManifestBackup = false
            } catch { return .failure(error) }
        }
        // Reserve this pass before the provider reads cached buffer names. An older
        // queued save must not collect files that this snapshot may still need.
        writtenLock.lock()
        generation += 1
        let pass = generation
        writtenLock.unlock()
        let restore = Settings.shared.restoreSession, hotExit = Settings.shared.hotExit
        allowLarge = synchronously
        deferredBackupDelay = nil
        var windows = provider()
        allowLarge = false
        if !restore {
            // With both settings off retain only the original closed/recovered
            // drafts. Never start backing up a new document or keep clean tabs.
            if !hotExit { windows.removeAll { !$0.isRecoverySnapshot } }
            windows = Self.hotExitOnlyWindows(from: windows)
            if !hotExit {
                for i in windows.indices { windows[i].deferred = true }
            }
        }
        guard restore || hotExit || !windows.isEmpty || !deferredWindows.isEmpty else {
            pendingWrites = [:]
            let purge = { [self] () -> Result<Void, Error> in
                if unlink(file.path) != 0 && errno != ENOENT {
                    return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
                }
                writtenLock.withLock { committedBuffers = [] }
                collectBuffers(in: dir, keeping: [], pass: pass)
                return .success(())
            }
            if synchronously { return queue.sync(execute: purge) }
            queue.async { _ = purge() }
            return .success(())
        }
        // The last edit may be inside the throttle window. Don't require another keystroke
        // to back it up. A newer pass will have recalculated the earliest remaining delay.
        if let delay = deferredBackupDelay {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.generation == pass else { return }
                self.saveNow(synchronously: false)
            }
        }
        let snapshot = AppSession(windows: windows + deferredWindows)
        let requested = Set(snapshot.windows.lazy.flatMap(\.bufferNames))
        let writes = pendingWrites.values.filter { requested.contains($0.name) }
        pendingWrites = [:]
        writtenLock.lock()
        for write in writes { inFlightBuffers[write.documentID] = write.name }
        writtenLock.unlock()
        let work = { [self] () -> Result<Void, Error> in
            let result = Result {
                let fm = FileManager.default
                // Unsaved buffers can hold secrets, so only this user may read them.
                let privateFolder: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: privateFolder)
                for folder in [dir, file.deletingLastPathComponent()] { try? fm.setAttributes(privateFolder, ofItemAtPath: folder.path) }
                for write in writes {
                    let url = dir.appendingPathComponent(write.name)
                    let bytes = Data((write.text as String).utf8)
                    let digest = PendingFingerprint(bytes)
                    try bytes.write(to: url, options: .atomic)
                    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    guard let stamp = BufferStamp(url), stamp.file.size == bytes.count else {
                        throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
                    }
                    let integrity = TabSession.BufferIntegrity(byteCount: bytes.count, sha256: digest.value)
                    writtenLock.lock()
                    writtenVersions[write.documentID] = WrittenBuffer(version: write.version, name: write.name,
                                                                     stamp: stamp, integrity: integrity)
                    if inFlightBuffers[write.documentID] == write.name { inFlightBuffers.removeValue(forKey: write.documentID) }
                    ownedBuffers.insert(write.name)
                    writtenLock.unlock()
                }
                // A cached file may have changed after the main thread took the
                // snapshot. Abort rather than supersede the last good manifest.
                let (cached, committed) = writtenLock.withLock { (writtenVersions, committedBuffers) }
                let written = Dictionary(uniqueKeysWithValues: cached.values.map { ($0.name, $0) })
                let plan = SavePlan(snapshot, committed: committed, written: written)
                let data = try JSONEncoder().encode(plan.session)
                let justWritten = Set(writes.map(\.name))
                for name in plan.required {
                    let buffer = dir.appendingPathComponent(name)
                    guard let current = BufferStamp(buffer) else {
                        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: buffer.path])
                    }
                    let record = written[name]
                    if let record, current != record.stamp {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: buffer.path])
                    }
                    // Revalidate a staged file after a failed commit, or a required
                    // backup with no matching cache entry. Routine saves use stamps.
                    if let expected = plan.checksums[name],
                       record?.integrity != expected || (!committed.contains(name) && !justWritten.contains(name)) {
                        _ = try Self.readBuffer(at: buffer, expected: expected)
                    }
                }
                try data.write(to: file, options: .atomic)
                writtenLock.withLock { committedBuffers = plan.keep }
                for (reference, tab) in plan.replacements { reference.commit(tab) }
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                // Only collect unreferenced backups after the new manifest is on disk.
                collectBuffers(in: dir, keeping: plan.keep, pass: pass)
            }
            if case .failure = result {
                writtenLock.lock()
                for write in writes {
                    if inFlightBuffers[write.documentID] == write.name { inFlightBuffers.removeValue(forKey: write.documentID) }
                    lastLargeWrite.removeValue(forKey: write.documentID)
                }
                writtenLock.unlock()
            }
            return result
        }
        if synchronously { return queue.sync(execute: work) }
        queue.async { _ = work() }
        return .success(())
    }

    func load() -> AppSession? {
        needsManifestBackup = false
        let session: AppSession
        do {
            session = try JSONDecoder().decode(AppSession.self, from: Data(contentsOf: sessionFile))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            // Never replace the only copy of a damaged manifest on the next autosave.
            needsManifestBackup = true
            return nil
        }
        writtenLock.lock()
        committedBuffers = Set(session.windows.lazy.flatMap(\.bufferNames))
        ownedBuffers.formUnion(committedBuffers)
        writtenLock.unlock()
        return session
    }
}
