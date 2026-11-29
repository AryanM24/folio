public import Foundation

/// Network safety for untrusted HTML (EPUB chapters, mail bodies, HTML converted to anything):
/// blanks every resource URL WebKit's importer would fetch and puts a CSP in front, so importing
/// or rendering it never touches the network. The editor's read-only formats and the conversion
/// engine share this one implementation.
public nonisolated enum HTMLLockdown {
    /// Tags whose attributes make the HTML importer (WebKit) fetch something.
    static let loadingTag = try! NSRegularExpression(
        pattern: #"<\s*(img|image|link|script|iframe|frame|embed|object|video|audio|source|track|input|base|body|table|td|th)\b[^>]*>"#,
        options: [.caseInsensitive])
    static let remoteAttribute = try! NSRegularExpression(
        pattern: #"\b(src|href|srcset|data|poster|background|lowsrc|dynsrc)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, options: [.caseInsensitive])
    static let cssURL = try! NSRegularExpression(
        pattern: #"url\(\s*(['"]?)(.*?)\1\s*\)"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    static let cssString = try! NSRegularExpression(pattern: #""[^"]*"|'[^']*'"#)
    static let cssImport = try! NSRegularExpression(pattern: #"@import\b[^;]*;?"#, options: [.caseInsensitive])
    static let cssBlock = try! NSRegularExpression(
        pattern: #"(<style\b[^>]*>)(.*?)(</style\s*>)|(\bstyle\s*=\s*)("[^"]*"|'[^']*'|[^\s>]+)"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    static let entity = try! NSRegularExpression(
        pattern: #"&(#x[0-9a-f]+|#[0-9]+|colon|tab|newline|sol|period|quot|apos|amp|lpar|rpar|bsol|lt|gt);?"#, options: [.caseInsensitive])
    static let cssEscape = try! NSRegularExpression(pattern: #"\\([0-9a-fA-F]{1,6})\s?|\\(.)"#)
    static let bareURL = try! NSRegularExpression(pattern: #"(?:\b[a-z][a-z0-9+.\-]*:\s*)?//[^\s;)}"'<>]*"#, options: [.caseInsensitive])

    static func decodeEntities(_ s: String) -> String {
        replacing(entity, in: s) { match, ns in
            let token = ns.substring(with: match.range(at: 1)).lowercased()
            switch token {
            case "colon": return ":"
            case "tab", "newline": return ""
            case "sol": return "/"
            case "period": return "."
            case "quot": return "\""
            case "apos": return "'"
            case "amp": return "&"
            case "lpar": return "("
            case "rpar": return ")"
            case "bsol": return "\\"
            case "lt": return "<"
            case "gt": return ">"
            default:
                let hex = token.hasPrefix("#x")
                let digits = token.dropFirst(hex ? 2 : 1)
                return UInt32(digits, radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
            }
        }
    }
    static func isSafe(_ raw: String) -> Bool {
        // Browsers ignore tabs, newlines and other controls inside URLs, so ignore them too.
        let v = String(decodeEntities(raw).unicodeScalars.filter { $0.value > 0x20 && $0 != "\u{7F}" && $0 != "\"" && $0 != "'" })
            .lowercased()
        if v.isEmpty || v.hasPrefix("#") || v.hasPrefix("data:") { return true }
        if v.hasPrefix("//") || v.hasPrefix("\\\\") { return false }
        // Anything with a scheme before the first path, query or fragment character is out.
        let head = v.prefix { !"/?#".contains($0) }
        return !head.contains(":")
    }
    static func isSafeSrcset(_ raw: String) -> Bool {
        decodeEntities(raw).split(separator: ",").allSatisfy {
            isSafe(String($0.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").first ?? ""))
        }
    }
    /// CSS with every `@import` gone, every unsafe URL blanked, and no `<` left (as `\3c `), so
    /// the result can't close its `<style>` block or open a tag, whatever escapes it used.
    public static func safeCSS(_ css: String) -> String {
        let unescaped = replacing(cssEscape, in: decodeEntities(css)) { match, ns in
            if match.range(at: 1).location != NSNotFound {
                return UInt32(ns.substring(with: match.range(at: 1)), radix: 16).flatMap(Unicode.Scalar.init).map {
                    String(Character($0))
                } ?? ""
            }
            return ns.substring(with: match.range(at: 2))
        }
        let noImports = replacing(cssImport, in: unescaped) { _, _ in "" }
        let noURLs = replacing(cssURL, in: noImports) { match, ns in
            isSafe(ns.substring(with: match.range(at: 2))) ? ns.substring(with: match.range) : "none"
        }
        // image-set(), cross-fade() and friends take bare strings as URLs: blank any unsafe one.
        let safeStrings = replacing(cssString, in: noURLs) { match, ns in
            let quoted = ns.substring(with: match.range)
            return isSafe(String(quoted.dropFirst().dropLast())) ? quoted : "\"\""
        }
        // Any absolute URL left outside url() and strings (smuggled markup) is blanked too.
        let noBareURLs = replacing(bareURL, in: safeStrings) { _, _ in "" }
        // Decoding made "\\3c /style\\3e" and "&lt;/style&gt;" real: none may reach the HTML.
        return noBareURLs.replacingOccurrences(of: "<", with: "\\3c ")
    }

    /// The HTML with every resource URL that could reach the network blanked, so importing or
    /// rendering it never fetches anything. Links (`<a href>`) are kept: they aren't loaded.
    ///
    /// An allowlist, not a blocklist: after decoding entities and CSS escapes, a resource URL
    /// survives only if it's relative, a fragment or `data:`. Every `@import` goes.
    public static func withoutRemoteResources(_ html: String) -> String {
        // CSS first: its output has no "<", so the tag pass after it sees every tag there is.
        let cssDone = replacing(cssBlock, in: html) { match, ns in
            if match.range(at: 2).location != NSNotFound {
                return ns.substring(with: match.range(at: 1)) + safeCSS(ns.substring(with: match.range(at: 2)))
                    + ns.substring(with: match.range(at: 3))
            }
            let value = ns.substring(with: match.range(at: 5))
            let isQuoted = value.hasPrefix("\"") || value.hasPrefix("'")
            let inner = safeCSS(isQuoted ? String(value.dropFirst().dropLast()) : value)
            // Re-quote with double quotes; any quote inside would end the attribute early, and a
            // ">" would end the tag for the tag pass below while browsers read on.
            let quotedSafe = inner.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: ">", with: "\\3e ")
            return ns.substring(with: match.range(at: 4)) + "\"" + quotedSafe + "\""
        }
        return replacing(loadingTag, in: cssDone) { match, ns in
            let tag = ns.substring(with: match.range)
            return replacing(remoteAttribute, in: tag) { attribute, tagNS in
                let name = tagNS.substring(with: attribute.range(at: 1))
                let value = tagNS.substring(with: attribute.range(at: 2))
                let safe = name.lowercased() == "srcset" ? isSafeSrcset(value) : isSafe(value)
                return safe ? tagNS.substring(with: attribute.range) : "\(name)=\"\""
            }
        }
    }

    /// Sanitized HTML with a Content-Security-Policy in front that forbids every load except
    /// inline styles and `data:` images: a second wall in case something slips past the regexes.
    public static func lockedDown(_ html: String) -> String {
        #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:">"#
            + withoutRemoteResources(html)
    }

    public static func replacing(
        _ regex: NSRegularExpression, in string: String, with transform: (NSTextCheckingResult, NSString) -> String
    ) -> String {
        let ns = string as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: string, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += transform(match, ns)
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }
}
