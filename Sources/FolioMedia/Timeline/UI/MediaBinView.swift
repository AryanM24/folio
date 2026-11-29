import FolioKit
import SwiftUI

/// The left panel: the project’s media (import, place, relink) and the transcript.
struct MediaBinView: View {
    let editor: TimelineEditor

    var body: some View {
        VStack(spacing: 0) {
            HeroTabs(BinTab.allCases.map { ($0, $0.title, nil) }, selection: Binding(get: { editor.binTab }, set: { editor.binTab = $0 }))
                .padding(12)
                .frame(maxWidth: .infinity)
            switch editor.binTab {
            case .media: MediaList(editor: editor)
            case .assets: AssetsList(editor: editor)
            case .transcript: TranscriptPanel(editor: editor)
            }
        }
        .background(Hero.surface)
        .overlay(alignment: .trailing) { Rectangle().fill(Hero.separator).frame(width: 1) }
    }
}

private struct MediaList: View {
    let editor: TimelineEditor

    var body: some View {
        let missing = editor.missingSources
        let sources = editor.visibleSources
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                searchField
                if editor.footageHits.isEmpty == false { results }
                if missing.isEmpty == false {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(missing.count == 1 ? "1 file can’t be found" : "\(missing.count) files can’t be found")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Hero.dangerSoftForeground)
                        Text("Relink one and Folio looks for the others in the same folder.")
                            .font(.system(size: 12)).foregroundStyle(Hero.muted)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Hero.dangerSoft, in: .rect(cornerRadius: Hero.Radius.lg))
                }
                folders
                ForEach(sources) { source in
                    SourceRow(editor: editor, source: source, isMissing: missing.contains { $0.id == source.id })
                }
                if editor.project.sources.isEmpty {
                    Text(
                        "Drop files on the window, or import them. Folio refers to your files where they are and never copies or changes them."
                    )
                    .font(.system(size: 12)).foregroundStyle(Hero.muted)
                    .fixedSize(horizontal: false, vertical: true)
                } else if sources.isEmpty {
                    Text("Nothing here matches.").font(.system(size: 12)).foregroundStyle(Hero.muted)
                }
                Button("Import Media…", systemImage: "plus") { editor.chooseMedia() }
                    .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
                    .padding(.top, 4)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
    }

    /// Filters the bin as you type; Return also looks inside the footage (on screen, in pictures’ text, and what was said).
    private var searchField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(
                "Search names, tags and footage",
                text: Binding(
                    get: { editor.binQuery },
                    set: {
                        editor.binQuery = $0; if $0.isEmpty { editor.footageHits = [] }
                    })
            )
            .textFieldStyle(.hero)
            .onSubmit { editor.searchFootage() }
            .accessibilityLabel("Search the media bin")
            if editor.binQuery.isEmpty == false {
                Button("Search Inside Footage", systemImage: "sparkle.magnifyingglass") { editor.searchFootage() }
                    .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
                    .help("Finds shots by what’s on screen, text in the picture and words spoken (from transcripts)")
            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Found in footage").font(.system(size: 12, weight: .semibold)).foregroundStyle(Hero.foreground)
                Spacer()
                Button("Clear") { editor.footageHits = [] }.buttonStyle(.hero(.ghost, size: .sm))
            }
            ForEach(editor.footageHits) { hit in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.foreground).lineLimit(1)
                        Text("\(Timecode.ruler(hit.start, step: 1))–\(Timecode.ruler(hit.end, step: 1)) · \(hit.why.first ?? hit.kind)")
                            .font(.system(size: 11)).foregroundStyle(Hero.muted).lineLimit(2).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    Button {
                        editor.insert(hit)
                    } label: {
                        Image(systemName: "plus.rectangle.on.rectangle")
                    }
                    .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                    .disabled(hit.source == nil)
                    .help("Insert this stretch at the playhead")
                    .accessibilityLabel("Insert \(hit.name) from \(Timecode.ruler(hit.start, step: 1))")
                }
                .padding(8)
                .background(Hero.default, in: .rect(cornerRadius: Hero.Radius.md))
            }
        }
    }

    @ViewBuilder private var folders: some View {
        let rows = editor.folderRows
        if rows.isEmpty == false || editor.project.sources.isEmpty == false {
            VStack(alignment: .leading, spacing: 2) {
                FolderRow(editor: editor, title: "All Media", symbol: "tray.full", depth: 0, folder: nil)
                ForEach(rows, id: \.folder.id) { row in
                    FolderRow(editor: editor, title: row.folder.name, symbol: "folder", depth: row.depth + 1, folder: row.folder.id)
                }
                Button("New Folder", systemImage: "folder.badge.plus") { editor.newFolder() }
                    .buttonStyle(.hero(.ghost, size: .sm))
            }
        }
    }
}

/// A folder (or "All Media") in the bin: click to open it, drop media on it to file it there.
private struct FolderRow: View {
    let editor: TimelineEditor
    let title: String
    let symbol: String
    let depth: Int
    let folder: FolderID?

    var body: some View {
        let selected = editor.binFolder == folder
        Button {
            editor.binFolder = folder
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12, weight: selected ? .semibold : .regular))
            .padding(.leading, CGFloat(depth) * 14)
        }
        .buttonStyle(.hero(.ghost, size: .sm, fullWidth: true, isSelected: selected))
        .dropDestination(for: URL.self) { urls, _ in
            let ids = editor.project.sources.filter { s in urls.contains { $0.path(percentEncoded: false) == s.path } }.map(\.id)
            editor.move(ids, to: folder)
            return ids.isEmpty == false
        }
        .contextMenu {
            if let folder {
                Button("Rename…") { editor.rename(folder: folder) }
                Button("Delete Folder") { editor.delete(folder: folder) }
            }
            Button("New Folder…") { editor.newFolder() }
        }
    }
}

private struct AssetsList: View {
    let editor: TimelineEditor

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Shared by every project. Drop files into the folder in Finder, or add them here.")
                    .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Add…", systemImage: "plus") { editor.addAssets() }
                    Button("Show in Finder", systemImage: "folder") { editor.revealAssets() }
                }
                .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
                ForEach(editor.assets, id: \.name) { asset in
                    HStack(spacing: 8) {
                        Image(systemName: icon(asset.kind)).foregroundStyle(Hero.muted).frame(width: 18)
                        Text(asset.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.foreground)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Button {
                            editor.importAsset(asset)
                        } label: {
                            Image(systemName: "plus.rectangle.on.rectangle")
                        }
                        .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                        .help("Add to this project’s media")
                        .accessibilityLabel("Add \(asset.name) to the project")
                    }
                    .padding(8)
                    .contextMenu { Button("Move to Trash") { editor.removeAsset(asset) } }
                }
                if editor.assets.isEmpty {
                    Text("No assets yet.").font(.system(size: 12)).foregroundStyle(Hero.muted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .onAppear { editor.refreshAssets() }
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "audio": "waveform"
        case "image": "photo"
        case "lut": "paintpalette"
        default: "film"
        }
    }
}

private struct SourceRow: View {
    let editor: TimelineEditor
    let source: MediaSource
    let isMissing: Bool

    var body: some View {
        HStack(spacing: 10) {
            thumbnail
                .frame(width: 56, height: 32)
                .clipShape(.rect(cornerRadius: Hero.Radius.sm))
                .overlay { ImageOutline(cornerRadius: Hero.Radius.sm) }
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.foreground).lineLimit(1).truncationMode(
                    .middle)
                Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(isMissing ? Hero.dangerSoftForeground : Hero.muted)
            }
            Spacer(minLength: 0)
            if isMissing {
                Button("Relink…") { editor.relink(source.id) }
                    .buttonStyle(.hero(.dangerSoft, size: .sm))
            } else {
                Button {
                    editor.place(source)
                } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                }
                .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                .help("Insert at the playhead")
                .accessibilityLabel("Insert \(source.name) at the playhead")
            }
        }
        .padding(8)
        .contentShape(.rect)
        .onTapGesture(count: 2) { if isMissing == false { editor.place(source) } }
        .draggable(source.url) { thumbnail.frame(width: 56, height: 32).clipShape(.rect(cornerRadius: Hero.Radius.sm)) }
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Rename…") { editor.promptRename(source: source.id) }
            Menu("Move to Folder") {
                Button("All Media (top level)") { editor.move([source.id], to: nil) }
                ForEach(editor.folderRows, id: \.folder.id) { row in
                    Button(editor.project.folderPath(row.folder.id)) { editor.move([source.id], to: row.folder.id) }
                }
            }
            Menu("Rating") {
                ForEach(0...5, id: \.self) { stars in
                    Button(stars == 0 ? "No Rating" : String(repeating: "★", count: stars)) { editor.rate(source.id, stars) }
                }
            }
            Button("Add Tag…") { editor.promptTag(source.id) }
            ForEach(source.tags ?? [], id: \.self) { tag in
                Button("Remove Tag “\(tag)”") { editor.removeTag(tag, from: source.id) }
            }
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if let frame = editor.thumbnails[source.id]?.compactMap({ $0 }).first {
            Image(decorative: frame, scale: 2).resizable().aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Hero.default
                Image(systemName: source.kind == .audio ? "waveform" : source.kind == .image ? "photo" : "film")
                    .foregroundStyle(Hero.muted)
            }
        }
    }

    private var detail: String {
        if isMissing { return "Missing" }
        var parts: [String] = []
        if let d = source.duration { parts.append(Timecode.ruler(d.seconds, step: 1)) }
        if let w = source.width, let h = source.height { parts.append("\(w)×\(h)") }
        if source.kind == .audio { parts.append("Sound") }
        if let stars = source.rating { parts.append(String(repeating: "★", count: stars)) }
        if let tags = source.tags, tags.isEmpty == false { parts.append(tags.prefix(3).map { "#\($0)" }.joined(separator: " ")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Transcript

/// Text-based editing: the words of every clip in timeline order. Select words and
/// delete them to cut them out of the video.
private struct TranscriptPanel: View {
    let editor: TimelineEditor
    @State private var selected: Set<Int> = []
    @State private var anchor: Int?

    var body: some View {
        let words = editor.project.timelineWords()
        VStack(spacing: 0) {
            if editor.project.transcripts.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Transcribe the timeline to edit it like a document: delete words and the video cuts with them.")
                        .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                    Button("Transcribe", systemImage: "waveform.and.mic") { editor.transcribe() }
                        .buttonStyle(.hero(.primary, size: .sm))
                        .disabled(editor.spokenSources.isEmpty)
                }
                .padding(12)
                Spacer()
            } else {
                ScrollView {
                    FlowLayout(spacing: 3, lineSpacing: 6) {
                        ForEach(words.indices, id: \.self) { i in
                            word(words[i], index: i)
                        }
                    }
                    .padding(12)
                }
                .scrollIndicators(.never)
                .focusable()
                .focusEffectDisabled()
                .onDeleteCommand { deleteSelection() }
                footer
            }
        }
        .onChange(of: words.count) { selected = [] }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Button(cutTitle, systemImage: "scissors") { deleteSelection() }
                .buttonStyle(.hero(.danger, size: .sm, fullWidth: true))
                .disabled(selected.isEmpty)
            HStack(spacing: 8) {
                Button("Cut Silences") { editor.removeSilences() }
                    .help("Remove the pauses from every clip with sound")
                Button("Cut Fillers") { editor.removeFillerWords() }
                    .help("Remove “um”, “uh” and set-off “like”")
                Button("Cut Repeats") { editor.removeRepeatedWords() }
                    .help("Remove stutters and restarts (“I I think”), keeping the last try")
            }
            .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(Hero.separator).frame(height: 1) }
    }

    private var cutTitle: String {
        switch selected.count {
        case 0: "Select words to cut"
        case 1: "Cut 1 word"
        default: "Cut \(selected.count) words"
        }
    }

    private func word(_ word: TimelineWord, index: Int) -> some View {
        let isSelected = selected.contains(index)
        return Text(word.text)
            .font(.system(size: 13))
            .foregroundStyle(isSelected ? Hero.dangerSoftForeground : Hero.foreground)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(isSelected ? Hero.dangerSoft : Color.clear, in: .rect(cornerRadius: Hero.Radius.sm))
            .contentShape(.rect)
            .onTapGesture { tap(index, at: word.range.start) }
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Click selects one word, ⇧-click extends from the last click, ⌘-click toggles.
    private func tap(_ index: Int, at time: Time) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor {
            selected = Set(Swift.min(anchor, index)...Swift.max(anchor, index))
        } else if flags.contains(.command) {
            if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
            anchor = index
        } else {
            selected = [index]
            anchor = index
        }
        editor.seek(to: time)
    }

    private func deleteSelection() {
        guard selected.isEmpty == false else { return }
        editor.deleteWords(selected)
        selected = []
        anchor = nil
    }
}

/// Lays children out left to right, wrapping onto new lines like text.
/// shortcut: lays out every word; for hour-long transcripts, switch to an NSTextView.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (subview, point) in zip(subviews, arrange(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x)
        }
        return (origins, CGSize(width: min(widest, width), height: y + line))
    }
}

/// A 1 pt hairline on thumbnails: pure black at 10 % in light mode, white in dark, so the
/// edge reads on any frame without picking up the surface tint.
private struct ImageOutline: View {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder((scheme == .dark ? Color.white : Color.black).opacity(0.1), lineWidth: 1)
    }
}
