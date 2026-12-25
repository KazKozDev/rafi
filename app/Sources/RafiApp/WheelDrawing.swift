import RafiClient
import SwiftUI

/// The wheel as an engraver would cut it: only thin lines, which run round the
/// rim, and along the arms around the hub.
struct WheelDrawing: View {
    /// A little turned, as in the icon.
    private static let turn = Angle.degrees(-17)

    var body: some View {
        WheelLines().stroke(Theme.Palette.ink, lineWidth: 0.6).rotationEffect(Self.turn)
            .accessibilityHidden(true)
    }
}

/// The sizes are those of `wheel` in `orbShader`; 1 is the wheel's radius.
private struct WheelLines: Shape {
    private static let rimLines = 11, armLines = 15, steps = 120
    private static let inner = 0.73, horn = 0.13

    func path(in r: CGRect) -> Path {
        let R = min(r.width, r.height) / 2, middle = CGPoint(x: r.midX, y: r.midY)
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: middle.x + x * R, y: middle.y + y * R) }
        func ring(_ radius: Double, y: Double = 0) -> CGRect {
            CGRect(x: middle.x - radius * R, y: middle.y + (y - radius) * R, width: 2 * radius * R, height: 2 * radius * R)
        }
        var p = Path()
        for i in 0..<Self.rimLines {
            // Closer together at both edges, so that the rim looks round.
            let k = (1 - cos(.pi * Double(i) / Double(Self.rimLines - 1))) / 2
            p.addEllipse(in: ring(Self.inner + (1 - Self.inner) * k))
        }
        for i in 0..<Self.armLines {
            let side = -cos(.pi * Double(i) / Double(Self.armLines - 1))
            var drawing = false
            for j in 0...Self.steps {
                let x = -Self.inner + 2 * Self.inner * Double(j) / Double(Self.steps)
                let width = 0.085 + 0.05 * abs(x) + 0.17 * exp(-pow(x / 0.21, 2))
                let y = 0.05 + 0.30 * x * x + side * width
                let shown = hypot(x, y) < Self.inner && hypot(x, y - 0.05) > Self.horn
                if shown, drawing { p.addLine(to: at(x, y)) } else if shown { p.move(to: at(x, y)) }
                drawing = shown
            }
        }
        for radius in [Self.horn, 0.105, 0.05] { p.addEllipse(in: ring(radius, y: 0.05)) }
        return p
    }
}
