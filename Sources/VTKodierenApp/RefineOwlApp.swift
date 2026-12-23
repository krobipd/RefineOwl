// RefineOwl - native Mac-App. Ein Fenster; vtenc liegt als Hilfsprozess neben der App-Datei.
import SwiftUI
import AppKit
import VTCore
import VTOberflaeche

final class AppDelegate: NSObject, NSApplicationDelegate {
    var modell: AppModell?
    var updater: Updater?

    /// Mitteilungen auch bei App im Vordergrund: der Vermittler muss vor dem Ende des Starts gesetzt sein (Apple)
    func applicationWillFinishLaunching(_ notification: Notification) {
        Mitteilungen.vermittlerSetzen()
    }

    /// Beenden fragt nur, wenn etwas verloren ginge (AppModell.verlustBeimBeenden), und bricht dann sauber ab (Zwischendateien
    /// werden geloescht, die Liste bleibt gespeichert). Auch eine laufende Analyse und eine Homebrew-Installation werden beendet, damit kein Programm
    /// zurueckbleibt. Sobald alles gestoppt ist, antwortet das Modell macOS selbst - ohne Uhr und ohne Zeitgrenze (bis 1.3.2
    /// wartete eine Uhr im Standard-Modus, die laut Apple waehrend terminateLater nicht laeuft, dazu eine 60-s-Grenze).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let m = modell else { return .terminateNow }
        if let v = MainActor.assumeIsolated({ m.verlustBeimBeenden }), Testschalter.wert("BEENDEN") != "1" {   // Test: Frage mit "Abbrechen und beenden" beantwortet
            let a = NSAlert()
            switch v {
            case .installation:
                a.messageText = String(localized: "Installation läuft")
                a.informativeText = String(localized: "Wenn du jetzt beendest, wird die Installation abgebrochen. Beim nächsten Start kannst du sie neu beginnen.")
                a.addButton(withTitle: String(localized: "Weiter installieren"))
            case .laeuft:
                a.messageText = String(localized: "Kodieren läuft")
                a.informativeText = String(localized: "Wenn du jetzt beendest, werden die laufenden Filme abgebrochen und ihre Zwischendateien gelöscht. Die Liste bleibt gespeichert.")
                a.addButton(withTitle: String(localized: "Weiter kodieren"))
            case .kodiert(let name):
                a.messageText = String(localized: "Ein Film ist noch nicht fertig")
                a.informativeText = String(localized: "„\(name)“ ist schon kodiert, aber noch nicht zusammengesetzt. Wenn du jetzt beendest, muss die App ihn noch einmal kodieren. Die Liste bleibt gespeichert.")
                a.addButton(withTitle: String(localized: "Nicht beenden"))
            }
            a.addButton(withTitle: String(localized: "Abbrechen und beenden"))
            a.buttons.last?.hasDestructiveAction = true
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        // Laeuft nach dem Abbrechen nichts mehr (Liste angehalten, wartet auf einen Speicher): sofort beenden. Sonst antwortet
        // das Modell, sobald der letzte Teil gestoppt ist (gemessen 15.12.: eine per DispatchQueue.main.async nachgereichte
        // Antwort kommt waehrend terminateLater nicht an; die Antwort aus dem Ende eines Teils kommt an - Test P3)
        let warten = MainActor.assumeIsolated { () -> Bool in m.abbrechen(); return m.stopptNoch }
        guard warten else { MainActor.assumeIsolated { m.beenden() }; return .terminateNow }
        MainActor.assumeIsolated { m.beenden { NSApp.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }
}

/// Pruefhilfe: VT_TEST_EINSTELLUNGEN=1 oeffnet nach dem Start das Einstellungsfenster (Pruefung ohne Bildschirmzugriff)
struct PruefEinstellungen: ViewModifier {
    @Environment(\.openSettings) var openSettings
    func body(content: Content) -> some View {
        content.onAppear {
            if Testschalter.wert("EINSTELLUNGEN") == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { openSettings() }
            }
        }
    }
}

@main
struct VTKodierenApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var modell: AppModell

    init() {
        Einzelstart.sicherstellen()
        let vtenc = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("vtenc").path
        _modell = State(initialValue: AppModell(vtenc: vtenc))
    }

    var body: some Scene {
        Window(Text(verbatim: "RefineOwl"), id: "haupt") {
            Hauptansicht(modell: modell)
                .onAppear {
                    delegate.modell = modell
                    if delegate.updater == nil {
                        delegate.updater = Updater(modell)
                        Task.detached { await TempoListe.laden() }
                    }
                    if modell.zustand == .pruefe { modell.pruefen() }
                    Pruefhilfe.starte(modell)   // nur mit VT_TEST_ZUSTAND aktiv
                }
                .modifier(PruefEinstellungen())
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .appInfo) { Button("Nach Updates suchen …") { modell.updates.suchen?() } }
            // macOS-ueblich: Ablage > Oeffnen mit Cmd-O (statt "Neu", das es hier nicht gibt)
            CommandGroup(replacing: .newItem) {
                Button("Filme hinzufügen …") { modell.quelleWaehlen() }
                    .keyboardShortcut("o")
                    .disabled(!modell.kannHinzufuegen)
                // Film auch per Menue und Tastatur entfernen (macOS-ueblich)
                Button("Aus der Liste nehmen") { if let e = modell.gewaehlt { modell.entfernenMitFrage(e) } }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(!modell.kannGewaehltenEntfernen)
            }
            CommandGroup(replacing: .help) {}      // keine Hilfe-Seite -> kein toter Eintrag (Menue-Suche bleibt)
            CommandGroup(replacing: .sidebar) {}   // keine Seitenleiste
        }
        // Ablage (Protokolle, nicht kopierte Filme, Tempo) im macOS-Einstellungsfenster - App-Menue, Cmd-Komma
        Settings {
            EinstellungenAnsicht(modell: modell)
        }
    }
}
