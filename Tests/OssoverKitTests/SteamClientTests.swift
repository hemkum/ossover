// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// The Steam client library readers (binary appinfo.vdf, ACF files, library cache) and the Steam command lines.
// No Wine, no network. The appinfo files are built here, byte by byte, in each of the four formats.

/// One app of a test database: `appinfo.common` with these values.
private struct TestApp: Sendable {
    enum Value: Sendable {
        /// Type 0x01.
        case text(String)
        /// Type 0x02, int32.
        case number(Int)
    }

    let id: Int
    let common: [(String, Value)]
}

/// Writes Steam's binary app database in each format the reader knows.
private enum AppInfoWriter {
    static func u32(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(v).littleEndian, Array.init) }
    static func u64(_ v: Int) -> [UInt8] { withUnsafeBytes(of: UInt64(v).littleEndian, Array.init) }
    static func cString(_ s: String) -> [UInt8] { Array(s.utf8) + [0] }

    /// `appinfo { common { ... } }`. `key` writes a key inline (v27, v28) or as a table index (v29, shards).
    static func tree(_ app: TestApp, key: (String) -> [UInt8]) -> [UInt8] {
        var common: [UInt8] = []
        for (name, value) in app.common {
            switch value {
            case .number(let number): common += [0x02] + key(name) + u32(number)
            case .text(let text): common += [0x01] + key(name) + cString(text)
            }
        }
        return [0x00] + key("appinfo") + [0x00] + key("common") + common + [0x08, 0x08, 0x08]
    }

    static func single(_ apps: [TestApp], magic: UInt32) -> Data {
        var table: [String] = []
        let indexed = magic == SteamAppInfo.magic29
        let key: (String) -> [UInt8] = { name in
            guard indexed else { return cString(name) }
            if let i = table.firstIndex(of: name) { return u32(i) }
            table.append(name)
            return u32(table.count - 1)
        }
        let header = magic == SteamAppInfo.magic27 ? 40 : 60
        var body: [UInt8] = []
        for app in apps {
            let kv = tree(app, key: key)
            body += u32(app.id) + u32(header + kv.count) + [UInt8](repeating: 0, count: header) + kv
        }
        body += u32(0)
        var out = u32(Int(magic)) + u32(1)
        if indexed {
            let start = out.count + 8
            out += u64(start + body.count) + body + u32(table.count) + table.flatMap(cString)
        } else {
            out += body
        }
        return Data(out)
    }

    static func shard(_ apps: [TestApp]) -> Data {
        var table: [String] = []
        let key: (String) -> [UInt8] = { name in
            if let i = table.firstIndex(of: name) { return u32(i) }
            table.append(name)
            return u32(table.count - 1)
        }
        var index: [UInt8] = []
        var data: [UInt8] = []
        for app in apps {
            let record = [UInt8](repeating: 0, count: 20) + tree(app, key: key)
            index += u32(app.id) + u32(data.count) + u32(record.count) + u32(0)
            data += record
        }
        let strings = table.flatMap(cString)
        let header = u32(Int(SteamAppInfo.magicShard)) + u32(0) + u32(0) + u32(0)
            + u32(apps.count) + u32(index.count) + u32(table.count) + u32(strings.count) + u32(data.count) + u32(0) + u32(0)
        return Data(header + index + strings + data)
    }
}

private let witcher = TestApp(id: 292030, common: [("name", .text("The Witcher 3: Wild Hunt")), ("type", .text("Game")),
                                                   ("oslist", .text("windows"))])
private let portal = TestApp(id: 400, common: [("name", .text("Portal")), ("type", .text("game"))])
private let portalDemo = TestApp(id: 401, common: [("name", .text("Portal Demo")), ("type", .text("demo")), ("parent", .number(400))])
private let soundtrack = TestApp(id: 500, common: [("name", .text("Portal Soundtrack")), ("type", .text("music"))])
private let redist = TestApp(id: 228980, common: [("name", .text("Steamworks Common Redistributables")), ("type", .text("tool"))])

@Suite struct SteamAppInfoTests {
    @Test("v27, v28, v29 and shard files give the same apps: name, type, parent from an int32")
    func everyFormat() throws {
        let apps = [witcher, portal, portalDemo]
        let files = [AppInfoWriter.single(apps, magic: SteamAppInfo.magic27), AppInfoWriter.single(apps, magic: SteamAppInfo.magic28),
                     AppInfoWriter.single(apps, magic: SteamAppInfo.magic29), AppInfoWriter.shard(apps)]
        for data in files {
            let parsed = try SteamAppInfo.parse(data)
            #expect(parsed.count == 3)
            #expect(parsed[292030] == SteamAppInfo.App(name: "The Witcher 3: Wild Hunt", type: "Game", oslist: "windows"))
            #expect(parsed[401]?.parent == 400)
            #expect(parsed[401]?.isPlayable == true)
            #expect(parsed[292030]?.isPlayable == true, "type compares without case")
        }
    }

    @Test("`only` keeps the wanted apps")
    func onlyWanted() throws {
        let data = AppInfoWriter.single([witcher, portal, soundtrack], magic: SteamAppInfo.magic29)
        #expect(Set(try SteamAppInfo.parse(data, only: [400, 500]).keys) == [400, 500])
        #expect(Set(try SteamAppInfo.parse(AppInfoWriter.shard([witcher, portal]), only: [400]).keys) == [400])
    }

    @Test("an unknown magic and a cut file throw, they do not crash")
    func badFiles() throws {
        #expect(throws: OssoverError.self) { try SteamAppInfo.parse(Data([1, 2, 3, 4, 5, 6, 7, 8])) }
        let good = AppInfoWriter.single([witcher], magic: SteamAppInfo.magic28)
        #expect(throws: OssoverError.self) { try SteamAppInfo.parse(good.prefix(good.count - 20)) }
        let shard = AppInfoWriter.shard([witcher])
        #expect(throws: OssoverError.self) { try SteamAppInfo.parse(shard.prefix(shard.count - 1)) }
    }

    @Test("read(steamRoot:) uses appcache/appinfo.vdf, else the appcache/appinfo/appinfo_*.vdf shards")
    func filesUnderSteamRoot() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try SteamAppInfo.read(steamRoot: root).isEmpty, "no database before Steam wrote one")
        let shards = root.appending(path: "appcache/appinfo")
        try FileManager.default.createDirectory(at: shards, withIntermediateDirectories: true)
        try AppInfoWriter.shard([witcher]).write(to: shards.appending(path: "appinfo_0.vdf"))
        try AppInfoWriter.shard([portal]).write(to: shards.appending(path: "appinfo_1.vdf"))
        #expect(Set(try SteamAppInfo.read(steamRoot: root).keys) == [292030, 400])
        try AppInfoWriter.single([soundtrack], magic: SteamAppInfo.magic29).write(to: root.appending(path: "appcache/appinfo.vdf"))
        #expect(Set(try SteamAppInfo.read(steamRoot: root).keys) == [500])
    }
}

@Suite struct SteamLibrarySourceTests {
    /// A Steam folder: Witcher 3 installed, Portal owned, a download at 25 %, the redistributables, a demo, a soundtrack.
    private func steamRoot() throws -> URL {
        let fm = FileManager.default
        let root = try Fixtures.temporaryDirectory()
        let steamapps = root.appending(path: "steamapps")
        try fm.createDirectory(at: steamapps, withIntermediateDirectories: true)
        try fm.copyItem(at: Fixtures.url("acf/appmanifest_292030.acf"), to: steamapps.appending(path: "appmanifest_292030.acf"))
        try #""AppState" { "appid" "228980" "name" "Steamworks Common Redistributables" "StateFlags" "4" }"#
            .write(to: steamapps.appending(path: "appmanifest_228980.acf"), atomically: true, encoding: .utf8)
        try #""AppState" { "appid" "620" "name" "Portal 2" "StateFlags" "1026" "BytesToDownload" "400" "BytesDownloaded" "100" }"#
            .write(to: steamapps.appending(path: "appmanifest_620.acf"), atomically: true, encoding: .utf8)
        try "not an acf".write(to: steamapps.appending(path: "appmanifest_1.acf"), atomically: true, encoding: .utf8)

        let cache = root.appending(path: "appcache/librarycache")
        for id in [292030, 400, 401, 500] {
            try fm.createDirectory(at: cache.appending(path: String(id)), withIntermediateDirectories: true)
        }
        let art = cache.appending(path: "400/abc123")
        try fm.createDirectory(at: art, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8]).write(to: art.appending(path: "library_600x900.jpg"))
        try AppInfoWriter.single([witcher, portal, portalDemo, soundtrack, redist], magic: SteamAppInfo.magic29)
            .write(to: root.appending(path: "appcache/appinfo.vdf"))
        return root
    }

    @Test("installed from ACF files, owned from the library cache; tools, soundtracks and demos of owned games left out")
    func items() throws {
        let root = try steamRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let items = SteamLibrarySource.items(steamRoot: root, bottle: "steam")

        #expect(items.map(\.id) == ["steam:400", "steam:620", "steam:292030"])
        #expect(items.map(\.title) == ["Portal", "Portal 2", "The Witcher 3: Wild Hunt"])
        #expect(items.allSatisfy { $0.source == .steam && $0.bottle == "steam" && $0.programID == nil })
        #expect(items.map(\.steamAppID) == [400, 620, 292030])
        #expect(items.map(\.installState) == [.notInstalled, .installing(progress: 0.25), .installed])
        #expect(items[0].coverURL?.isFileURL == true, "the client's own art comes first")
        #expect(items[0].coverURL?.path.hasSuffix("appcache/librarycache/400/abc123/library_600x900.jpg") == true)
        #expect(items[2].coverURL?.absoluteString == "https://cdn.cloudflare.steamstatic.com/steam/apps/292030/library_600x900.jpg")
    }

    @Test("before the first sign-in (no library cache, no appinfo) only the installed games show")
    func beforeSignIn() throws {
        let root = try steamRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: root.appending(path: "appcache"))
        let items = SteamLibrarySource.items(steamRoot: root, bottle: "steam")
        #expect(items.map(\.id) == ["steam:620", "steam:228980", "steam:292030"],
                "without appinfo the type is unknown, so the redistributables stay")
    }

    @Test("old clients' flat library cache files count as owned")
    func flatCacheNames() throws {
        let cache = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: cache) }
        try Data().write(to: cache.appending(path: "70_library_600x900.jpg"))
        try FileManager.default.createDirectory(at: cache.appending(path: "220"), withIntermediateDirectories: true)
        #expect(SteamLibrarySource.ownedAppIDs(libraryCache: cache) == [70, 220])
    }

    @Test("a home without the steam bottle gives no items and no error")
    func noBottle() async throws {
        let home = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(try await SteamLibrarySource(paths: OssoverPaths(home: home)).items().isEmpty)
    }
}

@Suite struct SteamClientTests {
    @Test("install and play hand Steam its own commands")
    func commandLines() {
        #expect(SteamClient.installArguments(appID: 292030) == ["steam://install/292030"])
        #expect(SteamClient.playArguments(appID: 292030) == ["-silent", "-applaunch", "292030"])
    }

    @Test("Steam's window process is found by the Windows command line that Wine gives it")
    func webHelper() {
        #expect(SteamClient.isWebHelper(#"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe -nocrashdialog"#))
        #expect(!SteamClient.isWebHelper(#"C:\Program Files (x86)\Steam\steam.exe -cef-disable-gpu-compositing"#), "the updater dialog")
        #expect(!SteamClient.isWebHelper(#"C:\windows\system32\explorer.exe /desktop"#))
        #expect(!SteamClient.isWebHelper("/Applications/Steam.app/Contents/Frameworks/steamwebhelper.app/Contents/MacOS/steamwebhelper"))
    }

    @Test("a copy target that a Steam update removed is placed again; present targets are not touched")
    func restoreCopies() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ossover-restore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appending(path: "engine/d3d11.dll"), cef = dir.appending(path: "cef.win64")
        try FileManager.default.createDirectory(at: src.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("dxvk".utf8).write(to: src)
        let missing = cef.appending(path: "d3d11.dll"), present = cef.appending(path: "dxgi.dll")
        try FileManager.default.createDirectory(at: cef, withIntermediateDirectories: true)
        try Data("kept".utf8).write(to: present)
        let actions: [RecipeAction] = [.copyFile(from: src, to: missing), .copyFile(from: src, to: present), .note("n")]
        #expect(try SteamClient.restoreMissingCopies(actions) == [missing])
        #expect(try Data(contentsOf: missing) == Data("dxvk".utf8))
        #expect(try Data(contentsOf: present) == Data("kept".utf8))
        #expect(try SteamClient.restoreMissingCopies(actions).isEmpty)
    }

    @Test("the bottle layout: drive_c/Program Files (x86)/Steam/steam.exe")
    func layout() {
        let client = SteamClient(paths: Fixtures.paths)
        #expect(client.root.path.hasSuffix("bottles/steam/prefix/drive_c/Program Files (x86)/Steam"))
        #expect(!client.isInstalled)
    }

    @Test("tools/steam-setup.json pins Valve's installer by URL, SHA-256 and size")
    func installerPin() throws {
        let source = try SteamClient.installerSource(resources: Fixtures.repoRoot)
        #expect(source.url.absoluteString == "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe")
        #expect(source.isPinned)
        #expect(source.sha256.count == 64)
        #expect(source.size == 2_380_800)
        try source.validate()
    }

    @Test("a changed installer is refused with a clear message")
    func changedInstaller() async throws {
        let home = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let fake = home.appending(path: "SteamSetup.exe")
        try Data("not Valve's file".utf8).write(to: fake)
        var source = try SteamClient.installerSource(resources: Fixtures.repoRoot)
        source.url = fake
        source.size = nil
        let client = SteamClient(paths: OssoverPaths(home: home))
        do {
            _ = try await client.fetchInstaller(source)
            Issue.record("a file that does not match the pin was accepted")
        } catch SteamClient.Failure.installerChanged(let detail) {
            #expect(detail.contains("SteamSetup.exe"))
        }
        let message = SteamClient.Failure.installerChanged("x").localizedDescription
        #expect(message.contains("Valve changed the Steam installer"))
        #expect(message.contains("Report a Problem"))
    }
}
