import FolioKit
import Foundation

/// Several text clips at once, and changing one afterwards (`title` adds a single one).
nonisolated extension VideoOps {
    static let maxTextsPerOp = 200

    static let textStyleKeys: Set<String> = [
        "font", "weight", "size", "color", "alignment", "letter_spacing", "tracking", "line_spacing", "stroke", "shadow", "box", "gradient",
    ]

    /// Where a text sits vertically, as a canvas offset from the centre (y down).
    static func placement(_ name: String, _ a: AgentArgs) throws -> Double {
        switch name {
        case "top": return -0.38
        case "upper_third": return -0.28
        case "center": return 0
        case "lower_third": return 0.28
        case "bottom": return 0.38
        default: throw a.fail("“placement” is top, upper_third, center, lower_third or bottom (or give “position”).")
        }
    }

    private static func checkedStyle(_ a: AgentArgs, _ style: inout TextStyle) throws {
        guard let s = try a.object("style") else { return }
        try s.only(textStyleKeys)
        try textStyle(s, &style)
    }

    static let textOps: [String: OpHandler] = [
        "add_texts": OpHandler(keys: ["texts", "style", "track", "animation_in", "animation_out", "animation_s"]) { a, p, _ in
            guard let entries = try a.array("texts"), !entries.isEmpty, entries.count <= maxTextsPerOp else {
                throw a.fail("“texts” is a list of 1 to \(maxTextsPerOp) objects {text, at, duration, …}.")
            }
            var shared: [String: Any] = [:]
            for key in ["style", "track", "animation_in", "animation_out", "animation_s"] where a.has(key) { shared[key] = a.values[key] }
            var clips: [String] = []
            for (n, entry) in entries.enumerated() {
                guard var o = entry as? [String: Any] else { throw a.fail("texts[\(n)] must be an object.") }
                let e = AgentArgs(o, context: a.context + " › texts[\(n)]")
                try e.only([
                    "text", "at", "duration", "track", "style", "animation_in", "animation_out", "animation_s", "position", "placement",
                    "background",
                ])
                // The shared style is the base; the entry's own keys change it.
                if var base = shared["style"] as? [String: Any] {
                    for (k, v) in (o["style"] as? [String: Any]) ?? [:] { base[k] = v }
                    o["style"] = base
                }
                for (k, v) in shared where k != "style" && o[k] == nil { o[k] = v }
                if let name = try e.string("placement") {
                    guard o["position"] == nil else { throw e.fail("Give “placement” or “position”, not both.") }
                    o["position"] = [0.0, try placement(name, e)]
                    o["placement"] = nil
                }
                let full = AgentArgs(o, context: e.context)
                try full.object("style")?.only(textStyleKeys)
                clips.append(try title(full, &p)["clip"] as? String ?? "")
            }
            return ["clips": clips]
        },
        "update_text": OpHandler(keys: [
            "clip", "clips", "track", "text", "style", "animation_in", "animation_out", "animation_s", "position", "placement",
            "background",
        ]) { a, p, _ in
            let ids = try clipIDs(a, in: p)
            let animationLength = try a.time("animation_s").map { p.snap($0) }
            var changed = 0
            for id in ids {
                guard let clip = p.clip(id), case .title = clip.content else {
                    if a.has("track") && !a.has("clip") && !a.has("clips") { continue }
                    throw a.fail("Clip \(id) isn't a text clip.")
                }
                try update(id, in: &p) { clip in
                    guard case .title(var t) = clip.content else { return }
                    if let text = try a.string("text") { t.text = text }
                    try checkedStyle(a, &t.style)
                    if let i = try a.choice("animation_in", TitleAnimation.self) { t.animationIn = i }
                    if let o = try a.choice("animation_out", TitleAnimation.self) { t.animationOut = o }
                    if let d = animationLength { t.animationDuration = d }
                    clip.content = .title(t)
                    if let pos = try a.numbers("position") {
                        guard pos.count == 2 else { throw a.fail("“position” is [x, y] in canvas fractions from the centre.") }
                        clip.transform.position.setConstant(Vec2(x: pos[0], y: pos[1]))
                    } else if let name = try a.string("placement") {
                        clip.transform.position.setConstant(Vec2(x: clip.transform.position.value.x, y: try placement(name, a)))
                    }
                    if a.values["background"] is NSNull {
                        clip.transform.backdrop = nil
                    } else if let bg = try a.color("background") {
                        clip.transform.backdrop = .color(bg)
                    }
                }
                changed += 1
            }
            return ["clips": changed]
        },
    ]
}
