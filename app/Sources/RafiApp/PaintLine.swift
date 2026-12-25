import RafiClient
import SwiftUI

/// The paint of the wheel (`paint` in `orbShader`) for lines, from coral to honey.
enum Paint {
    static let colours = [(0.92, 0.43, 0.29), (0.95, 0.56, 0.19), (0.99, 0.79, 0.25), (0.95, 0.68, 0.16)]
        .map { Color(.sRGB, red: $0.0, green: $0.1, blue: $0.2) }
    static let across = LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing)
    static let down = LinearGradient(colors: colours, startPoint: .top, endPoint: .bottom)
}

/// A line that sets parts of a page apart: thin, in the paint, barely seen.
struct PaintLine: View {
    var axis = Axis.horizontal
    private static let faint = 0.42

    var body: some View {
        Rectangle().fill(axis == .horizontal ? Paint.across : Paint.down).opacity(Self.faint)
            .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
            .accessibilityHidden(true)
    }
}

/// Rafi's mark in the paint, sharp at the size of a letter.
struct PaintedMark: View {
    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width, g.size.height) / RafiMark.side
            Path(RafiMark.path()).applying(CGAffineTransform(scaleX: k, y: k)).fill(Paint.across)
        }.accessibilityHidden(true)
    }
}
