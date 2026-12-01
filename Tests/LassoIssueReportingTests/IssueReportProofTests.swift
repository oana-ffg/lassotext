import CryptoKit
import Foundation
@testable import LassoIssueReporting
import Synchronization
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
        let now = Date(timeIntervalSince1970: 0)
        let deadline = now.addingTimeInterval(30)
        let initial = try await IssueProofOfWork.solve(token: token, difficulty: 0, deadline: deadline, now: { now })
        #expect(initial == "0")
        for difficulty in [8, 12] {
            let nonce = try await IssueProofOfWork.solve(token: token, difficulty: difficulty,
                                                         deadline: deadline, now: { now })
            let hash = Array(SHA256.hash(data: Data("\(token):\(nonce)".utf8)))
            #expect(nonce.utf8.allSatisfy { (32...126).contains($0) })
            #expect(hash[0] == 0)
            if difficulty == 12 { #expect(hash[1] < 16) }
        }
    }

    @Test func stopsWhenCancelledOrExpired() async {
        let now = Date(timeIntervalSince1970: 0)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await IssueProofOfWork.solve(token: "cancelled", difficulty: 24,
                                                     deadline: .distantFuture, now: { now })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: IssueReportError.invalidChallenge) {
            try await IssueProofOfWork.solve(token: "expired", difficulty: 0, deadline: now, now: { now })
        }
        await #expect(throws: IssueReportError.unexpectedResponse) {
            try await IssueProofOfWork.solve(token: "invalid", difficulty: 25, deadline: .distantFuture, now: { now })
        }
    }

    @Test func cancellationStopsAnInProgressSolve() async {
        let checkpoint = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let clockReads = Mutex(0)
        let task = Task {
            defer { checkpoint.continuation.finish() }
            // This token has no 24-bit match in the first 1,024 candidates.
            return try await IssueProofOfWork.solve(token: "cancelled-during-solve", difficulty: 24,
                                                     deadline: .distantFuture) {
                let count = clockReads.withLock { reads in
                    reads += 1
                    return reads
                }
                if count == 2 {
                    checkpoint.continuation.yield(())
                    if resume.wait(timeout: .now() + 5) == .timedOut { return .distantFuture }
                }
                return count <= 2 ? .distantPast : .distantFuture
            }
        }
        var checkpoints = checkpoint.stream.makeAsyncIterator()
        #expect(await checkpoints.next() != nil)
        task.cancel()
        resume.signal()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
