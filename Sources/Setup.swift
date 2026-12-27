import SwiftUI

/// What still has to be done before Flipside may touch either VPN.
struct SetupState: Equatable {
    var tailscale = false, mullvad = false, location = false
    var ready: Bool { tailscale && mullvad && location }
}

/// Shown the first time, until both VPNs are signed in and a location is chosen.
final class SetupModel: ObservableObject {
    @Published var state = SetupState()
    @Published var places: [Engine.Place] = []
    @Published var chosen = ""      // a Place's ip
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    let open: (String) -> Void, choose: (String) -> Void, start: () -> Void

    var body: some View {
        Form {
            Section {
                row("Tailscale is signed in and on", model.state.tailscale) { Button("Open Tailscale") { open("Tailscale") } }
                row("Mullvad VPN is signed in", model.state.mullvad) { Button("Open Mullvad") { open("Mullvad VPN") } }
                if model.state.tailscale, !model.places.isEmpty {
                    HStack {
                        mark(model.state.location)
                        Picker("Tailscale location", selection: Binding(get: { model.chosen }, set: { model.chosen = $0; choose($0) })) {
                            Text("Choose…").tag("")
                            ForEach(model.places, id: \.ip) { Text("\($0.city), \($0.country)").tag($0.ip) }
                        }
                    }
                } else { row("Tailscale location", false) { EmptyView() } }
            } header: { Text("Before you start") } footer: {
                Text(model.state.tailscale && model.places.isEmpty
                     ? "Tailscale has no Mullvad locations on this Mac. Turn on the Mullvad add-on for it in Tailscale's admin page."
                     : "Flipside won't change your connection until you click Start.").font(.callout).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("Start Flipside", action: start).keyboardShortcut(.defaultAction).disabled(!model.state.ready) }
        }
        .formStyle(.grouped).frame(width: 440, height: 290)
    }
    private func mark(_ done: Bool) -> some View {
        Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : .secondary)
            .accessibilityLabel(done ? "Done" : "Not done")
    }
    private func row<B: View>(_ text: String, _ done: Bool, @ViewBuilder _ button: () -> B) -> some View {
        HStack { mark(done); Text(text); Spacer(); if !done { button() } }
    }
}
