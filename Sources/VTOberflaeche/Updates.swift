// Schnittstelle zu Sparkle.
import Foundation
import Observation

/// Updates der App (Sparkle, in der App eingehaengt). Gesucht wird einmal am Tag, geladen im Hintergrund, eingespielt beim Beenden.
@MainActor @Observable
public final class Updates {
    /// Schalter in den Einstellungen; die Wahl speichert Sparkle
    public var automatisch = true { didSet { if automatisch != oldValue { schalten?(automatisch) } } }
    /// geladene Fassung, die beim Beenden eingespielt wird
    public var geladen: String?
    @ObservationIgnored public var schalten: ((Bool) -> Void)?
    @ObservationIgnored public var suchen: (() -> Void)?
    /// eine waehrend des Kodierens abgelehnte Suche nachholen
    @ObservationIgnored public var nachholen: (() -> Void)?
}
