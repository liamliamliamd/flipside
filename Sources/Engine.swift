import Foundation

/// Runs the Switcher on its own queue and connects it to the app.
final class Engine {
    private let q = DispatchQueue(label: "flipside.engine")
    private let mac = Mac()
    private lazy var switcher = Switcher(mac, store: .standard)
    private var timer: DispatchSourceTimer?
    private var listener: Process?
    private var asleep = false
    private var requests = 0
    /// Called on the main thread. nil means both are off.
    var onChange: (Side?) -> Void = { _ in }
    var onFail: () -> Void = {}
    var onBlocked: (Bool) -> Void = { _ in }
    var onMoving: (Bool) -> Void = { _ in }

    /// What the user still has to install, if anything.
    var missing: String? { mac.ts.isEmpty ? "Tailscale" : mac.mv.isEmpty ? "Mullvad VPN" : nil }

    /// Looks without changing anything. An exit node already in use counts as the chosen location.
    func checkSetup(_ done: @escaping (SetupState) -> Void) {
        DispatchQueue.global().async {
            var s = SetupState()
            let status = self.mac.tailscale(["status", "--json", "--peers=false"], timeout: 5).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            s.tailscale = status?["BackendState"] as? String == "Running"
            if let ip = ((status?["ExitNodeStatus"] as? [String: Any])?["TailscaleIPs"] as? [String])?.first?.split(separator: "/").first {
                UserDefaults.standard.set(String(ip), forKey: "exitNode")
            }
            s.location = UserDefaults.standard.string(forKey: "exitNode") != nil
            let account = self.mac.mullvad(["account", "get"], timeout: 5).map { String(decoding: $0, as: UTF8.self) } ?? ""
            s.mullvad = account.contains("Mullvad account:")
            DispatchQueue.main.async { done(s) }
        }
    }

    func start() {
        mac.hold(false); startWatchdog()
        switcher.show = { s in DispatchQueue.main.async { self.onChange(s) } }
        switcher.failed = { DispatchQueue.main.async { self.onFail() } }
        switcher.moving = { on in DispatchQueue.main.async { self.onMoving(on) } }
        switcher.blocked = { on in DispatchQueue.main.async { self.onBlocked(on) } }
        switcher.lockdown = { Prefs.lockdown }
        switcher.autoReturn = { Prefs.autoReturn }
        switcher.awayReturn = { Prefs.awayReturn }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
        q.async { self.listen() }
    }
    private func tick() { if !asleep, !mac.interrupted { switcher.tick() } }

    /// Only the newest request counts. It also cancels a switch that is under way.
    private func request(_ work: @escaping () -> Void) {
        requests += 1; let mine = requests; mac.interrupted = true
        q.async {
            guard DispatchQueue.main.sync(execute: { self.requests == mine }) else { return }
            self.mac.interrupted = false; work()
        }
    }
    func flip(to s: Side) { request { self.switcher.flip(to: s) } }
    func bothOff(minutes: Double?) { onChange(nil); request { self.switcher.bothOff(minutes: minutes) } }
    func use(_ p: Place) { q.async { Flipside.log("location: \(p.city), \(p.country)"); self.switcher.choose(node: p.ip) } }
    func willSleep() { q.async { self.asleep = true } }
    func woke() { q.async { self.asleep = false; self.switcher.settle(10) } }
    func quit() { listener?.terminationHandler = nil; listener?.terminate()
        // Nothing would be left to unblock the internet.
        if mac.holding { _ = mac.mullvad(["disconnect"], timeout: 4); mac.hold(false) }
        Flipside.log("quit")
    }

    /// A separate process that steps in if Mullvad gets stuck blocking all traffic.
    private func startWatchdog() {
        guard let script = Bundle.main.path(forResource: "watchdog", ofType: "sh") else { return Flipside.log("no watchdog script") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script, String(ProcessInfo.processInfo.processIdentifier), mac.mv, Mac.holdFile.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { Flipside.log("watchdog: \(error)") }
    }

    /// Mullvad announces changes, so react at once instead of at the next tick.
    private func listen() {
        let p = Process(), out = Pipe()
        let again = { [weak self] in _ = self?.q.asyncAfter(deadline: .now() + 5) { self?.listen() } }
        p.executableURL = URL(fileURLWithPath: mac.mv); p.arguments = ["status", "listen"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            if h.availableData.isEmpty { h.readabilityHandler = nil } else { self?.q.async { self?.tick() } }
        }
        p.terminationHandler = { _ in again() }
        do { try p.run(); listener = p } catch { again() }
    }

    /// This Mac's name in Tailscale.
    func tailscaleName() -> String? {
        let status = mac.tailscale(["status", "--json", "--peers=false"], timeout: 5).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return ((status?["Self"] as? [String: Any])?["DNSName"] as? String)?.split(separator: ".").first.map(String.init)
    }

    /// Where TailRemote answers, if it is running: it shares itself through Tailscale on port 7443.
    func tailRemote() -> String? {
        guard mac.isRunning("TailRemote") else { return nil }
        let serve = mac.tailscale(["serve", "status", "--json"], timeout: 5).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (serve?["Web"] as? [String: Any])?.keys.first { $0.hasSuffix(":7443") }.map { "https://" + $0 }
    }

    // MARK: Locations

    struct Place { let country: String, city: String, ip: String }
    /// One Mullvad server per city, from Tailscale's own list, and the city in use.
    func places(_ done: @escaping ([Place], String?) -> Void) {
        DispatchQueue.global().async {
            let status = self.mac.tailscale(["status", "--json"], timeout: 8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let peers = status?["Peer"] as? [String: [String: Any]] ?? [:], chosen = UserDefaults.standard.string(forKey: "exitNode")
            var best: [String: (Int, Place)] = [:], current: String?
            for p in peers.values where p["ExitNodeOption"] as? Bool == true {
                guard let l = p["Location"] as? [String: Any], let country = l["Country"] as? String, let city = l["City"] as? String,
                      let ip = (p["TailscaleIPs"] as? [String])?.first else { continue }
                let priority = l["Priority"] as? Int ?? 0, key = country + "/" + city
                if ip == chosen { current = key }
                if best[key].map({ priority > $0.0 }) ?? true { best[key] = (priority, Place(country: country, city: city, ip: ip)) }
            }
            let list = best.values.map(\.1).sorted { ($0.country, $0.city) < ($1.country, $1.city) }
            DispatchQueue.main.async { done(list, current) }
        }
    }
}
