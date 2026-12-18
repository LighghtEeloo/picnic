import AppKit
import SwiftUI
import PicnicCore

struct AgentSettings: View {
    let reader: Reader
    @State private var draft: TranslationSettings
    @State private var catalog = [ModelOption]()
    @State private var lookup: Task<Void, Never>?
    @State private var failure: String?

    init(reader: Reader) {
        self.reader = reader
        _draft = State(initialValue: reader.settings)
    }

    private var provider: TranslationProvider { draft.provider }
    private var active: ProviderConfig { draft.active }
    private var argv: [String]? { try? draft.arguments() }
    private var resolvedBinary: URL? { draft.resolvedExecutable() }

    private var unavailable: Bool {
        let model = active.trimmedModelID
        guard !catalog.isEmpty, !model.isEmpty else { return false }
        return !catalog.contains { $0.id == model }
    }

    private var unsupportedEffort: Bool {
        guard provider == .codex, !active.effort.isEmpty, !catalog.isEmpty else { return false }
        let model = active.trimmedModelID
        guard !model.isEmpty, let entry = catalog.first(where: { $0.id == model }),
              !entry.supportedEfforts.isEmpty else { return false }
        return !entry.supportedEfforts.contains(active.effort)
    }

    private var modelBinding: Binding<String> {
        Binding(get: { draft.active.modelID }, set: { draft.active.modelID = $0 })
    }

    private var effortBinding: Binding<String> {
        Binding(get: { draft.active.effort }, set: { draft.active.effort = $0 })
    }

    private var flagsBinding: Binding<String> {
        Binding(get: { draft.active.flags }, set: { draft.active.flags = $0 })
    }

    private var executableBinding: Binding<String> {
        Binding(get: { draft.active.executablePath }, set: { draft.active.executablePath = $0 })
    }

    private var timeoutBinding: Binding<Int> {
        Binding(get: { draft.active.timeoutSeconds }, set: { draft.active.timeoutSeconds = $0 })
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
            .onChange(of: draft.provider) { resetLookup() }

            Divider()

            HStack {
                Text(provider.effortLevels.isEmpty ? "模型" : "模型与档位").font(.headline)
                Spacer()
                if provider.supportsModelCatalog {
                    if lookup != nil { ProgressView().controlSize(.small) }
                    Button { fetchModels() } label: {
                        Label("读取可用模型", systemImage: "arrow.clockwise")
                    }
                    .disabled(lookup != nil)
                    .help("仅打开空会话读取 \(provider.displayName) 的可用模型，不发送书页或翻译请求")
                }
            }

            presetAndEffortRow

            HStack {
                Text("模型 ID").frame(width: 76, alignment: .leading)
                TextField(provider.modelPlaceholder, text: modelBinding).font(.body.monospaced())
                if !catalog.isEmpty {
                    Menu("可用模型（\(catalog.count)）") {
                        if provider != .agy {
                            Button("账号默认") { draft.active.modelID = "" }
                            Divider()
                        }
                        ForEach(catalog) { option in
                            let title = if let name = option.displayName, !name.isEmpty, name != option.id {
                                "\(option.id)  ·  \(name)"
                            } else {
                                option.id
                            }
                            Button(title) {
                                draft.active.modelID = option.id
                                if provider == .codex, !draft.active.effort.isEmpty,
                                   !option.supportedEfforts.isEmpty,
                                   !option.supportedEfforts.contains(draft.active.effort) {
                                    draft.active.effort = ""
                                }
                            }
                        }
                    }.fixedSize()
                }
            }
            Text(provider.modelHelp)
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Text("可执行文件与参数").font(.headline)
                Spacer()
                Stepper("超时  \(active.timeoutSeconds) 秒", value: timeoutBinding, in: 15...300, step: 15)
                    .fixedSize()
            }

            HStack {
                Text("可执行文件").frame(width: 76, alignment: .leading)
                TextField("留空自动查找 \(provider.command)", text: executableBinding)
                    .font(.body.monospaced())
                    .onChange(of: active.executablePath) { resetLookup() }
                Button("选择…") { chooseExecutable() }
            }

            HStack(spacing: 6) {
                if let url = resolvedBinary {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("已找到：" + url.path).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.muted).help(url.path)
                } else {
                    Circle().fill(Color.persimmon).frame(width: 7, height: 7)
                    Text("未找到 \(provider.command)，请先安装或在上方指定可执行文件路径。")
                        .foregroundStyle(Color.persimmon)
                }
            }
            .font(.callout)

            HStack {
                Text("额外参数").frame(width: 76, alignment: .leading)
                TextField(provider.flagsPlaceholder, text: flagsBinding)
                    .font(.body.monospaced())
                    .onChange(of: active.flags) { resetLookup() }
            }
            Text(provider.flagsHelp)
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)

            commandPreview

            if let failure {
                Text(failure).foregroundStyle(Color.persimmon)
            } else if unavailable {
                Text("当前会话不提供此模型 ID，请从可用模型中选择。").foregroundStyle(Color.persimmon)
            } else if unsupportedEffort {
                Text("当前所选模型不支持该思考档位，请改为「默认」或其他档位。").foregroundStyle(Color.persimmon)
            }

            HStack {
                Button("恢复默认") {
                    draft.resetActive()
                    resetLookup()
                }
                Spacer()
                Button("取消") { reader.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("保存") { reader.saveSettings(draft) }
                    .buttonStyle(ActionStyle(primary: true))
                    .disabled(argv == nil || unavailable || unsupportedEffort || lookup != nil)
            }
        }
        .padding(26).frame(width: 640)
        .onDisappear { lookup?.cancel() }
    }

    @ViewBuilder
    private var presetAndEffortRow: some View {
        switch provider {
        case .agy:
            HStack(spacing: 10) {
                ForEach(provider.presets) { preset in
                    Button(preset.label) {
                        draft.active.modelID = preset.modelID + "-" + (active.agyEffort ?? "low")
                    }
                    .buttonStyle(ActionStyle(primary: active.agyFamily == preset.modelID))
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.desk))
                }
                Spacer()
                Picker("思考档位", selection: Binding(
                    get: { active.agyEffort ?? "" },
                    set: { draft.active.modelID = active.agyFamily + "-" + $0 }
                )) {
                    ForEach(TranslationProvider.agy.effortLevels, id: \.self) { level in
                        Text(TranslationProvider.effortLabel(level)).tag(level)
                    }
                    if active.agyEffort == nil { Text("无").tag("") }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 288)
                .disabled(active.agyEffort == nil)
            }
        case .gemini:
            HStack(spacing: 8) {
                ForEach(provider.presets) { preset in
                    Button(preset.label) { draft.active.modelID = preset.modelID }
                        .buttonStyle(ActionStyle(primary: active.trimmedModelID == preset.modelID))
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.desk))
                }
                Spacer()
            }
        case .codex, .claude:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(provider.presets) { preset in
                        Button(preset.label) { draft.active.modelID = preset.modelID }
                            .buttonStyle(ActionStyle(primary: active.trimmedModelID == preset.modelID))
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.desk))
                    }
                    Spacer()
                }
                HStack {
                    Text("思考档位").frame(width: 76, alignment: .leading)
                    Picker("思考档位", selection: effortBinding) {
                        Text("默认").tag("")
                        ForEach(provider.effortLevels, id: \.self) { level in
                            Text(TranslationProvider.effortLabel(level)).tag(level)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
            }
        }
    }

    private var commandPreview: some View {
        let tokens = active.flags.split(whereSeparator: \.isWhitespace)
        let hasModelOrEffortFlag = tokens.contains {
            $0 == "--model" || $0.hasPrefix("--model=") || $0 == "--effort" || $0.hasPrefix("--effort=") || $0 == "-m"
        }
        return VStack(alignment: .leading, spacing: 6) {
            if let argv {
                let binary = active.trimmedExecutablePath.isEmpty ? provider.command : active.trimmedExecutablePath
                let displayArgs = argv.map { arg in
                    if arg.isEmpty { return "\"\"" }
                    return arg.contains(where: \.isWhitespace) ? "\"\(arg)\"" : arg
                }
                let displayBin = binary.contains(where: \.isWhitespace) ? "\"\(binary)\"" : binary
                Text(([displayBin] + displayArgs).joined(separator: " "))
                Text(sessionSummary).foregroundStyle(Color.persimmon)
            } else if hasModelOrEffortFlag {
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
        case .agy:
            return "ACP  →  " + model
        case .gemini:
            return "ACP  →  " + (model.isEmpty ? "默认模型" : model)
        case .codex:
            let m = model.isEmpty ? "默认模型" : model
            let e = active.effort.isEmpty ? "默认档位" : TranslationProvider.effortLabel(active.effort)
            return "App Server  →  \(m)  ·  \(e)"
        case .claude:
            let m = model.isEmpty ? "默认模型" : model
            let e = active.effort.isEmpty ? "默认档位" : TranslationProvider.effortLabel(active.effort)
            return "Stream JSON  →  \(m)  ·  \(e)"
        }
    }

    private func resetLookup() {
        catalog = []
        failure = nil
        lookup?.cancel()
        lookup = nil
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
            resetLookup()
        }
    }

    private func fetchModels() {
        guard provider.supportsModelCatalog else { return }
        failure = nil
        var query = draft
        // Let a user recover from an invalid hand-typed model or effort by opening the catalog.
        query.active.modelID = ProviderConfig.defaults(for: provider).modelID
        query.active.effort = ""
        query.active.timeoutSeconds = 20
        let selected = provider
        let agent = AgentTranslator(settings: query)
        lookup = Task {
            do {
                let models = try await agent.availableModels()
                guard !Task.isCancelled else { return }
                catalog = models
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? TranslationError)?.message(for: selected) ?? "无法读取可用模型。"
            }
            lookup = nil
        }
    }
}
