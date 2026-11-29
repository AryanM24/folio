import FolioAgent
import FolioKit
import SwiftUI

/// The workspace's Automations view: auto-optimize, watched-folder rules and what they did.
struct AutomationsView: View {
    var optimizer: AutoOptimizer = .shared
    var automation: FolderAutomation = .shared
    @State private var editing: FolderRule?
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AutoOptimizeSection(optimizer: optimizer).frame(maxWidth: .infinity, alignment: .leading).heroCard()
                rulesCard
                if !automation.activity.isEmpty { activityCard }
                Text("Rules and auto-optimize run while Folio is open, including when only the menu-bar shelf is.")
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $editing) { rule in
            RuleEditor(rule: rule) { saved, runOn in
                automation.save(saved, undoManager: undoManager)
                if !runOn.isEmpty { automation.runNow(saved, on: runOn) }
            }
        }
        // A run's Undo is in Activity; Edit › Undo reaches the latest one too.
        .onChange(of: automation.activity.first?.id) { _, id in
            guard let id, let run = automation.activity.first, run.canUndo, let undoManager else { return }
            undoManager.registerUndo(withTarget: automation) { $0.undo(id) }
            undoManager.setActionName("Rule “\(run.rule)”")
        }
    }

    private var rulesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Folder rules")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Hero.muted)
                Spacer()
                Button("New rule", systemImage: "plus") { newRule() }
                    .buttonStyle(.hero(.secondary, size: .sm))
            }
            if let error = automation.lastError {
                Text(error).font(.system(size: 12)).foregroundStyle(Hero.dangerSoftForeground)
            }
            if automation.rules.isEmpty {
                Text(
                    "When a file lands in a folder you choose and matches your conditions, Folio runs a tool on it, moves it, tags it or moves it to the Trash."
                )
                .font(.system(size: 13))
                .foregroundStyle(Hero.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(automation.rules) { rule in
                HStack(spacing: 12) {
                    Toggle(
                        "",
                        isOn: Binding(get: { rule.enabled }, set: { automation.setEnabled($0, rule.id, undoManager: undoManager) })
                    )
                    .toggleStyle(.hero)
                    .labelsHidden()
                    .accessibilityLabel("\(rule.name) on")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(rule.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Hero.foreground)
                        Text(RuleSummary.line(rule)).font(.system(size: 12)).foregroundStyle(Hero.muted).lineLimit(1)
                    }
                    Spacer()
                    Button("Edit") { editing = rule }
                        .buttonStyle(.hero(.ghost, size: .sm))
                    Button("Remove rule", systemImage: "minus.circle") { automation.remove(rule.id, undoManager: undoManager) }
                        .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                        .labelStyle(.iconOnly)
                        .help("Remove the rule (files aren't touched); Edit › Undo brings it back")
                }
                .frame(minHeight: 40)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heroCard()
    }

    private var activityCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Activity")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.muted)
                .padding(.bottom, 4)
            ForEach(automation.activity) { run in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(run.file) · \(run.rule)")
                            .font(.system(size: 13))
                            .foregroundStyle(Hero.foreground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(run.error.map { "Stopped: \($0)" } ?? run.steps.joined(separator: ", "))
                            .font(.system(size: 12))
                            .foregroundStyle(run.error == nil ? Hero.muted : Hero.dangerSoftForeground)
                            .lineLimit(2)
                    }
                    Spacer()
                    if run.undone {
                        HeroChip("Undone")
                    } else if run.canUndo {
                        Button("Undo") { automation.undo(run.id) }
                            .buttonStyle(.hero(.ghost, size: .sm))
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heroCard()
    }

    private func newRule() {
        guard let folder = FolderPicker.choose(message: "Choose the folder this rule watches.") else { return }
        editing = FolderRule(
            name: "Tidy \(folder.lastPathComponent)", folder: folder.path,
            conditions: [RuleCondition(field: .kind, value: "image")], actions: [RuleAction(kind: .tag, value: "Folio")])
    }
}

/// The shelf's line for folder rules: how many are on, the latest run, and a way in.
struct RulesRow: View {
    var automation: FolderAutomation

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                let on = automation.rules.count(where: \.enabled)
                Text(on == 0 ? "No folder rules on" : on == 1 ? "1 folder rule on" : "\(on) folder rules on")
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                if let last = automation.activity.first {
                    Text("\(last.file): \(last.error ?? last.steps.last ?? "")")
                        .font(.system(size: 11))
                        .foregroundStyle(Hero.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            Button("Rules…") {
                ConvertFlow.showWorkspace()
                WorkspaceModel.shared.go(.automations)
            }
            .buttonStyle(.hero(.ghost, size: .sm))
        }
        .padding(.top, 8)
    }
}

/// A target for undo entries that belong to one view, so they can be removed together.
final class UndoTarget {}

/// One-line descriptions of rules, for lists and the shelf.
enum RuleSummary {
    static func line(_ rule: FolderRule) -> String {
        let when = rule.conditions.isEmpty ? "every file" : rule.conditions.map(condition).joined(separator: ", ")
        let then = rule.actions.map(action).joined(separator: ", then ")
        return "\(rule.folderURL.lastPathComponent): \(when) → \(then.isEmpty ? "nothing yet" : then)"
    }

    static func condition(_ condition: RuleCondition) -> String {
        let value = condition.value.trimmingCharacters(in: .whitespaces)
        return switch condition.field {
        case .kind: "\(value) files"
        case .extension: ".\(value)"
        case .name: "named \(value)"
        case .largerThanMB: "over \(value) MB"
        case .smallerThanMB: "under \(value) MB"
        case .olderThanDays: "older than \(value) days"
        case .tag: "tagged \(value)"
        }
    }

    static func action(_ action: RuleAction) -> String {
        switch action.kind {
        case .tool: AgentCatalog.tool(id: action.value)?.title ?? action.value
        case .move: "move to \(URL(fileURLWithPath: action.value).lastPathComponent)"
        case .tag: "tag “\(action.value)”"
        case .trash: "move to the Trash"
        }
    }
}

/// An open panel for one folder: the only way a folder gets into a rule from the app.
enum FolderPicker {
    static func choose(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = message
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let allowed = FolderAutomation.allowed(url.path) else {
            Alert.show(FolioError("Folio doesn't watch or move files into Library or system folders."), title: "Choose another folder")
            return nil
        }
        return allowed
    }
}

/// Edits one rule, with a live list of the files in its folder that match right now.
struct RuleEditor: View {
    @State var rule: FolderRule
    /// The saved rule, and the files to run it on now (empty to just save).
    let save: (FolderRule, [URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var matches: [URL] = []
    @State private var loading = true
    @Environment(\.undoManager) private var undoManager
    /// Owns this sheet's undo entries, so closing it can take them off the window's stack.
    @State private var undoTarget = UndoTarget()

    private static let tools = AgentCatalog.all.filter { $0.minimumInputs <= 1 && !$0.readOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TextField("Rule name", text: $rule.name)
                        .textFieldStyle(.hero)
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityLabel("Rule name")
                    folderRow
                    conditions
                    actions
                    preview
                }
                .padding(20)
            }
            Rectangle().fill(Hero.separator).frame(height: 1)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.tertiary))
                    .keyboardShortcut(.cancelAction)
                Button(matches.count == 1 ? "Save and run on 1 file" : "Save and run on \(matches.count) files") {
                    save(rule, matches)
                    dismiss()
                }
                .buttonStyle(.hero(.secondary))
                .disabled(matches.isEmpty || rule.actions.isEmpty)
                Button("Save rule") {
                    save(rule, [])
                    dismiss()
                }
                .buttonStyle(.hero(.primary))
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 640)
        .background(Hero.background)
        .onDisappear { undoManager?.removeAllActions(withTarget: undoTarget) }
        .task(id: rule) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            loading = true
            let found = await FolderAutomation.preview(rule)
            if !Task.isCancelled {
                matches = found
                loading = false
            }
        }
    }

    private var folderRow: some View {
        section("Watch") {
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(Hero.muted)
                Text((rule.folder as NSString).abbreviatingWithTildeInPath).font(.system(size: 13)).foregroundStyle(Hero.foreground)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change…") {
                    if let url = FolderPicker.choose(message: "Choose the folder this rule watches.") {
                        edit("Change Folder") { $0.folder = url.path }
                    }
                }
                .buttonStyle(.hero(.tertiary, size: .sm))
            }
            Toggle("Include subfolders", isOn: $rule.includeSubfolders).toggleStyle(.hero)
        }
    }

    private var conditions: some View {
        section("When a file matches all of these") {
            ForEach($rule.conditions) { $condition in
                HStack(spacing: 8) {
                    Picker("Condition", selection: $condition.field) {
                        ForEach(RuleCondition.Field.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    TextField(placeholder(condition.field), text: $condition.value)
                        .textFieldStyle(.hero)
                        .accessibilityLabel(condition.field.title)
                    removeButton { edit("Remove Condition") { $0.conditions.removeAll { $0.id == condition.id } } }
                }
            }
            if rule.conditions.isEmpty {
                Text("No conditions: every new file in the folder matches.")
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.warning)
            }
            Button("Add condition", systemImage: "plus") {
                edit("Add Condition") { $0.conditions.append(RuleCondition(field: .extension, value: "")) }
            }
            .buttonStyle(.hero(.ghost, size: .sm))
        }
    }

    private var actions: some View {
        section("Do this, in order") {
            ForEach($rule.actions) { $action in
                HStack(spacing: 8) {
                    Picker("Action", selection: $action.kind) {
                        ForEach(RuleAction.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    switch action.kind {
                    case .tool:
                        // Another tool's options mean nothing to this one.
                        let toolID = Binding(
                            get: { action.value },
                            set: {
                                action.value = $0
                                action.options = [:]
                            })
                        Picker("Tool", selection: toolID) {
                            Text("Choose a tool").tag("")
                            ForEach(Self.tools) { Text($0.title).tag($0.id) }
                        }
                        .labelsHidden()
                        if let tool = AgentCatalog.tool(id: action.value), tool.options.contains(where: { $0.kind != .secret }) {
                            Button(action.options.isEmpty ? "Options…" : "Options (\(action.options.count))…") {
                                editOptions(of: tool, in: $action)
                            }
                            .buttonStyle(.hero(.tertiary, size: .sm))
                            .help("Choose how the tool runs; unchanged options follow the tool's defaults")
                        }
                    case .move:
                        Text(action.value.isEmpty ? "No folder chosen" : URL(fileURLWithPath: action.value).lastPathComponent)
                            .font(.system(size: 13))
                            .foregroundStyle(action.value.isEmpty ? Hero.muted : Hero.foreground)
                        Spacer()
                        Button("Choose…") {
                            if let url = FolderPicker.choose(message: "Choose where matching files go.") { action.value = url.path }
                        }
                        .buttonStyle(.hero(.tertiary, size: .sm))
                    case .tag:
                        TextField("Tag name", text: $action.value)
                            .textFieldStyle(.hero)
                            .accessibilityLabel("Tag name")
                    case .trash:
                        Text("Recoverable from the Trash, with Undo in Activity")
                            .font(.system(size: 12))
                            .foregroundStyle(Hero.muted)
                        Spacer()
                    }
                    removeButton { edit("Remove Action") { $0.actions.removeAll { $0.id == action.id } } }
                }
            }
            Button("Add action", systemImage: "plus") { edit("Add Action") { $0.actions.append(RuleAction(kind: .tag, value: "")) } }
                .buttonStyle(.hero(.ghost, size: .sm))
        }
    }

    private var preview: some View {
        section(loading ? "Matching now…" : matches.count == 1 ? "1 file matches now" : "\(matches.count) files match now") {
            ForEach(matches.prefix(12), id: \.self) { url in
                Text(url.lastPathComponent)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if matches.count > 12 {
                Text("and \(matches.count - 12) more").font(.system(size: 12)).foregroundStyle(Hero.muted)
            }
            Text("Save rule leaves these alone and handles new files as they arrive. Save and run handles these now too.")
                .font(.system(size: 12))
                .foregroundStyle(Hero.muted)
        }
    }

    /// The same option controls as running a tool by hand, without secrets: a rule can't store a password.
    private func editOptions(of tool: FolioTool, in action: Binding<RuleAction>) {
        var values = Dictionary(uniqueKeysWithValues: tool.options.map { ($0.id, $0.defaultValue) })
        values.merge(action.wrappedValue.options) { _, saved in saved }
        guard
            let chosen = ToolRunner.askOptions(
                tool.options.filter { $0.kind != .secret }, title: tool.title, detail: "Used each time this rule runs the tool.",
                button: "Done", values: values)
        else { return }
        let id = action.wrappedValue.id
        edit("Change Options") { rule in
            if let i = rule.actions.firstIndex(where: { $0.id == id }) {
                rule.actions[i].options = RuleAction.storedOptions(chosen, for: tool)
            }
        }
    }

    /// Adding and removing rows, the folder and tool options are undoable; text fields undo typing themselves.
    private func edit(_ name: String, _ change: (inout FolderRule) -> Void) {
        let before = rule
        change(&rule)
        if let undoManager { Self.registerRestore(before, in: $rule, name: name, target: undoTarget, undoManager: undoManager) }
    }

    private static func registerRestore(
        _ value: FolderRule, in rule: Binding<FolderRule>, name: String, target: UndoTarget, undoManager: UndoManager
    ) {
        undoManager.registerUndo(withTarget: target) { target in
            let current = rule.wrappedValue
            rule.wrappedValue = value
            registerRestore(current, in: rule, name: name, target: target, undoManager: undoManager)
        }
        undoManager.setActionName(name)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.muted)
            content()
        }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button("Remove", systemImage: "minus.circle", action: action)
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
            .labelStyle(.iconOnly)
    }

    private func placeholder(_ field: RuleCondition.Field) -> String {
        switch field {
        case .kind: "image, movie, audio, pdf, text, archive"
        case .extension: "png, jpg"
        case .name: "Invoice *.pdf"
        case .largerThanMB, .smallerThanMB: "10"
        case .olderThanDays: "30"
        case .tag: "Red"
        }
    }
}
