import RafiClient
import SwiftUI

/// The controls at the right of a page's rows. Whatever holds a value (a menu,
/// segments, a field) is one width and as high as a button, on the
/// same quiet fill. Buttons that do something are as wide as their words.
extension View {
    /// The box every value sits in.
    func rowControl(width: CGFloat = PageLook.controlWidth, focused: Bool = false) -> some View {
        frame(width: width, height: ButtonLook.height)
            .background(P.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button).stroke(P.accent, lineWidth: focused ? 2 : 0))
            .contentShape(Rectangle())
    }

    /// A value that is only shown: the same box, in the quieter ink.
    func rowValue(width: CGFloat = PageLook.controlWidth) -> some View {
        lineLimit(1).foregroundStyle(P.ink2).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ButtonLook.padding).rowControl(width: width)
    }

    /// A text field in a row.
    func rowField(width: CGFloat = PageLook.controlWidth) -> some View { modifier(RowField(width: width)) }
}

private struct RowField: ViewModifier {
    let width: CGFloat
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).focused($focused)
            .padding(.horizontal, ButtonLook.padding).rowControl(width: width, focused: focused)
    }
}

/// One choice of several: shows the chosen one, opens the list.
struct RowMenu<Value: Hashable, Options: View>: View {
    let name: String
    let shown: String
    let width: CGFloat
    @Binding var selection: Value
    @ViewBuilder var options: Options
    init(_ name: String, shown: String, width: CGFloat = PageLook.controlWidth, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.name = name
        self.shown = shown
        self.width = width
        _selection = selection
        self.options = options()
    }

    var body: some View {
        Menu {
            // The items are toggles inside: with the page's own switch style they lose their names.
            Picker(name, selection: $selection) { options }.pickerStyle(.inline).labelsHidden().toggleStyle(.automatic)
        } label: {
            HStack(spacing: 6) {
                Text(shown).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium)).foregroundStyle(P.ink2)
            }
        }
        .menuStyle(.button).buttonStyle(RowMenuButton(width: width)).menuIndicator(.hidden)
        .accessibilityLabel(name).accessibilityValue(shown)
    }
}

private struct RowMenuButton: ButtonStyle {
    let width: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.body).foregroundStyle(P.ink)
            .padding(.horizontal, ButtonLook.padding).rowControl(width: width)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Two or three choices, all in sight, of equal width.
struct RowSegments<Value: Hashable>: View {
    let name: String
    @Binding var selection: Value
    let options: [(title: String, value: Value)]
    @Environment(\.colorScheme) private var scheme
    init(_ name: String, selection: Binding<Value>, options: [(title: String, value: Value)]) {
        self.name = name
        _selection = selection
        self.options = options
    }

    private static var inset: CGFloat { 2 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let chosen = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title).font(T.body).foregroundStyle(chosen ? P.ink : P.ink2).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(chosen ? chosenFill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.button - Self.inset))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Self.inset).rowControl()
        .accessibilityRepresentation {
            Picker(name, selection: $selection) { ForEach(options, id: \.value) { Text($0.title).tag($0.value) } }.pickerStyle(.segmented)
        }
    }

    private var chosenFill: Color { scheme == .dark ? .white.opacity(0.16) : .white }
}
