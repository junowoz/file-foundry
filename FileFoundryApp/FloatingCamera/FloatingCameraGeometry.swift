import CoreGraphics
import Foundation

/// The one outline of the bubble. Its CGPath is the mask, the border, the shadow and the grip; `contains`
/// is the same curve as an inequality, so hit testing agrees with the drawing without building a path on every mouse move.
struct FloatingCameraOutline: Equatable, Sendable {
    /// Superellipse exponent: |x/a|^n + |y/b|^n = 1. About 4 gives sides that bulge slightly, unlike a rounded rectangle.
    static let squircleExponent: CGFloat = 4.2
    private static let pointsPerQuadrant = 48

    var shape: FloatingCameraShape
    /// Fraction of the short side, rectangle only.
    var cornerRadius: CGFloat = 0

    /// Corner radius of the rectangle in points.
    func radius(in size: CGSize) -> CGFloat {
        min(max(cornerRadius, 0), 0.5) * min(size.width, size.height)
    }

    func path(in rect: CGRect) -> CGPath {
        switch shape {
        case .circle:
            return CGPath(ellipseIn: rect, transform: nil)
        case .square, .rectangle:
            let r = radius(in: rect.size)
            return r < 0.5 ? CGPath(rect: rect, transform: nil) : CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case .squircle:
            let path = CGMutablePath()
            let count = Self.pointsPerQuadrant * 4
            let exponent = 2 / Self.squircleExponent
            for k in 0..<count {
                let t = 2 * CGFloat.pi * CGFloat(k) / CGFloat(count)
                let c = cos(t), s = sin(t)
                let point = CGPoint(x: rect.midX + rect.width / 2 * (c < 0 ? -1 : 1) * pow(abs(c), exponent),
                                    y: rect.midY + rect.height / 2 * (s < 0 ? -1 : 1) * pow(abs(s), exponent))
                if k == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            return path
        }
    }

    func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let dx = point.x - rect.midX, dy = point.y - rect.midY
        let a = rect.width / 2, b = rect.height / 2
        switch shape {
        case .circle:
            return (dx / a) * (dx / a) + (dy / b) * (dy / b) <= 1
        case .squircle:
            return pow(abs(dx / a), Self.squircleExponent) + pow(abs(dy / b), Self.squircleExponent) <= 1
        case .square, .rectangle:
            guard rect.contains(point) else { return false }
            let r = radius(in: rect.size)
            let cx = abs(dx) - (a - r), cy = abs(dy) - (b - r)
            return cx <= 0 || cy <= 0 || cx * cx + cy * cy <= r * r
        }
    }
}

enum FloatingCameraGeometry {
    static let minHeight: CGFloat = 100
    static let maxHeight: CGFloat = 900
    static let screenMargin: CGFloat = 24
    /// Width of the resize ring at the shape's edge.
    static let resizeBand: CGFloat = 14
    /// Transparent room around the bubble for its shadow.
    static let shadowPadding: CGFloat = 36
    static let labelGap: CGFloat = 8
    /// About 15 % per step.
    static let stepFactor: CGFloat = 1.15

    enum Corner: CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }
    enum Hit: Equatable, Sendable { case outside, inside, resize(Corner) }

    /// The label as geometry sees it: its natural size (zero for none) and where it sits.
    struct Label: Equatable, Sendable {
        var size: CGSize = .zero
        var position: FloatingCameraLabelPosition = .below
        /// Distance from the bubble's bottom edge for `insideBottom`.
        var insideInset: CGFloat = 12
        static let none = Label()
        var isEmpty: Bool { size.width <= 0 || size.height <= 0 }
    }

    struct Insets: Equatable, Sendable { var left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat }

    // MARK: Sizes

    static func size(ratio: CGFloat, height: CGFloat) -> CGSize { CGSize(width: height * ratio, height: height) }

    static func steppedHeight(_ height: CGFloat, larger: Bool) -> CGFloat {
        min(max(larger ? height * stepFactor : height / stepFactor, minHeight), maxHeight)
    }

    /// Height limited to 100...900 and, when the visible frame is known, to what fits on that screen with the label.
    static func clampedHeight(_ height: CGFloat, ratio: CGFloat, label: Label = .none, visible: CGRect? = nil) -> CGFloat {
        var upper = maxHeight
        if let visible { upper = min(upper, visible.height - outsideExtra(label), visible.width / ratio) }
        let value = height.isFinite ? height : FloatingCameraSize.medium.height
        return min(max(value, minHeight), max(minHeight, upper))
    }

    // MARK: Label and window

    private static func outsideExtra(_ label: Label) -> CGFloat {
        label.isEmpty || !label.position.isOutside ? 0 : label.size.height + labelGap
    }

    /// Where the label sits for a bubble; `.zero` when there is none.
    static func labelFrame(bubble: CGRect, label: Label) -> CGRect {
        guard !label.isEmpty else { return .zero }
        switch label.position {
        case .below:
            return CGRect(x: bubble.midX - label.size.width / 2, y: bubble.minY - labelGap - label.size.height, width: label.size.width, height: label.size.height)
        case .above:
            return CGRect(x: bubble.midX - label.size.width / 2, y: bubble.maxY + labelGap, width: label.size.width, height: label.size.height)
        case .insideBottom:
            let width = min(label.size.width, bubble.width * 0.84)
            return CGRect(x: bubble.midX - width / 2, y: bubble.minY + label.insideInset, width: width, height: label.size.height)
        }
    }

    /// The bubble together with its label; what has to stay on screen.
    static func occupied(bubble: CGRect, label: Label) -> CGRect {
        let frame = labelFrame(bubble: bubble, label: label)
        return frame == .zero ? bubble : bubble.union(frame)
    }

    /// Constant room around the bubble inside its window. It depends on the label and the padding only, never on the
    /// bubble's size, so animating the window frame moves the bubble exactly as it moves the window.
    static func windowInsets(label: Label) -> Insets {
        let pad = shadowPadding
        guard !label.isEmpty, label.position.isOutside else { return Insets(left: pad, right: pad, top: pad, bottom: pad) }
        let side = max(pad, (label.size.width - 50) / 2 + 2)
        let extra = label.size.height + labelGap
        return Insets(left: side, right: side, top: pad + (label.position == .above ? extra : 0), bottom: pad + (label.position == .below ? extra : 0))
    }

    static func windowFrame(bubble: CGRect, label: Label) -> CGRect {
        let i = windowInsets(label: label)
        return CGRect(x: bubble.minX - i.left, y: bubble.minY - i.bottom, width: bubble.width + i.left + i.right, height: bubble.height + i.top + i.bottom)
    }

    static func bubbleFrame(inWindow window: CGRect, label: Label) -> CGRect {
        let i = windowInsets(label: label)
        return CGRect(x: window.minX + i.left, y: window.minY + i.bottom, width: window.width - i.left - i.right, height: window.height - i.top - i.bottom)
    }

    // MARK: Placement

    /// Frame for a size that keeps `center` (preset, ratio and shape changes).
    static func frame(ratio: CGFloat, height: CGFloat, center: CGPoint, label: Label = .none, visibleFrames: [CGRect]) -> CGRect {
        let visible = bestScreen(for: CGRect(origin: center, size: .zero), in: visibleFrames)
        let h = clampedHeight(height, ratio: ratio, label: label, visible: visible)
        let size = size(ratio: ratio, height: h)
        let raw = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        return clamp(raw, label: label, to: visibleFrames)
    }

    /// The bubble pinned to a corner of `visible`, 24 pt from its edges. The label counts as part of the bubble.
    static func cornerFrame(_ preset: FloatingCameraCornerPreset, ratio: CGFloat, height: CGFloat, label: Label = .none, visible: CGRect) -> CGRect {
        let h = clampedHeight(height, ratio: ratio, label: label, visible: visible)
        let bubble = CGRect(origin: .zero, size: size(ratio: ratio, height: h))
        let occ = occupied(bubble: bubble, label: label)
        let x: CGFloat, y: CGFloat
        switch preset {
        case .topLeft, .bottomLeft: x = visible.minX + screenMargin
        case .topRight, .bottomRight: x = visible.maxX - screenMargin - occ.width
        }
        switch preset {
        case .bottomLeft, .bottomRight: y = visible.minY + screenMargin
        case .topLeft, .topRight: y = visible.maxY - screenMargin - occ.height
        }
        let moved = bubble.offsetBy(dx: x - occ.minX, dy: y - occ.minY)
        return clamp(moved, label: label, to: [visible])
    }

    /// Moves `bubble` so that it and its label are fully inside the screen where most of them are, or the nearest one.
    /// With no screens the frame is returned unchanged.
    static func clamp(_ bubble: CGRect, label: Label = .none, to visibleFrames: [CGRect]) -> CGRect {
        let occ = occupied(bubble: bubble, label: label)
        guard let visible = bestScreen(for: occ, in: visibleFrames) else { return bubble }
        let x = occ.width >= visible.width ? visible.minX : min(max(occ.minX, visible.minX), visible.maxX - occ.width)
        let y = occ.height >= visible.height ? visible.minY : min(max(occ.minY, visible.minY), visible.maxY - occ.height)
        return bubble.offsetBy(dx: x - occ.minX, dy: y - occ.minY)
    }

    /// Resizes from a dragged corner (an edge counts as its nearest corner). The opposite corner stays where it is
    /// and the aspect ratio is kept; the bubble never grows past the screen or the 100...900 limits.
    static func resize(frame: CGRect, ratio: CGFloat, corner: Corner, pointer: CGPoint, visibleFrames: [CGRect]) -> CGRect {
        let anchor = oppositePoint(of: corner, in: frame)
        let growsRight = corner == .topRight || corner == .bottomRight
        let growsUp = corner == .topLeft || corner == .topRight
        var height = max(abs(pointer.y - anchor.y), abs(pointer.x - anchor.x) / ratio)
        if let visible = bestScreen(for: frame, in: visibleFrames) {
            let availableWidth = growsRight ? visible.maxX - anchor.x : anchor.x - visible.minX
            let availableHeight = growsUp ? visible.maxY - anchor.y : anchor.y - visible.minY
            height = min(height, availableHeight, availableWidth / ratio)
        }
        height = min(max(height, minHeight), maxHeight)
        let size = size(ratio: ratio, height: height)
        return CGRect(x: growsRight ? anchor.x : anchor.x - size.width,
                      y: growsUp ? anchor.y : anchor.y - size.height,
                      width: size.width, height: size.height)
    }

    /// Where the bubble goes for `settings`: its corner preset on the screen it is on, or its current centre.
    /// `current` is the bubble's frame right now, if it is showing. nil when there are no screens.
    static func placement(for settings: FloatingCameraSettings, label: Label, current: CGRect?,
                          visibleFrames: [CGRect], mainVisible: CGRect?) -> CGRect? {
        guard let main = mainVisible ?? visibleFrames.first else { return nil }
        let ratio = settings.aspectRatio
        let reference = current ?? settings.center.map { CGRect(origin: $0, size: .zero) }
        if let preset = settings.corner {
            let visible = reference.flatMap { bestScreen(for: $0, in: visibleFrames) } ?? main
            return cornerFrame(preset, ratio: ratio, height: settings.height, label: label, visible: visible)
        }
        if let reference {
            return frame(ratio: ratio, height: settings.height, center: CGPoint(x: reference.midX, y: reference.midY), label: label, visibleFrames: visibleFrames)
        }
        return cornerFrame(.bottomRight, ratio: ratio, height: settings.height, label: label, visible: main)
    }

    // MARK: Hit testing

    /// Hit test in bubble coordinates (origin bottom-left, same size as the bubble).
    static func hitTest(point: CGPoint, size: CGSize, outline: FloatingCameraOutline) -> Hit {
        let bounds = CGRect(origin: .zero, size: size)
        guard outline.contains(point, in: bounds) else { return .outside }
        let inner = bounds.insetBy(dx: resizeBand, dy: resizeBand)
        if inner.width > 0, inner.height > 0, outline.contains(point, in: inner) {
            let corner = nearestCorner(to: point, in: bounds)
            let anchor = gripAnchor(corner, size: size, outline: outline)
            return hypot(point.x - anchor.x, point.y - anchor.y) <= gripRadius ? .resize(corner) : .inside
        }
        return .resize(nearestCorner(to: point, in: bounds))
    }

    /// How far from a grip it can be grabbed.
    static let gripRadius: CGFloat = 18

    /// Where a corner's grip sits, just inside the outline, in bubble coordinates.
    static func gripAnchor(_ corner: Corner, size: CGSize, outline: FloatingCameraOutline) -> CGPoint {
        let a = size.width / 2, b = size.height / 2, diagonal: CGFloat = 0.7071
        let inset = resizeBand * 0.5 * diagonal
        let dx: CGFloat, dy: CGFloat
        switch outline.shape {
        case .circle, .squircle:
            let k = pow(2, -1 / (outline.shape == .circle ? 2 : FloatingCameraOutline.squircleExponent))
            dx = a * k - inset; dy = b * k - inset
        case .square, .rectangle:
            let cut = outline.radius(in: size) * (1 - diagonal)
            dx = a - cut - inset; dy = b - cut - inset
        }
        let sign = direction(of: corner)
        return CGPoint(x: a + sign.x * dx, y: b + sign.y * dy)
    }

    /// The corner whose grip the pointer is close to, or nil. Also true just outside the bubble, on the way in.
    static func gripCorner(near point: CGPoint, size: CGSize, outline: FloatingCameraOutline) -> Corner? {
        let corner = nearestCorner(to: point, in: CGRect(origin: .zero, size: size))
        let anchor = gripAnchor(corner, size: size, outline: outline)
        let reach = min(max(min(size.width, size.height) * 0.22, 28), 60)
        return hypot(point.x - anchor.x, point.y - anchor.y) <= reach ? corner : nil
    }

    /// Outward direction of a corner, with y pointing up.
    static func direction(of corner: Corner) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: -1, y: 1)
        case .topRight: CGPoint(x: 1, y: 1)
        case .bottomLeft: CGPoint(x: -1, y: -1)
        case .bottomRight: CGPoint(x: 1, y: -1)
        }
    }

    static func nearestCorner(to point: CGPoint, in rect: CGRect) -> Corner {
        switch (point.x >= rect.midX, point.y >= rect.midY) {
        case (true, true): .topRight
        case (false, true): .topLeft
        case (true, false): .bottomRight
        case (false, false): .bottomLeft
        }
    }

    static func oppositePoint(of corner: Corner, in rect: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: rect.maxX, y: rect.minY)
        case .topRight: CGPoint(x: rect.minX, y: rect.minY)
        case .bottomLeft: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottomRight: CGPoint(x: rect.minX, y: rect.maxY)
        }
    }

    /// The screen holding most of `rect`; when it is on none, the one whose centre is nearest.
    static func bestScreen(for rect: CGRect, in visibleFrames: [CGRect]) -> CGRect? {
        let overlapping = visibleFrames.max { area(of: $0.intersection(rect)) < area(of: $1.intersection(rect)) }
        if let overlapping, area(of: overlapping.intersection(rect)) > 0 { return overlapping }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        if let containing = visibleFrames.first(where: { $0.contains(point) }) { return containing }
        return visibleFrames.min { distance($0, point) < distance($1, point) }
    }

    private static func area(of rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
    private static func distance(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
        hypot(rect.midX - point.x, rect.midY - point.y)
    }
}
