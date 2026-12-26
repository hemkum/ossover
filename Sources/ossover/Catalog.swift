// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import OssoverKit

/// Resolves "a path or an id" arguments against the catalogs that `ResourceLocator` finds.
enum Catalog {
    static func isFile(_ reference: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: fileURL(reference).path, isDirectory: &isDir) && !isDir.boolValue
    }

    static func fileURL(_ reference: String) -> URL {
        URL(fileURLWithPath: NSString(string: reference).expandingTildeInPath)
    }

    /// `engines/<id>.json` by file path or by manifest id / file stem.
    static func engineManifest(_ reference: String) throws -> EngineManifest {
        if isFile(reference) { return try EngineManifest.load(from: fileURL(reference)) }
        let repo = try ResourceLocator.require()
        let catalog = try EngineStore.catalog(in: ResourceLocator.engines(in: repo))
        if let manifest = catalog.first(where: { $0.id == reference }) { return manifest }
        let stem = ResourceLocator.engines(in: repo).appending(path: reference + ".json")
        if FileManager.default.fileExists(atPath: stem.path) { return try EngineManifest.load(from: stem) }
        throw OssoverError.missing("engine '\(reference)': not a manifest file and not in \(ResourceLocator.engines(in: repo).path) (ids: \(catalog.map(\.id).joined(separator: ", ")))")
    }

    static func rendererManifest(_ reference: String) throws -> RendererPackManifest {
        if isFile(reference) { return try RendererPackManifest.load(from: fileURL(reference)) }
        let repo = try ResourceLocator.require()
        let catalog = try RendererStore.catalog(in: ResourceLocator.renderers(in: repo))
        if let manifest = catalog.first(where: { $0.id == reference }) { return manifest }
        if let manifest = catalog.first(where: { $0.kind.rawValue == reference }) { return manifest }
        let stem = ResourceLocator.renderers(in: repo).appending(path: reference + ".json")
        if FileManager.default.fileExists(atPath: stem.path) { return try RendererPackManifest.load(from: stem) }
        throw OssoverError.missing("renderer '\(reference)': not a manifest file and not in \(ResourceLocator.renderers(in: repo).path) (ids: \(catalog.map(\.id).joined(separator: ", ")))")
    }

    /// Every recipe in `recipes/` (the `_schema.json` is skipped), with its file.
    static func recipes(in repo: URL) throws -> [(url: URL, recipe: Recipe)] {
        let directory = ResourceLocator.recipes(in: repo)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            throw OssoverError.missing("\(directory.path): \(error.localizedDescription)")
        }
        return try entries
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix("_") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0, try Recipe.load(from: $0)) }
    }

    /// A recipe by file path, by id (`witcher3-4.04-dx11`) or by file stem (`witcher3`).
    static func recipe(_ reference: String) throws -> Recipe {
        if isFile(reference) { return try Recipe.load(from: fileURL(reference)) }
        let repo = try ResourceLocator.require()
        let all = try recipes(in: repo)
        if let match = all.first(where: { $0.recipe.id == reference }) { return match.recipe }
        if let match = all.first(where: { $0.url.deletingPathExtension().lastPathComponent == reference }) { return match.recipe }
        throw OssoverError.missing("recipe '\(reference)': not a file and not in \(ResourceLocator.recipes(in: repo).path) (ids: \(all.map(\.recipe.id).joined(separator: ", ")))")
    }
}
