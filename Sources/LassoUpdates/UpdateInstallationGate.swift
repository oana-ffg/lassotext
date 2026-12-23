/// Holds a downloaded update until relaunching cannot interrupt the user.
@MainActor
package final class UpdateInstallationGate {
    private let isIdle: () -> Bool
    private var pendingInstallation: (() -> Void)?

    package init(isIdle: @escaping () -> Bool) {
        self.isIdle = isIdle
    }

    package func hold(_ install: @escaping () -> Void) {
        pendingInstallation = install
    }

    package func installIfIdle() {
        guard isIdle(), let install = pendingInstallation else { return }
        pendingInstallation = nil
        install()
    }
}
