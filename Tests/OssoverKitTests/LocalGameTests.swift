// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import ImageIO
import Testing
@testable import OssoverKit

// Add Game from this Mac: exe choice, shortcuts, autorun.inf, registration and the library
// source. No Wine, no hdiutil, no network.

/// Writes `bytes` zero bytes at `relative` under `root`, with the folders.
private func file(_ relative: String, in root: URL, bytes: Int = 1) throws {
    let url = root.appending(path: relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: bytes).write(to: url)
}

/// A `.lnk` laid out as [MS-SHLLINK] says: header, an optional ID list, LinkInfo with a local
/// path, then UTF-16 strings. `unicodeLinkInfo` uses the 0x24 LinkInfo header (Unicode path);
/// without it the path is ANSI in a 0x1C header, as Wine writes it.
private func shortcut(target: String, arguments: String? = nil, workingDirectory: String? = nil, name: String? = nil,
                      idList: Bool = false, unicodeLinkInfo: Bool = false) -> Data {
    var d = Data()
    func u16(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
    func u32(_ v: Int) { for i in 0..<4 { d.append(UInt8(v >> (8 * i) & 0xFF)) } }
    func utf16(_ s: String) -> [UInt8] { s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }

    var flags = 0x02 | 0x80   // HasLinkInfo, IsUnicode
    if idList { flags |= 0x01 }
    if name != nil { flags |= 0x04 }
    if workingDirectory != nil { flags |= 0x10 }
    if arguments != nil { flags |= 0x20 }
    u32(0x4C)
    d.append(contentsOf: [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46])
    u32(flags)
    d.append(Data(count: 0x4C - d.count))
    if idList {
        u16(4)
        d.append(contentsOf: [0xAA, 0xBB, 0xCC, 0xDD])
    }

    let volume: [UInt8] = [0x11, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0x10, 0, 0, 0, 0]
    let headerSize = unicodeLinkInfo ? 0x24 : 0x1C
    let path: [UInt8] = unicodeLinkInfo ? utf16(target) + [0, 0] : Array(target.utf8) + [0]
    let suffix: [UInt8] = unicodeLinkInfo ? [0, 0] : [0]
    let ansiPath: [UInt8] = unicodeLinkInfo ? [0] : []   // the 0x24 form still has an ANSI base path
    let volumeOffset = headerSize
    let ansiOffset = volumeOffset + volume.count
    let pathOffset = ansiOffset + ansiPath.count
    let suffixOffset = pathOffset + path.count
    let size = suffixOffset + suffix.count
    u32(size)
    u32(headerSize)
    u32(1)   // VolumeIDAndLocalBasePath
    u32(volumeOffset)
    u32(unicodeLinkInfo ? ansiOffset : pathOffset)
    u32(0)
    u32(unicodeLinkInfo ? ansiOffset : suffixOffset)
    if unicodeLinkInfo {
        u32(pathOffset)
        u32(suffixOffset)
    }
    d.append(contentsOf: volume + ansiPath + path + suffix)

    for text in [name, workingDirectory, arguments].compactMap({ $0 }) {
        u16(text.utf16.count)
        d.append(contentsOf: utf16(text))
    }
    return d
}

@Suite struct LocalGameTests {
    // MARK: Exe choice

    @Test("a folder gives the largest program first and puts installers, uninstallers and crash reporters last")
    func executableRanking() throws {
        let dir = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try file("game.exe", in: dir, bytes: 10)
        try file("bin/Game-Win64-Shipping.exe", in: dir, bytes: 3000)
        try file("unins000.exe", in: dir, bytes: 5000)
        try file("Setup.exe", in: dir, bytes: 9000)
        try file("UnityCrashHandler64.exe", in: dir, bytes: 8000)
        try file("readme.txt", in: dir, bytes: 99999)
        try file("a/b/c/d/e/too-deep.exe", in: dir, bytes: 99999)

        let names = LocalGameImporter.executables(in: dir).map(\.lastPathComponent)
        #expect(names == ["Game-Win64-Shipping.exe", "game.exe", "Setup.exe", "UnityCrashHandler64.exe", "unins000.exe"])
        #expect(LocalGameImporter.executables(in: dir, maxDepth: 1).first?.lastPathComponent == "game.exe")
    }

    @Test("a folder whose only program is its installer still gives that installer")
    func onlySetup() throws {
        let dir = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try file("setup.exe", in: dir, bytes: 10)
        try file("data/game.dat", in: dir, bytes: 1000)
        #expect(LocalGameImporter.executables(in: dir).map(\.lastPathComponent) == ["setup.exe"])
    }

    @Test("kind and installer names")
    func kinds() throws {
        let dir = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(LocalGameImporter.kind(of: dir) == .folder)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/Game.EXE")) == .program)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/SteamSetup.exe")) == .installer)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/setup_game_1.0.exe")) == .installer)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/unins000.exe")) == .program)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/tool.msi")) == .installer)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/Disc 1.iso")) == .diskImage)
        #expect(LocalGameImporter.kind(of: URL(fileURLWithPath: "/x/notes.txt")) == nil)
        #expect(LocalGameImporter.suggestedTitle(for: URL(fileURLWithPath: "/x/Disc 1.iso")) == "Disc 1")
    }

    // MARK: Shortcuts

    @Test("a Wine-style shortcut gives its target, arguments and working directory")
    func shellLinkANSI() throws {
        let data = shortcut(target: #"C:\Games\Old Game\game.exe"#, arguments: #"-window "two words""#,
                            workingDirectory: #"C:\Games\Old Game"#, name: "Play", idList: true)
        let link = try #require(ShellLink.parse(data))
        #expect(link == ShellLink(target: #"C:\Games\Old Game\game.exe"#, arguments: #"-window "two words""#,
                                  workingDirectory: #"C:\Games\Old Game"#, name: "Play"))
    }

    @Test("shortcuts that Wine's IShellLink wrote (a test installer in a scratch bottle) read back without the zero Wine counts")
    func shellLinkFromWine() throws {
        let game = try #require(ShellLink.load(from: Fixtures.url("lnk/wine-test-game.lnk")))
        #expect(game == ShellLink(target: #"C:\Games\TestGame\game.exe"#, arguments: #"-window "two words""#,
                                  workingDirectory: #"C:\Games\TestGame"#))
        #expect(LocalGameImporter.splitArguments(game.arguments ?? "") == ["-window", "two words"])
        let uninstall = try #require(ShellLink.load(from: Fixtures.url("lnk/wine-uninstall.lnk")))
        #expect(uninstall.target == #"C:\Games\TestGame\unins000.exe"#)
        #expect(uninstall.arguments == nil)
    }

    @Test("a shortcut with a Unicode LinkInfo path reads that path")
    func shellLinkUnicode() throws {
        let link = try #require(ShellLink.parse(shortcut(target: #"C:\Spiele\Café\spiel.exe"#, unicodeLinkInfo: true)))
        #expect(link.target == #"C:\Spiele\Café\spiel.exe"#)
        #expect(link.arguments == nil)
    }

    @Test("data that is not a shortcut, or is cut short, gives nil")
    func shellLinkRejects() {
        #expect(ShellLink.parse(Data("not a shortcut".utf8)) == nil)
        #expect(ShellLink.parse(Data(count: 0x4C)) == nil)
        let full = shortcut(target: #"C:\g.exe"#, arguments: "-x")
        #expect(ShellLink.parse(full.prefix(0x4C + 10)) == nil)
    }

    @Test("new Start Menu and Desktop shortcuts to programs become games; uninstallers and Recent do not")
    func shortcutScan() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let driveC = root.appending(path: "drive_c")
        let menu = driveC.appending(path: "ProgramData/Microsoft/Windows/Start Menu/Programs/Old Game")
        try FileManager.default.createDirectory(at: menu, withIntermediateDirectories: true)
        try shortcut(target: #"C:\Games\Old\game.exe"#).write(to: menu.appending(path: "Old Game.lnk"))
        try shortcut(target: #"C:\Games\Old\unins000.exe"#).write(to: menu.appending(path: "Remove.lnk"))
        try shortcut(target: #"C:\Games\Old\editor.exe"#).write(to: menu.appending(path: "Uninstall Old Game.lnk"))
        try shortcut(target: #"C:\Games\Old\manual.pdf"#).write(to: menu.appending(path: "Manual.lnk"))
        let desktop = driveC.appending(path: "users/crossover/Desktop")
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        try shortcut(target: #"C:\Games\Old\editor.exe"#).write(to: desktop.appending(path: "Level Editor.lnk"))
        let recent = driveC.appending(path: "users/crossover/AppData/Roaming/Microsoft/Windows/Recent")
        try FileManager.default.createDirectory(at: recent, withIntermediateDirectories: true)
        try shortcut(target: #"C:\Games\Old\game.exe"#).write(to: recent.appending(path: "recent.lnk"))

        let files = LocalGameImporter.shortcutFiles(driveC: driveC)
        #expect(files.map(\.lastPathComponent) == ["Manual.lnk", "Old Game.lnk", "Remove.lnk", "Uninstall Old Game.lnk", "Level Editor.lnk"])
        let games = LocalGameImporter.gameShortcuts(files)
        #expect(games.map(\.0.lastPathComponent) == ["Old Game.lnk", "Level Editor.lnk"])
        #expect(games.map(\.1.target) == [#"C:\Games\Old\game.exe"#, #"C:\Games\Old\editor.exe"#])
    }

    @Test("command-line arguments split on spaces outside double quotes")
    func arguments() {
        #expect(LocalGameImporter.splitArguments(#"-window  "two words" x"y z" """#) == ["-window", "two words", "xy z", ""])
        #expect(LocalGameImporter.splitArguments("   ").isEmpty)
    }

    // MARK: Disc

    @Test("autorun.inf names the installer; its path matches the disc without regard to case")
    func autorun() throws {
        #expect(DiskImage.autorunTarget("[AutoRun]\r\nicon=game.ico\r\nopen=Setup\\SETUP.EXE /auto\r\n") == #"Setup\SETUP.EXE"#)
        #expect(DiskImage.autorunTarget("[other]\nopen=x.exe\n[autorun]\nshellexecute=\"Install Me.exe\"\n") == "Install Me.exe")
        #expect(DiskImage.autorunTarget("[autorun]\nicon=a.ico\n") == nil)

        let volume = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: volume) }
        try Data("[autorun]\nopen=setup\\setup.exe\n".utf8).write(to: volume.appending(path: "AUTORUN.INF"))
        try file("SETUP/SETUP.EXE", in: volume)
        try file("Install.exe", in: volume)
        try file("game.exe", in: volume)
        let found = DiskImage.installers(on: volume).map { $0.pathComponents.suffix(2).joined(separator: "/") }
        #expect(found == ["SETUP/SETUP.EXE", "\(volume.lastPathComponent)/Install.exe", "\(volume.lastPathComponent)/game.exe"])
    }

    // MARK: Register and library

    @Test("a program outside the prefix is saved with its Z: path; one in drive_c with its C: path; ids stay unique")
    func register() throws {
        let paths = OssoverPaths(home: try Fixtures.temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: paths.home) }
        try Bottle(name: "games", engineID: "test-engine").save(to: paths.bottleLayout("games").bottleJSON)
        let outside = paths.home.appending(path: "Mac Games/Old Game/game.exe")
        try file("Mac Games/Old Game/game.exe", in: paths.home)
        let inside = paths.bottleLayout("games").driveC.appending(path: "Games/Other/game.exe")
        try file("bottles/games/prefix/drive_c/Games/Other/game.exe", in: paths.home)
        let importer = LocalGameImporter(paths: paths)

        let first = try importer.register(exe: outside, title: "Old Game", arguments: ["-window"], in: "games")
        #expect(first.id == "old-game")
        #expect(first.exe == "Z:" + outside.path.replacingOccurrences(of: "/", with: "\\"))
        #expect(first.args == ["-window"])
        let again = try importer.register(exe: outside, title: "Old Game Renamed", in: "games")
        #expect(again.id == "old-game")
        let other = try importer.register(exe: inside, title: "Old Game", in: "games")
        #expect(other.id == "old-game-2")
        #expect(other.exe == #"C:\Games\Other\game.exe"#)

        let bottle = try BottleStore(paths: paths).load("games")
        #expect(bottle.programs.map(\.id) == ["old-game", "old-game-2"])
        #expect(bottle.programs.first?.name == "Old Game Renamed")
        #expect(importer.newBottleName(for: "Games") == "games-2")
        #expect(importer.newBottleName(for: "Half-Life 2") == "half-life-2")

        try file("bottles/games/covers/old-game.png", in: paths.home)
        #expect(try importer.unregister(programID: "old-game", in: "games") == 1)
        #expect(try BottleStore(paths: paths).load("games").programs.map(\.id) == ["old-game-2"])
        #expect(!FileManager.default.fileExists(atPath: LocalGameImporter.coverURL(layout: paths.bottleLayout("games"), programID: "old-game").path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(throws: OssoverError.self) { try importer.unregister(programID: "old-game", in: "games") }
    }

    @Test("programs with a cover come from LocalGameSource as My Games items; the rest stay bottle programs")
    func source() async throws {
        let paths = OssoverPaths(home: try Fixtures.temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let bottle = Bottle(name: "games", engineID: "test-engine", programs: [
            Program(id: "old-game", name: "Old Game", exe: #"Z:\x\game.exe"#),
            Program(id: "tool", name: "Tool", exe: #"C:\tool.exe"#),
        ])
        try bottle.save(to: paths.bottleLayout("games").bottleJSON)
        let cover = LocalGameImporter.coverURL(layout: paths.bottleLayout("games"), programID: "old-game")
        try file("bottles/games/covers/old-game.png", in: paths.home)

        let items = await LibraryIndex(paths: paths, sources: [LocalGameSource(paths: paths), BottleProgramsSource(paths: paths)]).items()
        #expect(items.map(\.id) == ["pin:games:old-game", "pin:games:tool"])
        #expect(items.map(\.source) == [.local, .pin])
        #expect(items[0].coverURL == cover)
        #expect(items[0].bottle == "games" && items[0].programID == "old-game")
    }

    @Test("a 32-bit icon bitmap becomes a PNG, and the cover is a 600x900 PNG")
    func cover() throws {
        // A 1x1 icon: BITMAPINFOHEADER, one BGRA pixel, one AND-mask row.
        var dib = Data(count: 40)
        dib[0] = 40; dib[4] = 1; dib[8] = 2; dib[12] = 1; dib[14] = 32
        dib.append(contentsOf: [0, 0, 255, 255, 0, 0, 0, 0])
        let icon = try #require(PEIcon.pngFromDIB(dib))
        #expect(Array(icon.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
        let cover = try #require(LocalGameImporter.coverPNG(icon: icon))
        let image = try #require(CGImageSourceCreateWithData(cover as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(image.width == 600 && image.height == 900)
        #expect(PEIcon.png(fromPE: Data("MZ not a program at all, just text padding it out".utf8)) == nil)
    }
}
