import Foundation
import Security

enum OwnerTokenLookup: Sendable, Equatable {
    case absent
    case present(String)
    case failed
}

struct IssueReportError: Error, Equatable {
    enum Reason: Equatable {
        case invalidForm(String)
        case invalidChallenge
        case rejectedReport
        case unauthorized
        case credentialError
        case pending
        case conflict
        case bodyTooLarge
        case rateLimited
        case duplicateReport
        case deliveryFailed
        case unavailable
        case unexpectedResponse
        case offline
        case network
        case cancelled
        case retryExpired
    }

    let reason: Reason
    let retryAt: Date?

    init(_ reason: Reason, retryAt: Date? = nil) {
        self.reason = reason
        self.retryAt = retryAt
    }

    static let invalidChallenge = Self(.invalidChallenge)
    static let bodyTooLarge = Self(.bodyTooLarge)
    static let unexpectedResponse = Self(.unexpectedResponse)

    static func invalidForm(_ message: String) -> Self { Self(.invalidForm(message)) }

    var message: String {
        switch reason {
        case .invalidForm(let message): message
        case .invalidChallenge: "The submission challenge expired or was rejected. Please try again."
        case .rejectedReport: "The service couldn’t accept this report. Review the fields and try again."
        case .unauthorized: "The local reporter token was rejected by the reporting service."
        case .credentialError: "Could not read the local reporter token from macOS Keychain."
        case .pending: "Your report is still being delivered. You can check again after the wait."
        case .conflict: "This report ID is already in use with different details. You can copy this draft or start a separate report."
        case .bodyTooLarge: "This report is too large to send. Shorten the description or turn off diagnostic logs."
        case .rateLimited: "Too many reports or attempts. Please wait before trying again."
        case .duplicateReport: "An identical report was recently submitted or is still being delivered."
        case .deliveryFailed: "The service couldn’t deliver your report. Please try again after the wait."
        case .unavailable: "Issue reporting is temporarily unavailable. Please try again later."
        case .unexpectedResponse: "The service returned an unexpected response. Please try again later."
        case .offline: "You’re offline. Reconnect and try again, or copy your report."
        case .network: "Couldn’t reach the reporting service. Check your connection and try again."
        case .cancelled: "Submission stopped. If delivery had already started, retrying will check the same report."
        case .retryExpired: "The previous delivery outcome is unknown. The retry window has ended. You can copy this draft or start a separate report."
        }
    }
}

struct IssueIntakeClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias OwnerTokenProvider = @Sendable () async -> OwnerTokenLookup

    private static let baseURL = URL(string: "https://issue-intake.firefungames.workers.dev")!
    private static let ownerTokenService = "com.firefungames.issue-intake"
    private static let ownerTokenAccount = "owner-token"
    private let transport: Transport
    private let now: @Sendable () -> Date
    private let ownerToken: OwnerTokenProvider

    init() {
        self.transport = Self.send
        self.now = { .now }
        self.ownerToken = Self.readOwnerToken
    }

    init(transport: @escaping Transport, now: @escaping @Sendable () -> Date = { .now },
         ownerToken: @escaping OwnerTokenProvider = { .absent }) {
        self.transport = transport
        self.now = now
        self.ownerToken = ownerToken
    }

    func submit(_ details: IssueReportDetails, reportID: UUID, retryDeadline: Date) async throws {
        var refreshedExpiredChallenge = false
        var retriedRejectedChallenge = false

        while true {
            try checkRetryDeadline(retryDeadline)
            let (challenge, deadline) = try await requestChallenge()
            let body: Data
            do {
                let nonce = try await IssueProofOfWork.solve(token: challenge.token, difficulty: challenge.difficulty,
                                                            deadline: min(deadline, retryDeadline), now: now)
                body = try details.encode(reportID: reportID, token: challenge.token, nonce: nonce)
                try checkRetryDeadline(retryDeadline)
                guard now() < deadline else { throw IssueReportError.invalidChallenge }
            } catch let error as IssueReportError where error == .invalidChallenge {
                try checkRetryDeadline(retryDeadline)
                guard !refreshedExpiredChallenge else { throw error }
                refreshedExpiredChallenge = true
                continue
            }

            var request = URLRequest(url: Self.baseURL.appending(path: "v1/reports"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if request.url?.scheme == "https",
               request.url?.host == Self.baseURL.host {
                switch await ownerToken() {
                case .absent:
                    break
                case .present(let raw):
                    guard let token = Self.validatedToken(raw) else { throw IssueReportError(.credentialError) }
                    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                case .failed:
                    throw IssueReportError(.credentialError)
                }
            }
            request.httpBody = body
            let (data, response) = try await perform(request)
            if response.statusCode == 201 || response.statusCode == 200 {
                guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                      receipt.ok, receipt.reportId == reportID,
                      response.statusCode == 201 || receipt.duplicate == true
                else { throw IssueReportError.unexpectedResponse }
                return
            }

            let failure = responseError(data, response)
            if failure == .invalidChallenge, !retriedRejectedChallenge {
                retriedRejectedChallenge = true
                continue
            }
            throw failure
        }
    }

    private func requestChallenge() async throws -> (Challenge, deadline: Date) {
        let request = URLRequest(url: Self.baseURL.appending(path: "v1/challenge"))
        let (data, response) = try await perform(request)
        let receivedAt = now()
        guard response.statusCode == 200 else { throw responseError(data, response) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let field = try decoder.singleValueContainer()
            let value = try field.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(value) { return date }
            throw DecodingError.dataCorruptedError(in: field, debugDescription: "Expected an ISO 8601 date.")
        }
        guard let challenge = try? decoder.decode(Challenge.self, from: data),
              !challenge.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (0...24).contains(challenge.difficulty)
        else { throw IssueReportError.unexpectedResponse }
        let remaining = httpDate(response.value(forHTTPHeaderField: "Date")).map {
            min(max(0, challenge.expiresAt.timeIntervalSince($0)), 300)
        } ?? 270
        return (challenge, receivedAt.addingTimeInterval(remaining))
    }

    private func checkRetryDeadline(_ deadline: Date) throws {
        guard now() < deadline else { throw IssueReportError(.retryExpired) }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        do {
            return try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
            throw IssueReportError(error.code == .notConnectedToInternet ? .offline : .network)
        } catch let error as IssueReportError {
            throw error
        } catch {
            throw IssueReportError(.network)
        }
    }

    private func responseError(_ data: Data, _ response: HTTPURLResponse) -> IssueReportError {
        let failure = try? JSONDecoder().decode(Failure.self, from: data)
        let reason: IssueReportError.Reason
        switch (response.statusCode, failure?.error) {
        case (400, "invalid_challenge"): reason = .invalidChallenge
        case (400, "invalid_report"), (400, "invalid_json"), (415, _): reason = .rejectedReport
        case (401, _): reason = .unauthorized
        case (409, "report_pending"): reason = .pending
        case (409, "report_id_conflict"): reason = .conflict
        case (413, _): reason = .bodyTooLarge
        case (429, "duplicate_report"): reason = .duplicateReport
        case (429, "rate_limited"): reason = .rateLimited
        case (502, _): reason = .deliveryFailed
        case (503, _): reason = .unavailable
        default: reason = .unexpectedResponse
        }

        let receivedAt = now()
        let retryAt = retryDate(response.value(forHTTPHeaderField: "Retry-After"), receivedAt: receivedAt)
            ?? failure?.retryAfterSeconds.flatMap { $0 >= 0 ? receivedAt.addingTimeInterval(Double($0)) : nil }
            ?? (reason == .deliveryFailed ? receivedAt.addingTimeInterval(30) : nil)
        return IssueReportError(reason, retryAt: retryAt)
    }

    private func retryDate(_ header: String?, receivedAt: Date) -> Date? {
        guard let value = header?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Int(value), seconds >= 0 {
            return receivedAt.addingTimeInterval(Double(seconds))
        }
        return httpDate(value)
    }

    private func httpDate(_ header: String?) -> Date? {
        guard let header else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: header)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: DeclineRedirects(), delegateQueue: nil)
    }()

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw IssueReportError.unexpectedResponse }
        return (data, response)
    }

    static func validatedToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else { return nil }
        return trimmed
    }

    private static func readOwnerToken() async -> OwnerTokenLookup {
        await Task.detached(priority: .utility) { readOwnerTokenSync() }.value
    }

    private static func readOwnerTokenSync() -> OwnerTokenLookup {
        let existsQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ownerTokenService,
            kSecAttrAccount as String: ownerTokenAccount,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var attrOut: CFTypeRef?
        let existsStatus = SecItemCopyMatching(existsQuery as CFDictionary, &attrOut)
        if existsStatus == errSecItemNotFound { return .absent }
        guard existsStatus == errSecSuccess else { return .failed }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", ownerTokenService, "-a", ownerTokenAccount, "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return .failed }
        if done.wait(timeout: .now() + .seconds(3)) == .timedOut {
            process.terminate()
            return .failed
        }
        if process.terminationStatus == 44 { return .absent }
        guard process.terminationStatus == 0,
              let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8),
              let token = validatedToken(text) else {
            return .failed
        }
        return .present(token)
    }

    private struct Challenge: Decodable {
        let token: String
        let difficulty: Int
        let expiresAt: Date
    }

    private struct Receipt: Decodable {
        let ok: Bool
        let reportId: UUID
        let duplicate: Bool?
    }

    private struct Failure: Decodable {
        let error: String
        let retryAfterSeconds: Int?
    }
}

final class DeclineRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
