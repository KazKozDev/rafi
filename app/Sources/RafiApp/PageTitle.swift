import RafiClient
import SwiftUI

/// The name of a page, small, over one stroke of the paint the wheel is made of.
struct PageTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.Typography.page).foregroundStyle(Theme.Palette.ink)
            .padding(.bottom, 7)
            .overlay(alignment: .bottomLeading) {
                BrushStroke(seed: Double(text.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 17))
                    .fill(Paint.across).frame(height: 5).padding(.trailing, -8)
                    .accessibilityHidden(true)
            }
            .accessibilityAddTraits(.isHeader)
    }
}

/// One stroke of a flat brush: full where it lands, thin where it leaves the
/// paper. Each `seed` is another stroke, always the same one.
private struct BrushStroke: Shape {
    let seed: Double

    func path(in r: CGRect) -> Path {
        let steps = 48
        func side(_ sign: Double) -> [CGPoint] {
            (0...steps).map { i in
                let x = Double(i) / Double(steps)
                let landing = sqrt(min(1, x * 16)), leaving = 1 - 0.75 * x * x
                let middle = 0.5 + 0.12 * sin(x * 3 + seed)
                let hand = 0.04 * (sin(x * 9 + seed * 3 + sign) + 0.5 * sin(x * 21 + seed * 5 + sign))
                return CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * (middle + sign * 0.36 * landing * leaving + hand * landing))
            }
        }
        var p = Path()
        p.addLines(side(-1) + side(1).reversed())
        p.closeSubpath()
        return p
    }
}
