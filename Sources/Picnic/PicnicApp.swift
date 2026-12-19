import AVFoundation
import Combine
import SwiftUI
import PicnicCore
import UniformTypeIdentifiers

@MainActor
final class PicnicDelegate: NSObject, NSApplicationDelegate {
    let reader = Reader(defaults: PicnicPreferences.shared)

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let vox = reader.speech.voicevox
        vox.cancelInstall()
        reader.end()
        guard let pending = vox.server.stopping else { return .terminateNow }
        // AppKit waits in its modal run loop, which can suspend main-actor tasks.
        Task.detached {
            _ = await pending.value
            RunLoop.main.perform(inModes: [.modalPanel]) {
                MainActor.assumeIsolated { sender.reply(toApplicationShouldTerminate: true) }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }
}

@main
struct PicnicApp: App {
    @NSApplicationDelegateAdaptor(PicnicDelegate.self) private var delegate
    private var reader: Reader { delegate.reader }

    var body: some Scene {
        Window("Picnic", id: "reader") {
            Desk(reader: reader)
                .frame(minWidth: 960, minHeight: 620)
                .preferredColorScheme(.light)
                .tint(.persimmon)
                .onAppear { reader.startPreviewIfNeeded() }
                .task { await reader.refreshPages() }
                .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)
                    .merge(with: NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification),
                           NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
                    .receive(on: RunLoop.main)) { event in
                        reader.refreshCameras()
                        if event.name == NSApplication.didBecomeActiveNotification {
                            Task { await reader.refreshPages() }
                        }
                    }
                .onDisappear { reader.end() }
        }
        .defaultSize(width: 1220, height: 780)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("翻译设置…") { reader.sheet = .settings }
                    .keyboardShortcut(",").disabled(!reader.canSwitch)
            }
            CommandMenu("阅读") {
                Button(reader.speech.pageReadingTitle) { reader.pageReadingCommand(from: NSApp.currentEvent) }
                    .keyboardShortcut("e", modifiers: [])
                    .disabled(!reader.canUsePageReadingShortcut)
                Button("朗读设置…") { reader.sheet = .speech }
                    .disabled(!reader.canSwitch)
                Button(reader.nextPage?.title ?? "继续翻译下一页") { reader.nextPageCommand(from: NSApp.currentEvent) }
                    .keyboardShortcut("n", modifiers: [])
                    .disabled(!reader.canSwitch || reader.nextPage == nil)
                Button(reader.translationTitle) { reader.performTranslation() }
                    .disabled(!reader.canPerformTranslation)
                Button("停止送译") { reader.stop() }
                    .keyboardShortcut(".", modifiers: .command).disabled(!reader.busy)
                Button(reader.showNotes ? "隐藏标注" : "显示标注") { reader.showNotes.toggle() }
                    .keyboardShortcut("b").disabled(!reader.readingPageVisible)
                Button(reader.immersive ? "退出沉浸阅读" : "沉浸阅读") { reader.toggleImmersion() }
                    .disabled(!reader.canToggleImmersion)
            }
        }
    }
}

extension Color {
    static let paper = Color(red: 0.994, green: 0.989, blue: 0.974)
    static let desk = Color(red: 0.925, green: 0.916, blue: 0.887)
    static let ink = Color(red: 0.15, green: 0.15, blue: 0.14)
    static let muted = Color(red: 0.41, green: 0.40, blue: 0.37)
    static let persimmon = Color(red: 0.79, green: 0.285, blue: 0.16)
    static let rule = Color.ink.opacity(0.12)
}

struct ActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, primary ? 16 : 10)
            .frame(height: 34)
            .background(primary ? Color.persimmon : Color.clear)
            .background(hover ? Color.ink.opacity(0.06) : .clear)
            .foregroundStyle(primary ? Color.white : .ink)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.65 : 1)
            .onHover { hover = $0 }
    }
}

struct Desk: View {
    @Bindable var reader: Reader
    @State private var showPreviousNotes = true
    @State private var hoveringTrash = false

    var body: some View {
        VStack(spacing: 0) {
            if !reader.immersive {
                header
                Rectangle().fill(Color.rule).frame(height: 1)
            }
            BookView(reader: reader)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !reader.immersive {
                Rectangle().fill(Color.rule).frame(height: 1)
                footer
            }
        }
        .background(ReadingKeyMonitor(reader: reader).allowsHitTesting(false))
        .overlay(alignment: .top) {
            if reader.immersive, let camera = reader.device {
                HStack(spacing: 5) {
                    Circle().fill(.green).frame(width: 6, height: 6)
                    Text("相机已开启 · " + camera.name).lineLimit(1)
                }
                .font(.caption2).foregroundStyle(Color.muted)
                .padding(.horizontal, 8).frame(height: 17)
                .background(Color.paper, in: Capsule()).allowsHitTesting(false)
            }
        }
        .foregroundStyle(Color.ink)
        .background(Color.paper.ignoresSafeArea())
        .buttonStyle(ActionStyle())
        .fileImporter(isPresented: $reader.importing, allowedContentTypes: [.jpeg, .png, .heic, .tiff]) { result in
            if let url = try? result.get() { Task { await reader.openPhoto(url) } }
        }
        .sheet(item: $reader.sheet) { sheet in
            Group {
                switch sheet {
                case .inspect: Inspector(image: reader.visible)
                case .settings: AgentSettings(reader: reader)
                case .speech:
                    VStack(spacing: 0) {
                        SpeechSettingsView(reader: reader)
                        Button("完成") { reader.sheet = nil }
                            .keyboardShortcut(.cancelAction).padding(.bottom, 12)
                    }.background(Color.paper)
                case .previous:
                    if let image = reader.lastImage {
                        VStack {
                            ReadingPage(reader: reader, image: image, lines: reader.orderedLines, title: "上次取景",
                                        silent: reader.silent, showNotes: $showPreviousNotes,
                                        visibleKinds: $reader.visibleKinds, lineFocus: reader.lineFocus)
                                .onChange(of: showPreviousNotes) { _, shown in
                                    if !shown { reader.speech.stop() }
                                }
                            Button("关闭") { reader.sheet = nil }.keyboardShortcut(.cancelAction)
                        }.frame(width: 940, height: 560).background(Color.desk)
                    }
                }
            }
            .preferredColorScheme(.light)
            .foregroundStyle(Color.ink)
            .background(Color.paper)
            .buttonStyle(ActionStyle())
        }
        .alert("Picnic", isPresented: Binding(get: { reader.notice != nil }, set: { if !$0 { reader.notice = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(reader.notice ?? "") }
        .defaultAppStorage(reader.defaults)
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "book.pages.fill").font(.system(size: 25)).foregroundStyle(Color.persimmon)
            Text("Picnic").font(.system(size: 25, weight: .bold, design: .serif))
            Divider().frame(height: 17).padding(.horizontal, 7)
            PageMenu(reader: reader)
            if let entry = reader.selectedEntry, reader.pending == nil {
                Menu {
                    Button("将本页移到废纸篓", role: .destructive) {
                        Task { await reader.trashPage(entry) }
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .controlSize(.mini)
                .frame(width: 24, height: 28)
                .opacity(hoveringTrash ? 1 : 0.55)
                .onHover { hoveringTrash = $0 }
                .accessibilityLabel("删除本页").help("删除本页…")
                .disabled(!reader.canSwitch)
            }
            Button { reader.sheet = .settings } label: {
                Label(reader.settings.label, systemImage: "slider.horizontal.3")
                    .lineLimit(1)
            }.disabled(!reader.canSwitch).help("翻译设置  ⌘,")
            OrderControl(order: $reader.readingOrder)
            Spacer()
            Button { reader.importing = true } label: { Label("打开图片", systemImage: "photo") }
                .keyboardShortcut("o").disabled(!reader.canSwitch)
            CameraControl(reader: reader)
            if !reader.isSettingsPage {
                Divider().frame(height: 17)
                Button("结束阅读") { reader.end() }
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 57)
        .contentShape(Rectangle())
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if reader.pending != nil {
                Label(reader.savedRegion != nil ? "尚未发送 · 重译本机书页前需确认"
                                                : "尚未发送 · 取景和设置不变时，后续翻译无需再次确认",
                      systemImage: "lock")
            } else if reader.changingPage {
                ProgressView().controlSize(.small)
                Text("正在切换书页…")
            } else if reader.busy {
                ProgressView().controlSize(.small)
                Text("\((reader.translatedBy ?? reader.settings.provider).displayName) 正在翻译\(reader.translationRegion.rawValue)…")
            } else if reader.requestingCamera {
                Label("等待 macOS 相机授权…", systemImage: "video")
            } else if let message = reader.cameraMessage {
                Label(message, systemImage: "video.slash").foregroundStyle(Color.persimmon)
            } else if let error = reader.failure {
                Label(error + (reader.previous || !reader.hasText ? "" : " 本页译文不完整。"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.persimmon)
            } else if reader.savedRegion != nil {
                Label(reader.device == nil ? "本机书页 · 未发送图片" : "本机书页 · 相机仍开启，未发送图片",
                      systemImage: "folder")
            } else if reader.device != nil && reader.frame == nil {
                Label("正在连接相机…", systemImage: "video")
            } else if reader.isSettingsPage {
                Label("设置页 · 相机未开启，未发送图片", systemImage: "lock")
            } else if reader.shot != nil {
                Label("\((reader.translatedBy ?? reader.settings.provider).displayName)  ·  " + reader.timings,
                      systemImage: "checkmark.circle")
            } else {
                Label(reader.device != nil ? "相机已开启 · 仅本机预览" : "相机已关闭 · 仅本机预览", systemImage: "lock")
            }
            Spacer()
            if let action = reader.spaceAction {
                HStack(spacing: 5) {
                    keyHint("空格")
                    Text(action.rawValue)
                }.fixedSize()
            }
            if reader.previous && reader.lastImage != nil && reader.canSwitch {
                Button { showPreviousNotes = true; reader.sheet = .previous } label: {
                    Label("上次取景", systemImage: "clock.arrow.circlepath")
                }
            }
            if reader.pending != nil {
                Button { reader.cancelPreview() } label: {
                    HStack {
                        Text(reader.shot == nil ? "返回取景" : "返回本页")
                        keyHint("Esc")
                    }
                }.keyboardShortcut(.cancelAction)
                translationButton
            } else if reader.busy {
                Button { reader.stop() } label: {
                    HStack {
                        Label("停止送译", systemImage: "stop.fill")
                        keyHint("⌘.")
                    }
                }
            } else if reader.isSettingsPage {
                ViewThatFits(in: .horizontal) {
                    readingHints(compact: false)
                    readingHints(compact: true)
                }
            } else if reader.savedRegion != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        readingHints(compact: false)
                        if reader.visible != nil { translationButton }
                    }
                    HStack(spacing: 12) {
                        readingHints(compact: true)
                        if reader.visible != nil { translationButton }
                    }
                    HStack(spacing: 12) {
                        readingHints(compact: true, minimal: true)
                        if reader.visible != nil { translationButton }
                    }
                    if reader.visible != nil { translationButton }
                }
            } else if reader.visible != nil {
                if reader.nextPage != .reframe && reader.shot != nil && reader.frame != nil {
                    Button("重新取景") { reader.reframe() }
                }
                translationButton
            }
            if let next = reader.nextPage {
                Button { reader.nextPageCommand() } label: {
                    HStack(spacing: 10) {
                        Text(next.title)
                        keyHint("N")
                    }
                }
                .buttonStyle(ActionStyle(primary: true))
                .fixedSize()
                .disabled(!reader.canSwitch)
                .help(next == .chooseImage ? "选择下一张图片，不发送当前页" : "回到相机取景，不发送图片")
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Color.muted)
        .padding(.horizontal, 25).frame(height: 62)
    }

    private func readingHints(compact: Bool, minimal: Bool = false) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            if !minimal && reader.showNotes && !reader.lines.isEmpty {
                HStack(spacing: 5) { keyHint("↑ ↓"); Text(compact ? "选句" : "选句看译文") }
                HStack(spacing: 5) { keyHint("R"); Text(compact ? "点读" : "读本句") }
                if let id = reader.lineFocus.anchorID,
                   reader.lines.contains(where: { $0.order == id && reader.visibleKinds.contains($0.kind) }) {
                    HStack(spacing: 5) {
                        keyHint("↩")
                        if compact { Text(reader.lineFocus.selectedID == nil ? "选中" : "收起") }
                        else { Text(reader.lineFocus.selectedID == nil ? "重新选中" : "取消选中") }
                    }
                }
            }
            if !minimal && !reader.entries.isEmpty {
                HStack(spacing: 5) { keyHint("← →"); Text("翻页") }
            }
            Button { reader.toggleImmersion() } label: {
                HStack(spacing: 5) { keyHint("Tab"); Text(compact ? "沉浸" : "沉浸阅读") }
            }
            .disabled(!reader.canToggleImmersion)
        }
        .fixedSize()
        .help("点台词框或原句查看中文，换句时自动收起上一句。按 Tab 或 Esc 退出沉浸阅读。")
    }

    private var translationButton: some View {
        Button(reader.translationTitle) { reader.performTranslation() }
            .buttonStyle(ActionStyle(primary: reader.nextPage == nil))
            .disabled(!reader.canPerformTranslation)
    }
}

func keyHint(_ key: String) -> some View {
    Text(key).font(.caption).padding(.horizontal, 4).padding(.vertical, 1)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke().opacity(0.5))
        .fixedSize()
}

private struct PageMenu: View {
    let reader: Reader
    private let date = Date.FormatStyle().locale(Locale(identifier: "zh_CN"))
        .month(.twoDigits).day(.twoDigits).hour().minute().second()

    var body: some View {
        Menu {
            Button { reader.newTranslation() } label: { Label("新翻译", systemImage: "plus") }
            if !reader.entries.isEmpty {
                Divider()
                ForEach(reader.entries) { entry in
                    Button { Task { await reader.openPage(entry) } } label: {
                        let title = entry.date.formatted(date.year())
                        if entry.id == reader.selectedEntry?.id {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
            Divider()
            Button { Task { await reader.openStorage() } } label: {
                Label("打开存储位置", systemImage: "folder")
            }
        } label: {
            if let entry = reader.selectedEntry {
                Label(entry.date.formatted(date), systemImage: "doc.text")
            } else {
                Label("新翻译", systemImage: "doc.badge.plus")
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .padding(.horizontal, 10).frame(height: 32)
        .background(Color.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .help("新翻译、打开书页或查看存储位置 · ← 较早的书页，→ 较新的书页")
        .disabled(!reader.canSwitch)
    }
}

private struct CameraControl: View {
    @Bindable var reader: Reader

    var body: some View {
        HStack(spacing: 7) {
            if let camera = reader.device {
                Circle().fill(reader.frame == nil ? Color.orange : .green).frame(width: 7, height: 7)
                Text(camera.name).lineLimit(1).truncationMode(.middle)
            } else {
                Button { Task { await reader.connect() } } label: {
                    Label(reader.recentCameraName.map { "连接 " + $0 } ?? "连接相机", systemImage: "video.fill")
                        .lineLimit(1)
                }.buttonStyle(ActionStyle(primary: reader.isSettingsPage))
            }
            Menu {
                if reader.devices.isEmpty { Text("暂无可用相机") }
                ForEach(reader.devices) { device in
                    Button { Task { await reader.connect(device) } } label: {
                        if reader.device?.id == device.id {
                            Label(title(device), systemImage: "checkmark")
                        } else {
                            Text(title(device))
                        }
                    }.disabled(reader.device?.id == device.id)
                }
                Divider()
                Button("刷新设备列表") { reader.refreshCameras() }
                Toggle("启动时自动预览", isOn: $reader.autoPreview)
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26, height: 34)
            .accessibilityLabel("选择相机").help("选择相机或设置启动预览")
        }
        .disabled(!reader.canSwitch)
    }

    private func title(_ camera: CameraOption) -> String {
        let duplicate = reader.devices.filter { $0.name == camera.name }.count > 1
        let suffix = duplicate ? " …" + camera.id.suffix(6) : ""
        let last = reader.device == nil && camera.id == reader.cameraPreferences.id ? "  ·  上次使用" : ""
        return camera.name + suffix + "  ·  \(reader.cameraPreferences.turns(for: camera.id) * 90)°" + last
    }
}

private struct OrderControl: View {
    @Binding var order: ReadingOrder
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Label("阅读顺序", systemImage: "list.number").fixedSize()
        }
        .help("页面\(order.pages.label)，台词\(order.dialogue.label)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("阅读顺序").font(.headline)
                    Spacer()
                    Button("恢复日漫默认") { order = ReadingOrder() }
                        .disabled(order == ReadingOrder())
                }
                direction("页面顺序", $order.pages)
                direction("台词顺序", $order.dialogue)
                Divider()
                Text("双页先读完一页再读另一页。每页从上往下，同排分镜和气泡按台词方向读。")
                    .font(.callout).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20).frame(width: 343)
            .background(Color.paper)
        }
    }

    private func direction(_ label: String, _ selection: Binding<ReadingOrder.Direction>) -> some View {
        HStack {
            Text(label).frame(width: 70, alignment: .leading)
            Picker(label, selection: selection) {
                ForEach(ReadingOrder.Direction.allCases, id: \.self) { direction in
                    Text(direction.label).tag(direction)
                }
            }.labelsHidden().pickerStyle(.segmented)
        }
    }
}
