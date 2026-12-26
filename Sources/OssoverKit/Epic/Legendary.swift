// SPDX-License-Identifier: GPL-3.0-only
// Adapted from highball Sources/HighballKit/EpicStore.swift at 825ced5 (2026-12-01),
//   Copyright © 2026 Gauthier Piarrette and highball contributors

import Foundation

/// `tools/legendary.json`: the pinned Legendary binary (URL, SHA-256, size).
public struct LegendaryManifest: Codable, Equatable, Sendable, SchemaDocument {
    public static let currentSchema = "ossover.tool/1"
    /// The path under the app's resources or the checkout.
    public static let resourcePath = "tools/legendary.json"

    public var schema: String
    public var id: String
    public var version: String
    public var license: String?
    public var source: ArtifactSource
    public var notes: String?

    public static func load(from url: URL) throws -> LegendaryManifest {
        try JSONDocument.loadDocument(LegendaryManifest.self, from: url)
    }

    /// The manifest in `Ossover.app/Contents/Resources` or in the checkout.
    public static func bundled() throws -> LegendaryManifest {
        try load(from: ResourceLocator.require().appending(path: resourcePath))
    }
}

/// Runs Legendary (github.com/legendary-gl/legendary, GPL-3.0-or-later) as a subprocess.
/// Legendary signs in to Epic, lists the games, downloads them and gives the launch arguments.
/// Ossover starts the game itself through `PlaySession`.
///
/// Files: `<home>/tools/legendary/legendary` (the binary) and `<home>/tools/legendary/config/`
/// (Legendary's own data, `LEGENDARY_CONFIG_PATH`, legendary/lfs/lgndry.py:26). Both folders
/// have mode 0700. Ossover never reads Legendary's `user.json`, which holds the Epic session.
public struct LegendaryClient: Sendable {
    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    public var directory: URL { paths.tools.appending(path: "legendary", directoryHint: .isDirectory) }
    public var binary: URL { directory.appending(path: "legendary") }
    public var configDirectory: URL { directory.appending(path: "config", directoryHint: .isDirectory) }
    var userFile: URL { configDirectory.appending(path: "user.json") }
    var environment: [String: String] { ["LEGENDARY_CONFIG_PATH": configDirectory.path] }

    public var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: binary.path) }
    /// True when Legendary has an Epic session. Ossover checks that the file exists and does not read it.
    public var isSignedIn: Bool { FileManager.default.fileExists(atPath: userFile.path) }

    // MARK: Binary

    /// Downloads the pinned binary when it is missing or does not match the pin. The download is
    /// verified by size and SHA-256 before it is used. The quarantine attribute is removed, because
    /// the binary has only an ad-hoc signature.
    @discardableResult
    public func install(_ manifest: LegendaryManifest, progress: DownloadProgressHandler? = nil) async throws -> URL {
        if (try? Download.verify(file: binary, against: manifest.source)) != nil { return binary }
        try paths.ensureLayout()
        let file = try await Download.fetch(manifest.source, into: paths.downloads, progress: progress)
        let fm = FileManager.default
        try fm.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        for dir in [directory, configDirectory] {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        try? fm.removeItem(at: binary)
        try fm.copyItem(at: file, to: binary)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        try await EngineStore.stripQuarantine(binary)
        return binary
    }

    // MARK: Sign-in

    /// Starts an Epic session with a single-use authorization code from Epic's sign-in page.
    /// The code is never logged: `Shell.commandLine` redacts it, and Legendary's output is
    /// shown only with the code removed.
    public func signIn(code raw: String) async throws {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Epic codes are hex. This also stops a value that Legendary would read as a flag.
        guard !code.isEmpty, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw OssoverError.invalid("the Epic sign-in code is empty or has characters that a code does not have")
        }
        let args = ["auth", "--code", code]
        let result = try await run(args, timeout: 120)
        // Legendary logs "ERROR: Login attempt failed" and still exits 0 (legendary/cli.py:205-208).
        guard result.succeeded, isSignedIn, !result.stderr.contains("ERROR:") else {
            let output = result.combined.replacingOccurrences(of: code, with: SecretArguments.placeholder)
            throw OssoverError.processFailed(command: Shell.commandLine(binary.path, args), status: result.status,
                                             output: OssoverError.tail(of: output, lines: 3))
        }
    }

    /// Ends the Epic session. The session file goes even when Legendary cannot run, so the
    /// user can always sign in again.
    public func signOut() async {
        if isInstalled { _ = try? await run(["auth", "--delete"], timeout: 60) }
        try? FileManager.default.removeItem(at: userFile)
    }

    // MARK: Games

    /// The Windows games the account owns. Needs the network.
    public func ownedGames() async throws -> [EpicGame] {
        try await JSONDocument.decode([EpicGame].self, from: json(["list", "--platform", "Windows", "--json"]), source: "legendary list")
    }

    /// The games Legendary installed. Reads Legendary's records only, no network.
    public func installedGames() async throws -> [EpicInstalledGame] {
        try await JSONDocument.decode([EpicInstalledGame].self, from: json(["list-installed", "--json"]), source: "legendary list-installed")
    }

    /// Every prompt is answered on the command line, because Legendary runs without a terminal:
    /// `-y` answers the confirmations and `--skip-sdl` the optional-pack question, which `-y`
    /// does not answer (highball#110).
    public static func installArguments(appName: String, basePath: URL) -> [String] {
        ["install", appName, "--platform", "Windows", "--base-path", basePath.path, "-y", "--skip-sdl"]
    }

    /// Downloads a game into `basePath/<game folder>`. Legendary's output goes to `logFile`.
    /// `onProgress` gets 0...1. Returns when the game is installed. Only one Legendary install
    /// can run at a time (legendary/cli.py:844-848), so the caller queues them.
    public func installGame(_ appName: String, basePath: URL, logFile: URL,
                            onProgress: (@Sendable (Double) -> Void)? = nil) async throws {
        guard isInstalled else { throw OssoverError.missing("Legendary at \(binary.path)") }
        try FileManager.default.createDirectory(at: basePath, withIntermediateDirectories: true)
        let process = try Shell.runStreaming(executable: binary.path, args: Self.installArguments(appName: appName, basePath: basePath),
                                             env: environment, logFile: logFile) { chunk in
            // shortcut: a progress line split across two chunks is skipped; the next line comes about a second later.
            if let fraction = Self.progress(in: String(decoding: chunk, as: UTF8.self)) { onProgress?(fraction) }
        }
        let status = await process.wait()
        let output = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        if let reason = Self.installFailure(in: output) { throw OssoverError.unsupported(reason) }
        guard status == 0, try await installedGames().contains(where: { $0.appName == appName }) else {
            throw OssoverError.processFailed(command: "legendary install \(appName)", status: status,
                                             output: "see \(logFile.path)")
        }
    }

    /// The last `= Progress: 12.34% ...` value in `text`, as 0...1 (legendary/downloader/mp/manager.py:766).
    public static func progress(in text: String) -> Double? {
        guard let match = text.matches(of: #/= Progress: (\d+(?:\.\d+)?)%/#).last, let percent = Double(match.1) else { return nil }
        return min(max(percent / 100, 0), 1)
    }

    /// Why an install did not happen, from Legendary's output, in words for the user, or nil.
    /// Legendary exits 0 when another Legendary holds its lock (highball#323). It prints
    /// "CRITICAL:" or "ERROR:" lines for other refusals, such as too little disk space.
    public static func installFailure(in output: String) -> String? {
        if output.contains("Failed to acquire installed data lock") {
            return "Another Epic download is running. Wait for it to finish, then try again."
        }
        for line in output.split(separator: "\n") {
            guard let range = line.range(of: "CRITICAL: ") ?? line.range(of: "ERROR: ") else { continue }
            let message = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if message.isEmpty || message.hasPrefix("Installation cannot proceed") { continue }
            if message.hasPrefix("Not enough available disk space") {
                return "This Mac does not have enough free disk space for the game. \(message)"
            }
            return "Epic's downloader stopped: \(message)"
        }
        return nil
    }

    // MARK: Launch

    /// Fresh launch arguments for an installed game. They hold a single-use game token, so ask
    /// right before each launch and never save the result. `--no-wine`: ossover starts Wine.
    public func launchParameters(_ appName: String) async throws -> EpicLaunch {
        let args = ["launch", appName, "--json", "--skip-version-check", "--no-wine"]
        let result = try await run(args, timeout: 120)
        // The JSON on stdout holds the token, so a failure shows only stderr.
        guard result.succeeded else {
            throw OssoverError.processFailed(command: Shell.commandLine(binary.path, args), status: result.status,
                                             output: OssoverError.tail(of: result.stderr, lines: 3))
        }
        return try EpicLaunch.parse(Data(result.stdout.utf8))
    }

    /// Starts an installed game in the shared "epic" bottle. The program lives in memory only,
    /// so the token in its arguments never reaches `bottle.json`.
    public func play(_ appName: String, title: String, log: PlaySession.Log? = nil) async throws -> RunningProgram {
        let session = try PlaySession.open(EpicBottle.name, paths: paths)
        // Boot the prefix before asking for the token: the exchange code is short-lived (lifetime not measured).
        try await session.ensurePrefix(log: log)
        let launch = try await launchParameters(appName)
        let program = try Self.program(appName: appName, title: title, launch: launch, bottle: session.bottle,
                                       prefix: session.layout.prefix)
        return try await session.start(program, log: log)
    }

    /// The in-memory program for one launch. ossover-specific: a program of the bottle with id
    /// `epic-<appName>` (from a recipe's `program` step) adds its `args` after Legendary's and
    /// its `env`, so a game can get `-dx11` or an environment variable on every Play.
    /// shortcut: an argument value with a space reaches the game whole-quoted (wine env.c:1494);
    /// upgrade if a game fails on an Epic display name with a space.
    public static func program(appName: String, title: String, launch: EpicLaunch, bottle: Bottle, prefix: URL) throws -> Program {
        let id = Program.slug("epic \(appName)")
        let saved = bottle.program(id: id)
        let args = try EpicLaunch.stageOwnershipToken(launch.arguments, prefix: prefix) + (saved?.args ?? [])
        return Program(id: id, name: title, exe: launch.executable.path, args: args,
                       workingDir: launch.workingDirectory.path, env: saved?.env ?? [:])
    }

    // MARK: Process

    func run(_ args: [String], timeout: TimeInterval? = 300) async throws -> ShellResult {
        guard isInstalled else { throw OssoverError.missing("Legendary at \(binary.path)") }
        return try await Shell.run(executable: binary.path, args: args, env: environment, timeout: timeout)
    }

    /// stdout of a command that must succeed. Legendary prints JSON to stdout and its log to stderr.
    func json(_ args: [String]) async throws -> Data {
        Data(try await run(args).check(command: Shell.commandLine(binary.path, args)).stdout.utf8)
    }
}

/// The shared bottle for Epic games.
public enum EpicBottle {
    public static let name = "epic"

    /// True for an `epic-<appName>` program: launch settings that `LegendaryClient.program` adds to
    /// the Epic game's Play, not a second game for the library.
    public static func isLaunchSettings(bottle: String, program: String) -> Bool {
        bottle == name && program.hasPrefix("epic-")
    }

    /// Creates the "epic" bottle with the first installed engine and default settings when it
    /// does not exist. Returns the folder that games install into: `drive_c/Games`.
    public static func ensure(paths: OssoverPaths) throws -> URL {
        let store = BottleStore(paths: paths)
        if !store.exists(name) {
            guard let engineID = paths.installedEngineIDs().first else {
                throw OssoverError.missing("an engine. Finish the setup assistant first")
            }
            let engine = try EngineStore(paths: paths).engine(engineID)
            try store.create(name: name, engineID: engineID,
                             settings: BottleDefaults.settings(for: engine.capabilities, paths: paths))
        }
        return store.layout(name).driveC.appending(path: "Games", directoryHint: .isDirectory)
    }
}

/// One game from `legendary list --json` (legendary/models/game.py:101-212).
public struct EpicGame: Decodable, Equatable, Sendable {
    public let appName: String
    public let title: String
    /// Epic's 2:3 box art, else the wide one.
    public let coverURL: URL?

    enum CodingKeys: String, CodingKey { case appName = "app_name", title = "app_title", metadata }
    enum MetadataKeys: String, CodingKey { case keyImages }
    struct KeyImage: Decodable { let type: String?; let url: String? }

    public init(appName: String, title: String, coverURL: URL? = nil) {
        self.appName = appName
        self.title = title
        self.coverURL = coverURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appName = try c.decode(String.self, forKey: .appName)
        title = try c.decode(String.self, forKey: .title)
        let images = (try? c.nestedContainer(keyedBy: MetadataKeys.self, forKey: .metadata)
            .decode([KeyImage].self, forKey: .keyImages)) ?? []
        coverURL = ["DieselGameBoxTall", "DieselGameBox"].lazy
            .compactMap { type in images.first { $0.type == type }?.url.flatMap(URL.init(string:)) }
            .first
    }
}

/// One game from `legendary list-installed --json` (legendary/models/game.py:215-240).
public struct EpicInstalledGame: Decodable, Equatable, Sendable {
    public let appName: String
    public let title: String
    public let installPath: String
    public let isDLC: Bool

    enum CodingKeys: String, CodingKey { case appName = "app_name", title, installPath = "install_path", isDLC = "is_dlc" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appName = try c.decode(String.self, forKey: .appName)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? appName
        installPath = try c.decodeIfPresent(String.self, forKey: .installPath) ?? ""
        isDLC = try c.decodeIfPresent(Bool.self, forKey: .isDLC) ?? false
    }
}

/// `legendary launch --json` (legendary/models/game.py:296-314). The arguments hold the game token.
public struct EpicLaunch: Equatable, Sendable {
    public let executable: URL
    public let workingDirectory: URL
    /// Game, user, then Epic arguments: Legendary's own order (legendary/cli.py:695-700).
    public let arguments: [String]

    struct Raw: Decodable {
        let game_executable: String
        let game_directory: String
        let working_directory: String?
        let game_parameters: [String]?
        let user_parameters: [String]?
        let egl_parameters: [String]?
    }

    public static func parse(_ data: Data) throws -> EpicLaunch {
        // Not JSONDocument.decode: its error text could quote a value from this JSON.
        guard let raw = try? JSONDecoder().decode(Raw.self, from: data),
              !raw.game_executable.isEmpty, !raw.game_directory.isEmpty else {
            throw OssoverError.invalid("legendary launch gave no game executable")
        }
        let exe = URL(fileURLWithPath: raw.game_directory, isDirectory: true).appending(path: raw.game_executable)
        let workdir = raw.working_directory.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        return EpicLaunch(executable: exe, workingDirectory: workdir ?? exe.deletingLastPathComponent(),
                          arguments: (raw.game_parameters ?? []) + (raw.user_parameters ?? []) + (raw.egl_parameters ?? []))
    }

    /// ossover-specific: Legendary passes the ownership token as `-epicovt=<Unix path>` under its
    /// config folder (legendary/core.py:906-912), and that path has a space ("Application Support").
    /// Wine quotes a whole argument that has a space (wine dlls/ntdll/unix/env.c:1494-1497), so the
    /// game does not get a usable path. This copies the token (mode 0600) into the prefix and
    /// passes `C:\ProgramData\ossover\epic\<file>.ovt`, which has no space.
    public static func stageOwnershipToken(_ args: [String], prefix: URL) throws -> [String] {
        let flag = "-epicovt="
        let fm = FileManager.default
        return try args.map { arg in
            guard arg.lowercased().hasPrefix(flag) else { return arg }
            let source = URL(fileURLWithPath: String(arg.dropFirst(flag.count)))
            let dir = prefix.appending(path: "drive_c/ProgramData/ossover/epic", directoryHint: .isDirectory)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Legendary names the file <namespace><catalogItemId>.ovt: hex, no space.
            let target = dir.appending(path: source.lastPathComponent)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: source, to: target)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            return String(arg.prefix(flag.count)) + WindowsPath.toWindows(target, prefix: prefix)
        }
    }
}
