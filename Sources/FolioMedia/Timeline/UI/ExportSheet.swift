import FolioConvert
import FolioKit
import SwiftUI

/// Export: a delivery preset or custom settings, compress to size, captions and chapters.
/// Export queues the job (see `ExportQueueView` for progress and Cancel); the menu beside it
/// writes Final Cut Pro or Premiere XML, or a self-contained project package.
struct ExportSheet: View {
    let editor: TimelineEditor
    @State private var options = ExportOptions()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Export").font(.system(size: 17, weight: .semibold)).foregroundStyle(Hero.foreground)
            form
        }
        .padding(24)
        .frame(width: 520)
        .background(Hero.surface)
    }

    // MARK: Settings

    @ViewBuilder private var form: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text("For").font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.muted).padding(.bottom, 4)
                ForEach(DeliveryPreset.allCases) { preset in
                    targetRow(preset.title, .preset(preset))
                }
                targetRow("Custom…", .custom)
            }
            .frame(width: 220, alignment: .leading)
            VStack(alignment: .leading, spacing: 16) {
                if options.target == .custom { custom }
                if options.canCompress {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Compress to a size", isOn: $options.compressToSize).toggleStyle(.hero)
                        if options.compressToSize {
                            HStack {
                                TextField("Size", value: $options.megabytes, format: .number).textFieldStyle(.hero).frame(width: 80)
                                Text("MB").foregroundStyle(Hero.muted)
                            }
                            Text("Folio picks the bitrate so the file fits, and says so if it can’t.")
                                .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if editor.project.captions.isEmpty == false {
                    Picker("Captions", selection: $options.captions) {
                        ForEach(ExportOptions.Captions.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if editor.project.chapters.isEmpty == false {
                    Toggle("Chapters from chapter markers", isOn: $options.chapters).toggleStyle(.hero)
                }
                if let aspect = options.preset?.aspect, editor.project.settings.canvas.aspect != aspect {
                    Toggle("Export at \(aspect.rawValue)", isOn: $options.matchPresetShape).toggleStyle(.hero)
                    Text("The project keeps its own shape. Clips are fitted to the new frame.")
                        .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        HStack {
            Text(summary).font(.system(size: 12)).monospacedDigit().foregroundStyle(Hero.muted)
            Spacer()
            Menu("Other Formats") {
                Button("Final Cut Pro XML (FCPXML 1.10)…") { editor.exportInterchange(.fcpxml(version: "1.10")) }
                Menu("FCPXML Version") {
                    ForEach(InterchangeFormat.fcpxmlVersions.dropFirst(), id: \.self) { version in
                        Button("FCPXML \(version)…") { editor.exportInterchange(.fcpxml(version: version)) }
                    }
                }
                Button("Premiere Pro / Final Cut 7 XML…") { editor.exportInterchange(.xmeml) }
                Divider()
                Button("Project Package (with media)…") { editor.exportPackage() }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Button("Cancel") { dismiss() }
                .buttonStyle(.hero(.tertiary))
                .keyboardShortcut(.cancelAction)
            Button("Export…") {
                Task {
                    if await editor.beginExport(options) != nil {
                        dismiss()
                        editor.showsExportQueue = true
                    }
                }
            }
            .buttonStyle(.hero(.primary))
            .keyboardShortcut(.defaultAction)
        }
    }

    private func targetRow(_ title: String, _ target: ExportOptions.Target) -> some View {
        let isSelected = options.target == target
        return Button {
            options.target = target
        } label: {
            HStack {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Hero.accent : Hero.muted)
                Text(title).foregroundStyle(Hero.foreground)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isSelected ? Hero.accentSoft : Color.clear, in: .rect(cornerRadius: Hero.Radius.md))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var custom: some View {
        Picker("Codec", selection: $options.codec) {
            ForEach(EncodeSettings.Codec.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("Size", selection: $options.resolution) {
            ForEach(ExportResolution.allCases) {
                Text($0 == .match ? "Timeline (\(editor.project.settings.canvas.height)p)" : $0.title).tag($0)
            }
        }
        if options.codec == .hevc || options.codec.isMaster {
            Picker("Dynamic range", selection: $options.hdr) {
                Text("SDR").tag(EncodeSettings.HDR?.none)
                Text("HDR (HLG)").tag(Optional(EncodeSettings.HDR.hlg))
                Text("HDR (PQ)").tag(Optional(EncodeSettings.HDR.pq))
            }
        }
        Picker("Frame rate", selection: $options.maxFrameRate) {
            Text("Project (\(editor.rate.description))").tag(Double?.none)
            ForEach([24.0, 25, 30, 60], id: \.self) { Text("Up to \(Int($0))").tag(Optional($0)) }
        }
        if options.codec.isMaster == false && options.compressToSize == false {
            HeroSlider("Quality", value: $options.quality, in: 0.2...1, step: 0.05, format: { "\(Int(($0 * 100).rounded())) %" })
        }
    }

    private var summary: String {
        let canvas = options.prepared(editor.project).settings.canvas
        let length = Timecode.ruler(editor.project.duration.seconds, step: 1)
        switch options.job(renderSize: CGSize(width: canvas.width, height: canvas.height)) {
        case .encode(let s):
            let frame = s.video.map { v in "\(v.width ?? 0)×\(v.height ?? 0) \(v.codec.title)" } ?? "Sound only"
            return "\(frame) · \(length)"
        case .preset(let f): return "\(f.title) · \(length)"
        case .gif: return "GIF · \(length)"
        case .still: return "Still"
        }
    }
}
