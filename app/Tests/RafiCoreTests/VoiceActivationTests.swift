import Foundation
import Testing
@testable import RafiCore

@Test(arguments: ["Рафики, открой Телеграм", "ну что, рафики", "Hey Rafi!", "RAFI open Safari", "Раффики"])
func theNameIsHeardInAnySpelling(_ text: String) {
    #expect(WakePhrase.heard(in: text, phrase: WakePhrase.standard))
}

@Test(arguments: ["покажи графики", "трафики", "рафикия", "", "open Safari"])
func similarWordsAreNotTheName(_ text: String) {
    #expect(!WakePhrase.heard(in: text, phrase: WakePhrase.standard))
}

@Test func theUsersOwnPhraseReplacesTheName() {
    #expect(WakePhrase.heard(in: "Привет, компьютер. Открой почту", phrase: "привет компьютер"))
    #expect(!WakePhrase.heard(in: "Рафики", phrase: "привет компьютер"))
    #expect(WakePhrase.heard(in: "Не вижу. Оператор, где?", phrase: "Operator"), "typed in one alphabet, heard in the other")
    #expect(WakePhrase.heard(in: "Operator, open mail", phrase: "Оператор"))
    #expect(!WakePhrase.heard(in: "Операторы", phrase: "Operator"), "whole words only")
    #expect(WakePhrase.heard(in: "Rafi", phrase: "  "), "an empty phrase is the standard name")
}

@Test func theLanguageIsTheSettingThenTheUsersOwn() {
    #expect(ListenLocale.pick(setting: "de", preferred: ["ru-RU"]) == "de")
    #expect(ListenLocale.pick(setting: "", preferred: ["en-US", "ru-ES", "es-ES"]) == "ru")
    #expect(ListenLocale.pick(setting: "", preferred: ["en-US"]) == "en")
}

@Test func speechBeginsQuicklyAndEndsAfterAPause() {
    var g = SpeechGate()
    for _ in 0..<50 { #expect(g.push(rms: 0.001) == .none) }
    #expect(g.push(rms: 0.05) == .none, "one click is not speech")
    #expect(g.push(rms: 0.05) == .began)
    for _ in 0..<10 { #expect(g.push(rms: 0.001) == .none) }  // a short pause
    #expect(g.push(rms: 0.05) == .none)
    let changes = (0..<30).map { _ in g.push(rms: 0.001) }
    #expect(changes.filter { $0 == .ended }.count == 1)
    #expect(!g.speaking)
}

@Test func aSteadyFanStopsCountingAsSpeech() {
    var g = SpeechGate()
    var ends = 0, last = 0
    for i in 0..<3000 where g.push(rms: 0.02) == .ended { ends += 1; last = i }
    #expect(ends == 1 && last < 600, "after 20 s the noise is the new silence")
}

@Test func heldAudioKeepsTheNewestAndItsMarks() {
    var h = HeldAudio(chunkSeconds: 1, seconds: 3)
    for i in 0..<5 { h.add(Data([UInt8(i)])) }
    #expect(h.since(3) == [Data([3]), Data([4])])
    #expect(h.since(0) == [Data([2]), Data([3]), Data([4])], "older chunks are gone")
    #expect(h.since(5).isEmpty)
}

@Test func aFollowUpNeedsAnOpenWindowAndTheNewestAnswer() {
    var f = FollowUp()
    #expect(!f.isOpen(now: 0))
    f.open(now: 0)
    #expect(f.isOpen(now: 119) && !f.isOpen(now: 120))
    f.ask(id: "a", mark: 1)
    f.ask(id: "b", mark: 2)
    #expect(f.answer(id: "a", onTopic: true) == nil)
    #expect(f.answer(id: "b", onTopic: true) == 2)
    f.ask(id: "c", mark: 3)
    #expect(f.answer(id: "c", onTopic: false) == nil)
    f.ask(id: "d", mark: 4)
    f.close()
    #expect(f.answer(id: "d", onTopic: true) == nil, "stopped meanwhile")
}
