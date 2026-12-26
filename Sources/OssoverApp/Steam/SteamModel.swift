// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: Steam (T4).

import AppKit
import Observation
import OssoverKit

/// The state of the Steam page. One instance for the app's lifetime, so a setup goes on when the user leaves the page.
@Observable @MainActor
final class SteamModel {
    static let shared = SteamModel()
    /// Launch argument for automated tests: `-OssoverSteamAutoSetup YES` presses the page's main button once:
    /// "Set Up Steam", or "Open Steam" when Steam is installed and does not run.
    static let autoSetUpArgument = "OssoverSteamAutoSetup"
    private var didAutoSetUp = false

    enum Phase: Equatable {
        case checking
        case notSetUp
        case settingUp(SteamClient.Step, fraction: Double?)
        /// Steam runs, but its window is not open yet. The first start updates the client.
        case starting
        case ready
    }

    var phase: Phase = .checking
    var games: [LibraryEntry] = []
    var isRunning = false
    var errorMessage: String?
    /// The downloaded installer did not match the pin. The page offers "Report a Problem".
    var installerChanged = false
    var startedAt: Date?

    private var librarySignature = ""

    /// Reads the bottle, the running state and the games. Cheap when nothing changed.
    func refresh(paths: OssoverPaths, appModel: AppModel) async {
        let client = SteamClient(paths: paths)
        if case .settingUp = phase { return }
        isRunning = await client.isRunning()
        if !client.isInstalled {
            phase = .notSetUp
        } else if isRunning, startedAt != nil {
            if let window = await client.mainWindow() {
                // The user pressed a button here, so this app is in front. Hand the front to Steam's new window.
                // Without this, Stage Manager puts the window in its side strip.
                _ = NSRunningApplication(processIdentifier: window.ownerPID)?.activate(from: .current, options: [])
                phase = .ready
                startedAt = nil
            } else {
                phase = .starting
            }
        } else {
            phase = .ready
            startedAt = nil
        }
        let signature = Self.signature(steamRoot: client.root)
        guard signature != librarySignature else { return }
        librarySignature = signature
        games = (try? await SteamLibrarySource(paths: paths).items()) ?? []
        await appModel.reload()
    }

    /// Starts the setup in its own task, so that it does not stop when the page closes. A second call does nothing.
    func startSetUp(paths: OssoverPaths, appModel: AppModel) {
        if case .settingUp = phase { return }
        phase = .settingUp(.createBottle, fraction: nil)
        Task { await setUp(paths: paths, appModel: appModel) }
    }

    /// Presses the main button once when the app started with `-OssoverSteamAutoSetup YES`.
    func autoSetUpIfAsked(paths: OssoverPaths, appModel: AppModel) async {
        guard !didAutoSetUp, UserDefaults.standard.bool(forKey: Self.autoSetUpArgument) else { return }
        didAutoSetUp = true
        if phase == .notSetUp {
            startSetUp(paths: paths, appModel: appModel)
        } else if phase == .ready, !isRunning {
            await open(paths: paths, appModel: appModel)
        }
    }

    /// The one-click setup. Every step runs in OssoverKit. Steam's own window asks for the password.
    private func setUp(paths: OssoverPaths, appModel: AppModel) async {
        errorMessage = nil
        installerChanged = false
        do {
            let resources = try ResourceLocator.require()
            _ = try await SteamClient(paths: paths).setUp(resources: resources, log: LiveBridge.log) { step, fraction in
                // A late update must not take the page back into setup after setup ended.
                Task { @MainActor in if case .settingUp = self.phase { self.phase = .settingUp(step, fraction: fraction) } }
            }
            startedAt = Date()
            phase = .starting
        } catch {
            if case SteamClient.Failure.installerChanged = error { installerChanged = true }
            errorMessage = error.localizedDescription
            phase = .notSetUp
        }
        await refresh(paths: paths, appModel: appModel)
    }

    func open(paths: OssoverPaths, appModel: AppModel) async {
        guard phase != .starting else { return }
        startedAt = Date()
        phase = .starting
        // setUp skips the steps that are done. It also applies a changed Steam recipe before Steam starts.
        await run(paths: paths, appModel: appModel) { try await $0.setUp(resources: try ResourceLocator.require(), log: LiveBridge.log) }
    }

    func install(_ appID: Int, paths: OssoverPaths, appModel: AppModel) async {
        await run(paths: paths, appModel: appModel) { try await $0.install(appID: appID, log: LiveBridge.log) }
    }

    func stop(paths: OssoverPaths, appModel: AppModel) async {
        await run(paths: paths, appModel: appModel) { try await $0.stop() }
    }

    private func run(paths: OssoverPaths, appModel: AppModel, _ action: (SteamClient) async throws -> some Sendable) async {
        errorMessage = nil
        do {
            _ = try await action(SteamClient(paths: paths))
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh(paths: paths, appModel: appModel)
    }

    /// Changes when Steam loads the library or changes a game: the library cache size and the file dates.
    static func signature(steamRoot: URL) -> String {
        let fm = FileManager.default
        func date(_ path: String) -> Double {
            ((try? fm.attributesOfItem(atPath: steamRoot.appending(path: path).path))?[.modificationDate] as? Date)?
                .timeIntervalSince1970 ?? 0
        }
        let cached = (try? fm.contentsOfDirectory(atPath: steamRoot.appending(path: "appcache/librarycache").path))?.count ?? 0
        let manifests = ((try? fm.contentsOfDirectory(atPath: steamRoot.appending(path: "steamapps").path)) ?? [])
            .filter { $0.hasPrefix("appmanifest_") }.sorted().map { "\($0)@\(date("steamapps/\($0)"))" }
        return "\(cached)|\(date("appcache/appinfo.vdf"))|" + manifests.joined(separator: ",")
    }
}
