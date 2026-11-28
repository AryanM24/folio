import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioDocs
import Testing

@testable import FolioConvert

/// A multipart/mixed message: alternative text and HTML (quoted-printable), an inline image
/// referenced by cid, a base64 PDF attachment with an RFC 2231 name, and an RFC 2047 subject.
func sampleEML(remote: String = "http://example.invalid/p.png") -> Data {
    let subject = "=?UTF-8?B?" + Data("Café report ".utf8).base64EncodedString() + "?= =?ISO-8859-1?Q?d=E9j=E0_vu?="
    let lines = [
        "From: =?UTF-8?Q?Ren=C3=A9e?= <renee@example.com>", "To: team@example.com", "Subject: " + subject,
        "Date: Mon, 1 Jan 2024 09:00:00 +0000", "MIME-Version: 1.0", #"Content-Type: multipart/mixed; boundary="outer""#, "",
        "This is a multi-part message.", "--outer", "Content-Type: multipart/alternative; boundary=inner", "",
        "--inner", "Content-Type: text/plain; charset=utf-8", "Content-Transfer-Encoding: quoted-printable", "",
        "Hello caf=C3=A9, this line is soft=", " broken.", "--inner",
        "Content-Type: text/html; charset=utf-8", "Content-Transfer-Encoding: quoted-printable", "",
        "<html><body><p>Hello <b>caf=C3=A9</b></p><script>alert(1)</script>",
        #"<img src=3D"cid:dot@x"><img src=3D""# + remote + #"" onerror=3D"steal()"><a href=3D"javascript:x()">link</a></body></html>"#,
        "--inner--", "--outer", "Content-Type: image/png", "Content-ID: <dot@x>", "Content-Disposition: inline",
        "Content-Transfer-Encoding: base64", "", pixelPNG.base64EncodedString(), "--outer",
        "Content-Type: application/pdf; name=report.pdf", "Content-Disposition: attachment; filename*=UTF-8''r%C3%A9sum%C3%A9.pdf",
        "Content-Transfer-Encoding: base64", "", Data("%PDF-not-really".utf8).base64EncodedString(), "--outer--", "",
    ]
    return Data(lines.joined(separator: "\r\n").utf8)
}

let sampleMbox = """
    From alice@example.com Mon Jan  1 00:00:00 2024
    Subject: One

    First body.

    From bob@example.com Tue Jan  2 00:00:00 2024
    Subject: Two

    >From the start, this line was quoted.

    From carol@example.com Wed Jan  3 00:00:00 2024
    Subject: Three

    Third body.
    """

@Suite("Mail", .timeLimit(.minutes(1)))
struct MailTests {
    @Test("MIME: encoded words, quoted-printable, base64, cid parts and RFC 2231 names")
    func parsesMessage() throws {
        let message = MailMessage(sampleEML())
        #expect(message.subject == "Café report déjà vu")
        #expect(message.from == "Renée <renee@example.com>")
        #expect(message.plain?.trimmingCharacters(in: .whitespacesAndNewlines) == "Hello café, this line is soft broken.")
        #expect(message.html?.contains("<b>café</b>") == true)
        #expect(message.inline.count == 1 && message.inline[0].data == pixelPNG)
        #expect(message.attachments.count == 1)
        #expect(message.attachments.first?.name == "résumé.pdf")
        #expect(message.attachments.first?.data == Data("%PDF-not-really".utf8))
    }

    @Test("eml → HTML and Markdown: headers, sanitized body, inline image")
    func emlToDocuments() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "note.eml")
        try sampleEML().write(to: input)
        let html = await convert(input, to: .html, into: folder)
        #expect(html.status == .ok, "\(String(describing: html.error))")
        #expect(html.verification?.passed == true)
        let page = try String(contentsOf: URL(fileURLWithPath: try #require(html.output)), encoding: .utf8)
        #expect(page.contains("Café report déjà vu"))
        #expect(!page.contains("alert(1)") && !page.contains("example.invalid") && !page.contains("javascript"))

        let md = await convert(input, to: .md, into: folder)
        #expect(md.status == .ok, "\(String(describing: md.error))")
        let text = try String(contentsOf: URL(fileURLWithPath: try #require(md.output)), encoding: .utf8)
        #expect(text.contains("Hello") && text.contains("renee@example.com") && text.contains("résumé.pdf"))

        let sanitized = MailConverter.sanitized(MailMessage(sampleEML()).html!, inline: MailMessage(sampleEML()).inline)
        #expect(sanitized.contains("data:image/png;base64,") && !sanitized.contains("<script") && !sanitized.contains("onerror"))
    }

    @Test("eml → zip holds the attachments byte for byte")
    func attachmentsToZip() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "with files.eml")
        try sampleEML().write(to: input)
        let zip = await convert(input, to: .zip, into: folder)
        #expect(zip.status == .ok, "\(String(describing: zip.error))")
        let data = try Data(contentsOf: URL(fileURLWithPath: try #require(zip.output)))
        #expect(ZipArchive.paths(in: data) == ["résumé.pdf"])
        #expect(ZipArchive.read("résumé.pdf", from: data) == Data("%PDF-not-really".utf8))
        #expect(MailConverter.safeName("../../evil/.ssh", fallback: "x") == "_.._evil_.ssh")
    }

    @Test("mbox: three messages, >From unquoted, a folder of eml and one Markdown file")
    func mbox() async throws {
        let messages = MIME.split(mbox: Data(sampleMbox.utf8))
        #expect(messages.count == 3)
        #expect(MailMessage(messages[1]).plain?.contains("From the start, this line was quoted.") == true)
        #expect(MailMessage(messages[1]).plain?.contains(">From") == false)

        let folder = try scratchFolder()
        let input = folder.appending(path: "inbox.mbox")
        try Data(sampleMbox.utf8).write(to: input)
        let split = await convert(input, to: .eml, into: folder)
        #expect(split.status == .ok, "\(String(describing: split.error))")
        let out = URL(fileURLWithPath: try #require(split.output))
        let files = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        #expect(files == ["001 One.eml", "002 Two.eml", "003 Three.eml"])

        let md = await convert(input, to: .md, into: folder)
        #expect(md.status == .ok, "\(String(describing: md.error))")
        let text = try String(contentsOf: URL(fileURLWithPath: try #require(md.output)), encoding: .utf8)
        #expect(text.contains("One") && text.contains("Third body.") && text.contains("From the start"))
        let info = await Engine.inspect(input)
        #expect(info.meta["messages"] == .int(3))
    }
}
