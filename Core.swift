// Glass Guard core: when a session starts and ends, and what counts as someone at the Mac. Pure, unit-tested (Tests.swift).
import Foundation

enum P {
    static let poll = 0.25          // how often Glass is asked who is viewing
    static let misses = 2           // Glass not answering this many times in a row ends a session
    static let guardTimeout = 4.0   // helper: host silent this long during a session -> stop it, lock, restore
    static let moveThreshold = 6.0  // pointer travel (device units) within inputWindow that counts as someone at the Mac
    static let inputWindow = 0.5
    static let armDelay = 0.5       // local input is ignored this long after a session starts
    static let pause = 120.0        // after someone at the Mac ends a session, Glass is stopped this long so viewers can't reconnect
}

// seconds left of the pause (0 when there is none or it is over)
func pauseLeft(_ until: Date?, _ now: Date) -> Double { max(0, (until ?? .distantPast).timeIntervalSince(now)) }

enum Phase: String { case idle = "Watching Glass", active = "Session active", ending = "Ending session" }
enum Act: Equatable { case begin, end(String) }

// viewers: how many Glass reports, nil when it did not answer; missed: unanswered polls in a row, this one included
func decide(_ ph: Phase, _ viewers: Int?, _ missed: Int, _ local: Bool) -> Act? {
    switch ph {
    case .idle: return (viewers ?? 0) > 0 ? .begin : nil
    case .active:
        if local { return .end("someone used this Mac's keyboard, mouse or trackpad") }
        guard let v = viewers else { return missed >= P.misses ? .end("Glass stopped answering") : nil }
        return v == 0 ? .end("the last viewer left") : nil
    case .ending: return nil
    }
}

// `glass viewers --json` is {"viewers":[...]}; anything else is no answer
func viewerCount(_ d: Data) -> Int? {
    guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let v = j["viewers"] as? [Any] else { return nil }
    return v.count
}

// a value from a physical keyboard, mouse or trackpad (IOKit HID page and usage); Glass's remote input never comes this way
enum HIDKind: Equatable { case key, button, move(Double), scroll, none }
func hidKind(_ page: UInt32, _ usage: UInt32, _ value: Int) -> HIDKind {
    switch (page, usage) {
    case (0x07, 0x04...0xE7): return .key                        // keyboard keys and modifiers
    case (0x0C, _): return value != 0 ? .key : .none            // media keys
    case (0x09, _): return .button                              // mouse and trackpad buttons
    case (0x01, 0x30), (0x01, 0x31): return value != 0 ? .move(Double(value)) : .none   // pointer X, Y
    case (0x01, 0x38): return value != 0 ? .scroll : .none      // wheel
    case (0x0D, 0x42): return value != 0 ? .button : .none      // trackpad touch (tip switch)
    default: return .none
    }
}

// true once local input should end the session: any key, click, touch or scroll; pointer drift only past the threshold
struct LocalInput {
    private var moved = 0.0, last = -1e9
    mutating func feed(_ k: HIDKind, _ now: Double) -> Bool {
        if now - last > P.inputWindow { moved = 0 }
        last = now
        switch k {
        case .key, .button, .scroll: return true
        case .move(let d): moved += abs(d); return moved >= P.moveThreshold
        case .none: return false
        }
    }
    mutating func reset() { moved = 0; last = -1e9 }
}
