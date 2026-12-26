// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// PlaySession: the parts that need no Wine (program lookup, exe references, the sync warning).
// The launch itself is checked with `ossover run <bottle> <program> --print-env` and a real run.

private func session(sync: SyncMode, capabilities: EngineCapabilities, layout: BottleLayout? = nil) -> PlaySession {
    let program = Program(id: "game", name: "Game", exe: #"C:\Games\game.exe"#, args: ["-dx11"])
    let bottle = Bottle(name: "b", engineID: "test-engine", settings: BottleSettings(sync: sync), programs: [program])
    return PlaySession(paths: Fixtures.paths, bottle: bottle, engine: Fixtures.engine(capabilities: capabilities),
                       layout: layout ?? Fixtures.paths.bottleLayout("b"))
}

@Suite struct PlaySessionTests {
    @Test("a program id gives the bottle's program with the extra arguments after its own")
    func programByID() throws {
        let program = try session(sync: .msync, capabilities: Fixtures.crossOver).program("game", arguments: ["-x"])
        #expect(program.exe == #"C:\Games\game.exe"#)
        #expect(program.args == ["-dx11", "-x"])
    }

    @Test("a Windows path stays one; a path under drive_c becomes C:\\...; anything else is missing")
    func executableReferences() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = BottleLayout(root: root)
        let exe = layout.driveC.appending(path: "Games/x.exe")
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)

        #expect(try PlaySession.executableReference(#"D:\setup.exe"#, driveC: layout.driveC) == #"D:\setup.exe"#)
        #expect(try PlaySession.executableReference(#"Games\x.exe"#, driveC: layout.driveC) == #"C:\Games\x.exe"#)
        #expect(try PlaySession.executableReference(exe.path, driveC: layout.driveC) == exe.standardizedFileURL.path)
        #expect(throws: OssoverError.self) { try PlaySession.executableReference("nope.exe", driveC: layout.driveC) }

        let adHoc = try session(sync: .msync, capabilities: Fixtures.crossOver, layout: layout).program(#"Games\x.exe"#)
        #expect(adHoc.id == "x")
        #expect(adHoc.exe == #"C:\Games\x.exe"#)
    }

    @Test("the sync warning names the downgrade, and is nil when the engine has the mode")
    func syncWarning() {
        #expect(session(sync: .msync, capabilities: Fixtures.crossOver).syncWarning == nil)
        #expect(session(sync: .msync, capabilities: Fixtures.vanillaEsync).syncWarning
            == "bottle asks for msync but engine test-engine lacks it; launches use esync")
    }
}
