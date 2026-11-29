import AppKit
public import Foundation
import NaturalLanguage
import PDFKit
@preconcurrency public import Translation
public import UniformTypeIdentifiers

/// On-device translation of documents, PDFs (their text, as a new document) and subtitle files.
///
/// Two ways in. The editors use SwiftUI's `.translationTask`, which works on macOS 15 and shows
/// the system's download prompt when a language is missing (``TranslatePanel``). Tools and agents
/// have no window to prompt from, so on macOS 26 they open `TranslationSession(installedSource:target:)`
/// and fail with `LANGUAGE_NOT_INSTALLED` (and a hint) when the languages aren't downloaded yet.
public nonisolated enum Translator {
    /// Target languages offered in the app and the tool catalog.
    public static let languages: [(id: String, name: String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"),
        ("pt-BR", "Portuguese (Brazil)"), ("nl", "Dutch"), ("pl", "Polish"), ("tr", "Turkish"), ("ru", "Russian"),
        ("uk", "Ukrainian"), ("ar", "Arabic"), ("hi", "Hindi"), ("id", "Indonesian"), ("vi", "Vietnamese"),
        ("th", "Thai"), ("ja", "Japanese"), ("ko", "Korean"), ("zh-Hans", "Chinese (Simplified)"),
        ("zh-Hant", "Chinese (Traditional)"),
    ]

    public static func name(of id: String) -> String { languages.first { $0.id == id }?.name ?? id }

    /// Files the tool takes: documents, PDFs, subtitles, plain text and Markdown.
    public static let inputTypes: [UTType] =
        [.pdf, .rtf, .rtfd, .plainText, UTType(filenameExtension: "md")!]
        + ["docx", "doc", "odt", "srt", "vtt"].compactMap { UTType(filenameExtension: $0) }

    // MARK: Files (tools and agents)

    /// Translates `url` into a new file next to it, "Name (French).ext". Subtitles, text and
    /// Markdown keep their format; RTF stays RTF; other documents and PDFs become DOCX.
    @MainActor
    public static func translateFile(_ url: URL, to target: String) async throws -> URL {
        let file = try await TranslatableFile.read(url)
        let source = try detectLanguage(file.sample, target: target)
        guard #available(macOS 26, *) else {
            throw IntelligenceError(
                .unavailable, "Translating without a window needs macOS 26 or later.",
                hint: "Open the document in Folio and use Translate in the toolbar, which works on macOS 15.")
        }
        let session = try await installedSession(from: source, to: Locale.Language(identifier: target))
        let output = try await file.translated { try await translate($0, with: session) }
        let destination = outputURL(for: url, language: target, ext: file.outputExtension)
        try output.write(to: destination, options: .withoutOverwriting)
        return destination
    }

    @available(macOS 26, *) @MainActor
    static func installedSession(from source: Locale.Language, to target: Locale.Language) async throws -> TranslationSession {
        let sourceName = Locale.current.localizedString(forIdentifier: source.minimalIdentifier) ?? source.minimalIdentifier
        let targetName = Locale.current.localizedString(forIdentifier: target.minimalIdentifier) ?? target.minimalIdentifier
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed: return TranslationSession(installedSource: source, target: target)
        case .supported:
            throw IntelligenceError(
                .languageNotInstalled, "\(sourceName) to \(targetName) isn't downloaded on this Mac.",
                hint:
                    "Download both in System Settings › General › Language & Region › Translation Languages, or translate once in Folio's editor, which offers the download. Then try again."
            )
        case .unsupported: throw IntelligenceError(.unsupportedInput, "Apple's translation doesn't support \(sourceName) to \(targetName).")
        @unknown default: throw IntelligenceError(.unsupportedInput, "Apple's translation can't do \(sourceName) to \(targetName).")
        }
    }

    /// The dominant language of `sample`, which must differ from `target`.
    static func detectLanguage(_ sample: String, target: String) throws -> Locale.Language {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage, language != .undetermined else {
            throw IntelligenceError(.unsupportedInput, "Folio couldn't tell which language this is in.")
        }
        let source = Locale.Language(identifier: language.rawValue)
        guard source.languageCode != Locale.Language(identifier: target).languageCode else {
            throw IntelligenceError(.unsupportedInput, "It's already in \(name(of: target)).")
        }
        return source
    }

    static func outputURL(for input: URL, language: String, ext: String) -> URL {
        let name = input.deletingPathExtension().lastPathComponent + " (\(Translator.name(of: language)))"
        let folder = input.deletingLastPathComponent()
        var candidate = folder.appending(path: "\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    // MARK: Strings

    /// Every string translated, in order; blank strings are passed through. Batches of 100 keep
    /// memory flat on long files.
    @MainActor
    public static func translate(_ strings: [String], with session: TranslationSession) async throws -> [String] {
        var out = strings
        let indices = strings.indices.filter { !strings[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for start in stride(from: 0, to: indices.count, by: 100) {
            try Task.checkCancellation()
            let batch = indices[start..<min(start + 100, indices.count)]
            // Built here and never touched again, so handing them to the session can't race.
            nonisolated(unsafe) let requests = batch.map {
                TranslationSession.Request(sourceText: strings[$0], clientIdentifier: String($0))
            }
            for response in try await session.translations(from: requests) {
                if let id = response.clientIdentifier.flatMap(Int.init) { out[id] = response.targetText }
            }
        }
        return out
    }

    // MARK: Documents (the editors)

    /// `document` translated paragraph by paragraph. Each paragraph keeps the attributes of its
    /// longest run (headings, lists, alignment, fonts); paragraphs with attachments are left as they are.
    /// Inline styling (one bold word) is kept by translating each styled run on its own too and
    /// styling where that translation appears in the paragraph's.
    @MainActor
    public static func translate(_ document: NSAttributedString, with session: TranslationSession) async throws -> NSAttributedString {
        let texts = paragraphTexts(document)
        return rebuild(document, translated: try await translate(texts, with: session))
    }

    /// Each paragraph's text (empty for paragraphs with attachments, which aren't translated),
    /// then the text of every inline-styled run, paragraph by paragraph.
    static func paragraphTexts(_ document: NSAttributedString) -> [String] {
        let ranges = paragraphRanges(document.string)
        let paragraphs = ranges.map { range in
            let text = (document.string as NSString).substring(with: range)
            return text.contains("\u{FFFC}") ? "" : text
        }
        let runs = zip(ranges, paragraphs).flatMap { range, text in text.isEmpty ? [] : styledRuns(document, in: range).map(\.text) }
        return paragraphs + runs
    }

    /// `document` with each paragraph replaced by its translation (`paragraphTexts` order).
    static func rebuild(_ document: NSAttributedString, translated: [String]) -> NSAttributedString {
        let out = NSMutableAttributedString(attributedString: document)
        let ranges = paragraphRanges(document.string)
        // The styled runs' translations follow the paragraphs', in paragraph order.
        var runTranslations = translated.dropFirst(ranges.count).makeIterator()
        var replacements: [(range: NSRange, text: NSAttributedString)] = []
        for (index, range) in ranges.enumerated() where index < translated.count {
            let original = (document.string as NSString).substring(with: range)
            guard !original.contains("\u{FFFC}") else { continue }
            let runs = styledRuns(document, in: range).map { ($0, runTranslations.next()) }
            guard translated[index] != original else { continue }
            let paragraph = NSMutableAttributedString(string: translated[index], attributes: dominantAttributes(document, in: range))
            let ns = translated[index] as NSString
            var searchFrom = 0
            for (run, translation) in runs {
                // The run's own translation, or its original text (names and numbers often stay).
                for candidate in [translation, run.text].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                where !candidate.isEmpty {
                    var found = ns.range(
                        of: candidate, options: .caseInsensitive, range: NSRange(location: searchFrom, length: ns.length - searchFrom))
                    if found.location == NSNotFound { found = ns.range(of: candidate, options: .caseInsensitive) }
                    guard found.location != NSNotFound else { continue }
                    paragraph.setAttributes(run.attributes, range: found)
                    searchFrom = NSMaxRange(found)
                    break
                }
            }
            replacements.append((range, paragraph))
        }
        for (range, text) in replacements.reversed() { out.replaceCharacters(in: range, with: text) }
        return out
    }

    /// Runs in `range` styled differently from the paragraph's longest run, with some text.
    private static func styledRuns(
        _ string: NSAttributedString, in range: NSRange
    ) -> [(text: String, attributes: [NSAttributedString.Key: Any])] {
        let dominant = dominantAttributes(string, in: range) as NSDictionary
        var runs: [(text: String, attributes: [NSAttributedString.Key: Any])] = []
        string.enumerateAttributes(in: range) { attributes, run, _ in
            let text = (string.string as NSString).substring(with: run)
            guard !dominant.isEqual(to: attributes), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            runs.append((text, attributes))
        }
        return runs
    }

    /// Ranges of each paragraph's text, without its line terminator.
    static func paragraphRanges(_ string: String) -> [NSRange] {
        let ns = string as NSString
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) {
            _, range, _, _ in
            if range.length > 0 { ranges.append(range) }
        }
        return ranges
    }

    private static func dominantAttributes(_ string: NSAttributedString, in range: NSRange) -> [NSAttributedString.Key: Any] {
        var best: (length: Int, attributes: [NSAttributedString.Key: Any]) = (0, [:])
        string.enumerateAttributes(in: range) { attributes, run, _ in
            if run.length > best.length { best = (run.length, attributes) }
        }
        return best.attributes
    }
}

// MARK: - File formats

/// A file split into the strings to translate and a way to put translations back.
nonisolated struct TranslatableFile: Sendable {
    enum Kind: Sendable { case lines(prefixes: [String]), subtitles, rich(NSAttributedString.DocumentType), pdf }

    let kind: Kind
    /// Strings to translate.
    let strings: [String]
    /// The file's lines (subtitles), or data (rich) needed to rebuild it.
    let template: [String]
    let data: Data
    let outputExtension: String

    var sample: String { String(strings.joined(separator: "\n").prefix(4000)) }

    static func read(_ url: URL) async throws -> TranslatableFile {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext) ?? .data
        return try await offPool {
            if ext == "srt" || ext == "vtt" {
                let lines = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
                    .components(separatedBy: "\n")
                return TranslatableFile(subtitles: lines, ext: ext)
            }
            if type.conforms(to: .pdf) {
                guard let document = PDFDocument(url: url), !document.isLocked else {
                    throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) is locked or isn't a PDF Folio can read.")
                }
                let pages = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
                guard pages.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    throw IntelligenceError(
                        .unsupportedInput, "This PDF has no text layer.", hint: "Recognize its text first (pdf.ocr), then translate.")
                }
                return TranslatableFile(kind: .pdf, strings: pages, template: [], data: Data(), outputExtension: "docx")
            }
            if let documentType = TextReader.richType(type) {
                let data = try Data(contentsOf: url)
                let string = try NSAttributedString(data: data, options: [.documentType: documentType], documentAttributes: nil)
                let texts = Translator.paragraphTexts(string)
                return TranslatableFile(
                    kind: .rich(documentType), strings: texts, template: [], data: data,
                    outputExtension: documentType == .rtf ? "rtf" : "docx")
            }
            if type.conforms(to: .text) {
                let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
                let split = lines.map(splitMarkdownPrefix)
                return TranslatableFile(
                    kind: .lines(prefixes: split.map(\.prefix)), strings: split.map(\.text), template: [], data: Data(),
                    outputExtension: ext.isEmpty ? "txt" : ext)
            }
            throw IntelligenceError(.unsupportedInput, "Folio can't translate \(url.lastPathComponent).")
        }
    }

    init(kind: Kind, strings: [String], template: [String], data: Data, outputExtension: String) {
        self.kind = kind
        self.strings = strings
        self.template = template
        self.data = data
        self.outputExtension = outputExtension
    }

    /// SRT and VTT: each cue's text lines are translated together as one line; numbers, timings,
    /// cue identifiers, headers and blank lines stay exactly as they were.
    init(subtitles lines: [String], ext: String) {
        var strings: [String] = []
        var template: [String] = []
        var index = 0
        var inHeaderBlock = false
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let nextIsTiming = index + 1 < lines.count && lines[index + 1].contains("-->")
            if trimmed.isEmpty {
                inHeaderBlock = false
                template.append(line)
            } else if inHeaderBlock || trimmed.contains("-->") || nextIsTiming || trimmed.allSatisfy(\.isNumber)
                || ["WEBVTT", "NOTE", "STYLE", "REGION"].contains(where: { trimmed.hasPrefix($0) })
            {
                if ["WEBVTT", "NOTE", "STYLE", "REGION"].contains(where: { trimmed.hasPrefix($0) }) { inHeaderBlock = true }
                template.append(line)
            } else {
                var cue = [trimmed]
                while index + 1 < lines.count, !lines[index + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    index += 1
                    cue.append(lines[index].trimmingCharacters(in: .whitespaces))
                }
                template.append("\u{0}\(strings.count)")
                strings.append(cue.joined(separator: " "))
            }
            index += 1
        }
        self.init(kind: .subtitles, strings: strings, template: template, data: Data(), outputExtension: ext)
    }

    /// "# ", "- ", "* ", "> ", "1. " and indentation stay; the rest of the line is translated.
    static func splitMarkdownPrefix(_ line: String) -> (prefix: String, text: String) {
        guard let match = line.firstMatch(of: /^\s*(?:#{1,6}\s+|[-*+]\s+(?:\[[ xX]\]\s+)?|>\s*|\d+[.)]\s+)?/) else { return ("", line) }
        let prefix = String(line[match.range])
        return (prefix, String(line[match.range.upperBound...]))
    }

    /// The file rebuilt with `translate`'s output for ``strings``.
    @MainActor
    func translated(_ translate: ([String]) async throws -> [String]) async throws -> Data {
        let out = try await translate(strings)
        switch kind {
        case .subtitles:
            let lines = template.map { line in line.hasPrefix("\u{0}") ? out[Int(line.dropFirst())!] : line }
            return Data(lines.joined(separator: "\n").utf8)
        case .lines(let prefixes):
            return Data(zip(prefixes, out).map { $0 + $1 }.joined(separator: "\n").utf8)
        case .pdf:
            let body = NSAttributedString(
                string: out.joined(separator: "\n\n"), attributes: [.font: NSFont.systemFont(ofSize: 12)])
            return try body.data(
                from: NSRange(location: 0, length: body.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        case .rich(let documentType):
            let string = try NSAttributedString(data: data, options: [.documentType: documentType], documentAttributes: nil)
            let result = Translator.rebuild(string, translated: out)
            let type: NSAttributedString.DocumentType = documentType == .rtf ? .rtf : .officeOpenXML
            return try result.data(from: NSRange(location: 0, length: result.length), documentAttributes: [.documentType: type])
        }
    }
}
