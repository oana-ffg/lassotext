import Foundation

package enum IssueDiagnosticEvent: String, Sendable {
    case recognitionLanguagesUnavailable = "Recognition languages unavailable"
    case shortcutRegistrationFailed = "Shortcut registration failed"
    case menuPanelUnavailable = "Menu bar panel unavailable"
    case screenRecordingDenied = "Screen Recording permission denied during capture"
    case screenCaptureFailed = "Screen capture failed"
    case selectionFailed = "Selection failed"
    case selectionCancelled = "Selection ended without a capture"
    case recognitionPreparationFailed = "Text recognition preparation failed"
    case recognitionFailed = "Text recognition failed"
    case clipboardWriteFailed = "Clipboard write failed"
    case captureCompleted = "Capture completed"
    case updateFailed = "Update failed"
}

package struct IssueDiagnosticHistory {
    private static let capacity = 16
    private(set) var events: [IssueDiagnosticEvent] = []

    package init() {}

    package mutating func record(_ event: IssueDiagnosticEvent) {
        if events.count == Self.capacity { events.removeFirst() }
        events.append(event)
    }
}

/// Accepts only typed system facts and LassoText event categories. Raw logs,
/// error descriptions, paths, capture data, and user content never enter it.
package struct IssueDiagnostics: Sendable {
    let text: String

    package init(appVersion: String, os: OperatingSystemVersion, screenRecording: Bool,
                 shortcutRegistered: Bool, history: IssueDiagnosticHistory) {
        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "unknown"
        #endif

        let version = appVersion.utf8.count <= 64 &&
            appVersion.range(of: #"^[0-9]+(?:\.[0-9]+){0,2}\z"#, options: .regularExpression) != nil
            ? appVersion : "Unavailable"

        var lines = [
            "App version: \(version)",
            "macOS version: \(Self.osName(os))",
            "Architecture: \(architecture)",
            "Screen Recording: \(screenRecording ? "Granted" : "Not granted")",
            "Global shortcut: \(shortcutRegistered ? "Registered" : "Not registered")",
        ]
        if !history.events.isEmpty {
            lines.append("Recent LassoText events:")
            lines.append(contentsOf: history.events.map { "- \($0.rawValue)" })
        }
        text = lines.joined(separator: "\n")
    }

    package static func osName(_ version: OperatingSystemVersion) -> String {
        "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
