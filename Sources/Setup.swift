import CoreImage.CIFilterBuiltins
import SwiftUI

/// What is ready on this Mac.
struct SetupFacts: Equatable {
    var mullvadInstalled = false, mullvadSignedIn = false, mullvadHasTime = true
    var mullvadOn = false
    var tailscaleInstalled = false, tailscaleOn = false
    var hasCities = false, hasLocation = false
    var tailRemoteInstalled = false, tailRemoteReady = false
}

enum SetupStep: Int, CaseIterable { case mullvad, tailscale, location, tailRemote, phone }

/// Works through the steps by itself: each one is checked every two seconds until it is ready.
final class SetupModel: ObservableObject {
    @Published var facts = SetupFacts()
    @Published var link = Remote.Link.off
    @Published var skipped: Set<SetupStep> = []
    @Published var places: [Engine.Place] = []
    @Published var chosen = ""      // a Place's ip
    @Published var finished = false
    @Published var reconnecting = false

    func isDone(_ s: SetupStep) -> Bool {
        if skipped.contains(s) { return true }
        switch s {
        case .mullvad: return facts.mullvadSignedIn && facts.mullvadHasTime
        case .tailscale: return facts.tailscaleOn
        case .location: return facts.hasCities && facts.hasLocation
        case .tailRemote: return facts.tailRemoteReady
        case .phone: if case .online = link { return true }; return !Remote.available
        }
    }
    var current: SetupStep? { SetupStep.allCases.first { !isDone($0) } }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    let choose: (String) -> Void, pauseMullvad: () -> Void, reconnect: () -> Void
    @State private var frame = 3

    private static let photos: [NSImage] = (0...7).compactMap { Bundle.main.url(forResource: "f\($0)", withExtension: "png").flatMap(NSImage.init(contentsOf:)) }

    var body: some View {
        HStack(spacing: 28) {
            if Self.photos.count == 8 { Image(nsImage: Self.photos[frame]).resizable().aspectRatio(contentMode: .fit).frame(width: 170).shadow(radius: 8, y: 4) }
            VStack(alignment: .leading, spacing: 0) {
                if model.finished { ready } else { steps }
            }.frame(width: 350, height: 370, alignment: .topLeading)
        }
        .padding(28)
        .onAppear { if model.finished { frame = 7 } }
        .onChange(of: model.finished) { done in if done { flip() } }
    }

    // MARK: Steps

    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up Flipside").font(.title2.bold())
            Text("It continues by itself as each step is ready.").foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(SetupStep.allCases, id: \.self) { row($0) }
        }
    }

    private func row(_ s: SetupStep) -> some View {
        let done = model.isDone(s), active = model.current == s
        return HStack(alignment: .top, spacing: 10) {
            Group {
                if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                else if active { ProgressView().controlSize(.small) }
                else { Image(systemName: "circle").foregroundStyle(.tertiary) }
            }.frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 6) {
                Text(title(s)).fontWeight(active ? .semibold : .regular).foregroundStyle(done || active ? .primary : .secondary)
                if active { help(s) }
                else if s == .location, done, !model.places.isEmpty { picker }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(done ? "Done" : active ? "In progress" : "Waiting")
    }

    private func title(_ s: SetupStep) -> String {
        switch s {
        case .mullvad: return "Mullvad VPN"
        case .tailscale: return "Tailscale"
        case .location: return "Mullvad in Tailscale"
        case .tailRemote: return model.skipped.contains(.tailRemote) ? "TailRemote (skipped)" : "TailRemote"
        case .phone: return model.skipped.contains(.phone) ? "Your phone (skipped)" : "Your phone"
        }
    }

    @ViewBuilder private func help(_ s: SetupStep) -> some View {
        let f = model.facts
        switch s {
        case .mullvad:
            if !f.mullvadInstalled { ask("Install the Mullvad VPN app.", "Get Mullvad", "https://mullvad.net/download/vpn/macos") }
            else if !f.mullvadSignedIn { ask("Open it and sign in to your account.", "Open Mullvad", app: "Mullvad VPN") }
            else { ask("Your Mullvad account has no time left.", "Add Time", "https://mullvad.net/account") }
        case .tailscale:
            if !f.tailscaleInstalled { ask("Install Tailscale.", "Get Tailscale", "https://tailscale.com/download/mac") }
            else if f.mullvadOn {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tailscale can't connect while Mullvad is on. Pause Mullvad to sign in. Your real IP address is visible until Tailscale is ready, then Flipside hides it again.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Pause Mullvad", action: pauseMullvad).keyboardShortcut(.defaultAction)
                }
            }
            else { ask("Sign in and turn it on. It doesn't have to stay on after this.", "Open Tailscale", app: "Tailscale") }
        case .location:
            if model.reconnecting { Text("Reconnecting Tailscale…").foregroundStyle(.secondary) }
            else if !f.hasCities {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Turn on the Mullvad add-on for this Mac in Tailscale.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Show Me How") { NSWorkspace.shared.open(URL(string: "https://tailscale.com/kb/1258/mullvad-exit-nodes")!) }.keyboardShortcut(.defaultAction)
                        Button("I Turned It On", action: reconnect)
                    }
                }
            }
            else { Text("Choose a city.").foregroundStyle(.secondary); picker }
        case .tailRemote:
            if !f.tailRemoteInstalled { ask("Install it to control this Mac from your phone.", "Get TailRemote", "https://tailremote.com", skip: s) }
            else { ask("Open it and finish its setup.", "Open TailRemote", app: "TailRemote", skip: s) }
        case .phone:
            if case .signIn(let url) = model.link { ask("Add the switch to your Tailscale, so your phone can open it.", "Sign In…", url.absoluteString, skip: s) }
            else { Text("Connecting…").foregroundStyle(.secondary) }
        }
    }

    private func ask(_ text: String, _ button: String, _ url: String = "", app: String? = nil, skip: SetupStep? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(button) {
                    if let app { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/\(app).app")) }
                    else if let u = URL(string: url) { NSWorkspace.shared.open(u) }
                }.keyboardShortcut(.defaultAction)
                if let skip { Button("Skip") { model.skipped.insert(skip) } }
            }
        }
    }

    private var picker: some View {
        Picker("City", selection: Binding(get: { model.chosen }, set: { model.chosen = $0; choose($0) })) {
            if model.chosen.isEmpty { Text("Choose…").tag("") }
            ForEach(model.places, id: \.ip) { Text("\($0.city), \($0.country)").tag($0.ip) }
        }.labelsHidden().frame(width: 230)
    }

    // MARK: Ready

    private var ready: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("You're ready").font(.title2.bold())
            if case .online(let name) = model.link, let code = Self.code("http://\(name)") {
                Text("Scan this with your phone. Tailscale has to be on there.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Image(nsImage: code).interpolation(.none).resizable().frame(width: 176, height: 176).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Code for http://\(name)")
                Text("Or open **http://\(name.split(separator: ".").first.map(String.init) ?? name)**").textSelection(.enabled)
            } else {
                Text("Flipside is in your menu bar. To flip it from your phone, turn on the web page in Settings.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack { Spacer(); Button("Done") { NSApp.keyWindow?.close() }.keyboardShortcut(.defaultAction) }
        }
    }

    private func flip() {
        guard frame < 7 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { frame += 1; flip() }
    }

    private static func code(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(text.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)), let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: out.extent.size)
    }
}
