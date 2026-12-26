// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: library + play (T1.7). A started game, Stop, and the quit prompt while Wine runs.

import AppKit
import Observation
import OssoverKit
import SwiftUI

/// The menu bar menu while a game runs: Stop for each game, and a way back to the Ossover window.
struct RunningGamesMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(model.running.values.sorted { $0.entry.title < $1.entry.title }, id: \.entry.id) { game in
            Button("Stop \(game.entry.title)") { Task { await model.stop(game.entry.id) } }
                .disabled(game.phase != .running)
        }
        Divider()
        Button("Open Ossover") {
            openWindow(id: "main")
            NSApp.activate()
        }
    }
}

/// A game this app started. It stays in `AppModel.running` until Wine has exited.
@Observable @MainActor
final class RunningGame {
    enum Phase {
        case starting, running, stopping

        var label: String {
            switch self {
            case .starting: "Starting…"
            case .running: "Running"
            case .stopping: "Stopping…"
            }
        }
    }

    let entry: LibraryEntry
    var phase = Phase.starting
    private(set) var program: RunningProgram?
    /// The last lines of the game's log. `follow` updates them once a second.
    private(set) var tail: [String] = []

    init(entry: LibraryEntry) {
        self.entry = entry
    }

    func attach(_ program: RunningProgram) {
        self.program = program
        if phase == .starting { phase = .running }
    }

    /// Returns when the first Wine process has exited and the bottle has no Wine process left.
    /// The bottle check keeps a game that a launcher started, after the launcher exits.
    func follow(layout: BottleLayout) async {
        guard let program else { return }
        while !Task.isCancelled {
            tail = LogTail.lines(of: program.logURL)
            if !program.isRunning, !((try? await WineServer.isRunning(layout: layout)) ?? false) { return }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

extension AppModel {
    /// Follows a started game and removes it from `running` when Wine has exited.
    func watch(_ game: RunningGame) {
        guard let bottle = game.entry.bottle else { return }
        let layout = paths.bottleLayout(bottle)
        Task {
            await game.follow(layout: layout)
            LiveBridge.log("exit \(game.entry.id): no Wine process left")
            if running[game.entry.id] === game { running[game.entry.id] = nil }
        }
    }

    /// Stops every Wine process in the game's bottle (`WineServer.shutdown`). Unsaved game progress is lost.
    func stop(_ id: String) async {
        guard let game = running[id], game.phase == .running, let bottle = game.entry.bottle else { return }
        game.phase = .stopping
        LiveBridge.log("stop \(id) requested")
        do {
            let report = try await PlaySession.open(bottle, paths: paths).stop()
            LiveBridge.log("stop \(bottle): \(report.summary)")
        } catch {
            game.phase = .running
            errorMessage = "Could not stop \(game.entry.title). \(error.localizedDescription)"
        }
    }

    func stopAll() async {
        for id in Array(running.keys) { await stop(id) }
    }
}

extension AppDelegate {
    /// Asks before quitting while a game runs. A game left running keeps going without the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !model.running.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A game is still running"
        alert.informativeText = "Stop the game, or leave it running and quit Ossover. Stop ends the game at once. Unsaved progress is lost."
        alert.addButton(withTitle: "Stop Game and Quit")
        alert.addButton(withTitle: "Leave Running and Quit")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task {
                await model.stopAll()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }
}
