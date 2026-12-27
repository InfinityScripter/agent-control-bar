import SwiftUI

// Live, both history lists and Settings use the same search field.

private enum PanelScrollKey: EnvironmentKey {
    static let defaultValue: ScrollViewProxy? = nil
}

extension EnvironmentValues {
    var panelScroll: ScrollViewProxy? {
        get { self[PanelScrollKey.self] }
        set { self[PanelScrollKey.self] = newValue }
    }
}

struct PanelSearchField<Trailing: View>: View {
    let prompt: String
    let query: Binding<String>
    @ViewBuilder var trailing: Trailing
    @Environment(\.panelScroll) private var scroll
    @Namespace private var field
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: PanelTheme.controlGap) {
            Button {
                // AppKit can focus a text field while it is a whole screen above the viewport.
                scroll?.scrollTo(field)
                focused = true
            } label: { Image(systemName: "magnifyingglass").panelIconTarget() }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel(prompt)
                .help(prompt + " (⌘F)")
            TextField(prompt, text: query)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityLabel(prompt)
            if !query.wrappedValue.isEmpty {
                Button {
                    query.wrappedValue = ""
                    focused = true
                } label: { Image(systemName: "xmark.circle.fill").panelIconTarget() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear filter")
            }
            trailing
        }
        .font(PanelTheme.detail)
        .padding(.horizontal, PanelTheme.itemGap)
        .padding(.vertical, PanelTheme.inlineGap)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: PanelTheme.controlCorner))
        .overlay(RoundedRectangle(cornerRadius: PanelTheme.controlCorner).strokeBorder(focused ? Color.accentColor : .clear))
        .id(field)
    }
}

struct PanelHistorySearchField: View {
    let prompt: String
    let refreshLabel: String
    let query: Binding<String>
    let refreshing: Bool
    let refresh: () -> Void

    var body: some View {
        PanelSearchField(prompt: prompt, query: query) {
            Button(action: refresh) { Image(systemName: "arrow.clockwise").panelIconTarget() }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .help(refreshLabel)
                .accessibilityLabel(refreshLabel)
        }
    }
}

// Keep the full date and source together, even when a branch needs truncation.
struct PanelHistorySubtitle: View {
    let detail: String
    let date: String
    let tag: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(detail.isEmpty ? date : "\(detail) · \(date)").fixedSize()
            VStack(alignment: .leading, spacing: PanelTheme.tight) {
                if !detail.isEmpty {
                    Text(detail).lineLimit(1).truncationMode(.middle)
                }
                line(date)
            }
        }
        .font(PanelTheme.caption)
        .foregroundStyle(PanelTheme.secondaryText)
    }

    private func line(_ text: String) -> some View {
        HStack(spacing: PanelTheme.inlineGap) {
            Text(text)
            if !tag.isEmpty { PanelTag(text: tag).fixedSize() }
        }
    }
}

struct PanelHistoryLoading: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small)
            Text(text).font(PanelTheme.detail)
        }
        .padding(.vertical, PanelTheme.sectionGap)
    }
}

struct PanelHistoryMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(PanelTheme.detail)
            .foregroundStyle(PanelTheme.secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, PanelTheme.sectionGap)
    }
}

/// Said under a list that is one page of a longer history, so an empty search is not read as
/// "this chat does not exist".
struct PanelHistoryPageNote: View {
    let count: Int

    var body: some View {
        Text("Search covers the \(count) most recent entries.")
            .font(PanelTheme.caption)
            .foregroundStyle(PanelTheme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PanelTheme.inlineGap)
    }
}
