#if os(Linux)
import Foundation

// Linux Foundation keeps preference changes in memory and writes them to
// $XDG_CONFIG_HOME only on synchronize(), so a change the app doesn't save is lost
// when it quits. Save after the changes that choose what opens at the next launch,
// and when the app quits.
@MainActor
extension GarageStore {
    /// Opens a snapshot as File → Import snapshot does, and remembers it for the next launch.
    func openSnapshot(_ url: URL) throws {
        try importSnapshot(url)
        savePreferences()
    }

    /// Closes an imported snapshot, returns to Mercedes me and forgets the snapshot.
    func closeSnapshot(access: MercedesSignIn) {
        access.closeFile(in: self)
        savePreferences()
    }

    /// Writes this store's and the app's preferences to disk. The demo saves nothing: its
    /// preferences are discarded, and the user's stay as they were before the demo.
    func savePreferences() {
        guard !DemoService.isActive else { return }
        UserDefaults.standard.synchronize()
        if defaults !== UserDefaults.standard { defaults.synchronize() }
    }
}
#endif
