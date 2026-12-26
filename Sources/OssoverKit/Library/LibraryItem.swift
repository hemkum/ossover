// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One game in the app's library. A `GameSource` makes it; `LibraryIndex` adds the UI state from
/// `library.json`.
///
/// The id tells where the game comes from:
/// - `pin:<bottle>:<program>`: a program in a bottle's `bottle.json`.
/// - `steam:<appid>`, `epic:<appName>`: a store game.
/// - `local:<uuid>`: an exe, ISO or folder the user added.
public struct LibraryItem: Identifiable, Hashable, Sendable {
    /// The first part of the id.
    public enum Source: String, Codable, CaseIterable, Sendable {
        case pin, steam, epic, local
    }

    public enum InstallState: Hashable, Sendable {
        case notInstalled
        /// `progress` is 0...1, nil while the size is not known.
        case installing(progress: Double?)
        case installed
    }

    public var id: String
    public var title: String
    public var source: Source
    /// The bottle the game runs in, when it has one.
    public var bottle: String?
    /// The program id in that bottle's `bottle.json`.
    public var programID: String?
    public var steamAppID: Int?
    public var installState: InstallState
    public var coverURL: URL?
    /// From `library.json`.
    public var lastPlayed: Date?
    /// From `library.json`.
    public var isFavorite: Bool

    public init(id: String, title: String, source: Source, bottle: String? = nil, programID: String? = nil, steamAppID: Int? = nil,
                installState: InstallState, coverURL: URL? = nil, lastPlayed: Date? = nil, isFavorite: Bool = false) {
        self.id = id
        self.title = title
        self.source = source
        self.bottle = bottle
        self.programID = programID
        self.steamAppID = steamAppID
        self.installState = installState
        self.coverURL = coverURL
        self.lastPlayed = lastPlayed
        self.isFavorite = isFavorite
    }

    public static func pinID(bottle: String, program: String) -> String { "pin:\(bottle):\(program)" }
    public static func steamID(appID: Int) -> String { "steam:\(appID)" }
    public static func epicID(appName: String) -> String { "epic:\(appName)" }
    public static func localID(_ uuid: UUID) -> String { "local:\(uuid.uuidString.lowercased())" }

    /// Steam's public portrait art for `appID`. It fits the 2:3 tile; the wide header.jpg is cut off there.
    public static func steamCoverURL(appID: Int) -> URL {
        URL(string: "https://cdn.cloudflare.steamstatic.com/steam/apps/\(appID)/library_600x900.jpg")!
    }
}
