import Foundation

/// Reads the records of a Finder `.DS_Store` file, where Finder keeps each folder's view options
/// (docs/TECH_SPEC.md §5.1). The format is not documented by Apple; its layout here follows the files Finder writes:
/// a buddy allocator that holds blocks, one of them ("DSDB") the root of a B-tree whose records are
/// (file name, 4-character code, typed value). Read-only, every offset checked: a damaged file throws, never crashes.
public struct DSStore: Sendable {
    public enum Value: Sendable, Equatable {
        case long(UInt32)
        case bool(Bool)
        case blob(Data)
        /// A four-character code, such as a view style ("Nlsv").
        case type(String)
        case ustr(String)
        /// 8-byte values ('comp', 'dutc').
        case wide(UInt64)

        public var string: String? {
            switch self {
            case .type(let s), .ustr(let s): s
            default: nil
            }
        }

        /// A blob holding a property list (Finder's view options are binary plists).
        public var propertyList: [String: Any]? {
            guard case .blob(let data) = self else { return nil }
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        }
    }

    public struct Record: Sendable, Equatable {
        public let name: String
        public let code: String
        public let value: Value
    }

    public enum ReadError: Error { case malformed }

    public let records: [Record]

    /// Larger files are not Finder's: a folder of thousands of files writes a few hundred kilobytes.
    public static let maxFileBytes = 16 << 20

    public init(contentsOf url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: Self.maxFileBytes + 1), data.count <= Self.maxFileBytes else {
            throw ReadError.malformed
        }
        try self.init(data: data)
    }

    public init(data: Data) throws {
        records = try Parser(bytes: [UInt8](data)).records()
    }

    /// The records about one file name, by code. Names compare in Unicode canonical form: the file system may hand
    /// back a decomposed "ả" where Finder wrote it composed.
    public func values(for name: String) -> [String: Value] {
        let wanted = name.precomposedStringWithCanonicalMapping
        var result: [String: Value] = [:]
        for record in records where record.name == name || record.name.precomposedStringWithCanonicalMapping == wanted {
            result[record.code] = record.value
        }
        return result
    }
}

private struct Parser {
    let bytes: [UInt8]

    func u8(_ at: Int) throws -> UInt8 {
        guard at >= 0, at < bytes.count else { throw DSStore.ReadError.malformed }
        return bytes[at]
    }

    func u32(_ at: Int) throws -> UInt32 {
        guard at >= 0, at <= bytes.count - 4 else { throw DSStore.ReadError.malformed }
        return UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16 | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
    }

    func int(_ at: Int) throws -> Int { Int(try u32(at)) }

    func slice(_ at: Int, _ count: Int) throws -> ArraySlice<UInt8> {
        guard at >= 0, count >= 0, count <= bytes.count, at <= bytes.count - count else { throw DSStore.ReadError.malformed }
        return bytes[at..<(at + count)]
    }

    func fourCC(_ at: Int) throws -> String {
        String(decoding: try slice(at, 4), as: UTF8.self)
    }

    func utf16(_ at: Int, units: Int) throws -> String {
        guard units <= bytes.count / 2 else { throw DSStore.ReadError.malformed }
        let raw = try slice(at, units * 2)
        var codeUnits: [UInt16] = []
        codeUnits.reserveCapacity(units)
        var i = raw.startIndex
        while i < raw.endIndex {
            codeUnits.append(UInt16(raw[i]) << 8 | UInt16(raw[i + 1]))
            i += 2
        }
        return String(decoding: codeUnits, as: UTF16.self)
    }

    func records() throws -> [DSStore.Record] {
        // Header: alignment word 1, "Bud1", then the allocator's own block (offsets count from byte 4).
        guard try u32(0) == 1, try fourCC(4) == "Bud1" else { throw DSStore.ReadError.malformed }
        let rootOffset = try int(8), rootSize = try int(12)
        guard try int(16) == rootOffset else { throw DSStore.ReadError.malformed }
        let root = 4 + rootOffset
        _ = try slice(root, rootSize)
        // Block addresses: the low 5 bits are log2 of the size, the rest the offset. The list is padded to a
        // multiple of 256 entries.
        let blockCount = try int(root)
        guard blockCount <= bytes.count / 4 else { throw DSStore.ReadError.malformed }
        var blocks: [(offset: Int, size: Int)] = []
        blocks.reserveCapacity(blockCount)
        for i in 0..<blockCount {
            let word = try int(root + 8 + 4 * i)
            blocks.append((4 + (word & ~0x1F), 1 << (word & 0x1F)))
        }
        // Table of contents: names of blocks; "DSDB" is the B-tree's header.
        var p = root + 8 + 4 * ((blockCount + 255) / 256 * 256)
        let tocCount = try int(p)
        p += 4
        var dsdb: Int?
        for _ in 0..<min(tocCount, 64) {
            let length = Int(try u8(p))
            let name = String(decoding: try slice(p + 1, length), as: UTF8.self)
            let value = try int(p + 1 + length)
            p += 1 + length + 4
            if name == "DSDB" { dsdb = value }
        }
        guard let dsdb, dsdb < blocks.count else { throw DSStore.ReadError.malformed }
        let header = blocks[dsdb].offset
        let rootNode = try int(header)

        var result: [DSStore.Record] = []
        var visited = Set<Int>()
        func node(_ id: Int, depth: Int) throws {
            // Each node once, and no deeper than a real tree gets: a damaged file must not loop.
            guard id < blocks.count, depth < 32, visited.insert(id).inserted else { throw DSStore.ReadError.malformed }
            let start = blocks[id].offset
            _ = try slice(start, blocks[id].size)
            let rightmost = try int(start)
            let count = try int(start + 4)
            guard count <= blocks[id].size else { throw DSStore.ReadError.malformed }
            var at = start + 8
            for _ in 0..<count {
                if rightmost != 0 {
                    try node(try int(at), depth: depth + 1)
                    at += 4
                }
                at = try record(at, into: &result)
            }
            if rightmost != 0 { try node(rightmost, depth: depth + 1) }
        }
        try node(rootNode, depth: 0)
        return result
    }

    /// One record at `at`; returns where the next one starts.
    func record(_ at: Int, into result: inout [DSStore.Record]) throws -> Int {
        let units = try int(at)
        let name = try utf16(at + 4, units: units)
        var p = at + 4 + units * 2
        let code = try fourCC(p)
        let type = try fourCC(p + 4)
        p += 8
        let value: DSStore.Value
        switch type {
        case "long", "shor":
            value = .long(try u32(p))
            p += 4
        case "bool":
            value = .bool(try u8(p) != 0)
            p += 1
        case "blob":
            let length = try int(p)
            value = .blob(Data(try slice(p + 4, length)))
            p += 4 + length
        case "type":
            value = .type(try fourCC(p))
            p += 4
        case "ustr":
            let length = try int(p)
            value = .ustr(try utf16(p + 4, units: length))
            p += 4 + length * 2
        case "comp", "dutc":
            value = .wide(UInt64(try u32(p)) << 32 | UInt64(try u32(p + 4)))
            p += 8
        default:
            // Unknown type: its length is unknown too, so the rest of the node cannot be read.
            throw DSStore.ReadError.malformed
        }
        result.append(DSStore.Record(name: name, code: code, value: value))
        return p
    }
}
