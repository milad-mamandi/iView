import SwiftUI

/// Renders text with ⟦invented⟧ in orange and ⟪sourced⟫ in blue, plus light Markdown (bold, code).
struct MarkedTextView: View {
    let text: String
    var size: CGFloat = 13
    var baseColor: Color = OV.text
    var inventedColor: Color = OV.invented
    var sourcedColor: Color = OV.sourced

    var spokenWords: Range<Int>?
    var readUpTo: Int? = nil

    var body: some View {
        Text(attributed).font(.system(size: size)).textSelection(.enabled)
    }

    var attributed: AttributedString {
        var out = AttributedString()
        for seg in MarkedText.segments(text) {
            var part = (try? AttributedString(markdown: seg.text,
                                              options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(seg.text)
            switch seg.kind {
            case .plain: part.foregroundColor = baseColor
            case .invented: part.foregroundColor = inventedColor
            case .sourced: part.foregroundColor = sourcedColor
            }
            out += part
        }
        if spokenWords != nil || (readUpTo ?? 0) > 0 {
            let words = out.characters.split(whereSeparator: SpokenPhrase.separatesWords)
            let dimEnd = min(readUpTo ?? 0, spokenWords?.lowerBound ?? (readUpTo ?? 0))
            if dimEnd > 0, !words.isEmpty {
                let end = words[min(dimEnd, words.count) - 1].endIndex
                out[out.startIndex..<end].foregroundColor = baseColor.opacity(0.38)
            }
            if let spokenWords,
               words.indices.contains(spokenWords.lowerBound),
               words.indices.contains(spokenWords.upperBound - 1) {
                let range = words[spokenWords.lowerBound].startIndex..<words[spokenWords.upperBound - 1].endIndex
                out[range].backgroundColor = OV.you.opacity(0.4)
            }
        }
        return out
    }
}

/// Light-background variant for regular windows.
extension MarkedTextView {
    static func window(_ text: String, size: CGFloat = 13) -> MarkedTextView {
        MarkedTextView(text: text, size: size, baseColor: .primary,
                       inventedColor: Color(red: 0.85, green: 0.45, blue: 0.0),
                       sourcedColor: Color(red: 0.1, green: 0.42, blue: 0.85))
    }
}
