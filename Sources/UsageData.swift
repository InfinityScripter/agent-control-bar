import Cocoa

// The Usage window's picture from the live state. The parts are plain values and the builder is
// pure (UsageInputs and UsageSnapshot(_:) in Model/UsageWindowModel.swift), because two callers
// need the same picture from different places: the controller here, and the render mode from a
// directory of fixture files with no controller, no status item and no backend at all.

extension StatusController {
    /// Usage has native account figures for the selected Claude and Codex subscriptions.
    var usageProviders: [String] {
        let agents = agentDisplay
        return Provider.all.map(\.id).filter(agents.inPanel)
    }

    /// The window's picture from the live state. The limits are the very values the panel draws
    /// (`limits`, `codexWindows`, `antigravityWindows`, …), which is what keeps the two from
    /// disagreeing about a figure. Nothing is read or asked for here.
    func usageSnapshot() -> UsageSnapshot {
        var inputs = UsageInputs(now: usage.now, providers: usageProviders)
        let grok = slowLimits[Provider.grok.id], opencode = slowLimits[Provider.opencode.id]
        inputs.limits = [
            Provider.claude.id: UsageLimitsInput(set: limits?.set, status: limitsStatus, enabled: oauthLimits),
            Provider.codex.id: UsageLimitsInput(set: codexWindows, status: codexLimitsStatus, enabled: codexLimits),
            Provider.antigravity.id: UsageLimitsInput(set: antigravityWindows, status: antigravityLimitsStatus,
                                                      enabled: antigravityLimits && antigravityInstalled),
            // Cursor's figures come with its saved API key; its service block explains a failure.
            Provider.cursor.id: UsageLimitsInput(set: cursorLimits, status: nil,
                                                 enabled: serviceUsage[.cursor].status.hasKey),
            Provider.grok.id: UsageLimitsInput(set: grok?.windows, status: grok?.status,
                                               enabled: slowLimitsOn(Provider.grok.id)),
            Provider.opencode.id: UsageLimitsInput(set: opencode?.windows, status: opencode?.status,
                                                   enabled: slowLimitsOn(Provider.opencode.id)),
        ]
        let agents = agentDisplay
        inputs.limitProviders = UsageSnapshot.limitProviders(inPanel: agents.inPanel, limits: inputs.limits)
        inputs.files = usage.files
        inputs.usageRunning = usage.scanRunning
        inputs.usageFailed = usage.scanFailed
        inputs.limitsRefreshing = usageLimitsRefreshing
        inputs.resetBusy = usage.resetBusy
        inputs.resetUnanswered = usage.resetUnanswered
        inputs.resetNewsSince = usage.openedAt
        inputs.resetDismissed = usage.resetDismissed
        inputs.hour12 = UsageFormat.uses12HourClock(.current)
        return UsageSnapshot(inputs)
    }
}
