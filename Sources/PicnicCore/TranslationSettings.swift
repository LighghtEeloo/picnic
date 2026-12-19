import Foundation

public struct ModelOption: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let displayName: String?
    public let supportedEfforts: [String]
    public let supportsImage: Bool
    /// Only set when ACP identified the family of this exact catalog entry.
    public let agyFamily: String?

    public init(id: String, displayName: String? = nil, supportedEfforts: [String] = [],
                supportsImage: Bool = true, agyFamily: String? = nil) {
        self.id = id
        self.displayName = displayName
        var seen = Set<String>()
        self.supportedEfforts = supportedEfforts.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.supportsImage = supportsImage
        self.agyFamily = agyFamily
    }

    var agyEffort: String? {
        guard let agyFamily, id.hasPrefix(agyFamily + "-") else { return nil }
        return String(id.dropFirst(agyFamily.count + 1))
    }
}

/// One entry of the settings model picker, with the thinking levels it accepts.
/// For agy, `id` is the model family; the level travels as the suffix of the stored model ID.
public struct ModelChoice: Equatable, Sendable, Identifiable {
    /// Empty for the account default, which leaves the model to the CLI.
    public let id: String
    public let label: String
    /// CLI order, without a synthetic default or inferred cost ranking.
    public let efforts: [String]
    public let requiresEffort: Bool
}

/// Why a model selection cannot be saved against the catalog a CLI reported.
public enum ModelIssue: Equatable, Sendable {
    case unavailable
    case missingEffort
    case unsupportedEffort

    public var message: String {
        switch self {
        case .unavailable: "当前账号不提供此模型，请从列表中选择。"
        case .missingEffort: "请选择该模型的思考档位。"
        case .unsupportedEffort: "模型目录未列出当前思考档位，请重新选择。"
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

    public func choices(from catalog: [ModelOption]) -> [ModelChoice] {
        let account = ModelChoice(id: "", label: "账号默认", efforts: [], requiresEffort: false)
        switch self {
        case .custom: return []
        case .claude: return [account]
        case .agy:
            let groups = Dictionary(grouping: catalog) { $0.agyFamily ?? $0.id }
            var seen = Set<String>()
            return [account] + catalog.compactMap { option in
                let id = option.agyFamily ?? option.id
                guard seen.insert(id).inserted, let entries = groups[id] else { return nil }
                let levels = entries.compactMap(\.agyEffort)
                return ModelChoice(id: id, label: id, efforts: levels,
                                   requiresEffort: !entries.contains { $0.id == id })
            }
        case .codex:
            return [account] + catalog.map { option in
                let name = option.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? option.id
                return ModelChoice(id: option.id, label: name, efforts: option.supportedEfforts, requiresEffort: false)
            }
        }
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
        case .claude: "「账号默认」沿用 Claude Code 的默认模型与档位。自定义模型可手填档位，留空沿用默认。Picnic 无法预先核对手填值。禁用所有内置工具、MCP 与会话保存。"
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

    public var trimmedModelID: String { modelID.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedExecutablePath: String { executablePath.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public struct TranslationSettings: Codable, Equatable, Sendable {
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

    /// Match a stored full ID only against variants actually present in this catalog.
    public func choice(in catalog: [ModelChoice]) -> ModelChoice? {
        let id = active.trimmedModelID
        if let exact = catalog.first(where: { $0.id == id }) { return exact }
        guard provider == .agy else { return nil }
        return catalog.first { choice in choice.efforts.contains { choice.id + "-" + $0 == id } }
    }

    public func effort(for choice: ModelChoice?) -> String {
        guard provider == .agy else { return active.effort }
        guard let choice else { return "" }
        let id = active.trimmedModelID
        return choice.efforts.first { choice.id + "-" + $0 == id } ?? ""
    }

    /// A missing level on a family that requires one stays unselected until the reader chooses.
    public mutating func pick(_ choice: ModelChoice, keeping effort: String = "") {
        guard provider != .custom else { return }
        let level = choice.efforts.contains(effort) ? effort : ""
        active.modelID = provider == .agy && !level.isEmpty ? choice.id + "-" + level : choice.id
        active.effort = provider == .agy ? "" : level
    }

    public func issue(in catalog: [ModelChoice]) -> ModelIssue? {
        guard let choice = choice(in: catalog) else { return .unavailable }
        let level = effort(for: choice)
        if level.isEmpty { return choice.requiresEffort ? .missingEffort : nil }
        return choice.efforts.contains(level) ? nil : .unsupportedEffort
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
        guard provider != .custom else { return provider.displayName }
        let model = active.trimmedModelID
        var parts = [provider.shortName, model.isEmpty ? "默认" : model]
        if !active.effort.isEmpty { parts.append(active.effort) }
        return parts.joined(separator: " · ")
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
                parts.append("\(base) (\(config.effort))")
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
        case .codex, .claude:
            guard (model.isEmpty || Self.isModelIdentifier(model)),
                  (effort.isEmpty || Self.isIdentifier(effort))
            else { throw TranslationError.parameters }
            if selected == .codex { return try Self.codexArguments(flags: config.flags) }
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
