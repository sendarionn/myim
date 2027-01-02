/// The macOS dictionaries in the order of their list, used or not. Those macOS
/// does not have now keep their place and whether they are used
public struct SystemDictionaryChecklist: Equatable, Sendable {
    public private(set) var order: [String]
    private var used: Set<String>

    /// Without a saved order, the used ones come first in the order their
    /// definitions are shown. Ones not seen before follow the others
    public init(available: [String], used: [String], savedOrder: [String]) {
        var seen: Set<String> = []
        order = (savedOrder + used + available).filter { seen.insert($0).inserted }
        self.used = Set(used)
        // The saved names decide the order of definitions, also when a
        // version without the list order changed them
        reorder(used)
    }

    /// In the order their definitions are shown
    public var usedNames: [String] {
        order.filter(used.contains)
    }

    public func isUsed(_ name: String) -> Bool {
        used.contains(name)
    }

    public mutating func setUsed(_ name: String, _ isUsed: Bool) {
        if isUsed {
            used.insert(name)
        } else {
            used.remove(name)
        }
    }

    /// Puts the given names in their order into the places they take up
    /// together; the others stay
    public mutating func reorder(_ names: [String]) {
        var seen: Set<String> = []
        let known = Set(order)
        let moved = names.filter { known.contains($0) && seen.insert($0).inserted }
        var next = moved.makeIterator()
        order = order.map { seen.contains($0) ? next.next() ?? $0 : $0 }
    }
}
