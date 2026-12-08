import Combine
import Sparkle
import SwiftUI
import XyncCore

/// Sparkle updates. The feed (SUFeedURL) and the public signing key (SUPublicEDKey) are in Info.plist;
/// scripts/release.sh publishes signed, notarized DMGs and the appcast to GitHub Releases.
/// Only the official build updates itself. Debug builds and builds from source never do: Sparkle would
/// replace them with the released app (which has the trial). To update a build from source, pull the
/// latest source and build again.
@MainActor
final class Updater: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    static let shared = Updater()

    #if DEBUG
    static let enabled = false
    #else
    static let enabled = LicenseManager.isOfficialBuild
    #endif

    @Published private(set) var canCheck = false
    @Published var automaticChecks = false {
        didSet { if controller.updater.automaticallyChecksForUpdates != automaticChecks { controller.updater.automaticallyChecksForUpdates = automaticChecks } }
    }

    private var controller: SPUStandardUpdaterController!

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: Self.enabled, updaterDelegate: nil, userDriverDelegate: self)
        controller.updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
        automaticChecks = controller.updater.automaticallyChecksForUpdates
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true) // menu bar app: bring Sparkle's window to the front
        controller.checkForUpdates(nil)
    }

    // Xync has no Dock icon, so Sparkle asks how to show updates it finds by itself. Show them, but
    // without stealing focus unless Sparkle says it's a good moment (it waits for the user otherwise).
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        true
    }
}
