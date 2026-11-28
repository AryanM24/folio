import Dispatch
public import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// On-device AI features: summaries, questions and file names (Foundation Models), translation
/// (Translation), tables from scans (Vision) and video upscaling (VideoToolbox).
///
/// Everything runs on this Mac. Apple may download a model the first time a feature is used
/// (the language model, a translation language, the document reader); Folio itself sends nothing.
/// Each macOS 26 API is behind `#available`, and the frameworks are weak-linked (every symbol Folio
/// imports from FoundationModels is macOS 26 only), so Folio still launches on macOS 15.
public nonisolated enum Intelligence {
    /// The sentence every AI surface shows, in the app and the docs.
    public static let privacyNote =
        "Runs on this Mac with Apple's on-device models. Apple may download a model the first time you use it; Folio itself sends nothing."

    /// Why the on-device language model can't run, or `nil` when it can.
    public static var languageModelUnavailableReason: String? {
        guard #available(macOS 26, *) else { return "Needs macOS 26 or later with Apple Intelligence." }
        #if canImport(FoundationModels)
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "This Mac doesn't support Apple Intelligence."
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to use this."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still getting its model ready. Try again in a few minutes."
            default: return "Apple Intelligence isn't available right now."
            }
        #else
            return "This build of Folio has no on-device language model."
        #endif
    }

    public static var isLanguageModelAvailable: Bool { languageModelUnavailableReason == nil }
}

/// A failure with a stable code for agents (`folio_run` maps it to `ConvertError`) and a hint for people.
public nonisolated struct IntelligenceError: LocalizedError, Sendable, Equatable {
    public enum Code: String, Sendable {
        /// The OS, the hardware or Apple Intelligence can't run this.
        case unavailable = "UNAVAILABLE"
        /// A translation language isn't downloaded, and there's no window to ask from.
        case languageNotInstalled = "LANGUAGE_NOT_INSTALLED"
        case unsupportedInput = "UNSUPPORTED_INPUT"
    }

    public let code: Code
    public let message: String
    public let hint: String?

    public init(_ code: Code, _ message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }

    public var errorDescription: String? { message }

    static func needsMacOS26(_ feature: String) -> IntelligenceError {
        IntelligenceError(.unavailable, "\(feature) needs macOS 26 or later.", hint: "Update macOS to use it.")
    }

    static var languageModel: IntelligenceError {
        IntelligenceError(
            .unavailable, Intelligence.languageModelUnavailableReason ?? "Apple Intelligence isn't available.",
            hint: "Needs macOS 26 on a Mac with Apple Intelligence turned on.")
    }
}

/// Runs blocking work (PDFKit parsing, Core Image renders, Vision, AVFoundation reads) on a dispatch
/// queue, so it never holds one of Swift concurrency's few cooperative threads while it waits.
nonisolated func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
    }
}

/// Splits long text into pieces the 4,096-token model window can take with room for instructions
/// and the answer.
nonisolated enum Chunker {
    /// About 1,500 tokens of English at roughly four characters each; other scripts use more tokens
    /// per character, and a chunk that still overflows is halved and retried (`Summarizer`).
    static let size = 6000
    /// 24 chunks is about 50 pages; past that only the first ones are read, and the result says so.
    static let limit = 24

    /// Paragraph-aligned pieces of at most `size` characters; a longer paragraph is cut at a word.
    static func chunks(_ text: String, size: Int = size) -> [String] {
        var chunks: [String] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { chunks.append(trimmed) }
            current = ""
        }
        for paragraph in text.components(separatedBy: "\n") {
            var rest = Substring(paragraph)
            while rest.count > size {
                flush()
                let head = rest.prefix(size)
                let cut = head.lastIndex(of: " ") ?? head.endIndex
                chunks.append(String(rest[..<cut]).trimmingCharacters(in: .whitespaces))
                rest = rest[cut...].drop { $0 == " " }
            }
            if current.count + rest.count + 1 > size { flush() }
            current += (current.isEmpty ? "" : "\n") + rest
        }
        flush()
        return chunks
    }
}
