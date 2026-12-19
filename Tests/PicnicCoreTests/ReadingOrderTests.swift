import Foundation
import Testing
@testable import Picnic
@testable import PicnicCore

@MainActor
@Test func pageAndDialogueDirectionsAreIndependent() {
    let lines = Example.lines
    let rtl = ReadingOrder()
    #expect(rtl.pages == .rightToLeft && rtl.dialogue == .rightToLeft)
    #expect(rtl.arrange(lines).map(\.order) == [1, 2, 3, 4, 5, 6])
    let pages = ReadingOrder(pages: .leftToRight)
    #expect(pages.arrange(lines).map(\.order) == [4, 5, 6, 1, 2, 3])
    let dialogue = ReadingOrder(dialogue: .leftToRight)
    #expect(dialogue.arrange(lines).map(\.order) == [2, 1, 3, 5, 4, 6])
    let both = ReadingOrder(pages: .leftToRight, dialogue: .leftToRight)
    #expect(both.arrange(lines).map(\.order) == [5, 4, 6, 2, 1, 3])
}

private func bubble(_ id: Int, _ side: Line.Side, _ x: Double, _ y: Double, panel: String? = nil) -> Line {
    Line(id, side, panel, "海", "海", box: CGRect(x: x, y: y, width: 0.05, height: 0.15))
}

@Test(arguments: [Line.Side.single, .detail])
func readRowsNotWholePageBackwards(_ side: Line.Side) {
    let lines = [
        bubble(1, side, 0.1, 0.05), bubble(2, side, 0.8, 0.09),
        bubble(3, side, 0.9, 0.65), bubble(4, side, 0.2, 0.63)
    ]
    #expect(ReadingOrder().arrange(lines).map(\.order) == [2, 1, 3, 4])
    #expect(ReadingOrder(pages: .leftToRight).arrange(lines).map(\.order) == [2, 1, 3, 4])
    #expect(ReadingOrder(dialogue: .leftToRight).arrange(lines).map(\.order) == [1, 2, 4, 3])
}

@Test func finishEachPanelBeforeNext() {
    let lines = [
        bubble(1, .right, 0.6, 0.12, panel: "左上"),
        bubble(2, .right, 0.85, 0.1, panel: "右上"),
        bubble(3, .right, 0.88, 0.4, panel: "右上"),
        bubble(4, .right, 0.55, 0.7, panel: "下方")
    ]
    #expect(ReadingOrder().arrange(lines).map(\.order) == [2, 3, 1, 4])
    #expect(ReadingOrder(dialogue: .leftToRight).arrange(lines).map(\.order) == [1, 2, 3, 4])
}

@Test func usePanelRowsEvenWhenBubblesAreNotLevel() throws {
    let text = #"""
    [
      {"order":1,"side":"单页","kind":"对白","ja":"海","zh":"海","unclear":false,"panel":"左格","panel_row":1,"box_2d":[20,100,100,200]},
      {"order":2,"side":"单页","kind":"对白","ja":"海","zh":"海","unclear":false,"panel":"右格","panel_row":1,"box_2d":[350,800,400,900]},
      {"order":3,"side":"单页","kind":"对白","ja":"海","zh":"海","unclear":false,"panel":"右格","panel_row":2,"box_2d":[600,800,700,900]}
    ]
    """#
    let lines = try JSONDecoder().decode([Line].self, from: Data(text.utf8))
    #expect(ReadingOrder().arrange(lines).map(\.order) == [2, 1, 3])
    #expect(ReadingOrder(dialogue: .leftToRight).arrange(lines).map(\.order) == [1, 2, 3])
}

@Test func preserveUnlocatedSlotsAndSingleSpine() {
    let lines = [
        bubble(1, .left, 0.2, 0.6),
        Line(2, .spread, nil, "海", "海"),
        bubble(3, .right, 0.6, 0.1),
        Line(4, .right, nil, "海", "海"),
        bubble(5, .right, 0.8, 0.11)
    ]
    let sorted = ReadingOrder().arrange(lines)
    #expect(sorted.map(\.order) == [5, 2, 4, 3, 1])
    let notes = Annotation.located(sorted)
    #expect(notes.map(\.id) == [5, 3, 1])
    #expect(notes.map(\.number) == [1, 4, 5])
}

@MainActor
@Test func changingOrderKeepsSelectedSentence() throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let reader = Reader(defaults: defaults)
    reader.lineFocus.toggle(1)
    reader.readingOrder.pages = .leftToRight
    reader.readingOrder.dialogue = .leftToRight
    let notes = Annotation.located(reader.orderedLines)
    #expect(notes.filter { reader.lineFocus.selectedID == $0.id }.map(\.number) == [5])
    #expect(notes.filter { !$0.left }.map(\.id) == [2, 1, 3])
    #expect(!reader.busy && reader.pending == nil)
    #expect(Reader(defaults: defaults).readingOrder == ReadingOrder(pages: .leftToRight, dialogue: .leftToRight))
}

@Test func promptUsesSelectedDirections() {
    let order = ReadingOrder(pages: .leftToRight, dialogue: .rightToLeft)
    #expect(Region.spread.instruction(order: order).contains("先读完整个左页"))
    #expect(Region.spread.instruction(order: order).contains("同排分镜从右往左"))
    #expect(Region.single.instruction(order: order).contains("不分左右页"))
    #expect(Region.detail.instruction(order: ReadingOrder(dialogue: .leftToRight)).contains("并排的台词也从左往右"))
    let instruction = Region.single.instruction(order: order)
    #expect(instruction.contains("\"english\"") && instruction.contains("ニルヴァーナ"))
}

@Test func cardsStayInSequenceAroundTheirSharedCenter() {
    let positions = MarginLayout.origins([(150, 40), (90, 40)], height: 300)
    #expect(positions == [75, 125])
}
