// Presets: alles, was zum Kodieren eines Films gehoert (Qualitaet, Entrauschen, Balken, Dolby Vision, Ton, Untertitel). Jedes Preset gilt
// fuer eine Aufloesung; die App ordnet jeden Film selbst zu. Was zum Mac gehoert (Sprachen, Ordner, Dateiname), steht in Einstellwerte.
import Foundation
import VTCore

/// Aufloesungsstufen. Ein Film gehoert zur kleinsten Stufe, in die er passt - so gibt es weder Luecken noch Ueberschneidungen.
public enum Aufloesung: String, Codable, CaseIterable, Sendable {
    case uhd = "4k", fullHD = "1080", hd = "720", sd = "sd"
    public init(_ w: Int, _ h: Int) {
        self = w > 1920 || h > 1080 ? .uhd : w > 1280 || h > 720 ? .fullHD : w > 1024 || h > 576 ? .hd : .sd
    }
    public var name: String { switch self { case .uhd: return "4K"; case .fullHD: return "Full HD"; case .hd: return "720p"; case .sd: return "SD" } }
    /// Name mit Grenze fuer die Auswahl im Preset
    public var beschreibung: String {
        switch self {
        case .uhd: return String(localized: "4K – alles über Full HD")
        case .fullHD: return String(localized: "\(name) – bis \("1920×1080")")
        case .hd: return String(localized: "\(name) – bis \("1280×720")")
        case .sd: return String(localized: "\("SD (DVD)") – bis \("1024×576")")
        }
    }
    /// naechstgroessere Stufe (4K hat keine)
    var groesser: Aufloesung? { let a = Aufloesung.allCases, i = a.firstIndex(of: self)!; return i > 0 ? a[i - 1] : nil }
}

public struct Preset: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var aufloesung: Aufloesung
    public var qualitaet: Int             // 30...90
    public var stufe = Stufe.auto
    public var eigeneStaerke = 0.7        // Stufe "eigene"
    public var balkenWeg = true
    public var dvHinzu = true
    public var ton = TonWahl.bestePlus51
    public var untertitel = UntertitelWahl.erzwungen
    public static let qualitaetBereich = 30...90, staerkeBereich = 0.05...1.0

    /// fest eingebaut: nicht aenderbar, nicht loeschbar (Name in der Sprache des Systems)
    public static let standard4K = Preset(id: "standard-4k", name: String(localized: "Standard \(Aufloesung.uhd.name)"), aufloesung: .uhd, qualitaet: 68)
    public static let standardFullHD = Preset(id: "standard-1080", name: String(localized: "Standard \(Aufloesung.fullHD.name)"), aufloesung: .fullHD, qualitaet: 43)
    public static let feste = [standard4K, standardFullHD]
    public var fest: Bool { Preset.feste.contains { $0.id == id } }

    /// Kurzzeile unter dem Menue: was man im Hauptfenster nicht sieht
    public var kurz: String {
        punktZeile([String(localized: "Qualität") + " \(qualitaet)", angabe(String(localized: "Ton"), ton.name), angabe(String(localized: "Untertitel"), untertitel.name)])
    }
}

/// "Ton: Beste + 5.1" mit dem Doppelpunkt der Sprache (Franzoesisch mit Leerzeichen davor, Chinesisch und Japanisch der breite)
func angabe(_ was: String, _ wert: String) -> String {
    let s = Bundle.main.preferredLocalizations.first ?? "de"
    return was + (s.hasPrefix("fr") ? "\u{00A0}: " : s.hasPrefix("zh") || s.hasPrefix("ja") ? "：" : ": ") + wert
}

extension TonWahl {
    public var name: String {
        switch self {
        case .bestePlus51: return String(localized: "Beste + 5.1")
        case .beste: return String(localized: "Nur die beste")
        case .alle: return String(localized: "ton.alle", defaultValue: "Alle in meinen Sprachen", comment: "Tonspuren: alle in den gewaehlten Sprachen")
        }
    }
}
extension UntertitelWahl {
    public var name: String {
        switch self {
        case .erzwungen: return String(localized: "Nur erzwungene")
        case .alle: return String(localized: "untertitel.alle", defaultValue: "Alle in meinen Sprachen", comment: "Untertitel: alle in den gewaehlten Sprachen")
        case .keine: return String(localized: "untertitel.wahl.keine", defaultValue: "Keine", comment: "Untertitel: keine uebernehmen")
        }
    }
}

extension Stufe {
    /// Stufen der Leiste im Hauptfenster; "eigene" nur, wenn das Preset sie benutzt
    static let einfache: [Stufe] = [.auto, .aus, .leicht, .mittel, .stark]
}

/// kurze Abweichung vom gewaehlten Preset im Hauptfenster; gilt bis zum Beenden der App
struct Abweichung: Equatable { var stufe: Stufe?, balkenWeg: Bool?, dvHinzu: Bool? }

/// Presets und die Wahl je Aufloesung, gespeichert in presets.json der Ablage
struct PresetBestand: Codable {
    var eigene: [Preset] = []
    var wahl: [String: String] = [:]      // Aufloesung -> Preset-Kennung

    static var datei: URL { Ablage.daten.appendingPathComponent("presets.json", isDirectory: false) }
    static func laden() -> PresetBestand {
        guard let d = try? Data(contentsOf: datei) else { return PresetBestand() }
        if let b = try? JSONDecoder().decode(PresetBestand.self, from: d) { return b }
        // unlesbar (von Hand geaendert, neuere Fassung): beiseite legen statt ueberschreiben
        let weg = datei.deletingPathExtension().appendingPathExtension("unlesbar.json")
        try? FileManager.default.removeItem(at: weg); try? FileManager.default.moveItem(at: datei, to: weg)
        return PresetBestand()
    }
    func sichern() {
        try? FileManager.default.createDirectory(at: Ablage.daten, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: PresetBestand.datei, options: .atomic)
    }
}

extension AppModell {
    public var presets: [Preset] { Preset.feste + bestand.eigene }
    public func presets(_ a: Aufloesung) -> [Preset] { presets.filter { $0.aufloesung == a } }

    /// Stufe, deren Preset fuer Filme dieser Aufloesung gilt: die eigene, sonst die naechstgroessere mit Preset (4K und Full HD haben immer eins)
    public func geltend(_ a: Aufloesung) -> Aufloesung {
        var x = a
        while presets(x).isEmpty, let g = x.groesser { x = g }
        return x
    }

    /// gewaehltes Preset einer Aufloesung
    public func gewaehltesPreset(_ a: Aufloesung) -> Preset {
        let g = geltend(a), l = presets(g)
        return l.first { $0.id == bestand.wahl[g.rawValue] } ?? l[0]
    }

    /// Preset samt Abweichungen aus dem Hauptfenster
    public func einstellung(_ a: Aufloesung) -> Preset {
        let g = geltend(a)
        var p = gewaehltesPreset(g)
        if let x = abweichung[g] { p.stufe = x.stufe ?? p.stufe; p.balkenWeg = x.balkenWeg ?? p.balkenWeg; p.dvHinzu = x.dvHinzu ?? p.dvHinzu }
        return p
    }
    public func geaendert(_ a: Aufloesung) -> Bool { einstellung(a) != gewaehltesPreset(a) }

    public func presetWaehlen(_ id: String, _ a: Aufloesung) {
        guard let p = presets.first(where: { $0.id == id }) else { return }
        bestand.wahl[p.aufloesung.rawValue] = id; abweichung[geltend(a)] = nil
        bestandGeaendert()
    }
    public func presetZuruecksetzen(_ a: Aufloesung) { abweichung[geltend(a)] = nil; planeAlle() }

    /// Kopie eines Presets anlegen; sie gilt gleich fuer ihre Aufloesung, wenn es dort noch kein eigenes gab
    @discardableResult
    public func presetDuplizieren(_ p: Preset) -> Preset {
        var n = p
        n.id = UUID().uuidString
        let basis = String(localized: "\(p.name) Kopie")
        var name = basis, i = 2
        while presets.contains(where: { $0.name == name }) { name = "\(basis) \(i)"; i += 1 }
        n.name = name
        bestand.eigene.append(n)
        bestandGeaendert()
        return n
    }

    public func presetSichern(_ p: Preset) {
        guard !p.fest, let i = bestand.eigene.firstIndex(where: { $0.id == p.id }) else { return }
        var n = p
        // leerer oder schon vergebener Name: der bisherige bleibt
        let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        n.name = name.isEmpty || presets.contains { $0.id != p.id && $0.name == name } ? bestand.eigene[i].name : name
        guard n != bestand.eigene[i] else { return }
        // andere Aufloesung: war es dort gewaehlt, gilt dort wieder das Standard-Preset
        if n.aufloesung != bestand.eigene[i].aufloesung { wahlVergessen(p.id) }
        bestand.eigene[i] = n
        bestandGeaendert()
    }

    public func presetLoeschen(_ id: String) {
        wahlVergessen(id)
        bestand.eigene.removeAll { $0.id == id }
        bestandGeaendert()
    }

    private func wahlVergessen(_ id: String) {
        for (k, v) in bestand.wahl where v == id { bestand.wahl[k] = nil; if let a = Aufloesung(rawValue: k) { abweichung[a] = nil } }
    }
    private func bestandGeaendert() { bestand.sichern(); planeAlle() }

    /// vtvorschau: Beispiel-Presets zeigen, ohne sie zu speichern
    public func vorschauPresets(_ l: [Preset]) { bestand = PresetBestand(eigene: l); abweichung = [:] }

    // --- Hauptfenster: Aufloesungen der Liste -------------------------------------------------------------------

    /// Aufloesungsgruppen der wartenden Filme mit Anzahl (nur analysierte), groesste zuerst
    public var gruppen: [(aufloesung: Aufloesung, anzahl: Int)] {
        var n: [Aufloesung: Int] = [:]
        for e in liste where !e.stand.erledigt { if let i = e.info { n[geltend(Aufloesung(i.quellW, i.quellH)), default: 0] += 1 } }
        return Aufloesung.allCases.compactMap { a in n[a].map { (a, $0) } }
    }
    /// Aufloesung, deren Preset der Kasten im Hauptfenster gerade zeigt: die angetippte, sonst die des gewaehlten Films
    public var ansicht: Aufloesung {
        get {
            let g = gruppen.map { $0.aufloesung }
            if g.count > 1, let a = ansichtWahl, g.contains(a) { return a }
            if g.count == 1 { return g[0] }
            if let i = gewaehlt?.info { return geltend(Aufloesung(i.quellW, i.quellH)) }
            return g.first ?? .uhd
        }
        set { ansichtWahl = newValue }
    }
    // Die drei Regler im Hauptfenster: Wert der gezeigten Aufloesung; Aendern ist eine Abweichung, das Preset bleibt
    public var stufe: Stufe {
        get { einstellung(ansicht).stufe }
        set { stufeSetzen(newValue, ansicht) }
    }
    public var balkenWeg: Bool {
        get { einstellung(ansicht).balkenWeg }
        set { abweichen { $0.balkenWeg = newValue } }
    }
    public var dvHinzu: Bool {
        get { einstellung(ansicht).dvHinzu }
        set { abweichen { $0.dvHinzu = newValue } }
    }
    public func stufeSetzen(_ s: Stufe, _ a: Aufloesung) { abweichen(a) { $0.stufe = s } }
    private func abweichen(_ a: Aufloesung? = nil, _ f: (inout Abweichung) -> Void) {
        let g = geltend(a ?? ansicht)
        var x = abweichung[g] ?? Abweichung()
        f(&x)
        // wieder wie im Preset -> keine Abweichung mehr
        let p = gewaehltesPreset(g)
        if x.stufe == p.stufe { x.stufe = nil }
        if x.balkenWeg == p.balkenWeg { x.balkenWeg = nil }
        if x.dvHinzu == p.dvHinzu { x.dvHinzu = nil }
        abweichung[g] = x == Abweichung() ? nil : x
        planeAlle()
    }
}
