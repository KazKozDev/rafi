import AppKit
import SwiftUI
import Testing
@testable import RafiApp

@MainActor private func shown(_ text: String, width: CGFloat) -> (NSPanel, ReadingTextView)? {
    let host = NSHostingView(rootView: SelectableText(text: text).frame(width: width).fixedSize(horizontal: false, vertical: true))
    host.frame = CGRect(origin: .zero, size: host.fittingSize)
    let panel = RafiPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.contentView = host
    host.layoutSubtreeIfNeeded()
    func find(_ v: NSView) -> ReadingTextView? { v as? ReadingTextView ?? v.subviews.lazy.compactMap(find).first }
    return find(host).map { (panel, $0) }
}

@MainActor @Test func theAnswerCanBeSelectedAndCopied() throws {
    let (panel, view) = try #require(shown("Привет, мир", width: 400))
    #expect(panel.contentView?.hitTest(view.convert(CGPoint(x: 20, y: 8), to: nil)) === view, "nothing lies over the text")
    #expect(!view.isEditable && view.isSelectable)
    #expect(view.needsPanelToBecomeKey && view.acceptsFirstMouse(for: nil), "Cmd+C comes here, from the first click")
    view.setSelectedRange(NSRange(location: 0, length: 6))
    let board = NSPasteboard(name: NSPasteboard.Name("ai.rafi.tests.copy"))
    defer { board.releaseGlobally() }
    #expect(view.writeSelection(to: board, types: view.writablePasteboardTypes))
    #expect(board.string(forType: .string) == "Привет")
}

@MainActor @Test func aLongAnswerIsShownInFull() throws {
    let long = String(repeating: "Очень длинный ответ. ", count: 30)
    let (_, view) = try #require(shown(long, width: 300))
    #expect(view.frame.height >= SelectableText.height(of: long, width: 300))
    #expect(SelectableText.height(of: long, width: 300) > 5 * SelectableText.height(of: "Да", width: 300))
}

@MainActor @Test func aDragMovesTheWindowAndAClickOnlyDropsTheSelection() throws {
    let (panel, view) = try #require(shown("Привет, мир", width: 400))
    var drags: [CGPoint] = []
    view.drag = { drags.append($0) }
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 8), modifierFlags: [], timestamp: 0,
                                        windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    view.setSelectedRange(NSRange(location: 0, length: 6))
    view.mouseDown(with: try mouse(.leftMouseDown, 20))
    view.mouseDragged(with: try mouse(.leftMouseDragged, 22))
    #expect(drags.isEmpty, "a shaky click is no drag")
    view.mouseUp(with: try mouse(.leftMouseUp, 22))
    #expect(view.selectedRange().length == 0)
    view.mouseDown(with: try mouse(.leftMouseDown, 20))
    view.mouseDragged(with: try mouse(.leftMouseDragged, 40))
    #expect(drags == [CGPoint(x: 20, y: 8)] && view.selectedRange().length == 0)
}

@Test func theGrabbedPlaceStaysUnderThePointer() {
    // Grabbed 30 right of and 10 below the top left corner.
    let grabbed = CGPoint(x: 30, y: -10)
    #expect(WindowDrag.topLeft(mouse: CGPoint(x: 530, y: 790), grabbed: grabbed) == CGPoint(x: 500, y: 800))
}
