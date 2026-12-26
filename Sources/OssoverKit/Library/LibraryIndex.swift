// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A place games come from: bottle programs now; Steam, Epic and the user's own files later.
public protocol GameSource: Sendable {
    func items() async throws -> [LibraryItem]
}

/// One item per program in every bottle's `bottle.json`, id `pin:<bottle>:<program>`.
/// A bottle that `ossover steam fetch` filled has a Steam app id, so its items get Steam art.
public struct BottleProgramsSource: GameSource {
    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    public func items() async throws -> [LibraryItem] {
        BottleStore(paths: paths).list().flatMap { bottle in
            bottle.programs.filter { !SteamClient.isClient(bottle: bottle.name, program: $0.id) && !EpicBottle.isLaunchSettings(bottle: bottle.name, program: $0.id) }.map { program in
                // shortcut: every program of a fetched bottle gets the bottle's Steam app id; split it per program when a bottle holds two games.
                let appID = bottle.steam?.appID
                // shortcut: a program in bottle.json counts as installed; check its exe on disk when the UI needs it.
                return LibraryItem(id: LibraryItem.pinID(bottle: bottle.name, program: program.id),
                                   title: program.name,
                                   source: .pin, bottle: bottle.name, programID: program.id, steamAppID: appID,
                                   installState: .installed, coverURL: appID.map(LibraryItem.steamCoverURL(appID:)))
            }
        }
    }
}

/// `$OSSOVER_HOME/library.json`: UI state only (favorites, last played). Bottle settings stay in
/// `bottle.json`.
public struct LibraryState: Codable, Equatable, Sendable, SchemaDocument {
    public static let currentSchema = "ossover.library/1"
    public static let fileName = "library.json"

    public var schema: String
    /// Item ids, sorted.
    public var favorites: [String]
    /// Item id to the last start time.
    public var lastPlayed: [String: Date]

    public init(favorites: [String] = [], lastPlayed: [String: Date] = [:]) {
        self.schema = Self.currentSchema
        self.favorites = favorites.sorted()
        self.lastPlayed = lastPlayed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(String.self, forKey: .schema) ?? ""
        favorites = try c.decodeIfPresent([String].self, forKey: .favorites) ?? []
        lastPlayed = try c.decodeIfPresent([String: Date].self, forKey: .lastPlayed) ?? [:]
    }

    public static func url(paths: OssoverPaths) -> URL { paths.home.appending(path: fileName) }

    /// An empty state when the file does not exist. Throws when the file is there but does not
    /// load, so that a save never replaces state that the user still has.
    public static func load(from url: URL) throws -> LibraryState {
        guard FileManager.default.fileExists(atPath: url.path) else { return LibraryState() }
        return try JSONDocument.loadDocument(LibraryState.self, from: url)
    }

    public func save(to url: URL) throws { try JSONDocument.save(self, to: url) }

    /// Loads, changes and saves the file in one step.
    public static func update(at url: URL, _ change: (inout LibraryState) -> Void) throws {
        var state = try load(from: url)
        change(&state)
        try state.save(to: url)
    }

    public mutating func setFavorite(_ id: String, _ isFavorite: Bool) {
        favorites.removeAll { $0 == id }
        if isFavorite { favorites = (favorites + [id]).sorted() }
    }

    public mutating func markPlayed(_ id: String, at date: Date = Date()) {
        lastPlayed[id] = date.secondPrecision
    }
}

/// The library: every source's items, one per id, with the state from `library.json`.
public struct LibraryIndex: Sendable {
    public let sources: [any GameSource]
    public let stateURL: URL

    /// `sources` defaults to the bottle programs under `paths`.
    public init(paths: OssoverPaths, sources: [any GameSource]? = nil) {
        self.sources = sources ?? [BottleProgramsSource(paths: paths)]
        self.stateURL = LibraryState.url(paths: paths)
    }

    /// Items sorted by title. When two sources give the same id, the first source wins. A source
    /// that fails is left out and named in `log`, so the other sources still show.
    public func items(log: (@Sendable (String) -> Void)? = nil) async -> [LibraryItem] {
        let state: LibraryState
        do {
            state = try LibraryState.load(from: stateURL)
        } catch {
            log?("warning: \(LibraryState.fileName) ignored: \(error.localizedDescription)")
            state = LibraryState()
        }
        var seen = Set<String>()
        var out: [LibraryItem] = []
        for source in sources {
            let found: [LibraryItem]
            do {
                found = try await source.items()
            } catch {
                log?("warning: \(type(of: source)) skipped: \(error.localizedDescription)")
                continue
            }
            for var item in found where !seen.contains(item.id) {
                seen.insert(item.id)
                item.isFavorite = state.favorites.contains(item.id)
                item.lastPlayed = state.lastPlayed[item.id]
                out.append(item)
            }
        }
        return out.sorted(by: Self.titleOrder)
    }

    /// The library order: by title, then by id when two titles are equal.
    public static func titleOrder(_ a: LibraryItem, _ b: LibraryItem) -> Bool {
        let order = a.title.localizedStandardCompare(b.title)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }
}
