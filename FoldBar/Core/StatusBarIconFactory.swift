import AppKit

@MainActor
enum StatusBarIconFactory {
    static func arrowImage(style: ArrowIconStyle, isCollapsed: Bool) -> NSImage {
        arrowImage(style: style, collapseProgress: isCollapsed ? 1 : 0)
    }

    static func arrowImage(style: ArrowIconStyle, collapseProgress: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let centers: [CGFloat] = style == .single ? [9] : [6.5, 11.5]
            let direction = 1 - 2 * collapseProgress
            for center in centers {
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.move(to: NSPoint(x: center - direction * 2.25, y: 13))
                path.line(to: NSPoint(x: center + direction * 2.25, y: 9))
                path.line(to: NSPoint(x: center - direction * 2.25, y: 5))
                path.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    static func expandedDividerImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 18), flipped: false) { _ in
            NSColor.black.withAlphaComponent(0.38).setFill()
            NSBezierPath(rect: NSRect(x: 5, y: 4, width: 1, height: 10)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
