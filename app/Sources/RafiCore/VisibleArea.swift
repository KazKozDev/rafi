import CoreGraphics

/// Which part of a window's element tree is on the screen. A list keeps every
/// row in the tree, also the ones scrolled away: reading them takes most of
/// the time, and a click on one would land on something else.
public enum VisibleArea {
    /// Nothing of the element shows inside `clip`. An element with no frame,
    /// or an empty one, may still hold visible ones: it is not hidden.
    public static func hides(_ frame: CGRect?, clip: CGRect) -> Bool {
        guard let frame, !frame.isEmpty else { return false }
        return !frame.intersects(clip)
    }

    /// Where the children of an element can show. Windows and scroll areas
    /// cut what reaches past them; other containers do not.
    public static func inside(role: String, frame: CGRect?, clip: CGRect) -> CGRect {
        guard role == "AXWindow" || role == "AXScrollArea", let frame, !frame.isEmpty else { return clip }
        return clip.intersection(frame)
    }

    /// Whether the children of a hidden element are hidden too. On a web page
    /// they may not be: a fixed bar can sit in a block that is scrolled away.
    public static func skipsChildren(inWebPage: Bool) -> Bool { !inWebPage }
}
