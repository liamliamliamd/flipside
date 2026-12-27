import Foundation

enum Side: String {
    case mullvad, tailscale
    var other: Side { self == .mullvad ? .tailscale : .mullvad }
    var name: String { self == .mullvad ? "Mullvad" : "Tailscale" }
}

enum Route { case physical, tailscale, tunnel, none }

/// Everything the switching logic needs from the outside world.
protocol Machine: AnyObject {
    var now: Double { get }                 // seconds, not counting sleep
    var idle: Double { get }                // seconds since someone used the Mac
    var interrupted: Bool { get }           // the user asked for something else
    func sleep(_ seconds: Double)
    func tailscale(_ args: [String], timeout: Double) -> Data?
    func mullvad(_ args: [String], timeout: Double) -> Data?
    func openTailscale()
    func route() -> Route
    func hasNetwork() -> Bool               // Wi-Fi or cable, underneath the VPNs
    func leavesThroughMullvad() -> Bool?    // nil: no answer
    func reachesInternet() -> Bool
    func hold(_ on: Bool)                   // tells the watchdog that blocking is on purpose
    func log(_ line: String)
}

/// Decides which VPN should be on, and moves between them. Not thread safe: Engine calls it from one queue.
final class Switcher {
    private let m: Machine
    private let store: UserDefaults
    var show: (Side?) -> Void = { _ in }    // nil: both off
    var failed: () -> Void = {}
    var moving: (Bool) -> Void = { _ in }   // a switch is under way
    var lockdown: () -> Bool = { false }    // block the internet if neither side works
    var blocked: (Bool) -> Void = { _ in }
    var autoReturn: () -> Bool = { true }
    var awayReturn: () -> Bool = { true }
    /// Minutes to wait before trying Tailscale again, by number of recent failures.
    var returnDelays: [Double] = [2, 5, 15, 30]

    private(set) var side: Side = .tailscale
    private(set) var paused = false
    private(set) var stranded = false       // neither side worked, so both are off
    private(set) var blocking = false { didSet { if blocking != oldValue { m.hold(blocking); blocked(blocking) } } }
    private var started = false
    private var online = true
    private var graceUntil = 0.0
    private var badSince: Double?
    private var nudged = false
    private var lastProbe = -1000.0, misses = 0
    private var retryAt = 0.0, checkOffAt = 0.0
    private var returnAt: Double?, awayAfter = 0.0, returnTries = 0, tailscaleSince = -Double.infinity

    init(_ machine: Machine, store: UserDefaults) { m = machine; self.store = store }

    // MARK: Reading state

    private enum Health { case ok, wobbling(String, Double), down(String) }   // wobbling: reason, seconds to allow

    private func json(_ d: Data?) -> [String: Any]? {
        d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    private func mullvadState() -> String? { json(m.mullvad(["status", "--json"], timeout: 4))?["state"] as? String }

    private func health(_ s: Side) -> Health {
        if s == .mullvad {
            switch mullvadState() {
            case "connected": return .ok
            case "disconnected": return .down("Mullvad is off")
            case let state: return .wobbling("Mullvad: \(state ?? "no answer")", 15)
            }
        }
        guard let j = json(m.tailscale(["status", "--json", "--peers=false"], timeout: 4)) else { return .wobbling("Tailscale: no answer", 8) }
        let state = j["BackendState"] as? String ?? "unknown"
        if state == "Starting" || state == "NoState" { return .wobbling("Tailscale: \(state)", 8) }
        guard state == "Running" else { return .down("Tailscale: \(state)") }
        guard let node = j["ExitNodeStatus"] as? [String: Any] else { return .down("Tailscale has no exit node") }
        if let ip = (node["TailscaleIPs"] as? [String])?.first?.split(separator: "/").first { store.set(String(ip), forKey: "exitNode") }
        guard m.route() == .tailscale else { return .wobbling("traffic isn't using Tailscale", 1.5) }
        return node["Online"] as? Bool == true ? .ok : .wobbling("exit node offline", 8)
    }
    private func isOK(_ s: Side) -> Bool { if case .ok = health(s) { return true }; return false }

    private func routeFits(_ s: Side) -> Bool { m.route() == (s == .tailscale ? .tailscale : .tunnel) }

    /// Is real traffic going out privately? nil: nothing gets through at all.
    private func isPrivate(_ s: Side) -> Bool? {
        if let answer = m.leavesThroughMullvad() { return answer && routeFits(s) }
        // The checking site may just be down, so don't blame the VPN if the rest of the internet works.
        return m.reachesInternet() ? routeFits(s) : nil
    }

    // MARK: Switching

    private func wait(_ seconds: Double, _ test: () -> Bool) -> Bool {
        let end = m.now + seconds
        while !m.interrupted {
            if test() { return true }
            if m.now >= end { return false }
            m.sleep(0.15)
        }
        return false
    }

    /// Waits until traffic has gone straight to Wi-Fi or cable for `steady` seconds.
    private func settled(_ steady: Double, within limit: Double) -> Bool {
        var since: Double?
        return wait(limit) {
            guard m.route() == .physical else { since = nil; return false }
            if since == nil { since = m.now }
            return m.now - since! >= steady
        }
    }

    // One VPN is fully off before the other starts. Together they fight over routes: Tailscale's service
    // stalls while Mullvad blocks it, and Mullvad decides the Mac is offline while Tailscale changes routes.
    private func go(_ to: Side) -> Bool {
        m.log("switching to \(to.name)")
        let began = m.now
        let ok = to == .mullvad ? goMullvad() : goTailscale()
        m.log(String(format: ok ? "now on \(to.name) (%.1fs)" : m.interrupted ? "switch cancelled (%.1fs)" : "\(to.name) didn't work (%.1fs)", m.now - began))
        if ok {
            side = to; stranded = false; blocking = false; store.set(to.rawValue, forKey: "side")
            if to == .tailscale { tailscaleSince = m.now }
        }
        badSince = nil; misses = 0; lastProbe = m.now; graceUntil = m.now + 2
        return ok
    }

    private func goMullvad() -> Bool {
        for _ in 0..<2 where !m.interrupted {
            _ = m.tailscale(["down", "--accept-risk=all"], timeout: 6)
            if wait(3, { m.route() != .tailscale }) { break }
        }
        guard !m.interrupted else { return false }
        // Mullvad often needs a second try here, but it blocks traffic meanwhile, so start it early.
        _ = settled(0.4, within: 4)
        _ = m.mullvad(["connect"], timeout: 5)
        for attempt in 0..<3 where !m.interrupted {
            if wait(8, { isOK(.mullvad) }) { break }
            if attempt < 2 { m.log("asking Mullvad to reconnect"); _ = m.mullvad(["reconnect"], timeout: 5) }
        }
        return wait(10) { isOK(.mullvad) && isPrivate(.mullvad) == true }
    }

    private func goTailscale() -> Bool {
        guard let node = store.string(forKey: "exitNode") else { m.log("choose a Tailscale location first"); return false }
        // Traffic is exposed from here until Tailscale is up. In lockdown, don't start if it isn't even answering.
        let strict = lockdown()
        if strict, m.tailscale(["status", "--json", "--peers=false"], timeout: 4) == nil { m.log("Tailscale doesn't answer"); return false }
        _ = m.mullvad(["disconnect"], timeout: 5)
        _ = m.mullvad(["lockdown-mode", "set", "off"], timeout: 5)
        guard wait(8, { mullvadState() == "disconnected" }) else { return false }
        // Mullvad goes on tidying routes after it says "disconnected", and removes Tailscale's if it appears too soon.
        _ = settled(1.2, within: 10)
        for attempt in 0..<2 where !m.interrupted {
            if m.tailscale(["set", "--exit-node=\(node)"], timeout: 8) == nil, !m.interrupted {
                if strict { return false }
                m.openTailscale(); m.sleep(3)
                _ = m.tailscale(["set", "--exit-node=\(node)"], timeout: 8)
            }
            guard !m.interrupted else { return false }
            _ = m.tailscale(["up"], timeout: 8)     // no flags: with any, it wants every setting repeated
            if wait(6, { m.route() == .tailscale }) {
                if wait(6, { isPrivate(.tailscale) == true }) { return true }
                // It can hold on to a network interface that is gone. This makes it look again.
                if !m.interrupted {
                    m.log("no traffic yet, resetting Tailscale's connection")
                    _ = m.tailscale(["debug", "rebind"], timeout: 4)
                    if wait(6, { isPrivate(.tailscale) == true }) { return true }
                }
            } else if strict { return false }
            // The tunnel can come up without passing traffic. Restarting it is what fixes that.
            if attempt == 0, !m.interrupted {
                m.log("restarting Tailscale")
                _ = m.tailscale(["down", "--accept-risk=all"], timeout: 6); _ = settled(1, within: 5)
            }
        }
        return false
    }

    /// Turns both off and makes sure the Mac really has its internet back.
    private func turnBothOff() {
        _ = m.mullvad(["disconnect"], timeout: 5)
        _ = m.mullvad(["lockdown-mode", "set", "off"], timeout: 5)
        // Keeps Tailscale itself running if possible, so the Mac stays reachable.
        if m.tailscale(["set", "--exit-node="], timeout: 8) == nil || m.route() == .tailscale {
            _ = m.tailscale(["down", "--accept-risk=all"], timeout: 8)
        }
        checkOffAt = m.now + 5
    }

    /// Tries `to`, then the other side. If neither works, turns both off.
    private func move(to: Side) {
        moving(true); defer { moving(false) }
        show(to)
        if go(to) || m.interrupted { return }
        failed(); show(to.other)
        if go(to.other) || m.interrupted { return }
        stranded = true
        if lockdown() { block() } else { release() }
    }

    private func release() {
        m.log("neither side works, turning both off")
        retryAt = m.now + 120
        turnBothOff(); blocking = false; show(nil)
    }

    /// Lockdown. Mullvad blocks all traffic while it tries to connect, so leave it trying. Unlike its own
    /// lockdown mode, this doesn't outlast a restart, so nobody ends up locked out without Flipside.
    private func block() {
        m.log("neither side works, blocking the internet")
        side = .mullvad; blocking = true; show(.mullvad)
        _ = m.tailscale(["down", "--accept-risk=all"], timeout: 6)
        _ = m.mullvad(["connect"], timeout: 5)
        retryAt = m.now + 30
    }

    /// Only Mullvad is retried: trying Tailscale would mean unblocking first.
    private func watchBlock() {
        m.hold(true)
        let state = mullvadState()
        if state == "connected", isPrivate(.mullvad) == true {
            m.log("Mullvad works again, unblocked")
            stranded = false; blocking = false; badSince = nil; misses = 0; lastProbe = m.now
            store.set(Side.mullvad.rawValue, forKey: "side"); show(.mullvad); returnTries += 1; scheduleReturn()
        } else if state == "disconnected" {
            _ = m.tailscale(["down", "--accept-risk=all"], timeout: 6)
            _ = m.mullvad(["connect"], timeout: 5)
        } else if m.now >= retryAt {
            retryAt = m.now + 30; _ = m.mullvad(["reconnect"], timeout: 5)
        }
    }

    // MARK: Requests

    func flip(to: Side) {
        let already = started && !paused && !stranded && side == to && isOK(to)
        started = true; clearPause()
        returnAt = nil; returnTries = 0; awayAfter = m.now + 600
        if already { show(to); moving(false) } else { move(to: to) }
    }

    func bothOff(minutes: Double?) {
        m.log("both off " + (minutes.map { "for \(Int($0)) minutes" } ?? "until flipped"))
        started = true; paused = true; stranded = false
        store.set(true, forKey: "off")
        store.set(minutes.map { Date().timeIntervalSince1970 + $0 * 60 }, forKey: "offUntil")
        turnBothOff(); blocking = false; moving(false)
    }
    private func clearPause() {
        paused = false; store.removeObject(forKey: "off"); store.removeObject(forKey: "offUntil")
    }

    func choose(node: String) {
        store.set(node, forKey: "exitNode")
        guard started, !paused, !stranded, side == .tailscale else { return }    // used at the next switch
        _ = m.tailscale(["set", "--exit-node=\(node)"], timeout: 10)
        graceUntil = m.now + 3; misses = 0; lastProbe = m.now - 12
    }

    /// After waking, networks need a moment.
    func settle(_ seconds: Double) { graceUntil = m.now + seconds; badSince = nil; misses = 0 }

    // MARK: Watching, once a second

    func tick() {
        guard m.hasNetwork() else { online = false; badSince = nil; misses = 0; return }
        if !online { online = true; settle(6); retryAt = min(retryAt, m.now + 6) }
        guard m.now >= graceUntil else { return }
        if !started { return begin() }
        if stranded, !paused, blocking != lockdown() { return lockdown() ? block() : release() }
        if blocking { return watchBlock() }
        if paused || stranded {
            if m.now >= checkOffAt {
                checkOffAt = m.now + 10
                if !m.reachesInternet() { m.log("still no internet with both off, trying again"); turnBothOff() }
            }
            if paused {
                guard let until = store.object(forKey: "offUntil") as? Double, Date().timeIntervalSince1970 >= until else { return }
                m.log("time is up, turning the VPN back on"); clearPause(); move(to: side)
            } else if m.now >= retryAt { move(to: .tailscale) }
            return
        }
        switch health(side) {
        case .down(let why): drop(why)
        case .wobbling(let why, let limit):
            if badSince == nil { badSince = m.now; nudged = false; m.log("unsteady: \(why)") }
            let bad = m.now - badSince!
            // Mullvad's error state blocks traffic and doesn't always clear by itself.
            if side == .mullvad, !nudged, bad > 3 { nudged = true; _ = m.mullvad(["reconnect"], timeout: 5) }
            if bad >= limit { if isPrivate(side) == true { badSince = m.now } else { drop(why) } }
        case .ok:
            badSince = nil
            if m.now - lastProbe >= (misses > 0 ? 2 : 15) {
                let answer = isPrivate(side); lastProbe = m.now
                misses = answer == true ? 0 : misses + 1
                if misses >= (answer == false ? 2 : 3) { return drop(answer == false ? "traffic isn't private" : "no traffic gets through") }
            }
            if side == .mullvad, misses == 0 { considerReturn() }
        }
    }

    private func begin() {
        started = true; awayAfter = m.now + 600
        side = Side(rawValue: store.string(forKey: "side") ?? "") ?? .tailscale
        if store.bool(forKey: "off") { paused = true; show(nil); m.log("started with both off"); return }
        for s in [Side.mullvad, .tailscale] where isOK(s) {
            side = s; show(s); m.log("started on \(s.name)")
            if s == .mullvad { _ = m.tailscale(["down", "--accept-risk=all"], timeout: 6) }     // it may be on too, after setup
            return
        }
        move(to: side)
    }

    private func drop(_ why: String) {
        m.log("\(side.name) dropped: \(why)")
        let from = side
        if from == .tailscale {
            // Back off if it keeps dropping soon after coming back.
            returnTries = m.now - tailscaleSince < 600 ? returnTries + 1 : 0
            awayAfter = m.now + 1800
        }
        move(to: from.other)
        if from == .tailscale, side == .mullvad, !stranded { scheduleReturn() }
    }

    private func scheduleReturn() { returnAt = m.now + returnDelays[min(returnTries, returnDelays.count - 1)] * 60 }

    private func considerReturn() {
        let due = autoReturn() && returnAt.map { m.now >= $0 } == true
        let away = awayReturn() && m.idle > 600 && m.now >= awayAfter
        guard due || away else { return }
        m.log(due ? "trying Tailscale again" : "nobody at the Mac, going back to Tailscale")
        move(to: .tailscale)
        if stranded { return }
        if side == .tailscale { returnAt = nil } else { returnTries += 1; awayAfter = m.now + 1800; scheduleReturn() }
    }
}
