import AppKit

struct TextEdit {
    var range: NSRange
    var text: String
    /// Selection after the edit, relative to the start of the inserted text.
    var selection: NSRange

    init(_ range: NSRange, _ text: String, selection: NSRange? = nil) {
        self.range = range
        self.text = text
        self.selection = selection ?? NSRange(location: text.utf16.count, length: 0)
    }
}

enum SelectionUpdate {
    case fromEdits
    case preserve
    case custom([NSRange])
    case none
}

final class EditorTextView: NSTextView {
    unowned let document: Document
    weak var editor: EditorView?

    var extraSelections: [NSRange] = [] {
        didSet { extraSelectionsChanged(oldValue) }
    }
    var isSettingMulti = false
    private(set) var bracketPair: (Int, Int)?
    private(set) var occurrenceRanges: [NSRange] = []
    /// Find-bar matches (sorted). Drawn for the visible region only.
    private(set) var findMatches: [NSRange] = []
    private(set) var currentFindMatch: NSRange?
    /// Find in Selection ranges, tinted so it's clear where the find bar searches.
    var findScope: [NSRange] = [] {
        didSet { if findScope != oldValue { setNeedsDisplay(visibleRect) } }
    }
    private var extraCaretsVisible = true
    private var blinkTimer: Timer?
    var charWidth: CGFloat = 7.8
    var scrollPastEnd = true
    var wholeWordNeedle: String?
    /// Column kept while repeatedly adding carets above/below, so short lines don't pull it left.
    var caretGoalColumn: Int?
    /// For a single selection, the fixed end and vertical goal x when extending with Shift; for
    /// multiple selections, both are keyed by selection.
    private var singleAnchor: Int?
    private var singleGoalX: CGFloat?
    private var multiAnchors: [NSRange: Int] = [:]
    private var multiGoalX: [NSRange: CGFloat] = [:]

    static let fullLinePasteboardType = NSPasteboard.PasteboardType("app.tovri.fullline")
    /// Pasteboard used by editor copy, cut, and paste; tests can swap in a private pasteboard.
    static var pasteboard: NSPasteboard = AppRuntime.pasteboard

    var tovriLayoutManager: TovriLayoutManager { layoutManager as! TovriLayoutManager }
    var lineHeight: CGFloat { tovriLayoutManager.lineHeight }
    var text: NSString { document.string }
    var language: Language { document.language }
    var indentUnit: String { document.indentUsesTabs ? "\t" : String(repeating: " ", count: document.indentWidth) }

    init(document: Document, frame: NSRect, textContainer: NSTextContainer) {
        self.document = document
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    deinit { blinkTimer?.invalidate() }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = false
        isIncrementalSearchingEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        smartInsertDeleteEnabled = false
        usesFontPanel = false
        usesRuler = false
        displaysLinkToolTips = false
        allowsDocumentBackgroundColorChange = false
        allowsImageEditing = false
        isVerticallyResizable = true
        drawsBackground = true
        textContainerInset = NSSize(width: 4, height: 6)
        if #available(macOS 14.0, *) { inlinePredictionType = .no }
        if #available(macOS 15.0, *) { writingToolsBehavior = .none }
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { editor?.textViewDidBecomeFirstResponder() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        CompletionController.shared.hide()
        return super.resignFirstResponder()
    }

    // MARK: Appearance

    func applyTheme(_ theme: Theme) {
        backgroundColor = theme.editorBackground
        drawsBackground = !theme.translucent
        insertionPointColor = theme.caret
        selectedTextAttributes = [.backgroundColor: theme.selection]
        typingAttributes = document.baseAttributes
        tovriLayoutManager.invisiblesColor = theme.invisibles
        needsDisplay = true
    }

    func applyFontMetrics() {
        let font = document.font
        charWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        tovriLayoutManager.configure(font: font, lineHeightMultiple: CGFloat(Settings.shared.lineHeight))
        typingAttributes = document.baseAttributes
    }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if let sv = enclosingScrollView, let tc = textContainer, let lm = layoutManager as? TovriLayoutManager {
            let viewport = sv.contentView.bounds.height
            let insets = textContainerInset.height * 2
            // Noncontiguous layout positions distant lines using estimates that change as
            // more text is laid out. A logical line count cannot describe that coordinate
            // space: it can leave hundreds of empty viewports after the actual last glyph.
            // usedRect includes TextKit's current extent without forcing full-file layout.
            let used = max(lm.usedRect(for: tc).maxY + lm.trailingGapHeight, lm.extraLineFragmentRect.maxY)
            let contentHeight = max(lm.lineHeight, used) + insets
            // Scroll-past-end is useful only once the content fills the viewport.
            let scrollPadding = scrollPastEnd && contentHeight > viewport
                ? max(0, viewport - lm.lineHeight * 3) : 0
            size.height = max(viewport, ceil(contentHeight + scrollPadding))
        }
        super.setFrameSize(size)
    }

    /// NSClipView.scroll(to:) accepts out-of-range points, including old session offsets.
    func constrainedScrollPosition(_ point: NSPoint) -> NSPoint {
        guard let clip = enclosingScrollView?.contentView else { return .zero }
        let x = point.x.isFinite ? point.x : 0
        let y = point.y.isFinite ? point.y : 0
        return NSPoint(x: min(max(0, x), max(0, frame.width - clip.bounds.width)),
                       y: min(max(0, y), max(0, frame.height - clip.bounds.height)))
    }

    func constrainScrollPosition() {
        guard let sv = enclosingScrollView else { return }
        let clip = sv.contentView
        let origin = constrainedScrollPosition(clip.bounds.origin)
        if clip.bounds.origin != origin {
            clip.scroll(to: origin)
            sv.reflectScrolledClipView(clip)
        }
    }

    // MARK: Geometry helpers

    func rects(for range: NSRange) -> [NSRect] {
        guard let lm = layoutManager, let tc = textContainer,
              range.location <= document.length, range.length <= document.length - range.location else { return [] }
        let gr = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var out: [NSRect] = []
        let origin = textContainerOrigin
        lm.enumerateEnclosingRects(forGlyphRange: gr, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: tc) { r, _ in
            out.append(r.offsetBy(dx: origin.x, dy: origin.y))
        }
        if tovriLayoutManager.hasGaps { out = out.map { tovriLayoutManager.trimmedToText($0, origin: origin) } }
        return out
    }

    /// Rect spanning the full width for the logical line containing `loc`.
    func lineRect(forCharacter loc: Int) -> NSRect {
        guard let lm = layoutManager, let tc = textContainer else { return .zero }
        let len = document.length
        let lines = document.lines
        let line = lines.line(containing: min(loc, len))
        let full = lines.fullRange(of: line, textLength: len)
        var r: NSRect
        let tlm = tovriLayoutManager
        if full.length == 0 {
            r = tlm.extraTextBand
            if r.height == 0 { r = NSRect(x: 0, y: 0, width: 0, height: lineHeight) }
        } else if full.length > 5000 {
            // A caret can be millions of characters away from the start of a
            // wrapped line. Highlight its existing visual row without forcing layout.
            let g = lm.glyphIndexForCharacter(at: min(loc, len - 1))
            r = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil, withoutAdditionalLayout: true)
            if r.isEmpty { return .zero }
            if tlm.hasGaps { r = tlm.textBand(forGlyphAt: g) }
        } else {
            let gr = lm.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            guard gr.length > 0 else { return .zero }
            let first = tlm.textBand(forGlyphAt: gr.location)
            if !tc.widthTracksTextView {
                r = first
            } else {
                let last = tlm.textBand(forGlyphAt: NSMaxRange(gr) - 1)
                r = first.union(last)
            }
        }
        return NSRect(x: 0, y: r.minY + textContainerOrigin.y, width: bounds.width, height: r.height)
    }

    func caretRect(at loc: Int) -> NSRect {
        guard let lm = layoutManager, let tc = textContainer else { return .zero }
        let len = document.length
        var frag: NSRect
        var x: CGFloat
        let tlm = tovriLayoutManager
        if len == 0 || (loc >= len && text.character(at: len - 1) == 10) {
            frag = tlm.extraTextBand
            if frag.height == 0 { frag = NSRect(x: 0, y: 0, width: 0, height: lineHeight) }
            x = frag.minX + tc.lineFragmentPadding
        } else if loc >= len {
            let charLoc = len - 1
            lm.ensureLayout(forCharacterRange: NSRange(location: charLoc, length: 1))
            let g = lm.glyphIndexForCharacter(at: charLoc)
            if lm.isValidGlyphIndex(g) {
                frag = tlm.textBand(forGlyphAt: g)
                x = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).maxX
            } else {
                frag = NSRect(x: 0, y: 0, width: 0, height: lineHeight)
                x = tc.lineFragmentPadding
            }
        } else {
            lm.ensureLayout(forCharacterRange: NSRange(location: loc, length: 1))
            let g = lm.glyphIndexForCharacter(at: loc)
            if lm.isValidGlyphIndex(g) {
                frag = tlm.textBand(forGlyphAt: g)
                x = frag.minX + lm.location(forGlyphAt: g).x
            } else {
                frag = NSRect(x: 0, y: 0, width: 0, height: lineHeight)
                x = tc.lineFragmentPadding
            }
        }
        let o = textContainerOrigin
        return NSRect(x: floor(x + o.x), y: frag.minY + o.y, width: 2, height: frag.height)
    }

    var visibleCharacterRange: NSRange {
        guard let lm = layoutManager, let tc = textContainer else { return NSRange(location: 0, length: 0) }
        var rect = visibleRect
        rect.origin.x -= textContainerOrigin.x
        rect.origin.y -= textContainerOrigin.y
        // A noncontiguous glyph query alone can include estimated, offscreen lines.
        // Resolve just this viewport before using its character range for navigation.
        lm.ensureLayout(forBoundingRect: rect, in: tc)
        let gr = lm.glyphRange(forBoundingRect: rect, in: tc)
        return lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
    }

    // MARK: Drawing

    /// Document lines drawn as a full-width band, with a rule along the top of each block. Only commit
    /// tabs set this, to mark where each file's header starts in the patch.
    var lineBands: IndexSet? { didSet { needsDisplay = true } }

    private func drawLineBands(_ bands: IndexSet, in rect: NSRect, theme: Theme) {
        let lines = document.lines
        guard lines.count > 0, document.length > 0 else { return }
        let top = textContainerOrigin.y
        let first = lines.line(containing: characterIndexForInsertion(at: NSPoint(x: 0, y: max(0, rect.minY - top))))
        let last = lines.line(containing: characterIndexForInsertion(at: NSPoint(x: 0, y: rect.maxY - top)))
        guard first <= last else { return }
        for line in bands.intersection(IndexSet(integersIn: first...last)) {
            let r = lineRect(forCharacter: lines.start(of: line))
            let band = NSRect(x: rect.minX, y: r.minY, width: rect.width, height: r.height)
            // A tint of the text color shows on any theme, including translucent ones whose chrome is clear.
            theme.foreground.withAlphaComponent(0.07).setFill()
            band.fill()
            if !bands.contains(line - 1) {
                theme.foreground.withAlphaComponent(0.2).setFill()
                NSRect(x: rect.minX, y: r.minY, width: rect.width, height: 1).fill()
            }
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard layoutManager != nil, textContainer != nil else { return }
        let theme = ThemeManager.shared.active
        let settings = Settings.shared
        if let bands = lineBands { drawLineBands(bands, in: rect, theme: theme) }

        let visible = extraSelections.isEmpty ? nil : visibleCharacterRange
        if settings.highlightCurrentLine && extraSelections.count < 500 {
            theme.lineHighlight.setFill()
            var lastLineY: CGFloat = -1
            // Include the entire first and last logical lines when only part of a wrap is visible.
            let start = visible.map { document.lines.start(of: document.lines.line(containing: $0.location)) } ?? 0
            let lastVisibleLine = visible.map { document.lines.line(containing: NSMaxRange($0)) }
            for r in allSelections where r.length == 0 {
                if r.location < start { continue }
                if let lastVisibleLine, document.lines.line(containing: r.location) > lastVisibleLine { break }
                let lr = lineRect(forCharacter: r.location)
                if lr.minY != lastLineY && lr.intersects(rect) { lr.fill() }
                lastLineY = lr.minY
            }
        }

        if let diff = editor?.inlineDiff { drawInlineDiff(diff, in: rect, theme: theme) }

        let rulers = settings.rulerColumns
        if !rulers.isEmpty, let tc = textContainer {
            theme.guide.setFill()
            let left = textContainerOrigin.x + tc.lineFragmentPadding
            for column in rulers {
                let x = floor(left + CGFloat(column) * charWidth)
                if x >= rect.minX - 1 && x <= rect.maxX { NSRect(x: x, y: rect.minY, width: 1, height: rect.height).fill() }
            }
        }

        if settings.showIndentGuides { drawIndentGuides(in: rect, theme: theme) }

        if !findScope.isEmpty { drawFindScope(in: rect, theme: theme) }

        if !findMatches.isEmpty { drawFindMatches(in: rect, theme: theme) }

        let docLength = (string as NSString).length
        if !occurrenceRanges.isEmpty {
            theme.wordHighlight.setFill()
            for r in occurrenceRanges where r.length > 0 && NSMaxRange(r) <= docLength {
                for box in rects(for: r) where box.intersects(rect) {
                    NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: 1), xRadius: 3, yRadius: 3).fill()
                }
            }
        }

        if let visible {
            let color = window?.isKeyWindow == true ? theme.selection : theme.inactiveSelection
            color.setFill()
            for r in extraSelections(touching: visible) {
                let clipped = NSIntersectionRange(r, visible)
                guard clipped.length > 0 else { continue }
                for box in rects(for: clipped) where box.intersects(rect) { box.fill() }
            }
        }

        drawFoldPlaceholders(in: rect)

        if let (a, b) = bracketPair {
            theme.bracketMatch.setStroke()
            for i in [a, b] where i >= 0 && i < docLength {
                guard let box = rects(for: NSRange(location: i, length: 1)).first, box.intersects(rect) else { continue }
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 1.5), xRadius: 2, yRadius: 2)
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    /// Tints added and changed lines, and draws removed lines in the gaps opened above them.
    private func drawInlineDiff(_ diff: InlineDiff, in rect: NSRect, theme: Theme) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let tlm = tovriLayoutManager
        let o = textContainerOrigin
        let lines = document.lines
        let len = document.length
        let gr = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        let cr = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
        let first = lines.line(containing: cr.location)
        // The empty line after a final newline has no glyphs, so it is never in `cr`.
        let last = min(lines.line(containing: NSMaxRange(cr)) + 1, lines.count - 1, first + 2000)
        guard first <= last else { return }
        let deletedTint = (theme.color(.deleted) ?? .systemRed).withAlphaComponent(theme.isDark ? 0.14 : 0.12)
        let insertedTint = (theme.color(.inserted) ?? .systemGreen).withAlphaComponent(theme.isDark ? 0.11 : 0.10)
        let lh = lineHeight
        let textX = o.x + tc.lineFragmentPadding
        let textTop = tlm.baseline - document.font.ascender

        func drawRemoved(_ rows: [NSAttributedString], top: CGFloat) {
            guard !rows.isEmpty else { return }
            let band = NSRect(x: 0, y: top, width: bounds.width, height: CGFloat(rows.count) * lh)
            guard band.intersects(rect) else { return }
            deletedTint.setFill()
            band.intersection(rect).fill()
            let firstRow = max(0, Int((rect.minY - top) / lh))
            let lastRow = min(rows.count - 1, Int((rect.maxY - top) / lh))
            guard firstRow <= lastRow else { return }
            for i in firstRow...lastRow { rows[i].draw(at: NSPoint(x: textX, y: top + CGFloat(i) * lh + textTop)) }
        }

        for line in first...last {
            let start = lines.start(of: line)
            if !tlm.folds.isEmpty, tlm.fold(hiding: start) != nil { continue }
            let frag: NSRect
            let band: NSRect
            if start >= len && (len == 0 || text.character(at: len - 1) == 10) {
                frag = lm.extraLineFragmentRect
                band = tlm.extraTextBand
                if frag.height == 0 { continue }
            } else {
                guard start < len || line == lines.count - 1 else { continue }
                let g = lm.glyphIndexForCharacter(at: min(start, len - 1))
                frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                band = tlm.textBand(forGlyphAt: g)
            }
            let top = frag.minY + o.y
            if top > rect.maxY { break }
            if band.minY > frag.minY + 0.5 { drawRemoved(diff.rows(at: line, document: document), top: top) }
            if line == lines.count - 1, tlm.trailingGapHeight > 0, len > 0 {
                let end = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: len - 1), effectiveRange: nil)
                drawRemoved(diff.rows(at: InlineDiff.trailingKey, document: document), top: end.maxY - tlm.trailingGapHeight + o.y)
            }
            if diff.changed.contains(line) {
                let lr = lineRect(forCharacter: start)
                if lr.intersects(rect) {
                    insertedTint.setFill()
                    lr.intersection(rect).fill()
                }
            }
        }
    }

    private func drawIndentGuides(in rect: NSRect, theme: Theme) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let origin = textContainerOrigin
        let gr = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        let cr = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
        let lines = document.lines
        let s = text
        let len = s.length
        guard len > 0 else { return }
        let first = lines.line(containing: cr.location)
        let last = min(lines.line(containing: NSMaxRange(cr)), first + 400)
        let tab = max(1, document.indentWidth)
        let step = CGFloat(tab) * charWidth
        let x0 = origin.x + tc.lineFragmentPadding
        theme.guide.setFill()

        func indent(of line: Int) -> Int? {
            let r = lines.range(of: line, textLength: len)
            var cols = 0
            var i = r.location
            let end = NSMaxRange(r)
            while i < end {
                let c = s.character(at: i)
                if c == 32 { cols += 1 } else if c == 9 { cols += tab - cols % tab } else { return cols }
                i += 1
            }
            return nil
        }

        var nextCache: (line: Int, cols: Int)? = nil
        let tlm = tovriLayoutManager
        var guides: [CGRect] = []
        for line in first...last {
            if !tlm.folds.isEmpty, tlm.fold(hiding: lines.start(of: line)) != nil { continue }
            var cols: Int
            if let c = indent(of: line) {
                cols = c
            } else {
                if let n = nextCache, n.line > line {
                    cols = n.cols
                } else {
                    var k = line + 1
                    cols = 0
                    while k < lines.count && k < line + 200 {
                        if let c = indent(of: k) { cols = c; break }
                        k += 1
                    }
                    nextCache = (k, cols)
                }
            }
            let levels = (cols + tab - 1) / tab
            guard levels > 0 else { continue }
            let lr = lineRect(forCharacter: lines.start(of: line))
            guard lr.intersects(rect) else { continue }
            let firstGuide = max(0, Int(floor((rect.minX - x0) / max(1, step))))
            let lastGuide = min(levels, max(0, Int(ceil((rect.maxX - x0) / max(1, step)))))
            guard firstGuide < lastGuide else { continue }
            for k in firstGuide..<lastGuide {
                guides.append(CGRect(x: floor(x0 + CGFloat(k) * step), y: lr.minY, width: 1, height: lr.height))
            }
        }
        // One call for the whole screen instead of one per guide per line.
        if !guides.isEmpty { NSGraphicsContext.current?.cgContext.fill(guides) }
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        // Also called while the text view is set up or torn down, without a layout manager.
        if (layoutManager as? TovriLayoutManager)?.hasGaps == true { fitInsertionIndicators() }
    }

    /// The system caret spans its whole line fragment; next to removed lines that fragment also
    /// holds the gap above the text, so the caret is cut back to the text row.
    func fitInsertionIndicators() {
        guard selectedRange().length == 0 else { return }
        let band = caretRect(at: selectedRange().location)
        for case let indicator as NSTextInsertionIndicator in subviews where abs(indicator.frame.height - band.height) > 1 {
            indicator.frame = NSRect(x: indicator.frame.minX, y: band.minY, width: indicator.frame.width, height: band.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !extraSelections.isEmpty, extraCaretsVisible, window?.isKeyWindow == true, window?.firstResponder === self else { return }
        ThemeManager.shared.active.caret.setFill()
        for r in visibleExtraCarets {
            let cr = caretRect(at: NSMaxRange(r))
            if cr.intersects(dirtyRect) { cr.fill() }
        }
    }

    private var lastLineHighlightRect: NSRect?

    /// Redraw just the previous and current line for a single caret. With multiple carets,
    /// redrawing the viewport avoids forcing layout for distant lines.
    func invalidateCurrentLineHighlights() {
        if let lastLineHighlightRect { setNeedsDisplay(lastLineHighlightRect) }
        if selectedRange().length > 0 && extraSelections.isEmpty {
            // Wrapping or a scroll can move the previously painted line.
            if lastLineHighlightRect != nil { setNeedsDisplay(visibleRect) }
            lastLineHighlightRect = nil
            return
        }
        guard selectedRange().location <= document.length else { return }
        let rect = extraSelections.isEmpty ? lineRect(forCharacter: selectedRange().location) : visibleRect
        setNeedsDisplay(rect)
        lastLineHighlightRect = rect
    }

    func setFindMatches(_ matches: [NSRange], current: NSRange?) {
        let hadAny = !findMatches.isEmpty
        findMatches = matches
        currentFindMatch = current
        if hadAny || !matches.isEmpty { setNeedsDisplay(visibleRect) }
    }

    private func drawFindScope(in rect: NSRect, theme: Theme) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let o = textContainerOrigin
        let gr = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        let visible = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
        theme.inactiveSelection.setFill()
        for s in findScope {
            let r = NSIntersectionRange(s, visible)
            guard r.length > 0 else { continue }
            for box in rects(for: r) where box.intersects(rect) { box.fill() }
        }
    }

    private func drawFindMatches(in rect: NSRect, theme: Theme) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let o = textContainerOrigin
        let gr = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        let cr = lm.characterRange(forGlyphRange: gr, actualGlyphRange: nil)
        let start = cr.location, end = NSMaxRange(cr)
        var lo = 0, hi = findMatches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(findMatches[mid]) < start { lo = mid + 1 } else { hi = mid }
        }
        var i = lo
        var drawn = 0
        while i < findMatches.count && findMatches[i].location <= end && drawn < 5000 {
            let m = findMatches[i]
            let isCurrent = m == currentFindMatch
            (isCurrent ? theme.findCurrent : theme.findMatch).setFill()
            let boxes = m.length == 0 ? [caretRect(at: m.location)] : rects(for: m)
            for box in boxes where box.intersects(rect) {
                NSBezierPath(roundedRect: box.insetBy(dx: -1, dy: 1), xRadius: 3, yRadius: 3).fill()
            }
            i += 1
            drawn += 1
        }
    }

    // MARK: Multiple selections

    /// Selections are sorted and disjoint. Include both edges for zero-width carets,
    /// and a selection starting above the viewport if it continues onto the screen.
    func extraSelections(touching visible: NSRange) -> ArraySlice<NSRange> {
        var lo = 0, hi = extraSelections.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(extraSelections[mid]) < visible.location { lo = mid + 1 } else { hi = mid }
        }
        return extraSelections[lo...].prefix { $0.location <= NSMaxRange(visible) }
    }

    private var visibleExtraCarets: ArraySlice<NSRange> {
        let visible = visibleCharacterRange
        return extraSelections(touching: visible).prefix { NSMaxRange($0) <= NSMaxRange(visible) }
    }

    var allSelections: [NSRange] {
        let primary = selectedRange()
        if extraSelections.isEmpty { return [primary] }
        return EditorTextView.normalize(extraSelections + [primary])
    }

    static func normalize(_ ranges: [NSRange]) -> [NSRange] {
        let sorted = ranges.sorted { $0.location < $1.location || ($0.location == $1.location && $0.length < $1.length) }
        var out: [NSRange] = []
        for r in sorted {
            if let last = out.last, r.location < NSMaxRange(last) || r.location == last.location {
                out[out.count - 1] = NSUnionRange(last, r)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Snaps `r`'s endpoints off the middle of UTF-16 surrogate pairs.
    func snappedRange(_ r: NSRange) -> NSRange {
        let len = document.length
        let rawLoc = min(max(0, r.location), len)
        let rawEnd = min(max(rawLoc, NSMaxRange(r)), len)
        func snap(_ idx: Int) -> Int {
            guard idx > 0 && idx < len else { return idx }
            if UTF16.isTrailSurrogate(text.character(at: idx)) && UTF16.isLeadSurrogate(text.character(at: idx - 1)) {
                return idx - 1
            }
            return idx
        }
        let loc = snap(rawLoc)
        let end = snap(rawEnd)
        return NSRange(location: loc, length: max(0, end - loc))
    }

    func setAllSelections(_ ranges: [NSRange], primaryLocation: Int? = nil, scroll: Bool = true) {
        let clamped = ranges.map(snappedRange)
        let merged = EditorTextView.normalize(clamped)
        guard !merged.isEmpty else { return }
        var pi = merged.count - 1
        if let p = primaryLocation {
            let sp = snappedRange(NSRange(location: p, length: 0)).location
            if let idx = merged.firstIndex(where: { NSLocationInRange(sp, $0) || $0.location == sp || NSMaxRange($0) == sp }) {
                pi = idx
            }
        }
        isSettingMulti = true
        setSelectedRange(merged[pi])
        var extras = merged
        extras.remove(at: pi)
        extraSelections = extras
        isSettingMulti = false
        caretGoalColumn = nil
        singleGoalX = nil
        singleAnchor = merged.count == 1 && merged[0].length == 0 ? merged[0].location : nil
        multiAnchors.removeAll()
        multiGoalX.removeAll()
        if scroll { scrollRangeToVisible(merged[pi]) }
        updateBracketMatch()
        updateOccurrences()
        editor?.selectionDidChange()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if !isSettingMulti && !stillSelecting && ranges.count > 1 {
            setAllSelections(ranges.map(\.rangeValue), scroll: false)
            return
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if ranges.count == 1, let r = ranges.first?.rangeValue {
            if r.length == 0 {
                singleAnchor = r.location
            } else if let a = singleAnchor, a == r.location || a == NSMaxRange(r) {
                // Keep `singleAnchor`: one end of the selection stayed at the anchor.
            } else {
                singleAnchor = nil
            }
        } else {
            singleAnchor = nil
        }
        if !isSettingMulti && !stillSelecting {
            if !extraSelections.isEmpty { extraSelections = [] }
            wholeWordNeedle = nil
            caretGoalColumn = nil
            singleGoalX = nil
            if !multiAnchors.isEmpty || !multiGoalX.isEmpty {
                multiAnchors.removeAll()
                multiGoalX.removeAll()
            }
        }
    }

    private func extraSelectionsChanged(_ old: [NSRange]) {
        if old.isEmpty && extraSelections.isEmpty { return }
        setNeedsDisplay(visibleRect)
        if extraSelections.isEmpty {
            blinkTimer?.invalidate()
            blinkTimer = nil
        } else if blinkTimer == nil {
            extraCaretsVisible = true
            let t = Timer(timeInterval: 0.55, repeats: true) { [weak self] _ in
                guard let self, self.window?.isKeyWindow == true, self.window?.firstResponder === self else { return }
                self.extraCaretsVisible.toggle()
                for r in self.visibleExtraCarets {
                    self.setNeedsDisplay(self.caretRect(at: NSMaxRange(r)).insetBy(dx: -1, dy: 0))
                }
            }
            RunLoop.main.add(t, forMode: .common)
            blinkTimer = t
        }
        if !isSettingMulti { editor?.selectionDidChange() }
    }

    /// Applies non-overlapping edits as a single undoable change. With `keepFolds`, folds that the
    /// edits leave intact or only change inside stay folded, and `addedFolds` (in the edited
    /// text's coordinates) are folded too.
    func performEdits(_ edits: [TextEdit], selection: SelectionUpdate = .fromEdits, actionName: String? = nil,
                      keepFolds: Bool = false, addedFolds: [NSRange] = []) {
        guard let storage = textStorage, !document.isReadOnly else { NSSound.beep(); return }
        let sorted = edits.sorted {
            $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length < $1.range.length
        }
        var filtered: [TextEdit] = []
        var logicalEdits: [TextEdit] = []
        var lastEnd = -1
        for e in sorted where e.range.location >= lastEnd {
            // AppKit gets coalesced replacements, but every requested edit keeps its own caret
            // and boundary mapping, including insertions at the same position.
            logicalEdits.append(e)
            if let last = filtered.last,
               NSMaxRange(last.range) == e.range.location,
               (last.range.length == 0 || last.text.isEmpty),
               e.range.length == 0 {
                let combined = last.text + e.text
                filtered[filtered.count - 1] = TextEdit(last.range, combined)
                continue
            }
            filtered.append(e)
            lastEnd = NSMaxRange(e.range)
        }
        guard !filtered.isEmpty else { return }
        let oldSelections = allSelections
        let foldsBefore = keepFolds ? tovriLayoutManager.folds : []

        breakUndoCoalescing()
        // NSTextView's undo restores one selection. These run around its text change, so undo and
        // redo bring back every caret.
        let restoresCarets = oldSelections.count > 1
        if restoresCarets { registerSelectionUndo(apply: oldSelections, inverse: nil) }
        let updatedBookmarks: [Int]? = document.bookmarks.isEmpty ? nil : Bookmarks.adjustedForEdits(
            document.bookmarks.lines,
            edits: filtered.map { ($0.range, $0.text) },
            index: document.lines,
            textLength: document.length
        )
        let attrs = typingAttributes
        if filtered.count > 256 {
            // shouldChangeText(inRanges:) is quadratic in the number of ranges (Replace All with
            // 40k matches took 10 s), so many edits become one replacement of the span they cover.
            let start = filtered[0].range.location
            let end = filtered.map { NSMaxRange($0.range) }.max() ?? start
            let span = NSRange(location: start, length: end - start)
            var combined = ""
            var pos = start
            for e in filtered {
                combined += text.substring(with: NSRange(location: pos, length: e.range.location - pos))
                combined += e.text
                pos = NSMaxRange(e.range)
            }
            combined += text.substring(with: NSRange(location: pos, length: end - pos))
            guard shouldChangeText(in: span, replacementString: combined) else { return }
            isSettingMulti = true
            document.suppressBookmarkAdjust = true
            storage.beginEditing()
            storage.replaceCharacters(in: span, with: NSAttributedString(string: combined, attributes: attrs))
            storage.endEditing()
            document.suppressBookmarkAdjust = false
        } else {
            let ranges = filtered.map { NSValue(range: $0.range) }
            let strings = filtered.map { $0.text }
            guard shouldChangeText(inRanges: ranges, replacementStrings: strings) else { return }
            isSettingMulti = true
            document.suppressBookmarkAdjust = true
            storage.beginEditing()
            for e in filtered.reversed() {
                storage.replaceCharacters(in: e.range, with: NSAttributedString(string: e.text, attributes: attrs))
            }
            storage.endEditing()
            document.suppressBookmarkAdjust = false
        }
        didChangeText()
        isSettingMulti = false
        if let updatedBookmarks { document.setBookmarksWithUndo(updatedBookmarks) }
        if let name = actionName { undoManager?.setActionName(name) }
        if keepFolds, let editor, !foldsBefore.isEmpty || !addedFolds.isEmpty {
            editor.applyFolds(EditorTextView.mapFolds(foldsBefore, through: logicalEdits) + addedFolds)
        }

        switch selection {
        case .fromEdits:
            var delta = 0
            var sels: [NSRange] = []
            for e in logicalEdits {
                let base = e.range.location + delta
                sels.append(NSRange(location: base + e.selection.location, length: e.selection.length))
                delta += e.text.utf16.count - e.range.length
            }
            setAllSelections(sels)
        case .preserve:
            setAllSelections(EditorTextView.mapSelections(oldSelections, through: logicalEdits), scroll: false)
        case .custom(let sels):
            setAllSelections(sels)
        case .none:
            break
        }
        if restoresCarets || allSelections.count > 1 { registerSelectionUndo(apply: nil, inverse: allSelections) }
        breakUndoCoalescing()
    }

    /// Registers an undo step that selects `apply` (if any) and registers its own inverse, so the
    /// step keeps working through repeated undo and redo.
    private func registerSelectionUndo(apply: [NSRange]?, inverse: [NSRange]?) {
        undoManager?.registerUndo(withTarget: self) { tv in
            if let apply { tv.setAllSelections(apply) }
            tv.registerSelectionUndo(apply: inverse, inverse: apply)
        }
    }

    /// Folds still valid after `edits` (sorted, non-overlapping), moved to the edited text. A fold
    /// survives edits before it, after it, or strictly inside its hidden text.
    static func mapFolds(_ folds: [NSRange], through edits: [TextEdit]) -> [NSRange] {
        var out: [NSRange] = []
        var i = 0
        var delta = 0
        for f in folds {
            while i < edits.count && NSMaxRange(edits[i].range) <= f.location {
                delta += edits[i].text.utf16.count - edits[i].range.length
                i += 1
            }
            var length = f.length
            var keep = true
            var j = i
            while j < edits.count && edits[j].range.location < NSMaxRange(f) {
                let e = edits[j]
                guard e.range.location > f.location && NSMaxRange(e.range) <= NSMaxRange(f) else { keep = false; break }
                length += e.text.utf16.count - e.range.length
                j += 1
            }
            if keep && length > 0 { out.append(NSRange(location: f.location + delta, length: length)) }
        }
        return out
    }

    /// Both lists are in document order, so each edit only needs to be passed once,
    /// even when a command like Indent touches thousands of selections.
    private static func mapSelections(_ selections: [NSRange], through edits: [TextEdit]) -> [NSRange] {
        var i = 0
        var delta = 0
        func offset(_ p: Int) -> Int {
            while i < edits.count && edits[i].range.location <= p {
                let e = edits[i]
                if NSMaxRange(e.range) > p {
                    return e.range.location + delta + min(p - e.range.location, e.text.utf16.count)
                }
                delta += e.text.utf16.count - e.range.length
                i += 1
            }
            return p + delta
        }
        return selections.map { range in
            let start = offset(range.location)
            return NSRange(location: start, length: offset(NSMaxRange(range)) - start)
        }
    }

    func replace(_ range: NSRange, with string: String, select: NSRange? = nil) {
        performEdits([TextEdit(range, string, selection: select)], selection: .fromEdits)
    }

    // MARK: Edit tracking

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if document.isReadOnly { NSSound.beep(); return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        if document.isReadOnly { NSSound.beep(); return false }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    // MARK: Character helpers

    @inline(__always) func char(_ i: Int) -> UInt16 { (i >= 0 && i < document.length) ? text.character(at: i) : 0 }

    func lineRange(at loc: Int) -> NSRange { document.lines.range(of: document.lines.line(containing: loc), textLength: document.length) }
    func fullLineRange(at loc: Int) -> NSRange { document.lines.fullRange(of: document.lines.line(containing: loc), textLength: document.length) }

    func leadingWhitespace(ofLineAt loc: Int, upTo limit: Int? = nil) -> String {
        let r = lineRange(at: loc)
        var i = r.location
        let end = min(NSMaxRange(r), limit ?? Int.max)
        while i < end, isSpaceU(char(i)) { i += 1 }
        return text.substring(with: NSRange(location: r.location, length: i - r.location))
    }

    func isWordChar(_ c: UInt16) -> Bool {
        if isWordU(c) { return true }
        let extra = language.identifierChars.utf16
        return extra.contains(c) && c != 45
    }

    // TextKit offsets are UTF-16. Classify both halves of a supplementary
    // character together so emoji separate words and non-BMP letters don't.
    private func isProseWordUnit(at i: Int) -> Bool {
        let c = char(i)
        if c < 128 { return isAlnumU(c) }
        let scalar: Unicode.Scalar?
        if UTF16.isLeadSurrogate(c) || UTF16.isTrailSurrogate(c) {
            let start = UTF16.isLeadSurrogate(c) ? i : i - 1
            let high = char(start), low = char(start + 1)
            guard UTF16.isLeadSurrogate(high), UTF16.isTrailSurrogate(low) else { return false }
            scalar = Unicode.Scalar(CFStringGetLongCharacterForSurrogatePair(high, low))
        } else {
            scalar = Unicode.Scalar(c)
        }
        guard let scalar, !scalar.properties.isVariationSelector else { return false }
        // Alphanumerics includes combining marks, including dependent vowels.
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private func isWordUnit(at i: Int, prose: Bool) -> Bool {
        guard prose else { return isWordChar(char(i)) }
        switch char(i) {
        case 39, 0x2019, 0x200C, 0x200D:
            // Apostrophes and script joiners belong only inside a word.
            return isProseWordUnit(at: i - 1) && isProseWordUnit(at: i + 1)
        default:
            return isProseWordUnit(at: i)
        }
    }

    func hasWordBoundaries(_ range: NSRange, prose: Bool) -> Bool {
        !isWordUnit(at: range.location - 1, prose: prose) && !isWordUnit(at: NSMaxRange(range), prose: prose)
    }

    func wordRange(at loc: Int, limit: Int = Int.max) -> NSRange? {
        let prose = document.isProse
        var a = loc, b = loc
        while a > 0 && b - a <= limit && isWordUnit(at: a - 1, prose: prose) { a -= 1 }
        while b < document.length && b - a <= limit && isWordUnit(at: b, prose: prose) { b += 1 }
        return b > a && b - a <= limit ? NSRange(location: a, length: b - a) : nil
    }

    struct ReadingAnchor {
        let index: Int
        let offset: CGPoint
    }

    // A pixel offset alone loses the paragraph on a change of wrap width or font.
    func readingAnchor(at point: CGPoint? = nil) -> ReadingAnchor? {
        guard let clip = enclosingScrollView?.contentView, !clip.bounds.isEmpty, document.length > 0 else { return nil }
        let bounds = clip.bounds
        let target = point ?? CGPoint(x: bounds.minX + 1, y: bounds.minY + lineHeight / 2)
        let index = characterIndexForInsertion(at: target)
        guard index <= document.length else { return nil }
        let rect = caretRect(at: index)
        return ReadingAnchor(index: index, offset: CGPoint(x: rect.minX - bounds.minX, y: rect.minY - bounds.minY))
    }

    func restoreReadingAnchor(_ anchor: ReadingAnchor, horizontal: Bool = false) {
        guard let sv = enclosingScrollView, anchor.index <= document.length else { return }
        let clip = sv.contentView
        let rect = caretRect(at: anchor.index)
        setFrameSize(frame.size)
        let x = horizontal && textContainer?.widthTracksTextView == false ? rect.minX - anchor.offset.x : clip.bounds.minX
        let y = rect.minY - min(max(0, clip.bounds.height - lineHeight), max(-lineHeight, anchor.offset.y))
        clip.scroll(to: constrainedScrollPosition(CGPoint(x: x, y: y)))
        sv.reflectScrolledClipView(clip)
    }

    private var gestureSize: CGFloat?
    private var zoomAnchor: ReadingAnchor?
    private var initialSize: CGFloat?

    override func magnify(with event: NSEvent) {
        guard Settings.shared.pinchZoom else { super.magnify(with: event); return }
        if event.phase == .began || gestureSize == nil {
            initialSize = Settings.shared.fontSize
            gestureSize = initialSize
            zoomAnchor = readingAnchor(at: convert(event.locationInWindow, from: nil))
        }
        let size = min(72, max(6, (gestureSize ?? Settings.shared.fontSize) * (1 + event.magnification)))
        gestureSize = size
        let next = event.phase == .cancelled ? (initialSize ?? size) : size.rounded()
        if next != Settings.shared.fontSize {
            Settings.shared.fontSize = next
            Settings.shared.reloadFromDefaults()
            editor?.layoutSubtreeIfNeeded()
            if let zoomAnchor { restoreReadingAnchor(zoomAnchor, horizontal: true) }
        }
        if event.phase == .cancelled || event.phase == .ended {
            gestureSize = nil
            zoomAnchor = nil
        }
    }

    // MARK: Typing

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        Perf.measure("insertText", threshold: 12) { insertTextImpl(insertString, replacementRange: replacementRange) }
    }

    private func insertTextImpl(_ insertString: Any, replacementRange: NSRange) {
        guard isEditable, !document.isReadOnly else { return }
        let str = (insertString as? String) ?? (insertString as? NSAttributedString)?.string ?? ""
        if hasMarkedText() && !extraSelections.isEmpty {
            commitMarkedTextAtAllCarets(insertString, str, replacementRange: replacementRange)
            return
        }
        if hasMarkedText() || replacementRange.location != NSNotFound {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        if !extraSelections.isEmpty {
            multiInsert(str)
            if CompletionController.shared.isVisible { CompletionController.shared.show(for: self, explicit: true) }
            return
        }
        if str.utf16.count == 1, Settings.shared.autoCloseBrackets, handleAutoPair(str.utf16.first!) {
            CompletionController.shared.textDidChange(in: self)
            return
        }
        super.insertText(insertString, replacementRange: replacementRange)
        if str.utf16.count == 1, Settings.shared.autoIndent, let c = str.utf16.first, language.dedentChars.utf16.contains(c) {
            electricDedent()
        }
        CompletionController.shared.textDidChange(in: self)
    }

    private func multiInsert(_ s: String) {
        let sels = allSelections
        if s.utf16.count == 1, Settings.shared.autoCloseBrackets, let c = s.utf16.first {
            let actions = sels.map { pairAction(c, at: $0) }
            if actions.allSatisfy({ if case .typeOver = $0 { return true } else { return false } }) {
                setAllSelections(sels.map { NSRange(location: $0.location + 1, length: 0) })
                return
            }
            if !actions.allSatisfy({ if case .none = $0 { return true } else { return false } }) {
                performEdits(zip(sels, actions).map { r, action -> TextEdit in
                    switch action {
                    // Typed over by writing the same character again, so all carets stay one edit.
                    case .typeOver: return TextEdit(NSRange(location: r.location, length: 1), s)
                    case .wrap(let w): return TextEdit(r, w, selection: NSRange(location: 1, length: r.length))
                    case .pair(let p): return TextEdit(r, p, selection: NSRange(location: 1, length: 0))
                    case .none: return TextEdit(r, s)
                    }
                })
                return
            }
        }
        performEdits(sels.map { TextEdit($0, s) })
    }

    private enum PairAction {
        /// Step over the closing character already after the caret.
        case typeOver
        /// Surround the selection: the replacement text.
        case wrap(String)
        /// Insert the opening and closing character.
        case pair(String)
        case none
    }

    /// What typing `c` with auto-closing brackets does at `sel`.
    private func pairAction(_ c: UInt16, at sel: NSRange) -> PairAction {
        if isAutomaticQuoteSubstitutionEnabled && (c == 34 || c == 39) { return .none }
        let loc = sel.location
        let next = char(NSMaxRange(sel))
        let closer = pairCloser(for: c)
        let isQuote = closer == c
        if sel.length == 0 && isCloser(c) && next == c && (!isQuote || char(loc - 1) != 92) { return .typeOver }
        guard let close = closer else { return .none }
        let open = String(utf16CodeUnits: [c], count: 1)
        let closeS = String(utf16CodeUnits: [close], count: 1)
        if sel.length > 0 {
            let inner = text.substring(with: sel)
            if inner.contains("\n") && isQuote { return .none }
            return .wrap(open + inner + closeS)
        }
        let okNext = next == 0 || next == 10 || isSpaceU(next) || isCloser(next) || next == 44 || next == 59 || next == 58
        guard okNext else { return .none }
        if isQuote {
            let prev = char(loc - 1)
            if isWordChar(prev) || prev == c || prev == 92 { return .none }
        }
        return .pair(open + closeS)
    }

    // MARK: Marked text with multiple carets

    /// Composing text (dead keys, input methods) is shown at the primary caret only; the other
    /// carets are shifted along with it and get the committed text.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard !extraSelections.isEmpty else {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        guard isEditable, !document.isReadOnly else { return }
        let before = document.length
        let baseAt = hasMarkedText() ? markedRange().location : self.selectedRange().location
        let at = replacementRange.location != NSNotFound ? min(baseAt, replacementRange.location) : baseAt
        isSettingMulti = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isSettingMulti = false
        shiftExtraSelections(after: at, by: document.length - before)
    }

    override func unmarkText() {
        let hadMarked = hasMarkedText()
        let marked = hadMarked ? markedRange() : NSRange(location: NSNotFound, length: 0)
        super.unmarkText()
        guard hadMarked, marked.location != NSNotFound, marked.length > 0,
              NSMaxRange(marked) <= document.length, !extraSelections.isEmpty else { return }
        replicateMarkedCommit(text.substring(with: marked))
    }

    private func shiftExtraSelections(after loc: Int, by delta: Int) {
        guard delta != 0 else { return }
        isSettingMulti = true
        extraSelections = extraSelections.map { $0.location > loc ? NSRange(location: $0.location + delta, length: $0.length) : $0 }
        isSettingMulti = false
    }

    private func commitMarkedTextAtAllCarets(_ insertString: Any, _ str: String, replacementRange: NSRange) {
        let marked = markedRange()
        let anchor = marked.location != NSNotFound ? marked.location : selectedRange().location
        let before = document.length
        isSettingMulti = true
        super.insertText(insertString, replacementRange: replacementRange)
        isSettingMulti = false
        shiftExtraSelections(after: anchor, by: document.length - before)
        replicateMarkedCommit(str)
    }

    private func replicateMarkedCommit(_ str: String) {
        guard !extraSelections.isEmpty else { return }
        let extras = EditorTextView.normalize(extraSelections)
        guard !str.isEmpty || extras.contains(where: { $0.length > 0 }) else { return }
        let primary = selectedRange()
        let n = str.utf16.count
        var sels: [NSRange] = []
        var delta = 0
        var primaryPlaced = false
        for r in extras {
            if !primaryPlaced && primary.location < r.location {
                sels.append(NSRange(location: primary.location + delta, length: 0))
                primaryPlaced = true
            }
            sels.append(NSRange(location: r.location + delta + n, length: 0))
            delta += n - r.length
        }
        if !primaryPlaced { sels.append(NSRange(location: primary.location + delta, length: 0)) }
        performEdits(extras.map { TextEdit($0, str) }, selection: .custom(sels))
    }

    private func pairCloser(for c: UInt16) -> UInt16? {
        let pairs = Array(language.autoPairs.utf16)
        var i = 0
        while i + 1 < pairs.count {
            if pairs[i] == c { return pairs[i + 1] }
            i += 2
        }
        return nil
    }

    private func isCloser(_ c: UInt16) -> Bool {
        let pairs = Array(language.autoPairs.utf16)
        var i = 1
        while i < pairs.count {
            if pairs[i] == c { return true }
            i += 2
        }
        return false
    }

    private func handleAutoPair(_ c: UInt16) -> Bool {
        let sel = selectedRange()
        switch pairAction(c, at: sel) {
        case .typeOver:
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        case .wrap(let wrapped):
            if shouldChangeText(in: sel, replacementString: wrapped) {
                textStorage?.replaceCharacters(in: sel, with: NSAttributedString(string: wrapped, attributes: typingAttributes))
                didChangeText()
                setSelectedRange(NSRange(location: sel.location + 1, length: sel.length))
            }
        case .pair(let pair):
            super.insertText(pair, replacementRange: sel)
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        case .none:
            return false
        }
        return true
    }

    private func electricDedent() {
        let loc = selectedRange().location
        let r = lineRange(at: loc)
        let before = text.substring(with: NSRange(location: r.location, length: loc - r.location))
        guard before.count >= 2, before.dropLast().allSatisfy({ $0 == " " || $0 == "\t" }) else { return }
        guard let match = matchingBracket(at: loc - 1) else { return }
        let target = leadingWhitespace(ofLineAt: match)
        let current = String(before.dropLast())
        guard target != current else { return }
        let wsRange = NSRange(location: r.location, length: current.utf16.count)
        if shouldChangeText(in: wsRange, replacementString: target) {
            textStorage?.replaceCharacters(in: wsRange, with: NSAttributedString(string: target, attributes: typingAttributes))
            didChangeText()
            setSelectedRange(NSRange(location: r.location + target.utf16.count + 1, length: 0))
        }
    }

    override func insertNewline(_ sender: Any?) {
        if CompletionController.shared.isVisible && CompletionController.shared.accept() { return }
        if document.isFindResults { editor?.openFindResult(at: selectedRange().location); return }
        if !extraSelections.isEmpty {
            performEdits(allSelections.map { r in TextEdit(r, "\n" + leadingWhitespace(ofLineAt: r.location, upTo: r.location)) })
            return
        }
        guard Settings.shared.autoIndent else { super.insertNewline(sender); return }
        let sel = selectedRange()
        let loc = sel.location
        let indent = leadingWhitespace(ofLineAt: loc, upTo: loc)
        var k = loc - 1
        let lineStart = lineRange(at: loc).location
        while k >= lineStart && isSpaceU(char(k)) { k -= 1 }
        let prev = k >= lineStart ? char(k) : 0
        let next = char(NSMaxRange(sel))
        let opens = language.indentAfter.utf16
        var extra = ""
        if opens.contains(prev) || (language.indentAfterColon && prev == 58) { extra = indentUnit }
        if !extra.isEmpty, let close = pairCloser(for: prev), close == next, close != prev {
            let insert = "\n" + indent + extra + "\n" + indent
            replace(sel, with: insert, select: NSRange(location: 1 + indent.utf16.count + extra.utf16.count, length: 0))
            return
        }
        let insert = "\n" + indent + extra
        super.insertText(insert, replacementRange: sel)
        trimWhitespaceOnlyLine(before: lineStart, originalIndent: indent)
    }

    private func trimWhitespaceOnlyLine(before lineStart: Int, originalIndent: String) {
        let r = lineRange(at: lineStart)
        guard r.length > 0, r.length == originalIndent.utf16.count else { return }
        let content = text.substring(with: r)
        guard content.allSatisfy({ $0 == " " || $0 == "\t" }) else { return }
        let caret = selectedRange().location
        if shouldChangeText(in: r, replacementString: "") {
            textStorage?.replaceCharacters(in: r, with: "")
            didChangeText()
            setSelectedRange(NSRange(location: caret - r.length, length: 0))
        }
    }

    override func insertTab(_ sender: Any?) {
        if CompletionController.shared.isVisible && CompletionController.shared.accept() { return }
        let sels = allSelections
        if sels.contains(where: { r in r.length > 0 && text.substring(with: r).contains("\n") }) {
            indentLines(sender)
            return
        }
        let edits = sels.map { r -> TextEdit in
            if document.indentUsesTabs { return TextEdit(r, "\t") }
            let lineStart = lineRange(at: r.location).location
            let col = visualColumn(of: r.location, lineStart: lineStart)
            let n = document.indentWidth - col % document.indentWidth
            return TextEdit(r, String(repeating: " ", count: n))
        }
        if sels.count == 1, let e = edits.first {
            super.insertText(e.text, replacementRange: e.range)
        } else {
            performEdits(edits)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        outdentLines(sender)
    }

    /// Reads the line in blocks: the status bar asks on every caret move, and a minified file
    /// can hold megabytes on one line.
    func visualColumn(of loc: Int, lineStart: Int) -> Int {
        var col = 0
        let tab = document.indentWidth
        let s = text
        let end = min(loc, s.length)
        var i = max(0, lineStart)
        if i < end {
            let chunk = min(end - i, 4096)
            let buf = UnsafeMutablePointer<unichar>.allocate(capacity: chunk)
            defer { buf.deallocate() }
            while i < end {
                let n = min(chunk, end - i)
                s.getCharacters(buf, range: NSRange(location: i, length: n))
                for k in 0..<n {
                    if buf[k] == 9 { col += tab - col % tab } else { col += 1 }
                }
                i += n
            }
        }
        return col + max(0, loc - i)
    }

    override func deleteBackward(_ sender: Any?) {
        if deleteSelectionIfNeeded() { return }
        if !extraSelections.isEmpty {
            let edits = allSelections.compactMap { r -> TextEdit? in
                if r.length > 0 { return TextEdit(r, "") }
                guard r.location > 0 else { return nil }
                return TextEdit(text.rangeOfComposedCharacterSequence(at: r.location - 1), "")
            }
            performEdits(edits)
            return
        }
        let sel = selectedRange()
        if sel.length == 0 && sel.location > 0 {
            let loc = sel.location
            let prev = char(loc - 1)
            if Settings.shared.autoCloseBrackets, let close = pairCloser(for: prev), char(loc) == close {
                let r = NSRange(location: loc - 1, length: 2)
                if shouldChangeText(in: r, replacementString: "") {
                    textStorage?.replaceCharacters(in: r, with: "")
                    didChangeText()
                    setSelectedRange(NSRange(location: loc - 1, length: 0))
                }
                CompletionController.shared.textDidChange(in: self)
                return
            }
            if !document.indentUsesTabs && prev == 32 {
                let lineStart = lineRange(at: loc).location
                var k = loc
                while k > lineStart && char(k - 1) == 32 { k -= 1 }
                if k == lineStart && loc > lineStart {
                    let col = loc - lineStart
                    let w = document.indentWidth
                    let remove = col % w == 0 ? w : col % w
                    let r = NSRange(location: loc - remove, length: remove)
                    if shouldChangeText(in: r, replacementString: "") {
                        textStorage?.replaceCharacters(in: r, with: "")
                        didChangeText()
                        setSelectedRange(NSRange(location: r.location, length: 0))
                    }
                    return
                }
            }
        }
        super.deleteBackward(sender)
        CompletionController.shared.textDidChange(in: self)
    }

    private func deleteSelectionIfNeeded() -> Bool {
        guard extraSelections.isEmpty, !hasMarkedText(), selectedRange().length > 0 else { return false }
        let range = selectedRange()
        guard isEditable, NSMaxRange(range) <= document.length else { return true }
        performEdits([TextEdit(range, "")], actionName: "Delete")
        CompletionController.shared.hide()
        return true
    }

    override func deleteForward(_ sender: Any?) {
        if deleteSelectionIfNeeded() { return }
        if !extraSelections.isEmpty {
            let len = document.length
            let edits = allSelections.compactMap { r -> TextEdit? in
                if r.length > 0 { return TextEdit(r, "") }
                guard r.location < len else { return nil }
                return TextEdit(text.rangeOfComposedCharacterSequence(at: r.location), "")
            }
            performEdits(edits)
            return
        }
        super.deleteForward(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        if CompletionController.shared.isVisible { CompletionController.shared.hide(); return }
        if !extraSelections.isEmpty {
            setAllSelections([selectedRange()])
            return
        }
        if editor?.closeFindBarIfVisible() == true { return }
        editor?.cancelOperationFallback()
    }

    override func complete(_ sender: Any?) {
        CompletionController.shared.show(for: self, explicit: true)
    }

    // MARK: Document start / end

    // AppKit's implementations lay out far more text than needed on huge documents.
    override func moveToBeginningOfDocument(_ sender: Any?) {
        guard extraSelections.isEmpty else { super.moveToBeginningOfDocument(sender); return }
        setAllSelections([NSRange(location: 0, length: 0)], scroll: false)
        if let clip = enclosingScrollView?.contentView {
            clip.scroll(to: NSPoint(x: 0, y: 0))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        guard extraSelections.isEmpty else { super.moveToEndOfDocument(sender); return }
        let len = document.length
        setAllSelections([NSRange(location: len, length: 0)], scroll: false)
        editor?.scrollToCenter(NSRange(location: len, length: 0))
    }

    // MARK: Smart home

    override func moveToBeginningOfLine(_ sender: Any?) { smartHome(extend: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { smartHome(extend: false) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { smartHome(extend: true) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { smartHome(extend: true) }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveLeft:") { super.moveLeftAndModifySelection(sender) }
    }
    override func moveRightAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveRight:") { super.moveRightAndModifySelection(sender) }
    }
    override func moveBackwardAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveBackward:") { super.moveBackwardAndModifySelection(sender) }
    }
    override func moveForwardAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveForward:") { super.moveForwardAndModifySelection(sender) }
    }
    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveWordLeft:") { super.moveWordLeftAndModifySelection(sender) }
    }
    override func moveWordRightAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveWordRight:") { super.moveWordRightAndModifySelection(sender) }
    }
    override func moveWordBackwardAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveWordBackward:") { super.moveWordBackwardAndModifySelection(sender) }
    }
    override func moveWordForwardAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveWordForward:") { super.moveWordForwardAndModifySelection(sender) }
    }
    override func moveUpAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveUp:") { super.moveUpAndModifySelection(sender) }
    }
    override func moveDownAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveDown:") { super.moveDownAndModifySelection(sender) }
    }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveToEndOfLine:") { super.moveToEndOfLineAndModifySelection(sender) }
    }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveToRightEndOfLine:") { super.moveToRightEndOfLineAndModifySelection(sender) }
    }
    override func moveToBeginningOfParagraphAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveToBeginningOfParagraph:") { super.moveToBeginningOfParagraphAndModifySelection(sender) }
    }
    override func moveToEndOfParagraphAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveToEndOfParagraph:") { super.moveToEndOfParagraphAndModifySelection(sender) }
    }
    override func moveParagraphForwardAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveParagraphForward:") { super.moveParagraphForwardAndModifySelection(sender) }
    }
    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveParagraphBackward:") { super.moveParagraphBackwardAndModifySelection(sender) }
    }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveToBeginningOfDocument:") { super.moveToBeginningOfDocumentAndModifySelection(sender) }
    }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        if !modifySelectionPreservingAnchor("moveToEndOfDocument:") { super.moveToEndOfDocumentAndModifySelection(sender) }
    }

    private func modifySelectionPreservingAnchor(_ baseSelector: String) -> Bool {
        guard extraSelections.isEmpty else { return false }
        let sel = selectedRange()
        let anchor: Int
        if sel.length == 0 {
            anchor = sel.location
        } else if let a = singleAnchor, a == sel.location || a == NSMaxRange(sel) {
            anchor = a
        } else {
            anchor = selectionAffinity == .downstream ? sel.location : NSMaxRange(sel)
        }
        let head = anchor == sel.location ? NSMaxRange(sel) : sel.location
        let vertical = baseSelector == "moveUp:" || baseSelector == "moveDown:"
        let savedGoal = singleGoalX
        let newHead: Int
        let nextGoal: CGFloat?
        isSettingMulti = true
        if vertical {
            let (loc, goal) = moveVertically(from: head, up: baseSelector == "moveUp:", goal: savedGoal)
            newHead = loc
            nextGoal = goal
        } else {
            newHead = moveCaret(from: head, baseSelector)
            nextGoal = nil
        }
        isSettingMulti = false
        let affinity: NSSelectionAffinity = newHead < anchor ? .upstream : .downstream
        setSelectedRange(NSRange(location: min(anchor, newHead), length: abs(newHead - anchor)),
                         affinity: affinity, stillSelecting: false)
        singleAnchor = anchor
        singleGoalX = nextGoal
        scrollRangeToVisible(NSRange(location: newHead, length: 0))
        return true
    }

    private func smartHome(extend: Bool) {
        let sel = selectedRange()
        let anchor: Int
        let caret: Int
        if extend, sel.length > 0 {
            if let a = singleAnchor, a == sel.location || a == NSMaxRange(sel) {
                anchor = a
            } else {
                anchor = selectionAffinity == .downstream ? sel.location : NSMaxRange(sel)
            }
            caret = anchor == sel.location ? NSMaxRange(sel) : sel.location
        } else {
            anchor = NSMaxRange(sel)
            caret = sel.location
        }
        let r = lineRange(at: caret)
        var start = r.location
        if let lm = layoutManager, textContainer?.widthTracksTextView == true, caret < document.length {
            let g = lm.glyphIndexForCharacter(at: caret)
            if lm.isValidGlyphIndex(g) {
                var fragGlyphs = NSRange()
                _ = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: &fragGlyphs)
                let fragStart = lm.characterIndexForGlyph(at: fragGlyphs.location)
                if fragStart > r.location {
                    start = fragStart
                }
            }
        }
        var firstNonWS = start
        if start == r.location {
            while firstNonWS < NSMaxRange(r) && isSpaceU(char(firstNonWS)) { firstNonWS += 1 }
        }
        let target = caret == firstNonWS ? r.location : firstNonWS
        if extend {
            let keptAnchor = singleAnchor ?? anchor
            let affinity: NSSelectionAffinity = target < anchor ? .upstream : .downstream
            setSelectedRange(NSRange(location: min(target, anchor), length: abs(anchor - target)),
                             affinity: affinity, stillSelecting: false)
            singleAnchor = keptAnchor
        } else {
            setSelectedRange(NSRange(location: target, length: 0))
        }
        scrollRangeToVisible(NSRange(location: target, length: 0))
    }

    // MARK: Command dispatch for multiple cursors

    private static let movementSelectors: Set<String> = [
        "moveLeft:", "moveRight:", "moveUp:", "moveDown:", "moveBackward:", "moveForward:",
        "moveWordLeft:", "moveWordRight:", "moveWordBackward:", "moveWordForward:",
        "moveToBeginningOfLine:", "moveToEndOfLine:", "moveToLeftEndOfLine:", "moveToRightEndOfLine:",
        "moveToBeginningOfParagraph:", "moveToEndOfParagraph:", "moveSubWordLeft:", "moveSubWordRight:",
        "moveLeftAndModifySelection:", "moveRightAndModifySelection:", "moveUpAndModifySelection:", "moveDownAndModifySelection:",
        "moveBackwardAndModifySelection:", "moveForwardAndModifySelection:",
        "moveWordLeftAndModifySelection:", "moveWordRightAndModifySelection:",
        "moveWordBackwardAndModifySelection:", "moveWordForwardAndModifySelection:",
        "moveToBeginningOfLineAndModifySelection:", "moveToEndOfLineAndModifySelection:",
        "moveToLeftEndOfLineAndModifySelection:", "moveToRightEndOfLineAndModifySelection:",
        "moveToBeginningOfParagraphAndModifySelection:", "moveToEndOfParagraphAndModifySelection:",
        "moveParagraphForwardAndModifySelection:", "moveParagraphBackwardAndModifySelection:",
    ]

    private static let deletionSelectors: [String: String] = [
        "deleteWordBackward:": "moveWordBackwardAndModifySelection:",
        "deleteWordForward:": "moveWordForwardAndModifySelection:",
        "deleteToBeginningOfLine:": "moveToLeftEndOfLineAndModifySelection:",
        "deleteToEndOfLine:": "moveToRightEndOfLineAndModifySelection:",
        "deleteToBeginningOfParagraph:": "moveToBeginningOfParagraphAndModifySelection:",
        "deleteToEndOfParagraph:": "moveToEndOfParagraphAndModifySelection:",
    ]

    override func doCommand(by selector: Selector) {
        Perf.measure("command \(NSStringFromSelector(selector))", threshold: 20) { dispatchCommand(selector) }
    }

    private func dispatchCommand(_ selector: Selector) {
        let name = NSStringFromSelector(selector)
        let completion = CompletionController.shared
        if completion.isVisible {
            switch name {
            case "moveUp:": completion.moveSelection(-1); return
            case "moveDown:": completion.moveSelection(1); return
            case "pageUp:", "scrollPageUp:": completion.moveSelection(-8); return
            case "pageDown:", "scrollPageDown:": completion.moveSelection(8); return
            case "moveLeft:", "moveRight:", "moveToBeginningOfLine:", "moveToEndOfLine:": completion.hide()
            default: break
            }
        }
        if !extraSelections.isEmpty {
            if EditorTextView.movementSelectors.contains(name) {
                moveAllSelections(name)
                return
            }
            if let move = EditorTextView.deletionSelectors[name] {
                var ranges: [NSRange] = []
                isSettingMulti = true
                for r in allSelections {
                    if r.length > 0 { ranges.append(r); continue }
                    super.setSelectedRanges([NSValue(range: r)], affinity: .downstream, stillSelecting: false)
                    super.doCommand(by: NSSelectorFromString(move))
                    ranges.append(selectedRange())
                }
                isSettingMulti = false
                // Neighbouring carets can delete overlapping spans; merge them instead of dropping one.
                performEdits(EditorTextView.normalize(ranges).filter { $0.length > 0 }.map { TextEdit($0, "") })
                return
            }
        }
        super.doCommand(by: selector)
    }

    /// Runs a movement command for every selection. NSTextView forgets which end of a selection
    /// is anchored and where Up and Down aim once the selection is set from code, so both are kept
    /// per selection: an extended selection moves its other end with the plain movement.
    private func moveAllSelections(_ name: String) {
        let suffix = "AndModifySelection:"
        let modify = name.hasSuffix(suffix)
        let base = modify ? String(name.dropLast(suffix.count)) + ":" : name
        let vertical = base == "moveUp:" || base == "moveDown:"
        let anchors = multiAnchors
        let goals = multiGoalX
        var results: [(range: NSRange, anchor: Int?, goal: CGFloat?)] = []
        isSettingMulti = true
        for r in allSelections {
            if modify {
                var anchor = anchors[r] ?? r.location
                if anchor != NSMaxRange(r) { anchor = r.location }
                let head = anchor == r.location ? NSMaxRange(r) : r.location
                var goal: CGFloat?
                let newHead: Int
                if vertical {
                    (newHead, goal) = moveVertically(from: head, up: base == "moveUp:", goal: goals[r])
                } else {
                    newHead = moveCaret(from: head, base)
                }
                results.append((NSRange(location: min(anchor, newHead), length: abs(newHead - anchor)), anchor, goal))
            } else if vertical && r.length == 0 {
                let (loc, goal) = moveVertically(from: r.location, up: base == "moveUp:", goal: goals[r])
                results.append((NSRange(location: loc, length: 0), nil, goal))
            } else {
                super.setSelectedRanges([NSValue(range: r)], affinity: .downstream, stillSelecting: false)
                super.doCommand(by: NSSelectorFromString(name))
                results.append((selectedRange(), nil, nil))
            }
        }
        isSettingMulti = false
        setAllSelections(results.map(\.range), primaryLocation: results.last?.range.location)
        for x in results {
            if let a = x.anchor, x.range.length > 0 { multiAnchors[x.range] = a }
            if let g = x.goal { multiGoalX[x.range] = g }
        }
    }

    private func moveCaret(from head: Int, _ selector: String) -> Int {
        switch selector {
        case "moveToBeginningOfDocument:": return 0
        case "moveToEndOfDocument:": return document.length
        default: break
        }
        super.setSelectedRanges([NSValue(range: NSRange(location: head, length: 0))], affinity: .downstream, stillSelecting: false)
        switch selector {
        // These have no plain counterpart; they go to the paragraph's end, or the next one's.
        case "moveParagraphForward:":
            if head >= document.length || char(head) == 10 { super.doCommand(by: #selector(moveForward(_:))) }
            super.doCommand(by: #selector(moveToEndOfParagraph(_:)))
        case "moveParagraphBackward:":
            if head == 0 || char(head - 1) == 10 { super.doCommand(by: #selector(moveBackward(_:))) }
            super.doCommand(by: #selector(moveToBeginningOfParagraph(_:)))
        default:
            super.doCommand(by: NSSelectorFromString(selector))
        }
        return selectedRange().location
    }

    /// Moves a caret one line up or down, aiming at `goal` (the x it started from) so short lines
    /// on the way don't pull it left.
    private func moveVertically(from head: Int, up: Bool, goal: CGFloat?) -> (Int, CGFloat) {
        let before = caretRect(at: head)
        let x = goal ?? before.minX
        super.setSelectedRanges([NSValue(range: NSRange(location: head, length: 0))], affinity: .downstream, stillSelecting: false)
        super.doCommand(by: up ? #selector(moveUp(_:)) : #selector(moveDown(_:)))
        var loc = selectedRange().location
        let after = caretRect(at: loc)
        if abs(after.minY - before.minY) > 0.5 {
            loc = min(characterIndexForInsertion(at: NSPoint(x: x + 1, y: after.midY)), document.length)
            if let f = tovriLayoutManager.fold(hiding: loc), loc < NSMaxRange(f) { loc = NSMaxRange(f) }
        }
        return (loc, x)
    }

    // MARK: Mouse

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let item = NSMenuItem(title: "Goto Definition", action: #selector(MainWindowController.gotoDefinition(_:)), keyEquivalent: "")
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    override func mouseDown(with event: NSEvent) {
        CompletionController.shared.hide()
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == [.command, .option] {
            let idx = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            setAllSelections([NSRange(location: idx, length: 0)], scroll: false)
            NSApp.sendAction(#selector(MainWindowController.gotoDefinition(_:)), to: nil, from: self)
            return
        }
        if flags == .command {
            let point = convert(event.locationInWindow, from: nil)
            let rawIdx = characterIndexForInsertion(at: point)
            let idx = snappedRange(NSRange(location: rawIdx, length: 0)).location
            let target = event.clickCount == 2 ? (wordRange(at: idx) ?? NSRange(location: idx, length: 0)) : NSRange(location: idx, length: 0)
            var sels = allSelections
            if sels.count > 1, let existing = sels.firstIndex(where: { $0 == target }) {
                sels.remove(at: existing)
                setAllSelections(sels, scroll: false)
            } else {
                sels.append(target)
                setAllSelections(sels, primaryLocation: target.location, scroll: false)
            }
            return
        }
        if !tovriLayoutManager.folds.isEmpty, let f = foldPlaceholder(at: convert(event.locationInWindow, from: nil)) {
            editor?.unfold(f)
            return
        }
        if event.clickCount == 2 && document.isFindResults {
            let point = convert(event.locationInWindow, from: nil)
            editor?.openFindResult(at: characterIndexForInsertion(at: point))
            return
        }
        super.mouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        super.otherMouseDown(with: event)
    }

    // MARK: Clipboard

    override func copy(_ sender: Any?) {
        let sels = allSelections
        let pb = EditorTextView.pasteboard
        if sels.count == 1 && sels[0].length == 0 {
            let r = visualLineBlock(sels[0])
            var s = text.substring(with: r)
            if !s.hasSuffix("\n") { s += "\n" }
            pb.declareTypes([.string, EditorTextView.fullLinePasteboardType], owner: nil)
            pb.setString(s, forType: .string)
            pb.setString("1", forType: EditorTextView.fullLinePasteboardType)
            return
        }
        if sels.count > 1 && sels.allSatisfy({ $0.length == 0 }) {
            let blocks = selectedLineBlocks()
            let s = blocks.map { b -> String in
                var line = text.substring(with: b)
                if line.hasSuffix("\n") { line.removeLast() }
                return line
            }.joined(separator: "\n") + "\n"
            pb.declareTypes([.string, EditorTextView.fullLinePasteboardType], owner: nil)
            pb.setString(s, forType: .string)
            pb.setString("1", forType: EditorTextView.fullLinePasteboardType)
            return
        }
        if sels.count > 1 {
            let s = sels.map { text.substring(with: $0) }.joined(separator: "\n")
            pb.declareTypes([.string], owner: nil)
            pb.setString(s, forType: .string)
            return
        }
        let selected = selectedRange()
        if selected.length > 0 && pb !== NSPasteboard.general {
            pb.declareTypes([.string], owner: nil)
            pb.setString(text.substring(with: selected), forType: .string)
            return
        }
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, !document.isReadOnly else { return }
        let sels = allSelections
        if sels.count == 1 && sels[0].length == 0 {
            copy(sender)
            let r = visualLineBlock(sels[0])
            performEdits([TextEdit(r, "", selection: NSRange(location: 0, length: 0))], actionName: "Cut")
            return
        }
        if sels.count > 1 && sels.allSatisfy({ $0.length == 0 }) {
            copy(sender)
            performEdits(selectedLineBlocks().map { TextEdit($0, "", selection: NSRange(location: 0, length: 0)) }, actionName: "Cut")
            return
        }
        if sels.count > 1 {
            copy(sender)
            performEdits(sels.map { TextEdit($0, "") }, actionName: "Cut")
            return
        }
        let selected = selectedRange()
        if selected.length > 0 && EditorTextView.pasteboard !== NSPasteboard.general {
            copy(sender)
            performEdits([TextEdit(selected, "")], actionName: "Cut")
            return
        }
        super.cut(sender)
    }

    override func paste(_ sender: Any?) {
        let pb = EditorTextView.pasteboard
        guard let s = pb.string(forType: .string) else {
            if pb === NSPasteboard.general { super.paste(sender) }
            return
        }
        insertPastedText(s, fullLine: pb.string(forType: EditorTextView.fullLinePasteboardType) != nil)
    }

    func insertPastedText(_ source: String, fullLine: Bool = false) {
        guard isEditable, !document.isReadOnly else { return }
        let s = LineEnding.normalize(source, rawData: nil).0
        editor?.prepareForPaste(s)
        let sels = allSelections
        if fullLine && sels.allSatisfy({ $0.length == 0 }) {
            let edits = sels.map { r -> TextEdit in
                let start = lineRange(at: r.location).location
                return TextEdit(NSRange(location: start, length: 0), s, selection: NSRange(location: s.utf16.count + r.location - start, length: 0))
            }
            performEdits(edits, actionName: "Paste")
            return
        }
        if sels.count > 1 {
            var parts = s.components(separatedBy: "\n")
            if parts.count == sels.count + 1 && parts.last == "" { parts.removeLast() }
            let edits = sels.enumerated().map { i, r in TextEdit(r, parts.count == sels.count ? parts[i] : s) }
            performEdits(edits, actionName: "Paste")
            return
        }
        breakUndoCoalescing()
        super.insertText(s, replacementRange: selectedRange())
        breakUndoCoalescing()
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .fileURL || pboard.types?.contains(.fileURL) == true,
           let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            editor?.openDroppedFiles(urls)
            return true
        }
        // Dropped and Services text skips paste, which is where CR line endings are normalized.
        // "\r\n" is one Character, so look for CR among the scalars.
        if type == .string, let s = pboard.string(forType: .string), s.unicodeScalars.contains("\r") {
            insertPastedText(s)
            return true
        }
        return super.readSelection(from: pboard, type: type)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            editor?.openDroppedFiles(urls)
            return true
        }
        return super.performDragOperation(sender)
    }

    // MARK: Brackets and occurrences

    private static let openBrackets: [UInt16] = [40, 91, 123]
    private static let closeBrackets: [UInt16] = [41, 93, 125]

    func matchingBracket(at index: Int) -> Int? {
        let len = document.length
        guard index >= 0, index < len else { return nil }
        let c = char(index)
        let s = text
        let limit = 400_000
        if let k = EditorTextView.openBrackets.firstIndex(of: c) {
            let close = EditorTextView.closeBrackets[k]
            var depth = 0
            var i = index
            let end = min(len, index + limit)
            let chunk = 4096
            var buf = [UInt16](repeating: 0, count: chunk)
            while i < end {
                let n = min(chunk, end - i)
                buf.withUnsafeMutableBufferPointer { s.getCharacters($0.baseAddress!, range: NSRange(location: i, length: n)) }
                for j in 0..<n {
                    let d = buf[j]
                    if d == c { depth += 1 } else if d == close { depth -= 1; if depth == 0 { return i + j } }
                }
                i += n
            }
        } else if let k = EditorTextView.closeBrackets.firstIndex(of: c) {
            let open = EditorTextView.openBrackets[k]
            var depth = 0
            var i = index + 1
            let start = max(0, index - limit)
            let chunk = 4096
            var buf = [UInt16](repeating: 0, count: chunk)
            while i > start {
                let n = min(chunk, i - start)
                let from = i - n
                buf.withUnsafeMutableBufferPointer { s.getCharacters($0.baseAddress!, range: NSRange(location: from, length: n)) }
                var j = n - 1
                while j >= 0 {
                    let d = buf[j]
                    if d == c { depth += 1 } else if d == open { depth -= 1; if depth == 0 { return from + j } }
                    j -= 1
                }
                i = from
            }
        }
        return nil
    }

    func updateBracketMatch() {
        let old = bracketPair
        bracketPair = nil
        let sel = selectedRange()
        if Settings.shared.highlightBrackets && extraSelections.isEmpty && sel.length == 0 {
            let loc = sel.location
            let isBracket: (UInt16) -> Bool = { EditorTextView.openBrackets.contains($0) || EditorTextView.closeBrackets.contains($0) }
            if loc > 0 && isBracket(char(loc - 1)), let m = matchingBracket(at: loc - 1) {
                bracketPair = (loc - 1, m)
            } else if isBracket(char(loc)), let m = matchingBracket(at: loc) {
                bracketPair = (loc, m)
            }
        }
        for p in [old, bracketPair].compactMap({ $0 }) {
            for i in [p.0, p.1] {
                for r in rects(for: NSRange(location: i, length: 1)) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) }
            }
        }
    }

    func updateOccurrences() {
        let old = occurrenceRanges
        occurrenceRanges = []
        defer { if !old.isEmpty || !occurrenceRanges.isEmpty { setNeedsDisplay(visibleRect) } }
        var sel = selectedRange()
        guard extraSelections.isEmpty, document.length < 50_000_000,
              sel.location <= document.length, sel.length <= document.length - sel.location else { return }
        let caret = sel.length == 0
        if caret {
            guard Settings.shared.highlightCaretWord, let word = wordRange(at: sel.location, limit: 120) else { return }
            sel = word
        }
        guard (caret || Settings.shared.highlightOccurrences), sel.length <= 120 else { return }
        let prose = document.isProse
        if !caret {
            guard (sel.location..<NSMaxRange(sel)).allSatisfy({ isWordUnit(at: $0, prose: prose) }) else { return }
            if prose && (!isProseWordUnit(at: sel.location) || !isProseWordUnit(at: NSMaxRange(sel) - 1)) { return }
        }
        let needle = text.substring(with: sel)
        let vis = visibleCharacterRange
        let len = document.length
        var start = min(len, max(0, vis.location - 200))
        var end = min(len, NSMaxRange(vis) + 200)
        // TextKit can report an entire multi-megabyte line for a narrow viewport.
        if end - start > 64_000 && !tovriLayoutManager.hasGaps {
            let viewport = visibleRect
            let left = characterIndexForInsertion(at: CGPoint(x: viewport.minX, y: viewport.minY))
            let right = characterIndexForInsertion(at: CGPoint(x: viewport.maxX, y: viewport.maxY))
            start = max(start, max(0, min(left, right) - 200))
            end = min(end, min(len, max(left, right)) + 200)
        }
        guard start < end, end - start <= 64_000 else { return }
        var search = NSRange(location: start, length: end - start)
        var found: [NSRange] = []
        while search.length > 0 && found.count < 1000 {
            let r = text.range(of: needle, options: .literal, range: search)
            if r.location == NSNotFound { break }
            if r != sel && hasWordBoundaries(r, prose: prose) { found.append(r) }
            let next = NSMaxRange(r)
            search = NSRange(location: next, length: end - next)
        }
        occurrenceRanges = found
    }

    /// Drops or clamps transient selection/highlight ranges when another split pane shrinks the shared document.
    func clampTransientRangesToDocumentLength() {
        let len = document.length
        if !extraSelections.isEmpty {
            let clamped = extraSelections.compactMap { r -> NSRange? in
                guard r.location <= len else { return nil }
                return NSRange(location: r.location, length: min(r.length, len - r.location))
            }
            if clamped != extraSelections { extraSelections = clamped }
        }
        if !occurrenceRanges.isEmpty {
            occurrenceRanges = occurrenceRanges.filter { $0.length > 0 && NSMaxRange($0) <= len }
        }
        if let (a, b) = bracketPair, a >= len || b >= len {
            bracketPair = nil
        }
    }
}
