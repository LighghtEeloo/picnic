import Foundation

public struct ModelOption: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let displayName: String?
    public let supportedEfforts: [String]
    public let supportsImage: Bool

    public init(id: String, displayName: String? = nil, supportedEfforts: [String] = [], supportsImage: Bool = true) {
        self.id = id
        self.displayName = displayName
        self.supportedEfforts = supportedEfforts
        self.supportsImage = supportsImage
    }
}

public struct ModelPreset: Equatable, Sendable, Identifiable {
    public var id: String { modelID }
    public let label: String
    public let modelID: String

    public init(_ label: String, _ modelID: String) {
        self.label = label
        self.modelID = modelID
    }
}

public enum TranslationProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case agy
    case gemini
    case codex
    case claude

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .agy: "Antigravity"
        case .gemini: "Gemini CLI"
        case .codex: "Codex"
        case .claude: "Claude Code"
        }
    }

    public var shortName: String {
        switch self {
        case .agy: "agy"
        case .gemini: "Gemini"
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    public var command: String { rawValue }

    public var protocolLabel: String {
        switch self {
        case .agy: "Antigravity CLI  /  ACP"
        case .gemini: "Gemini CLI  /  ACP"
        case .codex: "Codex CLI  /  App Server"
        case .claude: "Claude Code  /  Stream JSON"
        }
    }

    public var supportsModelCatalog: Bool {
        self != .claude
    }

    public var effortLevels: [String] {
        switch self {
        case .agy: ["low", "medium", "high", "xhigh"]
        case .gemini: []
        case .codex: ["low", "medium", "high", "xhigh"]
        case .claude: ["low", "medium", "high", "xhigh", "max"]
        }
    }

    public var presets: [ModelPreset] {
        switch self {
        case .agy: [ModelPreset("Neon", "gemini-4-neon"), ModelPreset("Hydrogen", "gemini-4-hydrogen")]
        case .gemini: [ModelPreset("默认", ""), ModelPreset("2.5 Pro", "gemini-2.5-pro"), ModelPreset("2.5 Flash", "gemini-2.5-flash")]
        case .codex: [ModelPreset("默认", ""), ModelPreset("gpt-5.4", "gpt-5.4"), ModelPreset("gpt-5.4-mini", "gpt-5.4-mini")]
        case .claude: [ModelPreset("默认", ""), ModelPreset("Sonnet", "sonnet"), ModelPreset("Opus", "opus"), ModelPreset("Haiku", "haiku")]
        }
    }

    public var modelPlaceholder: String {
        switch self {
        case .agy: "gemini-4-neon-low"
        case .gemini: "留空使用 Gemini CLI 默认模型"
        case .codex: "留空使用 Codex 账号默认模型"
        case .claude: "留空使用 Claude Code 默认模型（如 sonnet、opus）"
        }
    }

    public var modelHelp: String {
        switch self {
        case .agy: "默认 Neon · Low。可试 Hydrogen 或手填完整 ID。模型和档位由 ACP 会话设置，不会自动换档。"
        case .gemini: "留空使用账号默认模型，或手填模型 ID。通过 gemini --acp 传图，不执行工具与文件访问。"
        case .codex: "留空使用账号默认模型与档位，或从可用模型中选择。通过 codex app-server 逐句流式返回，禁用工具与联网搜索。"
        case .claude: "留空使用账号默认模型与档位，或填别名（sonnet / opus / haiku）及完整 ID。禁用所有内置工具、MCP 与会话保存。"
        }
    }

    public var flagsPlaceholder: String {
        switch self {
        case .agy: "可选，例如 --process-per-session"
        case .gemini: "可选，例如 --experimental-acp"
        case .codex: "可选，例如 --strict-config"
        case .claude: "可选，例如 --max-budget-usd 0.5"
        }
    }

    public var flagsHelp: String {
        switch self {
        case .agy: "空格分隔。支持 --agent 名称（指定 Agent）、--process-per-session（独立进程）和 --stdio。隔离、权限和日志选项固定，不执行 shell。"
        case .gemini: "空格分隔。支持 --experimental-acp（兼容旧版 Gemini CLI）和 --sandbox。工具权限与遥测隔离固定，不执行 shell。"
        case .codex: "空格分隔。支持 --enable 特性、--disable 特性 和 --strict-config。模型与档位通过 App Server 会话设置，不执行 shell。"
        case .claude: "空格分隔。支持 --safe-mode（忽略用户自定义配置）和 --max-budget-usd 金额。工具禁用、MCP 隔离与无落盘选项固定，不执行 shell。"
        }
    }

    public var cloudNotice: String {
        switch self {
        case .agy: "Antigravity 可能在云端处理、保留会话并消耗额度。停止请求不一定停止计费。"
        case .gemini: "Gemini CLI 可能经由 Google 云端处理并消耗额度。停止请求不一定停止计费。"
        case .codex: "Codex 可能经由 OpenAI 云端处理并消耗额度。停止请求不一定停止计费。"
        case .claude: "Claude Code 可能经由 Anthropic 云端处理并消耗额度。停止请求不一定停止计费。"
        }
    }

    public static func effortLabel(_ effort: String) -> String {
        switch effort {
        case "": "默认"
        case "xhigh": "XHigh"
        default: effort.capitalized
        }
    }
}

public struct ProviderConfig: Codable, Equatable, Sendable {
    public var modelID: String
    public var effort: String
    public var flags: String
    public var executablePath: String
    public var timeoutSeconds: Int

    public init(modelID: String = "", effort: String = "", flags: String = "",
                executablePath: String = "", timeoutSeconds: Int = 90) {
        self.modelID = modelID
        self.effort = effort
        self.flags = flags
        self.executablePath = executablePath
        self.timeoutSeconds = timeoutSeconds
    }

    public static func defaults(for provider: TranslationProvider) -> ProviderConfig {
        switch provider {
        case .agy: ProviderConfig(modelID: "gemini-4-neon-low")
        case .gemini, .codex, .claude: ProviderConfig()
        }
    }

    private enum CodingKeys: String, CodingKey {
        case modelID, effort, flags, executablePath, timeoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        modelID = try fields.decodeIfPresent(String.self, forKey: .modelID) ?? ""
        effort = try fields.decodeIfPresent(String.self, forKey: .effort) ?? ""
        flags = try fields.decodeIfPresent(String.self, forKey: .flags) ?? ""
        executablePath = try fields.decodeIfPresent(String.self, forKey: .executablePath) ?? ""
        timeoutSeconds = try fields.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 90
    }

    /// For agy, thinking level is encoded as the suffix of `modelID`.
    public var agyEffort: String? {
        TranslationProvider.agy.effortLevels.first { modelID.hasSuffix("-" + $0) }
    }

    public var agyFamily: String {
        guard let level = agyEffort else { return modelID }
        return String(modelID.dropLast(level.count + 1))
    }

    public var trimmedModelID: String { modelID.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedExecutablePath: String { executablePath.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public struct TranslationSettings: Codable, Equatable, Sendable {
    public static let agyLevels = TranslationProvider.agy.effortLevels

    public var provider: TranslationProvider
    public var agy: ProviderConfig
    public var gemini: ProviderConfig
    public var codex: ProviderConfig
    public var claude: ProviderConfig

    public init(provider: TranslationProvider = .agy,
                agy: ProviderConfig = .defaults(for: .agy),
                gemini: ProviderConfig = .defaults(for: .gemini),
                codex: ProviderConfig = .defaults(for: .codex),
                claude: ProviderConfig = .defaults(for: .claude)) {
        self.provider = provider
        self.agy = agy
        self.gemini = gemini
        self.codex = codex
        self.claude = claude
    }

    private enum CodingKeys: String, CodingKey {
        case provider, agy, gemini, codex, claude
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        provider = try fields.decodeIfPresent(TranslationProvider.self, forKey: .provider) ?? .agy
        agy = try fields.decodeIfPresent(ProviderConfig.self, forKey: .agy) ?? .defaults(for: .agy)
        gemini = try fields.decodeIfPresent(ProviderConfig.self, forKey: .gemini) ?? .defaults(for: .gemini)
        codex = try fields.decodeIfPresent(ProviderConfig.self, forKey: .codex) ?? .defaults(for: .codex)
        claude = try fields.decodeIfPresent(ProviderConfig.self, forKey: .claude) ?? .defaults(for: .claude)
    }

    public subscript(_ provider: TranslationProvider) -> ProviderConfig {
        get {
            switch provider {
            case .agy: agy
            case .gemini: gemini
            case .codex: codex
            case .claude: claude
            }
        }
        set {
            switch provider {
            case .agy: agy = newValue
            case .gemini: gemini = newValue
            case .codex: codex = newValue
            case .claude: claude = newValue
            }
        }
    }

    public var active: ProviderConfig {
        get { self[provider] }
        set { self[provider] = newValue }
    }

    public mutating func resetActive() {
        self[provider] = .defaults(for: provider)
    }

    /// Migrates pre-multi-provider `agySettings` payloads without discarding user preferences.
    public static func decodeLegacyAgy(_ data: Data) -> TranslationSettings? {
        struct LegacyAgy: Decodable {
            let modelID: String?
            let flags: String?
            let timeoutSeconds: Int?
        }
        guard let legacy = try? JSONDecoder().decode(LegacyAgy.self, from: data) else { return nil }
        var settings = TranslationSettings()
        if let modelID = legacy.modelID { settings.agy.modelID = modelID }
        if let flags = legacy.flags { settings.agy.flags = flags }
        if let timeout = legacy.timeoutSeconds { settings.agy.timeoutSeconds = timeout }
        guard (try? settings.arguments(for: .agy)) != nil else { return nil }
        return settings
    }

    public var label: String {
        let config = active
        switch provider {
        case .agy:
            let name = config.agyFamily.replacingOccurrences(of: "gemini-4-", with: "").capitalized
            let level = config.agyEffort.map(TranslationProvider.effortLabel)
            let model = [name, level].compactMap { $0 }.joined(separator: " · ")
            return "agy · " + model
        case .gemini:
            let id = config.trimmedModelID
            let short = id.isEmpty ? "默认" : id.replacingOccurrences(of: "gemini-", with: "")
            return "Gemini · " + short
        case .codex:
            let id = config.trimmedModelID
            let name = id.isEmpty ? "默认" : id
            let level = config.effort.isEmpty ? nil : TranslationProvider.effortLabel(config.effort)
            return (["Codex", name] + [level].compactMap { $0 }).joined(separator: " · ")
        case .claude:
            let id = config.trimmedModelID
            let name: String = switch id {
            case "": "默认"
            case "sonnet", "opus", "haiku": id.capitalized
            default: id.replacingOccurrences(of: "claude-", with: "")
            }
            let level = config.effort.isEmpty ? nil : TranslationProvider.effortLabel(config.effort)
            return (["Claude", name] + [level].compactMap { $0 }).joined(separator: " · ")
        }
    }

    public var targetSummary: String {
        let config = active
        let model = config.trimmedModelID
        var parts = [provider.displayName]
        switch provider {
        case .agy:
            parts.append(model)
        case .gemini:
            parts.append(model.isEmpty ? "默认模型" : model)
        case .codex, .claude:
            let base = model.isEmpty ? "默认模型" : model
            if config.effort.isEmpty {
                parts.append(base)
            } else {
                parts.append("\(base) (\(TranslationProvider.effortLabel(config.effort)))")
            }
        }
        let flags = config.flags.trimmingCharacters(in: .whitespacesAndNewlines)
        if !flags.isEmpty { parts.append(flags) }
        return parts.joined(separator: "  ·  ")
    }

    public func resolvedExecutable(home: String = NSHomeDirectory(), searchDirectories: [String]? = nil) -> URL? {
        CLIExecutable.resolve(command: provider.command, customPath: active.executablePath,
                              home: home, searchDirectories: searchDirectories)
    }

    /// Only settings compatible with isolated, non-interactive CLI invocations.
    /// Pass argv directly to Process. Never parse shell syntax or accept arbitrary paths, logs or credentials.
    public func arguments(for target: TranslationProvider? = nil) throws -> [String] {
        let selected = target ?? provider
        let config = self[selected]
        guard (15...300).contains(config.timeoutSeconds) else { throw TranslationError.parameters }
        let hasControl = config.executablePath.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
        if hasControl || !config.trimmedExecutablePath.isEmpty {
            guard CLIExecutable.validateCustomPath(config.executablePath) else { throw TranslationError.parameters }
        }
        let model = config.trimmedModelID
        let effort = config.effort
        switch selected {
        case .agy:
            guard Self.isIdentifier(model), effort.isEmpty else { throw TranslationError.parameters }
            return try Self.agyArguments(flags: config.flags)
        case .gemini:
            guard (model.isEmpty || Self.isModelIdentifier(model)), effort.isEmpty else { throw TranslationError.parameters }
            return try Self.geminiArguments(model: model, flags: config.flags)
        case .codex:
            guard (model.isEmpty || Self.isModelIdentifier(model)),
                  (effort.isEmpty || selected.effortLevels.contains(effort))
            else { throw TranslationError.parameters }
            return try Self.codexArguments(flags: config.flags)
        case .claude:
            guard (model.isEmpty || Self.isModelIdentifier(model)),
                  (effort.isEmpty || selected.effortLevels.contains(effort))
            else { throw TranslationError.parameters }
            return try Self.claudeArguments(model: model, effort: effort, flags: config.flags)
        }
    }

    private static func isIdentifier(_ value: String) -> Bool {
        guard let first = value.first, first.isASCII, first.isLetter || first.isNumber, value.count <= 100 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    private static func isModelIdentifier(_ value: String) -> Bool {
        guard let first = value.first, first.isASCII, first.isLetter || first.isNumber, value.count <= 100 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._:-".contains($0)) }
    }

    private static func isPositiveDecimal(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 12 else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = parts.first, !whole.isEmpty,
              whole.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        if parts.count == 2 {
            let frac = parts[1]
            guard !frac.isEmpty, frac.count <= 4, frac.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        }
        return (Double(value) ?? 0) > 0
    }

    private static func agyArguments(flags: String) throws -> [String] {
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

    private static func geminiArguments(model: String, flags: String) throws -> [String] {
        var acpFlag = "--acp"
        var extra = [String]()
        let tokens = flags.split(whereSeparator: \.isWhitespace).map(String.init)
        var seen = Set<String>()
        for token in tokens {
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, seen.insert(String(first)).inserted else { throw TranslationError.parameters }
            let value = parts.count == 2 ? String(parts[1]) : nil
            switch first {
            case "--experimental-acp" where value == nil:
                acpFlag = "--experimental-acp"
            case "--sandbox" where value == nil || value == "true":
                extra.append("--sandbox")
            default:
                throw TranslationError.parameters
            }
        }
        var result = [acpFlag, "--no-telemetry"]
        if !model.isEmpty { result += ["--model", model] }
        result += extra
        return result
    }

    private static func codexArguments(flags: String) throws -> [String] {
        var result = ["app-server", "--listen", "stdio://", "-c", "analytics.enabled=false"]
        let tokens = flags.split(whereSeparator: \.isWhitespace).map(String.init)
        var strictSeen = false
        var seenFeatures = Set<String>()
        var it = tokens.makeIterator()
        while let token = it.next() {
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first else { throw TranslationError.parameters }
            let value = parts.count == 2 ? String(parts[1]) : nil
            switch first {
            case "--enable", "--disable":
                guard let feature = value ?? it.next(), isIdentifier(feature),
                      seenFeatures.insert("\(first)=\(feature)").inserted
                else { throw TranslationError.parameters }
                result += [String(first), feature]
            case "--strict-config" where value == nil:
                guard !strictSeen else { throw TranslationError.parameters }
                strictSeen = true
                result.append("--strict-config")
            default:
                throw TranslationError.parameters
            }
        }
        return result
    }

    private static func claudeArguments(model: String, effort: String, flags: String) throws -> [String] {
        var result = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--permission-mode", "dontAsk"
        ]
        if !model.isEmpty { result += ["--model", model] }
        if !effort.isEmpty { result += ["--effort", effort] }

        let tokens = flags.split(whereSeparator: \.isWhitespace).map(String.init)
        var seen = Set<String>()
        var it = tokens.makeIterator()
        while let token = it.next() {
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let first = parts.first, seen.insert(String(first)).inserted else { throw TranslationError.parameters }
            let value = parts.count == 2 ? String(parts[1]) : nil
            switch first {
            case "--safe-mode" where value == nil:
                result.append("--safe-mode")
            case "--max-budget-usd":
                guard let amount = value ?? it.next(), isPositiveDecimal(amount) else { throw TranslationError.parameters }
                result += ["--max-budget-usd", amount]
            default:
                throw TranslationError.parameters
            }
        }
        return result
    }
}

public enum CLIExecutable {
    /// Rejects relative paths, parent-directory traversal, and control characters (including newlines).
    public static func validateCustomPath(_ raw: String) -> Bool {
        guard !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !trimmed.isEmpty, trimmed.count <= 512 else { return false }
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") else { return false }
        let components = trimmed.split(separator: "/")
        return !components.isEmpty && !components.contains("..")
    }

    public static func expandPath(_ raw: String, home: String = NSHomeDirectory()) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("~/") {
            return home + "/" + trimmed.dropFirst(2)
        }
        return trimmed
    }

    public static func defaultDirectories(home: String = NSHomeDirectory(),
                                          user: String = NSUserName(),
                                          fileManager: FileManager = .default) -> [String] {
        var dirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/.local/bin",
            "/etc/profiles/per-user/" + user + "/bin",
            home + "/.nix-profile/bin",
            "/run/current-system/sw/bin",
            home + "/.npm-global/bin",
            home + "/.volta/bin",
            home + "/.asdf/shims",
            home + "/.local/share/mise/shims",
            home + "/Library/pnpm",
            home + "/.local/share/pnpm",
            home + "/.bun/bin"
        ]
        dirs += versionedBins(root: home + "/.nvm/versions/node", suffix: "bin", fileManager: fileManager)
        dirs += versionedBins(root: home + "/.fnm/node-versions", suffix: "installation/bin", fileManager: fileManager)
        return dirs
    }

    private static func versionedBins(root: String, suffix: String, fileManager: FileManager) -> [String] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: root) else { return [] }
        return names
            .filter { !$0.hasPrefix(".") }
            .sorted { compareVersions($0, $1) == .orderedDescending }
            .map { "\(root)/\($0)/\(suffix)" }
    }

    private static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            let trimmed = s.hasPrefix("v") || s.hasPrefix("V") ? String(s.dropFirst()) : s
            return trimmed.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let a = parts(lhs), b = parts(rhs)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return lhs.compare(rhs)
    }

    private static func isRunnableFile(_ path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: path)
    }

    public static func resolve(command: String, customPath: String,
                               home: String = NSHomeDirectory(),
                               searchDirectories: [String]? = nil,
                               fileManager: FileManager = .default) -> URL? {
        let hasControl = customPath.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
        let trimmed = customPath.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if hasControl || !trimmed.isEmpty {
            guard validateCustomPath(customPath) else { return nil }
            let expanded = expandPath(trimmed, home: home)
            return isRunnableFile(expanded, fileManager: fileManager) ? URL(fileURLWithPath: expanded) : nil
        }
        let directories = searchDirectories ?? defaultDirectories(home: home, fileManager: fileManager)
        for directory in directories {
            let candidate = directory.hasSuffix("/") ? directory + command : directory + "/" + command
            if isRunnableFile(candidate, fileManager: fileManager) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    /// Ensures `#!/usr/bin/env node` CLIs still locate Node when Picnic launches from Finder.
    public static func childEnvironment(for executable: URL,
                                        base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let resolvedDir = executable.resolvingSymlinksInPath().deletingLastPathComponent().path
        let directDir = executable.deletingLastPathComponent().path
        let existing = (base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":").map(String.init)
        var ordered = [String]()
        for entry in [directDir, resolvedDir, "/opt/homebrew/bin", "/usr/local/bin"] + existing {
            if !entry.isEmpty, !ordered.contains(entry) { ordered.append(entry) }
        }
        env["PATH"] = ordered.joined(separator: ":")
        return env
    }
}
