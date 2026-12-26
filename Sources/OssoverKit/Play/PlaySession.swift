// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A bottle with its engine resolved. The app and the CLI (`run`, `recipe apply`, `smoke`,
/// `bench`, `steam fetch`) start from it, so both use one launch path.
///
/// The launch steps, in order: `resolveRenderer`, `ensurePrefix`, `materialize`, `launch`.
/// `start` does all four. `stop` stops the bottle's wineserver and every process in it.
///
/// `log` callbacks get one line per message. A line that is a warning starts with "warning: ".
public struct PlaySession: Sendable {
    public typealias Log = @Sendable (String) -> Void

    public let paths: OssoverPaths
    public let bottle: Bottle
    public let engine: Engine
    public let layout: BottleLayout

    public init(paths: OssoverPaths, bottle: Bottle, engine: Engine, layout: BottleLayout) {
        self.paths = paths
        self.bottle = bottle
        self.engine = engine
        self.layout = layout
    }

    /// Loads the bottle and its engine. Fails when the engine is not installed.
    public static func open(_ name: String, paths: OssoverPaths) throws -> PlaySession {
        let store = BottleStore(paths: paths)
        let bottle = try store.load(name)
        let engine = try EngineStore(paths: paths).engine(bottle.engineID)
        guard engine.isInstalled else {
            throw OssoverError.missing("engine \(bottle.engineID) of bottle \(name) is not installed (wine at \(engine.wine.path))")
        }
        return PlaySession(paths: paths, bottle: bottle, engine: engine, layout: store.layout(name))
    }

    /// The same bottle with a fresh `bottle.json` (after a recipe or a settings change).
    public func reloaded() throws -> PlaySession {
        try PlaySession.open(bottle.name, paths: paths)
    }

    public var runner: WineRunner { WineRunner(engine: engine, bottle: bottle, layout: layout) }

    // MARK: Renderer

    /// Renderer packs this bottle may use: the engine's bundled ones plus installed packs whose
    /// files are complete and whose licence (D3DMetal) is accepted.
    public func availablePacks() -> [RendererPack] {
        RendererResolver.bundledPacks(engine: engine) + RendererStore(paths: paths).usable()
    }

    /// The bottle's renderer (or `override`) resolved against the engine; an installed but
    /// unaccepted D3DMetal pack is reported as a licence problem, not a missing pack.
    public func resolveRenderer(override: RendererChoice? = nil) throws -> RendererSelection {
        let choice = override ?? bottle.settings.renderer
        do {
            return try RendererResolver.resolve(choice: choice, engine: engine, packs: availablePacks())
        } catch let error as OssoverError {
            guard case .missing = error, choice.kind == .d3dmetal else { throw error }
            let store = RendererStore(paths: paths)
            if let pack = store.list().first(where: { $0.kind == .d3dmetal }), let reason = store.unusableReason(pack) {
                throw OssoverError.licenceNotAccepted("D3DMetal pack \(pack.id): \(reason) (ossover renderer accept \(pack.id))")
            }
            throw error
        }
    }

    /// Places the overlay for `selection` (strategy B copies into system32; C and wined3d touch
    /// nothing). Each note goes to `log` as "renderer: <note>".
    @discardableResult
    public func materialize(_ selection: RendererSelection, log: Log? = nil) throws -> Materialization {
        let result = try RendererMaterializer.prepare(bottle: bottle, layout: layout, engine: engine, selection: selection)
        for note in result.notes { log?("renderer: \(note)") }
        return result
    }

    // MARK: Prefix and sync

    /// `wineboot` + settings when the prefix has never been booted, and the same idempotent steps
    /// again when `bottle.json`'s engine stamp no longer names this engine id + version
    /// (`BottleStore.ensureInitialized`, REA L-42). The new stamp goes to `bottle.json`; this
    /// session's `bottle` copy stays as loaded (a launch does not read the stamp, and
    /// `Bottle.save` keeps the newer stamp on disk if this copy is saved later).
    /// `stopLiveProcesses` stops a live prefix that must be re-initialised instead of refusing.
    /// The init report's notes go to `log` as warnings.
    @discardableResult
    public func ensurePrefix(stopLiveProcesses: Bool = false, bootWait: TimeInterval = WineServer.bootWait,
                             log: Log? = nil) async throws -> BottleStore.InitializationResult {
        let result = try await BottleStore(paths: paths).ensureInitialized(bottle, engine: engine, stopLiveProcesses: stopLiveProcesses,
                                                                           bootWait: bootWait, log: log)
        for note in result.report?.notes ?? [] { log?("warning: \(note)") }
        return result
    }

    /// Set when the engine cannot give the bottle the sync it asks for.
    public var syncWarning: String? {
        let effective = WineEnvironment.effectiveSync(bottle.settings.sync, capabilities: engine.capabilities)
        guard effective != bottle.settings.sync else { return nil }
        return "bottle asks for \(bottle.settings.sync.rawValue) but engine \(engine.id) lacks it; launches use \(effective.rawValue)"
    }

    // MARK: Play

    /// The whole play path: boot or re-initialise the prefix when needed, place the renderer
    /// overlay, then start `program`. `renderer` defaults to the bottle's setting. A wineserver
    /// that already runs for the bottle is reused. `restartServer` stops a live server instead of
    /// refusing when its sync mode differs or the prefix must be re-initialised. The wine output
    /// streams to `onOutput` as it arrives; it is also in the program's log file.
    public func start(_ program: Program, renderer: RendererSelection? = nil, extra: [String: String] = [:],
                      restartServer: Bool = false, bootWait: TimeInterval = WineServer.bootWait,
                      log: Log? = nil, onOutput: (@Sendable (Data) -> Void)? = nil) async throws -> RunningProgram {
        let selection = try renderer ?? resolveRenderer()
        let prefix = try await ensurePrefix(stopLiveProcesses: restartServer, bootWait: bootWait, log: log)
        if !prefix.ran, let server = prefix.runningWineserver {
            log?("wineserver (pid \(server.pid)) already runs for bottle \(bottle.name); reusing it")
        }
        if let syncWarning { log?("warning: \(syncWarning)") }
        try materialize(selection, log: log)
        log?("renderer: \(selection.summary)")
        return try await runner.launch(program: program, renderer: selection, extra: extra, restartServer: restartServer,
                                       onOutput: onOutput)
    }

    /// Stops the bottle's wineserver and every Wine process of the bottle (`wineserver -k`, `-w`,
    /// then signals).
    @discardableResult
    public func stop() async throws -> WineServer.ShutdownReport {
        try await runner.shutdown()
    }

    // MARK: Programs

    /// A program of the bottle by id, or an ad-hoc one for an exe given as a Windows or Unix
    /// path. `arguments` are appended to the program's own.
    public func program(_ reference: String, arguments: [String] = []) throws -> Program {
        if var program = bottle.program(id: reference) {
            program.args += arguments
            return program
        }
        let exe = try Self.executableReference(reference, driveC: layout.driveC)
        let name = (exe.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last).map(String.init) ?? exe
        return Program(id: Program.slug((name as NSString).deletingPathExtension), name: name, exe: exe, args: arguments)
    }

    /// Turns what the user typed into a `Program.exe`: a Windows path stays one, a Unix path is
    /// made absolute, a path relative to `drive_c` becomes `C:\...`.
    public static func executableReference(_ reference: String, driveC: URL) throws -> String {
        let fm = FileManager.default
        if WindowsPath.isAbsolute(reference) { return reference }
        if reference.hasPrefix("/") || reference.hasPrefix("~") || reference.hasPrefix(".") {
            let expanded = NSString(string: reference).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)).standardizedFileURL
            guard fm.fileExists(atPath: url.path) else { throw OssoverError.missing("executable \(url.path)") }
            return url.path
        }
        let inPrefix = driveC.appending(path: WindowsPath.normalize(reference).replacingOccurrences(of: "\\", with: "/"))
        if fm.fileExists(atPath: inPrefix.path) { return WindowsPath.join("C:\\", reference) }
        throw OssoverError.missing("program '\(reference)': not a program id of this bottle and not a file (give a Windows path like C:\\Games\\x.exe, a Unix path, or a path under drive_c)")
    }
}
