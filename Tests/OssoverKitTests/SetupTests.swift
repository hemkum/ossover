// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// First-run setup: Mac checks, the Rosetta dialog result, the default engine, the download seed and
// bottle defaults. No network, no administrator dialog.

@Suite struct SetupTests {
    @Test("only a non-Apple-silicon Mac or an old macOS blocks setup; a missing Rosetta does not")
    func macBlocker() {
        let ok = MacCheck(chip: "Apple M5 Pro", isAppleSilicon: true, macOS: Version([15, 0]), rosettaInstalled: false)
        #expect(ok.blocker == nil)
        var intel = ok
        intel.isAppleSilicon = false
        intel.chip = "Intel Core i9"
        #expect(intel.blocker?.contains("Apple silicon") == true)
        var old = ok
        old.macOS = Version([14, 7])
        #expect(old.blocker?.contains("macOS 15") == true)
    }

    @Test("the Rosetta install asks macOS for an administrator; osascript errors map to plain failures")
    func rosettaFailures() {
        #expect(Rosetta.appleScript == "do shell script \"/usr/sbin/softwareupdate --install-rosetta --agree-to-license\" with administrator privileges")
        #expect(Rosetta.failure(status: 0, output: "Install of Rosetta 2 finished successfully") == nil)
        #expect(Rosetta.failure(status: 1, output: "0:105: execution error: User canceled. (-128)") == .cancelled)
        #expect(Rosetta.failure(status: 1, output: "execution error: The administrator user name or password was incorrect. (-60005)") == .denied)
        #expect(Rosetta.failure(status: 1, output: "line 1\nline 2\nNo network") == .failed("line 2\nNo network"))
    }

    @Test("the default engine is the first pinned manifest that runs on this macOS")
    func defaultEngine() throws {
        let catalog = try EngineStore.catalog(in: Fixtures.repoRoot.appending(path: "engines"))
        let pinned = try #require(catalog.first { $0.source.isPinned })
        #expect(SetupEngine.defaultManifest(in: catalog, macOS: Version([26, 0]))?.id == pinned.id)
        #expect(SetupEngine.defaultManifest(in: catalog.reversed(), macOS: Version([26, 0]))?.id == pinned.id)
        #expect(SetupEngine.defaultManifest(in: catalog.filter { !$0.source.isPinned }, macOS: Version([26, 0])) == nil)
        #expect(SetupEngine.defaultManifest(in: catalog, macOS: Version([10, 15])) == nil)
    }

    @Test("a cached archive of the right size is copied from another home once")
    func seedDownload() throws {
        let base = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let other = OssoverPaths(home: base.appending(path: "a"))
        let paths = OssoverPaths(home: base.appending(path: "b"))
        let source = ArtifactSource(url: URL(string: "https://example.invalid/x/Libraries.tar.gz")!,
                                    sha256: String(repeating: "0", count: 64), size: 4)
        #expect(!SetupEngine.seedDownload(source, into: paths, from: other))   // nothing cached

        try FileManager.default.createDirectory(at: other.downloads, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: other.download(for: source))
        #expect(!SetupEngine.seedDownload(source, into: paths, from: other))   // wrong size

        try Data("abcd".utf8).write(to: other.download(for: source))
        #expect(SetupEngine.seedDownload(source, into: paths, from: other))
        #expect(try Data(contentsOf: paths.download(for: source)) == Data("abcd".utf8))
        #expect(!SetupEngine.seedDownload(source, into: paths, from: other))   // already there
        #expect(!SetupEngine.seedDownload(source, into: other, from: other))   // same home
    }

    @Test("bottle defaults: engine-aware sync without a file, saved values with one, a corrupt file throws")
    func bottleDefaults() throws {
        let paths = OssoverPaths(home: try Fixtures.temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let msync = EngineCapabilities(msync: true)
        let plain = EngineCapabilities()
        #expect(try BottleDefaults.load(paths: paths) == nil)
        #expect(BottleDefaults.settings(for: msync, paths: paths).sync == .msync)
        #expect(BottleDefaults.settings(for: plain, paths: paths).sync == SyncMode.none)

        var saved = BottleSettings(windowsVersion: .win11, sync: .msync, renderer: .dxvk, dpi: 192, metalHUD: true)
        try BottleDefaults(settings: saved).save(paths: paths)
        #expect(try BottleDefaults.load(paths: paths)?.settings == saved)
        #expect(BottleDefaults.settings(for: msync, paths: paths) == saved)
        saved.sync = .none
        #expect(BottleDefaults.settings(for: plain, paths: paths) == saved)

        try Data("{\"schema\":\"ossover.bottle-defaults/1\",\"settings\":{\"dpi\":5}}".utf8).write(to: BottleDefaults.url(paths: paths))
        #expect(throws: OssoverError.self) { try BottleDefaults.load(paths: paths) }
    }
}
