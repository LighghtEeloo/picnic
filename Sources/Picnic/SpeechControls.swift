import SwiftUI
import PicnicCore

struct ListenButton: View {
    let reader: Reader
    let line: Line
    let number: Int
    let highlighted: Bool

    var body: some View {
        let playing = reader.speech.target?.lineID == line.order
        Button {
            if playing { reader.speech.stop() }
            else { reader.listen(to: line.order) }
        } label: {
            Image(systemName: playing ? "stop.fill" : "speaker.wave.2.fill")
                .font(.system(size: playing ? 10 : 13))
                .foregroundStyle(playing ? .white : highlighted ? Color.persimmon : Color.muted.opacity(0.7))
                .frame(width: 24, height: 24)
                .background(playing ? Color.persimmon : .clear, in: Circle())
                .frame(width: 30, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(playing ? "停止朗读  S" : "朗读日文  R  ·  慢读  ⇧R")
        .accessibilityLabel(playing ? "停止朗读" : "朗读第 \(number) 句日文")
    }
}

struct SpeechControls: View {
    let reader: Reader
    let compact: Bool
    @State private var settings = false

    var body: some View {
        let player = reader.speech
        HStack(spacing: 0) {
            if player.continuous {
                control("backward.end.fill", "上一句  ↑") { reader.stepLine(forward: false) }
            }
            Button { reader.togglePageReading() } label: {
                HStack(spacing: 6) {
                    Image(systemName: player.continuous && !player.paused ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                    if !compact && !player.continuous { Text(player.pageReadingTitle).fontWeight(.medium) }
                    if reader.canUsePageReadingShortcut { keyHint("E").accessibilityHidden(true) }
                }
                .padding(.horizontal, player.continuous ? 6 : 10).frame(height: 29).contentShape(Rectangle())
            }
            .disabled(!reader.canReadPage)
            .help(player.continuous ? player.pageReadingTitle : "从选中句开始朗读，未选句时从头读")
            .accessibilityLabel(player.pageReadingTitle)
            if player.continuous {
                control("forward.end.fill", "下一句  ↓") { reader.stepLine(forward: true) }
                control("stop.fill", "停止朗读  S") { player.stop() }
            }
            Divider().frame(height: 14)
            control("chevron.down", "朗读设置") { settings.toggle() }
                .popover(isPresented: $settings, arrowEdge: .bottom) {
                    SpeechSettingsView(reader: reader)
                }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.persimmon)
        .background(Color.persimmon.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
    }

    private func control(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 29, height: 29)
                .contentShape(Rectangle())
        }.help(title).accessibilityLabel(title)
    }
}

struct SpeechSettingsView: View {
    @Bindable var reader: Reader
    @Environment(\.dismiss) private var dismiss
    @State private var systemVoices: [SpeechVoice] = []
    @State var managing = false

    var body: some View {
        let vox = reader.speech.voicevox
        return VStack(spacing: 0) {
            if managing {
                VoicevoxSetup(reader: reader, back: { managing = false })
            } else {
                settings
            }
        }
        .buttonStyle(.bordered)
        .toggleStyle(.checkbox)
        .tint(.persimmon)
        .foregroundStyle(Color.ink)
        .padding(18)
        .frame(width: 368)
        .background(Color.paper)
        .onAppear {
            vox.refresh(requested: reader.speech.usingVoicevox)
            if reader.speech.usingVoicevox {
                if vox.installed { vox.prepare() }
                else { reader.speechSettings.source = nil }
            }
            if !reader.speech.usingVoicevox { systemVoices = reader.speech.voices }
            if vox.progress != nil || vox.installError != nil { managing = true }
        }
        .onChange(of: reader.speech.usingVoicevox) { _, active in
            if active { vox.prepare() }
            else { systemVoices = reader.speech.voices }
        }
        .onDisappear { if reader.speech.target == .sample { reader.speech.stop() } }
    }

    private var settings: some View {
        let player = reader.speech
        let vox = player.voicevox
        let voices = player.usingVoicevox ? vox.voices : systemVoices
        let sample = player.target == .sample
        let options = reader.speechSettings
        let gapText = String(format: "%.2f 秒", options.gap.seconds)
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("朗读设置", systemImage: "waveform").font(.headline)
                Spacer()
                Button {
                    managing = true
                } label: {
                    HStack(spacing: 4) {
                        if vox.progress != nil { ProgressView().controlSize(.mini) }
                        Text(vox.progress != nil ? "安装管理" : vox.installed ? "管理 VOICEVOX" : "安装 VOICEVOX…")
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.persimmon)
            }
            if vox.installed {
                Picker("朗读引擎", selection: Binding(get: { player.usingVoicevox }, set: {
                    reader.speechSettings.source = $0 ? .voicevox : nil
                })) {
                    Text("macOS 系统语音").tag(false)
                    Text("VOICEVOX").tag(true)
                }.pickerStyle(.segmented).labelsHidden().disabled(vox.progress != nil)
            }
            HStack {
                Picker("日语音色", selection: $reader.speechSettings.selectedVoiceID) {
                    Text(player.usingVoicevox ? "引擎默认" : "系统默认").tag("")
                    if !options.selectedVoiceID.isEmpty && !voices.contains(where: { $0.id == options.selectedVoiceID }) {
                        Text("音色不可用 · 使用默认").tag(options.selectedVoiceID)
                    }
                    ForEach(voices) { voice in Text(voice.name).tag(voice.id) }
                }.lineLimit(1).disabled(player.usingVoicevox && voices.isEmpty)
                Button(sample ? "停止" : "试听") {
                    if sample { player.stop() }
                    else { player.play(options.request(for: Example.lines[2]), target: .sample) }
                }.help("次の駅で降りようか。")
            }
            if player.usingVoicevox && vox.preparing {
                HStack { ProgressView().controlSize(.small); Text("正在本机准备声音…") }.foregroundStyle(Color.muted)
            } else if let message = player.errorMessage ?? (player.usingVoicevox ? vox.failure?.rawValue : nil) {
                Text(message).font(.callout).foregroundStyle(Color.persimmon)
            } else if player.usingVoicevox, let voice = voices.first(where: { $0.id == options.selectedVoiceID }) ?? voices.first {
                Text("VOICEVOX：" + voice.name).font(.caption).foregroundStyle(Color.muted)
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("语速")
                    Slider(value: $reader.speechSettings.rate, in: 0.6...1.4, step: 0.1)
                        .accessibilityLabel("朗读语速")
                    Text(String(format: "%.1f×", options.rate))
                }
                GridRow {
                    Text("句间停顿")
                    Slider(value: $reader.speechSettings.gap.tick, in: SentenceGap.ticks, step: 1)
                        .accessibilityLabel("句间停顿")
                        .accessibilityValue(gapText)
                        .help("0–1 秒每格 0.05 秒，1–2 秒每格 0.1 秒")
                    Text(gapText)
                }
            }.monospacedDigit()
            Divider()
            Toggle("优先使用台词注音", isOn: $reader.speechSettings.preferKana)
            Toggle("聚焦后自动朗读", isOn: $reader.speechSettings.autoRead)
                .help("用鼠标或键盘选中台词时，自动朗读这一句日文。")
            Toggle("连续朗读时包含音效", isOn: $reader.speechSettings.includeSounds)
            Toggle("连续朗读时每句读两遍", isOn: $reader.speechSettings.repeatLines)
            HStack {
                Button("从头朗读") {
                    if reader.sheet == .speech { reader.sheet = nil }
                    reader.togglePageReading(fromStart: true)
                    dismiss()
                }
                    .disabled(!reader.canReadPage)
                Spacer()
                Button("恢复默认") { reader.speechSettings = SpeechSettings() }
                    .disabled(options == SpeechSettings())
            }
            Text("R 重听  ·  ⇧R 慢读  ·  E 连读 / 暂停  ·  S 停止")
                .font(.caption).foregroundStyle(Color.muted)
        }
    }
}
