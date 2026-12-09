import SwiftUI

struct PanelServiceUsage: View {
    let service: ModelService
    let status: ServiceUsageBoard.Status

    var body: some View {
        PanelSectionTitle(text: service == .zai ? "Z.ai Coding Plan" : service.title,
                          provider: service == .cursor ? Provider.cursor.id : nil) {
            if case .ready(_, let measuredAt) = status {
                Text(measuredAt.formatted(.relative(presentation: .named)))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        switch status {
        case .ready(let usage, _):
            // Cursor's figures never get here: once they arrive they are a group of the limits
            // strip (StatusController.cursorLimits), like every agent's windows.
            PanelCard {
                VStack(spacing: 0) {
                    ForEach(Array(usage.metrics.enumerated()), id: \.offset) { i, metric in
                        if i > 0 { PanelHairline() }
                        metricRow(metric)
                    }
                }
            }
        case .failed(let error):
            PanelNotice(glyph: "exclamationmark.circle", text: error.message)
                .help(error.message)
        case .keySaved:
            PanelNotice(glyph: "hourglass", text: "Waiting for the first account check")
        case .unknown, .notConfigured:
            EmptyView()
        }
    }

    private func metricRow(_ metric: ModelServiceUsage.Metric) -> some View {
        HStack(spacing: 6) {
            Text(metric.title)
                .lineLimit(1)
            Spacer(minLength: 0)
            // The Usage window's countdown, so a reset reads the same everywhere in the app.
            if let reset = metric.resetAt, reset > Date(),
               let countdown = UsageLimitText.resetsIn(reset.timeIntervalSince1970,
                                                       now: Date().timeIntervalSince1970, style: .short) {
                Text(countdown)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Resets " + reset.formatted(date: .abbreviated, time: .shortened))
            }
            Text(metric.value)
                .fontWeight(.medium)
                .monospacedDigit()
                .fixedSize()
        }
        .font(.system(size: 11))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
