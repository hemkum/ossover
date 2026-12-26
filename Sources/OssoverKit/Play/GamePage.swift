// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What the app's game page reads and writes for one bottle: the settings it offers, the logs and
/// the latest harness result.
extension PlaySession {
    /// `auto`, every renderer that resolves on this engine now, and the bottle's own choice.
    /// D3DMetal shows only when the user imported GPTK and accepted its licence.
    public func rendererChoices() -> [RendererChoice] {
        let packs = availablePacks()
        return RendererChoice.allCases.filter { choice in
            choice == .auto || choice == bottle.settings.renderer
                || (try? RendererResolver.resolve(choice: choice, engine: engine, packs: packs)) != nil
        }
    }

    /// The sync modes the engine has, and the bottle's own choice.
    public func syncChoices() -> [SyncMode] {
        SyncMode.allCases.filter {
            $0 == bottle.settings.sync || WineEnvironment.effectiveSync($0, capabilities: engine.capabilities) == $0
        }
    }

    /// Reads `bottle.json` again, applies `change` and saves it. Returns a session with the new file.
    /// A sync change does not stop the wineserver here: the caller stops the bottle first (decision 19).
    @discardableResult
    public func updateBottle(_ change: (inout Bottle) throws -> Void) throws -> PlaySession {
        let store = BottleStore(paths: paths)
        var fresh = try store.load(bottle.name)
        try change(&fresh)
        try store.save(fresh)
        return fresh.engineID == engine.id ? PlaySession(paths: paths, bottle: fresh, engine: engine, layout: layout) : try reloaded()
    }

    /// The bottle's `logs/*.log`, newest first.
    public func logFiles() -> [URL] {
        let key = URLResourceKey.contentModificationDateKey
        let urls = (try? FileManager.default.contentsOfDirectory(at: layout.logs, includingPropertiesForKeys: [key])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast }
        return urls.filter { $0.pathExtension == "log" }.sorted { date($0) > date($1) }
    }

    /// The newest `results/<ts>/result.json` that `ossover bench` or `ossover smoke` wrote for
    /// `program`. Nil when there is none. The text uses only numbers the harness wrote.
    public func latestResult(program: String) -> HarnessResultSummary? {
        let root = BenchHarness.resultsRoot(for: layout)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        // Directory names are yyyyMMdd-HHmmss, so the newest sorts last.
        for name in names.sorted(by: >) {
            let url = root.appending(path: name).appending(path: BenchHarness.resultFileName)
            if let summary = HarnessResultSummary(url: url), summary.program == program { return summary }
        }
        return nil
    }
}

/// One `result.json` in a line of text for the game page.
public struct HarnessResultSummary: Sendable, Equatable {
    public enum Kind: String, Sendable { case bench = "Benchmark", smoke = "Smoke test" }

    public var kind: Kind
    public var program: String?
    public var date: Date
    public var text: String
    public var url: URL

    /// Nil when the file is missing or is not a bench or smoke result.
    public init?(url: URL) {
        struct Head: Decodable { var schema: String? }
        guard let data = try? Data(contentsOf: url),
              let head = try? JSONDocument.decode(Head.self, from: data) else { return nil }
        self.url = url
        switch head.schema {
        case BenchResult.currentSchema:
            guard let result = try? JSONDocument.decode(BenchResult.self, from: data) else { return nil }
            kind = .bench
            program = result.program
            date = result.createdAt
            text = [result.median?.summary ?? "no frame data",
                    result.renderer.map { "renderer \($0)" }, result.sync.map { "sync \($0)" }]
                .compactMap { $0 }.joined(separator: ", ")
        case SmokeResult.currentSchema:
            guard let result = try? JSONDocument.decode(SmokeResult.self, from: data) else { return nil }
            kind = .smoke
            program = result.program
            date = result.startedAt
            text = result.verdict.rawValue
                + (result.sustainedFPS.map { String(format: ", %.1f fps sustained", $0) } ?? ", no sustained frame rate")
        default:
            return nil
        }
    }
}

/// Launch arguments as one line of text. Spaces split arguments. Double quotes keep spaces inside one argument.
/// shortcut: a double quote inside an argument is not escaped; add escapes when a game needs one.
public enum LaunchArguments {
    public static func split(_ line: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quoted = false
        var started = false
        for character in line {
            if character == "\"" {
                quoted.toggle()
                started = true
            } else if character.isWhitespace, !quoted {
                if started { out.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
                started = true
            }
        }
        if started { out.append(current) }
        return out
    }

    public static func join(_ arguments: [String]) -> String {
        arguments.map { $0.isEmpty || $0.contains(where: \.isWhitespace) ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }
}

/// The end of a log file, for the live view while a game runs.
public enum LogTail {
    /// The last `count` non-empty lines, read from at most the last `maxBytes` of the file.
    /// Empty when the file does not exist.
    public static func lines(of url: URL, count: Int = 6, maxBytes: Int = 16_384) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        // Read one byte more than maxBytes, then drop through the first newline: that drops a cut line, never a whole one.
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) - 1 : 0
        guard (try? handle.seek(toOffset: start)) != nil, var data = try? handle.readToEnd() else { return [] }
        if start > 0 { data = data.firstIndex(of: 0x0A).map { data[($0 + 1)...] } ?? Data() }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        return Array(lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(count))
    }
}
