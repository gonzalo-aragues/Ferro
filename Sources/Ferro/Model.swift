import SwiftUI

enum IslandTab: String, CaseIterable, Identifiable {
    case music, shelf, clipboard, tools, claude
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .music: "music.note"
        case .shelf: "tray.full.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .tools: "square.grid.2x2.fill"
        case .claude: "asterisk"
        }
    }
}

enum LiveActivity: Equatable {
    case none, music, timer, timerDone, copied, claude, claudeDone
    case charging(Int)
    case shelved(Int)
}

final class NotchModel: ObservableObject {
    @Published var expanded = false
    @Published var tab: IslandTab = .music
    @Published var dropTargeted = false
    @Published var activity: LiveActivity = .none
    @Published var toast: LiveActivity?
    @Published var notchSize = CGSize(width: 190, height: 32)

    static let expandedBody = CGSize(width: 640, height: 300)
    /// The Claude tab is a terminal; it gets a little more height.
    static let claudeBody = CGSize(width: 660, height: 400)
    /// Size of the transparent window the island lives in (room for shadows).
    static let canvas = CGSize(width: 780, height: 460)
    let wing: CGFloat = 60

    private var toastWork: DispatchWorkItem?

    var topRadius: CGFloat { expanded ? 14 : 6 }
    var bottomRadius: CGFloat { expanded ? 36 : 12 }

    var bodySize: CGSize {
        if expanded { return tab == .claude ? Self.claudeBody : Self.expandedBody }
        if activity == .none { return notchSize }
        return CGSize(width: notchSize.width + wing * 2, height: notchSize.height)
    }

    var outerSize: CGSize { CGSize(width: bodySize.width + topRadius * 2, height: bodySize.height) }

    func flash(_ a: LiveActivity, for seconds: TimeInterval = 2.4) {
        toastWork?.cancel()
        toast = a
        let w = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
}

/// Cursor "magnet" the ferrofluid reacts to. Read every frame by the renderer, so it's a plain class.
final class MagnetField {
    static let shared = MagnetField()
    /// Cursor x, in island-body points.
    var x: CGFloat = 0
    /// Distance from the cursor to the pool along the bottom of the island, in points.
    var distance: CGFloat = 200
    /// Target pull, 0...1: stronger the closer the cursor is.
    var strength: Double = 0
    /// Pull after viscous easing (what the fluid actually feels).
    var smoothed: Double = 0
    /// How wide the field spreads, in points: a close magnet pulls a tight spot, a far one a broad area.
    var spread: Double { 42 + min(Double(distance), 200) * 0.3 }
}
