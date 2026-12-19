import SwiftUI
import PicnicCore

struct BookView: View {
    @Bindable var reader: Reader
    @AppStorage("showGuides") private var showGuides = true

    var body: some View {
        Group {
            if reader.readingPageVisible, let image = reader.visible {
                ReadingPage(reader: reader, image: image, lines: reader.previous ? [] : reader.orderedLines,
                            title: readingTitle, silent: reader.silent && !reader.previous, showNotes: $reader.showNotes,
                            visibleKinds: $reader.visibleKinds, lineFocus: reader.lineFocus, immersive: reader.immersive)
                    .id(ObjectIdentifier(reader.lineFocus))
            } else {
                preview
            }
        }
        .background {
            Canvas { context, size in
                var path = Path()
                for x in stride(from: 5.0, to: size.width, by: 15) {
                    for y in stride(from: 5.0, to: size.height, by: 15) {
                        path.addEllipse(in: CGRect(x: x, y: y, width: 1.2, height: 1.2))
                    }
                }
                context.fill(path, with: .color(.ink.opacity(0.10)))
            }
            .background(Color.desk)
        }
    }

    private var readingTitle: String {
        if reader.isSettingsPage { return "设置页 · 夏日绕行" }
        if let region = reader.savedRegion { return region.rawValue + " · 本机" }
        return reader.region.rawValue + " · 定格"
    }

    private var preview: some View {
        let confirming = reader.pending != nil
        return VStack(spacing: 0) {
            HStack {
                if confirming {
                    Label("送译预览 · " + reader.translationRegion.rawValue, systemImage: "viewfinder").fontWeight(.semibold)
                    Text(reader.device?.name ?? (reader.shot == nil ? "本地图片" : "本页定格"))
                        .lineLimit(1).foregroundStyle(Color.muted)
                } else {
                    Label("本地预览", systemImage: "viewfinder").fontWeight(.semibold)
                }
                if let image = reader.visible {
                    Text("\(image.width) × \(image.height)").font(.caption.monospacedDigit())
                        .foregroundStyle(Color.muted)
                }
                Spacer()
                if confirming {
                    let target = reader.settings.targetSummary
                    Text(target).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(Color.persimmon).help(target)
                } else {
                    Toggle(isOn: $showGuides) {
                        Label("参考线", systemImage: "grid")
                    }
                    .toggleStyle(.button)
                    .help("显示三分网格，双页时另加书脊中线")
                }
                Button { reader.sheet = .inspect } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("放大查看").disabled(reader.visible == nil)
            }
            .padding(.horizontal, 23).frame(height: 66)
            if let image = reader.visible {
                GeometryReader { geo in
                    let scale = min(geo.size.width / CGFloat(image.width), geo.size.height / CGFloat(image.height))
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .shadow(color: .black.opacity(0.16), radius: 15, y: 8)
                        .shadow(color: .black.opacity(0.13), radius: 2, y: 1)
                        .frame(width: CGFloat(image.width)*scale, height: CGFloat(image.height)*scale)
                        .overlay {
                            if reader.framing {
                                SelectionOverlay(selection: $reader.selection, guides: showGuides,
                                                 spread: reader.region == .spread)
                            }
                        }
                        .position(x: geo.size.width/2, y: geo.size.height/2)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 12)
            } else {
                Spacer()
                ProgressView(reader.device == nil ? "正在旋转书页…" : "等待相机画面…")
                Spacer()
            }

            Group {
                if confirming {
                    let provider = reader.settings.provider
                    VStack(spacing: 7) {
                        let recipient = provider == .custom ? provider.displayName : "\(provider.displayName)（\(provider.command)）"
                        Text("只将上图和翻译指令发送给 \(recipient)。翻译完成后，选区和译文保存在本机。")
                            .fontWeight(.medium)
                        Text(provider.cloudNotice)
                            .font(.callout).foregroundStyle(Color.muted)
                    }
                } else if reader.framing {
                    VStack(spacing: 5) {
                        HStack {
                            Button { reader.rotate() } label: { Label("旋转", systemImage: "rotate.right") }
                            Button { reader.selection = Frame.full } label: { Label("重置", systemImage: "crop") }
                                .disabled(reader.selection == Frame.full)
                            Divider().frame(height: 15).padding(.horizontal, 5)
                            Picker("范围", selection: $reader.region) {
                                ForEach(Region.allCases, id: \.self) { item in
                                    Text(item == .spread ? "双页" : item.rawValue).tag(item)
                                }
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 170)
                        }
                        Text("拖动框选书页，只送译框内画面").font(.caption).foregroundStyle(Color.muted)
                    }
                }
            }
            .frame(height: 78)
        }
    }
}

private struct SelectionOverlay: View {
    @Binding var selection: CGRect
    let guides: Bool
    let spread: Bool
    @GestureState private var draft: CGRect?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let box = draft ?? selection.applying(CGAffineTransform(scaleX: w, y: h))
            ZStack(alignment: .topLeading) {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: geo.size))
                    path.addRect(box)
                }.fill(.black.opacity(0.52), style: FillStyle(eoFill: true))
                if guides {
                    Canvas { ctx, _ in
                        var thirds = Path()
                        for step: CGFloat in [1/3, 2/3] {
                            let x = box.minX + box.width * step
                            let y = box.minY + box.height * step
                            thirds.move(to: CGPoint(x: x, y: box.minY))
                            thirds.addLine(to: CGPoint(x: x, y: box.maxY))
                            thirds.move(to: CGPoint(x: box.minX, y: y))
                            thirds.addLine(to: CGPoint(x: box.maxX, y: y))
                        }
                        ctx.stroke(thirds, with: .color(.black.opacity(0.32)), lineWidth: 2)
                        ctx.stroke(thirds, with: .color(.white.opacity(0.85)), lineWidth: 1)
                        if spread {
                            var spine = Path()
                            spine.move(to: CGPoint(x: box.midX, y: box.minY))
                            spine.addLine(to: CGPoint(x: box.midX, y: box.maxY))
                            ctx.stroke(spine, with: .color(.black.opacity(0.4)), lineWidth: 2.5)
                            ctx.stroke(spine, with: .color(.yellow), style: StrokeStyle(lineWidth: 1.5, dash: [8, 4]))
                        }
                    }
                    .allowsHitTesting(false)
                }
                Rectangle().strokeBorder(Color.persimmon, lineWidth: 2)
                    .frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .updating($draft) { value, state, _ in
                    state = Self.box(value, geo.size)
                }
                .onEnded { value in
                    let rect = Self.box(value, geo.size)
                    if rect.width >= 10 && rect.height >= 10 {
                        selection = rect.applying(CGAffineTransform(scaleX: 1/w, y: 1/h))
                    }
                })
        }
    }

    static func box(_ drag: DragGesture.Value, _ size: CGSize) -> CGRect {
        CGRect(origin: drag.startLocation, size: drag.translation)
            .standardized.intersection(CGRect(origin: .zero, size: size))
    }
}
