// Vorschaubild: ein echtes Bild aus dem Film (40 % der Laufzeit), 16 bit, im richtigen Farbraum (PQ/HLG/BT.709),
// damit macOS es auf HDR-Bildschirmen in HDR zeigt und auf anderen selbst abbildet.
import Foundation
import AppKit
import CoreGraphics
import VTCore

public enum Vorschau {
    public static func bild(_ src: String, _ f: Fakten, zwischen: String, breite: Int = 1280) -> NSImage? {
        let (aw, ah) = f.anzeige(f.w, f.h)
        let w = min(breite, aw) / 2 * 2
        let h = max(2, Int(Double(ah) * Double(w) / Double(aw)) / 2 * 2)
        let matrix = f.sdr.map { $0.ist601 ? "bt601" : "bt709" } ?? "bt2020"
        let t = String(format: "%.2f", max(0, f.dauer * 0.4))
        var daten: Data?
        if f.dvProfil == 5 {   // Farbraum von Dolby, erst umrechnen
            daten = dv5Vorschau(src, zeit: t, w: w, h: h, zwischen: zwischen)
        } else if let r = try? lauf(["ffmpeg", "-v", "error", "-nostdin", "-threads", "4", "-ss", t, "-i", src, "-map", "0:v:0", "-frames:v", "1",
                                 "-vf", "scale=\(w):\(h):flags=bicubic:in_color_matrix=\(matrix):in_range=tv:out_range=pc,format=rgb48le",
                                 "-f", "rawvideo", "-"], pruefen: false),
              r.status == 0, r.daten.count == w * h * 6 { daten = r.daten }
        let raum: CFString = f.farbe == .pq ? CGColorSpace.itur_2100_PQ : f.farbe == .hlg ? CGColorSpace.itur_2100_HLG : CGColorSpace.itur_709
        guard let d = daten, let cs = CGColorSpace(name: raum), let anbieter = CGDataProvider(data: d as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: w * 6, space: cs,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                               provider: anbieter, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: w, height: h))
    }
}
