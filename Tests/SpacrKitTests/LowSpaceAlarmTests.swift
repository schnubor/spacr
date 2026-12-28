import Testing
@testable import SpacrKit

@Suite struct LowSpaceAlarmTests {
    /// The amounts of free space that lead to a warning, one after another.
    private func warnings(_ free: [Int64], limit: Int64 = 20, hasWarned: Bool = false) -> [Int64] {
        var alarm = LowSpaceAlarm(hasWarned: hasWarned)
        return free.filter { alarm.shouldWarn(free: $0, limit: limit) }
    }

    @Test func warnsOnceUntilThereIsClearlyEnoughAgain() {
        #expect(warnings([100, 19, 15]) == [19])
        // Just above the limit is not enough.
        #expect(warnings([19, 21, 18]) == [19])
        #expect(warnings([19, 22, 18]) == [19, 18])
    }

    @Test func remembersTheWarningAfterARestart() {
        #expect(warnings([5, 4], hasWarned: true).isEmpty)
    }

    @Test func theLimitItselfIsStillEnough() {
        #expect(warnings([20]).isEmpty)
    }
}
