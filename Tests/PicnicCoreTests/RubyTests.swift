import SwiftUI
import Testing
import CoreText
@testable import Picnic
@testable import PicnicCore

@Test func compoundAndRepeatedCharacters() {
    let ja = "🌊今日、日が昇った。"
    let line = Line(1, .single, nil, ja, "今天，太阳升起来了。",
                    kana: [["今日","きょう"], ["日","ひ"], ["昇","のぼ"]],
                    romaji: [["今日","kyō"], ["日","hi"], ["が","ga"], ["昇った","nobotta"]])
    #expect(line.kana.map { (ja as NSString).substring(with: $0.range) } == ["今日","日","昇"])
    #expect(line.kana.map(\.range) == [NSRange(location: 2, length: 2), NSRange(location: 5, length: 1),
                                      NSRange(location: 7, length: 1)])
    #expect(line.romaji.map { (ja as NSString).substring(with: $0.range) } == ["今日","日","が","昇った"])
    #expect(line.speechText(preferKana: true) == "🌊きょう、ひがのぼった。")
    #expect(line.speechText(preferKana: false) == ja)
}

@Test func uncertainReadingsDoNotShiftLaterOnes() {
    let line = Line(1, .single, nil, "生の生き物", "活物",
                    kana: [["生",nil], ["生","い"], ["物","もの"]])
    #expect(line.kana.map(\.reading) == ["い", "もの"])
    #expect(line.kana.first?.range.location == 2)
    #expect(line.speechText(preferKana: true) == "生のいきもの")
    #expect(RubySpan.align([["生","い"], ["物","もの"]], with: line.ja, script: .kana).isEmpty)
    #expect(RubySpan.align([["が","が"]], with: "が", script: .kana).isEmpty)
}

@Test func malformedReadingsPreserveOriginalAndOtherScript() throws {
    let json = #"{"order":1,"side":"单页","kind":"对白","ja":"海が","zh":"海","unclear":false,"kana":[["山","やま"]],"romaji":[["海","umi"],["が","ga"]]}"#
    var parser = LineDecoder(region: .single)
    try parser.append(json) { _ in }
    let page = try parser.finish { _ in }
    guard case let .lines(lines) = page else { Issue.record("Missing line"); return }
    let line = try #require(lines.first)
    #expect(line.ja == "海が")
    #expect(line.kana.isEmpty)
    #expect(line.romaji.map(\.reading) == ["umi","ga"])
    #expect(line.speechText(preferKana: true) == "海が")
    #expect(RubySpan.align([["海","中文"]], with: "海", script: .romaji).isEmpty)
}

@MainActor
@Test func rubyHeightIsReservedOnlyWhenVisible() {
    let line = Line(1, .single, nil, "今日", "今天", kana: [["今日","きょう"]])
    let annotated = RubyText(text: line.ja, spans: line.kana, size: 20)
    let plain = RubyText(text: line.ja, spans: [], size: 20)
    #expect(RubyLayout(annotated, width: 152).height > RubyLayout(plain, width: 152).height)
    let narrow = RubyLayout(annotated, width: 25)
    #expect(narrow.rows.count == 1)
    #expect((narrow.rows.first?.scale ?? 1) < 1)
}

@MainActor
@Test func wrappedRubyStaysWithItsBase() {
    for line in Example.lines {
        for mode in Pronunciation.allCases {
            let annotated = RubyText(text: line.ja, spans: mode.spans(for: line), size: 26)
            let result = RubyLayout(annotated, width: 152)
            let ranges = result.rows.map { CTLineGetStringRange($0.line) }
            #expect(ranges.map(\.length).reduce(0,+) == line.ja.utf16.count)
            #expect(result.height > 0)
            for span in annotated.spans {
                #expect(ranges.contains { $0.location <= span.range.location && $0.location + $0.length >= NSMaxRange(span.range) })
            }
        }
    }
}
