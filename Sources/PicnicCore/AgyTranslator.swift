import Foundation

/// Runs ACP JSON-RPC 2.0 over stdio for Antigravity CLI (`agy acp`).
struct AgyTranslator {
    private let executable: URL?
    private let timeout: Duration
    private let settings: TranslationSettings
    private let readingOrder: ReadingOrder

    init(executable: URL?, timeout: Duration, settings: TranslationSettings, readingOrder: ReadingOrder) {
        self.executable = executable
        self.timeout = timeout
        self.settings = settings
        self.readingOrder = readingOrder
    }

    func availableModels() async throws -> [ModelOption] {
        try await withSession { _, _, session in
            let models = Self.extractModels(session)
            guard !models.isEmpty else { throw TranslationError.model }
            return models
        }
    }

    func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        try await withSession { channel, id, session in
            try await configure(channel: channel, id: id, session: session)
            try Task.checkCancellation()
            return try await prompt(channel: channel, id: id, png: png, region: region, onLine: onLine)
        }
    }

    private func withSession<T>(_ body: (ACPChannel, String, JSONObject) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard let executable else { throw TranslationError.launch }
        let argv = try settings.arguments(for: .agy)
        return try await ProcessStream.withIsolatedDirectory { folder in
            let stream = try ProcessStream(executable, arguments: argv, cwd: folder, timeout: timeout)
            let channel = ACPChannel(stream: stream)
            defer { channel.close() }
            let hello = try await channel.request(1, "initialize", [
                "protocolVersion": 1,
                "clientCapabilities": JSONObject(),
                "clientInfo": ["name": "picnic", "version": ProcessStream.appVersion()]
            ])
            let capabilities = hello["agentCapabilities"] as? JSONObject
            let promptCaps = capabilities?["promptCapabilities"] as? JSONObject
            guard hello["protocolVersion"] as? Int == 1, promptCaps?["image"] as? Bool == true
            else { throw TranslationError.incompatible }

            let session = try await channel.request(2, "session/new", ["cwd": folder.path, "mcpServers": []])
            guard let id = session["sessionId"] as? String, !id.isEmpty else { throw TranslationError.protocolError }
            return try await body(channel, id, session)
        }
    }

    private static func values(_ option: JSONObject?) -> [String] {
        let items = option?["options"] as? [JSONObject] ?? []
        return items.compactMap { item in
            let value = (item["value"] as? String) ?? (item["id"] as? String)
            return value.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private static func reported(_ option: JSONObject?) -> Set<String> {
        var result = Set(values(option))
        if let current = option?["currentValue"] as? String, !current.isEmpty { result.insert(current) }
        return result
    }

    private static func extractModels(_ session: JSONObject) -> [ModelOption] {
        let options = session["configOptions"] as? [JSONObject] ?? []
        let model = options.first { $0["id"] as? String == "model" }
        let families = reported(model)
        let levels = reported(options.first { $0["id"] as? String == "thought_level" })

        // Join actual full IDs to both ACP selectors. Never infer levels from a suffix alone.
        let models = session["models"] as? JSONObject
        let list = models?["availableModels"] as? [JSONObject] ?? []
        var seen = Set<String>()
        let entries = list.compactMap { item -> ModelOption? in
            guard let id = item["modelId"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let matches = families.filter { family in levels.contains { family + "-" + $0 == id } }
            let family = !families.contains(id) && matches.count == 1 ? matches.first : nil
            return ModelOption(id: id, displayName: item["name"] as? String, agyFamily: family)
        }
        return entries.isEmpty ? values(model).map { ModelOption(id: $0) } : entries
    }

    /// agy acp exposes family and thinking level separately. Changing family
    /// can reset the level, so re-read both values from the last acknowledgement.
    /// An empty model ID keeps the model and level the session started with.
    private func configure(channel: ACPChannel, id: String, session: JSONObject) async throws {
        let config = settings.agy
        let modelID = config.trimmedModelID
        guard !modelID.isEmpty else { return }
        guard let entry = Self.extractModels(session).first(where: { $0.id == modelID })
        else { throw TranslationError.model }

        var options = session["configOptions"] as? [JSONObject] ?? []
        func option(_ key: String) -> JSONObject? {
            options.first { $0["id"] as? String == key }
        }
        func current(_ key: String) -> String? {
            option(key)?["currentValue"] as? String
        }
        func select(_ key: String, _ value: String, requestID: Int) async throws {
            if current(key) == value { return }
            let result = try await channel.request(requestID, "session/set_config_option",
                                                   ["sessionId": id, "configId": key, "value": value])
            guard let updated = result["configOptions"] as? [JSONObject] else { throw TranslationError.model }
            options = updated
            guard current(key) == value else { throw TranslationError.model }
        }

        // The starting family may not offer a level that another family exposes. Only
        // try a unique advertised family, then check its updated selector before sending.
        let models = Self.reported(option("model"))
        var family = entry.agyFamily ?? entry.id
        if !models.contains(family), !Self.values(option("model")).isEmpty {
            let candidates = models.filter { modelID.hasPrefix($0 + "-") }
            guard candidates.count == 1, let candidate = candidates.first else { throw TranslationError.model }
            family = candidate
        }
        try await select("model", family, requestID: 3)
        if family != modelID {
            let levels = Self.reported(option("thought_level"))
            guard let level = levels.first(where: { family + "-" + $0 == modelID })
            else { throw TranslationError.model }
            try await select("thought_level", level, requestID: 4)
        }
        guard current("model") == family else { throw TranslationError.model }
    }

    private func prompt(channel: ACPChannel, id: String, png: Data, region: Region,
                        onLine: @Sendable (Line) async -> Void) async throws -> Page {
        let blocks: [JSONObject] = [
            ["type": "text", "text": region.instruction(order: readingOrder)],
            ["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()]
        ]
        var decoder = LineDecoder(region: region)
        let result = try await channel.request(5, "session/prompt", ["sessionId": id, "prompt": blocks]) { chunk in
            var ready = [Line]()
            try decoder.append(chunk) { ready.append($0) }
            for line in ready {
                try Task.checkCancellation()
                await onLine(line)
            }
        }
        try Task.checkCancellation()
        guard result["stopReason"] as? String == "end_turn" else { throw TranslationError.incomplete }
        var last: Line?
        let page = try decoder.finish { last = $0 }
        if let last { await onLine(last) }
        try Task.checkCancellation()
        return page
    }
}

private final class ACPChannel {
    private let stream: ProcessStream
    private var activeSession: String?

    init(stream: ProcessStream) {
        self.stream = stream
    }

    func close() {
        let cancel = activeSession.flatMap {
            try? stream.encodeLine(["method": "session/cancel", "params": ["sessionId": $0]], jsonRPC: true)
        }
        stream.close(cancelPayload: cancel)
    }

    func request(_ id: Int, _ method: String, _ params: JSONObject,
                 onText: (String) async throws -> Void = { _ in }) async throws -> JSONObject {
        try await stream.send(["id": id, "method": method, "params": params], jsonRPC: true)
        activeSession = method == "session/prompt" ? params["sessionId"] as? String : nil
        while true {
            let message = try await stream.receiveJSON()
            if let call = message["method"] as? String {
                if let requestID = message["id"], !(requestID is NSNull) {
                    // Never advertise or grant filesystem, terminal or permission capabilities.
                    if call == "session/request_permission" {
                        try await stream.send(["id": requestID, "result": ["outcome": ["outcome": "cancelled"]]],
                                              jsonRPC: true)
                    } else {
                        try await stream.send(["id": requestID, "error": ["code": -32601, "message": "Disabled"]],
                                              jsonRPC: true)
                    }
                    throw TranslationError.tool
                }
                guard call == "session/update", let activeSession, let params = message["params"] as? JSONObject,
                      params["sessionId"] as? String == activeSession, let update = params["update"] as? JSONObject
                else { continue }
                switch update["sessionUpdate"] as? String {
                case "agent_message_chunk":
                    if let content = update["content"] as? JSONObject, content["type"] as? String == "text",
                       let text = content["text"] as? String { try await onText(text) }
                case "tool_call", "tool_call_update":
                    throw TranslationError.tool
                default: break
                }
            } else if message["id"] as? Int == id {
                activeSession = nil
                if let error = message["error"] as? JSONObject { throw ProcessStream.classifyError(error) }
                guard let result = message["result"] as? JSONObject else { throw TranslationError.protocolError }
                return result
            }
        }
    }
}
