// glassguard-helper: started by Glass Guard as glassguard-helper <host pid> <app path> <timeout> <activity log> [--no-relaunch] [--no-lock].
// A narrow recovery helper: it only sets or restores the blackout's gamma, can stop its own host, and reopens Glass Guard after a hang
// or a crash (not after a normal quit, nor when the host dies within 30 s of starting, so a crash at launch cannot loop).
// It runs no shell commands and takes commands only from the pipe its host created (its stdin), one byte each:
//   B black (zero gamma, re-applied every 100 ms)   R restore gamma   H heartbeat, once a second from the host's main run loop
//   S a remote session is live   E it ended   Q host quitting normally
// Host gone, or silent for <timeout> s while the display is black or a session is live (then stopped):
// the lock screen is raised while the display is still black, then the display is restored. It never unlocks.
// The gamma tables it set also come back by themselves when this process exits.
import Foundation
import CoreGraphics

let a = CommandLine.arguments, pid = pid_t(a[1])!, app = a[2], timeout = Double(a[3])!, logURL = URL(fileURLWithPath: a[4]), relaunch = !a.contains("--no-relaunch"), lockOK = !a.contains("--no-lock")
var last = ProcessInfo.processInfo.systemUptime, black = false, live = false, quit = false, buf = [UInt8](repeating: 0, count: 256)
var saved: [CGDirectDisplayID: ([CGGammaValue], [CGGammaValue], [CGGammaValue])] = [:]

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let d = Data("\(f.string(from: Date()))  guard                   \(s)\n".utf8), fd = open(logURL.path, O_WRONLY | O_APPEND)
    if fd >= 0 { _ = d.withUnsafeBytes { write(fd, $0.baseAddress, d.count) }; close(fd) }
}
func online() -> [CGDirectDisplayID] { var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0; CGGetOnlineDisplayList(16, &ids, &n); return Array(ids.prefix(Int(n))) }
func table(_ id: CGDirectDisplayID) -> ([CGGammaValue], [CGGammaValue], [CGGammaValue])? {
    let cap = CGDisplayGammaTableCapacity(id); var r = [CGGammaValue](repeating: 0, count: Int(cap)), g = r, b = r, n: UInt32 = 0
    guard CGGetDisplayTransferByTable(id, cap, &r, &g, &b, &n) == .success, n > 0 else { return nil }
    return (Array(r.prefix(Int(n))), Array(g.prefix(Int(n))), Array(b.prefix(Int(n))))
}
func isBlack(_ id: CGDirectDisplayID) -> Bool { table(id).map { ($0.0 + $0.1 + $0.2).allSatisfy { $0 == 0 } } ?? false }
func zero() {
    let z = [CGGammaValue](repeating: 0, count: 256)
    for id in online() { if saved[id] == nil, let t = table(id) { saved[id] = t }; if !isBlack(id) { CGSetDisplayTransferByTable(id, 256, z, z, z) } }
}
func restore() {
    let ids = online()
    for (id, t) in saved where ids.contains(id) { CGSetDisplayTransferByTable(id, UInt32(t.0.count), t.0, t.1, t.2) }
    if ids.contains(where: isBlack) { CGDisplayRestoreColorSyncSettings() }
    saved = [:]; black = false
}
func locked() -> Bool { ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool) == true }
// the session ended with the host gone: lock screen first (the display is still black), then the display; about 5 s at most
func reveal(_ why: String) {
    typealias Fn = @convention(c) () -> Int32
    if lockOK, !locked(), let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW), let f = dlsym(h, "SACLockScreenImmediate") {
        _ = unsafeBitCast(f, to: Fn.self)(); var n = 0; while !locked() && n < 50 { if black { zero() }; usleep(100_000); n += 1 }
        log("\(why): lock screen \(locked() ? "raised" : "not confirmed")")
    }
    restore(); log("\(why): display restored")
}

let born = ProcessInfo.processInfo.systemUptime
func reopen(_ why: String) {
    guard relaunch, ProcessInfo.processInfo.systemUptime - born > 30 else { return }
    usleep(1_500_000); log("\(why): reopening Glass Guard")
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = [app]; try? p.run(); p.waitUntilExit()
}

while true {
    var f = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
    if poll(&f, 1, 100) > 0 {
        let n = read(0, &buf, buf.count)
        if n <= 0 { if (black || live) && !quit { reveal("host \(pid) gone") }; if !quit { reopen("host \(pid) gone") }; exit(0) }
        last = ProcessInfo.processInfo.systemUptime
        for c in buf.prefix(n) {
            switch c {
            case 66: black = true; zero()
            case 82: restore()
            case 81: quit = true
            case 83: live = true
            case 69: live = false
            default: break
            }
        }
    }
    if black { zero() }
    if (black || live) && !quit && ProcessInfo.processInfo.systemUptime - last > timeout {
        log("host \(pid) silent for \(timeout) s with \(black ? "the display black" : "a session live"): stopping it")
        kill(pid, SIGKILL); usleep(300_000)
        reveal("host \(pid) hung")
        reopen("host \(pid) hung"); exit(0)
    }
}
