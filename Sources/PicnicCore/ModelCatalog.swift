import Foundation

/// The executable and flags a catalog was read with. Another executable or other flags may list other models.
public struct CatalogSource: Codable, Equatable, Sendable {
    public let executablePath: String
    public let flags: String
}

extension ProviderConfig {
    public var catalogSource: CatalogSource { CatalogSource(executablePath: executablePath, flags: flags) }
}

/// The models a CLI last reported. The account or CLI may have changed since `readAt`,
/// so a saved catalog only suggests choices; a fresh read decides which models can be saved.
public struct ModelCatalog: Codable, Equatable, Sendable {
    public let source: CatalogSource
    public let readAt: Date
    public let models: [ModelOption]
}

/// Keeps the last catalog each CLI reported under the app cache.
/// Losing a file only narrows the picker to the account default until the next read.
public struct ModelCatalogStore: Sendable {
    public let directory: URL

    public init(cache: URL = .cachesDirectory) {
        directory = cache.appending(path: "Picnic/Models", directoryHint: .isDirectory)
    }

    private func file(for provider: TranslationProvider) -> URL {
        directory.appending(path: provider.rawValue + ".json")
    }

    /// The saved catalog, or `nil` when the file is missing, unreadable or lists no models.
    public func load(_ provider: TranslationProvider) -> ModelCatalog? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard provider.supportsModelCatalog, let data = try? Data(contentsOf: file(for: provider)),
              let catalog = try? decoder.decode(ModelCatalog.self, from: data), !catalog.models.isEmpty
        else { return nil }
        return catalog
    }

    /// Replaces the saved catalog of `provider` with the models one read reported.
    public func save(_ models: [ModelOption], from source: CatalogSource, for provider: TranslationProvider,
                     at date: Date = .now) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(ModelCatalog(source: source, readAt: date, models: models))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file(for: provider), options: .atomic)
    }
}
