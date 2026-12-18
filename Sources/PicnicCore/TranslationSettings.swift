import Foundation

public struct ModelOption: Codable, Equatable, Hashable, Sendable, Identifiable {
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

/// One entry of the settings model picker, with the thinking levels it accepts.
/// For agy, `id` is the model family; the level travels as the suffix of the stored model ID.
public struct ModelChoice: Equatable, Sendable, Identifiable {
    /// Empty for the account default, which leaves the model to the CLI.
    public let id: String
    public let label: String
    /// Accepted levels in the provider's order. The account default is offered separately.
    public let efforts: [String]
}

/// Why a model selection cannot be saved against the catalog a CLI reported.
public enum ModelIssue: Equatable, Sendable {
    case unavailable
    case unsupportedEffort

    public var message: String {
        switch self {
        case .unavailable: "当前账号不提供此模型，请从列表中选择。"
        case .unsupportedEffort: "所选模型不支持当前思考档位，请重新选择。"
        }
    }
}

public enum TranslationProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case custom
    case agy
    case codex
    case claude

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .custom: "自定义命令"
        case .agy: "Antigravity"
        case .codex: "Codex"
        case .claude: "Claude Code"
        }
    }

    public var shortName: String {
        switch self {
        case .custom: displayName
        case .agy: "agy"
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    public var command: String { rawValue }

    public var protocolLabel: String {
        switch self {
        case .custom: "标准输入输出  /  JSONL"
        case .agy: "Antigravity CLI  /  ACP"
        case .codex: "Codex CLI  /  App Server"
        case .claude: "Claude Code  /  Stream JSON"
        }
    }

    public var supportsModelCatalog: Bool {
        self == .agy || self == .codex
    }

    public var effortLevels: [String] {
        switch self {
        case .custom: []
        case .agy: ["low", "medium", "high", "xhigh"]
        case .codex: ["low", "medium", "high", "xhigh"]
        case .claude: ["low", "medium", "high", "xhigh", "max"]
        }
    }

    /// Codex and Claude Code can leave the level to the account for any model. agy carries the level in the
    /// model ID, so a listed family needs one of its levels and only the account default leaves both to the session.
    public var levelHasDefault: Bool { self == .codex || self == .claude }

    private var accountDefault: ModelChoice {
        ModelChoice(id: "", label: "账号默认", efforts: levelHasDefault ? effortLevels : [])
    }

    /// Choices from a CLI catalog, led by the account default. Picnic lists no models of its own,
    /// so an empty catalog offers only the account default. agy IDs that differ only in their level suffix
    /// fold into one family, and levels outside `effortLevels` are dropped because the command line would reject them.
    public func choices(from catalog: [ModelOption]) -> [ModelChoice] {
        switch self {
        case .custom: return []
        case .agy:
            let split = catalog.map { ProviderConfig(modelID: $0.id) }.map { ($0.agyFamily, $0.agyEffort) }
            let families = split.map(\.0).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return [accountDefault] + families.map { family in
                let levels = split.filter { $0.0 == family }.compactMap(\.1)
                return ModelChoice(id: family, label: Self.agyFamilyName(family),
                                   efforts: effortLevels.filter(levels.contains))
            }
        case .codex, .claude:
            return [accountDefault] + catalog.map { option in
                let name = option.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? option.id
                let efforts = option.supportedEfforts.isEmpty
                    ? effortLevels : effortLevels.filter(option.supportedEfforts.contains)
                return ModelChoice(id: option.id, label: name, efforts: efforts)
            }
        }
    }

    /// Levels the effort control offers, led by the account default (`""`) where the provider has one
    /// or the model has no levels. A custom ID (`nil`) offers every level the provider accepts.
    public func effortOptions(for choice: ModelChoice?) -> [String] {
        guard self != .custom else { return [] }
        let levels = choice?.efforts ?? effortLevels
        return levelHasDefault || levels.isEmpty ? [""] + levels : levels
    }

    /// Short name of an agy model family.
    public static func agyFamilyName(_ family: String) -> String {
        family.replacingOccurrences(of: "gemini-4-", with: "").capitalized
    }

    public var modelPlaceholder: String {
        switch self {
        case .custom: ""
        case .agy, .codex: "完整模型 ID"
        case .claude: "别名或完整模型 ID"
        }
    }

    public var modelHelp: String {
        switch self {
        case .custom: "模型与档位由命令决定。"
        case .agy: "「账号默认」沿用 agy 会话的默认模型与档位；其他模型请点 ↻ 读取，或选「自定义」填写。模型和档位由 ACP 会话设置，不会自动换档；读取可用模型只建空会话，不发送书页。"
        case .codex: "「账号默认」沿用 Codex 的默认模型与档位；其他模型请点 ↻ 读取，或选「自定义」填写。经 codex app-server 逐句流式返回，禁用工具与联网搜索。"
        case .claude: "「账号默认」沿用 Claude Code 的默认模型与档位，其他模型请选「自定义」填写别名或完整 ID。禁用所有内置工具、MCP 与会话保存。"
        }
    }

    public var flagsHelp: String {
        switch self {
        case .custom: "用空格分隔参数，不解析引号或 shell 语法。参数会保存在本机，请勿填写密钥。"
        case .agy: "空格分隔。支持 --agent 名称（指定 Agent）、--process-per-session（独立进程）和 --stdio。隔离、权限和日志选项固定，不执行 shell。"
        case .codex: "空格分隔。支持 --enable 特性、--disable 特性 和 --strict-config。模型与档位通过 App Server 会话设置，不执行 shell。"
        case .claude: "空格分隔。支持 --safe-mode（忽略用户自定义配置）和 --max-budget-usd 金额。工具禁用、MCP 隔离与无落盘选项固定，不执行 shell。"
        }
    }

    public var cloudNotice: String {
        switch self {
        case .custom: "请仅使用可信的命令。程序可访问本机文件和网络，可能上传书页或产生费用。"
        case .agy: "Antigravity 可能在云端处理、保留会话并消耗额度。停止请求不一定停止计费。"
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
    public var custom: ProviderConfig
    public var agy: ProviderConfig
    public var codex: ProviderConfig
    public var claude: ProviderConfig

    public init(provider: TranslationProvider = .custom,
                custom: ProviderConfig = .init(),
                agy: ProviderConfig = .init(),
                codex: ProviderConfig = .init(),
                claude: ProviderConfig = .init()) {
        self.provider = provider
        self.custom = custom
        self.agy = agy
        self.codex = codex
        self.claude = claude
    }

    private enum CodingKeys: String, CodingKey {
        case provider, custom, agy, codex, claude
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let rawProvider = try fields.decodeIfPresent(String.self, forKey: .provider)
        provider = rawProvider.flatMap(TranslationProvider.init(rawValue:)) ?? .custom
        custom = try fields.decodeIfPresent(ProviderConfig.self, forKey: .custom) ?? .init()
        agy = try fields.decodeIfPresent(ProviderConfig.self, forKey: .agy) ?? .init()
        codex = try fields.decodeIfPresent(ProviderConfig.self, forKey: .codex) ?? .init()
        claude = try fields.decodeIfPresent(ProviderConfig.self, forKey: .claude) ?? .init()
    }

    public subscript(_ provider: TranslationProvider) -> ProviderConfig {
        get {
            switch provider {
            case .custom: custom
            case .agy: agy
            case .codex: codex
            case .claude: claude
            }
        }
        set {
            switch provider {
            case .custom: custom = newValue
            case .agy: agy = newValue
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
        self[provider] = ProviderConfig()
    }

    /// The model the picker shows for the active provider; for agy, the family without its level suffix.
    public var pickedModel: String { provider == .agy ? active.agyFamily : active.trimmedModelID }

    public var pickedEffort: String { provider == .agy ? active.agyEffort ?? "" : active.effort }

    /// Selects a model and keeps the current level when the model accepts it. Otherwise falls back to the
    /// first offered level: the account default, or for agy the lowest level, never a pricier one.
    public mutating func pick(_ choice: ModelChoice) {
        let options = provider.effortOptions(for: choice)
        guard !options.isEmpty else { return }
        let effort = options.contains(pickedEffort) ? pickedEffort : options[0]
        switch provider {
        case .custom: return
        case .agy:
            active.modelID = effort.isEmpty ? choice.id : choice.id + "-" + effort
        case .codex, .claude:
            active.modelID = choice.id
            active.effort = effort
        }
    }

    public mutating func pick(effort: String) {
        switch provider {
        case .custom: return
        case .agy: active.modelID = effort.isEmpty ? active.agyFamily : active.agyFamily + "-" + effort
        case .codex, .claude: active.effort = effort
        }
    }

    /// Checks the active selection against the choices a CLI catalog reported.
    public func issue(in catalog: [ModelChoice]) -> ModelIssue? {
        guard let choice = catalog.first(where: { $0.id == pickedModel }) else { return .unavailable }
        return provider.effortOptions(for: choice).contains(pickedEffort) ? nil : .unsupportedEffort
    }

    /// Migrates pre-multi-provider `agySettings` payloads without discarding user preferences.
    public static func decodeLegacyAgy(_ data: Data) -> TranslationSettings? {
        struct LegacyAgy: Decodable {
            let modelID: String?
            let flags: String?
            let timeoutSeconds: Int?
        }
        guard let legacy = try? JSONDecoder().decode(LegacyAgy.self, from: data) else { return nil }
        var settings = TranslationSettings(provider: .agy)
        if let modelID = legacy.modelID { settings.agy.modelID = modelID }
        if let flags = legacy.flags { settings.agy.flags = flags }
        if let timeout = legacy.timeoutSeconds { settings.agy.timeoutSeconds = timeout }
        guard (try? settings.arguments(for: .agy)) != nil else { return nil }
        return settings
    }

    public var label: String {
        let config = active
        switch provider {
        case .custom:
            return provider.displayName
        case .agy:
            guard !config.trimmedModelID.isEmpty else { return "agy · 默认" }
            let name = TranslationProvider.agyFamilyName(config.agyFamily)
            let level = config.agyEffort.map(TranslationProvider.effortLabel)
            let model = [name, level].compactMap { $0 }.joined(separator: " · ")
            return "agy · " + model
        case .codex:
            let id = config.trimmedModelID
            let name = id.isEmpty ? "默认" : id
            let level = config.effort.isEmpty ? nil : TranslationProvider.effortLabel(config.effort)
            return (["Codex", name] + [level].compactMap { $0 }).joined(separator: " · ")
        case .claude:
            let id = config.trimmedModelID
            // An alias such as `sonnet` is a bare word; a full ID drops its `claude-` prefix.
            let name: String = if id.isEmpty { "默认" }
                else if id.allSatisfy(\.isLetter) { id.capitalized }
                else { id.replacingOccurrences(of: "claude-", with: "") }
            let level = config.effort.isEmpty ? nil : TranslationProvider.effortLabel(config.effort)
            return (["Claude", name] + [level].compactMap { $0 }).joined(separator: " · ")
        }
    }

    public var targetSummary: String {
        let config = active
        let model = config.trimmedModelID
        var parts = [provider.displayName]
        switch provider {
        case .custom:
            parts.append(config.trimmedExecutablePath.isEmpty ? "未配置" : config.trimmedExecutablePath)
        case .agy:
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
        if provider == .custom && active.trimmedExecutablePath.isEmpty { return nil }
        return CLIExecutable.resolve(command: provider.command, customPath: active.executablePath,
                                     home: home, searchDirectories: searchDirectories)
    }

    /// Pass argv directly to Process. Only the three built-in protocols impose provider-specific flag lists.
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
        case .custom:
            guard model.isEmpty, effort.isEmpty,
                  !config.flags.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw TranslationError.parameters }
            return config.flags.split(whereSeparator: \.isWhitespace).map(String.init)
        case .agy:
            guard model.isEmpty || Self.isIdentifier(model), effort.isEmpty else { throw TranslationError.parameters }
            return try Self.agyArguments(flags: config.flags)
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
