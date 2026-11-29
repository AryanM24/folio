import FolioConvert
import Foundation
import PDFKit

// folio_pdf_form: list a PDF's form fields, fill them, optionally flatten. What agents
// otherwise write pypdf or pdftk code for (and where appearance streams often go missing).

extension MCPTools {
    static let pdfForm = MCPTool(
        name: "folio_pdf_form",
        definition: definition(
            "folio_pdf_form", title: "List or fill PDF form fields",
            description:
                "Use instead of pypdf, pdftk or PyMuPDF for fillable PDFs. Without values it lists every form field: name, type (text, checkbox, radio, choice, signature, button), current value, choices, page and whether it's read-only. With values it fills fields by name (text as strings, checkboxes as true/false, radio groups and choice lists by option name) with proper appearances, so the result looks filled in every viewer, and writes a new PDF; flatten=true burns the values into the pages so they can't be changed. Unknown field names and invalid choices are reported, not guessed. Never modifies the input.",
            input: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"],
                    "values": [
                        "type": "object", "additionalProperties": true,
                        "description": "{\"Full name\": \"Ada Lovelace\", \"Agree\": true, \"Plan\": \"Pro\"}",
                    ],
                    "flatten": ["type": "boolean", "default": false],
                    "output": ["type": "string", "description": "Default: “<name> filled.pdf” next to the input. Never overwritten."],
                ],
                "required": ["path"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"],
                    "fields": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "name": ["type": "string"], "type": ["type": "string"], "value": [:],
                                "choices": ["type": "array", "items": ["type": "string"]], "page": ["type": "integer"],
                                "read_only": ["type": "boolean"], "max_length": ["type": "integer"],
                            ],
                            "required": ["name", "type", "page"],
                        ],
                    ],
                    "filled": ["type": "array", "items": ["type": "string"]],
                    "problems": ["type": "array", "items": ["type": "object"]],
                    "output": ["type": "string"], "flattened": ["type": "boolean"], "duration_ms": ["type": "integer"],
                ],
                "required": ["path", "fields", "duration_ms"],
            ],
            readOnly: false, idempotent: false)
    ) { args, context in
        var values: [String: JSONValue] = [:]
        if let raw = args.values["values"], raw != .null {
            guard let object = raw.object else { throw ArgumentError("“values” must be an object of field name: value.") }
            values = object
        }
        return await Agent.pdfForm(
            try args.requiredString("path"), values: values, flatten: try args.bool("flatten") ?? false,
            output: try args.string("output"), context: context)
    }
}

extension Agent {
    static func pdfForm(
        _ path: String, values: [String: JSONValue] = [:], flatten: Bool = false, output: String? = nil, context: ToolContext
    ) async -> ToolOutput {
        let start = ContinuousClock.now
        do {
            let url = try existingFile(path, context: context)
            guard let document = PDFDocument(url: url) else {
                throw ConvertError(.corruptInput, "\(url.lastPathComponent) isn't a readable PDF.")
            }
            guard !document.isLocked else {
                throw ConvertError(
                    .encrypted, "\(url.lastPathComponent) is password-protected.", hint: "Unlock it first with folio_run pdf.unlock.")
            }
            let form = PDFForm(document)
            if values.isEmpty, !flatten {
                let fields = form.describe()
                return done(
                    ["path": .string(url.path), "fields": .array(fields)],
                    text: fields.isEmpty ? "No form fields." : "\(fields.count) fields", start: start)
            }
            let destination = try copyDestination(output, for: url, suffix: " filled", context: context)
            let (filled, problems) = form.fill(values)
            if flatten {
                guard form.flatten() else { throw ConvertError(.internal, "Couldn't flatten \(url.lastPathComponent).") }
            }
            guard let data = document.dataRepresentation() else { throw ConvertError(.internal, "Couldn't save the filled PDF.") }
            try writeNew(data, to: destination)
            let structured: [String: JSONValue] = [
                "path": .string(url.path), "output": .string(destination.path), "filled": .array(filled.map { .string($0) }),
                "problems": .array(problems), "flattened": .bool(flatten),
                "fields": .array(flatten ? [] : PDFForm(PDFDocument(url: destination) ?? document).describe()),
            ]
            var result = done(structured, text: "Filled \(filled.count) fields → \(destination.path)", start: start)
            result.failed = problems.count
            return result
        } catch {
            return .failure(Engine.wrap(error))
        }
    }
}

/// The widgets of one document, grouped by field name.
nonisolated struct PDFForm {
    let document: PDFDocument
    /// (page index, widget) in page order.
    let widgets: [(page: Int, widget: PDFAnnotation)]

    init(_ document: PDFDocument) {
        self.document = document
        var found: [(Int, PDFAnnotation)] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations where annotation.type == "Widget" {
                found.append((index, annotation))
            }
        }
        widgets = found
    }

    static func kind(_ widget: PDFAnnotation) -> String {
        switch widget.widgetFieldType {
        case .text: "text"
        case .choice: "choice"
        case .signature: "signature"
        case .button:
            switch widget.widgetControlType {
            case .checkBoxControl: "checkbox"
            case .radioButtonControl: "radio"
            default: "button"
            }
        default: "unknown"
        }
    }

    /// Field names in document order, each once.
    var names: [String] {
        var seen = Set<String>()
        return widgets.compactMap { $0.widget.fieldName }.filter { seen.insert($0).inserted }
    }

    func widgets(named name: String) -> [(page: Int, widget: PDFAnnotation)] { widgets.filter { $0.widget.fieldName == name } }

    /// The export name of a radio or checkbox widget's "on" state.
    static func onState(_ widget: PDFAnnotation) -> String { widget.buttonWidgetStateString }

    func describe() -> [JSONValue] {
        let radios = Self.rawRadioGroups(document)
        return names.map { name in
            let group = widgets(named: name)
            let first = group[0].widget
            let kind = Self.kind(first)
            var entry: [String: JSONValue] = [
                "name": .string(name), "type": .string(kind), "page": .int(Int64(group[0].page + 1)), "read_only": .bool(first.isReadOnly),
            ]
            switch kind {
            case "checkbox": entry["value"] = .bool(first.buttonWidgetState == .onState)
            case "radio" where radios[name] != nil:
                entry["choices"] = .array(radios[name]!.choices.map { .string($0) })
                entry["value"] = radios[name]!.value.map { .string($0) } ?? .null
            case "radio":
                entry["choices"] = .array(group.map { .string(Self.onState($0.widget)) })
                // A file PDFKit saved reads its on-states back as "Yes"; the field value /V is reliable.
                entry["value"] =
                    group.first { $0.widget.buttonWidgetState == .onState }.map { item in
                        let stored = item.widget.value(forAnnotationKey: .widgetValue) as? String
                        return .string(stored.flatMap { $0 == "Off" || $0.isEmpty ? nil : $0 } ?? Self.onState(item.widget))
                    } ?? .null
            case "choice":
                entry["choices"] = .array((first.choices ?? []).map { .string($0) })
                entry["value"] = first.widgetStringValue.map { .string($0) } ?? .null
            default:
                entry["value"] = first.widgetStringValue.map { .string($0) } ?? .null
                if first.maximumLength > 0 { entry["max_length"] = .int(Int64(first.maximumLength)) }
            }
            return .object(entry)
        }
    }

    /// Sets each value; returns the names filled and one problem per value that couldn't be.
    func fill(_ values: [String: JSONValue]) -> (filled: [String], problems: [JSONValue]) {
        var filled: [String] = []
        var problems: [JSONValue] = []
        func problem(_ name: String, _ message: String) { problems.append(["field": .string(name), "message": .string(message)]) }
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            let group = widgets(named: name)
            guard let first = group.first?.widget else {
                problem(name, "No field named “\(name)”. Fields: \(names.prefix(40).joined(separator: ", ")).")
                continue
            }
            if first.isReadOnly {
                problem(name, "The field is read-only.")
                continue
            }
            switch Self.kind(first) {
            case "checkbox":
                guard let on = value.bool ?? Self.truthy(value.string) else {
                    problem(name, "A checkbox takes true or false.")
                    continue
                }
                for item in group { item.widget.buttonWidgetState = on ? .onState : .offState }
            case "radio":
                guard let choice = value.string else {
                    problem(name, "A radio group takes one of: \(group.map { Self.onState($0.widget) }.joined(separator: ", ")).")
                    continue
                }
                guard group.contains(where: { Self.onState($0.widget) == choice }) else {
                    problem(name, "“\(choice)” isn't an option. Options: \(group.map { Self.onState($0.widget) }.joined(separator: ", ")).")
                    continue
                }
                for item in group {
                    let on = Self.onState(item.widget) == choice
                    item.widget.buttonWidgetState = on ? .onState : .offState
                    // PDFKit writes /AS /Off for radio kids whose on-state isn't "Yes"; a leading
                    // slash makes it write the name itself, so viewers show the selection.
                    item.widget.setValue(on ? "/" + choice : "/Off", forAnnotationKey: .appearanceState)
                    item.widget.setValue(choice, forAnnotationKey: .widgetValue)
                }
            case "choice":
                guard let choice = value.string else {
                    problem(name, "A choice field takes a string.")
                    continue
                }
                let options = first.choices ?? []
                if !options.isEmpty, !options.contains(choice) {
                    problem(name, "“\(choice)” isn't an option. Options: \(options.joined(separator: ", ")).")
                    continue
                }
                for item in group { item.widget.widgetStringValue = choice }
            case "text":
                let text: String
                switch value {
                case .string(let s): text = s
                case .int(let i): text = String(i)
                case .double(let d): text = String(d)
                case .bool(let b): text = b ? "Yes" : "No"
                case .null: text = ""
                default:
                    problem(name, "A text field takes a string.")
                    continue
                }
                if first.maximumLength > 0, text.count > first.maximumLength {
                    problem(name, "Longer than the field's \(first.maximumLength)-character limit.")
                    continue
                }
                for item in group { item.widget.widgetStringValue = text }
            default:
                problem(name, "Folio can't fill \(Self.kind(first)) fields.")
                continue
            }
            filled.append(name)
        }
        return (filled, problems)
    }

    /// Radio groups as the file stores them: PDFKit reads a saved group's on-states back as
    /// "Yes", so the export names and the selected one come from the raw /AP and /AS entries.
    static func rawRadioGroups(_ document: PDFDocument) -> [String: (choices: [String], value: String?)] {
        // The file itself: PDFKit's dataRepresentation() would re-save it with the same loss.
        guard let url = document.documentURL, let pdf = CGPDFDocument(url as CFURL) else { return [:] }
        var groups: [String: (choices: [String], value: String?)] = [:]
        func lookup(_ dict: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
            var out: CGPDFDictionaryRef?
            return CGPDFDictionaryGetDictionary(dict, key, &out) ? out : nil
        }
        func inherited(_ dict: CGPDFDictionaryRef, _ read: (CGPDFDictionaryRef) -> String?) -> String? {
            var current: CGPDFDictionaryRef? = dict
            for _ in 0..<8 {
                guard let d = current else { return nil }
                if let value = read(d) { return value }
                current = lookup(d, "Parent")
            }
            return nil
        }
        func name(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
            var out: UnsafePointer<CChar>?
            return CGPDFDictionaryGetName(dict, key, &out) ? out.map { String(cString: $0) } : nil
        }
        func text(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
            var out: CGPDFStringRef?
            guard CGPDFDictionaryGetString(dict, key, &out), let out else { return nil }
            return CGPDFStringCopyTextString(out) as String?
        }
        func flags(_ dict: CGPDFDictionaryRef) -> Int {
            var out: CGPDFInteger = 0
            return CGPDFDictionaryGetInteger(dict, "Ff", &out) ? out : 0
        }
        for index in 1...max(pdf.numberOfPages, 1) {
            guard let page = pdf.page(at: index)?.dictionary else { continue }
            var annots: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(page, "Annots", &annots), let annots else { continue }
            for i in 0..<CGPDFArrayGetCount(annots) {
                var widget: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(annots, i, &widget), let widget, name(widget, "Subtype") == "Widget",
                    inherited(widget, { name($0, "FT") }) == "Btn",
                    let field = inherited(widget, { text($0, "T") })
                else { continue }
                let isRadio = inherited(widget, { flags($0) & (1 << 15) != 0 ? "yes" : nil }) != nil
                guard isRadio else { continue }
                // Export names key the normal or down appearance dictionaries (PDFKit's own saves
                // can leave a single stream instead, so /AS is the fallback).
                var states: [String] = []
                if let appearance = lookup(widget, "AP") {
                    for key in ["N", "D"] {
                        guard let dict = lookup(appearance, key) else { continue }
                        CGPDFDictionaryApplyBlock(
                            dict,
                            { key, _, _ in
                                let state = String(cString: key)
                                if state != "Off", !states.contains(state) { states.append(state) }
                                return true
                            }, nil)
                    }
                }
                if let on = name(widget, "AS"), on != "Off", !states.contains(on) { states.append(on) }
                var group = groups[field] ?? ([], nil)
                group.choices += states.filter { !group.choices.contains($0) }
                if let on = name(widget, "AS"), on != "Off" { group.value = on }
                groups[field] = group
            }
        }
        return groups
    }

    static func truthy(_ text: String?) -> Bool? {
        switch text?.lowercased() {
        case "true", "yes", "on", "1", "x": true
        case "false", "no", "off", "0", "": false
        default: nil
        }
    }

    /// Replaces each page that has widgets with a copy whose fields are drawn into the content.
    func flatten() -> Bool {
        let pages = Set(widgets.map(\.page))
        for index in pages.sorted() {
            guard let page = document.page(at: index), let flat = Self.flattened(page) else { return false }
            document.removePage(at: index)
            document.insert(flat, at: index)
        }
        return true
    }

    static func flattened(_ page: PDFPage) -> PDFPage? {
        var box = page.bounds(for: .mediaBox)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return nil }
        context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &box, length: MemoryLayout<CGRect>.size)] as CFDictionary)
        if let ref = page.pageRef { context.drawPDFPage(ref) }
        let keep = page.annotations.filter { $0.type != "Widget" }
        for annotation in page.annotations where !keep.contains(annotation) && annotation.shouldDisplay {
            context.saveGState()
            annotation.draw(with: .mediaBox, in: context)
            context.restoreGState()
        }
        context.endPDFPage()
        context.closePDF()
        guard let flat = PDFDocument(data: data as Data)?.page(at: 0) else { return nil }
        flat.rotation = page.rotation
        for annotation in keep { flat.addAnnotation(annotation.copy() as? PDFAnnotation ?? annotation) }
        return flat
    }
}
