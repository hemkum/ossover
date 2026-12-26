// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The games the user added from this Mac (`LocalGameImporter`) that have an exe icon cover.
///
/// The items keep the `pin:<bottle>:<program>` id, so favorites and last played survive. Put
/// this source before `BottleProgramsSource` in `LibraryIndex`: the first source wins an id.
/// A program without a cover comes from `BottleProgramsSource` and shows a letter.
public struct LocalGameSource: GameSource {
    public let paths: OssoverPaths

    public init(paths: OssoverPaths) {
        self.paths = paths
    }

    public func items() async throws -> [LibraryItem] {
        let store = BottleStore(paths: paths)
        return store.list().flatMap { bottle in
            bottle.programs.compactMap { program in
                guard !SteamClient.isClient(bottle: bottle.name, program: program.id) else { return nil }
                let cover = LocalGameImporter.coverURL(layout: store.layout(bottle.name), programID: program.id)
                guard FileManager.default.fileExists(atPath: cover.path) else { return nil }
                return LibraryItem(id: LibraryItem.pinID(bottle: bottle.name, program: program.id), title: program.name,
                                   source: .local, bottle: bottle.name, programID: program.id,
                                   installState: .installed, coverURL: cover)
            }
        }
    }
}
