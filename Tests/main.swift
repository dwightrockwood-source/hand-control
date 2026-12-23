// Build & run: swiftc -swift-version 5 Sources/GestureEngine.swift Sources/OneEuro.swift Tests/main.swift -o /tmp/gt && /tmp/gt
import Foundation

var failures = 0, passes = 0
func check(_ c: Bool, _ msg: String) { if c { passes += 1; print("ok  ", msg) } else { failures += 1; print("FAIL:", msg) } }

// Synthetic upright hand: wrist at (cx, cy+0.15); fingers point up when extended.
func hand(_ up: [Bool], thumbOut: Bool, cx: Double = 0.5, cy: Double = 0.5) -> [LM] {
    var lm = [LM](repeating: LM(x: 0, y: 0), count: 21)
    lm[0] = LM(x: cx, y: cy + 0.15)
    let tx = thumbOut ? 0.12 : 0.03
    lm[1] = LM(x: cx - 0.04, y: cy + 0.10); lm[2] = LM(x: cx - 0.07, y: cy + 0.06)
    lm[3] = LM(x: cx - tx * 0.8, y: cy + 0.03); lm[4] = LM(x: thumbOut ? cx - tx : cx + 0.02, y: cy + 0.02)
    let xs = [-0.03, 0.0, 0.03, 0.06]
    for f in 0..<4 {
        let b = 5 + f * 4, x = cx + xs[f]
        lm[b] = LM(x: x, y: cy)
        if up[f] { lm[b+1] = LM(x: x, y: cy - 0.05); lm[b+2] = LM(x: x, y: cy - 0.08); lm[b+3] = LM(x: x, y: cy - 0.11) }
        else { lm[b+1] = LM(x: x, y: cy - 0.03); lm[b+2] = LM(x: x, y: cy + 0.01); lm[b+3] = LM(x: x, y: cy + 0.04) }
    }
    return lm
}
let OPEN = [true, true, true, true], FIST = [false, false, false, false], TWO = [true, true, false, false]
let ONE = [true, false, false, false], PINKY = [false, false, false, true]
func open(_ cx: Double = 0.5, _ cy: Double = 0.5) -> [LM] { hand(OPEN, thumbOut: true, cx: cx, cy: cy) }
func shaka() -> [LM] { hand(PINKY, thumbOut: true) }

final class Sim {
    let g: GestureEngine; var t = 0.0; var events: [EngineEvent] = []
    init(armed: Bool = true, require: Bool = true, fps: Double = 30) {
        g = GestureEngine(); g.requireArming = require; dt = 1 / fps
        if armed { g.arm(0) }
    }
    let dt: Double
    func feed(_ lm: [LM]?, _ n: Int = 1) { for _ in 0..<n { if let e = g.update(lm, t: t) { events.append(e) }; t += dt } }
    func swipe(from: Double, to: Double, secs: Double, y: Double = 0.5, dy: Double = 0) {
        // `from`/`to` are palm x in the RAW camera image; moving to your right = raw x decreasing.
        let n = max(2, Int(secs / dt))
        for i in 0...n { let f = Double(i) / Double(n); feed(open(from + (to - from) * f, y + dy * f)) }
    }
    var actions: [GestureAction] { events.compactMap { if case .action(let a) = $0 { return a } else { return nil } } }
}

// ---------- classifier ----------
check(GestureEngine().classify(hand(FIST, thumbOut: false)) == .fist, "fist")
check(GestureEngine().classify(hand(ONE, thumbOut: false)) == .fingers(1), "1 finger")
check(GestureEngine().classify(hand(TWO, thumbOut: false)) == .fingers(2), "2 fingers")
check(GestureEngine().classify(hand([true, true, true, false], thumbOut: false)) == .fingers(3), "3 fingers")
check(GestureEngine().classify(hand(OPEN, thumbOut: false)) == .fingers(4), "4 fingers thumb tucked")
check(GestureEngine().classify(open()) == .open, "open hand")
check(GestureEngine().classify(shaka()) == .shaka, "🤙 shaka (arm gesture)")
check(GestureEngine().classify(hand(PINKY, thumbOut: false)) == .other, "pinky alone no longer counts as 1 finger")

// ---------- arming ----------
do {
    let s = Sim(armed: false)
    s.feed(hand(TWO, thumbOut: false), 60)
    s.swipe(from: 0.8, to: 0.2, secs: 0.3)
    s.feed(hand(FIST, thumbOut: false), 60)
    check(s.actions.isEmpty, "disarmed: holds and swipes never fire (got \(s.actions))")
}
do {
    let s = Sim(armed: false)
    s.feed(shaka(), 30)
    check(s.events.first == .armed && s.g.isArmed, "🤙 held ½ s arms (got \(s.events))")
    check(s.events.filter { $0 == .armed }.count == 1, "held shaka arms once, doesn't toggle back and forth")
    s.feed(open(), 5); s.feed(hand(TWO, thumbOut: false), 40)
    check(s.actions == [.google], "armed: 2 fingers fires (got \(s.actions))")
    check(!s.g.isArmed, "disarms right after an action")
    s.feed(open(), 5); s.feed(hand(TWO, thumbOut: false), 40)
    check(s.actions == [.google], "after auto-disarm, same gesture doesn't fire again")
}
do {
    let s = Sim(armed: false)
    s.feed(shaka(), 30); s.feed(open(), 10); s.feed(shaka(), 30)
    check(s.events == [.armed, .disarmed("gesture")], "🤙 again disarms (got \(s.events))")
}
do {
    let s = Sim(armed: false)
    s.feed(shaka(), 25); s.feed(open(), Int(9 * 30))
    check(s.events.contains(.disarmed("timeout")) && !s.g.isArmed, "auto-disarm after 8 s idle")
    s.feed(hand(FIST, thumbOut: false), 60)
    check(s.actions.isEmpty, "nothing fires after timeout")
}
do {
    let s = Sim(armed: false); s.g.stayArmed = true
    s.feed(shaka(), 25); s.feed(open(), 5); s.feed(hand(TWO, thumbOut: false), 40)
    check(s.actions == [.google] && s.g.isArmed, "'Stay armed' keeps it armed after an action")
}
do {
    let s = Sim(armed: false); s.g.armStyle = .palmOrShaka
    s.feed(open(), 45)
    check(s.events == [.armed], "still open palm 1.2 s arms in palm mode (got \(s.events))")
    let s2 = Sim(armed: false); s2.g.armStyle = .palmOrShaka
    for i in 0..<90 { s2.feed(open(0.3 + Double(i) * 0.004)) }
    check(s2.events.isEmpty, "a moving open hand does not arm")
    let s3 = Sim(armed: false)
    s3.feed(open(), 60)
    check(s3.events.isEmpty, "open palm does not arm in default shaka mode")
}
do {
    let s = Sim(require: false)
    s.feed(hand([true, true, true, false], thumbOut: false), 40)
    check(s.actions == [.grok] && GestureAction.grok.title.contains("Grok Bot"), "3 fingers → open Grok Bot (got \(s.actions))")
}
do {
    let s = Sim(armed: false, require: false)
    s.feed(hand(TWO, thumbOut: false), 40)
    check(s.actions == [.google], "'Require arming' off: works without arming")
}
do {
    let s = Sim(armed: false); s.g.arm(s.t)
    s.feed(hand(TWO, thumbOut: false), 40)
    check(s.actions == [.google], "manual arm (menu / hotkey) works")
}

// ---------- static-hold robustness ----------
do {
    let s = Sim(require: false)
    s.feed(hand(TWO, thumbOut: false), 60)
    for i in 0..<120 { s.feed(i == 30 ? nil : hand(TWO, thumbOut: false)) }
    check(s.actions == [.google], "single-frame dropout does not re-fire (got \(s.actions))")
    s.feed(open(), 10); s.feed(hand(TWO, thumbOut: false), 60)
    check(s.actions == [.google, .google], "re-primed by open hand")
}
do {
    let s = Sim(require: false); var firedAt = -1.0
    for i in 0..<60 {
        s.feed(hand(i == 12 ? [true, true, true, false] : ONE, thumbOut: false))
        if firedAt < 0 && !s.actions.isEmpty { firedAt = s.t }
    }
    check(firedAt > 0 && firedAt < 0.95, "one glitch frame doesn't restart the hold (fired at \(firedAt))")
}

// ---------- swipes ----------
do {
    let s = Sim(require: false)
    s.feed(open(0.8), 5); s.swipe(from: 0.8, to: 0.25, secs: 0.3)
    check(s.actions == [.minimize], "fast flick to your right → minimize (got \(s.actions))")
    let s2 = Sim(require: false)
    s2.feed(open(0.2), 5); s2.swipe(from: 0.2, to: 0.75, secs: 0.3)
    check(s2.actions == [.restore], "fast flick to your left → restore (got \(s2.actions))")
}
do {
    let s = Sim(require: false)
    for i in 0..<120 { s.feed(open(0.7 - Double(i) * 0.004)) }   // 0.48 total over 4 s
    check(s.actions.isEmpty, "slow drift is not a swipe (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    s.feed(open(0.5, 0.2), 5); s.swipe(from: 0.5, to: 0.42, secs: 0.3, y: 0.2, dy: 0.6)
    check(s.actions.isEmpty, "vertical / diagonal motion is not a swipe (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    s.feed(open(0.8), 5)
    s.swipe(from: 0.8, to: 0.25, secs: 0.3)
    s.swipe(from: 0.25, to: 0.8, secs: 0.35)     // hand comes back
    check(s.actions == [.minimize], "return stroke is ignored (got \(s.actions))")
    s.feed(open(0.8), 45)
    s.swipe(from: 0.8, to: 0.25, secs: 0.3)
    check(s.actions == [.minimize, .minimize], "a new swipe after the cooldown works (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    s.feed(open(0.85), 5)
    s.swipe(from: 0.85, to: 0.1, secs: 0.6)    // one long swipe must fire once
    s.feed(open(0.1), 20)
    check(s.actions == [.minimize], "one long swipe fires once, no double-fire (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    s.feed(open(0.8), 5)
    let n = 10
    for i in 0...n {
        let x = 0.8 - 0.55 * Double(i) / Double(n)
        s.feed((i == 4 || i == 5 || i == 6) ? nil : open(x))   // blur dropout mid-swipe
    }
    check(s.actions == [.minimize], "swipe survives a short tracking dropout (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    s.feed(open(0.8), 5)
    for i in 0...9 {
        let x = 0.8 - 0.55 * Double(i) / 9
        s.feed(i == 5 ? hand(FIST, thumbOut: false, cx: x) : open(x))   // blurred frame reads as fist
    }
    check(s.actions == [.minimize], "a blurred 'fist' frame mid-swipe doesn't break it (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    for i in 0..<60 { s.feed(open(i % 2 == 0 ? 0.25 : 0.75)) }   // two hands alternating
    check(s.actions.isEmpty, "palm teleporting between two hands is not a swipe (got \(s.actions))")
}
do {
    let s = Sim(require: false)
    for _ in 0..<4 {                           // waving back and forth quickly
        s.swipe(from: 0.65, to: 0.35, secs: 0.15); s.swipe(from: 0.35, to: 0.65, secs: 0.15)
    }
    check(s.actions.count <= 1, "waving fires at most one swipe (got \(s.actions))")
}
do {
    let lo = Sim(require: false); lo.g.sensitivity = .low
    lo.feed(open(0.6), 5); lo.swipe(from: 0.6, to: 0.4, secs: 0.2)
    let hi = Sim(require: false); hi.g.sensitivity = .high
    hi.feed(open(0.6), 5); hi.swipe(from: 0.6, to: 0.4, secs: 0.2)
    check(lo.actions.isEmpty && hi.actions == [.minimize], "sensitivity: small swipe counts on High, not on Low")
}
do {
    let s = Sim(armed: false)
    s.feed(open(0.8), 5); s.swipe(from: 0.8, to: 0.25, secs: 0.3)
    check(s.actions.isEmpty, "disarmed: swipe ignored")
    s.feed(shaka(), 25); s.feed(open(0.8), 5); s.swipe(from: 0.8, to: 0.25, secs: 0.3)
    check(s.actions == [.minimize] && !s.g.isArmed, "armed: swipe fires, then disarms (got \(s.actions))")
}
do {
    let s = Sim(require: false, fps: 15)
    s.feed(open(0.8), 3); s.swipe(from: 0.8, to: 0.25, secs: 0.3)
    check(s.actions == [.minimize], "swipe works at a low frame rate too (got \(s.actions))")
}

// ---------- smoothing ----------
do {
    var sm = HandSmoother(); var t = 0.0; var maxDev = 0.0
    for i in 0..<90 {
        let out = sm.apply([LM](repeating: LM(x: 0.5 + (i % 2 == 0 ? 0.01 : -0.01), y: 0.5), count: 21), t)
        if i > 30 { maxDev = max(maxDev, abs(out[0].x - 0.5)) }
        t += 1 / 30
    }
    check(maxDev < 0.006, "One Euro cuts ±0.01 jitter to \(String(format: "%.4f", maxDev))")
}

print(failures == 0 ? "ALL \(passes) TESTS PASSED" : "\(failures) FAILED, \(passes) passed")
exit(failures == 0 ? 0 : 1)
