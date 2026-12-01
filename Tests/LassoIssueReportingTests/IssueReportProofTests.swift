import CryptoKit
import Foundation
@testable import LassoIssueReporting
import Testing

struct IssueReportProofTests {
    @Test func countsLeadingBitsFromMostSignificantEnd() {
        #expect(IssueProofOfWork.matches([0xff], difficulty: 0))
        #expect(IssueProofOfWork.matches([0x00, 0xff], difficulty: 8))
        #expect(!IssueProofOfWork.matches([0x01, 0x00], difficulty: 8))
        #expect(IssueProofOfWork.matches([0x00, 0x0f], difficulty: 12))
        #expect(!IssueProofOfWork.matches([0x00, 0x10], difficulty: 12))
        #expect(IssueProofOfWork.matches([0, 0, 0, 255], difficulty: 24))
        #expect(!IssueProofOfWork.matches([0, 0, 1, 0], difficulty: 24))
    }

    @Test func computesNonceFromExactUTF8Input() async throws {
        let token = "unit-test.challenge"
        let expiresAt = Date.now.addingTimeInterval(30)
        let initial = try await IssueProofOfWork.solve(token: token, difficulty: 0, expiresAt: expiresAt)
        #expect(initial == "0")
        for difficulty in [8, 12] {
            let nonce = try await IssueProofOfWork.solve(token: token, difficulty: difficulty, expiresAt: expiresAt)
            let hash = Array(SHA256.hash(data: Data("\(token):\(nonce)".utf8)))
            #expect(nonce.utf8.allSatisfy { (32...126).contains($0) })
            #expect(hash[0] == 0)
            if difficulty == 12 { #expect(hash[1] < 16) }
        }
    }

    @Test func stopsWhenCancelledOrExpired() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await IssueProofOfWork.solve(token: "cancelled", difficulty: 24,
                                                     expiresAt: .now.addingTimeInterval(30))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: IssueReportError.invalidChallenge) {
            try await IssueProofOfWork.solve(token: "expired", difficulty: 0, expiresAt: .distantPast)
        }
        await #expect(throws: IssueReportError.unexpectedResponse) {
            try await IssueProofOfWork.solve(token: "invalid", difficulty: 25, expiresAt: .distantFuture)
        }
    }
}
