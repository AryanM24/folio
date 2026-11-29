import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing
import Translation

@testable import FolioIntelligence

@Suite("Translation")
struct TranslatorTests {
    static let srt = """
        1
        00:00:01,000 --> 00:00:02,500
        Hello there.
        How are you?

        2
        00:00:03,000 --> 00:00:04,000
        Fine, thanks.
        """

    @Test func subtitlesTranslateCueTextOnly() async throws {
        let file = TranslatableFile(subtitles: Self.srt.components(separatedBy: "\n"), ext: "srt")
        #expect(file.strings == ["Hello there. How are you?", "Fine, thanks."])
        let data = try await file.translated { $0.map { $0.uppercased() } }
        #expect(
            String(decoding: data, as: UTF8.self) == """
                1
                00:00:01,000 --> 00:00:02,500
                HELLO THERE. HOW ARE YOU?

                2
                00:00:03,000 --> 00:00:04,000
                FINE, THANKS.
                """)
    }

    @Test func vttHeadersNotesAndCueIdentifiersStay() {
        let vtt = "WEBVTT\n\nNOTE written by hand\nsecond note line\n\nintro\n00:00.000 --> 00:01.000\nWelcome\n"
        let file = TranslatableFile(subtitles: vtt.components(separatedBy: "\n"), ext: "vtt")
        #expect(file.strings == ["Welcome"])
    }

    @Test func markdownKeepsItsMarkers() {
        #expect(TranslatableFile.splitMarkdownPrefix("## Heading") == ("## ", "Heading"))
        #expect(TranslatableFile.splitMarkdownPrefix("  - [x] Done") == ("  - [x] ", "Done"))
        #expect(TranslatableFile.splitMarkdownPrefix("12. Step") == ("12. ", "Step"))
        #expect(TranslatableFile.splitMarkdownPrefix("> Quote") == ("> ", "Quote"))
        #expect(TranslatableFile.splitMarkdownPrefix("Plain #hashtag") == ("", "Plain #hashtag"))
    }

    @Test func documentsKeepEachParagraphsStyle() {
        let heading = NSAttributedString(string: "Title\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 20)])
        let body = NSAttributedString(string: "Body text", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let document = NSMutableAttributedString(attributedString: heading)
        document.append(body)
        let texts = Translator.paragraphTexts(document)
        #expect(texts == ["Title", "Body text"])
        let out = Translator.rebuild(document, translated: ["Titre", "Corps du texte"])
        #expect(out.string == "Titre\nCorps du texte")
        #expect((out.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 20)
        #expect((out.attribute(.font, at: out.length - 1, effectiveRange: nil) as? NSFont)?.pointSize == 12)
    }

    @Test func documentsKeepInlineStyling() {
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
        let document = NSMutableAttributedString(string: "The ", attributes: plain)
        document.append(NSAttributedString(string: "black", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
        document.append(NSAttributedString(string: " cat sleeps all day", attributes: plain))
        let texts = Translator.paragraphTexts(document)
        #expect(texts == ["The black cat sleeps all day", "black"])
        let out = Translator.rebuild(document, translated: ["Le chat noir dort toute la journée", "noir"])
        #expect(out.string == "Le chat noir dort toute la journée")
        let bold = (out.string as NSString).range(of: "noir")
        var run = NSRange()
        let font = out.attribute(.font, at: bold.location, effectiveRange: &run) as? NSFont
        #expect(font?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(run == bold)
        #expect((out.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == false)
    }

    @Test func detectsTheSourceLanguage() throws {
        let english = "The quick brown fox jumps over the lazy dog while the farmer watches from the porch."
        #expect(try Translator.detectLanguage(english, target: "fr").languageCode?.identifier == "en")
        #expect(throws: IntelligenceError.self) { try Translator.detectLanguage(english, target: "en") }
        #expect(throws: IntelligenceError.self) { try Translator.detectLanguage("", target: "fr") }
    }

    @Test func outputNamesNameTheLanguage() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-tr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "Talk.srt")
        #expect(Translator.outputURL(for: input, language: "fr", ext: "srt").lastPathComponent == "Talk (French).srt")
        try Data().write(to: folder.appending(path: "Talk (French).srt"))
        #expect(Translator.outputURL(for: input, language: "fr", ext: "srt").lastPathComponent == "Talk (French) 2.srt")
    }

    /// Agents can't be shown the download prompt: a missing language is `LANGUAGE_NOT_INSTALLED`
    /// with a hint, and an installed one translates. Whichever this Mac has is what's checked.
    @Test(.enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26, "needs macOS 26"), .timeLimit(.minutes(2)))
    func agentsGetLanguageNotInstalledOrATranslation() async throws {
        guard #available(macOS 26, *) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-tr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "talk.srt")
        try Data(Self.srt.utf8).write(to: input)
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: "en"), to: Locale.Language(identifier: "fr"))
        if status == .installed {
            let output = try await Translator.translateFile(input, to: "fr")
            let text = try String(contentsOf: output, encoding: .utf8)
            #expect(text.contains("00:00:01,000 --> 00:00:02,500"))
            #expect(!text.contains("Hello there."))
        } else {
            let error = await #expect(throws: IntelligenceError.self) { try await Translator.translateFile(input, to: "fr") }
            #expect(error?.code == (status == .supported ? .languageNotInstalled : .unsupportedInput))
            #expect(error?.hint?.contains("Translation Languages") ?? (status != .supported))
        }
    }
}
