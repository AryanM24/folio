import FolioKit
import FolioMedia
import SwiftUI

/// Settings › Generative AI: the opt-in for cloud generation and the person's own API keys.
/// Off by default. Keys live in the Keychain; the `folio` command and MCP server read the same
/// switch and keys, so one setting covers the app and agents.
struct GenerativeAISettings: View {
    @AppStorage(GenerativeSettings.enabledKey) private var enabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SettingsSection(
                title: "Cloud generation",
                footer:
                    "Off, Folio never contacts these services: every generate command, in the app or from an agent, stops with a message and sends nothing. On-device upscaling, frame interpolation and auto-reframe never need this switch."
            ) {
                SettingsToggle(
                    title: "Use generative AI services",
                    detail: "Sends prompts and media off this Mac to the service you pick: fal.ai, Replicate or ElevenLabs.", isOn: $enabled
                )
                SettingsRow(title: "What leaves your Mac", detail: GenerativeSettings.disclosure) { EmptyView() }
            }
            SettingsSection(
                title: "Your API keys",
                footer:
                    "Keys are stored in your Keychain, never in a file or a log, and only sent to the service they belong to. Folio makes the requests; the service bills your own account."
            ) {
                ForEach(GenerationProviderID.allCases, id: \.self) { KeyRow(provider: $0) }
            }
        }
    }
}

private struct KeyRow: View {
    let provider: GenerationProviderID
    @State private var entry = ""
    @State private var saved = false
    @State private var problem: String?

    var body: some View {
        SettingsRow(title: provider.title, detail: problem ?? (saved ? "A key is saved in your Keychain." : "No key yet.")) {
            HStack(spacing: 8) {
                SecureField("API key", text: $entry)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                    .accessibilityLabel("\(provider.title) API key")
                Button("Save", action: save)
                    .buttonStyle(.hero(.secondary, size: .sm))
                    .disabled(entry.isEmpty)
                if saved {
                    Button("Remove") {
                        APIKeyStore.standard.remove(for: provider)
                        saved = false
                        problem = nil
                    }
                    .buttonStyle(.hero(.ghost, size: .sm))
                }
            }
        }
        .onAppear { saved = APIKeyStore.standard.key(for: provider) != nil }
    }

    private func save() {
        do {
            try APIKeyStore.standard.set(entry, for: provider)
            entry = ""
            saved = true
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
