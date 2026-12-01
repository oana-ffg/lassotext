import CryptoKit
import Foundation

enum IssueProofOfWork {
    static func solve(token: String, difficulty: Int, deadline: Date,
                      now: @escaping @Sendable () -> Date) async throws -> String {
        guard (0...24).contains(difficulty) else { throw IssueReportError.unexpectedResponse }
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            var prefix = SHA256()
            prefix.update(data: Data((token + ":").utf8))
            var candidate: UInt64 = 0

            while true {
                if candidate.isMultiple(of: 1_024) {
                    try Task.checkCancellation()
                    guard now() < deadline else { throw IssueReportError.invalidChallenge }
                }
                let nonce = String(candidate)
                if difficulty == 0 { return nonce }
                var hash = prefix
                hash.update(data: Data(nonce.utf8))
                if matches(hash.finalize(), difficulty: difficulty) {
                    try Task.checkCancellation()
                    guard now() < deadline else { throw IssueReportError.invalidChallenge }
                    return nonce
                }
                candidate += 1
            }
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    static func matches(_ digest: some Sequence<UInt8>, difficulty: Int) -> Bool {
        var remaining = difficulty
        if remaining == 0 { return true }
        for byte in digest {
            let bits = min(remaining, 8)
            guard byte >> (8 - bits) == 0 else { return false }
            remaining -= bits
            if remaining == 0 { return true }
        }
        return false
    }
}
