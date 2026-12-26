// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What first-run setup needs to know about this Mac.
public struct MacCheck: Sendable, Equatable {
    /// The floor in Package.swift.
    public static let minimumMacOS = Version([15, 0])

    public var chip: String
    public var isAppleSilicon: Bool
    public var macOS: Version
    public var rosettaInstalled: Bool

    public init(chip: String, isAppleSilicon: Bool, macOS: Version, rosettaInstalled: Bool) {
        self.chip = chip
        self.isAppleSilicon = isAppleSilicon
        self.macOS = macOS
        self.rosettaInstalled = rosettaInstalled
    }

    public var macOSSupported: Bool { macOS >= Self.minimumMacOS }

    /// Why ossover cannot run on this Mac, or nil. A missing Rosetta is not a blocker: setup installs it.
    public var blocker: String? {
        if !isAppleSilicon { return "Ossover needs a Mac with Apple silicon. This Mac has \(chip)." }
        if !macOSSupported { return "Ossover needs macOS \(Self.minimumMacOS) or later. This Mac has macOS \(macOS)." }
        return nil
    }

    public static func current() async -> MacCheck {
        MacCheck(chip: SysInfo.chipBrand(), isAppleSilicon: SysInfo.isAppleSilicon(), macOS: Version.currentMacOS,
                 rosettaInstalled: await SysInfo.rosettaInstalled())
    }
}

/// Installs Rosetta 2 through macOS's own administrator dialog.
///
/// `osascript` runs `softwareupdate` "with administrator privileges", so macOS asks for the password.
/// Ossover never reads it. This was chosen over a bundled x86_64 stub app: the stub needs an extra
/// x86_64 build in the bundle, and macOS shows its Rosetta prompt only for a LaunchServices launch,
/// with no exit status to wait for. Same approach as Bridgeplay's SetupChecks (idea only).
public enum Rosetta {
    public static let osascript = "/usr/bin/osascript"
    public static let installCommand = "/usr/sbin/softwareupdate --install-rosetta --agree-to-license"
    public static let appleScript = "do shell script \"\(installCommand)\" with administrator privileges"
    /// softwareupdate downloads Rosetta from Apple; give a slow network time.
    public static let timeout: TimeInterval = 1800

    public enum Failure: Error, Equatable, LocalizedError {
        /// The user closed the password dialog.
        case cancelled
        /// The account in the dialog is not an administrator, or the password was wrong.
        case denied
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .cancelled: "Rosetta was not installed because the password window was closed."
            case .denied: "Rosetta was not installed. Use the name and password of an administrator of this Mac."
            case .failed(let output): "Rosetta was not installed. Check the internet connection and try again. (\(output))"
            }
        }
    }

    /// Maps an osascript result to a failure, or nil when it succeeded.
    /// -128 is "User canceled". -60005 is errAuthorizationDenied.
    public static func failure(status: Int32, output: String) -> Failure? {
        guard status != 0 else { return nil }
        if output.contains("(-128)") || output.localizedCaseInsensitiveContains("user canceled") { return .cancelled }
        if output.contains("(-60005)") { return .denied }
        return .failed(OssoverError.tail(of: output, lines: 2))
    }

    public static func install() async throws {
        let result = try await Shell.run(executable: osascript, args: ["-e", appleScript], timeout: timeout)
        if let failure = failure(status: result.status, output: result.combined) { throw failure }
    }
}

/// The engine that first-run setup installs, and its download.
public enum SetupEngine {
    /// The first pinned manifest, by file name, that runs on `macOS`.
    /// shortcut: file order picks the default; add a "default" manifest field when two engines are pinned.
    public static func defaultManifest(in catalog: [EngineManifest], macOS: Version = Version.currentMacOS) -> EngineManifest? {
        catalog.first { $0.source.isPinned && $0.runs(onMacOS: macOS) }
    }

    /// The default engine from the bundled catalog (`ResourceLocator`).
    public static func defaultManifest() throws -> EngineManifest {
        let catalog = try EngineStore.catalog(in: ResourceLocator.engines(in: try ResourceLocator.require()))
        guard let manifest = defaultManifest(in: catalog) else {
            throw OssoverError.missing("an engine for macOS \(Version.currentMacOS) with a pinned download")
        }
        return manifest
    }

    /// Copies `downloads/<file>` from another ossover home when this home does not have it yet,
    /// so a second home does not download 481 MB again. Returns true when it copied.
    /// The copy is not trusted: `Download.fetch` checks its SHA-256 and downloads again on a mismatch.
    @discardableResult
    public static func seedDownload(_ source: ArtifactSource, into paths: OssoverPaths,
                                    from other: OssoverPaths = OssoverPaths(home: OssoverPaths.defaultHome)) -> Bool {
        guard !source.url.isFileURL, other.home.standardizedFileURL != paths.home.standardizedFileURL else { return false }
        let target = paths.download(for: source)
        let cached = other.download(for: source)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path), let size = Download.fileSize(cached), source.size == nil || source.size == size else {
            return false
        }
        do {
            try fm.createDirectory(at: paths.downloads, withIntermediateDirectories: true)
            try fm.copyItem(at: cached, to: target)   // a clone on APFS: no extra space, no wait
            return true
        } catch {
            return false
        }
    }
}

/// `<home>/bottle-defaults.json`: the settings a new bottle starts with. Settings in the app edits it.
public struct BottleDefaults: Codable, Equatable, Sendable, SchemaDocument {
    public static let currentSchema = "ossover.bottle-defaults/1"
    public static let fileName = "bottle-defaults.json"

    public var schema: String
    public var settings: BottleSettings

    public init(settings: BottleSettings = BottleSettings()) {
        self.schema = Self.currentSchema
        self.settings = settings
    }

    public static func url(paths: OssoverPaths) -> URL { paths.home.appending(path: fileName) }

    /// Nil when the file does not exist. Throws when it exists and does not load.
    public static func load(paths: OssoverPaths) throws -> BottleDefaults? {
        let url = url(paths: paths)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let defaults = try JSONDocument.loadDocument(BottleDefaults.self, from: url)
        try defaults.settings.validate()
        return defaults
    }

    public func save(paths: OssoverPaths) throws {
        try settings.validate()
        try JSONDocument.save(self, to: Self.url(paths: paths))
    }

    /// The settings for a new bottle on an engine with `capabilities`. Without a saved file the sync is
    /// `BottleSettings.defaultSync(for:)` (decision 20). A saved msync or esync that the engine lacks becomes none.
    public static func settings(for capabilities: EngineCapabilities, paths: OssoverPaths) -> BottleSettings {
        guard var settings = (try? load(paths: paths))?.settings else {
            var settings = BottleSettings()
            settings.sync = BottleSettings.defaultSync(for: capabilities)
            return settings
        }
        if (settings.sync == .msync && !capabilities.msync) || (settings.sync == .esync && !capabilities.esync) {
            settings.sync = .none
        }
        return settings
    }
}
