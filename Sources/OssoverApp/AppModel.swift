// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: app shell.

import Foundation
import Observation
import OssoverKit

/// The pages in the sidebar.
enum SidebarItem: String, CaseIterable, Identifiable {
    case library, steam, epic, addGame, settings

    var id: Self { self }

    var title: String {
        switch self {
        case .library: "Library"
        case .steam: "Steam"
        case .epic: "Epic Games"
        case .addGame: "Add Game"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "square.grid.2x2"
        case .steam: "cloud"
        case .epic: "bag"
        case .addGame: "plus.circle"
        case .settings: "gearshape"
        }
    }
}

/// The app state. One instance, owned by OssoverApp.
@Observable @MainActor
final class AppModel {
    /// Launch arguments for automated tests. macOS puts `-Key value` arguments into UserDefaults.
    nonisolated static let homeArgument = "OssoverHome"
    static let autoPlayArgument = "OssoverAutoPlay"
    /// `-OssoverPage steam` opens that sidebar page (a SidebarItem raw value).
    static let pageArgument = "OssoverPage"

    let paths: OssoverPaths
    let bridge: any KitBridge

    var library: [LibraryEntry] = []
    /// True while a `reload` runs. Legendary can take a minute to refresh the Epic list.
    var isLoading: Bool { loadsRunning > 0 }
    private var loadsRunning = 0
    /// Counts reloads, so a slow older reload cannot overwrite a newer one.
    private var loadGeneration = 0
    var selection: SidebarItem? = .library
    var showSetup = false
    var showReport = false
    /// The game and crash the report sheet opens with (Report/ReportContext.swift).
    var reportContext = ReportContext()
    var errorMessage: String? {
        didSet { if let errorMessage { LiveBridge.log("error banner: \(errorMessage)") } }
    }
    /// Games this app started, by library id, until Wine exits (Library/RunningGames.swift).
    var running: [String: RunningGame] = [:]
    /// A file or folder to add. The Add Game page opens its sheet for it (AddGame/AddLocalGame.swift).
    var addGameRequest: URL?
    /// The game the Remove dialog asks about (ContentView).
    var removeRequest: LibraryEntry?

    private var autoPlayID: String?

    init(defaults: UserDefaults = .standard, bridge: any KitBridge = LiveBridge()) {
        paths = OssoverPaths(home: LiveBridge.home(from: defaults))
        self.bridge = bridge
        autoPlayID = defaults.string(forKey: Self.autoPlayArgument)
        selection = defaults.string(forKey: Self.pageArgument).flatMap(SidebarItem.init(rawValue:)) ?? .library
    }

    /// Runs once when the main window opens.
    func start() async {
        LiveBridge.log("app start, home \(paths.home.path)")
        showSetup = !bridge.isSetupComplete(paths: paths)
        await reload()
        if let id = autoPlayID {
            autoPlayID = nil
            await play(id)
        }
        openReportFromLaunchArguments()
        openAddGameFromLaunchArguments()
    }

    func reload() async {
        loadsRunning += 1
        defer { loadsRunning -= 1 }
        loadGeneration += 1
        let generation = loadGeneration
        do {
            // Epic's list waits on Epic's servers (25 to 51 s seen), so the other games show first.
            // The Epic games already shown stay until the new Epic list arrives.
            let quick = try await bridge.loadLibrary(paths: paths, includeEpic: false)
            if generation == loadGeneration {
                library = (quick + library.filter { $0.source == .epic }).sorted(by: LibraryIndex.titleOrder)
            }
            let full = try await bridge.loadLibrary(paths: paths, includeEpic: true)
            if generation == loadGeneration {
                library = full
            } else {
                // A newer reload owns the other games. Keep only this Epic list, so start()'s auto-play finds Epic ids.
                library = (library.filter { $0.source != .epic } + full.filter { $0.source == .epic }).sorted(by: LibraryIndex.titleOrder)
            }
            LiveBridge.log("library: \(library.count) games")
        } catch {
            errorMessage = "Could not read the library. \(error.localizedDescription)"
        }
    }

    func play(_ id: String) async {
        guard let entry = library.first(where: { $0.id == id }) else {
            errorMessage = "No game has the id \(id)."
            return
        }
        guard running[id] == nil else { return }
        LiveBridge.log("play \(id) \"\(entry.title)\"")
        let game = RunningGame(entry: entry)
        running[id] = game
        do {
            game.attach(try await bridge.play(entry, paths: paths))
            LiveBridge.log("play \(id): Wine started")
            watch(game)
            offerReportOnCrash(game)
        } catch {
            running[id] = nil
            errorMessage = "Could not start \(entry.title). \(error.localizedDescription)"
        }
    }

    /// Takes the game out of its bottle's bottle.json. With `deleteBottle`, and when the game owns the
    /// bottle, deletes the whole bottle instead. Files outside the bottle are never touched.
    func remove(_ entry: LibraryEntry, deleteBottle: Bool) async {
        guard entry.isRemovable, running[entry.id] == nil, let bottle = entry.bottle, let programID = entry.programID else {
            LiveBridge.log("remove \(entry.id): refused (removable \(entry.isRemovable), running \(running[entry.id] != nil))")
            return
        }
        LiveBridge.log("remove \(entry.id): deleteBottle \(deleteBottle), ownsBottle \(ownsBottle(entry))")
        do {
            // Delete first: it refuses while Wine runs, and then bottle.json still lists the game.
            if deleteBottle, ownsBottle(entry) {
                try await BottleStore(paths: paths).delete(bottle)
                LiveBridge.log("remove \(entry.id): bottle \(bottle) deleted")
            } else {
                let left = try LocalGameImporter(paths: paths).unregister(programID: programID, in: bottle)
                LiveBridge.log("remove \(entry.id): program removed from \(bottle), \(left) left")
            }
        } catch {
            errorMessage = "Could not remove \(entry.title). \(error.localizedDescription)"
        }
        await reload()
    }

    /// True when the game is the only program in its bottle, so Remove can offer to delete the bottle.
    /// Never for the shared Steam and Epic bottles: their store games are not in bottle.json.
    func ownsBottle(_ entry: LibraryEntry) -> Bool {
        guard let bottle = entry.bottle, let programID = entry.programID,
              bottle != SteamClient.bottleName, bottle != EpicBottle.name else { return false }
        return (try? BottleStore(paths: paths).load(bottle))?.programs.map(\.id) == [programID]
    }
}
