import XCTest
@testable import Tovri

final class FileSearchTests: XCTestCase {
    private func shell(_ command: String, in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    }

    private func search(_ root: URL) throws -> FileSearcher.Result {
        let options = FileSearcher.Options(query: "needle", regex: false, caseSensitive: false,
                                          wholeWord: false, root: root, include: [], exclude: [])
        return try XCTUnwrap(FileSearcher().run(options))
    }

    func testSearchSkipsFilesGitIgnores() throws {
        try XCTSkipIf(GitRepository.executable == nil, "git is not installed")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TovriSearch-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try shell("""
        git init -q .
        printf 'ignored.txt\\nlogs/\\n' > .gitignore
        mkdir -p logs src && echo needle > logs/run.log && echo needle > ignored.txt
        echo needle > src/tracked.txt && git add src && echo needle > src/new.txt
        """, in: root)
        let all = try search(root)
        XCTAssertEqual(all.files, 2)
        XCTAssertTrue(all.text.contains("src/tracked.txt:"))
        XCTAssertTrue(all.text.contains("src/new.txt:"))
        XCTAssertFalse(all.text.contains("ignored.txt:"))
        XCTAssertFalse(all.text.contains("run.log:"))
        let sub = try search(root.appendingPathComponent("src"))
        XCTAssertEqual(sub.files, 2)
        XCTAssertEqual(sub.scanned, 2)
    }

    func testWithGitOffSearchRunsNoGitAndListsEveryFile() throws {
        try XCTSkipIf(GitRepository.executable == nil, "git is not installed")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TovriSearch-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try shell("""
        git init -q .
        printf 'ignored.txt\\n' > .gitignore
        echo needle > ignored.txt && echo needle > tracked.txt && git add tracked.txt
        """, in: root)
        AppRuntime.defaults.set(false, forKey: Settings.Key.gitEnabled)
        defer { AppRuntime.defaults.removeObject(forKey: Settings.Key.gitEnabled) }
        let result = try search(root)
        XCTAssertEqual(result.files, 2)
        XCTAssertTrue(result.text.contains("ignored.txt:"), "Git's ignore list was used with Git turned off")
    }

    /// The walk as FileManager's enumerator does it, which `ProjectIndex.enumerate` used before
    /// it read directories itself.
    private func enumerateWithFileManager(root: URL, excludes: Set<String>, limit: Int) -> [String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let real = root.realPathURL
        guard let en = FileManager.default.enumerator(at: URL(fileURLWithPath: real.path, isDirectory: true), includingPropertiesForKeys: keys,
                                                      options: [], errorHandler: { _, _ in true }) else { return [] }
        let list = ExcludeList(excludes)
        let prefix = real.standardizedFileURL.path + "/"
        var out: [String] = []
        for case let url as URL in en {
            let name = url.lastPathComponent
            let v = try? url.resourceValues(forKeys: Set(keys))
            let isDir = v?.isDirectory == true
            let path = url.standardizedFileURL.path
            let rel = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            if list.names.contains(name) || name == ".DS_Store" || (isDir && list.excludes(relativePath: rel)) {
                if isDir { en.skipDescendants() }
                continue
            }
            if isDir { continue }
            if v?.isSymbolicLink == true {
                var info = stat()
                guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            } else if v?.isRegularFile != true {
                continue
            }
            if list.excludes(relativePath: rel) { continue }
            out.append(rel)
            if out.count >= limit { break }
        }
        return out
    }

    func testTheProjectWalkFindsWhatFileManagersEnumerationFinds() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TovriWalk-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // é is written precomposed in one name and as e plus a combining accent in another.
        try shell("""
        mkdir -p src/deep/er/still/deeper lib/node_modules/pkg node_modules/pkg .hidden/inner vendor/bundle/x app/vendor/bundle "with space/sub" build src/build empty outside
        for f in a.swift src/b.swift src/deep/c.swift src/deep/er/still/deeper/d.txt lib/e.js lib/node_modules/pkg/skip.js node_modules/pkg/skip.js \
                 .hidden/f .hidden/inner/g .dotfile vendor/bundle/x/skip.rb vendor/keep.rb app/vendor/bundle/skip.rb "with space/sub/h i.txt" \
                 build/skip.o src/build/keep.o .DS_Store src/.DS_Store outside/target.txt; do echo x > "$f"; done
        ln -s outside/target.txt link-to-file && ln -s outside link-to-folder && ln -s . loop && ln -s missing broken-link && ln -s ../a.swift src/up.swift
        mkfifo src/pipe
        """, in: root)
        let unicodeNames = ["caf\u{E9}.txt", "cafe\u{301} two.txt", "日本.md", "emoji 😀.txt"]
        for name in unicodeNames { try Data("x".utf8).write(to: root.appendingPathComponent(name)) }
        try FileManager.default.createSymbolicLink(at: root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-link"),
                                                   withDestinationURL: root)
        let link = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-link")
        defer { try? FileManager.default.removeItem(at: link) }

        let everything = ProjectIndex.enumerate(root: root, excludes: [], limit: 1000)
        XCTAssertEqual(Set(everything).count, everything.count)
        for expected in ["a.swift", "src/deep/er/still/deeper/d.txt", ".hidden/inner/g", ".dotfile", "with space/sub/h i.txt",
                         "link-to-file", "src/up.swift", "outside/target.txt"] + unicodeNames {
            XCTAssertTrue(everything.contains(expected), expected)
        }
        for unexpected in [".DS_Store", "src/.DS_Store", "src/pipe", "broken-link", "link-to-folder/target.txt", "loop/a.swift", "link-to-folder", "empty"] {
            XCTAssertFalse(everything.contains(unexpected), unexpected)
        }

        let excludeSets: [Set<String>] = [
            [], ["node_modules"], ["node_modules", ".hidden", "vendor/bundle", "/build"], ["src", "with space"], ["deep/er"], ["/src/deep"],
            [".git", "node_modules", ".build", "build", "dist", "vendor/bundle", ".DS_Store"],
        ]
        for excludes in excludeSets {
            for start in [root, link, root.appendingPathComponent("src")] {
                // FileManager lists a directory in the same order, so the two walks agree file for file.
                // Compared byte for byte: both report names in the form the disk stores them.
                XCTAssertEqual(ProjectIndex.enumerate(root: start, excludes: excludes, limit: 1000).map { Array($0.utf8) },
                               enumerateWithFileManager(root: start, excludes: excludes, limit: 1000).map { Array($0.utf8) },
                               "\(excludes.sorted()) in \(start.lastPathComponent)")
            }
        }
        for limit in [1, 2, 5, 11] {
            XCTAssertEqual(ProjectIndex.enumerate(root: root, excludes: ["node_modules"], limit: limit),
                           enumerateWithFileManager(root: root, excludes: ["node_modules"], limit: limit))
        }
        XCTAssertEqual(ProjectIndex.enumerate(root: root.appendingPathComponent("missing"), excludes: [], limit: 10), [])
        XCTAssertEqual(ProjectIndex.enumerate(root: root.appendingPathComponent("a.swift"), excludes: [], limit: 10), [])
    }

    func testSearchingAnEmptyFolderReturnsNoResults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TovriSearch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let options = FileSearcher.Options(query: "test", regex: false, caseSensitive: false,
                                          wholeWord: false, root: root, include: [], exclude: [])
        let result = try XCTUnwrap(FileSearcher().run(options))
        XCTAssertEqual(result.matches, 0)
        XCTAssertEqual(result.scanned, 0)
        XCTAssertEqual(result.files, 0)
        XCTAssertEqual(result.text, "")
    }
}
