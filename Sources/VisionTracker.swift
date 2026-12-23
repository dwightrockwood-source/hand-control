// VisionTracker.swift — on-device hand & body tracking with Apple's Vision framework.
// No network, no Google: VNDetectHumanHandPoseRequest / VNDetectHumanBodyPoseRequest run
// on the Mac's Neural Engine/GPU. Output uses MediaPipe's landmark numbering so the
// games (written for MediaPipe) work unchanged. Coordinates: 0..1, origin top-left,
// raw (un-mirrored) image — exactly what MediaPipe returned.
import Foundation
import Vision
import CoreImage
import ImageIO

struct TrackedItem {
    var points: [(Double, Double, Double)]   // x, y, confidence
    var side: String? = nil
    var score: Double = 1
}

final class VisionTracker {
    private let handReq = VNDetectHumanHandPoseRequest()
    private let bodyReq = VNDetectHumanBodyPoseRequest()

    typealias HJ = VNHumanHandPoseObservation.JointName
    static let handOrder: [HJ] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    func hands(_ handler: VNImageRequestHandler, max: Int) -> [TrackedItem] {
        handReq.maximumHandCount = max
        do { try handler.perform([handReq]) } catch { return [] }
        var out: [TrackedItem] = []
        for obs in handReq.results ?? [] {
            guard let pts = try? obs.recognizedPoints(.all) else { continue }
            var arr = [(Double, Double, Double)?](repeating: nil, count: 21)
            var good = 0
            for (i, j) in VisionTracker.handOrder.enumerated() {
                if let p = pts[j], p.confidence > 0.1 {
                    arr[i] = (Double(p.location.x), 1 - Double(p.location.y), Double(p.confidence))
                    if p.confidence > 0.3 { good += 1 }
                }
            }
            if good < 12 { continue }  // too unsure — better no hand than a wrong one
            // Fill missing joints from the joint below them in the same finger (or the wrist).
            if arr[0] == nil {
                let m = [5, 9, 13, 17].compactMap { arr[$0] }
                guard !m.isEmpty else { continue }
                arr[0] = (m.map { $0.0 }.reduce(0, +) / Double(m.count), m.map { $0.1 }.reduce(0, +) / Double(m.count), 0.05)
            }
            for i in 1..<21 where arr[i] == nil {
                let base = (i - 1) % 4 == 0 ? 0 : i - 1
                if let b = arr[base] { arr[i] = (b.0, b.1, 0.05) }
            }
            let side: String
            switch obs.chirality { case .left: side = "Left"; case .right: side = "Right"; default: side = "Unknown" }
            out.append(TrackedItem(points: arr.map { $0! }, side: side, score: Double(obs.confidence)))
        }
        return out
    }

    typealias BJ = VNHumanBodyPoseObservation.JointName

    func bodies(_ handler: VNImageRequestHandler, max: Int) -> [TrackedItem] {
        do { try handler.perform([bodyReq]) } catch { return [] }
        var out: [TrackedItem] = []
        for obs in (bodyReq.results ?? []).prefix(max) {
            guard let pts = try? obs.recognizedPoints(.all) else { continue }
            func g(_ j: BJ) -> (Double, Double, Double)? {
                guard let p = pts[j], p.confidence > 0.1 else { return nil }
                return (Double(p.location.x), 1 - Double(p.location.y), Double(p.confidence))
            }
            var L: [BJ: (Double, Double, Double)] = [:]
            for j: BJ in [.nose, .leftEye, .rightEye, .leftEar, .rightEar, .leftShoulder, .rightShoulder,
                          .leftElbow, .rightElbow, .leftWrist, .rightWrist, .leftHip, .rightHip,
                          .leftKnee, .rightKnee, .leftAnkle, .rightAnkle, .neck, .root] { L[j] = g(j) }
            // MediaPipe convention: "left" = the person's left, which (facing the camera) sits at
            // larger x in the raw image. Enforce it so games' 15/16, 23/24 etc. are never swapped.
            if let ls = L[.leftShoulder], let rs = L[.rightShoulder], ls.0 < rs.0 {
                let pairs: [(BJ, BJ)] = [(.leftEye, .rightEye), (.leftEar, .rightEar), (.leftShoulder, .rightShoulder),
                    (.leftElbow, .rightElbow), (.leftWrist, .rightWrist), (.leftHip, .rightHip),
                    (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle)]
                for (a, b) in pairs { let t = L[a]; L[a] = L[b]; L[b] = t }
            }
            if L[.leftShoulder] == nil && L[.rightShoulder] == nil && L[.nose] == nil { continue }
            // Hips are often off-screen at a laptop: estimate them under the shoulders (low visibility).
            if let ls = L[.leftShoulder], let rs = L[.rightShoulder] {
                let w = abs(ls.0 - rs.0)
                if L[.leftHip] == nil { L[.leftHip] = (ls.0 - w * 0.1, min(1.3, ls.1 + w * 1.5), 0.2) }
                if L[.rightHip] == nil { L[.rightHip] = (rs.0 + w * 0.1, min(1.3, rs.1 + w * 1.5), 0.2) }
            }
            let anchor = L[.nose] ?? L[.neck] ?? L[.leftShoulder] ?? L[.rightShoulder]!
            func pt(_ j: BJ) -> (Double, Double, Double) { L[j] ?? (anchor.0, anchor.1, 0) }
            // Hand points 17-22 (pinky/index/thumb): extend forearm past the wrist.
            func handPt(_ wrist: BJ, _ elbow: BJ, _ k: Double, _ side: Double) -> (Double, Double, Double) {
                guard let w = L[wrist] else { return pt(wrist) }
                guard let e = L[elbow] else { return (w.0, w.1, w.2 * 0.8) }
                let dx = w.0 - e.0, dy = w.1 - e.1
                return (w.0 + dx * k - dy * side, w.1 + dy * k + dx * side, w.2 * 0.9)
            }
            let nose = pt(.nose)
            var lm = [(Double, Double, Double)](repeating: (0, 0, 0), count: 33)
            lm[0] = nose
            lm[1] = pt(.leftEye); lm[2] = pt(.leftEye); lm[3] = pt(.leftEye)
            lm[4] = pt(.rightEye); lm[5] = pt(.rightEye); lm[6] = pt(.rightEye)
            lm[7] = pt(.leftEar); lm[8] = pt(.rightEar)
            let eyeGap = abs(pt(.leftEye).0 - pt(.rightEye).0)
            lm[9] = (nose.0 + eyeGap * 0.25, nose.1 + eyeGap * 0.6, nose.2 * 0.8)
            lm[10] = (nose.0 - eyeGap * 0.25, nose.1 + eyeGap * 0.6, nose.2 * 0.8)
            lm[11] = pt(.leftShoulder); lm[12] = pt(.rightShoulder)
            lm[13] = pt(.leftElbow); lm[14] = pt(.rightElbow)
            lm[15] = pt(.leftWrist); lm[16] = pt(.rightWrist)
            lm[17] = handPt(.leftWrist, .leftElbow, 0.25, 0.06)   // left pinky
            lm[18] = handPt(.rightWrist, .rightElbow, 0.25, -0.06) // right pinky
            lm[19] = handPt(.leftWrist, .leftElbow, 0.28, -0.04)  // left index
            lm[20] = handPt(.rightWrist, .rightElbow, 0.28, 0.04) // right index
            lm[21] = handPt(.leftWrist, .leftElbow, 0.12, -0.08)  // left thumb
            lm[22] = handPt(.rightWrist, .rightElbow, 0.12, 0.08) // right thumb
            lm[23] = pt(.leftHip); lm[24] = pt(.rightHip)
            lm[25] = pt(.leftKnee); lm[26] = pt(.rightKnee)
            lm[27] = pt(.leftAnkle); lm[28] = pt(.rightAnkle)
            lm[29] = lm[27]; lm[30] = lm[28]; lm[31] = lm[27]; lm[32] = lm[28]
            out.append(TrackedItem(points: lm, score: Double(obs.confidence)))
        }
        return out
    }

    /// Run on a JPEG sent by a game page. mode 1 = hands, 2 = bodies.
    func process(jpeg: Data, mode: UInt8, max: Int) -> [TrackedItem] {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return [] }
        let handler = VNImageRequestHandler(cgImage: img, orientation: .up, options: [:])
        return mode == 2 ? bodies(handler, max: max) : hands(handler, max: max)
    }

    static func json(id: UInt32, items: [TrackedItem], ms: Double) -> Data {
        var s = "{\"id\":\(id),\"ms\":\(String(format: "%.1f", ms)),\"items\":["
        for (k, it) in items.enumerated() {
            if k > 0 { s += "," }
            s += "{\"score\":\(String(format: "%.3f", it.score))"
            if let side = it.side { s += ",\"side\":\"\(side)\"" }
            s += ",\"lm\":["
            s += it.points.map { String(format: "[%.4f,%.4f,%.2f]", $0.0, $0.1, $0.2) }.joined(separator: ",")
            s += "]}"
        }
        s += "]}"
        return Data(s.utf8)
    }
}
