import AppKit
import FolioKit
public import SwiftUI
@preconcurrency import Translation
import UniformTypeIdentifiers

/// "Translate" from the PDF and document editors: pick a language, and Folio saves a translated
/// copy as DOCX. Uses SwiftUI's `.translationTask`, so it works on macOS 15 and the system offers
/// to download a missing language.
public struct TranslatePanel: View {
    private let source: () -> NSAttributedString
    private let suggestedName: String
    @AppStorage("intelligence.translateTo") private var target = "en"
    @State private var configuration: TranslationSession.Configuration?
    @State private var working = false
    @State private var message: String?

    /// `source` is the document (a PDF's text as plain paragraphs), read when the person starts.
    public init(suggestedName: String, source: @escaping () -> NSAttributedString) {
        self.source = source
        self.suggestedName = suggestedName
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Translate").font(.system(size: 13, weight: .semibold))
                HeroChip("On device")
            }
            InspectorSection("Translate to") {
                Picker("Translate to", selection: $target) {
                    ForEach(Translator.languages, id: \.id) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            HStack(spacing: 8) {
                Button("Translate and Save…", systemImage: "translate") { start() }
                    .buttonStyle(.hero(.primary, size: .sm))
                    .disabled(working)
                if working { ProgressView().controlSize(.small) }
            }
            if let message {
                Text(message).font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            }
            Text("Saves a copy as a Word document. Formatting within a paragraph, such as one bold word, isn't kept.")
                .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            Text(Intelligence.privacyNote)
                .font(.system(size: 11)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 320)
        .translationTask(configuration) { session in await run(session) }
    }

    private func start() {
        message = nil
        let document = source()
        do {
            let language = try Translator.detectLanguage(String(document.string.prefix(4000)), target: target)
            let config = TranslationSession.Configuration(source: language, target: Locale.Language(identifier: target))
            if configuration == config { configuration?.invalidate() } else { configuration = config }
            working = true
        } catch {
            message = error.localizedDescription
        }
    }

    private func run(_ session: TranslationSession) async {
        defer { working = false }
        do {
            let translated = try await Translator.translate(source(), with: session)
            let data = try translated.data(
                from: NSRange(location: 0, length: translated.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            let name = "\(suggestedName) (\(Translator.name(of: target)))"
            if await Exporter.save(suggestedName: name, type: UTType(filenameExtension: "docx") ?? .data, produce: { data }) != nil {
                message = "Saved."
            }
        } catch is CancellationError {
        } catch {
            message = error.localizedDescription
        }
    }
}
