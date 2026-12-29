// Liste auf der Platte: uebersteht einen Neustart, Unterbrochenes beginnt von vorn.
import Foundation
import VTCore

struct GespeicherteListe: Codable {
    struct Film: Codable {
        var quelle: String; var stand: String; var grund: String?; var ziel: String?; var bytes: Int64?; var sekunden: Double?
        var protokoll: String?; var problem: Problem?; var part: String?
    }
    var zielOrdner: String?
    var eintraege: [Film]

    static var datei: URL {
        Ablage.daten.appendingPathComponent("liste-\(ProcessInfo.processInfo.processName).json", isDirectory: false)
    }

    /// nil, wenn nichts offen ist
    static func laden() -> GespeicherteListe? {
        guard let data = try? Data(contentsOf: datei), let d = try? JSONDecoder().decode(GespeicherteListe.self, from: data),
              d.eintraege.contains(where: { $0.stand == "wartet" || $0.stand == "problem" }) else { return nil }
        return d
    }

    /// nichts offen, keine Probleme: Datei weg, beim naechsten Start leer beginnen
    @MainActor static func sichern(_ liste: [Eintrag], zielOrdner: String?) {
        guard liste.contains(where: { !$0.stand.erledigt || $0.stand.istProblem }) else { try? FileManager.default.removeItem(at: datei); return }
        try? FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
        let d = GespeicherteListe(zielOrdner: zielOrdner, eintraege: liste.map(Film.init))
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: datei, options: .atomic) }
    }
}

@MainActor extension GespeicherteListe.Film {
    init(_ e: Eintrag) {
        let pr = e.stand.problem
        self.init(quelle: e.quelle.path, stand: e.stand == .fertig ? "fertig" : pr != nil ? "problem" : "wartet",
                  grund: pr?.titel, ziel: e.ergebnisZiel?.path, bytes: e.ergebnisBytes, sekunden: e.ergebnisSekunden,
                  protokoll: e.protokollPfad, problem: pr, part: e.partDatei)
    }

    func eintrag() -> Eintrag {
        let e = Eintrag(quelle: URL(fileURLWithPath: quelle, isDirectory: false))
        e.partDatei = part   // .part eines abgebrochenen Verschiebens: der naechste Versuch dieses Films loescht genau sie
        switch stand {
        case "fertig":
            e.stand = .fertig; e.ergebnisZiel = ziel.map { URL(fileURLWithPath: $0, isDirectory: false) }
            e.ergebnisBytes = bytes ?? 0; e.ergebnisSekunden = sekunden ?? 0; e.protokollPfad = protokoll
        case "problem":
            e.stand = .problem(nachNeustart(problem ?? .einfach(.intern, titel: grund ?? "?"))); e.protokollPfad = protokoll
        default: break
        }
        return e
    }

    /// Meldungen bleiben nach einem Neustart; Zwischenstaende nicht (Temp-Ordner wird beim Start geleert) - Fortsetzen geht dann
    /// nur, wenn die fertige Datei im Ordner "nicht verschoben" liegt
    private func nachNeustart(_ alt: Problem) -> Problem {
        var p = alt
        if let l = p.lokal, FileManager.default.fileExists(atPath: l) { p.fortsetzbar = true; return p }
        if p.fortsetzbar && p.lokal == nil {
            p.erhalten = String(localized: "Nichts mehr – nach dem Neustart der App sind die Zwischendateien weg.")
            p.tun = String(localized: "Von vorn beginnen.")
        }
        p.lokal = nil; p.fortsetzbar = false
        return p
    }
}
