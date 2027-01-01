import XCTest
@testable import ModeCore

final class DepartureTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_800_000_000)
    private let environment = "00000000-0000-4000-8000-000000000001"

    private func entry() throws -> ThreadEntry {
        ThreadEntry(try XCTUnwrap(Recipient("t3-thread://v2/\(environment)/mcp:launch:ab123")))
    }

    func testNoticeSurvivesRestartAndAllowsPause() throws {
        var thread = try entry()
        thread.markDelivered(.resume)
        XCTAssertTrue(thread.acceptsDeparture(cancelling: false, environment: environment))
        thread.recordDeparture(.prepare(deadline))
        let data = try JSONEncoder().encode(thread)
        thread = try JSONDecoder().decode(ThreadEntry.self, from: data)
        XCTAssertEqual(thread.departureDeadline, deadline)
        XCTAssertEqual(thread.lastDeliveryKind, .resume)
        XCTAssertFalse(thread.acceptsDeparture(cancelling: false, environment: environment))
        XCTAssertTrue(thread.acceptsDeparture(cancelling: true, environment: environment))
        XCTAssertTrue(thread.needs(.pause))
        XCTAssertFalse(thread.needs(.resume))
        thread.markDelivered(.pause)
        XCTAssertNil(thread.departureDeadline)
        XCTAssertFalse(thread.acceptsDeparture(cancelling: false, environment: environment))
        XCTAssertTrue(thread.needs(.resume))
    }

    func testCancellationAndGuards() throws {
        var thread = try entry()
        XCTAssertFalse(thread.acceptsDeparture(cancelling: true, environment: environment))
        XCTAssertFalse(thread.acceptsDeparture(cancelling: false, environment: "other"))
        thread.recordDeparture(.prepare(deadline))
        thread.selected = false
        XCTAssertFalse(thread.acceptsDeparture(cancelling: true, environment: environment))
        thread.selected = true
        thread.markUncertain()
        XCTAssertFalse(thread.acceptsDeparture(cancelling: true, environment: environment))
        thread.resetDeliveryState()
        XCTAssertNil(thread.departureDeadline)
        XCTAssertTrue(thread.needs(.resume))
        XCTAssertTrue(thread.acceptsDeparture(cancelling: false, environment: environment))
        thread.recordDeparture(.prepare(deadline))
        thread.recordDeparture(.cancel(deadline))
        XCTAssertNil(thread.departureDeadline)
        XCTAssertNil(thread.lastDeliveryKind)
        XCTAssertTrue(thread.needs(.resume))
        let message = Departure.prepare(deadline).message
        for phrase in [
            "the Mac that sent this message",
            "Stop assigning new work to that Mac now",
            "until explicit Resume or cancellation",
            "Mac work is safe to pause",
            "Acknowledgement only dismisses the notice",
            "never claim readiness",
            "Keep existing approvals and limits",
        ] {
            XCTAssertTrue(message.contains(phrase), phrase)
        }
        XCTAssertTrue(Departure.cancel(deadline).message.contains("cancelled"))
    }

    func testResetNoticeWithoutPriorMode() throws {
        var thread = try entry()
        thread.recordDeparture(.prepare(deadline))
        thread.resetDeliveryState()
        XCTAssertNil(thread.departureLabel)
        XCTAssertTrue(thread.needs(.resume))
        XCTAssertTrue(thread.acceptsDeparture(cancelling: false, environment: environment))
    }
}
