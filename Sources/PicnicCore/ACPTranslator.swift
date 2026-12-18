import Foundation

/// Runs ACP JSON-RPC 2.0 over stdio for Antigravity CLI (`agy acp`) and Gemini CLI (`gemini --acp`).
struct ACPTranslator {
    private let provider: TranslationProvider
    private let executable: URL?
    private let timeout: Duration
    private let settings: TranslationSettings
    private let readingOrder: ReadingOrder

    init(provider: TranslationProvider, executable: URL?, timeout: Duration,
         settings: TranslationSettings, readingOrder: ReadingOrder) {
        self.provider = provider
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
        let argv = try settings.arguments(for: provider)
        return try await ProcessStream.withIsolatedDirectory { folder in
            let stream = try ProcessStream(executable, arguments: argv, cwd: folder, timeout: timeout)
            let channel = ACPChannel(stream: stream, allowStartupPreamble: provider == .gemini)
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

    private static func extractModels(_ session: JSONObject) -> [ModelOption] {
        if let models = session["models"] as? JSONObject, let list = models["availableModels"] as? [JSONObject] {
            let parsed = list.compactMap { item -> ModelOption? in
                guard let id = item["modelId"] as? String, !id.isEmpty else { return nil }
                return ModelOption(id: id, displayName: item["name"] as? String)
            }
            if !parsed.isEmpty { return parsed }
        }
        if let options = session["configOptions"] as? [JSONObject],
           let modelOption = options.first(where: { $0["id"] as? String == "model" }),
           let choices = modelOption["options"] as? [JSONObject] {
            return choices.compactMap { item in
                guard let id = (item["value"] as? String) ?? (item["id"] as? String), !id.isEmpty else { return nil }
                return ModelOption(id: id, displayName: item["name"] as? String)
            }
        }
        return []
    }

    private func configure(channel: ACPChannel, id: String, session: JSONObject) async throws {
        let config = settings[provider]
        let modelID = config.trimmedModelID
        switch provider {
        case .agy:
            let available = Self.extractModels(session).map(\.id)
            guard available.contains(modelID) else { throw TranslationError.model }
            try await configureAgy(channel: channel, id: id, session: session, config: config)
        case .gemini:
            guard !modelID.isEmpty else { return }
            try await configureGemini(channel: channel, id: id, session: session, modelID: modelID)
        default:
            throw TranslationError.parameters
        }
    }

    /// agy acp exposes family and thinking level separately. Changing family
    /// can reset the level, so re-read both values from the last acknowledgement.
    private func configureAgy(channel: ACPChannel, id: String, session: JSONObject, config: ProviderConfig) async throws {
        var options = session["configOptions"] as? [JSONObject] ?? []
        var targets = [("model", config.agyFamily)]
        if let level = config.agyEffort { targets.append(("thought_level", level)) }
        func current(_ key: String) -> String? {
            options.first { $0["id"] as? String == key }?["currentValue"] as? String
        }
        for (index, (key, value)) in targets.enumerated() {
            if current(key) == value { continue }
            let result = try await channel.request(3 + index, "session/set_config_option",
                                                   ["sessionId": id, "configId": key, "value": value])
            guard let updated = result["configOptions"] as? [JSONObject] else { throw TranslationError.model }
            options = updated
        }
        guard targets.allSatisfy({ current($0.0) == $0.1 }) else { throw TranslationError.model }
    }

    /// gemini --acp receives `--model` on argv; confirm the active session agrees when metadata is advertised.
    private func configureGemini(channel: ACPChannel, id: String, session: JSONObject, modelID: String) async throws {
        let models = session["models"] as? JSONObject
        let currentModel = models?["currentModelId"] as? String
        if currentModel == modelID { return }
        let available = Self.extractModels(session).map(\.id)
        if !available.isEmpty {
            guard available.contains(modelID) else { throw TranslationError.model }
        }
        if let options = session["configOptions"] as? [JSONObject],
           let modelOption = options.first(where: { $0["id"] as? String == "model" }) {
            if modelOption["currentValue"] as? String == modelID { return }
            let result = try await channel.request(3, "session/set_config_option",
                                                   ["sessionId": id, "configId": "model", "value": modelID])
            let updated = result["configOptions"] as? [JSONObject] ?? []
            guard updated.first(where: { $0["id"] as? String == "model" })?["currentValue"] as? String == modelID
            else { throw TranslationError.model }
            return
        }
        if currentModel != nil {
            // Session explicitly reported a different model than requested; switch via ACP or stop before sending.
            do {
                _ = try await channel.request(3, "session/set_model", ["sessionId": id, "modelId": modelID])
            } catch {
                throw TranslationError.model
            }
        }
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
    private var allowStartupPreamble: Bool
    private var activeSession: String?

    init(stream: ProcessStream, allowStartupPreamble: Bool) {
        self.stream = stream
        self.allowStartupPreamble = allowStartupPreamble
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
            let message = try await stream.receiveJSON(skipPreamble: allowStartupPreamble)
            allowStartupPreamble = false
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
