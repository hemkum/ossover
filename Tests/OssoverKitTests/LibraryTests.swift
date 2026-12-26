// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// LibraryIndex over fixture bottles in a temporary OSSOVER_HOME, and library.json. No Wine, no network.

/// A home with the fixture witcher3 bottle, a bottle with two programs, an empty bottle and the Steam client bottle.
private func fixtureHome() throws -> OssoverPaths {
    let paths = OssoverPaths(home: try Fixtures.temporaryDirectory())
    let witcher = paths.bottleLayout("witcher3")
    try FileManager.default.createDirectory(at: witcher.root, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: Fixtures.url("bottles/witcher3/bottle.json"), to: witcher.bottleJSON)
    let tools = Bottle(name: "tools", engineID: "test-engine", programs: [
        Program(id: "editor", name: "Editor", exe: #"C:\Tools\editor.exe"#),
        Program(id: "a-game", name: "Another Game", exe: #"C:\Games\a.exe"#),
    ])
    try tools.save(to: paths.bottleLayout("tools").bottleJSON)
    try Bottle(name: "test", engineID: "test-engine").save(to: paths.bottleLayout("test").bottleJSON)
    // The Steam client's own program is not a game: no test lists it.
    try Bottle(name: SteamClient.bottleName, engineID: "test-engine", programs: [
        Program(id: SteamClient.programID, name: "Steam", exe: SteamClient.windowsExe),
    ]).save(to: paths.bottleLayout(SteamClient.bottleName).bottleJSON)
    // An Epic game's launch settings (epic-<appName>) are not a second game: no test lists them.
    try Bottle(name: EpicBottle.name, engineID: "test-engine", programs: [
        Program(id: "epic-examplequest", name: "Example Quest", exe: #"C:\Games\ExampleQuest\x.exe"#, args: ["-dx11"]),
    ]).save(to: paths.bottleLayout(EpicBottle.name).bottleJSON)
    return paths
}

private struct StubSource: GameSource {
    let result: [LibraryItem]?
    func items() async throws -> [LibraryItem] {
        guard let result else { throw OssoverError.missing("stub source") }
        return result
    }
}

@Suite struct LibraryTests {
    @Test("one pin item per bottle program, sorted by title; Steam art only where bottle.json has a Steam app id")
    func bottlePrograms() async throws {
        let paths = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let items = await LibraryIndex(paths: paths).items()

        #expect(items.map(\.id) == ["pin:tools:a-game", "pin:tools:editor", "pin:witcher3:witcher3"])
        #expect(items.map(\.title) == ["Another Game", "Editor", "The Witcher 3"])
        let witcher = try #require(items.last)
        #expect(witcher.source == .pin)
        #expect(witcher.bottle == "witcher3")
        #expect(witcher.programID == "witcher3")
        #expect(witcher.steamAppID == 292030)
        #expect(witcher.installState == .installed)
        #expect(witcher.coverURL?.absoluteString == "https://cdn.cloudflare.steamstatic.com/steam/apps/292030/library_600x900.jpg")
        #expect(items[0].coverURL == nil)
        #expect(items.allSatisfy { !$0.isFavorite && $0.lastPlayed == nil })
    }

    @Test("favorites and last played come from library.json, which round-trips")
    func state() async throws {
        let paths = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let url = LibraryState.url(paths: paths)
        #expect(url.lastPathComponent == "library.json")
        #expect(try LibraryState.load(from: url) == LibraryState())

        let played = Date(timeIntervalSince1970: 1_800_000_000)
        try LibraryState.update(at: url) { state in
            state.setFavorite("pin:witcher3:witcher3", true)
            state.setFavorite("pin:tools:editor", true)
            state.setFavorite("pin:tools:editor", false)
            state.markPlayed("pin:witcher3:witcher3", at: played)
        }
        let saved = try LibraryState.load(from: url)
        #expect(saved.schema == LibraryState.currentSchema)
        #expect(saved.favorites == ["pin:witcher3:witcher3"])
        #expect(saved.lastPlayed == ["pin:witcher3:witcher3": played])

        let witcher = try #require(await LibraryIndex(paths: paths).items().first { $0.id == "pin:witcher3:witcher3" })
        #expect(witcher.isFavorite)
        #expect(witcher.lastPlayed == played)
    }

    @Test("a library.json that does not load is not overwritten, and the library still shows")
    func corruptState() async throws {
        let paths = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let url = LibraryState.url(paths: paths)
        try Data("{not json".utf8).write(to: url)

        #expect(throws: OssoverError.self) { try LibraryState.update(at: url) { $0.setFavorite("x", true) } }
        #expect(try String(contentsOf: url, encoding: .utf8) == "{not json")
        #expect(await LibraryIndex(paths: paths).items().count == 3)
    }

    @Test("ids are unique across sources (the first source wins) and a failing source is skipped")
    func sources() async throws {
        let paths = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let steam = LibraryItem(id: LibraryItem.steamID(appID: 292030), title: "The Witcher 3: Wild Hunt", source: .steam,
                                steamAppID: 292030, installState: .installing(progress: 0.5))
        let duplicate = LibraryItem(id: "pin:witcher3:witcher3", title: "Duplicate", source: .pin, installState: .notInstalled)
        let index = LibraryIndex(paths: paths, sources: [BottleProgramsSource(paths: paths), StubSource(result: nil),
                                                         StubSource(result: [steam, duplicate])])
        let items = await index.items()

        #expect(items.map(\.id) == ["pin:tools:a-game", "pin:tools:editor", "pin:witcher3:witcher3", "steam:292030"])
        #expect(items.first { $0.id == "pin:witcher3:witcher3" }?.title == "The Witcher 3")
        #expect(items.last?.installState == .installing(progress: 0.5))
    }

    @Test("id formats")
    func ids() {
        #expect(LibraryItem.pinID(bottle: "b", program: "p") == "pin:b:p")
        #expect(LibraryItem.steamID(appID: 10) == "steam:10")
        #expect(LibraryItem.epicID(appName: "Fortnite") == "epic:Fortnite")
        let uuid = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
        #expect(LibraryItem.localID(uuid) == "local:6f9619ff-8b86-d011-b42d-00c04fc964ff")
    }
}
