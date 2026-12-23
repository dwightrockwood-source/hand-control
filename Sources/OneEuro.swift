import Foundation

/// One Euro filter (Casiez et al.): smooth when still, responsive when moving.
struct OneEuro {
    var minCutoff = 1.2, beta = 2.5, dCutoff = 1.0
    private var x: Double? = nil, dx = 0.0, t = 0.0
    init(minCutoff: Double = 1.2, beta: Double = 2.5) { self.minCutoff = minCutoff; self.beta = beta }
    private static func alpha(_ cutoff: Double, _ dt: Double) -> Double { let r = 2 * .pi * cutoff * dt; return r / (r + 1) }
    mutating func filter(_ v: Double, _ now: Double) -> Double {
        guard let prev = x, now > t else { x = v; t = now; return v }
        let dt = min(0.2, now - t); t = now
        dx += OneEuro.alpha(dCutoff, dt) * ((v - prev) / dt - dx)
        let nv = prev + OneEuro.alpha(minCutoff + beta * abs(dx), dt) * (v - prev)
        x = nv
        return nv
    }
    mutating func reset() { x = nil; dx = 0 }
}

/// Smooths all 21 landmarks of one hand.
struct HandSmoother {
    private var fx = [OneEuro](repeating: OneEuro(), count: 21)
    private var fy = [OneEuro](repeating: OneEuro(), count: 21)
    private var lastT = -1.0
    mutating func apply(_ lm: [LM], _ t: Double) -> [LM] {
        if lastT >= 0 && t - lastT > 0.5 { reset() }   // hand came back: don't glide in from old spot
        lastT = t
        return lm.enumerated().map { i, p in LM(x: fx[i].filter(p.x, t), y: fy[i].filter(p.y, t)) }
    }
    mutating func reset() { for i in 0..<21 { fx[i].reset(); fy[i].reset() } }
}
