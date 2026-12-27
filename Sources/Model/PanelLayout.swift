import Foundation

/// Only the file is cached. A status item can move to a smaller display between two opens.
struct PanelLayout: Decodable {
    static let standardWidth: CGFloat = 300
    static let minimumWidth: CGFloat = 280
    static let screenInset: CGFloat = 8
    static let anchorGap: CGFloat = 4

    static func maximumHeight(visibleHeight: CGFloat) -> CGFloat {
        max(1, visibleHeight - screenInset - anchorGap)
    }

    private var boxWidth: Double?

    static func read(_ data: Data?) -> Self {
        guard let data, let layout = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self()
        }
        return layout
    }

    func width(visibleWidth: CGFloat?) -> CGFloat {
        guard let visibleWidth, visibleWidth.isFinite, visibleWidth > 0 else { return Self.standardWidth }
        let requested = boxWidth.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } ?? Self.standardWidth
        let available = max(1, visibleWidth - 2 * Self.screenInset)
        return min(max(requested, Self.minimumWidth), available)
    }
}
