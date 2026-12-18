import Foundation

/// Runs Claude Code in non-interactive `stream-json` mode with all built-in tools,
/// MCP servers, slash commands, and session persistence disabled.
struct ClaudeTranslator {
    private static let toolBlockTypes: Set<String> = ["tool_use", "server_tool_use", "mcp_tool_use"]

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

    func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        try Task.checkCancellation()
        guard let executable else { throw TranslationError.launch }
        let argv = try settings.arguments(for: .claude)

        return try await ProcessStream.withIsolatedDirectory { folder in
            let stream = try ProcessStream(executable, arguments: argv, cwd: folder, timeout: timeout)
            defer { stream.close() }

            let payload: JSONObject = [
                "type": "user",
                "message": [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": region.instruction(order: readingOrder)],
                        [
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": "image/png",
                                "data": png.base64EncodedString()
                            ]
                        ]
                    ]
                ]
            ]
            try await stream.send(payload)
            stream.closeInput()

            var decoder = LineDecoder(region: region)
            var receivedStreamDelta = false

            while true {
                let message = try await stream.receiveJSON()
                guard let kind = message["type"] as? String else { continue }
                switch kind {
                case "stream_event":
                    guard let event = message["event"] as? JSONObject,
                          let eventType = event["type"] as? String
                    else { continue }
                    switch eventType {
                    case "content_block_start":
                        if let block = event["content_block"] as? JSONObject,
                           let blockType = block["type"] as? String,
                           Self.toolBlockTypes.contains(blockType) {
                            throw TranslationError.tool
                        }
                    case "content_block_delta":
                        guard let delta = event["delta"] as? JSONObject,
                              let deltaType = delta["type"] as? String
                        else { continue }
                        if deltaType == "input_json_delta" {
                            throw TranslationError.tool
                        }
                        if deltaType == "text_delta", let text = delta["text"] as? String {
                            receivedStreamDelta = true
                            var ready = [Line]()
                            try decoder.append(text) { ready.append($0) }
                            for line in ready {
                                try Task.checkCancellation()
                                await onLine(line)
                            }
                        }
                    case "error":
                        throw ProcessStream.classifyError(event["error"] ?? event)
                    default:
                        break
                    }

                case "assistant":
                    if let error = message["error"], !(error is NSNull) {
                        throw ProcessStream.classifyError(error)
                    }
                    guard let assistant = message["message"] as? JSONObject,
                          let content = assistant["content"] as? [JSONObject]
                    else { continue }
                    for block in content {
                        if let blockType = block["type"] as? String, Self.toolBlockTypes.contains(blockType) {
                            throw TranslationError.tool
                        }
                        if !receivedStreamDelta, block["type"] as? String == "text",
                           let text = block["text"] as? String {
                            var ready = [Line]()
                            try decoder.append(text) { ready.append($0) }
                            for line in ready {
                                try Task.checkCancellation()
                                await onLine(line)
                            }
                        }
                    }

                case "control_request":
                    throw TranslationError.tool

                case "result":
                    let isError = message["is_error"] as? Bool ?? false
                    let subtype = message["subtype"] as? String ?? ""
                    if isError || subtype != "success" {
                        if subtype == "error_max_turns" { throw TranslationError.incomplete }
                        throw Self.classifyResultError(message)
                    }
                    if !receivedStreamDelta, !decoder.hasContent,
                       let text = message["result"] as? String, !text.isEmpty {
                        var ready = [Line]()
                        try decoder.append(text) { ready.append($0) }
                        for line in ready {
                            try Task.checkCancellation()
                            await onLine(line)
                        }
                    }
                    try Task.checkCancellation()
                    var last: Line?
                    let page = try decoder.finish { last = $0 }
                    if let last { await onLine(last) }
                    try Task.checkCancellation()
                    return page

                default:
                    break
                }
            }
        }
    }

    private static func classifyResultError(_ message: JSONObject) -> TranslationError {
        var details = [Any]()
        if let subtype = message["subtype"], !(subtype is NSNull) { details.append(subtype) }
        if let result = message["result"], !(result is NSNull) { details.append(result) }
        if let errors = message["errors"], !(errors is NSNull) { details.append(errors) }
        return ProcessStream.classifyError(details)
    }
}
