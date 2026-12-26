// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: add game (T2).

import Foundation
import Observation
import OssoverKit

extension AppModel {
    /// `-OssoverAddGame <path>` opens the Add Game sheet for that file or folder.
    static let addGameArgument = "OssoverAddGame"
    /// `-OssoverAddGameConfirm YES` also presses Add or Install with the defaults, for automated tests.
    static let addGameConfirmArgument = "OssoverAddGameConfirm"

    func openAddGameFromLaunchArguments() {
        guard let path = UserDefaults.standard.string(forKey: Self.addGameArgument) else { return }
        requestAddGame(URL(fileURLWithPath: NSString(string: path).expandingTildeInPath))
    }

    /// Shows the Add Game page with the sheet for `url`. A window drop or Finder's "Open With" can call it.
    func requestAddGame(_ url: URL) {
        addGameRequest = url
        selection = .addGame
    }
}

/// One file, disc image or folder that the user adds. The sheet shows it; the kit does the work.
@Observable @MainActor
final class AddLocalGame: Identifiable {
    enum Phase: Equatable {
        case loading(String)
        case ready
        /// `canStop` is true while an installer runs.
        case working(String, canStop: Bool)
        /// The installer made no shortcut. The user picks the game's program in `candidates`.
        case chooseInstalled
        case failed(String)
        /// The library id of the added game.
        case done(String)
    }

    let id = UUID()
    let source: URL
    let kind: LocalGameImporter.Kind
    let importer: LocalGameImporter

    var phase: Phase {
        didSet {
            switch phase {
            case .done(let id): LiveBridge.log("add game \"\(title)\": added as \(id)")
            case .failed(let message): LiveBridge.log("add game \"\(title)\": failed: \(message)")
            default: break
            }
        }
    }
    var title: String
    var candidates: [URL] = []
    /// The folder that `candidates` are shown relative to.
    var candidateBase: URL?
    var chosen: URL? {
        didSet { if kind != .diskImage, let chosen { runInstaller = LocalGameImporter.looksLikeInstaller(chosen.lastPathComponent) } }
    }
    var runInstaller: Bool
    /// Confirm with the defaults as soon as the programs are found (`-OssoverAddGameConfirm`).
    var autoConfirm = false
    /// Nil means a new bottle.
    var bottleChoice: String?
    let bottles: [String]

    private var disc: URL?
    private var session: PlaySession?
    /// The bottle that an installer filled, while the user picks its program.
    private var installedBottle: String?

    /// Nil when `url` is not something Ossover can add.
    init?(_ url: URL, paths: OssoverPaths) {
        guard let kind = LocalGameImporter.kind(of: url) else { return nil }
        source = url
        self.kind = kind
        importer = LocalGameImporter(paths: paths)
        title = LocalGameImporter.suggestedTitle(for: url)
        runInstaller = kind == .installer || kind == .diskImage
        bottles = BottleStore(paths: paths).names()
        phase = .loading(kind == .diskImage ? "Opening the disc image…" : "Looking for programs…")
    }

    var newBottleName: String { importer.newBottleName(for: title) }

    /// Finds the programs to choose from. A disc image stays attached until `close()`.
    func prepare() async {
        do {
            switch kind {
            case .program, .installer:
                candidates = [source]
            case .folder:
                let folder = source
                candidates = await Task.detached { LocalGameImporter.executables(in: folder) }.value
                candidateBase = source
            case .diskImage:
                let point = try await DiskImage.attach(source).first
                disc = point
                guard let point else { throw OssoverError.missing("volume in \(source.lastPathComponent)") }
                candidates = await Task.detached { DiskImage.installers(on: point) }.value
                candidateBase = point
            }
            guard let first = candidates.first else {
                phase = .failed("There is no Windows program (.exe) in \(source.lastPathComponent).")
                return
            }
            chosen = first
            phase = .ready
            if autoConfirm { await confirm() }
        } catch {
            phase = .failed("Ossover could not open \(source.lastPathComponent). \(error.localizedDescription)")
        }
    }

    /// Adds the chosen program, or runs the chosen installer first.
    func confirm() async {
        guard let exe = chosen else { return }
        if case .chooseInstalled = phase, let installedBottle {
            register(exe, in: installedBottle)
            return
        }
        let destination: LocalGameImporter.Destination = bottleChoice.map { .existingBottle($0) } ?? .newBottle(newBottleName)
        do {
            let session = try importer.open(destination)
            guard runInstaller else {
                register(exe, in: session.bottle.name)
                return
            }
            self.session = session
            phase = .working("Installing \(title). Finish the steps in the installer's window. "
                + "The first start of a new bottle takes about a minute.", canStop: true)
            let result = try await importer.install(exe, in: session, log: LiveBridge.log)
            self.session = nil
            await close()
            if let program = result.added.first {
                phase = .done(LibraryItem.pinID(bottle: session.bottle.name, program: program.id))
            } else if !result.candidates.isEmpty {
                installedBottle = session.bottle.name
                candidates = result.candidates
                candidateBase = session.layout.driveC
                chosen = result.candidates.first
                phase = .chooseInstalled
            } else {
                phase = .failed("The installer added no program to \(session.bottle.name). "
                    + "It stopped with status \(result.exitStatus). Run it again, or add the game's folder.")
            }
        } catch {
            session = nil
            phase = .failed(error.localizedDescription)
        }
    }

    /// Stops the installer and everything else in its bottle.
    func stop() async {
        guard let session else { return }
        phase = .working("Stopping the installer…", canStop: false)
        do {
            try await session.stop()
        } catch {
            LiveBridge.log("warning: stop \(session.bottle.name): \(error.localizedDescription)")
        }
    }

    /// Detaches the disc image, if one is attached.
    func close() async {
        guard let point = disc else { return }
        disc = nil
        await DiskImage.detach(point)
    }

    /// `url` as the user knows it: relative to the folder or disc, or a `C:\` path.
    func label(for url: URL) -> String {
        if case .chooseInstalled = phase, let base = candidateBase {
            return WindowsPath.toWindows(url, prefix: base.deletingLastPathComponent())
        }
        guard let base = candidateBase else { return url.lastPathComponent }
        for root in [base.path, base.resolvingSymlinksInPath().path] where url.path.hasPrefix(root + "/") {
            return String(url.path.dropFirst(root.count + 1))
        }
        return url.lastPathComponent
    }

    private func register(_ exe: URL, in bottle: String) {
        do {
            let program = try importer.register(exe: exe, title: title, in: bottle)
            phase = .done(LibraryItem.pinID(bottle: bottle, program: program.id))
        } catch {
            phase = .failed("Ossover could not add \(title). \(error.localizedDescription)")
        }
    }
}
