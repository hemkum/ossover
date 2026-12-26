// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Finds the folder that holds the pinned manifests (`engines/*.json`, `renderers/*.json`) and
/// the recipes (`recipes/*.json`). The app and the CLI install and apply them by id.
///
/// Candidates, in order:
/// 1. The `Contents/Resources` folder of the `.app` bundle that holds the executable.
/// 2. `$OSSOVER_RESOURCES`, then `$OSSOVER_REPO` (the older name, still read).
/// 3. The repository checkout above the executable (`.build-*/debug/ossover` sits inside it).
/// 4. The repository checkout above the working directory.
///
/// Candidates 1 and 2 need an `engines/` folder. Candidates 3 and 4 also need `Package.swift`
/// and `recipes/`, because `$OSSOVER_HOME` has an `engines/` folder too.
public enum ResourceLocator {
    public static let environmentKey = "OSSOVER_RESOURCES"
    public static let repoEnvironmentKey = "OSSOVER_REPO"
    public static let enginesDirectory = "engines"
    public static let renderersDirectory = "renderers"
    public static let recipesDirectory = "recipes"

    /// One place to look, and whether it must be a repository checkout.
    public struct Candidate: Equatable, Sendable {
        public let url: URL
        public let needsCheckout: Bool
    }

    /// Whether `url` holds an `engines/` folder.
    public static func hasResources(_ url: URL) -> Bool {
        isDirectory(url.appending(path: enginesDirectory))
    }

    /// Whether `url` looks like the ossover checkout.
    public static func isRepo(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path)
            && isDirectory(url.appending(path: recipesDirectory)) && hasResources(url)
    }

    /// `<x>.app/Contents/Resources` for the nearest `.app` folder above `executable`, else nil.
    public static func bundleResources(executable: URL) -> URL? {
        ancestors(of: executable.deletingLastPathComponent())
            .first { $0.pathExtension == "app" }
            .map { $0.appending(path: "Contents/Resources", directoryHint: .isDirectory) }
    }

    /// The places to look, in order (pure).
    public static func candidates(environment: [String: String], cwd: URL, executable: URL?) -> [Candidate] {
        var out: [Candidate] = []
        if let executable, let resources = bundleResources(executable: executable) {
            out.append(Candidate(url: resources, needsCheckout: false))
        }
        for key in [environmentKey, repoEnvironmentKey] {
            if let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                out.append(Candidate(url: URL(fileURLWithPath: NSString(string: raw).expandingTildeInPath, isDirectory: true),
                                     needsCheckout: false))
            }
        }
        if let executable {
            out += ancestors(of: executable.deletingLastPathComponent()).map { Candidate(url: $0, needsCheckout: true) }
        }
        out += ancestors(of: cwd).map { Candidate(url: $0, needsCheckout: true) }
        return out
    }

    /// The first candidate that passes its check.
    public static func locate(environment: [String: String], cwd: URL, executable: URL?) -> URL? {
        candidates(environment: environment, cwd: cwd, executable: executable)
            .first { $0.needsCheckout ? isRepo($0.url) : hasResources($0.url) }?.url
    }

    /// `locate` for this process.
    public static func locate() -> URL? {
        locate(environment: ProcessInfo.processInfo.environment,
               cwd: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
               executable: Bundle.main.executableURL?.resolvingSymlinksInPath())
    }

    public static func require() throws -> URL {
        guard let root = locate() else {
            throw OssoverError.missing("the ossover resources (engines/, renderers/, recipes/): run from the checkout or set \(environmentKey)")
        }
        return root
    }

    /// `url`, its parent, ... up to and including `/` (walked on path strings: URL's
    /// `deletingLastPathComponent()` turns `/` into `/..` and never stops).
    public static func ancestors(of url: URL) -> [URL] {
        var out: [URL] = []
        var path = url.standardizedFileURL.path
        if path.isEmpty { path = "/" }
        while true {
            out.append(URL(fileURLWithPath: path, isDirectory: true))
            if path == "/" { break }
            let parent = (path as NSString).deletingLastPathComponent
            path = parent.isEmpty ? "/" : parent
        }
        return out
    }

    public static func engines(in root: URL) -> URL { root.appending(path: enginesDirectory, directoryHint: .isDirectory) }
    public static func renderers(in root: URL) -> URL { root.appending(path: renderersDirectory, directoryHint: .isDirectory) }
    public static func recipes(in root: URL) -> URL { root.appending(path: recipesDirectory, directoryHint: .isDirectory) }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
