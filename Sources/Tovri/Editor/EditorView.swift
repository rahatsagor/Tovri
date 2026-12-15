import AppKit

protocol EditorViewDelegate: AnyObject {
    func editorDidFocus(_ editor: EditorView)
    func editorSelectionDidChange(_ editor: EditorView)
    func editor(_ editor: EditorView, openFindResultPath path: String, line: Int)
    func editor(_ editor: EditorView, openFiles urls: [URL])
    func editorGitDiffDidChange(_ editor: EditorView)
    /// Something in a commit tab's overview was used: open a file, compare, or open the commit.
    func editor(_ editor: EditorView, commit: CommitOverviewModel, action: HistoryAction)
    func editor(_ editor: EditorView, openParent sha: String, of commit: CommitOverviewModel)
}

extension EditorViewDelegate {
    func editor(_ editor: EditorView, commit: CommitOverviewModel, action: HistoryAction) {}
    func editor(_ editor: EditorView, openParent sha: String, of commit: CommitOverviewModel) {}
}

/// One editing surface for a document: gutter, scrollable text view, minimap and find bar.
final class EditorView: NSView, NSTextViewDelegate, DocumentEditor {
    let document: Document
    let scrollView = EditorScrollView()
    let textView: EditorTextView
    let gutter = GutterView()
    let minimap = MinimapView()
    private let topShadow = ShadowView()
    let layoutManager = TovriLayoutManager()
    let textContainer: NSTextContainer
    private(set) var colorizer: Colorizer!
    private(set) var findBar: FindBar?
    weak var delegate: EditorViewDelegate?

    private var recolorScheduled = false
    private(set) var wordWrap = false
    private var wordWrapOverride: Bool?
    private var lastGutterWidth: CGFloat = 0
    private var isClosed = false

    override var isFlipped: Bool { true }

    init(document: Document) {
        self.document = document
        textContainer = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = 6
        layoutManager.addTextContainer(textContainer)
        textView = EditorTextView(document: document, frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: textContainer)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        scrollView.documentView = textView
        // The text arrives once the views are set up. Each step above asks the layout manager where
        // its text is, and with a document attached every answer costs a pass over its whole length.
        document.textStorage.addLayoutManager(layoutManager)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none

        textView.delegate = self
        textView.editor = self
        gutter.textView = textView
        minimap.textView = textView
        gutter.toolTip = "Click a line number to select the line, drag to select several. Click an arrow to fold or unfold a block. Click a colored change marker to see what changed since the last commit."
        minimap.toolTip = "Overview of the file. Click or drag to scroll."

        addSubview(gutter)
        addSubview(scrollView)
        scrollView.accessory = minimap
        addSubview(topShadow)
        topShadow.isHidden = true

        colorizer = Colorizer(document: document, layoutManager: layoutManager)
        colorizer.onNeedsCatchUp = { [weak self] line in self?.scheduleCatchUp(to: line) }
        document.addEditor(self)
        if let model = document.commitOverview { installCommitOverview(model) }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        nc.addObserver(self, selector: #selector(themeChanged), name: .themeDidChange, object: nil)
        nc.addObserver(self, selector: #selector(settingsChanged), name: .settingsDidChange, object: nil)
        nc.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didBecomeKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(windowKeyChanged), name: NSWindow.didResignKeyNotification, object: nil)
        nc.addObserver(self, selector: #selector(bookmarksChanged), name: .bookmarksDidChange, object: document)
        nc.addObserver(self, selector: #selector(documentStateChanged), name: .documentStateDidChange, object: document)

        if hasVeryLongLines() { prepareForLongLines(initial: true) }
        applySettings()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Detaches from the document. Must be called when the tab closes.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        findBar?.invalidateSearch()
        catchUpTarget = -1
        recolorScheduled = false
        baseDiffGeneration += 1
        previewUpdateScheduled = false
        closeChangeCard()
        preview?.removeFromSuperview()
        preview = nil
        commitOverview?.removeFromSuperview()
        commitOverview = nil
        NotificationCenter.default.removeObserver(self)
        CompletionController.shared.hide()
        textView.delegate = nil
        document.undoManager.removeAllActions(withTarget: textView)
        document.removeEditor(self)
        document.textStorage.removeLayoutManager(layoutManager)
    }

    private func hasVeryLongLines() -> Bool {
        guard document.length > TovriLayoutManager.longLineThreshold else { return false }
        let lines = document.lines
        let count = lines.count
        var prev = 0
        for i in 1..<count {
            let s = lines.start(of: i)
            if s - prev > TovriLayoutManager.longLineThreshold { return true }
            prev = s
        }
        return document.length - prev > TovriLayoutManager.longLineThreshold
    }

    private func prepareForLongLines(initial: Bool = false) {
        layoutManager.enableLongLineLayout()
        guard wordWrapOverride == nil else { return }
        wordWrapOverride = true
        if !initial && !wordWrap { setWordWrap(true) }
    }

    // Configure the view before NSTextView scrolls to the end of the paste.
    func prepareForPaste(_ text: String) {
        let limit = TovriLayoutManager.longLineThreshold
        guard !layoutManager.usesLongLineLayout, text.utf16.count > limit else { return }
        var length = 0
        for unit in text.utf16 {
            length = unit == 10 ? 0 : length + 1
            if length > limit {
                prepareForLongLines()
                return
            }
        }
    }

    // MARK: Layout

    var showMinimap: Bool { Settings.shared.showMinimap && bounds.width > 500 && !document.isFindResults && previewMode == .off && !showsCommitOverview }

    // MARK: Commit overview

    private(set) var commitOverview: CommitOverviewView?
    /// A commit tab starts on its overview; the patch is the document's own text.
    private(set) var showsCommitOverview = false
    var hasCommitOverview: Bool { commitOverview != nil }

    private func installCommitOverview(_ model: CommitOverviewModel) {
        let view = CommitOverviewView(model: model)
        view.onAction = { [weak self] action in
            guard let self else { return }
            self.delegate?.editor(self, commit: model, action: action)
        }
        view.onOpenParent = { [weak self] sha in
            guard let self else { return }
            self.delegate?.editor(self, openParent: sha, of: model)
        }
        view.onShowPatch = { [weak self] index in self?.showPatch(ofFile: index) }
        commitOverview = view
        textView.lineBands = model.bandLines
        showsCommitOverview = true
        addSubview(view)
        gutter.isHidden = true
        scrollView.isHidden = true
    }

    /// Switches a commit tab between its overview and its patch.
    func setShowsCommitOverview(_ on: Bool) {
        guard let view = commitOverview, on != showsCommitOverview else { return }
        showsCommitOverview = on
        view.isHidden = !on
        gutter.isHidden = on
        scrollView.isHidden = on
        if on, let bar = findBar, !bar.isHidden { bar.dismiss() }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if on { view.focus() } else { focus() }
        delegate?.editorSelectionDidChange(self)
    }

    /// The patch shows the text, so anything that needs the text switches to it first.
    private func ensureTextVisible() {
        if showsCommitOverview { setShowsCommitOverview(false) }
    }

    private func showPatch(ofFile index: Int) {
        guard let model = document.commitOverview else { return }
        setShowsCommitOverview(false)
        if index < model.patchLines.count { scrollLineToTop(model.patchLines[index]) }
    }

    // MARK: Markdown preview

    enum PreviewMode { case off, full, split }

    private(set) var preview: MarkdownPreviewView?
    private(set) var previewMode: PreviewMode = .off
    private var previewUpdateScheduled = false
    var isPreviewing: Bool { previewMode != .off }
    var isMarkdown: Bool { document.language.id == "markdown" }

    /// Switches between the rendered document and the source.
    func toggleMarkdownPreview() { setPreviewMode(previewMode == .full ? .off : .full) }
    func toggleMarkdownPreviewSplit() { setPreviewMode(previewMode == .split ? .off : .split) }
    func setMarkdownPreview(_ on: Bool) { setPreviewMode(on ? .full : .off) }

    func setPreviewMode(_ mode: PreviewMode) {
        guard mode != previewMode, mode == .off || isMarkdown else { return }
        let old = previewMode
        // Keep the reader's place: the preview reports its top line, the editor its first visible one.
        let line = old == .full ? (preview?.topLine ?? topVisibleLine) : topVisibleLine
        previewMode = mode
        if mode == .off {
            preview?.removeFromSuperview()
            preview = nil
        } else if preview == nil {
            let p = MarkdownPreviewView(frame: bounds)
            p.onOpenFile = { [weak self] url in
                guard let self else { return }
                self.delegate?.editor(self, openFiles: [url])
            }
            p.onRequestRemoteContent = { [weak self, weak p] in
                guard let self, let p, !p.allowsRemoteContent else { return }
                let line = self.previewMode == .full ? p.topLine : self.topVisibleLine
                p.allowsRemoteContent = true
                p.loadShell(theme: ThemeManager.shared.active, fontSize: self.document.font.pointSize)
                self.renderPreview()
                p.scroll(toLine: line)
            }
            preview = p
            addSubview(p, positioned: .below, relativeTo: findBar)
            p.loadShell(theme: ThemeManager.shared.active, fontSize: document.font.pointSize)
            renderPreview()
        }
        let full = mode == .full
        gutter.isHidden = full
        scrollView.isHidden = full
        preview?.showsDivider = mode == .split
        if full, let bar = findBar, !bar.isHidden { bar.dismiss() }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if old == .full && mode != .full { scrollLineToTop(line) }
        if mode != .off { preview?.scroll(toLine: line) }
        if full {
            preview?.focus()
        } else if old == .full {
            focus()
        }
        delegate?.editorSelectionDidChange(self)
    }

    private func renderPreview() {
        guard let preview else { return }
        let theme = ThemeManager.shared.active
        var renderer = MarkdownRenderer(colors: MarkdownPreviewView.tokenColors(theme))
        let html = Perf.measure("markdown render") { renderer.render(document.string as String) }
        preview.setBody(html, baseDirectory: document.url?.deletingLastPathComponent())
    }

    private func schedulePreviewUpdate() {
        guard preview != nil, !previewUpdateScheduled else { return }
        previewUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.previewUpdateScheduled = false
            self.renderPreview()
        }
    }

    func scrollLineToTop(_ line: Int) {
        ensureTextVisible()
        let loc = document.lines.start(of: line)
        let range = NSRange(location: loc, length: 0)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: loc, length: min(1, document.length - loc)))
        // Let NSTextView resolve the target viewport before positioning its first line;
        // laying out only the target character leaves surrounding estimates unresolved.
        textView.scrollRangeToVisible(range)
        textView.sizeToFit()
        let r = textView.caretRect(at: loc)
        let clip = scrollView.contentView
        clip.scroll(to: textView.constrainedScrollPosition(NSPoint(x: clip.bounds.minX, y: r.minY - textView.textContainerInset.height)))
        scrollView.reflectScrolledClipView(clip)
    }

    var topVisibleLine: Int { document.lines.line(containing: textView.visibleCharacterRange.location) }

    override func layout() {
        super.layout()
        let gw = gutter.requiredWidth
        lastGutterWidth = gw
        let mw: CGFloat = showMinimap ? 100 : 0
        let pw: CGFloat = previewMode == .full ? bounds.width : previewMode == .split ? floor(bounds.width * 0.5) : 0
        let textWidth = bounds.width - pw
        gutter.frame = NSRect(x: 0, y: 0, width: gw, height: bounds.height)
        scrollView.accessoryWidth = mw
        scrollView.frame = NSRect(x: gw, y: 0, width: max(0, textWidth - gw), height: bounds.height)
        scrollView.tile()
        preview?.frame = NSRect(x: max(0, textWidth), y: 0, width: pw, height: bounds.height)
        commitOverview?.frame = bounds
        topShadow.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 6)
        let vpWidth = max(1, scrollView.textViewportWidth)
        if wordWrap {
            textView.frame.size.width = vpWidth
        }
        textView.minSize = NSSize(width: vpWidth, height: max(1, scrollView.contentSize.height))
        textView.setFrameSize(textView.frame.size)
        textView.constrainScrollPosition()
        layoutFindBar()
        positionChangeCard()
        colorizeVisible()
    }

    private func layoutFindBar() {
        guard let bar = findBar else { return }
        let width = min(560, scrollView.textViewportWidth - 24)
        let h = bar.preferredHeight
        bar.frame = NSRect(x: scrollView.frame.minX + scrollView.textViewportWidth - width - 14, y: 8, width: width, height: h)
    }

    private func checkGutterWidth() {
        if gutter.requiredWidth != lastGutterWidth { needsLayout = true }
    }

    // MARK: Settings and theme

    @objc private func settingsChanged() { applySettings() }

    func applySettings() {
        let s = Settings.shared
        textView.applyFontMetrics()
        commitOverview?.applyTheme()
        layoutManager.showInvisibles = s.showInvisibles
        layoutManager.newlineSymbol = s.newlineSymbol
        textView.scrollPastEnd = s.scrollPastEnd
        if comparisonLabel == nil ? !s.gitGutter : comparisonUsesGit && !s.gitChangesAndHistory { setComparing(false) }
        if !s.gitGutter && comparisonUsesGit { closeChangeCard() }
        inlineDiff?.invalidateRendering()
        gutter.showsNumbers = s.showLineNumbers
        gutter.updateStyle()
        setWordWrap(wordWrapOverride ?? s.wordWrap)
        updateSpellChecking()
        textView.updateOccurrences()
        layoutManager.invalidateDisplay(forCharacterRange: NSRange(location: 0, length: document.length))
        needsLayout = true
        textView.needsDisplay = true
        minimap.needsDisplay = true
    }

    @objc private func themeChanged() { applyTheme() }

    func applyTheme() {
        let theme = ThemeManager.shared.active
        textView.applyTheme(theme)
        scrollView.backgroundColor = theme.editorBackground
        scrollView.drawsBackground = !theme.translucent
        scrollView.contentView.drawsBackground = !theme.translucent
        scrollView.appearance = theme.appearance
        gutter.updateStyle()
        inlineDiff?.invalidateRendering()
        changeCard?.applyTheme()
        colorizer.updateTheme()
        colorizeVisible()
        findBar?.applyTheme()
        minimap.needsDisplay = true
        gutter.needsDisplay = true
        commitOverview?.applyTheme()
        if let p = preview {
            let line = previewMode == .full ? p.topLine : topVisibleLine
            p.loadShell(theme: theme, fontSize: document.font.pointSize)
            renderPreview()
            p.scroll(toLine: line)
            p.needsDisplay = true
        }
    }

    func setWordWrap(_ on: Bool) {
        wordWrap = on
        if on {
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textContainer.widthTracksTextView = true
            let w = max(100, scrollView.textViewportWidth)
            textContainer.size = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
            textView.frame.size.width = w
            scrollView.hasHorizontalScroller = false
        } else {
            textContainer.widthTracksTextView = false
            textContainer.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            scrollView.hasHorizontalScroller = true
        }
        textView.sizeToFit()
    }

    func toggleWordWrap() {
        wordWrapOverride = !wordWrap
        setWordWrap(!wordWrap)
        needsLayout = true
    }

    @objc private func bookmarksChanged() {
        gutter.needsDisplay = true
        minimap.needsDisplay = true
    }

    @objc private func windowKeyChanged(_ n: Notification) {
        guard (n.object as? NSWindow) === window else { return }
        textView.needsDisplay = true
    }

    // MARK: Coloring

    func colorizeVisible() {
        guard !isClosed else { return }
        let r = textView.visibleCharacterRange
        let extra = max(3000, r.length / 2)
        let start = max(0, r.location - extra)
        let end = min(document.length, NSMaxRange(r) + extra)
        Perf.measure("colorize \(document.displayName)") {
            colorizer.colorize(NSRange(location: start, length: end - start))
        }
    }

    private func scheduleRecolor() {
        guard !recolorScheduled else { return }
        recolorScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.recolorScheduled = false
            self.colorizeVisible()
            self.minimap.needsDisplay = true
        }
    }

    private var catchUpTarget = -1

    /// Lexes toward `line` in ~6 ms slices so the UI never blocks, then recolors exactly.
    func scheduleCatchUp(to line: Int) {
        let running = catchUpTarget >= 0
        catchUpTarget = max(catchUpTarget, line)
        guard !running else { return }
        func step() {
            guard !isClosed else { return }
            let done = document.syntax.advance(toward: catchUpTarget, text: document.string, lines: document.lines, budget: 0.006)
            if done {
                catchUpTarget = -1
                colorizer.invalidateAll()
                colorizeVisible()
                minimap.needsDisplay = true
            } else {
                DispatchQueue.main.async(execute: step)
            }
        }
        DispatchQueue.main.async(execute: step)
    }

    @objc private func scrolled() {
        if previewMode == .split { preview?.scroll(toLine: topVisibleLine) }
        let scrolledDown = scrollView.contentView.bounds.minY > 1
        if topShadow.isHidden == scrolledDown { topShadow.isHidden = !scrolledDown }
        positionChangeCard()
        colorizeVisible()
        gutter.needsDisplay = true
        minimap.needsDisplay = true
        textView.updateOccurrences()
        CompletionController.shared.hide()
    }

    // MARK: DocumentEditor

    func documentDidEdit(range: NSRange, delta: Int) {
        textView.clampTransientRangesToDocumentLength()
        adjustFolds(editedRange: range, delta: delta)
        closeChangeCard()
        if let d = inlineDiff {
            let r = document.lastEditLines
            if d.applyEdit(firstLine: r.firstLine, removed: r.removed, inserted: r.inserted, lineCount: document.lines.count) {
                layoutManager.setGaps(d.gaps, lines: document.lines)
            }
            if comparisonBase != nil { scheduleBaseDiff() }
        }
        schedulePreviewUpdate()
        scheduleRecolor()
        checkGutterWidth()
        gutter.needsDisplay = true
        findBar?.documentChanged(range: range, delta: delta)
    }

    func documentDidReload() {
        closeChangeCard()
        layoutManager.setFoldsStorage([])
        colorizer.clearAll()
        if !layoutManager.usesLongLineLayout && hasVeryLongLines() { prepareForLongLines() }
        let len = document.length
        let sel = textView.selectedRange()
        textView.setAllSelections([NSRange(location: min(sel.location, len), length: 0)], scroll: false)
        findBar?.documentDidReload()
        textView.applyFontMetrics()
        textView.sizeToFit()
        textView.constrainScrollPosition()
        colorizeVisible()
        schedulePreviewUpdate()
        checkGutterWidth()
        gutter.needsDisplay = true
        minimap.needsDisplay = true
    }

    func documentGitDiffDidChange() {
        gutter.needsDisplay = true
        if inlineDiff != nil && comparisonBase == nil {
            if Settings.shared.gitGutter && document.hasGitBaseline {
                preservingViewport {
                    inlineDiff = InlineDiff(diff: document.gitDiff, lineCount: document.lines.count)
                    layoutManager.setGaps(inlineDiff?.gaps, lines: document.lines)
                }
            } else {
                setComparing(false)
            }
        }
        if comparisonLabel == nil, let card = changeCard, !document.gitDiff.hunks.contains(card.hunk) { closeChangeCard() }
        if pendingCompare, document.hasGitBaseline {
            pendingCompare = false
            setComparing(true)
        }
        if pendingFirstChange, !document.gitDiff.hunks.isEmpty {
            pendingFirstChange = false
            gotoChange(forward: true, from: -1, showCard: false)
        }
        delegate?.editorGitDiffDidChange(self)
    }

    // MARK: Compare with Last Commit

    private(set) var inlineDiff: InlineDiff?
    var isComparing: Bool { inlineDiff != nil }
    private var pendingTicketID = 0
    private var pendingCompareTicket: (id: Int, version: Int)?
    private var pendingFirstChangeTicket: (id: Int, version: Int)?

    /// Set when the editor should start comparing once the committed copy has loaded.
    var pendingCompare: Bool {
        get {
            guard let t = pendingCompareTicket else { return false }
            if t.version != document.editVersion { pendingCompareTicket = nil; return false }
            return true
        }
        set {
            guard newValue else { pendingCompareTicket = nil; return }
            pendingTicketID += 1
            let id = pendingTicketID
            pendingCompareTicket = (id, document.editVersion)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                if self?.pendingCompareTicket?.id == id { self?.pendingCompareTicket = nil }
            }
        }
    }
    /// Set when the editor should move to the first change once the diff arrives.
    var pendingFirstChange: Bool {
        get {
            guard let t = pendingFirstChangeTicket else { return false }
            if t.version != document.editVersion { pendingFirstChangeTicket = nil; return false }
            return true
        }
        set {
            guard newValue else { pendingFirstChangeTicket = nil; return }
            pendingTicketID += 1
            let id = pendingTicketID
            pendingFirstChangeTicket = (id, document.editVersion)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                if self?.pendingFirstChangeTicket?.id == id { self?.pendingFirstChangeTicket = nil }
            }
        }
    }

    /// Shows or hides removed lines and change tints in the editor. Returns false when the file
    /// has no committed copy to compare with.
    @discardableResult
    func setComparing(_ on: Bool) -> Bool {
        if on {
            guard Settings.shared.gitGutter, document.hasGitBaseline else { return false }
            if inlineDiff != nil && comparisonBase == nil { return true }
        } else if inlineDiff == nil {
            // A comparison with an earlier commit may still be computing.
            comparisonBase = nil
            comparisonLabel = nil
            comparisonSource = nil
            baseDiffGeneration += 1
            baseLineDiff = LineDiff()
            gutter.needsDisplay = true
            return true
        }
        closeChangeCard()
        comparisonBase = nil
        comparisonLabel = nil
        comparisonSource = nil
        baseDiffGeneration += 1
        baseLineDiff = LineDiff()
        preservingViewport {
            inlineDiff = on ? InlineDiff(diff: document.gitDiff, lineCount: document.lines.count) : nil
            layoutManager.setGaps(inlineDiff?.gaps, lines: document.lines)
        }
        delegate?.editorGitDiffDidChange(self)
        return true
    }

    /// Text compared with instead of the last commit (File History, the saved file, the
    /// clipboard, another file, Local History), how to name it, and where it came from.
    private(set) var comparisonBase: String?
    private(set) var comparisonLabel: String?
    private(set) var comparisonSource: ComparisonSource?
    /// Comparisons with commits follow Settings → Git; the saved file, the clipboard and Local History don't.
    private var comparisonUsesGit: Bool { comparisonSource?.usesGit ?? true }
    private var baseDiffGeneration = 0
    private var baseDiffScheduled = false
    private var baseLineDiff = LineDiff()
    private var baseDiffVersion = -1

    /// The changes the gutter, change card, Revert and Next/Previous Change work with: against the
    /// commit chosen in File History while comparing with it, otherwise against HEAD.
    var lineDiff: LineDiff {
        if comparisonLabel != nil { return !comparisonUsesGit || Settings.shared.gitChangesAndHistory ? baseLineDiff : LineDiff() }
        return Settings.shared.gitGutter ? document.gitDiff : LineDiff()
    }

    /// Whether `lineDiff` matches the current text, so a hunk from it can be reverted safely.
    var isLineDiffCurrent: Bool {
        comparisonLabel != nil ? baseDiffVersion == document.editVersion : document.isGitDiffCurrent
    }

    /// Compares the editor with `base`, e.g. the file in an earlier commit, the same way
    /// Compare with Last Commit does. `completion` runs once the comparison is shown.
    func compare(withBase base: String, label: String, source: ComparisonSource = .commit, completion: ((InlineDiff) -> Void)? = nil) {
        guard !source.usesGit || Settings.shared.gitChangesAndHistory else { return }
        closeChangeCard()
        comparisonBase = base
        comparisonLabel = label
        comparisonSource = source
        baseLineDiff = LineDiff()
        baseDiffVersion = -1
        computeBaseDiff(completion)
    }

    private func scheduleBaseDiff() {
        guard !baseDiffScheduled else { return }
        baseDiffScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.baseDiffScheduled = false
            self.computeBaseDiff(nil)
        }
    }

    private func computeBaseDiff(_ completion: ((InlineDiff) -> Void)?) {
        guard let base = comparisonBase, !isClosed else { return }
        guard document.length < 3_000_000, base.utf16.count < 12_000_000 else {
            setComparing(false)
            return
        }
        baseDiffGeneration += 1
        let generation = baseDiffGeneration
        let current = document.string.copy() as! NSString
        let version = document.editVersion
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let diff = GitRepository.diff(oldText: base, newText: current as String)
            DispatchQueue.main.async {
                guard let self, generation == self.baseDiffGeneration, self.comparisonBase != nil else { return }
                // Turned off in Settings while diffing.
                guard !self.comparisonUsesGit || Settings.shared.gitChangesAndHistory else { self.setComparing(false); return }
                // An edit arrived while diffing; its own recompute is already scheduled.
                guard version == self.document.editVersion else { self.scheduleBaseDiff(); return }
                let inline = InlineDiff(diff: diff, lineCount: self.document.lines.count)
                self.baseLineDiff = diff
                self.baseDiffVersion = version
                if let card = self.changeCard, !diff.hunks.contains(card.hunk) { self.closeChangeCard() }
                self.preservingViewport {
                    self.inlineDiff = inline
                    self.layoutManager.setGaps(inline.gaps, lines: self.document.lines)
                }
                self.delegate?.editorGitDiffDidChange(self)
                completion?(inline)
            }
        }
    }

    /// Keeps the caret's line (or the top line, if the caret is off screen) at the same place
    /// on screen while gaps open or close above it.
    private func preservingViewport(_ change: () -> Void) {
        let clip = scrollView.contentView
        let caret = textView.selectedRange().location
        let caretRect = textView.caretRect(at: caret)
        let anchor = clip.bounds.intersects(caretRect) ? caret : textView.visibleCharacterRange.location
        let before = textView.caretRect(at: anchor).minY - clip.bounds.minY
        change()
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: anchor, length: min(1, document.length - anchor)))
        textView.setFrameSize(textView.frame.size)
        let after = textView.caretRect(at: anchor).minY
        clip.scroll(to: textView.constrainedScrollPosition(NSPoint(x: clip.bounds.minX, y: after - before)))
        scrollView.reflectScrolledClipView(clip)
        textView.needsDisplay = true
        gutter.needsDisplay = true
        textView.updateInsertionPointStateAndRestartTimer(true)
    }

    // MARK: Change card

    private(set) var changeCard: GitChangeCard?

    func showGitChange(_ hunk: DiffHunk, toggle: Bool = false) {
        if toggle, changeCard?.hunk == hunk { closeChangeCard(); return }
        closeChangeCard()
        let card = GitChangeCard(hunk: hunk, editor: self)
        if let bar = findBar { addSubview(card, positioned: .below, relativeTo: bar) } else { addSubview(card) }
        changeCard = card
        positionChangeCard()
    }

    func closeChangeCard() {
        changeCard?.removeFromSuperview()
        changeCard = nil
    }

    /// Places the card under the change, or above it when there's no room below; closes it once
    /// the change scrolls out of view.
    private func positionChangeCard() {
        guard let card = changeCard else { return }
        let lines = document.lines
        let h = card.hunk
        let first = min(h.newStart, lines.count - 1)
        let last = max(first, min(h.newEnd, lines.count) - 1)
        let top = convert(textView.caretRect(at: lines.start(of: first)), from: textView)
        let bottom = convert(textView.caretRect(at: lines.start(of: last)), from: textView)
        let visible = scrollView.frame
        guard bottom.maxY > visible.minY, top.minY < visible.maxY else { closeChangeCard(); return }
        let width = min(GitChangeCard.maxWidth, max(240, scrollView.textViewportWidth - 28))
        let height = card.preferredHeight(width: width)
        var y = bottom.maxY + 4
        if y + height > bounds.height - 8 {
            let above = top.minY - height - 4
            if above >= 8 {
                y = above
            } else {
                let caret = convert(textView.caretRect(at: textView.selectedRange().location), from: textView)
                let topSlot: CGFloat = 8
                let bottomSlot = max(topSlot, bounds.height - height - 8)
                y = (caret.midY - topSlot) < (bottomSlot - caret.minY) ? bottomSlot : topSlot
            }
        }
        card.frame = NSRect(x: scrollView.frame.minX + 4, y: max(8, y), width: width, height: height).integral
    }

    private static let isRunningTests = NSClassFromString("XCTestCase") != nil

    private var writingURL: URL?

    @objc private func documentStateChanged() {
        // A Save As or rename can change prose eligibility without changing the lexer.
        if document.url != writingURL { updateSpellChecking() }
    }

    /// Code is full of identifiers that aren't words, so only prose is checked.
    func updateSpellChecking() {
        writingURL = document.url
        let plain = document.isProse && document.language.id == "plain" && !document.isReadOnly
        textView.isAutomaticQuoteSubstitutionEnabled = plain && Settings.shared.smartQuotes
        textView.isAutomaticDashSubstitutionEnabled = plain && Settings.shared.smartDashes
        let on = !Self.isRunningTests && Settings.shared.spellCheckProse && document.isProse && !document.isReadOnly && document.length < 2_000_000
        if textView.isContinuousSpellCheckingEnabled != on { textView.isContinuousSpellCheckingEnabled = on }
    }

    func documentLanguageDidChange() {
        updateSpellChecking()
        textView.updateOccurrences()
        findBar?.documentLanguageDidChange()
        if !isMarkdown { setMarkdownPreview(false) }
        colorizer.clearAll()
        colorizeVisible()
        minimap.needsDisplay = true
        delegate?.editorSelectionDidChange(self)
    }

    // MARK: NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? { document.undoManager }

    func textDidChange(_ notification: Notification) {
        textView.setFrameSize(textView.frame.size)
        textView.constrainScrollPosition()
        colorizeVisible()
        gutter.needsDisplay = true
        minimap.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        selectionDidChange()
    }

    func selectionDidChange() {
        closeChangeCard()
        if !folds.isEmpty { revealFolds(containing: textView.allSelections) }
        gutter.needsDisplay = true
        textView.updateBracketMatch()
        textView.updateOccurrences()
        if Settings.shared.highlightCurrentLine { textView.invalidateCurrentLineHighlights() }
        delegate?.editorSelectionDidChange(self)
    }

    func textViewDidBecomeFirstResponder() {
        delegate?.editorDidFocus(self)
    }

    func textView(_ textView: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let m = NSMenu()
        addSpellingItems(to: m, at: charIndex)
        m.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Toggle Comment", action: #selector(EditorTextView.toggleComment(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Select All Occurrences", action: #selector(EditorTextView.selectAllOccurrences(_:)), keyEquivalent: "")
        m.addItem(.separator())
        let caseMenu = NSMenu()
        caseMenu.addItem(withTitle: "Upper Case", action: #selector(EditorTextView.upperCase(_:)), keyEquivalent: "")
        caseMenu.addItem(withTitle: "Lower Case", action: #selector(EditorTextView.lowerCase(_:)), keyEquivalent: "")
        caseMenu.addItem(withTitle: "Title Case", action: #selector(EditorTextView.titleCase(_:)), keyEquivalent: "")
        let ci = NSMenuItem(title: "Convert Case", action: nil, keyEquivalent: "")
        ci.submenu = caseMenu
        m.addItem(ci)
        if document.url != nil {
            m.addItem(.separator())
            m.addItem(withTitle: "Reveal in Finder", action: #selector(MainWindowController.revealInFinder(_:)), keyEquivalent: "")
            m.addItem(withTitle: "Copy File Path", action: #selector(MainWindowController.copyFilePath(_:)), keyEquivalent: "")
        }
        return m
    }

    // MARK: Spelling

    /// Suggestions, Learn and Ignore for a misspelled word under the pointer.
    private func addSpellingItems(to m: NSMenu, at charIndex: Int) {
        guard textView.isContinuousSpellCheckingEnabled, charIndex < document.length else { return }
        let range = textView.selectionRange(forProposedRange: NSRange(location: charIndex, length: 0), granularity: .selectByWord)
        guard range.length > 0, range.length < 100 else { return }
        let word = document.string.substring(with: range)
        let checker = NSSpellChecker.shared
        let tag = textView.spellCheckerDocumentTag
        let miss = checker.checkSpelling(of: word, startingAt: 0, language: nil, wrap: false, inSpellDocumentWithTag: tag, wordCount: nil)
        guard miss.location != NSNotFound else { return }
        let guesses = checker.guesses(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word, language: nil, inSpellDocumentWithTag: tag) ?? []
        if guesses.isEmpty {
            m.addItem(NSMenuItem(title: "No Guesses Found", action: nil, keyEquivalent: ""))
        }
        for guess in guesses.prefix(6) {
            let item = NSMenuItem(title: guess, action: #selector(replaceMisspelling(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [NSValue(range: range), guess, word] as [Any]
            m.addItem(item)
        }
        m.addItem(.separator())
        for (title, action) in [("Learn Spelling", #selector(learnSpelling(_:))), ("Ignore Spelling", #selector(ignoreSpelling(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = word
            m.addItem(item)
        }
        m.addItem(.separator())
    }

    @objc private func replaceMisspelling(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [Any], let range = (info[0] as? NSValue)?.rangeValue,
              let guess = info[1] as? String, let word = info[2] as? String,
              NSMaxRange(range) <= document.length, document.string.substring(with: range) == word else { return }
        textView.performEdits([TextEdit(range, guess)], actionName: "Correct Spelling")
    }

    @objc private func learnSpelling(_ sender: NSMenuItem) {
        guard let word = sender.representedObject as? String else { return }
        NSSpellChecker.shared.learnWord(word)
        recheckSpelling()
    }

    @objc private func ignoreSpelling(_ sender: NSMenuItem) {
        guard let word = sender.representedObject as? String else { return }
        NSSpellChecker.shared.ignoreWord(word, inSpellDocumentWithTag: textView.spellCheckerDocumentTag)
        recheckSpelling()
    }

    private func recheckSpelling() {
        textView.isContinuousSpellCheckingEnabled = false
        updateSpellChecking()
    }

    // MARK: Navigation

    func goTo(line: Int, column: Int = 0) {
        ensureTextVisible()
        let lines = document.lines
        let l = min(max(0, line &- 1), lines.count - 1)
        let r = lines.range(of: l, textLength: document.length)
        let loc = textView.snappedRange(NSRange(location: r.location + min(max(0, column), r.length), length: 0)).location
        revealFolds(containing: NSRange(location: loc, length: 0))
        textView.setAllSelections([NSRange(location: loc, length: 0)], scroll: false)
        scrollToCenter(NSRange(location: loc, length: 0))
    }

    func select(_ range: NSRange, center: Bool = true) {
        ensureTextVisible()
        revealFolds(containing: range)
        textView.setAllSelections([range], scroll: !center)
        if center { scrollToCenter(range) }
    }

    /// Scrolls only if the range isn't already visible.
    func reveal(_ range: NSRange) {
        ensureTextVisible()
        let vis = textView.visibleCharacterRange
        if range.location >= vis.location && NSMaxRange(range) <= NSMaxRange(vis) {
            let r = textView.rects(for: range).first ?? .zero
            if textView.visibleRect.insetBy(dx: 0, dy: textView.lineHeight).contains(r) { return }
        }
        scrollToCenter(range)
    }

    func scrollToCenter(_ range: NSRange) {
        ensureTextVisible()
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: range.location, length: min(range.length, 1)))
        textView.scrollRangeToVisible(range)
        centerOn(range)
        DispatchQueue.main.async { [weak self] in self?.centerOn(range) }
    }

    private func centerOn(_ range: NSRange) {
        guard NSMaxRange(range) <= document.length else { return }
        let rect = range.length > 0 ? (textView.rects(for: range).first ?? textView.caretRect(at: range.location)) : textView.caretRect(at: range.location)
        let clip = scrollView.contentView
        let maxY = max(0, textView.frame.height - clip.bounds.height)
        let y = min(max(0, rect.midY - clip.bounds.height * 0.4), maxY)
        var x = clip.bounds.minX
        if rect.minX < x || rect.maxX > x + clip.bounds.width { x = max(0, rect.minX - clip.bounds.width / 2) }
        clip.scroll(to: NSPoint(x: x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    var scrollPosition: CGPoint {
        get { scrollView.contentView.bounds.origin }
        set {
            textView.sizeToFit()
            scrollView.contentView.scroll(to: textView.constrainedScrollPosition(newValue))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    func focus() {
        if showsCommitOverview, let commitOverview { commitOverview.focus(); return }
        if previewMode == .full, let preview { preview.focus() } else { window?.makeFirstResponder(textView) }
    }

    // MARK: Find

    func showFindBar(replace: Bool) {
        // Find works on the source, so bring it back beside the rendered view.
        ensureTextVisible()
        if previewMode == .full { setPreviewMode(.split) }
        let wasHidden = findBar?.isHidden ?? true
        if findBar == nil {
            let bar = FindBar(editor: self)
            findBar = bar
            addSubview(bar)
        }
        guard let bar = findBar else { return }
        if !wasHidden { bar.rememberState() }
        bar.isHidden = false
        bar.setReplaceVisible(replace)
        // Like other editors, a selection spanning lines means "find in here".
        let lines = document.lines
        let selected = textView.allSelections.filter { $0.length > 0 }
        if selected.contains(where: { lines.line(containing: $0.location) != lines.line(containing: NSMaxRange($0)) }) {
            bar.setScope(selected)
        } else if wasHidden {
            bar.setScope([])
        }
        let sel = textView.selectedRange()
        if sel.length > 0 && sel.length < 500 {
            let s = document.string.substring(with: sel)
            if !s.contains("\n") { FindState.shared.query = s; if FindState.shared.regex { FindState.shared.query = NSRegularExpression.escapedPattern(for: s) } }
        }
        layoutFindBar()
        bar.activate()
    }

    @discardableResult
    func closeFindBarIfVisible() -> Bool {
        guard let bar = findBar, !bar.isHidden else { return false }
        bar.dismiss()
        return true
    }

    func findBarDidClose() {
        findBar?.isHidden = true
        focus()
    }

    func cancelOperationFallback() {
        if changeCard != nil { closeChangeCard(); return }
        if isComparing || comparisonBase != nil { setComparing(false) }
    }

    func findNext(forward: Bool) {
        if let bar = findBar, !bar.isHidden {
            bar.step(forward: forward)
            return
        }
        guard let re = FindState.shared.makeRegex(wordBoundaries: false) else { NSSound.beep(); return }
        let text = document.string as String
        let len = document.length
        let sel = textView.selectedRange()
        let options: NSRegularExpression.MatchingOptions = [.withTransparentBounds, .withoutAnchoringBounds]
        let isWordChar = FindState.shared.wholeWord ? FindState.wordCharTest(document.language) : nil
        func first(in range: NSRange) -> NSRange? {
            var found: NSRange?
            FindState.enumerateMatches(re, in: text, range: range, isWordChar: isWordChar) { m in found = m.range; return false }
            return found
        }
        func last(in range: NSRange, before limit: Int) -> NSRange? {
            var found: NSRange?
            FindState.enumerateMatches(re, in: text, range: range, isWordChar: isWordChar) { m in
                if m.range.location < limit { found = m.range }
                return true
            }
            return found
        }
        var found: NSRange?
        if forward {
            var from = NSMaxRange(sel)
            if sel.length == 0, re.firstMatch(in: text, options: options, range: sel)?.range == sel,
               FindState.isWholeWord(sel, in: document.string, isWordChar: isWordChar) {
                from = sel.location < len ? NSMaxRange(document.string.rangeOfComposedCharacterSequence(at: sel.location)) : len + 1
            }
            if from <= len { found = first(in: NSRange(location: from, length: len - from)) }
            if found == nil { found = first(in: NSRange(location: 0, length: len)) }
        } else {
            found = last(in: NSRange(location: 0, length: len), before: sel.location)
            if found == nil { found = last(in: NSRange(location: 0, length: len), before: Int.max) }
        }
        if let r = found, r.location != NSNotFound { select(r) } else { NSSound.beep() }
    }

    func useSelectionForFind() {
        let sel = textView.selectedRange()
        var r = sel
        if r.length == 0, let w = textView.wordRange(at: sel.location) { r = w }
        guard r.length > 0 else { return }
        let s = document.string.substring(with: r)
        if let bar = findBar, !bar.isHidden { bar.rememberState() }
        FindState.shared.query = FindState.shared.regex ? NSRegularExpression.escapedPattern(for: s) : s
        if let bar = findBar, !bar.isHidden { bar.queryDidChange() } else { findBar?.syncFromState() }
    }

    // MARK: Find results

    func openFindResult(at index: Int) {
        let lines = document.lines
        let s = document.string
        let len = document.length
        let l = lines.line(containing: index)
        let lineText = s.substring(with: lines.range(of: l, textLength: len))
        let trimmed = lineText.trimmingCharacters(in: .whitespaces)
        guard lineText.hasPrefix(" "), let colon = trimmed.firstIndex(of: ":"), let number = Int(trimmed[..<colon]) else { return }
        var k = l - 1
        while k >= 0 {
            let t = s.substring(with: lines.range(of: k, textLength: len))
            if !t.hasPrefix(" ") && t.hasSuffix(":") && !t.isEmpty {
                delegate?.editor(self, openFindResultPath: String(t.dropLast()), line: number)
                return
            }
            k -= 1
        }
    }

    /// Marks query matches inside the result lines of a Find Results buffer.
    func highlightFindResults(_ re: NSRegularExpression) {
        let s = document.string
        let len = document.length
        let lines = document.lines
        let color = ThemeManager.shared.active.findMatch
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: len))
        let str = s as String
        var marked = 0
        for line in 0..<lines.count {
            let r = lines.range(of: line, textLength: len)
            guard r.length > 8, s.character(at: r.location) == 32 else { continue }
            let colon = s.range(of: ": ", options: .literal, range: r)
            guard colon.location != NSNotFound else { continue }
            let content = NSRange(location: NSMaxRange(colon), length: NSMaxRange(r) - NSMaxRange(colon))
            for m in re.matches(in: str, range: content) where m.range.length > 0 {
                layoutManager.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: m.range)
                marked += 1
            }
            if marked > 50_000 { break }
        }
    }

    func openDroppedFiles(_ urls: [URL]) {
        delegate?.editor(self, openFiles: urls)
    }

    // MARK: Symbols

    struct Symbol {
        let name: String
        let line: Int
        let range: NSRange
    }

    func symbols() -> [Symbol] { document.symbols() }
}

/// Soft shadow under the tab bar while the editor is scrolled.
final class ShadowView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = ThemeManager.shared.active.isDark
        NSGradient(starting: NSColor.black.withAlphaComponent(dark ? 0.35 : 0.12), ending: NSColor.black.withAlphaComponent(0))?
            .draw(in: bounds, angle: 90)
    }
}

/// Editor scroll view. The minimap lives inside it at the right edge, so the text viewport stops
/// before the minimap while the vertical scroller sits at the far right, over the minimap's edge.
final class EditorScrollView: OverlayScrollView {
    var accessory: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let a = accessory { addSubview(a, positioned: .below, relativeTo: verticalScroller) }
            tile()
        }
    }
    var accessoryWidth: CGFloat = 0 { didSet { if oldValue != accessoryWidth { tile() } } }

    /// Width available to the text, excluding the minimap.
    var textViewportWidth: CGFloat { contentView.frame.width }

    override func tile() {
        let w = accessory == nil ? 0 : accessoryWidth
        accessory?.isHidden = w == 0
        guard w > 0 else { super.tile(); return }
        // super stretches the clip view across the minimap before it is narrowed again here. A
        // wrapped text view follows its clip view's width, so seeing both steps would discard and
        // redo its layout on every call; it is resized once, from the old size to the final one.
        let clipView = contentView
        let before = clipView.frame.size
        let resizes = clipView.autoresizesSubviews
        let posts = clipView.postsFrameChangedNotifications
        clipView.autoresizesSubviews = false
        clipView.postsFrameChangedNotifications = false
        super.tile()
        var clip = clipView.frame
        clip.size.width = max(0, bounds.width - w - clip.minX)
        clipView.frame = clip
        clipView.autoresizesSubviews = resizes
        if resizes && clip.size != before { clipView.resizeSubviews(withOldSize: before) }
        clipView.postsFrameChangedNotifications = posts
        accessory?.frame = NSRect(x: bounds.width - w, y: 0, width: w, height: bounds.height)
        if let h = horizontalScroller, !h.isHidden {
            var f = h.frame
            f.size.width = clip.maxX - f.minX
            h.frame = f
        }
    }
}
