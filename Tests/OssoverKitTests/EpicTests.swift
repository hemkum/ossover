// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// Epic through Legendary. The fixtures under Tests/Fixtures/epic follow the JSON shapes in
// legendary 0.21.1's source (models/game.py, cli.py). They were written by hand, not captured
// from an Epic account. No Legendary run, no network, no Wine.

@Suite struct EpicTests {
    static let token = "0123456789abcdef0123456789abcdef"

    // MARK: Redaction

    @Test("secret arguments become [redacted], case-insensitive; other arguments stay")
    func redaction() {
        let args = ["-AUTH_PASSWORD=\(Self.token)", "-auth_password=x", "-epicusername=someone", "-epicuserid=42",
                    "-epicovt=/tmp/a.ovt", "-epicapp=ExampleQuest", "auth", "--code", "abc123", "--code=def456", "-nosplash"]
        #expect(SecretArguments.redact(args) == [
            "-AUTH_PASSWORD=[redacted]", "-auth_password=[redacted]", "-epicusername=[redacted]", "-epicuserid=[redacted]",
            "-epicovt=[redacted]", "-epicapp=ExampleQuest", "auth", "--code", "[redacted]", "--code=[redacted]", "-nosplash",
        ])
    }

    @Test("a launch log header shows [redacted] and never the game token or the account")
    func headerRedaction() throws {
        let launch = try EpicLaunch.parse(Fixtures.data("epic/launch.json"))
        let command = Shell.commandLine("/x/wine", [launch.executable.path] + launch.arguments)
        let header = WineRunner.header(engine: Fixtures.engine(capabilities: Fixtures.crossOver), bottle: Bottle(name: "epic", engineID: "test-engine"),
                                       program: "epic-examplequest", renderer: .wined3d, env: [:], command: command)
        #expect(header.contains("-AUTH_PASSWORD=[redacted]"))
        #expect(!header.contains(Self.token))
        #expect(!header.contains("someone"))
        #expect(Shell.commandLine("/x/legendary", ["auth", "--code", "secretcode"]) == "/x/legendary auth --code [redacted]")
    }

    // MARK: Legendary JSON

    @Test("list --json: titles, covers prefer the 2:3 box art, DLC stays out")
    func ownedGames() throws {
        let games = try JSONDocument.decode([EpicGame].self, from: Fixtures.data("epic/list.json"))
        #expect(games.map(\.appName) == ["ExampleQuest", "WideOnly", "NoArt"])
        #expect(games.map(\.title) == ["Example Quest", "Wide Only Game", "No Art Game"])
        #expect(games.map(\.coverURL?.absoluteString) == [
            "https://cdn1.epicgames.com/example/tall.jpg", "https://cdn1.epicgames.com/wideonly/wide.jpg", nil,
        ])
    }

    @Test("library items: installed games get the epic bottle, DLC is skipped, an installed game missing from the owned list still shows")
    func libraryItems() throws {
        let owned = try JSONDocument.decode([EpicGame].self, from: Fixtures.data("epic/list.json"))
        let installed = try JSONDocument.decode([EpicInstalledGame].self, from: Fixtures.data("epic/list-installed.json"))
        let items = EpicLibrarySource.items(owned: owned, installed: installed)

        #expect(items.map(\.id) == ["epic:ExampleQuest", "epic:WideOnly", "epic:NoArt", "epic:RemovedOffer"])
        #expect(items.map(\.installState) == [.installed, .notInstalled, .notInstalled, .installed])
        #expect(items.map(\.bottle) == ["epic", nil, nil, "epic"])
        #expect(items.allSatisfy { $0.source == .epic && $0.programID == nil })
        #expect(items[3].title == "Removed Offer")
    }

    @Test("epic:<appName> ids round-trip; other ids give nil")
    func appNames() {
        #expect(EpicLibrarySource.appName(fromID: LibraryItem.epicID(appName: "Fortnite")) == "Fortnite")
        #expect(EpicLibrarySource.appName(fromID: "epic:") == nil)
        #expect(EpicLibrarySource.appName(fromID: "pin:witcher3:witcher3") == nil)
    }

    @Test("launch --json: exe under the game folder, working directory, arguments in Legendary's order")
    func launch() throws {
        let launch = try EpicLaunch.parse(Fixtures.data("epic/launch.json"))
        let dir = "/Users/x/Library/Application Support/ossover/bottles/epic/prefix/drive_c/Games/ExampleQuest"
        #expect(launch.executable.path == dir + "/Binaries/Win64/ExampleQuest.exe")
        #expect(launch.workingDirectory.path == dir + "/Binaries/Win64")
        #expect(launch.arguments.first == "-nosplash")
        #expect(launch.arguments.contains("-AUTH_PASSWORD=\(Self.token)"))
        #expect(throws: OssoverError.self) { try EpicLaunch.parse(Data(#"{"game_executable": "", "game_directory": ""}"#.utf8)) }
    }

    @Test("the ownership token is copied into the prefix (0600) and passed as a C:\\ path with no space; a saved epic-<app> program adds args and env")
    func ownershipTokenAndSavedProgram() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let tmp = root.appending(path: "Application Support/legendary/config/tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let token = tmp.appending(path: "examplensexampleitem.ovt")
        try Data("ovt-bytes".utf8).write(to: token)
        let prefix = root.appending(path: "prefix", directoryHint: .isDirectory)
        let launch = EpicLaunch(executable: URL(fileURLWithPath: "/g/Game.exe"), workingDirectory: URL(fileURLWithPath: "/g"),
                                arguments: ["-AUTH_PASSWORD=\(Self.token)", "-epicovt=\(token.path)", "-EpicPortal"])

        var bottle = Bottle(name: "epic", engineID: "test-engine")
        bottle.upsert(Program(id: "epic-examplequest", name: "Example Quest", exe: "C:\\g\\Game.exe", args: ["-dx11"], env: ["X": "1"]))
        let program = try LegendaryClient.program(appName: "ExampleQuest", title: "Example Quest", launch: launch, bottle: bottle, prefix: prefix)

        let ovt = "-epicovt=C:\\ProgramData\\ossover\\epic\\examplensexampleitem.ovt"
        #expect(program.args == ["-AUTH_PASSWORD=\(Self.token)", ovt, "-EpicPortal", "-dx11"])
        #expect(program.args.allSatisfy { !$0.contains(" ") })
        #expect(program.env == ["X": "1"] && program.id == "epic-examplequest" && program.exe == "/g/Game.exe")
        let copy = prefix.appending(path: "drive_c/ProgramData/ossover/epic/examplensexampleitem.ovt")
        #expect(try Data(contentsOf: copy) == Data("ovt-bytes".utf8))
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)

        let plain = try LegendaryClient.program(appName: "Other", title: "Other", launch: launch, bottle: bottle, prefix: prefix)
        #expect(plain.args == ["-AUTH_PASSWORD=\(Self.token)", ovt, "-EpicPortal"] && plain.env.isEmpty)
    }

    // MARK: Install output

    @Test("install arguments answer every prompt")
    func installArguments() {
        #expect(LegendaryClient.installArguments(appName: "ExampleQuest", basePath: URL(fileURLWithPath: "/b/drive_c/Games")) ==
                ["install", "ExampleQuest", "--platform", "Windows", "--base-path", "/b/drive_c/Games", "-y", "--skip-sdl"])
    }

    @Test("progress is the last '= Progress: N%' value")
    func progress() throws {
        #expect(LegendaryClient.progress(in: try Fixtures.text("epic/install.log")) == 0.3725)
        #expect(LegendaryClient.progress(in: "[DLManager] INFO: = Progress: 100.00% (8/8)") == 1)
        #expect(LegendaryClient.progress(in: "[cli] INFO: Download size: 1024.00 MiB") == nil)
    }

    @Test("install failures: the lock, disk space, and nothing for a normal log")
    func installFailure() throws {
        #expect(LegendaryClient.installFailure(in: "[cli] ERROR: Failed to acquire installed data lock, only one instance of Legendary may install/import/move applications at a time.")?
            .hasPrefix("Another Epic download is running") == true)
        let space = LegendaryClient.installFailure(in: try Fixtures.text("epic/install-nospace.log"))
        #expect(space?.hasPrefix("This Mac does not have enough free disk space") == true)
        #expect(LegendaryClient.installFailure(in: try Fixtures.text("epic/install.log")) == nil)
    }

    // MARK: Sign-in

    @Test("the sign-in page sends the user to the code page; the code comes from its JSON, from localhost, or from a paste")
    func signInCodes() throws {
        let login = try #require(URLComponents(url: EpicSignIn.loginURL, resolvingAgainstBaseURL: false))
        #expect(login.host == "www.epicgames.com" && login.path == "/id/login")
        #expect(login.queryItems?.first { $0.name == "redirectUrl" }?.value == EpicSignIn.redirectURL.absoluteString)
        #expect(EpicSignIn.isRedirectPage(EpicSignIn.redirectURL))
        #expect(!EpicSignIn.isRedirectPage(EpicSignIn.loginURL))

        let body = #"{"warning":"Do not share this code with any 3rd party service.","redirectUrl":"https://localhost/launcher/authorized?code=abc","authorizationCode":"abc123","exchangeCode":null,"sid":null}"#
        #expect(EpicSignIn.code(fromRedirectBody: body) == "abc123")
        #expect(EpicSignIn.code(fromRedirectBody: #"{"redirectUrl":"https://www.epicgames.com/id/login","authorizationCode":null,"sid":null}"#) == nil)
        #expect(EpicSignIn.code(fromRedirectBody: "<html>not json</html>") == nil)

        #expect(EpicSignIn.code(fromLocalhost: URL(string: "http://localhost/launcher/authorized?code=abc123")!) == "abc123")
        #expect(EpicSignIn.code(fromLocalhost: URL(string: "https://www.epicgames.com/?code=abc123")!) == nil)

        #expect(EpicSignIn.code(fromPasted: "  \"abc123\"\n") == "abc123")
        #expect(EpicSignIn.code(fromPasted: body) == "abc123")
        #expect(EpicSignIn.code(fromPasted: "  ") == nil)
    }

    @Test("a code that is not plain letters and digits is refused before Legendary runs")
    func badCode() async throws {
        let client = LegendaryClient(paths: OssoverPaths(home: try Fixtures.temporaryDirectory()))
        defer { try? FileManager.default.removeItem(at: client.paths.home) }
        for code in ["", "--delete", "abc def", "abc;rm"] {
            await #expect(throws: OssoverError.self) { try await client.signIn(code: code) }
        }
    }

    // MARK: Binary

    @Test("tools/legendary.json is pinned: version 0.21.1, 64-hex SHA-256, size, GitHub release URL")
    func manifest() throws {
        let manifest = try LegendaryManifest.load(from: Fixtures.repoRoot.appending(path: LegendaryManifest.resourcePath))
        #expect(manifest.id == "legendary" && manifest.version == "0.21.1")
        #expect(manifest.source.isPinned && ArtifactSource.isValidSHA256(manifest.source.sha256))
        #expect((manifest.source.size ?? 0) > 0)
        #expect(manifest.source.url.absoluteString.hasPrefix("https://github.com/legendary-gl/legendary/releases/download/0.21.1/"))
    }

    @Test("install copies a verified binary, makes it executable, makes the config folder private; a wrong hash is refused")
    func installBinary() async throws {
        let home = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let fake = home.appending(path: "legendary_macOS_arm64")
        let bytes = Data("#!/bin/sh\necho 0.21.1\n".utf8)
        try bytes.write(to: fake)
        let client = LegendaryClient(paths: OssoverPaths(home: home.appending(path: "ossover")))
        func manifest(sha256: String) -> LegendaryManifest {
            LegendaryManifest(schema: LegendaryManifest.currentSchema, id: "legendary", version: "0.21.1",
                              source: ArtifactSource(url: fake, sha256: sha256, size: Int64(bytes.count)))
        }

        await #expect(throws: OssoverError.self) { try await client.install(manifest(sha256: String(repeating: "0", count: 64))) }
        #expect(!client.isInstalled)

        try await client.install(manifest(sha256: SHA256Hasher.hex(of: bytes)))
        #expect(client.isInstalled)
        #expect(!client.isSignedIn)
        let mode = try FileManager.default.attributesOfItem(atPath: client.configDirectory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        #expect(try await EpicLibrarySource(paths: client.paths).items().isEmpty)
    }
}
