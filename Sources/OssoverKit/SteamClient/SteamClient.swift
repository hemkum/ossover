// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// The Windows Steam client in one shared bottle named "steam" (docs/app-design.md §2.2, route b).
///
/// All Steam games run in this bottle, because a game must run under the client's wineserver.
/// The user signs in inside Steam's own window. Ossover never sees or stores the Steam password.
///
/// - Set up: create the bottle, apply `recipes/steam.json`, download the pinned `SteamSetup.exe`, run it with `/S`,
///   then start Steam.
/// - Install: `steam.exe steam://install/<appid>`. Steam shows its own install dialog.
/// - Play: `steam.exe -silent -applaunch <appid>`. The client stays in the background.
public struct SteamClient: Sendable {
    public static let bottleName = "steam"
    /// The id in `recipes/steam.json`.
    public static let recipeID = "steam-client"
    public static let recipeFileName = "steam.json"
    /// `tools/steam-setup.json`: Valve's installer, pinned by URL, SHA-256 and size.
    public static let installerManifestPath = "tools/steam-setup.json"
    public static let installerArguments = ["/S"]
    public static let programID = "steam"
    public static let windowsExe = #"C:\Program Files (x86)\Steam\steam.exe"#

    /// True for the Steam client's own program. The library hides it: the Steam page starts the client.
    public static func isClient(bottle: String, program: String) -> Bool {
        bottle == bottleName && program == programID
    }

    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    public var layout: BottleLayout { paths.bottleLayout(Self.bottleName) }
    /// `drive_c/Program Files (x86)/Steam`.
    public var root: URL { layout.driveC.appending(path: "Program Files (x86)/Steam", directoryHint: .isDirectory) }
    public var isBottleCreated: Bool { layout.exists }
    /// True when the installer put `steam.exe` into the bottle. The installer writes `Steam.exe`; both names count on a case-sensitive volume.
    public var isInstalled: Bool {
        ["steam.exe", "Steam.exe"].contains { FileManager.default.fileExists(atPath: root.appending(path: $0).path) }
    }

    // MARK: Set up

    /// The setup steps, in order. The app shows them as a list.
    public enum Step: Int, CaseIterable, Sendable, Comparable {
        case createBottle, prepareBottle, downloadInstaller, installSteam, startSteam

        public var title: String {
            switch self {
            case .createBottle: "Create the Steam bottle"
            case .prepareBottle: "Prepare Windows for Steam"
            case .downloadInstaller: "Download the Steam installer from Valve"
            case .installSteam: "Install Steam"
            case .startSteam: "Start Steam"
            }
        }

        public static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    /// `fraction` is 0...1 when known, else nil.
    public typealias Progress = @Sendable (_ step: Step, _ fraction: Double?) -> Void

    public enum Failure: Error, Equatable, LocalizedError {
        case noEngine
        /// The downloaded installer does not match the pin in `tools/steam-setup.json`.
        case installerChanged(String)
        /// The installer ended, but `steam.exe` is not in the bottle.
        case installFailed(status: Int32, log: String)

        public var errorDescription: String? {
            switch self {
            case .noEngine:
                "No Wine engine is installed. Finish the setup assistant first."
            case .installerChanged(let detail):
                "Valve changed the Steam installer. Ossover runs only the installer that it checked, so it stopped. "
                    + "Use Report a Problem so that the check can be updated. (\(detail))"
            case let .installFailed(status, log):
                "The Steam installer stopped with status \(status), and Steam is not in the bottle. Log: \(log)"
            }
        }
    }

    /// Does every step that is not done yet, then starts Steam. A second call continues where the first one stopped.
    /// It applies the recipe again when `recipes/steam.json` changed since the last run (another fingerprint).
    /// `resources` is the folder with `recipes/` and `tools/` (`ResourceLocator.require()`).
    /// Returns the running Steam client. Steam's first start updates the client before its sign-in window opens.
    public func setUp(resources: URL, engineID: String? = nil, log: PlaySession.Log? = nil,
                      progress: Progress? = nil) async throws -> RunningProgram {
        progress?(.createBottle, nil)
        if !isBottleCreated {
            let id = try engineID ?? defaultEngineID()
            let engine = try EngineStore(paths: paths).engine(id)
            try BottleStore(paths: paths).create(name: Self.bottleName, engineID: id,
                                                 settings: BottleDefaults.settings(for: engine.capabilities, paths: paths))
            log?("steam: created bottle \(Self.bottleName) with engine \(id)")
        }

        progress?(.prepareBottle, nil)
        var session = try PlaySession.open(Self.bottleName, paths: paths)
        let recipe = try Recipe.load(from: ResourceLocator.recipes(in: resources).appending(path: Self.recipeFileName))
        let applied = session.bottle.recipeHistory.last { $0.id == Self.recipeID }?.version
        if try applied != RecipeEngine.fingerprint(of: recipe) {
            try await applyRecipe(recipe, session: session, log: log)
            session = try session.reloaded()
        }

        if !isInstalled {
            progress?(.downloadInstaller, nil)
            let installer = try await downloadInstaller(resources: resources) { progress?(.downloadInstaller, $0.fraction) }
            progress?(.installSteam, nil)
            let program = Program(id: "steam-setup", name: "Steam Setup", exe: installer.path, args: Self.installerArguments)
            let running = try await session.start(program, log: log)
            let status = await running.wait()
            log?("steam: installer exited with status \(status)")
            guard isInstalled else { throw Failure.installFailed(status: status, log: running.logURL.path) }
        }

        progress?(.startSteam, nil)
        return try await start(log: log)
    }

    /// The engine for a new Steam bottle: the setup assistant's default when it is installed, else the first installed one.
    func defaultEngineID() throws -> String {
        let installed = paths.installedEngineIDs().sorted()
        if let preferred = try? SetupEngine.defaultManifest().id, installed.contains(preferred) { return preferred }
        guard let first = installed.first else { throw Failure.noEngine }
        return first
    }

    /// Plans and applies the Steam recipe, then stops the bottle's wineserver, as `ossover recipe apply` does.
    func applyRecipe(_ recipe: Recipe, session: PlaySession, log: PlaySession.Log?) async throws {
        try await session.ensurePrefix(log: log)
        let installed = Set(session.availablePacks().map(\.kind)).union([.wined3d])
        let actions = try RecipeEngine.plan(recipe, bottle: session.bottle, engine: session.engine, paths: paths,
                                            installedRenderers: installed,
                                            userName: Prefix.userName(layout: session.layout, engine: session.engine))
        let report = try await RecipeEngine.apply(actions, recipe: recipe, bottle: session.bottle, engine: session.engine,
                                                  paths: paths, wine: RecipeOperations(runner: session.runner, paths: paths, log: log),
                                                  log: log)
        for line in report.skipped { log?("warning: skipped: \(line)") }
        // Decision 19: a wineserver of the old sync mode must not serve the next launch.
        try await session.runner.shutdown()
    }

    func downloadInstaller(resources: URL, progress: DownloadProgressHandler?) async throws -> URL {
        try await fetchInstaller(try Self.installerSource(resources: resources), progress: progress)
    }

    /// The verified installer in `downloads/`. Throws `Failure.installerChanged` when Valve's file is not the pinned one.
    func fetchInstaller(_ source: ArtifactSource, progress: DownloadProgressHandler? = nil) async throws -> URL {
        do {
            return try await Download.fetch(source, into: paths.downloads, progress: progress)
        } catch OssoverError.checksumMismatch(let file, let expected, let actual) {
            throw Failure.installerChanged("\(file): expected \(expected), got \(actual)")
        }
    }

    /// The `source` of `tools/steam-setup.json` (`ossover.tool/1`).
    public static func installerSource(resources: URL) throws -> ArtifactSource {
        struct Tool: Decodable { let source: ArtifactSource }
        return try JSONDocument.load(Tool.self, from: resources.appending(path: installerManifestPath)).source
    }

    // MARK: Run

    /// Starts `steam.exe` with `arguments`. When Steam already runs, the new `steam.exe` hands the arguments
    /// to the running client and exits.
    @discardableResult
    public func start(arguments: [String] = [], log: PlaySession.Log? = nil) async throws -> RunningProgram {
        let session = try PlaySession.open(Self.bottleName, paths: paths)
        restoreRecipeCopies(session: session, log: log)
        var program = session.bottle.program(id: Self.programID)
            ?? Program(id: Self.programID, name: "Steam", exe: Self.windowsExe, launchMode: .start)
        program.args += arguments
        return try await session.start(program, log: log)
    }

    /// A Steam client update may remove the DLLs that `recipes/steam.json` puts in `bin/cef/cef.win64`.
    /// This places the recipe's missing `copy` files again. A failure is logged; Steam starts anyway.
    func restoreRecipeCopies(session: PlaySession, log: PlaySession.Log?) {
        guard isInstalled, let resources = ResourceLocator.locate() else { return }
        do {
            let recipe = try Recipe.load(from: ResourceLocator.recipes(in: resources).appending(path: Self.recipeFileName))
            let actions = try RecipeEngine.plan(recipe, bottle: session.bottle, engine: session.engine, paths: paths,
                                                installedRenderers: Set(session.availablePacks().map(\.kind)).union([.wined3d]),
                                                userName: Prefix.userName(layout: session.layout, engine: session.engine))
            for url in try Self.restoreMissingCopies(actions) { log?("steam: placed \(url.lastPathComponent) again in \(url.deletingLastPathComponent().path)") }
        } catch {
            log?("warning: steam: cannot check the recipe's copied files: \(error)")
        }
    }

    /// Copies each `copyFile` action whose target is missing. Returns the targets it wrote.
    @discardableResult
    static func restoreMissingCopies(_ actions: [RecipeAction]) throws -> [URL] {
        let fm = FileManager.default
        var placed: [URL] = []
        for case let .copyFile(from, to) in actions where !fm.fileExists(atPath: to.path) && fm.fileExists(atPath: from.path) {
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: to)
            placed.append(to)
        }
        return placed
    }

    /// Opens Steam's own install dialog for `appID`.
    @discardableResult
    public func install(appID: Int, log: PlaySession.Log? = nil) async throws -> RunningProgram {
        try await start(arguments: Self.installArguments(appID: appID), log: log)
    }

    /// Starts the game through Steam. The Steam window stays closed.
    @discardableResult
    public func play(appID: Int, log: PlaySession.Log? = nil) async throws -> RunningProgram {
        try await start(arguments: Self.playArguments(appID: appID), log: log)
    }

    public static func installArguments(appID: Int) -> [String] { ["steam://install/\(appID)"] }
    public static func playArguments(appID: Int) -> [String] { ["-silent", "-applaunch", String(appID)] }

    /// Stops Steam, its games and the bottle's wineserver.
    @discardableResult
    public func stop() async throws -> WineServer.ShutdownReport {
        try await PlaySession.open(Self.bottleName, paths: paths).stop()
    }

    /// The bottle's wineserver and the Wine processes that `WineServer.liveProcesses` can see. Empty when the bottle does not run.
    public func processes() async -> [ProcessEntry] {
        guard isBottleCreated else { return [] }
        let engineRoot = (try? PlaySession.open(Self.bottleName, paths: paths))?.engine.root
        return (try? await WineServer.liveProcesses(layout: layout, engineRoot: engineRoot)) ?? []
    }

    /// True when the bottle runs. Steam and its games are the only programs in this bottle.
    /// Wine renames Steam's processes to `C:\Program Files (x86)\Steam\…`, so the bottle's wineserver is the test.
    public func isRunning() async -> Bool {
        await !processes().isEmpty
    }

    /// Steam's sign-in window or main window, or nil. Both belong to `steamwebhelper.exe`.
    /// The update dialog of the first start belongs to `steam.exe`, so it does not count.
    /// The size is not checked: with Stage Manager on, a window of an app in the side strip reports the thumbnail's size.
    public func mainWindow() async -> WindowInfo? {
        guard await isRunning(), let table = try? await ProcessTable.list() else { return nil }
        // shortcut: matches every Windows Steam on this Mac by its renamed command line; also check the prefix if a second bottle gets Steam.
        let pids = Set(table.filter { Self.isWebHelper($0.commandWithoutEnvironment) }.map(\.pid))
        return pids.isEmpty ? nil : WindowProbe.windows(ownedByAny: pids, minimumSize: CGSize(width: 1, height: 1)).first
    }

    /// Steam's `steamwebhelper.exe`, which Wine renamed to its Windows path. It draws Steam's sign-in and main windows.
    static func isWebHelper(_ command: String) -> Bool {
        let command = command.lowercased()
        return command.hasPrefix(#"c:\program files (x86)\steam\"#) && command.contains("steamwebhelper.exe")
    }
}

/// The recipe's Wine steps (`winecfg -v`, `reg add`, winetricks) for the app. The CLI has its own copy with
/// console output (Sources/ossover/WineAdapters.swift).
struct RecipeOperations: RecipeWineOperations {
    let runner: WineRunner
    let paths: OssoverPaths
    let log: PlaySession.Log?

    func setWindowsVersion(_ version: WindowsVersion) async throws {
        try await WinVersion.set(version, runner: runner)
    }

    func registryAdd(key: String, name: String, type: RegistryValueType, data: String) async throws {
        try await Registry(runner: runner).add(key: key, name: name, type: type, data: data)
    }

    func winetricks(verbs: [String]) async throws {
        let file = try await Winetricks.run(verbs: verbs, engine: runner.engine, bottle: runner.bottle, layout: runner.layout, paths: paths)
        log?("winetricks log: \(file.path)")
    }
}
