import SwiftUI

struct VoicevoxSetup: View {
    let reader: Reader
    let back: () -> Void
    @State private var space: Int64?
    @State private var confirmRemoval = false

    private var vox: VoicevoxEngine { reader.speech.voicevox }
    private var enough: Bool { (space ?? 0) >= VoicevoxPackage.minimumSpace }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(action: back) { Image(systemName: "chevron.left") }.help("返回朗读设置")
                Text("VOICEVOX").font(.headline)
                Text(VoicevoxPackage.version).foregroundStyle(Color.muted)
                Spacer()
                if vox.installed {
                    Label("已安装", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            Text("仅安装官方日语朗读引擎和音色，不安装编辑器。朗读在这台 Mac 上完成。")
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 9) {
                if !vox.installed {
                    row("下载量", VoicevoxPackage.size(VoicevoxPackage.downloadSize))
                }
                row(vox.installed ? "卸载预计释放" : "安装后约占", VoicevoxPackage.size(VoicevoxPackage.unpacked))
                if !vox.installed {
                    row("解压时约占", VoicevoxPackage.size(VoicevoxPackage.downloadSize + VoicevoxPackage.unpacked))
                    row("安装时至少需要", "5 GB")
                    row("磁盘可用", space.map(VoicevoxPackage.size) ?? "无法读取")
                        .foregroundStyle(enough ? Color.ink : Color.persimmon)
                }
            }
            .monospacedDigit().padding(12)
            .background(Color.desk.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
            Text("~/Library/Caches/Picnic/VOICEVOX/")
                .font(.caption.monospaced()).foregroundStyle(Color.muted).textSelection(.enabled)
            HStack(spacing: 14) {
                Link("GitHub 官方包", destination: VoicevoxPackage.release)
                Link("使用条款", destination: URL(string: "https://voicevox.hiroshiba.jp/term/")!)
                Link("音色说明", destination: URL(string: "https://voicevox.hiroshiba.jp/")!)
            }.font(.callout)
            Divider()
            if let error = vox.installError {
                Text(error.rawValue).foregroundStyle(Color.persimmon).fixedSize(horizontal: false, vertical: true)
            }
            if let progress = vox.progress {
                status(progress)
            } else if confirmRemoval {
                Text("将停止引擎并删除 Picnic 管理的引擎和音色，保留已保存的书页及其他软件。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("取消") { confirmRemoval = false }
                    Spacer()
                    Button("确认卸载", role: .destructive) {
                        confirmRemoval = false
                        reader.speech.stop()
                        vox.remove()
                        reader.speechSettings.source = nil
                    }
                }
            } else if vox.installed {
                HStack {
                    Button("卸载…", role: .destructive) { confirmRemoval = true }
                    Spacer()
                    Button("返回朗读设置", action: back).buttonStyle(.borderedProminent)
                }
            } else {
                Text("确认后从 GitHub 下载并校验，解压后删除压缩包，启用本机引擎。请先阅读使用条款。")
                    .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if vox.package.hasFiles {
                        Button("清理残留…", role: .destructive) { confirmRemoval = true }
                    } else {
                        Button("刷新空间") { space = vox.package.available }
                    }
                    Spacer()
                    Button("确认安装") { [reader] in
                        vox.install { [weak reader] in reader?.speechSettings.source = .voicevox }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!enough)
                }
            }
        }
        .onAppear { space = vox.package.available }
        .onChange(of: vox.progress == nil) { _, idle in
            if idle { space = vox.package.available }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack { Text(label); Spacer(); Text(value).fontWeight(.medium) }
    }

    @ViewBuilder private func status(_ phase: VoicevoxProgress) -> some View {
        if case let .downloading(bytes) = phase {
            ProgressView(value: Double(bytes), total: Double(VoicevoxPackage.downloadSize))
            HStack {
                Text("已下载 " + VoicevoxPackage.size(bytes)).monospacedDigit()
                Spacer()
                Button("取消下载") { vox.cancelInstall() }
            }
        } else {
            HStack {
                ProgressView().controlSize(.small)
                switch phase {
                case .verifying: Text("正在校验 SHA-256…")
                case .extracting: Text("正在解压引擎和音色…")
                case .cancelling: Text("正在取消并清理…")
                case .removing: Text("正在卸载…")
                case .downloading: EmptyView()
                }
                Spacer()
                if phase == .extracting || phase == .verifying {
                    Button("取消") { vox.cancelInstall() }
                }
            }
        }
        Text("收起面板不会中断操作。").font(.caption).foregroundStyle(Color.muted)
    }
}
