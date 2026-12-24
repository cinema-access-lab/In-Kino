// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A text from Localizable.xcstrings. The keys are the same as in the Android app.
func tr(_ key: String, _ arguments: CVarArg...) -> String {
    let text = NSLocalizedString(key, comment: "")
    return arguments.isEmpty ? text : String(format: text, locale: .current, arguments: arguments)
}

extension Bundle {
    /// The version from the repository's VERSION file.
    var appVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}
