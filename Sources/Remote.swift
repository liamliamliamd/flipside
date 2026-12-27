import Foundation

/// The switch as a web page on your own tailnet, served by the flipside-remote helper (see remote/).
/// Use it from the main thread only.
final class Remote: ObservableObject {
    enum Link: Equatable { case off, starting, signIn(URL), online(String), offline }
    @Published private(set) var link = Link.off
    var onFlip: (Side) -> Void = { _ in }

    private static let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/flipside-remote")
    /// False when Flipside was built without Go.
    static var available: Bool { FileManager.default.isExecutableFile(atPath: helper.path) }

    private var process: Process?, input: FileHandle?
    /// TailRemote's address, if this Mac runs it. The page links to it.
    var tailRemote: () -> String? = { nil }
    private var address: String?, side: Side? = .tailscale, moving = true, timer: Timer?
    private var last = "state tailscale moving"

    /// What the page calls this Mac: its name in Tailscale, or else its own.
    var name: () -> String? = { nil }
    private var wanted = false

    func set(on: Bool) {
        wanted = on
        guard on else { return stop() }
        DispatchQueue.global().async { [weak self] in
            let raw = self?.name() ?? ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "mac"
            let clean = String(raw.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.prefix(40))
            DispatchQueue.main.async { if let self, self.wanted { self.start(as: clean) } }
        }
    }

    func send(_ side: Side?, moving: Bool) {
        if self.moving, !moving { look() }      // it may have been started or stopped meanwhile
        self.side = side; self.moving = moving; tell()
    }
    private func tell() {
        last = "state \(side?.rawValue ?? "off") \(moving ? "moving" : "ready")" + (address.map { " " + $0 } ?? "")
        write(last)
    }
    private func look() {
        guard process != nil else { return }
        DispatchQueue.global().async { [weak self] in
            let found = self?.tailRemote()
            DispatchQueue.main.async { if let self, self.address != found { self.address = found; self.tell() } }
        }
    }

    private func start(as name: String) {
        guard process == nil, Remote.available else { return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Flipside/remote")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let p = Process(), to = Pipe(), from = Pipe()
        p.executableURL = Remote.helper; p.arguments = [dir.path, name]
        p.standardInput = to; p.standardOutput = from; p.standardError = FileHandle.nullDevice
        _ = fcntl(to.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)    // it may have just died
        var buffer = Data()
        from.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            buffer += d
            while let end = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
                buffer = Data(buffer[(end + 1)...])
                DispatchQueue.main.async { [weak self, weak p] in if let self, let p, self.process === p { self.read(line) } }
            }
        }
        p.terminationHandler = { p in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === p else { return }
                log("remote page stopped (\(p.terminationStatus)), restarting soon")
                self.process = nil; self.input = nil; self.link = .offline
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if self.wanted { self.start(as: name) } }
            }
        }
        do { try p.run() } catch { log("remote page: \(error)"); return }
        process = p; input = to.fileHandleForWriting; link = .starting
        write(last); look()
        timer?.invalidate(); timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.look() }
    }

    private func stop() {
        let p = process
        timer?.invalidate(); process = nil; try? input?.close(); input = nil; link = .off
        p?.terminate()
    }

    private func write(_ line: String) {
        guard let fd = input?.fileDescriptor else { return }
        let bytes = Array((line + "\n").utf8); _ = Darwin.write(fd, bytes, bytes.count)
    }

    private func read(_ line: String) {
        let f = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch (f.first, f.count > 1 ? f[1] : "") {
        case ("login", let s): if let u = URL(string: s), u.scheme == "https" { link = .signIn(u); log("remote page needs you to sign in") }
        case ("online", let name): link = .online(name); log("remote page is online")
        case ("offline", _): link = .offline
        case ("flip", let s): if let side = Side(rawValue: s) { log("remote page: flip to \(side.name)"); onFlip(side) }
        default: break
        }
    }
}
