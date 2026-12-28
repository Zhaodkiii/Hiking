import Foundation

extension L10n {
    nonisolated static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "OnTrail"
    }

    nonisolated static var usesChinese: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    }

    nonisolated static func joining(_ parts: [String]) -> String {
        parts.joined(separator: usesChinese ? "" : " ")
    }

    /// Only pass app-owned copy or legacy display codes. Never translate arbitrary user content.
    nonisolated static func ui(_ key: String, _ values: String...) -> String {
        let template = Bundle.main.localizedString(forKey: key, value: key, table: "Interface")
        guard !values.isEmpty else { return template }
        // Scan the template once. A name or caption containing "{2}" must remain verbatim.
        var result = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{"),
              let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            if let index = Int(rest[rest.index(after: open)..<close]), index > 0, index <= values.count {
                result += values[index - 1]
            } else {
                result += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}
