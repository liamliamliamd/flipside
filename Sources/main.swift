import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Borderless windows refuse keyboard focus unless told otherwise.
final class PlateWindow: NSWindow { override var canBecomeKey: Bool { true } }

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let engine = Engine()
    private var window: PlateWindow!, view: PlateView!, settings: NSWindow?, setupWindow: NSWindow?
    private let setup = SetupModel()
    private var setupTimer: Timer?, running = false, busy = false
    private var linkWatch: AnyCancellable?, skipWatch: AnyCancellable?
    private var status: NSStatusItem!
    private var side: Side?
    private let live = LiveState(), remote = Remote()
    private var moving = false { didSet { remote.send(side, moving: moving) } }

    func applicationDidFinishLaunching(_ n: Notification) {
        Prefs.register()
        view = PlateView(frame: NSRect(x: 0, y: 0, width: 220, height: 355))
        window = PlateWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view; window.title = "Flipside"
        window.hasShadow = true; window.center()
        applyPrefs()
        window.setFrameAutosaveName("plate"); applyPrefs()   // restores the position, then the size

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.menu = menu(); view.menu = menu()
        let bar = NSMenu(), item = NSMenuItem(); item.submenu = menu(); bar.addItem(item); NSApp.mainMenu = bar

        status.button?.image = icons[7]
        view.onFrame = { [weak self] in self?.status.button?.image = self?.icons[$0] }
        engine.onChange = { [weak self] in self?.show($0) }
        engine.onFail = { NSSound.beep() }
        view.onFlip = { [weak self] in
            guard let self else { return }
            guard self.running else { self.view.set(self.side); return self.openSetup() }
            self.show($0); self.moving = true; self.engine.flip(to: $0)
        }
        engine.onMoving = { [weak self] in self?.moving = $0 }
        engine.onBlocked = { [weak self] in self?.live.blocked = $0; self?.show(self?.side) }
        remote.tailRemote = { [engine] in engine.tailRemote() }
        remote.name = { [engine] in engine.tailscaleName() }
        remote.onFlip = { [weak self] in self?.view.onFlip($0) }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.applyPrefs() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.engine.willSleep() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.engine.woke() }
        show(.tailscale); showSwitch()
        begin()
    }

    // MARK: Setup

    /// Starts switching, or shows what is missing first. A Mac that isn't set up must be left alone:
    /// Flipside would take it for a drop, and block the internet.
    private func begin() {
        let known = Prefs.d.bool(forKey: "setUp") || Prefs.d.string(forKey: "side") != nil && Prefs.d.string(forKey: "exitNode") != nil
        if known, engine.hasBoth { run() } else { openSetup() }
    }
    private func run() {
        guard !running else { return }
        running = true; Prefs.d.set(true, forKey: "setUp")
        engine.start(); remote.set(on: Prefs.remote)
    }
    private func openSetup() {
        if setupWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: setup, choose: { [weak self] ip in self?.choose(ip) }, pauseMullvad: { [weak self] in
                log("setup: pausing Mullvad"); self?.engine.pauseMullvad()
            }, reconnect: { [weak self] in self?.reconnect() })))
            w.styleMask = [.titled, .closable]; w.title = "Flipside"; w.isReleasedWhenClosed = false; w.center(); setupWindow = w
            linkWatch = remote.$link.receive(on: RunLoop.main).sink { [weak self] in self?.setup.link = $0; self?.advance() }
            skipWatch = setup.$skipped.receive(on: RunLoop.main).sink { [weak self] _ in self?.advance() }
        }
        setup.finished = running
        if !running, setupTimer == nil {
            log("waiting for setup"); checkSetup()
            setupTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkSetup() }
        }
        NSApp.activate(ignoringOtherApps: true); setupWindow?.makeKeyAndOrderFront(nil)
    }
    private func reconnect() {
        guard !running, !setup.reconnecting else { return }
        log("setup: reconnecting Tailscale"); setup.reconnecting = true
        engine.reconnect { [weak self] in self?.setup.reconnecting = false; self?.checkSetup() }
    }
    private func choose(_ ip: String) {
        guard let p = setup.places.first(where: { $0.ip == ip }) else { return }
        Prefs.d.set(ip, forKey: "exitNode"); setup.facts.hasLocation = true
        if running { engine.use(p) }
        advance()
    }
    private var checking: Bool { setupTimer != nil }
    private func checkSetup() {
        guard !busy, !setup.reconnecting else { return }     // Tailscale is off for a moment then
        busy = true
        engine.checkSetup { [weak self] f in
            guard let self else { return }
            self.busy = false
            guard !self.running else { return }
            if self.setup.facts != f { self.setup.facts = f; log("setup: \(self.setup.current.map { "\($0)" } ?? "all ready")") }
            if f.hasCities, self.setup.places.isEmpty {
                self.engine.places { list, current in
                    self.setup.places = list
                    self.setup.chosen = list.first { $0.country + "/" + $0.city == current }?.ip ?? ""
                }
            }
            self.advance()
        }
    }
    /// Goes on by itself once the next step is ready.
    private func advance() {
        guard checking, !running else { return }
        if setup.isDone(.mullvad), setup.isDone(.tailscale), setup.isDone(.location), !setup.skipped.contains(.phone), Remote.available, !Prefs.remote {
            Prefs.d.set(true, forKey: "remote"); remote.set(on: true)       // doesn't touch the VPNs
        }
        if setup.skipped.contains(.phone), Prefs.remote { Prefs.d.set(false, forKey: "remote"); remote.set(on: false) }
        guard setup.current == nil else { return }
        setupTimer?.invalidate(); setupTimer = nil
        // The page has to come back after a restart. It can be turned off in Settings.
        if Prefs.remote, SMAppService.mainApp.status != .enabled { do { try SMAppService.mainApp.register() } catch { log("login item: \(error)") } }
        run(); setup.finished = true
    }

    private func show(_ s: Side?) {
        side = s; view.set(s); live.off = s == nil; remote.send(s, moving: moving)
        status.button?.toolTip = "Flipside: \(live.blocked ? "internet blocked, no VPN works" : s?.name ?? "both off")"
    }

    /// Menu bar icon: the real lever, in every position it moves through.
    private let icons: [NSImage] = (0...7).map {
        let i = NSImage(contentsOf: Bundle.main.url(forResource: "m\($0)", withExtension: "png")!)!
        i.size = NSSize(width: 8.5, height: 18); return i
    }

    private var applied = ""
    private func applyPrefs() {
        let key = "\(Prefs.topBar) \(Prefs.onTop) \(Prefs.dock) \(Prefs.width)"
        let size = NSSize(width: Prefs.width, height: (Prefs.width * PlateView.aspect).rounded())
        guard key != applied || view.frame.size != size else { return }
        applied = key
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        window.styleMask = Prefs.topBar ? [.titled, .closable, .miniaturizable] : .borderless
        window.isOpaque = Prefs.topBar; window.backgroundColor = Prefs.topBar ? .windowBackgroundColor : .clear
        window.title = "Flipside"; window.level = Prefs.onTop ? .floating : .normal
        window.setContentSize(size); window.setFrameTopLeftPoint(topLeft)
        view.needsDisplay = true; window.invalidateShadow()
        let policy: NSApplication.ActivationPolicy = Prefs.dock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
            if settings?.isVisible == true { NSApp.activate(ignoringOtherApps: true); settings?.makeKeyAndOrderFront(nil) }
        }
    }

    // MARK: Menu

    private func menu() -> NSMenu {
        let m = NSMenu(); m.delegate = self
        func add(_ t: String, _ a: Selector, _ k: String = "") { m.addItem(withTitle: t, action: a, keyEquivalent: k).target = self }
        m.addItem(withTitle: "Internet Blocked: No VPN Works", action: nil, keyEquivalent: "").tag = 99
        add("Unblock Internet", #selector(allOff)); m.addItem(.separator())
        add("Mullvad", #selector(useMullvad)); add("Tailscale", #selector(useTailscale))
        let off = m.addItem(withTitle: "Both Off", action: nil, keyEquivalent: ""), times = NSMenu(); off.submenu = times
        for (title, minutes) in [("For 5 Minutes", 5), ("For 15 Minutes", 15), ("Until I Flip It", 0)] {
            let i = times.addItem(withTitle: title, action: #selector(bothOff), keyEquivalent: ""); i.target = self; i.tag = minutes
        }
        let places = NSMenuItem(title: "Tailscale Location", action: nil, keyEquivalent: ""); places.submenu = NSMenu()
        places.submenu!.delegate = self; m.addItem(.separator()); m.addItem(places)
        m.addItem(.separator()); add("Connect Phone…", #selector(connectPhone)); add("Hide Switch", #selector(toggleSwitch), "w")
        add("Settings…", #selector(openSettings), ",")
        m.addItem(.separator()); add("Quit Flipside", #selector(quit), "q")
        return m
    }
    /// Fills Tailscale Location: countries, then cities.
    private func fillPlaces(_ m: NSMenu) {
        if m.items.isEmpty { m.addItem(withTitle: "Loading…", action: nil, keyEquivalent: "") }
        engine.places { [weak self] list, current in
            guard let self else { return }
            m.removeAllItems()
            if list.isEmpty { m.addItem(withTitle: "No Mullvad locations found in Tailscale", action: nil, keyEquivalent: "") }
            for (country, cities) in Dictionary(grouping: list, by: \.country).sorted(by: { $0.key < $1.key }) {
                let top = m.addItem(withTitle: country, action: nil, keyEquivalent: ""), sub = NSMenu(); top.submenu = sub
                for p in cities {
                    let i = sub.addItem(withTitle: p.city, action: #selector(self.pickPlace), keyEquivalent: "")
                    i.target = self; i.representedObject = p
                    if current == p.country + "/" + p.city { i.state = .on; top.state = .on }
                }
            }
        }
    }
    @objc private func pickPlace(_ i: NSMenuItem) { if let p = i.representedObject as? Engine.Place { engine.use(p) } }
    func menuWillOpen(_ m: NSMenu) { if m.supermenu?.items.contains(where: { $0.submenu === m && $0.title == "Tailscale Location" }) == true { fillPlaces(m) } }

    func menuNeedsUpdate(_ m: NSMenu) {
        for i in m.items.prefix(3) where m.items.first?.tag == 99 { i.isHidden = !live.blocked }
        for i in m.items {
            switch i.action {
            case #selector(useMullvad): i.state = side == .mullvad ? .on : .off
            case #selector(useTailscale): i.state = side == .tailscale ? .on : .off
            case #selector(toggleSwitch): i.title = window.isVisible ? "Hide Switch" : "Show Switch"
            default: if i.title == "Both Off" { i.state = side == nil ? .on : .off }
            }
        }
    }
    @objc private func useMullvad() { view.onFlip(.mullvad) }
    @objc private func useTailscale() { view.onFlip(.tailscale) }
    func flip() { view.flip() }
    @objc private func bothOff(_ i: NSMenuItem) {
        guard running else { return openSetup() }
        engine.bothOff(minutes: i.tag == 0 ? nil : Double(i.tag))
    }
    @objc func allOff() {
        guard running else { return }
        engine.bothOff(minutes: nil)
    }
    @objc private func toggleSwitch() {
        if let s = settings, s.isKeyWindow { s.close() } else if window.isVisible { window.orderOut(nil) } else { showSwitch() }
    }
    @objc private func connectPhone() {
        if running, !Prefs.remote { openSettings() } else { openSetup() }
    }
    @objc private func openSettings() {
        if settings == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(live: live, remote: remote, turnOff: { [weak self] in if self?.running == true { self?.engine.bothOff(minutes: $0) } },
                                                                                       turnOn: { [weak self] in self?.engine.flip(to: .mullvad) })))
            w.styleMask = [.titled, .closable]; w.title = "Flipside Settings"; w.isReleasedWhenClosed = false; w.center(); settings = w
        }
        NSApp.activate(ignoringOtherApps: true); settings?.makeKeyAndOrderFront(nil)
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func showSwitch() {
        // A saved position can be on a display that is no longer connected.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) { window.center() }
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    // Closing the window only hides it. The switching keeps running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showSwitch(); return true }
    func applicationWillTerminate(_ n: Notification) { remote.set(on: false); engine.quit() }
}

/// Runs `body` on the main thread when the process gets `sig`.
func on(_ sig: Int32, _ body: @escaping () -> Void) -> DispatchSourceSignal {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main); s.setEventHandler(handler: body); s.resume(); return s
}

// Two copies would fight over the VPNs.
let instance = open(NSTemporaryDirectory() + "flipside.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
guard flock(instance, LOCK_EX | LOCK_NB) == 0 else { exit(0) }

let app = NSApplication.shared, delegate = App()
app.delegate = delegate
// Logging out or `kill` should clean up too. `pkill -USR1 -x Flipside` flips the lever and -USR2 turns both off, for scripts and SSH.
let signals = [on(SIGTERM) { NSApp.terminate(nil) }, on(SIGUSR1) { delegate.flip() }, on(SIGUSR2) { delegate.allOff() }]
app.run()
