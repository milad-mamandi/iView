import SwiftUI

/// The last two lines of the conversation (including live interim text), one line each.
struct TranscriptStrip: View {
    @Environment(AppState.self) private var state
    var maxLines = 2

    var body: some View {
        let lines = recentLines
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                LevelMeter(label: "You", level: state.transcriber.levels[.me] ?? 0,
                           ok: state.transcriber.micOK, color: OV.you)
                LevelMeter(label: "Interviewer", level: state.transcriber.levels[.interviewer] ?? 0,
                           ok: state.transcriber.systemAudioOK, color: OV.them)
                Spacer()
                if state.isRunning {
                    Text(state.transcriber.engineName).font(.system(size: 10)).foregroundStyle(OV.dim)
                }
            }
            if lines.isEmpty {
                Text(state.isRunning ? "Waiting for speech…" : "Transcript appears here once you start.")
                    .font(.system(size: 11)).foregroundStyle(OV.dim)
            }
            ForEach(lines, id: \.id) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.speaker == .me ? "You" : "Them")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(line.speaker == .me ? OV.you : OV.them)
                        .frame(width: 34, alignment: .leading)
                    Text(line.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(line.interim ? OV.dim : OV.text.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        }
    }

    private struct Line: Identifiable { var id: String; var speaker: Speaker; var text: String; var interim: Bool }

    private var recentLines: [Line] {
        var lines = state.transcript.utterances.suffix(maxLines).map {
            Line(id: $0.id.uuidString, speaker: $0.speaker, text: $0.text, interim: false)
        }
        for speaker in [Speaker.interviewer, .me] {
            if let t = state.transcript.interim[speaker], !t.isEmpty {
                lines.append(Line(id: "interim-\(speaker.rawValue)", speaker: speaker, text: t, interim: true))
            }
        }
        return Array(lines.suffix(maxLines))
    }
}

struct LevelMeter: View {
    let label: String
    let level: Float
    let ok: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(ok ? color : OV.dim.opacity(0.5)).frame(width: 6, height: 6)
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(OV.dim)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(color.opacity(0.85)).frame(width: geo.size.width * CGFloat(level))
                }
            }
            .frame(width: 36, height: 4)
        }
    }
}
