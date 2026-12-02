import Foundation

/// Estimated costs of saved sessions, computed from their traces off the main thread and cached.
/// Recomputed when a session's trace grows (its report or Copilot QA) or prices change.
@MainActor @Observable
final class SessionCosts {
    private(set) var costs: [UUID: SessionCost] = [:]
    /// Model calls made outside sessions (profile prep, ready answers, replays…), from the usage log.
    private(set) var outside: SessionCost?
    @ObservationIgnored private var loading: Set<UUID> = []
    @ObservationIgnored private var loadingOutside = false
    @ObservationIgnored private var prices = PriceBook()

    func cost(_ id: UUID) -> SessionCost? { costs[id] }

    /// Starts computing any of these sessions not computed yet.
    func ensure(_ ids: [UUID], prices: PriceBook) {
        if prices != self.prices {
            self.prices = prices
            costs = [:]
            outside = nil
        }
        if outside == nil { refreshOutside() }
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

    /// Re-reads the usage log (after a call outside a session was logged).
    func refreshOutside() {
        guard !loadingOutside, let log = UsageLog.shared else { return }
        loadingOutside = true
        let url = log.url
        Task.detached(priority: .utility) { [prices] in
            let cost = UsageLog.cost(url, prices: prices)
            await MainActor.run {
                self.outside = cost
                self.loadingOutside = false
            }
        }
    }

    /// Everything spent so far: the given sessions that have been computed, plus calls outside sessions.
    func total(_ ids: [UUID]) -> (all: SessionCost, sessions: SessionCost, computed: Int) {
        var sessions = SessionCost()
        let known = ids.compactMap { costs[$0] }
        known.forEach { sessions.add($0) }
        var all = sessions
        if let outside { all.add(outside) }
        return (all, sessions, known.count)
    }
}

extension SessionCost {
    /// A multi-line breakdown: models by purpose, then transcription.
    var breakdown: String {
        var lines = ["Estimated cost: \(Self.format(total))"]
        let parts = byPurpose.sorted { $0.value > $1.value }
            .map { "\($0.key.label) \(Self.format($0.value))" }
        lines.append("Models: \(Self.format(models)) over \(Self.count(calls, "call"))"
                     + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"))
        if speechMinutes > 0 {
            lines.append("Transcription: \(Self.format(speech)) for \(Int(speechMinutes.rounded())) stream-minutes of Deepgram")
        } else {
            lines.append("Transcription: free (on-device or none)")
        }
        if unpricedCalls > 0 {
            lines.append("\(Self.count(unpricedCalls, "call")) with no known price, not included; set prices in Settings → Models → Prices.")
        }
        return lines.joined(separator: "\n")
    }

    /// The breakdown with a note on what it rests on, for tooltips.
    var tooltip: String { breakdown + "\nAn estimate from token counts and list prices." }
}
