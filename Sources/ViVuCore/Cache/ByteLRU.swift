import Foundation

/// Least-recently-used cache bounded by total cost in bytes. Not thread-safe; wrap it in a lock when shared.
/// Entries form a doubly linked list in use order (indices into `nodes`), so a lookup, an insert and an
/// eviction are all O(1): the thumbnail store holds tens of thousands of entries and evicts on every insert
/// once it is full.
public struct ByteLRU<Key: Hashable, Value> {
    fileprivate struct Node {
        var key: Key
        var value: Value
        var cost: Int
        var newer: Int
        var older: Int
    }

    public private(set) var budget: Int
    public private(set) var totalCost = 0
    private var nodes: [Node?] = []
    private var free: [Int] = []
    private var index: [Key: Int] = [:]
    /// Most and least recently used nodes; -1 when empty.
    private var newest = -1
    private var oldest = -1

    public init(budget: Int) { self.budget = budget }

    public var count: Int { index.count }

    public mutating func value(for key: Key) -> Value? {
        guard let i = index[key] else { return nil }
        if i != newest {
            unlink(i)
            linkAsNewest(i)
        }
        return nodes[i]?.value
    }

    /// Looks without counting as a use.
    public func peek(_ key: Key) -> Value? { index[key].flatMap { nodes[$0]?.value } }

    public func contains(_ key: Key) -> Bool { index[key] != nil }

    /// Inserts and evicts the least recently used entries until the cost fits. Returns what was evicted.
    @discardableResult
    public mutating func insert(_ value: Value, for key: Key, cost: Int) -> [Key] {
        remove(key)
        let node = Node(key: key, value: value, cost: cost, newer: -1, older: -1)
        let i: Int
        if let reused = free.popLast() {
            i = reused
            nodes[i] = node
        } else {
            i = nodes.count
            nodes.append(node)
        }
        index[key] = i
        linkAsNewest(i)
        totalCost += cost
        return trim(keeping: key)
    }

    @discardableResult
    public mutating func remove(_ key: Key) -> Value? {
        guard let i = index.removeValue(forKey: key), let node = nodes[i] else { return nil }
        unlink(i)
        nodes[i] = nil
        free.append(i)
        totalCost -= node.cost
        return node.value
    }

    public mutating func removeAll() {
        nodes.removeAll()
        free.removeAll()
        index.removeAll()
        newest = -1
        oldest = -1
        totalCost = 0
    }

    /// Changes the budget (settings, memory pressure) and evicts as needed.
    @discardableResult
    public mutating func setBudget(_ newBudget: Int) -> [Key] {
        budget = newBudget
        return trim(keeping: nil)
    }

    private mutating func trim(keeping protected: Key?) -> [Key] {
        var evicted: [Key] = []
        var i = oldest
        while totalCost > budget, i >= 0, let node = nodes[i] {
            let next = node.newer
            if node.key != protected {
                remove(node.key)
                evicted.append(node.key)
            }
            i = next
        }
        return evicted
    }

    private mutating func unlink(_ i: Int) {
        guard let node = nodes[i] else { return }
        if node.newer >= 0 { nodes[node.newer]?.older = node.older } else { newest = node.older }
        if node.older >= 0 { nodes[node.older]?.newer = node.newer } else { oldest = node.newer }
        nodes[i]?.newer = -1
        nodes[i]?.older = -1
    }

    private mutating func linkAsNewest(_ i: Int) {
        nodes[i]?.older = newest
        nodes[i]?.newer = -1
        if newest >= 0 { nodes[newest]?.newer = i } else { oldest = i }
        newest = i
    }
}

extension ByteLRU: Sendable where Key: Sendable, Value: Sendable {}
extension ByteLRU.Node: Sendable where Key: Sendable, Value: Sendable {}
