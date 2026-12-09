import Cocoa

/// Every provider's logo, decoded once: the panel's group headers and switcher tabs and the Usage
/// window's sections draw the same images. Never decoded in a view's body, which runs on every
/// redraw.
enum ProviderLogo {
    private static let images: [String: NSImage] = {
        let sources = [Provider.claude.id: claudeLogoPNG, Provider.codex.id: codexLogoPNG,
                       Provider.cursor.id: cursorLogoPNG, Provider.antigravity.id: antigravityLogoPNG,
                       Provider.grok.id: grokLogoPNG, Provider.opencode.id: opencodeLogoPNG]
        return sources.compactMapValues { Data(base64Encoded: $0).flatMap(NSImage.init(data:)) }
    }()

    /// Nil only when the embedded data fails to decode; the caller then draws the provider's SF
    /// Symbol, so a group never loses its mark.
    static func image(_ provider: String) -> NSImage? { images[provider] }
}
