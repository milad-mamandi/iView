import Foundation

/// Estimated costs of saved sessions, computed from their traces off the main thread and cached.
/// Recomputed when a session's trace grows (its report or Copilot QA) or prices change.
@MainActor @Observable
final class SessionCosts {
    private(set) var costs: [UUID: SessionCost] = [:]
    @ObservationIgnored private var loading: Set<UUID> = []
    @ObservationIgnored private var prices = PriceBook()

    func cost(_ id: UUID) -> SessionCost? { costs[id] }

    /// Starts computing any of these sessions not computed yet.
    func ensure(_ ids: [UUID], prices: PriceBook) {
        if prices != self.prices {
            self.prices = prices
            costs = [:]
        }
        let missing = ids.filter { costs[$0] == nil && !loading.contains($0) }
        guard !missing.isEmpty else { return }
        loading.formUnion(missing)
        Task.detached(priority: .utility) { [prices] in
            var computed: [UUID: SessionCost] = [:]
            for id in missing { computed[id] = SessionCost(events: Tracer.read(id), prices: prices) }
            await MainActor.run { [computed] in
                for (id, cost) in computed { self.costs[id] = cost }
                self.loading.subtract(missing)
            }
        }
    }

    /// Recomputes one session (after its trace changed).
    func refresh(_ id: UUID) {
        costs[id] = nil
        ensure([id], prices: prices)
    }

    /// Sum over the given sessions that have been computed.
    func total(_ ids: [UUID]) -> (dollars: Double, sessions: Int) {
        let known = ids.compactMap { costs[$0] }
        return (known.reduce(0) { $0 + $1.total }, known.count)
    }
}

extension SessionCost {
    /// What a purpose recorded on model calls is, in words.
    static func label(purpose: String) -> String {
        switch purpose {
        case "full": "answers"
        case "instant": "first lines"
        case "detect": "question detection"
        case "refine": "refinements"
        case "update": "answer updates"
        case "verify": "answer checks"
        case "report": "report"
        case "qa": "Copilot QA"
        case "mock": "mock interviewer"
        case "ask": "questions"
        case "judge": "judging"
        case "prep": "prep"
        default: "other"
        }
    }

    /// A multi-line breakdown: models by purpose, then transcription.
    var breakdown: String {
        var lines = ["Estimated cost: \(Self.format(total))"]
        let parts = byPurpose.sorted { $0.value > $1.value }
            .map { "\(Self.label(purpose: $0.key)) \(Self.format($0.value))" }
        lines.append("Models: \(Self.format(models)) over \(calls) call\(calls == 1 ? "" : "s")"
                     + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"))
        if speechMinutes > 0 {
            lines.append("Transcription: \(Self.format(speech)) for \(Int(speechMinutes.rounded())) stream-minutes of Deepgram")
        } else {
            lines.append("Transcription: free (on-device or none)")
        }
        if unpricedCalls > 0 {
            lines.append("\(unpricedCalls) call\(unpricedCalls == 1 ? " has" : "s have") no known price; set one in Settings → Models → Prices.")
        }
        return lines.joined(separator: "\n")
    }
}
