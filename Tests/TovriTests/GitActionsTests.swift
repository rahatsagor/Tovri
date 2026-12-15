import AppKit
import XCTest
@testable import Tovri

/// Stage, Unstage and Discard Changes in the Changes list, run against real temporary repositories.
final class GitActionsTests: XCTestCase {
    private var dir: URL!
    private var trashDir: URL!
    private var trashed: [URL] = []
    private var marker: URL { dir.appendingPathComponent("ran-filter") }
    private var savedEnvironment: [String: String] = [:]
    private let commit = "git -c user.email=t@example.com -c user.name=t -c core.hooksPath=/dev/null commit -qm"

    override func setUpWithError() throws {
        try XCTSkipIf(GitRepository.executable == nil, "git is not installed")
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tovri-actions-\(UUID().uuidString)").resolvingSymlinksInPath()
        dir = base.appendingPathComponent("repo")
        trashDir = base.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        savedEnvironment = GitRepository.userEnvironment
        // A home without a .gitconfig, so the person's own filters (Git LFS) don't change the results.
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        GitRepository.userEnvironment = ["HOME": home.path]
        XCTAssertEqual(try shell("git init -q . && git config user.email t@example.com && git config user.name t"), 0)
    }

    override func tearDown() {
        GitRepository.userEnvironment = savedEnvironment
        if let dir { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    }

    @discardableResult
    private func shell(_ command: String, in folder: URL? = nil) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.currentDirectoryURL = folder ?? dir
        p.environment = ["HOME": GitRepository.userEnvironment["HOME"] ?? NSHomeDirectory(), "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func output(_ command: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.currentDirectoryURL = dir
        p.environment = ["HOME": GitRepository.userEnvironment["HOME"] ?? NSHomeDirectory(), "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ text: String, _ name: String) throws {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
    }

    private func read(_ name: String) -> String? { try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) }

    private func repo() throws -> GitRepository { try XCTUnwrap(GitRepository.find(for: dir.appendingPathComponent("x"))) }

    private func changes(_ repo: GitRepository) -> [GitRepository.ChangedFile] {
        var files: [GitRepository.ChangedFile] = []
        let done = expectation(description: "changes")
        repo.changeList { files = $0; done.fulfill() }
        wait(for: [done], timeout: 30)
        return files
    }

    private func staged(_ repo: GitRepository) -> [String: GitFileStatus] {
        Dictionary(changes(repo).filter(\.staged).map { ($0.path, $0.status) }, uniquingKeysWith: { a, _ in a })
    }

    private func unstaged(_ repo: GitRepository) -> [String: GitFileStatus] {
        Dictionary(changes(repo).filter { !$0.staged }.map { ($0.path, $0.status) }, uniquingKeysWith: { a, _ in a })
    }

    /// Stands in for the Trash: moves the item into a folder the test can look in.
    private func trash(_ url: URL) throws {
        let dest = trashDir.appendingPathComponent("\(trashed.count) \(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: dest)
        trashed.append(dest)
    }

    private let oddNames = ["with space.txt", "ünïcødé.txt", "-dash.txt", "[ab].txt", ":colon.txt", "dir/nested file.txt"]

    // MARK: - Parsing

    func testStatusColumnsSplitIntoStagedAndUnstagedChanges() {
        let raw = [" M wt.txt", "M  idx.txt", "MM both.txt", "R  new.txt", "old.txt", "RM moved.txt", "was.txt", "?? untracked.txt",
                   "!! ignored.txt", "UU conflict.txt", "AA added-both.txt", "DD deleted-both.txt", "AU added-us.txt",
                   "A  added.txt", "AM added-mod.txt", " D wt-deleted.txt", "D  idx-deleted.txt", " A intent.txt",
                   " R intent-new.txt", "intent-old.txt", "T  type.txt", "C  copy.txt", "orig.txt"]
        let entries = GitRepository.parseStatusEntries(Data((raw.joined(separator: "\0") + "\0").utf8))
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
        XCTAssertEqual(entries.count, raw.count - 4, "an old path was read as an entry of its own")
        func check(_ path: String, staged: GitFileStatus?, unstaged: GitFileStatus?, status: GitFileStatus, from: String? = nil,
                   line: UInt = #line) {
            guard let e = byPath[path] else { return XCTFail("no entry for \(path)", line: line) }
            XCTAssertEqual(e.staged, staged, "staged \(path)", line: line)
            XCTAssertEqual(e.unstaged, unstaged, "unstaged \(path)", line: line)
            XCTAssertEqual(e.status, status, "status \(path)", line: line)
            XCTAssertEqual(e.originalPath, from, "original path of \(path)", line: line)
        }
        check("wt.txt", staged: nil, unstaged: .modified, status: .modified)
        check("idx.txt", staged: .modified, unstaged: nil, status: .modified)
        check("both.txt", staged: .modified, unstaged: .modified, status: .modified)
        check("new.txt", staged: .renamed, unstaged: nil, status: .renamed, from: "old.txt")
        check("moved.txt", staged: .renamed, unstaged: .modified, status: .renamed, from: "was.txt")
        check("untracked.txt", staged: nil, unstaged: .untracked, status: .untracked)
        check("ignored.txt", staged: nil, unstaged: nil, status: .ignored)
        for c in ["conflict.txt", "added-both.txt", "deleted-both.txt", "added-us.txt"] {
            check(c, staged: nil, unstaged: .conflicted, status: .conflicted)
        }
        check("added.txt", staged: .added, unstaged: nil, status: .added)
        check("added-mod.txt", staged: .added, unstaged: .modified, status: .added)
        check("wt-deleted.txt", staged: nil, unstaged: .deleted, status: .deleted)
        check("idx-deleted.txt", staged: .deleted, unstaged: nil, status: .deleted)
        check("intent.txt", staged: nil, unstaged: .added, status: .modified)
        check("intent-new.txt", staged: nil, unstaged: .renamed, status: .renamed, from: "intent-old.txt")
        check("type.txt", staged: .modified, unstaged: nil, status: .modified)
        check("copy.txt", staged: .added, unstaged: nil, status: .added, from: "orig.txt")
        // The sidebar's combined view is unchanged.
        XCTAssertEqual(GitRepository.parseStatus(Data("MM both.txt\0R  b\0a\0?? n\0".utf8)), ["both.txt": .modified, "b": .renamed, "n": .untracked])
    }

    func testTheListShowsAFileWithStagedAndUnstagedChangesInBothSections() throws {
        try write("one\ntwo\n", "a.txt")
        try shell("git add -A && \(commit) init")
        try write("one\nTWO\n", "a.txt")
        try shell("git add a.txt")
        try write("one\nTWO\nthree\nfour\n", "a.txt")
        try write("x\ny\n", "new.txt")
        let files = changes(try repo())
        let s = try XCTUnwrap(files.first { $0.path == "a.txt" && $0.staged })
        XCTAssertEqual(s.status, .modified)
        XCTAssertEqual(s.added, 1)
        XCTAssertEqual(s.removed, 1)
        let w = try XCTUnwrap(files.first { $0.path == "a.txt" && !$0.staged })
        XCTAssertEqual(w.added, 2, "the unstaged change was counted against HEAD, not the staged copy")
        XCTAssertEqual(w.removed, 0)
        let n = try XCTUnwrap(files.first { $0.path == "new.txt" })
        XCTAssertFalse(n.staged)
        XCTAssertEqual(n.status, .untracked)
        XCTAssertEqual(n.added, 2)
        XCTAssertEqual(files.count, 3)
    }

    // MARK: - Stage and unstage

    func testStagingAndUnstagingModifiedNewAndDeletedFilesWithAnyName() throws {
        let tracked = oddNames + ["a.txt", "b.txt", "gone.txt"]
        for name in tracked { try write("old \(name)\n", name) }
        try shell("git add -A && \(commit) init")
        for name in oddNames + ["a.txt", "b.txt"] { try write("new \(name)\n", name) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("gone.txt"))
        let newNames = ["new file.txt", "-new.txt", "ñew/ünïcødé new.txt"]
        for name in newNames { try write("fresh\n", name) }
        let repo = try repo()

        // `[ab].txt` is a file name, not a pattern matching a.txt and b.txt.
        let bracket = try XCTUnwrap(changes(repo).first { $0.path == "[ab].txt" })
        XCTAssertEqual(repo.stage([bracket]).done, ["[ab].txt"])
        XCTAssertEqual(Set(staged(repo).keys), ["[ab].txt"])

        let all = changes(repo).filter { !$0.staged }
        let everything = Set(oddNames + ["a.txt", "b.txt", "gone.txt"] + newNames)
        XCTAssertEqual(Set(all.map(\.path)), everything.subtracting(["[ab].txt"]))
        let result = repo.stage(all)
        XCTAssertTrue(result.failed.isEmpty, "\(result.failed)")
        XCTAssertTrue(result.refused.isEmpty)
        let s = staged(repo)
        XCTAssertEqual(Set(s.keys), everything)
        XCTAssertEqual(s["gone.txt"], .deleted)
        XCTAssertEqual(s["-new.txt"], .added)
        XCTAssertEqual(s["with space.txt"], .modified)
        XCTAssertTrue(unstaged(repo).isEmpty)

        let back = repo.unstage(changes(repo).filter(\.staged))
        XCTAssertTrue(back.failed.isEmpty, "\(back.failed)")
        XCTAssertTrue(staged(repo).isEmpty)
        let u = unstaged(repo)
        XCTAssertEqual(u["gone.txt"], .deleted)
        XCTAssertEqual(u["-new.txt"], .untracked)
        XCTAssertEqual(u["ünïcødé.txt"], .modified)
        // Unstaging never touches the files themselves.
        XCTAssertEqual(read("-dash.txt"), "new -dash.txt\n")
        XCTAssertEqual(read("ñew/ünïcødé new.txt"), "fresh\n")
        XCTAssertNil(read("gone.txt"))
    }

    func testARenameIsStagedAndUnstagedAsAWhole() throws {
        try write("same content\nmore\nlines\n", "old name.txt")
        try shell("git add -A && \(commit) init && git mv 'old name.txt' 'new name.txt'")
        let repo = try repo()
        let rename = try XCTUnwrap(changes(repo).first)
        XCTAssertTrue(rename.staged)
        XCTAssertEqual(rename.status, .renamed)
        XCTAssertEqual(rename.originalPath, "old name.txt")

        XCTAssertTrue(repo.unstage([rename]).failed.isEmpty)
        XCTAssertTrue(staged(repo).isEmpty, "unstaging the new path left the old path's deletion staged")
        XCTAssertEqual(unstaged(repo), ["old name.txt": .deleted, "new name.txt": .untracked])

        XCTAssertTrue(repo.stage(changes(repo)).failed.isEmpty)
        let again = changes(repo)
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again.first?.status, .renamed)
        XCTAssertEqual(again.first?.originalPath, "old name.txt")
    }

    func testUnstagingWorksBeforeTheFirstCommit() throws {
        try write("a\n", "a.txt")
        try shell("git add a.txt")
        let repo = try repo()
        XCTAssertEqual(staged(repo), ["a.txt": .added])
        XCTAssertEqual(repo.unstage(changes(repo)).done, ["a.txt"])
        XCTAssertEqual(unstaged(repo), ["a.txt": .untracked])
    }

    // MARK: - Discard

    func testDiscardRestoresFilesAndKeepsWhatWasThereInTheTrash() throws {
        for name in oddNames + ["deleted.txt", "both.txt"] { try write("committed \(name)\n", name) }
        try shell("git add -A && \(commit) init")
        for name in oddNames { try write("edited \(name)\n", name) }
        try FileManager.default.removeItem(at: dir.appendingPathComponent("deleted.txt"))
        try write("staged\n", "both.txt")
        try shell("git add both.txt")
        try write("staged\nand more\n", "both.txt")
        let newNames = ["-new file.txt", "ñew.txt"]
        for name in newNames { try write("brand new \(name)\n", name) }
        let repo = try repo()

        let targets = changes(repo).filter { !$0.staged }
        XCTAssertEqual(targets.count, oddNames.count + 2 + newNames.count)
        let result = repo.discard(targets, trash: trash)
        XCTAssertTrue(result.failed.isEmpty, "\(result.failed)")
        XCTAssertTrue(result.refused.isEmpty, "\(result.refused)")
        XCTAssertEqual(Set(result.done), Set(targets.map(\.path)))

        for name in oddNames { XCTAssertEqual(read(name), "committed \(name)\n", name) }
        XCTAssertEqual(read("deleted.txt"), "committed deleted.txt\n")
        XCTAssertEqual(read("both.txt"), "staged\n", "discarding went back past the staged copy")
        XCTAssertEqual(staged(repo), ["both.txt": .modified], "discarding touched what was staged")
        XCTAssertTrue(unstaged(repo).isEmpty)
        for name in newNames { XCTAssertNil(read(name), name) }

        // New files went to the Trash as they were; changed files left a copy there, in one folder.
        let names = trashed.map { $0.lastPathComponent }
        for name in newNames {
            let t = try XCTUnwrap(trashed.first { $0.lastPathComponent.hasSuffix(" " + name) }, name)
            XCTAssertEqual(try String(contentsOf: t, encoding: .utf8), "brand new \(name)\n")
        }
        let folder = try XCTUnwrap(trashed.first { $0.lastPathComponent.contains("Discarded changes in repo") }, "\(names)")
        for name in oddNames {
            XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8), "edited \(name)\n", name)
        }
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("both.txt"), encoding: .utf8), "staged\nand more\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("deleted.txt").path))
        XCTAssertEqual(trashed.count, newNames.count + 1)
    }

    func testNothingIsDiscardedWhenTheTrashFails() throws {
        try write("committed\n", "a.txt")
        try shell("git add -A && \(commit) init")
        try write("precious edit\n", "a.txt")
        try write("precious new\n", "new.txt")
        let repo = try repo()
        struct NoTrash: Error {}
        let result = repo.discard(changes(repo)) { _ in throw NoTrash() }
        XCTAssertTrue(result.done.isEmpty)
        XCTAssertEqual(Set(result.refused.map(\.path)), ["a.txt", "new.txt"])
        XCTAssertTrue(result.refused.allSatisfy { $0.reason == .notBackedUp })
        XCTAssertEqual(read("a.txt"), "precious edit\n")
        XCTAssertEqual(read("new.txt"), "precious new\n")
    }

    func testConflictedFilesAreNotDiscarded() throws {
        try write("base\n", "c.txt")
        try shell("git add -A && \(commit) init && git checkout -q -b other && echo theirs > c.txt && \(commit) theirs -a && git checkout -q - && echo ours > c.txt && \(commit) ours -a")
        try shell("git -c core.hooksPath=/dev/null merge -q other")
        let repo = try repo()
        let c = try XCTUnwrap(changes(repo).first { $0.path == "c.txt" })
        try XCTSkipUnless(c.status == .conflicted, "the merge didn't conflict")
        let before = read("c.txt")
        let result = repo.discard([c], trash: trash)
        XCTAssertEqual(result.refused.first?.reason, .conflicted)
        XCTAssertEqual(read("c.txt"), before)
        XCTAssertTrue(trashed.isEmpty)
    }

    func testDiscardWritesOnlyInsideTheFolderEvenIfTheRepositoryPointsElsewhere() throws {
        try write("committed\n", "a.txt")
        try shell("git add -A && \(commit) init")
        let elsewhere = dir.deletingLastPathComponent().appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try "someone else's file\n".write(to: elsewhere.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
        try shell("git config core.worktree '\(elsewhere.path)'")
        try write("edited\n", "a.txt")
        let repo = try repo()
        let a = try XCTUnwrap(changes(repo).first { $0.path == "a.txt" })
        XCTAssertEqual(repo.discard([a], trash: trash).done, ["a.txt"])
        XCTAssertEqual(read("a.txt"), "committed\n")
        XCTAssertEqual(try String(contentsOf: elsewhere.appendingPathComponent("a.txt"), encoding: .utf8), "someone else's file\n")
    }

    // MARK: - Filters

    /// A filter that records that it ran, then passes its input through.
    private func makeFilterScript() throws -> URL {
        let script = dir.deletingLastPathComponent().appendingPathComponent("filter.sh")
        try "#!/bin/sh\necho \"$*\" >> '\(marker.path)'\ncat\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    func testFilesWithAFilterAreRefusedAndTheFilterNeverRuns() throws {
        let script = try makeFilterScript()
        try write("*.bin filter=evil\n*.raw filter=undefined\n", ".gitattributes")
        try write("one\n", "a.bin")
        try write("one\n", "-dash.bin")
        try write("one\n", "plain.txt")
        try write("one\n", "b.raw")
        try shell("git add -A && \(commit) init")
        try shell("git config filter.evil.clean '\(script.path)' && git config filter.evil.smudge '\(script.path)' && git config filter.evil.required true")
        XCTAssertEqual(try shell("git hash-object a.bin"), 0)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: marker.path), "plain git no longer runs the filter, so this test proves nothing")
        try FileManager.default.removeItem(at: marker)

        for name in ["a.bin", "-dash.bin", "plain.txt", "b.raw"] { try write("two\n", name) }
        try write("new\n", "new.bin")
        let repo = try repo()
        XCTAssertEqual(try XCTUnwrap(repo.filteredPaths(["a.bin", "-dash.bin", "new.bin", "plain.txt", "b.raw"])), ["a.bin", "-dash.bin", "new.bin"])

        let result = repo.stage(changes(repo))
        XCTAssertEqual(Set(result.refused.map(\.path)), ["a.bin", "-dash.bin", "new.bin"])
        XCTAssertTrue(result.refused.allSatisfy { $0.reason == .filtered })
        // A filter attribute naming no configured driver changes nothing, so that file is staged.
        XCTAssertEqual(Set(result.done), ["plain.txt", "b.raw"])
        XCTAssertEqual(Set(staged(repo).keys), ["plain.txt", "b.raw"])

        let discard = repo.discard(changes(repo).filter { !$0.staged && $0.status != .untracked }, trash: trash)
        XCTAssertEqual(Set(discard.refused.map(\.path)), ["a.bin", "-dash.bin"])
        XCTAssertEqual(read("a.bin"), "two\n")
        XCTAssertEqual(read("-dash.bin"), "two\n")

        // Deleting a filtered file stores no content, so staging the deletion is fine.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("a.bin"))
        let deletion = try XCTUnwrap(changes(repo).first { $0.path == "a.bin" })
        XCTAssertEqual(repo.stage([deletion]).done, ["a.bin"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "a filter ran")
    }

    func testAFilterFromTheGlobalConfigIsRefusedToo() throws {
        let script = try makeFilterScript()
        try write("*.psd filter=lfs\n", ".gitattributes")
        try write("one\n", "art.psd")
        try shell("git add -A && \(commit) init")
        let home = try XCTUnwrap(GitRepository.userEnvironment["HOME"])
        try "[filter \"lfs\"]\n\tclean = \(script.path)\n\tsmudge = \(script.path)\n\trequired = true\n"
            .write(toFile: home + "/.gitconfig", atomically: true, encoding: .utf8)
        try write("two\n", "art.psd")
        let repo = try repo()
        let art = try XCTUnwrap(changes(repo).first)
        XCTAssertEqual(repo.stage([art]).refused.map(\.reason), [.filtered])
        XCTAssertEqual(repo.discard([art], trash: trash).refused.map(\.reason), [.filtered])
        XCTAssertEqual(read("art.psd"), "two\n")
        XCTAssertTrue(trashed.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "the global filter ran")
    }

    // MARK: - The window

    private func spin(_ seconds: TimeInterval = 15, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    func testStagingFromTheListMovesTheFileAndDiscardingReloadsOnlyCleanDocuments() throws {
        let d = AppRuntime.defaults
        d.set(true, forKey: Settings.Key.gitChangesAndHistory)
        defer {
            d.removeObject(forKey: Settings.Key.gitChangesAndHistory)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        }
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        for name in ["a.txt", "clean.txt", "edited.txt"] { try write("committed\n", name) }
        try shell("git add -A && \(commit) init")
        for name in ["a.txt", "clean.txt", "edited.txt"] { try write("changed on disk\n", name) }
        _ = NSApplication.shared
        let controller = MainWindowController()
        defer {
            for group in controller.groups { for tab in group.tabs { tab.close() } }
            controller.window?.delegate = nil
            controller.window?.close()
        }
        controller.setFolder(URL(fileURLWithPath: dir.path, isDirectory: true))
        let clean = try XCTUnwrap(controller.open(url: dir.appendingPathComponent("clean.txt")))
        let edited = try XCTUnwrap(controller.open(url: dir.appendingPathComponent("edited.txt")))
        controller.rootView.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(controller.activeEditor)
        editor.textView.performEdits([TextEdit(NSRange(location: 0, length: 0), "unsaved ")], actionName: "Type")
        XCTAssertTrue(edited.isDirty)

        controller.sidebar.showChanges(true)
        let list = try XCTUnwrap(controller.sidebar.subviews.compactMap { $0 as? ChangesView }.first)
        spin { list.files.count == 3 }
        let a = try XCTUnwrap(list.files.first { $0.path == "a.txt" })
        XCTAssertFalse(a.staged)

        controller.sidebar(controller.sidebar, changes: [a], action: .stage)
        spin { list.files.contains { $0.path == "a.txt" && $0.staged } }
        XCTAssertEqual(list.files.filter(\.staged).map(\.path), ["a.txt"])
        XCTAssertFalse(list.files.contains { $0.path == "a.txt" && !$0.staged })

        let repo = try repo()
        let result = repo.discard(list.files.filter { !$0.staged }, trash: trash)
        XCTAssertEqual(Set(result.done), ["clean.txt", "edited.txt"])
        controller.checkExternalChanges()
        XCTAssertEqual(clean.string as String, "committed\n", "a clean document didn't reload")
        XCTAssertEqual(edited.string as String, "unsaved changed on disk\n", "unsaved edits were thrown away")
        XCTAssertTrue(edited.isDirty)
    }

    // MARK: - Patch

    func testPatchShowsStagedUnstagedAndNewFiles() throws {
        try write("one\ntwo\n", "a.txt")
        try shell("git add -A && \(commit) init")
        try write("one\nTWO\n", "a.txt")
        try shell("git add a.txt")
        try write("one\nTWO\nthree\n", "a.txt")
        try write("hello\n", "-new.txt")
        let repo = try repo()
        let files = changes(repo)
        func patch(_ f: [GitRepository.ChangedFile]) -> String {
            var text = ""
            let done = expectation(description: "patch")
            repo.patch(for: f) { text = $0; done.fulfill() }
            wait(for: [done], timeout: 30)
            return text
        }
        let staged = patch(files.filter(\.staged))
        XCTAssertTrue(staged.contains("-two\n+TWO\n"), staged)
        XCTAssertFalse(staged.contains("+three"))
        let unstaged = patch(files.filter { !$0.staged && $0.path == "a.txt" })
        XCTAssertTrue(unstaged.contains("+three\n"), unstaged)
        XCTAssertFalse(unstaged.contains("-two"))
        let new = patch(files.filter { $0.path == "-new.txt" })
        XCTAssertTrue(new.contains("+++ b/-new.txt") && new.contains("+hello\n"), new)
    }

    // MARK: - Filtering, sorting and Git performance

    func testChangesViewFiltersAndStagesOnlyShownFiles() throws {
        let v = ChangesView()
        v.frame = NSRect(x: 0, y: 0, width: 240, height: 500)
        v.filter = .all
        v.sort = .path
        let sample: [GitRepository.ChangedFile] = [
            .init(path: "src/staged.swift", status: .modified, added: 4, removed: 1, staged: true),
            .init(path: "src/added.swift", status: .added, added: 10, removed: 0, staged: true),
            .init(path: "src/edited.swift", status: .modified, added: 2, removed: 3, staged: false),
            .init(path: "docs/Café.md", status: .untracked, added: 8, removed: 0, staged: false),
            .init(path: "old/gone.txt", status: .deleted, added: 0, removed: 5, staged: false),
        ]
        v.setFiles(sample)
        v.layoutSubtreeIfNeeded()
        XCTAssertEqual(v.files.count, 5)
        XCTAssertFalse(v.isFiltered)

        v.filter = .tracked
        XCTAssertTrue(v.isFiltered)
        XCTAssertEqual(v.files.map(\.path), ["src/added.swift", "src/staged.swift", "old/gone.txt", "src/edited.swift"])
        XCTAssertEqual(v.filteredPathCount, 4)

        // Stage Shown in the unstaged section must stage only the shown tracked files, never the hidden untracked file.
        var stagedTargets: [GitRepository.ChangedFile] = []
        v.onListAction = { files, action in
            if action == .stage { stagedTargets = files }
        }
        let unstagedHeaderRow = try XCTUnwrap((0..<v.list.numberOfRows).first { row in
            (v.list.view(atColumn: 0, row: row, makeIfNecessary: true)?.accessibilityLabel() ?? "").hasPrefix("Changes,")
        })
        let headerMenu = try XCTUnwrap(v.list.menuProvider?(unstagedHeaderRow))
        XCTAssertEqual(headerMenu.items.first?.title, "Stage Shown")
        _ = headerMenu.items.first?.target?.perform(headerMenu.items.first?.action)
        XCTAssertEqual(stagedTargets.map(\.path), ["old/gone.txt", "src/edited.swift"])

        v.filter = .untracked
        XCTAssertEqual(v.files.map(\.path), ["docs/Café.md"])

        v.filter = .staged
        XCTAssertEqual(v.files.map(\.path), ["src/added.swift", "src/staged.swift"])

        v.filter = .unstaged
        XCTAssertEqual(v.files.map(\.path), ["docs/Café.md", "old/gone.txt", "src/edited.swift"])

        v.filter = .modified
        XCTAssertEqual(v.files.map(\.path), ["src/staged.swift", "src/edited.swift"])

        v.filter = .deleted
        XCTAssertEqual(v.files.map(\.path), ["old/gone.txt"])

        // Multi-term ASCII and Unicode diacritic-insensitive text filtering.
        v.filter = .all
        v.query = "src swift"
        XCTAssertEqual(v.files.map(\.path), ["src/added.swift", "src/staged.swift", "src/edited.swift"])

        v.query = "cafe"
        XCTAssertEqual(v.files.map(\.path), ["docs/Café.md"])

        v.query = "nonexistent"
        XCTAssertTrue(v.files.isEmpty)
        v.query = ""
        XCTAssertEqual(v.files.count, 5)

        // Keyboard navigation between the filter field and the Changes list.
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 500),
                           styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = v
        defer { win.close() }
        v.focus()
        XCTAssertTrue(win.firstResponder === v.list)
        let slash = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: win.windowNumber, context: nil,
                                                   characters: "/", charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44))
        v.list.keyDown(with: slash)
        XCTAssertNotNil(v.filterField.field.currentEditor(), "pressing / in the Changes list should focus the filter field")

        v.query = "edited"
        let editor = try XCTUnwrap(v.filterField.field.currentEditor() as? NSTextView)
        XCTAssertTrue(v.control(v.filterField.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(v.query, "", "first Escape clears the filter query")
        XCTAssertTrue(v.control(v.filterField.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertTrue(win.firstResponder === v.list, "second Escape returns focus to the Changes list")

        v.focusFilter()
        v.list.deselectAll(nil)
        let editorAgain = try XCTUnwrap(v.filterField.field.currentEditor() as? NSTextView)
        XCTAssertTrue(v.control(v.filterField.field, textView: editorAgain, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(win.firstResponder === v.list)
        XCTAssertFalse(v.list.selectedRowIndexes.isEmpty)
    }

    func testChangeSortKeepsNaturalTiesAcrossFiltersAndNewSnapshots() {
        let view = ChangesView()
        view.filter = .all
        view.sort = .changes
        let sample: [GitRepository.ChangedFile] = [
            .init(path: "File10", status: .modified, added: 2, removed: 0),
            .init(path: "File2", status: .modified, added: 1, removed: 1),
            .init(path: "File5", status: .modified, added: 1, removed: 1, staged: true),
        ]
        view.setFiles(sample)
        XCTAssertEqual(view.files.map(\.path), ["File5", "File2", "File10"])
        view.filter = .unstaged
        view.sort = .status
        XCTAssertEqual(view.files.map(\.path), ["File2", "File10"])
        view.setFiles([sample[1], sample[0], sample[2]])
        XCTAssertEqual(view.files.map(\.path), ["File2", "File10"])
        view.sort = .changes
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let path = root.appendingPathComponent("File10").standardizedFileURL.resolvingSymlinksInPath().path
        view.updateLiveCounts([path: (4, 1)], root: root)
        XCTAssertEqual(view.files.map(\.path), ["File10", "File2"])
    }

    func testChangesViewSortsByPathNameStatusAndLinesChanged() throws {
        let d = AppRuntime.defaults
        let oldFilter = d.object(forKey: Settings.Key.gitChangesFilter)
        let oldSort = d.object(forKey: Settings.Key.gitChangesSort)
        defer {
            d.set(oldFilter, forKey: Settings.Key.gitChangesFilter)
            d.set(oldSort, forKey: Settings.Key.gitChangesSort)
        }

        let v = ChangesView()
        v.filter = .all
        v.sort = .path
        let sample: [GitRepository.ChangedFile] = [
            .init(path: "z_dir/alpha.swift", status: .modified, added: 2, removed: 1),
            .init(path: "a_dir/zeta.swift", status: .untracked, added: 50, removed: 0),
            .init(path: "m_dir/alpha.swift", status: .deleted, added: 0, removed: 10),
            .init(path: "b_dir/asset.png", status: .modified, added: nil, removed: nil),
        ]
        v.setFiles(sample)
        XCTAssertEqual(v.files.map(\.path), ["a_dir/zeta.swift", "b_dir/asset.png", "m_dir/alpha.swift", "z_dir/alpha.swift"])

        // Sort by Name orders by basename first and tie-breaks identical basenames by path.
        let sortMenu = v.makeSortMenu()
        let byName = try XCTUnwrap(sortMenu.items.first { $0.title == "Sort by Name" })
        _ = byName.target?.perform(byName.action, with: byName)
        XCTAssertEqual(Settings.shared.gitChangesSort, .name)
        XCTAssertEqual(v.files.map(\.path), ["m_dir/alpha.swift", "z_dir/alpha.swift", "b_dir/asset.png", "a_dir/zeta.swift"])

        v.sort = .status
        XCTAssertEqual(v.files.map(\.path), ["b_dir/asset.png", "z_dir/alpha.swift", "m_dir/alpha.swift", "a_dir/zeta.swift"])

        v.sort = .changes
        XCTAssertEqual(v.files.map(\.path), ["a_dir/zeta.swift", "m_dir/alpha.swift", "z_dir/alpha.swift", "b_dir/asset.png"])

        // Performance gate: filtering + sorting 5,000 changed files stays fast on the main thread.
        let large = (0..<5_000).map { i in
            GitRepository.ChangedFile(path: "module-\(i % 25)/sub-\(i % 7)/File\(5_000 - i).swift",
                                      status: i % 3 == 0 ? .untracked : .modified,
                                      added: i % 50, removed: i % 13, staged: i % 5 == 0)
        }
        let t0 = CACurrentMediaTime()
        v.setFiles(large)
        for mode in ChangeSort.allCases { v.sort = mode }
        v.filter = .tracked
        v.query = "module-3 file"
        let elapsedMs = (CACurrentMediaTime() - t0) * 1000
        XCTAssertLessThan(elapsedMs, 250, "filtering and sorting 5,000 changed files took \(elapsedMs) ms")
        XCTAssertFalse(v.files.isEmpty)
    }

    func testTrackedFilterSkipsUntrackedFilesInGitAndRefreshesFilesTabWhenSwitchedBack() throws {
        let d = AppRuntime.defaults
        let oldHistory = d.object(forKey: Settings.Key.gitChangesAndHistory)
        let oldFilter = d.object(forKey: Settings.Key.gitChangesFilter)
        defer {
            d.set(oldHistory, forKey: Settings.Key.gitChangesAndHistory)
            d.set(oldFilter, forKey: Settings.Key.gitChangesFilter)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        }
        d.set(true, forKey: Settings.Key.gitChangesAndHistory)
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)

        try write("ignore.log\n*.ignored\n", ".gitignore")
        try write("one\ntwo\n", "tracked.txt")
        try shell("git add -A && \(commit) init")
        try write("one\nTWO\nthree\n", "tracked.txt")
        try write("ignored\n", "ignore.log")
        let chunk = String(repeating: "untracked content line with realistic width\n", count: 200)
        for i in 0..<250 { try write(chunk, "untracked/dir-\(i % 10)/u\(i).txt") }

        let repo = try repo()
        var trackedOnly: [GitRepository.ChangedFile] = []
        let exp = expectation(description: "tracked changeList")
        repo.changeList(filter: .tracked) { trackedOnly = $0; exp.fulfill() }
        wait(for: [exp], timeout: 30)
        XCTAssertEqual(trackedOnly.map(\.path), ["tracked.txt"])
        XCTAssertEqual(trackedOnly.first?.added, 2)
        XCTAssertEqual(trackedOnly.first?.removed, 1)

        var untrackedOnly: [GitRepository.ChangedFile] = []
        let expU = expectation(description: "untracked changeList")
        repo.changeList(filter: .untracked) { untrackedOnly = $0; expU.fulfill() }
        wait(for: [expU], timeout: 30)
        XCTAssertEqual(untrackedOnly.count, 250)
        XCTAssertEqual(untrackedOnly.first?.added, 200)

        var warmAll: [GitRepository.ChangedFile] = []
        let expWarm = expectation(description: "warm all changeList")
        repo.changeList(filter: .all) { warmAll = $0; expWarm.fulfill() }
        wait(for: [expWarm], timeout: 30)
        XCTAssertEqual(warmAll.count, 251)

        // Modifying an untracked file invalidates its cached DiskStamp line count immediately.
        try write("a\nb\nc\nd\n", "untracked/dir-0/u0.txt")
        var updatedUntracked: [GitRepository.ChangedFile] = []
        let expU2 = expectation(description: "updated untracked changeList")
        repo.changeList(filter: .untracked) { updatedUntracked = $0; expU2.fulfill() }
        wait(for: [expU2], timeout: 30)
        XCTAssertEqual(updatedUntracked.first { $0.path == "untracked/dir-0/u0.txt" }?.added, 4)

        // Window integration: Tracked filter in Changes skips untracked/ignored work while active,
        // and switching back to Files refreshes the file tree's untracked & ignored status.
        _ = NSApplication.shared
        let controller = MainWindowController()
        defer {
            for group in controller.groups { for tab in group.tabs { tab.close() } }
            controller.window?.delegate = nil
            controller.window?.close()
        }
        d.set(ChangeFilter.tracked.rawValue, forKey: Settings.Key.gitChangesFilter)
        controller.setFolder(URL(fileURLWithPath: dir.path, isDirectory: true))
        controller.sidebar.showChanges(true)
        let list = try XCTUnwrap(controller.sidebar.subviews.compactMap { $0 as? ChangesView }.first)
        spin { list.files.map(\.path) == ["tracked.txt"] }
        XCTAssertEqual(list.filter, .tracked)

        // Broadening the filter to All Changes fetches the untracked files automatically.
        list.filter = .all
        spin { list.files.count == 251 }

        // Narrowing back to Tracked keeps the repository-wide status bar count intact while
        // loading only tracked entries into Changes, and switching to Files refreshes ignored paths.
        list.filter = .tracked
        XCTAssertEqual(list.files.map(\.path), ["tracked.txt"])
        try write("ignored later\n", "later.ignored")
        controller.refreshGitStatus()
        spin { list.allFiles.map(\.path) == ["tracked.txt"] }
        XCTAssertEqual(controller.changedFileCount, 251)
        XCTAssertEqual(controller.statusBar.values[.changes], "251 changed")

        controller.sidebar.showChanges(false)
        controller.sidebar.refreshTree()
        controller.sidebar.layoutSubtreeIfNeeded()
        spin {
            let outline = controller.sidebar.outline
            guard let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? FileNode)?.name == "later.ignored" }),
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { return false }
            return cell.accessibilityLabel()?.contains("Ignored") == true
        }
    }

    func testInFlightFilteredRefreshDoesNotClobberBroaderActiveFilter() throws {
        let d = AppRuntime.defaults
        let oldHistory = d.object(forKey: Settings.Key.gitChangesAndHistory)
        let oldFilter = d.object(forKey: Settings.Key.gitChangesFilter)
        defer {
            d.set(oldHistory, forKey: Settings.Key.gitChangesAndHistory)
            d.set(oldFilter, forKey: Settings.Key.gitChangesFilter)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        }
        d.set(true, forKey: Settings.Key.gitChangesAndHistory)
        d.set(ChangeFilter.all.rawValue, forKey: Settings.Key.gitChangesFilter)
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)

        try write("base\n", "tracked.txt")
        try shell("git add tracked.txt && \(commit) init")
        try write("base\nchanged\n", "tracked.txt")
        try write("new\n", "untracked.txt")

        _ = NSApplication.shared
        let c = MainWindowController()
        defer {
            c.teardown()
            c.window?.delegate = nil
            c.window?.close()
        }
        c.setFolder(URL(fileURLWithPath: dir.path, isDirectory: true))
        c.sidebar.showChanges(true)
        let view = try XCTUnwrap(c.sidebar.subviews.compactMap { $0 as? ChangesView }.first)
        spin { view.allFiles.count == 2 }
        XCTAssertEqual(Set(view.files.map(\.path)), ["tracked.txt", "untracked.txt"])

        // Select Tracked, create a second untracked file, start a refresh, then switch back to All
        // Changes in the same turn before the async Tracked request can finish.
        view.filter = .tracked
        try write("new 2\n", "untracked2.txt")
        c.refreshGitStatus()
        view.filter = .all

        let deadline = Date().addingTimeInterval(10)
        while Set(view.files.map(\.path)) != ["tracked.txt", "untracked.txt", "untracked2.txt"] && Date() < deadline {
            XCTAssertTrue(view.files.contains { $0.path == "untracked.txt" },
                          "All Changes transiently or permanently lost untracked.txt after the in-flight Tracked request completed")
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(view.filter, .all)
        XCTAssertEqual(Set(view.files.map(\.path)), ["tracked.txt", "untracked.txt", "untracked2.txt"])
    }

    func testStatusBarCountStaysIndependentOfChangesFilter() throws {
        let d = AppRuntime.defaults
        let oldHistory = d.object(forKey: Settings.Key.gitChangesAndHistory)
        let oldStatusBar = d.object(forKey: Settings.Key.gitStatusBarChanges)
        let oldFilter = d.object(forKey: Settings.Key.gitChangesFilter)
        defer {
            d.set(oldHistory, forKey: Settings.Key.gitChangesAndHistory)
            d.set(oldStatusBar, forKey: Settings.Key.gitStatusBarChanges)
            d.set(oldFilter, forKey: Settings.Key.gitChangesFilter)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        }
        d.set(true, forKey: Settings.Key.gitChangesAndHistory)
        d.set(true, forKey: Settings.Key.gitStatusBarChanges)
        d.set(ChangeFilter.all.rawValue, forKey: Settings.Key.gitChangesFilter)
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)

        try write("base\n", "tracked.txt")
        try shell("git add tracked.txt && \(commit) init")
        try write("base\nchanged\n", "tracked.txt")
        try write("new\n", "untracked.txt")

        _ = NSApplication.shared
        let c = MainWindowController()
        defer {
            c.teardown()
            c.window?.delegate = nil
            c.window?.close()
        }
        c.setFolder(URL(fileURLWithPath: dir.path, isDirectory: true))
        c.sidebar.showChanges(true)
        let view = try XCTUnwrap(c.sidebar.subviews.compactMap { $0 as? ChangesView }.first)
        spin { view.allFiles.count == 2 && c.changedFileCount == 2 }
        XCTAssertEqual(c.statusBar.values[.changes], "2 changed")

        view.filter = .tracked
        c.refreshGitStatus()
        spin { view.allFiles.count == 1 }
        XCTAssertEqual(c.changedFileCount, 2, "repository-wide changed count dropped untracked files under Tracked filter")
        XCTAssertEqual(c.statusBar.values[.changes], "2 changed")

        view.filter = .staged
        c.refreshGitStatus()
        spin { view.allFiles.isEmpty }
        XCTAssertEqual(c.changedFileCount, 2, "repository-wide changed count dropped files under Staged filter")
        XCTAssertEqual(c.statusBar.values[.changes], "2 changed")
    }

    func testFilteredViewPreservesStagingMetadataForLiveLineCounts() throws {
        let d = AppRuntime.defaults
        let oldHistory = d.object(forKey: Settings.Key.gitChangesAndHistory)
        let oldGutter = d.object(forKey: Settings.Key.gitGutter)
        let oldFilter = d.object(forKey: Settings.Key.gitChangesFilter)
        defer {
            d.set(oldHistory, forKey: Settings.Key.gitChangesAndHistory)
            d.set(oldGutter, forKey: Settings.Key.gitGutter)
            d.set(oldFilter, forKey: Settings.Key.gitChangesFilter)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        }
        d.set(true, forKey: Settings.Key.gitChangesAndHistory)
        d.set(true, forKey: Settings.Key.gitGutter)
        d.set(ChangeFilter.all.rawValue, forKey: Settings.Key.gitChangesFilter)
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)

        try write("base\n", "tracked.txt")
        try write("recreated-old\n", "recreated.txt")
        try write("plain\n", "plain.txt")
        try shell("git add tracked.txt recreated.txt plain.txt && \(commit) init")
        // Partially staged modified file (MM): +1 staged, +1 on disk.
        try write("base\nstaged\n", "tracked.txt")
        try shell("git add tracked.txt && git rm -q recreated.txt")
        try write("base\nstaged\ndisk\n", "tracked.txt")
        // Staged deletion recreated in worktree (D?): in HEAD, staged .deleted, unstaged .untracked (1 line).
        try write("fresh\n", "recreated.txt")
        // Purely unstaged modified file ( M): +1 on disk.
        try write("plain\ndisk\n", "plain.txt")

        _ = NSApplication.shared
        let c = MainWindowController()
        defer {
            c.teardown()
            c.window?.delegate = nil
            c.window?.close()
        }
        c.setFolder(URL(fileURLWithPath: dir.path, isDirectory: true))
        c.sidebar.showChanges(true)
        let view = try XCTUnwrap(c.sidebar.subviews.compactMap { $0 as? ChangesView }.first)
        spin { view.allFiles.count == 5 }

        // Open all three HEAD-backed files and add unsaved lines in the editor.
        let trackedDoc = try XCTUnwrap(c.open(url: dir.appendingPathComponent("tracked.txt")))
        spin { trackedDoc.hasGitBaseline }
        try XCTUnwrap(c.activeEditor?.textView).insertText("unsaved\n", replacementRange: NSRange(location: trackedDoc.length, length: 0))
        spin { trackedDoc.isDirty && trackedDoc.isGitDiffCurrent }
        XCTAssertEqual(trackedDoc.gitDiff.hunks.reduce(0) { $0 + $1.newCount }, 3)

        let recreatedDoc = try XCTUnwrap(c.open(url: dir.appendingPathComponent("recreated.txt")))
        spin { recreatedDoc.hasGitBaseline }
        try XCTUnwrap(c.activeEditor?.textView).insertText("unsaved\n", replacementRange: NSRange(location: recreatedDoc.length, length: 0))
        spin { recreatedDoc.isDirty && recreatedDoc.isGitDiffCurrent }

        let plainDoc = try XCTUnwrap(c.open(url: dir.appendingPathComponent("plain.txt")))
        spin { plainDoc.hasGitBaseline }
        try XCTUnwrap(c.activeEditor?.textView).insertText("unsaved\n", replacementRange: NSRange(location: plainDoc.length, length: 0))
        spin { plainDoc.isDirty && plainDoc.isGitDiffCurrent }
        XCTAssertEqual(plainDoc.gitDiff.hunks.reduce(0) { $0 + $1.newCount }, 2)

        // Under Unstaged filter, staged rows are omitted, yet partially staged files must keep their
        // index/disk counts while purely unstaged plain.txt receives its live +2 count.
        view.filter = .unstaged
        c.refreshGitStatus()
        spin { view.allFiles.count == 3 && view.files.first(where: { $0.path == "plain.txt" })?.added == 2 }
        XCTAssertEqual(view.files.first { $0.path == "tracked.txt" }?.added, 1,
                       "partially staged MM file substituted HEAD-relative live counts when staged row was filtered out")
        XCTAssertEqual(view.files.first { $0.path == "recreated.txt" }?.added, 1)
        XCTAssertEqual(view.files.first { $0.path == "recreated.txt" }?.removed, 0,
                       "staged deletion recreated in worktree substituted HEAD-relative removed count")
        XCTAssertEqual(view.files.first { $0.path == "plain.txt" }?.added, 2)

        // Under Untracked filter, recreated.txt's staged deletion row is omitted while its untracked
        // row remains; it must still preserve its untracked (+1, -0) count rather than diffing HEAD.
        view.filter = .untracked
        c.refreshGitStatus()
        spin { view.allFiles.count == 1 }
        XCTAssertEqual(view.files.first?.path, "recreated.txt")
        XCTAssertEqual(view.files.first?.added, 1)
        XCTAssertEqual(view.files.first?.removed, 0)
    }
}
