// Werkzeuge fehlen, noch kein Film, erste Analyse.
import SwiftUI
import AppKit
import VTCore

// --- Werkzeuge fehlen / Installation --------------------------------------------------------------------------

struct WerkzeugAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(m.zustand == .installiere ? String(localized: "Werkzeuge werden installiert") : String(localized: "Es fehlen Werkzeuge"),
                  systemImage: "wrench.and.screwdriver")
                .font(.title2.bold())
            Text("RefineOwl braucht diese Programme. Solange etwas fehlt, lässt sich keine Quelle wählen.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)   // sonst abgeschnitten
            Panel {
                VStack(spacing: 6) {
                    zeile("Homebrew", !m.einrichtung.brewFehlt)
                    ForEach(m.einrichtung.werkzeuge.indices, id: \.self) { i in zeile(m.einrichtung.werkzeuge[i].name, m.einrichtung.werkzeuge[i].vorhanden) }
                }
            }
            if m.zustand == .installiere {
                HStack { ProgressView().controlSize(.small); Text(m.einrichtung.zeilen.last ?? "…").lineLimit(4).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(); Button("Abbrechen") { m.einrichtung.abbrechen() } }
            } else {
                if m.einrichtung.brewFehlt {
                    Text("Fehlt Homebrew selbst, öffnet die App dessen offiziellen Installer. Der Mac fragt einmal nach deinem Passwort.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let f = m.einrichtung.fehler {
                    Text(f).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let d = m.einrichtung.details, !d.isEmpty { TechnischeDetails(text: d) }
                }
                HStack { Spacer(); Button("Jetzt installieren") { m.installieren() }.buttonStyle(.borderedProminent).controlSize(.large) }
            }
        }
        .padding(24).frame(width: 520)
    }
    func zeile(_ name: String, _ da: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            Label(da ? String(localized: "vorhanden") : String(localized: "fehlt"), systemImage: da ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(da ? .green : .red).fontWeight(.semibold)
        }
    }
}

// --- Leer: Quelle waehlen ----------------------------------------------------------------------------------------

struct LeerAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Filme hierher ziehen").font(.title2.bold())
            Text("oder").foregroundStyle(.secondary)
            Button("Quelle wählen …") { m.quelleWaehlen() }.buttonStyle(.borderedProminent).controlSize(.large)
            Text("Einen Film, mehrere oder ganze Ordner – MKV oder MP4 mit HEVC oder H.264").font(.callout).foregroundStyle(.secondary)
        }
        .frame(width: 600, height: 340)
        .background(RoundedRectangle(cornerRadius: 16).strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6])).foregroundStyle(.secondary.opacity(0.5)))
        .padding(24)
    }
}

struct AnalyseLaeuft: View {
    @Bindable var m: AppModell
    var body: some View {
        VStack(spacing: 14) {
            // Fortschritt der Analyse: Balken ueber alle Teilschritte + was gerade passiert
            ProgressView(value: m.gewaehlt?.analyseAnteil ?? 0).frame(width: 360)
            Text(m.quelle?.lastPathComponent ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
            Text(m.gewaehlt?.analyseText ?? "").foregroundStyle(.secondary).monospacedDigit()
            if let e = m.gewaehlt { Button("Abbrechen") { m.entfernen(e) }.padding(.top, 6) }
        }
        .frame(width: 600, height: 340).padding(24)
    }
}
