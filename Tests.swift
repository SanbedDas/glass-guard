// Unit tests for Core.swift: ./build.sh --test
import Foundation

@main struct Tests {
    static var runs = 0, fails = 0
    static func check(_ ok: Bool, _ what: String) { runs += 1; if !ok { fails += 1; print("FAIL  \(what)") } }

    static func main() {
        // sessions start and end
        check(decide(.idle, 0, 0, false) == nil && decide(.idle, nil, 3, false) == nil, "nothing happens with nobody viewing")
        check(decide(.idle, 1, 0, false) == .begin && decide(.idle, 3, 0, false) == .begin, "a viewer starts a session")
        check(decide(.idle, 0, 0, true) == nil, "local input while idle does nothing")
        check(decide(.active, 1, 0, false) == nil && decide(.active, 2, 0, false) == nil, "a session continues while someone views")
        check(decide(.active, 0, 0, false) == .end("the last viewer left"), "the last viewer leaving ends it")
        if case .end = decide(.active, 1, 0, true) { check(true, "") } else { check(false, "local input ends a session even with viewers") }
        check(decide(.active, nil, 1, false) == nil, "one unanswered poll is tolerated")
        check(decide(.active, nil, 2, false) == .end("Glass stopped answering"), "Glass not answering twice ends it")
        check(decide(.ending, 0, 0, true) == nil && decide(.ending, 1, 0, false) == nil, "nothing new while ending")

        // Glass's answer
        check(viewerCount(Data(#"{"viewers":[]}"#.utf8)) == 0, "no viewers")
        check(viewerCount(Data(#"{"viewers":[{"id":"a"},{"id":"b"}]}"#.utf8)) == 2, "two viewers")
        check(viewerCount(Data("Error: Glass isn't running here.".utf8)) == nil && viewerCount(Data()) == nil && viewerCount(Data(#"{"x":1}"#.utf8)) == nil, "anything else is no answer")

        // physical input
        check(hidKind(0x07, 0x04, 1) == .key && hidKind(0x07, 0xE3, 0) == .key, "keys and modifiers, down and up")
        check(hidKind(0x07, 0x01, 1) == .none && hidKind(0x07, 0xFF, 1) == .none, "keyboard error and reserved codes ignored")
        check(hidKind(0x09, 1, 1) == .button && hidKind(0x0D, 0x42, 1) == .button && hidKind(0x0D, 0x42, 0) == .none, "clicks and touches")
        check(hidKind(0x01, 0x30, 0) == .none && hidKind(0x01, 0x30, 3) == .move(3) && hidKind(0x01, 0x38, -1) == .scroll, "pointer and wheel")
        check(hidKind(0xFF00, 3, 1) == .none && hidKind(0x0C, 0xE9, 0) == .none, "vendor and released media values ignored")
        var l = LocalInput()
        check(!l.feed(.move(2), 0) && !l.feed(.move(-2), 0.1), "small drift is not someone at the Mac")
        check(l.feed(.move(3), 0.2), "real movement is")
        l.reset(); check(!l.feed(.move(4), 0) && !l.feed(.move(4), 1.0), "drift spread out over time is not")
        l.reset(); check(l.feed(.key, 0) && l.feed(.button, 5) && l.feed(.scroll, 9), "keys, clicks and scrolls always are")
        check(!l.feed(.none, 10), "unrelated values are not")

        // the pause after someone at the Mac ends a session
        let t = Date()
        check(pauseLeft(nil, t) == 0 && pauseLeft(t.addingTimeInterval(-5), t) == 0, "no pause, or one that is over")
        check(pauseLeft(t.addingTimeInterval(P.pause), t) == 120 && pauseLeft(t.addingTimeInterval(30), t) == 30, "time left")

        print("\(runs - fails)/\(runs) passed"); exit(fails == 0 ? 0 : 1)
    }
}
