import XCTest
@testable import TennisCore

final class SidesTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    func rallies(_ list: [[UUID: Int]]) -> [SideFinder.RallyInfo] {
        list.enumerated().map { .init(start: Double($0.offset) * 20, end: Double($0.offset) * 20 + 10, players: $0.element) }
    }

    func near(_ r: [SideFinder.RallyInfo], _ m: [SideMark]) -> [Bool?] { SideFinder.sides(r, marks: m).map { $0?.isNear } }
    func sure(_ r: [SideFinder.RallyInfo], _ m: [SideMark]) -> [Bool?] { SideFinder.sides(r, marks: m).map { $0?.isSure } }

    func testNothingUntilAsked() { XCTAssertEqual(near(rallies([[a: 2], [b: 1]]), []), [nil, nil]) }

    func testFollowsThePersonAcrossEnds() {
        let r = rallies([[a: 2], [a: 1], [:], [b: 3], [:], [b: 1, a: 1], [b: 2], [a: 2]])
        let v = near(r, [SideMark(time: 4, isNear: true)])
        XCTAssertEqual(v.map { $0! }[0...4], [true, true, true, false, false])
        XCTAssertEqual(v[6], false); XCTAssertEqual(v[7], true)
        XCTAssertEqual(near(r, [SideMark(time: 64, isNear: true)])[0], false)
    }

    func testDoublesPartnersStayTogether() {
        let r = rallies([[a: 2, b: 1], [b: 3], [a: 1, b: 1], [c: 2, d: 1], [d: 2], [c: 1, d: 2], [a: 1]])
        XCTAssertEqual(near(r, [SideMark(time: 0, isNear: true)]), [true, true, true, false, false, false, true])
    }

    /// Không nhận ra ai thì giữ như pha gần nhất đã biết; sửa một pha thì pha sau theo pha đó.
    func testUnknownPeopleFollowTheNearestMark() {
        let r = rallies([[:], [:], [:], [:]])
        XCTAssertEqual(near(r, [SideMark(time: 5, isNear: true), SideMark(time: 65, isNear: false)]), [true, true, false, false])
        XCTAssertEqual(near(r, [SideMark(time: 900, isNear: true)]), [nil, nil, nil, nil])
    }

    /// Chỗ có thể đã đổi sân, người lạ, hoặc quá xa pha đã biết thì phải nói là chưa chắc.
    func testDoubtIsReported() {
        let mark = [SideMark(time: 0, isNear: true)]
        XCTAssertEqual(sure(rallies([[a: 2], [:], [a: 1], [:], [b: 2], [b: 1]]), mark), [true, true, true, false, true, true])
        XCTAssertEqual(sure(rallies([[a: 2], [:], [:], [:], [:], [:], [:], [:], [:]]), mark), [true, true, true, true, true, true, true, false, false])
        XCTAssertEqual(sure(rallies([[a: 2], [a: 2], [b: 2], [b: 2], [c: 2], [c: 1]]), mark), [true, true, false, false, false, false])
    }
}
