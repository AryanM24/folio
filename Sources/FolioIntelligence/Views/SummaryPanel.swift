import AppKit
import FolioKit
public import SwiftUI

/// The "Summary" inspector the PDF and document editors show from their toolbar: a summary with
/// key points, dates, people and amounts, and a question field. Reads the text when asked, not before.
public struct SummaryPanel: View {
    private let text: () -> String
    @State private var phase = Phase.idle
    @State private var question = ""
    @State private var answer: String?
    @State private var asking = false
    @State private var askError: String?

    enum Phase {
        case idle, working
        case done(DocumentSummary)
        case failed(String)
    }

    /// `text` is the document's text, read when the person asks for a summary.
    public init(text: @escaping () -> String) { self.text = text }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Summary").font(.system(size: 13, weight: .semibold))
                HeroChip("On device")
                Spacer()
                if case .done(let summary) = phase {
                    Button("Copy Summary", systemImage: "doc.on.doc") { copy(summary) }
                        .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                        .help("Copy summary")
                }
            }
            if let reason = Intelligence.languageModelUnavailableReason {
                Text(reason).font(.system(size: 13)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        content
                        if case .done = phase { askSection }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(Intelligence.privacyNote)
                .font(.system(size: 11)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 340)
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .idle:
            Text("Get a short summary of this document, with its key points, dates, people and amounts.")
                .font(.system(size: 13)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            Button("Summarize", systemImage: "text.alignleft") { Task { await summarize() } }
                .buttonStyle(.hero(.primary, size: .sm))
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading the document…").font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
        case .failed(let message):
            Text(message).font(.system(size: 13)).foregroundStyle(Hero.dangerSoftForeground).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { Task { await summarize() } }.buttonStyle(.hero(.tertiary, size: .sm))
        case .done(let summary):
            VStack(alignment: .leading, spacing: 8) {
                if !summary.title.isEmpty { Text(summary.title).font(.system(size: 13, weight: .medium)) }
                Text(summary.summary).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if summary.isPartial {
                    Text("Covers the first \(summary.chunksRead) of \(summary.chunksTotal) parts of this long document.")
                        .font(.system(size: 12)).foregroundStyle(Hero.muted)
                }
            }
            list("Key points", summary.keyPoints)
            list("Dates", summary.dates)
            list("People and organizations", summary.parties)
            list("Amounts", summary.amounts)
        }
    }

    @ViewBuilder private func list(_ title: LocalizedStringKey, _ items: [String]) -> some View {
        if !items.isEmpty {
            InspectorSection(title) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(Hero.muted)
                            Text(item).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 13))
                    }
                }
            }
        }
    }

    private var askSection: some View {
        InspectorSection("Ask about this document") {
            HStack(spacing: 8) {
                TextField("When is it due?", text: $question)
                    .textFieldStyle(.hero)
                    .onSubmit { Task { await ask() } }
                if asking { ProgressView().controlSize(.small) }
            }
            if let answer {
                Text(answer).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let askError { Text(askError).font(.system(size: 12)).foregroundStyle(Hero.dangerSoftForeground) }
        }
    }

    private func summarize() async {
        phase = .working
        do {
            phase = .done(try await Summarizer.summarize(text()))
        } catch is CancellationError {
            phase = .idle
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func ask() async {
        guard !asking, !question.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        asking = true
        askError = nil
        defer { asking = false }
        do {
            answer = try await Summarizer.ask(question, about: text())
        } catch {
            askError = error.localizedDescription
        }
    }

    private func copy(_ summary: DocumentSummary) {
        let points = summary.keyPoints.map { "- " + $0 }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            [summary.title, summary.summary, points].filter { !$0.isEmpty }.joined(separator: "\n\n"), forType: .string)
    }
}
