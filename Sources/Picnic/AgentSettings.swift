import SwiftUI
import PicnicCore

struct AgentSettings: View {
    let reader: Reader
    @State private var draft: AgySettings
    @State private var catalog = [String]()
    @State private var lookup: Task<Void, Never>?
    @State private var failure: String?

    init(reader: Reader) {
        self.reader = reader
        _draft = State(initialValue: reader.settings)
    }

    private var argv: [String]? { try? draft.arguments() }
    private var unavailable: Bool { !catalog.isEmpty && !catalog.contains(draft.modelID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("翻译设置", systemImage: "slider.horizontal.3").font(.title2.bold())
                Spacer()
                Text("Antigravity CLI  /  ACP").foregroundStyle(Color.muted)
            }
            Divider()
            HStack {
                Text("模型与档位").font(.headline)
                Spacer()
                if lookup != nil { ProgressView().controlSize(.small) }
                Button { fetchModels() } label: {
                    Label("读取可用模型", systemImage: "arrow.clockwise")
                }
                .disabled(lookup != nil)
                .help("仅打开空会话读取 agy 的选项，不发送书页或翻译请求")
            }
            HStack(spacing: 10) {
                ForEach(["neon", "hydrogen"], id: \.self) { short in
                    let family = "gemini-4-" + short
                    Button(short.capitalized) {
                        draft.modelID = family + "-" + (draft.effort ?? "low")
                    }
                    .buttonStyle(ActionStyle(primary: draft.family == family))
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.desk))
                }
                Spacer()
                Picker("思考档位", selection: Binding(
                    get: { draft.effort ?? "" },
                    set: { draft.modelID = draft.family + "-" + $0 }
                )) {
                    ForEach(AgySettings.levels, id: \.self) { level in
                        Text(level == "xhigh" ? "XHigh" : level.capitalized).tag(level)
                    }
                    if draft.effort == nil { Text("无").tag("") }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 288)
                .disabled(draft.effort == nil)
            }
            HStack {
                Text("模型 ID").frame(width: 68, alignment: .leading)
                TextField("gemini-4-neon-low", text: $draft.modelID).font(.body.monospaced())
                if !catalog.isEmpty {
                    Menu("可用模型（\(catalog.count)）") {
                        ForEach(catalog, id: \.self) { id in
                            Button(id) { draft.modelID = id }
                        }
                    }.fixedSize()
                }
            }
            Text("默认 Neon · Low。可试 Hydrogen 或手填完整 ID。模型和档位由 ACP 会话设置，不会自动换档。")
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("启动参数").font(.headline)
                Spacer()
                Stepper("超时  \(draft.timeoutSeconds) 秒", value: $draft.timeoutSeconds, in: 15...300, step: 15)
                    .fixedSize()
            }
            TextField("可选，例如 --process-per-session", text: $draft.flags)
                .font(.body.monospaced())
                .onChange(of: draft.flags) { catalog = []; failure = nil; lookup?.cancel(); lookup = nil }
            Text("空格分隔。支持 --agent 名称（指定 Agent）、--process-per-session（独立进程）和 --stdio。隔离、权限和日志选项固定，不执行 shell。")
                .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                if let argv {
                    Text((["agy"] + argv).joined(separator: " "))
                    Text("ACP  →  " + draft.modelID).foregroundStyle(Color.persimmon)
                } else if draft.flags.contains("--model") || draft.flags.contains("--effort") {
                    Text("agy acp 不接受 --model 或 --effort，请用上方的模型 ID 和档位。")
                        .foregroundStyle(Color.persimmon)
                } else {
                    Text(TranslationError.parameters.rawValue).foregroundStyle(Color.persimmon)
                }
            }
            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.desk, in: RoundedRectangle(cornerRadius: 9))
            if let failure {
                Text(failure).foregroundStyle(Color.persimmon)
            } else if unavailable {
                Text("当前会话不提供此 ID，请从可用模型中选择。").foregroundStyle(Color.persimmon)
            }
            HStack {
                Button("恢复默认") { draft = AgySettings() }
                Spacer()
                Button("取消") { reader.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("保存") { reader.saveSettings(draft) }
                    .buttonStyle(ActionStyle(primary: true))
                    .disabled(argv == nil || unavailable || lookup != nil)
            }
        }
        .padding(26).frame(width: 580)
        .onDisappear { lookup?.cancel() }
    }

    private func fetchModels() {
        failure = nil
        var query = draft
        // Let a user recover from an invalid hand-typed ID by opening the catalog.
        query.modelID = AgySettings().modelID
        query.timeoutSeconds = 20
        let agent = AgyTranslator(settings: query)
        lookup = Task {
            do {
                let models = try await agent.availableModels()
                guard !Task.isCancelled else { return }
                catalog = models
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? TranslationError)?.rawValue ?? "无法读取可用模型。"
            }
            lookup = nil
        }
    }
}
