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
            let now = Date()
            PanelCard {
                VStack(spacing: 0) {
                    ForEach(Array(usage.metrics.enumerated()), id: \.offset) { i, metric in
                        if i > 0 { PanelHairline() }
                        if service == .cursor, let used = metric.usedPercent {
                            cursorWindow(metric, used: used, now: now)
                        } else {
                            metricRow(metric)
                        }
                    }
                    // Every Cursor window belongs to the same billing cycle.
                    if service == .cursor, let reset = usage.metrics.first?.resetAt {
                        PanelHairline()
                        Text(reset > now ? "Resets \(reset.formatted(date: .abbreviated, time: .shortened))"
                                           : "Cycle ended \(reset.formatted(date: .abbreviated, time: .shortened))")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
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

    private func cursorWindow(_ metric: ModelServiceUsage.Metric, used: Int, now: Date) -> some View {
        let remaining = 100 - used
        let fill = PanelTheme.level(Double(used) / 100) ?? Color.primary.opacity(0.5)
        return VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric.title)
                Spacer(minLength: 4)
                Text("\(remaining)% left").fontWeight(.semibold).monospacedDigit()
            }
            .font(.system(size: 11))
            PanelLimitBar(left: Double(remaining) / 100, fill: fill,
                          refills: metric.resetAt.map { $0 > now } ?? false, mark: metric.paceMark(at: now))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .help(metric.value)
    }

    private func metricRow(_ metric: ModelServiceUsage.Metric) -> some View {
        HStack(spacing: 6) {
            Text(metric.title)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let reset = metric.resetAt, reset > Date() {
                Text("in " + StatusController.until(reset.timeIntervalSince1970))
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
