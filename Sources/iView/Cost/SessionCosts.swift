import Foundation

/// Estimated costs of saved sessions, computed from their traces off the main thread and cached.
/// Recomputed when a session's trace grows (its report or Copilot QA) or prices change.
@MainActor @Observable
final class SessionCosts {
    private(set) var costs: [UUID: SessionCost] = [:]
    /// Model calls made outside sessions (profile prep, ready answers, replays…), from the usage log.
    private(set) var outside: SessionCost?
    @ObservationIgnored private var loading: [UUID: UUID] = [:]
    @ObservationIgnored private var outsideRequest: UUID?
    @ObservationIgnored private var outsideNeedsRefresh = false
    @ObservationIgnored private var prices: PriceBook

    init(prices: PriceBook = PriceBook()) {
        self.prices = prices
    }

    func cost(_ id: UUID) -> SessionCost? { costs[id] }

    func updatePrices(_ prices: PriceBook) {
        guard prices != self.prices else { return }
        self.prices = prices
        costs = [:]
        outside = nil
        loading = [:]
        outsideRequest = nil
        outsideNeedsRefresh = false
    }

    func reset() {
        costs = [:]
        outside = nil
        loading = [:]
        outsideRequest = nil
        outsideNeedsRefresh = false
    }

    /// Starts computing any of these sessions not computed yet.
    func ensure(_ ids: [UUID], prices: PriceBook) {
        updatePrices(prices)
        if outside == nil && outsideRequest == nil { refreshOutside() }
        let missing = ids.filter { costs[$0] == nil && loading[$0] == nil }
        guard !missing.isEmpty else { return }
        let request = UUID()
        for id in missing { loading[id] = request }
        Task.detached(priority: .utility) { [prices] in
            var computed: [UUID: SessionCost] = [:]
            for id in missing { computed[id] = SessionCost(events: Tracer.read(id), prices: prices) }
            await MainActor.run { [computed] in
                for (id, cost) in computed where self.loading[id] == request {
                    self.costs[id] = cost
                    self.loading[id] = nil
                }
            }
        }
    }

    /// Recomputes one session (after its trace changed).
    func refresh(_ id: UUID) {
        loading[id] = nil
        costs[id] = nil
        ensure([id], prices: prices)
    }

    /// Re-reads the usage log (after a call outside a session was logged).
    func refreshOutside() {
        guard outsideRequest == nil else { outsideNeedsRefresh = true; return }
        guard let log = UsageLog.shared else { return }
        let request = UUID()
        outsideRequest = request
        let url = log.url
        Task.detached(priority: .utility) { [prices] in
            let cost = UsageLog.cost(url, prices: prices)
            await MainActor.run {
                guard self.outsideRequest == request else { return }
                self.outsideRequest = nil
                self.outside = cost
                if self.outsideNeedsRefresh {
                    self.outsideNeedsRefresh = false
                    self.refreshOutside()
                }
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
        var lines = ["\(exactCalls > 0 ? "Cost" : "Estimated cost"): \(Self.format(total))"]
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

    var costSourceNote: String {
        if isExactModels && speechMinutes == 0 {
            return "Exact cost reported by OpenRouter."
        } else if exactCalls > 0 {
            return "Combines exact provider-reported costs with list-price estimates."
        }
        return "An estimate from token counts and list prices."
    }

    /// The breakdown with a note on what it rests on, for tooltips.
    var tooltip: String { "\(breakdown)\n\(costSourceNote)" }

    func tooltip(openRouterKey: OpenRouterKeyInfo?) -> String {
        guard let openRouterKey else { return tooltip }
        return "\(tooltip)\n\(openRouterKey.note)"
    }
}

extension OpenRouterKeyInfo {
    var note: String { "OpenRouter key: \(summary)" }
}
