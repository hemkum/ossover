// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A problem report: a redacted folder, a zip of it, and a GitHub issue link (docs/app-design.md §5).
///
/// Nothing leaves the Mac here. `write` makes local files only. The user opens the issue link and
/// drags the zip into the issue with their own GitHub account.
public struct ProblemReport: Sendable, Equatable {
    /// The files the user chose to include.
    public struct Attachments: Sendable, Equatable, Hashable {
        /// The newest Wine log of the game, up to `wineLogLimit` bytes.
        public var wineLog = true
        /// The DXMT or DXVK logs (`<exe>_d3d11.log`, `<exe>_dxgi.log`).
        public var rendererLogs = true
        public var bottleJSON = true
        /// Installed engines, renderer packs and bottles.
        public var doctor = true
        /// macOS version, chip, memory, Rosetta.
        public var systemInfo = true

        public init() {}
    }

    public struct Output: Sendable, Equatable {
        public let folder: URL
        public let zip: URL
        public let issueURL: URL
        /// The issue text, for "Copy".
        public let text: String
    }

    public static let issuesURL = "https://github.com/hemkum/ossover/issues/new"
    public static let issueTemplate = "bug_report.yml"
    /// GitHub refuses long links. Stay below 8 KiB with room to spare.
    public static let issueURLLimit = 7_500
    public static let tailLines = 40
    /// Report lines in the issue are cut to this length.
    public static let lineLimit = 300
    public static let wineLogLimit = 2 * 1024 * 1024
    /// The part of `wineLogLimit` that comes from the start of a long log: the launch header and the first errors.
    public static let wineLogHead = 256 * 1024
    public static let rendererLogLimit = 256 * 1024
    /// A game that exits with an error within this time counts as a crash.
    public static let crashWindow: TimeInterval = 60

    public var description: String
    public var bottle: String?
    public var programID: String?
    public var gameTitle: String?
    public var appVersion: String
    public var attachments: Attachments
    /// The exit status when the report follows a crash.
    public var exitStatus: Int32?

    public init(description: String, bottle: String? = nil, programID: String? = nil, gameTitle: String? = nil,
                appVersion: String, attachments: Attachments = Attachments(), exitStatus: Int32? = nil) {
        self.description = description
        self.bottle = bottle
        self.programID = programID
        self.gameTitle = gameTitle
        self.appVersion = appVersion
        self.attachments = attachments
        self.exitStatus = exitStatus
    }

    /// `~/Library/Logs/ossover/reports`.
    public static var defaultRoot: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Library/Logs/ossover/reports", directoryHint: .isDirectory)
    }

    /// Writes `<root>/<timestamp>/` and `<root>/ossover-report-<timestamp>.zip`. Every file is redacted first.
    public func write(paths: OssoverPaths, redactor: Redactor, root: URL = ProblemReport.defaultRoot,
                      date: Date = Date(), system: SysInfo? = nil) async throws -> Output {
        let fm = FileManager.default
        let stamp = Self.timestamp(date)
        let folder = root.appending(path: stamp, directoryHint: .isDirectory)
        let zip = root.appending(path: "ossover-report-\(stamp).zip")
        try? fm.removeItem(at: folder)
        try? fm.removeItem(at: zip)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        func save(_ name: String, _ text: String) throws {
            try redactor.redact(text).write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }

        let layout = bottle.map { paths.bottleLayout($0) }
        let bottleDoc = layout.flatMap { try? Bottle.load(from: $0.bottleJSON) }
        let wineLog = layout.flatMap { Self.newestLog(in: $0.logs, programID: programID) }
        let logText = try wineLog.map { try Self.readHeadTail($0, limit: Self.wineLogLimit, head: Self.wineLogHead) }
        var info = attachments.systemInfo ? system : nil
        if attachments.systemInfo, info == nil { info = await SysInfo.current() }

        // The launch header line that WineRunner writes: "# renderer=<summary> sync=<mode> winver=...".
        let renderer = logText.flatMap { text in
            text.split(separator: "\n", maxSplits: 40).first { $0.hasPrefix("# renderer=") }.map { String($0.dropFirst(11)) }
        } ?? bottleDoc.map { "\($0.settings.renderer.rawValue) sync=\($0.settings.sync.rawValue) (bottle settings)" }

        var summary = ["Description:", description, ""]
        if let gameTitle { summary.append("Game: \(gameTitle)") }
        if let bottle { summary.append("Bottle: \(bottle)" + (programID.map { ", program \($0)" } ?? "")) }
        if let exitStatus { summary.append("Exit status: \(exitStatus) (the game stopped within \(Int(Self.crashWindow)) seconds)") }
        summary.append("ossover: \(appVersion)")
        if let bottleDoc {
            summary.append("Engine: \(bottleDoc.engineID)" + (bottleDoc.engineStamp.map { " (\($0.version))" } ?? ""))
            summary.append("Windows version: \(bottleDoc.settings.windowsVersion.rawValue)")
            if !bottleDoc.recipesApplied.isEmpty { summary.append("Recipes: \(bottleDoc.recipesApplied.joined(separator: ", "))") }
        }
        if let renderer { summary.append("Renderer: \(renderer)") }
        if let wineLog { summary.append("Wine log: \(wineLog.lastPathComponent)") }
        if let info { summary.append("System: \(info.summary)") }
        try save("summary.txt", summary.joined(separator: "\n") + "\n")

        if attachments.wineLog, let logText { try save("wine.log", logText) }
        if attachments.rendererLogs, let layout {
            for log in Self.rendererLogs(in: layout.logs, names: Self.exeNames(bottle: bottleDoc, programID: programID, wineLog: wineLog)) {
                try save(log.lastPathComponent, try Self.readHeadTail(log, limit: Self.rendererLogLimit, head: 0))
            }
        }
        if attachments.bottleJSON, let bottleDoc {
            try save(Bottle.fileName, String(decoding: try JSONDocument.encode(Self.sanitized(bottleDoc)), as: UTF8.self) + "\n")
        }
        let doctor = attachments.doctor ? Self.doctor(paths: paths) : nil
        if let doctor { try save("doctor.txt", doctor) }

        let result = try await Shell.run(executable: "/usr/bin/ditto", args: ["-c", "-k", "--keepParent", folder.path, zip.path], timeout: 120)
        guard result.succeeded else { throw OssoverError.io("cannot zip \(folder.lastPathComponent): \(result.stderr)") }

        let tail = (logText.map { redactor.redact(Self.tail($0, lines: Self.tailLines)) } ?? "")
        let fields = IssueFields(
            title: redactor.redact(Self.title(game: gameTitle, description: description)),
            whatHappened: redactor.redact(([description] + summary.filter { $0.hasPrefix("Game:") || $0.hasPrefix("Exit status:") }).joined(separator: "\n\n")),
            version: appVersion,
            engine: bottleDoc?.engineID ?? "",
            macos: info.map { "\($0.macOSVersion) (\($0.macOSBuild))" } ?? "",
            chip: info.map { "\($0.chipBrand), \(SysInfo.formatGB($0.memoryGB)) GB" } ?? "",
            doctor: doctor.map(redactor.redact) ?? "",
            output: redactor.redact(renderer.map { "renderer=\($0)" } ?? ""),
            tail: tail)
        return Output(folder: folder, zip: zip, issueURL: fields.url(limit: Self.issueURLLimit), text: fields.text)
    }

    // MARK: GitHub issue

    /// The fields of `.github/ISSUE_TEMPLATE/bug_report.yml` that the link fills.
    public struct IssueFields: Sendable, Equatable {
        public var title, whatHappened, version, engine, macos, chip, doctor, output, tail: String

        /// The `output` field: the renderer line and the last log lines, each line cut to `lineLimit`.
        func outputText(lines: Int) -> String {
            let kept = tail.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines)
                .map { String($0.prefix(ProblemReport.lineLimit)) }
            return ([output] + (kept.isEmpty ? [] : ["", "Last \(kept.count) lines of the Wine log:"] + kept))
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// The new-issue link. Log lines go first, then the description is cut, until the link fits `limit`.
        public func url(limit: Int) -> URL {
            var description = whatHappened
            var lines = ProblemReport.tailLines
            while true {
                let url = link(whatHappened: description, output: outputText(lines: lines))
                if url.absoluteString.count <= limit || (lines == 0 && description.isEmpty) { return url }
                if lines > 0 { lines -= 1 } else { description = String(description.dropLast(max(100, description.count / 4))) }
            }
        }

        func link(whatHappened: String, output: String) -> URL {
            let query = [("template", ProblemReport.issueTemplate), ("title", title), ("what-happened", whatHappened),
                         ("output", output), ("doctor", doctor), ("version", version), ("engine", engine),
                         ("macos", macos), ("chip", chip)]
                .filter { !$0.1.isEmpty }
                .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? "")" }
                .joined(separator: "&")
            return URL(string: "\(ProblemReport.issuesURL)?\(query)")!
        }

        /// RFC 3986 unreserved characters. Everything else is percent-encoded, "+" and "&" too.
        static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

        /// The same content as plain text, for people who do not use GitHub.
        public var text: String {
            var out = "\(title)\n\nWhat happened:\n\(whatHappened)\n\nossover: \(version)\n"
            if !engine.isEmpty { out += "Engine: \(engine)\n" }
            if !macos.isEmpty { out += "macOS: \(macos)\n" }
            if !chip.isEmpty { out += "Mac: \(chip)\n" }
            if !doctor.isEmpty { out += "\nossover doctor:\n\(doctor)\n" }
            return out + "\nOutput:\n\(outputText(lines: ProblemReport.tailLines))\n"
        }
    }

    static func title(game: String?, description: String) -> String {
        let first = description.split(separator: "\n").first.map { String($0.prefix(80)) } ?? ""
        return "[bug] " + [game, first.isEmpty ? nil : first].compactMap { $0 }.joined(separator: ": ")
    }

    // MARK: Files

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// The newest `<yyyyMMdd-HHmmss>-<program>.log` in `logs`, for `programID` when it is given.
    static func newestLog(in logs: URL, programID: String?) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        let suffix = programID.map { "-\(Program.slug($0)).log" } ?? ".log"
        return names.filter { $0.range(of: #"^\d{8}-\d{6}-.+\.log$"#, options: .regularExpression) != nil && $0.hasSuffix(suffix) }
            .max().map { logs.appending(path: $0) }
    }

    /// Lower-case names that DXMT and DXVK put before `_d3d11.log`: the exe name of the program and the
    /// program part of the Wine log name.
    static func exeNames(bottle: Bottle?, programID: String?, wineLog: URL?) -> Set<String> {
        var names = Set<String>()
        if let exe = bottle?.programs.first(where: { $0.id == programID })?.exe,
           let last = exe.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last {
            names.insert((String(last) as NSString).deletingPathExtension.lowercased())
        }
        if let log = wineLog?.deletingPathExtension().lastPathComponent, log.count > 16 {
            names.insert(String(log.dropFirst(16)).lowercased())
        }
        return names
    }

    static func rendererLogs(in logs: URL, names: Set<String>) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        return files.filter { file in
            file.hasSuffix(".log") && names.contains { file.lowercased().hasPrefix("\($0)_") }
        }.sorted().map { logs.appending(path: $0) }
    }

    /// The whole file when it fits `limit`. Otherwise the first `head` bytes and the last bytes, cut at line ends,
    /// so that no half line (and no half secret) is left at a cut.
    static func readHeadTail(_ url: URL, limit: Int, head: Int) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        guard size > limit else { return String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self) }
        var first = String(decoding: try handle.read(upToCount: head) ?? Data(), as: UTF8.self)
        if let end = first.lastIndex(of: "\n") { first = String(first[...end]) } else { first = "" }
        try handle.seek(toOffset: UInt64(size - (limit - head)))
        var last = String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self)
        if let start = last.firstIndex(of: "\n") { last = String(last[last.index(after: start)...]) }
        return first + "[ossover: \(size - limit) or more bytes left out here]\n" + last
    }

    static func tail(_ text: String, lines: Int) -> String {
        text.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }

    /// The bottle without values that can hold personal data: env values not on WineRunner's logged list.
    static func sanitized(_ bottle: Bottle) -> Bottle {
        var copy = bottle
        func clean(_ env: [String: String]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: env.map { ($0.key, WineRunner.isLogged(key: $0.key) ? $0.value : "<redacted>") })
        }
        copy.settings.env = clean(copy.settings.env)
        copy.programs = copy.programs.map { var program = $0; program.env = clean(program.env); return program }
        if copy.steam?.account != nil { copy.steam?.account = "<account>" }
        return copy
    }

    /// What `ossover doctor` would say about the ossover folder: engines, renderer packs, bottles.
    static func doctor(paths: OssoverPaths) -> String {
        func list(_ items: [String]) -> String { items.isEmpty ? "none" : items.joined(separator: ", ") }
        let bottles = paths.bottleNames().map { name in
            (try? Bottle.load(from: paths.bottleLayout(name).bottleJSON)).map { "\(name) (engine \($0.engineID))" } ?? "\(name) (bottle.json not readable)"
        }
        return """
        ossover folder: \(paths.home.path)
        Engines: \(list(paths.installedEngineIDs()))
        Renderer packs: \(list(paths.installedRendererIDs()))
        Bottles: \(list(bottles))

        """
    }
}
