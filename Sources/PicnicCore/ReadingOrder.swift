import Foundation

/// Page direction is independent of how panels and bubbles flow within a page.
/// Line.order remains the identity assigned by the stream, never a display rank.
public struct ReadingOrder: Codable, Equatable, Sendable {
    public enum Direction: String, Codable, CaseIterable, Sendable {
        case rightToLeft, leftToRight

        public var label: String { self == .rightToLeft ? "从右往左" : "从左往右" }
    }

    public var pages: Direction
    public var dialogue: Direction

    public init(pages: Direction = .rightToLeft, dialogue: Direction = .rightToLeft) {
        self.pages = pages
        self.dialogue = dialogue
    }

    public func arrange(_ lines: [Line]) -> [Line] {
        let source = lines.sorted { $0.order < $1.order }
        if !source.contains(where: { $0.side == .right || $0.side == .left }) {
            return withinPage(source)
        }
        let sides: [Line.Side] = pages == .rightToLeft ? [.right, .left] : [.left, .right]
        var ordered = sides.flatMap { side in
            withinPage(source.filter { $0.side == side })
        }.makeIterator()
        // A cross-spine utterance has no single page. Keep its place in the
        // narrative instead of duplicating it or assigning it to a half by x.
        return source.map { $0.side == .spread ? $0 : (ordered.next() ?? $0) }
    }

    private struct PanelID: Hashable {
        let name: String
        let row: Int?
    }

    private struct Block {
        var box: CGRect
        var lines: [Line]
    }

    private func withinPage(_ lines: [Line]) -> [Line] {
        // Read all the bubbles in one panel before entering the next. With no
        // panel label a bubble participates in the page layout on its own.
        var panels = [Block]()
        var index = [PanelID: Int]()
        var hasPanelRows = true
        for line in lines {
            guard let box = line.box else { continue }
            let panel = line.panel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = PanelID(name: panel, row: line.panelRow)
            if panel.isEmpty || line.panelRow == nil { hasPanelRows = false }
            if let i = index[key] {
                panels[i].box = panels[i].box.union(box)
                panels[i].lines.append(line)
            } else {
                if !panel.isEmpty { index[key] = panels.count }
                panels.append(Block(box: box, lines: [line]))
            }
        }
        // Two panels side by side may have text at completely different heights.
        // Prefer explicit panel rows when available, otherwise use box overlap.
        let layout: [Block]
        if hasPanelRows {
            layout = panels.sorted { a, b in
                let rowA = a.lines.first?.panelRow ?? 0
                let rowB = b.lines.first?.panelRow ?? 0
                return rowA == rowB ? horizontal(a, b) : rowA < rowB
            }
        } else {
            layout = byRows(panels)
        }
        var located = layout.flatMap { panel in
            let bubbles = panel.lines.compactMap { line in line.box.map { Block(box: $0, lines: [line]) } }
            return byRows(bubbles).flatMap(\.lines)
        }.makeIterator()
        // Unlocated text keeps its original slot within this page.
        return lines.map { $0.box == nil ? $0 : (located.next() ?? $0) }
    }

    private func byRows(_ blocks: [Block]) -> [Block] {
        // Group before sorting: pairwise "roughly level" comparisons are not
        // transitive. Compare to the first box so a tall bubble cannot chain rows.
        let vertical = blocks.sorted { $0.box.midY < $1.box.midY }
        var rows = [[Block]]()
        for block in vertical {
            if let first = rows.last?.first, Self.sameRow(first.box, block.box) {
                rows[rows.count - 1].append(block)
            } else {
                rows.append([block])
            }
        }
        return rows.flatMap { $0.sorted(by: horizontal) }
    }

    private func horizontal(_ a: Block, _ b: Block) -> Bool {
        dialogue == .rightToLeft ? a.box.midX > b.box.midX : a.box.midX < b.box.midX
    }

    private static func sameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return overlap >= min(a.height, b.height) * 0.25
    }
}
