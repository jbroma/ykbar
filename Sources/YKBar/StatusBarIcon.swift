import AppKit

/// Draws a crisp native-weight horizontal YubiKey menu bar icon with an active capacitive touch ring.
enum StatusBarIcon {
    enum VisualState {
        case disconnected
        case connected
        case waiting(bright: Bool)
        case touched
    }

    static func image(for state: VisualState) -> NSImage {
        let size = NSSize(width: 22, height: 18)
        let isMonochrome: Bool = switch state {
        case .connected, .disconnected: true
        case .waiting, .touched: false
        }

        let img = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let strokeWidth: CGFloat = 1.5
            let bodyRect = CGRect(x: 1.0, y: 3.0, width: 13.6, height: 12.0)
                .insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
            let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: 2.6, cornerHeight: 2.6, transform: nil)

            let bodyColor: NSColor = isMonochrome ? .black : .labelColor
            bodyColor.setStroke()
            ctx.setLineWidth(strokeWidth)
            ctx.addPath(bodyPath)
            ctx.strokePath()

            // USB-C plug flush against the right edge of the body.
            let joinX = bodyRect.maxX
            let plug = CGMutablePath()
            plug.move(to: CGPoint(x: joinX, y: 5.9))
            plug.addLine(to: CGPoint(x: 19.3, y: 5.9))
            plug.addQuadCurve(to: CGPoint(x: 20.5, y: 7.1), control: CGPoint(x: 20.5, y: 5.9))
            plug.addLine(to: CGPoint(x: 20.5, y: 10.9))
            plug.addQuadCurve(to: CGPoint(x: 19.3, y: 12.1), control: CGPoint(x: 20.5, y: 12.1))
            plug.addLine(to: CGPoint(x: joinX, y: 12.1))
            ctx.addPath(plug)
            ctx.strokePath()

            // Subtle USB-C contact slot inside the connector.
            ctx.setLineWidth(1.2)
            ctx.move(to: CGPoint(x: 17.4, y: 8.0))
            ctx.addLine(to: CGPoint(x: 17.4, y: 10.0))
            ctx.strokePath()

            // Capacitive touch ring centered inside the YubiKey body.
            let cx = bodyRect.midX
            let cy = bodyRect.midY
            let ringColor: NSColor = switch state {
            case .connected, .disconnected: .black
            case .waiting(let bright): bright ? .systemOrange : .systemYellow
            case .touched: .systemGreen
            }
            ringColor.setStroke()
            ringColor.setFill()

            switch state {
            case .disconnected:
                ctx.setLineWidth(1.25)
                ctx.addEllipse(in: CGRect(x: cx - 2.4, y: cy - 2.4, width: 4.8, height: 4.8))
                ctx.strokePath()
            case .connected, .waiting, .touched:
                ctx.setLineWidth(1.45)
                ctx.addEllipse(in: CGRect(x: cx - 3.0, y: cy - 3.0, width: 6.0, height: 6.0))
                ctx.strokePath()
                ctx.fillEllipse(in: CGRect(x: cx - 1.15, y: cy - 1.15, width: 2.3, height: 2.3))
            }
            return true
        }
        img.isTemplate = isMonochrome
        img.accessibilityDescription = "YKBar"
        return img
    }
}
