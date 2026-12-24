import XCTest
@testable import XyncCore

final class MenuLayoutTests: XCTestCase {
    private func spot(_ l: MenuLayout, _ c: MenuControl) -> [Int]? { l.slots.first { $0.id == c }.map { [$0.column, $0.row] } }

    func testStandardFillsFourRowsWithoutGaps() {
        let l = MenuLayout.standard
        XCTAssertEqual(l.rows, 4)
        XCTAssertEqual(l.items.map { $0.size.columns * $0.size.rows }.reduce(0, +), 16)
        XCTAssertEqual(spot(l, .nowPlaying), [2, 0])
        XCTAssertEqual(spot(l, .phone), [0, 0])
        XCTAssertEqual(spot(l, .mirror), [0, 1]) // beside the player, not under it
        XCTAssertEqual(spot(l, .messages), [0, 2])
    }

    func testNothingOverlapsOrLeavesTheGrid() {
        for shift in 0..<MenuControl.allCases.count {
            let all = Array(MenuControl.allCases[shift...] + MenuControl.allCases[..<shift])
            let l = MenuLayout(items: all.enumerated().map { .init($1, $1.sizes[($0 + shift) % $1.sizes.count]) })
            var taken = Set<Int>()
            for s in l.slots {
                XCTAssertLessThanOrEqual(s.column + s.item.size.columns, MenuLayout.columns)
                for r in s.row..<s.row + s.item.size.rows {
                    for c in s.column..<s.column + s.item.size.columns { XCTAssertTrue(taken.insert(r * 4 + c).inserted) }
                }
            }
        }
    }

    func testStorageRoundTrip() {
        XCTAssertEqual(MenuLayout(stored: ""), .standard)
        XCTAssertEqual(MenuLayout.standard.stored, "")
        var l = MenuLayout.standard
        l.remove(.calls); l.add(.volume); l.resize(.messages, to: .wide)
        XCTAssertEqual(MenuLayout(stored: l.stored), l)
        // removing everything stays removed
        let empty = MenuLayout(items: [])
        XCTAssertEqual(MenuLayout(stored: empty.stored), empty)
        XCTAssertEqual(empty.rows, 0)
    }

    func testStorageSkipsWhatItDoesNotKnow() {
        let l = MenuLayout(stored: "teleport:wide,calls:large,calls:wide,photos,nowPlaying:full")
        XCTAssertEqual(l.items, [.init(.calls, .small), .init(.photos, .small), .init(.nowPlaying, .full)])
    }

    func testAddRemoveResize() {
        var l = MenuLayout(items: [.init(.calls, .small)])
        l.add(.calls)
        XCTAssertEqual(l.items.count, 1)
        XCTAssertFalse(l.available.contains(.calls))
        l.resize(.calls, to: .large) // not one of its sizes
        XCTAssertEqual(l.items[0].size, .small)
        XCTAssertEqual(l.nextSize(of: .calls), .wide)
        l.resize(.calls, to: .wide)
        XCTAssertEqual(l.nextSize(of: .calls), .small)
        l.remove(.calls)
        XCTAssertEqual(l.available, MenuControl.allCases)
    }

    func testMovingFollowsThePointerAndIsStable() {
        let l = MenuLayout.standard
        for s in l.slots { // held where it is: nothing moves
            XCTAssertEqual(l.moving(s.id, to: s.center), l, "\(s.id)")
        }
        let moved = l.moving(.files, to: CGPoint(x: 0.5, y: 2.5)) // the last small one to the front of its row
        XCTAssertEqual(spot(moved, .files), [0, 2])
        XCTAssertEqual(spot(moved, .messages), [1, 2])
        XCTAssertEqual(moved.items.count, l.items.count)
        // the same point again changes nothing more, whatever the sizes
        for c in MenuLayout.standard.items.map(\.control) {
            for x in stride(from: 0.0, through: 4, by: 0.5) {
                for y in stride(from: 0.0, through: 5, by: 0.5) {
                    let once = l.moving(c, to: CGPoint(x: x, y: y))
                    XCTAssertEqual(once.moving(c, to: CGPoint(x: x, y: y)), once, "\(c) \(x),\(y)")
                }
            }
        }
    }
}
