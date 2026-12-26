// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: Steam (T4).

import OssoverKit
import SwiftUI

/// Steam: install the Windows Steam client in the "steam" bottle, then show its games.
/// The user types the Steam password only into Steam's own window. Ossover never sees it.
struct SteamView: View {
    @Environment(AppModel.self) private var app
    private var steam: SteamModel { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if let message = steam.errorMessage {
                ErrorBanner(message: message) { steam.errorMessage = nil }
                if steam.installerChanged {
                    Button("Report a Problem…") { app.showReport = true }.padding(.vertical, 8)
                }
            }
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Steam")
        .toolbar {
            if steam.phase == .ready || steam.phase == .starting {
                // Title and icon: an icon alone is easy to miss, and this is the page's main action.
                if steam.isRunning {
                    Button("Stop Steam", systemImage: "stop.circle") { Task { await steam.stop(paths: app.paths, appModel: app) } }
                        .labelStyle(.titleAndIcon)
                } else {
                    Button("Open Steam", systemImage: "play.circle") { Task { await steam.open(paths: app.paths, appModel: app) } }
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .task {
            await steam.refresh(paths: app.paths, appModel: app)
            await steam.autoSetUpIfAsked(paths: app.paths, appModel: app)
            // Steam changes its files on its own (sign-in, installs). Look again every few seconds while the page shows.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                await steam.refresh(paths: app.paths, appModel: app)
            }
        }
    }

    @ViewBuilder
    private var page: some View {
        switch steam.phase {
        case .checking:
            ProgressView()
        case .notSetUp:
            SteamSetUpPage { steam.startSetUp(paths: app.paths, appModel: app) }
        case let .settingUp(step, fraction):
            SteamSetUpProgress(current: step, fraction: fraction)
        case .starting, .ready:
            SteamGamesPage(steam: steam)
        }
    }
}

/// Before setup: what happens, and one button.
private struct SteamSetUpPage: View {
    let setUp: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Play your Steam games", systemImage: "cloud")
        } description: {
            Text("""
                Ossover installs the Windows version of Steam in its own bottle. \
                Then you sign in inside Steam's own window. Ossover never sees your Steam password.

                Setup downloads the Steam installer from Valve. On its first start, Steam updates itself. \
                In our test, setup took about 6 minutes.
                """)
        } actions: {
            Button("Set Up Steam", action: setUp)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }
}

/// During setup: the steps, with the current one highlighted.
private struct SteamSetUpProgress: View {
    let current: SteamClient.Step
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Setting up Steam").font(.title2.bold())
            ForEach(SteamClient.Step.allCases, id: \.self) { step in
                if step == current {
                    ProgressRow(title: step.title, detail: detail(step), fraction: fraction)
                } else {
                    Label(step.title, systemImage: step < current ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(step < current ? .primary : .secondary)
                }
            }
        }
        .frame(maxWidth: 460)
        .padding(32)
    }

    private func detail(_ step: SteamClient.Step) -> String? {
        switch step {
        case .prepareBottle: "Ossover sets up Windows 10 and the fonts and runtimes that Steam needs."
        case .installSteam: "The installer runs without a window."
        default: nil
        }
    }
}

/// After setup: Steam's state and the games.
private struct SteamGamesPage: View {
    @Environment(AppModel.self) private var app
    let steam: SteamModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            status.padding(20)
            Divider()
            if steam.games.isEmpty {
                ContentUnavailableView(
                    "No Steam games yet",
                    systemImage: "gamecontroller",
                    description: Text("Sign in inside the Steam window. Your games show here after Steam loads your library.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 20)], spacing: 24) {
                        ForEach(steam.games) { SteamGameTile(entry: $0, steam: steam) }
                    }
                    .padding(20)
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        if steam.phase == .starting {
            ProgressRow(title: "Steam is starting",
                        detail: "The first start downloads an update from Valve. The Steam window opens when it is done.")
        } else if steam.isRunning {
            Label("Steam is running. Sign in inside the Steam window. If you do not see it, look for it in the Dock.",
                  systemImage: "checkmark.circle")
        } else {
            Label("Steam is not running. Open Steam to sign in or to install games.", systemImage: "moon.zzz")
        }
    }
}

/// One Steam game: cover, title and one button.
private struct SteamGameTile: View {
    @Environment(AppModel.self) private var app
    let entry: LibraryEntry
    let steam: SteamModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(title: entry.title, url: entry.coverURL)
            Text(entry.title).font(.headline).lineLimit(1)
            switch entry.installState {
            case .installed:
                Button("Play") { Task { await app.play(entry.id) } }
            case .installing(let progress):
                if let progress {
                    ProgressView(value: progress) { Text("Installing in Steam").font(.caption) }
                } else {
                    ProgressView { Text("Installing in Steam").font(.caption) }.progressViewStyle(.linear)
                }
            case .notInstalled:
                Button("Install") {
                    guard let appID = entry.steamAppID else { return }
                    Task { await steam.install(appID, paths: app.paths, appModel: app) }
                }
            }
        }
    }
}
