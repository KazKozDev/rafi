import AppKit
import SwiftUI

/// Text to read and copy with Cmd+C or the right-click menu. A drag moves the
/// window; a double click selects a word, and more when dragged on. SwiftUI's own selectable text never gives this panel the keyboard,
/// so Cmd+C went to the app behind it.
struct SelectableText: NSViewRepresentable {
    static let fontSize: CGFloat = 15  // as `Theme.Typography.prompt`
    static let lineSpacing: CGFloat = 3
    var text: String
    var moved: () -> Void = {}

    func makeNSView(context: Context) -> ReadingTextView {
        let v = ReadingTextView(frame: .zero)
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = true
        v.setAccessibilityLabel("Answer")
        return v
    }

    /// The same text again keeps what is selected.
    func updateNSView(_ v: ReadingTextView, context: Context) {
        v.drag = { [weak v] place in
            v?.window?.followPointer(pressedAt: place)
            moved()
        }
        if v.string != text { v.textStorage?.setAttributedString(Self.styled(text)) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ReadingTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: Self.height(of: text, width: width))
    }

    static func height(of text: String, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: styled(text))
        let layout = NSLayoutManager(), box = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        box.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(box)
        layout.ensureLayout(for: box)
        return ceil(layout.usedRect(for: box).height)
    }

    private static func styled(_ text: String) -> NSAttributedString {
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = lineSpacing
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor(P.ink), .paragraphStyle: lines])
    }
}

/// Takes the first click and the keyboard although its app is not in front.
final class ReadingTextView: NSTextView {
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A drag that began at this place of the window.
    var drag: (CGPoint) -> Void = { _ in }
    private var pressedAt: CGPoint?

    /// NSTextView would select from the first press on and keep the drag.
    override func mouseDown(with event: NSEvent) {
        pressedAt = nil
        guard event.clickCount == 1, !event.modifierFlags.contains(.shift) else { return super.mouseDown(with: event) }
        pressedAt = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let from = pressedAt else { return super.mouseDragged(with: event) }
        guard WindowDrag.began(from: from, to: event.locationInWindow) else { return }
        pressedAt = nil
        drag(from)
    }
    override func mouseUp(with event: NSEvent) {
        guard pressedAt != nil else { return super.mouseUp(with: event) }
        pressedAt = nil
        window?.makeKey()
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)), length: 0))
    }
}
