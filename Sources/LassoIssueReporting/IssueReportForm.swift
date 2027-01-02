import Combine
import Foundation

@MainActor
package final class IssueReportForm: ObservableObject {
    @Published package var draft = IssueReportDraft()
    @Published package private(set) var isSubmitting = false
    @Published package private(set) var submitted = false
    @Published private var failure: IssueReportError?
    @Published private var retryAt: Date?

    private let appVersion: String
    private let os: String
    private let client: IssueIntakeClient
    private var draftID = UUID()
    private var attempt: Attempt?

    private struct Attempt {
        let details: IssueReportDetails
        let id: UUID
        let retryDeadline: Date
    }

    package convenience init(appVersion: String, os: String) {
        self.init(appVersion: appVersion, os: os, client: IssueIntakeClient())
    }

    init(appVersion: String, os: String, client: IssueIntakeClient) {
        self.appVersion = appVersion
        self.os = os
        self.client = client
    }

    private var details: IssueReportDetails { IssueReportDetails(draft: draft, appVersion: appVersion, os: os) }

    private var matchingAttempt: Attempt? {
        if let attempt, attempt.details == details { return attempt }
        return nil
    }

    package var canCopyReport: Bool { !details.message.isEmpty || !details.summary.isEmpty }
    package var versionDisclosure: String {
        let details = details
        guard !details.appVersion.isEmpty, !details.os.isEmpty else {
            return "Reports include the LassoText and macOS versions and go to FireFun Games."
        }
        return "Includes LassoText \(details.appVersion) and \(details.os). Sent to FireFun Games."
    }

    package func canStartSeparateReport(at date: Date) -> Bool {
        guard !isSubmitting, matchingAttempt != nil else { return false }
        let reason = currentFailure(at: date)?.reason
        return reason == .conflict || reason == .retryExpired
    }

    package var submitLabel: String {
        if matchingAttempt != nil { return "Retry Report" }
        return attempt == nil ? "Send Report" : "Send Separate Report"
    }

    package var updateDates: [Date] {
        [retryAt, matchingAttempt?.retryDeadline].compactMap { $0 }.filter { $0 > .now }.sorted()
    }

    package func failureMessage(at date: Date) -> String? {
        currentFailure(at: date)?.message
    }

    func currentFailure(at date: Date) -> IssueReportError? {
        if let deadline = matchingAttempt?.retryDeadline, date >= deadline {
            return IssueReportError(.retryExpired)
        }
        return failure
    }

    package func canSubmit(at date: Date) -> Bool {
        guard !isSubmitting, !details.message.isEmpty, !canStartSeparateReport(at: date) else { return false }
        if let retryAt, date < retryAt { return false }
        return true
    }

    package func waitUntil(at date: Date) -> Date? {
        if let retryAt, retryAt > date { return retryAt }
        return nil
    }

    package func copyText() -> String {
        details.copyText(reportID: matchingAttempt?.id ?? draftID)
    }

    package func startSeparateReport(at date: Date = .now) {
        guard canStartSeparateReport(at: date) else { return }
        attempt = nil
        failure = nil
    }

    package func dismissSuccess() {
        submitted = false
    }

    package func submit(now: Date = .now) async {
        guard !Task.isCancelled, canSubmit(at: now) else { return }
        let details = details
        let previousAttempt = matchingAttempt
        let reportID = previousAttempt?.id ?? draftID
        do {
            try details.validate(reportID: reportID)
        } catch let error as IssueReportError {
            attempt = nil
            failure = error
            return
        } catch {
            attempt = nil
            failure = .unexpectedResponse
            return
        }

        let active = previousAttempt ?? Attempt(details: details, id: reportID,
                                                retryDeadline: now.addingTimeInterval(23 * 60 * 60))
        attempt = active
        if previousAttempt == nil { draftID = UUID() }
        isSubmitting = true
        failure = nil
        retryAt = nil
        defer { isSubmitting = false }

        do {
            try await client.submit(active.details, reportID: active.id, retryDeadline: active.retryDeadline)
            draft = IssueReportDraft()
            attempt = nil
            submitted = true
        } catch is CancellationError {
            failure = IssueReportError(.cancelled)
        } catch let error as IssueReportError {
            failure = error
            retryAt = error.retryAt
            switch error.reason {
            case .invalidForm, .rejectedReport, .unauthorized, .bodyTooLarge, .rateLimited, .duplicateReport:
                attempt = nil
            case .invalidChallenge, .credentialError:
                // A failed challenge or credential lookup leaves the outcome of an earlier POST unresolved.
                attempt = previousAttempt
            case .pending, .conflict, .deliveryFailed, .unavailable, .unexpectedResponse,
                 .offline, .network, .cancelled, .retryExpired:
                break
            }
        } catch {
            failure = .unexpectedResponse
        }
    }
}
