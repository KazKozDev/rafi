import AppKit
import AVFoundation

/// Files scripts/bundle.sh puts into the app; nil when it runs without a bundle.
enum AppResources {
    static let logo = Bundle.main.url(forResource: "Orb", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    /// The drawn icon of a Settings page, by its file name in Resources/Icons.
    static func icon(_ name: String) -> NSImage? {
        Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Icons").flatMap(NSImage.init(contentsOf:))
    }

    /// A few words in one of the Live voices, recorded once, so a preview sends nothing.
    static func voiceSample(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: "m4a", subdirectory: "Voices")
    }
}

/// Plays one sound at a time: a voice sample or the microphone test.
final class VoiceSample {
    private var player: AVAudioPlayer?

    /// False when the sound cannot be played.
    func play(_ url: URL, volume: Double) -> Bool { play(try? AVAudioPlayer(contentsOf: url), volume: volume) }
    func play(_ sound: Data) -> Bool { play(try? AVAudioPlayer(data: sound), volume: 1) }

    private func play(_ next: AVAudioPlayer?, volume: Double) -> Bool {
        player?.stop()
        player = next
        player?.volume = Float(volume)
        return player?.play() ?? false
    }

    func stop() { player?.stop() }
}
