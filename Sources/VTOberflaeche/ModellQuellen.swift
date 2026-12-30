// Filme in die Liste aufnehmen, entfernen, ordnen.
import Foundation
import AppKit
import VTCore

extension AppModell {
    // --- Quellen ------------------------------------------------------------------------------------------------

    public func quelleWaehlen() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = []
        p.message = String(localized: "Filme oder Ordner wählen (MKV oder MP4 mit HEVC oder H.264)")
        if p.runModal() == .OK { hinzufuegen(p.urls) }
    }

    public var kannHinzufuegen: Bool { [.bereit, .auswahl, .fertig, .fehler, .kodiere].contains(zustand) }

    /// Dateien und Ordner aufnehmen. Ordner: alle MKV, MP4 und M4V darin (auch Unterordner) ohne Samples und ohne eigene Ergebnisse.
    /// Neue Eintraege werden natuerlich sortiert angehaengt (S01E02 vor S01E10), doppelte uebersprungen.
    public func hinzufuegen(_ urls: [URL]) {
        guard kannHinzufuegen else { return }
        // Ordner im Hintergrund durchsuchen: auf einer langsamen oder haengenden Freigabe wuerde das sonst das Fenster einfrieren
        let werte = self.werte
        Task { @MainActor [weak self] in
            let neu = (try? await imEigenenFaden { AppModell.filmeSuchen(urls, werte) }) ?? []
            self?.aufnehmen(neu)
        }
    }

    nonisolated public static func filmeSuchen(_ urls: [URL], _ werte: Einstellwerte) -> [URL] {
        var neu: [URL] = []
        for u in urls {
            var ordner: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &ordner) else { continue }
            if ordner.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                while let f = e?.nextObject() as? URL {
                    let n = f.lastPathComponent.lowercased()
                    if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        if ["sample", "samples", "refineowl temp"].contains(n) { e?.skipDescendants() }
                        continue
                    }
                    let basis = (n as NSString).deletingPathExtension
                    if ["mkv", "mp4", "m4v"].contains((n as NSString).pathExtension), !werte.istErgebnis(n), !basis.hasSuffix("-sample"), !basis.hasSuffix(".sample") { neu.append(f) }
                }
            } else {
                neu.append(URL(fileURLWithPath: u.path, isDirectory: false))
            }
        }
        return neu.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func aufnehmen(_ neu: [URL]) {
        guard kannHinzufuegen else { return }
        if zustand == .fertig || zustand == .fehler {   // neue Liste: Fertiges weg; Probleme bleiben, bis man sie entfernt
            liste.removeAll { $0.stand == .fertig }
        }
        let da = Set(liste.map { $0.quelle.standardizedFileURL.path })
        for u in neu where !da.contains(u.standardizedFileURL.path) { liste.append(Eintrag(quelle: u)) }
        if liste.isEmpty { zustand = .bereit; return }
        if zustand != .kodiere {
            zustand = liste.count == 1 && liste[0].stand == .analyse ? .analysiere : .auswahl
            if auswahlID == nil || !liste.contains(where: { $0.id == auswahlID }) { auswahlID = liste.first?.id }
        }
        speichern()
        analyseWeiter()
    }

    /// geht in jedem Stand (bis 1.8.2 nicht, solange der Film in Arbeit war). Trifft nur diesen Film, die anderen laufen weiter.
    public func entfernen(_ e: Eintrag) {
        guard !e.wirdEntfernt, liste.contains(where: { $0.id == e.id }) else { return }
        guard e.stand.laeuft else { herausnehmen(e); return }
        e.wirdEntfernt = true
        e.kodierer?.protokoll.log("Aus der Liste genommen - wird abgebrochen")
        e.abbruch.abbrechen()   // weiter in teilEntfernt; bis dahin belegt er seinen Strang, der naechste Film wartet so lange
    }

    /// Ende des Schritts eines Films, der aus der Liste soll. Wurde er im selben Augenblick noch fertig, bleibt die fertige Datei am
    /// Ziel und die Quelle, wo sie ist (kein Papierkorb).
    func teilEntfernt(_ e: Eintrag, _ w: Arbeit? = nil) {
        herausnehmen(e, w)
        pruefeAbbruchFertig()
    }

    private func herausnehmen(_ e: Eintrag, _ w: Arbeit? = nil) {
        // laeuft seine Analyse: abbrechen und sofort freigeben - ein spaetes Ergebnis wird verworfen (bis 1.3.0 hielt eine
        // festhaengende Analyse die Analysen aller anderen Filme auf)
        if analyseLaeuft == e.id { analyseAbbruch?.abbrechen(); analyseLaeuft = nil }
        zwischendateienLoeschen(e, w)
        liste.removeAll { $0.id == e.id }
        nurDiese?.remove(e.id)
        if auswahlID == e.id { auswahlID = liste.first?.id }
        if liste.isEmpty {
            if zustand == .kodiere { stapel = .ruht; nurDiese = nil; ende() }
            zustand = .bereit
        }
        if zustand == .analysiere && liste.count >= 1 && liste[0].stand != .analyse { zustand = .auswahl }
        pruefeZiele(); speichern()
        analyseWeiter()
        planeWeiter()
    }

    /// Ziehen in der Liste: e vor ziel einsortieren (nur Wartende umsortieren, Laufendes bleibt)
    public func verschieben(_ id: UUID, vor ziel: UUID) {
        guard id != ziel, let i = liste.firstIndex(where: { $0.id == id }), let z = liste.firstIndex(where: { $0.id == ziel }) else { return }
        let e = liste.remove(at: i)
        liste.insert(e, at: i < z ? z - 1 : z)
        speichern()
    }

    // --- Filter der Zaehlerzeile -------------------------------------------------------------------------------

    public func anzahl(_ f: ListenFilter) -> Int { liste.filter { passt($0, f) }.count }

    public func passt(_ e: Eintrag, _ f: ListenFilter?) -> Bool {
        guard let f = f else { return true }
        switch f {
        case .fertig: return e.stand == .fertig
        case .laeuft: return e.stand.laeuft || e.stand == .kodiert
        case .vorbereitet: return e.stand == .vorbereitet
        case .wartet: return e.stand == .analyse || e.stand == .bereit
        case .probleme: return e.stand.istProblem
        }
    }
}
