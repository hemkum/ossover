// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: library (T1.6).

import SwiftUI

/// The filter chips above the grid. Steam, Epic and Local split games by where they come from;
/// Installed shows every installed game, from any of them.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All", steam = "Steam", epic = "Epic", local = "Local", installed = "Installed"

    var id: Self { self }

    func includes(_ entry: LibraryEntry) -> Bool {
        switch self {
        case .all: true
        case .installed: entry.isInstalled
        case .steam, .epic, .local: entry.originLabel == rawValue
        }
    }
}

/// All games in one grid, with filter chips and search. A click on a tile opens the game page.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = LibraryFilter.all
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if model.library.isEmpty && model.isLoading {
                    ProgressView("Loading your games").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.library.isEmpty {
                    ContentUnavailableView {
                        Label("No games yet", systemImage: "gamecontroller")
                    } description: {
                        Text("Add a game from Steam, Epic or a file on this Mac.")
                    } actions: {
                        Button("Add Game") { model.selection = .addGame }
                    }
                } else {
                    VStack(spacing: 0) {
                        Picker("Show", selection: $filter) {
                            ForEach(LibraryFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .padding(.top, 12)
                        grid
                    }
                }
            }
            .navigationTitle("Library")
            .searchable(text: $query, placement: .toolbar, prompt: "Search games")
            .navigationDestination(for: LibraryEntry.self) { GameDetailView(entry: $0) }
        }
    }

    private var shown: [LibraryEntry] {
        model.library.filter { filter.includes($0) && (query.isEmpty || $0.title.localizedStandardContains(query)) }
    }

    @ViewBuilder
    private var grid: some View {
        let entries = shown
        if entries.isEmpty && model.isLoading && filter == .epic && query.isEmpty {
            ProgressView("Loading your games").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            if query.isEmpty {
                ContentUnavailableView("No games here", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("No game matches the filter \(filter.rawValue)."))
            } else {
                ContentUnavailableView.search(text: query)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 20)], spacing: 24) {
                    ForEach(entries) { GameTile(entry: $0) }
                }
                .padding(20)
            }
        }
    }
}
