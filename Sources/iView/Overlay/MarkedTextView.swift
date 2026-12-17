import AppKit
import SwiftUI

/// Renders text with ⟦invented⟧ in orange and ⟪sourced⟫ in blue, plus light Markdown (bold, code).
struct MarkedTextView: View {
    let text: String
    var size: CGFloat = 13
    var baseColor: Color = OV.text
    var inventedColor: Color = OV.invented
    var sourcedColor: Color = OV.sourced
    var selectable: Bool = true

    var spokenWords: Range<Int>?
    var readUpTo: Int? = nil

    var body: some View {
        Text(attributed).font(.system(size: size)).textSelectionIf(selectable)
    }

    var attributed: AttributedString {
        Self.buildAttributed(
            text: text,
            baseColor: baseColor,
            inventedColor: inventedColor,
            sourcedColor: sourcedColor,
            spokenWords: spokenWords,
            readUpTo: readUpTo
        )
    }

    private static let sourcedStart: Character = "\u{E000}"
    private static let sourcedEnd: Character = "\u{E001}"
    private static let inventedStart: Character = "\u{E002}"
    private static let inventedEnd: Character = "\u{E003}"
    private static let sentinels: Set<Character> = [sourcedStart, sourcedEnd, inventedStart, inventedEnd]

    static func buildAttributed(
        text: String,
        baseColor: Color = OV.text,
        inventedColor: Color = OV.invented,
        sourcedColor: Color = OV.sourced,
        spokenWords: Range<Int>? = nil,
        readUpTo: Int? = nil
    ) -> AttributedString {
        var marked = ""
        for seg in MarkedText.segments(text) {
            let clean = String(seg.text.filter { !sentinels.contains($0) })
            switch seg.kind {
            case .plain: marked += clean
            case .sourced: marked += "\(sourcedStart)\(clean)\(sourcedEnd)"
            case .invented: marked += "\(inventedStart)\(clean)\(inventedEnd)"
            }
        }
        let parsed = (try? AttributedString(markdown: marked,
                                           options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(marked)
        var out = AttributedString()
        var activeKind: MarkedText.Segment.Kind = .plain
        for run in parsed.runs {
            let slice = String(parsed[run.range].characters)
            var buffer = ""
            func flush(_ kind: MarkedText.Segment.Kind) {
                guard !buffer.isEmpty else { return }
                var piece = AttributedString(buffer, attributes: run.attributes)
                piece.foregroundColor = switch kind {
                case .plain: baseColor
                case .invented: inventedColor
                case .sourced: sourcedColor
                }
                out += piece
                buffer = ""
            }
            for ch in slice {
                if ch == sourcedStart {
                    flush(activeKind)
                    activeKind = .sourced
                } else if ch == sourcedEnd {
                    flush(activeKind)
                    activeKind = .plain
                } else if ch == inventedStart {
                    flush(activeKind)
                    activeKind = .invented
                } else if ch == inventedEnd {
                    flush(activeKind)
                    activeKind = .plain
                } else {
                    buffer.append(ch)
                }
            }
            flush(activeKind)
        }
        if spokenWords != nil || (readUpTo ?? 0) > 0 {
            let words = out.characters.split(whereSeparator: SpokenPhrase.separatesWords)
            let dimEnd = min(readUpTo ?? 0, spokenWords?.lowerBound ?? (readUpTo ?? 0))
            if dimEnd > 0, !words.isEmpty {
                let end = words[min(dimEnd, words.count) - 1].endIndex
                out[out.startIndex..<end].foregroundColor = baseColor.opacity(0.38)
            }
            if let spokenWords, !spokenWords.isEmpty,
               words.indices.contains(spokenWords.lowerBound),
               words.indices.contains(spokenWords.upperBound - 1) {
                let range = words[spokenWords.lowerBound].startIndex..<words[spokenWords.upperBound - 1].endIndex
                out[range].backgroundColor = OV.you.opacity(0.4)
            }
        }
        return out
    }
}

/// Adaptive variant for regular windows (supports both Light and Dark Mode).
extension MarkedTextView {
    static func window(_ text: String, size: CGFloat = 13) -> MarkedTextView {
        MarkedTextView(
            text: text,
            size: size,
            baseColor: .primary,
            inventedColor: Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(red: 1.0, green: 0.72, blue: 0.35, alpha: 1)
                    : NSColor(red: 0.80, green: 0.42, blue: 0.0, alpha: 1)
            }),
            sourcedColor: Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(red: 0.45, green: 0.75, blue: 1.0, alpha: 1)
                    : NSColor(red: 0.08, green: 0.40, blue: 0.84, alpha: 1)
            })
        )
    }
}
