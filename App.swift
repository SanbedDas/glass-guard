// Glass Guard: Porthole's session protection around an unmodified Glass (glassdesk.dev). While anyone views this Mac through Glass,
// the Mac's own displays are black (gamma, owned by glassguard-helper; Glass's capture is not affected). Someone using this Mac's own
// keyboard, mouse or trackpad ends every Glass session at once and stops Glass for 2 minutes, so the viewer's automatic reconnect
// cannot take the Mac back. Every session ends on the macOS lock screen, raised while the
// display is still black, then the display comes back. It never unlocks, logs out or switches users.
// GG_DRYRUN=1 (tests): watches and logs everything, but never blacks out, locks or ends sessions.
import AppKit
import IOKit.hid
import ServiceManagement

let env = ProcessInfo.processInfo.environment, dry = env["GG_DRYRUN"] == "1"
let home: URL = {
    let u = env["GG_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Glass Guard")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
}()
let logURL = home.appendingPathComponent("activity.log")
let glassBin = ["\(NSHomeDirectory())/.glass/bin/glass", "\(NSHomeDirectory())/.local/bin/glass"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "glass"
func mono() -> Double { ProcessInfo.processInfo.systemUptime }

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let d = Data("\(f.string(from: Date()))  \(s)\n".utf8), fd = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    if fd >= 0 { _ = d.withUnsafeBytes { write(fd, $0.baseAddress, d.count) }; close(fd) }
}

// runs glass with arguments, at most `limit` seconds; its output, or nil if it failed or timed out
func glass(_ args: [String], _ limit: Double = 2) -> Data? {
    let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: glassBin); p.arguments = args
    p.standardOutput = out; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }; DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: stop)
    let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); stop.cancel()
    return p.terminationStatus == 0 ? d : nil
}

// Glass's background service, stopped and started for the pause
let glassPlist = "\(NSHomeDirectory())/Library/LaunchAgents/dev.glassdesk.host.plist", glassSvc = "gui/\(getuid())/dev.glassdesk.host"
func launchctl(_ a: [String]) -> Int32 {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = a
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return -1 }; p.waitUntilExit(); return p.terminationStatus
}

func isLocked() -> Bool { ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool) == true }
// the system's own Lock Screen command; waits up to 3 s for macOS to confirm (inside the helper's 4 s heartbeat window)
func lockNow() -> Bool {
    if isLocked() { return true }
    typealias Fn = @convention(c) () -> Int32
    if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW), let f = dlsym(h, "SACLockScreenImmediate") { _ = unsafeBitCast(f, to: Fn.self)() }
    for _ in 0..<60 where !isLocked() { usleep(50_000) }
    return isLocked()
}

func online() -> [CGDirectDisplayID] { var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0; CGGetOnlineDisplayList(16, &ids, &n); return Array(ids.prefix(Int(n))) }
func anyBlack() -> Bool {
    online().contains { id in
        let cap = CGDisplayGammaTableCapacity(id); var r = [CGGammaValue](repeating: 0, count: Int(cap)), g = r, b = r, n: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, cap, &r, &g, &b, &n) == .success, n > 0 else { return false }
        return (r.prefix(Int(n)) + g.prefix(Int(n)) + b.prefix(Int(n))).allSatisfy { $0 == 0 }
    }
}

@main @MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: App!
    var item: NSStatusItem!, phase = Phase.idle, missed = 0, viewers = 0, armed = 0.0, local = LocalInput(), began = 0.0
    var hid: IOHIDManager?, hidOpen = false, helper: Process?, pipe: Pipe?, sigterm: DispatchSourceSignal?, polling = false
    let pollQ = DispatchQueue(label: "glassguard.poll"), d = UserDefaults.standard

    static func main() { let a = NSApplication.shared, s = App(); shared = s; a.delegate = s; a.setActivationPolicy(.accessory); a.run() }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let m = NSMenu(); m.delegate = self; item.menu = m; icon()
        if !dry && !d.bool(forKey: "loginOff") && SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        signal(SIGPIPE, SIG_IGN)   // a helper that died must not take this app with it
        spawnHelper(); startHID()
        signal(SIGTERM, SIG_IGN)
        sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm?.setEventHandler { MainActor.assumeIsolated { App.shared.shutdown(); exit(0) } }
        sigterm?.resume()
        // common modes: they keep running while the menu is open
        RunLoop.main.add(Timer(timeInterval: P.poll, repeats: true) { _ in MainActor.assumeIsolated { App.shared.poll() } }, forMode: .common)
        RunLoop.main.add(Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { App.shared.beat() } }, forMode: .common)
        log("Glass Guard started\(dry ? " (dry run: no blackout, lock or kick)" : ""); glass at \(glassBin); input monitoring \(inputOK ? "allowed" : "NOT allowed")")
        // a pause that was running when this app stopped carries on (Glass stays off), or ends now if its time is up
        if pausedUntil != nil { if pauseLeft(pausedUntil, Date()) > 0 { _ = launchctl(["bootout", glassSvc]); log("pause continues: Glass stays off for \(Int(pauseLeft(pausedUntil, Date()))) s") } else { resumeGlass("pause over") } }
    }
    func applicationWillTerminate(_ n: Notification) { shutdown() }
    func shutdown() { if phase == .active { end("Glass Guard quitting", kick: true, pause: false) }; send("Q") }

    // asks Glass who is viewing, off the main thread, one question at a time
    func poll() {
        guard !polling else { return }
        polling = true
        pollQ.async { let v = glass(["viewers", "--json"]).flatMap(viewerCount); DispatchQueue.main.async { MainActor.assumeIsolated { App.shared.answer(v) } } }
    }
    func answer(_ v: Int?) {
        polling = false
        missed = v == nil ? missed + 1 : 0
        if let v, v != viewers { log("viewers: \(v)"); viewers = v; icon() }
        switch decide(phase, v, missed, false) {
        case .begin: begin()
        case .end(let why): end(why, kick: false, pause: false)
        case nil: if phase == .active && !dry { send("B") }
        }
    }

    func begin() {
        phase = .active; began = mono(); armed = mono() + P.armDelay; local.reset()
        if helper?.isRunning != true { spawnHelper() }
        send("S"); if !dry { send("B") }
        log("session started (\(viewers) viewing): this Mac's displays black\(dry ? " [dry run]" : "")\(hidOpen ? "" : "; Input Monitoring is off, so touching this Mac can't end it")")
        icon()
    }

    // remote access first (kick, and with pause Glass stopped for P.pause), then the lock screen while still black, then the display
    func end(_ why: String, kick: Bool, pause: Bool) {
        guard phase == .active else { return }
        phase = .ending; icon()
        let t0 = mono()
        send("H")
        if kick && !dry { _ = glass(["kick"], 2); log("all Glass sessions ended"); send("H") }
        if pause && !dry { pauseGlass(); send("H") }
        let locked = dry ? isLocked() : lockNow()
        send("H")
        if !dry { send("R"); for _ in 0..<50 where anyBlack() { usleep(20_000) }; if anyBlack() { CGDisplayRestoreColorSyncSettings() } }
        send("E")
        log("session ended: \(why); lock screen \(dry ? "not raised [dry run]" : locked ? "up" : "NOT confirmed"); display \(anyBlack() ? "STILL BLACK" : "back") after \(Int((mono() - t0) * 1000)) ms; session lasted \(Int(mono() - began)) s")
        phase = .idle; icon()
    }

    // someone at the Mac
    nonisolated static let hidCallback: IOHIDValueCallback = { _, _, _, v in
        let e = IOHIDValueGetElement(v), k = hidKind(IOHIDElementGetUsagePage(e), IOHIDElementGetUsage(e), IOHIDValueGetIntegerValue(v))
        if k == .none { return }
        MainActor.assumeIsolated { App.shared.touched(k) }
    }
    func touched(_ k: HIDKind) {
        guard phase == .active, mono() >= armed, local.feed(k, mono()) else { return }
        log("local input: \(k)")
        if !dry { end("someone used this Mac's keyboard, mouse or trackpad", kick: true, pause: true) }
    }
    var inputOK: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }
    // opened again once Input Monitoring is allowed (checked every second), so no restart is needed
    func startHID(_ ask: Bool = true) {
        if !inputOK { if ask { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }; return }
        if let hid { IOHIDManagerClose(hid, IOOptionBits(kIOHIDOptionsTypeNone)) }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match = [(0x01, 0x06), (0x01, 0x02), (0x01, 0x01), (0x0D, 0x05)].map { [kIOHIDDeviceUsagePageKey: $0.0, kIOHIDDeviceUsageKey: $0.1] as [String: Int] }
        IOHIDManagerSetDeviceMatchingMultiple(m, match as CFArray)
        IOHIDManagerRegisterInputValueCallback(m, App.hidCallback, nil)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)); hid = m; hidOpen = r == kIOReturnSuccess
        log(hidOpen ? "watching this Mac's keyboard, mouse and trackpad" : "keyboard and trackpad watch not started (\(r))")
    }

    // glassguard-helper: owns the gamma, and locks and restores if this app crashes or hangs during a session
    func spawnHelper() {
        let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/glassguard-helper")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else { log("helper missing at \(exe.path)"); return }
        let p = Process(), pp = Pipe(); p.executableURL = exe; p.standardInput = pp
        p.arguments = ["\(getpid())", Bundle.main.bundlePath, "\(P.guardTimeout)", logURL.path] + (dry ? ["--no-relaunch", "--no-lock"] : [])
        do { try p.run(); helper = p; pipe = pp } catch { log("helper not started: \(error.localizedDescription)") }
        if phase == .active { send("S"); if !dry { send("B") } }
    }
    @discardableResult func send(_ s: String) -> Bool {
        guard helper?.isRunning == true, let fd = pipe?.fileHandleForWriting.fileDescriptor else { return false }
        let b = Array(s.utf8); return write(fd, b, b.count) == b.count
    }
    // the pause: Glass's service is stopped (viewers' reconnects find nothing) and started again when the time is up
    var pausedUntil: Date? { get { d.object(forKey: "pausedUntil") as? Date } set { d.set(newValue, forKey: "pausedUntil") } }
    func pauseGlass() { pausedUntil = Date().addingTimeInterval(P.pause); let r = launchctl(["bootout", glassSvc]); log("Glass stopped for \(Int(P.pause)) s, so viewers can't reconnect (launchctl \(r))") }
    func resumeGlass(_ why: String) { pausedUntil = nil; let r = launchctl(["bootstrap", "gui/\(getuid())", glassPlist]); log("Glass started again: \(why) (launchctl \(r))") }
    @objc func resumeNow() { resumeGlass("allowed from the menu") }

    func beat() {
        if pausedUntil != nil && pauseLeft(pausedUntil, Date()) == 0 { resumeGlass("2 minutes are up") }
        if helper?.isRunning != true { log("helper stopped; starting a new one"); spawnHelper() }
        if !hidOpen && inputOK { startHID(false) }
        send("H")
    }

    // menu
    func icon() {
        let name = phase == .active ? "eye.slash.fill" : phase == .ending ? "lock.fill" : "lock.shield"
        item?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Glass Guard"); item?.button?.image?.isTemplate = true
    }
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let add = { (t: String, a: Selector?, on: Bool) in let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.state = on ? .on : .off; m.addItem(i) }
        add(phase == .active ? "Glass session: \(viewers) viewing, this screen black" : "Watching Glass: nobody viewing", nil, false)
        if dry { add("Dry run: no blackout, lock or kick", nil, false) }
        let left = Int(pauseLeft(pausedUntil, Date()))
        if left > 0 { add("Remote access paused: \(left / 60):\(String(format: "%02d", left % 60)) left", nil, false); add("Allow Remote Access Now", #selector(resumeNow), false) }
        add(hidOpen ? "Touching this Mac ends a session" : "Input Monitoring is off: allow Glass Guard...", hidOpen ? nil : #selector(openInput), false)
        m.addItem(.separator())
        add("End Session and Lock", phase == .active ? #selector(endNow) : nil, false)
        add("Open Activity Log", #selector(openLog), false)
        add("Open at Login", #selector(toggleLogin), SMAppService.mainApp.status == .enabled)
        m.addItem(.separator())
        let q = NSMenuItem(title: "Quit Glass Guard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); q.target = NSApp; m.addItem(q)
    }
    @objc func endNow() { end("ended from the menu", kick: true, pause: true) }
    @objc func openLog() { NSWorkspace.shared.open(logURL) }
    @objc func openInput() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!) }
    @objc func toggleLogin() { let s = SMAppService.mainApp, on = s.status == .enabled; try? (on ? s.unregister() : s.register()); d.set(on, forKey: "loginOff") }
}
