import AVKit
import FolioKit
import SwiftUI

/// The viewer: the rendered timeline at the canvas shape, with Folio’s own transport.
struct ViewerView: View {
    let editor: TimelineEditor

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if editor.project.sources.isEmpty && editor.project.duration == .zero {
                    emptyState
                } else {
                    PreviewPlayer(player: editor.player)
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(.rect(cornerRadius: Hero.Radius.lg))
            .overlay(alignment: .topTrailing) {
                if editor.activities.isEmpty == false || editor.pending.isEmpty == false {
                    HeroChip(editor.activities.isEmpty ? "Unprocessed preview" : "Analysing…", tone: .warning)
                        .padding(10)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if editor.showsScopes { ScopesPanel(editor: editor) }
            TransportBar(editor: editor)
        }
        .background(Hero.background)
    }

    private var aspect: CGFloat {
        let canvas = editor.project.settings.canvas
        return CGFloat(canvas.width) / CGFloat(max(1, canvas.height))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 28, weight: .light)).foregroundStyle(.white.opacity(0.6))
            Text("Drop movies, sounds or pictures here").font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            Button("Import Media…") { editor.chooseMedia() }
                .buttonStyle(.hero(.secondary, size: .sm))
        }
    }
}

/// AVPlayerView without its controls: the transport below drives the player.
struct PreviewPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        view.setAccessibilityLabel("Viewer")
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Timecode, J/K/L, frame step, play and zoom.
struct TransportBar: View {
    let editor: TimelineEditor

    var body: some View {
        HStack(spacing: 12) {
            PlayheadTimecode(editor: editor)
            Spacer()
            HStack(spacing: 2) {
                button("backward.end.fill", "Previous edit (↑)") { editor.jump(forward: false) }
                button("backward.frame.fill", "Previous frame (←)") { editor.step(by: -1) }
                button("backward.fill", "Play backward (J)") { editor.shuttle(.reverse) }
                button(editor.isPlaying ? "pause.fill" : "play.fill", editor.isPlaying ? "Pause (Space)" : "Play (Space)") {
                    editor.togglePlay()
                }
                button("forward.fill", "Play forward (L)") { editor.shuttle(.forward) }
                button("forward.frame.fill", "Next frame (→)") { editor.step(by: 1) }
                button("forward.end.fill", "Next edit (↓)") { editor.jump(forward: true) }
            }
            Spacer()
            HStack(spacing: 6) {
                button("minus.magnifyingglass", "Zoom out (⌘−)") { editor.zoom(by: 1 / 1.5) }
                Slider(value: zoom, in: log(TimelineScale.range.lowerBound)...log(TimelineScale.range.upperBound))
                    .controlSize(.small)
                    .frame(width: 96)
                    .accessibilityLabel("Timeline zoom")
                button("plus.magnifyingglass", "Zoom in (⌘=)") { editor.zoom(by: 1.5) }
                button("arrow.left.and.right.square", "Zoom to fit (⇧Z)") { editor.zoomToFit() }
                Button {
                    editor.showsScopes.toggle()
                } label: {
                    Image(systemName: "waveform.path.ecg.rectangle")
                }
                .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true, isSelected: editor.showsScopes))
                .help("Colour scopes")
                .accessibilityLabel("Colour scopes")
            }
            .frame(width: 200, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private var zoom: Binding<Double> {
        Binding(get: { log(editor.scale.pointsPerSecond) }, set: { editor.scale = TimelineScale(pointsPerSecond: exp($0)) })
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Its own view, so only the timecode redraws while playing.
private struct PlayheadTimecode: View {
    let editor: TimelineEditor

    var body: some View {
        HStack(spacing: 6) {
            Text(Timecode.string(editor.playhead, rate: editor.rate))
                .foregroundStyle(Hero.foreground)
            Text("/ \(Timecode.string(editor.project.duration, rate: editor.rate))")
                .foregroundStyle(Hero.muted)
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .frame(width: 200, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Playhead")
    }
}
