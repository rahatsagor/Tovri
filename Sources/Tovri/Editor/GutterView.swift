import AppKit

/// Line-number gutter drawn alongside the text view's scroll view.
final class GutterView: NSView {
    weak var textView: EditorTextView?
    private var numberAttrs: [NSAttributedString.Key: Any] = [:]
    private var activeAttrs: [NSAttributedString.Key: Any] = [:]
    private var digitWidth: CGFloat = 7
    private var activeDigitWidth: CGFloat = 7
    /// The fold arrows, by whether the block is folded; drawn for every foldable line while the pointer is over the gutter.
    private var chevrons: [Bool: NSImage] = [:]
    var showsNumbers = true
    private var hovering = false
    private static let foldColumn: CGFloat = 16

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { !ThemeManager.shared.active.translucent }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    // Line numbers, fold arrows and change markers are drawn, and the text view already reports lines to VoiceOver.
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }

    func updateStyle() {
        guard let tv = textView else { return }
        let theme = ThemeManager.shared.active
        let base = tv.document.font
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(9, base.pointSize - 1), weight: .regular)
        let activeFont = NSFont.monospacedDigitSystemFont(ofSize: max(9, base.pointSize - 1), weight: .medium)
        numberAttrs = [.font: font, .foregroundColor: theme.gutterForeground]
        activeAttrs = [.font: activeFont, .foregroundColor: theme.gutterActiveForeground]
        digitWidth = ("8" as NSString).size(withAttributes: [.font: font]).width
        activeDigitWidth = ("8" as NSString).size(withAttributes: [.font: activeFont]).width
        chevrons.removeAll()
        needsDisplay = true
    }

    var requiredWidth: CGFloat {
        guard showsNumbers, let tv = textView else { return 18 }
        let digits = max(3, String(tv.document.lines.count).count)
        return ceil(CGFloat(digits) * digitWidth + 22 + GutterView.foldColumn)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = ThemeManager.shared.active
        theme.editorBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        // Without line numbers the narrow gutter still shows bookmarks, Git change markers and inline diffs.
        let hasDecorations = showsNumbers
            || (textView?.document.bookmarks.isEmpty == false)
            || (textView?.editor?.lineDiff.isEmpty == false)
            || (textView?.tovriLayoutManager.hasGaps == true)
            || (textView?.editor?.inlineDiff != nil)
        guard let tv = textView, hasDecorations, let lm = tv.layoutManager, let tc = tv.textContainer,
              let clip = tv.enclosingScrollView?.contentView else { return }
        let numbers = showsNumbers
        let bookmarks = tv.document.bookmarks
        let marking = !bookmarks.isEmpty
        let bookmarkColor = theme.accent

        let doc = tv.document
        let lines = doc.lines
        let length = doc.length
        let visible = clip.bounds
        let yOffset = tv.textContainerOrigin.y - visible.minY + (tv.frame.minY)
        var rect = visible
        rect.origin.y -= tv.textContainerOrigin.y
        let glyphs = lm.glyphRange(forBoundingRect: rect, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        var activeLines = Set<Int>()
        let sels = tv.extraSelections.count + 1 < 2000 ? tv.allSelections : []
        let highlightCarets = Settings.shared.highlightCurrentLine && sels.allSatisfy { $0.length == 0 }
        for r in sels {
            let a = lines.line(containing: r.location)
            let b = lines.line(containing: NSMaxRange(r))
            for l in a...min(b, a + 2000) { activeLines.insert(l) }
        }

        let theme2 = theme
        let tlm = tv.tovriLayoutManager
        let right = bounds.width - GutterView.foldColumn - 4
        let folds = tlm.folds
        let chevronColor = theme.gutterForeground
        let editor = tv.editor
        let diff = editor?.lineDiff ?? LineDiff()
        let addedColor = theme.color(.inserted) ?? .systemGreen
        let modifiedColor = theme.color(.changed) ?? .systemOrange
        let deletedColor = theme.color(.deleted) ?? .systemRed
        let baselineShift = tlm.baseline
        let inline = editor?.inlineDiff
        let gaps = tlm.hasGaps
        let deletedTint = deletedColor.withAlphaComponent(theme.isDark ? 0.14 : 0.12)
        let insertedTint = addedColor.withAlphaComponent(theme.isDark ? 0.11 : 0.10)
        let lh = tlm.lineHeight
        let minusAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: max(9, tv.document.font.pointSize - 1), weight: .bold),
                                                         .foregroundColor: deletedColor]
        let minus = "−" as NSString
        let minusSize = minus.size(withAttributes: minusAttrs)
        func drawRemoved(top: CGFloat, height: CGFloat) {
            guard height > 0.5 else { return }
            deletedTint.setFill()
            NSRect(x: 0, y: top, width: bounds.width, height: height).fill()
            var row = top
            while row < top + height - 0.5 {
                minus.draw(at: NSPoint(x: 8 - minusSize.width / 2 + 1, y: row + (lh - minusSize.height) / 2), withAttributes: minusAttrs)
                row += lh
            }
        }

        var line = lines.line(containing: chars.location)
        let endChar = NSMaxRange(chars)
        while line < lines.count {
            let start = lines.start(of: line)
            if start > endChar && line > 0 { break }
            if !folds.isEmpty, let f = tlm.fold(hiding: start) {
                let next = lines.line(containing: NSMaxRange(f)) + 1
                line = max(line + 1, next)
                continue
            }
            var frag: NSRect
            var full: NSRect
            if start >= length {
                full = lm.extraLineFragmentRect
                if full.height == 0 {
                    if line == 0 && length == 0 {
                        full = NSRect(x: 0, y: 0, width: clip.bounds.width, height: lh)
                    } else {
                        break
                    }
                }
                frag = (gaps && lm.extraLineFragmentRect.height > 0) ? tlm.extraTextBand : full
            } else {
                let g = lm.glyphIndexForCharacter(at: start)
                guard lm.isValidGlyphIndex(g) else { break }
                full = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
                frag = gaps ? tlm.textBand(forGlyphAt: g) : full
            }
            let y = frag.minY + yOffset
            if full.minY + yOffset > bounds.maxY { break }
            if gaps {
                drawRemoved(top: full.minY + yOffset, height: frag.minY - full.minY)
                if line == lines.count - 1 { drawRemoved(top: full.maxY + yOffset - tlm.trailingGapHeight, height: tlm.trailingGapHeight) }
            }
            if inline?.changed.contains(line) == true {
                insertedTint.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: frag.height).fill()
            }
            if y + frag.height >= dirtyRect.minY {
                let isActive = activeLines.contains(line)
                if numbers && isActive && highlightCarets {
                    theme2.lineHighlight.setFill()
                    NSRect(x: 0, y: y, width: bounds.width, height: frag.height).fill()
                }
                if !diff.isEmpty {
                    if let mark = diff.marks[line] {
                        (mark == .added ? addedColor : modifiedColor).setFill()
                        NSBezierPath(roundedRect: NSRect(x: 2, y: y + 1, width: 3, height: frag.height - 2), xRadius: 1.5, yRadius: 1.5).fill()
                    }
                    // Lines removed after the last line are marked below it. While comparing,
                    // the removed lines themselves are shown instead.
                    for top in inline != nil ? [] : [diff.deletions.contains(line) ? y : nil,
                                line == lines.count - 1 && diff.deletions.contains(lines.count) ? y + frag.height : nil].compactMap({ $0 }) {
                        deletedColor.setFill()
                        let tri = NSBezierPath()
                        tri.move(to: NSPoint(x: 1, y: top - 4))
                        tri.line(to: NSPoint(x: 7, y: top))
                        tri.line(to: NSPoint(x: 1, y: top + 4))
                        tri.close()
                        tri.fill()
                    }
                }
                if marking && bookmarks.contains(line) { drawBookmark(x: !numbers && diff.isEmpty ? 5 : 7, y: y, height: frag.height, color: bookmarkColor) }
                guard numbers else {
                    line += 1
                    continue
                }
                let s = String(line + 1) as NSString
                let attrs = isActive ? activeAttrs : numberAttrs
                let font = attrs[.font] as! NSFont
                // Every digit of these fonts is as wide as the next, so the number needn't be measured.
                let w = CGFloat(s.length) * (isActive ? activeDigitWidth : digitWidth)
                s.draw(at: NSPoint(x: right - w, y: y + baselineShift - font.ascender), withAttributes: attrs)
                let lineEnd = NSMaxRange(lines.range(of: line, textLength: length))
                let folded = !folds.isEmpty && tlm.hasFold(startingAt: lineEnd)
                if folded || (hovering && editor?.isFoldable(line: line) == true) {
                    drawChevron(folded: folded, y: y, height: frag.height, color: folded ? theme2.accent : chevronColor)
                }
            }
            line += 1
        }
    }

    /// Top of a line's fragment in text container coordinates, or infinity past the end. The empty
    /// line after a final newline has no glyphs and lives in the extra line fragment.
    static func top(ofLine line: Int, in tv: EditorTextView) -> CGFloat {
        guard let lm = tv.layoutManager else { return .greatestFiniteMagnitude }
        let doc = tv.document
        guard line < doc.lines.count else { return .greatestFiniteMagnitude }
        let start = doc.lines.start(of: line)
        if start >= doc.length {
            if doc.length > 0 { lm.ensureLayout(forCharacterRange: NSRange(location: doc.length - 1, length: 1)) }
            let extra = lm.extraLineFragmentRect
            return extra.height > 0 ? extra.minY : .greatestFiniteMagnitude
        }
        let g = lm.glyphIndexForCharacter(at: start)
        guard lm.isValidGlyphIndex(g) else { return .greatestFiniteMagnitude }
        return lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY
    }

    /// A ribbon with a notched end, left of the line number.
    private func drawBookmark(x: CGFloat, y: CGFloat, height: CGFloat, color: NSColor) {
        let h = min(12, max(6, height - 6))
        let w: CGFloat = 7
        let top = y + (height - h) / 2
        let p = NSBezierPath()
        p.move(to: NSPoint(x: x, y: top))
        p.line(to: NSPoint(x: x + w, y: top))
        p.line(to: NSPoint(x: x + w, y: top + h))
        p.line(to: NSPoint(x: x + w / 2, y: top + h - 3))
        p.line(to: NSPoint(x: x, y: top + h))
        p.close()
        color.setFill()
        p.fill()
    }

    private func drawChevron(folded: Bool, y: CGFloat, height: CGFloat, color: NSColor) {
        let name = folded ? "chevron.right" : "chevron.down"
        guard let img = chevrons[folded] ?? NSImage(systemSymbolName: name, accessibilityDescription: folded ? "Unfold" : "Fold")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [color]))) else { return }
        chevrons[folded] = img
        let s = img.size
        let x = bounds.width - GutterView.foldColumn + (GutterView.foldColumn - s.width) / 2 - 2
        img.draw(in: NSRect(x: x, y: y + (height - s.height) / 2, width: s.width, height: s.height))
    }

    private var ownTrackingArea: NSTrackingArea?


    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Only replace our own area: removing every tracking area also kills AppKit's tooltip tracking.
        if let a = ownTrackingArea { removeTrackingArea(a) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        ownTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    enum HitAction: Equatable {
        case change(DiffHunk)
        case fold(Int)
        case selectLine(Int)
    }

    /// Resolves the 0-based document line at `localPoint` (in `GutterView` coordinates) without
    /// querying invalid glyph indices on empty buffers or the trailing extra line fragment.
    static func line(at localPoint: NSPoint, in tv: EditorTextView, from gutter: GutterView? = nil) -> Int? {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        let doc = tv.document
        guard doc.length > 0 else { return 0 }
        let p = tv.convert(localPoint, from: gutter ?? tv.editor?.gutter)
        let y = p.y - tv.textContainerOrigin.y
        lm.ensureLayout(forCharacterRange: NSRange(location: doc.length - 1, length: 1))
        let extra = lm.extraLineFragmentRect
        if extra.height > 0 && y >= extra.minY {
            return max(0, doc.lines.count - 1)
        }
        var fraction: CGFloat = 0
        let glyph = lm.glyphIndex(for: NSPoint(x: 0, y: max(0, y)), in: tc, fractionOfDistanceThroughGlyph: &fraction)
        guard lm.isValidGlyphIndex(glyph) else { return max(0, doc.lines.count - 1) }
        let charIndex = min(lm.characterIndexForGlyph(at: glyph), doc.length)
        return doc.lines.line(containing: charIndex)
    }

    private static func lineSelectionRange(at localPoint: NSPoint, in tv: EditorTextView, gutter: GutterView) -> NSRange? {
        guard let line = line(at: localPoint, in: tv, from: gutter) else { return nil }
        let doc = tv.document
        return tv.visualLineBlock(doc.lines.fullRange(of: line, textLength: doc.length))
    }

    /// Resolves what clicking at `localPoint` (in `GutterView` coordinates) acts on.
    func hitAction(at localPoint: NSPoint) -> HitAction? {
        guard let tv = textView, let selRange = GutterView.lineSelectionRange(at: localPoint, in: tv, gutter: self) else { return nil }
        let startLine = tv.document.lines.line(containing: selRange.location)
        let p = tv.convert(localPoint, from: self)
        let x = localPoint.x
        if x < 14, let editor = tv.editor {
            // A deletion marker straddles the boundary, so a click just above a line also counts.
            let nextTop = GutterView.top(ofLine: startLine + 1, in: tv)
            let below = editor.gitHunk(at: startLine + 1)
            if let hunk = (below?.isDeletion == true && nextTop - (p.y - tv.textContainerOrigin.y) < 5 ? below : nil) ?? editor.gitHunk(at: startLine) {
                return .change(hunk)
            }
        }
        if showsNumbers && x >= bounds.width - GutterView.foldColumn - 2 {
            return .fold(startLine)
        }
        return .selectLine(startLine)
    }

    override func mouseDown(with event: NSEvent) {
        guard let tv = textView else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        guard let action = hitAction(at: localPoint) else { return }
        switch action {
        case .change(let hunk):
            tv.editor?.showGitChange(hunk, toggle: true)
            return
        case .fold(let line):
            tv.editor?.toggleFold(line: line)
            return
        case .selectLine:
            break
        }
        let anchorRange = GutterView.lineSelectionRange(at: localPoint, in: tv, gutter: self) ?? NSRange(location: 0, length: 0)
        if event.modifierFlags.contains(.shift) {
            tv.setAllSelections([NSUnionRange(tv.selectedRange(), anchorRange)])
        } else {
            tv.setAllSelections([anchorRange], scroll: false)
        }
        tv.window?.makeFirstResponder(tv)
        while let next = tv.window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            tv.autoscroll(with: next)
            let q = convert(next.locationInWindow, from: nil)
            let l = GutterView.lineSelectionRange(at: q, in: tv, gutter: self) ?? anchorRange
            tv.setAllSelections([NSUnionRange(anchorRange, l)], scroll: false)
        }
    }
}
