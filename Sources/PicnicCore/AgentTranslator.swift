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
        case .agy, .gemini:
            return try await ACPTranslator(provider: settings.provider, executable: resolvedExecutable,
                                           timeout: resolvedTimeout, settings: settings,
                                           readingOrder: readingOrder).availableModels()
        case .codex:
            return try await CodexTranslator(executable: resolvedExecutable, timeout: resolvedTimeout,
                                             settings: settings, readingOrder: readingOrder).availableModels()
        case .claude:
            throw TranslationError.incompatible
        }
    }

    public func translate(png: Data, region: Region, onLine: @Sendable (Line) async -> Void) async throws -> Page {
        switch settings.provider {
        case .agy, .gemini:
            return try await ACPTranslator(provider: settings.provider, executable: resolvedExecutable,
                                           timeout: resolvedTimeout, settings: settings,
                                           readingOrder: readingOrder).translate(png: png, region: region, onLine: onLine)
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
}
