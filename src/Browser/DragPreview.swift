import AppKit

enum DirectoryIcon {
    static func path(expanded: Bool) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1.5, y: 3))
        path.addLine(to: CGPoint(x: 1.5, y: 12))
        path.addLine(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 7.5, y: 10.5))
        path.addLine(to: CGPoint(x: 13.5, y: 10.5))
        path.addLine(to: CGPoint(x: 13.5, y: expanded ? 8.5 : 3))
        if expanded {
            path.move(to: CGPoint(x: 1.5, y: 3))
            path.addLine(to: CGPoint(x: 4, y: 8.5))
            path.addLine(to: CGPoint(x: 15, y: 8.5))
            path.addLine(to: CGPoint(x: 12.5, y: 3))
        }
        path.addLine(to: CGPoint(x: 1.5, y: 3))
        return path
    }
    static func image(expanded: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path(expanded: expanded))
            context.setStrokeColor(NSColor.labelColor.cgColor)
            context.setLineWidth(1.1); context.setLineJoin(.round); context.setLineCap(.round)
            context.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }
    static func svgPath(expanded: Bool) -> String {
        var commands: [String] = []
        path(expanded: expanded).applyWithBlock { element in
            let element = element.pointee
            let point = element.points[0]
            commands.append("\(element.type == .moveToPoint ? "M" : "L")\(point.x) \(16 - point.y)")
        }
        return commands.joined(separator: " ")
    }
}

extension NSView {
    func dragSnapshot() -> NSImage? {
        layoutSubtreeIfNeeded()
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: bitmap)
        let snapshot = NSImage(size: bounds.size)
        snapshot.addRepresentation(bitmap)
        return snapshot
    }

    func dragPreview(size: NSSize? = nil, radius: CGFloat, background: NSColor? = nil) -> NSImage? {
        guard let snapshot = dragSnapshot() else { return nil }
        let size = size ?? snapshot.size
        let card = NSImage(size: size, flipped: isFlipped) { rect in
            background?.setFill()
            if background != nil { rect.fill() }
            snapshot.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                          respectFlipped: true, hints: nil)
            return true
        }
        return card.roundedDragPreview(radius: radius, flipped: isFlipped)
    }
}

extension NSImage {
    func roundedDragPreview(radius: CGFloat, flipped: Bool) -> NSImage {
        let accent = PerchTheme.shared.selection.accent
        return NSImage(size: size, flipped: flipped) { rect in
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
            // Apply opacity once to the complete card, including its background.
            self.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.88,
                      respectFlipped: true, hints: nil)
            accent.withAlphaComponent(0.38).setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                         xRadius: radius, yRadius: radius).stroke()
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }
}
