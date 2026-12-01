import Foundation
@testable import LassoIssueReporting
import Testing

struct IssueReportPayloadTests {
    private let id = UUID()

    @Test func defaultPayloadHasOnlyRequiredAndPresentFields() throws {
        let draft = IssueReportDraft()
        #expect(draft.diagnostics == nil)
        let report = IssueReportDetails(appVersion: " V1.2.3 ", os: " macOS 15.1 ", message: "  One\nTwo  ")
        try report.validate(reportID: id)
        let data = try report.encode(reportID: id, token: "token", nonce: "0")
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == [
            "reportId", "challengeToken", "challengeNonce", "project", "appVersion", "os", "message", "includeLogs",
        ])
        #expect(json["project"] as? String == "lassotext")
        #expect(json["reportId"] as? String == id.uuidString.lowercased())
        #expect((json["reportId"] as? String)?.range(of: #"^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$"#,
                                                  options: .regularExpression) != nil)
        #expect(json["appVersion"] as? String == "1.2.3")
        #expect(json["os"] as? String == "macOS 15.1")
        #expect(json["message"] as? String == "One\nTwo")
        #expect(json["includeLogs"] as? Bool == false)
    }

    @Test func validatesTrimmedUTF16LimitsAndEmailSyntax() throws {
        let atLimit = IssueReportDetails(appVersion: "1", os: "", summary: String(repeating: "🐈", count: 80),
                                        message: String(repeating: "🐈", count: 2_000),
                                        replyTo: "  agent+cat@example.com  ")
        try atLimit.validate(reportID: id)
        #expect(atLimit.replyTo == "agent+cat@example.com")
        #expect(atLimit.os.isEmpty)
        #expect(!atLimit.copyText(reportID: id).contains("OS:"))

        for bad in [
            IssueReportDetails(appVersion: "1", os: "", message: "\u{FEFF} \r\n"),
            IssueReportDetails(appVersion: "1", os: "", message: String(repeating: "🐈", count: 2_001)),
            IssueReportDetails(appVersion: "1", os: "", summary: String(repeating: "🐈", count: 81), message: "Cat"),
            IssueReportDetails(appVersion: "1", os: "", summary: "Header\n", message: "Cat"),
            IssueReportDetails(appVersion: "1\r", os: "", message: "Cat"),
            IssueReportDetails(appVersion: "1", os: "macOS\n15", message: "Cat"),
            IssueReportDetails(appVersion: "1", os: "", message: "Cat", replyTo: "Cat <cat@example.com>"),
            IssueReportDetails(appVersion: "1", os: "", message: "Cat", replyTo: "cat@example.com\n"),
            IssueReportDetails(appVersion: "1", os: "", message: "Cat", replyTo: "cät@example.com"),
            IssueReportDetails(appVersion: "1", os: "", message: "Cat", replyTo: String(repeating: "a", count: 65) + "@example.com"),
        ] {
            #expect(throws: IssueReportError.self) { try bad.validate(reportID: id) }
        }
    }

    @Test func independentlyEnforcesLogAndSerializedBodyByteCaps() throws {
        let maxLogs = String(repeating: "🐈", count: 12_500)
        let report = IssueReportDetails(appVersion: "1", os: "", message: "Cat", logs: maxLogs)
        try report.validate(reportID: id)
        let overLogs = IssueReportDetails(appVersion: "1", os: "", message: "Cat", logs: maxLogs + "x")
        #expect(throws: IssueReportError.bodyTooLarge) { try overLogs.validate(reportID: id) }

        let escapedMessage = String(repeating: "\u{0000}", count: 3_900)
        let emptyLogs = IssueReportDetails(appVersion: "1", os: "", message: escapedMessage, logs: "")
        let token = String(repeating: "a", count: 300)
        let nonce = String(UInt64.max)
        let overhead = try emptyLogs.encode(reportID: id, token: token, nonce: nonce).count
        let logRoom = IssueReportDetails.maxBodyBytes - overhead
        let atBodyLimit = IssueReportDetails(appVersion: "1", os: "", message: escapedMessage,
                                            logs: String(repeating: "a", count: logRoom))
        try atBodyLimit.validate(reportID: id)
        let encoded = try atBodyLimit.encode(reportID: id, token: token, nonce: nonce)
        #expect(encoded.count == IssueReportDetails.maxBodyBytes)
        #expect(throws: IssueReportError.bodyTooLarge) {
            try atBodyLimit.encode(reportID: id, token: token + "a", nonce: nonce)
        }

        let overBudget = IssueReportDetails(appVersion: "1", os: "", message: escapedMessage,
                                            logs: String(repeating: "a", count: logRoom + 1))
        #expect(try overBudget.encode(reportID: id, token: "", nonce: "").count < IssueReportDetails.maxBodyBytes)
        #expect(throws: IssueReportError.bodyTooLarge) {
            try overBudget.validate(reportID: id)
        }
    }

    @Test func optInSendsExactAllowlistedPreviewAndCopyExcludesContactAndLogs() throws {
        var history = IssueDiagnosticHistory()
        history.record(.clipboardWriteFailed)
        let diagnostics = IssueDiagnostics(
            appVersion: "1.2.3", os: OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 1),
            screenRecording: true, shortcutRegistered: true, history: history
        )
        var draft = IssueReportDraft()
        draft.summary = "An issue"
        draft.message = "It didn't work."
        draft.replyTo = "contact@example.com"
        draft.setDiagnostics(diagnostics)
        let report = IssueReportDetails(draft: draft, appVersion: "1.2.3", os: "macOS 15.2.1")
        try report.validate(reportID: id)
        let data = try report.encode(reportID: id, token: "challenge", nonce: "0")
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["includeLogs"] as? Bool == true)
        #expect(json["logs"] as? String == draft.diagnostics)
        #expect(json["replyTo"] as? String == "contact@example.com")
        #expect(draft.diagnostics?.contains("Screen Recording: Granted") == true)
        #expect(draft.diagnostics?.contains("Accessibility:") == false)
        #expect(draft.diagnostics?.contains("Global shortcut: Registered") == true)
        #expect(draft.diagnostics?.contains("Clipboard write failed") == true)

        let copy = report.copyText(reportID: id)
        for expected in ["An issue", "It didn't work.", "lassotext", "1.2.3", "macOS 15.2.1", id.uuidString.lowercased()] {
            #expect(copy.contains(expected))
        }
        #expect(!copy.contains("contact@example.com"))
        #expect(!copy.contains("Clipboard write failed"))

        draft.setDiagnostics(nil)
        let optedOut = IssueReportDetails(draft: draft, appVersion: "1.2.3", os: "macOS 15.2.1")
        let optOutData = try optedOut.encode(reportID: id, token: "challenge", nonce: "0")
        let optOutJSON = try #require(JSONSerialization.jsonObject(with: optOutData) as? [String: Any])
        #expect(optOutJSON["includeLogs"] as? Bool == false)
        #expect(optOutJSON["logs"] == nil)
    }

    @Test func diagnosticsRejectUntrustedVersionStringsAndBoundEvents() {
        var history = IssueDiagnosticHistory()
        history.record(.selectionFailed)
        for _ in 0..<20 { history.record(.captureCompleted) }
        for unsafe in ["1.2.3\nsecret", "/Users/person/private", "https://example.com?token=secret", "1.2.3\u{2028}"] {
            let text = IssueDiagnostics(
                appVersion: unsafe, os: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0),
                screenRecording: false, shortcutRegistered: false, history: history
            ).text
            #expect(!text.contains(unsafe))
            #expect(text.contains("App version: Unavailable"))
            #expect(!text.contains("Selection failed"))
            #expect(text.split(separator: "\n").count == 5 + 1 + 16)
        }
    }
}
