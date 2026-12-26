// SPDX-License-Identifier: GPL-3.0-only
// Adapted from highball Sources/HighballKit/WineRunner.swift at 825ced5 (2026-12-01),
//   Copyright © 2026 Gauthier Piarrette and highball contributors

import Foundation

/// Command-line arguments that carry a secret or identify the player. An Epic game gets its
/// one-time game token as `-AUTH_PASSWORD=`, its account name and its account id
/// (legendary/core.py:899-944). `legendary auth --code` gets the sign-in code. Every log
/// header and message prints `Shell.commandLine`, which replaces these values.
public enum SecretArguments {
    public static let placeholder = "[redacted]"

    /// Lowercase prefixes. The match ignores case.
    public static let prefixes = ["-auth_password=", "-epicusername=", "-epicuserid=", "-epicovt=",
                                  "-ticket=", "-token=", "-password=", "--code="]

    /// Flags whose value is the next argument.
    public static let valueFlags: Set<String> = ["--code"]

    /// `args` with each secret value replaced by `placeholder`.
    public static func redact(_ args: [String]) -> [String] {
        var out: [String] = []
        var hideNext = false
        for arg in args {
            if hideNext {
                out.append(placeholder)
                hideNext = false
                continue
            }
            hideNext = valueFlags.contains(arg)
            let lower = arg.lowercased()
            if let prefix = prefixes.first(where: { lower.hasPrefix($0) }) {
                out.append(String(arg.prefix(prefix.count)) + placeholder)
            } else {
                out.append(arg)
            }
        }
        return out
    }
}
