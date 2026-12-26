// SPDX-License-Identifier: GPL-3.0-or-later
// Owner: setup assistant and settings.

import Foundation
import Observation
import OssoverKit

/// Installs one engine at a time. The setup assistant and Settings share the one instance,
/// so a download that started in one shows in the other and never starts twice.
@Observable @MainActor
final class EngineInstaller {
    static let shared = EngineInstaller()

    /// The engine being installed, nil when idle.
    private(set) var engineID: String?
    /// 0...1 while the download runs. Nil when the size is not known or the step has no bar.
    private(set) var fraction: Double?
    /// One short line: what happens now.
    private(set) var status = ""
    /// The last failure, in plain words.
    var errorMessage: String?

    private var task: Task<Void, Never>?

    var isRunning: Bool { engineID != nil }

    /// Downloads, checks and unpacks `manifest`. Returns when the install ends.
    /// A cancelled download leaves its `.partial` file, and the next install continues it.
    func install(_ manifest: EngineManifest, paths: OssoverPaths) async {
        guard task == nil else { return }
        engineID = manifest.id
        errorMessage = nil
        fraction = nil
        // shortcut: copies on the main actor; an APFS clone is instant. Move off the main actor if homes can sit on other volumes.
        if SetupEngine.seedDownload(manifest.source, into: paths) {
            LiveBridge.log("setup: copied \(manifest.source.fileName) from \(OssoverPaths.defaultHome.path)")
        }
        let saved = FileManager.default.fileExists(atPath: paths.download(for: manifest.source).path)
        status = saved ? "Checking the saved download (SHA-256)" : "Connecting"
        let total = manifest.source.size
        let job = Task {
            do {
                _ = try await EngineStore(paths: paths).install(manifest, progress: { progress in
                    Task { @MainActor in self.showDownload(progress, total: total) }
                }, log: { line in
                    LiveBridge.log("engine install: \(line)")
                    if let text = Self.status(forLog: line) {
                        Task { @MainActor in self.status = text; self.fraction = nil }
                    }
                })
            } catch OssoverError.cancelled, is CancellationError {
                errorMessage = "The download stopped. It continues where it stopped when you try again."
            } catch {
                errorMessage = "The engine was not installed. \(error.localizedDescription)"
            }
        }
        task = job
        await job.value
        task = nil
        engineID = nil
    }

    func cancel() { task?.cancel() }

    private func showDownload(_ progress: DownloadProgress, total: Int64?) {
        guard isRunning else { return }
        fraction = progress.fraction
        let bytes = ByteCountFormatter.string(fromByteCount: progress.received, countStyle: .file)
        if let total = progress.total ?? total {
            let all = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            status = progress.received >= total ? "Checking the download (SHA-256)" : "Downloading: \(bytes) of \(all)"
        } else {
            status = "Downloading: \(bytes)"
        }
    }

    /// The status line for a line of `EngineStore.install`'s log, or nil to keep the current one.
    nonisolated static func status(forLog line: String) -> String? {
        let steps: [(prefix: String, text: String)] = [
            ("replacing the bundled DXMT", "Downloading the newer DXMT"),
            ("extracting", "Unpacking the engine"),
            ("removing", "Preparing the files"),
            ("probing", "Checking what the engine supports"),
            ("hashing", "Recording file checksums"),
            ("installed engine", "Installed"),
        ]
        return steps.first { line.hasPrefix($0.prefix) }?.text
    }
}
