// Art des Macs (nur fuer Hinweistexte).
import Foundation
import IOKit.ps

/// MacBook (mit eingebautem Akku)? - fuer den Hinweis in der Statusanzeige. vtvorschau kann es erzwingen.
@MainActor public enum Geraet {
    public static var laptopErzwingen: Bool?
    public static var istLaptop: Bool {
        if let e = laptopErzwingen { return e }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let liste = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return liste.contains { q in
            ((IOPSGetPowerSourceDescription(info, q)?.takeUnretainedValue() as? [String: Any])?[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
        }
    }
}
