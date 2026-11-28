import AppKit
import FolioDocs
import Foundation

/// Mail: an eml message or an mbox of them, rendered as a document (headers, then the body),
/// the attachments of one message as a zip, or an mbox split into one eml per message.
///
/// Message HTML is untrusted: scripts, frames, forms, event handlers and `javascript:` links
/// are removed here, then the shared lockdown blanks every remote resource before the
/// importer sees it. `cid:` images become `data:` URIs from the message itself.
nonisolated enum MailConverter: FamilyConverter {
    static let family: Format.Family = .document

    static let documents: [Format] = [.pdf, .docx, .rtf, .odt, .html, .md, .txt]

    static func targets(from source: Format) -> [Target] {
        guard source == .eml || source == .mbox else { return [] }
        let rendered = documents.map { DocumentFamilyConverter.target(from: source, to: $0) }
        if source == .eml {
            return rendered + [
                Target(to: .zip, fidelity: .lossless, losslessAvailable: true, notes: "The message's attachments, byte for byte.")
            ]
        }
        return rendered + [
            Target(to: .eml, fidelity: .lossless, losslessAvailable: true, notes: "A folder with one .eml file per message.")
        ]
    }

    static func convert(_ job: Job) async throws -> Outcome {
        let data = try DocumentFamilyConverter.readInput(job.input)
        switch job.target {
        case .zip: return try await offPool { try attachments(data, to: job.output) }
        case .eml: return try await offPool { try split(data, to: job.output) }
        default: break
        }
        let messages = job.source == .mbox ? MIME.split(mbox: data).map(MailMessage.init) : [MailMessage(data)]
        let html = page(messages)
        let title = messages.count == 1 ? messages[0].subject ?? Format.stem(of: job.input) : Format.stem(of: job.input)
        let target = job.target
        let produced = try await DocumentFamilyConverter.onMain(true, app: target == .pdf) {
            let text = try DocumentFamilyConverter.importHTML(Data(html.utf8))
            return try DocumentFamilyConverter.render(text, attributes: [.title: title], to: target)
        }
        job.progress(0.8)
        let pair = DocumentFamilyConverter.target(from: job.source, to: target)
        return try await DocumentFamilyConverter.deliver(produced, job: job, fidelity: pair.fidelity, drops: pair.drops)
    }

    static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        let data = try DocumentFamilyConverter.readInput(url)
        if format == .mbox {
            let messages = MIME.split(mbox: data).map(MailMessage.init)
            return [
                "messages": .int(Int64(messages.count)),
                "attachments": .int(Int64(messages.reduce(0) { $0 + $1.attachments.count })),
            ]
        }
        let message = MailMessage(data)
        var meta: [String: JSONValue] = [
            "attachments": .array(message.attachments.map { .string($0.name) }), "has_html": .bool(message.html != nil),
        ]
        for (key, value) in [("subject", message.subject), ("from", message.from), ("to", message.to), ("date", message.date)] {
            if let value { meta[key] = .string(value) }
        }
        return meta
    }

    static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        let data = try DocumentFamilyConverter.readInput(url)
        let messages = format == .mbox ? MIME.split(mbox: data).map(MailMessage.init) : [MailMessage(data)]
        let html = page(messages)
        return try await DocumentFamilyConverter.onMain(true) {
            let text = try DocumentFamilyConverter.importHTML(Data(html.utf8))
            return kind == .markdown ? Markdown.string(from: text) : DocumentFamilyConverter.plain(text)
        }
    }

    // MARK: Files

    static func attachments(_ data: Data, to output: URL) throws -> Outcome {
        let message = MailMessage(data)
        guard !message.attachments.isEmpty else {
            throw ConvertError(.unsupportedPair, "This message has no attachments.", hint: "Convert it to pdf, html, md or txt instead.")
        }
        var names = Set<String>()
        var entries: [ZipArchive.Entry] = []
        for attachment in message.attachments {
            entries.append(
                ZipArchive.Entry(path: unique(safeName(attachment.name, fallback: "attachment"), in: &names), data: attachment.data))
        }
        try ZipArchive.archive(entries).write(to: output)
        return Outcome(fidelity: .lossless, method: "extract", details: ["attachments": .int(Int64(entries.count))])
    }

    static func split(_ data: Data, to output: URL) throws -> Outcome {
        let messages = MIME.split(mbox: data)
        guard !messages.isEmpty else { throw ConvertError(.corruptInput, "This mbox has no messages.") }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var names = Set<String>()
        for (index, raw) in messages.enumerated() {
            let subject = MailMessage(raw).subject ?? "message"
            let name = unique(String(format: "%03d ", index + 1) + safeName(subject, fallback: "message") + ".eml", in: &names)
            try raw.write(to: output.appending(path: name))
        }
        return Outcome(fidelity: .lossless, method: "split", details: ["messages": .int(Int64(messages.count))], isDirectory: true)
    }

    /// A file name that stays inside its folder: no separators, no leading dots, no controls.
    static func safeName(_ name: String, fallback: String) -> String {
        let scalars = name.unicodeScalars.map { c -> Character in "/\\:".unicodeScalars.contains(c) || c.value < 0x20 ? "_" : Character(c) }
        let cleaned = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(120))
    }

    static func unique(_ name: String, in used: inout Set<String>) -> String {
        var candidate = name
        var n = 2
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        while used.contains(candidate.lowercased()) {
            candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            n += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    // MARK: Rendering

    /// One HTML page with every message: subject, header lines, attachment names, body.
    static func page(_ messages: [MailMessage]) -> String {
        var sections: [String] = []
        for message in messages {
            var s = "<h2>" + EPUB.escape(message.subject ?? "(no subject)") + "</h2>\n<p>"
            for (label, value) in [("From", message.from), ("To", message.to), ("Cc", message.cc), ("Date", message.date)] {
                if let value { s += "<b>" + label + ":</b> " + EPUB.escape(value) + "<br>" }
            }
            if !message.attachments.isEmpty {
                s += "<b>Attachments:</b> " + EPUB.escape(message.attachments.map(\.name).joined(separator: ", "))
            }
            s += "</p>\n"
            if let html = message.html {
                s += sanitized(html, inline: message.inline + message.attachments)
            } else if let plain = message.plain {
                for paragraph in plain.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") {
                    s += "<p>" + EPUB.escape(paragraph).replacingOccurrences(of: "\n", with: "<br>") + "</p>\n"
                }
            }
            sections.append(s)
        }
        return #"<html><head><meta charset="utf-8"></head><body>"# + sections.joined(separator: "\n<hr>\n") + "</body></html>"
    }

    static let dangerousBlock = try! NSRegularExpression(
        pattern: #"<\s*(script|iframe|object|embed|applet|frameset|noscript|template|svg|math)\b.*?<\s*/\s*\1\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    static let dangerousTag = try! NSRegularExpression(
        pattern:
            #"<\s*/?\s*(script|iframe|frame|frameset|object|embed|applet|meta|base|link|form|input|button|textarea|select|svg|math)\b[^>]*>"#,
        options: [.caseInsensitive])
    static let eventHandler = try! NSRegularExpression(
        pattern: #"\son[a-z]+\s*=\s*("[^"]*"|\x27[^\x27]*\x27|[^\s>]+)"#, options: [.caseInsensitive])
    static let scriptURL = try! NSRegularExpression(pattern: #"(java|vb)script\s*:"#, options: [.caseInsensitive])
    static let bodyTag = try! NSRegularExpression(
        pattern: #"<body\b[^>]*>(.*)</body\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    static let styleBlock = try! NSRegularExpression(
        pattern: #"<style\b[^>]*>.*?</style\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    static let cid = try! NSRegularExpression(pattern: #"cid:([^"\x27\s>)]+)"#, options: [.caseInsensitive])

    /// The message body with active content removed and `cid:` references inlined.
    static func sanitized(_ html: String, inline: [MailMessage.Attachment]) -> String {
        func strip(_ regex: NSRegularExpression, _ s: String, _ template: String = "") -> String {
            regex.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        let ns = html as NSString
        let all = NSRange(location: 0, length: ns.length)
        let styles = styleBlock.matches(in: html, range: all).map { m in ns.substring(with: m.range) }.joined()
        let inner = bodyTag.firstMatch(in: html, range: all).map { m in ns.substring(with: m.range(at: 1)) } ?? html
        var s = styles + inner
        s = strip(dangerousBlock, s)
        s = strip(dangerousTag, s)
        s = strip(eventHandler, s)
        s = strip(scriptURL, s, "blocked:")
        var parts: [String: MailMessage.Attachment] = [:]
        for part in inline {
            if let id = part.contentID?.lowercased(), parts[id] == nil { parts[id] = part }
        }
        return DocumentFamilyConverter.replacing(cid, in: s) { match, text in
            let id = text.substring(with: match.range(at: 1))
            guard let part = parts[(id.removingPercentEncoding ?? id).lowercased()], part.type.hasPrefix("image/") else { return "" }
            return "data:" + part.type + ";base64," + part.data.base64EncodedString()
        }
    }
}
