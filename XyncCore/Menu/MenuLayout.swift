import CoreGraphics
import Foundation

/// The controls the menu bar popover can show, in the order the "Add Controls" gallery lists them.
public enum MenuControl: String, CaseIterable, Identifiable, Sendable {
    case phone, mirror, sendFiles, messages, calls, contacts, photos, files, notifications, findPhone
    case nowPlaying, volume, clipboard, phoneAlerts, ring, receivedFiles
    public var id: String { rawValue }

    /// Sizes in cells of the four-column grid, like Control Center's.
    public enum Size: String, Sendable {
        case small, wide, large, full
        public var columns: Int { switch self { case .small: 1; case .wide, .large: 2; case .full: 4 } }
        public var rows: Int { self == .large ? 2 : 1 }
    }

    /// The sizes this control comes in; the first is the one it's added with.
    public var sizes: [Size] {
        switch self {
        case .phone: [.wide, .small]
        case .nowPlaying: [.large, .full]
        case .volume: [.full, .wide]
        default: [.small, .wide]
        }
    }
}

/// The user's controls: which, how big and in which order. Kept in UserDefaults as "mirror:wide,messages:small,…".
/// The place of each on the grid follows from the order: every control takes the first gap it fits in.
public struct MenuLayout: Equatable, Sendable {
    public struct Item: Equatable, Identifiable, Sendable {
        public var control: MenuControl
        public var size: MenuControl.Size
        public var id: MenuControl { control }
        public init(_ control: MenuControl, _ size: MenuControl.Size) { self.control = control; self.size = size }
    }

    public static let columns = 4
    public static let standard = MenuLayout(items: [
        Item(.phone, .wide), Item(.nowPlaying, .large), Item(.mirror, .wide),
        Item(.messages, .small), Item(.calls, .small), Item(.photos, .small), Item(.files, .small),
        Item(.sendFiles, .wide), Item(.findPhone, .small), Item(.clipboard, .small),
    ])

    public var items: [Item]
    public init(items: [Item]) { self.items = items }

    // MARK: Saving

    private static let none = "none" // every control removed; "" means never changed

    /// Unknown controls (from a newer version) and repeats are skipped; a size a control doesn't have becomes its usual one.
    public init(stored: String) {
        if stored.isEmpty { self = .standard; return }
        var items: [Item] = []
        for part in stored.split(separator: ",") {
            let pair = part.split(separator: ":").map(String.init)
            guard let name = pair.first, let control = MenuControl(rawValue: name), !items.contains(where: { $0.control == control }) else { continue }
            let size = pair.count > 1 ? MenuControl.Size(rawValue: pair[1]) : nil
            items.append(Item(control, size.flatMap { control.sizes.contains($0) ? $0 : nil } ?? control.sizes[0]))
        }
        self.items = items
    }

    public var stored: String {
        if self == .standard { return "" }
        return items.isEmpty ? Self.none : items.map { "\($0.control.rawValue):\($0.size.rawValue)" }.joined(separator: ",")
    }

    // MARK: Editing

    /// Controls that aren't in the menu yet.
    public var available: [MenuControl] { MenuControl.allCases.filter { c in !items.contains { $0.control == c } } }

    public mutating func add(_ control: MenuControl) {
        guard !items.contains(where: { $0.control == control }) else { return }
        items.append(Item(control, control.sizes[0]))
    }

    public mutating func remove(_ control: MenuControl) { items.removeAll { $0.control == control } }

    public mutating func resize(_ control: MenuControl, to size: MenuControl.Size) {
        guard control.sizes.contains(size), let i = items.firstIndex(where: { $0.control == control }) else { return }
        items[i].size = size
    }

    /// The next size after `control`'s current one, going round.
    public func nextSize(of control: MenuControl) -> MenuControl.Size? {
        guard let size = items.first(where: { $0.control == control })?.size, let i = control.sizes.firstIndex(of: size) else { return nil }
        return control.sizes[(i + 1) % control.sizes.count]
    }

    /// The order that puts `control` closest to `center` (its middle, in cells) while it's dragged there. It depends only
    /// on the point and on the others' order, so controls of different sizes never flip back and forth under the pointer.
    public func moving(_ control: MenuControl, to center: CGPoint) -> MenuLayout {
        guard let from = items.firstIndex(where: { $0.control == control }) else { return self }
        var rest = items
        let item = rest.remove(at: from)
        var best = self, bestDistance = CGFloat.infinity
        for i in 0...rest.count {
            var order = rest
            order.insert(item, at: i)
            let layout = MenuLayout(items: order)
            guard let slot = layout.slots.first(where: { $0.item.control == control }) else { continue }
            let d = hypot(slot.center.x - center.x, slot.center.y - center.y)
            // equally close: keep the present order when it's one of them
            if d < bestDistance - 0.001 || (abs(d - bestDistance) <= 0.001 && i == from) { best = layout; bestDistance = d }
        }
        return best
    }

    // MARK: The grid

    public struct Slot: Equatable, Identifiable, Sendable {
        public let item: Item
        public let column: Int
        public let row: Int
        public var id: MenuControl { item.control }
        public var center: CGPoint {
            CGPoint(x: CGFloat(column) + CGFloat(item.size.columns) / 2, y: CGFloat(row) + CGFloat(item.size.rows) / 2)
        }
    }

    /// Every control in the first gap that fits it, row by row.
    public var slots: [Slot] {
        var taken: Set<Int> = [], slots: [Slot] = []
        for item in items {
            let w = item.size.columns, h = item.size.rows
            var row = 0, column = 0
            func cells() -> [Int] { (row..<row + h).flatMap { r in (column..<column + w).map { r * Self.columns + $0 } } }
            while !taken.isDisjoint(with: cells()) {
                column += 1
                if column + w > Self.columns { column = 0; row += 1 }
            }
            taken.formUnion(cells())
            slots.append(Slot(item: item, column: column, row: row))
        }
        return slots
    }

    public var rows: Int { slots.map { $0.row + $0.item.size.rows }.max() ?? 0 }
}
