// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: app shell. LiveBridge connects the views to OssoverKit's LibraryIndex and PlaySession.

import Foundation
import OSLog
import OssoverKit

/// One game as the app shows it. The kit's type, so a new `GameSource` needs no app-side copy.
typealias LibraryEntry = LibraryItem

extension LibraryItem {
    var isInstalled: Bool { installState == .installed }
    /// The library filter the game is under. A bottle program with a Steam app id (`ossover steam fetch`) is a Steam game.
    var originLabel: String { source == .pin && steamAppID != nil ? "Steam" : source.label }
    /// A program in a bottle's bottle.json, so Remove can take it out. Store games are uninstalled in Steam or Epic.
    var isRemovable: Bool { (source == .pin || source == .local) && bottle != nil && programID != nil }
}

extension LibraryItem.Source {
    var label: String {
        switch self {
        case .steam: "Steam"
        case .epic: "Epic"
        case .pin, .local: "Local"
        }
    }
}

/// What the app needs from OssoverKit. The views call only this, through AppModel.
protocol KitBridge: Sendable {
    func isSetupComplete(paths: OssoverPaths) -> Bool
    /// `includeEpic: false` skips the Epic list, which waits on Epic's servers.
    func loadLibrary(paths: OssoverPaths, includeEpic: Bool) async throws -> [LibraryEntry]
    @discardableResult
    func play(_ entry: LibraryEntry, paths: OssoverPaths) async throws -> RunningProgram
}

enum BridgeError: LocalizedError {
    case notWired(String)

    var errorDescription: String? {
        switch self {
        case .notWired(let what): "\(what) is not available in this build yet."
        }
    }
}

/// The real bridge. Kit messages go to the unified log (subsystem io.github.hemkum.ossover).
struct LiveBridge: KitBridge {
    static let logger = Logger(subsystem: "io.github.hemkum.ossover", category: "kit")
    /// Every app action and kit message, in `$OSSOVER_HOME/logs/events.log`.
    static let events = EventLog(paths: OssoverPaths(home: home(from: .standard)))
    static let log: PlaySession.Log = {
        logger.notice("\($0, privacy: .public)")
        events.write($0)
    }

    /// The `-OssoverHome` launch argument, or nil for the default home.
    static func home(from defaults: UserDefaults) -> URL? {
        defaults.string(forKey: AppModel.homeArgument).map {
            URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true)
        }
    }

    func isSetupComplete(paths: OssoverPaths) -> Bool {
        !paths.installedEngineIDs().isEmpty
    }

    func loadLibrary(paths: OssoverPaths, includeEpic: Bool) async throws -> [LibraryEntry] {
        // Add each new GameSource (Steam, Epic, the user's own files) to this list.
        // LocalGameSource comes before BottleProgramsSource: it gives the same ids with the exe icon as cover.
        let epic: [any GameSource] = includeEpic ? [EpicLibrarySource(paths: paths)] : []
        return await LibraryIndex(paths: paths, sources: [LocalGameSource(paths: paths), BottleProgramsSource(paths: paths)] + epic
                                      + [SteamLibrarySource(paths: paths)]).items(log: Self.log)
    }

    /// Starts the game and returns when Wine runs. The game's output goes to its log file.
    @discardableResult
    func play(_ entry: LibraryEntry, paths: OssoverPaths) async throws -> RunningProgram {
        let running: RunningProgram
        if let appName = EpicLibrarySource.appName(fromID: entry.id) {
            // Epic: fresh launch arguments from Legendary, in the shared "epic" bottle.
            running = try await LegendaryClient(paths: paths).play(appName, title: entry.title, log: Self.log)
        } else if entry.source == .steam, let appID = entry.steamAppID {
            // Steam starts the game in the shared "steam" bottle. A game that is not installed gets Steam's install dialog.
            running = try await SteamClient(paths: paths).play(appID: appID, log: Self.log)
        } else {
            guard let bottle = entry.bottle, let programID = entry.programID else {
                throw BridgeError.notWired("Play for \(entry.source.label) games")
            }
            let session = try PlaySession.open(bottle, paths: paths)
            running = try await session.start(try session.program(programID), log: Self.log)
        }
        do {
            try LibraryState.update(at: LibraryState.url(paths: paths)) { $0.markPlayed(entry.id) }
        } catch {
            Self.log("warning: \(LibraryState.fileName) not saved: \(error.localizedDescription)")
        }
        return running
    }
}
