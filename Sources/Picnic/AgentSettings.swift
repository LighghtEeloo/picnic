import AppKit
import SwiftUI
import PicnicCore

struct AgentSettings: View {
    let reader: Reader
    @State private var draft: TranslationSettings
    @State private var lookups = [TranslationProvider: CatalogLookup]()
    /// Catalogs saved by earlier reads. They only suggest choices; see `ModelCatalog`.
    @State private var saved: [TranslationProvider: ModelCatalog]
    @State private var customizing = false
    @FocusState private var editingModel: Bool

    init(reader: Reader) {
        self.reader = reader
        _draft = State(initialValue: reader.settings)
        _saved = State(initialValue: Dictionary(uniqueKeysWithValues: TranslationProvider.allCases.compactMap { item in
            reader.catalogs.load(item).map { (item, $0) }
        }))
    }

    /// A catalog read for one provider in this window. It survives switching providers
    /// while its source stays unchanged, and it alone decides which models can be saved.
    private struct CatalogLookup {
        enum State {
            case loading(Task<Void, Never>)
            case loaded([ModelChoice])
            case failed(String)
        }
        let source: CatalogSource
        var state: State
    }

    private enum ModelItem: Hashable {
        case choice(String)
        case custom
    }

    private var provider: TranslationProvider { draft.provider }
    private var active: ProviderConfig { draft.active }
    private var argv: [String]? { try? draft.arguments() }
    private var resolvedBinary: URL? { draft.resolvedExecutable() }

    private var catalogState: CatalogLookup.State? {
        lookups[provider].flatMap { $0.source == active.catalogSource ? $0.state : nil }
    }

    private var remembered: ModelCatalog? {
        saved[provider].flatMap { $0.source == active.catalogSource ? $0 : nil }
    }

    private var catalog: [ModelChoice]? {
        if case let .loaded(choices) = catalogState { choices } else { nil }
    }

    private var loading: Bool {
        if case .loading = catalogState { true } else { false }
    }

    private var choices: [ModelChoice] { catalog ?? provider.choices(from: remembered?.models ?? []) }
    private var matchedChoice: ModelChoice? { draft.choice(in: choices) }
    private var issue: ModelIssue? {
        if let catalog { return draft.issue(in: catalog) }
        guard !customizing, matchedChoice?.requiresEffort == true, draft.effort(for: matchedChoice).isEmpty
        else { return nil }
        return .missingEffort
    }

    private var modelProblem: String? {
        if case let .failed(message) = catalogState { return message }
        return issue?.message
    }

    private var modelItem: Binding<ModelItem> {
        Binding(
            get: { customizing ? .custom : matchedChoice.map { .choice($0.id) } ?? .custom },
            set: { item in
                switch item {
                case .custom:
                    customizing = true
                    editingModel = true
                case let .choice(id):
                    customizing = false
                    if let choice = choices.first(where: { $0.id == id }) {
                        let effort = draft.effort(for: matchedChoice)
                        draft.pick(choice, keeping: effort)
                    }
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("翻译设置", systemImage: "slider.horizontal.3").font(.title2.bold())
                Spacer()
                Text(provider.protocolLabel).foregroundStyle(Color.muted)
            }
            Picker("翻译服务", selection: $draft.provider) {
                ForEach(TranslationProvider.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
            .onChange(of: draft.provider) { customizing = false }

            Divider()

            if provider == .custom {
                Text("选择可信的本机程序，或切换到上方的内置服务。")
                    .font(.headline)
                Text("程序从标准输入读取一行 JSON，包含书页图片（pngBase64）和翻译指令（prompt）。按指令将每句译文以一行 JSON 写到标准输出，成功后以状态码 0 退出。")
                    .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("模型与档位").font(.headline)
                modelRow
                effortRow
                VStack(alignment: .leading, spacing: 4) {
                    if let modelProblem {
                        Text(modelProblem).foregroundStyle(Color.persimmon)
                    } else if let catalog {
                        let count = catalog.filter { !$0.id.isEmpty }.count
                        Text("已从 \(provider.displayName) 读取 \(count) 个可用模型，列表外的模型不能保存。")
                            .foregroundStyle(Color.muted)
                    } else if let remembered {
                        let time = remembered.readAt.formatted(date: .abbreviated, time: .shortened)
                        Text("列表来自 \(time) 的读取，仅供挑选；点 ↻ 重新读取后才核对所选模型。")
                            .foregroundStyle(Color.muted)
                    }
                    Text(provider.modelHelp).foregroundStyle(Color.muted)
                }
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Text("可执行文件与参数").font(.headline)
                Spacer()
                Stepper("超时  \(active.timeoutSeconds) 秒", value: $draft.active.timeoutSeconds, in: 15...300, step: 15)
                    .fixedSize()
            }

            HStack {
                Text("可执行文件").frame(width: 76, alignment: .leading)
                TextField(provider == .custom ? "绝对路径或以 ~/ 开头的路径" : "留空自动查找 \(provider.command)",
                          text: $draft.active.executablePath)
                    .font(.body.monospaced())
                Button("选择…") { chooseExecutable() }
            }

            HStack(spacing: 6) {
                if let url = resolvedBinary {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("已找到：" + url.path).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.muted).help(url.path)
                } else if provider == .custom {
                    Text(active.trimmedExecutablePath.isEmpty ? "尚未配置，首次翻译前请先选择程序。" : "文件不存在或没有执行权限。")
                        .foregroundStyle(active.trimmedExecutablePath.isEmpty ? Color.muted : Color.persimmon)
                } else {
                    Circle().fill(Color.persimmon).frame(width: 7, height: 7)
                    Text("未找到 \(provider.command)，请先安装或在上方指定可执行文件路径。")
                        .foregroundStyle(Color.persimmon)
                }
            }
            .font(.callout)

            HStack {
                Text("额外参数").frame(width: 76, alignment: .leading)
                TextField("可选", text: $draft.active.flags)
                    .font(.body.monospaced())
            }
            Text(provider.flagsHelp)
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)

            commandPreview

            HStack {
                Button("恢复默认") {
                    draft.resetActive()
                    customizing = false
                }
                Spacer()
                Button("取消") { reader.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("保存") { reader.saveSettings(draft) }
                    .buttonStyle(ActionStyle(primary: true))
                    .disabled(argv == nil || issue != nil || loading ||
                              (provider == .custom && !active.trimmedExecutablePath.isEmpty && resolvedBinary == nil))
            }
        }
        .padding(26).frame(width: 640)
        .onDisappear {
            for lookup in lookups.values {
                if case let .loading(task) = lookup.state { task.cancel() }
            }
        }
    }

    /// One picker for every way to name a model: the account default, the listed models, or a custom ID.
    private var modelRow: some View {
        HStack(spacing: 8) {
            Text("模型").frame(width: 76, alignment: .leading)
            Picker("模型", selection: modelItem) {
                ForEach(choices) { choice in
                    Text(title(of: choice)).tag(ModelItem.choice(choice.id))
                }
                Divider()
                Text("自定义…").tag(ModelItem.custom)
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            if modelItem.wrappedValue == .custom {
                TextField(provider.modelPlaceholder, text: Binding(
                    get: { active.modelID },
                    set: { draft.active.modelID = $0; draft.active.effort = "" }
                ))
                    .font(.body.monospaced()).focused($editingModel)
            } else {
                Spacer()
            }
            if provider.supportsModelCatalog {
                Button { fetchModels() } label: {
                    if loading {
                        ProgressView().controlSize(.small).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
                    }
                }
                .disabled(loading)
                .help("读取可用模型：仅打开空会话读取 \(provider.displayName) 的模型列表，不发送书页或翻译请求")
            }
        }
    }

    private var effortRow: some View {
        let choice = matchedChoice
        let effort = draft.effort(for: choice)
        return HStack(spacing: 8) {
            Text("思考档位").frame(width: 76, alignment: .leading)
            if provider == .claude && !active.trimmedModelID.isEmpty {
                TextField("可选，手填值未经核对", text: $draft.active.effort).frame(width: 220)
            } else if let choice, !choice.efforts.isEmpty {
                Picker("思考档位", selection: Binding(
                    get: { effort }, set: { draft.pick(choice, keeping: $0) }
                )) {
                    Text(choice.requiresEffort ? "请选择" : "默认").tag("")
                    if !effort.isEmpty && !choice.efforts.contains(effort) {
                        Text("\(effort)（未列出）").tag(effort).disabled(true)
                    }
                    ForEach(choice.efforts, id: \.self) { level in
                        Text(level).tag(level)
                    }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            } else if !effort.isEmpty {
                Text("\(effort)（已保存，未核对）").foregroundStyle(Color.muted)
                Button("清除") { draft.active.effort = "" }
            } else {
                Text(active.trimmedModelID.isEmpty ? "档位随账号默认" : "未读取到可选档位").foregroundStyle(Color.muted)
            }
            Spacer()
        }
    }

    private func title(of choice: ModelChoice) -> String {
        guard !choice.id.isEmpty else { return choice.label }
        if choice.label.caseInsensitiveCompare(choice.id) == .orderedSame { return choice.id }
        return "\(choice.label)  ·  \(choice.id)"
    }

    private var commandPreview: some View {
        let tokens = active.flags.split(whereSeparator: \.isWhitespace)
        let hasModelOrEffortFlag = tokens.contains {
            $0 == "--model" || $0.hasPrefix("--model=") || $0 == "--effort" || $0.hasPrefix("--effort=") || $0 == "-m"
        }
        return VStack(alignment: .leading, spacing: 6) {
            if provider == .custom && active.trimmedExecutablePath.isEmpty {
                Text(provider.cloudNotice).foregroundStyle(Color.muted)
            } else if let argv {
                let binary = active.trimmedExecutablePath.isEmpty ? provider.command : active.trimmedExecutablePath
                let displayArgs = argv.map { arg in
                    if arg.isEmpty { return "\"\"" }
                    return arg.contains(where: \.isWhitespace) ? "\"\(arg)\"" : arg
                }
                let displayBin = binary.contains(where: \.isWhitespace) ? "\"\(binary)\"" : binary
                Text(([displayBin] + displayArgs).joined(separator: " "))
                Text(sessionSummary).foregroundStyle(Color.persimmon)
            } else if provider != .custom && hasModelOrEffortFlag {
                Text("模型 ID 与思考档位请在上方设置，不要写在额外参数中。")
                    .foregroundStyle(Color.persimmon)
            } else {
                Text(TranslationError.parameters.message(for: provider)).foregroundStyle(Color.persimmon)
            }
        }
        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.desk, in: RoundedRectangle(cornerRadius: 9))
    }

    private var sessionSummary: String {
        let model = active.trimmedModelID
        switch provider {
        case .custom:
            return provider.cloudNotice
        case .agy:
            return "ACP  →  " + (model.isEmpty ? "默认模型  ·  默认档位" : model)
        case .codex:
            let m = model.isEmpty ? "默认模型" : model
            let e = active.effort.isEmpty ? "默认档位" : active.effort
            return "App Server  →  \(m)  ·  \(e)"
        case .claude:
            let m = model.isEmpty ? "默认模型" : model
            let e = active.effort.isEmpty ? "默认档位" : active.effort
            return "Stream JSON  →  \(m)  ·  \(e)"
        }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "选择 \(provider.displayName) 可执行文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if let existing = resolvedBinary {
            panel.directoryURL = existing.deletingLastPathComponent()
        } else {
            panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        }
        if panel.runModal() == .OK, let url = panel.url {
            draft.active.executablePath = url.path
        }
    }

    private func fetchModels() {
        guard provider.supportsModelCatalog, !loading else { return }
        let selected = provider
        let source = active.catalogSource
        let store = reader.catalogs
        var query = draft
        // Let a user recover from an invalid hand-typed model or effort by opening the catalog.
        query.active.modelID = ""
        query.active.effort = ""
        query.active.timeoutSeconds = 20
        let agent = AgentTranslator(settings: query)
        if case let .loading(previous) = lookups[selected]?.state { previous.cancel() }
        let task = Task {
            let state: CatalogLookup.State
            var models = [ModelOption]()
            do {
                models = try await agent.availableModels()
                state = .loaded(selected.choices(from: models))
            } catch {
                state = .failed((error as? TranslationError)?.message(for: selected) ?? "无法读取可用模型。")
            }
            guard !Task.isCancelled else { return }
            lookups[selected] = CatalogLookup(source: source, state: state)
            // A cache that cannot be written only means the next window starts without this list.
            if !models.isEmpty { try? store.save(models, from: source, for: selected) }
        }
        lookups[selected] = CatalogLookup(source: source, state: .loading(task))
    }
}
