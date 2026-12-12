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
        HStack(spacing: 6) {
            Button {
                // AppKit can focus a text field while it is a whole screen above the viewport.
                scroll?.scrollTo(field)
                focused = true
            } label: { Image(systemName: "magnifyingglass") }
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
                } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear filter")
            }
            trailing
        }
        .font(.system(size: 11))
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? Color.accentColor : .clear))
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
            Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain)
                .disabled(refreshing)
                .help(refreshLabel)
                .accessibilityLabel(refreshLabel)
        }
    }
}

struct PanelHistoryLoading: View {
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 11))
        }
        .padding(.vertical, 12)
    }
}

struct PanelHistoryMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }
}

/// Said under a list that is one page of a longer history, so an empty search is not read as
/// "this chat does not exist".
struct PanelHistoryPageNote: View {
    let count: Int

    var body: some View {
        Text("Search covers the \(count) most recent entries.")
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}
