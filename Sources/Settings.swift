import AppKit
import ServiceManagement
import SwiftUI

enum Prefs {
    static let d = UserDefaults.standard
    static func register() {
        d.register(defaults: ["topBar": false, "onTop": false, "dock": true, "sound": true, "width": 220.0,
                             "autoReturn": true, "awayReturn": false, "remote": false, "lockdown": true])
    }
    static var topBar: Bool { d.bool(forKey: "topBar") }
    static var onTop: Bool { d.bool(forKey: "onTop") }
    static var dock: Bool { d.bool(forKey: "dock") }
    static var sound: Bool { d.bool(forKey: "sound") }
    static var autoReturn: Bool { d.bool(forKey: "autoReturn") }
    static var awayReturn: Bool { d.bool(forKey: "awayReturn") }
    static var lockdown: Bool { d.bool(forKey: "lockdown") }
    static var remote: Bool { d.bool(forKey: "remote") }
    static var width: CGFloat { min(400, max(120, d.double(forKey: "width"))) }
}

final class LiveState: ObservableObject { @Published var off = false; @Published var blocked = false }

struct SettingsView: View {
    @ObservedObject var live: LiveState
    @ObservedObject var remote: Remote
    let turnOff: (Double?) -> Void, turnOn: () -> Void
    @AppStorage("topBar") private var topBar = false
    @AppStorage("onTop") private var onTop = false
    @AppStorage("dock") private var dock = true
    @AppStorage("sound") private var sound = true
    @AppStorage("width") private var width = 220.0
    @AppStorage("autoReturn") private var autoReturn = true
    @AppStorage("awayReturn") private var awayReturn = false
    @AppStorage("lockdown") private var lockdown = true
    @AppStorage("remote") private var remoteOn = false
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginError = false

    var body: some View {
        Form {
            Section {
                if live.blocked {
                    HStack { Text("The internet is blocked: no VPN works"); Spacer(); Button("Unblock") { turnOff(nil) } }
                } else if live.off {
                    HStack { Text("Both VPNs are off"); Spacer(); Button("Turn Back On", action: turnOn) }
                } else {
                    HStack {
                        Text("Turn both off"); Spacer()
                        Button("5 min") { turnOff(5) }; Button("15 min") { turnOff(15) }; Button("Until I flip it") { turnOff(nil) }
                    }
                }
            } footer: { Text("Your real IP address is visible while both are off.").font(.callout).foregroundStyle(.secondary) }
            Section {
                Toggle("Block the internet if both VPNs fail", isOn: $lockdown)
            } header: { Text("Lockdown") } footer: {
                Text(lockdown ? "Nothing gets in or out until Mullvad works again, including the web page. You can unblock it from the menu bar."
                              : "The internet stays on without a VPN, so your real IP address is visible.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Switch") {
                Toggle("Show top bar", isOn: $topBar)
                Toggle("Keep on top of other windows", isOn: $onTop)
                Toggle("Click sound", isOn: $sound)
                Picker("Size", selection: $width) {
                    Text("Small").tag(150.0); Text("Medium").tag(220.0); Text("Large").tag(300.0)
                }.pickerStyle(.segmented)
            }
            Section {
                Toggle("After a drop, once it works again", isOn: $autoReturn)
                Toggle("When I'm away for 10 minutes", isOn: $awayReturn)
            } header: { Text("Go back to Tailscale") } footer: {
                Text("Keeps this Mac reachable over Tailscale.").font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Switch from other devices", isOn: $remoteOn).disabled(!Remote.available)
                    .onChange(of: remoteOn) { on in remote.set(on: on) }
                switch remote.link {
                case .off: EmptyView()
                case .starting: Text("Starting…").foregroundStyle(.secondary)
                case .offline: Text("Not connected").foregroundStyle(.secondary)
                case .signIn(let url): HStack { Text("Add it to your Tailscale"); Spacer(); Link("Sign In…", destination: url) }
                case .online(let name): if let url = URL(string: "http://\(name)") { Link(name, destination: url).textSelection(.enabled) }
                }
            } header: { Text("Web page") } footer: {
                Text(Remote.available ? "Shows this switch on your other Tailscale devices, even while Mullvad is on. Other Macs with this turned on appear on the same page."
                                      : "Install Go and build Flipside again to use this.").font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { login }, set: setLogin))
                Toggle("Show in Dock", isOn: $dock)
            } header: { Text("App") } footer: {
                Text(loginError ? "macOS wouldn't change that. Try System Settings → General → Login Items."
                                : "Automatic switching only works while Flipside is running.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).frame(width: 380, height: min(680, (NSScreen.main?.visibleFrame.height ?? 740) - 60))   // scrolls
    }
    private func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; loginError = false }
        catch { log("login item: \(error)"); loginError = true }
        login = SMAppService.mainApp.status == .enabled
    }
}
