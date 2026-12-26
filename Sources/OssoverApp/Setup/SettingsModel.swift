// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: settings (T1.9).

import Foundation
import Observation
import OssoverKit

/// What the Settings page shows and does: engines, D3DMetal, bottle defaults, this Mac.
@Observable @MainActor
final class SettingsModel {
    private(set) var engines: [Engine] = []
    /// Pinned engines from the bundled list that are not installed.
    private(set) var available: [EngineManifest] = []
    /// Engine id to the result of the last check, in plain words.
    private(set) var verifyResults: [String: String] = [:]
    /// The engine that a check or a removal works on now.
    private(set) var busyEngineID: String?
    /// Engine id to the newer pinned DXMT version it can take (decision 40).
    private(set) var dxmtUpdates: [String: String] = [:]

    private(set) var d3dmetal: [RendererPack] = []
    private(set) var importing = false
    /// The imported pack that waits for the licence answer.
    var licencePackID: String?

    var defaults = BottleSettings()
    private(set) var mac: MacCheck?
    private(set) var installingRosetta = false

    var errorMessage: String?

    func reload(paths: OssoverPaths) {
        engines = EngineStore(paths: paths).list(log: LiveBridge.log)
        let installed = Set(engines.map(\.id))
        let catalog = (try? ResourceLocator.require()).flatMap { try? EngineStore.catalog(in: ResourceLocator.engines(in: $0)) } ?? []
        available = catalog.filter { $0.source.isPinned && !installed.contains($0.id) }
        let renderers = RendererStore.shippedCatalog()
        dxmtUpdates = engines.reduce(into: [:]) { out, engine in
            out[engine.id] = EngineStore.bundledDXMTUpdate(for: engine, catalog: renderers)?.version
        }
        d3dmetal = RendererStore(paths: paths).list(log: LiveBridge.log).filter { $0.kind == .d3dmetal }
        do {
            defaults = try BottleDefaults.load(paths: paths)?.settings ?? BottleSettings()
        } catch {
            errorMessage = "The defaults for new bottles did not load. Saving replaces them. (\(error.localizedDescription))"
        }
    }

    func checkMac() async { mac = await MacCheck.current() }

    func installRosetta() async {
        installingRosetta = true
        do {
            try await Rosetta.install()
        } catch Rosetta.Failure.cancelled {
            // Closing the password window is a choice, not an error.
        } catch {
            errorMessage = error.localizedDescription
        }
        installingRosetta = false
        await checkMac()
    }

    // MARK: Engines

    func verify(_ engine: Engine, paths: OssoverPaths) async {
        busyEngineID = engine.id
        let store = EngineStore(paths: paths)
        let result = await Task.detached { Result { try store.verify(engine) } }.value
        switch result {
        case .success(let report) where report.ok:
            verifyResults[engine.id] = "All \(report.checked) files match."
        case .success(let report):
            verifyResults[engine.id] = "Damaged: \(report.summary). Remove the engine and install it again."
        case .failure(let error):
            verifyResults[engine.id] = "The check did not run. \(error.localizedDescription)"
        }
        busyEngineID = nil
    }

    /// Replaces the engine's bundled DXMT with the newer pinned release.
    func updateDXMT(_ engine: Engine, paths: OssoverPaths) async {
        busyEngineID = engine.id
        do {
            let updated = try await EngineStore(paths: paths).updateBundledDXMT(engine, log: { LiveBridge.log("engine update: \($0)") })
            let version = updated.manifest.bundledRenderer(.dxmt)?.version ?? "?"
            verifyResults[engine.id] = "DXMT \(version) is in place. Each bottle copies the new files at its next start."
        } catch {
            verifyResults[engine.id] = "DXMT was not updated. \(error.localizedDescription)"
        }
        busyEngineID = nil
        reload(paths: paths)
    }

    /// Bottles that stop working when `engine` goes away.
    func bottles(using engine: Engine, paths: OssoverPaths) -> [String] {
        BottleStore(paths: paths).bottles(usingEngine: engine.id)
    }

    func remove(_ engine: Engine, paths: OssoverPaths) async {
        busyEngineID = engine.id
        do {
            try await EngineStore(paths: paths).remove(engine.id)
            verifyResults[engine.id] = nil
        } catch {
            errorMessage = "The engine was not removed. \(error.localizedDescription)"
        }
        busyEngineID = nil
        reload(paths: paths)
    }

    // MARK: D3DMetal

    func isAccepted(_ pack: RendererPack, paths: OssoverPaths) -> Bool {
        RendererStore(paths: paths).licenceRecord(for: pack.id)?.isAccepted ?? false
    }

    /// Imports D3DMetal from the user's own Game Porting Toolkit disk image, then asks for the licence.
    func importToolkit(_ dmg: URL, paths: OssoverPaths) async {
        importing = true
        do {
            let pack = try await RendererStore(paths: paths).importGPTK(dmgURL: dmg, replace: true, log: LiveBridge.log)
            if !isAccepted(pack, paths: paths) { licencePackID = pack.id }
        } catch {
            errorMessage = "The toolkit was not imported. \(error.localizedDescription)"
        }
        importing = false
        reload(paths: paths)
    }

    func acceptLicence(paths: OssoverPaths) {
        guard let id = licencePackID else { return }
        licencePackID = nil
        do {
            try RendererStore(paths: paths).accept(id)
        } catch {
            errorMessage = "The licence answer was not saved. \(error.localizedDescription)"
        }
        reload(paths: paths)
    }

    // MARK: Defaults

    func saveDefaults(paths: OssoverPaths) {
        do {
            try BottleDefaults(settings: defaults).save(paths: paths)
        } catch {
            errorMessage = "The defaults for new bottles were not saved. \(error.localizedDescription)"
        }
    }
}
