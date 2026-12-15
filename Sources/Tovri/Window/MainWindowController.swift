import AppKit
import QuartzCore

enum LayoutMode: String {
    case single, columns2, columns3, rows2

    var groupCount: Int {
        switch self {
        case .single: return 1
        case .columns2, .rows2: return 2
        case .columns3: return 3
        }
    }
    var vertical: Bool { self == .rows2 }
}

final class TovriWindow: NSWindow {
    func positionTrafficLights() {
        guard !styleMask.contains(.fullScreen),
              let close = standardWindowButton(.closeButton),
              let mini = standardWindowButton(.miniaturizeButton),
              let zoom = standardWindowButton(.zoomButton),
              let container = close.superview?.superview else { return }
        let h = TabBarView.height
        var f = container.frame
        if f.height != h || f.minY != frame.height - h {
            f.size.height = h
            f.origin.y = frame.height - h
            container.frame = f
        }
        let y = round((h - close.frame.height) / 2)
        var x: CGFloat = 16
        for b in [close, mini, zoom] {
            let o = NSPoint(x: x, y: y)
            if b.frame.origin != o { b.setFrameOrigin(o) }
            x += 20
        }
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        positionTrafficLights()
    }
}

final class RootView: NSView {
    weak var controller: MainWindowController?
    /// Behind-window blur plus a tint, shown for translucent themes. Kept below all content.
    private let blur = NSVisualEffectView()
    private let tint = FlippedView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        blur.material = .underWindowBackground
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        tint.autoresizingMask = [.width, .height]
        addSubview(blur)
        addSubview(tint)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    // Drops that no subview handles (empty editor, tab bar, status bar) open the files.
    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedFiles(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedFiles(sender)
        guard let controller, !urls.isEmpty else { return false }
        for url in urls { controller.open(url: url) }
        return true
    }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        blur.frame = bounds
        tint.frame = bounds
        controller?.layoutContent()
    }

    func applyTheme(_ theme: Theme) {
        blur.isHidden = !theme.translucent
        tint.isHidden = !theme.translucent
        tint.background = theme.windowTint
        blur.appearance = theme.appearance
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = ThemeManager.shared.active
        guard !theme.translucent else { return }
        theme.chromeBackground.setFill()
        dirtyRect.intersection(bounds).fill()
    }
}

final class DividerView: NSView {
    var vertical = true
    var onDrag: ((NSPoint) -> Void)?
    var onDoubleClick: (() -> Void)?
    var drawsLine = true
    /// Where the line sits within the view, which is wider than the line so it's easy to grab.
    var lineOffset: CGFloat?
    private var highlighted = false { didSet { if oldValue != highlighted { needsDisplay = true } } }
    private var dragging = false
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }

    private var ownTrackingArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = ownTrackingArea { removeTrackingArea(a) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        ownTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        // Only light up after a short hover, so passing over the edge doesn't flash it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, let w = self.window else { return }
            let p = self.convert(w.mouseLocationOutsideOfEventStream, from: nil)
            if self.bounds.contains(p) { self.highlighted = true }
        }
    }
    override func mouseExited(with event: NSEvent) { if !dragging { highlighted = false } }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?(); return }
        dragging = true
        highlighted = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let sv = superview else { return }
        onDrag?(sv.convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        dragging = false
        highlighted = bounds.contains(convert(event.locationInWindow, from: nil))
    }
    override func draw(_ dirtyRect: NSRect) {
        let theme = ThemeManager.shared.active
        let pos = lineOffset ?? floor(vertical ? bounds.midX : bounds.midY)
        if highlighted {
            theme.accent.withAlphaComponent(0.8).setFill()
            if vertical { NSRect(x: pos - 1, y: 0, width: 2, height: bounds.height).fill() }
            else { NSRect(x: 0, y: pos - 1, width: bounds.width, height: 2).fill() }
            return
        }
        guard drawsLine else { return }
        theme.chromeBorder.setFill()
        if vertical { NSRect(x: pos, y: 0, width: 1, height: bounds.height).fill() }
        else { NSRect(x: 0, y: pos, width: bounds.width, height: 1).fill() }
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, EditorViewDelegate, SidebarDelegate, StatusBarDelegate, NSMenuItemValidation {
    let rootView = RootView()
    // Plain document windows don't need an outline view or Git controls.
    private var installedSidebar: SidebarView?
    var sidebar: SidebarView {
        if let installedSidebar { return installedSidebar }
        let view = SidebarView()
        installedSidebar = view
        view.delegate = self
        view.isHidden = !isSidebarShown
        rootView.addSubview(view, positioned: .below, relativeTo: sidebarDivider)
        updateSidebarDirtyMarks()
        return view
    }
    private let sidebarDivider = DividerView()
    let statusBar = StatusBarView()
    private(set) var groups: [EditorGroup] = []
    private var groupDividers: [DividerView] = []
    private var groupRatios: [CGFloat] = [1]
    private(set) var activeGroupIndex = 0
    var quickLookItems: [URL] = []
    private(set) var layoutMode: LayoutMode = .single
    private(set) var folderURL: URL?
    private(set) var projectIndex: ProjectIndex?
    private var symbolIndex: ProjectSymbolIndex?
    private var watcher: FileWatcher?
    private(set) lazy var palette = PaletteController(controller: self)
    private lazy var findInFilesPanel = FindInFilesPanel(controller: self)
    private(set) lazy var replaceInFiles = ReplaceInFilesController(controller: self)
    private var closedTabs: [URL] = []
    private var sidebarVisible: Bool
    private var sidebarForcedOpen = false
    private var sidebarWidth: CGFloat
    /// The sidebar only appears automatically when a folder is open.
    private var isSidebarShown: Bool { folderURL != nil ? sidebarVisible : sidebarForcedOpen }
    private var searcher: FileSearcher?
    /// Weak, so a closed document isn't kept alive: reopening it after "Don't Save" must read
    /// the file from disk, not bring back the discarded edits.
    private struct HistoryPoint {
        weak var doc: Document?
        let url: URL?
        let location: Int
        init(_ doc: Document, _ location: Int) { self.doc = doc; url = doc.url; self.location = location }
    }
    private var history: [HistoryPoint] = []
    private var historyIndex = -1
    private var isClosing = false

    var activeGroup: EditorGroup { groups[min(activeGroupIndex, groups.count - 1)] }
    var activeTab: EditorTab? { activeGroup.activeTab }
    var activeEditor: EditorView? { activeGroup.activeEditor }
    var activeDocument: Document? { activeTab?.document }

    init() {
        let window = TovriWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 520, height: 320)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = rootView
        sidebarVisible = Settings.shared.sidebarVisible
        sidebarWidth = CGFloat(Settings.shared.sidebarWidth)
        super.init(window: window)
        window.delegate = self
        rootView.controller = self

        statusBar.delegate = self
        sidebarDivider.drawsLine = false
        sidebarDivider.toolTip = "Drag to resize the sidebar. Double-click to reset its width."
        sidebarDivider.onDrag = { [weak self] p in
            guard let self else { return }
            self.sidebarWidth = min(max(160, p.x), min(640, self.rootView.bounds.width - 300))
            Settings.shared.sidebarWidth = Double(self.sidebarWidth)
            self.rootView.needsLayout = true
        }
        sidebarDivider.onDoubleClick = { [weak self] in
            guard let self else { return }
            self.sidebarWidth = CGFloat(Settings.defaults[Settings.Key.sidebarWidth] as? Double ?? 240)
            Settings.shared.sidebarWidth = Double(self.sidebarWidth)
            self.rootView.needsLayout = true
        }
        rootView.addSubview(sidebarDivider)
        rootView.addSubview(statusBar)
        setLayout(.single)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(themeChanged), name: .themeDidChange, object: nil)
        nc.addObserver(self, selector: #selector(settingsChanged), name: .settingsDidChange, object: nil)
        nc.addObserver(self, selector: #selector(documentStateChanged(_:)), name: .documentStateDidChange, object: nil)
        applyTheme()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let changesObserver { NotificationCenter.default.removeObserver(changesObserver) }
    }

    // MARK: Layout

    func layoutContent() {
        let b = rootView.bounds
        let statusH = Settings.shared.showStatusBar ? StatusBarView.height : 0
        let mainH = b.height - statusH
        var x: CGFloat = 0
        let fullScreen = window?.styleMask.contains(.fullScreen) ?? false
        let showSidebar = isSidebarShown
        installedSidebar?.isHidden = !showSidebar
        sidebarDivider.isHidden = !showSidebar
        if showSidebar {
            let w = min(sidebarWidth, b.width - 200)
            sidebar.frame = NSRect(x: 0, y: 0, width: w, height: mainH)
            sidebarDivider.frame = NSRect(x: w - 4, y: 0, width: 8, height: mainH)
            sidebarDivider.lineOffset = 4
            x = w
        }
        statusBar.isHidden = statusH == 0
        statusBar.frame = NSRect(x: 0, y: mainH, width: b.width, height: statusH)

        let area = NSRect(x: x, y: 0, width: b.width - x, height: mainH)
        let n = groups.count
        let vertical = layoutMode.vertical
        let total = vertical ? area.height : area.width
        var offset: CGFloat = 0
        let sum = groupRatios.prefix(n).reduce(0, +)
        for (i, g) in groups.enumerated() {
            let size = i == n - 1 ? total - offset : round(total * groupRatios[i] / max(sum, 0.001))
            let f = vertical ? NSRect(x: area.minX, y: area.minY + offset, width: area.width, height: size)
                             : NSRect(x: area.minX + offset, y: area.minY, width: size, height: area.height)
            g.container.frame = f
            let touchesTopLeft = i == 0 && !showSidebar
            g.tabBar.leadingInset = touchesTopLeft && !fullScreen ? 84 : 6
            if i < groupDividers.count {
                let d = groupDividers[i]
                d.frame = vertical ? NSRect(x: area.minX, y: f.maxY - 3, width: area.width, height: 6)
                                   : NSRect(x: f.maxX - 3, y: area.minY, width: 6, height: area.height)
            }
            offset += size
        }
        (window as? TovriWindow)?.positionTrafficLights()
    }

    func setLayout(_ mode: LayoutMode) {
        let oldGroups = groups
        layoutMode = mode
        let n = mode.groupCount
        while groups.count < n {
            let g = EditorGroup(controller: self)
            groups.append(g)
            rootView.addSubview(g.container, positioned: .below, relativeTo: statusBar)
        }
        if groups.count > n {
            let target = groups[n - 1]
            let removedActive = activeGroupIndex >= n ? activeTab?.document : nil
            for g in groups[n...] {
                while !g.tabs.isEmpty {
                    guard let tab = g.detachTab(at: 0) else { break }
                    if target.index(of: tab.document) == nil {
                        target.insertTab(tab, select: false)
                    } else {
                        tab.close()
                    }
                }
                g.container.removeFromSuperview()
            }
            groups.removeLast(groups.count - n)
            // Tabs added without selecting them leave a group that was empty with no editor shown.
            if let doc = removedActive, let i = target.index(of: doc) {
                target.select(i)
            } else if target.selectedIndex < 0, !target.tabs.isEmpty {
                target.select(0, focus: false)
            }
        }
        groupDividers.forEach { $0.removeFromSuperview() }
        groupDividers = []
        for i in 0..<(n - 1) {
            let d = DividerView()
            d.vertical = !mode.vertical
            d.onDrag = { [weak self] p in self?.dragGroupDivider(i, to: p) }
            d.onDoubleClick = { [weak self] in
                guard let self else { return }
                self.groupRatios = Array(repeating: 1, count: n)
                self.rootView.needsLayout = true
            }
            rootView.addSubview(d)
            groupDividers.append(d)
        }
        groupRatios = Array(repeating: 1, count: n)
        // Editors are added below the status bar; the sidebar's edge must stay on top of them to be draggable.
        rootView.addSubview(sidebarDivider, positioned: .above, relativeTo: groups.last?.container)
        activeGroupIndex = min(activeGroupIndex, n - 1)
        rootView.needsLayout = true
        if oldGroups.count != groups.count { updateGroupFocus() }
        if activeGroup.tabs.isEmpty && groups.allSatisfy({ $0.tabs.isEmpty }) { updateStatusBar() }
    }

    private func dragGroupDivider(_ i: Int, to p: NSPoint) {
        let vertical = layoutMode.vertical
        let n = groups.count
        let x0 = isSidebarShown ? sidebar.frame.maxX : 0
        let total = vertical ? rootView.bounds.height - statusBar.frame.height : rootView.bounds.width - x0
        let pos = vertical ? p.y : p.x - x0
        let sum = groupRatios.reduce(0, +)
        var sizes = groupRatios.map { $0 / sum * total }
        let start = sizes.prefix(i).reduce(0, +)
        let pairTotal = sizes[i] + sizes[i + 1]
        let newSize = min(max(120, pos - start), pairTotal - 120)
        sizes[i] = newSize
        sizes[i + 1] = pairTotal - newSize
        groupRatios = sizes.map { $0 / total * CGFloat(n) }
        rootView.needsLayout = true
    }

    // MARK: Theme and settings

    @objc private func themeChanged() {
        applyTheme()
        updateStatusBar()
    }

    private func applyTheme() {
        let theme = ThemeManager.shared.active
        window?.appearance = theme.appearance
        window?.isOpaque = !theme.translucent
        window?.backgroundColor = theme.translucent ? .clear : theme.chromeBackground
        rootView.applyTheme(theme)
        rootView.needsDisplay = true
        statusBar.needsDisplay = true
        sidebarDivider.needsDisplay = true
        groupDividers.forEach { $0.needsDisplay = true }
        DispatchQueue.main.async { (self.window as? TovriWindow)?.positionTrafficLights() }
    }

    private var gitConfiguration = MainWindowController.currentGitConfiguration
    private var searchExcludesSnapshot = Settings.shared.searchExcludes
    private var hiddenPatternsSnapshot = Settings.shared.hiddenPatterns

    private static var currentGitConfiguration: [Bool] {
        let s = Settings.shared
        return [s.gitEnabled, s.gitGutter, s.gitSidebarStatus, s.gitStatusBarChanges, s.gitChangesAndHistory]
    }

    @objc private func settingsChanged() {
        rootView.needsLayout = true
        let git = MainWindowController.currentGitConfiguration
        if git != gitConfiguration {
            gitConfiguration = git
            gitContext = nil
            refreshGitStatus()
            for doc in allOpenDocuments() {
                if Settings.shared.gitGutter { doc.refreshGitBaseline() } else { doc.clearGitBaseline() }
            }
            groups.forEach { $0.refreshAccessories() }
            if !Settings.shared.gitChangesAndHistory, palette.listTag == MainWindowController.branchesListTag {
                palette.close(cancelled: true)
            }
            if !Settings.shared.gitChangesAndHistory, palette.listTag == MainWindowController.historyListTag {
                palette.close(cancelled: true)
            }
            if !Settings.shared.gitEnabled, palette.listTag == MainWindowController.changedFilesListTag {
                palette.close(cancelled: true)
            }
        }
        let excludesNow = Settings.shared.searchExcludes
        let hiddenNow = Settings.shared.hiddenPatterns
        if excludesNow != searchExcludesSnapshot || hiddenNow != hiddenPatternsSnapshot {
            searchExcludesSnapshot = excludesNow
            hiddenPatternsSnapshot = hiddenNow
            projectIndex?.rebuild()
        }
        updateStatusBar()
    }

    private static let historyListTag = "fileHistory"
    private static let changedFilesListTag = "changedFiles"

    @objc private func documentStateChanged(_ n: Notification) {
        guard let d = n.object as? Document else { return }
        if d.url != nil { updateSidebarDirtyMarks() }
        comparisonDocumentStateChanged(d)
        guard d === activeDocument else { return }
        updateTitle()
        updateStatusBar()
    }

    // MARK: Groups

    func activate(group: EditorGroup) {
        guard let i = groups.firstIndex(where: { $0 === group }) else { return }
        if i != activeGroupIndex {
            activeGroupIndex = i
            updateGroupFocus()
        }
    }

    private func updateGroupFocus() {
        for (i, g) in groups.enumerated() { g.tabBar.isActiveGroup = i == activeGroupIndex || groups.count == 1 }
        updateTitle()
        updateStatusBar()
    }

    func groupDidChangeSelection(_ group: EditorGroup) {
        SessionStore.shared.setNeedsSave()
        if Settings.shared.revealActiveFile, isSidebarShown, group === activeGroup, let url = group.activeTab?.document.url {
            sidebar.reveal(url, select: true, expand: true)
        }
        if group === activeGroup {
            updateTitle()
            updateStatusBar()
        }
    }

    private func group(containing editor: EditorView) -> EditorGroup? {
        groups.first { g in g.tabs.contains { $0.editor === editor } }
    }

    func allOpenDocuments() -> [Document] {
        var seen = Set<ObjectIdentifier>()
        var out: [Document] = []
        for g in groups { for t in g.tabs where seen.insert(ObjectIdentifier(t.document)).inserted { out.append(t.document) } }
        return out
    }

    var hasDirtyDocuments: Bool { allOpenDocuments().contains { $0.isDirty } }
    var isEmptyWindow: Bool {
        folderURL == nil && groups.allSatisfy { g in
            g.tabs.allSatisfy { $0.document.url == nil && !$0.document.isDirty && $0.document.length == 0 && !WaitRegistry.shared.isWaiting(on: $0.document) }
        }
    }

    // MARK: Title and status

    private func updateTitle() {
        guard let window else { return }
        let doc = activeDocument
        var title = doc?.displayName ?? "Tovri"
        if let f = folderURL { title += " — " + f.lastPathComponent }
        window.title = title
        window.representedURL = doc?.url
        window.isDocumentEdited = doc?.isDirty ?? false
    }

    private var selectionCount: (id: UUID, version: Int, range: NSRange, words: Int?)?

    private func selectionWordCount(_ doc: Document, _ range: NSRange) -> Int? {
        if range.length < 32_768 { return Document.countWords(doc.string, in: range) }
        let id = doc.id, version = doc.editVersion
        if let c = selectionCount, c.id == id, c.version == version, c.range == range { return c.words }
        selectionCount = (id, version, range, nil)
        // Don't copy and count the whole selection on each drag event.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak doc] in
            guard let self, let c = self.selectionCount, c.id == id, c.version == version, c.range == range else { return }
            guard let doc, self.activeDocument === doc, doc.editVersion == version,
                  self.activeEditor?.textView.selectedRange() == range else {
                self.selectionCount = nil
                return
            }
            let snapshot = doc.string.substring(with: range) as NSString
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let words = Document.countWords(snapshot, in: NSRange(location: 0, length: snapshot.length))
                DispatchQueue.main.async { [weak self] in
                    guard let self, let c = self.selectionCount, c.id == id, c.version == version, c.range == range else { return }
                    self.selectionCount?.words = words
                    self.updateStatusBar()
                }
            }
        }
        return nil
    }

    func updateStatusBar() {
        guard let e = activeEditor else {
            statusBar.values = folderURL == nil ? [:] : [
                .branch: gitBranch(for: nil),
                .changes: Settings.shared.gitStatusBarChanges && changedFileCount > 0 ? "\(changedFileCount) changed" : "",
                .theme: ThemeManager.shared.current.name,
            ]
            updateBranchClickable()
            return
        }
        let doc = e.document
        let tv = e.textView
        let primary = tv.selectedRange()
        guard primary.location <= doc.length, primary.length <= doc.length - primary.location else { return }
        let line = doc.lines.line(containing: primary.location)
        let lineStart = doc.lines.start(of: line)
        let col = tv.visualColumn(of: primary.location, lineStart: lineStart) + 1
        var pos = "Ln \(line + 1), Col \(col)"
        if !tv.extraSelections.isEmpty {
            pos += "  ·  \(tv.extraSelections.count + 1) selections"
        } else if primary.length > 0 {
            let lines = doc.lines.line(containing: NSMaxRange(primary)) - line + 1
            pos += "  ·  \(primary.length) selected" + (lines > 1 ? " (\(lines) lines)" : "")
            if doc.isProse && primary.length < 2_000_000, let words = selectionWordCount(doc, primary) {
                pos += words == 1 ? ", 1 word" : ", \(words) words"
            }
        } else if doc.isProse, let words = doc.wordCount(updated: { [weak self] in self?.updateStatusBar() }) {
            pos += words == 1 ? "  ·  1 word" : "  ·  \(words.formatted()) words"
        }
        statusBar.values = [
            .branch: gitBranch(for: doc),
            .changes: Settings.shared.gitStatusBarChanges && changedFileCount > 0 ? "\(changedFileCount) changed" : "",
            .position: pos,
            .indentation: doc.indentUsesTabs ? "Tab Size: \(doc.indentWidth)" : "Spaces: \(doc.indentWidth)",
            .encoding: doc.encoding.rawValue,
            .lineEnding: doc.lineEnding.rawValue,
            .theme: ThemeManager.shared.current.name,
            .language: doc.language.name,
        ]
        updateBranchClickable()
    }

    /// The repository and branch for the status bar, looked up once per folder rather than on
    /// every caret move. Cleared whenever Git status is refreshed.
    private var gitContext: (key: String, branch: String)?

    func gitBranch(for doc: Document?) -> String {
        guard Settings.shared.gitEnabled, let base = doc?.url ?? folderURL else { return "" }
        let key = base.hasDirectoryPath ? base.path : base.deletingLastPathComponent().path
        if let c = gitContext, c.key == key { return c.branch }
        let branch = GitRepository.find(for: base)?.branch ?? ""
        gitContext = (key, branch)
        return branch
    }

    private func updateBranchClickable() {
        statusBar.branchIsClickable = Settings.shared.gitChangesAndHistory && statusBar.values[.branch]?.isEmpty == false
    }

    // MARK: EditorViewDelegate

    func editorDidFocus(_ editor: EditorView) {
        if let g = group(containing: editor) { activate(group: g) }
    }

    func editorSelectionDidChange(_ editor: EditorView) {
        if editor === activeEditor { updateStatusBar() }
        group(containing: editor)?.refreshAccessories()
    }

    func editor(_ editor: EditorView, openFindResultPath path: String, line: Int) {
        let target = groups.count > 1 ? groups.first(where: { $0 !== group(containing: editor) }) : nil
        // The results' own search, not whatever the find bar holds now.
        let search = lastFindInFiles.flatMap { $0.results === editor.document ? $0.regex : nil }
        guard let opened = open(url: URL(fileURLWithPath: path), line: line, group: target),
              let e = activeEditor, e.document === opened, e.document.lines.count > 0 else { return }
        if let re = search ?? FindState.shared.makeRegex() {
            let safeLine = max(0, min(line - 1, e.document.lines.count - 1))
            let r = e.document.lines.range(of: safeLine, textLength: e.document.length)
            if let m = re.firstMatch(in: e.document.string as String, range: r) { e.select(m.range) }
        }
    }

    func editor(_ editor: EditorView, openFiles urls: [URL]) {
        for u in urls { open(url: u) }
    }

    func editorGitDiffDidChange(_ editor: EditorView) {
        group(containing: editor)?.refreshAccessories()
        let source = editor.document
        let patchTabs = allGroupsTabs().filter { $0.document.changesSource === source }
        if !patchTabs.isEmpty, let diff = source.unifiedDiffAgainstHead() {
            let text = diff.isEmpty ? "No changes since the last commit.\n" : diff
            for tab in patchTabs where (tab.document.string as String) != text {
                tab.document.replaceAllContent(text)
            }
        }
        if Settings.shared.gitChangesAndHistory && installedSidebar?.isShowingChanges == true,
           source.isDirty && source.hasGitBaseline,
           let url = source.url,
           let root = folderURL.flatMap({ GitRepository.find(for: $0)?.root }) {
            let counts = source.gitDiff.hunks.reduce((0, 0)) { ($0.0 + $1.newCount, $0.1 + $1.oldLines.count) }
            sidebar.updateLiveChangeCounts([url.standardizedFileURL.resolvingSymlinksInPath().path: counts], root: root)
        }
    }

    // MARK: Opening

    @discardableResult
    func open(url: URL, line: Int? = nil, column: Int? = nil, symbol: String? = nil, focus: Bool = true,
              group target: EditorGroup? = nil, asText: Bool = false) -> Document? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            NSSound.beep()
            return nil
        }
        // Documents saved as packages (Keynote, Pages) are folders on disk but files to people.
        if isDir.boolValue && NSWorkspace.shared.isFilePackage(atPath: url.path) && MainWindowController.prefersQuickLook(url) {
            quickLook(url)
            return nil
        }
        if isDir.boolValue {
            openFolder(url)
            return nil
        }
        recordHistory()
        let std = url.standardizedFileURL.resolvingSymlinksInPath()
        for g in (target.map { [$0] } ?? groups) {
            if let i = g.tabs.firstIndex(where: { $0.document.url?.standardizedFileURL.resolvingSymlinksInPath() == std }) {
                activate(group: g)
                g.select(i, focus: focus)
                navigate(line: line, column: column, symbol: symbol)
                return g.tabs[i].document
            }
        }
        if !asText, DocumentRegistry.shared.existing(for: url) == nil, MainWindowController.prefersQuickLook(url) {
            quickLook(url)
            return nil
        }
        let doc: Document
        do {
            if DocumentRegistry.shared.existing(for: url) == nil, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               size > 8_000, isLikelyBinary(url) {
                let alert = NSAlert()
                alert.messageText = "“\(url.lastPathComponent)” looks like a binary file."
                alert.informativeText = "Opening it as text may show unreadable characters."
                alert.addButton(withTitle: "Open Anyway")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            }
            doc = try Perf.measure("load \(url.lastPathComponent)", threshold: 0) { try DocumentRegistry.shared.open(url) }
        } catch {
            showError(error)
            return nil
        }
        let g = target ?? activeGroup
        activate(group: g)
        let t0 = CACurrentMediaTime()
        defer {
            if Perf.enabled {
                DispatchQueue.main.async { Perf.log("[perf] open+first layout \(url.lastPathComponent) \(Int((CACurrentMediaTime() - t0) * 1000)) ms") }
            }
        }
        if g.tabs.count == 1, let t = g.tabs.first, t.document.url == nil, !t.document.isDirty, t.document.length == 0,
           !WaitRegistry.shared.isWaiting(on: t.document) {
            g.add(doc)
            g.removeTab(at: g.index(of: t.document) ?? 0)
        } else {
            g.add(doc)
        }
        if !focus { sidebar.window?.makeFirstResponder(sidebar.window?.firstResponder) }
        if focus { activeEditor?.focus() }
        RecentFiles.shared.add(url)
        navigate(line: line, column: column, symbol: symbol)
        updateTitle()
        updateStatusBar()
        if Settings.shared.markdownPreviewOnOpen && doc.language.id == "markdown" { activeEditor?.setMarkdownPreview(true) }
        return doc
    }

    /// Opens a path that doesn't exist yet as a new unsaved file.
    func openNewFile(at url: URL) -> Document {
        if let d = DocumentRegistry.shared.existing(for: url) {
            if let (g, i) = locate(d) {
                activate(group: g)
                g.select(i)
                return d
            }
            replaceEmptyUntitled(with: d, in: activeGroup)
            activeEditor?.focus()
            return d
        }
        let doc = Document(newFileAt: url)
        DocumentRegistry.shared.register(doc)
        replaceEmptyUntitled(with: doc, in: activeGroup)
        activeEditor?.focus()
        return doc
    }

    /// Opens text (e.g. piped from the CLI) in a new untitled tab.
    func openText(_ text: String, encoding: TextEncoding = .utf8) -> Document {
        let doc = Document()
        doc.encoding = encoding
        let (text, ending) = LineEnding.normalize(text, rawData: nil)
        doc.lineEnding = ending
        doc.restoreBuffer(text)
        if let first = text.split(separator: "\n", maxSplits: 1).first, let lang = LanguageRegistry.shared.language(forFirstLine: String(first)) {
            doc.setLanguage(lang, manual: false)
        } else if text.hasPrefix("diff --git") || text.hasPrefix("--- ") {
            if let diff = LanguageRegistry.shared.language(id: "diff") { doc.setLanguage(diff, manual: false) }
        }
        replaceEmptyUntitled(with: doc, in: activeGroup)
        activeEditor?.focus()
        return doc
    }

    private func replaceEmptyUntitled(with doc: Document, in g: EditorGroup) {
        activate(group: g)
        if g.tabs.count == 1, let t = g.tabs.first, t.document.url == nil, !t.document.isDirty, t.document.length == 0,
           !WaitRegistry.shared.isWaiting(on: t.document) {
            g.add(doc)
            g.removeTab(at: g.index(of: t.document) ?? 0)
        } else {
            g.add(doc)
        }
    }

    private func isLikelyBinary(_ url: URL) -> Bool {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        let d = (try? h.read(upToCount: 8000)) ?? Data()
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return false }
        return d.contains(0)
    }

    private func navigate(line: Int?, column: Int? = nil, symbol: String?) {
        guard let e = activeEditor else { return }
        if let line { e.goTo(line: line, column: max(0, (column ?? 1) &- 1)) }
        if let sym = symbol, !sym.isEmpty {
            let q = Fuzzy.prepare(sym)
            let best = e.symbols().compactMap { s -> (Int, EditorView.Symbol)? in
                Fuzzy.match(q, Array(s.name.utf16)).map { ($0.score, s) }
            }.max { $0.0 < $1.0 }
            if let s = best?.1 { e.select(s.range) }
        }
    }

    func openFolder(_ url: URL) {
        if let current = folderURL, current.path != url.realPathURL.path, let app = NSApp.delegate as? AppDelegate {
            app.newWindow(folder: url)
            return
        }
        if isEmptyWindow {
            for g in groups { while !g.tabs.isEmpty { g.removeTab(at: 0) } }
        }
        setFolder(url)
    }

    /// The folder is kept by its real path: FileManager can't list a folder through a symlink,
    /// and FSEvents, the file tree and Git all report real paths (/private/tmp, not /tmp).
    func setFolder(_ url: URL?) {
        let resolved = url.map { URL(fileURLWithPath: $0.realPathURL.path, isDirectory: true) }
        if resolved?.path == folderURL?.path, (resolved == nil || sidebar.root != nil) {
            if resolved != nil, !sidebarVisible {
                sidebarVisible = true
                rootView.needsLayout = true
                rootView.layoutSubtreeIfNeeded()
            }
            return
        }
        watcher?.stop()
        watcher = nil
        folderURL = resolved
        if resolved != nil {
            sidebarVisible = true
            _ = sidebar
        }
        // Lay out the sidebar frame before populating the outline view so AppKit never renders a
        // transitional zero-width or unpositioned frame.
        rootView.needsLayout = true
        rootView.layoutSubtreeIfNeeded()
        sidebar.setRoot(resolved)
        sidebar.setRepository(resolved.flatMap { Settings.shared.gitEnabled ? GitRepository.find(for: $0) : nil })
        if let url = resolved {
            projectIndex = ProjectIndex(root: url)
            var pending = false
            watcher = FileWatcher(path: url.path) { [weak self] paths, recursive in
                guard let self else { return }
                self.sidebar.filesChanged(paths, recursive: recursive)
                if !pending {
                    pending = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                        pending = false
                        guard let self else { return }
                        self.projectIndex?.rebuild()
                        self.refreshGitStatus()
                        for doc in self.allOpenDocuments() where doc.fileMissing { self.handleDiskChange(doc) }
                    }
                }
            }
            RecentFiles.shared.add(url)
        } else {
            projectIndex = nil
        }
        symbolIndex = nil
        rootView.needsLayout = true
        rootView.layoutSubtreeIfNeeded()
        updateTitle()
        updateStatusBar()
        refreshGitStatus()
        SessionStore.shared.setNeedsSave()
    }

    // MARK: Git

    private var gitStatusPending = false
    private var pendingChangesFilter: ChangeFilter?
    /// Set when a refresh is asked for while `git status` runs, whose answer may predate the change.
    private var gitStatusRequestedAgain = false
    /// Set when `Changes` refreshed without reading untracked or ignored files for the hidden `Files` tree.
    private var sidebarGitNeedsFullRefresh = false
    private var ignoredGeneration = 0
    var historyOpenGeneration = 0
    var commitDetailCache = CommitDetailCache()
    var isSwitchingBranch = false
    private(set) var changedFileCount = 0

    /// Runs `git status` only for the features that are on: sidebar colors and the changed count.
    func refreshGitStatus() {
        gitContext = nil
        let s = Settings.shared
        guard s.gitNeedsStatus, let folder = folderURL, let repo = GitRepository.find(for: folder) else {
            sidebarGitNeedsFullRefresh = false
            ignoredGeneration += 1
            installedSidebar?.setRepository(nil)
            installedSidebar?.setGitStatus([:])
            installedSidebar?.setIgnoredPaths([])
            installedSidebar?.setChangeCount(0)
            if changedFileCount != 0 {
                changedFileCount = 0
                updateStatusBar()
            }
            return
        }
        sidebar.setRepository(repo)
        guard !gitStatusPending else { gitStatusRequestedAgain = true; return }
        gitStatusPending = true
        let showingChanges = s.gitChangesAndHistory && sidebar.isShowingChanges
        let showingGit = s.gitChangesAndHistory && sidebar.isShowingGitTab
        let requestedFilter: ChangeFilter? = showingChanges ? sidebar.changesFilter : nil
        pendingChangesFilter = requestedFilter
        let includeUntracked = s.gitStatusBarChanges || s.gitSidebarStatus || sidebar.changesFilter.includesUntracked
        let fetchIgnored = s.gitSidebarStatus && !showingGit
        sidebarGitNeedsFullRefresh = !includeUntracked || (s.gitSidebarStatus && !fetchIgnored)
        repo.statusAndChanges(includeUntracked: includeUntracked, changesFilter: requestedFilter) { [weak self] status, entries, changes in
            guard let self else { return }
            self.gitStatusPending = false
            self.pendingChangesFilter = nil
            let requestedAgain = self.gitStatusRequestedAgain
            self.gitStatusRequestedAgain = false
            let s = Settings.shared
            var needsFollowUpFilter = false
            if s.gitNeedsStatus, self.folderURL?.path == folder.path {
                if s.gitSidebarStatus {
                    if !showingChanges || includeUntracked {
                        var abs: [String: GitFileStatus] = [:]
                        abs.reserveCapacity(status.count)
                        for (rel, st) in status { abs[repo.root.appendingPathComponent(rel).standardizedFileURL.path] = st }
                        self.sidebar.setGitStatus(abs)
                    }
                } else {
                    self.sidebar.setGitStatus([:])
                }
                let statusCount = status.reduce(into: 0) { if $1.value != .ignored { $0 += 1 } }
                self.changedFileCount = s.gitStatusBarChanges ? statusCount : 0
                self.updateStatusBar()
                if s.gitChangesAndHistory {
                    if self.sidebar.isShowingChanges {
                        if let changes, let filter = requestedFilter, filter.covers(self.sidebar.changesFilter) {
                            let stagedPaths = Set(entries.lazy.filter { $0.staged != nil }.map(\.path))
                            self.sidebar.setChanges(self.withLiveCounts(changes, stagedPaths: stagedPaths, root: repo.root),
                                                    filter: filter, stagedPaths: stagedPaths, root: repo.root, totalCount: statusCount)
                        } else {
                            self.sidebar.setChangeCount(statusCount)
                            needsFollowUpFilter = true
                        }
                    } else {
                        self.sidebar.setChangeCount(statusCount)
                    }
                    self.sidebar.headMayHaveChanged()
                }
            }
            if requestedAgain || needsFollowUpFilter {
                self.refreshGitStatus()
            }
        }
        ignoredGeneration += 1
        let igGen = ignoredGeneration
        if fetchIgnored {
            repo.ignored { [weak self] list in
                guard let self, self.ignoredGeneration == igGen,
                      Settings.shared.gitSidebarStatus, self.folderURL?.path == folder.path else { return }
                self.sidebar.setIgnoredPaths(Set(list.map { repo.root.appendingPathComponent($0).standardizedFileURL.path }))
            }
        } else if !s.gitSidebarStatus {
            sidebar.setIgnoredPaths([])
        }
    }

    private func updateSidebarDirtyMarks() {
        guard let sidebar = installedSidebar else { return }
        let paths = Set(allOpenDocuments().filter { $0.isDirty }.compactMap { $0.url?.standardizedFileURL.path })
        sidebar.setDirtyPaths(paths)
    }

    @objc func newTab(_ sender: Any?) {
        let doc = Document()
        activeGroup.add(doc)
        activeEditor?.focus()
    }

    // MARK: Closing

    func closeTab(in group: EditorGroup, at index: Int, completion: ((Bool) -> Void)? = nil) {
        guard index >= 0, index < group.tabs.count else { completion?(false); return }
        let tab = group.tabs[index]
        let doc = tab.document
        let otherViews = allGroupsTabs().contains { $0 !== tab && $0.document === doc }
            || isOpenInAnotherWindow(doc)
            || doc.editorCount > editorsCount(for: doc)
        let finish = { [weak self] in
            guard let self else { return }
            if let url = doc.url { self.closedTabs.append(url) }
            if let i = group.index(of: doc) { group.removeTab(at: i) }
            let stillOpen = (NSApp.delegate as? AppDelegate)?.controllers.contains { $0.allOpenDocuments().contains { $0 === doc } } ?? false
            WaitRegistry.shared.documentMayHaveClosed(doc, stillOpen: stillOpen)
            if Settings.shared.quitWhenLastWindowCloses && self.folderURL == nil && self.groups.allSatisfy({ $0.tabs.isEmpty }) {
                completion?(true)
                // Deferred: when a save sheet just ended it is still attached and blocks the close.
                DispatchQueue.main.async { self.window?.performClose(nil) }
                return
            }
            if self.activeGroup.tabs.isEmpty, let other = self.groups.firstIndex(where: { !$0.tabs.isEmpty }) {
                self.activeGroupIndex = other
                self.updateGroupFocus()
            }
            self.activeEditor?.focus()
            self.updateTitle()
            self.updateStatusBar()
            completion?(true)
        }
        if doc.isDirty && !otherViews {
            confirmSave(doc) { ok in ok ? finish() : completion?(false) }
        } else {
            finish()
        }
    }

    private func allGroupsTabs() -> [EditorTab] { groups.flatMap { $0.tabs } }

    private func confirmSave(_ doc: Document, completion: @escaping (Bool) -> Void) {
        guard let window else { completion(false); return }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(doc.displayName)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        alert.buttons[2].keyEquivalent = "d"
        alert.buttons[2].keyEquivalentModifierMask = .command
        alert.beginSheetModal(for: window) { [weak self] resp in
            switch resp {
            case .alertFirstButtonReturn: self?.save(doc, completion: completion)
            case .alertThirdButtonReturn:
                completion(true)
                MainWindowController.discardChangesLater(doc)
            default: completion(false)
            }
        }
    }

    /// After "Don’t Save", a document that is no longer open anywhere but is still alive (held by
    /// a list, an undo stack, a background task) goes back to the file on disk. Otherwise opening
    /// the file again would find it and show the edits that were just thrown away.
    private static func discardChangesLater(_ doc: Document) {
        // Once the tab or window has gone.
        DispatchQueue.main.async { [weak doc] in discardChanges(of: doc) }
    }

    static func discardChanges(of doc: Document?) {
        guard let doc, doc.isDirty, (NSApp.delegate as? AppDelegate)?.isTerminating != true else { return }
        let controllers = (NSApp.delegate as? AppDelegate)?.controllers ?? []
        guard !controllers.contains(where: { $0.allOpenDocuments().contains { $0 === doc } }) else { return }
        if let url = doc.url, !doc.isNewFile, FileManager.default.fileExists(atPath: url.path) {
            // If the file can't be read, the edits stay rather than an empty copy that could be saved over it.
            try? doc.reload()
        } else {
            doc.replaceAllContent("")
        }
    }

    var dirtyDocumentsNeedingCloseConfirmation: [Document] {
        allOpenDocuments().filter { $0.isDirty && !isOpenInAnotherWindow($0) && ($0.editorCount <= editorsCount(for: $0)) }
    }

    /// Asks about each dirty document in turn.
    func confirmCloseAll(_ completion: @escaping (Bool) -> Void) {
        confirmClose(dirtyDocumentsNeedingCloseConfirmation, completion: completion)
    }

    private func isOpenInAnotherWindow(_ doc: Document) -> Bool {
        (NSApp.delegate as? AppDelegate)?.controllers.contains { $0 !== self && $0.allOpenDocuments().contains { $0 === doc } } ?? false
    }

    /// The app supplies globally deduplicated documents when every window is quitting.
    func confirmClose(_ dirty: [Document], completion: @escaping (Bool) -> Void) {
        func next(_ i: Int) {
            guard i < dirty.count else {
                completion(true)
                // Those still unsaved were answered "Don’t Save"; the window closes in `completion`.
                for d in dirty where d.isDirty { MainWindowController.discardChangesLater(d) }
                return
            }
            guard dirty[i].isDirty else { next(i + 1); return }
            if let (g, idx) = locate(dirty[i]) {
                activate(group: g)
                g.select(idx)
            }
            confirmSave(dirty[i]) { ok in ok ? next(i + 1) : completion(false) }
        }
        next(0)
    }

    private func editorsCount(for doc: Document) -> Int {
        allGroupsTabs().filter { $0.document === doc && $0.editor != nil }.count
    }

    private func locate(_ doc: Document) -> (EditorGroup, Int)? {
        for g in groups { if let i = g.index(of: doc) { return (g, i) } }
        return nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isClosing { return true }
        if (NSApp.delegate as? AppDelegate)?.isTerminating == true { return true }
        if replaceInFiles.isBusy {
            NSSound.beep()
            statusBar.flash("Finish or stop Replace in Files before closing the window.")
            return false
        }
        if let app = NSApp.delegate as? AppDelegate, app.closingKeepsUnsavedChanges(self) {
            return app.saveSessionBeforeClosingWindow(self)
        }
        guard !dirtyDocumentsNeedingCloseConfirmation.isEmpty else {
            (NSApp.delegate as? AppDelegate)?.rememberClosedWindow(self)
            return true
        }
        confirmCloseAll { [weak self] ok in
            guard ok, let self else { return }
            self.isClosing = true
            (NSApp.delegate as? AppDelegate)?.rememberClosedWindow(self)
            self.window?.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if (NSApp.delegate as? AppDelegate)?.isTerminating != true { teardown() }
        (NSApp.delegate as? AppDelegate)?.windowControllerDidClose(self)
    }

    func teardown() {
        watcher?.stop()
        searcher?.cancel()
        replaceInFiles.cancel()
        if palette.isVisible { palette.close(cancelled: true) }
        if findInFilesPanel.isVisible { findInFilesPanel.close() }
        closeQuickLookIfOwned()
        let docs = allOpenDocuments()
        for g in groups {
            g.cancelLoading()
            for t in g.tabs { t.close() }
        }
        let others = (NSApp.delegate as? AppDelegate)?.controllers.filter { $0 !== self } ?? []
        for d in docs {
            WaitRegistry.shared.documentMayHaveClosed(d, stillOpen: others.contains { $0.allOpenDocuments().contains { $0 === d } })
        }
    }

    @objc func closeTabCommand(_ sender: Any?) {
        if palette.isVisible { palette.close(cancelled: true); return }
        if findInFilesPanel.isVisible { findInFilesPanel.close(); return }
        let g = activeGroup
        if g.selectedIndex >= 0 {
            closeTab(in: g, at: g.selectedIndex)
        } else if !g.tabs.isEmpty {
            g.select(0)
        } else if groups.count > 1 {
            setLayout(.single)
        } else if folderURL == nil {
            window?.performClose(sender)
        }
    }

    @objc func closeOtherTabs(_ sender: Any?) {
        let g = activeGroup
        guard let keep = g.activeTab?.document else { return }
        closeTabs(in: g, where: { $0 !== keep })
    }

    @objc func closeTabsToRight(_ sender: Any?) {
        let g = activeGroup
        let idx = g.selectedIndex
        let docs = Set(g.tabs.enumerated().filter { $0.offset > idx }.map { ObjectIdentifier($0.element.document) })
        closeTabs(in: g, where: { docs.contains(ObjectIdentifier($0)) })
    }

    @objc func closeAllTabs(_ sender: Any?) {
        closeTabsInAllGroups(where: { _ in true })
    }

    @objc func closeSavedTabs(_ sender: Any?) {
        closeTabsInAllGroups(where: { !$0.isDirty })
    }

    /// One tab at a time across every group, so a Cancel stops the whole command. A tab that
    /// asks about saving is shown first.
    private func closeTabsInAllGroups(where pred: @escaping (Document) -> Bool) {
        for g in groups {
            guard let i = g.tabs.firstIndex(where: { pred($0.document) }) else { continue }
            if g.tabs[i].document.isDirty {
                activate(group: g)
                g.select(i)
            }
            closeTab(in: g, at: i) { [weak self] ok in
                if ok { self?.closeTabsInAllGroups(where: pred) }
            }
            return
        }
    }

    private func closeTabs(in g: EditorGroup, where pred: @escaping (Document) -> Bool) {
        guard let i = g.tabs.firstIndex(where: { pred($0.document) }) else { return }
        closeTab(in: g, at: i) { [weak self] ok in
            if ok { self?.closeTabs(in: g, where: pred) }
        }
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        while let url = closedTabs.popLast() {
            if FileManager.default.fileExists(atPath: url.path) { open(url: url); return }
        }
        NSSound.beep()
    }

    // MARK: Saving

    @objc func saveDocument(_ sender: Any?) {
        guard let doc = activeDocument else { return }
        save(doc)
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard let doc = activeDocument else { return }
        saveAs(doc)
    }

    @objc func saveAllDocuments(_ sender: Any?) {
        let docs = allOpenDocuments().filter { $0.isDirty }
        func next(_ i: Int) {
            guard i < docs.count else { return }
            save(docs[i]) { _ in next(i + 1) }
        }
        next(0)
    }

    @objc func revertDocumentToSaved(_ sender: Any?) {
        guard let doc = activeDocument, doc.url != nil, let window else { return }
        // Reloading clears the undo history, so the unsaved edits can't be brought back.
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Revert “\(doc.displayName)” to the saved version?"
        alert.informativeText = "Your unsaved changes will be lost. This can’t be undone."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            do { try doc.reload() } catch { self?.showError(error) }
        }
    }

    /// With `interactive` false (automatic saves), a save that would need a question is skipped
    /// and the document stays unsaved, rather than showing a dialog while Tovri is in the background.
    func save(_ doc: Document, replacingExternalChanges: Bool = false, interactive: Bool = true, completion: ((Bool) -> Void)? = nil) {
        guard !doc.isTransient else { completion?(true); return }
        guard doc.url != nil else {
            if interactive { saveAs(doc, completion: completion) } else { completion?(false) }
            return
        }
        write(doc, to: nil, replacingExternalChanges: replacingExternalChanges, interactive: interactive, completion: completion)
    }

    /// Writes `doc` to `target`, or to its own file when nil, after the save-time cleanups.
    func write(_ doc: Document, to target: URL?, replacingExternalChanges: Bool = false, interactive: Bool = true,
               completion: ((Bool) -> Void)? = nil) {
        let displacedDoc = target.flatMap { DocumentRegistry.shared.existing(for: $0) }
        if let displacedDoc, displacedDoc !== doc, displacedDoc.isDirty {
            guard interactive else {
                statusBar.flash("“\(doc.displayName)” wasn’t saved: “\(displacedDoc.displayName)” has unsaved edits.")
                completion?(false)
                return
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "“\(displacedDoc.displayName)” is already open with unsaved changes."
            alert.informativeText = "Saving over it will replace the file on disk and discard the unsaved changes in that tab."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                completion?(false)
                return
            }
        }
        let editor = (activeEditor?.document === doc ? activeEditor : nil)
            ?? allGroupsTabs().first { $0.document === doc && $0.editor != nil }?.editor
        let cleanups = doc.saveCleanups(to: target)
        let versionBeforeCleanup = doc.editVersion
        func rollbackCleanupsIfNeeded() {
            if doc.editVersion != versionBeforeCleanup, doc.undoManager.canUndo {
                doc.undoManager.undo()
            }
        }
        do {
            try doc.checkBeforeSaving(to: target, replacingExternalChanges: replacingExternalChanges)
            if cleanups.trimTrailingWhitespace || cleanups.insertFinalNewline {
                while doc.undoManager.groupingLevel > 0 { doc.undoManager.endUndoGrouping() }
                doc.undoManager.beginUndoGrouping()
                if cleanups.trimTrailingWhitespace {
                    if let tv = editor?.textView { tv.trimTrailingWhitespace(nil) }
                    else { doc.applySaveCleanups(trimTrailingWhitespace: true, insertFinalNewline: false) }
                }
                if cleanups.insertFinalNewline {
                    if let tv = editor?.textView { tv.ensureTrailingNewline() }
                    else { doc.applySaveCleanups(trimTrailingWhitespace: false, insertFinalNewline: true) }
                }
                doc.undoManager.endUndoGrouping()
            }
            try doc.save(to: target, replacingExternalChanges: replacingExternalChanges)
            if let displacedDoc, displacedDoc !== doc {
                let allControllers = (NSApp.delegate as? AppDelegate)?.controllers ?? [self]
                for c in allControllers {
                    for g in c.groups {
                        while let oldIdx = g.index(of: displacedDoc) {
                            let wasSelected = g.selectedIndex == oldIdx
                            if g.index(of: doc) == nil { g.add(doc, select: wasSelected) }
                            if let removeAt = g.index(of: displacedDoc) { g.removeTab(at: removeAt) }
                        }
                    }
                    c.updateTitle()
                    c.updateStatusBar()
                }
            }
            statusBar.flash("Saved “\(doc.displayName)”")
            if target != nil { updateTitle() }
            refreshGitStatus()
            completion?(true)
        } catch let error where !interactive {
            rollbackCleanupsIfNeeded()
            statusBar.flash("“\(doc.displayName)” wasn’t saved automatically: \(MainWindowController.autosaveProblem(error))")
            completion?(false)
        } catch DocumentError.modifiedOnDisk {
            rollbackCleanupsIfNeeded()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = doc.isNewFile
                ? "Another application created “\(doc.displayName)”."
                : "“\(doc.displayName)” was changed by another application."
            alert.informativeText = "Saving will replace the file on disk with your version."
            alert.addButton(withTitle: "Save Anyway")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                write(doc, to: target, replacingExternalChanges: true, completion: completion)
            } else { completion?(false) }
        } catch DocumentError.encodingFailed(let enc) {
            rollbackCleanupsIfNeeded()
            let alert = NSAlert()
            alert.messageText = "This document can’t be saved as \(enc.rawValue)."
            alert.informativeText = "Save it using UTF-8 instead?"
            alert.addButton(withTitle: "Save as UTF-8")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                doc.encoding = .utf8
                write(doc, to: target, replacingExternalChanges: replacingExternalChanges, completion: completion)
            } else { completion?(false) }
        } catch {
            rollbackCleanupsIfNeeded()
            showError(error)
            completion?(false)
        }
        updateStatusBar()
    }

    private static func autosaveProblem(_ error: Error) -> String {
        switch error {
        case DocumentError.modifiedOnDisk: return "it changed on disk."
        case DocumentError.encodingFailed: return "its encoding can’t hold the text."
        default: return error.localizedDescription
        }
    }

    func saveAs(_ doc: Document, completion: ((Bool) -> Void)? = nil) {
        guard let window else { completion?(false); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = doc.url?.lastPathComponent ?? (doc.displayName.hasPrefix("Untitled") ? "untitled.txt" : doc.displayName)
        panel.directoryURL = doc.url?.deletingLastPathComponent() ?? folderURL
        panel.canCreateDirectories = true
        panel.showsTagField = false
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { completion?(false); return }
            self.write(doc, to: url, completion: completion)
        }
    }

    // MARK: External changes

    func windowDidBecomeKey(_ notification: Notification) {
        (window as? TovriWindow)?.positionTrafficLights()
        checkExternalChanges()
        refreshGitStatus()
        if Settings.shared.gitGutter { allOpenDocuments().forEach { $0.refreshGitBaseline() } }
    }

    func windowDidResize(_ notification: Notification) { (window as? TovriWindow)?.positionTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) {
        rootView.needsLayout = true
        (window as? TovriWindow)?.positionTrafficLights()
    }
    func windowDidEnterFullScreen(_ notification: Notification) { rootView.needsLayout = true }

    private var diskPrompts = Set<ObjectIdentifier>()

    func checkExternalChanges() {
        for doc in allOpenDocuments() { handleDiskChange(doc) }
    }

    /// Clean documents reload silently; documents with unsaved edits ask first (as a sheet).
    func handleDiskChange(_ doc: Document) {
        switch doc.checkDiskStatus() {
        case .modified:
            if !doc.isDirty {
                if reloadPreservingViews(doc) {
                    statusBar.flash("Reloaded “\(doc.displayName)” (changed on disk)")
                }
            } else {
                promptForDiskChange(doc)
            }
        case .deleted:
            doc.markDeletedOnDisk()
        case .unchanged:
            break
        }
        groups.forEach { $0.refreshTabBar() }
    }

    /// A caret parked at the end of a growing file (a log, an agent's output) follows new lines.
    @discardableResult
    func reloadPreservingViews(_ doc: Document) -> Bool {
        let oldLength = doc.length
        let saved = editors(for: doc).map { e -> (EditorView, NSRange, CGPoint, Bool) in
            let endVisible = e.textView.visibleRect.intersects(e.textView.caretRect(at: oldLength))
            return (e, e.textView.selectedRange(), e.scrollPosition, endVisible)
        }
        do { try doc.reload() } catch { return false }
        for (e, s, p, endVisible) in saved {
            let len = doc.length
            let follow = s.length == 0 && s.location >= oldLength && len > oldLength
            if follow {
                e.textView.setAllSelections([NSRange(location: len, length: 0)], scroll: false)
            } else {
                let loc = min(s.location, len)
                e.textView.setAllSelections([NSRange(location: loc, length: min(s.length, len - loc))], scroll: false)
            }
            e.scrollPosition = p
            if follow && endVisible && len > 0 {
                e.layoutManager.ensureLayout(forCharacterRange: NSRange(location: len - 1, length: 1))
                e.textView.scrollRangeToVisible(NSRange(location: len, length: 0))
            }
        }
        return true
    }

    // MARK: Printing

    @objc func printActiveDocument(_ sender: Any?) {
        guard let e = activeEditor, let window else { NSSound.beep(); return }
        if e.previewMode == .off && e.document.lines.count > 20_000 {
            let alert = NSAlert()
            alert.messageText = "Print \(e.document.lines.count.formatted()) lines?"
            alert.informativeText = "This document is long. Preparing it can take a while and it may print hundreds of pages."
            alert.addButton(withTitle: "Print")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        for side in [\NSPrintInfo.leftMargin, \.rightMargin, \.topMargin, \.bottomMargin] { info[keyPath: side] = 40 }
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        let op: NSPrintOperation
        if e.previewMode != .off, let preview = e.preview {
            op = preview.printOperation(with: info)
        } else {
            let width = info.paperSize.width - info.leftMargin - info.rightMargin
            op = NSPrintOperation(view: PrintableText.view(for: e.document, width: width), printInfo: info)
        }
        op.jobTitle = e.document.displayName
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    private func promptForDiskChange(_ doc: Document) {
        let key = ObjectIdentifier(doc)
        guard !diskPrompts.contains(key), let window else { return }
        if window.attachedSheet != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, weak doc] in
                if let doc { self?.promptForDiskChange(doc) }
            }
            return
        }
        diskPrompts.insert(key)
        if let (g, i) = locate(doc) { activate(group: g); g.select(i, focus: false) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(doc.displayName)” was changed by another application."
        alert.informativeText = "You have unsaved changes in Tovri. Keep your version, or discard it and load the file from disk?"
        alert.addButton(withTitle: "Keep My Changes")
        alert.addButton(withTitle: "Reload from Disk")
        alert.beginSheetModal(for: window) { [weak self] resp in
            self?.diskPrompts.remove(key)
            if resp == .alertSecondButtonReturn { self?.reloadPreservingViews(doc) } else { doc.acknowledgeDiskVersion() }
            self?.groups.forEach { $0.refreshTabBar() }
        }
    }

    private func editors(for doc: Document) -> [EditorView] {
        allGroupsTabs().compactMap { $0.document === doc ? $0.editor : nil }
    }

    // MARK: Tabs navigation

    // NSWindow's own selectNextTab(_:) and selectPreviousTab(_:), for native window tabs, would
    // take these first and grey them out, so the names differ.
    @objc func selectNextTabCommand(_ sender: Any?) {
        let g = activeGroup
        guard !g.tabs.isEmpty else { return }
        g.select((g.selectedIndex + 1) % g.tabs.count)
    }

    @objc func selectPreviousTabCommand(_ sender: Any?) {
        let g = activeGroup
        guard !g.tabs.isEmpty else { return }
        g.select((g.selectedIndex - 1 + g.tabs.count) % g.tabs.count)
    }

    @objc func selectTabByNumber(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        let g = activeGroup
        guard !g.tabs.isEmpty else { return }
        g.select(item.tag >= 9 ? g.tabs.count - 1 : min(item.tag - 1, g.tabs.count - 1))
    }

    @objc func moveTabLeft(_ sender: Any?) {
        let g = activeGroup
        guard g.selectedIndex > 0 else { return }
        g.moveTab(from: g.selectedIndex, to: g.selectedIndex - 1)
    }

    @objc func moveTabRight(_ sender: Any?) {
        let g = activeGroup
        guard g.selectedIndex >= 0, g.selectedIndex < g.tabs.count - 1 else { return }
        g.moveTab(from: g.selectedIndex, to: g.selectedIndex + 1)
    }

    func tabMenu(group: EditorGroup, index: Int) -> NSMenu? {
        group.select(index)
        activate(group: group)
        let m = NSMenu()
        m.addItem(withTitle: "Close", action: #selector(closeTabCommand(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Close Other Tabs", action: #selector(closeOtherTabs(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Close Tabs to the Right", action: #selector(closeTabsToRight(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Close Saved Tabs", action: #selector(closeSavedTabs(_:)), keyEquivalent: "")
        m.addItem(.separator())
        if groups.count > 1 { m.addItem(withTitle: "Move to Next Group", action: #selector(moveTabToNextGroup(_:)), keyEquivalent: "") }
        m.addItem(withTitle: "Split to New Column", action: #selector(splitTabRight(_:)), keyEquivalent: "")
        if group.tabs[index].document.url != nil {
            m.addItem(.separator())
            m.addItem(withTitle: "Copy Path", action: #selector(copyFilePath(_:)), keyEquivalent: "")
            m.addItem(withTitle: "Copy Relative Path", action: #selector(copyRelativePath(_:)), keyEquivalent: "")
            m.addItem(withTitle: "Reveal in Finder", action: #selector(revealInFinder(_:)), keyEquivalent: "")
            m.addItem(withTitle: "Reveal in Sidebar", action: #selector(revealInSidebar(_:)), keyEquivalent: "")
        }
        m.items.forEach { $0.target = self }
        return m
    }

    // MARK: Layout commands

    @objc func layoutSingle(_ sender: Any?) { setLayout(.single) }
    @objc func layoutColumns2(_ sender: Any?) { setLayout(.columns2) }
    @objc func layoutColumns3(_ sender: Any?) { setLayout(.columns3) }
    @objc func layoutRows2(_ sender: Any?) { setLayout(.rows2) }

    @objc func focusGroupByNumber(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        let i = item.tag - 1
        guard i >= 0 && i < groups.count else { return }
        activeGroupIndex = i
        updateGroupFocus()
        activeEditor?.focus()
    }

    @objc func moveTabToNextGroup(_ sender: Any?) {
        if groups.count == 1 { setLayout(.columns2) }
        let from = activeGroup
        let to = groups[(activeGroupIndex + 1) % groups.count]
        moveActiveTab(from: from, to: to)
    }

    @objc func splitTabRight(_ sender: Any?) {
        guard let doc = activeDocument else { return }
        if groups.count == 1 { setLayout(.columns2) }
        let to = groups[(activeGroupIndex + 1) % groups.count]
        let sel = activeEditor?.textView.selectedRange()
        if let i = to.index(of: doc) { to.select(i) } else {
            let t = to.add(doc, select: false)
            t.pendingSelection = sel
            to.select(to.index(of: doc) ?? 0)
        }
        activate(group: to)
    }

    private func moveActiveTab(from: EditorGroup, to: EditorGroup) {
        guard from !== to, from.selectedIndex >= 0 else { return }
        guard let tab = from.detachTab(at: from.selectedIndex) else { return }
        if let i = to.index(of: tab.document) {
            tab.close()
            to.select(i)
        } else {
            to.insertTab(tab, select: true)
        }
        activate(group: to)
    }

    // MARK: Sidebar

    /// Not named `toggleSidebar(_:)`: NSWindow implements that for split view sidebars, and as the
    /// window comes before its controller in the responder chain, it would grey out View → Sidebar.
    @objc func toggleSidebarCommand(_ sender: Any?) {
        if folderURL == nil {
            sidebarForcedOpen.toggle()
            if sidebarForcedOpen { _ = sidebar }
        } else {
            sidebarVisible.toggle()
            Settings.shared.sidebarVisible = sidebarVisible
        }
        rootView.needsLayout = true
    }

    @objc func focusSidebar(_ sender: Any?) {
        if !isSidebarShown { toggleSidebarCommand(nil) }
        sidebar.focusTree()
    }

    @objc func revealInSidebar(_ sender: Any?) {
        guard let url = activeDocument?.url else { return }
        if !isSidebarShown { toggleSidebarCommand(nil) }
        sidebar.reveal(url)
    }

    @objc func closeFolder(_ sender: Any?) { setFolder(nil) }

    func sidebar(_ sidebar: SidebarView, open url: URL, focusEditor: Bool) {
        open(url: url, focus: focusEditor)
        if !focusEditor { sidebar.focusTree() }
    }

    func sidebar(_ sidebar: SidebarView, quickLook url: URL) {
        quickLook(url)
    }

    func sidebar(_ sidebar: SidebarView, openAsText url: URL) {
        open(url: url, asText: true)
    }

    func sidebarRequestsOpenFolder(_ sidebar: SidebarView) {
        (NSApp.delegate as? AppDelegate)?.openFolderPanel(for: self)
    }

    func sidebar(_ sidebar: SidebarView, findInFolder url: URL) {
        findInFilesPanel.show(folder: url)
    }

    func sidebar(_ sidebar: SidebarView, didMove from: URL, to: URL) {
        let fromPath = from.standardizedFileURL.path
        let controllers = (NSApp.delegate as? AppDelegate)?.controllers ?? [self]
        // A renamed folder moves every open file inside it, including files shown in other windows.
        var seen = Set<ObjectIdentifier>()
        for doc in controllers.flatMap({ $0.allOpenDocuments() }) where seen.insert(ObjectIdentifier(doc)).inserted {
            guard let path = doc.url?.standardizedFileURL.path else { continue }
            if path == fromPath {
                doc.fileDidMove(to: to)
            } else if path.hasPrefix(fromPath + "/") {
                doc.fileDidMove(to: to.appendingPathComponent(String(path.dropFirst(fromPath.count + 1))))
            }
        }
        controllers.forEach { c in c.groups.forEach { $0.refreshTabBar() } }
    }

    // MARK: File info commands

    @objc func revealInFinder(_ sender: Any?) {
        guard let url = activeDocument?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func copyFilePath(_ sender: Any?) {
        guard let url = activeDocument?.url else { return }
        AppRuntime.pasteboard.clearContents()
        AppRuntime.pasteboard.setString(url.path, forType: .string)
    }

    @objc func copyRelativePath(_ sender: Any?) {
        guard let url = activeDocument?.url else { return }
        let s = pathInFolder(url) ?? url.lastPathComponent
        AppRuntime.pasteboard.clearContents()
        AppRuntime.pasteboard.setString(s, forType: .string)
    }

    /// `url`'s path inside the open folder, also for a file opened through a symlink to it.
    func pathInFolder(_ url: URL) -> String? {
        guard let root = folderURL?.path else { return nil }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let path = url.standardizedFileURL.path
        if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        let real = url.realPathURL.path
        return real.hasPrefix(prefix) ? String(real.dropFirst(prefix.count)) : nil
    }

    // MARK: Find

    @objc func showFind(_ sender: Any?) { activeEditor?.showFindBar(replace: false) }
    @objc func showReplace(_ sender: Any?) { activeEditor?.showFindBar(replace: true) }
    @objc func findNextMatch(_ sender: Any?) { activeEditor?.findNext(forward: true) }
    @objc func findPreviousMatch(_ sender: Any?) { activeEditor?.findNext(forward: false) }
    @objc func useSelectionForFindCommand(_ sender: Any?) { activeEditor?.useSelectionForFind() }
    @objc func showFindInFiles(_ sender: Any?) { findInFilesPanel.show(folder: nil) }
    @objc func showReplaceInFiles(_ sender: Any?) { findInFilesPanel.show(folder: nil, replace: true) }

    /// The search shown in the Find Results tab, used when a result is opened.
    private struct FindInFilesSearch {
        weak var results: Document?
        let regex: NSRegularExpression?
    }
    private var lastFindInFiles: FindInFilesSearch?

    func runFindInFiles(_ options: FileSearcher.Options) {
        searcher?.cancel()
        let s = FileSearcher()
        searcher = s
        var options = options
        let openInputs = openSearchInputs(under: options.root)
        options.unsaved = openInputs.unsaved
        options.languages = openInputs.languages
        statusBar.message = "Searching for “\(options.query)”…"
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self, options] in
            let result = s.run(options)
            let text = result.map { FileSearcher.report($0, for: options, elapsed: Date().timeIntervalSince(started)) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searcher === s else { return }
                self.searcher = nil
                self.statusBar.message = nil
                guard let text else {
                    if !s.isCancelled { NSSound.beep() }
                    return
                }
                let st = FindState()
                st.regex = options.regex
                st.caseSensitive = options.caseSensitive
                st.wholeWord = options.wholeWord
                let re = st.makeRegex(query: options.query)
                let doc = self.showFindResults(text, highlight: re)
                self.lastFindInFiles = FindInFilesSearch(results: doc, regex: re)
            }
        }
    }

    /// Open documents inside `root`, by path relative to it, so Find in Files searches unsaved
    /// buffer text and uses each open document's active language for Whole Word matching.
    func openSearchInputs(under root: URL) -> (unsaved: [String: String], languages: [String: Language]) {
        var unsaved: [String: String] = [:]
        var languages: [String: Language] = [:]
        let rootPath = root.realPathURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let docs = (NSApp.delegate as? AppDelegate)?.controllers.flatMap({ $0.allOpenDocuments() }) ?? allOpenDocuments()
        for d in docs where !d.isTransient {
            guard let path = d.url?.realPathURL.path, path.hasPrefix(prefix) else { continue }
            let rel = String(path.dropFirst(prefix.count))
            languages[rel] = d.language
            if d.isDirty, unsaved[rel] == nil {
                unsaved[rel] = d.string.copy() as? String
            }
        }
        return (unsaved, languages)
    }

    @discardableResult
    func showFindResults(_ text: String, highlight re: NSRegularExpression?) -> Document {
        var shown: Document?
        for g in groups {
            if let i = g.tabs.firstIndex(where: { $0.document.isFindResults }) {
                g.tabs[i].document.replaceAllContent(text)
                activate(group: g)
                g.select(i)
                shown = g.tabs[i].document
                break
            }
        }
        let doc: Document
        if let shown {
            doc = shown
        } else {
            doc = Document(text: text, name: "Find Results", language: LanguageRegistry.shared.findResults)
            doc.isReadOnly = true
            doc.isTransient = true
            activeGroup.add(doc)
        }
        activeEditor?.goTo(line: 1)
        if let re { activeEditor?.highlightFindResults(re) }
        return doc
    }

    // MARK: Palette

    @objc func gotoAnything(_ sender: Any?) { palette.show(mode: .files) }
    @objc func commandPalette(_ sender: Any?) { palette.show(mode: .commands) }
    @objc func gotoSymbol(_ sender: Any?) { palette.show(mode: .files, initial: "@") }
    @objc func gotoLine(_ sender: Any?) { palette.show(mode: .files, initial: ":") }

    @objc func gotoBookmark(_ sender: Any?) {
        guard let e = activeEditor else { return }
        let doc = e.document
        guard !doc.bookmarks.isEmpty else { statusBar.flash("No bookmarks in “\(doc.displayName)”. Press ⌘F2 to bookmark a line."); return }
        let caretLine = doc.lines.line(containing: e.textView.selectedRange().location)
        let marked = doc.bookmarks.lines
        let items = marked.map { line -> PaletteItem in
            let r = doc.lines.range(of: line, textLength: doc.length)
            let text = doc.string.substring(with: NSRange(location: r.location, length: min(r.length, 200))).trimmingCharacters(in: .whitespaces)
            let preview = { [weak e] () -> Void in e?.goTo(line: line + 1) }
            return PaletteItem(title: text.isEmpty ? "Empty line" : text, detail: "line \(line + 1)", icon: "bookmark",
                               preview: preview) { [weak e] in preview(); e?.focus() }
        }
        palette.showList(placeholder: "Go to bookmark", items: items, selectedIndex: marked.firstIndex { $0 >= caretLine } ?? 0, label: "Bookmarks")
    }

    @objc func showSyntaxPicker(_ sender: Any?) {
        guard let doc = activeDocument else { return }
        let all = LanguageRegistry.shared.all
        let items = all.map { lang in
            PaletteItem(title: lang.name, detail: lang.extensions.prefix(4).map { "." + $0 }.joined(separator: " "),
                        icon: lang === doc.language ? "checkmark" : nil) { [weak doc] in doc?.setLanguage(lang) }
        }
        palette.showList(placeholder: "Set syntax", items: items, selectedIndex: all.firstIndex { $0 === doc.language } ?? 0, label: "Syntax")
    }

    @objc func showThemePicker(_ sender: Any?) {
        let tm = ThemeManager.shared
        let current = tm.current
        let items = tm.themes.map { t in
            PaletteItem(title: t.name, detail: t.isDark ? "dark" : "light", icon: t === current ? "checkmark" : nil,
                        preview: { tm.preview(t) }) {
                tm.preview(nil)
                Settings.shared.followSystemAppearance = false
                Settings.shared.theme = t.name
            }
        }
        palette.showList(placeholder: "Select theme", items: items, selectedIndex: tm.themes.firstIndex { $0 === current } ?? 0,
                         label: "Themes", tip: "Themes preview as you move") {
            tm.preview(nil)
        }
    }

    func paletteCommands() -> [PaletteItem] {
        guard let main = NSApp.mainMenu else { return [] }
        var out: [PaletteItem] = []
        func walk(_ menu: NSMenu, prefix: String) {
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if let sub = item.submenu {
                    // Syntax and Theme get their own "Set Syntax:" and "Theme:" entries below.
                    if ["Open Recent", "Services", "Window", "Syntax", "Theme"].contains(item.title) { continue }
                    walk(sub, prefix: menu === main ? item.title : prefix)
                    continue
                }
                guard let action = item.action, !item.title.isEmpty else { continue }
                if menu.title == "Window" && item.target is NSWindow { continue }
                guard paletteCanRun(item) else { continue }
                let target = item.target
                let title = prefix.isEmpty ? item.title : "\(prefix): \(item.title)"
                out.append(PaletteItem(title: title, shortcut: MainWindowController.shortcutString(item)) { [weak self] in
                    self?.activeEditor?.focus()
                    NSApp.sendAction(action, to: target, from: item)
                })
            }
        }
        for top in main.items {
            guard let sub = top.submenu else { continue }
            if top === main.items.first { walk(sub, prefix: "Tovri"); continue }
            walk(sub, prefix: top.title)
        }
        if activeDocument != nil {
            for lang in LanguageRegistry.shared.all {
                out.append(PaletteItem(title: "Set Syntax: \(lang.name)") { [weak self] in self?.activeDocument?.setLanguage(lang) })
            }
        }
        for t in ThemeManager.shared.themes {
            out.append(PaletteItem(title: "Theme: \(t.name)") {
                Settings.shared.followSystemAppearance = false
                Settings.shared.theme = t.name
            })
        }
        return out
    }

    /// Whether the menu would enable `item` with the editor focused, so the palette only lists
    /// commands that do something. The chain starts at the editor, not the palette's own field,
    /// because the palette focuses the editor again before it runs a command.
    func paletteCanRun(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        var target: AnyObject?
        if let t = item.target {
            target = t.responds(to: action) ? t : nil
        } else {
            var r: NSResponder? = activeEditor?.textView ?? window
            while let x = r, target == nil {
                if x.responds(to: action) { target = x }
                r = x.nextResponder
            }
            if target == nil, responds(to: action) { target = self }
            if target == nil, let d = NSApp.delegate, d.responds(to: action) { target = d }
            if target == nil, NSApp.responds(to: action) { target = NSApp }
        }
        guard let target else { return false }
        if let v = target as? NSMenuItemValidation { return v.validateMenuItem(item) }
        if let v = target as? NSUserInterfaceValidations { return v.validateUserInterfaceItem(item) }
        return true
    }

    static func shortcutString(_ item: NSMenuItem) -> String {
        KeyShortcut(item: item)?.display ?? ""
    }

    // MARK: Symbols across the project

    /// Symbols from the project folder plus open documents; unsaved documents override their
    /// file on disk. `completion` runs on the main thread once the index matches the disk.
    func loadWorkspaceSymbols(_ completion: @escaping ([WorkspaceSymbol]) -> Void) {
        if let index = projectIndex, index.isBuilding, index.entries.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.loadWorkspaceSymbols(completion) }
            return
        }
        let assemble = { [weak self] () -> [WorkspaceSymbol] in
            guard let self else { return [] }
            let root = self.folderURL?.standardizedFileURL
            var out: [WorkspaceSymbol] = []
            var overridden = Set<String>()
            for d in self.allOpenDocuments() {
                let path = d.url?.standardizedFileURL.path
                let rel = d.url.flatMap { self.pathInFolder($0) }
                if rel != nil && !d.isDirty { continue }
                if let rel { overridden.insert(rel) }
                let shown = rel ?? path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? d.displayName
                for s in d.symbols() {
                    out.append(WorkspaceSymbol(name: s.name, units: Array(s.name.utf16), target: .document(.init(d), s.range),
                                               line: s.line, column: s.range.location - d.lines.start(of: s.line), displayPath: shown))
                }
            }
            if let root, let index = self.symbolIndex, index.root == root {
                out.reserveCapacity(out.count + index.symbols.count)
                for s in index.symbols where !overridden.contains(s.path) {
                    out.append(WorkspaceSymbol(name: s.name, units: s.units, target: .file(root: root, relativePath: s.path),
                                               line: s.line, column: s.column, displayPath: s.path))
                }
            }
            return out
        }
        guard let root = folderURL?.standardizedFileURL, let index = projectIndex else { completion(assemble()); return }
        if symbolIndex?.root != root { symbolIndex = ProjectSymbolIndex(root: root) }
        symbolIndex?.refresh(files: index.entries.map(\.relativePath)) {
            completion(Perf.measure("assemble symbols", threshold: 8) { assemble() })
        }
    }

    @objc func gotoSymbolInProject(_ sender: Any?) { palette.show(mode: .projectSymbols) }

    // MARK: Changes since the last commit

    private func flashNoChanges(_ doc: Document?) {
        if let label = activeEditor?.comparisonLabel, activeEditor?.document === doc {
            statusBar.flash("No changes compared with \(label)")
            return
        }
        guard Settings.shared.gitGutter else {
            statusBar.flash(Settings.shared.gitEnabled ? "Changes in the editor are turned off in Settings → Git" : "Git is turned off in Settings → Git")
            return
        }
        guard let doc, doc.url != nil else { statusBar.flash("Save the file to compare it with Git"); return }
        statusBar.flash(doc.hasGitBaseline ? "No changes since the last commit" : "“\(doc.displayName)” isn’t tracked by Git")
    }

    @objc func nextChange(_ sender: Any?) {
        if activeEditor?.gotoChange(forward: true) != true { flashNoChanges(activeDocument) }
    }

    @objc func previousChange(_ sender: Any?) {
        if activeEditor?.gotoChange(forward: false) != true { flashNoChanges(activeDocument) }
    }

    @objc func revertChange(_ sender: Any?) {
        guard let e = activeEditor else { return }
        guard let h = e.gitHunkAtCaret else { NSSound.beep(); return }
        e.revertGitChange(h)
    }

    /// Shows, in the editor, what changed since the last commit: removed lines struck through
    /// above the lines that replaced them, and added or changed lines tinted.
    @objc func compareWithLastCommit(_ sender: Any?) {
        guard let e = activeEditor, !e.document.isTransient else { NSSound.beep(); return }
        if e.isComparing && e.comparisonSource == nil { e.setComparing(false); return }
        guard Settings.shared.gitGutter, e.document.hasGitBaseline, e.setComparing(true), let d = e.inlineDiff else {
            flashNoChanges(e.document)
            return
        }
        statusBar.flash(d.isEmpty ? "No changes since the last commit. Edits show here as you type."
                                  : "Comparing “\(e.document.displayName)” with the last commit: +\(d.added) −\(d.deleted)")
    }

    /// Opens a read-only unified diff of the active file, including unsaved edits, against HEAD.
    @objc func showChangesAsPatch(_ sender: Any?) {
        guard let doc = activeDocument, !doc.isTransient else { NSSound.beep(); return }
        guard Settings.shared.gitGutter else { flashNoChanges(doc); return }
        guard let diff = doc.unifiedDiffAgainstHead(), !diff.isEmpty else { flashNoChanges(doc); return }
        let name = "\(doc.displayName) — Changes"
        observeChangesSources()
        for g in groups {
            if let i = g.tabs.firstIndex(where: { $0.document.changesSource === doc }) {
                g.tabs[i].document.replaceAllContent(diff)
                activate(group: g)
                g.select(i)
                return
            }
        }
        let lang = LanguageRegistry.shared.language(id: "diff") ?? LanguageRegistry.shared.plain
        let changes = Document(text: diff, name: name, language: lang)
        changes.isReadOnly = true
        changes.isTransient = true
        changes.changesSource = doc
        activeGroup.add(changes)
    }

    private var changesObserver: NSObjectProtocol?
    private var observingChangesSources: Bool { changesObserver != nil }

    /// Keeps open Changes tabs current as their files are edited, saved or reloaded.
    private func observeChangesSources() {
        guard !observingChangesSources else { return }
        changesObserver = NotificationCenter.default.addObserver(forName: .documentStateDidChange, object: nil, queue: .main) { [weak self] note in
            guard let self, let source = note.object as? Document else { return }
            for tab in self.allGroupsTabs() where tab.document.changesSource === source {
                guard let diff = source.unifiedDiffAgainstHead() else { continue }
                let text = diff.isEmpty ? "No changes since the last commit.\n" : diff
                if tab.document.string as String != text { tab.document.replaceAllContent(text) }
            }
        }
    }

    /// Lists files with uncommitted changes and how many lines each adds and removes, e.g.
    /// everything an AI agent just touched. Choosing one opens it at its first change.
    @objc func showChangedFiles(_ sender: Any?) {
        guard Settings.shared.gitEnabled else { statusBar.flash("Git is turned off in Settings → Git"); return }
        guard let base = folderURL ?? activeDocument?.url, let repo = GitRepository.find(for: base) else {
            statusBar.flash("Not in a Git repository")
            return
        }
        repo.changedFiles { [weak self] files in
            guard let self, Settings.shared.gitEnabled else { return }
            guard !files.isEmpty else { self.statusBar.flash("No uncommitted changes"); return }
            let theme = ThemeManager.shared.active
            let items = self.withLiveCounts(files, root: repo.root).map { f -> PaletteItem in
                let url = repo.root.appendingPathComponent(f.path)
                let counts = f.added.map { ($0, f.removed ?? 0) }
                var item = PaletteItem(title: f.path) { [weak self] in self?.openChangedFile(url, status: f.status) }
                item.image = FileIcons.image(forFileName: url.lastPathComponent, theme: theme, size: 14)
                item.trailing = MainWindowController.changeSummary(counts, status: f.status, theme: theme)
                return item
            }
            self.palette.showList(placeholder: "Changed files", items: items, label: "Changed Files",
                                  tip: files.count == 1 ? "1 file with uncommitted changes" : "\(files.count) files with uncommitted changes",
                                  tag: MainWindowController.changedFilesListTag)
        }
    }

    /// Open files with unsaved edits are counted from the editor, so the numbers match what's on screen.
    private func withLiveCounts(_ files: [GitRepository.ChangedFile], stagedPaths: Set<String>? = nil, root: URL) -> [GitRepository.ChangedFile] {
        var live: [String: (Int, Int)] = [:]
        for d in allOpenDocuments() where d.isDirty && d.hasGitBaseline {
            guard let path = d.url?.standardizedFileURL.resolvingSymlinksInPath().path else { continue }
            live[path] = d.gitDiff.hunks.reduce((0, 0)) { ($0.0 + $1.newCount, $0.1 + $1.oldLines.count) }
        }
        guard !live.isEmpty else { return files }
        // The editor counts against HEAD, which is what an unstaged change is counted against only
        // when nothing of the file is staged.
        let staged = stagedPaths ?? Set(files.filter(\.staged).map(\.path))
        return files.map { f in
            var f = f
            guard !f.staged, !staged.contains(f.path) else { return f }
            if let l = live[root.appendingPathComponent(f.path).standardizedFileURL.resolvingSymlinksInPath().path] { (f.added, f.removed) = l }
            return f
        }
    }

    // MARK: File history

    /// Lists the commits that changed the active file; choosing one compares the file with it.
    @objc func showFileHistory(_ sender: Any?) {
        guard Settings.shared.gitChangesAndHistory else {
            statusBar.flash("Turn on Git tab, file history and branches in Settings → Git")
            return
        }
        guard let e = activeEditor, let url = e.document.url else { statusBar.flash("Save the file to see its history"); return }
        showHistory(of: url, in: e)
    }

    private func showHistory(of url: URL, in editor: EditorView) {
        guard let repo = GitRepository.find(for: url) else { statusBar.flash("“\(url.lastPathComponent)” isn’t in a Git repository"); return }
        repo.history(of: url) { [weak self, weak editor] commits in
            guard let self, let editor, editor.document.url == url, Settings.shared.gitChangesAndHistory else { return }
            guard !commits.isEmpty else { self.statusBar.flash("“\(url.lastPathComponent)” has no commits yet"); return }
            let theme = ThemeManager.shared.active
            let when = RelativeDateTimeFormatter()
            when.unitsStyle = .full
            let now = Date()
            let items = commits.map { c -> PaletteItem in
                var item = PaletteItem(title: c.subject.isEmpty ? "(no message)" : c.subject,
                                       detail: "\(c.author) · \(when.localizedString(for: c.date, relativeTo: now))") { [weak self, weak editor] in
                    guard let self, let editor, editor.document.url == url else { return }
                    self.compare(editor, with: c, in: repo)
                }
                item.twoLine = true
                item.icon = "clock.arrow.circlepath"
                item.trailing = NSAttributedString(string: c.shortSHA, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: theme.chromeSecondary])
                return item
            }
            self.palette.showList(placeholder: "Search commits to “\(url.lastPathComponent)”", items: items, label: "File History",
                                  tip: "Choose a commit to compare the file with it", tag: MainWindowController.historyListTag)
        }
    }

    func compare(_ editor: EditorView, with c: GitRepository.Commit, in repo: GitRepository) {
        // The list may have stayed open while the feature was turned off.
        guard Settings.shared.gitChangesAndHistory else { return }
        let doc = editor.document
        repo.contents(of: c.path, at: c.sha) { [weak self, weak editor] data in
            guard let self, let editor, editor.document === doc, Settings.shared.gitChangesAndHistory else { return }
            guard let data else { self.statusBar.flash("Couldn’t read the file at \(c.shortSHA)"); return }
            let decoded = TextEncoding.decode(data, preferred: doc.encoding, preferUTF8IfValid: true)
            guard !decoded.isBinary else { self.statusBar.flash("The file at \(c.shortSHA) isn’t text"); return }
            let base = LineEnding.normalize(decoded.text, rawData: nil).0
            editor.compare(withBase: base, label: "\(c.shortSHA) “\(c.subject)”") { [weak self] d in
                self?.statusBar.flash(d.isEmpty ? "No changes since \(c.shortSHA)"
                                                : "Comparing with \(c.shortSHA) “\(c.subject)”: +\(d.added) −\(d.deleted). Press ⎋ to stop.")
            }
        }
    }

    // MARK: Sidebar changes

    func sidebarNeedsChanges(_ sidebar: SidebarView) { refreshGitStatus() }
    func sidebarChangesFilterDidChange(_ sidebar: SidebarView) {
        guard Settings.shared.gitChangesAndHistory, sidebar.isShowingChanges else { return }
        let active = sidebar.changesFilter
        if gitStatusPending {
            if pendingChangesFilter?.covers(active) != true {
                gitStatusRequestedAgain = true
            }
            return
        }
        if !sidebar.hasChanges(covering: active) {
            refreshGitStatus()
        }
    }
    func sidebarDidShowFiles(_ sidebar: SidebarView) {
        if sidebarGitNeedsFullRefresh { refreshGitStatus() }
    }

    func sidebar(_ sidebar: SidebarView, change: GitRepository.ChangedFile, action: SidebarChangeAction) {
        guard let folder = folderURL, let repo = GitRepository.find(for: folder) else { return }
        let url = repo.root.appendingPathComponent(change.path)
        switch action {
        case .open(let focus):
            openChangedFile(url, status: change.status, focus: focus)
        case .compare:
            guard change.status != .deleted, let doc = open(url: url), let e = activeEditor, e.document === doc else { return }
            if doc.hasGitBaseline { compareWithLastCommit(nil) } else { e.pendingCompare = true }
        case .history:
            guard change.status != .deleted, let doc = open(url: url), let e = activeEditor, e.document === doc else { return }
            showHistory(of: url, in: e)
        }
    }

    /// "+22 −3 M", colored like the gutter.
    static func changeSummary(_ counts: (Int, Int)?, status: GitFileStatus, theme: Theme) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let out = NSMutableAttributedString()
        if let (a, r) = counts {
            out.append(NSAttributedString(string: "+\(a)", attributes: [.font: font, .foregroundColor: theme.color(.inserted) ?? .systemGreen]))
            out.append(NSAttributedString(string: " −\(r)", attributes: [.font: font, .foregroundColor: theme.color(.deleted) ?? .systemRed]))
        }
        let color: NSColor
        switch status {
        case .added, .untracked: color = theme.color(.inserted) ?? .systemGreen
        case .deleted, .conflicted: color = theme.color(.deleted) ?? .systemRed
        default: color = theme.color(.changed) ?? .systemOrange
        }
        out.append(NSAttributedString(string: (out.length > 0 ? "  " : "") + status.letter,
                                      attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .bold), .foregroundColor: color]))
        return out
    }

    private func openChangedFile(_ url: URL, status: GitFileStatus, focus: Bool = true) {
        guard status != .deleted else { statusBar.flash("“\(url.lastPathComponent)” was deleted"); return }
        guard let doc = open(url: url, focus: focus), let e = activeEditor, e.document === doc else { return }
        if doc.gitDiff.hunks.isEmpty || !doc.isGitDiffCurrent {
            e.pendingFirstChange = true
        } else {
            e.gotoChange(forward: true, from: -1, showCard: false)
        }
    }

    @objc func gotoDefinition(_ sender: Any?) {
        guard let e = activeEditor else { return }
        let sel = e.textView.selectedRange()
        guard let r = sel.length > 0 ? sel : e.textView.wordRange(at: sel.location) else { NSSound.beep(); return }
        let word = e.document.string.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, word.utf16.count <= 200, !word.contains("\n") else { NSSound.beep(); return }
        let doc = e.document
        loadWorkspaceSymbols { [weak self] all in
            guard let self, self.activeEditor === e else { return }
            let matches = all.filter { $0.name == word || $0.name.hasSuffix("." + word) }
            let others = matches.filter { !$0.isDefinition(in: doc, at: r) }
            // Definitions in the current file first, then the rest in project order.
            let ordered = others.filter { $0.belongs(to: doc) } + others.filter { !$0.belongs(to: doc) }
            if ordered.isEmpty {
                if matches.isEmpty { self.palette.show(mode: .projectSymbols, initial: word) } else { NSSound.beep() }
                return
            }
            if ordered.count == 1 { self.jump(to: ordered[0]); return }
            let items = ordered.map { s in
                PaletteItem(title: s.name, detail: "\(s.displayPath):\(s.line + 1)", icon: "arrow.turn.down.right") { [weak self] in self?.jump(to: s) }
            }
            self.palette.showList(placeholder: "Definitions of \(word)", items: items, label: "Definitions")
        }
    }

    func jump(to symbol: WorkspaceSymbol) {
        switch symbol.target {
        case .document(let ref, let range):
            guard let d = ref.document else {
                // Closed since the list was made: open the file, if it has one, at the symbol's line.
                if let url = ref.url { open(url: url, line: symbol.line + 1, column: symbol.column + 1) } else { NSSound.beep() }
                return
            }
            recordHistory()
            if let (g, i) = locate(d) {
                activate(group: g)
                g.select(i)
            } else {
                activeGroup.add(d)
            }
            guard NSMaxRange(range) <= d.length else { return }
            activeEditor?.select(range)
        case .file(let root, let rel):
            guard open(url: root.appendingPathComponent(rel), line: symbol.line + 1, column: symbol.column + 1) != nil,
                  let ed = activeEditor else { return }
            let loc = ed.textView.selectedRange().location
            let len = symbol.units.count
            if loc + len <= ed.document.length, ed.document.string.substring(with: NSRange(location: loc, length: len)) == symbol.name {
                ed.select(NSRange(location: loc, length: len))
            }
        }
        activeEditor?.focus()
    }

    // MARK: History

    /// Set while Jump Back or Forward opens a point, which must not truncate the forward entries.
    private var isNavigatingHistory = false

    private func recordHistory() {
        guard !isNavigatingHistory, let e = activeEditor else { return }
        let point = HistoryPoint(e.document, e.textView.selectedRange().location)
        if historyIndex < history.count - 1 { history.removeLast(history.count - 1 - historyIndex) }
        if let last = history.last, last.doc === point.doc, abs(last.location - point.location) < 2 { return }
        history.append(point)
        if history.count > 100 { history.removeFirst() }
        historyIndex = history.count - 1
    }

    @objc func jumpBack(_ sender: Any?) {
        guard historyIndex >= 0, historyIndex < history.count else { NSSound.beep(); return }
        if historyIndex == history.count - 1, let e = activeEditor {
            history.append(HistoryPoint(e.document, e.textView.selectedRange().location))
        }
        go(to: history[historyIndex])
        historyIndex -= 1
    }

    @objc func jumpForward(_ sender: Any?) {
        guard historyIndex + 2 < history.count else { NSSound.beep(); return }
        historyIndex += 1
        go(to: history[historyIndex + 1])
    }

    private func go(to point: HistoryPoint) {
        isNavigatingHistory = true
        defer { isNavigatingHistory = false }
        if let doc = point.doc {
            if let (g, i) = locate(doc) {
                activate(group: g)
                g.select(i)
            } else {
                activeGroup.add(doc)
            }
        } else if let url = point.url {
            guard open(url: url) != nil else { return }
        } else {
            NSSound.beep()
            return
        }
        guard let e = activeEditor else { return }
        e.select(NSRange(location: min(point.location, e.document.length), length: 0))
    }

    // MARK: View toggles

    @objc func toggleWordWrap(_ sender: Any?) { activeEditor?.toggleWordWrap() }
    @objc func toggleMarkdownPreview(_ sender: Any?) { activeEditor?.toggleMarkdownPreview() }
    @objc func toggleMarkdownPreviewSplit(_ sender: Any?) { activeEditor?.toggleMarkdownPreviewSplit() }
    @objc func toggleMinimap(_ sender: Any?) { Settings.shared.showMinimap.toggle() }
    @objc func toggleLineNumbers(_ sender: Any?) { Settings.shared.showLineNumbers.toggle() }
    @objc func toggleIndentGuides(_ sender: Any?) { Settings.shared.showIndentGuides.toggle() }
    @objc func toggleInvisibles(_ sender: Any?) { Settings.shared.showInvisibles.toggle() }
    @objc func toggleStatusBar(_ sender: Any?) { Settings.shared.showStatusBar.toggle() }
    @objc func increaseFontSize(_ sender: Any?) { Settings.shared.fontSize += 1 }
    @objc func decreaseFontSize(_ sender: Any?) { Settings.shared.fontSize -= 1 }
    @objc func resetFontSize(_ sender: Any?) { Settings.shared.fontSize = 13 }

    @objc func setSyntaxFromMenu(_ sender: Any?) {
        guard let id = (sender as? NSMenuItem)?.representedObject as? String, let lang = LanguageRegistry.shared.language(id: id) else { return }
        activeDocument?.setLanguage(lang)
    }

    @objc func setThemeFromMenu(_ sender: Any?) {
        guard let name = (sender as? NSMenuItem)?.representedObject as? String else { return }
        Settings.shared.followSystemAppearance = false
        Settings.shared.theme = name
    }

    @objc func toggleFollowSystemAppearance(_ sender: Any?) {
        Settings.shared.followSystemAppearance.toggle()
    }

    // MARK: Status bar

    func statusBar(_ bar: StatusBarView, clicked item: StatusBarView.Item, at rect: NSRect) {
        switch item {
        case .changes: showChangedFiles(nil); return
        case .theme: showThemePicker(nil); return
        case .branch where bar.branchIsClickable: showBranches(nil); return
        default: break
        }
        guard let doc = activeDocument else { return }
        let menu = NSMenu()
        switch item {
        case .branch, .changes, .theme:
            return
        case .position:
            gotoLine(nil)
            return
        case .language:
            showSyntaxPicker(nil)
            return
        case .indentation:
            let spaces = NSMenuItem(title: "Indent Using Spaces", action: #selector(setIndentSpaces(_:)), keyEquivalent: "")
            spaces.state = doc.indentUsesTabs ? .off : .on
            let tabs = NSMenuItem(title: "Indent Using Tabs", action: #selector(setIndentTabs(_:)), keyEquivalent: "")
            tabs.state = doc.indentUsesTabs ? .on : .off
            menu.addItem(spaces)
            menu.addItem(tabs)
            menu.addItem(.separator())
            for w in [2, 3, 4, 8] {
                let i = NSMenuItem(title: "Width: \(w)", action: #selector(setIndentWidth(_:)), keyEquivalent: "")
                i.tag = w
                i.state = doc.indentWidth == w ? .on : .off
                menu.addItem(i)
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Convert Indentation to Spaces", action: #selector(EditorTextView.convertIndentationToSpaces(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Convert Indentation to Tabs", action: #selector(EditorTextView.convertIndentationToTabs(_:)), keyEquivalent: "")
        case .encoding:
            let header = NSMenuItem(title: "Save with Encoding", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for e in TextEncoding.allCases {
                let i = NSMenuItem(title: e.rawValue, action: #selector(setEncoding(_:)), keyEquivalent: "")
                i.representedObject = e.rawValue
                i.state = doc.encoding == e ? .on : .off
                menu.addItem(i)
            }
            if doc.url != nil {
                menu.addItem(.separator())
                let reopen = NSMenuItem(title: "Reopen with Encoding", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for e in TextEncoding.allCases {
                    let i = NSMenuItem(title: e.rawValue, action: #selector(reopenWithEncoding(_:)), keyEquivalent: "")
                    i.representedObject = e.rawValue
                    i.target = self
                    sub.addItem(i)
                }
                reopen.submenu = sub
                menu.addItem(reopen)
            }
        case .lineEnding:
            for le in LineEnding.allCases {
                let i = NSMenuItem(title: le.displayName, action: #selector(setLineEnding(_:)), keyEquivalent: "")
                i.representedObject = le.rawValue
                i.state = doc.lineEnding == le ? .on : .off
                menu.addItem(i)
            }
        }
        for i in menu.items where i.target == nil && i.action != nil && !NSStringFromSelector(i.action!).hasPrefix("convert") { i.target = self }
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.minY - 4), in: bar)
    }

    @objc private func setIndentSpaces(_ sender: Any?) { activeDocument.map { $0.setIndentation(tabs: false, width: $0.indentWidth) }; updateStatusBar() }
    @objc private func setIndentTabs(_ sender: Any?) { activeDocument.map { $0.setIndentation(tabs: true, width: $0.indentWidth) }; updateStatusBar() }
    @objc private func setIndentWidth(_ sender: NSMenuItem) {
        activeDocument.map { $0.setIndentation(tabs: $0.indentUsesTabs, width: sender.tag) }
        activeEditor?.applySettings()
        updateStatusBar()
    }

    @objc func setEncoding(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let e = TextEncoding(rawValue: raw), let doc = activeDocument else { return }
        guard !doc.isReadOnly else { NSSound.beep(); return }
        if !doc.setEncoding(e) {
            showError(DocumentError.encodingFailed(e))
        }
        updateStatusBar()
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let e = TextEncoding(rawValue: raw), let doc = activeDocument else { return }
        guard doc.isDirty, let window else { reopen(doc, encoding: e); return }
        // Reading the file again replaces the buffer and clears the undo history.
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reopen “\(doc.displayName)” using \(e.rawValue)?"
        alert.informativeText = "Tovri reads the file from disk again, so your unsaved changes will be lost. This can’t be undone."
        alert.addButton(withTitle: "Discard Changes and Reopen")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            self?.reopen(doc, encoding: e)
        }
    }

    private func reopen(_ doc: Document, encoding e: TextEncoding) {
        do { try doc.reload(encoding: e) } catch { showError(error) }
        updateStatusBar()
    }

    /// Changes the line endings as an unsaved edit; the file is written on the next save.
    @objc func setLineEnding(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let le = LineEnding(rawValue: raw), let doc = activeDocument,
              !doc.isReadOnly else { return }
        doc.setLineEnding(le)
        updateStatusBar()
    }

    // MARK: Help

    static func keyboardShortcutsText(for main: NSMenu) -> String {
        var text = "Tovri Keyboard Shortcuts\n========================\n\n"
        func walk(_ menu: NSMenu, depth: Int) {
            var rows: [(title: String, shortcuts: [String])] = []
            for item in menu.items where !item.isSeparatorItem {
                if let sub = item.submenu {
                    guard !item.isHidden else { continue }
                    if ["Open Recent", "Services", "Window", "Syntax", "Theme"].contains(item.title) { continue }
                    if !rows.isEmpty {
                        for r in rows {
                            text += "- " + r.title.padding(toLength: 44, withPad: " ", startingAt: 0) + r.shortcuts.joined(separator: " / ") + "\n"
                        }
                        rows = []
                        text += "\n"
                    }
                    let header = item.title
                    if depth == 0 { text += "## \(header)\n\n" } else { text += "### \(header)\n" }
                    walk(sub, depth: depth + 1)
                    text += "\n"
                    continue
                }
                if item.isHidden && !item.allowsKeyEquivalentWhenHidden { continue }
                // Hidden `⌘+` is only the shifted alias for `⌘=`.
                if item.isHidden && item.keyEquivalent == "+" { continue }
                let sc = MainWindowController.shortcutString(item)
                guard !sc.isEmpty else { continue }
                if let idx = rows.firstIndex(where: { $0.title == item.title }) {
                    if !rows[idx].shortcuts.contains(sc) { rows[idx].shortcuts.append(sc) }
                } else {
                    rows.append((item.title, [sc]))
                }
            }
            for r in rows {
                text += "- " + r.title.padding(toLength: 44, withPad: " ", startingAt: 0) + r.shortcuts.joined(separator: " / ") + "\n"
            }
        }
        walk(main, depth: 0)
        text += """
        ## Editor

        - Add caret                                   ⌘-Click
        - Column selection                            ⌥-Drag
        - Select line(s)                              Click/drag in gutter
        - Accept completion                           ↩ or ⇥
        - Collapse multiple selections                ⎋
        - Find: next / previous / select all          ↩ / ⇧↩ / ⌥↩

        """
        return text
    }

    @objc func showKeyboardShortcuts(_ sender: Any?) {
        guard let main = NSApp.mainMenu else { return }
        let text = MainWindowController.keyboardShortcutsText(for: main)
        let doc = Document(text: text, name: "Keyboard Shortcuts", language: LanguageRegistry.shared.language(id: "markdown") ?? LanguageRegistry.shared.plain)
        doc.isTransient = true
        doc.isReadOnly = true
        activeGroup.add(doc)
    }

    // MARK: Validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let enabled = validateComparisonItem(menuItem) { return enabled }
        let s = Settings.shared
        switch menuItem.action {
        case #selector(toggleSidebarCommand(_:)): menuItem.state = isSidebarShown ? .on : .off
        case #selector(toggleMinimap(_:)): menuItem.state = s.showMinimap ? .on : .off
        case #selector(toggleLineNumbers(_:)): menuItem.state = s.showLineNumbers ? .on : .off
        case #selector(toggleIndentGuides(_:)): menuItem.state = s.showIndentGuides ? .on : .off
        case #selector(toggleInvisibles(_:)): menuItem.state = s.showInvisibles ? .on : .off
        case #selector(toggleStatusBar(_:)): menuItem.state = s.showStatusBar ? .on : .off
        case #selector(toggleWordWrap(_:)):
            menuItem.state = activeEditor?.wordWrap == true ? .on : .off
            return activeEditor != nil
        case #selector(toggleFollowSystemAppearance(_:)): menuItem.state = s.followSystemAppearance ? .on : .off
        case #selector(setSyntaxFromMenu(_:)):
            menuItem.state = (menuItem.representedObject as? String) == activeDocument?.language.id ? .on : .off
            return activeDocument != nil
        case #selector(setThemeFromMenu(_:)):
            menuItem.state = (menuItem.representedObject as? String) == ThemeManager.shared.current.name ? .on : .off
        case #selector(layoutSingle(_:)): menuItem.state = layoutMode == .single ? .on : .off
        case #selector(layoutColumns2(_:)): menuItem.state = layoutMode == .columns2 ? .on : .off
        case #selector(layoutColumns3(_:)): menuItem.state = layoutMode == .columns3 ? .on : .off
        case #selector(layoutRows2(_:)): menuItem.state = layoutMode == .rows2 ? .on : .off
        case #selector(focusGroupByNumber(_:)): return menuItem.tag <= groups.count
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return activeDocument != nil && activeDocument?.isTransient == false
        case #selector(revertDocumentToSaved(_:)): return activeDocument?.url != nil && activeDocument?.isDirty == true
        case #selector(revealInFinder(_:)), #selector(copyFilePath(_:)), #selector(copyRelativePath(_:)), #selector(revealInSidebar(_:)):
            return activeDocument?.url != nil
        case #selector(closeFolder(_:)): return folderURL != nil
        case #selector(closeTabCommand(_:)):
            return palette.isVisible || findInFilesPanel.isVisible || !activeGroup.tabs.isEmpty || groups.count > 1 || folderURL == nil
        case #selector(closeOtherTabs(_:)): return activeGroup.tabs.count > 1
        case #selector(closeTabsToRight(_:)): return activeGroup.selectedIndex >= 0 && activeGroup.selectedIndex < activeGroup.tabs.count - 1
        case #selector(closeAllTabs(_:)): return groups.contains { !$0.tabs.isEmpty }
        case #selector(selectNextTabCommand(_:)), #selector(selectPreviousTabCommand(_:)), #selector(selectTabByNumber(_:)):
            return !activeGroup.tabs.isEmpty
        case #selector(jumpBack(_:)): return historyIndex >= 0 && historyIndex < history.count
        case #selector(jumpForward(_:)): return historyIndex + 2 < history.count
        case #selector(printActiveDocument(_:)), #selector(gotoBookmark(_:)): return activeEditor != nil
        case #selector(moveTabLeft(_:)): return activeGroup.selectedIndex > 0
        case #selector(moveTabRight(_:)): return activeGroup.selectedIndex >= 0 && activeGroup.selectedIndex < activeGroup.tabs.count - 1
        case #selector(moveTabToNextGroup(_:)), #selector(splitTabRight(_:)): return activeTab != nil
        case #selector(saveAllDocuments(_:)): return hasDirtyDocuments
        case #selector(revertChange(_:)): return activeEditor?.gitHunkAtCaret != nil
        case #selector(compareWithLastCommit(_:)):
            menuItem.state = (activeEditor?.isComparing == true && activeEditor?.comparisonSource == nil) ? .on : .off
            return s.gitGutter && activeDocument?.isTransient == false
        case #selector(nextChange(_:)), #selector(previousChange(_:)):
            return activeEditor.map { s.gitGutter || $0.comparisonLabel != nil } ?? false
        case #selector(showChangesAsPatch(_:)):
            return s.gitGutter && activeEditor != nil
        case #selector(showChangedFiles(_:)): return s.gitEnabled
        case #selector(undoReplaceInFiles(_:)): return replaceInFiles.canUndo
        case #selector(showFileHistory(_:)): return s.gitChangesAndHistory && activeDocument?.url != nil
        case #selector(showBranches(_:)): return s.gitChangesAndHistory && !gitBranch(for: activeDocument).isEmpty
        case #selector(reopenClosedTab(_:)): return closedTabs.last { FileManager.default.fileExists(atPath: $0.path) } != nil
        case #selector(toggleMarkdownPreview(_:)):
            menuItem.state = activeEditor?.previewMode == .full ? .on : .off
            return activeEditor?.isMarkdown == true
        case #selector(toggleMarkdownPreviewSplit(_:)):
            menuItem.state = activeEditor?.previewMode == .split ? .on : .off
            return activeEditor?.isMarkdown == true
        case #selector(showFind(_:)), #selector(showReplace(_:)), #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)),
             #selector(useSelectionForFindCommand(_:)), #selector(gotoSymbol(_:)), #selector(gotoLine(_:)), #selector(showSyntaxPicker(_:)),
             #selector(gotoDefinition(_:)):
            return activeEditor != nil
        default: break
        }
        return true
    }

    // MARK: Session

    func sessionState(includeUnsaved: Bool = true) -> WindowSession {
        let hotExit = Settings.shared.hotExit
        let recoveryOnly = includeUnsaved && !hotExit && !Settings.shared.restoreSession
        var gs: [GroupSession] = []
        for g in groups {
            var tabs: [TabSession] = []
            var selected = 0
            for t in g.tabs where !t.document.isTransient {
                let d = t.document
                if !includeUnsaved && (d.url == nil || d.isNewFile) { continue }
                if includeUnsaved && !hotExit && d.isDirty, let reference = d.recoveryReference {
                    var original = reference.committed
                    original.recovery = .retain(reference)
                    if t === g.activeTab { selected = tabs.count }
                    tabs.append(original)
                    continue
                }
                if recoveryOnly { continue }
                let buffer = includeUnsaved && hotExit && (d.isDirty || (d.url == nil && d.length > 0))
                    ? SessionStore.shared.bufferName(for: d) : nil
                if buffer == nil && d.url == nil && d.length == 0 { continue }
                let format = buffer == nil && d.url != nil && !d.isNewFile
                    ? d.savedFormat : (encoding: d.encoding, lineEnding: d.lineEnding, encodingWasDetected: d.encodingWasDetected)
                var ts = TabSession(path: d.url?.path, untitledName: d.url == nil ? d.displayName : nil, buffer: buffer,
                                    selection: t.editor?.textView.selectedRange().location ?? t.pendingSelection?.location ?? 0,
                                    selectionLength: t.editor?.textView.selectedRange().length ?? t.pendingSelection?.length ?? 0,
                                    scrollX: Double(t.editor?.scrollPosition.x ?? t.pendingScroll?.x ?? 0),
                                    scrollY: Double(t.editor?.scrollPosition.y ?? t.pendingScroll?.y ?? 0),
                                    language: d.languageWasSetManually ? d.language.id : nil,
                                    encoding: format.encoding.rawValue, lineEnding: format.lineEnding.rawValue)
                ts.isNewFile = d.isNewFile ? true : nil
                let anchor = t.editor?.textView.readingAnchor() ?? t.pendingAnchor
                ts.readingAnchor = anchor?.index
                ts.anchorOffset = anchor.map { Double($0.offset.y) }
                ts.documentID = d.backupSource.id.uuidString
                ts.editVersion = d.backupSource.version
                ts.encodingDetected = d.url != nil && format.encodingWasDetected ? true : nil
                ts.bookmarks = d.bookmarks.isEmpty ? nil : d.bookmarks.lines
                if let buffer {
                    ts.bufferIntegrity = SessionStore.shared.bufferIntegrity(for: d.id, named: buffer)
                    ts.diskStamp = d.lastReadDiskStamp
                    ts.diskFingerprint = d.lastReadDiskFingerprint
                    // Throttled large-buffer saves reuse an earlier written buffer; record its actual version.
                    if let src = SessionStore.backupSource(ofBufferNamed: buffer) { ts.editVersion = src.version }
                    if let reference = d.recoveryReference { ts.recovery = .replace(reference) }
                }
                if t === g.activeTab { selected = tabs.count }
                tabs.append(ts)
            }
            gs.append(GroupSession(tabs: tabs, selected: selected))
        }
        return WindowSession(frame: window.map { NSStringFromRect($0.frame) } ?? "", folder: folderURL?.path,
                             sidebarVisible: sidebarVisible, sidebarWidth: Double(sidebarWidth), layout: layoutMode.rawValue,
                             groups: gs, activeGroup: activeGroupIndex, fullScreen: window?.styleMask.contains(.fullScreen) ?? false,
                             deferred: recoveryOnly ? true : nil)
    }

    func restoreDeferredWindow(at index: Int) {
        let store = SessionStore.shared
        // Keep the original snapshot until restore has requeued any unreadable tabs.
        restore(store.deferredWindows[index])
        store.deferredWindows.remove(at: index)
    }

    func restore(_ s: WindowSession, preparingLargeTabs: Bool = false) {
        var unreadable: [TabSession] = []
        if !s.frame.isEmpty { window?.setFrame(NSRectFromString(s.frame), display: false) }
        sidebarVisible = s.sidebarVisible
        sidebarWidth = CGFloat(s.sidebarWidth)
        if let f = s.folder, FileManager.default.fileExists(atPath: f) { setFolder(URL(fileURLWithPath: f)) }
        sidebarVisible = s.sidebarVisible
        setLayout(LayoutMode(rawValue: s.layout) ?? .single)
        // A scroll offset applied before the split panes have their final widths
        // refers to a different set of wrapped lines.
        rootView.layoutSubtreeIfNeeded()
        for (gi, gsess) in s.groups.enumerated() where gi < groups.count {
            let g = groups[gi]
            var selected = 0
            for (index, t) in gsess.tabs.enumerated() {
                // Missing files and duplicate tabs don't take a slot in the restored group.
                if index == gsess.selected { selected = g.tabs.count }
                var doc: Document?
                let encoding = t.encoding.flatMap(TextEncoding.init(rawValue:))
                if let p = t.path {
                    let url = URL(fileURLWithPath: p)
                    if FileManager.default.fileExists(atPath: p) {
                        doc = try? DocumentRegistry.shared.open(url, encoding: t.encodingDetected == true ? nil : encoding)
                    } else if t.isNewFile == true || t.buffer != nil {
                        doc = Document(newFileAt: url)
                    }
                    if doc == nil && t.buffer == nil { continue }
                    if doc == nil { doc = Document() }
                } else {
                    doc = Document()
                    if let n = t.untitledName { doc?.restoreUntitledName(n) }
                }
                guard let d = doc else { continue }
                if let lid = t.language, let lang = LanguageRegistry.shared.language(id: lid) { d.setLanguage(lang) }
                // A file read from disk keeps the format it was decoded with, which may have changed
                // since the session was saved; the stored values are for documents without a file.
                if d.url == nil || d.isNewFile {
                    if let encoding { d.encoding = encoding }
                    if let le = t.lineEnding.flatMap(LineEnding.init(rawValue:)) { d.lineEnding = le }
                }
                var shown = d
                var recoveredText: String?
                if let b = t.buffer {
                    // Even a missing file can return. Open the fallback, but keep the original tab for retry.
                    do { recoveredText = try SessionStore.shared.readBuffer(named: b, expected: t.bufferIntegrity) }
                    catch { unreadable.append(t) }
                }
                if let text = recoveredText {
                    // Another restored window, or a window still open, may already hold this file.
                    switch d.restoreDecision(forBackup: text, from: t.backupSource) {
                    case .apply:
                        // A line ending changed without saving, recognizable while the file is the one the backup was taken from.
                        if d.url != nil, !d.isNewFile, let le = t.lineEnding.flatMap(LineEnding.init(rawValue:)),
                           d.matchesBackupDiskVersion(t.diskStamp, fingerprint: t.diskFingerprint) { d.lineEnding = le }
                        d.restoreBuffer(text, from: t.backupSource, diskStamp: t.diskStamp, diskFingerprint: t.diskFingerprint)
                        if t.path != nil && !FileManager.default.fileExists(atPath: t.path!) { d.markDirtyForRestoredBuffer() }
                        if d.isDirty { d.recoveryTab = t }
                    case .skip:
                        // A recently closed file may still be in the document registry.
                        if d.isDirty, d.backupSource == t.backupSource { d.recoveryTab = t }
                    case .keepSeparately:
                        let copy = Document()
                        copy.restoreUntitledName("\(d.displayName) (unsaved copy)")
                        copy.setLanguage(d.language, manual: false)
                        copy.encoding = d.encoding
                        copy.lineEnding = t.lineEnding.flatMap(LineEnding.init(rawValue:)) ?? d.lineEnding
                        copy.restoreBuffer(text)
                        var original = t
                        original.path = nil
                        original.untitledName = copy.displayName
                        copy.recoveryTab = original
                        shown = copy
                    }
                } else if t.buffer == nil, let source = t.backupSource {
                    // A disk fallback after a failed read hasn't applied the backup's version.
                    d.noteSessionSource(source)
                }
                if let marks = t.bookmarks, shown.bookmarks.isEmpty { shown.bookmarks.set(marks, lineCount: shown.lines.count) }
                if let existing = g.index(of: shown) {
                    if index == gsess.selected { selected = existing }
                    continue
                }
                let tab = g.add(shown, select: false)
                let start = min(max(0, t.selection), shown.length)
                tab.pendingSelection = NSRange(location: start, length: min(max(0, t.selectionLength), shown.length - start))
                tab.pendingScroll = CGPoint(x: t.scrollX, y: t.scrollY)
                if let index = t.readingAnchor, (0...shown.length).contains(index) {
                    tab.pendingAnchor = .init(index: index, offset: CGPoint(x: 0, y: t.anchorOffset ?? 0))
                }
            }
            if !g.tabs.isEmpty {
                let index = min(selected, g.tabs.count - 1)
                if preparingLargeTabs { g.restoreSelection(index) }
                else { g.select(index, focus: false) }
            }
        }
        activeGroupIndex = min(max(0, s.activeGroup), groups.count - 1)
        updateGroupFocus()
        if let view = activeGroup.restoringView {
            window?.initialFirstResponder = view
            window?.makeFirstResponder(view)
            if Perf.enabled { Perf.log("[perf] restore input focused=\(window?.firstResponder === view)") }
        }
        // Keep a reference so the next session save doesn't collect unreadable backups.
        if !unreadable.isEmpty {
            var retry = s
            retry.groups = [GroupSession(tabs: unreadable, selected: 0)]
            retry.activeGroup = 0
            retry.layout = LayoutMode.single.rawValue
            retry.deferred = true
            retry.folder = nil
            SessionStore.shared.deferredWindows.append(retry)
            statusBar.flash("Couldn't read a backup. Retry from File > Reopen Closed Window.")
        }
        rootView.needsLayout = true
        if s.fullScreen { DispatchQueue.main.async { self.window?.toggleFullScreen(nil) } }
    }

    // MARK: Errors

    func showError(_ error: Error) {
        guard let window else { NSAlert(error: error).runModal(); return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}
