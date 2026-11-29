import FolioCode
import FolioConvert
import FolioDocs
import FolioImage
import FolioIntelligence
import FolioKit
import FolioMedia
import FolioPDF
import FolioSheets
import SwiftUI
import UniformTypeIdentifiers

/// Every tool from every module, in menu order.
enum ToolCatalog {
    static let all: [FolioTool] =
        PDFTools.all + ImageTools.all + DocumentTools.all + SpreadsheetTools.all + MediaTools.all + CodeTools.all
        + ArchiveTools.all + SubtitleTools.all + IntelligenceTools.all

    static func tool(id: String) -> FolioTool? { all.first { $0.id == id } }

    /// `NSServices` entries for every tool, as JSON for scripts/bundle.sh.
    ///
    /// Each tool becomes a Finder Quick Action / Services item titled
    /// "<Tool title> with Folio" that sends the selected files to `AppDelegate.runTool`.
    static func servicesJSON() -> String {
        let tools: [[String: Any]] = all.map { tool in
            [
                "NSMenuItem": ["default": "\(tool.title) with Folio"],
                "NSMessage": "runTool",
                "NSPortName": "Folio",
                "NSUserData": tool.id,
                "NSSendFileTypes": tool.inputTypes.map(\.identifier),
                "NSRequiredContext": [String: String](),
            ]
        }
        // Convert and Compress take every type Folio reads and go through the engine, not a tool.
        let convert: [[String: Any]] = [("Convert with Folio…", "convertFiles"), ("Compress with Folio", "compressFiles")].map {
            [
                "NSMenuItem": ["default": $0.0],
                "NSMessage": $0.1,
                "NSPortName": "Folio",
                "NSSendFileTypes": ConvertFlow.readableTypes.map(\.identifier),
                "NSRequiredContext": [String: String](),
            ]
        }
        let entries = convert + tools
        let data = (try? JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runs a tool end to end: pick inputs (unless given), ask for options, run, reveal results.
@Observable
final class ToolRunner {
    static let shared = ToolRunner()

    private(set) var running: FolioTool?

    private let log = Log.make("Tools")

    /// Start a tool. With no inputs, shows an open panel filtered to the tool's types.
    func start(_ tool: FolioTool, inputs: [URL] = []) {
        Task {
            var inputs = inputs.filter(tool.accepts)
            if inputs.isEmpty {
                inputs = await Exporter.pick(types: tool.inputTypes, multiple: true, window: nil)
            }
            guard !inputs.isEmpty else { return }
            guard inputs.count >= tool.minimumInputs else {
                Alert.show(FolioError("Choose at least \(tool.minimumInputs) files."), title: tool.title, window: nil)
                return
            }
            guard let options = askOptions(for: tool, count: inputs.count) else { return }
            await run(tool, inputs: inputs, options: options)
        }
    }

    /// Native options prompt: one pop-up per option. `nil` when cancelled.
    private func askOptions(for tool: FolioTool, count: Int) -> [String: String]? {
        Self.askOptions(
            tool.options, title: tool.title, detail: "\(count) file\(count == 1 ? "" : "s") selected", button: "Run",
            values: Dictionary(uniqueKeysWithValues: tool.options.map { ($0.id, $0.defaultValue) }))
    }

    /// One control per option, starting from `values`; shared with the rule editor. `nil` when cancelled.
    static func askOptions(
        _ options: [FolioTool.Option], title: String, detail: String, button: String, values: [String: String]
    ) -> [String: String]? {
        var values = values
        guard !options.isEmpty else { return values }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let grid = NSGridView(numberOfColumns: 2, rows: 0)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        let controls = options.map { option -> NSControl in
            let control: NSControl
            let value = values[option.id] ?? option.defaultValue
            switch option.kind {
            case .choice:
                let popup = NSPopUpButton()
                popup.addItems(withTitles: option.choices.map(\.label))
                popup.selectItem(at: option.choices.firstIndex { $0.value == value } ?? 0)
                control = popup
            case .text:
                control = NSTextField(string: value)
            case .secret:
                control = NSSecureTextField(string: "")
            }
            control.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
            grid.addRow(with: [NSTextField(labelWithString: option.label + ":"), control])
            return control
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.frame = NSRect(x: 0, y: 0, width: 360, height: CGFloat(controls.count) * 30)
        alert.accessoryView = grid
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        for (option, control) in zip(options, controls) {
            if let popup = control as? NSPopUpButton {
                values[option.id] = option.choices[popup.indexOfSelectedItem].value
            } else {
                values[option.id] = control.stringValue
            }
        }
        return values
    }

    func run(_ tool: FolioTool, inputs: [URL], options: [String: String]) async {
        running = tool
        // Tools can't report progress or be cancelled, so this row is an indeterminate bar.
        let job = JobCenter.shared.begin(tool.title)
        defer {
            running = nil
            JobCenter.shared.end(job)
        }
        do {
            let outputs = try await tool.run(inputs, options)
            log.info("\(tool.id, privacy: .public) produced \(outputs.count) file(s)")
            if !outputs.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(outputs) }
        } catch {
            log.error("\(tool.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            Alert.show(error, title: "\(tool.title) didn't finish", window: nil)
        }
    }
}
