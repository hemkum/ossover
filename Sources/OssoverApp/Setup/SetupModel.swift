// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: setup assistant. Step ideas from Bridgeplay's SetupAssistant (idea only, no code).

import Foundation
import Observation
import OssoverKit

/// The state of the first-run assistant: Mac checks, Rosetta, the default engine, its graphics.
@Observable @MainActor
final class SetupModel {
    enum Step: Int, CaseIterable, Identifiable {
        case mac, engine, graphics, ready

        var id: Self { self }

        var title: String {
            switch self {
            case .mac: "Your Mac"
            case .engine: "Engine"
            case .graphics: "Graphics"
            case .ready: "Ready"
            }
        }
    }

    /// Launch argument for screenshots: show Rosetta as missing on a Mac that has it.
    static let assumeNoRosettaArgument = "OssoverAssumeNoRosetta"
    /// Launch argument for screenshots and the acceptance run: seconds to wait before Continue is pressed.
    static let autoContinueArgument = "OssoverSetupAutoContinue"

    var step: Step = .mac
    private(set) var mac: MacCheck?
    private(set) var installingRosetta = false
    var rosettaMessage: String?

    private(set) var manifest: EngineManifest?
    private(set) var engine: Engine?
    var engineMessage: String?

    var macReady: Bool { mac.map { $0.blocker == nil && $0.rosettaInstalled } ?? false }

    func checkMac() async {
        var check = await MacCheck.current()
        if UserDefaults.standard.bool(forKey: Self.assumeNoRosettaArgument) { check.rosettaInstalled = false }
        mac = check
    }

    func installRosetta() async {
        installingRosetta = true
        rosettaMessage = nil
        do {
            try await Rosetta.install()
        } catch {
            rosettaMessage = error.localizedDescription
        }
        installingRosetta = false
        await checkMac()
    }

    /// Reads the default engine from the bundled list and finds it, or any engine, on disk.
    func loadEngine(paths: OssoverPaths) {
        do {
            manifest = try SetupEngine.defaultManifest()
            engineMessage = nil
        } catch {
            engineMessage = "Ossover cannot find its engine list. Download Ossover again. (\(error.localizedDescription))"
        }
        let installed = EngineStore(paths: paths).list(log: LiveBridge.log)
        engine = installed.first { $0.id == manifest?.id } ?? installed.first
    }

    /// Downloads and installs the default engine, then moves to the graphics step.
    func installEngine(paths: OssoverPaths) async {
        guard let manifest, engine == nil else { return }
        await EngineInstaller.shared.install(manifest, paths: paths)
        loadEngine(paths: paths)
        if engine != nil, step == .engine { step = .graphics }
    }

    /// The graphics translators that come with the engine, and the one a game uses by default.
    func renderers(paths: OssoverPaths) -> (packs: [RendererPack], automatic: RendererKind?) {
        guard let engine else { return ([], nil) }
        let automatic = try? RendererResolver.resolve(choice: .auto, engine: engine, paths: paths).kind
        return (RendererResolver.bundledPacks(engine: engine), automatic)
    }
}
