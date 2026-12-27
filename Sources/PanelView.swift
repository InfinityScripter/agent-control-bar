import SwiftUI


struct ProviderHeaderMark: View {
    let provider: String
    let size: CGFloat

    var body: some View {
        if let image = ProviderLogo.image(provider) {
            // Black masks (Claude, Grok, OpenCode) take the text colour; the rest are coloured.
            Image(nsImage: image)
                .renderingMode(Provider.named(provider).templateLogo ? .template : .original)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            // Only if a logo failed to decode: the strip tells providers apart by their marks, so
            // the provider's glyph stands in.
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
        HStack(spacing: PanelTheme.inlineGap) {
            ProviderHeaderMark(provider: provider, size: 14)
            Text(title)
                .font(PanelTheme.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(PanelTheme.secondaryText)
    }
}

// The panel itself: the limits strip, the two tabs, and the footer. Everything above the tabs is
// visible at a glance while it fits above the scrolling list.
struct PanelView: View {
    @ObservedObject var store: PanelStore
    @Environment(\.colorScheme) private var scheme
    /// How tall the list wants to be, measured from the content itself. The starting value only
    /// has to be non-zero: the first layout replaces it.
    private let _contentHeight = State<CGFloat>(initialValue: 120)
    @Namespace private var tabPill
    @Namespace private var providerPill
    private var contentHeight: CGFloat {
        get { _contentHeight.wrappedValue }
        nonmutating set { _contentHeight.wrappedValue = newValue }
    }

    private var attentionCount: Int {
        store.snapshot.sessions.filter { $0.activityGroup == .needsYou }.count
    }

    private var overview: some View {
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
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Several wrapped notices can exceed the strip's estimate on a short display.
            // Only the overflow case needs a second scroll view. Keep the tabs and footer pinned.
            ViewThatFits(in: .vertical) {
                overview.fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) { overview }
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
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        content
                            .environment(\.panelScroll, proxy)
                            .fixedSize(horizontal: false, vertical: true)
                            .overlay(GeometryReader { geo in
                                Color.clear
                                    .onAppear { contentHeight = geo.size.height }
                                    .onChange(of: geo.size.height) { contentHeight = $0 }
                            })
                    }
                }
                .id(store.liveRequest)
                .frame(height: min(max(contentHeight, 1), store.snapshot.contentCap))
                .clipped()
            }
            PanelFooter(note: store.snapshot.visibility.limits ? store.snapshot.limits.footerNote : "",
                        usage: store.openUsage, settings: store.openSettings, quit: store.quit)
                .padding(.top, PanelTheme.pad)
        }
        .padding(PanelTheme.pad)
        .frame(width: store.snapshot.width)
        .frame(maxHeight: store.snapshot.maximumHeight)
        .background(PanelMaterial())
        // The corner is clipped here rather than on the window's layer: the window's shadow is
        // computed from the alpha channel, so rounding the content is also what rounds the shadow.
        .clipShape(RoundedRectangle(cornerRadius: PanelTheme.corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PanelTheme.corner, style: .continuous)
                .strokeBorder(PanelTheme.cardBorder(scheme), lineWidth: 0.5))
        // Motion asks for the level at the moment the animation is committed rather than baking it
        // into a view; Reduce Motion is handled inside Motion itself.
        .animation(Motion.moves ? Motion.easeOut(0.18) : nil, value: store.tab)
        .animation(Motion.moves ? Motion.easeOut(0.18) : nil, value: store.expanded)
    }

    // MARK: limits

    @ViewBuilder
    private var limitsStrip: some View {
        // Over the strip, not in place of it: the figures under it are still the last true
        // reading, and the block is what says how far from the truth they have drifted. Only a
        // state that needs action or reports a failure is a block; a lasting one is a calm row.
        ForEach(store.snapshot.limitsNotices) { notice in warningNoticeBlock(notice) }
        let strip = store.snapshot.limits
        // Every piece here is a fixed height that LimitsStrip.height adds up, 6pt apart, before
        // the strip is laid out: the list below is capped by it.
        VStack(spacing: LimitsStripLayout.groupGap) {
            if strip.groups.isEmpty && !strip.emptyNote.isEmpty {
                well(Text(strip.emptyNote)
                    .font(PanelTheme.detail)
                    .foregroundStyle(PanelTheme.secondaryText))
            }
            if strip.tabs { providerSwitcher(strip) }
            ForEach(strip.wells) { well in
                switch well {
                case .group(let group): PanelLimitGroupView(group: group, header: strip.headers)
                case .calm(let row): PanelLimitCalmRowView(row: row)
                }
            }
        }
    }

    /// The grey well of the empty strip's one line, LimitsStripLayout.emptyNoteHeight tall.
    private func well(_ content: some View) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelTheme.itemGap)
            .padding(.vertical, PanelTheme.pad)
            .background(RoundedRectangle(cornerRadius: PanelTheme.wellCorner, style: .continuous)
                .fill(PanelTheme.wellFill(scheme)))
    }

    private func warningNoticeBlock(_ notice: PanelLimitsNotice) -> some View {
        VStack(alignment: .leading, spacing: PanelTheme.controlGap) {
            PanelNotice(glyph: "exclamationmark.triangle", text: notice.title)
            Text(notice.hint)
                .font(PanelTheme.detail)
                .foregroundStyle(PanelTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PanelTheme.inlineGap)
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

    /// The switcher, built like the tab bar below it because it is the same gesture in the same
    /// window. The hairline under each name is the part that matters: a switcher whose inactive
    /// side says nothing turns the other provider into a blind spot, and "am I about to run out
    /// of anything" is the question the strip exists to answer. So every tab carries its
    /// provider's fullest window, coloured by the same thresholds as the bars themselves.
    private func providerSwitcher(_ strip: LimitsStrip) -> some View {
        let current = strip.drawn.first?.provider
        return HStack(spacing: PanelTheme.tight) {
            ForEach(strip.groups) { group in
                let active = group.provider == current
                Button { store.selectLimitsProvider(group.provider) } label: {
                    VStack(spacing: PanelTheme.inlineGap) {
                        HStack(spacing: PanelTheme.inlineGap) {
                            ProviderHeaderMark(provider: group.provider, size: 15)
                            // Past three tabs a name no longer fits beside its logo; the tooltip
                            // and VoiceOver still say it.
                            if strip.tabNames {
                                Text(group.title)
                                    .font(PanelTheme.body.weight(active ? .medium : .regular))
                                    .lineLimit(1)
                            }
                            if group.worst?.remaining == 0 {
                                Text("0%").font(PanelTheme.caption.weight(.semibold)).fixedSize()
                            }
                        }
                        if let worst = group.worst {
                            // Zero has an empty track and an explicit figure beside the logo.
                            let tint = worst.level.map { PanelTheme.limitFill($0) }
                                ?? Color.primary.opacity(active ? 0.75 : 0.60)
                            PanelBar(value: worst.leftFraction, fill: tint, height: 2.5)
                                .padding(.horizontal, PanelTheme.controlGap)
                        }
                    }
                    .panelSegment(id: group.provider, selected: active, in: providerPill)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
                .accessibilityLabel(group.spokenTab)
                .help(group.spokenTab)
            }
        }
        .panelTrack(scheme, chosen: current ?? "", in: providerPill)
    }

    // MARK: tabs

    private var tabBar: some View {
        HStack(spacing: PanelTheme.tight) {
            ForEach(Array(store.snapshot.visibility.tabs.enumerated()), id: \.element) { i, tab in
                Button { store.tab = tab } label: {
                    HStack(spacing: PanelTheme.inlineGap) {
                        Image(systemName: tab.icon).font(PanelTheme.detail.weight(.medium))
                        Text(tab.title).font(PanelTheme.body.weight(store.tab == tab ? .medium : .regular))
                        if tab == .sessions, attentionCount > 0 {
                            Label("\(attentionCount)", systemImage: "exclamationmark.circle.fill")
                                .font(PanelTheme.caption.monospacedDigit())
                                .foregroundStyle(.primary)
                                .accessibilityLabel(attentionCount == 1 ? "1 session needs you" : "\(attentionCount) sessions need you")
                        } else if let count = badge(for: tab) {
                            Text(count)
                                .font(PanelTheme.caption.monospacedDigit())
                        }
                    }
                    .panelSegment(id: tab, selected: store.tab == tab, in: tabPill)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                .help("\(tab.title) (⌘\(i + 1))")
                .accessibilityAddTraits(store.tab == tab ? [.isSelected] : [])
            }
        }
        .panelTrack(scheme, chosen: store.tab, in: tabPill)
        .padding(.top, 7)
    }

    private func badge(for tab: PanelTab) -> String? {
        switch tab {
        case .sessions:
            let n = store.snapshot.sessions.count
            return n > 0 ? "\(n)" : nil
        case .mcp:
            let mcp = store.snapshot.mcp
            return mcp.visible == 0 ? nil : "\(mcp.live)/\(mcp.visible)"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.tab {
        case .sessions: PanelSessionsTab(store: store)
        case .mcp:      PanelMCPTab(store: store)
        }
    }
}

/// The live panel and the Usage preview share the note and its buttons. A group with a
/// header dates itself, so the footer carries at most one age (LimitsStrip.footerNote).
struct PanelFooter: View {
    let note: String
    let usage: () -> Void
    let settings: () -> Void
    let quit: () -> Void

    var body: some View {
        HStack(spacing: PanelTheme.itemGap) {
            Text(note)
                .font(.system(size: 10.5))
                .foregroundStyle(PanelTheme.secondaryText)
                .fixedSize()
            // Keep the full age. Drop the words from Usage, then Quit, then Settings.
            // Each button keeps its shortcut, tooltip and accessible name.
            ViewThatFits(in: .horizontal) {
                row(usageWord: true, quitWord: true, settingsWord: true)
                row(usageWord: false, quitWord: true, settingsWord: true)
                row(usageWord: false, quitWord: false, settingsWord: true)
                row(usageWord: false, quitWord: false, settingsWord: false)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 3)
    }

    private func row(usageWord: Bool, quitWord: Bool, settingsWord: Bool) -> some View {
        HStack(spacing: PanelTheme.itemGap) {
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
                    Image(systemName: symbol).font(PanelTheme.detail)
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
            configuration.icon.font(PanelTheme.detail)
            configuration.title
        }
    }
}

/// One provider's rows in a well: T3 Code's compact grid at the panel's width. Every height is
/// fixed and the same number LimitsStripLayout adds up, because the panel reserves the strip's
/// height before laying it out.
struct PanelLimitGroupView: View {
    @Environment(\.colorScheme) private var scheme
    let group: LimitGroup
    let header: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if header {
                PanelLimitGroupHeader(group: group)
                    .padding(.bottom, LimitsStripLayout.headerGap)
            }
            ForEach(group.rows) { PanelLimitRowView(row: $0) }
        }
        .padding(.horizontal, PanelTheme.itemGap)
        .padding(.vertical, LimitsStripLayout.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PanelTheme.wellCorner, style: .continuous)
            .fill(PanelTheme.wellFill(scheme)))
        // The group's own tooltip (plan, age, source, reset odds) where no row has one of its
        // own: a headerless group has nowhere else to say how old its figures are.
        .help(group.tip)
    }
}

/// The provider's logo, name and plan, and on the right how old the figures are. Its own view
/// rather than PanelLimitHeading, which the section titles share at their own size.
struct PanelLimitGroupHeader: View {
    let group: LimitGroup

    var body: some View {
        HStack(spacing: PanelTheme.controlGap) {
            ProviderHeaderMark(provider: group.provider, size: 14)
            HStack(spacing: 0) {
                Text(group.title)
                    .font(PanelTheme.detail.weight(.medium))
                    .foregroundStyle(.primary)
                    .layoutPriority(1)
                if let plan = group.plan {
                    // The plan gives way before the provider's name does.
                    Text(" · \(plan)")
                        .font(PanelTheme.detail)
                        .foregroundStyle(PanelTheme.secondaryText)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Text(group.age)
                .font(PanelTheme.caption.monospacedDigit())
                .foregroundStyle(PanelTheme.secondaryText)
                .fixedSize()
        }
        .frame(height: LimitsStripLayout.headerHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.tip)
    }
}

/// One window: name and what is left | bar | pace arrow and reset. The first and last columns
/// are fixed, so the figures and the resets of every row stand in columns.
struct PanelLimitRowView: View {
    let row: LimitRow

    var body: some View {
        HStack(spacing: LimitsStripLayout.columnGap) {
            HStack(spacing: LimitsStripLayout.nameGap) {
                // The name keeps its width ahead of the word "left": a fixed name is never cut
                // (the model check measures every one beside "100%"), a service's model name may be.
                Text(row.name)
                    .font(PanelTheme.detail)
                    .foregroundStyle(PanelTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                // Its full width or the next shape down: a figure cut to "10…" is a wrong number.
                ViewThatFits(in: .horizontal) {
                    figure(worded: true)
                    figure(worded: false)
                }
            }
            .frame(width: LimitsStripLayout.nameColumn)
            PanelLimitBar(left: row.leftFraction, fill: PanelTheme.limitFill(row.level), refills: row.refills,
                          mark: row.paceMark)
                .frame(minWidth: LimitsStripLayout.minBar, maxWidth: .infinity)
            // The column fits the widest countdown with its arrow (the model check measures it);
            // past that, a countdown no window has, the arrow gives way before the reset does.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: LimitsStripLayout.arrowGap) {
                    arrow
                    reset
                }
                reset
            }
            .frame(width: LimitsStripLayout.resetColumn, alignment: .trailing)
        }
        .frame(height: LimitsStripLayout.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
        .help(row.tip)
    }

    /// "58% left", right-aligned so the figures of a group form a column.
    private func figure(worded: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text("\(row.remaining)%")
                .font(PanelTheme.detail.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .fixedSize()
            if worded {
                Text("left")
                    .font(PanelTheme.detail)
                    .foregroundStyle(PanelTheme.secondaryText)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Which side of even spending the window is on, the same answer the tick gives. Grey whatever
    /// the pace: colour in a row means only "little left".
    @ViewBuilder
    private var arrow: some View {
        if let pace = row.pace {
            Image(systemName: pace.glyph)
                .font(PanelTheme.caption.weight(.semibold))
                .foregroundStyle(PanelTheme.secondaryText)
                .help(row.paceTip ?? "")
        }
    }

    private var reset: some View {
        Text(row.reset)
            .font(PanelTheme.caption.monospacedDigit())
            .foregroundStyle(PanelTheme.secondaryText)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A lasting state in place of the provider's group: one quiet row, the provider on the left and
/// a few words on the right. The full title and hint are its tooltip and what VoiceOver reads.
struct PanelLimitCalmRowView: View {
    @Environment(\.colorScheme) private var scheme
    let row: LimitCalmRow

    var body: some View {
        // Spaced by hand rather than by the stack: the model check measures every reason against
        // what is left of 266pt after the logo, 6, the name and 8, and a stack's spacing would add
        // two more gaps around the spacer.
        HStack(spacing: 0) {
            ProviderHeaderMark(provider: row.provider, size: 14)
            Text(row.title)
                .font(PanelTheme.detail)
                .foregroundStyle(PanelTheme.secondaryText)
                .fixedSize()
                .padding(.leading, 6)
            Spacer(minLength: PanelTheme.itemGap)
            Text(row.reason)
                .font(PanelTheme.caption)
                .foregroundStyle(PanelTheme.secondaryText)
                .lineLimit(1)
        }
        .frame(height: LimitsStripLayout.rowHeight)
        .padding(.horizontal, PanelTheme.itemGap)
        .padding(.vertical, LimitsStripLayout.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: PanelTheme.wellCorner, style: .continuous)
            .fill(PanelTheme.wellFill(scheme)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.tip)
        .help(row.tip)
    }
}

/// The out-of-date banner, in its two shapes. It is the panel's whole first row when it is
/// there — a card rather than a line, so it is seen without reading down.
struct PanelUpdateBanner: View {
    let update: PanelUpdate
    /// A plain reference, not @ObservedObject: this view calls methods on the store and reads
    /// nothing published from it, and the subscription would only make it redraw on every publish.
    let store: PanelStore

    var body: some View {
        Button(action: act) { card }
            .buttonStyle(.plain)
            .help(tip)
    }

    private var card: some View {
        HStack(spacing: PanelTheme.itemGap) {
            Image(systemName: icon).font(.system(size: 13))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(PanelTheme.body.weight(.medium))
                Text(update.stage ?? subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(PanelTheme.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if update.stage == nil {
                Image(systemName: "arrow.right")
                    .font(PanelTheme.caption.weight(.semibold))
                    .foregroundStyle(PanelTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PanelTheme.pad)
        .padding(.vertical, PanelTheme.itemGap)
        .background(RoundedRectangle(cornerRadius: PanelTheme.cardCorner, style: .continuous)
            .fill(Color(nsColor: .controlAccentColor).opacity(0.14)))
        .contentShape(Rectangle())
    }

    private var icon: String {
        switch update.kind {
        case .available: return "arrow.down.circle"
        case .restart:   return "arrow.clockwise.circle"
        }
    }

    private var title: String {
        switch update.kind {
        case .available: return "Update available: \(update.version)"
        case .restart:   return "Restart to finish updating"
        }
    }

    private var subtitle: String {
        switch update.kind {
        case .available: return "Read what changed, then install"
        case .restart:   return "\(update.version) is installed and waiting"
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
        }
    }

    private func act() {
        switch update.kind {
        case .available: store.showWhatsNew()
        case .restart:   store.restartIntoInstalled()
        }
    }
}
