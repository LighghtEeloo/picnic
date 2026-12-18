import Darwin
import Foundation

typealias JSONObject = [String: Any]

/// Nonblocking stdio subprocess transport shared by all CLI translators.
/// Keeps cancellation and timeouts effective even if a child stalls mid-image.
final class ProcessStream {
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private let stderr: FileHandle
    private let deadline: ContinuousClock.Instant
    private var buffer = Data()
    private var stderrBuffer = Data()
    private var inputClosed = false
    private var closed = false

    init(_ executable: URL, arguments: [String], cwd: URL, timeout: Duration) throws {
        deadline = .now + timeout
        let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
        input = stdinPipe.fileHandleForWriting
        output = stdoutPipe.fileHandleForReading
        stderr = stderrPipe.fileHandleForReading
        process.executableURL = executable
        process.currentDirectoryURL = cwd
        process.arguments = arguments
        process.environment = CLIExecutable.childEnvironment(for: executable)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        for fd in [input.fileDescriptor, output.fileDescriptor, stderr.fileDescriptor] {
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
                try? input.close()
                try? output.close()
                try? stderr.close()
                throw TranslationError.launch
            }
        }
        guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            try? input.close()
            try? output.close()
            try? stderr.close()
            throw TranslationError.launch
        }
        do {
            try process.run()
        } catch {
            try? input.close()
            try? output.close()
            try? stderr.close()
            throw TranslationError.launch
        }
    }

    static func withIsolatedDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await body(folder)
    }

    static func appVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    func check() throws {
        try Task.checkCancellation()
        if ContinuousClock.now >= deadline { throw TranslationError.timeout }
    }

    func encodeLine(_ message: JSONObject, jsonRPC: Bool = false) throws -> Data {
        var payload = message
        if jsonRPC { payload["jsonrpc"] = "2.0" }
        var bytes = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        bytes.append(10)
        return bytes
    }

    func send(_ message: JSONObject, jsonRPC: Bool = false) async throws {
        let data = try encodeLine(message, jsonRPC: jsonRPC)
        var offset = 0
        while offset < data.count {
            try check()
            drainStderr()
            let count = data.withUnsafeBytes {
                Darwin.write(input.fileDescriptor, $0.baseAddress! + offset, $0.count - offset)
            }
            if count > 0 { offset += count }
            else if errno == EAGAIN || errno == EINTR { try await Task.sleep(for: .milliseconds(5)) }
            else { throw await classifyEOF() }
        }
    }

    func closeInput() {
        guard !inputClosed else { return }
        inputClosed = true
        try? input.close()
    }

    /// Reads the next newline-delimited JSON object. When `skipPreamble` is true,
    /// ignores up to 16 non-JSON startup lines (such as cached-credential notices).
    func receiveJSON(skipPreamble: Bool = false) async throws -> JSONObject {
        var bytes = [UInt8](repeating: 0, count: 65536)
        var scanned = 0
        var skipped = 0
        while true {
            try check()
            drainStderr()
            if let end = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 10) {
                let raw = buffer[..<end]
                buffer.removeSubrange(...end)
                scanned = 0
                if raw.allSatisfy({ [9, 13, 32].contains($0) }) { continue }
                if let object = try? JSONSerialization.jsonObject(with: raw) as? JSONObject {
                    return object
                }
                if skipPreamble, skipped < 16, raw.count <= 4096 {
                    skipped += 1
                    continue
                }
                throw TranslationError.protocolError
            }
            scanned = buffer.count
            guard scanned < 32 * 1024 * 1024 else { throw TranslationError.protocolError }
            let count = Darwin.read(output.fileDescriptor, &bytes, bytes.count)
            if count > 0 { buffer.append(contentsOf: bytes.prefix(count)) }
            else if count < 0 && (errno == EAGAIN || errno == EINTR) { try await Task.sleep(for: .milliseconds(15)) }
            else {
                // Flush any trailing unterminated JSON line before reporting EOF.
                if !buffer.isEmpty && !buffer.allSatisfy({ [9, 13, 32].contains($0) }),
                   let object = try? JSONSerialization.jsonObject(with: buffer) as? JSONObject {
                    buffer.removeAll()
                    return object
                }
                throw await classifyEOF()
            }
        }
    }

    func close(cancelPayload: Data? = nil) {
        guard !closed else { return }
        closed = true
        if !inputClosed, let payload = cancelPayload {
            _ = payload.withUnsafeBytes { Darwin.write(input.fileDescriptor, $0.baseAddress, $0.count) }
        }
        closeInput()
        try? output.close()
        try? stderr.close()
        if process.isRunning {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }

    /// Classify stderr locally without ever surfacing raw CLI text that might echo prompts.
    private func classifyEOF() async -> TranslationError {
        for _ in 0..<5 {
            if drainStderr() { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        if !stderrBuffer.isEmpty, let text = String(data: stderrBuffer, encoding: .utf8) {
            let classified = Self.classifyError(text)
            if classified != .agent { return classified }
        }
        return .disconnected
    }

    @discardableResult
    private func drainStderr() -> Bool {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while stderrBuffer.count < 16384 {
            let count = Darwin.read(stderr.fileDescriptor, &chunk, chunk.count)
            if count > 0 {
                let allowed = min(count, 16384 - stderrBuffer.count)
                stderrBuffer.append(contentsOf: chunk.prefix(allowed))
            } else if count == 0 {
                return true
            } else {
                return !(errno == EAGAIN || errno == EINTR)
            }
        }
        return true
    }

    static func classifyError(_ value: Any) -> TranslationError {
        let text = String(describing: value).lowercased()
        let quotaTerms = ["quota", "resource_exhausted", "429", "rate limit", "rate_limit", "ratelimit",
                          "usagelimit", "usage limit", "spendlimit", "budgetexceeded", "overloaded",
                          "too many requests", "billing_error", "insufficient_quota"]
        if quotaTerms.contains(where: text.contains) { return .quota }
        let authTerms = ["auth", "login", "sign in", "signin", "logged in", "unauthorized",
                         "unauthenticated", "api key", "api_key", "credential", "401", "-32000", "oauth"]
        if authTerms.contains(where: text.contains) { return .auth }
        let modelTerms = ["modelnotfound", "model not found", "unknown model", "invalid model",
                          "unsupported model", "not_found_error", "reasoning effort", "unsupported effort"]
        if modelTerms.contains(where: text.contains) { return .model }
        if text.contains("timeout") || text.contains("deadline") || text.contains("timed out") { return .timeout }
        return .agent
    }
}
