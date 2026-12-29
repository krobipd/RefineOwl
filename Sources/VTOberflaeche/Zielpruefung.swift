// Zielordner und vorhandene Zieldateien im Hintergrund nachschauen (nie im Hauptfaden - ein haengender Speicher wuerde das
// Fenster einfrieren). Gewartet wird, solange macOS wartet; jeder Ordner fuer sich, sein Ergebnis gilt sofort - ein haengender
// Ordner haelt die Hinweise der anderen nicht auf (bis 1.3.0: alle nacheinander, Ergebnis erst am Ende).
import Foundation
import VTCore

@MainActor final class Zielpruefung {
    /// letzte Antwort je Ordner
    private(set) var problem: [String: ZielProblem] = [:]
    private(set) var speicher: [String: Speicher] = [:]
    /// Zieldateien, die es schon gibt
    private(set) var vorhanden: Set<String> = []
    private var laeuft: Set<String> = []    // Ordner, deren Pruefung gerade laeuft
    private var nochmal: Set<String> = []   // waehrenddessen neu angefragt -> danach noch einmal
    private var frisch: Set<String> = []    // seit dem letzten `verwerfen` beantwortet

    /// alte Antworten nicht mehr gelten lassen (ein Ordner oder alle)
    func verwerfen(_ ordner: String?) {
        if let o = ordner { frisch.remove(o); problem[o] = nil } else { frisch = []; problem = [:] }
    }

    func istFrisch(_ ordner: String) -> Bool { frisch.contains(ordner) }

    /// `dateien`: Zieldateien je Ordner. `antwort` je Ordner; true = inzwischen wurde neu gefragt, die Pruefung bitte wiederholen
    func pruefen(_ dateien: [String: [String]], antwort: @escaping @MainActor (Bool) -> Void) {
        for (ordner, namen) in dateien {
            if laeuft.contains(ordner) { nochmal.insert(ordner); continue }
            laeuft.insert(ordner)
            Task { @MainActor [weak self] in
                let (problem, sp, da) = (try? await imEigenenFaden { Zielpruefung.nachsehen(ordner, namen) }) ?? (nil, nil, [])
                guard let self = self else { return }
                self.problem[ordner] = problem; self.speicher[ordner] = sp
                self.vorhanden.subtract(namen); self.vorhanden.formUnion(da)
                self.laeuft.remove(ordner)
                self.frisch.insert(ordner)
                antwort(self.nochmal.remove(ordner) != nil)
            }
        }
    }

    nonisolated private static func nachsehen(_ ordner: String, _ dateien: [String]) -> (ZielProblem?, Speicher?, Set<String>) {
        let problem = (try? ZielProblem.pruefe(ordner: ordner, bytes: nil, abbruch: Abbruch())) ?? nil
        if problem == .nichtErreichbar { return (problem, nil, []) }
        let speicher = warteAuf(Abbruch()) { Speicher.von(ordner) } ?? nil
        return (problem, speicher, Set(dateien.filter { Erreichbarkeit.pruefe($0, abbruch: Abbruch()) == .ja }))
    }
}
