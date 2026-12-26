// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The Epic games of the signed-in account, id `epic:<appName>`. Nothing when Legendary is not
/// set up or nobody is signed in. An installed game has the bottle "epic"; it has no program id,
/// because its launch arguments are fetched fresh for each start (`LegendaryClient.play`).
public struct EpicLibrarySource: GameSource {
    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    public func items() async throws -> [LibraryItem] {
        let client = LegendaryClient(paths: paths)
        guard client.isInstalled, client.isSignedIn else { return [] }
        return Self.items(owned: try await client.ownedGames(), installed: try await client.installedGames())
    }

    /// Owned games, marked installed when Legendary installed them. An installed game that the
    /// owned list does not name (a removed offer) is shown too, so the user can still play it.
    public static func items(owned: [EpicGame], installed: [EpicInstalledGame]) -> [LibraryItem] {
        let installedNames = Set(installed.filter { !$0.isDLC }.map(\.appName))
        let ownedNames = Set(owned.map(\.appName))
        let games = owned + installed.filter { !$0.isDLC && !ownedNames.contains($0.appName) }
            .map { EpicGame(appName: $0.appName, title: $0.title) }
        return games.map { game in
            let isInstalled = installedNames.contains(game.appName)
            return LibraryItem(id: LibraryItem.epicID(appName: game.appName), title: game.title, source: .epic,
                               bottle: isInstalled ? EpicBottle.name : nil,
                               installState: isInstalled ? .installed : .notInstalled, coverURL: game.coverURL)
        }
    }

    /// The Epic app name in an `epic:<appName>` id, else nil.
    public static func appName(fromID id: String) -> String? {
        let prefix = LibraryItem.epicID(appName: "")
        guard id.hasPrefix(prefix), id.count > prefix.count else { return nil }
        return String(id.dropFirst(prefix.count))
    }
}

/// Epic's sign-in page and the two ways it hands over the single-use authorization code.
public enum EpicSignIn {
    /// Epic's launcher client id (legendary/api/egs.py:24).
    public static let clientID = "34a02cf8f4414e29b15921876da36f9a"

    /// After sign-in, Epic opens this address. It shows JSON with `authorizationCode`
    /// (legendary/api/egs.py:64).
    public static let redirectURL = URL(string: "https://www.epicgames.com/id/api/redirect?clientId=\(clientID)&responseType=code")!

    /// Epic's own sign-in page. The user types the password only here.
    public static var loginURL: URL {
        var components = URLComponents(string: "https://www.epicgames.com/id/login")!
        components.queryItems = [URLQueryItem(name: "redirectUrl", value: redirectURL.absoluteString)]
        return components.url!
    }

    /// The page that shows the code as JSON, for the paste fallback in a normal browser
    /// (legendary/cli.py:177).
    public static let browserLoginURL = URL(string: "https://legendary.gl/epiclogin")!

    /// True for the page that shows the code JSON.
    public static func isRedirectPage(_ url: URL) -> Bool {
        url.host() == "www.epicgames.com" && url.path() == "/id/api/redirect"
    }

    /// The code in the redirect page's JSON text, or nil while it is null (not signed in yet).
    public static func code(fromRedirectBody body: String) -> String? {
        struct Body: Decodable { let authorizationCode: String? }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = text.data(using: .utf8), let code = try? JSONDecoder().decode(Body.self, from: data).authorizationCode,
              !code.isEmpty else { return nil }
        return code
    }

    /// The code when Epic sends the page to `http://localhost/?code=...`, as Heroic catches it
    /// (heroic:src/frontend/screens/WebView/index.tsx:378-389), else nil.
    public static func code(fromLocalhost url: URL) -> String? {
        guard url.host() == "localhost" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "code" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What the user pasted: the code, or the whole JSON from `browserLoginURL`.
    public static func code(fromPasted text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return code(fromRedirectBody: trimmed) }
        let bare = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return bare.isEmpty ? nil : bare
    }
}
