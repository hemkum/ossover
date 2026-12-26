// SPDX-License-Identifier: GPL-3.0-only
// Adapted from highball Sources/HighballKit/SteamOwnedLibrary.swift (SteamAppInfo) at 825ced5 (2026-12-01),
//   Copyright Gauthier Piarrette and highball contributors
// Adapted from NotProton helpers/appinfo.swift (forEachShardApp, format 27, value types 0x05 and 0x0B) at cf90996 (2026-11-30),
//   Copyright NotProtonNot and NotProton contributors

import Foundation

/// Reads the Steam client's binary app database. It keeps only the fields the library needs.
///
/// Two layouts exist:
/// - `appcache/appinfo.vdf`, one file. Magic 0x07564427 (v27), 0x07564428 (v28) or 0x07564429 (v29).
///   Per app: appid, size, a fixed header (40 bytes in v27, 60 in v28 and v29), then a binary KeyValues tree.
///   v29 keeps every key in one string table. The file header gives its offset.
/// - `appcache/appinfo/appinfo_*.vdf`, shards. Magic 0x0756442A. Each shard has an index, a string table and data.
///
/// In v27 and v28 a key is an inline C string. In v29 and in shards a key is an int32 index into the string table.
public enum SteamAppInfo {
    public struct App: Sendable, Equatable {
        public var name: String?
        /// `common.type`: "game", "demo", "tool", "dlc", "music" and others.
        public var type: String?
        /// `common.parent`: the full game of a demo.
        public var parent: Int?
        public var oslist: String?

        public init(name: String? = nil, type: String? = nil, parent: Int? = nil, oslist: String? = nil) {
            self.name = name
            self.type = type
            self.parent = parent
            self.oslist = oslist
        }

        /// Steam's own library shows games and demos only.
        public var isPlayable: Bool { ["game", "demo"].contains(type?.lowercased() ?? "") }
    }

    public static let magic27: UInt32 = 0x0756_4427
    public static let magic28: UInt32 = 0x0756_4428
    public static let magic29: UInt32 = 0x0756_4429
    public static let magicShard: UInt32 = 0x0756_442A

    /// The app database files under `steamRoot`: the single file when it exists, else the shards.
    public static func files(steamRoot: URL) -> [URL] {
        let single = steamRoot.appending(path: "appcache/appinfo.vdf")
        if FileManager.default.fileExists(atPath: single.path) { return [single] }
        let folder = steamRoot.appending(path: "appcache/appinfo", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("appinfo_") && $0.hasSuffix(".vdf") }.sorted().map { folder.appending(path: $0) }
    }

    /// Every app in the database files under `steamRoot`, or only the `wanted` ones. Empty before Steam wrote a database.
    public static func read(steamRoot: URL, only wanted: Set<Int>? = nil) throws -> [Int: App] {
        try files(steamRoot: steamRoot).reduce(into: [:]) { apps, url in
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            apps.merge(try parse(data, only: wanted)) { first, _ in first }
        }
    }

    /// Parses one database file (any of the four formats).
    public static func parse(_ data: Data, only wanted: Set<Int>? = nil) throws -> [Int: App] {
        let bytes = [UInt8](data)
        var head = Reader(bytes: bytes)
        let magic = try head.u32()
        if magic == magicShard { return try parseShard(bytes, only: wanted) }
        guard [magic27, magic28, magic29].contains(magic) else {
            throw OssoverError.invalid(String(format: "appinfo.vdf: unknown magic %08x", magic))
        }
        _ = try head.u32()   // universe
        var strings: [String]?
        var end = bytes.count
        if magic == magic29 {
            let offset = Int(try head.i64())
            guard offset >= head.offset, offset < bytes.count else { throw OssoverError.invalid("appinfo.vdf: bad string table offset") }
            var table = Reader(bytes: bytes, offset: offset)
            strings = try (0..<Int(try table.u32())).map { _ in try table.cString() }
            end = offset
        }
        let entryHeader = magic == magic27 ? 40 : 60
        var apps: [Int: App] = [:]
        var r = Reader(bytes: bytes, offset: head.offset, end: end)
        while r.offset + 4 <= end {
            let appid = Int(try r.u32())
            if appid == 0 { break }
            let size = Int(try r.u32())
            guard size >= entryHeader, r.offset + size <= end else { throw OssoverError.invalid("appinfo.vdf: app \(appid) is truncated") }
            let next = r.offset + size
            if wanted?.contains(appid) ?? true {
                var kv = Reader(bytes: bytes, offset: r.offset + entryHeader, end: next)
                apps[appid] = app(from: try kv.object(strings))
            }
            r.offset = next
        }
        return apps
    }

    static func parseShard(_ bytes: [UInt8], only wanted: Set<Int>?) throws -> [Int: App] {
        var head = Reader(bytes: bytes, offset: 16)
        let count = Int(try head.u32())
        let indexSize = Int(try head.u32())
        let stringCount = Int(try head.u32())
        let stringsSize = Int(try head.u32())
        let dataSize = Int(try head.u32())
        let indexStart = 0x2c
        guard indexStart + indexSize + stringsSize + dataSize == bytes.count else {
            throw OssoverError.invalid("appinfo shard: sizes do not add up to the file size")
        }
        var table = Reader(bytes: bytes, offset: indexStart + indexSize, end: indexStart + indexSize + stringsSize)
        let strings = try (0..<stringCount).map { _ in try table.cString() }
        let dataStart = indexStart + indexSize + stringsSize
        var index = Reader(bytes: bytes, offset: indexStart, end: indexStart + indexSize)
        var apps: [Int: App] = [:]
        for _ in 0..<count {
            let appid = Int(try index.u32())
            let offset = Int(try index.u32())
            let size = Int(try index.u32())
            index.offset += Int(try index.u32())
            guard size >= 20, offset <= dataSize, size <= dataSize - offset else {
                throw OssoverError.invalid("appinfo shard: app \(appid) is truncated")
            }
            guard wanted?.contains(appid) ?? true else { continue }
            var kv = Reader(bytes: bytes, offset: dataStart + offset + 20, end: dataStart + offset + size)
            apps[appid] = app(from: try kv.object(strings))
        }
        return apps
    }

    static func app(from root: [String: Node]) -> App {
        let info = root["appinfo"]?.object ?? root
        let common = info["common"]?.object
        return App(name: common?["name"]?.string, type: common?["type"]?.string,
                   parent: common?["parent"]?.string.flatMap { Int($0) }, oslist: common?["oslist"]?.string)
    }

    enum Node {
        case string(String)
        case object([String: Node])
        var string: String? { if case let .string(s) = self { return s } else { return nil } }
        var object: [String: Node]? { if case let .object(o) = self { return o } else { return nil } }
    }

    /// Little-endian reader over `bytes[offset..<end]`.
    struct Reader {
        let bytes: [UInt8]
        var offset = 0
        var end: Int

        init(bytes: [UInt8], offset: Int = 0, end: Int? = nil) {
            self.bytes = bytes
            self.offset = offset
            self.end = end ?? bytes.count
        }

        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, offset + n <= end else { throw OssoverError.invalid("appinfo.vdf: truncated at byte \(offset)") }
            defer { offset += n }
            return bytes[offset..<offset + n]
        }
        mutating func u8() throws -> UInt8 { try take(1).first! }
        mutating func u32() throws -> UInt32 { try take(4).reversed().reduce(0) { $0 << 8 | UInt32($1) } }
        mutating func u64() throws -> UInt64 { try take(8).reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        mutating func i64() throws -> Int64 { Int64(bitPattern: try u64()) }

        mutating func cString() throws -> String {
            let start = offset
            while offset < end, bytes[offset] != 0 { offset += 1 }
            guard offset < end else { throw OssoverError.invalid("appinfo.vdf: string at byte \(start) has no end") }
            defer { offset += 1 }
            return String(decoding: bytes[start..<offset], as: UTF8.self)
        }

        /// UTF-16LE that ends at a zero pair.
        mutating func wideString() throws -> String {
            var units: [UInt16] = []
            while true {
                let unit = try take(2)
                let value = UInt16(unit.first!) | UInt16(unit.last!) << 8
                if value == 0 { return String(decoding: units, as: UTF16.self) }
                units.append(value)
            }
        }

        mutating func key(_ strings: [String]?) throws -> String {
            guard let strings else { return try cString() }
            let i = Int(try u32())
            guard i < strings.count else { throw OssoverError.invalid("appinfo.vdf: key index \(i) is out of range") }
            return strings[i]
        }

        /// Keys are case-insensitive in Valve's reader. This reader stores them in lowercase.
        mutating func object(_ strings: [String]?, depth: Int = 0) throws -> [String: Node] {
            guard depth < 64 else { throw OssoverError.invalid("appinfo.vdf: nesting is too deep") }
            var out: [String: Node] = [:]
            while true {
                let type = try u8()
                if type == 0x08 || type == 0x0B { return out }
                let name = try key(strings).lowercased()
                switch type {
                case 0x00: out[name] = .object(try object(strings, depth: depth + 1))
                case 0x01: out[name] = .string(try cString())
                case 0x02: out[name] = .string(String(Int32(bitPattern: try u32())))
                case 0x03: out[name] = .string(String(Float(bitPattern: try u32())))
                case 0x04, 0x06: _ = try take(4)
                case 0x05: out[name] = .string(try wideString())
                case 0x07: out[name] = .string(String(try u64()))
                case 0x0A: out[name] = .string(String(try i64()))
                default: throw OssoverError.invalid("appinfo.vdf: unknown value type \(type) at byte \(offset - 1)")
                }
            }
        }
    }
}
