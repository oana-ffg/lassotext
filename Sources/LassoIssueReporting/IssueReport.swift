import Foundation

package struct IssueReportDraft: Equatable, Sendable {
    package var summary = ""
    package var message = ""
    package var replyTo = ""
    package private(set) var diagnostics: String?

    package init() {}

    package mutating func setDiagnostics(_ snapshot: IssueDiagnostics?) {
        diagnostics = snapshot?.text
    }
}

struct IssueReportDetails: Equatable, Sendable {
    static let project = "lassotext"
    static let maxBodyBytes = 65_536
    static let maxLogBytes = 50_000
    private static let challengeByteAllowance = 320

    let appVersion: String
    let os: String
    let summary: String
    let message: String
    let replyTo: String
    let logs: String?

    init(draft: IssueReportDraft, appVersion: String, os: String) {
        self.init(appVersion: appVersion, os: os, summary: draft.summary,
                  message: draft.message, replyTo: draft.replyTo, logs: draft.diagnostics)
    }

    init(appVersion: String, os: String, summary: String = "", message: String,
         replyTo: String = "", logs: String? = nil) {
        let version = Self.trimLine(appVersion)
        self.appVersion = version.first == "v" || version.first == "V" ? String(version.dropFirst()) : version
        self.os = Self.trimLine(os)
        self.summary = Self.trimLine(summary)
        self.message = message.trimmingCharacters(in: Self.reportWhitespace)
        self.replyTo = Self.trimLine(replyTo)
        self.logs = logs
    }

    func validate(reportID: UUID) throws {
        guard Self.validLine(appVersion, limit: 64), !appVersion.isEmpty else {
            throw IssueReportError.invalidForm("LassoText couldn’t read its version. Open the packaged app to send a report.")
        }
        guard Self.validLine(os, limit: 120) else {
            throw IssueReportError.invalidForm("LassoText couldn’t read the macOS version.")
        }
        guard Self.validLine(summary, limit: 160) else {
            throw IssueReportError.invalidForm("Keep the summary on one line and within 160 characters.")
        }
        guard (1...4_000).contains(message.utf16.count) else {
            throw IssueReportError.invalidForm("Enter a description between 1 and 4,000 characters.")
        }
        guard replyTo.isEmpty || Self.validEmail(replyTo) else {
            throw IssueReportError.invalidForm("Enter one valid reply email address or leave it blank.")
        }
        if let logs, logs.utf8.count > Self.maxLogBytes {
            throw IssueReportError.bodyTooLarge
        }
        // Leave room for the challenge token and nonce before requesting them.
        let data = try encode(reportID: reportID, token: "", nonce: "")
        guard data.count <= Self.maxBodyBytes - Self.challengeByteAllowance else {
            throw IssueReportError.bodyTooLarge
        }
    }

    func encode(reportID: UUID, token: String, nonce: String) throws -> Data {
        struct Body: Encodable {
            let reportId: String
            let challengeToken: String
            let challengeNonce: String
            let project = IssueReportDetails.project
            let appVersion: String
            let os: String?
            let summary: String?
            let message: String
            let replyTo: String?
            let includeLogs: Bool
            let logs: String?
        }
        let body = Body(
            reportId: reportID.uuidString.lowercased(), challengeToken: token, challengeNonce: nonce,
            appVersion: appVersion, os: os.isEmpty ? nil : os, summary: summary.isEmpty ? nil : summary,
            message: message, replyTo: replyTo.isEmpty ? nil : replyTo, includeLogs: logs != nil, logs: logs
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(body)
        guard data.count <= Self.maxBodyBytes else { throw IssueReportError.bodyTooLarge }
        return data
    }

    func copyText(reportID: UUID) -> String {
        let header = [
            "Project: \(Self.project)",
            "App version: \(appVersion)",
            os.isEmpty ? nil : "OS: \(os)",
            "Report ID: \(reportID.uuidString.lowercased())",
        ].compactMap { $0 }.joined(separator: "\n")
        return [header, summary.isEmpty ? nil : summary, message].compactMap { $0 }.joined(separator: "\n\n")
    }

    // Match ECMAScript trim(), including the byte-order mark and excluding U+0085.
    private static let reportWhitespace = CharacterSet(
        charactersIn: "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}"
            + "\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}"
            + "\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}"
    )
    private static let lineBreaks = CharacterSet(charactersIn: "\r\n")
    private static let emailPattern =
        #"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$"#

    private static func trimLine(_ value: String) -> String {
        // A CR or LF makes the original line invalid, even at its edges.
        value.rangeOfCharacter(from: lineBreaks) == nil ? value.trimmingCharacters(in: reportWhitespace) : value
    }

    private static func validLine(_ value: String, limit: Int) -> Bool {
        value.utf16.count <= limit && value.rangeOfCharacter(from: lineBreaks) == nil
    }

    private static func validEmail(_ value: String) -> Bool {
        guard validLine(value, limit: 254), value.utf8.allSatisfy({ $0 < 128 }),
              let at = value.firstIndex(of: "@"), value.distance(from: value.startIndex, to: at) <= 64
        else { return false }
        return value.range(of: emailPattern, options: .regularExpression) == value.startIndex..<value.endIndex
    }
}
