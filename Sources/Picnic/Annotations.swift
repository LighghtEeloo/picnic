import SwiftUI
import PicnicCore

/// All geometry and text for a rendered page come from one immutable snapshot.
/// A view being removed by SwiftUI must never index back into Reader.lines.
struct Annotation: Identifiable {
    let line: Line
    let box: CGRect
    let number: Int
    var id: Int { line.order }
    var left: Bool {
        switch line.side {
        case .left: true
        case .right: false
        default: box.midX < 0.5
        }
    }

    static func located(_ lines: [Line]) -> [Self] {
        lines.enumerated().compactMap { index, line in
            line.box.map { Self(line: line, box: $0, number: index + 1) }
        }
    }
}

enum Pronunciation: String, CaseIterable {
    case kana = "平假名", romaji = "罗马音", off = "关闭"

    func spans(for line: Line) -> [RubySpan] {
        switch self {
        case .kana: line.kana
        case .romaji: line.romaji
        case .off: []
        }
    }
}

private struct TextCenter: LayoutValueKey {
    static let defaultValue: CGFloat = 0.5
}

/// Pack callouts in reading order. Grow the scrollable canvas rather than
/// truncating a long line or placing one annotation over another.
struct MarginLayout: Layout {
    let width: CGFloat
    let pageHeight: CGFloat
    let availableHeight: CGFloat
    static let gap: CGFloat = 10

    static func extent(_ heights: [CGFloat]) -> CGFloat {
        heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * gap
    }

    static func origins(_ sizes: [(center: CGFloat, height: CGFloat)], height: CGFloat) -> [CGFloat] {
        // Subtract the mandatory spacing and pool out-of-order neighbors.
        // A right-hand bubble slightly lower than its neighbor should not
        // push both labels down: their shared center stays near the pair.
        var groups: [(offset: CGFloat, count: Int)] = []
        var required: CGFloat = 0
        let starts = sizes.map { item in
            let origin = required
            required += item.height + gap
            var group = (offset: item.center - item.height / 2 - origin, count: 1)
            while let last = groups.last, last.offset > group.offset {
                groups.removeLast()
                let count = last.count + group.count
                let total = last.offset * CGFloat(last.count) + group.offset * CGFloat(group.count)
                group = (total / CGFloat(count), count)
            }
            groups.append(group)
            return origin
        }
        let slack = max(0, height - required + gap)
        let offsets = groups.flatMap { group in
            repeatElement(min(slack, max(0, group.offset)), count: group.count)
        }
        return zip(starts, offsets).map(+)
    }

    private var proposal: ProposedViewSize { ProposedViewSize(width: width, height: nil) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let needed = Self.extent(subviews.map { $0.sizeThatFits(self.proposal).height })
        return CGSize(width: width, height: max(pageHeight, availableHeight, needed))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { item in
            (bounds.height / 2 + (item[TextCenter.self] - 0.5) * pageHeight, item.sizeThatFits(self.proposal).height)
        }
        for (item, top) in zip(subviews, Self.origins(sizes, height: bounds.height)) {
            item.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), anchor: .topLeading, proposal: self.proposal)
        }
    }
}

private enum Endpoint: Hashable {
    case text(Int), note(Int)
}

private struct Endpoints: PreferenceKey {
    static var defaultValue: [Endpoint: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [Endpoint: Anchor<CGRect>], nextValue: () -> [Endpoint: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ReadingPage: View {
    let reader: Reader
    let image: CGImage
    let lines: [Line]
    let title: String
    let silent: Bool
    @Binding var showNotes: Bool
    @Binding var visibleKinds: Set<Line.Kind>
    @AppStorage("noteSize") private var noteSize = 17
    @AppStorage("pronunciation") private var pronunciation = Pronunciation.kana
    @State private var zoom = 1.0
    @State private var hovered: Int?
    let expanded: RevealedLines
    @State private var showUnlocated = false
    @State private var filtering = false

    var visibleLines: [Line] { lines.filter { visibleKinds.contains($0.kind) } }

    var immersive = false

    private struct ScrollTarget: Equatable {
        let id: Int
        let number: Int
        let revealed: Bool
        let immersive: Bool
    }

    var body: some View {
        let visible = visibleLines
        let notes = showNotes ? Annotation.located(visible) : []
        let focus = showNotes ? visible.enumerated().first { $0.element.order == expanded.focusedID } : nil
        let destination = focus.map {
            ScrollTarget(id: $0.element.order, number: $0.offset + 1,
                         revealed: expanded.contains($0.element.order), immersive: immersive)
        }
        return VStack(spacing: 0) {
            if !immersive {
                GeometryReader { size in
                    controls(visible, compact: size.size.width < 1120)
                }.frame(height: 52)
            }
            if let message = reader.speech.errorMessage {
                HStack {
                    Label(message, systemImage: "speaker.slash")
                    Button("知道了") { reader.speech.stop() }
                }.font(.callout).foregroundStyle(Color.persimmon)
            }
            GeometryReader { geo in
                let width = min(265, max(188, geo.size.width * (immersive ? 0.18 : 0.195)))
                let gap: CGFloat = immersive ? 22 : 28
                let padding: CGFloat = immersive ? 14 : 22
                let height = max(1, geo.size.height - 36)
                let space = max(1, geo.size.width - 2 * padding - (notes.isEmpty ? 0 : 2 * (width + gap)))
                let scale = min(space / CGFloat(image.width), height / CGFloat(image.height)) * zoom
                let size = CGSize(width: image.width, height: image.height).applying(.init(scaleX: scale, y: scale))
                let margin = MarginLayout(width: width, pageHeight: size.height, availableHeight: height)
                ScrollViewReader { scroll in
                    ScrollView([.horizontal, .vertical]) {
                        VStack(spacing: 12) {
                            HStack(spacing: gap) {
                                if !notes.isEmpty { column(notes.filter(\.left), layout: margin) }
                                book(size, notes: notes)
                                if !notes.isEmpty { column(notes.filter { !$0.left }, layout: margin) }
                            }
                            .overlayPreferenceValue(Endpoints.self) { anchors in
                                leaders(notes, anchors: anchors)
                            }
                            if let focus, focus.element.box == nil {
                                HStack(spacing: 24) {
                                    Label("未定位", systemImage: "questionmark.square.dashed")
                                        .foregroundStyle(Color.muted)
                                    note(focus.element, number: focus.offset + 1)
                                        .frame(width: min(560, geo.size.width * 0.65))
                                }
                                .id(Endpoint.note(focus.element.order))
                            }
                        }
                        .padding(.horizontal, padding).padding(.vertical, 18)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                    .defaultScrollAnchor(.top)
                    .onChange(of: destination) { _, next in
                        hovered = nil
                        if let next { scroll.scrollTo(Endpoint.note(next.id)) }
                    }
                }
            }
        }
    }

    private func controls(_ visible: [Line], compact: Bool) -> some View {
        let unlocated = visible.enumerated().filter { $0.element.box == nil }
        return HStack(spacing: 3) {
            Image(systemName: "book").padding(.trailing, 6)
            Text(title).fontWeight(.semibold).lineLimit(1)
            if silent {
                Text("这一页没有文字").foregroundStyle(Color.muted).padding(.leading, 8)
            } else if !lines.isEmpty {
                filterControl(count: visible.count)
            }
            if showNotes && !unlocated.isEmpty {
                Button { showUnlocated = true } label: {
                    Label("未定位 \(unlocated.count)", systemImage: "questionmark.square.dashed")
                        .foregroundStyle(Color.persimmon)
                }
                .popover(isPresented: $showUnlocated) {
                    ScrollView {
                        VStack(spacing: 10) {
                            Text("未能确认这些句子的位置").foregroundStyle(Color.muted)
                            ForEach(unlocated, id: \.element.order) { index, line in
                                note(line, number: index + 1)
                            }
                        }.padding(16)
                    }
                    .frame(width: 360, height: 340).background(Color.desk)
                }
            }
            if !lines.isEmpty {
                SpeechControls(reader: reader, compact: compact)
                    .disabled(!showNotes)
                    .padding(.leading, 5)
                if reader.speech.voicevox.preparing {
                    ProgressView().controlSize(.small).help("正在准备 VOICEVOX 声音")
                }
            }
            Spacer()
            Picker("注音", selection: $pronunciation) {
                ForEach(Pronunciation.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }.pickerStyle(.segmented).frame(width: compact ? 208 : 232).disabled(!showNotes)
            Divider().frame(height: 15).padding(.horizontal, 6)
            Button { noteSize -= 1 } label: { Image(systemName: "textformat.size.smaller") }
                .disabled(noteSize <= 14).help("缩小标注字号")
            Button { noteSize += 1 } label: { Image(systemName: "textformat.size.larger") }
                .disabled(noteSize >= 26).help("放大标注字号")
            Divider().frame(height: 15).padding(.horizontal, 6)
            Button { zoom -= 0.25 } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(zoom <= 1).help("缩小书页")
            Button(zoom == 1 ? "适合窗口" : "\(Int(zoom * 100))%") { zoom = 1 }
                .help("还原书页大小")
            Button { zoom += 0.25 } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(zoom >= 3).help("放大书页")
            Divider().frame(height: 15).padding(.horizontal, 6)
            Button { showNotes.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: showNotes ? "eye.slash" : "eye")
                    if !compact { Text(showNotes ? "隐藏标注" : "显示标注") }
                }
            }.help("切换标注  ⌘B")
        }
        .padding(.horizontal, 24).frame(height: 52)
        .onChange(of: visibleKinds) { hovered = nil }
    }

    private func filterControl(count: Int) -> some View {
        let active = visibleKinds.count != Line.Kind.allCases.count
        return Button { filtering.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                Text("筛选")
                Text(active ? "\(count)/\(lines.count) 句" : "\(count) 句").monospacedDigit()
            }
            .foregroundStyle(active ? Color.persimmon : .muted)
        }
        .fixedSize()
        .help("按台词类型筛选")
        .popover(isPresented: $filtering, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("显示台词").font(.headline)
                ForEach(Line.Kind.allCases, id: \.self) { kind in
                    HStack {
                        Toggle(kind.rawValue, isOn: Binding(get: { visibleKinds.contains(kind) }, set: { on in
                            if on { visibleKinds.insert(kind) } else { visibleKinds.remove(kind) }
                        })).toggleStyle(.checkbox)
                        Spacer()
                        Text("\(lines.filter { $0.kind == kind }.count) 句").foregroundStyle(Color.muted)
                    }
                }
                Divider()
                HStack {
                    Button("只看对白") { visibleKinds = [.dialogue] }
                    Spacer()
                    Button("全部显示") { visibleKinds = Set(Line.Kind.allCases) }.disabled(!active)
                }
            }
            .padding(18).frame(width: 218)
            .background(Color.paper)
        }
    }

    private func book(_ size: CGSize, notes: [Annotation]) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(0.16), radius: 14, y: 7)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .overlay(alignment: .topLeading) {
                ForEach(notes) { item in
                    let box = item.box.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                    target(item, box: box)
                }
            }
    }

    private func column(_ notes: [Annotation], layout: MarginLayout) -> some View {
        layout {
            ForEach(notes) { item in
                note(item.line, number: item.number, left: item.left)
                    .id(Endpoint.note(item.id))
                    .layoutValue(key: TextCenter.self, value: item.box.midY)
                    .anchorPreference(key: Endpoints.self, value: .bounds) { [.note(item.id): $0] }
            }
        }
    }

    private func active(_ id: Int) -> Bool { hovered == id || expanded.focusedID == id }

    private func hover(_ id: Int, _ inside: Bool) {
        if inside { hovered = id }
        else if hovered == id { hovered = nil }
    }

    private func target(_ item: Annotation, box: CGRect) -> some View {
        let highlighted = active(item.id)
        let shape = RoundedRectangle(cornerRadius: 5)
        return Button {
            if expanded === reader.revealed { reader.toggleTranslation(item.id) }
        } label: {
            shape.fill(Color.persimmon.opacity(highlighted ? 0.16 : 0.035))
                .overlay(shape.stroke(.white.opacity(0.85), lineWidth: highlighted ? 4 : 2.8))
                .overlay(shape.stroke(Color.persimmon.opacity(highlighted ? 1 : 0.85), lineWidth: highlighted ? 2.4 : 1.3))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: max(12, box.width), height: max(12, box.height))
        .onHover { hover(item.id, $0) }
        .accessibilityLabel("第 \(item.number) 句，\(item.line.ja)")
        .anchorPreference(key: Endpoints.self, value: .bounds) { [.text(item.id): $0] }
        .position(x: box.midX, y: box.midY)
    }

    private func note(_ line: Line, number: Int, left: Bool = false) -> some View {
        let highlighted = active(line.order)
        let selected = expanded.focusedID == line.order
        let shape = RoundedRectangle(cornerRadius: 10)
        return Button {
            if expanded === reader.revealed { reader.toggleTranslation(line.order) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                if line.kind != .dialogue || line.unclear {
                    Text([line.kind == .dialogue ? nil : line.kind.rawValue, line.unclear ? "字迹难辨" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color.persimmon)
                }
                RubyText(text: line.ja, spans: pronunciation.spans(for: line), size: CGFloat(noteSize))
                    .allowsHitTesting(false)
                    .accessibilityLabel(line.ja)
                if expanded.contains(line.order) {
                    Divider().padding(.vertical, 3)
                    Text(line.zh).font(.system(size: CGFloat(noteSize + 1), weight: .semibold))
                        .foregroundStyle(Color.persimmon).lineSpacing(3)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(left ? .trailing : .leading, 21)
            .padding(left ? .leading : .trailing, 34).padding(.vertical, 12)
            .fixedSize(horizontal: false, vertical: true)
            .background(shape.fill(selected ? Color(red: 1, green: 0.964, blue: 0.925) : Color.paper)
                .shadow(color: .black.opacity(0.055), radius: 3, y: 2))
            .overlay(shape.stroke(highlighted ? Color.persimmon : .rule, lineWidth: highlighted ? 1.6 : 0.8))
            .overlay(alignment: left ? .trailing : .leading) {
                Text(String(format: "%02d", number))
                    .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 19)
                    .background(highlighted ? Color.persimmon : Color(red: 0.65, green: 0.31, blue: 0.20), in: Capsule())
                    .offset(x: left ? 10 : -10)
                    .accessibilityHidden(true)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityValue("第 \(number) 句")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilitySortPriority(-Double(number))
        .help(expanded.contains(line.order) ? "收起中文" : "查看中文")
        .overlay(alignment: left ? .leading : .trailing) {
            if expanded === reader.revealed {
                ListenButton(reader: reader, line: line, number: number, highlighted: highlighted)
                    .padding(.horizontal, 3)
            }
        }
        .onHover { hover(line.order, $0) }
    }

    private func leaders(_ notes: [Annotation], anchors: [Endpoint: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            Canvas { context, _ in
                // A long connector must not strike through another bubble's lettering.
                var lettering = Path()
                for item in notes {
                    if let text = anchors[.text(item.id)] {
                        lettering.addRect(proxy[text].insetBy(dx: 3, dy: 3))
                    }
                }
                context.clip(to: lettering, options: .inverse)
                for item in notes {
                    guard let text = anchors[.text(item.id)], let note = anchors[.note(item.id)] else { continue }
                    let a = proxy[text], b = proxy[note]
                    let from = CGPoint(x: item.left ? a.minX : a.maxX, y: a.midY)
                    let to = CGPoint(x: item.left ? b.maxX + 10 : b.minX - 10, y: b.midY)
                    let highlighted = active(item.id)
                    let color = Color.persimmon.opacity(highlighted ? 1 : 0.72)
                    var path = Path()
                    path.move(to: from)
                    let bend = (from.x + to.x) / 2
                    path.addCurve(to: to, control1: CGPoint(x: bend, y: from.y), control2: CGPoint(x: bend, y: to.y))
                    context.stroke(path, with: .color(.white.opacity(0.82)), lineWidth: highlighted ? 4 : 3)
                    context.stroke(path, with: .color(color), lineWidth: highlighted ? 2 : 1.15)
                    let dot = Path(ellipseIn: CGRect(x: from.x - 3, y: from.y - 3, width: 6, height: 6))
                    context.fill(dot, with: .color(color))
                }
            }
        }.allowsHitTesting(false)
    }
}
