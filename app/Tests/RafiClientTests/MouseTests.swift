import CoreGraphics
import Foundation
import RafiCore
import Testing
@testable import RafiClient

@Suite struct MouseTests {
    let mapping = Mapping(shotW: 100, shotH: 100, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 100, heightPt: 100, scale: 1))

    /// The app's setup, whole screen, with nothing real behind it.
    func executor(_ poster: RecordingPoster, front: pid_t = 7) -> Executor {
        let ex = Executor(mode: .background, poster: poster)
        ex.usesMouse = true
        ex.glides = false
        ex.frontmostWait = 0
        ex.frontmostPID = { front }
        ex.pointPID = { _ in 7 }
        ex.isRegularApp = { _ in true }
        ex.ownWindowHasKeys = { false }
        ex.pointerLocation = { (0, 0) }
        return ex
    }

    @Test func clicksTypesAndPressesGoToTheRealMouseAndKeyboard() {
        let poster = RecordingPoster()
        let ex = executor(poster)
        for command in [Command.click(x: 5, y: 6, button: .left, count: 1), .type(text: "слово"), .press(keys: ["return"]),
                        .scroll(x: 5, y: 6, dx: 0, dy: 80), .drag(x1: 1, y1: 1, x2: 9, y2: 9)] {
            let out = ex.execute(command, mapping: mapping)
            #expect(out.ok && out.via == "hid-events", "\(command)")
        }
        #expect(poster.log.allSatisfy { $0.1 == .system })
        #expect(poster.log.contains { $0.0.kind == .unicode && $0.0.text == "слово" })
    }

    @Test func theAppUnderTheClickComesForwardFirst() {
        let ex = executor(RecordingPoster(), front: 1)
        var forward: [pid_t] = []
        ex.bringForward = { forward.append($0) }
        _ = ex.execute(.press(keys: ["return"]), mapping: mapping)
        #expect(forward.isEmpty)
        _ = ex.execute(.click(x: 5, y: 5, button: .left, count: 1), mapping: mapping)
        #expect(forward == [7])
        ex.isRegularApp = { _ in false }  // the Dock or a menu
        _ = ex.execute(.click(x: 5, y: 5, button: .left, count: 1), mapping: mapping)
        #expect(forward == [7])
    }

    @Test func textNeverLandsInRafisOwnBox() {
        let poster = RecordingPoster()
        let ex = executor(poster)
        ex.ownWindowHasKeys = { true }
        _ = ex.execute(.type(text: "hi"), mapping: mapping)
        #expect(poster.log.filter { $0.0.kind == .unicode }.allSatisfy { $0.1 == .process(7) })
    }

    @Test func theButtonIsLetGoWhereTheRealMouseHeldIt() {
        let poster = RecordingPoster()
        let ex = executor(poster)
        _ = ex.execute(.holdMouse(button: .left), mapping: mapping)
        #expect(!ex.releaseAll().isEmpty)
        #expect(poster.log.last?.0.kind == .mouseUp && poster.log.last?.1 == .system)
    }

    @Test func thePointerTravelsToThePlace() {
        let plan = [OSEvent(.mouseMove, x: 100, y: 50), OSEvent(.mouseDown, x: 100, y: 50)]
        let path = Executor.paced(plan, from: (0, 0), glide: true).filter { $0.kind == .mouseMove }.compactMap(\.x)
        #expect(path == path.sorted() && path.last == 100)
        #expect(path.count * Executor.glideStepMs >= 250, "the eye can follow it")
        #expect(Executor.glideSteps(over: 5000) * Executor.glideStepMs <= 600)
        #expect(Executor.glideSteps(over: 300, pace: 2) > Executor.glideSteps(over: 300))
        #expect(Executor.glideSteps(over: 300, pace: 0.5) < Executor.glideSteps(over: 300))
        #expect(Executor.paced(plan, from: (0, 0), glide: false).count == plan.count)
    }

    @Test func systemKeysWorkOnTheWholeScreenButNeverLockTheMac() {
        let ex = executor(RecordingPoster())
        #expect(ex.execute(.press(keys: ["cmd", "space"]), mapping: mapping).ok)
        #expect(!ex.execute(.press(keys: ["control", "cmd", "q"]), mapping: mapping).ok)
    }

    @Test func linksWithRussianLettersOpen() throws {
        #expect(try OpenTarget.linkURL("https://ru.wiktionary.org/wiki/ядерный")?.absoluteString.contains("%D1%8F") == true)
        #expect(throws: OpenTarget.LinkError.invalid) { try OpenTarget.linkURL("https://site.ru/два слова") }
    }
}
