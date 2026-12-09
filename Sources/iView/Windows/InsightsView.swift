import SwiftUI

/// Copilot quality over time, by build and prompt version (Session History → Insights).
struct InsightsView: View {
    @Environment(AppState.self) private var state
    @Local private var groups: [InsightsGroup]?
    @Local private var loadTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Copilot insights").font(.title2.weight(.semibold))
                Spacer()
                Button("Copy as Markdown") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Insights.markdown(groups ?? []), forType: .string)
                }
                .disabled(groups?.isEmpty ?? true)
                Button("Refresh") { load() }
            }
            Text("Each row is a build and prompt version, newest first. Problem counts are per 10 answers, so builds with different amounts of use compare fairly. A change helped if its row has fewer missed questions, slow answers and weak answers than the one below it.")
                .font(.caption).foregroundStyle(.secondary)
            if let groups {
                if groups.isEmpty {
                    ContentUnavailableView("No finished sessions yet", systemImage: "chart.bar")
                } else {
                    Table(groups) {
                        TableColumn("Build · prompts") { (g: InsightsGroup) in
                            VStack(alignment: .leading) {
                                Text(g.label).font(.system(size: 11, design: .monospaced))
                                Text("\(g.first.formatted(date: .abbreviated, time: .omitted))–\(g.last.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .width(min: 170, ideal: 200)
                        Group {
                        TableColumn("Sessions") { (g: InsightsGroup) in Text("\(g.sessions)\(g.mockSessions > 0 ? " (\(g.mockSessions) mock)" : "")") }
                        TableColumn("Answers") { (g: InsightsGroup) in Text("\(g.answers)") }
                        TableColumn("Missed Q") { (g: InsightsGroup) in rate(g, g.count(.missedQuestion)) }
                        TableColumn("Wrong Q") { (g: InsightsGroup) in rate(g, g.count(.wrongQuestion)) }
                        TableColumn("Too slow") { (g: InsightsGroup) in rate(g, g.count(.tooSlow)) }
                        TableColumn("Weak") { (g: InsightsGroup) in rate(g, g.count(.weakAnswer)) }
                        }
                        Group {
                        TableColumn("👍 / 👎") { (g: InsightsGroup) in Text("\(g.good) / \(g.bad)") }
                        TableColumn("Answer-now") { (g: InsightsGroup) in rate(g, g.answerNow) }
                        TableColumn("First line p50/p90") { (g: InsightsGroup) in
                            Text("\(ms(Insights.percentile(g.instantTTFT, 0.5))) / \(ms(Insights.percentile(g.instantTTFT, 0.9)))")
                        }
                        TableColumn("Answer p50/p90") { (g: InsightsGroup) in
                            Text("\(ms(Insights.percentile(g.fullTTFT, 0.5))) / \(ms(Insights.percentile(g.fullTTFT, 0.9)))")
                        }
                        }
                    }
                    .frame(minHeight: 200)
                    if let latest = groups.first, !latest.bySignal.isEmpty {
                        Text("Automatic signals in the latest build").font(.headline)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(latest.bySignal.sorted { $0.value > $1.value }, id: \.key) { k, v in
                                    HStack(alignment: .top) {
                                        Text("\(v)").monospacedDigit().frame(width: 30, alignment: .trailing)
                                        Text(k).font(.system(size: 11, design: .monospaced)).frame(width: 170, alignment: .leading)
                                        Text(SignalDetector.descriptions[k] ?? "").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 180)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding()
        .task { load() }
        .onDisappear { loadTask?.cancel() }
    }

    private func rate(_ g: InsightsGroup, _ n: Int) -> some View {
        Text(String(format: "%.1f", g.per10(n))).foregroundStyle(n == 0 ? Color.secondary : Color.primary)
    }

    private func load() {
        loadTask?.cancel()
        let sessions = state.sessions.sessions
        loadTask = Task {
            let computed = await Task.detached(priority: .userInitiated) {
                Insights.compute(sessions: sessions)
            }.value
            guard !Task.isCancelled else { return }
            groups = computed
        }
    }
}
