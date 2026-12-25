import CoreGraphics
import Testing
@testable import RafiCore

@Suite struct VisibleAreaTests {
    let window = CGRect(x: 100, y: 100, width: 800, height: 600)

    @Test func aRowScrolledOutOfItsListIsHidden() {
        let list = VisibleArea.inside(role: "AXScrollArea", frame: CGRect(x: 100, y: 200, width: 300, height: 400), clip: window)
        #expect(!VisibleArea.hides(CGRect(x: 100, y: 580, width: 300, height: 40), clip: list), "partly in view")
        #expect(VisibleArea.hides(CGRect(x: 100, y: 640, width: 300, height: 40), clip: list), "in the window, below the list")
        #expect(VisibleArea.hides(CGRect(x: 100, y: -900, width: 300, height: 40), clip: list))
    }

    @Test func aListReachingPastItsWindowShowsOnlyWhatTheWindowShows() {
        let list = VisibleArea.inside(role: "AXScrollArea", frame: CGRect(x: 100, y: 200, width: 300, height: 4000), clip: window)
        #expect(VisibleArea.hides(CGRect(x: 100, y: 900, width: 300, height: 40), clip: list))
    }

    @Test func onlyWindowsAndScrollAreasCut() {
        let small = CGRect(x: 100, y: 100, width: 10, height: 10)
        #expect(VisibleArea.inside(role: "AXGroup", frame: small, clip: window) == window)
        #expect(VisibleArea.inside(role: "AXWindow", frame: small, clip: .infinite) == small)
        #expect(VisibleArea.inside(role: "AXScrollArea", frame: nil, clip: window) == window)
    }

    @Test func anElementWithoutASizeIsStillLookedInto() {
        #expect(!VisibleArea.hides(nil, clip: window))
        #expect(!VisibleArea.hides(CGRect(x: 0, y: 0, width: 0, height: 0), clip: window))
    }

    @Test func aWebPageIsReadInsideHiddenBlocksToo() {
        #expect(!VisibleArea.skipsChildren(inWebPage: true) && VisibleArea.skipsChildren(inWebPage: false))
    }
}
