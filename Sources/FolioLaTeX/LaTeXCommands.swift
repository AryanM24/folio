public import SwiftUI

/// The LaTeX menu: every editor command with its shortcut, so all of it is reachable by
/// keyboard and VoiceOver. Mount with `.commands { LaTeXCommands() }`. Items disable
/// themselves unless a LaTeX window is focused.
public struct LaTeXCommands: Commands {
    @FocusedValue(\.latexEditor) private var editor
    @AppStorage("code.fontSize") private var fontSize = 13.0

    public init() {}

    public var body: some Commands {
        CommandMenu("LaTeX") {
            Group {
                Button("Compile") { editor?.compile() }
                    .keyboardShortcut(.return, modifiers: .command)
                Toggle("Compile While Typing", isOn: Binding(get: { editor?.autoCompile ?? false }, set: { editor?.autoCompile = $0 }))
                Button("Show in PDF") { editor?.showInPDF() }
                    .keyboardShortcut("j", modifiers: [.command, .shift])
                Button("Preview Math at Caret") { editor?.showMathPreview() }
                    .keyboardShortcut("m", modifiers: [.command, .control])
                Button("Show Problems") { editor?.revealProblem(onLine: editor?.caretLine ?? 0) }
                    .keyboardShortcut("'", modifiers: .command)
                Button("Complete") { editor?.updateCompletion(explicit: true) }
                    .keyboardShortcut(.space, modifiers: .control)
            }
            .disabled(editor == nil)
            Divider()
            Group {
                Button("Equation…") { editor?.sheet = .equation }
                    .keyboardShortcut("e", modifiers: [.command, .option])
                Button("Equation from Screenshot…") { editor?.sheet = .equationFromImage }
                Button("Table…") { editor?.sheet = .table }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                Button("Template…") { editor?.sheet = .templates }
            }
            .disabled(editor == nil)
            Divider()
            Group {
                Button("Bold") { editor?.wrapSelection(command: "textbf") }
                    .keyboardShortcut("b", modifiers: .command)
                Button("Italic") { editor?.wrapSelection(command: "textit") }
                    .keyboardShortcut("i", modifiers: .command)
                Button("Emphasis") { editor?.wrapSelection(command: "emph") }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Toggle Comment") { editor?.toggleComment() }
                    .keyboardShortcut("/", modifiers: .command)
            }
            .disabled(editor == nil)
            Divider()
            Group {
                Button("Fold All Sections") { editor?.foldAll(true) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option, .control])
                Button("Unfold All") { editor?.foldAll(false) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .control])
                Button("Fold Here") { editor.map { $0.toggleFold(atLine: $0.enclosingFoldLine) } }
                    .keyboardShortcut("[", modifiers: [.command, .option])
            }
            .disabled(editor == nil)
            Divider()
            Group {
                Button("Bigger") { fontSize = min(36, fontSize + 1) }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Smaller") { fontSize = max(9, fontSize - 1) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Export PDF…") { editor?.exportPDF() }
                    .disabled(editor?.pdf == nil)
            }
        }
    }
}

extension LaTeXController {
    /// The innermost foldable region around the caret.
    var enclosingFoldLine: Int {
        structure.folds.filter { $0.startLine <= caretLine && caretLine <= $0.endLine }.max { $0.startLine < $1.startLine }?.startLine
            ?? caretLine
    }
}
