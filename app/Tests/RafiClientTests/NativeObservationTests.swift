import Foundation
import Testing
@testable import RafiClient

@Suite struct NativeObservationTests {
    @Test func onlyKnownEnabledCommands() {
        #expect(MenuHints.hint(title: "Save As…", key: "S", modifiers: 1, enabled: true) == "Save As=cmd+shift+s")
        #expect(MenuHints.hint(title: "Создать...", key: "N", modifiers: 0, enabled: true) == "Создать=cmd+n")
        #expect(MenuHints.hint(title: "New", key: "N", modifiers: 8, enabled: true) == nil)
        #expect(MenuHints.hint(title: "New", key: "N", modifiers: 0, enabled: false) == nil)
        #expect(MenuHints.hint(title: "Private document", key: "N", modifiers: 0, enabled: true) == nil)
        #expect(MenuHints.hint(title: "New", key: "secret", modifiers: 0, enabled: true) == nil)
    }

    @MainActor @Test func coalescesEvents() async throws {
        let observer = NativeObservation()
        var count = 0
        observer.changed = { count += 1 }
        for _ in 0..<20 { observer.invalidate() }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(count == 1)
    }
}
