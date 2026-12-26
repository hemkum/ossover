// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import OssoverKit

/// The Wine stage's running program is what the bench harness watches.
extension RunningProgram: LaunchedProcess {}

/// Starts bottle programs through `WineRunner` for `BenchHarness` (smoke, bench). The renderer
/// overlay is materialised once by the command before the harness runs; every launch then gets
/// the same selection. Shutdown is the plan's `wineserver -k` → `-w` → signals.
struct WineProgramLauncher: ProgramLauncher {
    let engine: Engine
    let bottle: Bottle
    let renderer: RendererSelection

    func launch(_ request: LaunchRequest) async throws -> any LaunchedProcess {
        let runner = WineRunner(engine: engine, bottle: request.bottle, layout: request.layout)
        return try await runner.launch(program: request.program, renderer: renderer, extra: request.extraEnvironment,
                                       logFile: request.logFile)
    }

    func shutdown(_ layout: BottleLayout) async throws {
        let report = try await WineServer.shutdown(engine: engine, bottle: bottle, layout: layout)
        Console.note(report.summary)
    }
}

/// `RecipeEngine`'s Wine operations on top of `WinVersion`, `Registry` and `Winetricks`.
struct WineRecipeOperations: RecipeWineOperations {
    let runner: WineRunner
    let paths: OssoverPaths
    /// Winetricks output goes to stdout when set (the verbs take minutes).
    let streamWinetricks: Bool

    func setWindowsVersion(_ version: WindowsVersion) async throws {
        try await WinVersion.set(version, runner: runner)
    }

    func registryAdd(key: String, name: String, type: RegistryValueType, data: String) async throws {
        try await Registry(runner: runner).add(key: key, name: name, type: type, data: data)
    }

    func winetricks(verbs: [String]) async throws {
        let onOutput: (@Sendable (Data) -> Void)? = streamWinetricks ? { @Sendable data in Console.stream(data) } : nil
        let log = try await Winetricks.run(verbs: verbs, engine: runner.engine, bottle: runner.bottle, layout: runner.layout,
                                           paths: paths, onOutput: onOutput)
        Console.note("winetricks log: \(log.path)")
    }
}

extension PlaySession {
    /// Warns on stderr when the engine cannot give the bottle the sync it asks for.
    func warnAboutSync() {
        if let syncWarning { Console.warn(syncWarning) }
    }
}

/// Runs `body` as a task that Ctrl-C cancels: the harness's sleeps throw `.cancelled`, which
/// routes through its `end(live)` (program, wineserver, log stream) and `defer`s (caffeinate)
/// before the error surfaces here as exit status 1.
func withInterruptCancellation<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let task = Task { try await body() }
    let interrupt = InterruptGuard { task.cancel() }
    defer { interrupt.cancel() }
    do {
        return try await task.value
    } catch {
        if interrupt.wasInterrupted {
            Console.note("interrupted; the program and the bottle's wineserver were stopped")
            throw failure()
        }
        throw error
    }
}

/// Ctrl-C while a program runs: ends the program instead of leaving it attached to a dead pipe.
final class InterruptGuard: @unchecked Sendable {
    private let source: DispatchSourceSignal
    private let lock = NSLock()
    private var interrupted = false

    init(onInterrupt: @escaping @Sendable () -> Void) {
        signal(SIGINT, SIG_IGN)
        source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { [weak self] in
            self?.mark()
            onInterrupt()
        }
        source.resume()
    }

    private func mark() {
        lock.lock()
        interrupted = true
        lock.unlock()
    }

    var wasInterrupted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return interrupted
    }

    func cancel() {
        source.cancel()
        signal(SIGINT, SIG_DFL)
    }
}
