import AppKit
import SwiftUI

/// Text to read, select with the mouse and copy with Cmd+C or the right-click
/// menu. SwiftUI's own selectable text never gives this panel the keyboard,
/// so Cmd+C went to the app behind it.
struct SelectableText: NSViewRepresentable {
    static let fontSize: CGFloat = 15  // as `Theme.Typography.prompt`
    static let lineSpacing: CGFloat = 3
    var text: String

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
}
