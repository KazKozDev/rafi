import RafiClient
import RafiCore
import SwiftUI

struct SettingsBehavior: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection("Autonomy") {
            PageRow(state.confirmRisky ? "Balanced" : "Autonomous", note: Self.explains(asksFirst: state.confirmRisky)) {
                Picker("Autonomy", selection: $state.confirmRisky) {
                    Text("Balanced").tag(true)
                    Text("Autonomous").tag(false)
                }
                .rowSegments()
            }
        }
        PageSection("Execution") {
            PageRow("Pointer speed") {
                Picker("Pointer speed", selection: $state.speed) {
                    Text("Careful").tag(0.0)
                    Text("Normal").tag(0.5)
                    Text("Fast").tag(1.0)
                }
                .rowSegments()
            }
            PageToggle("Stop when I use the mouse or keyboard",
                       note: state.companion.stopsOnTouch ? "Touch either one and Rafi gives control back." : "Only Esc twice stops Rafi.",
                       isOn: $state.companion.stopsOnTouch)
        }
    }

    static func explains(asksFirst: Bool) -> String {
        asksFirst
            ? "Works on its own, and asks before it sends, deletes, pays or signs in."
            : "Does not ask before it sends, deletes, pays or signs in. Forbidden actions stay blocked."
    }
}
