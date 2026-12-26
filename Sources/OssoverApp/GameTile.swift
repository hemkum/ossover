// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: library (T1.6).

import SwiftUI

/// One game in the library grid: cover, title, source or state, and the main button.
/// A click on the cover or the title opens the game page.
struct GameTile: View {
    @Environment(AppModel.self) private var model
    let entry: LibraryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: entry) {
                VStack(alignment: .leading, spacing: 4) {
                    CoverImage(title: entry.title, url: entry.coverURL)
                    Text(entry.title).font(.headline).lineLimit(1)
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            PlayButton(entry: entry).controlSize(.small)
        }
        .contextMenu {
            if entry.isRemovable {
                Button("Remove from Library…", systemImage: "trash") { model.removeRequest = entry }
                    .disabled(model.running[entry.id] != nil)
            }
        }
    }

    private var caption: String {
        if let game = model.running[entry.id] { return game.phase.label }
        return entry.isInstalled ? entry.originLabel : "\(entry.originLabel), not installed"
    }
}
