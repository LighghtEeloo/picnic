import Foundation

/// Unified entry point for all supported local CLI translation backends.
/// Each translation uses one isolated temporary directory, process, and session with no conversation reuse.
public struct AgentTranslator: Translator {
    private let settings: TranslationSettings
    private let readingOrder: ReadingOrder
    private let executableOverride: URL?
    private let timeoutOverride: Duration?

    public init(settings: TranslationSettings = .init(), readingOrder: ReadingOrder = .init()) {
        self.settings = settings
        self.readingOrder = readingOrder
        executableOverride = nil
        timeoutOverride = nil
    }

    init(executable: URL, timeout: Duration, settings: TranslationSettings = .init(),
         readingOrder: ReadingOrder = .init()) {
        self.settings = settings
        self.readingOrder = readingOrder
        executableOverride = executable
        timeoutOverride = timeout
    }

    private var resolvedExecutable: URL? {
        executableOverride ?? settings.resolvedExecutable()
    }

    private var resolvedTimeout: Duration {
        timeoutOverride ?? .seconds(settings.active.timeoutSeconds)
    }

    /// Reads available models without sending an image or prompt, for providers that support a catalog API.
    public func availableModels() async throws -> [ModelOption] {
        switch settings.provider {
        case .agy:
            return try await AgyTranslator(executable: resolvedExecutable, timeout: resolvedTimeout,
                                           settings: settings, readingOrder: readingOrder).availableModels()
        case .codex:
            return try await CodexTranslator(executable: resolvedExecutable, timeout: resolvedTimeout,
                                             settings: settings, readingOrder: readingOrder).availableModels()
        case .custom, .claude:
            throw TranslationError.incompatible
        }
    }

    public func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        switch settings.provider {
        case .custom:
            return try await translateWithCommand(png: png, region: region, onLine: onLine)
        case .agy:
            return try await AgyTranslator(executable: resolvedExecutable, timeout: resolvedTimeout,
                                           settings: settings, readingOrder: readingOrder)
                .translate(png: png, region: region, onLine: onLine)
        case .codex:
            return try await CodexTranslator(executable: resolvedExecutable, timeout: resolvedTimeout,
                                             settings: settings, readingOrder: readingOrder)
                .translate(png: png, region: region, onLine: onLine)
        case .claude:
            return try await ClaudeTranslator(executable: resolvedExecutable, timeout: resolvedTimeout,
                                              settings: settings, readingOrder: readingOrder)
                .translate(png: png, region: region, onLine: onLine)
        }
    }

    private func translateWithCommand(png: Data, region: Region,
                                      onLine: @Sendable (Line) async -> Void) async throws -> Page {
        let arguments = try settings.arguments()
        guard let executable = resolvedExecutable else { throw TranslationError.launch }
        return try await ProcessStream.withIsolatedDirectory { directory in
            let stream = try ProcessStream(executable, arguments: arguments, cwd: directory, timeout: resolvedTimeout)
            defer { stream.close() }
            try await stream.send(["pngBase64": png.base64EncodedString(), "prompt": region.instruction(order: readingOrder)])
            stream.closeInput()

            var decoder = LineDecoder(region: region)
            while let record = try await stream.receiveLine(limit: 65536) {
                var line: Line?
                try decoder.consume(record) { line = $0 }
                if let line { await onLine(line) }
            }
            try await stream.requireSuccessfulExit()
            return try decoder.finish { _ in }
        }
    }
}
