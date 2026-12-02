// 検索結果用動画（3:2）試作: 線画の人や生き物たちが、いろんな方向から歩いてくる。
// 3Dの骨格を歩かせ、体の外周だけを手描き風の白線で描く。胸ではアプリの心臓が、その生き物の速さで脈打つ。文字なし・10秒ループ。
// 遠くの闇から現れ、カメラの横や画面の端を通り抜けて出ていく（途中でフェードして消さない）。
// usage: kodo_walk <Assets.xcassets> <out.mp4|out.mov> <width> <height> [--stills <dir>]
import AppKit
import AVFoundation
import CoreImage

let args = CommandLine.arguments
let assetsDir = args[1], outPath = args[2]
let W = Int(args[3])!, H = Int(args[4])!
let stillsDir: String? = args.firstIndex(of: "--stills").map { args[$0 + 1] }
let k = Double(W) / 3840.0

let fps = 30
let silhouette = true                   // true: 外周だけの一本線 / false: 腕や脚ごとに輪郭を描く
let boilFPS = 10.0                      // 輪郭線を描き直す（プルプルさせる）回数／秒
let wobbleM = 0.010                     // 線の揺れ幅（m）。体の大きさに比例させる
let duration = 10.0
let frameCount = Int(duration * Double(fps))

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func makeCtx(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
}
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = max(0, min(1, (x - e0) / (e1 - e0))); return t * t * (3 - 2 * t)
}
func frac(_ x: Double) -> Double { x - floor(x) }

// ---- アプリの心臓（human_1〜4 の赤い部分）を借りる
struct HeartCel { let img: CGImage; let c: CGPoint; let r: Double }
func heartCel(_ path: String) -> HeartCel {
    let rep = NSBitmapImageRep(data: NSImage(contentsOfFile: path)!.tiffRepresentation!)!
    let sw = rep.pixelsWide, sh = rep.pixelsHigh
    let ctx = makeCtx(sw, sh)
    ctx.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: sw, height: sh))
    let bpr = ctx.bytesPerRow
    let p = ctx.data!.bindMemory(to: UInt8.self, capacity: bpr * sh)
    var area = 0.0, hx = 0.0, hy = 0.0
    for y in 0..<sh { for x in 0..<sw {
        let i = y * bpr + x * 4
        let b = Int(p[i]), a = Int(p[i+3])
        if a > 0 && b * 100 < a * 85 {
            let w = Double(a) / 255; area += w; hx += Double(x) * w; hy += Double(y) * w
        } else { p[i] = 0; p[i+1] = 0; p[i+2] = 0; p[i+3] = 0 }
    }}
    return HeartCel(img: ctx.makeImage()!, c: CGPoint(x: hx / area, y: hy / area), r: (area / .pi).squareRoot())
}
let heartCels = (1...4).map { heartCel("\(assetsDir)/human_\($0).imageset/human_\($0).png") }
let heartSeq = [0, 1, 2, 3, 2, 1]             // アプリと同じ 1→2→3→4→3→2
let heartRef = heartCels.map { $0.r }.max()!
func pulse(_ p: Double, _ a: Double) -> Double { p <= 0 ? 0 : (p / a) * exp(1 - p / a) }

// ---- 空間（3840x2560基準、左上原点）
// 望遠ぎみ・低めのカメラ: 足元の位置はそのままに、体を大きく写す（スマホの小さな表示でも何の生き物か分かるように）
let focal = 3600 * k
let horizonY = 900 * k
let camH = 1.2
let cx = 1920 * k
struct V3 { var x, y, z: Double
    static func + (a: V3, b: V3) -> V3 { V3(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func * (a: V3, s: Double) -> V3 { V3(x: a.x * s, y: a.y * s, z: a.z * s) }
}
func project(_ p: V3) -> CGPoint { CGPoint(x: cx + focal * p.x / p.z, y: horizonY + focal * (camH - p.y) / p.z) }

// ---- 体: 3Dの球をつないだ「カプセル」の集まり
struct Ball { let p: V3; let r: Double }
struct Part { let balls: [Ball]; let seed: Int }        // balls の凸包が1つの部位
struct Group { var parts: [Part] }                       // 1つの輪郭として描く単位

struct Body { let s: Double; let shoulder: Double; let hip: Double }
// 骨格を組む。ローカル座標: x=本人の右, y=上, z=前。p: 右脚の歩行位相 0..1, A: 股関節の振り幅
struct Figure { let core: Group; let legs: [Group]; let arms: [Group] }
func pose(_ b: Body, p: Double, A: Double) -> (fig: Figure, heart: V3) {
    let s = b.s
    let deg = Double.pi / 180
    func wrapD(_ a: Double, _ c: Double) -> Double { let d = frac(a - c + 0.5) - 0.5; return d }
    struct LegPose { let hipJ: V3; let knee: V3; let ankle: V3; let heel: V3; let toe: V3 }
    func leg(_ side: Double, _ ph: Double) -> LegPose {
        let th = A * sin(2 * .pi * ph)                                  // 前が正
        let kn = (5 + 58 * exp(-pow(wrapD(ph, 0.93) / 0.11, 2)) + 12 * exp(-pow(wrapD(ph, 0.40) / 0.08, 2))) * deg
        let hipJ = V3(x: side * b.hip * 0.9, y: 0, z: 0)
        let thigh = 0.45 * s, shin = 0.43 * s
        let knee = hipJ + V3(x: 0, y: -cos(th), z: sin(th)) * thigh
        let sa = th - kn
        let ankle = knee + V3(x: 0, y: -cos(sa), z: sin(sa)) * shin
        // 足首: 地面にほぼ平行、蹴り出しでかかとが上がる
        let toeOff = 18 * deg * exp(-pow(wrapD(ph, 0.72) / 0.07, 2))
        let fa = toeOff
        let heel = ankle + V3(x: 0, y: -0.05 * s, z: -0.05 * s)
        let toe = ankle + V3(x: side * 0.012, y: -0.06 * s - sin(fa) * 0.0, z: 0.17 * s * cos(fa))
        let heelUp = heel + V3(x: 0, y: sin(fa) * 0.08 * s, z: 0)
        return LegPose(hipJ: hipJ, knee: knee, ankle: ankle, heel: heelUp, toe: toe)
    }
    let R = leg(1, p), L = leg(-1, p + 0.5)
    // 一番低い足が地面に着くように腰の高さを決める（これで自然に上下に弾む）
    let lowest = min(R.heel.y, R.toe.y, L.heel.y, L.toe.y) - 0.03 * s
    let lift = -lowest
    func up(_ v: V3) -> V3 { V3(x: v.x, y: v.y + lift, z: v.z) }

    // 胴は腰と逆にわずかにひねる
    let twist = 5 * deg * sin(2 * .pi * p)
    func torsoP(_ x: Double, _ y: Double, _ z: Double) -> V3 {
        let tw = twist * smooth(0.1, 0.45, y / s)
        return up(V3(x: x * cos(tw) + z * sin(tw), y: y, z: -x * sin(tw) + z * cos(tw)))
    }
    let sh = b.shoulder
    // 胴は「骨盤」と「胸」の2つの凸包をつないで、くびれを作る
    var core: [Part] = []
    core.append(Part(balls: [Ball(p: torsoP(0.07 * s, 0.03 * s, 0), r: 0.09 * s), Ball(p: torsoP(-0.07 * s, 0.03 * s, 0), r: 0.09 * s),
                             Ball(p: torsoP(0, 0.17 * s, 0.0), r: 0.10 * s)], seed: 1))
    core.append(Part(balls: [Ball(p: torsoP(0, 0.19 * s, 0.0), r: 0.10 * s),
                             Ball(p: torsoP(0.07 * s, 0.33 * s, 0.01 * s), r: 0.112 * s), Ball(p: torsoP(-0.07 * s, 0.33 * s, 0.01 * s), r: 0.112 * s),
                             Ball(p: torsoP(sh, 0.455 * s, -0.01 * s), r: 0.055 * s), Ball(p: torsoP(-sh, 0.455 * s, -0.01 * s), r: 0.055 * s),
                             Ball(p: torsoP(0, 0.49 * s, -0.01 * s), r: 0.065 * s)], seed: 4))
    core.append(Part(balls: [Ball(p: torsoP(0, 0.47 * s, 0), r: 0.05 * s), Ball(p: torsoP(0, 0.58 * s, 0.01 * s), r: 0.043 * s)], seed: 2))
    core.append(Part(balls: [Ball(p: torsoP(0, 0.70 * s, 0.0), r: 0.095 * s), Ball(p: torsoP(0, 0.635 * s, 0.025 * s), r: 0.072 * s)], seed: 3))
    // 脚は1本ずつ輪郭を持たせる（正面から見ても2本に分かれる）
    // 太ももの付け根だけは胴の輪郭に含めて、腰に横線が出ないようにする
    var legs: [Group] = []
    for (i, l) in [R, L].enumerated() {
        let hj = up(l.hipJ), kn = up(l.knee)
        core.append(Part(balls: [Ball(p: hj, r: 0.08 * s), Ball(p: hj + (kn + hj * -1) * 0.3, r: 0.072 * s)], seed: 30 + i))
        legs.append(Group(parts: [
            Part(balls: [Ball(p: up(l.hipJ), r: 0.078 * s), Ball(p: up(l.knee), r: 0.052 * s)], seed: 10 + i * 3),
            Part(balls: [Ball(p: up(l.knee), r: 0.052 * s), Ball(p: up(l.ankle), r: 0.034 * s)], seed: 11 + i * 3),
            Part(balls: [Ball(p: up(l.heel), r: 0.032 * s), Ball(p: up(l.ankle), r: 0.034 * s), Ball(p: up(l.toe), r: 0.025 * s)], seed: 12 + i * 3)]))
    }
    // 腕: 同じ側の脚と逆に振る
    var arms: [Group] = []
    for (i, side) in [1.0, -1.0].enumerated() {
        let legPh = side > 0 ? p : p + 0.5
        let a = -0.8 * A * sin(2 * .pi * legPh)
        let ab = 10 * deg
        let elbowFlex = (12 + 22 * max(0, sin(a / max(A, 0.01) * .pi / 2))) * deg
        let shJ = torsoP(side * (sh + 0.01 * s), 0.45 * s, -0.01 * s)
        let upper = 0.30 * s, fore = 0.27 * s
        let elbow = shJ + V3(x: side * sin(ab) * cos(a), y: -cos(ab) * cos(a), z: sin(a)) * upper
        let fa = a + elbowFlex
        let wrist = elbow + V3(x: side * sin(ab * 0.5) * cos(fa), y: -cos(fa), z: sin(fa)) * fore
        let hand = wrist + V3(x: side * 0.005, y: -cos(fa + 0.1), z: sin(fa + 0.1)) * (0.15 * s)
        arms.append(Group(parts: [
            Part(balls: [Ball(p: shJ, r: 0.052 * s), Ball(p: elbow, r: 0.04 * s)], seed: 20 + i * 3),
            Part(balls: [Ball(p: elbow, r: 0.039 * s), Ball(p: wrist, r: 0.028 * s)], seed: 21 + i * 3),
            Part(balls: [Ball(p: wrist, r: 0.03 * s), Ball(p: hand, r: 0.034 * s)], seed: 22 + i * 3)]))
    }
    let heart = torsoP(-0.045 * s, 0.36 * s, 0.06 * s)     // 本人の左胸
    return (Figure(core: Group(parts: core), legs: legs, arms: arms), heart)
}

// ---- 人間以外の生き物
enum Kind { case human, dog, cat, pony, lion, elephant, giraffe, chicken, penguin, trex }
// height: 背の高さ / radius: 体の長さの半分 / leg: 脚の付け根の高さ / strideK: 接地中に足が動く距離（脚の長さ比）
// beats: 10秒の拍数（アプリの安静時の心拍間隔に近い、ループする数）
struct Info { let height, radius, heartR, leg, strideK, duty: Double; let beats: Int }
let infos: [Kind: Info] = [
    .human:    Info(height: 1.75, radius: 0.45, heartR: 0.075, leg: 0.88, strideK: 0,    duty: 0.6,  beats: 12),  // 0.85s
    .dog:      Info(height: 0.68, radius: 0.60, heartR: 0.040, leg: 0.42, strideK: 1.0,  duty: 0.65, beats: 14),  // 0.7s
    .cat:      Info(height: 0.33, radius: 0.36, heartR: 0.025, leg: 0.20, strideK: 1.1,  duty: 0.65, beats: 20),  // 0.5s
    .pony:     Info(height: 1.45, radius: 1.00, heartR: 0.100, leg: 0.85, strideK: 0.75, duty: 0.65, beats: 7),   // 1.5s
    .lion:     Info(height: 1.15, radius: 1.35, heartR: 0.075, leg: 0.62, strideK: 0.95, duty: 0.65, beats: 7),   // 1.4s
    .elephant: Info(height: 3.00, radius: 2.40, heartR: 0.200, leg: 1.70, strideK: 0.7,  duty: 0.68, beats: 3),   // 3s
    .giraffe:  Info(height: 4.80, radius: 1.70, heartR: 0.150, leg: 2.20, strideK: 0.75, duty: 0.65, beats: 11),  // 0.9s
    .chicken:  Info(height: 0.50, radius: 0.26, heartR: 0.028, leg: 0.20, strideK: 1.1,  duty: 0.6,  beats: 33),  // 0.3s
    .penguin:  Info(height: 1.00, radius: 0.30, heartR: 0.045, leg: 0.13, strideK: 1.0,  duty: 0.6,  beats: 12),  // 0.8s
    .trex:     Info(height: 4.20, radius: 4.50, heartR: 0.320, leg: 2.50, strideK: 0.9,  duty: 0.6,  beats: 6),   // 1.8s
]
struct Rig { var parts: [Part]; var heart: V3
    func scaled(_ s: Double) -> Rig {
        Rig(parts: parts.map { Part(balls: $0.balls.map { Ball(p: $0.p * s, r: $0.r * s) }, seed: $0.seed) }, heart: heart * s)
    }
}
func B(_ x: Double, _ y: Double, _ z: Double, _ r: Double) -> Ball { Ball(p: V3(x: x, y: y, z: z), r: r) }
// 脚1本。接地中の足先は体に対して一定の速さで後ろへ動く（＝地面に対して止まる）。遊脚では持ち上げて前へ戻す。
// 接地中は脚をほぼまっすぐ（長さをわずかに伸び縮みさせる）、遊脚では関節を曲げる。bend>0: 関節が前に出る
func walkLeg(hip: V3, footY: Double, split: Double, bend: Double, ph: Double, stride: Double, duty: Double, lift: Double) -> (knee: V3, foot: V3) {
    let Hh = hip.y - footY
    let p = frac(ph)
    var fz = 0.0, fy = 0.0, total = 0.0
    if p < duty { fz = stride * (0.5 - p / duty); total = hypot(Hh, fz) }
    else {
        let u = (p - duty) / (1 - duty)
        fz = stride * (-0.5 + u * u * (3 - 2 * u)); fy = lift * sin(.pi * u); total = hypot(Hh, stride / 2)
    }
    total *= 1.004
    let foot = V3(x: hip.x, y: footY + fy, z: hip.z + fz)
    let dy = foot.y - hip.y, dz = foot.z - hip.z, d = max(1e-6, hypot(dy, dz))
    let a = total * split, b = total - a
    let x0 = (a * a - b * b + d * d) / (2 * d)
    let h = max(0, a * a - x0 * x0).squareRoot()
    let ay = dy / d, az = dz / d
    let knee = V3(x: hip.x, y: hip.y + ay * x0 + bend * az * h, z: hip.z + az * x0 - bend * ay * h)
    return (knee, foot)
}

// 四つ足（イヌ・ネコ・ポニー・ライオン・ゾウ・キリン）。角度は度
struct Quad {
    let legF, legH, len, chestR, bellyR, rumpR, halfW: Double      // 前脚・後脚の付け根の高さ、肩〜腰、胴の太さ、脚の左右の開き
    let legR: (Double, Double, Double)                             // 脚の太さ: 付け根・関節・足先
    let neckLen, neckAng, neckR0, neckR1: Double
    let headR, snoutLen, snoutR: Double
    let earLen, earR, earOut: Double                               // earOut 0: 上に立つ 〜 1: 横に張る
    let tailLen, tailAng, tailR, tailCurl, tuft: Double            // tailAng: 水平後ろ向きから上が正
    var trunk = 0.0, mane = 0.0
}
let quads: [Kind: Quad] = [
    .dog: Quad(legF: 0.42, legH: 0.42, len: 0.52, chestR: 0.16, bellyR: 0.125, rumpR: 0.135, halfW: 0.075, legR: (0.055, 0.032, 0.036),
               neckLen: 0.24, neckAng: 38, neckR0: 0.10, neckR1: 0.075, headR: 0.09, snoutLen: 0.14, snoutR: 0.048,
               earLen: 0.075, earR: 0.035, earOut: 0.35, tailLen: 0.34, tailAng: 35, tailR: 0.03, tailCurl: 25, tuft: 0),
    .cat: Quad(legF: 0.20, legH: 0.21, len: 0.30, chestR: 0.075, bellyR: 0.07, rumpR: 0.075, halfW: 0.04, legR: (0.03, 0.018, 0.02),
               neckLen: 0.10, neckAng: 30, neckR0: 0.052, neckR1: 0.046, headR: 0.056, snoutLen: 0.04, snoutR: 0.03,
               earLen: 0.05, earR: 0.024, earOut: 0.2, tailLen: 0.30, tailAng: 50, tailR: 0.018, tailCurl: 35, tuft: 0),
    .pony: Quad(legF: 0.85, legH: 0.85, len: 0.95, chestR: 0.30, bellyR: 0.30, rumpR: 0.30, halfW: 0.14, legR: (0.10, 0.055, 0.06),
                neckLen: 0.62, neckAng: 42, neckR0: 0.18, neckR1: 0.115, headR: 0.12, snoutLen: 0.28, snoutR: 0.075,
                earLen: 0.10, earR: 0.035, earOut: 0.15, tailLen: 0.75, tailAng: -60, tailR: 0.09, tailCurl: -15, tuft: 0),
    .lion: Quad(legF: 0.62, legH: 0.60, len: 0.95, chestR: 0.27, bellyR: 0.20, rumpR: 0.22, halfW: 0.13, legR: (0.10, 0.06, 0.07),
                neckLen: 0.30, neckAng: 20, neckR0: 0.25, neckR1: 0.22, headR: 0.19, snoutLen: 0.17, snoutR: 0.09,
                earLen: 0.05, earR: 0.05, earOut: 0.4, tailLen: 0.95, tailAng: -50, tailR: 0.035, tailCurl: 45, tuft: 0.06, mane: 0.30),
    .elephant: Quad(legF: 1.70, legH: 1.65, len: 1.90, chestR: 0.85, bellyR: 0.85, rumpR: 0.80, halfW: 0.45, legR: (0.28, 0.20, 0.21),
                    neckLen: 0.80, neckAng: 16, neckR0: 0.60, neckR1: 0.50, headR: 0.50, snoutLen: 0, snoutR: 0,
                    earLen: 0, earR: 0.46, earOut: 1, tailLen: 0.95, tailAng: -78, tailR: 0.05, tailCurl: 0, tuft: 0.07, trunk: 1.8),
    .giraffe: Quad(legF: 2.30, legH: 2.00, len: 1.50, chestR: 0.55, bellyR: 0.50, rumpR: 0.45, halfW: 0.28, legR: (0.15, 0.085, 0.095),
                   neckLen: 2.2, neckAng: 62, neckR0: 0.30, neckR1: 0.16, headR: 0.17, snoutLen: 0.32, snoutR: 0.10,
                   earLen: 0.16, earR: 0.035, earOut: 0.1, tailLen: 1.0, tailAng: -80, tailR: 0.04, tailCurl: 0, tuft: 0.07),
]
func quadRig(_ q: Quad, info: Info, p: Double, cycleDist: Double) -> Rig {
    let deg = Double.pi / 180
    var parts: [Part] = []
    let sway = sin(2 * .pi * p)
    let bob = 0.012 * q.legF * sin(4 * .pi * p)
    let chestY = q.legF + 0.3 * q.chestR + bob, rumpY = q.legH + 0.3 * q.rumpR - bob
    let zf = q.len / 2, zh = -q.len / 2
    parts.append(Part(balls: [B(0, chestY, zf, q.chestR), B(0, (chestY + rumpY) / 2 - 0.1 * q.bellyR, 0, q.bellyR), B(0, rumpY, zh, q.rumpR)], seed: 0))
    // 脚: 左後 → 左前 → 右後 → 右前 の順に着く（常歩）
    for (side, front, ph) in [(-1.0, false, 0.0), (-1.0, true, 0.25), (1.0, false, 0.5), (1.0, true, 0.75)] {
        let top = front ? q.legF + bob : q.legH - bob
        let hip = V3(x: side * q.halfW, y: top, z: front ? zf : zh)
        let l = walkLeg(hip: hip, footY: q.legR.2, split: 0.55, bend: front ? 1 : -1, ph: p + ph,
                        stride: info.duty * cycleDist, duty: info.duty, lift: 0.16 * (top - q.legR.2))
        parts.append(Part(balls: [Ball(p: hip, r: q.legR.0), Ball(p: l.knee, r: q.legR.1)], seed: 0))
        parts.append(Part(balls: [Ball(p: l.knee, r: q.legR.1), Ball(p: l.foot, r: q.legR.2)], seed: 0))
    }
    // 首と頭（歩みに合わせて小さくうなずく）
    let na = (q.neckAng + 2.5 * sin(4 * .pi * p)) * deg
    let nb = V3(x: 0, y: chestY + 0.35 * q.chestR, z: zf + 0.35 * q.chestR)
    let head = nb + V3(x: 0, y: sin(na), z: cos(na)) * q.neckLen
    parts.append(Part(balls: [Ball(p: nb, r: q.neckR0), Ball(p: head, r: q.neckR1)], seed: 0))
    var headBalls = [Ball(p: head, r: q.headR)]
    if q.snoutLen > 0 { headBalls.append(Ball(p: head + V3(x: 0, y: -0.35, z: 0.94) * q.snoutLen, r: q.snoutR)) }
    parts.append(Part(balls: headBalls, seed: 0))
    if q.mane > 0 { parts.append(Part(balls: [Ball(p: head + V3(x: 0, y: -0.25, z: -0.5) * q.headR, r: q.mane)], seed: 0)) }
    for side in [1.0, -1.0] {
        if q.trunk > 0 {     // ゾウの耳: 頭の横の大きな円盤
            parts.append(Part(balls: [Ball(p: head + V3(x: side * 1.0, y: 0.1, z: -0.5) * q.headR, r: q.earR)], seed: 0))
        } else {
            let base = head + V3(x: side * 0.55, y: 0.65, z: -0.2) * q.headR
            let n = hypot(q.earOut, 1 - q.earOut)
            let tip = base + V3(x: side * q.earOut / n, y: (1 - q.earOut) / n, z: 0) * q.earLen
            parts.append(Part(balls: [Ball(p: base, r: q.earR), Ball(p: tip, r: q.earR * 0.45)], seed: 0))
        }
    }
    if q.trunk > 0 {         // 鼻: ゆっくり前後に揺れる
        let sw = 0.05 * q.trunk * sin(2 * .pi * p + 0.6)
        let t0 = head + V3(x: 0, y: -0.2, z: 0.8) * q.headR
        let t1 = t0 + V3(x: 0, y: -0.42 * q.trunk, z: 0.22 * q.trunk + sw)
        let t2 = t1 + V3(x: 0, y: -0.36 * q.trunk, z: 0.06 * q.trunk + sw * 1.5)
        let t3 = t2 + V3(x: 0, y: -0.10 * q.trunk, z: 0.20 * q.trunk + sw * 2)      // 先は前へ巻く
        parts.append(Part(balls: [Ball(p: t0, r: 0.38 * q.headR), Ball(p: t1, r: 0.27 * q.headR)], seed: 0))
        parts.append(Part(balls: [Ball(p: t1, r: 0.27 * q.headR), Ball(p: t2, r: 0.19 * q.headR)], seed: 0))
        parts.append(Part(balls: [Ball(p: t2, r: 0.19 * q.headR), Ball(p: t3, r: 0.14 * q.headR)], seed: 0))
    }
    // しっぽ
    let ta = q.tailAng * deg, tb = (q.tailAng + q.tailCurl) * deg
    let t0 = V3(x: 0, y: rumpY + 0.35 * q.rumpR, z: zh - 0.75 * q.rumpR)
    let t1 = t0 + V3(x: 0.08 * sway, y: sin(ta) * 0.5, z: -cos(ta) * 0.5) * q.tailLen
    let t2 = t1 + V3(x: 0.14 * sway, y: sin(tb) * 0.5, z: -cos(tb) * 0.5) * q.tailLen
    parts.append(Part(balls: [Ball(p: t0, r: q.tailR), Ball(p: t1, r: q.tailR * 0.85)], seed: 0))
    parts.append(Part(balls: [Ball(p: t1, r: q.tailR * 0.85), Ball(p: t2, r: max(q.tailR * 0.6, q.tuft))], seed: 0))
    return Rig(parts: parts, heart: V3(x: -0.3 * q.chestR, y: chestY - 0.05 * q.chestR, z: zf - 0.12 * q.len))
}
// 二本足（ニワトリ・ペンギン・ティラノサウルス）。足首が後ろに折れる脚と、前に伸びる足指
func birdLegs(_ parts: inout [Part], info: Info, p: Double, cycleDist: Double, halfW: Double, hipY: Double,
              legR: (Double, Double, Double), toe: Double) {
    for (side, ph) in [(1.0, 0.0), (-1.0, 0.5)] {
        let hip = V3(x: side * halfW, y: hipY, z: 0)
        let l = walkLeg(hip: hip, footY: legR.2, split: 0.5, bend: -1, ph: p + ph,
                        stride: info.duty * cycleDist, duty: info.duty, lift: 0.22 * (hipY - legR.2))
        parts.append(Part(balls: [Ball(p: hip, r: legR.0), Ball(p: l.knee, r: legR.1)], seed: 0))
        parts.append(Part(balls: [Ball(p: l.knee, r: legR.1), Ball(p: l.foot, r: legR.2)], seed: 0))
        parts.append(Part(balls: [Ball(p: l.foot, r: legR.2), Ball(p: l.foot + V3(x: side * toe * 0.15, y: -legR.2 * 0.3, z: toe), r: legR.2 * 0.7)], seed: 0))
    }
}
func animalRig(_ kind: Kind, p: Double, cycleDist: Double) -> Rig {
    let info = infos[kind]!
    if let q = quads[kind] { return quadRig(q, info: info, p: p, cycleDist: cycleDist) }
    var parts: [Part] = []
    let sway = sin(2 * .pi * p)
    switch kind {
    case .chicken:
        birdLegs(&parts, info: info, p: p, cycleDist: cycleDist, halfW: 0.045, hipY: 0.2, legR: (0.045, 0.014, 0.014), toe: 0.06)
        let nod = 0.022 * sin(4 * .pi * p)          // 一歩ごとに首を前後に振る
        parts.append(Part(balls: [B(0, 0.27, -0.03, 0.105), B(0, 0.25, 0.08, 0.095), B(0, 0.34, -0.14, 0.05)], seed: 0))
        parts.append(Part(balls: [B(0, 0.33, -0.13, 0.05), B(0, 0.46, -0.21, 0.03)], seed: 0))
        parts.append(Part(balls: [B(0, 0.30, 0.12, 0.06), B(0, 0.42, 0.17 + nod, 0.04)], seed: 0))
        parts.append(Part(balls: [B(0, 0.43, 0.175 + nod, 0.042), B(0, 0.42, 0.24 + nod, 0.012)], seed: 0))
        parts.append(Part(balls: [B(0, 0.478, 0.165 + nod, 0.018)], seed: 0))
        return Rig(parts: parts, heart: V3(x: -0.03, y: 0.27, z: 0.07))
    case .penguin:
        birdLegs(&parts, info: info, p: p, cycleDist: cycleDist, halfW: 0.07, hipY: 0.13, legR: (0.05, 0.03, 0.03), toe: 0.09)
        // 着いている足の側へ体を傾けて、よちよち歩く
        let roll = 0.085 * sin(2 * .pi * (p - 0.05))
        func T(_ x: Double, _ y: Double, _ z: Double, _ r: Double) -> Ball { B(x + roll * (y - 0.1), y, z, r) }
        parts.append(Part(balls: [T(0, 0.30, 0, 0.17), T(0, 0.52, 0, 0.165), T(0, 0.72, 0, 0.12)], seed: 0))
        parts.append(Part(balls: [T(0, 0.72, 0, 0.12), T(0, 0.88, 0.02, 0.085)], seed: 0))
        parts.append(Part(balls: [T(0, 0.88, 0.08, 0.03), T(0, 0.87, 0.17, 0.012)], seed: 0))
        parts.append(Part(balls: [T(0, 0.20, -0.13, 0.05), T(0, 0.14, -0.20, 0.02)], seed: 0))
        for side in [1.0, -1.0] {
            let flap = 0.03 * (1 + side * sway)
            parts.append(Part(balls: [T(side * 0.16, 0.68, 0, 0.04), T(side * (0.21 + flap), 0.40, -0.02, 0.025)], seed: 0))
        }
        let h = T(-0.05, 0.55, 0.12, 0)
        return Rig(parts: parts, heart: h.p)
    default: // .trex
        birdLegs(&parts, info: info, p: p, cycleDist: cycleDist, halfW: 0.45, hipY: 2.5, legR: (0.45, 0.2, 0.16), toe: 0.55)
        let bob = 0.05 * sin(4 * .pi * p)
        parts.append(Part(balls: [B(0, 2.65, -0.2, 0.8), B(0, 2.75 + bob, 1.0, 0.72), B(0, 2.6, -1.3, 0.55)], seed: 0))
        parts.append(Part(balls: [B(0, 2.9 + bob, 1.5, 0.55), B(0, 3.45 + bob, 2.3, 0.42)], seed: 0))
        parts.append(Part(balls: [B(0, 3.5 + bob, 2.4, 0.42), B(0, 3.4 + bob, 3.3, 0.3)], seed: 0))
        parts.append(Part(balls: [B(0, 3.2 + bob, 2.5, 0.3), B(0, 3.12 + bob, 3.2, 0.2)], seed: 0))
        parts.append(Part(balls: [B(0, 2.6, -1.3, 0.55), B(0.15 * sway, 2.65, -2.8, 0.32)], seed: 0))
        parts.append(Part(balls: [B(0.15 * sway, 2.65, -2.8, 0.32), B(0.5 * sway, 2.75, -4.3, 0.12)], seed: 0))
        for side in [1.0, -1.0] {
            parts.append(Part(balls: [B(side * 0.5, 2.35 + bob, 1.45, 0.1), B(side * 0.5, 2.05 + bob, 1.75, 0.07)], seed: 0))
        }
        return Rig(parts: parts, heart: V3(x: -0.2, y: 2.6, z: 0.9))
    }
}

// ---- 凸包（Andrew）
func hull(_ pts: [CGPoint]) -> [CGPoint] {
    let p = pts.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
    if p.count < 3 { return p }
    func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
    var lo: [CGPoint] = [], hi: [CGPoint] = []
    for q in p { while lo.count >= 2 && cross(lo[lo.count - 2], lo[lo.count - 1], q) <= 0 { lo.removeLast() }; lo.append(q) }
    for q in p.reversed() { while hi.count >= 2 && cross(hi[hi.count - 2], hi[hi.count - 1], q) <= 0 { hi.removeLast() }; hi.append(q) }
    return Array(lo.dropLast() + hi.dropLast())
}
// 手描きの揺らぎ: コマ（boil）ごとに少しずつ違うなめらかなノイズ
func hash(_ a: Int, _ b: Int) -> Double {
    var h = UInt64(truncatingIfNeeded: a &* 73856093 ^ b &* 19349663) &+ 0x9E3779B97F4A7C15
    h = (h ^ (h >> 30)) &* 0xBF58476D1CE4E5B9; h = (h ^ (h >> 27)) &* 0x94D049BB133111EB; h ^= h >> 31
    return Double(h % 100000) / 100000
}
// ---- 歩く人と生き物たち
// 1本の道を period 秒かけて歩く。period/10 体が同じ道を等間隔（10秒ぶん）で歩くので、10秒でループする。
// 奥行き方向の道は、遠くの闇（Z=52）から始まり、カメラの横を通り抜けて画面の外で終わる。
struct Walker {
    let kind: Kind
    let from: (Double, Double), to: (Double, Double)   // (X, Z)
    let period: Double                                  // 10の倍数
    var phase: Double
    let size: Double                                    // 体の大きさの倍率
    let body: Body                                      // 人間の体つき
    let seed: Int
    var count: Int { Int((period / duration).rounded()) }
    func pos(_ t: Double, _ i: Int) -> (Double, Double) {
        let u = frac((t + phase + Double(i) * duration) / period)
        return (from.0 + (to.0 - from.0) * u, from.1 + (to.1 - from.1) * u)
    }
}
func halfWidth(_ Z: Double) -> Double { (Double(W) / 2) / focal * Z }
// 画面を横切る道。margin: 体が画面の外に出きるまでの余裕
func crossing(_ Z: Double, _ dir: Double, _ margin: Double) -> ((Double, Double), (Double, Double)) {
    let half = halfWidth(Z) + margin
    return ((-dir * half, Z), (dir * half, Z))
}
func walker(_ kind: Kind, _ path: ((Double, Double), (Double, Double)), period: Double, phase: Double, size: Double = 1,
            shoulder: Double = 0.18, hip: Double = 0.09, seed: Int) -> Walker {
    Walker(kind: kind, from: path.0, to: path.1, period: period, phase: phase, size: size,
           body: Body(s: size, shoulder: shoulder, hip: hip), seed: seed)
}
let farZ = 52.0
let walkers: [Walker] = {
    let lanes = [
        // 奥から手前へ / 手前から奥へ
        walker(.human, ((1.0, farZ), (1.9, 1.5)),     period: 40, phase: 0.0, size: 1.00, seed: 1),
        walker(.human, ((-2.0, 1.5), (-0.6, farZ)),   period: 40, phase: 2.6, size: 1.04, shoulder: 0.19, seed: 3),
        walker(.dog,   ((-4.6, farZ), (-3.0, 1.6)),   period: 40, phase: 5.0, seed: 2),
        walker(.lion,  ((4.6, 2.5), (2.8, farZ)),     period: 40, phase: 7.4, seed: 4),
        // 横切る（手前から奥の順）
        walker(.cat,      crossing(5.2, 1, 0.5),      period: 10, phase: 6.0, seed: 8),
        walker(.chicken,  crossing(6.2, -1, 0.4),     period: 20, phase: 1.5, seed: 9),
        walker(.penguin,  crossing(7.5, 1, 0.5),      period: 20, phase: 4.0, seed: 10),
        walker(.human,    crossing(10, 1, 0.9),       period: 10, phase: 3.5, size: 0.96, shoulder: 0.17, seed: 5),
        walker(.pony,     crossing(13, -1, 1.6),      period: 10, phase: 8.0, seed: 6),
        walker(.elephant, crossing(19, 1, 3.2),       period: 20, phase: 1.0, seed: 7),
        walker(.giraffe,  crossing(26, -1, 3.0),      period: 20, phase: 12.0, seed: 11),
        walker(.trex,     crossing(34, 1, 6.0),       period: 20, phase: 9.0, seed: 12),
    ]
    // 画面の上で重ならないように出発のタイミングをずらす:
    // 先に決めた道の全員と、画面上の横の重なり（px・10秒の合計）がいちばん小さくなる位相を選ぶ
    func extent(_ w: Walker, _ t: Double, _ i: Int) -> (lo: Double, hi: Double)? {
        let a = w.pos(t, i)
        if a.1 > 40 || a.1 < 2.5 { return nil }
        let dx = w.to.0 - w.from.0, dz = w.to.1 - w.from.1
        let half = (0.3 + infos[w.kind]!.radius * abs(dx) / hypot(dx, dz)) * w.size
        let lo = cx + focal * (a.0 - half) / a.1, hi = cx + focal * (a.0 + half) / a.1
        if hi < 0 || lo > Double(W) { return nil }
        return (lo, hi)
    }
    var tuned: [Walker] = []
    for lane in lanes {
        var w = lane
        if !tuned.isEmpty {
            var best = (1e18, w.phase)
            var cand = 0.0
            while cand < w.period {
                w.phase = cand
                var cost = 0.0
                for ti in 0..<40 {
                    let t = Double(ti) * 0.25
                    for i in 0..<w.count {
                        guard let a = extent(w, t, i) else { continue }
                        for o in tuned { for j in 0..<o.count {
                            guard let b = extent(o, t, j) else { continue }
                            cost += max(0, min(a.hi, b.hi) - max(a.lo, b.lo)) / k
                        }}
                    }
                }
                // 同じくらいなら、指定した位相に近いほうを選ぶ
                var dPh = abs(cand - lane.phase); dPh = min(dPh, w.period - dPh)
                cost += 2 * dPh
                if cost < best.0 { best = (cost, cand) }
                cand += 0.5
            }
            w.phase = best.1
        }
        tuned.append(w)
    }
    return tuned
}()

// フィルムの粒子
let grainTiles: [CGImage] = (0..<6).map { _ in
    let n = 512, gc = makeCtx(n, n)
    let p = gc.data!.bindMemory(to: UInt8.self, capacity: gc.bytesPerRow * n)
    for y in 0..<n { for x in 0..<n {
        let v = UInt8.random(in: 0...255), a: UInt8 = 14
        let pv = UInt8(Int(v) * Int(a) / 255)
        let i = y * gc.bytesPerRow + x * 4
        p[i] = pv; p[i+1] = pv; p[i+2] = pv; p[i+3] = a
    }}
    return gc.makeImage()!
}
let bg = (0.012, 0.010, 0.012)
func radial(_ c: CGContext, _ center: CGPoint, _ r0: Double, _ r1: Double, _ c0: CGColor, _ c1: CGColor) {
    let a0 = c0.components!, a1 = c1.components!
    let n = 12
    var cols: [CGColor] = [], locs: [CGFloat] = []
    for i in 0...n {
        let x = Double(i) / Double(n), m = x * x * (3 - 2 * x)
        cols.append(color(a0[0] + (a1[0] - a0[0]) * m, a0[1] + (a1[1] - a0[1]) * m,
                          a0[2] + (a1[2] - a0[2]) * m, a0[3] + (a1[3] - a0[3]) * m))
        locs.append(x)
    }
    let g = CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: locs)!
    c.drawRadialGradient(g, startCenter: center, startRadius: r0, endCenter: center, endRadius: r1, options: [])
}
func drawUp(_ c: CGContext, _ img: CGImage, _ r: CGRect) {
    c.saveGState(); c.translateBy(x: 0, y: r.maxY + r.minY); c.scaleBy(x: 1, y: -1); c.draw(img, in: r); c.restoreGState()
}

// A: 人間の股関節の振り幅 / cycleDist: 動物が脚の1周期で進む距離 / strideP: 歩行の位相
struct Placed { let w: Walker; let pos: (Double, Double); let fw: (Double, Double); let A: Double; let cycleDist: Double; let strideP: Double }
func drawPerson(_ c: CGContext, _ pl: Placed, t: Double) {
    let w = pl.w, Z = pl.pos.1
    let info = infos[w.kind]!
    // ローカル → 世界
    let fx = pl.fw.0, fz = pl.fw.1          // 前
    let rx = fz, rz = -fx                   // 右
    func world(_ v: V3) -> V3 { V3(x: pl.pos.0 + v.x * rx + v.z * fx, y: v.y, z: pl.pos.1 + v.x * rz + v.z * fz) }
    func depth(_ g: Group) -> Double {
        let zs = g.parts.flatMap { $0.balls.map { world($0.p).z } }
        return zs.reduce(0, +) / Double(zs.count)
    }
    // 遠い部位から。silhouette: 全部の部位を1つにまとめて、体の外周だけを1本の線にする
    // そうでなければ、脚は胴より先に描いて付け根を胴で隠す。腕は胴より奥なら先、手前なら後
    let groups: [Group], heartL: V3
    if w.kind == .human {
        let (fig, h) = pose(w.body, p: pl.strideP, A: pl.A)
        heartL = h
        if silhouette { groups = [Group(parts: (fig.legs + [fig.core] + fig.arms).flatMap { $0.parts })] }
        else {
            let coreZ = depth(fig.core)
            let back = (fig.legs + fig.arms.filter { depth($0) >= coreZ }).sorted { depth($0) > depth($1) }
            let front = fig.arms.filter { depth($0) < coreZ }.sorted { depth($0) > depth($1) }
            groups = back + [fig.core] + front
        }
    } else {
        let rig = animalRig(w.kind, p: pl.strideP, cycleDist: pl.cycleDist / w.size).scaled(w.size)
        heartL = rig.heart
        groups = [Group(parts: rig.parts)]
    }
    // 消えるのは、遠くの闇の中と、カメラのすぐ横を通り過ぎるときだけ（ふつうはその前に画面の外へ出る）
    let pxPerM = focal / Z
    let sizeK = min(1.4, max(0.3, info.height * w.size / 1.75))
    let lw = max(1.7 * k, min(4.0 * k, pxPerM * 0.006))
    let wobAmp = max(0.9 * k * min(1, sizeK * 1.5), pxPerM * wobbleM * sizeK)
    var minZ = 1e9, bounds = CGRect.null
    for g in groups { for part in g.parts { for b in part.balls {
        let p = world(b.p)
        minZ = min(minZ, p.z - b.r)
        if p.z > 0.2 { let q = project(p), r = focal * b.r / p.z
            bounds = bounds.union(CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) }
    }}}
    if minZ < 0.45 { return }
    let vis = (1 - smooth(40, farZ, Z)) * smooth(0.5, 0.9, minZ)
    if vis <= 0.001 { return }
    bounds = bounds.insetBy(dx: -(lw * 4 + 12 * k + wobAmp * 2), dy: -(lw * 4 + 12 * k + wobAmp * 2))
    let poolR = min(info.radius * 2, info.radius + 0.6) * w.size
    let frame = CGRect(x: 0, y: 0, width: W, height: H)
    if !bounds.intersects(frame.insetBy(dx: -focal * poolR / Z, dy: 0)) { return }
    let light = 0.55 + 0.45 * (1 - smooth(8, 45, Z))
    let beatT = duration / Double(info.beats)
    // 鼓動とパラパラ
    let ph = frac((t + Double(w.seed) * 0.29) / beatT)
    let si = min(heartSeq.count - 1, Int(ph * Double(heartSeq.count)))
    let boil = Int(t * boilFPS) % Int(boilFPS * duration)   // 線を描き直す回数（10秒で割り切れる）
    let e = 0.55 * Double(heartSeq[si]) / 3 + 0.6 * pulse(ph * beatT, 0.06)

    let wobField = Wobble(origin: project(V3(x: pl.pos.0, y: 0, z: Z)), pxPerM: pxPerM, amp: wobAmp, boil: boil, seed: w.seed)

    // 足元の光だまり
    do {
        let feet = project(V3(x: pl.pos.0, y: 0, z: Z))
        let r = poolR
        let rxp = focal * r / Z, ryp = focal * camH * r / (Z * Z)
        c.saveGState()
        c.translateBy(x: feet.x, y: feet.y); c.scaleBy(x: 1, y: max(0.05, ryp / rxp))
        radial(c, .zero, 0, rxp, color(0.55, 0.02, 0.05, vis * (0.10 + 0.14 * e)), color(0.3, 0, 0, 0))
        c.restoreGState()
    }

    // 各グループは「太らせた形を白で塗る → 元の形を闇で塗る」で外周だけが線になる
    c.saveGState()
    c.clip(to: bounds)
    let shapes: [CGPath] = groups.map { g in
        let shape = CGMutablePath()
        for part in g.parts { shape.addPath(partPath(part, world: world, grow: 0, wob: wobField)) }
        return shape
    }
    // 遠くで線が暗くなっても、体の中は不透明な闇で塗る（重なった奥の生き物が透けない）
    c.setAlpha(vis)
    for shape in shapes {
        let dark = color(bg.0, bg.1, bg.2, 1)
        c.setLineJoin(.round)
        c.setFillColor(dark); c.setStrokeColor(dark); c.setLineWidth(2 * lw * 1.2)
        c.addPath(shape); c.drawPath(using: .fillStroke)
    }
    c.setAlpha(vis * light)
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    for shape in shapes {
        // 体の形を g だけ膨らませる（線より狭いすき間を埋めて、白い欠片が出ないように）
        // 白: 形を g+lw 膨らませて塗る → 闇: g 膨らませて塗る → 差の lw ぶんが輪郭線になる
        let gap = lw * 1.2
        c.setLineJoin(.round); c.setLineCap(.round)
        c.saveGState()
        c.setShadow(offset: .zero, blur: 8 * k, color: color(1, 1, 1, 0.22))
        let white = color(0.86, 0.86, 0.86, 1)
        c.setFillColor(white); c.setStrokeColor(white); c.setLineWidth(2 * (gap + lw))
        c.addPath(shape); c.drawPath(using: .fillStroke)
        c.restoreGState()
        let dark = color(bg.0, bg.1, bg.2, 1)
        c.setFillColor(dark); c.setStrokeColor(dark); c.setLineWidth(2 * gap)
        c.addPath(shape); c.drawPath(using: .fillStroke)
    }
    c.endTransparencyLayer()
    c.restoreGState()

    // 心臓（体の上に重ねて、いつも見える）
    let hw = world(heartL)
    let hc = project(hw)
    let hz = hw.z
    let cel = heartCels[heartSeq[si]]
    let hrPx = focal * info.heartR * w.size / hz
    c.saveGState()
    c.setBlendMode(.screen)
    radial(c, hc, 0, max(40 * k, hrPx * 4.5) * (0.9 + 0.25 * e), color(0.9, 0.03, 0.07, vis * 0.18 * min(e, 1.2)), color(0.5, 0, 0, 0))
    c.restoreGState()
    let sc = hrPx / heartRef
    let rect = CGRect(x: hc.x - cel.c.x * sc, y: hc.y - cel.c.y * sc, width: Double(cel.img.width) * sc, height: Double(cel.img.height) * sc)
    c.saveGState(); c.setAlpha(vis * (0.8 + 0.2 * light)); drawUp(c, cel.img, rect); c.restoreGState()
}
// 部位の輪郭: 各ボールを奥行きに応じた画面の円にして、手描きの揺らぎを足し、凸包でつなぐ
// 手描きの「プルプル」: 体に貼りついた、なめらかな揺らぎの場。boil ごとに作り直す
struct Wobble {
    let origin: CGPoint, pxPerM: Double, amp: Double
    let waves: [(dx: Double, dy: Double, ph: Double, w: Double)]
    init(origin: CGPoint, pxPerM: Double, amp: Double, boil: Int, seed: Int) {
        self.origin = origin; self.pxPerM = pxPerM; self.amp = amp
        // 波長 0.1〜0.35m くらいの波を何本か重ねる
        waves = (0..<5).map { i in
            let ang = hash(seed * 31 + i, boil) * 2 * .pi
            let fr = 2 * .pi / (0.10 + 0.25 * hash(seed * 17 + i, boil + 999))
            return (dx: cos(ang) * fr, dy: sin(ang) * fr, ph: hash(seed * 7 + i, boil + 333) * 2 * .pi, w: 1.0 / Double(i + 1).squareRoot())
        }
    }
    func value(_ p: CGPoint) -> Double {
        let x = (p.x - origin.x) / pxPerM, y = (p.y - origin.y) / pxPerM
        var v = 0.0, tw = 0.0
        for w in waves { v += w.w * sin(x * w.dx + y * w.dy + w.ph); tw += w.w }
        return amp * v / tw * 1.6
    }
}
// 部位の輪郭: 各ボールを奥行きに応じた画面の円にして凸包でつなぎ、細かく分けた点を揺らぎの場で法線方向に押し引きする
func partPath(_ part: Part, world: (V3) -> V3, grow: Double, wob: Wobble) -> CGPath {
    var pts: [CGPoint] = []
    let n = 32
    for b in part.balls {
        let p = world(b.p)
        let c = project(p), r = max(0.5, focal * b.r / p.z + grow)
        for i in 0..<n {
            let th = Double(i) / Double(n) * 2 * .pi
            pts.append(CGPoint(x: c.x + r * cos(th), y: c.y + r * sin(th)))
        }
    }
    let h = hull(pts)
    let path = CGMutablePath()
    guard h.count > 2 else { return path }
    // 外周を約 3px ごとに分ける
    let step = max(2.0, 3.0 * k)
    var dense: [CGPoint] = [], normals: [CGPoint] = []
    for i in 0..<h.count {
        let a = h[i], b = h[(i + 1) % h.count]
        let dx = b.x - a.x, dy = b.y - a.y, len = max(0.001, hypot(dx, dy))
        let nrm = CGPoint(x: dy / len, y: -dx / len)          // 凸包は反時計回り（y下向き）→ 外向き
        let m = max(1, Int(len / step))
        for j in 0..<m {
            let u = Double(j) / Double(m)
            dense.append(CGPoint(x: a.x + dx * u, y: a.y + dy * u)); normals.append(nrm)
        }
    }
    // 角で法線が折れないよう、近くの法線をならす
    let cnt = dense.count
    var disp: [CGPoint] = []
    for i in 0..<cnt {
        var nx = 0.0, ny = 0.0
        for j in -3...3 { let q = normals[(i + j + cnt) % cnt]; nx += q.x; ny += q.y }
        let l = max(0.001, hypot(nx, ny))
        let d = wob.value(dense[i])
        disp.append(CGPoint(x: dense[i].x + nx / l * d, y: dense[i].y + ny / l * d))
    }
    for i in 0...cnt {
        let a = disp[i % cnt], b = disp[(i + 1) % cnt]
        let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        if i == 0 { path.move(to: m) } else { path.addQuadCurve(to: m, control: a) }
    }
    path.closeSubpath()
    return path
}

// ---- 1コマ
func draw(_ c: CGContext, t: Double, frame: Int) {
    c.saveGState()
    c.translateBy(x: 0, y: Double(H)); c.scaleBy(x: 1, y: -1)
    c.interpolationQuality = .high

    c.setFillColor(color(bg.0, bg.1, bg.2, 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
    do {
        let g = CGGradient(colorsSpace: cs, colors: [color(0.10, 0.07, 0.08, 0), color(0.10, 0.07, 0.08, 0.22),
                                                    color(0.06, 0.03, 0.04, 0.10), color(0, 0, 0, 0)] as CFArray,
                           locations: [0, 0.5, 0.62, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: horizonY - 420 * k), end: CGPoint(x: 0, y: horizonY + 900 * k), options: [])
    }
    c.setLineWidth(2 * k)
    for i in -14...14 {
        let X = Double(i) * 1.6
        let near = project(V3(x: X, y: 0, z: 1.2)), far = project(V3(x: X, y: 0, z: 60))
        let g = CGGradient(colorsSpace: cs, colors: [color(1, 1, 1, 0.055), color(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
        c.saveGState()
        c.move(to: near); c.addLine(to: far); c.replacePathWithStrokedPath(); c.clip()
        c.drawLinearGradient(g, start: near, end: far, options: [])
        c.restoreGState()
    }
    var Zl = 1.6
    while Zl < 60 {
        let y = project(V3(x: 0, y: 0, z: Zl)).y
        c.setStrokeColor(color(1, 1, 1, 0.05 * (1 - smooth(3, 40, Zl))))
        c.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: Double(W), y: y)])
        Zl *= 1.32
    }

    var placed: [Placed] = []
    for w in walkers {
        let dx = w.to.0 - w.from.0, dz = w.to.1 - w.from.1
        let len = (dx * dx + dz * dz).squareRoot()
        // 歩幅を道のりと歩数から決める → 足が地面を滑らない
        let dist10 = len / w.period * duration
        let info = infos[w.kind]!
        var A = 0.0, cycleDist = 0.0, cycles = 1.0
        if w.kind == .human {
            cycles = max(1, (dist10 / (1.4 * w.size)).rounded())           // 1周期 = 2歩
            A = asin(min(0.6, dist10 / (cycles * 2) / (2 * info.leg * w.size)))
        } else {
            cycles = max(1, (dist10 / (info.leg * w.size * info.strideK / info.duty)).rounded())
            cycleDist = dist10 / cycles
        }
        let strideP = frac(t * cycles / duration + Double(w.seed) * 0.13)
        for i in 0..<w.count {
            placed.append(Placed(w: w, pos: w.pos(t, i), fw: (dx / len, dz / len), A: A, cycleDist: cycleDist, strideP: strideP))
        }
    }
    for pl in placed.sorted(by: { $0.pos.1 > $1.pos.1 }) { drawPerson(c, pl, t: t) }

    let maxR = hypot(Double(W), Double(H)) / 2
    let center = CGPoint(x: Double(W) / 2, y: 1180 * k)
    let vg = CGGradient(colorsSpace: cs, colors: [color(0, 0, 0, 0), color(0, 0, 0, 0), color(0, 0, 0, 0.85)] as CFArray,
                        locations: [0, 0.4, 1])!
    c.drawRadialGradient(vg, startCenter: center, startRadius: 0, endCenter: center, endRadius: maxR * 1.05,
                         options: [.drawsAfterEndLocation])

    let tile = grainTiles[frame % grainTiles.count]
    let ts = 512.0 * max(1, k * 1.0)
    var yy = -Double(frame * 37 % 512) * k
    while yy < Double(H) { var xx = -Double(frame * 91 % 512) * k
        while xx < Double(W) { c.draw(tile, in: CGRect(x: xx, y: yy, width: ts, height: ts)); xx += ts }
        yy += ts }
    c.restoreGState()
}

// ---- 確認用コマ
if let dir = stillsDir {
    try? FileManager.default.removeItem(atPath: dir)
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let times = ProcessInfo.processInfo.environment["STILL_TIMES"].map { $0.split(separator: ",").map { Double($0)! } }
        ?? [0.0, 1.7, 3.3, 5.0, 6.7, 8.3]
    for t in times {
        let c = makeCtx(W, H)
        draw(c, t: t, frame: Int(t * 30))
        c.saveGState(); c.translateBy(x: 0, y: Double(H)); c.scaleBy(x: 1, y: -1)
        c.setLineWidth(4 * k)
        c.setStrokeColor(color(1, 0.9, 0, 0.8)); c.stroke(CGRect(x: 836 * k, y: 765 * k, width: 2168 * k, height: 1030 * k))
        c.setStrokeColor(color(0, 0.8, 1, 0.8)); c.stroke(CGRect(x: 0.27 * Double(W), y: 0.17 * Double(H), width: 0.46 * Double(W), height: 0.45 * Double(H)))
        c.restoreGState()
        let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: String(format: "%@/t%04.1f.png", dir, t)))
    }
    print("stills -> \(dir)")
    exit(0)
}

// ---- 書き出し
let url = URL(fileURLWithPath: outPath)
try? FileManager.default.removeItem(at: url)
let useHEVC = W * H > 4096 * 2304 || ProcessInfo.processInfo.environment["HEVC"] == "1"
let writer = try! AVAssetWriter(outputURL: url, fileType: outPath.hasSuffix(".mov") ? .mov : .mp4)
var comp: [String: Any] = [AVVideoAverageBitRateKey: Int(Double(W * H) * 4.0),
                           AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: fps]
if !useHEVC { comp[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: useHEVC ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
    AVVideoWidthKey: W, AVVideoHeightKey: H,
    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
    AVVideoCompressionPropertiesKey: comp])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H])
writer.add(input)
guard writer.startWriting() else { print("startWriting failed:", writer.error as Any); exit(1) }
writer.startSession(atSourceTime: .zero)
for f in 0..<frameCount {
    while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: W, height: H, bitsPerComponent: 8,
                      bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    draw(c, t: Double(f) / Double(fps), frame: f)
    CVPixelBufferUnlockBaseAddress(pb!, [])
    if !adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))) {
        print("append failed:", writer.error as Any); exit(1)
    }
    if f % 30 == 0 { print("frame \(f)/\(frameCount)") }
}
input.markAsFinished()
let sem = DispatchSemaphore(value: 0)
writer.finishWriting { sem.signal() }
sem.wait()
print(writer.status == .completed ? "done -> \(outPath) (\(useHEVC ? "HEVC" : "H.264"))" : "failed: \(String(describing: writer.error))")
