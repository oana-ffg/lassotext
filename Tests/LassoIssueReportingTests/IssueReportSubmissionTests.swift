import Foundation
@testable import LassoIssueReporting
import Synchronization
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
        let server = IntakeScript([
            .challenge("stale", expiry: .distantPast, dateHeader: "Tue, 14 Nov 2023 22:13:20 GMT"),
            .challenge("fresh"), .receipt(201),
        ])
        try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        let requests = await server.requests
        #expect(requests.map(\.httpMethod) == ["GET", "GET", "POST"])
        #expect(try requestJSON(requests[2])["challengeToken"] as? String == "fresh")
    }

    @Test(arguments: [-3_600, 3_600], [nil, "Tue, 14 Nov 2023 22:13:20 GMT"] as [String?])
    func skewedMacClockDoesNotExpireFreshServerChallenge(offset: Int, dateHeader: String?) async throws {
        let serverDate = Date(timeIntervalSince1970: 1_700_000_000)
        let localNow = serverDate.addingTimeInterval(Double(offset))
        let server = IntakeScript([
            .challenge("token", expiry: serverDate.addingTimeInterval(300), difficulty: 4,
                       dateHeader: dateHeader),
            .receipt(201),
        ])
        try await server.client(now: localNow).submit(details, reportID: id, retryDeadline: localNow.addingTimeInterval(900))
        #expect(await server.requests.map(\.httpMethod) == ["GET", "POST"])
    }

    @Test(arguments: [
        ("Tue, 14 Nov 2023 22:13:20 GMT", 299.0, false),
        ("Tue, 14 Nov 2023 22:13:20 GMT", 300.0, true),
        (nil, 269.0, false),
        (nil, 270.0, true),
    ] as [(String?, TimeInterval, Bool)])
    func challengeDeadlineUsesCappedServerTTLOrFallback(dateHeader: String?, elapsed: TimeInterval,
                                                        shouldRefresh: Bool) async throws {
        let serverDate = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = serverDate.addingTimeInterval(3_600)
        let clockReads = Mutex(0)
        let challenge = IntakeScript.Step.challenge("initial", expiry: serverDate.addingTimeInterval(600),
                                                    dateHeader: dateHeader)
        let server = IntakeScript(shouldRefresh
            ? [challenge, .challenge("replacement"), .receipt(201)]
            : [challenge, .receipt(201)])
        let client = server.client {
            clockReads.withLock { reads in
                reads += 1
                // Advance the clock after the retry check and challenge receipt.
                return reads <= 2 ? receivedAt : receivedAt.addingTimeInterval(elapsed)
            }
        }
        try await client.submit(details, reportID: id, retryDeadline: receivedAt.addingTimeInterval(900))
        let requests = await server.requests
        #expect(requests.map(\.httpMethod) == (shouldRefresh ? ["GET", "GET", "POST"] : ["GET", "POST"]))
        let post = try #require(requests.last)
        #expect(try requestJSON(post)["challengeToken"] as? String == (shouldRefresh ? "replacement" : "initial"))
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
            (400, "other", nil, nil, .unexpectedResponse, nil),
            (409, "report_pending", "7", 7, .pending, 7),
            (409, "report_id_conflict", nil, nil, .conflict, nil),
            (409, "other", nil, nil, .unexpectedResponse, nil),
            (413, "body_too_large", nil, nil, .bodyTooLarge, nil),
            (415, "unsupported_media_type", nil, nil, .rejectedReport, nil),
            (429, "rate_limited", "60", 60, .rateLimited, 60),
            (429, "duplicate_report", nil, 840, .duplicateReport, 840),
            (429, "other", nil, nil, .unexpectedResponse, nil),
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

    @Test(arguments: [nil, false] as [Bool?])
    func rejects200WithoutDuplicateReceipt(duplicate: Bool?) async {
        let server = IntakeScript([.challenge("token"), .receipt(200, duplicate: duplicate)])
        await #expect(throws: IssueReportError.unexpectedResponse) {
            try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        }
        #expect(await server.requests.count == 2)
    }

    @Test func declinesHTTPRedirectAndRejectsItsResponse() async throws {
        let server = IntakeScript([.challenge("token"), .redirect])
        await #expect(throws: IssueReportError.unexpectedResponse) {
            try await server.client().submit(details, reportID: id, retryDeadline: .distantFuture)
        }
        let requests = await server.requests
        try #require(requests.count == 2)
        let post = requests[1]
        let originalURL = try #require(post.url)
        let redirectURL = try #require(URL(string: "https://redirect.example.invalid/v1/reports"))
        let response = try #require(HTTPURLResponse(url: originalURL, statusCode: 307, httpVersion: nil,
                                                    headerFields: ["Location": redirectURL.absoluteString]))
        var redirected = post
        redirected.url = redirectURL
        let session = URLSession.shared
        let task = session.dataTask(with: post)
        defer { task.cancel() }
        let followed: URLRequest? = await withCheckedContinuation { continuation in
            DeclineRedirects().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                          newRequest: redirected) { continuation.resume(returning: $0) }
        }
        #expect(followed == nil)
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
        #expect(form.currentFailure(at: now)?.reason == .pending)
        #expect(form.waitUntil(at: now) == now.addingTimeInterval(7))
        #expect(!form.canSubmit(at: now.addingTimeInterval(23 * 60 * 60)))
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
        guard case .invalidForm = form.currentFailure(at: .now)?.reason else {
            Issue.record("Expected a form validation error")
            return
        }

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
        #expect(form.canStartSeparateReport(at: .now))
        await form.submit()
        #expect(await server.requests.count == 2)
        form.startSeparateReport()
        await form.submit()
        let requests = await server.requests
        try #require(requests.count == 4)
        #expect(try requestJSON(requests[1])["reportId"] as? String != requestJSON(requests[3])["reportId"] as? String)
    }

    @MainActor
    @Test func retryExpiryAllowsSeparatingAnUneditedDraft() async throws {
        let now = Date.now
        let expiresAt = now.addingTimeInterval(23 * 60 * 60)
        let server = IntakeScript([
            .challenge("first"), .network(.networkConnectionLost),
            .challenge("second"), .receipt(201),
        ])
        let form = IssueReportForm(appVersion: "1", os: "", client: server.client(now: now))
        form.draft.message = "My report"
        let draft = form.draft
        await form.submit(now: now)
        #expect(!form.canStartSeparateReport(at: expiresAt.addingTimeInterval(-1)))
        #expect(form.currentFailure(at: expiresAt)?.reason == .retryExpired)
        #expect(form.canStartSeparateReport(at: expiresAt))
        await form.submit(now: expiresAt)
        #expect(await server.requests.count == 2)

        form.startSeparateReport(at: expiresAt)
        #expect(form.draft == draft)
        #expect(form.canSubmit(at: expiresAt))
        await form.submit(now: expiresAt)
        let requests = await server.requests
        try #require(requests.count == 4)
        #expect(try requestJSON(requests[1])["reportId"] as? String != requestJSON(requests[3])["reportId"] as? String)
        #expect(form.submitted)
    }

    @MainActor
    @Test func definiteRejectionsClearTheAttemptAndKeepTheDraft() async throws {
        let now = Date.now
        let rejections: [(Int, String, IssueReportError.Reason)] = [
            (400, "invalid_report", .rejectedReport),
            (400, "invalid_json", .rejectedReport),
            (413, "body_too_large", .bodyTooLarge),
            (415, "unsupported_media_type", .rejectedReport),
            (429, "rate_limited", .rateLimited),
            (429, "duplicate_report", .duplicateReport),
        ]
        for (status, code, reason) in rejections {
            let server = IntakeScript([
                .challenge("first"), .failure(status, code, delay: status == 429 ? 60 : nil),
                .challenge("second"), .receipt(201),
            ])
            let form = IssueReportForm(appVersion: "1", os: "", client: server.client(now: now))
            form.draft.message = "My report"
            let draft = form.draft
            let initialCopy = form.copyText()
            await form.submit(now: now)
            #expect(form.currentFailure(at: now)?.reason == reason)
            #expect(form.draft == draft)
            #expect(form.submitLabel == "Send Report")
            #expect(form.copyText() != initialCopy)
            if status == 429 {
                #expect(!form.canSubmit(at: now))
                #expect(form.waitUntil(at: now) == now.addingTimeInterval(60))
            }
            await form.submit(now: now.addingTimeInterval(60))
            let requests = await server.requests
            try #require(requests.count == 4)
            #expect(try requestJSON(requests[1])["reportId"] as? String != requestJSON(requests[3])["reportId"] as? String)
            #expect(form.submitted)
        }
    }

    @MainActor
    @Test func prePOSTValidationClearsTheAttempt() async {
        let now = Date.now
        let server = IntakeScript([.challenge("first"), .network(.networkConnectionLost)])
        let form = IssueReportForm(appVersion: "1", os: "", client: server.client(now: now))
        form.draft.message = "My report"
        await form.submit(now: now)
        #expect(form.submitLabel == "Retry Report")
        form.draft.replyTo = "invalid"
        await form.submit(now: now)
        #expect(await server.requests.count == 2)
        form.draft.replyTo = ""
        #expect(form.submitLabel == "Send Report")
    }

    @MainActor
    @Test func rejectedChallengesKeepAnEarlierUnresolvedAttempt() async {
        let now = Date.now
        let server = IntakeScript([
            .challenge("first"), .network(.networkConnectionLost),
            .challenge("retry"), .failure(400, "invalid_challenge"),
            .challenge("refreshed"), .failure(400, "invalid_challenge"),
        ])
        let form = IssueReportForm(appVersion: "1", os: "", client: server.client(now: now))
        form.draft.message = "My report"
        let initialCopy = form.copyText()
        await form.submit(now: now)
        await form.submit(now: now)
        #expect(form.currentFailure(at: now)?.reason == .invalidChallenge)
        #expect(form.submitLabel == "Retry Report")
        #expect(form.copyText() == initialCopy)
    }

    @MainActor
    @Test func ambiguousResponsesKeepTheAttempt() async {
        let now = Date.now
        let failures: [(Int, String, IssueReportError.Reason)] = [
            (502, "delivery_failed", .deliveryFailed),
            (503, "service_unavailable", .unavailable),
            (400, "other", .unexpectedResponse),
        ]
        for (status, code, reason) in failures {
            let server = IntakeScript([.challenge("token"), .failure(status, code)])
            let form = IssueReportForm(appVersion: "1", os: "", client: server.client(now: now))
            form.draft.message = "My report"
            let initialCopy = form.copyText()
            await form.submit(now: now)
            #expect(form.currentFailure(at: now)?.reason == reason)
            #expect(form.submitLabel == "Retry Report")
            #expect(form.copyText() == initialCopy)
        }
    }

    @MainActor
    @Test func cancellationDuringPOSTPreservesReportIDForRetry() async throws {
        let postStarted = AsyncStream<Void>.makeStream()
        let server = IntakeScript([
            .challenge("first"), .waitForCancellation(postStarted.continuation),
            .challenge("retry"), .receipt(200, duplicate: true),
        ])
        let now = Date.now
        let form = IssueReportForm(appVersion: "1", os: "", client: server.client(now: now))
        form.draft.message = "My report"
        let task = Task {
            defer { postStarted.continuation.finish() }
            await form.submit(now: now)
        }
        var postEvents = postStarted.stream.makeAsyncIterator()
        #expect(await postEvents.next() != nil)
        task.cancel()
        await task.value

        #expect(form.currentFailure(at: now)?.reason == .cancelled)
        #expect(form.submitLabel == "Retry Report")
        await form.submit(now: now)
        let requests = await server.requests
        try #require(requests.count == 4)
        #expect(try requestJSON(requests[1])["reportId"] as? String == requestJSON(requests[3])["reportId"] as? String)
        #expect(form.submitted)
    }

    @Test func attachesOwnerBearerTokenOnlyToReportPostAndSurfacesUnauthorized() async throws {
        let server = IntakeScript([.challenge("tok"), .receipt(201)])
        let authed = server.client(ownerToken: { .present("lasso_owner_token\n") })
        let details = IssueReportDetails(appVersion: "1.0", os: "macOS 15", message: "Details")
        try await authed.submit(details, reportID: UUID(), retryDeadline: .now.addingTimeInterval(3600))
        let requests = await server.requests
        #expect(requests.count == 2)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer lasso_owner_token")

        let rejected = IntakeScript([.challenge("tok2"), .failure(401, "unauthorized")])
        let rejecting = rejected.client(ownerToken: { .present("revoked_token") })
        await #expect(throws: IssueReportError(.unauthorized)) {
            try await rejecting.submit(details, reportID: UUID(), retryDeadline: .now.addingTimeInterval(3600))
        }

        let credFailServer = IntakeScript([.challenge("tok3")])
        let credFailClient = credFailServer.client(ownerToken: { .failed })
        await #expect(throws: IssueReportError(.credentialError)) {
            try await credFailClient.submit(details, reportID: UUID(), retryDeadline: .now.addingTimeInterval(3600))
        }
        #expect(await credFailServer.requests.map(\.httpMethod) == ["GET"])
        #expect(IssueIntakeClient.validatedToken("invalid token") == nil)
    }

    @MainActor
    @Test func credentialErrorPreservesPreviousAttemptReportIDAfterUncertainFailure() async throws {
        let lookup = LockedState<OwnerTokenLookup>(.present("lasso_owner_token"))
        let server = IntakeScript([
            .challenge("c1"),
            .network(.timedOut),
            .challenge("c2"),
            .challenge("c3"),
            .receipt(201, duplicate: true),
        ])
        let form = IssueReportForm(
            appVersion: "1.0",
            os: "macOS 15",
            client: server.client(ownerToken: { lookup.value })
        )
        form.draft.message = "Keep same ID across credential error"
        await form.submit()
        #expect(!form.submitted)

        lookup.value = .failed
        await form.submit()
        #expect(!form.submitted)

        lookup.value = .present("lasso_owner_token")
        await form.submit()
        #expect(form.submitted)
        let posts = (await server.requests).filter { $0.httpMethod == "POST" }
        try #require(posts.count == 2)
        #expect(try requestJSON(posts[0])["reportId"] as? String == requestJSON(posts[1])["reportId"] as? String)
    }
}

private final class LockedState<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { storage = value }
    var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private func requestJSON(_ request: URLRequest) throws -> [String: Any] {
    let body = try #require(request.httpBody)
    return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
}

private actor IntakeScript {
    enum Step {
        case challenge(String, expiry: Date = .now.addingTimeInterval(60), difficulty: Int = 0, dateHeader: String? = nil)
        case receipt(Int, duplicate: Bool? = nil, wrongID: Bool = false)
        case failure(Int, String, header: String? = nil, delay: Int? = nil)
        case network(URLError.Code)
        case redirect
        case waitForCancellation(AsyncStream<Void>.Continuation)
    }

    private var steps: ArraySlice<Step>
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps[...] }

    nonisolated func client(
        now: Date = .now,
        ownerToken: @escaping @Sendable () async -> OwnerTokenLookup = { .absent }
    ) -> IssueIntakeClient {
        client(now: { now }, ownerToken: ownerToken)
    }

    nonisolated func client(
        now: @escaping @Sendable () -> Date,
        ownerToken: @escaping @Sendable () async -> OwnerTokenLookup = { .absent }
    ) -> IssueIntakeClient {
        IssueIntakeClient(transport: { try await self.respond($0) }, now: now, ownerToken: ownerToken)
    }

    private func respond(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let next = steps.popFirst()
        let step = try #require(next, "Unexpected network request")
        let status: Int
        var headers: [String: String] = [:]
        var json: [String: Any]
        switch step {
        case let .challenge(token, expiry, difficulty, dateHeader):
            status = 200
            headers["Date"] = dateHeader
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            json = ["token": token, "expiresAt": formatter.string(from: expiry), "difficulty": difficulty]
        case let .receipt(code, duplicate, wrongID):
            status = code
            let reportID = try #require(requestJSON(request)["reportId"] as? String)
            json = ["ok": true, "reportId": wrongID ? UUID().uuidString : reportID.uppercased()]
            json["duplicate"] = duplicate
        case let .failure(code, error, header, delay):
            status = code
            headers["Retry-After"] = header
            json = ["ok": false, "error": error, "message": "Test failure"]
            json["retryAfterSeconds"] = delay
        case let .network(code):
            throw URLError(code)
        case .redirect:
            status = 307
            headers["Location"] = "https://redirect.example.invalid/v1/reports"
            json = [:]
        case let .waitForCancellation(started):
            started.yield(())
            try await Task.sleep(for: .seconds(5))
            throw URLError(.timedOut)
        }
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        return (try JSONSerialization.data(withJSONObject: json), response)
    }
}
