// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Disc images the user adds as games. `DiskImage` (RendererStore.swift) attaches and detaches.
/// Wine reads a mounted disc through `Z:\Volumes\<name>`. Keep the image attached until the
/// installer exits, because a disc-2 prompt or a copy-protection check can read it again.
extension DiskImage {
    /// File extensions that `hdiutil attach` opens. A `.cue`/`.bin` pair is not one of them.
    public static let gameExtensions: Set<String> = ["iso", "dmg", "cdr"]

    // MARK: Installers

    /// Programs on the disc that can install it, best first: the `autorun.inf` target, then
    /// `setup`/`install` programs at the root, then other programs at the root. A disc with
    /// nothing at the root gives the programs in its folders, as `LocalGameImporter.executables`
    /// ranks them.
    public static func installers(on volume: URL) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        let rootFiles = ((try? fm.contentsOfDirectory(at: volume, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if let inf = rootFiles.first(where: { $0.lastPathComponent.lowercased() == "autorun.inf" }),
           let text = (try? String(contentsOf: inf, encoding: .utf8)) ?? (try? String(contentsOf: inf, encoding: .windowsCP1252)),
           let target = autorunTarget(text), let url = resolve(target, in: volume) {
            found.append(url)
        }
        let programs = rootFiles.filter { ["exe", "msi"].contains($0.pathExtension.lowercased()) }
        found += programs.filter { LocalGameImporter.looksLikeInstaller($0.lastPathComponent) }
        found += programs
        if found.isEmpty { found = LocalGameImporter.executables(in: volume, maxDepth: 3) }
        var seen = Set<String>()
        return found.filter { seen.insert($0.standardizedFileURL.path.lowercased()).inserted }
    }

    /// The program that `open=` (or `shellexecute=`) names in the `[autorun]` section, without
    /// its arguments. Nil when the section names none.
    static func autorunTarget(_ text: String) -> String? {
        var inAutorun = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inAutorun = line.lowercased() == "[autorun]"
                continue
            }
            guard inAutorun, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "open" || key == "shellexecute" else { continue }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let target = LocalGameImporter.splitArguments(value).first ?? ""
            if !target.isEmpty { return target }
        }
        return nil
    }

    /// `relative` (Windows or Unix separators) under `root`, matched without regard to case,
    /// because disc file names are often upper case.
    static func resolve(_ relative: String, in root: URL) -> URL? {
        let fm = FileManager.default
        var url = root
        for part in relative.split(whereSeparator: { $0 == "\\" || $0 == "/" }) where part != "." {
            let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
            guard let match = names.first(where: { $0.caseInsensitiveCompare(String(part)) == .orderedSame }) else { return nil }
            url.appendPathComponent(match)
        }
        var isDir: ObjCBool = false
        return url != root && fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue ? url : nil
    }
}
