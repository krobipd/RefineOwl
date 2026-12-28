// Dolby Vision Profil 5 -> HDR10 (BT.2020, PQ, begrenzter Bereich) auf der Grafikeinheit. Werte je Bild aus der Datei von VTCore
// (DolbyVision5.swift, dort steht der Rechenweg und die Lage der Werte). Schnitt der Balken inklusive.
// Farbe je Farbpunkt genau an dessen Ort (gemittelte Helligkeit der umliegenden Bildpunkte), Helligkeit je Bildpunkt mit zwischen den
// Farbpunkten gemittelter Farbe - so wird die Farbe nicht weicher als in der Quelle.
import Foundation
import CoreVideo
import CoreMedia
import VideoToolbox
import Metal

final class DV5Datei: Sendable {
    let bilder: Int
    private let starts: [Int32], werte: Data
    static let laenge = 21 + 3 * 194

    init(_ pfad: String) {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: pfad)), d.count >= 16 else { fail("--dv5 nicht lesbar: \(pfad)") }
        func int(_ o: Int) -> Int { Int(d.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: Int32.self)) }) }
        let n = int(8), satz = 4 + Self.laenge * 4
        guard int(0) == 0x35564452, int(12) == Self.laenge, n > 0, d.count == 16 + n * satz, int(16) == 0 else { fail("--dv5: Datei unbrauchbar") }
        bilder = int(4)
        starts = (0..<n).map { Int32(int(16 + $0 * satz)) }
        werte = d
    }
    /// Umrechnungswerte des Bilds
    func fuer(_ bild: Int) -> Data {
        var a = 0, b = starts.count   // letzter Abschnitt, der bei oder vor dem Bild beginnt
        while b - a > 1 { let m = (a + b) / 2; if Int(starts[m]) <= bild { a = m } else { b = m } }
        let o = 16 + a * (4 + Self.laenge * 4) + 4
        return werte.subdata(in: o..<(o + Self.laenge * 4))
    }
}

private let dv5Shader = """
#include <metal_stdlib>
using namespace metal;
struct P { int l; int t; int links; };   // Zuschnitt links/oben; links = 1: Farbpunkte senkrecht zwischen zwei Zeilen, 0: auf der oberen Zeile

static float kurve(constant float* w, int c, float3 roh) {
    constant float* b = w + 21 + c * 194;
    int n = int(b[0]);
    float x = clamp(roh[c], b[1], b[1 + n]);
    int i = 0;
    while (i < n - 1 && x >= b[2 + i]) i++;
    constant float* p = b + 10 + i * 23;
    int art = int(p[0]);
    float s = p[1];
    if (art == 0) s += (p[2] + p[3] * x) * x;
    else {
        float t[7] = { roh.x, roh.y, roh.z, roh.x * roh.y, roh.x * roh.z, roh.y * roh.z, roh.x * roh.y * roh.z };
        float h[7] = { 1, 1, 1, 1, 1, 1, 1 };
        for (int o = 0; o < art; o++) for (int q = 0; q < 7; q++) { h[q] *= t[q]; s += p[2 + o * 7 + q] * h[q]; }
    }
    return clamp(s, 0.0, 1.0);
}
static float3 pqLinear(float3 x) {
    float3 p = powr(max(x, 0.0), 1.0 / 78.84375);
    return powr(max(p - 0.8359375, 0.0) / (18.8515625 - 18.6875 * p), 1.0 / 0.1593017578125);
}
static float3 pqKurve(float3 y) {
    float3 p = powr(clamp(y, 0.0, 1.0), 0.1593017578125);
    return powr((0.8359375 + 18.8515625 * p) / (1.0 + 18.6875 * p), 78.84375);
}
static float3 mal(constant float* m, float3 v) {
    return float3(dot(float3(m[0], m[1], m[2]), v), dot(float3(m[3], m[4], m[5]), v), dot(float3(m[6], m[7], m[8]), v));
}
static float3 rgb(constant float* w, float3 roh) {
    float3 s = float3(kurve(w, 0, roh), kurve(w, 1, roh), kurve(w, 2, roh)) - float3(w[9], w[10], w[11]);
    return pqKurve(mal(w + 12, pqLinear(mal(w, s))));
}
constant float3 KY = float3(0.2627, 0.6780, 0.0593);
constant float K10 = 65535.0 / 64.0 / 1023.0;      // 10 bit in den oberen Bits von 16 -> 0...1
constant float A10 = 64.0 / 65535.0;

kernel void dv5(texture2d<float, access::sample> ty [[texture(0)]], texture2d<float, access::sample> tc [[texture(1)]],
                texture2d<float, access::write> ay [[texture(2)]], texture2d<float, access::write> ac [[texture(3)]],
                constant float* w [[buffer(0)]], constant P& p [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
    constexpr sampler nah(coord::pixel, address::clamp_to_edge, filter::nearest);
    constexpr sampler lin(coord::pixel, address::clamp_to_edge, filter::linear);
    int2 o = int2(g) * 2 + int2(p.l, p.t);
    for (int dy = 0; dy < 2; dy++) for (int dx = 0; dx < 2; dx++) {
        int2 q = o + int2(dx, dy);
        float2 cq = float2(float(q.x) * 0.5 + 0.5, float(q.y) * 0.5 + (p.links ? 0.25 : 0.5));
        float3 c = rgb(w, float3(ty.sample(nah, float2(q) + 0.5).r, tc.sample(lin, cq).rg) * K10);
        ay.write(float4(rint(64.0 + 876.0 * dot(KY, c)) * A10, 0, 0, 0), g * 2 + uint2(dx, dy));
    }
    // Helligkeit am Ort des Farbpunkts: waagrecht 1-2-1, senkrecht zwei Zeilen (links) bzw. 1-2-1
    float y = 0.0, summe = 0.0;
    for (int dy = p.links ? 0 : -1; dy < 2; dy++) for (int dx = -1; dx < 2; dx++) {
        float g2 = (dx == 0 ? 2.0 : 1.0) * (p.links || dy != 0 ? 1.0 : 2.0);
        y += g2 * ty.sample(nah, float2(o + int2(dx, dy)) + 0.5).r; summe += g2;
    }
    float3 c = rgb(w, float3(y / summe, tc.sample(nah, float2(o / 2) + 0.5).rg) * K10);
    float l = dot(KY, c);
    ac.write(float4(rint(512.0 + 896.0 * (c.b - l) / 1.8814) * A10, rint(512.0 + 896.0 * (c.r - l) / 1.4746) * A10, 0, 0), g);
}
"""

private let dv5Geraet: (MTLDevice, MTLComputePipelineState) = {
    guard let dev = MTLCreateSystemDefaultDevice() else { fail("keine Grafikeinheit (Metal)") }
    do { return (dev, try dev.makeComputePipelineState(function: try dev.makeLibrary(source: dv5Shader, options: nil).makeFunction(name: "dv5")!)) }
    catch { fail("Shader fuer Dolby Vision Profil 5: \(error)") }
}()

/// einer je Abschnitt (eigene Befehlsschlange)
final class DV5Umrechner {
    private let datei: DV5Datei, a: Aufruf, q: Quelle, queue: MTLCommandQueue
    private var cache: CVMetalTextureCache?, zwischen: CVPixelBufferPool?, ziel: CVPixelBufferPool?, transfer: VTPixelTransferSession?
    var sekunden = 0.0, anzahl = 0

    init(_ d: DV5Datei, _ a: Aufruf, _ q: Quelle) {
        datei = d; self.a = a; self.q = q
        queue = dv5Geraet.0.makeCommandQueue()!
        guard CVMetalTextureCacheCreate(nil, nil, dv5Geraet.0, nil, &cache) == kCVReturnSuccess else { fail("Metal-Texturspeicher") }
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) == noErr else { fail("Pixel-Umrechner nicht verfuegbar") }
        func pool(_ format: OSType) -> CVPixelBufferPool {
            let form: [String: Any] = [kCVPixelBufferWidthKey as String: q.w, kCVPixelBufferHeightKey as String: q.h, kCVPixelBufferPixelFormatTypeKey as String: format,
                                    kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
            var p: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, form as CFDictionary, &p) == kCVReturnSuccess else { fail("Pixelpuffer-Pool (dv5)") }
            return p!
        }
        zwischen = pool(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange); ziel = pool(fmt)
    }

    private func textur(_ b: CVPixelBuffer, _ ebene: Int) -> CVMetalTexture {
        var t: CVMetalTexture?
        let r = CVMetalTextureCacheCreateTextureFromImage(nil, cache!, b, [kCVMetalTextureUsage as String: MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue] as CFDictionary,
                                                          ebene == 0 ? .r16Unorm : .rg16Unorm, CVPixelBufferGetWidthOfPlane(b, ebene), CVPixelBufferGetHeightOfPlane(b, ebene), ebene, &t)
        guard r == kCVReturnSuccess, let x = t else { fail("Textur (dv5, \(r))") }
        return x
    }

    func umrechnen(_ src: CVPixelBuffer, _ bild: Int) -> CVPixelBuffer {
        let t0 = Date()
        var z: CVPixelBuffer?, zu: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, zwischen!, &z); CVPixelBufferPoolCreatePixelBuffer(nil, ziel!, &zu)
        guard let zb = z, let ab = zu, let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { fail("Puffer (dv5)") }
        let texturen = [textur(src, 0), textur(src, 1), textur(zb, 0), textur(zb, 1)]
        enc.setComputePipelineState(dv5Geraet.1)
        for (i, t) in texturen.enumerated() { enc.setTexture(CVMetalTextureGetTexture(t), index: i) }
        datei.fuer(bild).withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        var p: [Int32] = [Int32(q.zuschnitt.l), Int32(q.zuschnitt.t), a.chroma == kCVImageBufferChromaLocation_Left as String ? 1 : 0]
        enc.setBytes(&p, length: 12, index: 1)
        enc.dispatchThreads(MTLSize(width: q.w / 2, height: q.h / 2, depth: 1), threadsPerThreadgroup: MTLSize(width: dv5Geraet.1.threadExecutionWidth, height: 8, depth: 1))
        enc.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
        if cmd.status != .completed { fail("Farbumrechnung lief nicht (\(String(describing: cmd.error)))") }
        withExtendedLifetime(texturen) {}
        for b in [zb, ab] {
            for (k, v) in [(kCVImageBufferColorPrimariesKey, a.farbe.primaer), (kCVImageBufferTransferFunctionKey, a.farbe.kurve), (kCVImageBufferYCbCrMatrixKey, a.farbe.matrix),
                           (kCVImageBufferChromaLocationTopFieldKey, a.chroma), (kCVImageBufferChromaLocationBottomFieldKey, a.chroma)] { CVBufferSetAttachment(b, k, v as CFString, .shouldPropagate) }
        }
        let r = VTPixelTransferSessionTransferImage(transfer!, from: zb, to: ab)
        if r != noErr { fail("Pixelpuffer (dv5, \(r))") }
        sekunden += Date().timeIntervalSince(t0); anzahl += 1
        return ab
    }
}
