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
                control(player.paused ? "play.fill" : "pause.fill", player.paused ? "继续  P" : "暂停  P") {
                    reader.togglePageReading()
                }
                control("forward.end.fill", "下一句  ↓") { reader.stepLine(forward: true) }
                control("stop.fill", "停止朗读  S") { player.stop() }
            } else {
                Button { reader.togglePageReading() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.system(size: 11))
                        if !compact { Text("朗读本页").fontWeight(.medium) }
                    }
                    .padding(.horizontal, 10).frame(height: 29).contentShape(Rectangle())
                }
                .disabled(!reader.canReadPage)
                .help("朗读本页  P  ·  从选中句开始")
                .accessibilityLabel("朗读本页")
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
    @State private var voices: [SpeechVoice] = []

    var body: some View {
        let player = reader.speech
        let sample = player.target == .sample
        let options = reader.speechSettings
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("朗读设置", systemImage: "waveform").font(.headline)
                Spacer()
                Text("macOS · 本机合成").font(.caption).foregroundStyle(Color.muted)
            }
            HStack {
                Picker("日语音色", selection: $reader.speechSettings.voiceID) {
                    Text("系统默认").tag("")
                    if !options.voiceID.isEmpty && !voices.contains(where: { $0.id == options.voiceID }) {
                        Text("音色不可用 · 使用默认").tag(options.voiceID)
                    }
                    ForEach(voices) { voice in Text(voice.name).tag(voice.id) }
                }
                Button(sample ? "停止" : "试听") {
                    if sample { player.stop() }
                    else { player.play(options.request(for: Example.lines[2]), target: .sample) }
                }.help("次の駅で降りようか。")
            }
            if player.unavailable {
                Text("请在系统设置的「辅助功能」中下载日语系统声音。")
                    .font(.callout).foregroundStyle(Color.persimmon)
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
                    Slider(value: $reader.speechSettings.gap, in: 0...3, step: 0.5)
                        .accessibilityLabel("句间停顿")
                    Text(String(format: "%.1f 秒", options.gap))
                }
            }.monospacedDigit()
            Divider()
            Toggle("优先使用台词注音", isOn: $reader.speechSettings.preferKana)
            Toggle("选中台词时自动朗读", isOn: $reader.speechSettings.autoRead)
            Toggle("连续朗读时包含音效", isOn: $reader.speechSettings.includeSounds)
            Toggle("连续朗读时每句读两遍", isOn: $reader.speechSettings.repeatLines)
            HStack {
                Button("从头朗读") {
                    reader.togglePageReading(fromStart: true)
                    dismiss()
                }
                    .disabled(!reader.canReadPage)
                Spacer()
                Button("恢复默认") { reader.speechSettings = SpeechSettings() }
                    .disabled(options == SpeechSettings())
            }
            Text("R 重听  ·  ⇧R 慢读  ·  P 连读 / 暂停  ·  S 停止")
                .font(.caption).foregroundStyle(Color.muted)
        }
        .buttonStyle(.bordered)
        .toggleStyle(.checkbox)
        .tint(.persimmon)
        .foregroundStyle(Color.ink)
        .padding(18)
        .frame(width: 344)
        .background(Color.paper)
        .onAppear { voices = player.voices }
        .onDisappear { if player.target == .sample { player.stop() } }
    }
}
