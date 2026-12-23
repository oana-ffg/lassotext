import LassoUpdates
import Testing

@MainActor
struct UpdateInstallationGateTests {
    @Test func waitsUntilIdleThenInstallsOnce() {
        var idle = false
        var installations = 0
        let gate = UpdateInstallationGate { idle }

        gate.hold { installations += 1 }
        gate.installIfIdle()
        #expect(installations == 0, "An update must not interrupt a capture or an open window")

        idle = true
        gate.installIfIdle()
        gate.installIfIdle()
        #expect(installations == 1)
    }
}
