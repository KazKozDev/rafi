import RafiClient
import SwiftUI

/// What the rows of a page explain, in their order. A page that collects them
/// shows them at its bottom and only a mark at the row: *, †, ‡.
private struct FootnotesKey: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value += nextValue().filter { !value.contains($0) }
    }
}

private struct FootnotesValue: EnvironmentKey {
    static let defaultValue: [String]? = nil
}

extension EnvironmentValues {
    /// nil: this page has no footnotes, a row shows its note under its name.
    fileprivate var footnotes: [String]? {
        get { self[FootnotesValue.self] }
        set { self[FootnotesValue.self] = newValue }
    }
}

/// A row's name, the mark of its note, and what just happened to it.
struct RowTitle: View {
    let title: String
    /// What the row means: a footnote where the page has them.
    var note: String?
    /// The answer to what was done here (an error, "Checking…"): always at the row.
    var status: String?
    @Environment(\.footnotes) private var footnotes

    private var explains: String? { note.flatMap { $0.isEmpty ? nil : $0 } }
    private var mark: String? { explains.flatMap { footnotes?.firstIndex(of: $0) }.map(FootnoteLook.sign) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(title).font(T.body).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                if let mark { Text(mark).font(FootnoteLook.mark).foregroundStyle(P.ink2).accessibilityHidden(true) }
            }
            if footnotes == nil, let explains { caption(explains) }
            if let status { caption(status) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(footnotes == nil ? "" : explains ?? "")
        .preference(key: FootnotesKey.self, value: explains.map { [$0] } ?? [])
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
    }
}

private enum FootnoteLook {
    static let mark = Font.system(size: 12, weight: .medium)
    /// All marks take the same room before their notes.
    static let width: CGFloat = 8
    /// The order printers use.
    private static let signs = ["*", "†", "‡", "§", "¶"]
    static func sign(_ index: Int) -> String { index < signs.count ? signs[index] : "\(index + 1)" }
}

/// The strip along the bottom of Settings, one height on both sides, so the
/// line above the status and the line above the footnotes are one line.
struct BottomStrip<Content: View>: View {
    /// Three lines of notes fit.
    private static var height: CGFloat { 78 }
    private static var lineGap: CGFloat { 10 }
    /// Off when there is nothing to set apart.
    var line = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaintLine().opacity(line ? 1 : 0).padding(.bottom, Self.lineGap)
            content
            Spacer(minLength: Self.lineGap)
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A page that scrolls above its footnotes.
struct FootnotedPage<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var notes: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { content.environment(\.footnotes, notes) }
            BottomStrip(line: !notes.isEmpty) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { index, note in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(FootnoteLook.sign(index)).font(FootnoteLook.mark).frame(minWidth: FootnoteLook.width, alignment: .leading)
                            Text(note).font(T.quiet).fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(P.ink2).accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(.horizontal, PageLook.margin)
        }
        .onPreferenceChange(FootnotesKey.self) { notes = $0 }
    }
}
