// Anzeigefertige Angaben zu einem Film.
import Foundation
import VTCore

/// Anzeigefertige Angaben zum Film (aus Fakten + Plan; die Vorschau baut sie direkt mit Beispielwerten).
public struct FilmInfo {
    public var dateiName: String
    public var aufloesung: String              // "4K · 3840×2160"
    public var formate: [(String, Bool)]       // (Text, HDR-Farbe)
    public var dauer: String
    public var tonText: String
    public var untertitelText: String
    public var balken: Raender
    public var quellW: Int, quellH: Int
    public var dvAnzeigen: Bool                // Haekchen nur bei HDR ohne Quell-DV
    public var dvMoeglich: Bool                // Mastering-Werte vorhanden
    public var hdr10plus: Bool
    public var rauschIndex: Double?
    public var klasse1080: Bool
    public var breitenFaktor = 1.0             // Anzeige- zu Bildpunktverhaeltnis (nicht quadratische Bildpunkte)
    /// Seitenverhaeltnis, in dem der Film gezeigt wird
    public var seiten: CGFloat { CGFloat(quellW) * breitenFaktor / CGFloat(max(quellH, 1)) }
    public init(dateiName: String, aufloesung: String, formate: [(String, Bool)], dauer: String, tonText: String, untertitelText: String,
                balken: Raender, quellW: Int, quellH: Int, dvAnzeigen: Bool, dvMoeglich: Bool, hdr10plus: Bool,
                rauschIndex: Double?, klasse1080: Bool) {
        self.dateiName = dateiName; self.aufloesung = aufloesung; self.formate = formate; self.dauer = dauer; self.tonText = tonText
        self.untertitelText = untertitelText; self.balken = balken; self.quellW = quellW; self.quellH = quellH
        self.dvAnzeigen = dvAnzeigen; self.dvMoeglich = dvMoeglich; self.hdr10plus = hdr10plus; self.rauschIndex = rauschIndex
        self.klasse1080 = klasse1080
    }
    public var hatBalken: Bool { balken.nennenswert }
}

extension FilmInfo {
    init(_ f: Fakten, _ p: Plan, _ datei: String) {
        let klasse = Aufloesung(f.w, f.h).name
        var formate: [(String, Bool)] = []
        if f.dvProfil != 0 { formate.append(("Dolby Vision", true)) }
        if f.hdr10plus { formate.append(("HDR10+", true)) }
        if f.farbe == .pq && f.dvProfil != 5 { formate.append(("HDR10", true)) }   // Profil 5 hat kein HDR10 im Bild
        if f.farbe == .hlg { formate.append(("HLG", true)) }
        if f.farbe == .sdr { formate.append(("SDR", false)) }
        formate.append((String(localized: "\(f.bits) bit"), false))
        let ut = p.untertitel.isEmpty ? String(localized: "untertitel.keine", defaultValue: "keine", comment: "Untertitel: keine") : punktZeile(p.untertitel.map { u -> String in
            let art = u.codecID.hasPrefix("S_TEXT") || u.mp4Text ? String(localized: "untertitel.text", defaultValue: "Text", comment: "Untertitel als Text")
                : String(localized: "untertitel.bild", defaultValue: "Bild", comment: "Untertitel als Bild (PGS)")
            return u.istErzwungen ? String(localized: "\(sprachName(u.sprache)) erzwungen (\(art))") : "\(sprachName(u.sprache)) (\(art))"
        })
        self.init(dateiName: datei, aufloesung: "\(klasse) · \(bildmass(f.w, f.h))", formate: formate, dauer: dauerText(f.dauer),
                  tonText: punktZeile(p.ton.map(tonName)), untertitelText: ut, balken: f.balken, quellW: f.w, quellH: f.h,
                  dvAnzeigen: f.dvProfil == 0 && f.farbe == .pq, dvMoeglich: f.mastering != nil, hdr10plus: f.hdr10plus,
                  rauschIndex: f.rauschMittel, klasse1080: f.klasse == .hd)
        if let (a, b) = f.bildpunkt { breitenFaktor = Double(a) / Double(b) }
    }
}
