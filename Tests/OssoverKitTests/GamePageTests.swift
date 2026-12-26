// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// The game page helpers: launch-argument text, log tail, settings choices, latest harness result.

private func session(sync: SyncMode = .msync, renderer: RendererChoice = .auto, capabilities: EngineCapabilities = Fixtures.crossOver,
                     layout: BottleLayout? = nil) -> PlaySession {
    let bottle = Bottle(name: "b", engineID: "test-engine", settings: BottleSettings(sync: sync, renderer: renderer))
    return PlaySession(paths: Fixtures.paths, bottle: bottle, engine: Fixtures.engine(capabilities: capabilities),
                       layout: layout ?? Fixtures.paths.bottleLayout("b"))
}

@Suite struct GamePageTests {
    @Test("launch arguments split at spaces, keep quoted spaces, and join back to the same list")
    func launchArguments() {
        #expect(LaunchArguments.split("  --launcher-skip   -skipStartScreen ") == ["--launcher-skip", "-skipStartScreen"])
        #expect(LaunchArguments.split(#"-path "C:\My Games" -x"#) == ["-path", #"C:\My Games"#, "-x"])
        #expect(LaunchArguments.split(#"-name "" -y"#) == ["-name", "", "-y"])
        #expect(LaunchArguments.split("") == [])
        let args = ["-a", "two words", "", "-b"]
        #expect(LaunchArguments.split(LaunchArguments.join(args)) == args)
    }

    @Test("the log tail gives the last non-empty lines and drops a line cut at the byte limit")
    func logTail() throws {
        let dir = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "x.log")
        #expect(LogTail.lines(of: url).isEmpty)
        try Data("one\n\ntwo\nthree\nfour\n".utf8).write(to: url)
        #expect(LogTail.lines(of: url, count: 2) == ["three", "four"])
        #expect(LogTail.lines(of: url, count: 10) == ["one", "two", "three", "four"])
        // The file is 20 bytes. The last 12 start inside "two"; the last 15 are exactly "two\nthree\nfour\n".
        #expect(LogTail.lines(of: url, count: 10, maxBytes: 12) == ["three", "four"])
        #expect(LogTail.lines(of: url, count: 10, maxBytes: 15) == ["two", "three", "four"])
    }

    @Test("sync choices are the engine's modes plus the bottle's own; renderer choices always have auto and wined3d")
    func choices() {
        #expect(session().syncChoices() == [.none, .msync])
        #expect(session(sync: .esync).syncChoices() == [.none, .esync, .msync])
        #expect(session(capabilities: Fixtures.vanillaEsync).syncChoices() == [.none, .esync, .msync])
        #expect(session(sync: .none, capabilities: Fixtures.vanillaEsync).syncChoices() == [.none, .esync])
        let renderers = session().rendererChoices()
        #expect(renderers.contains(.auto) && renderers.contains(.wined3d))
        #expect(!renderers.contains(.d3dmetal))
        #expect(session(renderer: .d3dmetal).rendererChoices().contains(.d3dmetal))
    }

    @Test("a settings change reads bottle.json again, keeps what is on disk, and saves the change")
    func updateBottle() throws {
        let home = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = OssoverPaths(home: home)
        let layout = paths.bottleLayout("b")
        try layout.ensureDirectories()
        let program = Program(id: "game", name: "Game", exe: #"C:\game.exe"#, args: ["-old"])
        try BottleStore(paths: paths).save(Bottle(name: "b", engineID: "test-engine", programs: [program]))
        // This session's copy is older than the file: the file gained a recipe after the session loaded.
        let stale = PlaySession(paths: paths, bottle: Bottle(name: "b", engineID: "test-engine"),
                                engine: Fixtures.engine(capabilities: Fixtures.crossOver), layout: layout)
        var onDisk = try BottleStore(paths: paths).load("b")
        onDisk.recipesApplied = ["r"]
        try BottleStore(paths: paths).save(onDisk)

        let updated = try stale.updateBottle {
            $0.settings.renderer = .dxvk
            $0.settings.metalHUD = true
            $0.programs[0].args = LaunchArguments.split("-dx11 -x")
        }
        let saved = try BottleStore(paths: paths).load("b")
        #expect(saved == updated.bottle)
        #expect(saved.settings.renderer == .dxvk && saved.settings.metalHUD)
        #expect(saved.recipesApplied == ["r"])
        #expect(saved.program(id: "game")?.args == ["-dx11", "-x"])
    }

    @Test("the latest result is the newest result.json for the program; other files are skipped")
    func latestResult() throws {
        let dir = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let layout = BottleLayout(root: dir)
        let root = BenchHarness.resultsRoot(for: layout)
        func write(_ ts: String, _ result: some Encodable) throws {
            let url = root.appending(path: ts).appending(path: BenchHarness.resultFileName)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONDocument.makeEncoder().encode(result).write(to: url)
        }
        #expect(session(layout: layout).latestResult(program: "game") == nil)

        var smoke = SmokeResult(bottle: "b", program: "game", engineID: nil, rendererID: nil, startedAt: Date(timeIntervalSince1970: 100),
                                timeoutS: 60, criteria: SmokeCriteria())
        smoke.verdict = .pass
        smoke.sustainedFPS = 59.16
        try write("20261014-041154", smoke)
        var other = smoke
        other.program = "other"
        try write("20261015-000000", other)
        try FileManager.default.createDirectory(at: root.appending(path: "20261016-000000"), withIntermediateDirectories: true)

        let summary = try #require(session(layout: layout).latestResult(program: "game"))
        #expect(summary.kind == .smoke)
        #expect(summary.text == "pass, 59.2 fps sustained")
        #expect(summary.date == Date(timeIntervalSince1970: 100))
    }
}
