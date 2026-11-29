import AppKit
import FolioCode
import PDFKit

/// Compiling, the PDF, SyncTeX and problems at their lines.
extension LaTeXController {
    /// Recompile after a pause in typing, the way Overleaf's auto-compile does, but locally.
    func scheduleAutoCompile() {
        autoCompileTask?.cancel()
        guard autoCompile, engine != nil, !status.needsDownloads else { return }
        autoCompileTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self, self.dirtySinceCompile else { return }
            self.compile()
        }
    }

    func compile() {
        guard let engine else {
            sheet = .setup
            return
        }
        compileTask?.cancel()
        dismissHover()
        status.phase = .compiling
        status.message = nil
        dirtySinceCompile = false
        compileTask = Task { [weak self] in
            guard let self else { return }
            guard let root = await self.prepareRoot() else {
                self.status.phase = .done
                self.status.message = "Save the document to compile it"
                return
            }
            var request = TeXCompiler.Request(root: root, engine: engine)
            request.allowDownloads = UserDefaults.standard.bool(forKey: Keys.allowDownloads)
            request.known = self.known
            do {
                let result = try await Task.detached(priority: .userInitiated) { try await TeXCompiler.compile(request) }.value
                guard !Task.isCancelled else { return }
                self.apply(result)
            } catch is CancellationError {
                return
            } catch {
                self.status.phase = .done
                self.status.message = "Couldn’t run \(engine.name): \(error.localizedDescription)"
                self.status.produced = false
            }
        }
    }

    /// Labels, citation keys and commands the project has, for "did you mean" fixes.
    var known: TeXLog.Known {
        var known = TeXLog.Known()
        known.labels = structure.labels.map(\.key) + (project?.labels.map(\.key) ?? [])
        known.citations = project?.bibliography.map(\.key) ?? []
        known.commands = structure.commands + (project?.commands ?? [])
        return known
    }

    /// Saves the document so the compiler reads what's on screen, and returns the root to
    /// status. Untitled documents compile from a copy in the build folder.
    func prepareRoot() async -> URL? {
        guard let nsDocument = textView?.window?.windowController?.document as? NSDocument else { return nil }
        if let url = nsDocument.fileURL {
            if nsDocument.isDocumentEdited {
                await withCheckedContinuation { continuation in
                    nsDocument.autosave(withImplicitCancellability: false) { _ in continuation.resume() }
                }
            }
            return project?.root ?? url
        }
        let folder = TeXCompiler.buildFolder(for: URL(filePath: "/untitled/\(ObjectIdentifier(self).hashValue)"))
        let root = folder.appending(path: "Untitled.tex")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try (textView?.textStorage?.string ?? "").write(to: root, atomically: true, encoding: .utf8)
            return root
        } catch {
            return nil
        }
    }

    func apply(_ result: TeXCompileResult) {
        status.phase = .done
        status.duration = result.duration
        status.needsDownloads = result.needsDownloads
        status.errors = result.errors
        status.warnings = result.warnings
        status.produced = result.pdf != nil
        diagnostics = result.diagnostics.sorted { ($0.severity, $0.line ?? 0) < ($1.severity, $1.line ?? 0) }
        if result.needsDownloads {
            status.message = "Tectonic needs to download packages this document uses"
        } else if result.pdf == nil {
            status.message = result.errors > 0 ? "No PDF: fix the first error and compile again" : "No pages were produced"
        }
        if let url = result.pdf, let data = try? Data(contentsOf: url), let document = PDFDocument(data: data) {
            pdf = document
            pdfRevision += 1
        }
        syncTeX = nil
        if let synctex = result.synctex {
            Task { [weak self] in
                let parsed = await Task.detached(priority: .utility) { SyncTeX(url: synctex) }.value
                self?.syncTeX = parsed
            }
        }
        applyDiagnosticAttributes()
        ruler?.needsDisplay = true
        textView?.needsDisplay = true
        announce()
        log.notice("Compiled with \(result.engine.name, privacy: .public): \(result.errors) errors, \(result.warnings) warnings")
    }

    /// VoiceOver hears the outcome without having to find the status bar.
    private func announce() {
        let text: String
        if status.errors > 0 {
            text = "Compiled with \(status.errors) \(status.errors == 1 ? "error" : "errors")"
        } else if status.produced {
            text = status.warnings > 0 ? "PDF updated, \(status.warnings) \(status.warnings == 1 ? "warning" : "warnings")" : "PDF updated"
        } else {
            text = status.message ?? "Compile finished"
        }
        guard let window = textView?.window else { return }
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func allowDownloadsAndCompile() {
        UserDefaults.standard.set(true, forKey: Keys.allowDownloads)
        status.needsDownloads = false
        compile()
    }

    func installTectonic() async throws {
        let engine = try await TectonicInstaller.install()
        self.engine = engine
        UserDefaults.standard.set(true, forKey: Keys.allowDownloads)
        compile()
    }

    // MARK: Problems in this file

    /// Does a diagnostic's file name refer to the file in this window?
    func isThisFile(_ name: String?) -> Bool {
        guard let fileURL else { return name == nil || name == "Untitled.tex" }
        guard let name else { return project?.root.standardizedFileURL == fileURL.standardizedFileURL }
        let folder = project?.folder ?? fileURL.deletingLastPathComponent()
        var url = name.hasPrefix("/") ? URL(filePath: name) : folder.appending(path: name)
        if url.pathExtension.isEmpty { url.appendPathExtension("tex") }
        return url.standardizedFileURL.resolvingSymlinksInPath() == fileURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    var fileDiagnostics: [TeXDiagnostic] { diagnostics.filter { $0.line != nil && isThisFile($0.file) } }

    /// The worst problem on each zero-based line, for the gutter.
    var lineMarks: [Int: TeXDiagnostic.Severity] {
        var marks: [Int: TeXDiagnostic.Severity] = [:]
        for d in fileDiagnostics {
            guard let line = d.line else { continue }
            marks[line - 1] = min(marks[line - 1] ?? .badbox, d.severity)
        }
        return marks
    }

    /// Dotted underlines under lines with errors and warnings.
    func applyDiagnosticAttributes() {
        guard let textView, let layoutManager = textView.layoutManager else { return }
        let all = NSRange(location: 0, length: textView.text.length)
        layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: all)
        layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: all)
        for d in fileDiagnostics where d.severity != .badbox {
            guard let line = d.line, line - 1 < highlighter.lines.count else { continue }
            var range = highlighter.lines.contentRange(ofLine: line - 1, length: textView.text.length)
            // Underline from the first non-space character.
            while range.length > 0, textView.text.character(at: range.location) == 32 || textView.text.character(at: range.location) == 9 {
                range.location += 1
                range.length -= 1
            }
            guard range.length > 0 else { continue }
            let style = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
            layoutManager.addTemporaryAttributes(
                [.underlineStyle: style, .underlineColor: LaTeXTheme.color(d.severity)], forCharacterRange: range)
        }
    }

    func revealProblem(onLine line: Int) {
        selectLine(line)
        problemsRequest += 1
    }

    func reveal(_ d: TeXDiagnostic) {
        guard let line = d.line else { return }
        if isThisFile(d.file) {
            selectLine(line - 1)
        } else if let name = d.file, let folder = project?.folder ?? fileURL?.deletingLastPathComponent() {
            var url = name.hasPrefix("/") ? URL(filePath: name) : folder.appending(path: name)
            if url.pathExtension.isEmpty { url.appendPathExtension("tex") }
            open(TeXProject.File(path: name, url: url, isFolder: false, children: nil), line: line)
        }
    }

    func applyFix(_ d: TeXDiagnostic) {
        guard let fix = d.fix, let textView else { return }
        let text = textView.text
        switch fix {
        case .addPackage(let package):
            // After the last \usepackage, else after \documentclass.
            let s = TeXStructure.parse(text as String)
            let preambleEnd = s.blocks.first { $0.name == "document" }?.begin ?? text.length
            let pattern = try? NSRegularExpression(pattern: #"\\(usepackage|documentclass)(\[[^\]]*\])?\{[^}]*\}[^\n]*\n"#)
            let matches = pattern?.matches(in: text as String, range: NSRange(location: 0, length: preambleEnd)) ?? []
            let at = matches.last?.range.upperBound ?? 0
            let line = "\\usepackage{\(package)}\n"
            // Keep the caret where it was (the line goes in above it).
            var caret = textView.selectedRange()
            if caret.location >= at { caret.location += (line as NSString).length }
            textView.replace(NSRange(location: at, length: 0), with: line, selection: caret, action: fix.title)
        case .replaceCommand(let old, let new):
            guard let line = d.line else { return }
            let range = highlighter.lines.contentRange(ofLine: line - 1, length: text.length)
            let found = text.range(of: "\\" + old, options: [], range: range)
            guard found.location != NSNotFound else { return }
            textView.replace(found, with: "\\" + new, action: fix.title)
        case .replaceKey(let old, let new):
            guard let line = d.line else { return }
            let range = highlighter.lines.contentRange(ofLine: line - 1, length: text.length)
            let found = text.range(of: old, options: [], range: range)
            guard found.location != NSNotFound else { return }
            textView.replace(found, with: new, action: fix.title)
        case .insertEnd(let env):
            guard let line = d.line else { return }
            let end = highlighter.lines.contentRange(ofLine: max(0, line - 2), length: text.length).upperBound
            textView.replace(NSRange(location: end, length: 0), with: "\n\\end{\(env)}", action: fix.title)
        }
        diagnostics.removeAll { $0 == d }
        applyDiagnosticAttributes()
        ruler?.needsDisplay = true
        textView.needsDisplay = true
    }

    // MARK: SyncTeX

    /// Shows the caret's line in the PDF.
    func showInPDF() {
        guard let syncTeX, let textView else { return }
        let line = highlighter.lines.line(containing: textView.selectedRange().location) + 1
        let file = fileURL ?? project?.root ?? URL(filePath: "/Untitled.tex")
        guard let hit = syncTeX.forward(file: file, line: line) else { return }
        pdfTarget = PDFTarget(page: hit.page, rect: hit.rect)
    }

    /// A click in the PDF: go to the source line (top-left page coordinates).
    func syncFromPDF(page: Int, point: CGPoint) {
        guard let syncTeX, let hit = syncTeX.inverse(page: page, point: point) else { return }
        let url = URL(filePath: hit.file).standardizedFileURL
        if fileURL == nil || url.resolvingSymlinksInPath() == fileURL?.standardizedFileURL.resolvingSymlinksInPath()
            || hit.file.hasSuffix("Untitled.tex")
        {
            selectLine(hit.line - 1)
        } else {
            open(TeXProject.File(path: url.lastPathComponent, url: url, isFolder: false, children: nil), line: hit.line)
        }
    }

    // MARK: Export

    func exportPDF() {
        guard let pdf else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".pdf"
        if let folder = fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pdf.write(to: url)
    }
}
