// Pruefhilfe fuer die echte App ohne Bildschirmzugriff (08.12.): nur aktiv mit Umgebungsvariablen, sonst wirkungslos.
//   VT_TEST_ZUSTAND=<datei>  alle 2 s Zustand, Eintraege und Fenstergroesse in die Datei schreiben
//   VT_TEST_AUTOSTART=1      "Alle starten", sobald alles analysiert ist (einmal)
//   VT_TEST_FORTSETZEN=1     den ersten fortsetzbaren Film mit Problem fortsetzen (einmal, wie der Knopf)
//   VT_TEST_BEENDEN=1        App beenden (wie Cmd-Q, Frage mit "Abbrechen und beenden" beantwortet), sobald ein Film kodiert
//   VT_TEST_BEENDEN=fertig   App beenden, sobald die Liste fertig ist
//   VT_TEST_BEENDEN=liste    App beenden, sobald die Liste geladen und analysiert ist (nichts laeuft: keine Frage)
//   VT_TEST_BEENDEN=update   App beenden, sobald ein Update geladen ist (wird beim Beenden eingespielt)
// Start z. B.: open -n --env VT_TEST_ZUSTAND=/tmp/z.txt --env VT_TEST_AUTOSTART=1 RefineOwl.app
import Foundation
import AppKit
import VTCore

@MainActor
public enum Pruefhilfe {
    static var uhr: Timer?
    static var gestartet = false
    static var fortgesetzt = false
    static var beendet = false

    public static func starte(_ m: AppModell) {
        guard let pfad = Testschalter.wert("ZUSTAND"), uhr == nil else { return }
        let auto = Testschalter.wert("AUTOSTART") == "1", fortsetzen = Testschalter.wert("FORTSETZEN") == "1"
        let beenden = Testschalter.wert("BEENDEN") == "1", beendenFertig = Testschalter.wert("BEENDEN") == "fertig"
        uhr = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                if auto && !gestartet && m.zustand == .auswahl && !m.liste.contains(where: { $0.stand == .analyse }) && !m.startbar.isEmpty {
                    gestartet = true
                    m.alleStarten()
                }
                if fortsetzen && !fortgesetzt, !m.liste.contains(where: { $0.stand == .analyse }),
                   let e = m.liste.first(where: { $0.stand.problem?.fortsetzbar == true }) {
                    fortgesetzt = true
                    m.fortsetzen(e)
                }
                if beendenFertig && !beendet && m.zustand == .fertig { beendet = true; NSApp.terminate(nil) }
                if Testschalter.wert("BEENDEN") == "liste" && !beendet && m.zustand == .auswahl && !m.liste.contains(where: { $0.stand == .analyse }) { beendet = true; NSApp.terminate(nil) }
                if Testschalter.wert("BEENDEN") == "update" && !beendet && m.updates.geladen != nil { beendet = true; NSApp.terminate(nil) }
                if beenden && !beendet && m.liste.contains(where: { $0.stand == .kodieren && $0.lauf.bilder > 0 }) {
                    beendet = true
                    NSApp.terminate(nil)
                }
                let fenster = NSApp.windows.first { $0.isVisible }
                let f = fenster?.frame.size ?? .zero
                let innen = fenster?.contentLayoutRect.size ?? .zero, braucht = fenster?.contentView?.fittingSize ?? .zero
                let zeit = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
                var t = "\(zeit) zustand \(m.zustand) stapel \(m.stapel) fenster \(Int(f.width))x\(Int(f.height)) innen \(Int(innen.width))x\(Int(innen.height)) braucht \(Int(braucht.width))x\(Int(braucht.height)) liste \(Int(m.listeAnteil * 100))%\n"
                t += "  sprache \(Bundle.main.preferredLocalizations.first ?? "-") richtung \(NSApp.userInterfaceLayoutDirection == .rightToLeft ? "rtl" : "ltr")\n"
                t += "  fenster: " + NSApp.windows.filter { $0.isVisible }.map { "\($0.title.isEmpty ? "-" : $0.title) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: " | ") + "\n"
                if let menu = NSApp.mainMenu {   // Menues (Sprache, Kurzbefehle) - per SSH sonst nicht sichtbar
                    for top in menu.items {
                        let eintraege = (top.submenu?.items ?? []).filter { !$0.isSeparatorItem && !$0.title.isEmpty }
                            .map { $0.title + ($0.keyEquivalent.isEmpty ? "" : " [cmd-\($0.keyEquivalent)]") }
                        t += "  menue \(top.title): " + eintraege.joined(separator: " | ") + "\n"
                    }
                }
                t += "  zwischendateien: \(AppModell.tempBasis)\n  updates: automatisch \(m.updates.automatisch), geladen \(m.updates.geladen ?? "-") | tempo \(Tempospeicher.geltend().map { "\($0.abschnitte) \($0.herkunft)" } ?? "-")\n"
                for e in m.liste {
                    let st = e.stand.problem.map { "problem(\($0.art.rawValue), fortsetzbar \($0.fortsetzbar)): \($0.titel) | Knoepfe \(m.aktionen(e).map { "\($0)" })" } ?? "\(e.stand)"
                    t += "  \(e.name.prefix(30)): \(st) info \(e.info != nil) schritt \(e.lauf.schritt.map { "\($0)" } ?? "-") \(Int(e.lauf.schrittAnteil * 100))% fertig-haken \(e.lauf.fertig)\n"
                }
                try? t.write(toFile: pfad, atomically: true, encoding: .utf8)
            }
        }
    }
}
