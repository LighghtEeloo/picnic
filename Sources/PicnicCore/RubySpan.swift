import Foundation

extension Line {
    /// Only replace verified source ranges. Keep particles, okurigana, and punctuation intact.
    public func speechText(preferKana: Bool) -> String {
        guard preferKana, !kana.isEmpty else { return ja }
        let result = NSMutableString(string: ja)
        for span in kana.reversed() {
            result.replaceCharacters(in: span.range, with: span.reading)
        }
        return result as String
    }
}

/// A verified range in the *original* Japanese string. Core Text indexes UTF-16,
/// so do not compute offsets from the lengths of strings supplied by the agent.
public struct RubySpan: Equatable, Sendable {
    public let range: NSRange
    public let reading: String

    enum Script {
        case kana, romaji

        func requiresReading(_ character: Character) -> Bool {
            switch self {
            case .kana:
                return character.unicodeScalars.first?.properties.isIdeographic == true || character == "々" || character == "〆"
            case .romaji:
                return character.isLetter || character.isNumber
            }
        }

        func accepts(_ reading: String) -> Bool {
            guard !reading.isEmpty else { return false }
            return reading.unicodeScalars.allSatisfy { scalar in
                switch self {
                case .kana: (0x3041...0x309F).contains(scalar.value) || scalar == "ー"
                case .romaji: scalar.isASCII && scalar.properties.isAlphabetic || "āīūēōĀĪŪĒŌ'-’".unicodeScalars.contains(scalar)
                }
            }
        }
    }

    /// Keep null placeholders for unread words so a later repeated character
    /// still receives its own reading when a saved page is reopened.
    static func pairs(_ spans: [RubySpan], in source: String, script: Script) -> [[String?]] {
        guard !spans.isEmpty else { return [] }
        var result = [[String?]]()
        var cursor = source.startIndex
        func gap(to end: String.Index) {
            for c in source[cursor..<end] where script.requiresReading(c) {
                result.append([String(c), nil])
            }
        }
        for span in spans {
            guard let range = Range(span.range, in: source), range.lowerBound >= cursor else { return [] }
            gap(to: range.lowerBound)
            result.append([String(source[range]), span.reading])
            cursor = range.upperBound
        }
        gap(to: source.endIndex)
        return result
    }

    /// Consume pairs in order. Never search ahead past a different word to
    /// "recover" a match: repeated kanji may have different readings.
    static func align(_ pairs: [[String?]], with source: String, script: Script) -> [RubySpan] {
        var remaining = source[...]
        var spans = [RubySpan]()
        for pair in pairs {
            guard pair.count == 2, let base = pair[0], !base.isEmpty else { return [] }
            while let first = remaining.first, !script.requiresReading(first), first != base.first {
                remaining = remaining.dropFirst()
            }
            let original = remaining.prefix(base.count)
            guard original == base else { return [] }
            remaining = remaining[original.endIndex...]
            guard base.allSatisfy(script.requiresReading), let reading = pair[1],
                  script.accepts(reading), reading.count <= 8 * base.count else { continue }
            let range = NSRange(original.startIndex..<original.endIndex, in: source)
            spans.append(RubySpan(range: range, reading: reading))
        }
        return remaining.contains(where: script.requiresReading) ? [] : spans
    }
}
