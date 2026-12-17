import AppKit
import Core

/// The position of the panel on one screen, in screen coordinates. All values come from the screen.
struct NotchGeometry: Equatable {
    static let openWidth: CGFloat = 360
    /// The panel scrolls if the content is higher than this.
    static let maximumHeight: CGFloat = 300
    /// For `PanelSize.large`.
    static let large = CGSize(width: 520, height: 500)
    /// The clear space around the open panel, for its shadow.
    static let openMargin: CGFloat = 40
    /// The clear space around the closed notch, for the pulse.
    static let closedMargin: CGFloat = 8
    static let wing: CGFloat = 54
    static let pillSize = CGSize(width: 72, height: 24)

    let screen: CGRect
    let hasNotch: Bool
    /// The notch, or the pill and the space above it.
    let closed: CGRect
    /// The space between the top of the screen and the pill. It is zero on a screen with a notch.
    let pillInset: CGFloat

    init(screen: CGRect, safeTop: CGFloat, leftArea: CGRect?, rightArea: CGRect?, menuBarHeight: CGFloat) {
        self.screen = screen
        if safeTop > 0, let leftArea, let rightArea, rightArea.minX > leftArea.maxX {
            hasNotch = true
            pillInset = 0
            closed = CGRect(x: leftArea.maxX, y: screen.maxY - safeTop, width: rightArea.minX - leftArea.maxX, height: safeTop)
        } else {
            hasNotch = false
            // The pill is in the center of the menu bar. It is smaller if the bar is short.
            let bar = menuBarHeight > 8 ? menuBarHeight : Self.pillSize.height + 8
            let height = min(Self.pillSize.height, bar - 4)
            pillInset = ((bar - height) / 2).rounded(.down)
            closed = CGRect(x: (screen.midX - Self.pillSize.width / 2).rounded(), y: screen.maxY - pillInset - height,
                            width: Self.pillSize.width, height: height + pillInset)
        }
    }

    @MainActor init(_ screen: NSScreen) {
        self.init(
            screen: screen.frame, safeTop: screen.safeAreaInsets.top,
            leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea,
            menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY
        )
    }

    /// The strip adjacent to the notch. A screen without a notch has the same strip.
    var stripHeight: CGFloat { hasNotch ? closed.height : 32 }

    /// The width on one side of the notch in the open panel. Do not put content behind the notch.
    func besideNotch(_ panel: PanelSize = .regular) -> CGFloat {
        let width = largestSize(panel).width
        return hasNotch ? (width - closed.width) / 2 : width / 2
    }

    /// The size of the panel with much content.
    func largestSize(_ panel: PanelSize = .regular) -> CGSize {
        let size = panel == .large ? Self.large : CGSize(width: Self.openWidth, height: Self.maximumHeight)
        return CGSize(width: min(size.width, screen.width - 2 * Self.openMargin), height: min(size.height, screen.height - Self.openMargin))
    }

    /// A notch becomes wider on the two sides for an activity. The pill already has sufficient space.
    func closedSize(showsActivity: Bool) -> CGSize {
        CGSize(width: closed.width + (showsActivity && hasNotch ? Self.wing * 2 : 0), height: closed.height)
    }

    /// `contentHeight` is the height of all content below the strip.
    func openSize(contentHeight: CGFloat, _ panel: PanelSize = .regular) -> CGSize {
        let largest = largestSize(panel)
        return CGSize(width: largest.width, height: min(stripHeight + contentHeight, largest.height).rounded(.up))
    }

    /// The visible part. It starts at the top edge and has its center on the notch.
    func visibleFrame(_ size: CGSize) -> CGRect {
        CGRect(x: closed.midX - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height)
    }

    /// The visible part and the clear margins at the sides and the bottom.
    /// AppKit rounds window positions to full points. An error of half a point at the notch is visible. Thus the
    /// side margins increase until the two edges are full points.
    func windowFrame(_ size: CGSize, margin: CGFloat) -> CGRect {
        let visible = visibleFrame(size)
        let minX = (visible.minX - margin).rounded(.down)
        let maxX = visible.midX * 2 - minX
        let minY = (visible.minY - margin).rounded(.down)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: visible.maxY - minY)
    }

    /// The maximum size of the window, for all panel sizes.
    var largestWindow: CGRect { windowFrame(largestSize(.large), margin: Self.openMargin) }
}
