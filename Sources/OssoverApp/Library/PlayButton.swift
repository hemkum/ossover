// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: library + play (T1.6, T1.7).

import SwiftUI

/// The main button of a game: Install, Installing n%, Play, or Stop while the game runs.
struct PlayButton: View {
    @Environment(AppModel.self) private var model
    let entry: LibraryEntry

    var body: some View {
        if let game = model.running[entry.id] {
            if game.phase == .running {
                Button("Stop", systemImage: "stop.fill") { Task { await model.stop(entry.id) } }
            } else {
                Label { Text(game.phase.label) } icon: { ProgressView().controlSize(.small) }
            }
        } else {
            switch entry.installState {
            case .installed:
                Button("Play", systemImage: "play.fill") { Task { await model.play(entry.id) } }
                    .buttonStyle(.borderedProminent)
            case .installing(let progress):
                VStack(alignment: .leading, spacing: 2) {
                    Text(progress.map { "Installing \(Int(($0 * 100).rounded()))%" } ?? "Installing…").font(.caption)
                    ProgressView(value: progress).progressViewStyle(.linear)
                }
            case .notInstalled:
                // shortcut: Install opens the store page; call the store's install action when T3/T4 add one to AppModel.
                Button("Install", systemImage: "arrow.down.circle") {
                    model.selection = switch entry.source {
                    case .steam: .steam
                    case .epic: .epic
                    case .pin, .local: .addGame
                    }
                }
            }
        }
    }
}
