// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO

/// Adds a Windows program, installer, disc image or game folder from this Mac to a bottle.
///
/// A program outside the prefix stays where it is. Its `Program.exe` is its `Z:\` path, because
/// Wine maps `Z:` to the Mac's root in every prefix (`WindowsPath`, app design §4). Nothing is
/// copied and no link is made, so a game on an external disk runs while the disk is mounted.
///
/// An installer runs in the bottle. After it exits, the new Start Menu and Desktop shortcuts
/// become programs. With no new shortcut, the new `.exe` files under `drive_c` are the choices.
public struct LocalGameImporter: Sendable {
    /// What a dropped or picked item is.
    public enum Kind: String, Sendable {
        /// An `.exe` to run as it is.
        case program
        /// An `.exe` whose name says setup or install, or an `.msi`.
        case installer
        /// A disc image that `DiskImage` mounts.
        case diskImage
        /// A folder with a game in it.
        case folder
    }

    /// Where the game goes.
    public enum Destination: Hashable, Sendable {
        case newBottle(String)
        case existingBottle(String)

        public var bottleName: String {
            switch self {
            case .newBottle(let name), .existingBottle(let name): name
            }
        }
    }

    public struct InstallResult: Sendable {
        /// The installer's exit status.
        public var exitStatus: Int32
        /// Programs saved from new shortcuts.
        public var added: [Program]
        /// New `.exe` files under `drive_c`, best first. Use them when `added` is empty.
        public var candidates: [URL]
    }

    /// The longest wait for an installer and its helper processes.
    public static let installWait: TimeInterval = 6 * 3600

    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    // MARK: Input

    public static func kind(of url: URL) -> Kind? {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return .folder }
        let ext = url.pathExtension.lowercased()
        if DiskImage.gameExtensions.contains(ext) { return .diskImage }
        if ext == "msi" { return .installer }
        if ext == "exe" { return looksLikeInstaller(url.lastPathComponent) ? .installer : .program }
        return nil
    }

    /// The file or folder name without its extension.
    public static func suggestedTitle(for url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? url.lastPathComponent : name
    }

    /// A setup or install program, by its file name.
    public static func looksLikeInstaller(_ fileName: String) -> Bool {
        let name = fileName.lowercased()
        if name.hasSuffix(".msi") { return true }
        return !name.contains("unins") && (name.contains("setup") || name.contains("install"))
    }

    /// A program that is not the game: an installer, an uninstaller, a runtime installer or a
    /// crash reporter.
    public static func isHelper(_ fileName: String) -> Bool {
        let name = fileName.lowercased()
        return helperWords.contains { name.contains($0) }
    }

    static let helperWords = ["unins", "setup", "install", "redist", "vcredist", "vc_redist", "dxsetup", "dxwebsetup",
                              "dotnet", "directx", "physx", "crash", "report", "easyanticheat", "battleye"]

    /// Every `.exe` in `folder`, best first. `maxDepth` 1 is the folder's own files, 2 adds its
    /// subfolders, and so on. Programs come before helpers (`isHelper`), and a larger file comes
    /// before a smaller one. A folder whose only program is a helper still gives that program.
    public static func executables(in folder: URL, maxDepth: Int = 5) -> [URL] {
        rank(executableFiles(in: folder, maxDepth: maxDepth))
    }

    struct Found {
        var url: URL
        var size: Int
        var helper: Bool
    }

    static func executableFiles(in folder: URL, maxDepth: Int, skipping skipped: Set<String> = []) -> [Found] {
        // A folder that is a symlink enumerates as empty. Walk the folder it points to.
        let root = folder.resolvingSymlinksInPath()
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [Found] = []
        for case let url as URL in walk {
            if walk.level == 1, skipped.contains(url.lastPathComponent.lowercased()) {
                walk.skipDescendants()
                continue
            }
            if walk.level > maxDepth {
                walk.skipDescendants()
                continue
            }
            guard url.pathExtension.lowercased() == "exe",
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            out.append(Found(url: url, size: values.fileSize ?? 0, helper: isHelper(url.lastPathComponent)))
        }
        return out
    }

    // MARK: Bottle

    /// A free bottle name for `title`: its slug, then `<slug>-2`, `<slug>-3` and so on.
    public func newBottleName(for title: String) -> String {
        let store = BottleStore(paths: paths)
        let base = Program.slug(title)
        var name = base
        var n = 2
        while FileManager.default.fileExists(atPath: store.layout(name).root.path) {
            name = "\(base)-\(n)"
            n += 1
        }
        return name
    }

    /// Opens the bottle, after it makes a new one with the default settings when asked.
    /// A new bottle uses the first installed engine. Its prefix boots on the first start.
    public func open(_ destination: Destination) throws -> PlaySession {
        if case .newBottle(let name) = destination {
            // shortcut: the first installed engine; let the user choose when there are two.
            guard let engine = EngineStore(paths: paths).list().first else {
                throw OssoverError.missing("engine: no Windows engine is installed. Finish setup first")
            }
            let settings = BottleDefaults.settings(for: engine.capabilities, paths: paths)
            try BottleStore(paths: paths).create(name: name, engineID: engine.id, settings: settings)
        }
        return try PlaySession.open(destination.bottleName, paths: paths)
    }

    // MARK: Register

    /// Saves `exe` as a program of `bottleName` and makes its cover from the exe icon. The same
    /// exe again replaces its program. A new program whose id is taken gets `<id>-2` and so on.
    @discardableResult
    public func register(exe: URL, title: String, arguments: [String] = [], workingDirectory: String? = nil,
                         in bottleName: String) throws -> Program {
        let store = BottleStore(paths: paths)
        var bottle = try store.load(bottleName)
        let layout = store.layout(bottleName)
        let windowsExe = WindowsPath.toWindows(exe, prefix: layout.prefix)
        let id: String
        if let same = bottle.programs.first(where: { $0.exe.caseInsensitiveCompare(windowsExe) == .orderedSame }) {
            id = same.id
        } else {
            let base = Program.slug(title)
            var candidate = base
            var n = 2
            while bottle.program(id: candidate) != nil {
                candidate = "\(base)-\(n)"
                n += 1
            }
            id = candidate
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let program = Program(id: id, name: name.isEmpty ? Self.suggestedTitle(for: exe) : name, exe: windowsExe,
                              args: arguments, workingDir: workingDirectory)
        bottle.upsert(program)
        try store.save(bottle)
        // A missing cover is not an error: the library shows a letter instead.
        let coverURL = Self.coverURL(layout: layout, programID: id)
        if let icon = PEIcon.png(from: exe), let cover = Self.coverPNG(icon: icon) {
            try? FileManager.default.createDirectory(at: coverURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? cover.write(to: coverURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: coverURL)
        }
        return program
    }

    /// Removes the program and its cover from the bottle. The game's files stay where they are.
    /// Returns the number of programs left in the bottle.
    @discardableResult
    public func unregister(programID: String, in bottleName: String) throws -> Int {
        let store = BottleStore(paths: paths)
        var bottle = try store.load(bottleName)
        guard bottle.program(id: programID) != nil else { throw OssoverError.missing("program \(programID) in bottle \(bottleName)") }
        bottle.programs.removeAll { $0.id == programID }
        try store.save(bottle)
        try? FileManager.default.removeItem(at: Self.coverURL(layout: store.layout(bottleName), programID: programID))
        return bottle.programs.count
    }

    // MARK: Install

    /// Runs `installer` in the session's bottle and waits until it and every helper it started
    /// exit. Then it saves a program for each new shortcut. `session.stop()` ends the wait early.
    public func install(_ installer: URL, in session: PlaySession, log: PlaySession.Log? = nil) async throws -> InstallResult {
        try await session.ensurePrefix(log: log)
        let layout = session.layout
        let shortcutsBefore = Set(Self.shortcutFiles(driveC: layout.driveC).map(\.path))
        let exesBefore = Set(Self.newExecutableCandidates(driveC: layout.driveC).map(\.url.path))

        let windowsPath = WindowsPath.toWindows(installer, prefix: layout.prefix)
        let program: Program
        if installer.pathExtension.lowercased() == "msi" {
            program = Program(id: "installer", name: installer.lastPathComponent, exe: #"C:\windows\system32\msiexec.exe"#,
                              args: ["/i", windowsPath])
        } else {
            // Installers often start a second copy of themselves and exit. `start /wait` and the
            // wineserver wait below cover that.
            program = Program(id: "installer", name: installer.lastPathComponent, exe: windowsPath, launchMode: .start)
        }
        log?("installer: \(windowsPath)")
        let running = try await session.start(program, log: log)
        let status = await running.wait()
        log?("installer exited with status \(status); waiting for its helpers")
        try await WineServer.waitForExit(engine: session.engine, bottle: session.bottle, layout: layout, timeout: Self.installWait)

        var added: [Program] = []
        var seen = Set<String>()
        let newShortcuts = Self.shortcutFiles(driveC: layout.driveC).filter { !shortcutsBefore.contains($0.path) }
        for (shortcut, link) in Self.gameShortcuts(newShortcuts) where seen.insert(link.target.lowercased()).inserted {
            guard let exe = WindowsPath.toUnix(link.target, prefix: layout.prefix),
                  FileManager.default.fileExists(atPath: exe.path) else { continue }
            let title = shortcut.deletingPathExtension().lastPathComponent
            added.append(try register(exe: exe, title: title, arguments: link.arguments.map(Self.splitArguments) ?? [],
                                      workingDirectory: link.workingDirectory, in: session.bottle.name))
        }
        let candidates = added.isEmpty
            ? Self.rank(Self.newExecutableCandidates(driveC: layout.driveC).filter { !exesBefore.contains($0.url.path) })
            : []
        log?("installer added \(added.count) program(s)")
        return InstallResult(exitStatus: status, added: added, candidates: candidates)
    }

    static func rank(_ found: [Found]) -> [URL] {
        found.sorted { a, b in
            if a.helper != b.helper { return !a.helper }
            if a.size != b.size { return a.size > b.size }
            return a.url.path < b.url.path
        }.map(\.url)
    }

    /// `.exe` files an installer may have added: `drive_c` without `windows`, six levels down.
    static func newExecutableCandidates(driveC: URL) -> [Found] {
        executableFiles(in: driveC, maxDepth: 6, skipping: ["windows"])
    }

    // MARK: Shortcuts

    /// `.lnk` files in the Start Menu and on the Desktop of every user, in `C:\ProgramData` and
    /// `C:\users`. A folder that links to the Mac (Desktop when user folders are not isolated) is
    /// not entered.
    public static func shortcutFiles(driveC: URL) -> [URL] {
        let fm = FileManager.default
        let startMenu = "Microsoft/Windows/Start Menu"
        var roots = [driveC.appending(path: "ProgramData/\(startMenu)")]
        let users = (try? fm.contentsOfDirectory(at: driveC.appending(path: "users"), includingPropertiesForKeys: nil)) ?? []
        for user in users {
            roots.append(user.appending(path: "AppData/Roaming/\(startMenu)"))
            roots.append(user.appending(path: "Desktop"))
        }
        var out: [URL] = []
        for root in roots where (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true {
            guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in walk where url.pathExtension.lowercased() == "lnk" {
                out.append(url)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// The shortcuts that start a game: the target is an `.exe` that is not a helper, and the
    /// shortcut name does not say uninstall.
    static func gameShortcuts(_ files: [URL]) -> [(URL, ShellLink)] {
        files.compactMap { file in
            guard let link = ShellLink.load(from: file) else { return nil }
            let target = link.target.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? ""
            guard target.lowercased().hasSuffix(".exe"), !isHelper(target),
                  !file.lastPathComponent.lowercased().contains("uninstall") else { return nil }
            return (file, link)
        }
    }

    /// A Windows command line as separate arguments. Double quotes group spaces and are removed.
    /// shortcut: no backslash-quote escapes (CommandLineToArgvW rules); add them when a shortcut needs them.
    public static func splitArguments(_ line: String) -> [String] {
        var out: [String] = []
        var current = ""
        var quoted = false
        var hasToken = false
        for ch in line {
            if ch == "\"" {
                quoted.toggle()
                hasToken = true
            } else if ch.isWhitespace, !quoted {
                if hasToken { out.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(ch)
                hasToken = true
            }
        }
        if hasToken { out.append(current) }
        return out
    }

    // MARK: Covers

    /// `<bottle>/covers/<program id>.png`: the exe icon on a 2:3 tile.
    public static func coverURL(layout: BottleLayout, programID: String) -> URL {
        layout.root.appending(path: "covers/\(programID).png")
    }

    /// The icon in the middle of a dark 600x900 tile. Small icons stay sharp-edged.
    static func coverPNG(icon: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(icon as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: 600, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0.16, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
        context.interpolationQuality = image.width >= 128 ? .high : .none
        context.draw(image, in: CGRect(x: 156, y: 306, width: 288, height: 288))
        return context.makeImage().flatMap(PEIcon.encodePNG)
    }
}
