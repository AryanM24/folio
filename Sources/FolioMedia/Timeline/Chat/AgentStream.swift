import Foundation

/// What a CLI's output means for the transcript.
nonisolated enum AgentEvent: Equatable, Sendable {
    /// The id to resume this conversation with.
    case session(String)
    case text(String)
    case thinking(String)
    case toolCall(id: String, name: String, input: String)
    case toolResult(id: String, text: String, isError: Bool)
    /// The turn is over. `text` is the final answer where the tool repeats it.
    case finished(isError: Bool, text: String?)
    case failure(String)
}

/// Reads one line of `claude -p --output-format stream-json` or `codex exec --json` output at a
/// time. Unknown lines and event types are skipped (the formats grow), never an error.
nonisolated struct AgentStreamParser {
    let cli: AgentCLI
    /// Codex announces a tool call when it starts and again when it ends; only the first is a call.
    private var announced: Set<String> = []

    init(cli: AgentCLI) { self.cli = cli }

    mutating func parse(_ line: String) -> [AgentEvent] {
        guard let data = line.data(using: .utf8), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return []
        }
        switch cli {
        case .claude: return claude(object)
        case .codex: return codex(object)
        }
    }

    // MARK: Claude Code

    private func claude(_ o: [String: Any]) -> [AgentEvent] {
        switch o["type"] as? String {
        case "system":
            guard o["subtype"] as? String == "init", let id = o["session_id"] as? String else { return [] }
            return [.session(id)]
        case "assistant":
            let blocks = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { block in
                switch block["type"] as? String {
                case "text": (block["text"] as? String).flatMap { $0.isEmpty ? nil : .text($0) }
                case "thinking": (block["thinking"] as? String).flatMap { $0.isEmpty ? nil : .thinking($0) }
                case "tool_use":
                    .toolCall(
                        id: block["id"] as? String ?? "", name: Self.shortName(block["name"] as? String ?? "tool"),
                        input: Self.compact(block["input"]))
                default: nil
                }
            }
        case "user":
            let content = (o["message"] as? [String: Any])?["content"]
            guard let blocks = content as? [[String: Any]] else { return [] }
            return blocks.compactMap { block in
                guard block["type"] as? String == "tool_result" else { return nil }
                return .toolResult(
                    id: block["tool_use_id"] as? String ?? "", text: Self.flatten(block["content"]),
                    isError: block["is_error"] as? Bool ?? false)
            }
        case "result":
            var events: [AgentEvent] = []
            if let id = o["session_id"] as? String { events.append(.session(id)) }
            let failed = o["is_error"] as? Bool ?? (o["subtype"] as? String).map { $0 != "success" } ?? false
            events.append(.finished(isError: failed, text: o["result"] as? String))
            return events
        default:
            return []
        }
    }

    // MARK: Codex

    private mutating func codex(_ o: [String: Any]) -> [AgentEvent] {
        switch o["type"] as? String {
        case "thread.started":
            return (o["thread_id"] as? String).map { [.session($0)] } ?? []
        case "item.started", "item.updated", "item.completed":
            guard let item = o["item"] as? [String: Any] else { return [] }
            return codexItem(item, done: o["type"] as? String == "item.completed")
        case "turn.completed":
            return [.finished(isError: false, text: nil)]
        case "turn.failed":
            let message = ((o["error"] as? [String: Any])?["message"] as? String) ?? "The turn failed."
            return [.failure(message), .finished(isError: true, text: nil)]
        case "error":
            return [.failure(o["message"] as? String ?? "The agent reported an error.")]
        default:
            return []
        }
    }

    private mutating func codexItem(_ item: [String: Any], done: Bool) -> [AgentEvent] {
        let id = item["id"] as? String ?? UUID().uuidString
        switch item["type"] as? String {
        case "agent_message":
            guard done, let text = item["text"] as? String, !text.isEmpty else { return [] }
            return [.text(text)]
        case "reasoning":
            guard done, let text = item["text"] as? String, !text.isEmpty else { return [] }
            return [.thinking(text)]
        case "mcp_tool_call":
            let name = item["tool"] as? String ?? "tool"
            var events: [AgentEvent] = []
            if announced.insert(id).inserted { events.append(.toolCall(id: id, name: name, input: Self.compact(item["arguments"]))) }
            if done {
                let failed = item["status"] as? String == "failed" || item["error"] != nil
                let text =
                    failed ? Self.flatten(item["error"]) : Self.flatten((item["result"] as? [String: Any])?["content"] ?? item["result"])
                events.append(.toolResult(id: id, text: text, isError: failed))
            }
            return events
        case "command_execution":
            var events: [AgentEvent] = []
            if announced.insert(id).inserted { events.append(.toolCall(id: id, name: "shell", input: item["command"] as? String ?? "")) }
            if done {
                let code = item["exit_code"] as? Int ?? 0
                events.append(.toolResult(id: id, text: item["aggregated_output"] as? String ?? "", isError: code != 0))
            }
            return events
        default:
            return []
        }
    }

    // MARK: Text

    /// `mcp__folio__folio_video_edit` shows as `folio_video_edit`.
    static func shortName(_ name: String) -> String {
        name.hasPrefix("mcp__") ? name.components(separatedBy: "__").last ?? name : name
    }

    /// One line of JSON for a tool's input, cut at `limit` characters.
    static func compact(_ value: Any?, limit: Int = 600) -> String {
        guard let value, !(value is NSNull) else { return "" }
        let text: String
        if let s = value as? String {
            text = s
        } else if JSONSerialization.isValidJSONObject(value),
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        {
            text = String(decoding: data, as: UTF8.self)
        } else {
            text = "\(value)"
        }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// A tool result's text: a string, or a list of `{type: text, text}` blocks (pictures are skipped).
    static func flatten(_ value: Any?, limit: Int = 4000) -> String {
        var text = ""
        if let s = value as? String {
            text = s
        } else if let blocks = value as? [[String: Any]] {
            text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        } else if let o = value as? [String: Any], let s = o["message"] as? String ?? o["text"] as? String {
            text = s
        }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
