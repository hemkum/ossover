// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: Epic (T3).

import OssoverKit
import SwiftUI

/// Epic Games: sign in on Epic's own web page, then install and play the account's games.
/// Legendary does the Epic work. The user types the Epic password only into Epic's page.
/// Ossover never sees or stores it.
struct EpicView: View {
    @Environment(AppModel.self) private var app
    @State private var showSignIn = false

    var body: some View {
        let epic = EpicModel.shared(app)
        VStack(spacing: 0) {
            if let task = epic.task {
                ProgressRow(title: task, fraction: epic.taskFraction).padding()
            }
            if epic.isSignedIn {
                EpicGameList(epic: epic)
            } else {
                EpicConnectPage(epic: epic) { showSignIn = true }
            }
        }
        .navigationTitle("Epic Games")
        .toolbar {
            if epic.isSignedIn {
                if app.isLoading {
                    ProgressView().controlSize(.small).help("Loading the Epic list")
                }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await app.reload() } }
                    .disabled(app.isLoading)
                Button("Sign Out") { Task { await epic.signOut() } }
                    .disabled(!epic.queue.isEmpty)
            }
        }
        .sheet(isPresented: $showSignIn) {
            EpicSignInView { code in Task { await epic.signIn(code: code) } }
        }
        .onAppear {
            epic.refresh()
            if UserDefaults.standard.bool(forKey: EpicModel.signInArgument) { showSignIn = true }
        }
    }
}

/// Shown before sign-in: what happens, the sign-in button and a paste fallback.
private struct EpicConnectPage: View {
    let epic: EpicModel
    let signIn: () -> Void
    @State private var pasted = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Connect Epic Games", systemImage: "bag").font(.largeTitle.bold())
                Text("Sign in with your Epic Games account. Your Epic games then show in the library. Ossover downloads each game from Epic and runs it in one shared bottle, named \"epic\".")
                Text("You type your password only on Epic's own page. Ossover does not see or keep it.")
                    .foregroundStyle(.secondary)
                Button("Sign In to Epic Games", systemImage: "person.crop.circle", action: signIn)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(epic.task != nil)

                DisclosureGroup("The sign-in page does not work") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Open Epic's sign-in page in your browser and sign in.")
                        Link(EpicSignIn.browserLoginURL.absoluteString, destination: EpicSignIn.browserLoginURL)
                        Text("2. The page then shows some text with \"authorizationCode\". Copy all of it.")
                        Text("3. Paste it here.")
                        HStack {
                            SecureField("Code", text: $pasted)
                                .textFieldStyle(.roundedBorder)
                            Button("Sign In") {
                                guard let code = EpicSignIn.code(fromPasted: pasted) else { return }
                                pasted = ""
                                Task { await epic.signIn(code: code) }
                            }
                            .disabled(EpicSignIn.code(fromPasted: pasted) == nil || epic.task != nil)
                        }
                    }
                    .padding(.top, 8)
                }
                KnownLimits()
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(32)
        }
    }
}

/// The account's games with Install, progress and Play.
private struct EpicGameList: View {
    @Environment(AppModel.self) private var app
    let epic: EpicModel

    var body: some View {
        let games = epic.games
        if games.isEmpty && app.isLoading {
            ProgressView("Loading your Epic games. Epic can take up to a minute to answer.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if games.isEmpty {
            ContentUnavailableView {
                Label("No Epic games", systemImage: "bag")
            } description: {
                Text("This account has no Windows games, or the list did not load. Click Refresh to try again.")
            } actions: {
                Button("Refresh") { Task { await app.reload() } }.disabled(app.isLoading)
            }
        } else {
            // Same cover grid as the Steam and Library pages.
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 20)], spacing: 24) {
                    ForEach(games) { EpicGameTile(entry: $0, epic: epic) }
                }
                .padding(20)
                KnownLimits().frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }
    }
}

/// One Epic game: cover, title and one button or the download progress.
private struct EpicGameTile: View {
    @Environment(AppModel.self) private var app
    let entry: LibraryEntry
    let epic: EpicModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(title: entry.title, url: entry.coverURL)
            Text(entry.title).font(.headline).lineLimit(1).help(entry.title)
            // A reload resets queued games to not installed, so the queue is checked first.
            if epic.isQueued(entry) {
                Text("Waiting").font(.caption).foregroundStyle(.secondary)
            } else {
                state
            }
        }
    }

    @ViewBuilder
    private var state: some View {
        switch entry.installState {
        case .installed:
            Button("Play", systemImage: "play.fill") { Task { await app.play(entry.id) } }
                .buttonStyle(.borderedProminent)
        case .installing(let fraction):
            if let fraction {
                ProgressView(value: fraction) {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).font(.caption).monospacedDigit()
                }
            } else {
                ProgressView { Text("Starting").font(.caption) }.progressViewStyle(.linear)
            }
        case .notInstalled:
            Button("Install", systemImage: "arrow.down.circle") { epic.install(entry) }
        }
    }
}

/// What does not work yet. Shown on both Epic pages.
private struct KnownLimits: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Known limits").font(.headline)
            Text("• Epic's overlay (EOS) does not run. A game that needs it for sign-in or online play may not work.")
            Text("• Ossover does not sync Epic cloud saves. Keep your own copy of your saves.")
            Text("• Ossover does not update installed games yet.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
