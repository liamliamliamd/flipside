import CoreGraphics
import Foundation

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Flipside.log")
    if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 1_000_000 {
        try? FileManager.default.removeItem(at: url)
    }
    let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    guard fd >= 0 else { return }
    let line = Array("\(f.string(from: Date())) \(s)\n".utf8)
    _ = write(fd, line, line.count); close(fd)
}

/// This Mac: runs the command line tools and looks at the network.
final class Mac: Machine {
    private static func find(_ paths: [String]) -> String { paths.first(where: FileManager.default.isExecutableFile) ?? "" }
    // Looked up each time, since setup may be waiting for them to be installed.
    var ts: String { Mac.find(["/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]) }
    var mv: String { Mac.find(["/usr/local/bin/mullvad", "/Applications/Mullvad VPN.app/Contents/Resources/mullvad"]) }

    private let lock = NSLock()
    private var _interrupted = false
    var interrupted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _interrupted }
        set { lock.lock(); _interrupted = newValue; lock.unlock() }
    }
    var now: Double { ProcessInfo.processInfo.systemUptime }
    var idle: Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
    func sleep(_ s: Double) { usleep(UInt32(s * 1_000_000)) }
    func tailscale(_ args: [String], timeout: Double) -> Data? { run(ts, args, timeout) }
    func mullvad(_ args: [String], timeout: Double) -> Data? { run(mv, args, timeout) }
    func isRunning(_ name: String) -> Bool { run("/usr/bin/pgrep", ["-x", name], 3) != nil }
    func openTailscale() { _ = run("/usr/bin/open", ["-gja", "Tailscale"], 5) }
    func log(_ line: String) { Flipside.log(line) }

    /// Runs a tool and gives up after `timeout`. Returns nil on failure.
    private func run(_ path: String, _ args: [String], _ timeout: Double) -> Data? {
        let p = Process(), out = Pipe(), done = DispatchGroup(), began = now
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        // Not waitUntilExit(): off the main thread it can miss the exit and hang.
        done.enter(); p.terminationHandler = { _ in done.leave() }
        do { try p.run() } catch { done.leave(); return nil }
        var data = Data()
        done.enter()
        DispatchQueue.global().async { data = out.fileHandleForReading.readDataToEndOfFile(); done.leave() }
        let finished = done.wait(timeout: .now() + timeout) == .success
        if now - began > 2.5 { log(String(format: "slow: %@ %@ (%.1fs)", (path as NSString).lastPathComponent, args.first ?? "", now - began)) }
        guard finished else { p.terminate(); return nil }
        return p.terminationStatus == 0 ? data : nil
    }

    func leavesThroughMullvad() -> Bool? {
        run("/usr/bin/curl", ["-sS", "-m", "4", "https://am.i.mullvad.net/json"], 5)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["mullvad_exit_ip"] as? Bool
    }
    /// The same page macOS uses to check for an internet connection.
    func reachesInternet() -> Bool {
        run("/usr/bin/curl", ["-sS", "-m", "4", "http://captive.apple.com/hotspot-detect.html"], 5)
            .map { String(decoding: $0, as: UTF8.self).contains("Success") } ?? false
    }

    /// A file the watchdog looks at. It has to be kept fresh, so a hung Flipside can't block forever.
    static let holdFile = FileManager.default.temporaryDirectory.appendingPathComponent("flipside.hold")
    private(set) var holding = false
    func hold(_ on: Bool) {
        holding = on
        if on { try? Data().write(to: Mac.holdFile) } else { try? FileManager.default.removeItem(at: Mac.holdFile) }
    }

    func route() -> Route {
        guard let d = run("/sbin/route", ["-n", "get", "1.1.1.1"], 2),
              let line = String(decoding: d, as: UTF8.self).split(separator: "\n").first(where: { $0.contains("interface:") }),
              let name = line.split(separator: " ").last else { return .none }
        guard name.hasPrefix("utun") else { return .physical }
        // Tailscale's own addresses are in 100.64.0.0/10.
        return addresses().contains { $0.name == name && $0.ip >> 22 == 0x64400000 >> 22 } ? .tailscale : .tunnel
    }
    func hasNetwork() -> Bool { addresses().contains { $0.name.hasPrefix("en") && $0.ip >> 16 != 0xA9FE } }

    /// IPv4 addresses of every running interface.
    private func addresses() -> [(name: String, ip: UInt32)] {
        var list: UnsafeMutablePointer<ifaddrs>?, found: [(name: String, ip: UInt32)] = []
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var p = list
        while let i = p {
            p = i.pointee.ifa_next
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), i.pointee.ifa_flags & UInt32(IFF_RUNNING) != 0 else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            found.append((String(cString: i.pointee.ifa_name), ip))
        }
        return found
    }
}
