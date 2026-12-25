import AVFoundation
import Testing
@testable import RafiApp

@Test func aRecordingPlaysWhatWasHeard() throws {
    let r = MicRecording()
    r.add(Data([9, 9]))  // before the test began
    r.start()
    let second = Data(repeating: 0, count: 48_000)  // 24 kHz, 16 bit, mono
    r.add(second)
    r.add(second)
    let wav = try #require(r.finish())
    let player = try AVAudioPlayer(data: wav)
    #expect(abs(player.duration - 2) < 0.01)
    #expect(player.format.sampleRate == 24_000 && player.format.channelCount == 1)
    #expect(wav.suffix(96_000) == second + second)
    r.add(second)
    #expect(r.finish() == nil, "nothing is kept after the end")
}

@Test func aRecordingHasALimitAndNothingHeardIsNoRecording() throws {
    let r = MicRecording()
    r.start()
    #expect(r.finish() == nil)
    r.start()
    for _ in 0..<(MicRecording.maxSeconds + 5) { r.add(Data(count: 48_000)) }
    let duration = try AVAudioPlayer(data: try #require(r.finish())).duration
    #expect(abs(duration - Double(MicRecording.maxSeconds)) < 0.01)
}
