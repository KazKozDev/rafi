import Foundation
import Testing

/// One look for every page: text in the app's windows comes from the type
/// scale (Theme.Typography), never from a size of its own. The drawings
/// (OnboardingArt) and the 16 pt step glyphs are pictures, not text.
@Test func pagesUseOnlyTheSharedTypeScale() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/RafiApp")
    let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "OnboardingArt.swift" }
    #expect(files.count > 10)
    for file in files {
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        where line.contains(".font(.") && !line.contains("Image(systemName:") {
            Issue.record("\(file.lastPathComponent): \(line.trimmingCharacters(in: .whitespaces))")
        }
    }
}
