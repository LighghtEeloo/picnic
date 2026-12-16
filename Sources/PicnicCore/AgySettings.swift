import Foundation

public struct AgySettings: Codable, Equatable, Sendable {
    public static let levels = ["low", "medium", "high", "xhigh"]
    public var modelID = "gemini-4-neon-low"
    public var flags = ""
    public var timeoutSeconds = 90

    public init() {}

    public var effort: String? {
        Self.levels.first { modelID.hasSuffix("-" + $0) }
    }
    public var family: String {
        guard let effort else { return modelID }
        return String(modelID.dropLast(effort.count + 1))
    }
    public var label: String {
        let name = family.replacingOccurrences(of: "gemini-4-", with: "").capitalized
        let level = effort.map { $0 == "xhigh" ? "XHigh" : $0.capitalized }
        return [name, level].compactMap { $0 }.joined(separator: " · ")
    }

    private func isIdentifier(_ value: String) -> Bool {
        guard let first = value.first, first.isLetter || first.isNumber, value.count <= 100 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// Only settings compatible with the isolated, non-interactive ACP client.
    /// Pass argv directly to Process. Do not parse shell input or accept paths, logs or credentials.
    public func arguments() throws -> [String] {
        guard isIdentifier(modelID), (15...300).contains(timeoutSeconds) else { throw TranslationError.parameters }
        var result = ["acp", "--sandbox", "--disable-telemetry", "--include-default-customizations=false",
                      "--log-file", "/dev/null"]
        let tokens = flags.split(whereSeparator: \.isWhitespace).map(String.init)
        var seen = Set<String>()
        var it = tokens.makeIterator()
        while let token = it.next() {
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, seen.insert(String(first)).inserted else { throw TranslationError.parameters }
            let value = parts.count == 2 ? String(parts[1]) : nil
            switch first {
            case "--agent":
                guard let name = value ?? it.next(), isIdentifier(name) else { throw TranslationError.parameters }
                result += ["--agent", name]
            case "--stdio" where value == nil || value == "true",
                 "--process-per-session" where value == nil || value == "true" || value == "false":
                result.append(token)
            default: throw TranslationError.parameters
            }
        }
        return result
    }
}
