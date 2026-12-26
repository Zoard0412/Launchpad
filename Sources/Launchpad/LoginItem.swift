import Foundation
import ServiceManagement

/// Indulás bejelentkezéskor. A Beállítások és a `--login` kapcsoló is ezt használja.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    static var stateDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "bekapcsolva"
        case .requiresApproval: return "jóváhagyásra vár"
        case .notRegistered: return "kikapcsolva"
        case .notFound: return "még nincs regisztrálva"
        @unknown default: return "ismeretlen"
        }
    }

    /// Hibaüzenettel tér vissza, ha nem sikerült, vagy ha még jóvá kell hagynod.
    static func set(_ on: Bool) -> String? {
        // A rendszer az app helyét jegyzi meg: egy ideiglenes példányt (pl. a build mappából) nem szabad bejegyezni.
        if on && !Bundle.main.bundlePath.hasPrefix("/Applications/") { return L("Előbb tedd a Launchpadet az Alkalmazások mappába.") }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            return L("Nem sikerült: %@", error.localizedDescription)
        }
        return on && SMAppService.mainApp.status == .requiresApproval
            ? L("Engedélyezd itt: Rendszerbeállítások › Általános › Bejelentkezési elemek.") : nil
    }
}
