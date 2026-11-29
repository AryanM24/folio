import AppKit
import FolioKit
import SwiftUI

/// Generate › make an image, clip or sound from a prompt with a cloud provider. Says plainly what
/// is sent where, and does nothing until Generative AI is on in Settings.
struct GenerateSheet: View {
    let editor: TimelineEditor
    @Environment(\.dismiss) private var dismiss

    private static let tasks: [GenerationTask] = [
        .textToImage, .imageToImage, .textToVideo, .imageToVideo, .videoToVideo, .lipSync, .textToSpeech, .music, .soundEffect,
    ]
    @State private var task = GenerationTask.textToImage
    @State private var modelID = ""
    @State private var prompt = ""
    @State private var voice = ""
    @State private var duration = ""
    @State private var aspect = ""
    @State private var files: [String: URL] = [:]

    private var models: [GenerationModel] { GenerationCatalogue.models(task: task) }
    private var model: GenerationModel? { models.first { $0.id == modelID } ?? models.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Generate").font(.system(size: 17, weight: .semibold)).foregroundStyle(Hero.foreground)
            Picker("Make", selection: $task) {
                ForEach(Self.tasks, id: \.self) { Text($0.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).tag($0) }
            }
            .onChange(of: task) {
                modelID = ""; files = [:]
            }
            Picker("Model", selection: Binding(get: { model?.id ?? "" }, set: { modelID = $0 })) {
                ForEach(models, id: \.id) { Text("\($0.title) · \($0.provider.title)").tag($0.id) }
            }
            if let model {
                TextField(model.fields["text"] != nil ? "Text to speak" : "Prompt", text: $prompt, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.roundedBorder)
                if model.fields["voice"] != nil { TextField("Voice id", text: $voice).textFieldStyle(.roundedBorder) }
                ForEach(
                    ["first_frame", "image", "last_frame", "video", "audio"].filter { input in
                        model.fields[input] != nil && !(input == "image" && model.fields["first_frame"] != nil)
                    }, id: \.self
                ) { input in
                    HStack {
                        Text(input.replacingOccurrences(of: "_", with: " ").capitalized).frame(width: 90, alignment: .leading)
                        Text(files[input]?.lastPathComponent ?? "None").foregroundStyle(Hero.muted).lineLimit(1)
                        Spacer()
                        Button("Choose…") { choose(input) }.buttonStyle(.hero(.secondary, size: .sm))
                    }
                }
                HStack {
                    if let durations = model.durations {
                        Picker("Length", selection: $duration) {
                            Text("Default").tag("")
                            ForEach(durations, id: \.self) { Text("\($0) s").tag(String($0)) }
                        }
                    } else if model.fields["duration"] != nil {
                        TextField("Seconds", text: $duration).textFieldStyle(.roundedBorder).frame(width: 90)
                    }
                    if let aspects = model.aspects {
                        Picker("Shape", selection: $aspect) {
                            Text("Default").tag("")
                            ForEach(aspects, id: \.self) { Text($0).tag($0) }
                        }
                    }
                }
                if let note = model.notes { Text(note).font(.system(size: 12)).foregroundStyle(Hero.muted) }
                Text(
                    "Sends your prompt\(files.isEmpty ? "" : " and the files above") off this Mac to \(model.provider.title), using your own key. The result is added to the media bin."
                )
                .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let blocker = editor.generativeBlocker {
                Text(blocker).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.warning).fixedSize(
                    horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.hero(.tertiary))
                Button("Generate") { start() }
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        editor.generativeBlocker != nil
                            || prompt.isEmpty && model?.required.contains("prompt") != false && model?.required.contains("text") != false)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Hero.surface)
    }

    private func choose(_ input: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = input == "video" ? [.movie] : input == "audio" ? [.audio] : [.image]
        if panel.runModal() == .OK, let url = panel.url { files[input] = url }
    }

    private func start() {
        guard let model else { return }
        var request = GenerationRequest(model: model)
        if model.fields["text"] != nil { request.text = prompt } else if !prompt.isEmpty { request.prompt = prompt }
        request.voice = voice.isEmpty ? nil : voice
        request.duration = Double(duration)
        request.aspectRatio = aspect.isEmpty ? nil : aspect
        for (input, url) in files { request.files[input] = [url] }
        editor.generate(request, label: String(prompt.prefix(40)))
        dismiss()
    }
}

/// The prompt for an AI transition or AI edit.
struct AIPromptSheet: View {
    enum Kind { case transition, edit }
    let editor: TimelineEditor
    let kind: Kind
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var overlay = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .transition ? "AI Transition" : "AI Edit").font(.system(size: 17, weight: .semibold)).foregroundStyle(
                Hero.foreground)
            Text(
                kind == .transition
                    ? "Select two clips on one track. Makes a clip from the last frame of the first to the first frame of the second, over the gap or between them."
                    : "Select one clip. Its trimmed range (up to 30 s) is changed by your prompt and put over the original."
            )
            .font(.system(size: 13)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            TextField("Describe it", text: $prompt, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            if kind == .edit { Toggle("Put the result on a new track above instead of replacing", isOn: $overlay) }
            Text(
                kind == .transition
                    ? "Sends two stills from your footage and the prompt off this Mac to the provider you set up in Settings › Generative AI."
                    : "Sends the clip's range (at 720p) and the prompt off this Mac to the provider you set up in Settings › Generative AI."
            )
            .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            if let blocker = editor.generativeBlocker {
                Text(blocker).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.warning)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.hero(.tertiary))
                Button("Make It") {
                    if kind == .transition { editor.aiTransition(prompt: prompt) } else { editor.aiEdit(prompt: prompt, overlay: overlay) }
                    dismiss()
                }
                .buttonStyle(.hero(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(editor.generativeBlocker != nil || (kind == .edit && prompt.isEmpty))
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(Hero.surface)
    }
}
