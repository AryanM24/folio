import FolioKit
import SwiftUI

/// Outline, project files and problems.
struct LaTeXSidebar: View {
    let controller: LaTeXController
    @Binding var tab: SidebarTab

    var body: some View {
        VStack(spacing: 0) {
            HeroTabs(
                [
                    (SidebarTab.outline, "Outline", nil),
                    (SidebarTab.files, "Files", nil),
                    (SidebarTab.problems, problemsTitle, nil),
                ], selection: $tab
            )
            .padding(12)
            .accessibilityLabel("Sidebar")
            Group {
                switch tab {
                case .outline: OutlineList(controller: controller)
                case .files: FileTree(controller: controller)
                case .problems: ProblemList(controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Hero.background)
    }

    private var problemsTitle: String {
        let count = controller.diagnostics.filter { $0.severity != .badbox }.count
        return count > 0 ? "Problems \(count)" : "Problems"
    }
}

// MARK: Outline

struct OutlineList: View {
    let controller: LaTeXController

    var body: some View {
        let sections = controller.structure.sections
        if sections.isEmpty {
            SidebarEmpty(symbol: "list.bullet.indent", title: "No sections yet", detail: "Headings like \\section{…} appear here")
        } else {
            let minLevel = sections.map(\.level).min() ?? 0
            let current = sections.last { $0.line <= controller.caretLine }?.id
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        Button {
                            controller.goTo(section)
                        } label: {
                            Text(section.title.isEmpty ? "Untitled" : section.title)
                                .font(.system(size: 13, weight: section.level <= minLevel ? .medium : .regular))
                                .foregroundStyle(section.level <= minLevel ? Hero.foreground : Hero.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.leading, CGFloat(section.level - minLevel) * 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .frame(height: 30)
                                .background(section.id == current ? Hero.surfaceHover : .clear, in: .rect(cornerRadius: Hero.Radius.lg))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(section.command) \(section.title), line \(section.line + 1)")
                        .accessibilityAddTraits(section.id == current ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
    }
}

// MARK: Files

struct FileTree: View {
    let controller: LaTeXController

    var body: some View {
        if let project = controller.project, !project.tree.isEmpty {
            List {
                OutlineGroup(project.tree, children: \.children) { file in
                    FileRow(file: file, isRoot: file.url.standardizedFileURL == project.root.standardizedFileURL,
                        isCurrent: file.url.standardizedFileURL == controller.fileURL?.standardizedFileURL)
                        .contentShape(.rect)
                        .onTapGesture(count: 2) { if !file.isFolder { controller.open(file) } }
                        .accessibilityAction(named: "Open") { if !file.isFolder { controller.open(file) } }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        } else {
            SidebarEmpty(
                symbol: "folder", title: controller.fileURL == nil ? "Not saved yet" : "No other files",
                detail: controller.fileURL == nil ? "Save the document to see its project folder" : "Chapters, figures and .bib files in this folder appear here")
        }
    }
}

struct FileRow: View {
    let file: TeXProject.File
    let isRoot: Bool
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(Hero.muted)
                .frame(width: 16)
            Text(file.url.lastPathComponent)
                .font(.system(size: 13, weight: isCurrent ? .medium : .regular))
                .foregroundStyle(Hero.foreground)
                .lineLimit(1)
            Spacer(minLength: 4)
            if isRoot {
                Text("Main")
                    .font(.system(size: 11))
                    .foregroundStyle(Hero.muted)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(file.isFolder ? "" : "Double-click to open")
    }

    private var symbol: String {
        if file.isFolder { return "folder" }
        switch file.url.pathExtension.lowercased() {
        case "tex", "sty", "cls": return "doc.text"
        case "bib", "bst": return "books.vertical"
        case "png", "jpg", "jpeg", "svg", "eps": return "photo"
        case "pdf": return "doc.richtext"
        default: return "doc"
        }
    }
}

// MARK: Problems

struct ProblemList: View {
    let controller: LaTeXController
    @AppStorage("latex.showLayoutWarnings") private var showLayout = false

    var body: some View {
        let shown = controller.diagnostics.filter { showLayout || $0.severity != .badbox }
        let layoutCount = controller.diagnostics.filter { $0.severity == .badbox }.count
        VStack(spacing: 0) {
            if shown.isEmpty {
                SidebarEmpty(
                    symbol: "checkmark.circle", title: controller.status.phase == .idle ? "Not compiled yet" : "No problems",
                    detail: controller.status.phase == .idle ? "Compile with ⌘↩ to check the document" : "The last compile had no errors or warnings")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(shown) { d in ProblemRow(controller: controller, diagnostic: d) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
            }
            if layoutCount > 0 {
                Toggle("Show \(layoutCount) layout \(layoutCount == 1 ? "note" : "notes")", isOn: $showLayout)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(Hero.separator).frame(height: 1) }
            }
        }
    }
}

struct ProblemRow: View {
    let controller: LaTeXController
    let diagnostic: TeXDiagnostic

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(Color(nsColor: LaTeXTheme.color(diagnostic.severity)))
                    .frame(width: 7, height: 7)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    .accessibilityHidden(true)
                Text(diagnostic.message)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text(location)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Hero.muted)
                Spacer(minLength: 4)
                if let fix = diagnostic.fix {
                    Button(fix.title) { controller.applyFix(diagnostic) }
                        .buttonStyle(.hero(.secondary, size: .sm))
                        .controlSize(.small)
                        .help("Quick fix")
                }
            }
            .padding(.leading, 15)
        }
        .padding(10)
        .background(Hero.surface, in: .rect(cornerRadius: Hero.Radius.xl))
        .contentShape(.rect)
        .onTapGesture { controller.reveal(diagnostic) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(severityName): \(diagnostic.message). \(location)")
        .accessibilityAction(named: "Go to line") { controller.reveal(diagnostic) }
        .help(diagnostic.raw)
    }

    private var severityName: String {
        switch diagnostic.severity {
        case .error: "Error"
        case .warning: "Warning"
        case .badbox: "Layout"
        }
    }

    private var location: String {
        let name = diagnostic.file.map { ($0 as NSString).lastPathComponent } ?? controller.fileURL?.lastPathComponent ?? "Document"
        return diagnostic.line.map { "\(name):\($0)" } ?? name
    }
}

struct SidebarEmpty: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundStyle(Hero.muted)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Hero.foreground)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Hero.muted)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .accessibilityElement(children: .combine)
    }
}
