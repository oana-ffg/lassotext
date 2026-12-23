import Foundation
import Sparkle

/// Signed Sparkle updates from GitHub Releases, with a single user-facing switch.
///
/// With automatic updates on, Sparkle checks daily, downloads in the background, and
/// relaunches LassoText as soon as it is idle. With them off, it never checks by itself.
@MainActor
package final class UpdateController: NSObject, ObservableObject, @preconcurrency SPUUpdaterDelegate {
    @Published package private(set) var updatesAutomatically = false
    /// False while an update is already in progress or the updater failed to start.
    @Published package private(set) var canCheckForUpdates = false
    /// Why the last update cycle failed, until one succeeds.
    @Published package private(set) var issue: String?

    private let gate: UpdateInstallationGate
    private var controller: SPUStandardUpdaterController!
    private var observations: [NSKeyValueObservation] = []

    package init(isIdle: @escaping () -> Bool) {
        gate = UpdateInstallationGate(isIdle: isIdle)
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    }

    package func start() {
        let updater = controller.updater
        // Sparkle stores checking and downloading separately, and its update dialog
        // offers a checkbox for downloading only. Keep them as one preference so
        // "off" really means no background checks. A mixed state resolves to off.
        setUpdatesAutomatically(updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates)
        // Sparkle forwards these from UserDefaults KVO, which can fire on a
        // background thread when preferences change outside the app.
        let onMain: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { action in
            if Thread.isMainThread {
                MainActor.assumeIsolated(action)
            } else {
                Task { @MainActor in action() }
            }
        }
        let relink: @Sendable (Bool) -> Void = { [weak self] enabled in
            onMain { self?.setUpdatesAutomatically(enabled) }
        }
        observations = [
            updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { _, change in
                if let enabled = change.newValue { relink(enabled) }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { _, change in
                if let enabled = change.newValue { relink(enabled) }
            },
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
                guard let canCheck = change.newValue else { return }
                onMain { self?.canCheckForUpdates = canCheck }
            },
        ]
        do { try updater.start() }
        catch { issue = "Automatic updates could not start: \(error.localizedDescription)" }
    }

    package func setUpdatesAutomatically(_ enabled: Bool) {
        let updater = controller.updater
        // Assign only on change: each assignment re-enters the observers above.
        if updater.automaticallyChecksForUpdates != enabled { updater.automaticallyChecksForUpdates = enabled }
        if updater.automaticallyDownloadsUpdates != enabled { updater.automaticallyDownloadsUpdates = enabled }
        if updatesAutomatically != enabled { updatesAutomatically = enabled }
    }

    package func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    /// Call whenever LassoText may have become idle.
    package func installIfIdle() {
        gate.installIfIdle()
    }

    package func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                         immediateInstallationBlock installHandler: @escaping () -> Void) -> Bool {
        gate.hold(installHandler)
        // Sparkle requires the delegate to return before the handler runs.
        Task { @MainActor [weak self] in self?.gate.installIfIdle() }
        return true
    }

    package func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        guard let error else {
            issue = nil
            return
        }
        let updateError = error as NSError
        // Sparkle reports these normal outcomes as errors.
        if updateError.domain == SUSparkleErrorDomain,
           updateError.code == SUError.noUpdateError.rawValue
            || updateError.code == SUError.installationCanceledError.rawValue {
            issue = nil
            return
        }
        issue = "Update failed: \(error.localizedDescription)"
    }
}
