import RafiClient
import RafiCore
import SwiftUI

struct SettingsBehavior: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection {
            PageRow("Autonomy", note: Self.explains(asksFirst: state.confirmRisky)) {
                RowSegments("Autonomy", selection: $state.confirmRisky, options: [("Balanced", true), ("Autonomous", false)])
            }
        }
        PageSection {
            PageRow("Pointer speed") {
                RowSegments("Pointer speed", selection: $state.speed, options: [("Careful", 0.0), ("Normal", 0.5), ("Fast", 1.0)])
            }
            PageToggle("Stop on touch",
                       note: state.companion.stopsOnTouch ? "Touch the mouse or keyboard and Rafi gives control back." : "Only Esc twice stops Rafi.",
                       isOn: $state.companion.stopsOnTouch)
        }
        PageSection {
            PageToggle("Show Rafi cursor", isOn: $state.showBuddy)
            PageToggle("Follow mouse when idle", isOn: $state.followCursor).disabled(!state.showBuddy)
            PageToggle("Show visual annotations", note: "Arrows, frames and labels Rafi draws over the screen.", isOn: $state.drawingOn)
        }
    }

    static func explains(asksFirst: Bool) -> String {
        asksFirst
            ? "Works on its own, and asks before it sends, deletes, pays or signs in."
            : "Does not ask before it sends, deletes, pays or signs in. Forbidden actions stay blocked."
    }
}
