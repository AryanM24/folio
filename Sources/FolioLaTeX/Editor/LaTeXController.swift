import AppKit
import FolioCode
import FolioKit
import Observation
import PDFKit

/// Owns one LaTeX window's text stack, its parse of the document, the compile and the PDF.
///
/// SwiftUI keeps this in `@State`, so the text view, highlighter cache and PDF survive view
/// updates. Commands (menus, toolbar, shortcuts) are methods here, found through
/// `FocusedValues.latexEditor`.
@MainActor @Observable
final class LaTeXController: NSObject {
    // MARK: Observed state

    private(set) var caretLine = 0
    private(set) var caretColumn = 1
    private(set) var lineCount = 1
    private(set) var wordCount = 0
    var structure = TeXStructure()
    var project: TeXProject?
    /// Every problem from the last compile, across the project's files.
    var diagnostics: [TeXDiagnostic] = []
    var status = CompileState()
    /// The compiled PDF, replaced on each successful compile.
    var pdf: PDFDocument?
    var pdfRevision = 0
    /// Where the caret's line is typeset, set by ``showInPDF()`` for the preview to scroll to.
    var pdfTarget: PDFTarget?
    var engine: TeXEngine? = TeXEngine.detect().first
    var autoCompile = UserDefaults.standard.object(forKey: Keys.autoCompile) as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCompile, forKey: Keys.autoCompile) }
    }
    var completion: Completion?
    var sheet: Sheet?
    /// Bumps to ask the view to show the Problems list.
    var problemsRequest = 0

    struct CompileState: Equatable {
        enum Phase: Equatable { case idle, compiling, done }
        var phase: Phase = .idle
        var duration: Duration?
        var errors = 0
        var warnings = 0
        var produced = false
        var message: String?
        /// Tectonic needs to download packages and hasn't been allowed to.
        var needsDownloads = false
    }

    struct PDFTarget: Equatable {
        var page: Int
        /// Top-left page coordinates.
        var rect: CGRect
        var id = UUID()
    }

    enum Sheet: String, Identifiable {
        case equation, table, templates, setup, equationFromImage
        var id: String { rawValue }
    }

    enum Keys {
        static let autoCompile = "latex.autoCompile"
        static let allowDownloads = "latex.tectonicDownloads"
        static let spellCheck = "latex.spellCheck"
    }

    // MARK: AppKit stack

    @ObservationIgnored let highlighter = TeXHighlighter()
    @ObservationIgnored private(set) var textView: TeXTextView?
    @ObservationIgnored private(set) var scrollView: CodeScrollView?
    @ObservationIgnored var ruler: TeXRuler?
    @ObservationIgnored weak var document: LaTeXDocument?
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var fileURL: URL? {
        didSet { if fileURL != oldValue { scheduleProject(immediately: true) } }
    }
    @ObservationIgnored var fontSize: Double = 13
    @ObservationIgnored var bracketRanges: [NSRange] = []
    @ObservationIgnored var parseTask: Task<Void, Never>?
    @ObservationIgnored var projectTask: Task<Void, Never>?
    @ObservationIgnored var compileTask: Task<Void, Never>?
    @ObservationIgnored var autoCompileTask: Task<Void, Never>?
    @ObservationIgnored var hoverTask: Task<Void, Never>?
    @ObservationIgnored var hoverPopover: NSPopover?
    @ObservationIgnored var hoverRange: NSRange?
    @ObservationIgnored var syncTeX: SyncTeX?
    /// Snippet placeholders still to visit with Tab (absolute ranges).
    @ObservationIgnored var placeholders: [NSRange] = []
    /// Collapsed regions (absolute ranges of hidden characters).
    @ObservationIgnored var folded: [NSRange] = []
    @ObservationIgnored var foldBadges: [(rect: NSRect, range: NSRange)] = []
    @ObservationIgnored var completionPanel: CompletionPanel?
    @ObservationIgnored let log = Log.make("LaTeX")
    /// Edits since the last compile, so auto-compile skips no-op saves.
    @ObservationIgnored var dirtySinceCompile = true

    // MARK: Building

    func makeScrollView(document: LaTeXDocument, fontSize: Double) -> NSScrollView {
        if let scrollView { return scrollView }
        self.document = document
        self.fontSize = fontSize

        // TextKit 1, as in FolioCode, with temporary attributes for color. Contiguous layout:
        // non-contiguous layout stacked lines on top of each other here (verified in snapshots),
        // and a 100-page paper lays out in ~0.3 s with ~2 ms per keystroke (LaTeXPerformanceTests).
        let textView = TeXTextView(usingTextLayoutManager: false)
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        layoutManager.delegate = self
        textView.textContainer?.replaceLayoutManager(layoutManager)
        textView.controller = self
        configure(textView)

        let scrollView = CodeScrollView()
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = CodeTheme.background
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(didScroll), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(jumpRequested(_:)), name: .latexJumpToLine, object: nil)

        if let storage = textView.textStorage {
            storage.setAttributedString(NSAttributedString(string: document.loadedText, attributes: baseAttributes()))
            document.liveText = storage
            highlighter.reset(text: storage.mutableString)
            storage.delegate = self
        }
        textView.indentUnit = document.loadedText.contains("\n\t") && !document.loadedText.contains("\n  ") ? "\t" : "  "

        let ruler = TeXRuler(textView: textView, scrollView: scrollView)
        ruler.controller = self
        ruler.font = .monospacedDigitSystemFont(ofSize: max(9, fontSize - 2), weight: .regular)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        self.textView = textView
        self.scrollView = scrollView
        self.ruler = ruler
        scrollView.hasHorizontalScroller = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        lineCount = highlighter.lines.count
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        scheduleParse(immediately: true)
        scheduleProject(immediately: true)
        if let url = fileURL, let line = Self.pendingJumps.removeValue(forKey: url.standardizedFileURL) {
            DispatchQueue.main.async { [weak self] in self?.selectLine(line - 1) }
        }
        return scrollView
    }

    private func configure(_ textView: TeXTextView) {
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = UserDefaults.standard.object(forKey: Keys.spellCheck) as? Bool ?? true
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesFontPanel = false
        textView.drawsBackground = true
        textView.backgroundColor = CodeTheme.background
        textView.insertionPointColor = CodeTheme.accent
        textView.selectedTextAttributes = [.backgroundColor: CodeTheme.selection]
        textView.textContainerInset = NSSize(width: 8, height: 12)
        textView.textContainer?.lineFragmentPadding = 6
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = self
        textView.typingAttributes = baseAttributes()
        textView.setAccessibilityLabel("LaTeX source")
        textView.setAccessibilityRoleDescription("source editor")
    }

    func baseAttributes() -> [NSAttributedString.Key: Any] {
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        let style = NSMutableParagraphStyle()
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        style.defaultTabInterval = space * 2
        style.tabStops = []
        style.lineHeightMultiple = 1.25
        return [.font: font, .paragraphStyle: style, .foregroundColor: CodeTheme.foreground]
    }

    /// Dynamic Type for the editor: ⌘+ / ⌘− and the Settings font size.
    func setFontSize(_ size: Double) {
        guard size != fontSize, let textView, let storage = textView.textStorage else { return }
        fontSize = min(36, max(9, size))
        let attributes = baseAttributes()
        storage.beginEditing()
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        textView.typingAttributes = attributes
        ruler?.font = .monospacedDigitSystemFont(ofSize: max(9, fontSize - 2), weight: .regular)
        colorizeVisible()
        applyDiagnosticAttributes()
    }

    // MARK: Status

    func updateCaret() {
        guard let textView else { return }
        let selection = textView.selectedRange()
        let line = highlighter.lines.line(containing: selection.location)
        let column = selection.location - highlighter.lines.start(ofLine: line) + 1
        if caretLine != line { caretLine = line }
        if caretColumn != column { caretColumn = column }
    }

    var visibleCharacterRange: NSRange? {
        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return nil }
        let visible = textView.visibleRect
        let padded = visible.insetBy(dx: 0, dy: -visible.height).offsetBy(
            dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: padded, in: container)
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    func colorizeVisible() {
        guard let textView, let layoutManager = textView.layoutManager, let range = visibleCharacterRange else { return }
        highlighter.colorize(range, in: textView.text, layoutManager: layoutManager)
    }

    /// Re-parses structure and word count off the main thread, debounced while typing.
    func scheduleParse(immediately: Bool = false) {
        parseTask?.cancel()
        parseTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled, let text = self?.textView?.textStorage?.string else { return }
            let (structure, words) = await Task.detached(priority: .utility) { (TeXStructure.parse(text), TeXText.wordCount(text)) }.value
            guard !Task.isCancelled, let self else { return }
            if self.structure != structure { self.structure = structure }
            self.wordCount = words
            self.ruler?.needsDisplay = true
        }
    }

    /// Reloads the project (root, file tree, labels, bibliography) from disk.
    func scheduleProject(immediately: Bool = false) {
        projectTask?.cancel()
        guard let url = fileURL, let text = textView?.textStorage?.string else { return }
        projectTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(800)) }
            guard !Task.isCancelled else { return }
            let project = await Task.detached(priority: .utility) { TeXProject.load(for: url, text: text) }.value
            guard !Task.isCancelled, let self else { return }
            self.project = project
        }
    }

    @objc func didScroll() {
        colorizeVisible()
        ruler?.needsDisplay = true
        dismissHover()
    }

    /// Marks the window edited so NSDocument autosaves (see FolioCode's `noteChange`).
    func noteChange() {
        (textView?.window?.windowController?.document as? NSDocument)?.updateChangeCount(.changeDone)
    }

    func tearDown() {
        if let text = textView?.textStorage?.string { document?.editorWillClose(text: text) }
        NotificationCenter.default.removeObserver(self)
        for task in [parseTask, projectTask, compileTask, autoCompileTask, hoverTask] { task?.cancel() }
        dismissHover()
        completionPanel?.close()
    }

    // MARK: Navigation

    func selectLine(_ line: Int, column: Int = 0) {
        guard let textView else { return }
        let range = highlighter.lines.contentRange(ofLine: line, length: textView.text.length)
        let caret = NSRange(location: min(range.location + column, range.upperBound), length: 0)
        unfold(containing: caret.location)
        textView.setSelectedRange(caret)
        textView.scrollRangeToVisible(caret)
        textView.showFindIndicator(for: NSRange(location: range.location, length: max(1, range.length)))
        textView.window?.makeFirstResponder(textView)
    }

    func goTo(_ section: TeXStructure.Section) {
        guard let textView, section.location <= textView.text.length else { return }
        selectLine(highlighter.lines.line(containing: section.location))
    }

    /// Opens a project file in Folio; `.tex` files open in this editor.
    func open(_ file: TeXProject.File, line: Int? = nil) {
        if let line { Self.pendingJumps[file.url.standardizedFileURL] = line }
        NSDocumentController.shared.openDocument(withContentsOf: file.url, display: true) { _, alreadyOpen, _ in
            if alreadyOpen, let line {
                NotificationCenter.default.post(name: .latexJumpToLine, object: nil, userInfo: ["url": file.url, "line": line])
            }
        }
    }

    /// One-based lines waiting for a window that's still opening.
    static var pendingJumps: [URL: Int] = [:]

    @objc private func jumpRequested(_ note: Notification) {
        guard let url = note.userInfo?["url"] as? URL, let line = note.userInfo?["line"] as? Int,
            url.standardizedFileURL == fileURL?.standardizedFileURL
        else { return }
        Self.pendingJumps[url.standardizedFileURL] = nil
        textView?.window?.makeKeyAndOrderFront(nil)
        selectLine(line - 1)
    }
}

extension Notification.Name {
    static let latexJumpToLine = Notification.Name("app.folio.latex.jump")
}

// MARK: - Delegates

extension LaTeXController: @preconcurrency NSTextStorageDelegate {
    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        highlighter.didEdit(textStorage.mutableString, editedRange: editedRange, delta: delta)
        shiftRanges(editedRange: editedRange, delta: delta)
    }
}

extension LaTeXController: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        noteChange()
        dirtySinceCompile = true
        colorizeVisible()
        let count = highlighter.lines.count
        if lineCount != count {
            lineCount = count
            ruler?.updateThickness()
        }
        ruler?.needsDisplay = true
        dismissHover()
        scheduleParse()
        scheduleAutoCompile()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        updateCaret()
        updateBracketMatch()
        if let textView { unfold(containing: textView.selectedRange().location) }
        textView?.needsDisplay = true
        ruler?.needsDisplay = true
        if completion != nil, let textView, let context = completion?.context,
            !NSLocationInRange(
                textView.selectedRange().location, NSRange(location: context.range.location, length: context.range.length + 1))
        {
            _ = dismissCompletion()
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager ?? view.window?.undoManager }

    /// Spell check reads prose only: commands, math, keys and comments are skipped.
    func textView(_ textView: NSTextView, shouldSetSpellingState value: Int, range affectedCharRange: NSRange) -> Int {
        guard value != 0, let view = textView as? TeXTextView else { return value }
        let text = view.text
        let line = highlighter.lines.line(containing: affectedCharRange.location)
        let prose = highlighter.prose(forLine: line, in: text)
        return prose.contains { NSIntersectionRange($0, affectedCharRange).length == affectedCharRange.length } ? value : 0
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        false
    }
}
