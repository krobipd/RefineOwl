// vtenc: Messung der kodierten Bilder fuer Dolby Vision (--messen, Beschreibung in Aufruf.swift)
import Foundation
import CoreVideo
import VideoToolbox
import Metal

private let messShader = """
#include <metal_stdlib>
using namespace metal;
struct P { uint cw; uint total; };
kernel void messe(texture2d<float, access::read> ty [[texture(0)]],
                  texture2d<float, access::read> tc [[texture(1)]],
                  constant P& p [[buffer(0)]],
                  device float4* part [[buffer(1)]],
                  device uint* hist [[buffer(2)]],
                  device atomic_uint* spitzen [[buffer(3)]],
                  uint tid [[thread_index_in_threadgroup]],
                  uint gid [[threadgroup_position_in_grid]],
                  uint pos [[thread_position_in_grid]],
                  uint gsz [[threads_per_grid]],
                  uint sl [[thread_index_in_simdgroup]],
                  uint si [[simdgroup_index_in_threadgroup]]) {
    threadgroup atomic_uint h[256];
    threadgroup float4 red[8];
    threadgroup atomic_uint h2[4096];          // max-RGB-Histogramm (12-bit PQ) fuer den 99,99-%-Wert (10.12.)
    atomic_store_explicit(&h[tid], 0u, memory_order_relaxed);
    for (uint k = tid; k < 4096; k += 256) atomic_store_explicit(&h2[k], 0u, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const float k10 = 65535.0 / 64.0;          // x420: 10 bit in den oberen Bits von 16
    const float yp = 2081.0 / 4095.0;          // PQ(100 nits): Bins 0-63 darunter, 64-255 darueber (hdr-analyze v5)
    float mx = 0.0, mn = 1.0, sm = 0.0, sy = 0.0;
    for (uint b = pos; b < p.total; b += gsz) {
        uint cx = b % p.cw, cy = b / p.cw;
        float2 c = tc.read(uint2(cx, cy)).rg * k10;
        float cb = (c.x - 512.0) / 896.0, cr = (c.y - 512.0) / 896.0;
        float ar = 1.4746 * cr, ag = -0.16455 * cb - 0.57135 * cr, ab = 1.8814 * cb;   // BT.2020 NCL
        for (uint d = 0; d < 4; d++) {
            float y = (ty.read(uint2(cx * 2 + (d & 1), cy * 2 + (d >> 1))).r * k10 - 64.0) / 876.0;
            float m = clamp(max(y + ar, max(y + ag, y + ab)), 0.0, 1.0);
            mx = max(mx, m); mn = min(mn, m); sm += m;
            atomic_fetch_add_explicit(&h2[min(uint(rint(m * 4095.0)), 4095u)], 1u, memory_order_relaxed);
            float yc = clamp(y, 0.0, 1.0); sy += yc;
            uint bin = yc < yp ? uint(yc / yp * 64.0) : 64u + uint((yc - yp) / (1.0 - yp) * 192.0);
            atomic_fetch_add_explicit(&h[min(bin, 255u)], 1u, memory_order_relaxed);
        }
    }
    mx = simd_max(mx); mn = simd_min(mn); sm = simd_sum(sm); sy = simd_sum(sy);
    if (sl == 0) red[si] = float4(mx, mn, sm, sy);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (tid == 0) {
        float4 r = red[0];
        for (uint k = 1; k < 8; k++) { r.x = max(r.x, red[k].x); r.y = min(r.y, red[k].y); r.z += red[k].z; r.w += red[k].w; }
        part[gid] = r;
    }
    hist[gid * 256 + tid] = atomic_load_explicit(&h[tid], memory_order_relaxed);
    for (uint k = tid; k < 4096; k += 256) {
        uint v = atomic_load_explicit(&h2[k], memory_order_relaxed);
        if (v) atomic_fetch_add_explicit(&spitzen[k], v, memory_order_relaxed);
    }
}
"""
private let messGruppen = 128
private let messGeraet: (MTLDevice, MTLComputePipelineState) = {
    guard let dev = MTLCreateSystemDefaultDevice() else { fail("keine Grafikeinheit (Metal)") }
    do { return (dev, try dev.makeComputePipelineState(function: try dev.makeLibrary(source: messShader, options: nil).makeFunction(name: "messe")!)) }
    catch { fail("Mess-Shader: \(error)") }
}()

/// Zusatzwerte fuer die Dolby-Vision-Anpassung (VTCore/DVAnpassung.swift), auf 960x408 abgetastet: Bildlicht, Lichter, helle
/// Flaeche, Aenderung zum Vorbild und Kantenaehnlichkeit zu den fuenf Bildern davor (daraus wird ueber jede Bildgrenze das
/// beste von 3x3 Bildpaaren - auch ueber Abschnittsgrenzen, weil die Anlaufbilder mitgemessen werden)
final class Zusatzmesser {
    static let bw = 960, bh = 408, kw = 80, kh = 34, block = 12
    static let nits: [Double] = (0..<1024).map { i in
        let e = min(max((Double(i) - 64) / 876, 0), 1), q = pow(e, 1 / 78.84375)
        return 1e4 * pow(max(q - 0.8359375, 0) / (18.8515625 - 18.6875 * q), 1 / 0.1593017578125)
    }
    let np = bw * bh, xs: [Int], ys: [Int]
    var jetzt = [UInt16](repeating: 0, count: bw * bh), vor = [UInt16](repeating: 0, count: bw * bh)
    var stufenVor: [Double] = []          // Histogramm (128 Stufen) des Vorbilds, leer = keins
    var kanten: [[Float]] = []            // normierte Kantenbilder der letzten 5 Bilder (neuestes zuletzt)

    init(_ w: Int, _ h: Int) {
        xs = (0..<Self.bw).map { (2 * $0 + 1) * w / (2 * Self.bw) }
        ys = (0..<Self.bh).map { (2 * $0 + 1) * h / (2 * Self.bh) }
    }

    /// Spalten: Bildmittel (nits), 99,9-%-Wert (nits), Flaeche > 300 nits (%), mittlere Aenderung (10-bit-Stufen),
    /// Histogrammabstand zum Vorbild, Kantenaehnlichkeit zu 1..5 Bildern davor (-1 = kein solches Bild)
    func messe(_ b: CVPixelBuffer) -> String {
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess, let basis = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { fail("Mess-Bild nicht lesbar") }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let zeile = CVPixelBufferGetBytesPerRowOfPlane(b, 0), bw = Self.bw, bh = Self.bh, kw = Self.kw, kh = Self.kh
        swap(&jetzt, &vor)
        var h = [Int](repeating: 0, count: 1024), klein = [Int32](repeating: 0, count: kw * kh), diff = 0
        jetzt.withUnsafeMutableBufferPointer { j in vor.withUnsafeBufferPointer { v in xs.withUnsafeBufferPointer { xs in
        h.withUnsafeMutableBufferPointer { h in klein.withUnsafeMutableBufferPointer { kl in
            for y in 0..<bh {
                let q = basis.advanced(by: ys[y] * zeile).assumingMemoryBound(to: UInt16.self), z = y * bw, kz = y / Self.block * kw
                var s: Int32 = 0
                for x in 0..<bw { j[z + x] = q[xs[x]] >> 6 }
                for x in 0..<bw { s &+= abs(Int32(j[z + x]) &- Int32(v[z + x])) }
                for x in 0..<bw { h[Int(j[z + x])] &+= 1 }
                for k in 0..<kw { var u: Int32 = 0; for x in (k * Self.block)..<((k + 1) * Self.block) { u &+= Int32(j[z + x]) }; kl[kz + k] &+= u }
                diff += Int(s)
            }
        } } } } }
        var summe = 0.0, hell = 0, zaehl = 0, p999 = -1.0, stufen = [Double](repeating: 0, count: 128)
        for i in 0..<1024 {
            summe += Double(h[i]) * Self.nits[i]; zaehl += h[i]; stufen[i / 8] += Double(h[i]) / Double(np)
            if Self.nits[i] > 300 { hell += h[i] }
            if p999 < 0 && Double(zaehl) >= 0.999 * Double(np) { p999 = Self.nits[i] }
        }
        var abstand = 0.0
        if !stufenVor.isEmpty { for i in 0..<128 { let u = stufen[i] + stufenVor[i]; if u > 0 { let e = stufen[i] - stufenVor[i]; abstand += e * e / u } } }
        // Kantenbild: waagerechte und senkrechte Unterschiede der Flaechenmittel, mittelwertfrei und normiert
        let m = klein.map { Float(Int(Float($0) / Float(Self.block * Self.block) + 0.5)) }
        var g = [Float](repeating: 0, count: 2 * kw * kh)
        for y in 0..<kh { for x in 0..<kw {
            let t = y * kw + x
            if x < kw - 1 { g[t] = m[t + 1] - m[t] }
            if y < kh - 1 { g[kw * kh + t] = m[t + kw] - m[t] }
        } }
        let mittel = g.reduce(0, +) / Float(g.count)
        var quad: Float = 0
        for i in g.indices { g[i] -= mittel; quad += g[i] * g[i] }
        let n = 1 / (quad + Float(g.count)).squareRoot()
        for i in g.indices { g[i] *= n }
        var c: [String] = []
        for k in 1...5 {
            guard kanten.count >= k else { c.append("-1"); continue }
            var s: Float = 0
            kanten[kanten.count - k].withUnsafeBufferPointer { a in g.withUnsafeBufferPointer { b in for i in 0..<a.count { s += a[i] * b[i] } } }
            c.append(String(format: "%.4f", s))
        }
        let aenderung: Double = stufenVor.isEmpty ? -1 : Double(diff) / Double(np)
        if stufenVor.isEmpty { abstand = -1 }
        stufenVor = stufen; kanten.append(g); if kanten.count > 5 { kanten.removeFirst() }
        return String(format: "%.4f %.1f %.3f %.2f %.4f ", summe / Double(np), p999, 100 * Double(hell) / Double(np),
                      aenderung, abstand) + c.joined(separator: " ")
    }
}

final class Messer {
    let mw, mh: Int
    private let zusatz: Zusatzmesser
    let queue: MTLCommandQueue
    var cache: CVMetalTextureCache?
    var pool: CVPixelBufferPool?
    var transfer: VTPixelTransferSession?
    let partBuf: MTLBuffer, histBuf: MTLBuffer, parBuf: MTLBuffer, spitzenBuf: MTLBuffer
    var ring: [[Double]] = []          // normierte Histogramme der letzten 7 gemessenen Bilder (neuestes zuletzt)
    var zeilen: [String] = []
    var sekunden = 0.0, anzahl = 0

    init(_ w: Int, _ h: Int) {
        mw = w; mh = h; zusatz = Zusatzmesser(w, h)
        let dev = messGeraet.0
        queue = dev.makeCommandQueue()!
        partBuf = dev.makeBuffer(length: messGruppen * 16, options: .storageModeShared)!
        histBuf = dev.makeBuffer(length: messGruppen * 256 * 4, options: .storageModeShared)!
        spitzenBuf = dev.makeBuffer(length: 4096 * 4, options: .storageModeShared)!
        var par: [UInt32] = [UInt32(mw / 2), UInt32(mw / 2 * mh / 2)]
        parBuf = dev.makeBuffer(bytes: &par, length: 8, options: .storageModeShared)!
        guard CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache) == kCVReturnSuccess else { fail("Metal-Texturspeicher") }
        var t: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &t) == noErr else { fail("Mess-Umrechner") }
        transfer = t
        let a: [String: Any] = [kCVPixelBufferWidthKey as String: mw, kCVPixelBufferHeightKey as String: mh,
                                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                kCVPixelBufferMetalCompatibilityKey as String: true,
                                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        guard CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &pool) == kCVReturnSuccess else { fail("Mess-Pool") }
    }

    // misst ein Bild; index != nil -> Zeile schreiben (kodiertes Bild), sonst nur Histogramm merken (Anlaufbild)
    func messe(_ src: CVPixelBuffer, index: Int?) {
        let t0 = Date()
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool!, &pb)
        guard let b = pb else { fail("Mess-Puffer") }
        let r = VTPixelTransferSessionTransferImage(transfer!, from: src, to: b)
        if r != noErr { fail("Mess-Umrechnung (\(r))") }
        var ty: CVMetalTexture?, tc: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache!, b, nil, .r16Unorm, mw, mh, 0, &ty) == kCVReturnSuccess,
              CVMetalTextureCacheCreateTextureFromImage(nil, cache!, b, nil, .rg16Unorm, mw / 2, mh / 2, 1, &tc) == kCVReturnSuccess,
              let my = CVMetalTextureGetTexture(ty!), let mc = CVMetalTextureGetTexture(tc!) else { fail("Mess-Textur") }
        memset(spitzenBuf.contents(), 0, 4096 * 4)
        let cmd = queue.makeCommandBuffer()!
        let enc = cmd.makeComputeCommandEncoder()!
        enc.setComputePipelineState(messGeraet.1)
        enc.setBuffer(spitzenBuf, offset: 0, index: 3)
        enc.setTexture(my, index: 0); enc.setTexture(mc, index: 1)
        enc.setBuffer(parBuf, offset: 0, index: 0); enc.setBuffer(partBuf, offset: 0, index: 1); enc.setBuffer(histBuf, offset: 0, index: 2)
        enc.dispatchThreadgroups(MTLSize(width: messGruppen, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit()
        let zusatzwerte = zusatz.messe(b)   // rechnet, waehrend die Grafikeinheit misst
        cmd.waitUntilCompleted()
        if cmd.status != .completed { fail("Mess-Shader lief nicht (\(String(describing: cmd.error)))") }
        let part = partBuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: messGruppen)
        var mx: Float = 0, mn: Float = 1, sm = 0.0, sy = 0.0
        for g in 0..<messGruppen { let v = part[g]; mx = max(mx, v.x); mn = min(mn, v.y); sm += Double(v.z); sy += Double(v.w) }
        let hp = histBuf.contents().bindMemory(to: UInt32.self, capacity: messGruppen * 256)
        var hist = [Double](repeating: 0, count: 256)
        for g in 0..<messGruppen { for k in 0..<256 { hist[k] += Double(hp[g * 256 + k]) } }
        let npx = Double(mw * mh)
        for k in 0..<256 { hist[k] /= npx }
        if let idx = index {
            // 99,99-%-Wert der max-RGB-Helligkeit: hellste 0,01 % der Pixel ausser Acht (gegen Dolby geprueft, 09.12.)
            let sp = spitzenBuf.contents().bindMemory(to: UInt32.self, capacity: 4096)
            let ziel = UInt64((0.9999 * Double(mw * mh)).rounded(.up))
            var acc: UInt64 = 0, p9999 = 4095
            for c in 0..<4096 { acc += UInt64(sp[c]); if acc >= ziel { p9999 = c; break } }
            var d: [String] = []
            for k in 1...7 {
                guard ring.count >= k else { d.append("-1"); continue }
                let q = ring[ring.count - k]
                var s = 0.0
                for j in 0..<256 { let u = hist[j] + q[j]; if u > 0 { let e = hist[j] - q[j]; s += e * e / u } }
                d.append(String(format: "%.4f", 100 * s))
            }
            zeilen.append(String(format: "%d %d %d %.3f %.3f ", idx, Int((mn * 4095).rounded()), Int((mx * 4095).rounded()),
                                 sm / npx * 4095, sy / npx * 4095) + d.joined(separator: " ") + " \(p9999) " + zusatzwerte)
        }
        ring.append(hist); if ring.count > 7 { ring.removeFirst() }
        sekunden += Date().timeIntervalSince(t0); anzahl += 1
    }
}
