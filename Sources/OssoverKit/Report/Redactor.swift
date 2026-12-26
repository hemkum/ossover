// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SystemConfiguration

/// Removes personal data from text before it goes into a problem report.
///
/// The rules come from docs/app-design.md §5.2. Each rule has a test in RedactorTests.
/// The redactor works on whole files and on single lines.
public struct Redactor: Sendable {
    /// The home folder. It becomes `~`.
    public var home: String
    /// The macOS short and full user names. Each becomes `<user>`.
    public var userNames: [String]
    /// ComputerName, LocalHostName and the host name. Each becomes `<computer>`.
    public var computerNames: [String]
    /// Steam and Epic account and display names. Each becomes `<account>`.
    public var accountNames: [String]

    public init(home: String, userNames: [String], computerNames: [String] = [], accountNames: [String] = []) {
        self.home = home
        self.userNames = userNames
        self.computerNames = computerNames
        self.accountNames = accountNames
    }

    /// A redactor for this Mac and user. It reads the Steam and Epic account names from the files that
    /// `accountFiles(paths:)` lists.
    public static func current(paths: OssoverPaths) -> Redactor {
        var computers = [SCDynamicStoreCopyComputerName(nil, nil) as String?,
                         SCDynamicStoreCopyLocalHostName(nil) as String?].compactMap { $0 }
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 {
            let host = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            computers += [host, String(host.split(separator: ".").first ?? "")]
        }
        // A host name that DHCP gives every Mac is not personal, and "Mac" as a word is common in logs.
        computers.removeAll { ["mac", "localhost"].contains($0.lowercased()) }
        var accounts: [String] = []
        for url in accountFiles(paths: paths) {
            guard let data = try? Data(contentsOf: url) else { continue }
            accounts += url.pathExtension == "vdf"
                ? steamAccountNames(vdf: String(decoding: data, as: UTF8.self))
                : epicAccountNames(json: data)
        }
        for name in paths.bottleNames() {
            if let account = (try? Bottle.load(from: paths.bottleLayout(name).bottleJSON))?.steam?.account {
                accounts.append(account)
            }
        }
        return Redactor(home: NSHomeDirectory(), userNames: [NSUserName(), NSFullUserName()],
                        computerNames: computers, accountNames: accounts)
    }

    /// Steam's `loginusers.vdf` in every bottle and in the Mac Steam client, and Legendary's `user.json`.
    public static func accountFiles(paths: OssoverPaths) -> [URL] {
        var files = [paths.home.appending(path: "legendary/user.json"),
                     URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support/Steam/config/loginusers.vdf")]
        for name in paths.bottleNames() {
            let layout = paths.bottleLayout(name)
            files += ["Program Files (x86)/Steam", "Program Files/Steam"].map {
                layout.driveC.appending(path: "\($0)/config/loginusers.vdf")
            }
            files.append(layout.steamcmd.appending(path: "config/loginusers.vdf"))
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// `AccountName` and `PersonaName` of each user in Steam's `loginusers.vdf`.
    public static func steamAccountNames(vdf: String) -> [String] {
        guard let users = (try? VDF.parse(vdf))?.object("users") else { return [] }
        return users.entries.compactMap(\.value.object).flatMap { user in
            ["AccountName", "PersonaName"].compactMap { user.string($0) }
        }
    }

    /// `displayName` and `account_id` in Legendary's `user.json`. The tokens in that file are not read.
    public static func epicAccountNames(json: Data) -> [String] {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return [] }
        return ["displayName", "account_id"].compactMap { object[$0] as? String }
    }

    // MARK: Rules

    /// Fixed rules, in order. Secrets and IDs go first, so that a later path or name rule cannot hide
    /// a part of them from their pattern.
    static let rules: [(pattern: String, template: String)] = [
        // Email addresses. Before the name rules, so that the domain goes too.
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"#, "<email>"),
        // Epic launch arguments (§3.4). The match ignores case. The value becomes [redacted].
        (#"(?i)(-(?:AUTH_PASSWORD|epicusername|epicuserid|epicovt|ticket|token|password)=)(?:"[^"]*"|[^\s"']+)"#, "$1[redacted]"),
        (#"(?i)\b(Bearer\s+)[A-Za-z0-9._~+/=-]+"#, "$1<token>"),
        (#"\beg1~[A-Za-z0-9._~+/=-]+"#, "<token>"),
        // OAuth fields as JSON ("key": "value") or as key=value.
        (#"(?i)(\b(?:access_token|refresh_token|id_token|session_id|authorizationCode|exchange_code)\b"?\s*[:=]\s*"?)[^"\s,&}]+"#, "$1<token>"),
        // An authorization code in a URL query or on Legendary's command line.
        (#"(?i)([?&]code=|--code[ =])[^\s&"']+"#, "$1<token>"),
        (#"(?i)\b((?:SteamUser|SteamAppUser|STEAMVIDEOTOKEN)=)\S+"#, "$1<redacted>"),
        // SteamID64, SteamID3 and the account id in `userdata/<id>`.
        (#"\b7656119\d{10}\b"#, "<steamid>"),
        (#"\[U:1:\d+\]"#, "[U:1:<id>]"),
        (#"(?i)(userdata(?:\\{1,2}|/))\d+"#, "$1<id>"),
        // Wine's user folders: C:\users\<name>, also Z:\Users\<name> (the Mac home through drive Z:).
        (#"(?i)\b([A-Z]:(?:\\{1,2}|/)users(?:\\{1,2}|/))(?!(?:public|crossover|steamuser|default)(?:[\\/\s"']|$))(?!<user>)[^\\/\s:"']+"#, "$1<user>"),
        // Any other Mac home folder, plain or JSON-escaped (\/Users\/<name>).
        (#"(?<![\w.~])(\\?/)Users(\\?/)(?!Shared(?:[\\/\s:"']|$))(?!<user>)[^\\/\s:"',]+"#, "$1Users$2<user>"),
        (#"(?<![\w.~])(\\?/)Volumes(\\?/)(?!Macintosh HD(?:[\\/]|$))[^\\/\n:"']+"#, "$1Volumes$2<drive>"),
        // IPv4, each part 0-255. A dotted part after or before the match means it is a version number.
        (#"(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?!\.?\d)"#, "<ip>"),
        // IPv6: eight groups, or a form with "::".
        (#"(?i)(?<![0-9a-z:])(?:(?:[0-9a-f]{1,4}:){7}[0-9a-f]{1,4}|(?:[0-9a-f]{1,4}:){1,7}:(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4}){0,6})?|::(?:[0-9a-f]{1,4}:){0,6}[0-9a-f]{1,4})(?![0-9a-z:])"#, "<ip>"),
    ]

    static let compiledRules: [(NSRegularExpression, String)] = rules.map {
        // The patterns are constants that the tests compile.
        (try! NSRegularExpression(pattern: $0.pattern), $0.template)
    }

    /// The text with every rule applied.
    public func redact(_ text: String) -> String {
        var out = text
        // The home folder first, plain and JSON-escaped, only as a whole path part.
        for form in [home, home.replacingOccurrences(of: "/", with: #"\/"#)] where home.count > 1 {
            out = Self.replace(#"\#(NSRegularExpression.escapedPattern(for: form))(?=[\\/\s:"',)]|$)"#, in: out, with: "~")
        }
        for (regex, template) in Self.compiledRules {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        // Names as words, the longest first, so that "Name's Mac" goes before "Name". Case is ignored.
        let names = userNames.map { ($0, "<user>") } + computerNames.map { ($0, "<computer>") } + accountNames.map { ($0, "<account>") }
        for (name, label) in names.filter({ $0.0.count >= 3 }).sorted(by: { $0.0.count > $1.0.count }) {
            let pattern = #"(?i)(?<![A-Za-z0-9])\#(NSRegularExpression.escapedPattern(for: name))(?![A-Za-z0-9])"#
            out = Self.replace(pattern, in: out, with: NSRegularExpression.escapedTemplate(for: label))
        }
        return out
    }

    static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
