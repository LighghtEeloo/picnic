import Darwin
import Foundation

private typealias Object = [String: Any]

/// One isolated workspace, process and session per still. No conversation reuse.
public struct AgyTranslator: Translator {
    private let executable: URL?
    private let timeout: Duration
    private let settings: AgySettings
    private let readingOrder: ReadingOrder

    public init(settings: AgySettings = .init(), readingOrder: ReadingOrder = .init()) {
        let paths = ["/opt/homebrew/bin/agy", "/usr/local/bin/agy", NSHomeDirectory() + "/.local/bin/agy"]
        executable = paths.first(where: FileManager.default.isExecutableFile).map { URL(fileURLWithPath: $0) }
        self.settings = settings
        self.readingOrder = readingOrder
        timeout = .seconds(settings.timeoutSeconds)
    }

    init(executable: URL, timeout: Duration, settings: AgySettings = .init(), readingOrder: ReadingOrder = .init()) {
        self.executable = executable
        self.timeout = timeout
        self.settings = settings
        self.readingOrder = readingOrder
    }

    private func withSession<T>(_ body: (Channel, String, Object) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard let executable else { throw TranslationError.launch }
        let argv = try settings.arguments()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = try Channel(executable, arguments: argv, cwd: folder, timeout: timeout)
        defer { channel.close() }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let hello = try await channel.request(1, "initialize", [
            "protocolVersion": 1, "clientCapabilities": Object(),
            "clientInfo": ["name": "picnic", "version": version]
        ])
        let capabilities = hello["agentCapabilities"] as? Object
        let prompt = capabilities?["promptCapabilities"] as? Object
        guard hello["protocolVersion"] as? Int == 1, prompt?["image"] as? Bool == true
        else { throw TranslationError.incompatible }

        let session = try await channel.request(2, "session/new", ["cwd": folder.path, "mcpServers": []])
        guard let id = session["sessionId"] as? String, !id.isEmpty else { throw TranslationError.protocolError }
        return try await body(channel, id, session)
    }

    private static func available(_ session: Object) throws -> [String] {
        guard let models = session["models"] as? Object, let list = models["availableModels"] as? [Object],
              !list.isEmpty else { throw TranslationError.model }
        return list.compactMap { $0["modelId"] as? String }
    }

    /// A user-initiated catalog lookup stops at session/new. No prompt or image.
    public func availableModels() async throws -> [String] {
        try await withSession { _, _, session in try Self.available(session) }
    }

    public func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        try await withSession { channel, id, session in
            guard try Self.available(session).contains(settings.modelID) else { throw TranslationError.model }
            try await channel.configure(id: id, session: session, settings: settings)
            try Task.checkCancellation()
            return try await translate(channel: channel, id: id, png: png, region: region, onLine: onLine)
        }
    }

    private func translate(channel: Channel, id: String, png: Data, region: Region,
                           onLine: @Sendable (Line) async -> Void) async throws -> Page {
        let blocks: [Object] = [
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

/// Owned by one translation Task. Nonblocking pipes keep cancellation and deadlines
/// effective even if the child stops reading halfway through a large image.
private final class Channel {
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private let deadline: ContinuousClock.Instant
    private var buffer = Data()
    private var activeSession: String?

    init(_ executable: URL, arguments: [String], cwd: URL, timeout: Duration) throws {
        deadline = .now + timeout
        let stdin = Pipe(), stdout = Pipe()
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        process.executableURL = executable
        process.currentDirectoryURL = cwd
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        for fd in [input.fileDescriptor, output.fileDescriptor] {
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { throw TranslationError.launch }
        }
        guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw TranslationError.launch }
        do { try process.run() } catch { throw TranslationError.launch }
    }

    func close() {
        if let id = activeSession, let message = try? wire(["method": "session/cancel", "params": ["sessionId": id]]) {
            _ = message.withUnsafeBytes { Darwin.write(input.fileDescriptor, $0.baseAddress, $0.count) }
        }
        try? input.close()
        try? output.close()
        if process.isRunning {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// agy acp exposes family and thinking level separately. Changing family
    /// can reset the level, so re-read both values from the last acknowledgement.
    func configure(id: String, session: Object, settings: AgySettings) async throws {
        var options = session["configOptions"] as? [Object] ?? []
        var targets = [("model", settings.family)]
        if let level = settings.effort { targets.append(("thought_level", level)) }
        func current(_ key: String) -> String? {
            options.first { $0["id"] as? String == key }?["currentValue"] as? String
        }
        for (index, (key, value)) in targets.enumerated() {
            if current(key) == value { continue }
            let result = try await request(3 + index, "session/set_config_option",
                                           ["sessionId": id, "configId": key, "value": value])
            guard let updated = result["configOptions"] as? [Object] else { throw TranslationError.model }
            options = updated
        }
        guard targets.allSatisfy({ current($0.0) == $0.1 }) else { throw TranslationError.model }
    }

    func request(_ id: Int, _ method: String, _ params: Object,
                 onText: (String) async throws -> Void = { _ in }) async throws -> Object {
        try await send(["id": id, "method": method, "params": params])
        activeSession = method == "session/prompt" ? params["sessionId"] as? String : nil
        while true {
            let message = try await receive()
            if let call = message["method"] as? String {
                if let requestID = message["id"] {
                    // Never advertise or grant filesystem, terminal or permission capabilities.
                    if call == "session/request_permission" {
                        try await send(["id": requestID, "result": ["outcome": ["outcome": "cancelled"]]])
                    } else {
                        try await send(["id": requestID, "error": ["code": -32601, "message": "Disabled"]])
                    }
                    throw TranslationError.tool
                }
                guard call == "session/update", let activeSession, let params = message["params"] as? Object,
                      params["sessionId"] as? String == activeSession, let update = params["update"] as? Object
                else { continue }
                switch update["sessionUpdate"] as? String {
                case "agent_message_chunk":
                    if let content = update["content"] as? Object, content["type"] as? String == "text",
                       let text = content["text"] as? String { try await onText(text) }
                case "tool_call", "tool_call_update": throw TranslationError.tool
                default: break
                }
            } else if message["id"] as? Int == id {
                activeSession = nil
                if let error = message["error"] as? Object { throw Self.classify(error) }
                guard let result = message["result"] as? Object else { throw TranslationError.protocolError }
                return result
            }
        }
    }

    private static func classify(_ error: Object) -> TranslationError {
        // Classify locally; never surface raw messages that could echo the prompt.
        let text = String(describing: error).lowercased()
        if ["quota", "resource_exhausted", "429", "rate limit"].contains(where: text.contains) { return .quota }
        if ["auth", "login", "sign in", "401", "-32000"].contains(where: text.contains) { return .auth }
        if text.contains("timeout") || text.contains("deadline") { return .timeout }
        return .agent
    }

    private func check() throws {
        try Task.checkCancellation()
        if ContinuousClock.now >= deadline { throw TranslationError.timeout }
    }

    private func wire(_ message: Object) throws -> Data {
        var rpc = message
        rpc["jsonrpc"] = "2.0"
        var bytes = try JSONSerialization.data(withJSONObject: rpc, options: [.withoutEscapingSlashes])
        bytes.append(10)
        return bytes
    }

    private func send(_ message: Object) async throws {
        let data = try wire(message)
        var offset = 0
        while offset < data.count {
            try check()
            let count = data.withUnsafeBytes {
                Darwin.write(input.fileDescriptor, $0.baseAddress! + offset, $0.count - offset)
            }
            if count > 0 { offset += count }
            else if errno == EAGAIN || errno == EINTR { try await Task.sleep(for: .milliseconds(5)) }
            else { throw TranslationError.disconnected }
        }
    }

    private func receive() async throws -> Object {
        var bytes = [UInt8](repeating: 0, count: 65536)
        var scanned = 0
        while true {
            try check()
            if let end = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 10) {
                let raw = buffer[..<end]
                buffer.removeSubrange(...end)
                if raw.isEmpty { scanned = 0; continue }
                guard let object = try? JSONSerialization.jsonObject(with: raw) as? Object
                else { throw TranslationError.protocolError }
                return object
            }
            scanned = buffer.count
            guard scanned < 32 * 1024 * 1024 else { throw TranslationError.protocolError }
            let count = Darwin.read(output.fileDescriptor, &bytes, bytes.count)
            if count > 0 { buffer.append(contentsOf: bytes.prefix(count)) }
            else if count < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for: .milliseconds(15)) }
            else { throw TranslationError.disconnected }
        }
    }
}
