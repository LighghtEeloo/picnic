import SwiftUI
import CoreText
import PicnicCore

/// Measure and draw with the same Core Text lines so the card and its leader
/// include the actual ruby height, even after changing the font or window size.
struct RubyText: NSViewRepresentable, Equatable {
    let text: String
    let spans: [RubySpan]
    let size: CGFloat

    func makeNSView(context: Context) -> RubyView { RubyView() }

    func updateNSView(_ view: RubyView, context: Context) {
        if view.content != self {
            view.content = self
            view.needsDisplay = true
            view.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RubyView, context: Context) -> CGSize? {
        let width = proposal.width ?? 240
        guard width.isFinite, width > 0 else { return .zero }
        return CGSize(width: width, height: nsView.layout(for: self, width: width).height)
    }
}

final class RubyView: NSView {
    var content: RubyText?
    private var cached: (text: RubyText, width: CGFloat, layout: RubyLayout)?

    func layout(for text: RubyText, width: CGFloat) -> RubyLayout {
        if let cached, cached.text == text, cached.width == width { return cached.layout }
        let result = RubyLayout(text, width: width)
        cached = (text, width, result)
        return result
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let content, bounds.width > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        let paragraph = layout(for: content, width: bounds.width)
        for row in paragraph.rows {
            context.saveGState()
            context.translateBy(x: 0, y: bounds.height - row.baseline)
            context.scaleBy(x: row.scale, y: row.scale)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(row.line, context)
            context.restoreGState()
        }
    }
}

struct RubyLayout {
    struct Row {
        let line: CTLine
        let baseline: CGFloat
        let scale: CGFloat
    }

    private(set) var rows = [Row]()
    private(set) var height: CGFloat = 0

    init(_ input: RubyText, width: CGFloat) {
        let font = CTFontCreateWithName("HiraginoSans-W5" as CFString, input.size, nil)
        let text = NSMutableAttributedString(string: input.text, attributes: [
            .font: font, .foregroundColor: NSColor(white: 0.15, alpha: 1)
        ])
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName("HiraginoSans-W4" as CFString, max(10, input.size * 0.6), nil),
            kCTForegroundColorAttributeName: CGColor(red: 0.50, green: 0.27, blue: 0.18, alpha: 1)
        ]
        for span in input.spans {
            let ruby = CTRubyAnnotationCreateWithAttributes(.center, .none, .before, span.reading as CFString,
                                                            attributes as CFDictionary)
            text.addAttribute(.init(kCTRubyAnnotationAttributeName as String), value: ruby, range: span.range)
        }

        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var start = 0
        while start < text.length {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, width)
            if count <= 0 {
                count = (text.string as NSString).rangeOfComposedCharacterSequence(at: start).length
            }
            // Do not sever a compound at the wrap point. An unusually wide
            // annotated word gets its own fitted line rather than losing text.
            let end = start + count
            if let range = input.spans.first(where: { $0.range.location < end && end < NSMaxRange($0.range) })?.range {
                count = range.location > start ? range.location - start : NSMaxRange(range) - start
            }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let length = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let scale = min(1, width / max(1, length))
            if !rows.isEmpty { height += 3 }
            height += ceil(ascent * scale)
            rows.append(Row(line: line, baseline: height, scale: scale))
            height += ceil(descent * scale)
            start += count
        }
    }
}
