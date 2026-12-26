// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from Whisky WhiskyKit/Sources/WhiskyKit/ShellLink.swift at fd5480a (2025-04-09), Copyright Isaac Marovitz and Whisky contributors

import Foundation

/// A Windows shortcut (`.lnk`) file: the target path, the arguments and the working directory.
///
/// The layout follows Microsoft's [MS-SHLLINK] format. Wine writes the target in the LinkInfo
/// block as an ANSI path and the other strings as UTF-16. A shortcut without a LinkInfo path
/// (an MSI "advertised" shortcut, a shell folder) gives nil.
public struct ShellLink: Equatable, Sendable {
    /// A Windows path, for example `C:\Program Files\Game\game.exe`.
    public var target: String
    public var arguments: String?
    public var workingDirectory: String?
    /// The shortcut's description.
    public var name: String?

    public init(target: String, arguments: String? = nil, workingDirectory: String? = nil, name: String? = nil) {
        self.target = target
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.name = name
    }

    public static func load(from url: URL) -> ShellLink? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data)
    }

    /// Nil when `data` is not a shortcut or has no target path. Every offset is checked, because
    /// the file comes from a Windows installer.
    public static func parse(_ data: Data) -> ShellLink? {
        let d = [UInt8](data)
        guard d.count >= headerSize, u32(d, 0) == headerSize else { return nil }
        let flags = u32(d, 0x14)
        var offset = headerSize
        if flags & hasTargetIDList != 0 {
            offset += 2 + u16(d, offset)
        }
        var target: String?
        if flags & hasLinkInfo != 0 {
            let start = offset
            let size = u32(d, start), infoHeaderSize = u32(d, start + 4), infoFlags = u32(d, start + 8)
            guard size >= 0x1C, start + size <= d.count else { return nil }
            if infoFlags & volumeIDAndLocalBasePath != 0 {
                // An offset of 0 means "not present".
                func field(_ at: Int) -> Int? { u32(d, start + at) == 0 ? nil : start + u32(d, start + at) }
                let base: String?, suffix: String?
                if infoHeaderSize >= 0x24 {
                    base = field(28).flatMap { utf16z(d, $0) }
                    suffix = field(32).flatMap { utf16z(d, $0) }
                } else {
                    base = field(16).flatMap { ansiz(d, $0) }
                    suffix = field(24).flatMap { ansiz(d, $0) }
                }
                target = join(base ?? "", suffix ?? "")
            }
            offset = start + size
        }
        guard let target, !target.isEmpty else { return nil }

        // StringData: each string is a 16-bit character count and the characters.
        let unicode = flags & isUnicode != 0
        func nextString() -> String? {
            let count = u16(d, offset)
            let length = unicode ? count * 2 : count
            guard offset + 2 + length <= d.count else { offset = d.count; return nil }
            let bytes = Data(d[(offset + 2)..<(offset + 2 + length)])
            offset += 2 + length
            let text = unicode ? String(data: bytes, encoding: .utf16LittleEndian) : ansi(bytes)
            // Wine counts the terminating zero in the length. Cut the string there.
            return text.map { String($0.prefix { $0 != "\0" }) }
        }
        var link = ShellLink(target: target)
        if flags & hasName != 0 { link.name = nextString() }
        if flags & hasRelativePath != 0 { _ = nextString() }
        if flags & hasWorkingDir != 0 { link.workingDirectory = nextString().flatMap { $0.isEmpty ? nil : $0 } }
        if flags & hasArguments != 0 { link.arguments = nextString().flatMap { $0.isEmpty ? nil : $0 } }
        return link
    }

    // MARK: Format

    static let headerSize = 0x4C
    static let hasTargetIDList: Int = 1 << 0
    static let hasLinkInfo: Int = 1 << 1
    static let hasName: Int = 1 << 2
    static let hasRelativePath: Int = 1 << 3
    static let hasWorkingDir: Int = 1 << 4
    static let hasArguments: Int = 1 << 5
    static let isUnicode: Int = 1 << 7
    static let volumeIDAndLocalBasePath: Int = 1 << 0

    private static func join(_ base: String, _ suffix: String) -> String {
        if suffix.isEmpty || base.isEmpty || base.hasSuffix("\\") { return base + suffix }
        return base + "\\" + suffix
    }

    private static func u16(_ d: [UInt8], _ o: Int) -> Int {
        o >= 0 && o + 2 <= d.count ? Int(d[o]) | Int(d[o + 1]) << 8 : 0
    }

    private static func u32(_ d: [UInt8], _ o: Int) -> Int {
        o >= 0 && o + 4 <= d.count ? Int(d[o]) | Int(d[o + 1]) << 8 | Int(d[o + 2]) << 16 | Int(d[o + 3]) << 24 : 0
    }

    /// A zero-terminated string in the ANSI code page.
    private static func ansiz(_ d: [UInt8], _ o: Int) -> String? {
        guard o >= 0, o < d.count else { return nil }
        let end = d[o...].firstIndex(of: 0) ?? d.count
        return ansi(Data(d[o..<end]))
    }

    /// A zero-terminated UTF-16LE string.
    private static func utf16z(_ d: [UInt8], _ o: Int) -> String? {
        guard o >= 0, o < d.count else { return nil }
        var end = o
        while end + 1 < d.count, d[end] != 0 || d[end + 1] != 0 { end += 2 }
        return String(data: Data(d[o..<min(end, d.count)]), encoding: .utf16LittleEndian)
    }

    /// Wine writes ANSI strings in the prefix's code page; 1252 for an English locale.
    private static func ansi(_ bytes: Data) -> String? {
        String(data: bytes, encoding: .windowsCP1252) ?? String(data: bytes, encoding: .isoLatin1)
    }
}
