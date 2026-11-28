public import Foundation

/// Internet mail (RFC 5322) with MIME bodies (RFC 2045 to 2047, filenames from RFC 2231),
/// and mbox files.
///
/// The message is decoded as ISO Latin 1 first, which maps every byte to one character, so
/// headers and boundaries can be handled as text while bodies keep their exact bytes.
public nonisolated struct MIMEPart: Sendable {
    /// Unfolded headers in order, values still raw (encoded words not decoded).
    public var headers: [(name: String, value: String)]
    /// The body with its transfer encoding removed (leaf parts only).
    public var body: Data
    public var parts: [MIMEPart]

    public func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// `type/subtype` in lower case; `text/plain` when missing.
    public var contentType: String {
        (header("Content-Type").map { MIME.mainValue($0) } ?? "").lowercased().nonEmpty ?? "text/plain"
    }

    public var isMultipart: Bool { contentType.hasPrefix("multipart/") }

    /// The filename from Content-Disposition or Content-Type, decoded.
    public var filename: String? {
        let names = [
            header("Content-Disposition").flatMap { MIME.parameter("filename", in: $0) },
            header("Content-Type").flatMap { MIME.parameter("name", in: $0) },
        ]
        return names.compactMap { $0 }.first.map(MIME.decodeWords)
    }

    public var isAttachment: Bool {
        let disposition = header("Content-Disposition").map { MIME.mainValue($0).lowercased() }
        if disposition == "attachment" { return true }
        if contentType == "message/rfc822" { return true }
        return disposition != "inline" && filename != nil && !contentType.hasPrefix("text/")
    }

    /// `Content-ID` without its angle brackets.
    public var contentID: String? {
        header("Content-ID").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")) }
    }

    /// A text body decoded with its charset (UTF-8, then Windows Latin 1, when unknown).
    public var text: String {
        let charset = header("Content-Type").flatMap { MIME.parameter("charset", in: $0) }
        return MIME.string(body, charset: charset)
    }

    /// Every leaf part, depth first.
    public var leaves: [MIMEPart] { parts.isEmpty ? [self] : parts.flatMap(\.leaves) }
}

/// What a reader needs from one message.
public nonisolated struct MailMessage: Sendable {
    public struct Attachment: Sendable {
        public var name: String
        public var type: String
        public var data: Data
        public var contentID: String?
    }
    public var subject: String?
    public var from: String?
    public var to: String?
    public var cc: String?
    public var date: String?
    /// The HTML body, raw: sanitize it before rendering.
    public var html: String?
    public var plain: String?
    /// Real attachments (not inline images referenced from the HTML).
    public var attachments: [Attachment]
    /// Inline parts with a Content-ID, for `cid:` links.
    public var inline: [Attachment]
    /// The raw message bytes.
    public var raw: Data

    public init(_ data: Data) {
        let root = MIME.parse(data)
        raw = data
        subject = root.header("Subject").map(MIME.decodeWords)
        from = root.header("From").map(MIME.decodeWords)
        to = root.header("To").map(MIME.decodeWords)
        cc = root.header("Cc").map(MIME.decodeWords)
        date = root.header("Date")
        attachments = []
        inline = []
        for leaf in root.leaves {
            let type = leaf.contentType
            if leaf.isAttachment {
                let fallback = type == "message/rfc822" ? "message.eml" : "attachment-\(attachments.count + 1)"
                attachments.append(Attachment(name: leaf.filename ?? fallback, type: type, data: leaf.body, contentID: leaf.contentID))
            } else if type == "text/html", html == nil {
                html = leaf.text
            } else if type == "text/plain", plain == nil {
                plain = leaf.text
            } else if let id = leaf.contentID {
                inline.append(Attachment(name: leaf.filename ?? id, type: type, data: leaf.body, contentID: id))
            } else if !type.hasPrefix("text/") || leaf.filename != nil {
                attachments.append(
                    Attachment(name: leaf.filename ?? "attachment-\(attachments.count + 1)", type: type, data: leaf.body, contentID: nil))
            }
        }
    }
}

public nonisolated enum MIME {
    /// Parts nested deeper than this are kept as opaque leaves (a guard against crafted mail).
    static let maxDepth = 20

    public static func parse(_ data: Data) -> MIMEPart {
        parse(String(data: data, encoding: .isoLatin1) ?? "", depth: 0)
    }

    static func parse(_ message: String, depth: Int) -> MIMEPart {
        let (head, rawBody) = splitHead(message)
        var part = MIMEPart(headers: headers(head), body: Data(), parts: [])
        if part.isMultipart, depth < maxDepth,
            let boundary = part.header("Content-Type").flatMap({ parameter("boundary", in: $0) }), !boundary.isEmpty
        {
            part.parts = multipart(rawBody, boundary: boundary).map { parse($0, depth: depth + 1) }
            if !part.parts.isEmpty { return part }
        }
        let encoding = part.header("Content-Transfer-Encoding")?.trimmingCharacters(in: .whitespaces).lowercased()
        part.body = decodeTransfer(rawBody, encoding: encoding)
        return part
    }

    /// Header block and body, split at the first empty line.
    static func splitHead(_ message: String) -> (String, String) {
        for separator in ["\r\n\r\n", "\n\n"] {
            if let range = message.range(of: separator) {
                let other = separator == "\n\n" ? message.range(of: "\r\n\r\n") : nil
                if other == nil || other!.lowerBound > range.lowerBound {
                    return (String(message[..<range.lowerBound]), String(message[range.upperBound...]))
                }
            }
        }
        return (message, "")
    }

    /// Unfolded headers. Raw 8-bit values (RFC 6532) are re-read as UTF-8 when valid.
    static func headers(_ block: String) -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        for line in block.components(separatedBy: "\n") {
            let line = line.hasSuffix("\r") ? String(line.dropLast()) : line
            if let first = line.first, first == " " || first == "\t", !result.isEmpty {
                result[result.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                result.append((name, utf8(value)))
            }
        }
        return result
    }

    /// The bodies between `--boundary` lines, before the closing `--boundary--`.
    static func multipart(_ body: String, boundary: String) -> [String] {
        let delimiter = "--" + boundary
        var parts: [String] = []
        var current: [String]?
        // NSString splitting: a Swift String treats CRLF as one Character, so "\n" would not match it.
        for line in body.components(separatedBy: "\n") {
            let trimmed = line.hasSuffix("\r") ? line.dropLast() : Substring(line)
            if trimmed.hasPrefix(delimiter) {
                let rest = trimmed.dropFirst(delimiter.count).trimmingCharacters(in: .whitespaces)
                if rest.isEmpty || rest.hasPrefix("--") {
                    if let current { parts.append(current.joined(separator: "\n")) }
                    if rest.hasPrefix("--") { return parts }
                    current = []
                    continue
                }
            }
            current?.append(line)
        }
        if let current { parts.append(current.joined(separator: "\n")) }
        return parts
    }

    static func decodeTransfer(_ body: String, encoding: String?) -> Data {
        let bytes = Data(body.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        switch encoding {
        case "base64":
            let compact = body.filter { !$0.isWhitespace }
            return Data(base64Encoded: compact, options: .ignoreUnknownCharacters) ?? bytes
        case "quoted-printable":
            return quotedPrintable(body, underscoreIsSpace: false)
        default:
            return bytes
        }
    }

    static func quotedPrintable(_ s: String, underscoreIsSpace: Bool) -> Data {
        var out = Data()
        let units = Array(s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        var i = 0
        while i < units.count {
            let c = units[i]
            if c == 0x3D {  // =
                if i + 1 < units.count, units[i + 1] == 0x0A { i += 2; continue }
                if i + 2 < units.count, units[i + 1] == 0x0D, units[i + 2] == 0x0A { i += 3; continue }
                if i + 2 < units.count, let byte = UInt8(String(bytes: units[(i + 1)...(i + 2)], encoding: .ascii) ?? "", radix: 16) {
                    out.append(byte)
                    i += 3
                    continue
                }
            }
            out.append(underscoreIsSpace && c == 0x5F ? 0x20 : c)
            i += 1
        }
        return out
    }

    // MARK: Header values

    static let encodedWord = try! NSRegularExpression(pattern: #"=\?([^?\s]+)\?([bBqQ])\?([^?\s]*)\?="#)
    static let gapBetweenWords = try! NSRegularExpression(pattern: #"(\?=)\s+(=\?)"#)

    /// RFC 2047 encoded words (`=?utf-8?B?…?=`) decoded; whitespace between two of them dropped.
    public static func decodeWords(_ value: String) -> String {
        let joined = gapBetweenWords.stringByReplacingMatches(
            in: value, range: NSRange(location: 0, length: (value as NSString).length), withTemplate: "$1$2")
        let ns = joined as NSString
        var out = ""
        var last = 0
        for match in encodedWord.matches(in: joined, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let charset = ns.substring(with: match.range(at: 1)).split(separator: "*").first.map(String.init)
            let mode = ns.substring(with: match.range(at: 2)).lowercased()
            let text = ns.substring(with: match.range(at: 3))
            let bytes =
                mode == "b" ? Data(base64Encoded: text, options: .ignoreUnknownCharacters) : quotedPrintable(text, underscoreIsSpace: true)
            out += bytes.map { string($0, charset: charset) } ?? ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    /// The value before the first `;`: `text/html` from `text/html; charset=utf-8`.
    public static func mainValue(_ header: String) -> String {
        String(header.split(separator: ";", maxSplits: 1).first ?? "").trimmingCharacters(in: .whitespaces)
    }

    /// A parameter of a structured header, unquoted. `name*=charset''value` (RFC 2231) is decoded.
    public static func parameter(_ name: String, in header: String) -> String? {
        var plain: String?
        for piece in parameters(header) {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let key = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var value = piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            if key == name.lowercased() + "*" || key == name.lowercased() + "*0*" {
                let fields = value.split(separator: "\u{27}", maxSplits: 2, omittingEmptySubsequences: false)
                let encoded = fields.count == 3 ? String(fields[2]) : value
                let charset = fields.count == 3 ? String(fields[0]) : nil
                let bytes = Data((encoded.removingPercentEncoding ?? encoded).unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
                return string(percentDecoded(encoded) ?? bytes, charset: charset)
            }
            if key == name.lowercased() { plain = value }
        }
        return plain
    }

    /// The bytes of a `%XX`-encoded string.
    static func percentDecoded(_ s: String) -> Data? {
        var out = Data()
        var chars = s.utf8.makeIterator()
        while let c = chars.next() {
            if c == 0x25 {
                guard let a = chars.next(), let b = chars.next(),
                    let byte = UInt8(String(bytes: [a, b], encoding: .ascii) ?? "", radix: 16)
                else { return nil }
                out.append(byte)
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// The `;`-separated pieces after the main value, respecting quotes.
    static func parameters(_ header: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var quoted = false
        for c in header {
            if c == "\"" { quoted.toggle() }
            if c == ";", !quoted {
                pieces.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        pieces.append(current)
        return Array(pieces.dropFirst())
    }

    /// Bytes in an IANA charset; UTF-8, then Windows Latin 1, when unknown or invalid.
    public static func string(_ data: Data, charset: String?) -> String {
        if let charset {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset.trimmingCharacters(in: .whitespaces) as CFString)
            if cf != kCFStringEncodingInvalidId,
                let s = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)))
            {
                return s
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// A Latin-1-read string re-read as UTF-8 when its bytes are valid UTF-8.
    static func utf8(_ latin1: String) -> String {
        guard latin1.unicodeScalars.contains(where: { $0.value > 0x7F }) else { return latin1 }
        let bytes = Data(latin1.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        return String(data: bytes, encoding: .utf8) ?? latin1
    }

    // MARK: mbox

    /// The messages of an mbox file: split at lines starting `From `, with one `>` removed
    /// from `>From `-quoted lines (mboxrd). The `From ` separator line itself is dropped.
    public static func split(mbox data: Data) -> [Data] {
        let text = String(data: data, encoding: .isoLatin1) ?? ""
        var messages: [[String]] = []
        var previousBlank = true
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("From "), previousBlank || messages.isEmpty {
                messages.append([])
                previousBlank = false
                continue
            }
            var line = line
            if line.drop(while: { $0 == ">" }).hasPrefix("From "), line.hasPrefix(">") { line = String(line.dropFirst()) }
            if messages.isEmpty { messages.append([]) }
            messages[messages.count - 1].append(line)
            previousBlank = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r")).isEmpty
        }
        return messages.map { lines in
            let joined = lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
            return Data(joined.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        }.filter { $0.count > 1 }
    }
}

private nonisolated extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
