import Core
import SwiftUI

/// One shape for all states. It starts at the top edge, or it is a pill on a screen without a notch.
///
/// The app draws it at the top center of a canvas with a constant size. Only the values below animate. Thus the
/// items on the canvas do not move when the panel opens or closes.
struct NotchShape: InsettableShape {
    /// The size of the body, from the top of the canvas.
    var size: CGSize
    /// A positive value curves out to the top edge, as the real notch does. A negative value makes the corner round.
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var topInset: CGFloat = 0
    var inset: CGFloat = 0

    var animatableData: AnimatablePair<CGSize.AnimatableData, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(size.animatableData, AnimatablePair(topRadius, AnimatablePair(bottomRadius, topInset))) }
        set {
            size.animatableData = newValue.first
            (topRadius, bottomRadius, topInset) = (newValue.second.first, newValue.second.second.first, newValue.second.second.second)
        }
    }

    func inset(by amount: CGFloat) -> NotchShape {
        var copy = self
        copy.inset += amount
        return copy
    }

    /// The outward curves are outside the body.
    func path(in canvas: CGRect) -> Path {
        let top = canvas.minY + topInset
        let width = max(size.width - inset * 2, 0)
        let body = CGRect(x: canvas.midX - width / 2, y: top, width: width, height: max(size.height - topInset - inset, 0))
        let limit = min(body.height, body.width) / 2
        let bottom = max(min(bottomRadius, limit), 0)
        let shoulder = max(-limit, min(topRadius, limit))
        let drop = abs(shoulder)
        // The control points of a quarter circle.
        let bend = 0.5523
        var path = Path()
        path.move(to: CGPoint(x: body.minX - shoulder, y: body.minY))
        path.addCurve(to: CGPoint(x: body.minX, y: body.minY + drop),
                      control1: CGPoint(x: body.minX - shoulder * (1 - bend), y: body.minY),
                      control2: CGPoint(x: body.minX, y: body.minY + drop * (1 - bend)))
        path.addLine(to: CGPoint(x: body.minX, y: body.maxY - bottom))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.maxY), tangent2End: CGPoint(x: body.minX + bottom, y: body.maxY), radius: bottom)
        path.addLine(to: CGPoint(x: body.maxX - bottom, y: body.maxY))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.maxX, y: body.maxY - bottom), radius: bottom)
        path.addLine(to: CGPoint(x: body.maxX, y: body.minY + drop))
        path.addCurve(to: CGPoint(x: body.maxX + shoulder, y: body.minY),
                      control1: CGPoint(x: body.maxX, y: body.minY + drop * (1 - bend)),
                      control2: CGPoint(x: body.maxX + shoulder * (1 - bend), y: body.minY))
        path.closeSubpath()
        return path
    }
}

/// One shape with one surface and one animation. The contents become visible when there is sufficient space.
///
/// The surface is solid. It is not Liquid Glass, because glass is transparent until its blur is ready. Glass could
/// show only after the panel stops, and that looks like a second step.
struct NotchView: View {
    @Bindable var model: NotchModel
    let open: () -> Void
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewState private var isPulsing = false

    private var shape: NotchShape {
        let size = model.visibleSize
        if model.isOpen { return NotchShape(size: size, topRadius: 10, bottomRadius: 22) }
        if model.geometry.hasNotch { return NotchShape(size: size, topRadius: 0, bottomRadius: 11) }
        return NotchShape(size: size, topRadius: -12, bottomRadius: 12, topInset: model.geometry.pillInset)
    }

    /// A quick, smooth animation without a bounce. With Reduce Motion, the size changes immediately and the contents
    /// fade in.
    private var movement: Animation? { reduceMotion ? nil : .smooth(duration: 0.32) }
    private var leaving: Animation { .easeOut(duration: 0.1) }
    private var arriving: Animation { .easeOut(duration: 0.18).delay(reduceMotion ? 0 : 0.12) }

    // `.animation(_) { }` animates only the items in the braces. `.animation(_, value:)` on a shape also animates
    // its size. Then the layers would move apart.
    var body: some View {
        ZStack(alignment: .top) {
            shadow.animation(model.isOpen ? arriving : leaving) { $0.opacity(model.isOpen ? 1 : 0) }
            ZStack(alignment: .top) {
                shape.fill(surface)
                OpenView(model: model, close: close)
                    .frame(width: model.geometry.largestSize(model.panel).width, height: model.geometry.largestSize(model.panel).height, alignment: .top)
                    // Rows go to their positions immediately. Only the panel around them moves.
                    .transaction { $0.animation = nil }
                    .animation(model.isOpen ? arriving : leaving) { $0.opacity(model.isOpen ? 1 : 0) }
                    .allowsHitTesting(model.isOpen)
                    .accessibilityHidden(!model.isOpen)
                ClosedActivity(model: model)
                    .animation(model.isOpen ? leaving : arriving) { $0.opacity(model.isOpen ? 0 : 1) }
                if isPulsing { shape.strokeBorder(.white.opacity(0.7), lineWidth: 1.5) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipShape(shape)
            if !model.isOpen {
                let size = model.visibleSize
                Button(action: open) { Color.clear.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .frame(width: size.width, height: size.height)
                    .accessibilityLabel("Open Notchery")
                    .accessibilityValue(model.context.notch.activities.map(\.label).joined(separator: ", "))
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .scaleEffect(isPulsing && !reduceMotion ? 1.08 : 1, anchor: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .animation(movement, value: shape.size)
        .animation(movement, value: model.isOpen)
        .task(id: model.context.notch.pulseCount) {
            guard model.context.notch.pulseCount > 0 else { return }
            for _ in 0..<2 {
                withAnimation(.easeOut(duration: 0.16)) { isPulsing = true }
                try? await Task.sleep(for: .milliseconds(170))
                withAnimation(.easeIn(duration: 0.22)) { isPulsing = false }
                try? await Task.sleep(for: .milliseconds(240))
            }
        }
    }

    /// The surface is black to the bottom of the notch, then changes slowly to dark gray. It does not move on the
    /// canvas. Thus a closed notch is fully black, and the gray shows when the panel becomes larger.
    private var surface: LinearGradient {
        let strip = model.geometry.stripHeight
        let canvas = model.geometry.largestWindow.height
        let middle = reduceTransparency ? Color.black : Color(red: 18 / 255, green: 19 / 255, blue: 23 / 255)
        let bottom = reduceTransparency ? Color.black : Color(red: 30 / 255, green: 32 / 255, blue: 38 / 255)
        return LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black, location: (strip + 2) / canvas),
            .init(color: middle, location: (strip + 78) / canvas),
            .init(color: bottom, location: model.geometry.largestSize().height / canvas),
        ], startPoint: .top, endPoint: .bottom)
    }

    /// The shadow is only outside the panel. Thus the corners stay clean.
    private var shadow: some View {
        ZStack {
            shape.fill(.black).shadow(color: .black.opacity(0.3), radius: 14, y: 10)
            shape.fill(.black).blendMode(.destinationOut)
        }
        .compositingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// An icon on the left of the notch and a word on the right. The pill shows the two together.
private struct ClosedActivity: View {
    let model: NotchModel

    var body: some View {
        if let activity = model.context.notch.topActivity {
            let geometry = model.geometry
            Group {
                if geometry.hasNotch {
                    HStack(spacing: 0) {
                        icon(activity, size: 16).frame(width: NotchGeometry.wing)
                        Spacer(minLength: 0)
                        text(activity).frame(width: NotchGeometry.wing)
                    }
                } else {
                    HStack(spacing: 8) {
                        icon(activity, size: 14)
                        text(activity)
                    }
                    .padding(.top, geometry.pillInset)
                    .padding(.horizontal, 6)
                }
            }
            .frame(width: geometry.closedSize(showsActivity: true).width, height: geometry.closed.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func text(_ activity: NotchActivity) -> some View {
        Text(activity.text).font(Style.captionStrong).monospacedDigit().foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder private func icon(_ activity: NotchActivity, size: CGFloat) -> some View {
        switch activity.icon {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: size - 3, weight: .semibold)).foregroundStyle(activity.tint.color)
        case .spinner:
            // A hidden spinner continues to use the processor.
            if !model.isOpen { Spinner(isSmall: size < 16).transition(.identity) }
        }
    }
}
