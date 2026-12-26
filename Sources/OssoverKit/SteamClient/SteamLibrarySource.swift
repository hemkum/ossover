// SPDX-License-Identifier: GPL-3.0-only
// Adapted from highball Sources/HighballKit/SteamOwnedLibrary.swift (games, artwork) and
//   Sources/HighballKit/SteamLibrary.swift (isFullyInstalled) at 825ced5 (2026-12-01),
//   Copyright Gauthier Piarrette and highball contributors

import Foundation

/// The games of the Windows Steam client in the shared "steam" bottle. Id `steam:<appid>`.
///
/// It reads only files that the client keeps on disk. It needs no network, no password and no Web API key.
/// - Installed games: `steamapps/appmanifest_<appid>.acf`.
/// - Owned games: one `appcache/librarycache/<appid>` entry per app in the account's library
///   (highball's observation, highball:Sources/HighballKit/SteamOwnedLibrary.swift:36-40).
///   `appcache/appinfo.vdf` gives the name and the type. Only games and demos are kept, as in Steam's own library.
///
/// Before the first sign-in the client has no library cache. Then the list holds the installed games only.
public struct SteamLibrarySource: GameSource {
    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    public func items() async throws -> [LibraryItem] {
        let client = SteamClient(paths: paths)
        guard client.isInstalled else { return [] }
        return Self.items(steamRoot: client.root, bottle: SteamClient.bottleName)
    }

    /// Pure apart from reading files under `steamRoot`.
    public static func items(steamRoot: URL, bottle: String) -> [LibraryItem] {
        let installed = installedManifests(steamRoot: steamRoot)
        let cache = steamRoot.appending(path: "appcache/librarycache", directoryHint: .isDirectory)
        let owned = ownedAppIDs(libraryCache: cache)
        // shortcut: a damaged appinfo.vdf gives names from the ACF files only; log it when the app gets a diagnostics page.
        let info = (try? SteamAppInfo.read(steamRoot: steamRoot, only: owned.union(installed.keys))) ?? [:]
        let ownedGames = Set(owned.filter { info[$0]?.type?.lowercased() == "game" })

        var items: [LibraryItem] = []
        for appID in owned.union(installed.keys) {
            let app = info[appID]
            let manifest = installed[appID]
            // Steam also writes ACF files for tools (Steamworks Common Redistributables). appinfo knows their type.
            if let app, app.type != nil, !app.isPlayable { continue }
            if manifest == nil {
                guard let app, app.isPlayable else { continue }
                // A demo of a game the account owns: the game stands for it, as in highball.
                if app.type?.lowercased() == "demo", let parent = app.parent, ownedGames.contains(parent) { continue }
            }
            guard let title = manifest?.name ?? app?.name, !title.isEmpty else { continue }
            items.append(LibraryItem(id: LibraryItem.steamID(appID: appID), title: title, source: .steam, bottle: bottle,
                                     steamAppID: appID, installState: manifest.map(installState) ?? .notInstalled,
                                     coverURL: cover(appID: appID, libraryCache: cache)))
        }
        return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// `steamapps/appmanifest_*.acf` by app id. A file that does not parse is left out.
    /// shortcut: reads the library folder inside the bottle only; read `steamapps/libraryfolders.vdf` when users add a second folder.
    public static func installedManifests(steamRoot: URL) -> [Int: AppManifestACF] {
        let steamapps = steamRoot.appending(path: AppManifestACF.steamappsDirectoryName, directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: steamapps.path)) ?? []
        return names.filter { $0.hasPrefix("appmanifest_") && $0.hasSuffix(".acf") }
            .compactMap { try? AppManifestACF.load(from: steamapps.appending(path: $0)) }
            .reduce(into: [:]) { $0[$1.appID] = $1 }
    }

    /// App ids in the library cache. New clients write a folder per app (`<appid>/`). Old clients write flat files
    /// (`<appid>_library_600x900.jpg`). Both start with the app id.
    public static func ownedAppIDs(libraryCache: URL) -> Set<Int> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: libraryCache.path)) ?? []
        return Set(names.compactMap { Int($0.prefix(while: \.isNumber)) })
    }

    /// Bit 4 is "fully installed". Bit 2 is "update required", which keeps the files whole.
    /// Any other bit means downloading, updating or files missing (highball:Sources/HighballKit/SteamLibrary.swift:56).
    static func installState(_ manifest: AppManifestACF) -> LibraryItem.InstallState {
        let flags = manifest.stateFlags ?? 0
        if flags & 4 != 0, flags & ~6 == 0 { return .installed }
        let done = manifest.fields.string("BytesDownloaded").flatMap(Double.init)
        let total = manifest.fields.string("BytesToDownload").flatMap(Double.init)
        guard let done, let total, total > 0 else { return .installing(progress: nil) }
        return .installing(progress: min(1, done / total))
    }

    /// Portrait art. The client's own copy first: new apps keep their art at hashed store paths,
    /// so the fixed CDN name can fail while the client already has the file (highball, SteamOwnedLibrary.swift:28-29).
    static func cover(appID: Int, libraryCache: URL) -> URL {
        let fm = FileManager.default
        let name = "library_600x900.jpg"
        let folder = libraryCache.appending(path: String(appID), directoryHint: .isDirectory)
        var candidates = [folder.appending(path: name), libraryCache.appending(path: "\(appID)_\(name)")]
        for sub in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            candidates.append(sub.appending(path: name))
        }
        return candidates.first { fm.fileExists(atPath: $0.path) }
            ?? LibraryItem.steamCoverURL(appID: appID)
    }
}
