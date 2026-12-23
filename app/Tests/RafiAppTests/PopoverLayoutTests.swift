import AppKit
import SwiftUI
import Testing
@testable import RafiApp

/// The real SwiftUI command box, laid out off screen with
/// the height limit of a 1920x1080 display (CommandBox.maxHeight). It has its
/// width before AppKit places it, grows to fit, then scrolls a long answer inside
/// the limit with the footer still in place, and shrinks back when it ends.
@MainActor
@Test func commandBoxGrowsToFitThenScrollsWithinTheScreenAndShrinks() async throws {
    _ = NSApplication.shared
    let suite = "ai.rafi.popover-layout-tests"
    let store = try #require(UserDefaults(suiteName: suite))
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let state = AppState(store: store)
    state.keyIsSaved = { _ in true }
    state.chatgptSignIn = .missing
    state.status = .connected
    state.tasks = []
    let limit: CGFloat = 937  // CommandBox.maxHeight on a 1920x1080 display with the Dock
    let host = PopoverView(state: state, maximumHeight: limit).makeController()
    // AppKit places the popover from this size, before the first window layout.
    #expect(host.preferredContentSize == CGSize(width: OrbView.height, height: OrbView.height))
    #expect(host.view.frame.width == OrbView.height)
    let window = NSWindow(contentViewController: host)
    defer { window.orderOut(nil) }

    func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    // SwiftUI reports the measured activity height on a later layout pass.
    func settle(overflow: Bool) async throws -> CGSize {
        for _ in 0..<200 {
            host.view.layoutSubtreeIfNeeded()
            let size = host.sizeThatFits(in: CGSize(width: OrbView.openWidth, height: limit))
            if !overflow && size.height < limit && scrollView(in: host.view) == nil { return size }
            if let scroll = scrollView(in: host.view), let doc = scroll.documentView,
               scroll.contentSize.height > 0, doc.frame.height >= scroll.contentSize.height,
               (doc.frame.height > scroll.contentSize.height) == overflow,
               (size.height == limit) == overflow {
                return size
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("the command box did not settle with overflow = \(overflow)")
        return host.sizeThatFits(in: CGSize(width: OrbView.openWidth, height: limit))
    }

    let idle = try await settle(overflow: false)
    #expect(idle == CGSize(width: OrbView.height, height: OrbView.height), "the window is no larger than the orb")
    var task = TaskRecord(id: "1", title: "Test", state: "active", started: Date(), mode: "background")
    task.steps = (1...60).map { Step(id: String($0), line: "test", text: "Step \($0)", status: .done) }
    state.tasks = [task]
    #expect(try await settle(overflow: false) == idle, "a running task writes nothing on the screen")
    state.tasks = []
    state.answer = (1...80).map { "Line \($0)" }.joined(separator: "\n")
    let tall = try await settle(overflow: true)
    #expect(tall.width == OrbView.openWidth)
    #expect(tall.height == limit, "never taller than the screen allows")
    let scroll = try #require(scrollView(in: host.view))
    let document = try #require(scroll.documentView)
    document.scrollToVisible(CGRect(x: 0, y: document.frame.maxY - 1, width: 1, height: 1))
    #expect(scroll.documentVisibleRect.maxY >= document.frame.maxY - 1, "the last line is reachable")
    state.answer = nil
    #expect(try await settle(overflow: false) == idle)
}
