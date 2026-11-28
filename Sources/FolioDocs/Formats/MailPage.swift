public import Foundation

/// A mail message (or an mbox of them) as one HTML page: subject, header lines, attachment
/// names, body. Message HTML is untrusted: scripts, frames, forms, event handlers and
/// `javascript:` links go here, then `HTMLLockdown` blanks every remote resource before the
/// importer sees it. `cid:` images become `data:` URIs from the message itself.
public nonisolated extension MailMessage {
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
        pattern: #"<\s*/?\s*(script|iframe|frame|frameset|object|embed|applet|meta|base|link|form|input|button|textarea|"#
            + #"select|svg|math)\b[^>]*>"#,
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
    static func sanitized(_ html: String, inline: [Attachment]) -> String {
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
        var parts: [String: Attachment] = [:]
        for part in inline {
            if let id = part.contentID?.lowercased(), parts[id] == nil { parts[id] = part }
        }
        return HTMLLockdown.replacing(cid, in: s) { match, text in
            let id = text.substring(with: match.range(at: 1))
            guard let part = parts[(id.removingPercentEncoding ?? id).lowercased()], part.type.hasPrefix("image/") else { return "" }
            return "data:" + part.type + ";base64," + part.data.base64EncodedString()
        }
    }
}
