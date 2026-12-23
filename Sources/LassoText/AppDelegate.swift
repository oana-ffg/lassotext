import AppKit
import Combine
import CoreGraphics
import LassoCore
import LassoCapture
import LassoIssueReporting
import LassoMenuBar
import LassoUpdates
import ScreenCaptureKit
import OSLog
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences()
    private let recognizer = TextRecognizer()
    private let overlay = SelectionOverlay()
    private var shortcut: GlobalShortcut?
    private var menuBar: MenuBarController!
    private let logger = Logger(subsystem: "com.firefungames.lassotext", category: "Workflow")
    private var settingsWindow: NSWindow?
    private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let osVersion = ProcessInfo.processInfo.operatingSystemVersion
    private var diagnosticHistory = IssueDiagnosticHistory()
    private lazy var reportWindow = ReportIssueWindow(appVersion: appVersion, os: IssueDiagnostics.osName(osVersion))
    private lazy var updates = UpdateController { [weak self] in
        guard let self else { return false }
        return !busy && NSApp.modalWindow == nil && !reportWindow.isOpen && settingsWindow?.isOpen != true
    }
    private var busy = false { didSet { updates.installIfIdle() } }
    private var preparations = 0
    private var subscriptions: Set<AnyCancellable> = []
    private var languages: [String] = []
    private var screenObserver: NSObjectProtocol?
    private var previousApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        makeMenu()
        do {
            languages = try TextRecognizer.supportedLanguages().sorted {
                (Locale.current.localizedString(forIdentifier: $0) ?? $0)
                    .localizedStandardCompare(Locale.current.localizedString(forIdentifier: $1) ?? $1) == .orderedAscending
            }
        } catch {
            diagnosticHistory.record(.recognitionLanguagesUnavailable)
            showError(error)
        }
        do {
            shortcut = try GlobalShortcut { [weak self] in self?.beginCapture() }
        } catch {
            diagnosticHistory.record(.shortcutRegistrationFailed)
            showError(error)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.overlay.cancel() } }
        // Publishes the current language immediately, then every change.
        preferences.$language
            .sink { [weak self] language in self?.prepareRecognition(language: language) }
            .store(in: &subscriptions)
        startUpdates()
        if !UserDefaults.standard.bool(forKey: "hasOpened") {
            UserDefaults.standard.set(true, forKey: "hasOpened")
            showSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !busy, !menuBar.isShown else { return false }
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcut?.stop()
        menuBar.stop()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    private func startUpdates() {
        updates.$issue.dropFirst().removeDuplicates()
            .sink { [weak self] issue in
                if let issue {
                    self?.diagnosticHistory.record(.updateFailed)
                    self?.logger.error("\(issue, privacy: .public)")
                }
                self?.showIdleStatus(updateIssue: issue)
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .receive(on: DispatchQueue.main) // The window still counts as visible until the notification returns.
            .sink { [weak self] _ in self?.updates.installIfIdle() }
            .store(in: &subscriptions)
        updates.start()
    }

    private func prepareRecognition(language: String) {
        preparations += 1
        if !busy { setStatus("Preparing text recognition…") }
        Task {
            do {
                try await recognizer.prepare(language: Preferences.recognitionLanguage(language))
                logger.notice("Text recognition prepared")
                preparations -= 1
                showIdleStatus(updateIssue: updates.issue)
            } catch {
                preparations -= 1
                diagnosticHistory.record(.recognitionPreparationFailed)
                setStatus("Text recognition could not be prepared")
                showError(error)
            }
        }
    }

    private func showIdleStatus(updateIssue: String?) {
        guard !busy, preparations == 0 else { return }
        setStatus(updateIssue ?? "Ready to capture")
    }

    private func makeMenu() {
        menuBar = MenuBarController(
            shortcut: CaptureShortcut.symbols,
            capture: { [weak self] previous in self?.beginCapture(returningTo: previous) },
            settings: { [weak self] in self?.showSettings() },
            reportIssue: { [weak self] in self?.showReportIssue() },
            quit: { NSApp.terminate(nil) },
            reportError: { [weak self] error in
                self?.diagnosticHistory.record(.menuPanelUnavailable)
                self?.showError(error)
            }
        )
    }

    private func showSettings() {
        if settingsWindow == nil {
            let view = SettingsView(preferences: preferences, updates: updates, version: appVersion, languages: languages) { [weak self] in
                self?.settingsWindow?.orderOut(nil)
                self?.beginCapture()
            } reportIssue: { [weak self] in
                self?.showReportIssue()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "LassoText"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func showReportIssue() {
        reportWindow.show { [weak self] in
            guard let self else { return nil }
            return IssueDiagnostics(appVersion: appVersion, os: osVersion,
                                    screenRecording: CGPreflightScreenCaptureAccess(),
                                    shortcutRegistered: shortcut != nil, history: diagnosticHistory)
        }
    }

    private func beginCapture(returningTo application: NSRunningApplication? = nil) {
        logger.notice("Capture requested; busy: \(self.busy)")
        guard !busy else {
            NSSound.beep()
            return
        }
        let menuApplication = menuBar.close()
        busy = true
        previousApp = application ?? menuApplication ?? NSWorkspace.shared.frontmostApplication
        setStatus("Capturing…")
        Task { [self] in
            do {
                let displays = try await ScreenCapture.captureDisplays()
                logger.notice("Captured \(displays.count) displays; waiting for selection")
                setStatus("Drag an area")
                overlay.show(displays) { [weak self] result in self?.selectionFinished(result) }
            } catch {
                // Stay busy until the alert closes, so that an update cannot relaunch over it.
                defer { busy = false }
                setStatus("Capture failed")
                let captureError = error as NSError
                if captureError.domain == SCStreamError.errorDomain,
                   captureError.code == SCStreamError.Code.userDeclined.rawValue {
                    diagnosticHistory.record(.screenRecordingDenied)
                    showScreenPermissionHelp()
                } else {
                    diagnosticHistory.record(.screenCaptureFailed)
                    showError(error)
                }
            }
        }
    }

    private func selectionFinished(_ result: Result<CGImage?, Error>) {
        logger.notice("Selection completed")
        previousApp?.activate()
        previousApp = nil
        switch result {
        case .failure(let error):
            diagnosticHistory.record(.selectionFailed)
            setStatus("Capture failed")
            showError(error)
            busy = false
        case .success(nil):
            diagnosticHistory.record(.selectionCancelled)
            busy = false
            setStatus(CaptureShortcut.label)
        case .success(let image?):
            setStatus(preparations > 0 ? "Preparing text recognition…" : "Reading text…")
            menuBar.setReading(true)
            let language = Preferences.recognitionLanguage(preferences.language)
            let keepLineBreaks = preferences.keepLineBreaks
            Task {
                defer {
                    menuBar.setReading(false)
                    busy = false
                    logger.notice("Recognition finished; capture ready again")
                }
                do {
                    let text = try await recognizer.recognize(image, language: language, keepLineBreaks: keepLineBreaks)
                    let item = NSPasteboardItem()
                    guard item.setString(text, forType: .string) else { throw ClipboardError.writeFailed }
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.writeObjects([item]) else { throw ClipboardError.writeFailed }
                    diagnosticHistory.record(.captureCompleted)
                    logger.notice("Copied \(text.count) characters")
                    setStatus("Copied \(text.count) characters")
                    if preferences.playSound { NSSound(named: "Pop")?.play() }
                } catch {
                    diagnosticHistory.record(error is ClipboardError ? .clipboardWriteFailed : .recognitionFailed)
                    setStatus("Recognition failed")
                    showError(error)
                }
            }
        }
    }

    private func setStatus(_ message: String) {
        menuBar.setStatus(message)
    }

    private func showScreenPermissionHelp() {
        let alert = NSAlert()
        alert.messageText = "Allow LassoText to read your screen"
        alert.informativeText = "Enable LassoText in System Settings → Privacy & Security → Screen & System Audio Recording. If macOS asks, quit and reopen LassoText, then press \(CaptureShortcut.label). Captures stay on this Mac."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        if present(alert) == .alertFirstButtonReturn { openScreenRecordingSettings() }
    }

    private func showError(_ error: Error) {
        present(NSAlert(error: error))
    }

    @discardableResult
    private func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        // Alerts close without a willClose notification.
        defer { updates.installIfIdle() }
        return alert.runModal()
    }
}

private enum ClipboardError: LocalizedError {
    case writeFailed
    var errorDescription: String? { "macOS could not write the recognized text to the clipboard. Please try again." }
}
