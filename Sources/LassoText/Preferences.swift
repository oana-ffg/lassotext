import AppKit
import LassoUpdates
import ServiceManagement
import SwiftUI

@MainActor
final class Preferences: ObservableObject {
    @Published var language: String { didSet { UserDefaults.standard.set(language, forKey: "language") } }
    @Published var keepLineBreaks: Bool { didSet { UserDefaults.standard.set(keepLineBreaks, forKey: "keepLineBreaks") } }
    @Published var playSound: Bool { didSet { UserDefaults.standard.set(playSound, forKey: "playSound") } }

    init() {
        UserDefaults.standard.register(defaults: ["language": "auto", "keepLineBreaks": true, "playSound": true])
        language = UserDefaults.standard.string(forKey: "language") ?? "auto"
        keepLineBreaks = UserDefaults.standard.bool(forKey: "keepLineBreaks")
        playSound = UserDefaults.standard.bool(forKey: "playSound")
    }

    /// The recognizer's language for a stored choice; nil detects it automatically.
    static func recognitionLanguage(_ choice: String) -> String? {
        choice == "auto" ? nil : choice
    }
}

struct SettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var updates: UpdateController
    let version: String
    let languages: [String]
    let capture: () -> Void
    let reportIssue: () -> Void
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 72, height: 72)
                    .accessibilityLabel("LassoText icon")
                VStack(alignment: .leading, spacing: 5) {
                    Text("LassoText").font(.largeTitle.bold())
                    Text("Grab text. Get on with it.").foregroundStyle(.secondary)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Your screen → your clipboard").font(.headline)
                    Text("Press the shortcut, then drag around any text.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(CaptureShortcut.symbols).font(.system(.title3, design: .monospaced).weight(.semibold))
                    .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            }
            Form {
                Picker("Recognition language", selection: $preferences.language) {
                    Text("Automatic · all supported languages").tag("auto")
                    ForEach(languages, id: \.self) { language in
                        Text(Locale.current.localizedString(forIdentifier: language) ?? language).tag(language)
                    }
                }
                Toggle("Keep line breaks", isOn: $preferences.keepLineBreaks)
                Toggle("Play a sound after copying", isOn: $preferences.playSound)
                Toggle("Start at login", isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
                Toggle("Update automatically", isOn: Binding(
                    get: { updates.updatesAutomatically }, set: { updates.setUpdatesAutomatically($0) }
                ))
                LabeledContent("Version \(version)") {
                    Button("Check for Updates…") { updates.checkForUpdates() }
                        .disabled(!updates.canCheckForUpdates)
                }
                if let issue = updates.issue {
                    Text(issue).font(.callout).foregroundStyle(.red)
                }
            }.formStyle(.grouped).frame(height: updates.issue == nil ? 270 : 310)
            Text("Recognition runs entirely on your Mac. Captures are held in memory and discarded after recognition. Escape or right-click cancels.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Screen Recording Settings…") { openScreenRecordingSettings() }
                Button("Report Issue…", action: reportIssue)
                Spacer()
                Button("Capture Text", action: capture).buttonStyle(.borderedProminent).tint(.teal)
            }
        }
        .padding(28).frame(width: 560)
        .alert("Could not change login setting", isPresented: Binding(
            get: { loginError != nil }, set: { if !$0 { loginError = nil } }
        )) { Button("OK") { loginError = nil } } message: { Text(loginError ?? "") }
    }

    /// Runs only when the user flips the switch. Reverting it after a failure must not
    /// request the opposite change, which would fail too and hide the original reason.
    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

@MainActor
func openScreenRecordingSettings() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
    NSWorkspace.shared.open(url)
}
