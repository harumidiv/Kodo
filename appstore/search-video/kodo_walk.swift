// 検索結果用動画（3:2）試作: 線画の人たちが、いろんな方向から歩いてくる。
// 3Dの骨格を歩かせ、体の外周だけを手描き風の白線で描く。胸ではアプリの心臓が脈打つ。文字なし・10秒ループ。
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
let beatT = duration / 12                     // 0.83s（アプリの安静 0.85s に近い、10秒で12拍）
func pulse(_ p: Double, _ a: Double) -> Double { p <= 0 ? 0 : (p / a) * exp(1 - p / a) }

// ---- 空間（3840x2560基準、左上原点）
let focal = 2400 * k
let horizonY = 860 * k
let camH = 1.6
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
// ---- 歩く人たち
struct Walker {
    let from: (Double, Double), to: (Double, Double)   // (X, Z)
    let period: Double                                  // 10の倍数。period/10 人が同じ道を等間隔で歩く
    let phase: Double
    let steps: Int                                      // 10秒の歩数（偶数）
    let body: Body
    let seed: Int
}
func crossing(_ Z: Double, _ dir: Double) -> ((Double, Double), (Double, Double)) {
    let half = (Double(W) / 2) / focal * Z + 1.2
    return ((-dir * half, Z), (dir * half, Z))
}
let walkers: [Walker] = {
    let c1 = crossing(9, 1), c2 = crossing(13.5, -1), c3 = crossing(21, 1)
    return [
        Walker(from: (1.3, 16), to: (1.7, 2.5),    period: 10, phase: 0.0, steps: 20, body: Body(s: 1.00, shoulder: 0.18, hip: 0.09), seed: 1),
        Walker(from: (-4.0, 15), to: (-0.9, 3.0),  period: 10, phase: 5.0, steps: 18, body: Body(s: 0.93, shoulder: 0.16, hip: 0.09), seed: 2),
        Walker(from: (-1.9, 2.6), to: (-0.5, 16),  period: 10, phase: 2.6, steps: 20, body: Body(s: 1.04, shoulder: 0.19, hip: 0.09), seed: 3),
        Walker(from: (3.2, 3.0), to: (0.9, 15),    period: 10, phase: 7.4, steps: 18, body: Body(s: 0.96, shoulder: 0.17, hip: 0.095), seed: 4),
        Walker(from: c1.0, to: c1.1,               period: 10, phase: 3.5, steps: 22, body: Body(s: 0.98, shoulder: 0.18, hip: 0.09), seed: 5),
        Walker(from: c2.0, to: c2.1,               period: 20, phase: 8.0, steps: 16, body: Body(s: 1.02, shoulder: 0.18, hip: 0.09), seed: 6),
        Walker(from: c3.0, to: c3.1,               period: 20, phase: 1.0, steps: 22, body: Body(s: 0.95, shoulder: 0.17, hip: 0.09), seed: 7),
    ]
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

struct Placed { let w: Walker; let pos: (Double, Double); let fw: (Double, Double); let A: Double; let strideP: Double }
func drawPerson(_ c: CGContext, _ pl: Placed, t: Double) {
    let w = pl.w, Z = pl.pos.1
    let vis = (1 - smooth(17, 24, Z)) * smooth(2.3, 3.8, Z)
    if vis <= 0.001 { return }
    let light = 0.4 + 0.6 * (1 - smooth(4, 22, Z))
    let (fig, heartL) = pose(w.body, p: pl.strideP, A: pl.A)
    // ローカル → 世界
    let fx = pl.fw.0, fz = pl.fw.1          // 前
    let rx = fz, rz = -fx                   // 右
    func world(_ v: V3) -> V3 { V3(x: pl.pos.0 + v.x * rx + v.z * fx, y: v.y, z: pl.pos.1 + v.x * rz + v.z * fz) }
    // 鼓動とパラパラ
    let ph = frac((t + Double(w.seed) * 0.29) / beatT)
    let si = min(heartSeq.count - 1, Int(ph * Double(heartSeq.count)))
    let boil = Int(t * boilFPS) % Int(boilFPS * duration)   // 線を描き直す回数（10秒で割り切れる）
    let e = 0.55 * Double(heartSeq[si]) / 3 + 0.6 * pulse(ph * beatT, 0.06)

    let pxPerM = focal / Z
    let lw = max(1.3 * k, min(2.8 * k, pxPerM * 0.006))
    let wobField = Wobble(origin: project(V3(x: pl.pos.0, y: 0, z: Z)), pxPerM: pxPerM,
                          amp: max(0.9 * k, pxPerM * wobbleM), boil: boil, seed: w.seed)

    // 足元の光だまり
    do {
        let feet = project(V3(x: pl.pos.0, y: 0, z: Z))
        let r = 0.9 * w.body.s
        let rxp = focal * r / Z, ryp = focal * camH * r / (Z * Z)
        c.saveGState()
        c.translateBy(x: feet.x, y: feet.y); c.scaleBy(x: 1, y: max(0.05, ryp / rxp))
        radial(c, .zero, 0, rxp, color(0.55, 0.02, 0.05, vis * (0.10 + 0.14 * e)), color(0.3, 0, 0, 0))
        c.restoreGState()
    }

    // 遠い部位から。各グループは「太らせた形を白で塗る → 元の形を闇で塗る」で外周だけが線になる
    // 脚は胴より先に描いて、付け根を胴で隠す。腕は胴より奥なら先、手前なら後
    func depth(_ g: Group) -> Double {
        let zs = g.parts.flatMap { $0.balls.map { world($0.p).z } }
        return zs.reduce(0, +) / Double(zs.count)
    }
    let coreZ = depth(fig.core)
    let back = (fig.legs + fig.arms.filter { depth($0) >= coreZ }).sorted { depth($0) > depth($1) }
    let front = fig.arms.filter { depth($0) < coreZ }.sorted { depth($0) > depth($1) }
    // silhouette: 全部の部位を1つにまとめて、体の外周だけを1本の線にする
    let sorted = silhouette
        ? [(Group(parts: (fig.legs + [fig.core] + fig.arms).flatMap { $0.parts }), 0.0)]
        : (back + [fig.core] + front).map { ($0, 0.0) }
    let feet = project(V3(x: pl.pos.0, y: 0, z: Z))
    let hpx = pxPerM * 1.9 * w.body.s
    let bounds = CGRect(x: feet.x - hpx * 0.6, y: feet.y - hpx * 1.1, width: hpx * 1.2, height: hpx * 1.2)
    c.saveGState()
    c.clip(to: bounds)
    c.setAlpha(vis * light)
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    for (g, _) in sorted {
        // 体の形を g だけ膨らませる（線より狭いすき間を埋めて、白い欠片が出ないように）
        // 白: 形を g+lw 膨らませて塗る → 闇: g 膨らませて塗る → 差の lw ぶんが輪郭線になる
        let shape = CGMutablePath()
        for part in g.parts { shape.addPath(partPath(part, world: world, grow: 0, wob: wobField)) }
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
    let hrPx = focal * 0.075 * w.body.s / hz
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
        let stepsPerPeriod = Double(w.steps) * w.period / duration
        let stepLen = len / stepsPerPeriod
        let legLen = 0.88 * w.body.s
        let A = asin(min(0.6, stepLen / (2 * legLen)))
        let strideP = frac(t * Double(w.steps) / 2 / duration + Double(w.seed) * 0.13)
        let n = Int((w.period / duration).rounded())
        for i in 0..<n {
            let u = frac((t + w.phase + Double(i) * duration) / w.period)
            placed.append(Placed(w: w, pos: (w.from.0 + dx * u, w.from.1 + dz * u), fw: (dx / len, dz / len), A: A, strideP: strideP))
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
