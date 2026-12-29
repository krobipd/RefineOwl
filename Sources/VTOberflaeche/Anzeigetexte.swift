// Zahlen, Zeiten und Namen in der Schreibweise des Systems.
import Foundation
import VTCore

/// Oberflaeche in einer Rechts-nach-links-Sprache (Arabisch, Hebraeisch)?
let sprachRTL = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "de").characterDirection == .rightToLeft

/// Teile einer Anzeigezeile mit " · " verbinden. Bei Arabisch/Hebraeisch: Grundrichtung rechts-nach-links (U+200F vorn) und
/// jedes Teil eingekapselt (U+2068 … U+2069) - sonst zieht ein lateinisches Wort (NAS, Full HD) die Zahl daneben in seine
/// Leserichtung ("NAS · 70%" klebte zusammen, Unterzeile "Full HD · SDR · 44 min" lief links-nach-rechts; Bildpruefung 08.12.)
public func punktZeile(_ teile: [String]) -> String {
    guard sprachRTL else { return teile.joined(separator: " · ") }
    return "\u{200F}" + teile.map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: " · ")
}

/// Bildgroesse "3840×1600". In Arabisch/Hebraeisch als links-nach-rechts-Stueck, sonst stehen Breite und Hoehe vertauscht da
func bildmass(_ w: Int, _ h: Int) -> String { sprachRTL ? "\u{2066}\(w)×\(h)\u{2069}" : "\(w)×\(h)" }

/// Zahl mit festen Nachkommastellen in der Schreibweise des Systems (0,73 bzw. 0.73)
public func komma(_ x: Double, _ stellen: Int = 2) -> String { x.formatted(.number.precision(.fractionLength(stellen))) }

/// Zeit in der Schreibweise des Systems: unter einer Minute in Sekunden, sonst Stunden und Minuten ("12 Sek.", "44 Min.",
/// "1 Std., 5 Min." / "1 hr, 5 min"). EINE Funktion fuer Filmdauer, Restzeit und Schrittdauer - bis 1.3.2 zwei von Hand gebaute
/// ("1:05 h" bzw. "1 h 5 min") mit fuenf eigenen Texten je Sprache.
public func dauerText(_ sek: Double) -> String {
    if sek < 59.5 { return Duration.seconds(max(0, Int64(sek.rounded()))).formatted(.units(allowed: [.seconds], width: .abbreviated)) }
    return Duration.seconds(Int64((sek / 60).rounded()) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, zeroValueUnits: .hide))
}

public func stufeName(_ s: Stufe) -> String {
    switch s {
    case .auto: return String(localized: "Auto")
    case .aus: return String(localized: "Aus")
    case .leicht: return String(localized: "Leicht")
    case .mittel: return String(localized: "Mittel")
    case .stark: return String(localized: "Stark")
    case .eigene: return String(localized: "Eigene Stärke")
    }
}

/// Name eines Schritts fuer Meldungen (in der Sprache der App)
public func schrittName(_ s: Schritt) -> String {
    switch s {
    case .analyse: return String(localized: "schritt.analyse", defaultValue: "Analyse", comment: "Schritt in Fehlermeldungen")
    case .einlesen: return String(localized: "schritt.einlesen", defaultValue: "Einlesen", comment: "Schritt in Fehlermeldungen")
    case .sichern: return String(localized: "schritt.sichern", defaultValue: "Daten sichern", comment: "Schritt in Fehlermeldungen: Dolby-Vision-/HDR10+-Daten sichern")
    case .tempo: return String(localized: "schritt.tempo", defaultValue: "Tempo-Messung", comment: "Schritt in Fehlermeldungen")
    case .kodieren: return String(localized: "schritt.kodieren", defaultValue: "Kodieren", comment: "Schritt in Fehlermeldungen")
    case .dvErzeugen: return String(localized: "schritt.dvErzeugen", defaultValue: "Dolby Vision erzeugen", comment: "Schritt in Fehlermeldungen")
    case .einsetzen: return String(localized: "schritt.einsetzen", defaultValue: "Einsetzen", comment: "Schritt in Fehlermeldungen: Dolby Vision/HDR10+ einsetzen")
    case .zusammensetzen: return String(localized: "schritt.zusammensetzen", defaultValue: "Zusammensetzen", comment: "Schritt in Fehlermeldungen: MKV zusammensetzen")
    case .pruefen: return String(localized: "schritt.pruefen", defaultValue: "Prüfen", comment: "Schritt in Fehlermeldungen")
    case .verschieben: return String(localized: "schritt.verschieben", defaultValue: "Verschieben", comment: "Schritt in Fehlermeldungen: in den Zielordner verschieben")
    }
}
