// 検索結果用動画（3:2）: 闇の中の地面を、人や動物がいろんな方向から歩いてくる。それぞれの胸で心臓が脈打つ。文字なし・10秒ループ。
// usage: kodo_video <Assets.xcassets> <out.mp4|out.mov> <width> <height> [--stills <dir>]
import AppKit
import AVFoundation
import CoreImage

let args = CommandLine.arguments
let assetsDir = args[1], outPath = args[2]
let W = Int(args[3])!, H = Int(args[4])!
let stillsDir: String? = args.firstIndex(of: "--stills").map { args[$0 + 1] }
let k = Double(W) / 3840.0           // 3840基準で組んで、1920でも同じ構図にする

let fps = 30
let duration = 10.0                   // すべての周期を 10 秒の約数にして、継ぎ目なくループさせる
let frameCount = Int(duration * Double(fps))

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func makeCtx(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
}
let ciCtx = CIContext()
func blurred(_ img: CGImage, _ r: Double) -> CGImage {
    let ci = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: r)
        .cropped(to: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    return ciCtx.createCGImage(ci, from: ci.extent)!
}

// ---- 素材: 1コマを「白い輪郭」「赤い心臓」「体の内側（遮蔽用）」に分ける
struct Cel {
    let outline: CGImage, glow: CGImage, heart: CGImage, body: CGImage
    let heartArea: Double
    let heartC: CGPoint                // 素材内の心臓の中心（左上原点）
}
func makeCel(_ path: String) -> Cel {
    let rep = NSBitmapImageRep(data: NSImage(contentsOfFile: path)!.tiffRepresentation!)!
    let sw = rep.pixelsWide, sh = rep.pixelsHigh
    let oc = makeCtx(sw, sh), hc = makeCtx(sw, sh)
    oc.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: sw, height: sh))
    let bpr = oc.bytesPerRow
    let p = oc.data!.bindMemory(to: UInt8.self, capacity: bpr * sh)
    let hp = hc.data!.bindMemory(to: UInt8.self, capacity: bpr * sh)
    var area = 0.0, hx = 0.0, hy = 0.0
    for y in 0..<sh { for x in 0..<sw {
        let i = y * bpr + x * 4   // BGRA premultiplied
        let b = Int(p[i]), a = Int(p[i+3])
        // 輪郭は白（premultiplied で b == a）。心臓は赤なので b が a よりずっと小さい
        if a > 0 && b * 100 < a * 85 {
            for o in 0..<4 { hp[i + o] = p[i + o] }; p[i] = 0; p[i+1] = 0; p[i+2] = 0; p[i+3] = 0
            let w = Double(a) / 255; area += w; hx += Double(x) * w; hy += Double(y) * w   // メモリ上は上から下
        } else if a > 0 { p[i] = UInt8(a); p[i+1] = UInt8(a); p[i+2] = UInt8(a) } // 純白に
    }}
    let outline = oc.makeImage()!
    // 体の内側: 輪郭を少し太らせて隙間を閉じ、外周から塗りつぶして届かなかった所
    let fat = blurred(outline, 3.0 * Double(sw) / 1000)
    let fc = makeCtx(sw, sh); fc.draw(fat, in: CGRect(x: 0, y: 0, width: sw, height: sh))
    let fp = fc.data!.bindMemory(to: UInt8.self, capacity: fc.bytesPerRow * sh)
    var outside = [Bool](repeating: false, count: sw * sh)
    var stack: [Int] = []
    func wall(_ x: Int, _ y: Int) -> Bool { fp[y * fc.bytesPerRow + x * 4 + 3] > 10 }
    for x in 0..<sw { stack.append(x); stack.append((sh - 1) * sw + x) }
    for y in 0..<sh { stack.append(y * sw); stack.append(y * sw + sw - 1) }
    while let q = stack.popLast() {
        if outside[q] { continue }
        let x = q % sw, y = q / sw
        if wall(x, y) { continue }
        outside[q] = true
        if x > 0 { stack.append(q - 1) }; if x < sw - 1 { stack.append(q + 1) }
        if y > 0 { stack.append(q - sw) }; if y < sh - 1 { stack.append(q + sw) }
    }
    let bc = makeCtx(sw, sh)
    let bp = bc.data!.bindMemory(to: UInt8.self, capacity: bc.bytesPerRow * sh)
    var inside = 0
    for y in 0..<sh { for x in 0..<sw where !outside[y * sw + x] {
        let i = y * bc.bytesPerRow + x * 4; bp[i] = 255; bp[i+1] = 255; bp[i+2] = 255; bp[i+3] = 255; inside += 1
    }}
    // 輪郭が閉じておらず外から全部塗れてしまった（内側が無い）ときは、遮蔽なし
    let body = blurred(bc.makeImage()!, 1.5)
    _ = inside
    return Cel(outline: outline, glow: blurred(outline, 6), heart: hc.makeImage()!, body: body,
               heartArea: area, heartC: area > 0 ? CGPoint(x: hx / area, y: hy / area) : CGPoint(x: sw / 2, y: sh / 2))
}

struct Creature {
    let cels: [Cel]
    let seq: [Int]                    // アプリと同じ 1→N→2 の往復
    let env: [Double]                 // コマごとの心臓の大きさ（0..1）
    let beatT: Double                 // 1拍の秒数（10秒の約数）
    let height: Double                // 実寸の高さ（m）。素材の輪郭の高さをこれに合わせる
    let facesLeft: Bool
    let bboxTop: Double, bboxBottom: Double, bboxMidX: Double  // 素材内の輪郭の範囲（左上原点, px）
    let srcSize: Double
}
func loadCreature(_ name: String, frames: Int, beats: Int, height: Double, facesLeft: Bool) -> Creature {
    let cels = (1...frames).map { makeCel("\(assetsDir)/\(name)_\($0).imageset/\(name)_\($0).png") }
    let seq = Array(0..<frames) + Array((1..<(frames - 1)).reversed())
    let areas = cels.map { $0.heartArea }
    let lo = areas.min()!, hi = areas.max()!
    let env = areas.map { hi > lo ? ($0 - lo) / (hi - lo) : 0 }
    // 輪郭の範囲（1コマ目）
    let img = cels[0].outline, w = img.width, h = img.height
    let c = makeCtx(w, h); c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let p = c.data!.bindMemory(to: UInt8.self, capacity: c.bytesPerRow * h)
    var minY = h, maxY = 0, minX = w, maxX = 0
    for y in 0..<h { for x in 0..<w where p[y * c.bytesPerRow + x * 4 + 3] > 40 {
        minY = min(minY, y); maxY = max(maxY, y); minX = min(minX, x); maxX = max(maxX, x)
    }}
    return Creature(cels: cels, seq: seq, env: env, beatT: duration / Double(beats), height: height, facesLeft: facesLeft,
                    bboxTop: Double(minY), bboxBottom: Double(maxY), bboxMidX: Double(minX + maxX) / 2, srcSize: Double(w))
}

// 心拍はアプリの値に近い「10秒で整数拍」に丸める
let human    = loadCreature("human",    frames: 4,  beats: 12, height: 1.75, facesLeft: false)  // 0.85s
let elephant = loadCreature("elephant", frames: 13, beats: 3,  height: 3.2,  facesLeft: true)   // 3s
let giraffe  = loadCreature("giraffe",  frames: 6,  beats: 11, height: 5.0,  facesLeft: true)   // 0.9s
let lion     = loadCreature("lion",     frames: 7,  beats: 7,  height: 1.3,  facesLeft: true)   // 1.4s
let pony     = loadCreature("pony",     frames: 4,  beats: 7,  height: 1.7,  facesLeft: false)  // 1.5s
let cat      = loadCreature("cat",      frames: 4,  beats: 20, height: 0.5,  facesLeft: true)   // 0.5s
let penguin  = loadCreature("penguin",  frames: 6,  beats: 12, height: 1.0,  facesLeft: true)   // 0.8s
let mammoth  = loadCreature("mammoth",  frames: 13, beats: 4,  height: 3.8,  facesLeft: true)   // 2.4s

// ---- 空間（3840x2560基準、左上原点）。カメラは目の高さ、地面は Z 奥へ
let focal = 2400 * k
let horizonY = 860 * k
let camH = 1.6
let cx = 1920 * k
func project(_ X: Double, _ Z: Double) -> CGPoint { CGPoint(x: cx + focal * X / Z, y: horizonY + focal * camH / Z) }
let halfWidthPerZ = (Double(W) / 2) / focal       // 画面の端までの横幅（Zあたり）

struct Walker {
    let c: Creature
    let period: Double                // 経路を1周する秒数（10の倍数。複数なら同じ経路に period/10 体が並ぶ）
    let phase: Double
    let steps: Int                    // 10秒の歩数（上下の揺れ）
    let path: (Double) -> (X: Double, Z: Double, dir: Double)   // s: 0..1 → 位置と進む向き（+1右 / -1左 / 0 正面・奥）
}
func crossing(_ Z: Double, _ dir: Double, _ len: Double) -> (Double) -> (X: Double, Z: Double, dir: Double) {
    let half = halfWidthPerZ * Z + len
    return { s in (X: dir * (-half + 2 * half * s), Z: Z, dir: dir) }
}
func line(_ x0: Double, _ z0: Double, _ x1: Double, _ z1: Double) -> (Double) -> (X: Double, Z: Double, dir: Double) {
    { s in (X: x0 + (x1 - x0) * s, Z: z0 + (z1 - z0) * s, dir: 0) }
}
let walkers: [Walker] = [
    // 人: 奥から近づいてくる／手前から奥へ去っていく
    Walker(c: human, period: 10, phase: 0.0, steps: 18, path: line(1.0, 22, 1.7, 2.2)),
    Walker(c: human, period: 10, phase: 5.0, steps: 18, path: line(-0.9, 22, -1.8, 2.2)),
    Walker(c: human, period: 10, phase: 2.5, steps: 18, path: line(-2.2, 2.4, -0.2, 24)),
    Walker(c: human, period: 10, phase: 7.6, steps: 18, path: line(2.4, 2.4, 0.5, 24)),
    // 動物: 奥行きの違うレーンを横切る
    Walker(c: mammoth,  period: 20, phase: 3.0, steps: 12, path: crossing(30, -1, 6)),
    Walker(c: giraffe,  period: 20, phase: 8.0, steps: 16, path: crossing(25, 1, 5)),
    Walker(c: elephant, period: 20, phase: 0.0, steps: 14, path: crossing(17, -1, 5)),
    Walker(c: pony,     period: 10, phase: 6.0, steps: 22, path: crossing(13, 1, 2.5)),
    Walker(c: lion,     period: 10, phase: 1.0, steps: 18, path: crossing(10, -1, 2.5)),
    Walker(c: penguin,  period: 20, phase: 13.0, steps: 40, path: crossing(7, 1, 1)),
    Walker(c: cat,      period: 10, phase: 4.0, steps: 28, path: crossing(5, -1, 1)),
]

// ---- 描画の部品
func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = max(0, min(1, (x - e0) / (e1 - e0))); return t * t * (3 - 2 * t)
}
func radial(_ c: CGContext, _ center: CGPoint, _ r0: Double, _ r1: Double, _ c0: CGColor, _ c1: CGColor) {
    // 直線で減らすと縁に輪が見えるので、なめらかに減らす（smoothstep）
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
func drawUp(_ c: CGContext, _ img: CGImage, _ r: CGRect) {   // 左上原点の中で正立させて描く
    c.saveGState(); c.translateBy(x: 0, y: r.maxY + r.minY); c.scaleBy(x: 1, y: -1); c.draw(img, in: r); c.restoreGState()
}
// 心臓の光る強さ（ドクン・ドクン）。コマの心臓の大きさに、拍の頭の立ち上がりを足す
func pulse(_ p: Double, _ a: Double) -> Double { p <= 0 ? 0 : (p / a) * exp(1 - p / a) }

// フィルムの粒子（数枚を使い回す）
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

// ---- 1体描く
struct Placed { let w: Walker; let X: Double; let Z: Double; let dir: Double; let t: Double }
func drawWalker(_ c: CGContext, _ pl: Placed) {
    let w = pl.w, cr = w.c, Z = pl.Z, t = pl.t
    // 遠いほど霧に沈む、カメラの真横を抜けるときも溶ける
    let vis = (1 - smooth(18, 31, Z)) * smooth(2.3, 4.0, Z)
    if vis <= 0.001 { return }
    let light = 0.35 + 0.65 * (1 - smooth(4, 26, Z))    // 遠いほど暗い
    let feet = project(pl.X, Z)
    let hpx = focal * cr.height / Z                       // 画面上の高さ
    let scale = hpx / (cr.bboxBottom - cr.bboxTop)
    let size = cr.srcSize * scale

    // 歩き: 一歩ごとに少し弾み、体が左右に揺れる
    let stepT = duration / Double(w.steps)
    let sp = (t + w.phase) / stepT * .pi
    let bob = abs(sin(sp)) * hpx * (pl.dir == 0 ? 0.012 : 0.02)
    let rock = sin(sp) * (pl.dir == 0 ? 0.012 : 0.018)
    let sway = pl.dir == 0 ? sin(sp) * hpx * 0.006 : 0

    // 鼓動
    let ph = ((t + w.phase * 0.37).truncatingRemainder(dividingBy: cr.beatT)) / cr.beatT
    let si = min(cr.seq.count - 1, Int(ph * Double(cr.seq.count)))
    let cel = cr.cels[cr.seq[si]]
    let e = 0.55 * cr.env[cr.seq[si]] + pulse(ph * cr.beatT, 0.06) * 0.6

    // 足元の地面に落ちる心臓の赤い光（地面の楕円 → 遠近で潰れる）
    do {
        let r = cr.height * 0.9
        let rx = focal * r / Z, ry = focal * camH * r / (Z * Z)
        c.saveGState()
        c.translateBy(x: feet.x, y: feet.y); c.scaleBy(x: 1, y: max(0.05, ry / rx))
        radial(c, .zero, 0, rx, color(0.55, 0.02, 0.05, vis * (0.10 + 0.14 * e)), color(0.3, 0, 0, 0))
        c.restoreGState()
    }

    c.saveGState()
    c.translateBy(x: feet.x + sway, y: feet.y - bob)
    c.rotate(by: rock)
    let mirror = (pl.dir > 0 && cr.facesLeft) || (pl.dir < 0 && !cr.facesLeft)
    if mirror { c.scaleBy(x: -1, y: 1) }
    // 素材の「輪郭の下端・横の中心」を足元に
    let rect = CGRect(x: -cr.bboxMidX * scale, y: -cr.bboxBottom * scale, width: size, height: size)

    // 体の内側を闇で塗る → 手前の生き物が奥を隠す
    c.beginTransparencyLayer(auxiliaryInfo: nil)
    drawUp(c, cel.body, rect)
    c.setBlendMode(.sourceIn)
    c.setFillColor(color(bg.0, bg.1, bg.2, vis)); c.fill(rect)
    c.endTransparencyLayer()

    c.setAlpha(vis * light * 0.30); drawUp(c, cel.glow, rect)
    c.setAlpha(vis * light * 0.75); drawUp(c, cel.outline, rect)
    // 心臓の光が胸の輪郭を照らす
    let hc = CGPoint(x: rect.minX + cel.heartC.x * scale, y: rect.minY + cel.heartC.y * scale)
    c.setAlpha(1)
    c.setBlendMode(.screen)
    let hr = max(60 * k, hpx * 0.22) * (0.9 + 0.25 * e)
    radial(c, hc, 0, hr, color(0.9, 0.03, 0.07, vis * 0.16 * min(e, 1.2)), color(0.5, 0, 0, 0))
    c.setBlendMode(.normal)
    c.setAlpha(vis * (0.75 + 0.25 * light))
    drawUp(c, cel.heart, rect)
    c.restoreGState()
}

// ---- 1コマ描く
func draw(_ c: CGContext, t: Double, frame: Int) {
    c.saveGState()
    c.translateBy(x: 0, y: Double(H)); c.scaleBy(x: 1, y: -1)   // 左上原点に
    c.interpolationQuality = .high

    // 背景: ほぼ黒。地平線のあたりに薄い霞
    c.setFillColor(color(bg.0, bg.1, bg.2, 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
    do {
        let g = CGGradient(colorsSpace: cs, colors: [color(0.10, 0.07, 0.08, 0), color(0.10, 0.07, 0.08, 0.22),
                                                    color(0.06, 0.03, 0.04, 0.10), color(0, 0, 0, 0)] as CFArray,
                           locations: [0, 0.5, 0.62, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: horizonY - 420 * k), end: CGPoint(x: 0, y: horizonY + 900 * k), options: [])
    }
    // 地面の目地: 奥へ向かう線と、手前ほど間隔の開く横線
    c.setLineWidth(2 * k)
    for i in -14...14 {
        let X = Double(i) * 1.6
        let near = project(X, 1.2), far = project(X, 60)
        let g = CGGradient(colorsSpace: cs, colors: [color(1, 1, 1, 0.055), color(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
        c.saveGState()
        c.move(to: near); c.addLine(to: far); c.replacePathWithStrokedPath(); c.clip()
        c.drawLinearGradient(g, start: near, end: far, options: [])
        c.restoreGState()
    }
    var Zl = 1.6
    while Zl < 60 {
        let y = project(0, Zl).y
        c.setStrokeColor(color(1, 1, 1, 0.05 * (1 - smooth(3, 40, Zl))))
        c.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: Double(W), y: y)])
        Zl *= 1.32
    }

    // 生き物を遠い順に
    var placed: [Placed] = []
    for w in walkers {
        let n = Int((w.period / duration).rounded())
        for i in 0..<n {
            let u = (t + w.phase + Double(i) * duration).truncatingRemainder(dividingBy: w.period) / w.period
            let p = w.path(u)
            placed.append(Placed(w: w, X: p.X, Z: p.Z, dir: p.dir, t: t))
        }
    }
    for pl in placed.sorted(by: { $0.Z > $1.Z }) { drawWalker(c, pl) }

    // 周辺減光（ビネット）
    let maxR = hypot(Double(W), Double(H)) / 2
    let center = CGPoint(x: Double(W) / 2, y: 1180 * k)
    let vg = CGGradient(colorsSpace: cs, colors: [color(0, 0, 0, 0), color(0, 0, 0, 0), color(0, 0, 0, 0.85)] as CFArray,
                        locations: [0, 0.4, 1])!
    c.drawRadialGradient(vg, startCenter: center, startRadius: 0, endCenter: center, endRadius: maxR * 1.05,
                         options: [.drawsAfterEndLocation])

    // 粒子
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
    for t in [0.0, 1.7, 3.3, 5.0, 6.7, 8.3] {
        let c = makeCtx(W, H)
        draw(c, t: t, frame: Int(t * 30))
        // セーフエリア（黄）と実際に見える範囲（水色）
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
