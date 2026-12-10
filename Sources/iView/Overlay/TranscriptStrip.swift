import SwiftUI

/// The last two lines of the conversation (including live interim text), one line each,
/// in a recessed well with both audio channels' levels on top.
struct TranscriptStrip: View {
    @Environment(AppState.self) private var state
    var maxLines = 2
    var compact = false

    var body: some View {
        let lines = recentLines
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                LevelMeter(label: "You", level: state.transcriber.levels[.me] ?? 0,
                           ok: state.transcriber.micOK, color: OV.you)
                if state.isRunning && state.warnedAboutMissingMicWords {
                    Button { state.transcriber.restartMicWithoutEchoCancellation() } label: {
                        HStack(spacing: 4) {
                            if state.transcriber.micRestarting {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "mic.slash")
                            }
                            Text(state.transcriber.micRestarting ? "Retrying…" : "Retry mic")
                        }
                    }
                    .chip(OV.invented)
                    .disabled(state.transcriber.micRestarting)
                    .fixedSize()
                    .tip(state.transcriber.micEchoCancellationActive
                         ? "Restart microphone without echo cancellation"
                         : "Restart microphone capture")
                }
                LevelMeter(label: "Interviewer", level: state.transcriber.levels[.interviewer] ?? 0,
                           ok: state.transcriber.systemAudioOK, color: OV.them)
                Spacer()
                if state.isRunning {
                    Text(state.transcriber.engineName).font(.system(size: 10)).foregroundStyle(OV.dim)
                    LiveCost()
                }
            }
            if lines.isEmpty && !compact {
                Text(state.isRunning ? "Waiting for speech…" : "The conversation appears here once you start.")
                    .font(.system(size: 11.5)).foregroundStyle(OV.dim)
            }
            ForEach(lines, id: \.id) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.speaker == .me ? "YOU" : "THEM")
                        .overlayEyebrow(line.speaker == .me ? OV.you : OV.them)
                        .frame(width: 34, alignment: .leading)
                    Text(line.text)
                        .font(.system(size: 12))
                        .foregroundStyle(line.interim ? OV.dim : OV.text.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, compact ? 3 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).fill(OV.well))
        .overlay(RoundedRectangle(cornerRadius: OV.cardRadius, style: .continuous).strokeBorder(OV.hairline))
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

/// A channel's name with five bars that light up with its level; grey when the channel is off.
struct LevelMeter: View {
    let label: String
    let level: Float
    let ok: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(0..<5, id: \.self) { i in
                    let lit = ok && level > Float(i) * 0.16 + 0.02
                    RoundedRectangle(cornerRadius: 1)
                        .fill(lit ? color : Color.white.opacity(0.16))
                        .frame(width: 2.5, height: 4 + CGFloat(i) * 1.6)
                }
            }
            .frame(height: 11, alignment: .bottom)
            .animation(.easeOut(duration: 0.1), value: level)
            Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(ok ? OV.text.opacity(0.75) : OV.dim)
        }
        .tip(ok ? "\(label) audio is coming in" : "\(label) audio isn't available yet")
    }
}

/// What this session has cost so far: model calls plus Deepgram time, refreshed every few seconds.
private struct LiveCost: View {
    @Environment(AppState.self) private var state

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            if let session = state.session {
                let cost = SessionCost(events: session.costEvents, prices: state.settings.priceBook, now: context.date)
                // "+" and orange: some calls have no known price, so the real cost is higher.
                let partial = cost.unpricedCalls > 0
                HStack(spacing: 3) {
                    Image(systemName: "dollarsign.circle")
                    Text(SessionCost.format(cost.total, symbol: false) + (partial ? "+" : "")).monospacedDigit()
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(partial ? OV.invented : OV.dim)
                .contextMenu { Text(cost.tooltip(openRouterKey: state.openRouterKeyInfo)) }
                .tip(cost.tooltip(openRouterKey: state.openRouterKeyInfo))
            }
        }
    }
}
