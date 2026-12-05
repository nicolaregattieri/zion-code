import XCTest
@testable import Zion

@MainActor
final class DebouncerTests: XCTestCase {

    func testScheduleFiresAfterInterval() async throws {
        let debouncer = Debouncer(interval: 50_000_000) // 50ms
        var fired = 0
        debouncer.schedule { fired += 1 }

        XCTAssertEqual(fired, 0, "Debouncer must not fire synchronously")

        // Poll instead of one fixed sleep: a stalled CI runner can delay the
        // fire well past the interval without the debouncer being wrong.
        try await waitUntil { fired >= 1 }
        XCTAssertEqual(fired, 1, "Debouncer must fire once after interval")
    }

    func testRescheduleCancelsPrior() async throws {
        // Wide interval vs. the 20ms gap so a slow CI runner can't let the
        // first closure fire before the reschedule.
        let debouncer = Debouncer(interval: 500_000_000) // 500ms
        var fired = 0
        debouncer.schedule { fired += 1 }
        try await Task.sleep(nanoseconds: 20_000_000)
        debouncer.schedule { fired += 1 } // reschedules — prior should cancel
        try await Task.sleep(nanoseconds: 1_000_000_000)

        XCTAssertEqual(fired, 1, "Only the latest scheduled closure should fire")
    }

    func testCancelPreventsFire() async throws {
        let debouncer = Debouncer(interval: 50_000_000)
        var fired = 0
        debouncer.schedule { fired += 1 }
        debouncer.cancel()
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(fired, 0, "Cancelled debouncer must not fire")
    }

    func testZeroIntervalStillYields() async throws {
        let debouncer = Debouncer(interval: 0)
        var fired = 0
        debouncer.schedule { fired += 1 }

        XCTAssertEqual(fired, 0, "Even interval 0 yields to the run loop")

        try await waitUntil { fired >= 1 }
        XCTAssertEqual(fired, 1)
    }

    func testDeinitCancelsPending() async throws {
        var fired = 0
        do {
            let debouncer = Debouncer(interval: 200_000_000)
            debouncer.schedule { fired += 1 }
        } // out of scope — deinit
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(fired, 0, "Deinit must cancel the pending work")
    }

    /// Polls `condition` every 10ms for up to 5s (main actor, like the tests).
    private func waitUntil(_ condition: () -> Bool) async throws {
        var waited: UInt64 = 0
        while !condition() && waited < 5_000_000_000 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waited += 10_000_000
        }
    }
}
