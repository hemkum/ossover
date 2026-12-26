// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: Epic (T3).

import Foundation
import Observation
import OssoverKit

/// Epic state that must outlive the Epic page: the sign-in and the install queue.
/// Epic games themselves are in `AppModel.library`, from `EpicLibrarySource`.
@Observable @MainActor
final class EpicModel {
    /// Launch argument for screenshots: `-OssoverEpicSignIn YES` opens the sign-in sheet.
    static let signInArgument = "OssoverEpicSignIn"

    private static var instance: EpicModel?

    /// The one model. It is made on first use, with the app's paths.
    static func shared(_ app: AppModel) -> EpicModel {
        if let instance { return instance }
        let model = EpicModel(app: app)
        instance = model
        return model
    }

    let app: AppModel
    private(set) var isSignedIn = false
    /// A sign-in or a sign-out that runs now, in words, with its progress when known.
    private(set) var task: String?
    private(set) var taskFraction: Double?
    /// App names to install. The first one installs now.
    private(set) var queue: [String] = []

    private init(app: AppModel) {
        self.app = app
        refresh()
    }

    var client: LegendaryClient { LegendaryClient(paths: app.paths) }
    var games: [LibraryEntry] { app.library.filter { $0.source == .epic } }

    func refresh() {
        isSignedIn = client.isInstalled && client.isSignedIn
    }

    /// Downloads Legendary on first use, then starts the Epic session with the code from Epic's page.
    func signIn(code: String) async {
        defer { task = nil; taskFraction = nil; refresh() }
        do {
            if !client.isInstalled {
                task = "Downloading Legendary, the Epic downloader"
                try await client.install(try LegendaryManifest.bundled()) { progress in
                    Task { @MainActor in self.taskFraction = progress.fraction }
                }
            }
            task = "Signing in to Epic Games"
            taskFraction = nil
            try await client.signIn(code: code)
            refresh()
            await app.reload()
        } catch {
            app.errorMessage = "Could not sign in to Epic Games. \(error.localizedDescription)"
        }
    }

    func signOut() async {
        task = "Signing out"
        await client.signOut()
        task = nil
        refresh()
        await app.reload()
    }

    /// Adds a game to the install queue. Legendary installs one game at a time.
    func install(_ entry: LibraryEntry) {
        guard let name = EpicLibrarySource.appName(fromID: entry.id), !queue.contains(name) else { return }
        queue.append(name)
        setInstallState(name, .installing(progress: nil))
        if queue.count == 1 { Task { await runQueue() } }
    }

    func isQueued(_ entry: LibraryEntry) -> Bool {
        EpicLibrarySource.appName(fromID: entry.id).map(queue.dropFirst().contains) ?? false
    }

    private func runQueue() async {
        while let name = queue.first {
            do {
                let games = try EpicBottle.ensure(paths: app.paths)
                let log = app.paths.logs.appending(path: "epic-install-\(Program.slug(name)).log")
                try await client.installGame(name, basePath: games, logFile: log) { fraction in
                    Task { @MainActor in self.setInstallState(name, .installing(progress: fraction)) }
                }
            } catch {
                let title = app.library.first { $0.id == LibraryItem.epicID(appName: name) }?.title ?? name
                app.errorMessage = "Could not install \(title). \(error.localizedDescription)"
            }
            queue.removeFirst()
            await app.reload()
        }
    }

    /// Shows install progress on the game's tile. A late progress message after the end is dropped.
    private func setInstallState(_ name: String, _ state: LibraryItem.InstallState) {
        guard queue.contains(name),
              let index = app.library.firstIndex(where: { $0.id == LibraryItem.epicID(appName: name) }) else { return }
        app.library[index].installState = state
    }
}
