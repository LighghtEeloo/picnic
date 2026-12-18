import Foundation

/// Runs Codex App Server (`codex app-server --listen stdio://`) over JSON-RPC 2.0.
/// Streams incremental text deltas via `item/agentMessage/delta` and rejects all tool/approval actions.
struct CodexTranslator {
    private static let forbiddenItemTypes: Set<String> = [
        "commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall",
        "collabAgentToolCall", "subAgentActivity", "webSearch", "imageView", "imageGeneration"
    ]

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
        try await withChannel { channel, _ in
            let catalog = try await listModels(channel: channel)
            let visible = catalog.filter { !$0.hidden && $0.option.supportsImage }.map(\.option)
            guard !visible.isEmpty else { throw TranslationError.model }
            return visible
        }
    }

    func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        try await withChannel { channel, folder in
            let config = settings.codex
            let modelID = config.trimmedModelID
            let effort = config.effort

            if !modelID.isEmpty || !effort.isEmpty {
                let catalog = try await listModels(channel: channel)
                if !modelID.isEmpty {
                    guard let entry = catalog.first(where: { $0.matches(modelID) }) else {
                        throw TranslationError.model
                    }
                    guard entry.option.supportsImage else { throw TranslationError.incompatible }
                    if !effort.isEmpty, !entry.option.supportedEfforts.isEmpty,
                       !entry.option.supportedEfforts.contains(effort) {
                        throw TranslationError.model
                    }
                } else if let defaultEntry = catalog.first(where: \.isDefault) ?? catalog.first(where: { !$0.hidden }) {
                    guard defaultEntry.option.supportsImage else { throw TranslationError.incompatible }
                    if !entrySupportsEffort(defaultEntry.option, effort: effort) {
                        throw TranslationError.model
                    }
                }
            }

            try Task.checkCancellation()
            var threadParams: JSONObject = [
                "cwd": folder.path,
                "ephemeral": true,
                "sandbox": "read-only",
                "approvalPolicy": "untrusted",
                "approvalsReviewer": "user",
                "config": ["web_search": "disabled"]
            ]
            if !modelID.isEmpty { threadParams["model"] = modelID }

            let threadResult = try await channel.request("thread/start", params: threadParams)
            guard let thread = threadResult["thread"] as? JSONObject,
                  let threadID = thread["id"] as? String, !threadID.isEmpty
            else { throw TranslationError.protocolError }
            if !modelID.isEmpty, let activeModel = threadResult["model"] as? String, activeModel != modelID {
                throw TranslationError.model
            }

            let imageURL = folder.appendingPathComponent("page.png")
            try png.write(to: imageURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: imageURL.path)

            var turnParams: JSONObject = [
                "threadId": threadID,
                "cwd": folder.path,
                "approvalPolicy": "untrusted",
                "approvalsReviewer": "user",
                "sandboxPolicy": ["type": "readOnly", "networkAccess": false],
                "input": [
                    ["type": "text", "text": region.instruction(order: readingOrder)],
                    ["type": "localImage", "path": imageURL.path]
                ]
            ]
            if !modelID.isEmpty { turnParams["model"] = modelID }
            if !effort.isEmpty { turnParams["effort"] = effort }

            var decoder = LineDecoder(region: region)
            var streamedItems = Set<String>()
            var completedTurn: JSONObject?

            let handleNotification: (String, JSONObject) async throws -> Void = { method, params in
                guard params["threadId"] as? String == threadID else { return }
                switch method {
                case "item/agentMessage/delta":
                    if let activeTurn = channel.activeTurnID,
                       let turnID = params["turnId"] as? String, turnID != activeTurn { return }
                    if let itemID = params["itemId"] as? String { streamedItems.insert(itemID) }
                    if let delta = params["delta"] as? String {
                        var ready = [Line]()
                        try decoder.append(delta) { ready.append($0) }
                        for line in ready {
                            try Task.checkCancellation()
                            await onLine(line)
                        }
                    }
                case "item/started":
                    if let item = params["item"] as? JSONObject, let kind = item["type"] as? String,
                       Self.forbiddenItemTypes.contains(kind) {
                        throw TranslationError.tool
                    }
                case "item/completed":
                    guard let item = params["item"] as? JSONObject, let kind = item["type"] as? String else { return }
                    if Self.forbiddenItemTypes.contains(kind) { throw TranslationError.tool }
                    if kind == "agentMessage",
                       let itemID = item["id"] as? String, !streamedItems.contains(itemID),
                       let text = item["text"] as? String {
                        var ready = [Line]()
                        try decoder.append(text) { ready.append($0) }
                        for line in ready {
                            try Task.checkCancellation()
                            await onLine(line)
                        }
                    }
                case "error":
                    if params["willRetry"] as? Bool == false {
                        throw Self.classifyTurnError(params["error"])
                    }
                case "turn/completed":
                    if let turn = params["turn"] as? JSONObject {
                        if let activeTurn = channel.activeTurnID,
                           let turnID = turn["id"] as? String, turnID != activeTurn { return }
                        completedTurn = turn
                    }
                default:
                    break
                }
            }

            let turnResult = try await channel.request("turn/start", params: turnParams,
                                                       onNotification: handleNotification)
            guard let startedTurn = turnResult["turn"] as? JSONObject,
                  let turnID = startedTurn["id"] as? String, !turnID.isEmpty
            else { throw TranslationError.protocolError }
            channel.setActiveTurn(threadID: threadID, turnID: turnID)

            while completedTurn == nil {
                try await channel.pumpNotification(onNotification: handleNotification)
            }
            channel.clearActiveTurn()
            try Task.checkCancellation()

            guard let finalTurn = completedTurn, let status = finalTurn["status"] as? String else {
                throw TranslationError.incomplete
            }
            switch status {
            case "completed":
                var last: Line?
                let page = try decoder.finish { last = $0 }
                if let last { await onLine(last) }
                try Task.checkCancellation()
                return page
            case "failed":
                throw Self.classifyTurnError(finalTurn["error"])
            default:
                throw TranslationError.incomplete
            }
        }
    }

    private func entrySupportsEffort(_ option: ModelOption, effort: String) -> Bool {
        effort.isEmpty || option.supportedEfforts.isEmpty || option.supportedEfforts.contains(effort)
    }

    private struct CatalogEntry {
        let rawID: String
        let option: ModelOption
        let hidden: Bool
        let isDefault: Bool

        func matches(_ target: String) -> Bool {
            option.id == target || rawID == target
        }
    }

    private func listModels(channel: CodexChannel) async throws -> [CatalogEntry] {
        var entries = [CatalogEntry]()
        var cursor: String?
        for _ in 0..<5 {
            var params: JSONObject = ["limit": 100, "includeHidden": true]
            if let cursor { params["cursor"] = cursor }
            let result = try await channel.request("model/list", params: params)
            guard let data = result["data"] as? [JSONObject] else { throw TranslationError.protocolError }
            for item in data {
                let modelSlug = (item["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let rawID = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                guard let primary = modelSlug ?? rawID else { continue }
                let modalities = item["inputModalities"] as? [String]
                let supportsImage = modalities.map { $0.contains("image") } ?? true
                let efforts = (item["supportedReasoningEfforts"] as? [JSONObject])?
                    .compactMap { $0["reasoningEffort"] as? String } ?? []
                let option = ModelOption(id: primary,
                                         displayName: item["displayName"] as? String,
                                         supportedEfforts: efforts,
                                         supportsImage: supportsImage)
                entries.append(CatalogEntry(rawID: rawID ?? primary,
                                            option: option,
                                            hidden: item["hidden"] as? Bool ?? false,
                                            isDefault: item["isDefault"] as? Bool ?? false))
            }
            if let next = result["nextCursor"] as? String, !next.isEmpty {
                cursor = next
            } else {
                break
            }
        }
        return entries
    }

    private func withChannel<T>(_ body: (CodexChannel, URL) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard let executable else { throw TranslationError.launch }
        let argv = try settings.arguments(for: .codex)
        return try await ProcessStream.withIsolatedDirectory { folder in
            let stream = try ProcessStream(executable, arguments: argv, cwd: folder, timeout: timeout)
            let channel = CodexChannel(stream: stream)
            defer { channel.close() }
            _ = try await channel.request("initialize", params: [
                "clientInfo": ["name": "picnic", "version": ProcessStream.appVersion()]
            ])
            try await channel.notify("initialized")
            return try await body(channel, folder)
        }
    }

    private static func classifyTurnError(_ raw: Any?) -> TranslationError {
        guard let dict = raw as? JSONObject else { return .agent }
        if let info = dict["codexErrorInfo"] as? String {
            switch info {
            case "usageLimitExceeded", "rateLimitExceeded", "sessionBudgetExceeded",
                 "apiKeySpendLimitExceeded", "projectSpendLimitExceeded",
                 "organizationSpendLimitExceeded", "serverOverloaded", "policyCapacityUnavailable":
                return .quota
            case "unauthorized":
                return .auth
            case "modelNotFound":
                return .model
            default:
                break
            }
        }
        if let infoObj = dict["codexErrorInfo"] as? JSONObject {
            for value in infoObj.values {
                if let nested = value as? JSONObject, let status = nested["httpStatusCode"] as? Int {
                    if status == 401 || status == 403 { return .auth }
                    if status == 429 { return .quota }
                }
            }
        }
        return ProcessStream.classifyError(dict)
    }
}

private final class CodexChannel {
    private let stream: ProcessStream
    private var nextID = 1
    private(set) var activeThreadID: String?
    private(set) var activeTurnID: String?

    init(stream: ProcessStream) {
        self.stream = stream
    }

    func setActiveTurn(threadID: String, turnID: String) {
        activeThreadID = threadID
        activeTurnID = turnID
    }

    func clearActiveTurn() {
        activeThreadID = nil
        activeTurnID = nil
    }

    func close() {
        let cancel: Data?
        if let threadID = activeThreadID, let turnID = activeTurnID {
            cancel = try? stream.encodeLine([
                "id": nextID,
                "method": "turn/interrupt",
                "params": ["threadId": threadID, "turnId": turnID]
            ], jsonRPC: true)
        } else {
            cancel = nil
        }
        stream.close(cancelPayload: cancel)
    }

    func notify(_ method: String, params: JSONObject? = nil) async throws {
        var message: JSONObject = ["method": method]
        if let params { message["params"] = params }
        try await stream.send(message, jsonRPC: true)
    }

    func request(_ method: String, params: JSONObject,
                 onNotification: (String, JSONObject) async throws -> Void = { _, _ in }) async throws -> JSONObject {
        let id = nextID
        nextID += 1
        try await stream.send(["id": id, "method": method, "params": params], jsonRPC: true)
        while true {
            let message = try await stream.receiveJSON()
            if let incomingMethod = message["method"] as? String {
                try await handleIncoming(method: incomingMethod, message: message, onNotification: onNotification)
            } else if message["id"] as? Int == id {
                if let error = message["error"] as? JSONObject {
                    throw ProcessStream.classifyError(error)
                }
                guard let result = message["result"] as? JSONObject else {
                    throw TranslationError.protocolError
                }
                return result
            }
        }
    }

    func pumpNotification(onNotification: (String, JSONObject) async throws -> Void) async throws {
        let message = try await stream.receiveJSON()
        guard let incomingMethod = message["method"] as? String else { return }
        try await handleIncoming(method: incomingMethod, message: message, onNotification: onNotification)
    }

    private func handleIncoming(method: String, message: JSONObject,
                                onNotification: (String, JSONObject) async throws -> Void) async throws {
        if let requestID = message["id"], !(requestID is NSNull) {
            // Decline every tool, approval, or user-input request immediately.
            if method == "item/commandExecution/requestApproval" || method == "item/fileChange/requestApproval" {
                try await stream.send(["id": requestID, "result": ["decision": "decline"]], jsonRPC: true)
            } else {
                try await stream.send(["id": requestID, "error": ["code": -32601, "message": "Disabled"]],
                                      jsonRPC: true)
            }
            throw TranslationError.tool
        }
        let params = message["params"] as? JSONObject ?? [:]
        try await onNotification(method, params)
    }
}
