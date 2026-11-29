import FolioCode
import FolioKit
public import SwiftUI

/// The LaTeX window: outline, files and problems on the left, source in the middle, the
/// compiled PDF on the right.
public struct LaTeXEditorView: View {
    @ObservedObject private var document: LaTeXDocument

    public init(document: LaTeXDocument) { self.document = document }

    public var body: some View {
        LaTeXEditorScreen(document: document).id(ObjectIdentifier(document))
    }
}

enum LaTeXLayout: Hashable { case source, split, pdf }
enum SidebarTab: Hashable { case outline, files, problems }

struct LaTeXEditorScreen: View {
    @ObservedObject var document: LaTeXDocument
    @State var controller: LaTeXController
    @State private var layout = LaTeXLayout.split
    @State private var sidebarTab: SidebarTab

    init(document: LaTeXDocument, controller: LaTeXController = LaTeXController(), initialTab: SidebarTab = .outline) {
        self.document = document
        _controller = State(initialValue: controller)
        _sidebarTab = State(initialValue: initialTab)
    }
    @SceneStorage("latex.showsSidebar") private var showsSidebar = true
    @AppStorage("code.fontSize") private var fontSize = 13.0
    @State private var showsTemplates = false

    @Environment(\.undoManager) private var undoManager
    @Environment(\.documentConfiguration) private var configuration

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showsSidebar {
                    LaTeXSidebar(controller: controller, tab: $sidebarTab)
                        .frame(width: 272)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    Rectangle().fill(Hero.separator).frame(width: 1)
                }
                HSplitView {
                    if layout != .pdf {
                        source.frame(minWidth: 320, maxWidth: .infinity)
                    }
                    if layout != .source {
                        PDFPane(controller: controller).frame(minWidth: 320, maxWidth: .infinity)
                    }
                }
            }
            LaTeXStatusBar(controller: controller) {
                sidebarTab = .problems; showsSidebar = true
            }
        }
        .background(Hero.surface)
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : Hero.animation, value: showsSidebar)
        .toolbar { toolbar }
        .focusedSceneValue(\.latexEditor, controller)
        .sheet(item: $controller.sheet) { sheet in
            switch sheet {
            case .equation: EquationEditor(controller: controller, initial: controller.mathAtCaret)
            case .equationFromImage: EquationEditor(controller: controller, initial: nil, startWithImage: true)
            case .table: TableBuilder(controller: controller)
            case .templates: TemplatePicker(controller: controller) { controller.sheet = nil }
            case .setup: EngineSetup(controller: controller)
            }
        }
        .onAppear {
            controller.undoManager = undoManager
            guard let configuration else { return }  // previews and snapshots set the controller up themselves
            controller.fileURL = configuration.fileURL
            if document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, configuration.isEditable { showsTemplates = true }
            if controller.engine != nil, controller.autoCompile, !showsTemplates { controller.compile() }
        }
        .onChange(of: configuration?.fileURL) { _, url in controller.fileURL = url }
        .onChange(of: fontSize) { _, size in controller.setFontSize(size) }
        .onChange(of: controller.problemsRequest) { _, _ in
            sidebarTab = .problems
            showsSidebar = true
        }
        .onDisappear { controller.tearDown() }
    }

    @ViewBuilder private var source: some View {
        ZStack {
            LaTeXTextEditor(
                document: document, controller: controller, fontSize: fontSize, undoManager: undoManager,
                isEditable: configuration?.isEditable ?? true)
            if showsTemplates {
                TemplatePicker(controller: controller) {
                    showsTemplates = false
                    if controller.engine != nil, controller.autoCompile { controller.compile() }
                }
                .background(Hero.surface)
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                showsSidebar.toggle()
            } label: {
                Label("Sidebar", systemImage: "sidebar.left")
            }
            .help(showsSidebar ? "Hide the outline, files and problems" : "Show the outline, files and problems")
        }
        ToolbarItem(placement: .principal) {
            HeroTabs(
                [
                    (LaTeXLayout.source, "Source", "text.alignleft"),
                    (LaTeXLayout.split, "Split", "rectangle.split.2x1"),
                    (LaTeXLayout.pdf, "PDF", "doc.richtext"),
                ], selection: $layout
            )
            .accessibilityLabel("Layout")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Equation…") { controller.sheet = .equation }
                Button("Equation from Screenshot…") { controller.sheet = .equationFromImage }
                Button("Table…") { controller.sheet = .table }
                Divider()
                Button("Template…") { controller.sheet = .templates }
            } label: {
                Label("Insert", systemImage: "plus.square")
            }
            .help("Insert an equation, a table or a template")
            Button {
                controller.compile()
            } label: {
                Label("Compile", systemImage: controller.status.phase == .compiling ? "hourglass" : "play.fill")
            }
            .help("Compile ⌘↩")
            Button {
                controller.exportPDF()
            } label: {
                Label("Export PDF", systemImage: "square.and.arrow.up")
            }
            .disabled(controller.pdf == nil)
            .help("Save the compiled PDF")
        }
    }
}

/// Hosts the controller's AppKit text stack.
struct LaTeXTextEditor: NSViewRepresentable {
    let document: LaTeXDocument
    let controller: LaTeXController
    let fontSize: Double
    let undoManager: UndoManager?
    let isEditable: Bool

    func makeNSView(context: Context) -> NSScrollView {
        controller.undoManager = undoManager
        return controller.makeScrollView(document: document, fontSize: fontSize)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        controller.undoManager = undoManager
        controller.textView?.isEditable = isEditable
    }
}

struct LaTeXEditorFocusKey: FocusedValueKey {
    typealias Value = LaTeXController
}

extension FocusedValues {
    var latexEditor: LaTeXController? {
        get { self[LaTeXEditorFocusKey.self] }
        set { self[LaTeXEditorFocusKey.self] = newValue }
    }
}
