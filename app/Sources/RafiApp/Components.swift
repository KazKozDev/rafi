import RafiClient
import RafiCore
import SwiftUI

typealias P = Theme.Palette
typealias T = Theme.Typography

struct Keycap: View {
    let text: String
    var lit = false
    var body: some View {
        Text(text)
            .font(T.mono)
            .foregroundStyle(P.ink2)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(P.fill))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(lit ? P.canopy : P.hairlineStrong, lineWidth: lit ? 1.5 : 0.5))
    }
}

/// 16 pt status glyph for a step or task.
struct StepGlyph: View {
    let status: Step.Status
    var time: Double = 0
    var body: some View {
        ZStack {
            switch status {
            case .done:
                Circle().fill(P.canopySoft)
                Image(systemName: "checkmark").font(.system(size: 7.5, weight: .bold)).foregroundStyle(P.canopy)
            case .active:
                Circle().fill(P.canopySoft)
                Circle().fill(P.canopy).frame(width: 6, height: 6)
                    .opacity(Theme.Motion.reduce ? 1 : 0.5 + 0.5 * cos(time * 4))
            case .waiting:
                Circle().stroke(P.hold, lineWidth: 2).padding(2)
            case .todo:
                Circle().stroke(P.ink3, lineWidth: 1).padding(1.5)
            case .failed:
                Circle().fill(P.cutaway.opacity(0.14))
                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(P.cutaway)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Buttons: one height, regular text, a quiet fill and no border, so a row
/// stays a row. The one main action of a page is white.
enum ButtonLook {
    static let height: CGFloat = 26
    static let padding: CGFloat = 10
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.body).foregroundStyle(P.surface).fixedSize()
            .padding(.horizontal, ButtonLook.padding + 2).frame(minHeight: ButtonLook.height)
            .background(P.ink, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

struct SecondaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.body).foregroundStyle(P.ink).fixedSize()  // the text beside it wraps, never a button
            .padding(.horizontal, ButtonLook.padding).frame(minHeight: ButtonLook.height)
            .background(hovered && enabled ? P.fillStrong : P.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .onHover { hovered = $0 }
    }
}

/// Text only: Back, Skip, "Check again". `strong` for a link in a page's text.
struct LinkButton: ButtonStyle {
    var strong = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.body).foregroundStyle(strong || hovered ? P.ink : P.ink2)
            .frame(minHeight: ButtonLook.height)
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .onHover { hovered = $0 }
    }
}

/// An icon alone: add or remove a key, the command bar's icons.
struct GlyphButton: ButtonStyle {
    var active = false
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.body)
            .foregroundStyle(active ? P.surface : hovered ? P.ink : P.ink2)
            .frame(width: ButtonLook.height, height: ButtonLook.height)
            .background(active ? P.ink : hovered ? P.fill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onHover { hovered = $0 }
    }
}

// MARK: - Page

/// The page every tab and step follows: a title, then sections of
/// rows. No cards: a narrow column keeps a
/// control near its name, and a line sets the sections apart.
enum PageLook {
    static let margin: CGFloat = 24
    static let disabledOpacity = 0.45
    static let rowHeight: CGFloat = 34
    /// A wider page leaves the rest empty: a control stays near its name.
    static let rowWidth: CGFloat = 441
    static let sectionGap: CGFloat = 28
    static let controlWidth: CGFloat = 210
    /// A small button right of a control takes its place from the control's width.
    static let besideGap: CGFloat = 6
    static let besideButtonWidth = controlWidth - ButtonLook.height - besideGap
}

/// Rows that belong together. A line sets them apart from the section above.
struct PageSection<Rows: View>: View {
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { rows }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) {
                Rectangle().fill(P.hairline).frame(height: 1).offset(y: -PageLook.sectionGap / 2)
            }
    }
}

/// The sections of a page, one under another. Each draws a line in the gap
/// above it; the mask hides the first one's and cuts nothing else, so a
/// field's focus ring stays whole.
struct PageSections<Sections: View>: View {
    @ViewBuilder var sections: Sections
    private static var focusRing: CGFloat { 6 }

    var body: some View {
        VStack(alignment: .leading, spacing: PageLook.sectionGap) { sections }
            .mask { Rectangle().padding([.horizontal, .bottom], -Self.focusRing) }
    }
}

/// A line of a section: what it is, a note about it (RowTitle), and its
/// control on the right.
struct PageRow<Control: View>: View {
    let title: String
    var icon: String?
    var note: String?
    var status: String?
    @ViewBuilder var control: Control
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, icon: String? = nil, note: String? = nil, status: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.icon = icon
        self.note = note
        self.status = status
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon).font(T.body).foregroundStyle(P.ink2).frame(width: 20).accessibilityHidden(true)
            }
            RowTitle(title: title, note: note, status: status)
            Spacer(minLength: 12)
            control.font(T.body)
        }
        .opacity(enabled ? 1 : PageLook.disabledOpacity)
        .pageRow()
        .frame(maxWidth: PageLook.rowWidth).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An on/off row.
struct PageToggle: View {
    let title: String
    var note: String?
    var status: String?
    @Binding var isOn: Bool
    init(_ title: String, note: String? = nil, status: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.note = note
        self.status = status
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            RowTitle(title: title, note: note, status: status)
        }
        .pageRow()
    }
}

extension View {
    /// Row metrics, for rows with their own layout.
    func pageRow() -> some View {
        padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: PageLook.rowHeight, alignment: .leading)
    }
}

/// The drawn part of every switch.
struct SwitchKnob: View {
    static let width: CGFloat = 32
    let isOn: Bool
    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? P.accent : P.ink.opacity(0.16)).frame(width: Self.width, height: 19)
            Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                .frame(width: 17, height: 17).padding(1)
        }
        .animation(Theme.Motion.snappy, value: isOn)
    }
}

/// Switch in the accent colour in every window state (the system switch greys out
/// in inactive windows, which reads as "off").
struct CanopySwitch: ToggleStyle {
    /// Only the switch, for a row that has a name and another control already.
    var alone = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            if !alone {
                configuration.label.foregroundStyle(P.ink)
                Spacer()
            }
            Button { configuration.isOn.toggle() } label: {
                SwitchKnob(isOn: configuration.isOn)
            }
            .buttonStyle(.plain)
        }
        .opacity(enabled ? 1 : PageLook.disabledOpacity)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

func formatDuration(_ s: Double) -> String {
    if s < 10 { return String(format: "%.1f s", s) }
    if s < 60 { return String(format: "%.0f s", s) }
    if s < 3600 { return String(format: "%.0f min", s / 60) }
    return String(format: "%.0f h", s / 3600)
}
