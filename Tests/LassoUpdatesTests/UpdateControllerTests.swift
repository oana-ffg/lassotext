import Foundation
@testable import LassoUpdates
import Sparkle
import Testing

/// Drives the Sparkle delegate callbacks directly. The updater never starts, so nothing touches the network.
@Suite(.serialized)
@MainActor
struct UpdateControllerTests {
    private let sparkle = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil,
                                                       userDriverDelegate: nil).updater

    @Test func showsFailuresUntilACycleSucceedsButNotNormalOutcomes() {
        let updates = UpdateController { true }
        let failure = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.signatureError.rawValue),
                              userInfo: [NSLocalizedDescriptionKey: "Bad signature"])
        for normal in [nil, SUError.noUpdateError, .installationCanceledError] as [SUError?] {
            updates.updater(sparkle, didFinishUpdateCycleFor: .updatesInBackground, error: failure)
            #expect(updates.issue?.contains("Bad signature") == true)
            let outcome = normal.map { NSError(domain: SUSparkleErrorDomain, code: Int($0.rawValue)) }
            updates.updater(sparkle, didFinishUpdateCycleFor: .updatesInBackground, error: outcome)
            #expect(updates.issue == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func installsADownloadedUpdateOnlyAfterSparkleGetsItsAnswer() async {
        let updates = UpdateController { true }
        await confirmation { installed in
            await withCheckedContinuation { continuation in
                var answered = false
                let accepted = updates.updater(sparkle, willInstallUpdateOnQuit: .empty()) {
                    #expect(answered, "Sparkle requires the delegate to return before installation starts")
                    installed()
                    continuation.resume()
                }
                answered = accepted
            }
        }
    }

    @Test func oneSwitchControlsBothBackgroundChecksAndDownloads() {
        // Sparkle stores these in the defaults of the running program: here, the test runner.
        let keys = ["SUEnableAutomaticChecks", "SUAutomaticallyUpdate"]
        let previous = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { UserDefaults.standard.set(value, forKey: key) } }

        let updates = UpdateController { true }
        for enabled in [true, false] {
            updates.setUpdatesAutomatically(enabled)
            #expect(updates.updatesAutomatically == enabled)
            #expect(sparkle.automaticallyChecksForUpdates == enabled)
            #expect(sparkle.automaticallyDownloadsUpdates == enabled)
        }
    }
}
