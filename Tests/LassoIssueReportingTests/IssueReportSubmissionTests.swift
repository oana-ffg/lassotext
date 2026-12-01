import Foundation
@testable import LassoIssueReporting
import Testing

struct IssueReportSubmissionTests {
    private let details = IssueReportDetails(appVersion: "1.2.3", os: "macOS 15.1", message: "Bad shortcut")
    private let id = UUID()

    @Test func refreshesRejectedChallengeOnceAndAcceptsDuplicateReceipt() async throws {
        let server = IntakeScript([
            .challenge("first"), .failure(400, "invalid_challenge"),
            .challenge("second"), .receipt(200, duplicate: true),
        ])
        try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)

        let requests = await server.requests
        #expect(requests.map { $0.url?.path } == ["/v1/challenge", "/v1/reports", "/v1/challenge", "/v1/reports"])
        #expect(requests.map(\.httpMethod) == ["GET", "POST", "GET", "POST"])
        #expect(requests.allSatisfy { $0.url?.host == "issue-intake.firefungames.workers.dev" })
        for (index, token) in [(1, "first"), (3, "second")] {
            #expect(requests[index].value(forHTTPHeaderField: "Content-Type") == "application/json")
            let json = try requestJSON(requests[index])
            #expect(json["challengeToken"] as? String == token)
            #expect(json["challengeNonce"] as? String == "0")
            #expect(json["reportId"] as? String == id.uuidString.lowercased())
            #expect(json["message"] as? String == details.message)
        }
    }

    @Test func repeatedInvalidChallengeStopsAfterOneAutomaticRetry() async {
        let server = IntakeScript([
            .challenge("first"), .failure(400, "invalid_challenge"),
            .challenge("second"), .failure(400, "invalid_challenge"),
        ])
        await #expect(throws: IssueReportError.invalidChallenge) {
            try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        }
        #expect(await server.requests.count == 4)
    }

    @Test func expiresBeforePOSTAndUsesFreshChallenge() async throws {
        let server = IntakeScript([.challenge("stale", expiry: .distantPast), .challenge("fresh"), .receipt(201)])
        try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        let requests = await server.requests
        #expect(requests.map(\.httpMethod) == ["GET", "GET", "POST"])
        #expect(try requestJSON(requests[2])["challengeToken"] as? String == "fresh")
    }

    @Test func rejectsInvalidChallengeResponseWithoutPosting() async {
        let server = IntakeScript([.challenge("invalid", difficulty: 25)])
        await #expect(throws: IssueReportError.unexpectedResponse) {
            try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        }
        #expect(await server.requests.count == 1)
    }

    @Test func stopsBeforeNetworkWhenRetryWindowHasClosed() async {
        let server = IntakeScript([])
        await #expect(throws: IssueReportError(.retryExpired)) {
            try await server.client().submit(details, reportID: id, retryDeadline: .distantPast)
        }
        #expect(await server.requests.isEmpty)
    }

    @Test func mapsFailuresAndRetryDelaysWithoutPostingAgain() async {
        let now = Date.now
        let cases: [(Int, String, String?, Int?, IssueReportError.Reason, Int?)] = [
            (400, "invalid_report", nil, nil, .rejectedReport, nil),
            (400, "invalid_json", nil, nil, .rejectedReport, nil),
            (409, "report_pending", "7", 7, .pending, 7),
            (409, "report_id_conflict", nil, nil, .conflict, nil),
            (413, "body_too_large", nil, nil, .bodyTooLarge, nil),
            (415, "unsupported_media_type", nil, nil, .unexpectedResponse, nil),
            (429, "rate_limited", "60", 60, .rateLimited, 60),
            (429, "duplicate_report", nil, 840, .duplicateReport, 840),
            (502, "delivery_failed", nil, nil, .deliveryFailed, 30),
            (503, "service_unavailable", nil, nil, .unavailable, nil),
        ]
        for (status, code, header, responseDelay, reason, expectedDelay) in cases {
            let server = IntakeScript([.challenge("token"), .failure(status, code, header: header, delay: responseDelay)])
            let expected = IssueReportError(reason, retryAt: expectedDelay.map { now.addingTimeInterval(Double($0)) })
            await #expect(throws: expected) {
                try await server.client(now: now).submit(details, reportID: id, retryDeadline: .distantFuture)
            }
            #expect(await server.requests.count == 2)
        }
    }

    @Test func appliesRetryAfterFromRateLimitedChallengeRequest() async {
        let now = Date(timeIntervalSince1970: 0)
        let server = IntakeScript([.failure(429, "rate_limited", header: "Thu, 01 Jan 1970 00:01:00 GMT")])
        await #expect(throws: IssueReportError(.rateLimited, retryAt: now.addingTimeInterval(60))) {
            try await server.client(now: now).submit(details, reportID: id, retryDeadline: .distantFuture)
        }
        #expect(await server.requests.count == 1)
    }

    @Test func mapsConnectionErrorsAndRejectsMismatchedSuccessReceipts() async {
        for (code, reason) in [(URLError.notConnectedToInternet, IssueReportError.Reason.offline), (.timedOut, .network)] {
            let server = IntakeScript([.challenge("token"), .network(code)])
            await #expect(throws: IssueReportError(reason)) {
                try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
            }
            #expect(await server.requests.count == 2)
        }
        let server = IntakeScript([.challenge("token"), .receipt(201, wrongID: true)])
        await #expect(throws: IssueReportError.unexpectedResponse) {
            try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        }
    }

    @MainActor
    @Test func formPreservesDraftAndWaitsForManualRetryWithSameID() async throws {
        let now = Date.now
        let server = IntakeScript([
            .challenge("first"), .failure(409, "report_pending", header: "7"),
            .challenge("retry"), .receipt(201),
        ])
        let form = IssueReportForm(appVersion: "1.2.3", os: "macOS 15.1", client: server.client(now: now))
        #expect(form.draft.diagnostics == nil)
        form.draft.message = "My report"
        form.draft.replyTo = "contact@example.com"
        let initialCopy = form.copyText()
        await form.submit(now: now)

        #expect(form.draft.message == "My report")
        #expect(form.draft.replyTo == "contact@example.com")
        #expect(form.copyText() == initialCopy)
        #expect(form.failureMessage(at: now) == IssueReportError(.pending).message)
        #expect(form.waitUntil(at: now) == now.addingTimeInterval(7))
        #expect(!form.canSubmit(at: now.addingTimeInterval(23 * 60 * 60)))
        #expect(form.failureMessage(at: now.addingTimeInterval(23 * 60 * 60)) == IssueReportError(.retryExpired).message)
        await form.submit(now: now.addingTimeInterval(6))
        #expect(await server.requests.count == 2)

        await form.submit(now: now.addingTimeInterval(7))
        let requests = await server.requests
        try #require(requests.count == 4)
        let first = try requestJSON(requests[1])
        let retry = try requestJSON(requests[3])
        #expect(first["reportId"] as? String == retry["reportId"] as? String)
        #expect(first["replyTo"] as? String == retry["replyTo"] as? String)
        #expect(form.submitted)
        #expect(form.draft == IssueReportDraft())
    }

    @MainActor
    @Test func formValidatesBeforeNetworkAndUsesNewIDForEditedDetails() async throws {
        let server = IntakeScript([
            .challenge("first"), .network(.networkConnectionLost),
            .challenge("new"), .receipt(201),
        ])
        let form = IssueReportForm(appVersion: "1", os: "", client: server.client())
        form.draft.message = "My report"
        form.draft.replyTo = "invalid"
        await form.submit()
        #expect(await server.requests.isEmpty)
        #expect(form.failureMessage(at: .now)?.contains("email address") == true)

        form.draft.replyTo = ""
        let originalCopy = form.copyText()
        await form.submit()
        #expect(form.copyText() == originalCopy)
        form.draft.message = "Edited report"
        #expect(form.submitLabel == "Send Separate Report")
        form.draft.message = "My report"
        #expect(form.copyText() == originalCopy)
        form.draft.message = "Edited report"
        await form.submit()
        let requests = await server.requests
        try #require(requests.count == 4)
        #expect(try requestJSON(requests[1])["reportId"] as? String != requestJSON(requests[3])["reportId"] as? String)
    }

    @MainActor
    @Test func conflictRequiresExplicitlyStartingASeparateReport() async throws {
        let server = IntakeScript([
            .challenge("first"), .failure(409, "report_id_conflict"),
            .challenge("second"), .receipt(201),
        ])
        let form = IssueReportForm(appVersion: "1", os: "", client: server.client())
        form.draft.message = "My report"
        await form.submit()
        #expect(form.canStartSeparateReport)
        await form.submit()
        #expect(await server.requests.count == 2)
        form.startSeparateReport()
        await form.submit()
        let requests = await server.requests
        try #require(requests.count == 4)
        #expect(try requestJSON(requests[1])["reportId"] as? String != requestJSON(requests[3])["reportId"] as? String)
    }
}

private func requestJSON(_ request: URLRequest) throws -> [String: Any] {
    let body = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
}

private actor IntakeScript {
    enum Step {
        case challenge(String, expiry: Date = .now.addingTimeInterval(60), difficulty: Int = 0)
        case receipt(Int, duplicate: Bool = false, wrongID: Bool = false)
        case failure(Int, String, header: String? = nil, delay: Int? = nil)
        case network(URLError.Code)
    }

    private var steps: ArraySlice<Step>
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps[...] }

    nonisolated func client(now: Date = .now) -> IssueIntakeClient {
        IssueIntakeClient(transport: { try await self.respond($0) }, now: { now })
    }

    private func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let next = steps.popFirst()
        let step = try #require(next, "Unexpected network request")
        let status: Int
        var headers: [String: String] = [:]
        var json: [String: Any]
        switch step {
        case let .challenge(token, expiry, difficulty):
            status = 200
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            json = ["token": token, "expiresAt": formatter.string(from: expiry), "difficulty": difficulty]
        case let .receipt(code, duplicate, wrongID):
            status = code
            let reportID = try #require(requestJSON(request)["reportId"] as? String)
            json = ["ok": true, "reportId": wrongID ? UUID().uuidString : reportID.uppercased()]
            if duplicate { json["duplicate"] = true }
        case let .failure(code, error, header, delay):
            status = code
            headers["Retry-After"] = header
            json = ["ok": false, "error": error, "message": "Test failure"]
            json["retryAfterSeconds"] = delay
        case let .network(code):
            throw URLError(code)
        }
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        return (try JSONSerialization.data(withJSONObject: json), response)
    }
}
