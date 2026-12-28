// vtenc — Kern von RefineOwl (macOS 26+, Apple Silicon)
// Hardware-Dekodieren (AVAssetReader, '&xv0') -> Apple VideoToolbox Temporal Noise Filter -> Hardware-HEVC-Main10
// (VTCompressionSession, Einstellungen wie HandBrake 1.11 encvt.c bei Preset "quality") -> MOV je Abschnitt.
// Aufruf: vtenc --in video.mov --out enc.mov [--staerke 0.55] [--qualitaet 0.68] [--chroma topleft|left] [--fps 24000/1001]
//               [--master Gx,Gy,Bx,By,Rx,Ry,Wx,Wy,Lmax,Lmin]  (ST 2086, Einheiten 0,00002 bzw. 0,0001 cd/m2)
//               [--cll MaxCLL,MaxFALL] [--segmente N] [--crop L:R:T:B] [--farbe pq|hlg|sdr] [--sdrfarbe Primaries,Matrix]
// --segmente N: der Film wird in N Abschnitte geteilt, die GLEICHZEITIG laufen (eigene Leser/Filter/Encoder). Am Rand
//   liest jeder Abschnitt die Nachbarbilder als Filter-Referenz mit, kodiert aber nur seine eigenen Bilder -> nahtlos.
//   Ausgabe dann <out ohne .mov>.teil<k>.mov (k = 1..N), die der Aufrufer in dieser Reihenfolge aneinanderhaengt.
//   Gemessen M4 (2026-12-07): 1 Abschnitt 29,6 fps, 2 -> 36,5 fps zusammen, 3 -> 37,2 (Video-Block voll).
// --staerke 0 = ohne Filter (nur Diagnose). Fortschritt auf stderr, Ergebniszeile "ERGEBNIS ..." auf stdout.
// WICHTIG: Filter nur mit process(parameters:completionHandler:) aufrufen - die Swift-async-Variante kehrt zu frueh
// zurueck (falsche Bilder, Absturz bei Staerke 1,0; gemessen 2026-12-04).
// --crop L:R:T:B (Pixel): schwarze Balken VOR dem Filter wegschneiden. Apples Pixel-Umrechner (VTPixelTransferSession,
//   ScalingMode CropSourceToCleanAperture) kopiert den markierten Ausschnitt 1:1 in ein kleineres '&xv0'-Bild - kein
//   Skalieren. (ffmpeg hevc_metadata-Crop half nicht: Apples Dekoder richtet sich nach dem MOV-Container, 2026-12-07.)
// Bildgroesse kommt aus dem ersten dekodierten Bild.
// --messen <pfad> (nur PQ): misst jedes kodierte Bild NACH dem Filter auf der Grafikeinheit (Metal) fuer Dolby Vision
//   aus HDR10/HDR10+: max-RGB-Spitze/-Minimum/-Mittel (PQ, 12 bit), Luma-Mittel und Szenen-Abstaende (symmetrisches
//   Chi-Quadrat der 256-Bin-Luma-Histogramme zu den 7 Vorgaengern; Aufteilung und Rechenweg nach hdr-analyze, MIT).
//   Je Abschnitt eine Datei <pfad>.teil<k>, Zeile: index min max mittel_maxrgb mittel_luma d1..d7 p9999 (-1 = kein Vorgaenger;
//   p9999 = 99,99-%-Wert der max-RGB-Helligkeit, seit 2026-12-10 fuer die DV-Szenen-Spitze).
//   Danach zehn Zusatzwerte fuer die Dolby-Vision-Anpassung (Zusatzmesser): licht p999 hell pix hist kante1..kante5.
//   Gemessen M4 (07.12.): kein Tempoverlust (Filter-Block bleibt die Grenze), ~4,5 ms/Bild auf der GPU, CPU +1 %;
//   halbe Messgroesse war nicht schneller -> volle Aufloesung. Ungefiltert gleiche Werte wie hdr-analyze 0.9.0.
import Foundation
import AVFoundation
import VideoToolbox
import CoreVideo
import CoreMedia
import Metal

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func fail(_ s: String) -> Never { log("FEHLER: " + s); exit(2) }

var opts: [String: String] = [:]
var argIt = CommandLine.arguments.dropFirst().makeIterator()
while let a = argIt.next() {
    guard a.hasPrefix("--") else { fail("unbekanntes Argument \(a)") }
    opts[String(a.dropFirst(2))] = argIt.next() ?? ""
}
guard let inPath = opts["in"], let outPath = opts["out"] else {
    fail("Aufruf: vtenc --in video.mov --out enc.mov [--staerke 0.55] [--qualitaet 0.68] [--segmente N] [--master ...] [--cll ...]")
}
let strength = Float(opts["staerke"] ?? "0.55") ?? 0.55
let useFilter = strength > 0
let quality = Double(opts["qualitaet"] ?? "0.68") ?? 0.68
var segCount = max(1, Int(opts["segmente"] ?? "1") ?? 1)
let fmt: OSType = kCVPixelFormatType_Lossless_420YpCbCr10PackedBiPlanarVideoRange   // '&xv0'

func beData(_ values: [(UInt64, Int)]) -> Data {   // (Wert, Bytes) big-endian
    var d = Data()
    for (v, n) in values { for k in stride(from: n - 1, through: 0, by: -1) { d.append(UInt8((v >> UInt64(8 * k)) & 0xff)) } }
    return d
}
var masterData: Data?
if let m = opts["master"], !m.isEmpty {
    let v = m.split(separator: ",").map { UInt64($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
    guard v.count == 10 else { fail("--master braucht 10 Werte") }
    masterData = beData(v[0..<8].map { ($0, 2) } + [(v[8], 4), (v[9], 4)])
}
var cllData: Data?
if let c = opts["cll"], !c.isEmpty {
    let v = c.split(separator: ",").map { UInt64($0) ?? 0 }
    guard v.count == 2 else { fail("--cll braucht 2 Werte") }
    cllData = beData([(v[0], 2), (v[1], 2)])
}
let chroma: CFString = (opts["chroma"] ?? "topleft") == "left" ? kCVImageBufferChromaLocation_Left : kCVImageBufferChromaLocation_TopLeft
// --farbe pq (HDR10/Dolby Vision, Standard) | hlg | sdr (BT.709). 8-bit-Quellen kommen vom Dekoder ebenfalls als
// 10 bit ('&xv0') und werden wie bei HandBrakes "H.265 10-bit" als Main10 kodiert.
let farbe = opts["farbe"] ?? "pq"
// --sdrfarbe P,M (nur sdr): Farbkennung der Quelle nach H.273 - P 1 = BT.709, 5 = BT.601 PAL, 6 = BT.601 NTSC; M 1 = BT.709,
//   6 = BT.601. Die Bildwerte bleiben unveraendert, also muss die Kennung der Quelle mitgehen (21.12.: BT.601 hiess BT.709).
let sdrFarbe = (opts["sdrfarbe"] ?? "1,1").split(separator: ",").map { Int($0) ?? 0 }
let (colPrim, colTrans, colMatrix): (CFString, CFString, CFString) = {
    switch farbe {
    case "hlg": return (kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferYCbCrMatrix_ITU_R_2020)
    case "sdr":
        guard sdrFarbe.count == 2, [1, 5, 6].contains(sdrFarbe[0]), [1, 6].contains(sdrFarbe[1]) else { fail("--sdrfarbe braucht Primaries,Matrix (1|5|6,1|6)") }
        return (sdrFarbe[0] == 5 ? kCVImageBufferColorPrimaries_EBU_3213 : sdrFarbe[0] == 6 ? kCVImageBufferColorPrimaries_SMPTE_C : kCVImageBufferColorPrimaries_ITU_R_709_2,
                kCVImageBufferTransferFunction_ITU_R_709_2,
                sdrFarbe[1] == 6 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2)
    case "pq": return (kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferYCbCrMatrix_ITU_R_2020)
    default: fail("--farbe muss pq, hlg oder sdr sein")
    }
}()

// --fortschritt 1 (App, 07.12.): zusaetzlich jede Sekunde "FORTSCHRITT <bilder> <gesamt> <fps>" auf stderr; dafuer wird
//   die Bildtabelle auch bei einem Abschnitt gelesen.
let fortschritt = opts["fortschritt"] != nil
// --bereich START:DAUER (Sekunden, App 1.0.2): nur dieser Zeitbereich - fuer die einmalige Tempo-Messung je Mac. Liest nur
//   den Bereich (kein Schneiden -> keine Probleme mit offenen Bildgruppen); eigener Pfad, der Normalfall bleibt unveraendert.
//   ERGEBNIS hat dann zusaetzlich fps_mitte (Tempo zwischen 20 und 80 % der Bilder, ohne Anlauf/Auslauf der Abschnitte).
let bereich: (Double, Double)? = {
    guard let b = opts["bereich"], !b.isEmpty else { return nil }
    let t = b.split(separator: ":").compactMap { Double($0) }
    guard t.count == 2, t[0] >= 0, t[1] > 0 else { fail("--bereich braucht START:DAUER in Sekunden") }
    return (t[0], t[1])
}()

// --bildpunkt H:V: Seitenverhaeltnis der Bildpunkte, wenn sie nicht quadratisch sind (z. B. 64:45 bei DVD-Material)
let bildpunkt: (Int, Int)? = {
    let t = (opts["bildpunkt"] ?? "").split(separator: ":").compactMap { Int($0) }
    return t.count == 2 && t[0] > 0 && t[1] > 0 ? (t[0], t[1]) : nil
}()

// --- Quelle -----------------------------------------------------------------------------------------------------
let asset = AVURLAsset(url: URL(fileURLWithPath: inPath))
// Fehler beim Oeffnen als saubere Meldung statt Swift-Abbruch mit Absturzbericht (gesehen 07.12. bei fehlender Datei)
let trackOpt: AVAssetTrack?
do { trackOpt = try await asset.loadTracks(withMediaType: .video).first }
catch { fail("Quelle nicht lesbar (\(inPath)): \(error.localizedDescription)") }
if trackOpt == nil { fail("keine Videospur in \(inPath)") }
let track = trackOpt!   // globale Konstante (guard-let waere fuer Funktionen/Klassen unsichtbar)
var fps = 24.0
do { fps = Double(try await track.load(.nominalFrameRate)) } catch { fail("Bildrate nicht lesbar: \(error.localizedDescription)") }
if let f = opts["fps"], !f.isEmpty {   // genaue Bildrate der Quelle, z. B. 24000/1001 (die MOV-Angabe kann abweichen)
    let p = f.split(separator: "/").compactMap { Double($0) }
    if p.count == 2, p[1] > 0 { fps = p[0] / p[1] } else if p.count == 1 { fps = p[0] }
}
let canCursor = (try? await track.load(.canProvideSampleCursors)) ?? false

// --dv5 <datei>: Quelle in Dolby Vision Profil 5 (Farbraum von Dolby, voller Bereich) - jedes Bild wird vor dem Filter auf der Grafikeinheit nach
//   HDR10 umgerechnet. Der Dekoder liefert dann den vollen Bereich unkomprimiert (keine Rundung auf den begrenzten Bereich, von Metal lesbar).
let dv5 = opts["dv5"].flatMap { $0.isEmpty ? nil : DV5Datei($0) }
let leseFmt: OSType = dv5 == nil ? fmt : kCVPixelFormatType_420YpCbCr10BiPlanarFullRange

/// Leser fuer die Bilder der Quelle, noch nicht gestartet
func bildLeser(_ r: AVAssetReader) -> AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>> {
    var form: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: leseFmt, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
    if dv5 != nil { form[kCVPixelBufferMetalCompatibilityKey as String] = true }
    return r.outputProvider(for: AVAssetReaderTrackOutput(track: track, outputSettings: form))
}

// echte Bildgroesse (und Zeitstempel) aus dem ersten dekodierten Bild
var w = 0, h = 0
var firstDecodedPTS = CMTime.invalid
do {
    let r = try AVAssetReader(asset: asset)
    let bilder = bildLeser(r)
    try r.start()
    while let sb = try await bilder.next() {
        if let ib = sb.withUnsafeSampleBuffer({ CMSampleBufferGetImageBuffer($0) }) {
            if CVPixelBufferGetPixelFormatType(ib) != leseFmt { fail("Dekoder liefert nicht das verlangte Bildformat") }
            w = CVPixelBufferGetWidth(ib); h = CVPixelBufferGetHeight(ib)
            firstDecodedPTS = sb.presentationTimeStamp; break
        }
    }
    r.cancelReading()
} catch { fail("Reader: \(error.localizedDescription)") }
if w == 0 || h == 0 { fail("kein Bild dekodierbar") }
// Zuschnitt: srcW/srcH = dekodiert, w/h = verarbeitet und kodiert
let srcW = w, srcH = h
var crop = (l: 0, r: 0, t: 0, b: 0)
if let c = opts["crop"], !c.isEmpty {
    let v = c.split(separator: ":").map { Int($0) ?? -1 }
    guard v.count == 4, v.allSatisfy({ $0 >= 0 && $0 % 2 == 0 }) else { fail("--crop braucht L:R:T:B (gerade Pixel)") }
    crop = (v[0], v[1], v[2], v[3])
    w = srcW - crop.l - crop.r; h = srcH - crop.t - crop.b
    if w < 160 || h < 64 { fail("Zuschnitt laesst kein Bild uebrig") }
}
let useCrop = crop.l + crop.r + crop.t + crop.b > 0
let cleanAperture: CFDictionary = [
    kCVImageBufferCleanApertureWidthKey: w, kCVImageBufferCleanApertureHeightKey: h,
    kCVImageBufferCleanApertureHorizontalOffsetKey: Double(crop.l - crop.r) / 2.0,
    kCVImageBufferCleanApertureVerticalOffsetKey: Double(crop.t - crop.b) / 2.0] as CFDictionary

// Bild-Zeitstempel in Anzeigereihenfolge (nur fuer Abschnitte noetig; Sample-Cursor liest nur die Tabelle)
var ptsList: [CMTime] = []
if segCount > 1 || fortschritt || bereich != nil || dv5 != nil {
    if canCursor, let c = track.makeSampleCursor(presentationTimeStamp: .zero) {
        ptsList.append(c.presentationTimeStamp)
        while c.stepInPresentationOrder(byCount: 1) == 1 { ptsList.append(c.presentationTimeStamp) }
        for k in 1..<ptsList.count where CMTimeCompare(ptsList[k], ptsList[k - 1]) <= 0 {
            fail("Zeitstempel nicht streng steigend bei Bild \(k)")
        }
        // Die Bildtabelle zaehlt in Medienzeit, der Leser liefert Anzeigezeit (Schnittliste/B-Bild-Versatz, z. B. 2 Bilder
        // = 0,083 s, gemessen 2026-12-07) -> auf das erste dekodierte Bild ausrichten.
        if firstDecodedPTS.isValid, let f = ptsList.first {
            let delta = CMTimeSubtract(f, firstDecodedPTS)
            if delta.value != 0 { ptsList = ptsList.map { CMTimeSubtract($0, delta) } }
        }
    }
    if segCount > 1 && ptsList.count < segCount * 50 {
        log("Hinweis: Abschnitte nicht moeglich (\(ptsList.count) Bilder ermittelt) - laufe in einem Stueck")
        segCount = 1
    }
}
let total = segCount > 1 ? ptsList.count : 0
if let d = dv5, d.bilder != ptsList.count { fail("--dv5: Kurven fuer \(d.bilder) Bilder, der Film hat \(ptsList.count)") }
if dv5 != nil && farbe != "pq" { fail("--dv5 nur mit --farbe pq") }
/// Nummer des Bilds (Anzeigereihenfolge) zu einem Zeitpunkt; hoechstens ein Viertel Bild daneben, sonst Abbruch statt falscher Kurve
func bildNummer(_ pts: CMTime) -> Int {
    var a = 0, b = ptsList.count
    while a < b { let m = (a + b) / 2; if CMTimeCompare(ptsList[m], pts) < 0 { a = m + 1 } else { b = m } }
    let i = [a - 1, a].filter { ptsList.indices.contains($0) }.min { abs(ptsList[$0].seconds - pts.seconds) < abs(ptsList[$1].seconds - pts.seconds) }
    guard let n = i, abs(ptsList[n].seconds - pts.seconds) < 0.25 / fps else { fail("--dv5: kein Bild zum Zeitpunkt \(pts.seconds)") }
    return n
}
var gesamtBilder = ptsList.count
var bereichIdx: (Int, Int)? = nil
if let (bs, bd) = bereich {
    let i0 = ptsList.firstIndex { $0.seconds >= bs } ?? ptsList.count
    let i1 = ptsList.firstIndex { $0.seconds >= bs + bd } ?? ptsList.count
    if i1 - i0 < max(segCount, 1) * 50 { fail("--bereich: zu wenige Bilder (\(i1 - i0)) fuer \(segCount) Abschnitt(e)") }
    bereichIdx = (i0, i1)
    gesamtBilder = i1 - i0
}
log(String(format: "vtenc: %dx%d%@, %.3f fps, Filter %@, Qualitaet %.2f, %d Abschnitt(e)%@", w, h,
           useCrop ? " (aus \(srcW)x\(srcH) zugeschnitten)" : "", fps,
           useFilter ? String(format: "%.2f", strength) : "aus", quality, segCount,
           bereichIdx != nil ? ", Bereich \(gesamtBilder) Bilder" : segCount > 1 ? ", \(total) Bilder" : ""))

// --- Encoder (Werte wie HandBrake encvt.c, Preset "quality") ----------------------------------------------------
func makeEncoder() -> VTCompressionSession {
    var sOpt: VTCompressionSession?
    let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true] as CFDictionary
    guard VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC,
                                     encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                     outputCallback: nil, refcon: nil, compressionSessionOut: &sOpt) == noErr,
          let s = sOpt else { fail("Hardware-HEVC-Encoder nicht verfuegbar") }
    func setp(_ key: CFString, _ value: CFTypeRef, _ name: String) {
        let r = VTSessionSetProperty(s, key: key, value: value)
        if r != noErr { log("Hinweis: \(name) nicht gesetzt (\(r))") }
    }
    setp(kVTCompressionPropertyKey_RealTime, kCFBooleanFalse, "RealTime")
    setp(kVTCompressionPropertyKey_AllowTemporalCompression, kCFBooleanTrue, "AllowTemporalCompression")
    setp(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanTrue, "AllowFrameReordering")
    setp(kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: Int(fps.rounded()) * 10 + 1), "MaxKeyFrameInterval")
    setp(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanFalse, "PrioritizeEncodingSpeedOverQuality")
    setp(kVTCompressionPropertyKey_SuggestedLookAheadFrameCount, NSNumber(value: 16), "SuggestedLookAheadFrameCount")
    setp(kVTCompressionPropertyKey_ColorPrimaries, colPrim, "ColorPrimaries")
    setp(kVTCompressionPropertyKey_TransferFunction, colTrans, "TransferFunction")
    setp(kVTCompressionPropertyKey_YCbCrMatrix, colMatrix, "YCbCrMatrix")
    setp("ChromaLocationTopField" as CFString, chroma, "ChromaLocationTopField")
    setp("ChromaLocationBottomField" as CFString, chroma, "ChromaLocationBottomField")
    if let m = masterData { setp(kVTCompressionPropertyKey_MasteringDisplayColorVolume, m as CFData, "MasteringDisplayColorVolume") }
    if let c = cllData { setp(kVTCompressionPropertyKey_ContentLightLevelInfo, c as CFData, "ContentLightLevelInfo") }
    setp(kVTCompressionPropertyKey_HDRMetadataInsertionMode, kVTHDRMetadataInsertionMode_None, "HDRMetadataInsertionMode")
    setp(kVTCompressionPropertyKey_PreserveDynamicHDRMetadata, kCFBooleanFalse, "PreserveDynamicHDRMetadata")
    setp(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps), "ExpectedFrameRate")
    if let p = bildpunkt {
        setp(kVTCompressionPropertyKey_PixelAspectRatio, [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: p.0,
                                                          kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: p.1] as CFDictionary, "PixelAspectRatio")
    }
    setp(kVTCompressionPropertyKey_Quality, NSNumber(value: quality), "Quality")
    setp(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main10_AutoLevel, "ProfileLevel")
    guard VTCompressionSessionPrepareToEncodeFrames(s) == noErr else { fail("Encoder-Vorbereitung") }
    return s
}

// --- Messung fuer Dolby Vision (GPU) -------------------------------------------------------------------------------
let messPfad = opts["messen"].flatMap { $0.isEmpty ? nil : $0 }
if messPfad != nil && farbe != "pq" { fail("--messen nur bei PQ") }
let messShader = """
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
let messGruppen = 128
let messDevice: MTLDevice? = messPfad == nil ? nil : MTLCreateSystemDefaultDevice()
let messPSO: MTLComputePipelineState? = {
    guard let dev = messDevice else { if messPfad != nil { fail("keine Grafikeinheit (Metal)") }; return nil }
    do {
        let lib = try dev.makeLibrary(source: messShader, options: nil)
        return try dev.makeComputePipelineState(function: lib.makeFunction(name: "messe")!)
    } catch { fail("Mess-Shader: \(error)") }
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
    let mw = w, mh = h
    let zusatz = Zusatzmesser(w, h)
    let queue: MTLCommandQueue
    var cache: CVMetalTextureCache?
    var pool: CVPixelBufferPool?
    var transfer: VTPixelTransferSession?
    let partBuf: MTLBuffer, histBuf: MTLBuffer, parBuf: MTLBuffer, spitzenBuf: MTLBuffer
    var ring: [[Double]] = []          // normierte Histogramme der letzten 7 gemessenen Bilder (neuestes zuletzt)
    var zeilen: [String] = []
    var sekunden = 0.0, anzahl = 0

    init() {
        let dev = messDevice!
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
        enc.setComputePipelineState(messPSO!)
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

// --- Fortschritt ueber alle Abschnitte ----------------------------------------------------------------------------
let progressLock = NSLock()
var doneFrames = 0
// --bereich (Tempo-Messung der App): Zeitpunkte bei 20 % und 80 % der Bilder -> fps_mitte ohne Anlauf und Auslauf,
// sonst benachteiligen die Anlaufkosten je Abschnitt in kurzen Stuecken die hoeheren Abschnittszahlen
var mitteMarken = (-1, -1)
var mitteZeiten: (Date?, Date?) = (nil, nil)
func addDone() {
    progressLock.lock(); doneFrames += 1
    if doneFrames == mitteMarken.0 { mitteZeiten.0 = Date() } else if doneFrames == mitteMarken.1 { mitteZeiten.1 = Date() }
    progressLock.unlock()
}

struct Abschnittsfehler: Error, CustomStringConvertible { let text: String; var description: String { text } }

/// Bilder zwischen Encoder und Datei zaehlen: kommt das Laufwerk nicht nach, wartet das Kodieren, statt den Speicher zu fuellen
final class Stau: @unchecked Sendable {
    private let lock = NSLock()
    private var unterwegs = 0
    private var zuViele: Bool { lock.withLock { unterwegs >= 240 } }   // mehr als der Encoder selbst zurueckhaelt
    func dazu() async {
        while zuViele { try? await Task.sleep(for: .milliseconds(1)) }
        lock.withLock { unterwegs += 1 }
    }
    func weg() { lock.withLock { unterwegs -= 1 } }
}

// --- ein Abschnitt ------------------------------------------------------------------------------------------------
final class Segment {
    let index: Int
    var procStart: CMTime?       // filtere ab hier (Anlauf: der Filter baut ein Gedaechtnis ueber mehrere Bilder auf;
                                 // ohne Anlauf war das erste Bild eines Abschnitts sichtbar weniger entrauscht, 07.12.)
    let encStart: CMTime?        // kodiere Bilder mit PTS >= encStart (nil = ab Anfang)
    let encEnd: CMTime?          // ... und PTS < encEnd (nil = bis Ende)
    let readRange: CMTimeRange?  // Leserbereich inkl. Referenzbilder
    let expectedCount: Int?      // Soll-Bildzahl (nur bei Abschnitten)
    let firstIndex: Int          // Bildnummer (Anzeigereihenfolge, ab 0) des ersten kodierten Bilds
    let outFile: String
    var messer: Messer?
    var nEncoded = 0, nSubmitted = 0
    var firstPTS = CMTime.invalid, lastPTS = CMTime.invalid
    var zeiten: [Double] = []    // Zeitpunkt jedes kodierten Bilds (s, Anzeigereihenfolge)
    // Filter wird im Hauptthread eingerichtet (prepare): gleichzeitiges Einrichten in mehreren Threads liess Apples
    // Konfiguration falsche Hoechstmasse melden ("frameWidth is greater than maximumDimensions", 2026-12-07)
    private let proc = VTFrameProcessor()
    private var prevN = 1, nextN = 2
    private var dstPool: CVPixelBufferPool?
    private var cropPool: CVPixelBufferPool?
    private var transfer: VTPixelTransferSession?
    private var umrechner: DV5Umrechner?

    init(index: Int, encStart: CMTime?, encEnd: CMTime?, readRange: CMTimeRange?, expectedCount: Int?, firstIndex: Int, outFile: String) {
        self.index = index; self.encStart = encStart; self.encEnd = encEnd; self.readRange = readRange
        self.expectedCount = expectedCount; self.firstIndex = firstIndex; self.outFile = outFile
    }

    func prepare() {
        if messPfad != nil { messer = Messer() }
        if let d = dv5 { umrechner = DV5Umrechner(d) } else if useCrop {   // --dv5 schneidet selbst zu
            var t: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &t) == noErr, let ts = t else {
                fail("Pixel-Umrechner nicht verfuegbar")
            }
            VTSessionSetProperty(ts, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_CropSourceToCleanAperture)
            transfer = ts
            let a: [String: Any] = [kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
                                    kCVPixelBufferPixelFormatTypeKey as String: fmt,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
            guard CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &cropPool) == kCVReturnSuccess else { fail("Zuschnitt-Pool") }
        }
        guard useFilter else { return }
        guard let cfg = VTTemporalNoiseFilterConfiguration(frameWidth: w, frameHeight: h, sourcePixelFormat: fmt) else {
            fail("Filter lehnt \(w)x\(h) &xv0 ab")
        }
        prevN = max(1, Int(cfg.previousFrameCount ?? 1)); nextN = max(1, Int(cfg.nextFrameCount ?? 2))
        var a = cfg.destinationPixelBufferAttributes
        a[kCVPixelBufferWidthKey as String] = w; a[kCVPixelBufferHeightKey as String] = h
        a[kCVPixelBufferPixelFormatTypeKey as String] = fmt
        if a[kCVPixelBufferIOSurfacePropertiesKey as String] == nil { a[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]() }
        guard CVPixelBufferPoolCreate(nil, nil, a as CFDictionary, &dstPool) == kCVReturnSuccess else { fail("Pixelpuffer-Pool") }
        do { try proc.startSession(configuration: cfg) } catch { fail("Filter-Start Abschnitt \(index + 1): \(error)") }
    }

    func inRange(_ pts: CMTime) -> Bool {
        if let s = encStart, CMTimeCompare(pts, s) < 0 { return false }
        if let e = encEnd, CMTimeCompare(pts, e) >= 0 { return false }
        return true
    }

    /// Schreibt die kodierten Bilder in der Reihenfolge des Encoders in die Datei des Abschnitts; liefert ihre Anzahl
    private func schreibe(_ kodiert: AsyncThrowingStream<CMSampleBuffer, Error>, _ stau: Stau) async throws -> Int {
        try? FileManager.default.removeItem(atPath: outFile)
        let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: outFile), fileType: .mov)
        var eingang: AVAssetWriterInput.SampleBufferReceiver?
        var n = 0
        for try await sb in kodiert {
            if eingang == nil {   // das Format steht erst im ersten kodierten Bild
                eingang = writer.inputReceiver(for: AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: CMSampleBufferGetFormatDescription(sb)))
                try writer.start()
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb))
            }
            try await eingang!.append(CMReadySampleBuffer(unsafeBuffer: sb))
            n += 1
            stau.weg(); addDone()
        }
        guard let e = eingang else { throw Abschnittsfehler(text: "nichts kodiert") }
        e.finish()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Abschnittsfehler(text: "Datei nicht abgeschlossen") }
        return n
    }

    func run() async {
        let (kodiert, ausgang) = AsyncThrowingStream.makeStream(of: CMSampleBuffer.self)
        let stau = Stau()
        // ein Schreibfehler beendet das Programm sofort (bis 1.4.2 erst am Ende des Abschnitts - nach dem ganzen Film)
        let schreiber = Task { do { return try await schreibe(kodiert, stau) } catch { fail("Schreiben (Abschnitt \(index + 1)): \(error)") } }
        do {
            try await bilderKodieren(ausgang, stau)
            ausgang.finish()
            nEncoded = await schreiber.value
        } catch { fail("Abschnitt \(index + 1): \(error)") }
        if nEncoded != nSubmitted { fail("Abschnitt \(index + 1): kodiert \(nEncoded) von \(nSubmitted)") }
        if let x = expectedCount, x != nEncoded { fail("Abschnitt \(index + 1): \(nEncoded) statt \(x) Bilder") }
        messungSichern()
    }

    /// Lesen, zuschneiden bzw. umrechnen, filtern, messen, an den Encoder geben - Bild fuer Bild in Anzeigereihenfolge
    private func bilderKodieren(_ ausgang: AsyncThrowingStream<CMSampleBuffer, Error>.Continuation, _ stau: Stau) async throws {
        let reader = try AVAssetReader(asset: asset)
        if let rr = readRange { reader.timeRange = rr }
        let bilder = bildLeser(reader)
        try reader.start()
        let session = makeEncoder()

        var frames: [Int: (VTFrameProcessorFrame, CMTime)] = [:]
        var nIn = 0
        var eof = false
        var lastReadPTS = CMTime.invalid
        func fill(upTo n: Int) async throws {
            while !eof && nIn <= n {
                guard let sb = try await bilder.next() else { eof = true; break }
                guard let ibSrc = sb.withUnsafeSampleBuffer({ CMSampleBufferGetImageBuffer($0) }) else { continue }
                if CVPixelBufferGetPixelFormatType(ibSrc) != leseFmt { fail("Dekoder liefert nicht das verlangte Bildformat") }
                if CVPixelBufferGetWidth(ibSrc) != srcW || CVPixelBufferGetHeight(ibSrc) != srcH { fail("Bildgroesse wechselt bei Bild \(nIn)") }
                var ib = ibSrc
                if let u = umrechner { ib = u.umrechnen(ibSrc, bildNummer(sb.presentationTimeStamp)) } else if useCrop {
                    CVBufferSetAttachment(ibSrc, kCVImageBufferCleanApertureKey, cleanAperture, .shouldPropagate)
                    var cb: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, cropPool!, &cb)
                    guard let c = cb else { fail("Zuschnitt-Puffer") }
                    let r = VTPixelTransferSessionTransferImage(transfer!, from: ibSrc, to: c)
                    if r != noErr { fail("Zuschnitt fehlgeschlagen (\(r))") }
                    CVBufferRemoveAttachment(c, kCVImageBufferCleanApertureKey)   // Ergebnis ist vollflaechig
                    ib = c
                }
                let pts = sb.presentationTimeStamp
                if lastReadPTS.isValid && CMTimeCompare(pts, lastReadPTS) <= 0 { fail("Zeitstempel nicht streng steigend (Abschnitt \(index + 1))") }
                lastReadPTS = pts
                var dur = sb.duration
                if !dur.isValid || dur.value == 0 { dur = CMTime(value: 1000, timescale: Int32((fps * 1000).rounded())) }
                guard let f = VTFrameProcessorFrame(buffer: ib, presentationTimeStamp: pts) else { fail("Bild nicht IOSurface") }
                frames[nIn] = (f, dur)
                nIn += 1
            }
        }

        var i = 0
        var firstProcessed = true
        try await fill(upTo: nextN)
        while let entry = frames[i] {
            let (src, dur) = entry
            try await fill(upTo: i + nextN)
            let pts = src.presentationTimeStamp
            if let e = encEnd, CMTimeCompare(pts, e) >= 0 { break }   // Rest sind nur Referenzen des Vorgaengers
            let encode = inRange(pts)
            let warm = !encode && useFilter && procStart != nil && CMTimeCompare(pts, procStart!) >= 0
            if encode || warm {
                if encode {
                    if !firstPTS.isValid { firstPTS = pts }
                    lastPTS = pts
                    zeiten.append(pts.seconds)
                }
                if useFilter {
                    var prev: [VTFrameProcessorFrame] = []
                    for k in stride(from: prevN, through: 1, by: -1) { if let f = frames[i - k] { prev.append(f.0) } }
                    var next: [VTFrameProcessorFrame] = []
                    for k in 1...nextN { if let f = frames[i + k] { next.append(f.0) } }
                    var db: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, dstPool!, &db)
                    guard let dst = VTFrameProcessorFrame(buffer: db!, presentationTimeStamp: pts),
                          let p = VTTemporalNoiseFilterParameters(sourceFrame: src, nextFrames: next, previousFrames: prev,
                                                                  destinationFrame: dst, filterStrength: strength,
                                                                  hasDiscontinuity: firstProcessed) else { fail("Filter-Parameter") }
                    firstProcessed = false
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in   // nicht die fertige async-Fassung, siehe oben
                        proc.process(parameters: p, completionHandler: { _, e in if let e = e { c.resume(throwing: e) } else { c.resume() } })
                    }
                    // Messung nach dem Filter; Anlaufbilder nur fuer die Szenen-Abstaende (Histogramm-Gedaechtnis)
                    messer?.messe(db!, index: encode ? firstIndex + nSubmitted : nil)
                    if encode { await stau.dazu(); encodeFrame(session, db!, pts, dur, ausgang) }   // Anlaufbilder verwerfen
                } else {
                    messer?.messe(src.buffer, index: firstIndex + nSubmitted)
                    await stau.dazu(); encodeFrame(session, src.buffer, pts, dur, ausgang)
                }
                if encode { nSubmitted += 1 }
            } else if !useFilter, let m = messer {
                m.messe(src.buffer, index: nil)   // ohne Filter: Vorbilder des Abschnitts fuers Histogramm-Gedaechtnis
            }
            frames[i - prevN] = nil
            i += 1
        }
        if opts["diagnose"] != nil {
            log(String(format: "  Abschnitt %d: gelesen %d (letztes PTS %.4f), kodiert-Start %.4f, erstes kodiertes %.4f, letztes %.4f, eingereicht %d, Soll %d",
                       index + 1, nIn, lastReadPTS.seconds, encStart?.seconds ?? -1, firstPTS.seconds, lastPTS.seconds,
                       nSubmitted, expectedCount ?? -1))
        }
        if let u = umrechner { log(String(format: "  Farbumrechnung Abschnitt %d: %d Bilder, %.1f ms/Bild", index + 1, u.anzahl, u.sekunden / Double(max(u.anzahl, 1)) * 1000)) }
        reader.cancelReading()
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        if useFilter { proc.endSession() }
        VTCompressionSessionInvalidate(session)
    }

    private func messungSichern() {
        if let m = messer {
            if m.zeilen.count != nEncoded { fail("Abschnitt \(index + 1): \(m.zeilen.count) Messzeilen statt \(nEncoded)") }
            do { try (m.zeilen.joined(separator: "\n") + "\n").write(toFile: messFile, atomically: true, encoding: .utf8) }
            catch { fail("Messdatei: \(error)") }
            log(String(format: "  Messung Abschnitt %d: %d Bilder, %.1f ms/Bild (%dx%d)", index + 1, m.anzahl,
                       m.sekunden / Double(max(m.anzahl, 1)) * 1000, m.mw, m.mh))
        }
    }

    var messFile: String { "\(messPfad ?? "").teil\(index + 1)" }
}

func encodeFrame(_ s: VTCompressionSession, _ pb: CVPixelBuffer, _ pts: CMTime, _ dur: CMTime, _ ausgang: AsyncThrowingStream<CMSampleBuffer, Error>.Continuation) {
    let r = VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: pts, duration: dur, frameProperties: nil, infoFlagsOut: nil) { st, _, sb in
        if st == noErr, let sb = sb { ausgang.yield(sb) } else { ausgang.finish(throwing: Abschnittsfehler(text: "Encoder-Status \(st)")) }
    }
    if r != noErr { fail("EncodeFrame \(r)") }
}

// --- Abschnitte aufteilen und gleichzeitig laufen lassen ---------------------------------------------------------
let base = outPath.hasSuffix(".mov") ? String(outPath.dropLast(4)) : outPath
var segments: [Segment] = []
if let (b0, b1) = bereichIdx {
    // Tempo-Messung: N Abschnitte nur ueber [b0, b1); jeder laeuft mit Referenz- und Anlaufbildern an
    let alle = ptsList.count, n = b1 - b0
    let refBefore = 2, refAfter = 3, warmup = 8
    for k in 0..<segCount {
        let a = b0 + n * k / segCount, b = b0 + n * (k + 1) / segCount
        let pa = max(0, a - warmup)
        let ra = max(0, pa - refBefore), rb = min(alle - 1, b - 1 + refAfter)
        let end = rb + 1 < alle ? ptsList[rb + 1] : CMTimeAdd(ptsList[rb], CMTime(seconds: 1.0, preferredTimescale: 600))
        let seg = Segment(index: k, encStart: ptsList[a], encEnd: b < alle ? ptsList[b] : nil,
                          readRange: CMTimeRange(start: ptsList[ra], end: end), expectedCount: b - a, firstIndex: a,
                          outFile: "\(base).teil\(k + 1).mov")
        if pa < a { seg.procStart = ptsList[pa] }
        segments.append(seg)
    }
} else if segCount == 1 {
    segments.append(Segment(index: 0, encStart: nil, encEnd: nil, readRange: nil, expectedCount: nil, firstIndex: 0, outFile: outPath))
} else {
    let refBefore = 2, refAfter = 3   // Filter braucht 1 vorheriges + 2 folgende Bilder; je eins Reserve
    let warmup = 8                    // Anlaufbilder je Abschnitt (gefiltert, nicht kodiert)
    for k in 0..<segCount {
        let a = total * k / segCount, b = total * (k + 1) / segCount   // Bilder [a, b)
        let pa = k == 0 ? 0 : max(0, a - warmup)
        let ra = max(0, pa - refBefore), rb = min(total - 1, b - 1 + refAfter)
        let start = ptsList[ra]
        let end = rb + 1 < total ? ptsList[rb + 1] : CMTimeAdd(ptsList[rb], CMTime(seconds: 1.0, preferredTimescale: 600))
        let seg = Segment(index: k, encStart: k == 0 ? nil : ptsList[a], encEnd: k == segCount - 1 ? nil : ptsList[b],
                          readRange: CMTimeRange(start: start, end: end), expectedCount: b - a, firstIndex: a,
                          outFile: "\(base).teil\(k + 1).mov")
        if k > 0 { seg.procStart = ptsList[pa] }
        segments.append(seg)
    }
}

for s in segments { s.prepare() }   // Filter nacheinander im Hauptthread einrichten
if bereichIdx != nil { mitteMarken = (gesamtBilder / 5, gesamtBilder * 4 / 5) }
let t0 = Date()
let expectTotal = bereichIdx != nil ? gesamtBilder : segCount > 1 ? total : 0
let mon = Task.detached {
    var tLast = Date(), tF = Date()
    while true {
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }   // beendet
        if fortschritt && Date().timeIntervalSince(tF) >= 1 {
            tF = Date()
            progressLock.lock(); let d = doneFrames; progressLock.unlock()
            log(String(format: "FORTSCHRITT %d %d %.1f", d, gesamtBilder, Double(d) / max(tF.timeIntervalSince(t0), 0.001)))
        }
        if Date().timeIntervalSince(tLast) >= 10 {
            tLast = Date()
            progressLock.lock(); let d = doneFrames; progressLock.unlock()
            let el = tLast.timeIntervalSince(t0), rate = Double(d) / max(el, 0.001)
            if expectTotal > 0 {
                let eta = expectTotal > d ? Double(expectTotal - d) / max(rate, 0.001) : 0
                log(String(format: "  Bild %d/%d  %.1f fps  noch ~%d min", d, expectTotal, rate, Int(eta / 60 + 0.5)))
            } else {
                log(String(format: "  Bild %d  %.1f fps", d, rate))
            }
        }
    }
}
await withTaskGroup(of: Void.self) { g in for s in segments { g.addTask { await s.run() } } }
mon.cancel()
let wall = Date().timeIntervalSince(t0)
let nAll = segments.reduce(0) { $0 + $1.nEncoded }
if fortschritt { log(String(format: "FORTSCHRITT %d %d %.1f", nAll, gesamtBilder, Double(nAll) / wall)) }   // Schlussstand (die Uhr oben meldet nur jede Sekunde)
if bereichIdx == nil && segCount > 1 && nAll != total { fail("kodiert \(nAll) statt \(total) Bilder") }
if let (b0, b1) = bereichIdx, nAll != b1 - b0 { fail("Bereich: kodiert \(nAll) statt \(b1 - b0) Bilder") }
for s in segments { print("DATEI \(s.outFile)") }   // eigene Zeilen: Pfade koennen Leerzeichen enthalten
if messPfad != nil { for s in segments { print("MESSDATEI \(s.messFile)") } }
// groesste Abweichung eines Bilds vom gleichmaessigen Raster (s): schwankende Bildrate oder spaeter Beginn. --zeiten <datei>: die
// echten Zeitpunkte aller Bilder fuer mkvmerge (timestamp format v2, Millisekunden)
// --versatz <s>: so viel spaeter als der Ton beginnt das Video (die Eingabe selbst beginnt bei 0)
let versatz = Double(opts["versatz"] ?? "0") ?? 0
let zeiten = segments.flatMap { $0.zeiten }
let abweichung = zeiten.enumerated().reduce(0.0) { max($0, abs($1.element - Double($1.offset) / fps)) }
if let z = opts["zeiten"], !z.isEmpty {
    let text = "# timestamp format v2\n" + zeiten.map { String(format: "%.6f", ($0 + versatz) * 1000) }.joined(separator: "\n") + "\n"
    do { try text.write(toFile: z, atomically: true, encoding: .utf8) } catch { fail("Zeitstempel-Datei: \(error.localizedDescription)") }
}
print(String(format: "ERGEBNIS bilder=%d sekunden=%.1f fps=%.1f breite=%d hoehe=%d erste_pts=%.6f letzte_pts=%.6f segmente=%d abweichung=%.6f",
             nAll, wall, Double(nAll) / wall, w, h, segments.first!.firstPTS.seconds, segments.last!.lastPTS.seconds,
             segCount, abweichung) + {
    guard let a = mitteZeiten.0, let b = mitteZeiten.1, b > a else { return "" }
    return String(format: " fps_mitte=%.1f", Double(mitteMarken.1 - mitteMarken.0) / b.timeIntervalSince(a))
}())
