import AppKit
import Testing

@testable import FolioDocs

/// Books and mail open in the document window to read, through the locked-down importer.
@Suite struct ReadOnlyFormatsTests {
    static let eml = Data(
        [
            "From: a@example.com", "To: b@example.com", "Subject: Lunch plans", "MIME-Version: 1.0",
            "Content-Type: text/html; charset=utf-8", "",
            #"<html><body><p>See you at noon.</p><img src="https://tracker.example.invalid/p.png"><script>x()</script></body></html>"#,
        ].joined(separator: "\r\n").utf8)

    @Test func emlOpensAsTextWithoutRemoteLoads() throws {
        #expect(DocFormat.format(for: .eml) == .eml)
        let page = MailMessage.page([MailMessage(Self.eml)])
        #expect(!HTMLLockdown.lockedDown(page).contains("tracker.example.invalid"))
        #expect(!page.contains("<script"))
        let (text, attributes) = try DocumentCodec.read(Self.eml, as: .eml)
        #expect(text.string.contains("Lunch plans") && text.string.contains("See you at noon."))
        #expect(attributes[.title] as? String == "Lunch plans")
    }

    @Test func plainHTMLIsLockedDownToo() throws {
        let html = #"<p>Hi</p><img src="https://tracker.example.invalid/p.png"><link rel=stylesheet href="http://x.invalid/a.css">"#
        let (text, _) = try DocumentCodec.read(Data(html.utf8), as: .html)
        #expect(text.string.contains("Hi"))
        // The importer only ever sees the locked-down copy; check the same transform it gets.
        let safe = HTMLLockdown.lockedDown(html)
        #expect(!safe.contains("tracker.example.invalid") && !safe.contains("x.invalid") && safe.contains("Content-Security-Policy"))
    }

    @Test func mboxShowsEveryMessage() throws {
        let one = "From a@example.com Mon Jan  1 00:00:00 2026\nSubject: First\n\nHello one.\n"
        let two = "From b@example.com Mon Jan  1 00:00:01 2026\nSubject: Second\n\nHello two.\n"
        let (text, _) = try DocumentCodec.read(Data((one + "\n" + two).utf8), as: .mbox)
        #expect(text.string.contains("Hello one.") && text.string.contains("Hello two."))
    }

    @Test func booksAndMailAreNeverWrittenOver() {
        let writable = RichTextDocument.writableContentTypes
        for format in DocFormat.readOnly {
            #expect(format.isReadOnly)
            #expect(!writable.contains(format.contentType))
        }
        #expect(writable.contains(DocFormat.docx.contentType))
    }
}
