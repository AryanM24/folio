import FolioConvert
import Foundation
import JavaScriptCore

// Two ways for an agent to do a lot in one round trip, so intermediate results never pass
// through its context:
//
// - `folio_batch`: up to 200 tool calls in one request, run in parallel, results in order.
// - `folio_script`: the agent writes TypeScript (or JavaScript) against a typed `folio.*`
//   API; it runs here in JavaScriptCore and only its return value goes back. Loops,
//   filtering and branching happen on the Mac, not in the model.
//
// The script sandbox has no file, network or process access of its own: the only way out is
// Folio's tools, which apply the same allowed-folder rules as any other call.

extension MCPTools {
    static let batch = MCPTool(
        name: "folio_batch",
        definition: definition(
            "folio_batch", title: "Run many Folio tool calls at once",
            description:
                "Use instead of making many separate tool calls. Runs up to 200 Folio tool calls in one request, several at a time, and returns every result in order: [{tool, ok, result | error, duration_ms}]. One failure doesn't stop the others unless stop_on_error is true. Use it for the same tool over many files (inspect 80 PDFs, read 30 sheets) or a fixed list of independent steps. For loops, filtering or steps that depend on earlier results, use folio_script instead.",
            input: [
                "type": "object",
                "properties": [
                    "calls": [
                        "type": "array", "minItems": 1, "maxItems": .int(Int64(CodeMode.maxCalls)),
                        "items": [
                            "type": "object",
                            "properties": [
                                "tool": [
                                    "type": "string",
                                    "description": "A Folio tool name, e.g. folio_inspect (the folio_ prefix is optional).",
                                ],
                                "arguments": ["type": "object"],
                            ],
                            "required": ["tool"],
                        ],
                    ],
                    "concurrency": ["type": "integer", "minimum": 1, "maximum": 8, "default": 4],
                    "stop_on_error": ["type": "boolean", "default": false],
                ],
                "required": ["calls"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "results": ["type": "array"], "ok": ["type": "integer"], "failed": ["type": "integer"],
                    "skipped": ["type": "integer"], "duration_ms": ["type": "integer"],
                ],
            ],
            readOnly: false, idempotent: false)
    ) { arguments, context in
        let calls = try CodeMode.parseCalls(arguments.values["calls"])
        let concurrency = try arguments.int("concurrency", in: 1...8) ?? 4
        let stop = try arguments.bool("stop_on_error") ?? false
        let start = ContinuousClock.now
        let results = await CodeMode.runAll(calls, concurrency: concurrency, stopOnError: stop, context: context)
        let ok = results.count { $0["ok"]?.bool == true }
        let skipped = results.count { $0["skipped"]?.bool == true }
        let failed = results.count - ok - skipped
        let ms = Agent.milliseconds(since: start)
        return ToolOutput(
            structured: [
                "results": .array(results), "ok": .int(Int64(ok)), "failed": .int(Int64(failed)), "skipped": .int(Int64(skipped)),
                "duration_ms": .int(Int64(ms)),
            ],
            text: "\(results.count) calls in \(ms) ms: \(ok) ok, \(failed) failed" + (skipped > 0 ? ", \(skipped) skipped" : "") + ".",
            image: nil, isError: ok == 0, ok: ok, failed: failed)
    }

    static let script = MCPTool(
        name: "folio_script",
        definition: definition(
            "folio_script", title: "Run a TypeScript script against Folio",
            description: """
                Use instead of many tool calls when the work needs loops, filtering or steps that depend on earlier results. \
                Write TypeScript or JavaScript; it runs on this Mac with the API below, and only what the script returns comes \
                back, so big intermediate results never fill your context. Folio calls are synchronous (await is allowed but not \
                needed). A failed call throws an Error with .folio holding the details. folio.batch runs calls in parallel. \
                console.log output comes back as logs. There is no fs, fetch, require or setTimeout: Folio's tools are the only \
                way to touch files, under the same allowed folders. Return plain JSON (under 256 KB).

                Example: const out = []; for (const f of folio.find({paths: ["~/Invoices"], extensions: ["xlsx"]}).files) { \
                const s = folio.sheet({path: f.path, header: true}); out.push({file: f.path, total: \
                s.records.reduce((t: number, r: any) => t + (r.Amount ?? 0), 0)}) } return out;

                \(CodeMode.typeScriptAPI())
                """,
            input: [
                "type": "object",
                "properties": [
                    "code": ["type": "string", "description": "The script body. Use return to send back a result."],
                    "timeout_s": ["type": "integer", "minimum": 1, "maximum": 3600, "default": 600],
                ],
                "required": ["code"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "result": [:], "logs": ["type": "array", "items": ["type": "string"]], "calls": ["type": "integer"],
                    "duration_ms": ["type": "integer"], "error": errorSchema,
                ],
            ],
            readOnly: false, idempotent: false)
    ) { arguments, context in
        let code = try arguments.requiredString("code")
        let timeout = try arguments.int("timeout_s", in: 1...3600) ?? 600
        return await CodeMode.runScript(code, timeout: .seconds(timeout), context: context)
    }
}

nonisolated enum CodeMode {
    static let maxCalls = 200
    static let maxResultBytes = 256 * 1024
    static let maxLogLines = 200

    // MARK: Batch

    static func parseCalls(_ value: JSONValue?) throws -> [(name: String, arguments: [String: JSONValue])] {
        guard let items = value?.array, !items.isEmpty else { throw ArgumentError("“calls” needs at least one call.") }
        guard items.count <= maxCalls else { throw ArgumentError("At most \(maxCalls) calls per batch.") }
        return try items.enumerated().map { index, item in
            guard let name = item["tool"]?.string, !name.isEmpty else { throw ArgumentError("Call \(index + 1) has no “tool”.") }
            guard item["arguments"] == nil || item["arguments"]?.object != nil else {
                throw ArgumentError("Call \(index + 1)'s “arguments” must be an object.")
            }
            return (name, item["arguments"]?.object ?? [:])
        }
    }

    static func tool(named name: String) -> MCPTool? {
        let full = name.hasPrefix("folio_") ? name : "folio_" + name
        return MCPTools.callable.first { $0.name == full }
    }

    /// One call as `{tool, ok, result | error, duration_ms}`. Never throws: errors are data here.
    static func run(_ name: String, _ arguments: [String: JSONValue], context: ToolContext) async -> JSONValue {
        let start = ContinuousClock.now
        guard let tool = tool(named: name) else {
            return [
                "tool": .string(name), "ok": false,
                "error": ["code": "unknown_tool", "message": .string("There's no Folio tool called \(name).")],
            ]
        }
        let output: ToolOutput
        do {
            output = try await tool.call(Arguments(arguments), context)
        } catch let error as ArgumentError {
            output = .failure(ConvertError(.unsupportedInput, error.message, hint: "Check the arguments against the tool's inputSchema."))
        } catch {
            output = .failure(Engine.wrap(error))
        }
        var entry: [String: JSONValue] = [
            "tool": .string(tool.name), "ok": .bool(!output.isError), "duration_ms": .int(Int64(Agent.milliseconds(since: start))),
        ]
        if output.isError {
            entry["error"] = output.structured["error"] ?? ["message": .string(output.text)]
        } else {
            entry["result"] = output.structured
        }
        // Images stay out of batch and script results; folio_preview on its own returns them.
        if let image = output.image { entry["image_bytes"] = .int(Int64(image.count)) }
        return .object(entry)
    }

    /// Runs `calls` at most `concurrency` at a time and returns results in the original order.
    static func runAll(
        _ calls: [(name: String, arguments: [String: JSONValue])], concurrency: Int, stopOnError: Bool, context: ToolContext
    ) async -> [JSONValue] {
        var results = [JSONValue?](repeating: nil, count: calls.count)
        var stopped = false
        await withTaskGroup(of: (Int, JSONValue).self) { group in
            var next = 0
            func launch() {
                let index = next
                next += 1
                let call = calls[index]
                group.addTask { (index, await run(call.name, call.arguments, context: context)) }
            }
            while next < min(concurrency, calls.count) { launch() }
            for await (index, result) in group {
                results[index] = result
                if stopOnError, result["ok"]?.bool == false { stopped = true }
                if !stopped, !Task.isCancelled, next < calls.count { launch() }
            }
        }
        return results.enumerated().map { index, result in
            result ?? ["tool": .string(calls[index].name), "ok": false, "skipped": true]
        }
    }

    // MARK: Script

    /// Runs a script on its own thread (JavaScriptCore blocks while Folio tools work) and
    /// stops it when the timeout passes or the MCP request is cancelled.
    static func runScript(_ code: String, timeout: Duration, context: ToolContext) async -> ToolOutput {
        let control = ScriptControl()
        let javascript = TypeStripper.strip(code)
        let watchdog = Task {
            try? await Task.sleep(for: timeout)
            control.cancel(reason: "The script ran longer than its \(timeout.components.seconds) s timeout.")
        }
        defer { watchdog.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let thread = Thread {
                    continuation.resume(returning: ScriptRunner(control: control, context: context).run(javascript))
                }
                thread.stackSize = 16 << 20
                thread.qualityOfService = .userInitiated
                thread.start()
            }
        } onCancel: {
            control.cancel(reason: "The request was cancelled.")
        }
    }

    /// The `folio` API as TypeScript declarations, generated from the tools' input schemas.
    static func typeScriptAPI() -> String {
        var lines = ["declare const folio: {"]
        for tool in MCPTools.callable {
            let schema = tool.definition["inputSchema"] ?? [:]
            let title = tool.definition["title"]?.string ?? tool.name
            lines.append("  /** \(title) */ \(helperName(tool.name))(args: \(typeScript(schema, depth: 0))): any;")
        }
        lines += [
            "  call(tool: string, args?: object): any;",
            "  batch(calls: ({ tool: string; arguments?: object } | [string, object?])[], options?: { concurrency?: number; stop_on_error?: boolean }): { tool: string; ok: boolean; result?: any; error?: any }[];",
            "};",
        ]
        return lines.joined(separator: "\n")
    }

    /// `folio_make_pdf` → `makePdf`, `folio_video_render` → `videoRender`.
    static func helperName(_ tool: String) -> String {
        let parts = tool.dropFirst("folio_".count).split(separator: "_")
        return (parts.first.map(String.init) ?? "") + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    private static func typeScript(_ schema: JSONValue, depth: Int) -> String {
        if let values = schema["enum"]?.array {
            return values.map { $0.string.map { "\"\($0)\"" } ?? $0.encoded }.joined(separator: " | ")
        }
        switch schema["type"]?.string {
        case "string": return "string"
        case "integer", "number": return "number"
        case "boolean": return "boolean"
        case "array":
            let item = typeScript(schema["items"] ?? [:], depth: depth + 1)
            return item.contains(" ") && !item.hasPrefix("{") ? "(\(item))[]" : "\(item)[]"
        case "object":
            guard depth < 2, let properties = schema["properties"]?.object, !properties.isEmpty else { return "Record<string, any>" }
            let required = Set(schema["required"]?.array?.compactMap(\.string) ?? [])
            let fields = properties.keys.sorted().map { key in
                "\(key)\(required.contains(key) ? "" : "?"): \(typeScript(properties[key]!, depth: depth + 1))"
            }
            return "{ " + fields.joined(separator: "; ") + " }"
        default: return "any"
        }
    }
}

/// Shared between the request's task and the script's thread: the cancel switch and the
/// tool calls in flight, so stopping a script also stops a render it started.
private nonisolated final class ScriptControl: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: String?
    private var inFlight: [UUID: Task<JSONValue, Never>] = [:]

    var cancelReason: String? { lock.withLock { reason } }

    func cancel(reason text: String) {
        let tasks = lock.withLock {
            if reason == nil { reason = text }
            return Array(inFlight.values)
        }
        tasks.forEach { $0.cancel() }
    }

    /// Runs `work` as a task the script can be cancelled out of, blocking this (non-pool) thread.
    func block(_ work: @escaping @Sendable () async -> JSONValue) -> JSONValue {
        let id = UUID()
        let semaphore = DispatchSemaphore(value: 0)
        let box = Box()
        let task = Task {
            let value = await work()
            box.value = value
            semaphore.signal()
            return value
        }
        let alreadyCancelled = lock.withLock {
            inFlight[id] = task
            return reason != nil
        }
        if alreadyCancelled { task.cancel() }
        semaphore.wait()
        lock.withLock { inFlight[id] = nil }
        return box.value ?? .null
    }

    private final class Box: @unchecked Sendable { var value: JSONValue? }
}

/// One script run: a fresh JavaScriptCore context with the `folio` API, on the calling thread.
private nonisolated final class ScriptRunner {
    let control: ScriptControl
    let context: ToolContext
    var logs: [String] = []
    var calls = 0
    var finished: Result<String, ScriptFailure>?

    struct ScriptFailure: Error { let message: String }

    init(control: ScriptControl, context: ToolContext) {
        self.control = control
        self.context = context
    }

    func run(_ javascript: String) -> ToolOutput {
        let start = ContinuousClock.now
        guard let js = JSContext() else { return failure("JavaScriptCore isn't available.", start: start) }
        Self.limitCPU(js)
        var thrown: String?
        js.exceptionHandler = { _, exception in
            let message = exception?.objectForKeyedSubscript("message")?.toString() ?? exception?.toString() ?? "error"
            let line = exception?.objectForKeyedSubscript("line")?.toInt32() ?? 0
            thrown = line > 0 ? "\(message) (line \(line))" : message
        }
        install(js)
        js.evaluateScript(Self.prelude)
        js.evaluateScript(
            "(async () => {\n\(javascript)\n})().then(v => __finish(JSON.stringify(v === undefined ? null : v)), e => __fail(e && e.message ? e.message + (e.folio ? ' ' + JSON.stringify(e.folio) : '') : String(e)));"
        )
        if let reason = control.cancelReason { return failure(reason, start: start) }
        switch finished {
        case .success(let json)?:
            guard json.utf8.count <= CodeMode.maxResultBytes else {
                return failure(
                    "The script returned \(json.utf8.count / 1024) KB; return less than 256 KB (summarize in the script).", start: start)
            }
            let result = JSONValue(parsing: json) ?? .null
            let ms = Agent.milliseconds(since: start)
            return ToolOutput(
                structured: [
                    "result": result, "logs": .array(logs.map(JSONValue.string)), "calls": .int(Int64(calls)),
                    "duration_ms": .int(Int64(ms)),
                ],
                text: "Script finished: \(calls) Folio call\(calls == 1 ? "" : "s") in \(ms) ms.", image: nil, isError: false, ok: 1,
                failed: 0)
        case .failure(let error)?:
            return failure(error.message, start: start)
        case nil:
            if let thrown {
                let hint =
                    thrown.contains("SyntaxError") || thrown.lowercased().contains("unexpected")
                    ? " If this is TypeScript-only syntax (enum, namespace, decorators, class field types), write it as plain JavaScript."
                    : ""
                return failure(thrown + hint, start: start)
            }
            return failure(
                "The script didn't finish. Folio calls are synchronous; there are no timers or other async sources to wait for.",
                start: start)
        }
    }

    private func failure(_ message: String, start: ContinuousClock.Instant) -> ToolOutput {
        ToolOutput(
            structured: [
                "error": ["code": "script_error", "message": .string(message)], "logs": .array(logs.map(JSONValue.string)),
                "calls": .int(Int64(calls)), "duration_ms": .int(Int64(Agent.milliseconds(since: start))),
            ],
            text: "Script failed: \(message)", image: nil, isError: true, ok: 0, failed: 1)
    }

    private func install(_ js: JSContext) {
        let call: @convention(block) (String, String) -> String = { [unowned self] name, arguments in
            if let reason = control.cancelReason { return Self.error("cancelled", reason) }
            calls += 1
            let parsed = JSONValue(parsing: arguments)?.object ?? [:]
            let context = self.context
            return control.block { await CodeMode.run(name, parsed, context: context) }.encoded
        }
        let batch: @convention(block) (String, String) -> String = { [unowned self] callsJSON, optionsJSON in
            if let reason = control.cancelReason { return Self.error("cancelled", reason) }
            let list: [(name: String, arguments: [String: JSONValue])]
            do { list = try CodeMode.parseCalls(JSONValue(parsing: callsJSON)) } catch let error as ArgumentError {
                return Self.error("bad_batch", error.message)
            } catch { return Self.error("bad_batch", "\(error)") }
            calls += list.count
            let options = JSONValue(parsing: optionsJSON)
            let concurrency = min(max(options?["concurrency"]?.int ?? 4, 1), 8)
            let stop = options?["stop_on_error"]?.bool ?? false
            let context = self.context
            return control.block {
                .array(await CodeMode.runAll(list, concurrency: concurrency, stopOnError: stop, context: context))
            }.encoded
        }
        let log: @convention(block) (String) -> Void = { [unowned self] line in
            if logs.count < CodeMode.maxLogLines { logs.append(String(line.prefix(2000))) }
        }
        let finish: @convention(block) (String) -> Void = { [unowned self] json in finished = .success(json) }
        let fail: @convention(block) (String) -> Void = { [unowned self] message in finished = .failure(ScriptFailure(message: message)) }
        js.setObject(call, forKeyedSubscript: "__folioCall" as NSString)
        js.setObject(batch, forKeyedSubscript: "__folioBatch" as NSString)
        js.setObject(log, forKeyedSubscript: "__log" as NSString)
        js.setObject(finish, forKeyedSubscript: "__finish" as NSString)
        js.setObject(fail, forKeyedSubscript: "__fail" as NSString)
        let helpers = MCPTools.callable.map { [CodeMode.helperName($0.name), $0.name] }
        js.setObject(helpers, forKeyedSubscript: "__helpers" as NSString)
    }

    private static func error(_ code: String, _ message: String) -> String {
        (["ok": false, "error": ["code": .string(code), "message": .string(message)]] as JSONValue).encoded
    }

    private static let prelude = """
        const folio = {
          call(tool, args) {
            const r = JSON.parse(__folioCall(String(tool), JSON.stringify(args ?? {})));
            if (!r.ok) { const e = new Error((r.error && r.error.message) || ('Folio call failed: ' + tool)); e.folio = r.error; throw e; }
            return r.result;
          },
          batch(calls, options) {
            const list = calls.map(c => Array.isArray(c) ? { tool: c[0], arguments: c[1] ?? {} } : c);
            const r = JSON.parse(__folioBatch(JSON.stringify(list), JSON.stringify(options ?? {})));
            if (!Array.isArray(r)) { const e = new Error((r.error && r.error.message) || 'Bad batch'); e.folio = r.error; throw e; }
            return r;
          },
        };
        for (const [helper, tool] of __helpers) folio[helper] = (args) => folio.call(tool, args);
        const __show = (v) => typeof v === 'string' ? v : (() => { try { return JSON.stringify(v); } catch { return String(v); } })();
        const console = { log: (...a) => __log(a.map(__show).join(' ')) };
        console.info = console.warn = console.error = console.debug = console.log;
        """

    /// Stops runaway JavaScript (an endless loop) after 120 s of CPU. Time spent waiting for
    /// Folio tools doesn't count. The API is JavaScriptCore's long-standing C entry point,
    /// looked up at run time; without it, scripts still stop at their wall-clock timeout
    /// between tool calls.
    private static func limitCPU(_ js: JSContext) {
        typealias Terminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
        typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, Terminate?, UnsafeMutableRawPointer?) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return }
        let setLimit = unsafeBitCast(symbol, to: SetLimit.self)
        let terminate: Terminate = { _, _ in true }
        setLimit(JSContextGetGroup(js.jsGlobalContextRef), 120, terminate, nil)
    }
}
