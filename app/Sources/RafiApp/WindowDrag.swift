import AppKit

/// One press on the orb, the empty field or an answer, held and moved, takes
/// the whole window along.
enum WindowDrag {
    static let slop = 4.0

    static func began(from: CGPoint, to: CGPoint) -> Bool { hypot(to.x - from.x, to.y - from.y) > slop }

    /// `grabbed`: the place under the pointer, from the window's top left
    /// corner. The top stays put when an answer changes the height meanwhile.
    static func topLeft(mouse: CGPoint, grabbed: CGPoint) -> CGPoint {
        CGPoint(x: mouse.x - grabbed.x, y: mouse.y - grabbed.y)
    }
}

extension NSWindow {
    /// Follows the pointer until the button is up. `performDrag` returns at
    /// once, so the place the window ends up in would not be known.
    func followPointer(pressedAt place: CGPoint) {
        let grabbed = CGPoint(x: place.x, y: place.y - frame.height)
        while true {
            setFrameTopLeftPoint(WindowDrag.topLeft(mouse: NSEvent.mouseLocation, grabbed: grabbed))
            guard let e = nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), e.type != .leftMouseUp else { return }
        }
    }
}
