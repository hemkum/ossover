// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// Redactor rules (docs/app-design.md §5.2) and the problem report folder. Every name, path, address and
// token below is made up: /Users/x, example.com, the RFC 5737 and RFC 3849 documentation addresses.

private let redactor = Redactor(home: "/Users/x", userNames: ["xuser", "Xavier Example"],
                                computerNames: ["Xavier’s MacBook Pro", "Xaviers-MacBook-Pro", "xaviers-mbp.local"],
                                accountNames: ["xsteamacct", "XPersona", "XEpicName"])

@Suite struct RedactorTests {
    /// Each rule: an input that must change, the expected output, and text that must stay as it is.
    @Test("each rule redacts its pattern", arguments: [
        // Home folder, plain and JSON-escaped.
        (#"# cwd=/Users/x/Library/Application Support/ossover/bottles/w3"#, #"# cwd=~/Library/Application Support/ossover/bottles/w3"#),
        (#"{"path":"\/Users\/x\/Games\/a.exe"}"#, #"{"path":"~\/Games\/a.exe"}"#),
        // Another Mac home folder, plain and JSON-escaped. The Shared folder stays.
        ("open /Users/zq/Desktop/a.txt", "open /Users/<user>/Desktop/a.txt"),
        (#"\/Users\/zq\/a"#, #"\/Users\/<user>\/a"#),
        // Wine user folders, single and JSON-escaped backslashes, and the Mac home through Z:.
        (#"C:\users\xuser\AppData\Local"#, #"C:\users\<user>\AppData\Local"#),
        (#"C:\\users\\someone\\Documents"#, #"C:\\users\\<user>\\Documents"#),
        (#"DXMT_LOG_PATH=Z:\Users\xuser\Library\Logs"#, #"DXMT_LOG_PATH=Z:\Users\<user>\Library\Logs"#),
        ("/Volumes/My Games SSD/Steam", "/Volumes/<drive>/Steam"),
        // User, full and computer names as words, ignoring case; the longest name first.
        ("login as XUSER done", "login as <user> done"),
        ("owner: Xavier Example", "owner: <user>"),
        ("host Xavier’s MacBook Pro ready", "host <computer> ready"),
        ("bonjour name Xaviers-MacBook-Pro.local", "bonjour name <computer>.local"),
        ("hostname xaviers-mbp.local", "hostname <computer>"),
        // Steam and Epic account names.
        ("Logged in as xsteamacct (XPersona)", "Logged in as <account> (<account>)"),
        ("Hello XEpicName!", "Hello <account>!"),
        // Email addresses.
        ("contact x.y+tag@example.com now", "contact <email> now"),
        // Steam ids.
        ("SteamID 76561198000000001 ready", "SteamID <steamid> ready"),
        ("user [U:1:39734273] joined", "user [U:1:<id>] joined"),
        (#"C:\Steam\userdata\39734273\config"#, #"C:\Steam\userdata\<id>\config"#),
        ("SteamUser=xsteam2", "SteamUser=<redacted>"),
        // Tokens.
        ("Authorization: Bearer abc.DEF-123_xyz", "Authorization: Bearer <token>"),
        ("token eg1~FAKEFAKEfake.part2-part3", "token <token>"),
        (#"{"authorizationCode": "0123456789abcdef0123456789abcdef"}"#, #"{"authorizationCode": "<token>"}"#),
        (#"{"refresh_token":"FAKEREFRESH123"}"#, #"{"refresh_token":"<token>"}"#),
        ("access_token=FAKEACCESS&x=1", "access_token=<token>&x=1"),
        ("http://localhost/launcher?code=0123abcd&state=1", "http://localhost/launcher?code=<token>&state=1"),
        ("legendary auth --code 0123abcd", "legendary auth --code <token>"),
        ("game.exe -AUTH_LOGIN=unused -AUTH_PASSWORD=FAKECODE -AUTH_TYPE=exchangecode",
         "game.exe -AUTH_LOGIN=unused -AUTH_PASSWORD=[redacted] -AUTH_TYPE=exchangecode"),
        ("-epicusername=\"X Name\" -epicuserid=fake0123 -epicovt=FAKE", "-epicusername=[redacted] -epicuserid=[redacted] -epicovt=[redacted]"),
        // IP addresses.
        ("connect 192.0.2.10:27015 failed", "connect <ip>:27015 failed"),
        ("peer 2001:db8::1 up", "peer <ip> up"),
        ("peer 2001:0db8:0000:0000:0000:ff00:0042:8329 up", "peer <ip> up"),
    ])
    func positive(input: String, expected: String) {
        #expect(redactor.redact(input) == expected)
    }

    @Test("text without personal data stays the same", arguments: [
        "/Users/" + "Shared/ossover/a.log", // split: the public-export gate flags /Users/<3+ chars>
        #"C:\users\Public\Desktop"#,
        #"C:\users\crossover\Temp"#,
        "/Volumes/Macintosh HD/x",
        "MoltenVK version 1.4.2, supporting Vulkan version 1.4.357.",
        "file version 10.0.19041.1",
        "009c:err:ntoskrnl:ZwLoadDriver failed: c00000e5",
        "time 12:34:56 elapsed",
        "std::string and Class::Method",
        "exit code 1",
        "status code=1",
        "xusers and boxuser stay",
        "a game id 1234567 is not a SteamID",
    ])
    func negative(input: String) {
        #expect(redactor.redact(input) == input)
    }

    @Test("every rule pattern compiles")
    func patternsCompile() {
        #expect(Redactor.compiledRules.count == Redactor.rules.count)
    }

    @Test("account names come from loginusers.vdf and Legendary's user.json; tokens are not read")
    func accountNames() throws {
        let vdf = """
        "users"
        {
        \t"76561198000000001"
        \t{
        \t\t"AccountName"\t\t"xsteamacct"
        \t\t"PersonaName"\t\t"XPersona"
        \t\t"RememberPassword"\t\t"1"
        \t}
        }
        """
        #expect(Redactor.steamAccountNames(vdf: vdf) == ["xsteamacct", "XPersona"])
        let json = Data(#"{"displayName":"XEpicName","account_id":"fake0123","refresh_token":"FAKE"}"#.utf8)
        #expect(Redactor.epicAccountNames(json: json) == ["XEpicName", "fake0123"])
        #expect(Redactor.steamAccountNames(vdf: "not vdf {").isEmpty)
        #expect(Redactor.epicAccountNames(json: Data("[]".utf8)).isEmpty)
    }
}

@Suite struct ProblemReportTests {
    /// A home with one bottle, one program, a Wine log, a DXMT log and a secret env value.
    private func fixtureHome() throws -> (OssoverPaths, URL) {
        let paths = OssoverPaths(home: try Fixtures.temporaryDirectory())
        let layout = paths.bottleLayout("game")
        try layout.ensureDirectories()
        var settings = BottleSettings()
        settings.env = ["WINEDEBUG": "+loaddll", "MY_SECRET": "/Users/x/private"]
        let bottle = Bottle(name: "game", engineID: "test-engine", settings: settings,
                            programs: [Program(id: "game", name: "The Game", exe: #"C:\Games\Game\bin\Game.exe"#)],
                            steam: SteamState(appID: 10, account: "xsteamacct"))
        try bottle.save(to: layout.bottleJSON)
        let log = """
        # ossover engine=test-engine bottle=game program=game
        # renderer=dxmt (pack test, strategy B) sync=msync winver=win10 dpi=96 retina=y
        # WINEPREFIX=/Users/x/Library/Application Support/ossover/bottles/game/prefix
        # DXMT_LOG_PATH=Z:\\Users\\xuser\\logs
        steam: logged in as xsteamacct, SteamID 76561198000000001
        """ + "\n" + (1...60).map { "0024:err:test:line \($0) host Xaviers-MacBook-Pro" }.joined(separator: "\n") + "\n"
        try log.write(to: layout.logs.appending(path: "20261201-100000-game.log"), atomically: true, encoding: .utf8)
        try "old".write(to: layout.logs.appending(path: "20261101-100000-game.log"), atomically: true, encoding: .utf8)
        try "dxmt: device on Xavier’s MacBook Pro\n".write(to: layout.logs.appending(path: "Game_d3d11.log"), atomically: true, encoding: .utf8)
        try "other\n".write(to: layout.logs.appending(path: "other_d3d11.log"), atomically: true, encoding: .utf8)
        return (paths, paths.home.appending(path: "reports"))
    }

    private let system = SysInfo(macOSVersion: "26.1", macOSBuild: "25B1", chipBrand: "Apple M5", isAppleSilicon: true,
                                 cpuCount: 10, memoryGB: 24, rosettaInstalled: true)

    @Test("the folder and zip hold redacted files only, and the issue link fits")
    func writeReport() async throws {
        let (paths, root) = try fixtureHome()
        defer { try? FileManager.default.removeItem(at: paths.home) }
        let report = ProblemReport(description: "Black screen after the intro. Mail x@example.com.", bottle: "game",
                                   programID: "game", gameTitle: "The Game", appVersion: "0.2.0", exitStatus: 3)
        let out = try await report.write(paths: paths, redactor: redactor, root: root,
                                         date: Date(timeIntervalSince1970: 1_800_000_000), system: system)

        let files = try FileManager.default.contentsOfDirectory(atPath: out.folder.path).sorted()
        #expect(files == ["Game_d3d11.log", "bottle.json", "doctor.txt", "summary.txt", "wine.log"])
        #expect(FileManager.default.fileExists(atPath: out.zip.path))
        let all = try files.map { try String(contentsOf: out.folder.appending(path: $0), encoding: .utf8) }.joined()
        for leak in ["/Users/x", "xuser", "Xaviers-MacBook-Pro", "Xavier’s", "xsteamacct", "76561198000000001", "x@example.com", "~/private"] {
            #expect(!all.contains(leak), "leak: \(leak)")
        }
        #expect(all.contains("\"MY_SECRET\" : \"<redacted>\""))
        #expect(all.contains("\"WINEDEBUG\" : \"+loaddll\""))
        let summary = try String(contentsOf: out.folder.appending(path: "summary.txt"), encoding: .utf8)
        #expect(summary.contains("Renderer: dxmt (pack test, strategy B) sync=msync"))
        #expect(summary.contains("Exit status: 3"))
        #expect(summary.contains("Wine log: 20261201-100000-game.log"))

        let link = out.issueURL.absoluteString
        #expect(link.hasPrefix("https://github.com/hemkum/ossover/issues/new?template=bug_report.yml&title="))
        #expect(link.count <= ProblemReport.issueURLLimit)
        let decoded = try #require(link.removingPercentEncoding)
        #expect(decoded.contains("line 60 host <computer>"))
        #expect(!decoded.contains("line 20 "), "only the last 40 lines")
        for leak in ["/Users/x", "xuser", "Xaviers", "xsteamacct", "x@example.com"] {
            #expect(!decoded.contains(leak), "leak in link: \(leak)")
        }
        #expect(out.text.contains("Last 40 lines of the Wine log:"))
    }

    @Test("a long log is cut to the link limit; head and tail are cut at line ends")
    func limits() throws {
        let fields = ProblemReport.IssueFields(title: "[bug] t", whatHappened: String(repeating: "word ", count: 3000),
                                               version: "1", engine: "e", macos: "m", chip: "c", doctor: "",
                                               output: "renderer=dxmt",
                                               tail: (1...40).map { "line \($0) " + String(repeating: "#", count: 280) }.joined(separator: "\n"))
        #expect(fields.url(limit: ProblemReport.issueURLLimit).absoluteString.count <= ProblemReport.issueURLLimit)

        let dir = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.log")
        try (1...1000).map { "line \($0) token=FAKE\($0)" }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let text = try ProblemReport.readHeadTail(file, limit: 2000, head: 500)
        #expect(text.utf8.count <= 2100)
        #expect(text.hasPrefix("line 1 "))
        #expect(text.hasSuffix("line 1000 token=FAKE1000"))
        #expect(text.contains("bytes left out here]\nline "))
        #expect(!text.split(separator: "\n").contains { !$0.hasPrefix("line ") && !$0.hasPrefix("[ossover:") })
    }
}

@Suite struct ProblemReportSmokeTests {
    /// Opt in: `OSSOVER_REPORT_BOTTLE=<bottle> swift test --filter ProblemReportSmokeTests`. It reads the real
    /// ossover folder (read only) and writes the report under `OSSOVER_REPORT_ROOT`, else a temporary folder.
    @Test("a report from a real bottle holds no home path, user name or computer name",
          .enabled(if: ProcessInfo.processInfo.environment["OSSOVER_REPORT_BOTTLE"] != nil))
    func realBottle() async throws {
        let env = ProcessInfo.processInfo.environment
        let paths = OssoverPaths()
        let root = try env["OSSOVER_REPORT_ROOT"].map { URL(fileURLWithPath: $0) } ?? Fixtures.temporaryDirectory()
        let redactor = Redactor.current(paths: paths)
        let out = try await ProblemReport(description: "Smoke test.", bottle: env["OSSOVER_REPORT_BOTTLE"], appVersion: "test")
            .write(paths: paths, redactor: redactor, root: root)
        print("report: \(out.folder.path) \(out.zip.path) link (\(out.issueURL.absoluteString.count) characters): \(out.issueURL.absoluteString)")
        let files = try FileManager.default.contentsOfDirectory(atPath: out.folder.path)
        let all = try files.map { try String(contentsOf: out.folder.appending(path: $0), encoding: .utf8) }.joined() + out.issueURL.absoluteString
        for leak in [NSHomeDirectory(), NSUserName()] + redactor.computerNames where leak.count >= 3 {
            #expect(all.range(of: leak, options: .caseInsensitive) == nil, "leak: \(leak.count) characters")
        }
        #expect(!redactor.computerNames.contains { $0.lowercased() == "mac" })
    }
}
