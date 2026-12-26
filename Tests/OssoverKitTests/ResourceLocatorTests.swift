// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import OssoverKit

// ResourceLocator: where engines/, renderers/ and recipes/ come from (app bundle, environment,
// repository checkout). Temporary trees only; no network.

private func makeDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

@Suite struct ResourceLocatorTests {
    @Test("the app bundle's Contents/Resources is found before $OSSOVER_RESOURCES and $OSSOVER_REPO")
    func bundleFirst() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appending(path: "Foo.app/Contents/Resources")
        try makeDirectory(resources.appending(path: "engines"))
        let executable = root.appending(path: "Foo.app/Contents/MacOS/OssoverApp")
        let other = root.appending(path: "other")
        try makeDirectory(other.appending(path: "engines"))
        let env = [ResourceLocator.environmentKey: other.path, ResourceLocator.repoEnvironmentKey: Fixtures.repoRoot.path]

        let found = ResourceLocator.locate(environment: env, cwd: Fixtures.repoRoot, executable: executable)
        #expect(found?.standardizedFileURL.path == resources.standardizedFileURL.path)
    }

    @Test("a CLI anywhere inside the bundle (Contents/Resources/bin) finds the same Resources folder")
    func bundleFromNestedExecutable() {
        let executable = URL(fileURLWithPath: "/Applications/Ossover.app/Contents/Resources/bin/ossover")
        #expect(ResourceLocator.bundleResources(executable: executable)?.path == "/Applications/Ossover.app/Contents/Resources")
        #expect(ResourceLocator.bundleResources(executable: URL(fileURLWithPath: "/usr/local/bin/ossover")) == nil)
    }

    @Test("a bundle without engines/ falls through to $OSSOVER_RESOURCES, which wins over $OSSOVER_REPO")
    func environmentOrder() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try makeDirectory(root.appending(path: "Foo.app/Contents/Resources"))
        let resources = root.appending(path: "res")
        try makeDirectory(resources.appending(path: "engines"))
        let env = [ResourceLocator.environmentKey: resources.path, ResourceLocator.repoEnvironmentKey: Fixtures.repoRoot.path]

        let found = ResourceLocator.locate(environment: env, cwd: URL(fileURLWithPath: "/"),
                                           executable: root.appending(path: "Foo.app/Contents/MacOS/OssoverApp"))
        #expect(found?.path == resources.path)

        let candidates = ResourceLocator.candidates(environment: env, cwd: URL(fileURLWithPath: "/"), executable: nil)
        #expect(candidates.prefix(2).map(\.url.path) == [resources.path, Fixtures.repoRoot.path])
        #expect(candidates.prefix(2).allSatisfy { !$0.needsCheckout })
    }

    @Test("a dev build inside the checkout finds the checkout from the executable path")
    func checkoutFromExecutable() {
        let executable = Fixtures.repoRoot.appending(path: ".build-x/debug/ossover")
        let found = ResourceLocator.locate(environment: [:], cwd: URL(fileURLWithPath: "/"), executable: executable)
        #expect(found?.standardizedFileURL.path == Fixtures.repoRoot.standardizedFileURL.path)
    }

    @Test("walking up from the working directory needs a checkout: an OSSOVER_HOME with engines/ is not taken")
    func walkNeedsCheckout() throws {
        let home = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        try makeDirectory(home.appending(path: "engines"))
        let cwd = home.appending(path: "bottles/b")
        try makeDirectory(cwd)
        #expect(ResourceLocator.locate(environment: [:], cwd: cwd, executable: nil) == nil)
        #expect(ResourceLocator.locate(environment: [ResourceLocator.repoEnvironmentKey: "  "], cwd: cwd, executable: nil) == nil)
    }
}
