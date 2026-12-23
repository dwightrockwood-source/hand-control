// GestureEngine.swift — turns 21 hand landmarks per frame into Mac gestures.
// Pure Foundation so it can be unit-tested without a camera.
//
// Landmarks use MediaPipe numbering in raw (un-mirrored) camera coordinates,
// 0..1, y down: 0 wrist, 1-4 thumb, 5-8 index, 9-12 middle, 13-16 ring, 17-20 pinky.
import Foundation

struct LM { var x: Double; var y: Double }

enum HandPose: Equatable, CustomStringConvertible {
    case fist, open, fingers(Int), shaka, other
    var description: String {
        switch self { case .fist: return "fist"; case .open: return "open"; case .fingers(let n): return "\(n)"
        case .shaka: return "shaka"; case .other: return "other" }
    }
}

enum GestureAction: String, CaseIterable {
    case minimize, restore, close, safari, google, grok, messages
    var emoji: String {
        switch self {
        case .minimize: return "👉"; case .restore: return "👈"; case .close: return "✊"
        case .safari: return "☝️"; case .google: return "✌️"; case .grok: return "🤟"; case .messages: return "🖐"
        }
    }
    var title: String {
        switch self {
        case .minimize: return "Swipe right → minimize front window"
        case .restore:  return "Swipe left → bring back minimized window"
        case .close:    return "Fist → close front window"
        case .safari:   return "1 finger → open Safari"
        case .google:   return "2 fingers → open Chrome"
        case .grok:     return "3 fingers → open Grok Bot"
        case .messages: return "4 fingers, thumb tucked → open Messages"
        }
    }
    var doing: String {
        switch self {
        case .minimize: return "Minimizing front window"; case .restore: return "Bringing back last window"
        case .close: return "Closing front window"; case .safari: return "Opening Safari"
        case .google: return "Opening Chrome"; case .grok: return "Opening Grok Bot"; case .messages: return "Opening Messages"
        }
    }
    static func forPose(_ p: HandPose) -> GestureAction? {
        switch p {
        case .fist: return .close
        case .fingers(1): return .safari
        case .fingers(2): return .google
        case .fingers(3): return .grok
        case .fingers(4): return .messages
        default: return nil
        }
    }
}

enum SwipeSensitivity: String, CaseIterable {
    case low, medium, high
    /// (min travel as fraction of frame width, min average speed in widths/sec, horizontal dominance ratio)
    var params: (dx: Double, speed: Double, ratio: Double) {
        switch self {
        case .low:    return (0.30, 1.10, 2.2)
        case .medium: return (0.22, 0.80, 1.9)
        case .high:   return (0.16, 0.60, 1.6)
        }
    }
    var title: String { switch self { case .low: return "Low (big, fast swipes only)"; case .medium: return "Medium"; case .high: return "High (small swipes count)" } }
}

enum ArmStyle: String, CaseIterable {
    case shaka, palmOrShaka
    var title: String {
        switch self { case .shaka: return "🤙 Shaka (thumb + pinky out), hold ½ s"
                      case .palmOrShaka: return "🤙 Shaka, or ✋ open palm held still 1.2 s" }
    }
}

enum EngineEvent: Equatable {
    case action(GestureAction)
    case armed
    case disarmed(String)    // reason: "gesture", "timeout", "action", "manual"
}

final class GestureEngine {
    // ---- Tunables ----
    var holdSeconds = 0.75        // static gesture must be held this long
    var cooldown = 1.5            // dead time for static gestures after any action
    var stableFrames = 3          // pose must be seen this many frames in a row to count
    var anchorDrift = 0.12        // hand must stay this still while holding
    var thumbOutRatio = 0.7
    var enabled = Set(GestureAction.allCases)

    // Arming
    var requireArming = true
    var armStyle = ArmStyle.shaka
    var armHold = 0.5             // shaka hold to arm / disarm
    var palmArmHold = 1.2         // still open palm hold (palmOrShaka style)
    var armTimeout = 8.0          // auto-disarm after this long with no action
    var stayArmed = false         // keep armed after an action (timer restarts)

    // Swipes
    var sensitivity = SwipeSensitivity.medium
    var swipeWindow = 0.5         // rolling window of palm positions
    var swipeCooldown = 1.0       // no swipe at all for this long after one
    var returnBlock = 1.3         // opposite-direction swipe (the return stroke) ignored this long
    var dropoutBridge = 0.25      // tracking gaps shorter than this keep the trail
    var jumpLimit = 0.22          // palm teleporting this far in one frame = a different hand / glitch
    var rearmAbsence = 0.45       // hand must be gone this long to re-prime (single-frame misses don't count)

    // ---- Outputs for the UI ----
    private(set) var pose: HandPose? = nil
    private(set) var holdProgress: Double = 0      // static gesture hold, 0..1
    private(set) var armProgress: Double = 0       // arm/disarm gesture hold, 0..1
    private(set) var primed = true                 // static gestures need an open hand between uses
    private(set) var handVisible = false
    private(set) var isArmed = false
    private var armedUntil = 0.0
    private var lastT = 0.0

    // ---- State ----
    private var fingerUp = [false, false, false, false]
    private var candidate: HandPose? = nil
    private var candidateCount = 0
    private var poseSince = 0.0
    private var anchor: LM? = nil
    private var stillSince = 0.0
    private var stillAnchor: LM? = nil
    private var cooldownUntil = 0.0
    private var trail: [(t: Double, x: Double, y: Double)] = []
    private var lastSeen = -1.0
    private var lastSwipeAt = -10.0
    private var lastSwipeDir = 0
    private var armGestureLatched = false          // arm pose must be released before it toggles again

    var active: Bool { !requireArming || isArmed }
    func armRemaining(_ t: Double) -> Double { isArmed ? max(0, armedUntil - t) : 0 }

    static func dist(_ a: LM, _ b: LM) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// Rotation-tolerant classifier with per-finger hysteresis.
    func classify(_ lm: [LM]) -> HandPose {
        let w = lm[0]
        let fingers = [(6, 8), (10, 12), (14, 16), (18, 20)]
        var count = 0
        for (i, (pip, tip)) in fingers.enumerated() {
            let ratio = GestureEngine.dist(lm[tip], w) / max(GestureEngine.dist(lm[pip], w), 1e-6)
            fingerUp[i] = fingerUp[i] ? ratio > 0.97 : ratio > 1.06
            if fingerUp[i] { count += 1 }
        }
        let handSize = max(GestureEngine.dist(lm[9], w), 1e-6)
        if fingerUp == [false, false, false, true] {
            // Only the pinky up: thumb out = 🤙 shaka (arm/disarm); otherwise ignore (was "1 finger" → Safari by accident).
            return GestureEngine.dist(lm[4], lm[9]) > handSize * 0.7 ? .shaka : .other
        }
        if count == 0 { return .fist }
        if count < 4 { return .fingers(count) }
        let thumbOut = GestureEngine.dist(lm[4], lm[17]) > handSize * thumbOutRatio
        return thumbOut ? .open : .fingers(4)
    }

    static func palm(_ lm: [LM]) -> LM {
        let ids = [0, 5, 9, 13, 17]
        return LM(x: ids.map { lm[$0].x }.reduce(0, +) / 5, y: ids.map { lm[$0].y }.reduce(0, +) / 5)
    }

    func reset() {
        pose = nil; candidate = nil; candidateCount = 0; holdProgress = 0; armProgress = 0
        anchor = nil; stillAnchor = nil; trail = []; primed = true; handVisible = false; armGestureLatched = false
    }

    // MARK: arming

    func arm(_ t: Double) { isArmed = true; armedUntil = t + armTimeout; primed = true; trail = []; poseSince = t }
    func disarm() { isArmed = false; holdProgress = 0; trail = [] }

    private func armEvents(_ t: Double, palm p: LM) -> EngineEvent? {
        guard requireArming, let cur = pose else { armProgress = 0; return nil }
        if cur == .shaka {
            if armGestureLatched { armProgress = 0; return nil }
            let held = t - poseSince
            armProgress = min(1, held / armHold)
            if held >= armHold {
                armGestureLatched = true; armProgress = 0
                if isArmed { disarm(); return .disarmed("gesture") }
                arm(t); return .armed
            }
            return nil
        }
        armGestureLatched = false
        if !isArmed && armStyle == .palmOrShaka && cur == .open {
            // Still, open palm facing the camera: palm must barely move for palmArmHold.
            if let a = stillAnchor, GestureEngine.dist(p, a) < 0.035 {
                armProgress = min(1, (t - stillSince) / palmArmHold)
                if t - stillSince >= palmArmHold { stillAnchor = nil; armProgress = 0; arm(t); return .armed }
            } else { stillAnchor = p; stillSince = t; armProgress = 0 }
            return nil
        }
        stillAnchor = nil; armProgress = 0
        return nil
    }

    // MARK: swipes

    /// Looks back from the newest sample over one consistent-direction stroke.
    private func detectSwipe(_ t: Double) -> GestureAction? {
        guard trail.count >= 3, let last = trail.last else { return nil }
        let prm = sensitivity.params
        // overall direction from the most recent motion
        var dir = 0
        var startIdx = trail.count - 1
        var i = trail.count - 2
        var against = 0.0
        while i >= 0 {
            let step = trail[i + 1].x - trail[i].x
            if dir == 0 { if abs(step) > 0.004 { dir = step > 0 ? 1 : -1 } else { startIdx = i; i -= 1; continue } }
            if Double(dir) * step < -0.012 { against += -Double(dir) * step }
            if against > 0.03 { break }                 // direction reversed: stroke starts after this
            startIdx = i
            i -= 1
        }
        guard dir != 0 else { return nil }
        // trim the still part before the hand started moving
        while startIdx < trail.count - 2 && abs(trail[startIdx + 1].x - trail[startIdx].x) < 0.004 { startIdx += 1 }
        let s = trail[startIdx]
        let dx = last.x - s.x, dy = last.y - s.y, dt = last.t - s.t
        guard dt >= 0.08, Double(dir) * dx > 0 else { return nil }
        guard abs(dx) >= prm.dx, abs(dx) / dt >= prm.speed, abs(dx) >= prm.ratio * abs(dy) else { return nil }
        // the motion must be steady: most steps in the swipe direction
        let steps = (startIdx..<(trail.count - 1)).map { trail[$0 + 1].x - trail[$0].x }
        let moving = steps.filter { abs($0) >= 0.004 }
        let good = moving.filter { Double(dir) * $0 > 0 }.count
        guard moving.count >= 2, Double(good) >= 0.75 * Double(moving.count) else { return nil }
        // cooldown, and the return stroke (opposite direction) is ignored for longer
        if dir != lastSwipeDir && t - lastSwipeAt < returnBlock {
            // the hand coming back (or waving): ignore it and restart the cooldown so waving can't re-fire
            trail = []; lastSwipeAt = t; return nil
        }
        if t - lastSwipeAt < swipeCooldown { return nil }
        lastSwipeAt = t; lastSwipeDir = dir
        trail = []
        return dir > 0 ? .minimize : .restore
    }

    // MARK: main update

    /// Feed one frame (nil = no hand). `t` in seconds.
    func update(_ lm: [LM]?, t: Double) -> EngineEvent? {
        lastT = t
        if isArmed && requireArming && t > armedUntil && holdProgress == 0 { disarm(); return .disarmed("timeout") }
        guard let lm = lm, lm.count >= 21 else {
            handVisible = false
            holdProgress = 0; armProgress = 0
            if lastSeen >= 0 && t - lastSeen > dropoutBridge { trail = [] }
            if lastSeen < 0 || t - lastSeen > rearmAbsence {
                primed = true; pose = nil; candidate = nil; candidateCount = 0; armGestureLatched = false
            }
            return nil
        }
        handVisible = true
        let gap = lastSeen < 0 ? 1 : t - lastSeen
        lastSeen = t
        let raw = classify(lm)
        let p = GestureEngine.palm(lm)

        if raw == candidate { candidateCount += 1 } else { candidate = raw; candidateCount = 1 }
        if candidateCount >= stableFrames && raw != pose { pose = raw; poseSince = t; anchor = p }
        if let a = anchor, GestureEngine.dist(p, a) > anchorDrift { poseSince = t; anchor = p }
        if pose == .open { primed = true }

        if let ev = armEvents(t, palm: p) { return ev }
        guard active else { holdProgress = 0; trail = []; return nil }

        // ---- swipe: palm centre, mirrored so "right" is your right ----
        let mx = 1 - p.x
        if let l = trail.last, hypot(mx - l.x, p.y - l.y) > jumpLimit * max(1, gap / 0.05) {
            trail = []   // teleport: another hand or a tracking glitch, not a swipe
        }
        trail.append((t, mx, p.y))
        while trail.count > 1 && t - trail[0].t > swipeWindow { trail.removeFirst() }
        // don't swipe out of a deliberate hold (hand was held still in a gesture pose)
        let holdingStill = holdProgress > 0.5
        if !holdingStill, let s = detectSwipe(t) {
            poseSince = t; holdProgress = 0
            if enabled.contains(s) { return fire(s, t) }
            return nil
        }

        // ---- static gestures ----
        guard let cur = pose, let action = GestureAction.forPose(cur), enabled.contains(action) else {
            holdProgress = 0; return nil
        }
        let ready = primed && t > cooldownUntil && t - lastSwipeAt > swipeCooldown
        let held = t - poseSince
        holdProgress = ready ? min(1, held / holdSeconds) : 0
        if ready && held >= holdSeconds {
            primed = false
            holdProgress = 0
            return fire(action, t)
        }
        return nil
    }

    private func fire(_ a: GestureAction, _ t: Double) -> EngineEvent {
        cooldownUntil = t + cooldown
        if requireArming {
            if stayArmed { armedUntil = t + armTimeout } else { isArmed = false }
        }
        return .action(a)
    }
}
