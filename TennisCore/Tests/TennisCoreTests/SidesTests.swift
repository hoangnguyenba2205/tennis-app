import XCTest
@testable import TennisCore

final class SidesTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    func rallies(_ list: [[UUID: Int]]) -> [SideFinder.RallyInfo] {
        list.enumerated().map { .init(start: Double($0.offset) * 20, end: Double($0.offset) * 20 + 10, players: $0.element) }
    }

    func testNothingUntilAsked() { XCTAssertEqual(SideFinder.isNear(rallies([[a: 2], [b: 1]]), marks: []), [nil, nil]) }

    func testFollowsThePersonAcrossEnds() {
        let r = rallies([[a: 2], [a: 1], [:], [b: 3], [:], [b: 1, a: 1], [b: 2], [a: 2]])
        let v = SideFinder.isNear(r, marks: [SideMark(time: 4, isNear: true)])
        XCTAssertEqual(v.map { $0! }[0...4], [true, true, true, false, false])
        XCTAssertEqual(v[6], false); XCTAssertEqual(v[7], true)
        XCTAssertEqual(SideFinder.isNear(r, marks: [SideMark(time: 64, isNear: true)])[0], false)
    }

    func testDoublesPartnersStayTogether() {
        let r = rallies([[a: 2, b: 1], [b: 3], [a: 1, b: 1], [c: 2, d: 1], [d: 2], [c: 1, d: 2], [a: 1]])
        XCTAssertEqual(SideFinder.isNear(r, marks: [SideMark(time: 0, isNear: true)]), [true, true, true, false, false, false, true])
    }

    /// Không nhận ra ai thì giữ như pha gần nhất đã biết; sửa một pha thì pha sau theo pha đó.
    func testUnknownPeopleFollowTheNearestMark() {
        let r = rallies([[:], [:], [:], [:]])
        XCTAssertEqual(SideFinder.isNear(r, marks: [SideMark(time: 5, isNear: true), SideMark(time: 65, isNear: false)]), [true, true, false, false])
        XCTAssertEqual(SideFinder.isNear(r, marks: [SideMark(time: 900, isNear: true)]), [nil, nil, nil, nil])
    }
}
