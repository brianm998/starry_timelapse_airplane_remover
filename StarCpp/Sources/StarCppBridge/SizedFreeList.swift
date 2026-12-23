/// The free items a GPU resource pool is holding, by size, and the rule for what it keeps.
/// No Metal in here, so the rule can be tested anywhere. Not thread safe: each pool has its lock.
struct SizedFreeList<Item> {
    private var free: [Int: (bytes: Int, items: [Item])] = [:]
    private(set) var heldBytes = 0

    mutating func take(_ key: Int) -> Item? {
        guard let item = free[key]?.items.popLast() else { return nil }
        heldBytes -= free[key]?.bytes ?? 0
        if free[key]?.items.isEmpty == true { free[key] = nil }
        return item
    }

    /// Keeps `item` if it fits, and says whether it did. When it does not fit under `cap`,
    /// sizes the returning build does not use (`building`) are let go first: left in place,
    /// what an earlier, larger frame size pooled would keep the current one from pooling.
    /// `perKey` bounds how many of one size are kept.
    @discardableResult
    mutating func give(_ item: Item, key: Int, bytes: Int, building: Set<Int>,
                       cap: Int, perKey: Int = .max) -> Bool {
        guard (free[key]?.items.count ?? 0) < perKey, bytes <= cap else { return false }
        while heldBytes + bytes > cap {
            guard let other = free.keys.first(where: { !building.contains($0) }),
                  take(other) != nil
            else { return false }
        }
        free[key, default: (bytes, [])].items.append(item)
        heldBytes += bytes
        return true
    }

    func count(of key: Int) -> Int { free[key]?.items.count ?? 0 }

    mutating func removeAll() {
        free.removeAll()
        heldBytes = 0
    }
}
