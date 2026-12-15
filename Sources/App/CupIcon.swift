import AppKit

/// The menu bar icon, drawn so every state uses the same cup (no saucer):
/// off = empty outline cup; awake = full cup with steam; lid-closed = full cup with a marshmallow on top and steam.
enum CupIcon {
    static func image(for state: AwakeState) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let bowl = NSBezierPath()
            bowl.move(to: NSPoint(x: 2, y: 10.5))
            bowl.line(to: NSPoint(x: 13, y: 10.5))
            bowl.curve(to: NSPoint(x: 7.5, y: 2.5), controlPoint1: NSPoint(x: 13, y: 5.8), controlPoint2: NSPoint(x: 10.6, y: 2.5))
            bowl.curve(to: NSPoint(x: 2, y: 10.5), controlPoint1: NSPoint(x: 4.4, y: 2.5), controlPoint2: NSPoint(x: 2, y: 5.8))
            bowl.close()
            bowl.lineWidth = 1.4
            bowl.lineJoinStyle = .round
            bowl.stroke()
            if state != .off { bowl.fill() }

            let handle = NSBezierPath()
            handle.move(to: NSPoint(x: 12.7, y: 9.6))
            handle.curve(to: NSPoint(x: 11.6, y: 5.4), controlPoint1: NSPoint(x: 17.2, y: 10.2), controlPoint2: NSPoint(x: 16.4, y: 4.6))
            handle.lineWidth = 1.4
            handle.lineCapStyle = .round
            handle.stroke()

            if state == .lidClosed {
                // The marshmallow floats in the cup and sticks out above the rim. A clear ring keeps it apart from the
                // filled cup in a one-color template image.
                // Drawn tilted, so it reads as a cube bobbing in the cocoa rather than a lid.
                let tilt = NSAffineTransform()
                tilt.translateX(by: 7.6, yBy: 11.6)
                tilt.rotate(byDegrees: -14)
                let marshmallow = NSRect(x: -2.5, y: -2, width: 5, height: 4)
                let ring = NSBezierPath(roundedRect: marshmallow.insetBy(dx: -0.9, dy: -0.9), xRadius: 2.1, yRadius: 2.1)
                ring.transform(using: tilt as AffineTransform)
                NSGraphicsContext.current?.compositingOperation = .clear
                ring.fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let body = NSBezierPath(roundedRect: marshmallow, xRadius: 1.3, yRadius: 1.3)
                body.transform(using: tilt as AffineTransform)
                body.fill()
            }
            if state != .off {
                // Steam starts higher above the marshmallow.
                let (from, to) = state == .lidClosed ? (15.0, 17.9) : (12.2, 16.6)
                for x in [5.6, 9.4] {
                    let steam = NSBezierPath()
                    steam.move(to: NSPoint(x: x, y: from))
                    let third = (to - from) / 3
                    steam.curve(to: NSPoint(x: x, y: to), controlPoint1: NSPoint(x: x - 1.6, y: from + third),
                                controlPoint2: NSPoint(x: x + 1.6, y: from + 2 * third))
                    steam.lineWidth = 1.2
                    steam.lineCapStyle = .round
                    steam.stroke()
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = switch state {
        case .off: "Chocolate: off"
        case .awake: "Chocolate: keeping the Mac awake"
        case .lidClosed: "Chocolate: keeping the Mac awake, also with the lid closed"
        }
        return image
    }
}
