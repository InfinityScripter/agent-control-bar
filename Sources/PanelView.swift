import SwiftUI


private struct ProviderHeaderMark: View {
    let provider: String
    let size: CGFloat

    private static let claudeImage = Data(base64Encoded: claudeLogoPNG).flatMap(NSImage.init(data:))
    private static let codexImage = Data(base64Encoded: codexLogoPNG).flatMap(NSImage.init(data:))
    private static let cursorImage = Data(base64Encoded: cursorLogoPNG).flatMap(NSImage.init(data:))

    private var image: NSImage? {
        switch provider {
        case Provider.claude.id: return Self.claudeImage
        case Provider.codex.id: return Self.codexImage
        case Provider.cursor.id: return Self.cursorImage
        default: return nil
        }
    }

    var body: some View {
        if let image {
            Image(nsImage: image)
                .renderingMode(provider == Provider.claude.id ? .template : .original)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            // A provider without a logo of its own (Antigravity) still needs a mark beside its
            // name: the strip tells providers apart by it. Its glyph is the one its session rows use.
            Image(systemName: Provider.named(provider).glyph)
                .font(.system(size: size * 0.8, weight: .medium))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct PanelLimitHeading: View {
    let provider: String
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            ProviderHeaderMark(provider: provider, size: 14)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
    }
}

// The panel itself: the limits strip, the two tabs, and the footer. Everything above the tabs is
// deliberately fixed — the strip and the banner are what a glance is for, and a glance should not
// have to scroll or switch tabs to land on them.
struct PanelView: View {
    @ObservedObject var store: PanelStore
    @Environment(\.colorScheme) private var scheme
    /// How tall the list wants to be, measured from the content itself. The starting value only
    /// has to be non-zero: the first layout replaces it.
    private let _contentHeight = State<CGFloat>(initialValue: 120)
    private var contentHeight: CGFloat {
        get { _contentHeight.wrappedValue }
        nonmutating set { _contentHeight.wrappedValue = newValue }
    }

    private var attentionCount: Int {
        store.snapshot.sessions.filter { $0.activityGroup == .needsYou }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            if let update = store.snapshot.update {
                PanelUpdateBanner(update: update, store: store)
                    .padding(.bottom, 7)
            }
            if store.snapshot.visibility.limits {
                limitsStrip
                ForEach(ServiceUsageBoard.services) { service in
                    if let status = store.snapshot.accountUsage[service] {
                        PanelServiceUsage(service: service, status: status)
                    }
                }
            }
            if store.snapshot.visibility.chance, let odds = store.snapshot.resetOdds {
                PanelResetOddsCard(store: store, odds: odds)
            }
            if !store.snapshot.visibility.tabs.isEmpty {
                tabBar
                // The panel grows with its content up to a cap and scrolls past it, so a machine with
                // two servers does not get the window a machine with twenty needs. Both halves of that
                // are load-bearing, and each one was a bug on its own:
                //
                //   .fixedSize on the CONTENT makes it report its ideal height whatever the scroll
                //   view proposes. Without it the frame below and the measurement feed each other and
                //   the list collapses to nothing while the panel around it looks perfectly healthy.
                //
                //   .fixedSize on the SCROLL VIEW instead — which looks like the tidier spelling —
                //   is wrong: a list longer than the cap then draws at full height straight through
                //   its own frame, over the tabs above it and the footer below.
                //
                // The height is read back through onAppear/onChange rather than a PreferenceKey: a
                // preference published from inside a ScrollView's content arrived here as its default
                // 0 and never moved, which is the same collapse by another route.
                ScrollView(.vertical) {
                    content
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay(GeometryReader { geo in
                            Color.clear
                                .onAppear { contentHeight = geo.size.height }
                                .onChange(of: geo.size.height) { contentHeight = $0 }
                        })
                }
                .scrollIndicators(.never)
                .frame(height: min(max(contentHeight, 1), store.snapshot.contentCap))
                .clipped()
            }
            footer
        }
        .padding(PanelTheme.pad)
        .frame(width: store.snapshot.width)
        .background(PanelMaterial())
        // The corner is clipped here rather than on the window's layer: the window's shadow is
        // computed from the alpha channel, so rounding the content is also what rounds the shadow.
        .clipShape(RoundedRectangle(cornerRadius: PanelTheme.corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.corner, style: .continuous)
                .strokeBorder(PanelTheme.cardBorder(scheme), lineWidth: 0.5))
        // Motion asks for the level at the moment the animation is committed rather than baking it
        // into a view; Reduce Motion is handled inside Motion itself.
        .animation(Motion.moves ? .easeOut(duration: Motion.time(0.18)) : nil, value: store.tab)
        .animation(Motion.moves ? .easeOut(duration: Motion.time(0.18)) : nil, value: store.expanded)
    }

    // MARK: limits

    @ViewBuilder
    private var limitsStrip: some View {
        // Over the strip, not in place of it: the figures under it are still the last true
        // reading, and the block is what says how far from the truth they have drifted.
        if let notice = store.snapshot.limitsNotice { limitsNoticeBlock(notice) }
        if let notice = store.snapshot.codexLimitsNotice { limitsNoticeBlock(notice) }
        if let notice = store.snapshot.antigravityLimitsNotice { limitsNoticeBlock(notice) }
        let groups = store.snapshot.limitGroups
        if groups.isEmpty && !store.snapshot.limitsNote.isEmpty {
            well(Text(store.snapshot.limitsNote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary))
        } else if groups.count == 1, let only = groups.first {
            // One provider needs no switcher and no second name to be told apart from — with one
            // exception. A Claude-only strip is what most installs have always seen and keeps its
            // bare row of cells; a lone Codex one would otherwise show "5 HOURS" and "7 DAYS"
            // that read exactly like Claude's, so it keeps its name.
            limitRow(only, named: only.provider != "claude")
        } else if groups.count > 1 {
            switch store.snapshot.limitsLayout {
            case .rows:
                VStack(spacing: 6) {
                    ForEach(groups) { limitRow($0, named: true) }
                }
            case .switcher:
                VStack(spacing: 6) {
                    providerSwitcher(groups)
                    limitRow(shownGroup(groups), named: false)
                }
            }
        }
    }

    @ViewBuilder
    private func limitsNoticeBlock(_ notice: PanelLimitsNotice) -> some View {
        if notice.calm {
            // A lasting state, not a failure: drawn like the empty strip, because an orange
            // warning that never goes away teaches the reader to ignore the real ones.
            well(VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(notice.hint)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            })
            .padding(.bottom, 7)
        } else {
            warningNoticeBlock(notice)
        }
    }

    /// The grey well of the empty strip, shared with the calm notice so the two stay one kind of
    /// line. AntigravityLimits.noticeHeight is measured against these paddings.
    private func well(_ content: some View) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PanelTheme.wellFill(scheme)))
    }

    private func warningNoticeBlock(_ notice: PanelLimitsNotice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelNotice(glyph: "exclamationmark.triangle", text: notice.title)
            Text(notice.hint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            if notice.offerSignIn {
                Button("Sign in to Claude Code") { store.signInClaude() }
                    .buttonStyle(PanelButtonStyle())
                    .help(Self.signInHelp)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 7)
    }

    private static let signInHelp: String = "Opens Terminal on `claude auth login`; finish "
        + "signing in there and the figures come back on the next poll"

    /// Which provider the switcher is showing; the snapshot has already resolved the remembered
    /// pick against the groups there are.
    private func shownGroup(_ groups: [PanelLimitGroup]) -> PanelLimitGroup {
        groups.first { $0.provider == store.snapshot.limitsProvider } ?? groups[0]
    }

    private func limitRow(_ group: PanelLimitGroup, named: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if named { limitHeader(group) }
            HStack(spacing: 5) {
                ForEach(group.limits) { limit in
                    PanelLimitTile(limit: limit)
                }
            }
        }
        .help(group.tip)
    }

    /// The nearest window is a useful summary; each tile below keeps its own countdown.
    private func limitHeader(_ group: PanelLimitGroup) -> some View {
        PanelLimitHeading(provider: group.provider,
                          title: group.plan.map { "\(group.title) · \($0)" } ?? group.title)
            .padding(.horizontal, 4)
    }

    /// The switcher, built like the tab bar below it because it is the same gesture in the same
    /// window. The hairline under each name is the part that matters: a switcher whose inactive
    /// side says nothing turns the other provider into a blind spot, and "am I about to run out
    /// of anything" is the question the strip exists to answer. So every tab carries its
    /// provider's fullest window, coloured by the same thresholds as the bars themselves.
    private func providerSwitcher(_ groups: [PanelLimitGroup]) -> some View {
        let current = shownGroup(groups).provider
        return HStack(spacing: 2) {
            ForEach(groups) { group in
                let active = group.provider == current
                Button { store.selectLimitsProvider(group.provider) } label: {
                    VStack(spacing: 4) {
                        HStack(spacing: 5) {
                            ProviderHeaderMark(provider: group.provider, size: 15)
                            Text(group.title)
                                .font(.system(size: 11.5, weight: active ? .medium : .regular))
                                .lineLimit(1)
                        }
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        if let worst = group.worst {
                            // What is left, like the tiles. A spent window would leave nothing
                            // to colour, and that is the one moment the colour matters: it gets
                            // the whole hairline, faint, in its warning colour.
                            let tint = PanelTheme.level(worst.fraction)
                                ?? Color.primary.opacity(active ? 0.45 : 0.25)
                            PanelBar(value: worst.remaining > 0 ? worst.leftFraction : 1,
                                     fill: worst.remaining > 0 ? tint : tint.opacity(0.4),
                                     height: 2.5)
                                .padding(.horizontal, 6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(active ? PanelTheme.raisedFill(scheme) : .clear)
                            .shadow(color: active ? .black.opacity(0.10) : .clear,
                                    radius: 1, y: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
                .accessibilityLabel(group.tip + (group.worst.map { ", lowest window \($0.remaining)% left" } ?? ""))
                .help(group.tip)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(PanelTheme.wellFill(scheme)))
    }

    // MARK: tabs

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(store.snapshot.visibility.tabs) { tab in
                Button { store.tab = tab } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon).font(.system(size: 11, weight: .medium))
                        Text(tab.title).font(.system(size: 12,
                                                     weight: store.tab == tab ? .medium : .regular))
                        if tab == .sessions, attentionCount > 0 {
                            Label("\(attentionCount)", systemImage: "exclamationmark.circle.fill")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(Color(nsColor: StatusController.amber))
                                .accessibilityLabel("\(attentionCount) sessions need you")
                        } else if let count = badge(for: tab) {
                            Text(count)
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .foregroundStyle(store.tab == tab ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(store.tab == tab ? PanelTheme.raisedFill(scheme) : .clear)
                            .shadow(color: store.tab == tab ? .black.opacity(0.10) : .clear,
                                    radius: 1, y: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.tab == tab ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(PanelTheme.wellFill(scheme)))
        .padding(.top, 7)
    }

    private func badge(for tab: PanelTab) -> String? {
        switch tab {
        case .sessions:
            let n = store.snapshot.sessions.count
            return n > 0 ? "\(n)" : nil
        case .mcp:
            let mcp = store.snapshot.mcp
            return mcp.isEmpty ? nil : "\(mcp.live)/\(mcp.visible)"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.tab {
        case .sessions: PanelSessionsTab(store: store)
        case .mcp:      PanelMCPTab(store: store)
        }
    }

    // MARK: footer

    @ViewBuilder
    private var footer: some View {
        // Two providers' ages ("Claude 1d ago · Codex just now") are wider than the room the
        // buttons leave in 300pt and would be cut to "Claude 1d ago · Co…", so that line gets a row
        // of its own. One provider keeps its short line beside the buttons. A third provider's age
        // goes on a second line (LimitsNote.footer), which panelStripExtra reserves.
        let stacked = store.snapshot.visibility.limits && store.snapshot.limitGroups.count > 1
        let note = Text(!store.snapshot.visibility.limits || store.snapshot.limitGroups.isEmpty ? "" : store.snapshot.limitsNote)
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .lineLimit(2)
        VStack(alignment: .leading, spacing: 5) {
            if stacked { note }
            HStack(spacing: 8) {
                // Never cut: with three buttons in the row it is the buttons that give way, one
                // word at a time, and they can only do that around a note of a known width.
                if !stacked { note.fixedSize() }
                PanelFooterButtons(usage: store.openUsage, settings: store.openSettings, quit: store.quit)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.top, 9)
        .padding(.horizontal, 3)
    }
}

/// The footer's buttons: Usage (⌘U), Settings (⌘,) and Quit (⌘Q).
///
/// All three with their words fit only when the limits note is on a row of its own or absent.
/// Beside a one-provider note ("Limits · 59 min ago") the row has about 170pt, so the words go
/// one by one until the row fits: Usage first — the newest button, the one nobody has learned by
/// its word yet — then Quit, whose power glyph reads alone, and Settings last. A button without
/// its word keeps its shortcut and says its name as a tooltip.
struct PanelFooterButtons: View {
    let usage: () -> Void
    let settings: () -> Void
    let quit: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(usageWord: true, quitWord: true, settingsWord: true)
            row(usageWord: false, quitWord: true, settingsWord: true)
            row(usageWord: false, quitWord: false, settingsWord: true)
            row(usageWord: false, quitWord: false, settingsWord: false)
        }
    }

    private func row(usageWord: Bool, quitWord: Bool, settingsWord: Bool) -> some View {
        HStack(spacing: 8) {
            button("Usage", symbol: "chart.bar.xaxis", key: "u", worded: usageWord, action: usage)
            button("Settings", symbol: "gearshape", key: ",", worded: settingsWord, action: settings)
            button("Quit", symbol: "power", key: "q", worded: quitWord, action: quit)
        }
    }

    private func button(_ title: String, symbol: String, key: KeyEquivalent, worded: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if worded {
                Label(title, systemImage: symbol).labelStyle(PanelIconLabelStyle())
            } else {
                // The hidden letter keeps the button as tall as its worded neighbours.
                ZStack {
                    Text("X").hidden()
                    Image(systemName: symbol).font(.system(size: 11))
                }
            }
        }
        .buttonStyle(PanelButtonStyle())
        .keyboardShortcut(key, modifiers: .command)
        .help(worded ? "" : title)
        .accessibilityLabel(title)
    }
}

/// A glyph and its word, sized for the footer and the section headers.
struct PanelIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 11))
            configuration.title
        }
    }
}

/// One limit window in the strip: its name, the figure, and a hairline bar under both.
struct PanelLimitTile: View {
    @Environment(\.colorScheme) private var scheme
    let limit: PanelLimit

    var body: some View {
        // A warning level outranks Fable's own tint, at 75% and again at 90%: the colour of
        // "nearly out" has to mean one thing across the whole strip. The badge is what says this
        // is the model's window rather than the account's, so it is also what earns the tint.
        let level = PanelTheme.level(limit.fraction)
        let tint = level ?? (limit.badge != nil ? PanelTheme.fable : Color.primary.opacity(0.5))
        return VStack(alignment: .leading, spacing: 2) {
            Text(limit.badge.map { "\(limit.title) \($0)" } ?? limit.title)
                .font(.system(size: 9, weight: .semibold))
                .kerning(0.35)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .textCase(.uppercase)
            // With three windows in a row a cell is too narrow for the word, and the figure
            // and the arrow are what it must not lose.
            ViewThatFits(in: .horizontal) {
                figure(level: level, worded: true, arrow: true)
                figure(level: level, worded: false, arrow: true)
                figure(level: level, worded: false, arrow: false)
            }
            PanelLimitBar(left: limit.leftFraction, fill: tint, refills: limit.resets != nil,
                          mark: limit.paceMark)
                .padding(.top, 2)
            Text(limit.resets.map { "in \($0)" } ?? "—")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: 11, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(PanelTheme.wellFill(scheme)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([limit.title, limit.badge, "\(limit.remaining)% left", limit.paceNote,
                             limit.resets.map { "resets in \($0)" }]
            .compactMap { $0 }.joined(separator: ", "))
        .help(limit.tip)
    }

    /// What is left, and which side of even spending the window is on: the same three-way answer
    /// the line on the bar gives, for a reader who has not learned the line yet.
    private func figure(level: Color?, worded: Bool, arrow: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // Its full width or the next shape down: a figure cut to "10…" is a wrong number.
            Text("\(limit.remaining)%")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(level ?? Color.primary)
                .fixedSize()
            if worded {
                Text("left").font(.system(size: 9)).foregroundStyle(.secondary).fixedSize()
            }
            if arrow, let pace = limit.pace {
                Image(systemName: Self.paceGlyph(pace))
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }

    private static func paceGlyph(_ pace: LimitPace) -> String {
        switch pace {
        case .ahead: return "arrow.up.right"
        case .on:    return "arrow.right"
        case .under: return "arrow.down.right"
        }
    }
}

/// The out-of-date banner, in its three shapes. It is the panel's whole first row when it is
/// there — a card rather than a line, so it is seen without reading down.
struct PanelUpdateBanner: View {
    let update: PanelUpdate
    /// A plain reference, not @ObservedObject: this view calls methods on the store and reads
    /// nothing published from it, and the subscription would only make it redraw on every publish.
    let store: PanelStore

    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 13))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .medium))
                    Text(update.stage ?? subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if update.stage == nil {
                    Image(systemName: update.kind == .brew ? "doc.on.doc" : "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: PanelTheme.cardCorner, style: .continuous)
                .fill(Color(nsColor: .controlAccentColor).opacity(0.14)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    private var icon: String {
        switch update.kind {
        case .available: return "arrow.down.circle"
        case .restart:   return "arrow.clockwise.circle"
        case .brew:      return "terminal"
        }
    }

    private var title: String {
        switch update.kind {
        case .available, .brew: return "Update available: \(update.version)"
        case .restart:          return "Restart to finish updating"
        }
    }

    private var subtitle: String {
        switch update.kind {
        case .available: return "Read what changed, then install"
        case .restart:   return "\(update.version) is installed and waiting"
        case .brew:      return update.command ?? ""
        }
    }

    private var tip: String {
        switch update.kind {
        case .available:
            return "The release notes open first; from there one click replaces this app."
        case .restart:
            // macOS keeps the copy that was running when it was replaced, so this one is still on
            // the old version until it restarts.
            return "\(update.version) is already installed. macOS keeps the copy that was running"
                + " when it was replaced, so this one stays on the old version until it restarts."
        case .brew:
            // brew owns the bundle, and a DMG swapped under it would be undone by the next upgrade.
            return "Homebrew owns this copy. Click to copy the upgrade command."
        }
    }

    private func act() {
        switch update.kind {
        case .available: store.showWhatsNew()
        case .restart:   store.restartIntoInstalled()
        case .brew:      if let command = update.command { store.copyToPasteboard(command) }
        }
    }
}
