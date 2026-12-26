// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: library + play (T1.7).

import AppKit
import SwiftUI

/// The strip at the bottom of the window. It shows each running game with Stop and the end of its log.
/// It is empty, and takes no space, when no game runs.
struct ActivityStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let games = model.running.values.sorted { $0.entry.title.localizedStandardCompare($1.entry.title) == .orderedAscending }
        if !games.isEmpty {
            VStack(spacing: 0) {
                Divider()
                ForEach(games, id: \.entry.id) { GameActivityRow(game: $0) }
            }
            .background(.bar)
        }
    }
}

private struct GameActivityRow: View {
    @Environment(AppModel.self) private var model
    let game: RunningGame

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if game.phase != .running { ProgressView().controlSize(.small) }
                Text(game.entry.title).font(.headline)
                Text(game.phase.label).foregroundStyle(.secondary)
                Spacer()
                if let log = game.program?.logURL {
                    Button("Show Log") { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                }
                Button("Stop", systemImage: "stop.fill") { Task { await model.stop(game.entry.id) } }
                    .disabled(game.phase != .running)
            }
            LogLines(lines: game.tail)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// Log lines in a small fixed-width font, one screen line each.
struct LogLines: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element).lineLimit(1).truncationMode(.tail) }
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Last log lines")
        }
    }
}
